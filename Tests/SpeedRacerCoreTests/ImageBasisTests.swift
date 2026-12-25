import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SpeedRacerCore

/// A PNG of one flat colour per quarter: red top left, green top right, blue bottom left, white bottom right.
private func quartered(width: Int, height: Int) throws -> Data {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let halfWidth = CGFloat(width) / 2, halfHeight = CGFloat(height) / 2
    // Core Graphics counts rows from the bottom.
    let quarters: [(CGFloat, CGFloat, [CGFloat])] = [(0, halfHeight, [1, 0, 0]), (halfWidth, halfHeight, [0, 1, 0]), (0, 0, [0, 0, 1]), (halfWidth, 0, [1, 1, 1])]
    for (x, y, colour) in quarters {
        context.setFillColor(red: colour[0], green: colour[1], blue: colour[2], alpha: 1)
        context.fill(CGRect(x: x, y: y, width: halfWidth, height: halfHeight))
    }
    let output = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
}

/// The red, green and blue of one pixel, counted from the top left.
private func pixel(_ data: Data, x: Int, y: Int) throws -> [UInt8] {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = try #require(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.draw(image, in: CGRect(x: -CGFloat(x), y: -CGFloat(image.height - 1 - y), width: CGFloat(image.width), height: CGFloat(image.height)))
    return Array(bytes.prefix(3))
}

