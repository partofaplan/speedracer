import AppKit
import AVFoundation
import Foundation
import Testing
@testable import SpeedRacer
@testable import SpeedRacerCore

/// Clips made in the Images window: that a model that makes them is asked for one, and what is kept of it.
/// The engine is the stand-in, which hands over a clip of a few plain frames going from blue to red.
extension WorkflowCenterTests {
    @MainActor
    @Suite struct Clips {
        private let place: WorkflowPlace
        private var app: AppState { place.app }
        private var images: ImageCenter { place.app.images }
        private var engines: StandInEngines { place.engines }

        init() async throws {
            place = try await WorkflowPlace()
            images.clearStartingPoint()
        }

        @discardableResult
        private func make(_ prompt: String) async throws -> GeneratedImage {
            images.generate(prompt)
            try await place.until { !images.isWorking }
            #expect(images.lastError == nil)
            let made = try #require(images.pictures.first)
            #expect(made.request.prompt == prompt)
            return made
        }

        /// The color in the middle of a picture.
        private func color(_ data: Data?) throws -> (red: CGFloat, green: CGFloat, blue: CGFloat) {
            let picture = try #require(data.flatMap(NSBitmapImageRep.init(data:)))
            let color = try #require(picture.colorAt(x: picture.pixelsWide / 2, y: picture.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
            return (color.redComponent, color.greenComponent, color.blueComponent)
        }

        private func sentPicture() throws -> Data? {
            (engines.lastRequest(.drawing)?["init_image"] as? String).flatMap { Data(base64Encoded: $0) }
        }

