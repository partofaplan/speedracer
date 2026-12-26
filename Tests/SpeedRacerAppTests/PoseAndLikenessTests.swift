import AppKit
import Foundation
import Testing
@testable import SpeedRacer
@testable import SpeedRacerCore

/// Keeping a picture's look and following a pose with an SDXL model in the Images window. The engine is the stand-in, and
/// files of the right size stand in for the helpers. They take no room on disk.
extension WorkflowCenterTests {
    @MainActor
    @Suite(.serialized) struct PoseAndLikeness {
        private let place: WorkflowPlace
        private var app: AppState { place.app }
        private var images: ImageCenter { place.app.images }
        private var engines: StandInEngines { place.engines }

        init() async throws {
            place = try await WorkflowPlace()
            images.clearStartingPoint()
            images.clearPose()
            images.continuesFromNewest = false
        }

        private func addFiles(of helper: ImageHelper) throws {
            for part in helper.parts(for: .sdxl) {
                if !part.isOnDisk {
                    try FileManager.default.createDirectory(at: part.folder, withIntermediateDirectories: true)
                    FileManager.default.createFile(atPath: part.localURL.path, contents: nil)
                    let handle = try FileHandle(forWritingTo: part.localURL)
                    try handle.truncate(atOffset: UInt64(part.bytes))
                    try handle.close()
                }
                images.helperPartsHere.insert(part.id)
            }
        }

        /// The app is one for every test, so what this suite set is put back for the next.
        private func removeFiles() {
            images.helperPartsHere = []
            images.clearPose()
            images.clearStartingPoint()
            images.lastError = nil
            for part in ImageHelper.allCases.flatMap({ $0.parts(for: .sdxl) }) {
                try? FileManager.default.removeItem(at: part.localURL)
                try? FileManager.default.removeItem(at: part.folder)
            }
        }

        @Test func anSDXLModelDrawsOverAPictureUntilItsLikenessFilesAreHere() async throws {
            defer { removeFiles() }
            let painter = try place.addPainter("painter", family: .sdxl)
            images.select(painter)
            let harbor = try place.addPicture("A harbor")
            images.startFrom(harbor)

            // Without the files it can only draw over the picture, as before.
            #expect(!images.canKeep(painter) && images.basis(for: painter)?.use == .redraw)
            #expect(!images.modelsThatKeep.contains { $0.id == painter.id })
            images.generate("The harbor at night")
            try await place.until { !images.isWorking }
            #expect(images.lastError == nil && engines.lastAskedFor == "img_gen")
            #expect(images.pictures.first?.request.basis?.use == .redraw)

            // With them it is shown the picture, and asked for the new one as a program.
            try addFiles(of: .likeness)
            images.startFrom(harbor)
            #expect(images.canKeep(painter) && images.basis(for: painter)?.use == .keep)
            #expect(images.modelsThatKeep.contains { $0.id == painter.id })
            #expect(images.lockedShape(for: painter) == nil && images.canGenerate)
            images.generate("The harbor at night, seen from the pier")
            try await place.until { !images.isWorking }
            #expect(images.lastError == nil && engines.lastAskedFor == "dgl")
            let made = try #require(images.pictures.first)
            #expect(made.request.prompt == "The harbor at night, seen from the pier" && made.request.basis?.use == .keep && made.request.pose == nil)
            #expect(try Data(contentsOf: made.fileURL) == StandInEngines.png)

            let sent = try #require(engines.lastRequest(.drawing))
            let source = try #require(sent["source"] as? String)
            #expect(source.contains("model_path = \(ImageScript.literal(painter.url.path))"))
            #expect(source.contains("ip_adapter::apply") && !source.contains("controlnet"))
            #expect(source.contains("likeness_path = \(ImageScript.literal(ImageCompanion.likenessSDXL.localURL.path))"))
            let inputs = try #require(sent["inputs"] as? [String: [String: String]])
            #expect(inputs["prompt"]?["value"] == "The harbor at night, seen from the pier")
            // The picture is shown as it is, not cut to the new one's shape.
            #expect(inputs["shown"]?["value"] == StandInEngines.png.base64EncodedString())

            // Drawing over it stays a choice, and is asked for the ordinary way.
            images.startingPoint?.use = .redraw
            #expect(images.basis(for: painter)?.use == .redraw && images.lockedShape(for: painter) != nil)
            images.generate("The harbor in fog")
            try await place.until { !images.isWorking }
            #expect(images.lastError == nil && engines.lastAskedFor == "img_gen")
        }

        @Test func aPoseWaitsForItsFileAndIsLeftOutForModelsThatCannotFollowOne() async throws {
            defer { removeFiles() }
            let painter = try place.addPainter("painter", family: .sdxl)
            let other = try place.addPainter("other", family: .sd1)
            let figure = try place.addPicture("A dancer")
            images.select(painter)
            images.poseGuide = ImagePose(pictureID: figure.id, strength: 0.6)
            #expect(images.posePicture?.id == figure.id)

            // The file that follows a pose is not here yet: nothing is made until it is.
            #expect(images.pose(for: painter)?.strength == 0.6 && images.missingHelpers(for: painter) == [.pose])
            #expect(!images.canGenerate)
            #expect(images.request(prompt: "A dancer on a beach", for: painter).pose == images.poseGuide)

            // A model of a family that cannot follow one makes its picture without it.
            images.select(other)
            #expect(images.pose(for: other) == nil && images.missingHelpers(for: other).isEmpty && images.canGenerate)
            #expect(images.request(prompt: "A dancer on a beach", for: other).pose == nil)

            images.select(painter)
            try addFiles(of: .pose)
            #expect(images.isReady(.pose, for: painter) && images.missingHelpers(for: painter).isEmpty && images.canGenerate)
            // The helper's size is counted in what the picture needs.
            #expect(images.besideBytes(images.request(prompt: "A dancer", for: other), with: painter) == 0)
            #expect(images.besideBytes(images.request(prompt: "A dancer", for: painter), with: painter) == ImageHelper.pose.bytes(for: .sdxl))

            // The pose goes with the picture it was taken from.
            images.delete(figure)
            #expect(images.poseGuide == nil && images.pose(for: painter) == nil)
        }

        @Test func aPictureWithNobodyInItIsRefusedAsAPose() async throws {
            defer { removeFiles() }
            let painter = try place.addPainter("painter", family: .sdxl)
            images.select(painter)
            try addFiles(of: .pose)
            let harbor = try place.addPicture("A harbor")

            // It is read when it is chosen, and the stand-in's picture is a plain colour.
            images.takePose(from: harbor)
            #expect(images.poseGuide?.pictureID == harbor.id && images.poseGuide?.strength == ImagePose.usualStrength)
            try await place.until { images.poseGuide == nil }
            #expect(images.lastError?.contains("No person could be made out") == true && images.poseSketch == nil)

            // And again when a picture is made, should it be asked for anyway: nothing reaches the engine.
            let drawn = engines.count("drawing painter")
            images.lastError = nil
            images.poseGuide = ImagePose(pictureID: harbor.id)
            images.generate("A dancer on a beach")
            try await place.until { !images.isWorking }
            #expect(images.lastError?.contains("No person could be made out") == true)
            #expect(engines.count("drawing painter") == drawn)
        }
    }
}
