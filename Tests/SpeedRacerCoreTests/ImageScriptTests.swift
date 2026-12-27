import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SpeedRacerCore

/// The red, green and blue of one pixel, counted from the top left.
private func pixel(_ data: Data, x: Int, y: Int) throws -> [UInt8] {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = try #require(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.draw(image, in: CGRect(x: -CGFloat(x), y: -CGFloat(image.height - 1 - y), width: CGFloat(image.width), height: CGFloat(image.height)))
    return Array(bytes.prefix(3))
}

private func size(_ data: Data) throws -> [Int] {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    return [image.width, image.height]
}

/// Keeping a picture's look and following a pose with SDXL models: what is asked of the engine, and the drawing of a pose.
@Suite struct ImageScriptTests {
    private let request = ImageRequest(prompt: "the same woman, standing by the window", negativePrompt: "blurry", width: 1152, height: 896,
                                       steps: 25, guidance: 7, seed: 42)
    private let picture = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
    private let sketch = Data([0x89, 0x50, 0x4E, 0x47, 9, 8, 7])
    private let files = ImageScript.Files(model: URL(fileURLWithPath: "/models/My Model.safetensors"),
                                          pictureEncoder: URL(fileURLWithPath: "/parts/reader.safetensors"),
                                          likenessAdapter: URL(fileURLWithPath: "/parts/likeness.safetensors"),
                                          poseGuide: URL(fileURLWithPath: "/parts/pose.safetensors"),
                                          addOnFolder: URL(fileURLWithPath: "/data/Add-ons", isDirectory: true))

    private func keeping(_ request: ImageRequest? = nil) -> ImageRequest {
        var request = request ?? self.request
        request.basis = ImageBasis(pictureID: UUID(), use: .keep)
        return request
    }

    // MARK: What a request needs

    @Test func onlySDXLModelsAreOfferedTheHelpers() {
        #expect(ImageHelper.likeness.parts(for: .sdxl).map(\.id) == [ImageCompanion.clipVisionH.id, ImageCompanion.likenessSDXL.id])
        #expect(ImageHelper.pose.parts(for: .sdxl).map(\.id) == [ImageCompanion.poseSDXL.id])
        #expect(ImageHelper.likeness.bytes(for: .sdxl) == 2_528_373_448 + 847_517_512)
        #expect(ImageHelper.pose.bytes(for: .sdxl) == 2_513_342_408)
        for family in ImageFamily.allCases where family != .sdxl {
            #expect(!ImageHelper.likeness.isOffered(for: family) && !ImageHelper.pose.isOffered(for: family))
        }
        // The engine is not started with them: a program names them when a picture uses them.
        let arguments = ImageModelFiles(model: files.model, family: .sdxl).arguments
        #expect(arguments == ["--model", "/models/My Model.safetensors"])
    }

    @Test func aRequestNeedsAProgramOnlyWhenItUsesAHelper() {
        #expect(ImageScript.helpers(for: request, family: .sdxl).isEmpty)
        #expect(ImageScript.helpers(for: keeping(), family: .sdxl) == [.likeness])
        var posed = request
        posed.pose = ImagePose(pictureID: UUID())
        #expect(ImageScript.helpers(for: posed, family: .sdxl) == [.pose])
        #expect(ImageScript.helpers(for: keeping(posed), family: .sdxl) == [.likeness, .pose])
        // Drawing over a picture is something the engine's ordinary request can say.
        var drawnOver = request
        drawnOver.basis = ImageBasis(pictureID: UUID(), use: .redraw, change: 0.6)
        #expect(!ImageScript.isNeeded(for: drawnOver, family: .sdxl))
        // A model made for editing keeps a picture by itself, and no other family follows a pose.
        #expect(!ImageScript.isNeeded(for: keeping(posed), family: .flux2Klein4B))
        #expect(!ImageScript.isNeeded(for: keeping(posed), family: .sd1))
    }

    @Test func anSDXLModelKeepsAPictureOnlyOnceItsFilesAreHere() {
        let asked = ImageBasis(pictureID: UUID(), use: .keep)
        #expect(asked.resolved(for: .sdxl).use == .redraw)
        #expect(asked.resolved(for: .sdxl, likeness: true).use == .keep)
        // Drawing over stays a choice.
        #expect(ImageBasis(pictureID: UUID(), use: .redraw).resolved(for: .sdxl, likeness: true).use == .redraw)
        // The files are no use to a family that is not offered them.
        #expect(asked.resolved(for: .sd1, likeness: true).use == .redraw)
        #expect(asked.resolved(for: .flux2Klein4B).use == .keep)
    }