@Suite struct ImageBasisTests {
    private let request = ImageRequest(prompt: "now by the window", width: 1024, height: 1024, steps: 20, guidance: 1, seed: 3)
    private let picture = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])

    private func body(_ request: ImageRequest, picture: Data?) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: ImageClient.submissionBody(request, basisPNG: picture, previews: false)) as? [String: Any])
    }

    @Test func aPlainPictureHandsTheEngineNoPicture() throws {
        let body = try body(request, picture: nil)
        #expect(body["ref_images"] == nil)
        #expect(body["init_image"] == nil)
        #expect(body["strength"] == nil)
        // A picture handed over without being asked for is not sent either.
        let stray = try self.body(request, picture: picture)
        #expect(stray["ref_images"] == nil)
        #expect(stray["init_image"] == nil)
    }

    @Test func keepingThePersonAndSceneShowsTheModelThePicture() throws {
        var request = request
        request.basis = ImageBasis(pictureID: UUID(), use: .keep)
        let body = try body(request, picture: picture)
        #expect(body["ref_images"] as? [String] == [picture.base64EncodedString()])
        #expect(body["init_image"] == nil)
        #expect(body["strength"] == nil)
        #expect(body["prompt"] as? String == "now by the window")
    }

    @Test func drawingOverStartsTheEngineFromThePicture() throws {
        var request = request
        request.basis = ImageBasis(pictureID: UUID(), use: .redraw, change: 0.45)
        let body = try body(request, picture: picture)
        #expect(body["init_image"] as? String == picture.base64EncodedString())
        #expect(body["strength"] as? Double == 0.45)
        #expect(body["ref_images"] == nil)
    }

    @Test func aStartingPointWithoutItsPictureIsRefused() {
        var request = request
        request.basis = ImageBasis(pictureID: UUID(), use: .keep)
        #expect(throws: EngineError.self) { try ImageClient.submissionBody(request, basisPNG: nil, previews: false) }
        #expect(throws: EngineError.self) { try ImageClient.submissionBody(request, basisPNG: Data(), previews: false) }
    }

    @Test func onlyModelsMadeForEditingKeepAPersonAndScene() {
        let editors: [ImageFamily] = [.flux2Klein4B, .flux2Klein9B, .flux3Klein, .flux1Kontext, .qwenImageEdit]
        #expect(ImageFamily.allCases.filter(\.keepsPersonAndScene) == editors)
        let asked = ImageBasis(pictureID: UUID(), use: .keep, change: 0.5)
        for family in editors { #expect(asked.resolved(for: family) == asked) }
        // Any other model that makes pictures draws over the picture instead, by the amount that was set.
        for family in ImageFamily.allCases where !editors.contains(family) && !family.makesVideo {
            let resolved = asked.resolved(for: family)
            #expect(resolved.use == .redraw)
            #expect(resolved.change == 0.5)
            #expect(resolved.pictureID == asked.pictureID)
        }
        let over = ImageBasis(pictureID: UUID(), use: .redraw)
        #expect(over.resolved(for: .flux2Klein4B) == over)
        #expect(over.resolved(for: .flux3Klein) == over)
    }

    @Test func aModelThatOnlyEditsAlwaysKeepsThePersonAndScene() {
        #expect(ImageFamily.allCases.filter(\.needsStartingPicture) == [.qwenImageEdit])
        // Every model that needs a picture can keep what is in it.
        for family in ImageFamily.allCases where family.needsStartingPicture { #expect(family.keepsPersonAndScene) }
        let over = ImageBasis(pictureID: UUID(), use: .redraw, change: 0.4)
        for family in [ImageFamily.qwenImageEdit] {
            let resolved = over.resolved(for: family)
            #expect(resolved.use == .keep)
            #expect(resolved.pictureID == over.pictureID)
            // Nothing is skipped when the picture is kept, so every step is drawn.
            #expect(resolved.stepsDrawn(of: 8) == 8)
        }
    }

    @Test func theScheduleSettingAFamilyNeedsIsSentWithThePicture() throws {
        var settings = ImageSettings()
        settings.seed = 3
        let spec = ImageModelSpec(bytes: 4, family: .qwenImageEdit)
        let recipe = ImageRecipe.suggested(for: spec, name: "qwen-image-edit-2511-Q4_K_M.gguf")
        let asked = ImageRequest(prompt: "now wearing a hat", settings: settings, recipe: recipe, size: (1024, 1024))
        #expect(asked.flowShift == 3)
        let sent = try JSONSerialization.jsonObject(with: ImageClient.submissionBody(asked, previews: false)) as? [String: Any]
        let sampling = sent?["sample_params"] as? [String: Any]
        #expect(sampling?["flow_shift"] as? Double == 3)
        #expect((sampling?["guidance"] as? [String: Any])?["txt_cfg"] as? Double == 2.5)
        // Other families leave it to the engine.
        let plain = try JSONSerialization.jsonObject(with: ImageClient.submissionBody(request, previews: false)) as? [String: Any]
        #expect((plain?["sample_params"] as? [String: Any])?["flow_shift"] == nil)
        // A picture saved before the setting existed still loads.
        let old = try JSONDecoder().decode(ImageRequest.self, from: Data(#"{"prompt":"a","width":8,"height":8,"steps":1,"guidance":1,"seed":1}"#.utf8))
        #expect(old.flowShift == nil)
    }

    @Test func theAmountOfChangeStaysWithinWhatIsUseful() {
        #expect(ImageBasis(pictureID: UUID(), use: .redraw, change: 0).change == ImageBasis.changeRange.lowerBound)
        #expect(ImageBasis(pictureID: UUID(), use: .redraw, change: 3).change == ImageBasis.changeRange.upperBound)
        #expect(ImageBasis(pictureID: UUID(), use: .redraw).change == ImageBasis.usualChange)
    }

    @Test func drawingOverTakesFewerSteps() {
        func drawn(_ steps: Int, _ change: Double) -> Int { ImageBasis(pictureID: UUID(), use: .redraw, change: change).stepsDrawn(of: steps) }
        // As the engine reported them when tried.
        #expect(drawn(20, 0.4) == 9)
        #expect(drawn(20, 0.6) == 13)
        #expect(drawn(4, 0.5) == 3)
        #expect(drawn(4, 0.75) == 4)
        #expect(drawn(4, 0.9) == 4)
        #expect(drawn(1, 0.2) == 1)
        #expect(ImageBasis(pictureID: UUID(), use: .keep).stepsDrawn(of: 20) == 20)
    }

    @Test func picturesSavedBeforeThereWereStartingPointsStillLoad() throws {
        let old = #"{"prompt":"a fox","negativePrompt":"","width":512,"height":512,"steps":20,"guidance":7,"seed":1}"#
        let loaded = try JSONDecoder().decode(ImageRequest.self, from: Data(old.utf8))
        #expect(loaded.basis == nil)
        var request = request
        request.basis = ImageBasis(pictureID: UUID(), use: .redraw, change: 0.7)
        #expect(try JSONDecoder().decode(ImageRequest.self, from: JSONEncoder().encode(request)) == request)
    }

    @Test func theEngineSaysWhenItIsLookingAtThePicture() throws {
        let status = try ImageClient.status(from: Data(#"{"id":"j","status":"generating","progress":{"stage":"vae_encode"}}"#.utf8))
        #expect(status.progress == ImageProgress(stage: .studyingPicture))
        #expect(ImageProgress(stage: .studyingPicture).fraction == nil)
        #expect(ImageProgress(stage: .studyingPicture).label.contains("starting picture"))
    }

    @Test func theNearestShapeIsFoundFromAPicturesProportions() {
        for shape in ImageShape.allCases {
            for family in ImageFamily.allCases {
                let size = shape.size(for: family)
                #expect(ImageShape.nearest(toWidth: size.width, height: size.height) == shape)
            }
        }
        #expect(ImageShape.nearest(toWidth: 4000, height: 3000) == .landscape)
        #expect(ImageShape.nearest(toWidth: 1080, height: 1920) == .tall)
        #expect(ImageShape.nearest(toWidth: 0, height: 10) == .square)
    }

    @Test func aPictureIsCutToFitInsteadOfStretched() throws {
        let wide = try quartered(width: 400, height: 200)
        // Already the right size: handed over untouched.
        #expect(ImageBasisPicture.fitted(wide, width: 400, height: 200) == wide)
        let size = try #require(ImageBasisPicture.size(of: wide))
        #expect(size == (400, 200))

        // Made square, the sides are cut off and the middle kept: each quarter still fills its corner.
        let square = try #require(ImageBasisPicture.fitted(wide, width: 100, height: 100))
        let squareSize = try #require(ImageBasisPicture.size(of: square))
        #expect(squareSize == (100, 100))
        #expect(try pixel(square, x: 10, y: 10) == [255, 0, 0])
        #expect(try pixel(square, x: 90, y: 10) == [0, 255, 0])
        #expect(try pixel(square, x: 10, y: 90) == [0, 0, 255])
        #expect(try pixel(square, x: 90, y: 90) == [255, 255, 255])

        // Made larger and taller, the same holds.
        let tall = try #require(ImageBasisPicture.fitted(wide, width: 256, height: 512))
        let tallSize = try #require(ImageBasisPicture.size(of: tall))
        #expect(tallSize == (256, 512))
        #expect(try pixel(tall, x: 20, y: 20) == [255, 0, 0])
        #expect(try pixel(tall, x: 236, y: 492) == [255, 255, 255])

        #expect(ImageBasisPicture.fitted(Data("not a picture".utf8), width: 64, height: 64) == nil)
        #expect(ImageBasisPicture.fitted(wide, width: 0, height: 64) == nil)
        #expect(ImageBasisPicture.size(of: Data()) == nil)
    }
}

@Suite struct ImageBasisTimingTests {
    private let klein = ImageModelSpec(bytes: 7_750_000_000, family: .flux2Klein4B)
    private func request(steps: Int, basis: ImageBasis? = nil) -> ImageRequest {
        var request = ImageRequest(prompt: "x", width: 1024, height: 1024, steps: steps, guidance: 1, seed: 1)
        request.basis = basis
        return request
    }

    @Test func keepingAPersonAndSceneIsTimedApartFromPlainPictures() throws {
        var timings = ImageTimings()
        let keep = ImageBasis(pictureID: UUID(), use: .keep)
        timings.record(modelPath: "/klein.safetensors", family: .flux2Klein4B, request: request(steps: 4),
                       result: ImageResult(png: Data(), seconds: 36, drawingSeconds: 21), wasAlreadyLoaded: true)
        // Nothing is said about a kind of picture that has not been made yet.
        #expect(timings.expectedSeconds(modelPath: "/klein.safetensors", spec: klein, request: request(steps: 4, basis: keep)) == nil)

        timings.record(modelPath: "/klein.safetensors", family: .flux2Klein4B, request: request(steps: 4, basis: keep),
                       result: ImageResult(png: Data(), seconds: 100, drawingSeconds: 80), wasAlreadyLoaded: true)
        let plain = try #require(timings.expectedSeconds(modelPath: "/klein.safetensors", spec: klein, request: request(steps: 4)))
        let kept = try #require(timings.expectedSeconds(modelPath: "/klein.safetensors", spec: klein, request: request(steps: 4, basis: keep)))
        #expect(abs(plain - 36) < 0.5)
        #expect(abs(kept - 100) < 0.5)

        // Another model of the family borrows the matching kind of run, never the other.
        let other = try #require(timings.expectedSeconds(modelPath: "/klein-q4.gguf", spec: klein, request: request(steps: 4)))
        let otherKept = try #require(timings.expectedSeconds(modelPath: "/klein-q4.gguf", spec: klein, request: request(steps: 4, basis: keep)))
        #expect(abs(other - 36 * 1.1) < 0.6)
        #expect(abs(otherKept - 100 * 1.1) < 0.6)
    }

    @Test func drawingOverIsExpectedToTakeItsFewerSteps() throws {
        var timings = ImageTimings()
        timings.record(modelPath: "/xl.safetensors", family: .sdxl, request: request(steps: 20),
                       result: ImageResult(png: Data(), seconds: 70, drawingSeconds: 60), wasAlreadyLoaded: true)
        let spec = ImageModelSpec(bytes: 6_900_000_000, family: .sdxl)
        let over = ImageBasis(pictureID: UUID(), use: .redraw, change: 0.4)
        let expected = try #require(timings.expectedSeconds(modelPath: "/xl.safetensors", spec: spec, request: request(steps: 20, basis: over)))
        // Nine steps at three seconds each, and the ten seconds around them.
        #expect(abs(expected - 37) < 0.5)
    }

    // MARK: A picture of the user's own

    /// The quartered picture as a camera writes one: a JPEG file that says which way up it was taken, and where.
    private func photo(width: Int, height: Int, turn: Int = 1) throws -> Data {
        let source = try #require(CGImageSourceCreateWithData(try quartered(width: width, height: height) as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
        let facts: [CFString: Any] = [
            kCGImagePropertyOrientation: turn,
            kCGImageDestinationLossyCompressionQuality: 0.95,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 41.25, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 95.93, kCGImagePropertyGPSLongitudeRef: "W"] as [CFString: Any],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Camera Maker", kCGImagePropertyTIFFModel: "Camera 9"] as [CFString: Any],
        ]
        CGImageDestinationAddImage(destination, image, facts as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func facts(of data: Data) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    /// Whether a pixel is nearer to a colour than to any other of the four, which a JPEG's own smudging leaves it.
    private func isNear(_ pixel: [UInt8], _ colour: [UInt8]) -> Bool {
        zip(pixel, colour).allSatisfy { abs(Int($0) - Int($1)) < 60 }
    }

    @Test func aLargePhotoIsKeptAtTheSizeTheModelsDraw() throws {
        // Twelve million pixels, as a phone takes them.
        let ready = try ImageBasisPicture.prepared(try photo(width: 4032, height: 3024))
        #expect(ready.width * ready.height <= ImageBasisPicture.pixelLimit && ready.width * ready.height > 900_000)
        #expect(ready.width % 16 == 0 && ready.height % 16 == 0)
        #expect(abs(Double(ready.width) / Double(ready.height) - 4.0 / 3) < 0.03)
        let size = try #require(ImageBasisPicture.size(of: ready.png))
        #expect(size == (ready.width, ready.height))
        // Nothing is turned or mirrored on the way.
        #expect(isNear(try pixel(ready.png, x: 20, y: 20), [255, 0, 0]))
        #expect(isNear(try pixel(ready.png, x: ready.width - 20, y: 20), [0, 255, 0]))
        #expect(isNear(try pixel(ready.png, x: 20, y: ready.height - 20), [0, 0, 255]))
        #expect(isNear(try pixel(ready.png, x: ready.width - 20, y: ready.height - 20), [255, 255, 255]))
    }

    @Test func aSmallPictureIsNotMadeLarger() throws {
        let ready = try ImageBasisPicture.prepared(try quartered(width: 640, height: 480))
        #expect((ready.width, ready.height) == (640, 480))
        // A few pixels go from two edges where a side is not a multiple of sixteen.
        let odd = try ImageBasisPicture.prepared(try quartered(width: 700, height: 500))
        #expect((odd.width, odd.height) == (688, 496))
        #expect(try pixel(odd.png, x: 5, y: 5) == [255, 0, 0])
        #expect(try pixel(odd.png, x: 682, y: 490) == [255, 255, 255])
    }

    @Test func aPhotoTakenSidewaysIsTurnedUpright() throws {
        // Held with the camera's top to the right: the file's rows are the picture's columns, which the file says with a 6.
        let ready = try ImageBasisPicture.prepared(try photo(width: 800, height: 600, turn: 6))
        #expect((ready.width, ready.height) == (592, 800))
        // Turned a quarter clockwise: what was at the file's bottom left is at the top left.
        #expect(isNear(try pixel(ready.png, x: 20, y: 20), [0, 0, 255]))
        #expect(isNear(try pixel(ready.png, x: 570, y: 20), [255, 0, 0]))
        #expect(isNear(try pixel(ready.png, x: 20, y: 780), [255, 255, 255]))
        #expect(isNear(try pixel(ready.png, x: 570, y: 780), [0, 255, 0]))
        // The copy is upright as it stands, and does not say otherwise.
        #expect(((try facts(of: ready.png)[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) == 1)
    }

    @Test func whereAndWithWhatAPhotoWasTakenIsNotKept() throws {
        let taken = try photo(width: 800, height: 600)
        #expect(try facts(of: taken)[kCGImagePropertyGPSDictionary] != nil)
        #expect(taken.range(of: Data("Camera Maker".utf8)) != nil)
        let ready = try ImageBasisPicture.prepared(taken)
        let kept = try facts(of: ready.png)
        #expect(kept[kCGImagePropertyGPSDictionary] == nil && kept[kCGImagePropertyTIFFDictionary] == nil)
        // The system reads a PNG's size and colours back under this heading. Nothing a camera wrote is there.
        let read = (kept[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]).keys
        #expect(Set(read).isSubset(of: [kCGImagePropertyExifColorSpace, kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension]))
        #expect(ready.png.range(of: Data("Camera Maker".utf8)) == nil && ready.png.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func whatIsNotAPictureOrTooSmallIsTurnedDown() throws {
        #expect(throws: EngineError.self) { try ImageBasisPicture.prepared(Data("just words".utf8)) }
        #expect(throws: EngineError.self) { try ImageBasisPicture.prepared(Data()) }
        #expect(throws: EngineError.self) { try ImageBasisPicture.prepared(try quartered(width: 200, height: 40)) }
        #expect(try ImageBasisPicture.prepared(try quartered(width: 64, height: 64)).width == 64)
    }

    @Test func aLongStripIsCutToAShapeAModelCanUse() throws {
        #expect(ImageBasisPicture.keptSize(width: 12000, height: 300) == (1200, 288))
        #expect(ImageBasisPicture.keptSize(width: 300, height: 12000) == (288, 1200))
        #expect(ImageBasisPicture.keptSize(width: 1024, height: 1024) == (1024, 1024))
        #expect(ImageBasisPicture.keptSize(width: 8192, height: 8192) == (1024, 1024))
        // The middle of the strip is what is left.
        let ready = try ImageBasisPicture.prepared(try quartered(width: 2000, height: 100))
        #expect((ready.width, ready.height) == (400, 96))
        #expect(try pixel(ready.png, x: 5, y: 5) == [255, 0, 0])
        #expect(try pixel(ready.png, x: 395, y: 5) == [0, 255, 0])
    }

    @Test func anAddedPictureIsKeptWithItsNameAndNoPrompt() throws {
        let added = GeneratedImage(added: "IMG_0042", width: 1184, height: 880)
        #expect(added.isAdded && added.title == "IMG_0042" && added.request.prompt.isEmpty && !added.isClip)
        #expect((added.request.width, added.request.height) == (1184, 880))
        #expect(added.suggestedFileName == "IMG_0042.png")
        #expect(GeneratedImage(added: "  ", width: 64, height: 64).title == GeneratedImage.plainName)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        #expect(try decoder.decode(GeneratedImage.self, from: encoder.encode(added)) == added)

        // One that was made here is not taken for one, and neither is one kept before pictures could be added.
        let made = GeneratedImage(request: ImageRequest(prompt: "now by the window", width: 64, height: 64, steps: 4, guidance: 1, seed: 1), modelName: "m", modelPath: "/m")
        #expect(!made.isAdded && made.title == "now by the window")
        var fields = try #require(try JSONSerialization.jsonObject(with: encoder.encode(added)) as? [String: Any])
        fields["addedName"] = nil
        #expect(try decoder.decode(GeneratedImage.self, from: JSONSerialization.data(withJSONObject: fields)).isAdded == false)
    }
}
