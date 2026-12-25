import AppKit
import Foundation
import Testing
@testable import SpeedRacer
@testable import SpeedRacerCore

/// A plain photo as a camera's JPEG file, for the tests that add one.
func testPhoto(width: Int, height: Int) throws -> Data {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    return try #require(NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.9]))
}

/// Pictures of the user's own in the Images window: that one goes in the gallery ready for the models, and is what the next
/// picture starts from. The engine is the stand-in.
extension WorkflowCenterTests {
    @MainActor
    @Suite struct AddedPictures {
        private let place: WorkflowPlace
        private var app: AppState { place.app }
        private var images: ImageCenter { place.app.images }
        private var engines: StandInEngines { place.engines }

        init() async throws {
            place = try await WorkflowPlace()
            images.clearStartingPoint()
            images.continuesFromNewest = false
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

        private func size(_ data: Data?) throws -> [Int] {
            let picture = try #require(data.flatMap(NSBitmapImageRep.init(data:)))
            return [picture.pixelsWide, picture.pixelsHigh]
        }

        @Test func aPhotoGoesInTheGalleryAndTheNextPictureIsDrawnOverIt() async throws {
            let scratch = try TemporaryFolder()
            let folder = scratch.url.appendingPathComponent("Made here")
            app.settings.images.saveFolder = folder.path
            let painter = try place.addPainter("painter")
            images.select(painter)
            try place.addPicture("A harbor")

            let added = try await images.addPicture(try testPhoto(width: 1600, height: 1200), named: "IMG_0042.JPG")
            #expect(added.isAdded && added.title == "IMG_0042" && added.request.prompt.isEmpty)
            // Kept at the size the models draw, as pixels alone.
            #expect((added.request.width, added.request.height) == (1168, 880))
            let kept = try Data(contentsOf: added.fileURL)
            #expect(try size(kept) == [1168, 880] && kept.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
            // It is first in the gallery, shown, and what the next picture starts from.
            #expect(images.pictures.map(\.id).first == added.id && images.pictures.count == 2)
            #expect(images.selectedPictureID == added.id && images.startingPoint?.pictureID == added.id)
            #expect(ImageStore.loadAll().contains { $0.id == added.id && $0.isAdded })
            #expect(images.thumbnail(for: added) != nil)
            // It was the user's already, so the folder for new pictures gets no copy of it.
            #expect(!FileManager.default.fileExists(atPath: folder.path))

            // A model that only draws can draw over it, in its shape.
            #expect(images.basis(for: painter)?.use == .redraw && images.lockedShape(for: painter) == .landscape)
            let made = try await make("An oil painting of it")
            #expect(!made.isAdded && made.request.basis?.pictureID == added.id && made.request.basis?.use == .redraw)
            let sent = try #require(engines.lastRequest(.drawing))
            #expect(try size((sent["init_image"] as? String).flatMap { Data(base64Encoded: $0) }) == [made.request.width, made.request.height])
            #expect(sent["strength"] as? Double == ImageBasis.usualChange && sent["ref_images"] == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["An oil painting of it.png"])

            // It has no prompt or settings to put back.
            images.draft = "what was being written"
            images.reuseSettings(of: added)
            #expect(images.draft == "what was being written" && images.startingPoint?.pictureID == added.id)

            // Deleted, it is gone from the gallery and is no longer started from.
            images.delete(added)
            #expect(images.startingPoint == nil && !images.pictures.contains { $0.id == added.id })
            #expect(!FileManager.default.fileExists(atPath: added.fileURL.path))
        }

        @Test func aModelMadeForEditingIsShownThePhoto() async throws {
            let editor = try place.addFilmmaker("editor", family: .flux2Klein4B), only = try place.addFilmmaker("only-edits", family: .qwenImageEdit)
            defer {
                place.removeParts(of: .flux2Klein4B)
                place.removeParts(of: .qwenImageEdit)
            }
            // A model that only changes pictures has nothing to do until it is given one.
            images.select(only)
            #expect(images.lacksStartingPicture(only) && !images.canGenerate)
            // A photo that is already small enough is kept at its size.
            let added = try await images.addPicture(try testPhoto(width: 768, height: 1024), named: "Anna at the café.heic")
            #expect(added.title == "Anna at the café" && (added.request.width, added.request.height) == (768, 1024))
            #expect(!images.lacksStartingPicture(only) && images.canGenerate && images.basis(for: only)?.use == .keep)

            // One that also draws keeps the person and scene, and the new picture can be any shape.
            images.select(editor)
            app.settings.images.shape = .wide
            #expect(images.basis(for: editor)?.use == .keep && images.lockedShape(for: editor) == nil)
            let made = try await make("the same woman, now wearing a straw hat")
            #expect(made.request.basis?.pictureID == added.id && (made.request.width, made.request.height) == (1344, 768))
            let sent = try #require(engines.lastRequest(.drawing))
            // The model is shown the copy in the gallery as it is.
            #expect(sent["ref_images"] as? [String] == [try Data(contentsOf: added.fileURL).base64EncodedString()])
            #expect(sent["init_image"] == nil)
        }

        @Test func whatIsNotAPictureIsTurnedDownAndChangesNothing() async throws {
            let picture = try place.addPicture("A harbor")
            images.startFrom(picture)
            await #expect(throws: EngineError.self) { try await images.addPicture(Data("just words".utf8), named: "notes.txt") }
            #expect(images.pictures.map(\.id) == [picture.id] && images.startingPoint?.pictureID == picture.id)
        }

        @Test func anAddedPictureIsCalledWhatItsFileWas() {
            #expect(ImageCenter.title(ofFileNamed: "IMG_0042.JPG") == "IMG_0042")
            #expect(ImageCenter.title(ofFileNamed: "Anna at the café.heic") == "Anna at the café")
            // What follows the last point is not always an ending.
            #expect(ImageCenter.title(ofFileNamed: "Screenshot 2026-12-24 at 10.15.32") == "Screenshot 2026-12-24 at 10.15.32")
            #expect(ImageCenter.title(ofFileNamed: "") == "")
        }

        @Test func aPhotoAddedWhileAPictureIsMadeStaysTheStartingPoint() async throws {
            images.select(try place.addPainter("painter"))
            let first = try place.addPicture("A harbor")
            images.startFrom(first)
            images.continuesFromNewest = true
            defer { images.continuesFromNewest = false }

            engines.hold(.drawing)
            images.generate("The harbor at night")
            try await place.until { engines.count("drawing painter") == 1 }
            let added = try await images.addPicture(try testPhoto(width: 640, height: 640), named: "Photo")
            engines.release(.drawing)
            try await place.until { !images.isWorking }
            #expect(images.pictures.count == 3 && images.pictures.first?.request.basis?.pictureID == first.id)
            // The run of pictures does not take the starting point back from the photo that was chosen meanwhile.
            #expect(images.startingPoint?.pictureID == added.id)

            // Left alone, it moves on to each new picture as before.
            let next = try await make("The photo as a painting")
            #expect(next.request.basis?.pictureID == added.id && images.startingPoint?.pictureID == next.id)
        }
    }
}