    @Test func aPoseIsRememberedWithAPictureAndOlderPicturesHaveNone() throws {
        var posed = request
        posed.pose = ImagePose(pictureID: UUID(), strength: 0.65)
        let back = try JSONDecoder().decode(ImageRequest.self, from: JSONEncoder().encode(posed))
        #expect(back.pose == posed.pose)
        #expect(try JSONDecoder().decode(ImageRequest.self, from: JSONEncoder().encode(request)).pose == nil)
        #expect(ImagePose(pictureID: UUID()).summary == "held to the pose of an earlier picture")
        #expect(posed.pose?.summary == "held to the pose of an earlier picture, firmness 0.65")
        // Held within what the slider offers.
        #expect(ImagePose(pictureID: UUID(), strength: 3).strength == 1 && ImagePose(pictureID: UUID(), strength: 0).strength == 0.4)
    }

    // MARK: The program

    @Test func keepingAPicturesLookShowsItToTheModelBesideThePrompt() throws {
        let script = try ImageScript(request: keeping(), family: .sdxl, files: files, basisPNG: picture)
        let source = script.source
        // The model is loaded exactly as the engine loads it for an ordinary picture, so the one it holds is used.
        #expect(source.contains("model_path = \"/models/My Model.safetensors\""))
        #expect(source.contains("base_model = load_unet(model_path, family = \"sdxl\")"))
        #expect(source.contains("vae = load_vae(model_path, conv_scale = 0.03125, family = \"sdxl\")"))
        #expect(source.contains("width = 1152\n") && source.contains("height = 896\n") && source.contains("steps = 25\n"))
        #expect(source.contains("cfg_scale = 7.0\n") && source.contains("seed = 42\n"))
        #expect(source.contains("method = \"euler_a\"") && source.contains("scheduler = \"discrete\""))
        // The picture is read and laid beside both prompts, and let go of before the end.
        #expect(source.contains("picture_encoder_path = \"/parts/reader.safetensors\"") && source.contains("likeness_path = \"/parts/likeness.safetensors\""))
        #expect(source.contains("fn main(prompt, negative_prompt, shown) {"))
        #expect(source.contains("likeness_end = t_to_sigma(predictor(model, positive_text, prediction = \"auto\"), t = 0.3)"))
        #expect(source.contains("positive_seen = ip_adapter::apply(positive_text, likeness, seen, strength = 0.7, end_sigma = likeness_end)"))
        #expect(source.contains("negative_seen = ip_adapter::apply(negative_text, likeness, unseen, strength = 0.7, end_sigma = likeness_end)"))
        #expect(source.contains("pos = predictor(model, positive_seen,") && source.contains("neg = predictor(model, negative_seen,"))
        // Drawn from nothing, not over the picture, and with no pose.
        #expect(source.contains("base = tensor::zeros(latent_shape(vae, width = width, height = height))"))
        #expect(!source.contains("controlnet") && !source.contains("drawn_over") && !source.contains("load_loras"))
        #expect(source.hasSuffix("    return image::encode(image, format = \"png\")\n}\n"))
        #expect(script.inputs == ["prompt": .text(request.prompt), "negative_prompt": .text("blurry"), "shown": .picture(picture)])
    }

    @Test func aLookIsHeldMoreOrLessFirmly() throws {
        // The usual firmness is what was first tried and found good; firmer presses harder and lets go later.
        #expect(ImageScript.likeness(at: ImageBasis.usualFirmness) == (0.7, 0.3))
        let firmest = ImageScript.likeness(at: 1), loosest = ImageScript.likeness(at: 0.3)
        #expect(firmest.strength == 1 && abs(firmest.until - ImageScript.likenessUntilFirmest) < 0.0001)
        #expect(loosest.strength == 0.3 && loosest.until == 0.3)
        let firmer = ImageScript.likeness(at: 0.85)
        #expect(firmer.strength == 0.85 && firmer.until < 0.3 && firmer.until > firmest.until)
        // Out of range is brought into it.
        #expect(ImageScript.likeness(at: 4) == firmest && ImageScript.likeness(at: -1) == loosest)

        var request = self.request
        request.basis = ImageBasis(pictureID: UUID(), use: .keep, firmness: 1)
        let source = try ImageScript(request: request, family: .sdxl, files: files, basisPNG: picture).source
        #expect(source.contains("t = \(ImageScript.number(firmest.until)))"))
        #expect(source.contains("positive_seen = ip_adapter::apply(positive_text, likeness, seen, strength = 1.0, end_sigma = likeness_end)"))
        #expect(source.contains("negative_seen = ip_adapter::apply(negative_text, likeness, unseen, strength = 1.0, end_sigma = likeness_end)"))
    }