        @Test func aModelThatMakesClipsIsAskedForOneAndItIsKeptAsAVideo() async throws {
            let filmmaker = try place.addFilmmaker("filmmaker")
            defer { place.removeParts(of: .wan22) }
            images.select(filmmaker)
            (app.settings.images.shape, app.settings.images.clipSeconds) = (.wide, 2)
            #expect(images.canGenerate)
            let asked = images.request(prompt: "A fox runs", for: filmmaker)
            #expect(asked.frames == 49 && asked.fps == 24 && (asked.width, asked.height) == (832, 480))

            let clip = try await make("A fox runs")
            #expect(clip.isClip && clip.request.frames == 49 && clip.modelName == "filmmaker")
            #expect(engines.lastAskedFor == "vid_gen" && engines.count("drew filmmaker") == 1)
            let sent = try #require(engines.lastRequest(.drawing))
            #expect(sent["video_frames"] as? Int == 49 && sent["fps"] as? Int == 24 && sent["output_format"] as? String == "avi")
            #expect(sent["width"] as? Int == 832 && sent["height"] as? Int == 480 && sent["init_image"] == nil)

            // A video that the system plays, with the frames the engine made.
            let file = try #require(clip.clipURL)
            let video = try Data(contentsOf: file)
            #expect(String(decoding: video.prefix(12).dropFirst(4), as: UTF8.self).hasPrefix("ftyp"))
            let track = try #require(try await AVURLAsset(url: file).loadTracks(withMediaType: .video).first)
            #expect(try await track.load(.naturalSize) == CGSize(width: 64, height: 48))
            let seconds = try await AVURLAsset(url: file).load(.duration).seconds
            #expect(abs(seconds - Double(StandInEngines.clipFrames) / Double(StandInEngines.clipRate)) < 0.07)
            // What the engine wrote into its own file about the prompt and where the model is does not come along.
            #expect(StandInEngines.avi.range(of: Data("/Users/someone".utf8)) != nil)
            for kept in [file, clip.fileURL, clip.startingFileURL] { #expect(try Data(contentsOf: kept).range(of: Data("/Users/someone".utf8)) == nil) }
            // Its two ends are kept as pictures: the first for showing it, the last for carrying on from.
            let first = try color(Data(contentsOf: clip.fileURL)), last = try color(Data(contentsOf: clip.startingFileURL))
            #expect(first.blue > 0.7 && first.red < 0.3 && last.red > 0.7 && last.blue < 0.3)
            #expect(images.thumbnail(for: clip) != nil)

            // A longer one is a longer request, expected to need more memory.
            let short = try images.estimate(asked, with: filmmaker).memoryBytes
            app.settings.images.clipSeconds = 5
            let long = images.request(prompt: "A fox runs", for: filmmaker)
            #expect(long.frames == 121)
            #expect(try images.estimate(long, with: filmmaker).memoryBytes > short)

            // Its settings can be put back, and it goes when it is deleted.
            images.reuseSettings(of: clip)
            #expect(app.settings.images.clipSeconds == 2 && images.draft == "A fox runs" && app.settings.images.shape == .wide)
            images.delete(clip)
            #expect(images.pictures.isEmpty)
            #expect([file, clip.fileURL, clip.startingFileURL].allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })

            // A model that makes pictures is still asked for a picture.
            images.select(try place.addPainter("painter"))
            #expect(!(try await make("A harbor")).isClip && engines.lastAskedFor == "img_gen")
            #expect(engines.lastRequest(.drawing)?["video_frames"] == nil)
        }

        @Test func aClipBeginsWithAPictureAndTheNextCarriesOnFromItsEnd() async throws {
            let filmmaker = try place.addFilmmaker("filmmaker")
            defer { place.removeParts(of: .wan22) }
            images.select(filmmaker)
            (app.settings.images.shape, app.settings.images.clipSeconds) = (.wide, 2)
            // The stand-in's picture is square, and mostly green and blue.
            let picture = try place.addPicture("A harbor")
            images.startFrom(picture)
            #expect(images.basis(for: filmmaker)?.use == .begin && images.lockedShape(for: filmmaker) == .square)
            let begun = try await make("The boats rock")
            #expect(begun.request.basis?.use == .begin && begun.request.basis?.pictureID == picture.id)
            #expect((begun.request.width, begun.request.height) == (640, 640))
            let given = try color(try sentPicture())
            #expect(given.green > given.red)
            let sent = try #require(try sentPicture())
            #expect(NSBitmapImageRep(data: sent)?.pixelsWide == 640)

            // From the clip: its last frame, which is red.
            images.startFrom(begun)
            #expect(images.basis(for: filmmaker)?.use == .begin)
            let carried = try await make("A gull lands")
            #expect(carried.request.basis?.pictureID == begun.id)
            let end = try color(try sentPicture())
            #expect(end.red > 0.7 && end.blue < 0.3)

            // A model that makes pictures draws over that same frame.
            let painter = try place.addPainter("painter")
            images.select(painter)
            #expect(images.basis(for: painter)?.use == .redraw)
            let drawn = try await make("A painting of it")
            #expect(!drawn.isClip && drawn.request.basis?.use == .redraw && engines.lastAskedFor == "img_gen")
            let over = try color(try sentPicture())
            #expect(over.red > 0.7 && over.blue < 0.3)
        }

        @Test func aClipIsSavedToTheChosenFolderAsItsVideo() async throws {
            let scratch = try TemporaryFolder()
            let folder = scratch.url.appendingPathComponent("Made here")
            let filmmaker = try place.addFilmmaker("filmmaker")
            defer { place.removeParts(of: .wan22) }
            images.select(filmmaker)
            app.settings.images.saveFolder = folder.path
            let clip = try await make("A fox runs")
            try await make("A fox runs")
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["A fox runs 2.mp4", "A fox runs.mp4"])
            #expect(try Data(contentsOf: folder.appendingPathComponent("A fox runs.mp4")) == Data(contentsOf: try #require(clip.clipURL)))
        }

        @Test func aModelWhosePartsAreMissingSaysSoInsteadOfMakingAClip() async throws {
            // On the list, with nothing standing in for the parts it shares.
            place.removeParts(of: .wan22)
            let filmmaker = try place.addPainter("filmmaker", family: .wan22)
            images.select(filmmaker)
            images.generate("A fox runs")
            try await place.until { !images.isWorking }
            #expect(images.pictures.isEmpty && images.lastError?.contains("shared parts") == true)
            #expect(engines.count("start filmmaker") == 0)
            images.lastError = nil
        }
    }
}