    @Test func firmnessIsRememberedWithAPictureAndOnlyForModelsThatAreShownIt() throws {
        let id = UUID()
        // A picture made before there was a firmness was held at the usual.
        let old = try JSONDecoder().decode(ImageBasis.self, from: Data(#"{"pictureID":"\#(id.uuidString)","use":"keep","change":0.6}"#.utf8))
        #expect(old == ImageBasis(pictureID: id, use: .keep) && old.firmness == ImageBasis.usualFirmness && old.hasUsualFirmness)
        #expect(old.summary == "kept the person and scene of an earlier picture")

        let firm = ImageBasis(pictureID: id, use: .keep, firmness: 0.9)
        #expect(try JSONDecoder().decode(ImageBasis.self, from: JSONEncoder().encode(firm)) == firm)
        #expect(firm.summary == "kept the person and scene of an earlier picture, firmness 0.9")
        #expect(ImageBasis(pictureID: id, use: .keep, firmness: 7).firmness == 1 && ImageBasis(pictureID: id, use: .keep, firmness: 0).firmness == 0.3)

        // An SDXL model with its files is held as firmly as asked. A model made for editing takes no such number,
        // and neither does a picture that is drawn over.
        #expect(firm.resolved(for: .sdxl, likeness: true).firmness == 0.9)
        #expect(firm.resolved(for: .flux2Klein4B) == ImageBasis(pictureID: id, use: .keep))
        #expect(firm.resolved(for: .sdxl) == ImageBasis(pictureID: id, use: .redraw))
    }

    @Test func aPoseSteersEveryStepOnTopOfThePicturesLook() throws {
        var posed = keeping()
        posed.pose = ImagePose(pictureID: UUID(), strength: 0.65)
        let script = try ImageScript(request: posed, family: .sdxl, files: files, basisPNG: picture, posePNG: sketch)
        let source = script.source
        #expect(source.contains("pose_guide_path = \"/parts/pose.safetensors\""))
        #expect(source.contains("fn main(prompt, negative_prompt, shown, pose) {"))
        // The one file guides by several kinds of drawing, and is told this one is a pose.
        #expect(source.contains("positive_posed = controlnet::apply(positive_seen, pose_guide, pose_pixels, strength = 0.65, type = \"openpose\")"))
        #expect(source.contains("negative_posed = controlnet::apply(negative_seen, pose_guide, pose_pixels, strength = 0.65, type = \"openpose\")"))
        #expect(source.contains("pos = predictor(model, positive_posed,"))
        #expect(script.inputs["pose"] == .picture(sketch) && script.inputs["shown"] == .picture(picture))

        // A pose alone goes straight onto the prompt.
        var alone = request
        alone.pose = ImagePose(pictureID: UUID())
        let plain = try ImageScript(request: alone, family: .sdxl, files: files, posePNG: sketch)
        #expect(plain.source.contains("fn main(prompt, negative_prompt, pose) {"))
        #expect(plain.source.contains("positive_posed = controlnet::apply(positive_text, pose_guide, pose_pixels, strength = 0.8, type = \"openpose\")"))
        #expect(!plain.source.contains("ip_adapter") && !plain.source.contains("picture_encoder_path"))
        #expect(plain.inputs["shown"] == nil)
    }

    @Test func aPictureDrawnOverAndHeldToAPoseStartsFromThePicture() throws {
        var request = request
        request.basis = ImageBasis(pictureID: UUID(), use: .redraw, change: 0.6)
        request.pose = ImagePose(pictureID: UUID())
        let script = try ImageScript(request: request, family: .sdxl, files: files, basisPNG: picture, posePNG: sketch)
        #expect(script.source.contains("fn main(prompt, negative_prompt, pose, drawn_over) {"))
        #expect(script.source.contains("fn slice_sigmas_by_strength(sigmas, strength) {"))
        #expect(script.source.contains("sigmas = slice_sigmas_by_strength(full_sigmas, 0.6)"))
        #expect(script.source.contains("vae_encode(vae, image::to_f32(source, channels = 3), rng = encode_rng)"))
        #expect(!script.source.contains("tensor::zeros") && !script.source.contains("ip_adapter"))
        #expect(script.inputs["drawn_over"] == .picture(picture))
    }

    @Test func addOnsAreAppliedAsTheModelDraws() throws {
        var request = keeping()
        request.addOns = [ImageAddOnUse(path: "Styles/Film Look.safetensors", name: "Film Look", strength: 0.8),
                          ImageAddOnUse(path: "detail.safetensors", name: "Detail", strength: 1)]
        let source = try ImageScript(request: request, family: .sdxl, files: files, basisPNG: picture).source
        #expect(source.contains("addon_paths = [\"/data/Add-ons/Styles/Film Look.safetensors\", \"/data/Add-ons/detail.safetensors\"]"))
        #expect(source.contains("addon_strengths = [0.8, 1.0]"))
        #expect(source.contains("model = apply_loras(base_model, addons, weights = addon_strengths, mode = \"forward\")"))
        #expect(source.contains("text = apply_loras(base_text, addons, weights = addon_strengths, mode = \"forward\", require_match = false)"))
        #expect(!source.contains("model = base_model"))
    }

    @Test func aModelsOwnSamplerIsKeptAndNamesAreWrittenSafely() throws {
        var request = keeping(ImageRequest(prompt: "a \"quoted\" prompt", width: 1024, height: 1024, steps: 0, guidance: 4.5, seed: 7,
                                           sampler: "dpm++2m", scheduler: "karras"))
        request.negativePrompt = ""
        var files = files
        files.model = URL(fileURLWithPath: "/models/A \"fine\" one\\two.safetensors")
        let script = try ImageScript(request: request, family: .sdxl, files: files, basisPNG: picture)
        #expect(script.source.contains("method = \"dpm++2m\"") && script.source.contains("scheduler = \"karras\""))
        #expect(script.source.contains("model_path = \"/models/A \\\"fine\\\" one\\\\two.safetensors\""))
        #expect(script.source.contains("steps = 1\n") && script.source.contains("cfg_scale = 4.5\n"))
        // What is typed is handed over beside the program, never written into it.
        #expect(!script.source.contains("quoted"))
        #expect(script.inputs["prompt"] == .text("a \"quoted\" prompt") && script.inputs["negative_prompt"] == .text(""))

        #expect(ImageScript.number(7) == "7.0" && ImageScript.number(0.65) == "0.65" && ImageScript.number(0.00000012) == "0.0")
        #expect(ImageScript.number(.nan) == "0.0" && ImageScript.number(1.23456) == "1.2346")
        #expect(ImageScript.literal("a/b") == "\"a/b\"" && ImageScript.literal("line\nbreak") == "\"line\\nbreak\"")
    }

    @Test func aProgramIsRefusedWhenWhatItNeedsIsMissing() {
        var posed = request
        posed.pose = ImagePose(pictureID: UUID())
        #expect(throws: EngineError.self) { try ImageScript(request: keeping(), family: .sdxl, files: files) }
        #expect(throws: EngineError.self) { try ImageScript(request: keeping(), family: .sdxl, files: files, basisPNG: Data()) }
        #expect(throws: EngineError.self) { try ImageScript(request: posed, family: .sdxl, files: files) }
        #expect(throws: EngineError.self) { try ImageScript(request: keeping(), family: .flux1, files: files, basisPNG: picture) }
    }

    @Test func theEngineIsSentTheProgramWithItsPicturesBesideIt() throws {
        var posed = keeping()
        posed.pose = ImagePose(pictureID: UUID())
        let script = try ImageScript(request: posed, family: .sdxl, files: files, basisPNG: picture, posePNG: sketch)
        let body = try #require(try JSONSerialization.jsonObject(with: script.body(previews: true)) as? [String: Any])
        #expect(body["source"] as? String == script.source)
        #expect(body["preview"] as? String == "proj" && body["preview_interval"] as? Int == 1)
        let inputs = try #require(body["inputs"] as? [String: [String: String]])
        #expect(inputs["prompt"] == ["type": "string", "value": request.prompt])
        #expect(inputs["negative_prompt"] == ["type": "string", "value": "blurry"])
        #expect(inputs["shown"] == ["type": "bytes", "value": picture.base64EncodedString()])
        #expect(inputs["pose"] == ["type": "bytes", "value": sketch.base64EncodedString()])
        let quiet = try #require(try JSONSerialization.jsonObject(with: script.body(previews: false)) as? [String: Any])
        #expect(quiet["preview"] as? String == "none")
    }

    @Test func aProgramsPictureIsReadFromItsAnswer() throws {
        let running = try ImageClient.status(from: Data(#"{"id":"job_1","kind":"dgl","status":"generating","progress":{"stage":"sampling","completed":6,"total":25,"elapsed_ms":30968,"stage_elapsed_ms":25754}}"#.utf8))
        #expect(running.outcome == .running && running.progress == ImageProgress(stage: .drawing(step: 7, of: 25)))
        #expect(abs((running.drawingSeconds ?? 0) - 25.754) < 0.001)
        let made = Data([1, 2, 3, 4])
        let done = try ImageClient.status(from: Data(#"{"id":"job_1","status":"completed","result":{"type":"bytes","outputs":[],"media":[{"name":"output","mime_type":"image/png","b64_json":"\#(made.base64EncodedString())"}]}}"#.utf8))
        #expect(done.outcome == .completed(made))
    }

    @Test @MainActor func theEngineMayReadTheAppsFiles() {
        let arguments = EngineServer.imageArguments(
            files: ImageModelFiles(model: URL(fileURLWithPath: "/models/m.safetensors"), family: .sdxl), port: 51234,
            keyFile: URL(fileURLWithPath: "/data/k"), workFolder: URL(fileURLWithPath: "/data/w"),
            addOnFolder: URL(fileURLWithPath: "/data/Image Models/Add-ons", isDirectory: true),
            modelFolder: URL(fileURLWithPath: "/data/Image Models", isDirectory: true))
        // A program names the helper files and add-ons itself, and the engine reads only under folders it was given.
        let folders = arguments.indices.filter { arguments[$0] == "--model-dir" }.map { arguments[$0 + 1] }
        #expect(folders == ["/data/w/models", "/data/Image Models"])
    }

    @Test func theProgramTheEngineWritesIntoAPictureIsTakenOut() throws {
        func chunk(_ kind: String, _ body: [UInt8]) -> [UInt8] {
            let length = UInt32(body.count)
            return [UInt8(length >> 24), UInt8(length >> 16 & 255), UInt8(length >> 8 & 255), UInt8(length & 255)] + Array(kind.utf8) + body + [1, 2, 3, 4]
        }
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let header = chunk("IHDR", [UInt8](repeating: 7, count: 13)), pixels = chunk("IDAT", [9, 9, 9]), end = chunk("IEND", [])
        let program = chunk("iTXt", Array("dgl\u{0}model_path = \"/Users/someone/model.safetensors\"".utf8))
        let written = Data(signature + header + program + chunk("tEXt", Array("parameters".utf8)) + pixels + end)
        #expect(ImageClient.withoutNotes(written) == Data(signature + header + pixels + end))
        // Nothing to take out, not a PNG, or one that does not add up: left as it came.
        let plain = Data(signature + header + pixels + end)
        #expect(ImageClient.withoutNotes(plain) == plain)
        #expect(ImageClient.withoutNotes(Data([1, 2, 3])) == Data([1, 2, 3]))
        let cut = Data(written.dropLast(5))
        #expect(ImageClient.withoutNotes(cut) == cut)

        // A real picture comes through with every pixel as it was.
        var points = [CGPoint?](repeating: nil, count: 18)
        points[0] = CGPoint(x: 0.5, y: 0.5)
        let real = try #require(PoseSketch.png(of: [PoseSketch.Figure(points: points)], pictureSize: CGSize(width: 64, height: 64), width: 64, height: 64))
        let bytes = [UInt8](real)
        let noted = Data(bytes[0..<33] + program + bytes[33...])
        #expect(noted != real && ImageClient.withoutNotes(noted) == real)
        #expect(try pixel(ImageClient.withoutNotes(noted), x: 32, y: 32) == [255, 0, 0])
    }

    @Test func helperFilesBelongToTheSDXLModelsOnThisMac() {
        func model(_ name: String, _ family: ImageFamily) -> InstalledImageModel {
            InstalledImageModel(url: URL(fileURLWithPath: "/models/\(name).safetensors"), name: name, source: "Test",
                                spec: ImageModelSpec(bytes: 1, family: family), isManaged: true)
        }
        let ids = Set([ImageCompanion.clipVisionH, .likenessSDXL, .poseSDXL].map(\.id))
        #expect(Set(ImageLibrary.helperParts(for: [model("a", .sdxl), model("b", .sdxl), model("c", .flux1)]).map(\.id)) == ids)
        #expect(ImageLibrary.helperParts(for: [model("a", .sdxl), model("b", .sdxl)]).count == 3)
        #expect(ImageLibrary.helperParts(for: [model("c", .flux1), model("d", .sd1)]).isEmpty)
    }

    // MARK: The drawing of a pose

    @Test func aPoseIsDrawnAsAStickFigureOnBlack() throws {
        var points = [CGPoint?](repeating: nil, count: 18)
        points[PoseSketch.Joint.nose.rawValue] = CGPoint(x: 0.5, y: 0.2)
        points[PoseSketch.Joint.neck.rawValue] = CGPoint(x: 0.5, y: 0.4)
        points[PoseSketch.Joint.rightShoulder.rawValue] = CGPoint(x: 0.3, y: 0.4)
        points[PoseSketch.Joint.leftShoulder.rawValue] = CGPoint(x: 0.7, y: 0.4)
        let figure = PoseSketch.Figure(points: points)
        #expect(figure.found == 4 && figure[.neck] == CGPoint(x: 0.5, y: 0.4) && figure[.leftAnkle] == nil)

        let png = try #require(PoseSketch.png(of: [figure], pictureSize: CGSize(width: 512, height: 512), width: 512, height: 512))
        #expect(try size(png) == [512, 512])
        // Each point in its own colour: the nose red, the person's right shoulder (on the left of the picture) orange, the left green.
        #expect(try pixel(png, x: 256, y: 102) == [255, 0, 0])
        #expect(try pixel(png, x: 154, y: 205) == [255, 170, 0])
        #expect(try pixel(png, x: 358, y: 205) == [85, 255, 0])
        // The limb between the neck and the right shoulder is the first, in a dimmer red.
        let limb = try pixel(png, x: 205, y: 205)
        #expect((152...154).contains(limb[0]) && limb[1] == 0 && limb[2] == 0)
        // Nothing where there is no figure.
        #expect(try pixel(png, x: 20, y: 20) == [0, 0, 0] && pixel(png, x: 256, y: 400) == [0, 0, 0])
    }

    @Test func aPoseFromAPictureOfOtherProportionsIsFittedWholeInside() throws {
        var points = [CGPoint?](repeating: nil, count: 18)
        points[PoseSketch.Joint.nose.rawValue] = CGPoint(x: 0, y: 0.5)
        points[PoseSketch.Joint.neck.rawValue] = CGPoint(x: 1, y: 0.5)
        // A square picture's pose on a canvas twice as wide sits in the middle half, with black to either side.
        let png = try #require(PoseSketch.png(of: [PoseSketch.Figure(points: points)], pictureSize: CGSize(width: 800, height: 800), width: 1024, height: 512))
        #expect(try size(png) == [1024, 512])
        #expect(try pixel(png, x: 258, y: 256) == [255, 0, 0])
        #expect(try pixel(png, x: 766, y: 256) == [255, 85, 0])
        #expect(try pixel(png, x: 200, y: 256) == [0, 0, 0] && pixel(png, x: 820, y: 256) == [0, 0, 0])
        #expect(PoseSketch.png(of: [], pictureSize: .zero, width: 64, height: 64) == nil)
    }

    @Test func aPictureWithNobodyInItGivesNoPose() throws {
        // A flat colour, as a picture of a wall would be.
        let context = try #require(CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.4, green: 0.5, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
        #expect(try PoseSketch.figures(in: try #require(context.makeImage())).isEmpty)
        #expect(throws: EngineError.self) { try PoseSketch.sketch(of: Data([1, 2, 3]), width: 512, height: 512) }
    }
}
