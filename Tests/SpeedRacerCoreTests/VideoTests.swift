import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SpeedRacerCore

/// Makes the kind of file the image engine hands a clip over as, for tests here and of the app.
enum ClipFixture {
    /// One frame: a plain color that moves from blue to red as `position` goes from 0 to 1, as a JPEG.
    static func frame(width: Int = 64, height: Int = 48, position: Double) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: position, green: 0.2, blue: 1 - position, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    /// An AVI file of JPEG frames, laid out as the engine writes one: a header list, then the list of frames.
    static func avi(frames: [Data], fps: Int, width: Int = 64, height: Int = 48) -> Data {
        func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
        func chunk(_ id: String, _ body: Data) -> Data { Data(id.utf8) + number(body.count) + body + (body.count % 2 == 1 ? Data([0]) : Data()) }
        func list(_ kind: String, _ body: Data) -> Data { chunk("LIST", Data(kind.utf8) + body) }

        var main = number(1_000_000 / fps) + Data(count: 12) + number(frames.count) + Data(count: 12) + number(width) + number(height)
        main += Data(count: 56 - main.count)
        var stream = Data("vids".utf8) + Data("MJPG".utf8) + Data(count: 12) + number(1) + number(fps) + Data(count: 4) + number(frames.count)
        stream += Data(count: 56 - stream.count)
        var format = number(40) + number(width) + number(height)
        format += Data(count: 40 - format.count)
        let header = list("hdrl", chunk("avih", main) + list("strl", chunk("strh", stream) + chunk("strf", format)))
        let movie = list("movi", frames.reduce(Data()) { $0 + chunk("00dc", $1) })
        let body = Data("AVI ".utf8) + header + movie
        return Data("RIFF".utf8) + number(body.count) + body
    }

    static func avi(frameCount: Int = 9, fps: Int = 16, width: Int = 64, height: Int = 48) -> Data {
        avi(frames: (0..<frameCount).map { frame(width: width, height: height, position: Double($0) / Double(max(1, frameCount - 1))) },
            fps: fps, width: width, height: height)
    }
}

@Suite struct ClipTests {
    @Test func readsTheFramesOfTheEnginesFile() throws {
        let frames = (0..<5).map { ClipFixture.frame(position: Double($0) / 4) }
        let read = try #require(MotionJPEG.frames(inAVI: ClipFixture.avi(frames: frames, fps: 24)))
        #expect(read.jpegs == frames)
        #expect(read.fps == 24)
        // A frame with an odd number of bytes is padded in the file, and comes back without the padding.
        let odd = frames.map { $0.count % 2 == 0 ? $0 + Data([0xD9]) : $0 }
        #expect(MotionJPEG.frames(inAVI: ClipFixture.avi(frames: odd, fps: 16))?.jpegs == odd)
    }

    @Test func turnsDownWhatIsNotAClip() {
        #expect(MotionJPEG.frames(inAVI: Data()) == nil)
        #expect(MotionJPEG.frames(inAVI: Data("RIFF\u{4}\u{0}\u{0}\u{0}WAVE".utf8)) == nil)
        #expect(MotionJPEG.frames(inAVI: ClipFixture.avi(frames: [], fps: 16)) == nil)
        // A file that was cut short gives what frames are whole, and never reads past its end.
        let whole = ClipFixture.avi(frameCount: 6)
        let cut = whole.prefix(whole.count - 200)
        #expect((MotionJPEG.frames(inAVI: Data(cut))?.jpegs.count ?? 0) < 6)
        var lying = whole
        lying.replaceSubrange(4..<8, with: [0xFF, 0xFF, 0xFF, 0x7F])
        #expect(MotionJPEG.frames(inAVI: lying)?.jpegs.count == 6)
    }

    @Test func makesAVideoFileThatPlays() async throws {
        let clip = try await Clip.make(fromAVI: ClipFixture.avi(frameCount: 9, fps: 16))
        #expect(clip.frameCount == 9)
        #expect(clip.fps == 16)
        #expect((clip.width, clip.height) == (64, 48))
        #expect(abs(clip.seconds - 9.0 / 16) < 0.001)

        // The file is an MP4 that the system's own player reads: one video track of the right size and length.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("clip-test-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        try clip.mp4.write(to: file)
        let asset = AVURLAsset(url: file)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let size = try await track.load(.naturalSize)
        #expect(size == CGSize(width: 64, height: 48))
        let seconds = try await asset.load(.duration).seconds
        #expect(abs(seconds - 9.0 / 16) < 0.07)
        #expect(String(decoding: clip.mp4.prefix(12).dropFirst(4), as: UTF8.self).hasPrefix("ftyp"))

        // The first and last frames are kept as pictures, and they are the two ends: one blue, one red.
        func color(_ png: Data) throws -> (red: Int, blue: Int) {
            let image = try #require(CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return (Int(pixel[0]), Int(pixel[2]))
        }
        let first = try color(clip.poster), last = try color(clip.lastFrame)
        #expect(first.blue > 200 && first.red < 60)
        #expect(last.red > 200 && last.blue < 60)
    }

    @Test func aClipThatCannotBeReadIsAnError() async {
        await #expect(throws: EngineError.self) { _ = try await Clip.make(fromAVI: Data("not a clip".utf8)) }
        let broken = ClipFixture.avi(frames: [Data("not a picture".utf8)], fps: 16)
        await #expect(throws: EngineError.self) { _ = try await Clip.make(fromAVI: broken) }
    }

    @Test func clipsHaveOneFrameMoreThanAMultipleOfFour() {
        #expect(ClipLength.frames(seconds: 2, fps: 16) == 33)
        #expect(ClipLength.frames(seconds: 3, fps: 16) == 49)
        #expect(ClipLength.frames(seconds: 5, fps: 16) == 81)
        #expect(ClipLength.frames(seconds: 2, fps: 24) == 49)
        #expect(ClipLength.frames(seconds: 5, fps: 24) == 121)
        #expect(ClipLength.heldFrames(of: 81) == 21)
        #expect(ClipLength.heldFrames(of: 1) == 1)
        #expect(ClipLength.choices.contains(ClipLength.usual))
    }
}

/// Tensor names and sizes as the small Wan models have them.
private enum WanLayout {
    static let names = [
        "blocks.0.self_attn.q.weight", "blocks.0.cross_attn.k.weight", "blocks.29.ffn.2.weight", "time_embedding.0.weight", "time_projection.1.weight",
        "text_embedding.0.weight", "text_embedding.2.weight", "patch_embedding.weight", "patch_embedding.bias", "head.head.weight", "head.modulation",
    ]

    /// `width` is how wide the model's own layers are, `into` how many numbers stand for a patch of a frame going in.
    static func shapes(width: Int, into: Int, flattened: Bool = false) -> [String: [Int]] {
        [
            "text_embedding.0.weight": [width, 4096],
            "head.head.weight": [into * 4, width],
            // A GGUF file stores the first layer with its last sizes run together.
            "patch_embedding.weight": flattened ? [2, 2, 1, width * into] : [width, into, 1, 2, 2],
        ]
    }

    static let fiveB = shapes(width: 3072, into: 48)
}

@Suite struct VideoModelTests {
    private func spec(_ family: ImageFamily, fewStep: Bool = false, gigabytes: Double = 5.4) -> ImageModelSpec {
        ImageModelSpec(bytes: Int64(gigabytes * 1_000_000_000), family: family, isFewStep: fewStep)
    }

    @Test func knowsTheFiveBModelByItsSizes() {
        #expect(CheckpointContents.classify(tensorNames: WanLayout.names, shapes: WanLayout.fiveB).family == .wan22)
        #expect(CheckpointContents.classify(tensorNames: WanLayout.names, shapes: WanLayout.shapes(width: 3072, into: 48, flattened: true)).family == .wan22)
        // Some files keep the network under a prefix.
        let prefixed = WanLayout.names.map { "model.diffusion_model." + $0 }
        let moved = Dictionary(uniqueKeysWithValues: WanLayout.fiveB.map { ("model.diffusion_model." + $0.key, $0.value) })
        #expect(CheckpointContents.classify(tensorNames: prefixed, shapes: moved).family == .wan22)

        // Only the network: the prompt reader and the decoder are shared parts.
        let contents = CheckpointContents.classify(tensorNames: WanLayout.names, shapes: WanLayout.fiveB)
        #expect(contents.hasPictureModel && !contents.hasPromptReader && !contents.hasPixelDecoder)
        #expect(contents.isRunnable)
    }

    @Test func otherVideoModelsAreNotTakenForOnesThatRun() {
        // The 14B models: wider, and the ones that begin with a picture take more in. And the small model of Wan 2.1.
        for (width, into) in [(5120, 16), (5120, 36), (1536, 36), (3072, 16), (1536, 16)] {
            #expect(CheckpointContents.classify(tensorNames: WanLayout.names, shapes: WanLayout.shapes(width: width, into: into)).family == nil, "\(width) \(into)")
        }
        // Models with layers for a picture to copy, a pose to follow or a voice to match.
        for extra in ["vace_blocks.0.after_proj.weight", "img_emb.proj.1.weight", "control_adapter.conv.weight", "ref_conv.weight", "audio_injector.injector.0.q.weight"] {
            #expect(CheckpointContents.classify(tensorNames: WanLayout.names + [extra], shapes: WanLayout.fiveB).family == nil, "\(extra)")
        }
        // Without the sizes, nothing says which one it is.
        #expect(CheckpointContents.classify(tensorNames: WanLayout.names).family == nil)
        // One file with every part in it is not how the app loads these.
        #expect(CheckpointContents.classify(tensorNames: WanLayout.names + ["vae.decoder.conv1.weight"], shapes: WanLayout.fiveB).family == nil)
    }

    @Test func onlyTheModelThatFinishesInThreeStepsIsOffered() throws {
        let contents = CheckpointContents.classify(tensorNames: WanLayout.names, shapes: WanLayout.fiveB)
        let fast = try #require(ImageModelSpec(contents: contents, name: "FastWan2.2-TI2V-5B-q8_0.gguf", bytes: 5_412_844_128))
        #expect(fast.family == .wan22 && fast.isFewStep)
        #expect(fast.precision == "Q8_0")
        // The model it was made from holds the same layers. Its clips came out washed out, many times slower.
        #expect(ImageModelSpec(contents: contents, name: "Wan2.2-TI2V-5B-Q4_K_M.gguf", bytes: 3_433_116_000) == nil)
        #expect(ImageModelSpec(contents: contents, name: "wan2.2_ti2v_5B_fp16.safetensors", bytes: 9_990_000_000) == nil)
        // The file and the parts it shares are counted together.
        #expect(fast.loadedBytes == 5_412_844_128 + 4_145_878_880 + 22_848_048)
    }

    @Test func aQuantizedFileIsNamedForMostOfItsNumbersNotMostOfItsTensors() throws {
        // Three small tensors kept whole, and one large one that is not.
        var data = Data()
        func raw<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func tensor(_ name: String, _ shape: [UInt64], type: UInt32) {
            raw(UInt64(name.utf8.count)); data.append(contentsOf: name.utf8)
            raw(UInt32(shape.count)); shape.forEach { raw($0) }
            raw(type); raw(UInt64(0))
        }
        raw(UInt32(0x4655_4747)); raw(UInt32(3)); raw(UInt64(4)); raw(UInt64(0))
        tensor("blocks.0.self_attn.q.bias", [3072], type: 1)
        tensor("blocks.0.norm3.weight", [3072], type: 1)
        tensor("head.head.bias", [192], type: 1)
        tensor("blocks.0.self_attn.q.weight", [3072, 3072], type: 12)
        let meta = try #require(GGUFMetadata.parse(data, readsTensors: true))
        #expect(meta.hasAllTensorNames)
        #expect(GGUFTensorType.dominant(in: meta.tensorTypes) == "Q4_K")
    }

    @Test func theSharedPartsAreTheOnesThatWereTried() {
        #expect(ImageFamily.wan22.companions == [.umt5, .wan22Decoder])
        // The small decoder goes in as one, and nothing is given as the full decoder: that one was too slow to use.
        let arguments = ImageModelFiles(model: URL(fileURLWithPath: "/m/FastWan.gguf"), family: .wan22).arguments
        #expect(arguments.prefix(2) == ["--diffusion-model", "/m/FastWan.gguf"])
        #expect(arguments.contains("--t5xxl"))
        #expect(arguments.firstIndex(of: "--tae").map { arguments[$0 + 1].hasSuffix("taew2_2.safetensors") } == true)
        #expect(!arguments.contains("--vae"))
        let hub = HuggingFaceRepository(config: RepositoryConfig(name: "Hub", kind: .huggingFace, location: "https://hub.example"))
        #expect(hub.url(for: .wan22Decoder)?.absoluteString
            == "https://hub.example/lightx2v/Autoencoders/resolve/043793f3b3a2ea8db7d0ed8b5a0e8134436d529b/taew2_2.safetensors?download=true")
    }

    @Test func theModelGetsTheSettingsItWasMadeFor() {
        let fast = ImageRecipe.suggested(for: spec(.wan22, fewStep: true), name: "FastWan2.2-TI2V-5B-q8_0.gguf")
        #expect(fast.steps == 3 && fast.guidance == 1 && fast.sampler == "lcm")
        #expect(fast.sigmas == [1, 0.757, 0.522, 0])
        #expect(fast.guidanceKind == .fixed)
        // No model that makes pictures is given noise levels of its own.
        #expect(ImageRecipe.suggested(for: spec(.zImage, fewStep: true), name: "z-image-turbo.gguf").sigmas == nil)

        // The trained noise levels go with the model's own number of steps, and with no other.
        var settings = ImageSettings()
        settings.seed = 4
        var request = ImageRequest(prompt: "a fox", settings: settings, recipe: fast, size: ImageShape.wide.size(for: .wan22))
        #expect(request.sigmas == fast.sigmas && request.steps == 3 && request.guidance == 1)
        settings.steps = 6
        settings.guidance = 5
        request = ImageRequest(prompt: "a fox", settings: settings, recipe: fast, size: ImageShape.wide.size(for: .wan22))
        #expect(request.sigmas == nil && request.steps == 6)
        // It was taught to do without guidance, so a number set for another model does not reach it.
        #expect(request.guidance == 1)
    }

    @Test func clipsComeInSizesTheModelsTake() {
        for family in ImageFamily.allCases where family.makesVideo {
            for shape in ImageShape.allCases {
                let size = shape.size(for: family)
                #expect(size.width % 32 == 0 && size.height % 32 == 0)
                #expect(size == shape.size(for: spec(family)))
                // Each shape is still the nearest to its own size, which is how a clip that begins with one keeps its shape.
                #expect(ImageShape.nearest(toWidth: size.width, height: size.height) == shape)
            }
        }
        #expect(ImageShape.wide.size(for: .wan22) == (832, 480))
        #expect(ImageShape.tall.size(for: .wan22) == (480, 832))
        #expect(ImageShape.square.size(for: .sdxl) == (1024, 1024))
    }

    @Test func aClipIsAskedForAtTheModelsOwnRate() {
        var request = ImageRequest(prompt: "x", width: 832, height: 480, steps: 3, guidance: 1, seed: 1)
        #expect(!request.isClip && request.clipSeconds == nil)
        #expect(request.workload == request.megapixels)
        request.setClip(seconds: 3, family: .sdxl)
        #expect(!request.isClip)
        request.setClip(seconds: 3, family: .wan22)
        #expect(request.frames == 73 && request.fps == 24)
        #expect(abs((request.clipSeconds ?? 0) - 3) < 0.05)
        // The model holds one frame in four, and the first.
        #expect(abs(request.workload - 0.39936 * 19) < 0.001)
        request.setClip(seconds: 5, family: .wan22)
        #expect(request.frames == 121 && request.fps == 24)

        // Kept with the clip, and read back. A picture saved before there were clips has neither.
        let kept = try? JSONDecoder().decode(ImageRequest.self, from: JSONEncoder().encode(request))
        #expect(kept == request)
        let old = try? JSONDecoder().decode(ImageRequest.self, from: Data(#"{"prompt":"x","width":512,"height":512,"steps":20,"guidance":7,"seed":1}"#.utf8))
        #expect(old?.isClip == false)
    }
}

@Suite struct ClipRequestTests {
    private var request: ImageRequest {
        var request = ImageRequest(prompt: "a fox runs", negativePrompt: "blur", width: 832, height: 480, steps: 3, guidance: 1, seed: 9, sampler: "lcm")
        request.sigmas = [1, 0.757, 0.522, 0]
        request.setClip(seconds: 2, family: .wan22)
        return request
    }

    private func body(_ request: ImageRequest, basisPNG: Data? = nil, previews: Bool = true) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: ImageClient.submissionBody(request, basisPNG: basisPNG, previews: previews)) as? [String: Any])
    }

    @Test func asksTheEngineForAClip() throws {
        let body = try body(request)
        #expect(body["prompt"] as? String == "a fox runs")
        #expect(body["negative_prompt"] as? String == "blur")
        #expect(body["video_frames"] as? Int == 49)
        #expect(body["fps"] as? Int == 24)
        #expect(body["width"] as? Int == 832 && body["height"] as? Int == 480)
        #expect(body["seed"] as? Int == 9)
        #expect(body["preview"] as? String == "proj")
        // Frames to make the video from, and not the engine's own video file.
        #expect(body["output_format"] as? String == "avi")
        #expect(body["output_compression"] as? Int == 100)
        // What only a picture's request has.
        #expect(body["batch_count"] == nil && body["embed_image_metadata"] == nil && body["lora"] == nil && body["init_image"] == nil)
        let sampling = try #require(body["sample_params"] as? [String: Any])
        #expect(sampling["sample_steps"] as? Int == 3)
        #expect(sampling["sample_method"] as? String == "lcm")
        #expect(sampling["custom_sigmas"] as? [Double] == [1, 0.757, 0.522, 0])
        #expect((sampling["guidance"] as? [String: Any])?["txt_cfg"] as? Double == 1)
    }

    @Test func aClipBeginsWithThePictureItIsGiven() throws {
        var request = request
        request.basis = ImageBasis(pictureID: UUID(), use: .begin)
        let picture = Data("a picture".utf8)
        let body = try body(request, basisPNG: picture)
        #expect(body["init_image"] as? String == picture.base64EncodedString())
        #expect(body["strength"] == nil && body["ref_images"] == nil)
        #expect(throws: EngineError.self) { try ImageClient.submissionBody(request, basisPNG: nil, previews: false) }
        // The other uses are for pictures, and beginning with one is for clips.
        for use in ImageBasis.Use.forPictures {
            request.basis = ImageBasis(pictureID: UUID(), use: use)
            #expect(throws: EngineError.self) { try ImageClient.submissionBody(request, basisPNG: picture, previews: false) }
        }
        var still = ImageRequest(prompt: "x", width: 512, height: 512, steps: 20, guidance: 7, seed: 1)
        still.basis = ImageBasis(pictureID: UUID(), use: .begin)
        #expect(throws: EngineError.self) { try ImageClient.submissionBody(still, basisPNG: picture, previews: false) }
    }

    @Test func aPictureOnlyHasNoiseLevelsWhenItsModelHasThem() throws {
        var still = ImageRequest(prompt: "x", width: 512, height: 512, steps: 20, guidance: 7, seed: 1)
        #expect((try body(still)["sample_params"] as? [String: Any])?["custom_sigmas"] == nil)
        still.sigmas = []
        #expect((try body(still)["sample_params"] as? [String: Any])?["custom_sigmas"] == nil)
    }

    @Test func readsTheEnginesAnswerForAClip() throws {
        let file = Data("frames".utf8).base64EncodedString()
        let done = try ImageClient.status(from: Data("""
        {"id":"j","kind":"vid_gen","status":"completed","progress":{"stage":"encoding","detail":"video","elapsed_ms":50783},
         "result":{"b64_json":"\(file)","fps":24,"frame_count":49,"mime_type":"video/x-msvideo"}}
        """.utf8))
        #expect(done.outcome == .completed(Data("frames".utf8)))
        let decoding = try ImageClient.status(from: Data(#"{"id":"j","status":"generating","progress":{"stage":"vae_decode"}}"#.utf8))
        #expect(decoding.outcome == .running)
        #expect(decoding.progress == ImageProgress(stage: .finishing))
        #expect(decoding.progress?.label(isClip: true) == "Turning the clip into frames…")
        #expect(decoding.progress?.label(isClip: false) == decoding.progress?.label)
        let drawing = try ImageClient.status(from: Data(#"{"id":"j","status":"generating","progress":{"stage":"sampling","completed":1,"total":3,"stage_elapsed_ms":12770}}"#.utf8))
        #expect(drawing.progress == ImageProgress(stage: .drawing(step: 2, of: 3)))
        #expect(drawing.drawingSeconds == 12.77)
    }
}

@Suite struct ClipStoreTests {
    private func clipRequest(_ prompt: String = "a fox runs through snow") -> ImageRequest {
        var request = ImageRequest(prompt: prompt, width: 64, height: 48, steps: 3, guidance: 1, seed: 1)
        request.setClip(seconds: 2, family: .wan22)
        return request
    }

    @Test func aClipIsKeptWithItsFirstAndLastFrames() async throws {
        let clip = try await Clip.make(fromAVI: ClipFixture.avi(frameCount: 9, fps: 16))
        let kept = GeneratedImage(request: clipRequest(), modelName: "FastWan", modelPath: "/m/FastWan.gguf", seconds: 51)
        try ImageStore.save(kept, clip: clip)
        defer { ImageStore.delete(kept.id) }

        let loaded = try #require(ImageStore.loadAll().first { $0.id == kept.id })
        #expect(loaded.isClip)
        #expect(loaded.clipURL?.pathExtension == "mp4")
        #expect(loaded.mainFileURL == loaded.clipURL)
        #expect(try Data(contentsOf: loaded.mainFileURL) == clip.mp4)
        // The first frame stands for it wherever a picture is shown; the last is where the next clip carries on.
        #expect(try Data(contentsOf: loaded.fileURL) == clip.poster)
        #expect(try Data(contentsOf: loaded.startingFileURL) == clip.lastFrame)
        #expect(loaded.startingFileURL != loaded.fileURL)
        #expect(loaded.suggestedFileName == "a fox runs through snow.mp4")
        #expect(GeneratedImage(request: clipRequest("!!!"), modelName: "m", modelPath: "/m").suggestedFileName == "Clip.mp4")

        // A picture has one file, which is also what the next one starts from.
        let picture = GeneratedImage(request: ImageRequest(prompt: "a fox", width: 64, height: 64, steps: 4, guidance: 1, seed: 1), modelName: "m", modelPath: "/m")
        #expect(!picture.isClip && picture.clipURL == nil && picture.lastFrameURL == nil)
        #expect(picture.mainFileURL == picture.fileURL && picture.startingFileURL == picture.fileURL)

        // A copy for the user's own folder is the video.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clip-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = try ImageStore.export(loaded, data: clip.mp4, to: folder)
        #expect(copy.lastPathComponent == "a fox runs through snow.mp4")
        #expect(try ImageStore.export(loaded, data: clip.mp4, to: folder).lastPathComponent == "a fox runs through snow 2.mp4")

        // Nothing of it is left behind.
        let files = [loaded.fileURL, loaded.mainFileURL, loaded.startingFileURL]
        ImageStore.delete(kept.id)
        #expect(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        #expect(!ImageStore.loadAll().contains { $0.id == kept.id })
    }

    @Test func aClipWithoutItsVideoIsNotShown() async throws {
        let clip = try await Clip.make(fromAVI: ClipFixture.avi(frameCount: 5, fps: 16))
        let kept = GeneratedImage(request: clipRequest(), modelName: "FastWan", modelPath: "/m/FastWan.gguf")
        try ImageStore.save(kept, clip: clip)
        defer { ImageStore.delete(kept.id) }
        try FileManager.default.removeItem(at: try #require(kept.clipURL))
        #expect(!ImageStore.loadAll().contains { $0.id == kept.id })
    }

    @Test func theVideoFileSaysNothingOfThePromptOrTheModel() async throws {
        // The engine writes both into its own file. Only the frames are taken from it.
        func chunk(_ id: String, _ body: Data) -> Data { Data(id.utf8) + withUnsafeBytes(of: UInt32(body.count).littleEndian) { Data($0) } + body }
        var avi = ClipFixture.avi(frameCount: 5, fps: 16)
        let note = chunk("LIST", Data("INFO".utf8) + chunk("ICMT", Data("a secret prompt, /Users/someone/Models/FastWan.gguf".utf8)))
        avi += note
        avi.replaceSubrange(4..<8, with: withUnsafeBytes(of: UInt32(avi.count - 8).littleEndian) { Data($0) })
        let clip = try await Clip.make(fromAVI: avi)
        #expect(clip.frameCount == 5)
        for file in [clip.mp4, clip.poster, clip.lastFrame] {
            #expect(file.range(of: Data("secret prompt".utf8)) == nil)
            #expect(file.range(of: Data("/Users/someone".utf8)) == nil)
        }
    }
}

@Suite struct ClipEstimateTests {
    private let m3Pro = HardwareProfile(chipName: "Apple M3 Pro", isAppleSilicon: true, totalMemoryBytes: 36 << 30,
                                        performanceCores: 6, efficiencyCores: 6, gpuCores: 18, gpuWorkingSetBytes: 28 << 30)
    private let small = HardwareProfile(chipName: "Apple M2", isAppleSilicon: true, totalMemoryBytes: 8 << 30,
                                        performanceCores: 4, efficiencyCores: 4, gpuCores: 8, gpuWorkingSetBytes: 5 << 30)
    private let fast = ImageModelSpec(bytes: 5_412_844_128, family: .wan22, isFewStep: true)

    private func request(seconds: Int, steps: Int = 3) -> ImageRequest {
        var request = ImageRequest(prompt: "x", width: 832, height: 480, steps: steps, guidance: 1, seed: 1)
        request.setClip(seconds: seconds, family: .wan22)
        return request
    }

    @Test func aClipNeedsAboutWhatWasMeasured() {
        let estimator = ImageEstimator(hardware: m3Pro)
        // Measured: about 11 GiB at two and three seconds, about 12 GiB at five. The estimate sits at or a little above.
        let two = estimator.estimate(fast, megapixels: request(seconds: 2).workload).memoryBytes
        let five = estimator.estimate(fast, megapixels: request(seconds: 5).workload).memoryBytes
        #expect((11_500_000_000...13_500_000_000).contains(two))
        #expect((12_800_000_000...15_500_000_000).contains(five))
        #expect(five > two)
        // With no clip named, a model is rated for one of the usual length.
        #expect(estimator.estimate(fast).memoryBytes == estimator.estimate(fast, megapixels: request(seconds: ClipLength.usual).workload).memoryBytes)
        #expect(estimator.estimate(fast).fit == .comfortable)
        #expect(ImageEstimator(hardware: small).estimate(fast).fit == .tooLarge)
    }

    @Test func aLongerClipIsExpectedToTakeMoreThanItsShareLonger() {
        var timings = ImageTimings()
        let two = request(seconds: 2)
        #expect(timings.expectedSeconds(modelPath: "/fast.gguf", spec: fast, request: two) == nil)
        // As measured: 13 seconds a step for two seconds of clip, and 12 more for everything else.
        timings.record(modelPath: "/fast.gguf", family: .wan22, request: two, result: ImageResult(png: Data(), seconds: 51, drawingSeconds: 39), wasAlreadyLoaded: true)
        let again = try? #require(timings.expectedSeconds(modelPath: "/fast.gguf", spec: fast, request: two))
        #expect(abs((again ?? 0) - 51) < 0.5)
        // Three seconds took 84 and five took 177.
        let three = timings.expectedSeconds(modelPath: "/fast.gguf", spec: fast, request: request(seconds: 3)) ?? 0
        let five = timings.expectedSeconds(modelPath: "/fast.gguf", spec: fast, request: request(seconds: 5)) ?? 0
        #expect((70...100).contains(three))
        #expect((140...200).contains(five))
        // A clip is not what a picture of the same model's family would be timed by, and the other way about.
        #expect(timings.expectedSeconds(modelPath: "/other.gguf", spec: ImageModelSpec(bytes: 1, family: .sdxl), request: two) == nil)
    }
}

@Suite struct ClipUseTests {
    @Test func aModelThatMakesClipsBeginsThemWithThePicture() {
        let picture = UUID()
        for use in ImageBasis.Use.allCases {
            #expect(ImageBasis(pictureID: picture, use: use).resolved(for: .wan22).use == .begin)
        }
        // A clip's settings put back for a model that makes pictures: the nearest thing that model can do.
        let begun = ImageBasis(pictureID: picture, use: .begin)
        #expect(begun.resolved(for: .sdxl).use == .redraw)
        #expect(begun.resolved(for: .flux1Kontext).use == .keep)
        #expect(begun.resolved(for: .qwenImageEdit).use == .keep)
        #expect(!ImageBasis.Use.forPictures.contains(.begin))
        #expect(!begun.summary.isEmpty)

        for family in ImageFamily.allCases {
            #expect(family.makesVideo == (family.clipRate != nil))
            #expect(family.makesVideo == (family.usualClipWorkload != nil))
            #expect(family.product == (family.makesVideo ? "clip" : "picture"))
            if family.makesVideo {
                #expect(!family.keepsPersonAndScene && !family.needsStartingPicture && !family.hasAddOns)
                #expect(family.baseModelIDs.isEmpty)
            }
        }
    }

    @Test func modelsThatMakeClipsAreListedOnTheirOwn() {
        #expect(ImageFamily.allCases.filter(ImageModelPurpose.filming.suits) == [.wan22])
        #expect(!ImageModelPurpose.drawing.suits(ImageFamily.wan22) && !ImageModelPurpose.changing.suits(ImageFamily.wan22))
        #expect(ImageModelPurpose.filming.suits(ModelTask.textToVideo) && ImageModelPurpose.filming.suits(ModelTask.imageToVideo))
        #expect(!ImageModelPurpose.filming.suits(ModelTask.textToImage))
        #expect(ModelTask.textToVideo.use == .video)
        // A workflow's picture steps are for pictures.
        for kind in [WorkflowStep.Kind.makePicture, .changePicture] {
            #expect(!WorkflowStep(kind: kind).suits(ImageFamily.wan22))
        }
    }

    @Test func theHubsListingsNameTheModelThatIsOffered() {
        typealias Hub = HuggingFaceRepository
        // As the hub files the repacked FastWan models, and as the most used one is named, which says nothing else of itself.
        let fast = Hub.family(fromBaseModels: ["gguf", "base_model:quantized:FastVideo/FastWan2.2-TI2V-5B-FullAttn-Diffusers"])
        #expect(fast?.family == .wan22 && fast?.label == "FastWan 2.2")
        #expect(Hub.videoFamily(named: "Green-Sky/FastWan2.2-TI2V-5B-FullAttn-GGUF")?.family == .wan22)
        // The model it was made from, and the others, are not.
        for base in ["Wan-AI/Wan2.2-TI2V-5B", "Wan-AI/Wan2.2-I2V-A14B", "Wan-AI/Wan2.1-T2V-14B", "Wan-AI/Wan2.1-T2V-1.3B"] {
            #expect(Hub.family(fromBaseModels: ["base_model:quantized:" + base]) == nil, "\(base)")
        }
        for name in ["QuantStack/Wan2.2-TI2V-5B-GGUF", "someone/Wan2.1-T2V-1.3B-gguf", "someone/Wan2.2-T2V-A14B-GGUF", "someone/FastWan2.1-T2V-1.3B",
                     "black-forest-labs/FLUX.1-schnell"] {
            #expect(Hub.videoFamily(named: name) == nil, "\(name)")
        }
    }
}

@Suite struct ClipServingTests {
    @Test func readsWhichBytesAPhoneAsksFor() {
        #expect(WebResponse.range("bytes=0-1", of: 100) == 0..<2)
        #expect(WebResponse.range("bytes=10-", of: 100) == 10..<100)
        #expect(WebResponse.range("bytes=-10", of: 100) == 90..<100)
        #expect(WebResponse.range("bytes=-500", of: 100) == 0..<100)
        #expect(WebResponse.range("bytes=90-500", of: 100) == 90..<100)
        #expect(WebResponse.range(" bytes=5-5 ", of: 100) == 5..<6)
        for refused in ["bytes=100-", "bytes=7-3", "bytes=-0", "bytes=-", "bytes=", "items=0-1", "bytes=0-1,5-6", "bytes=a-b", "bytes=-1-2", "bytes=0x1-2",
                        "bytes=99999999999999999999-", "0-1"] {
            #expect(WebResponse.range(refused, of: 100) == nil, "\(refused)")
        }
        #expect(WebResponse.range("bytes=0-", of: 0) == nil)
    }

    @Test func givesAPartOfAFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("clip-serve-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = Data((0..<200).map { UInt8($0) })
        try bytes.write(to: file)

        let whole = try #require(WebResponse.keptFile(file, type: "video/mp4", range: nil))
        #expect(whole.status == 200 && whole.body == bytes)
        #expect(whole.headers["Accept-Ranges"] == "bytes" && whole.headers["Content-Type"] == "video/mp4")
        #expect(whole.headers["Content-Range"] == nil)

        // What a phone's player asks first, before it plays anything.
        let first = try #require(WebResponse.keptFile(file, type: "video/mp4", range: "bytes=0-1"))
        #expect(first.status == 206 && first.body == bytes.prefix(2))
        #expect(first.headers["Content-Range"] == "bytes 0-1/200")
        let rest = try #require(WebResponse.keptFile(file, type: "video/mp4", range: "bytes=150-"))
        #expect(rest.status == 206 && rest.body == bytes.suffix(50))
        #expect(rest.headers["Content-Range"] == "bytes 150-199/200")
        #expect(String(decoding: rest.serialized().prefix(40), as: UTF8.self).hasPrefix("HTTP/1.1 206 Partial Content\r\n"))
        #expect(String(decoding: rest.serialized(), as: UTF8.self).contains("Content-Length: 50\r\n"))

        let beyond = try #require(WebResponse.keptFile(file, type: "video/mp4", range: "bytes=200-"))
        #expect(beyond.status == 416 && beyond.body.isEmpty)
        #expect(beyond.headers["Content-Range"] == "bytes */200")
        #expect(String(decoding: beyond.serialized().prefix(48), as: UTF8.self).hasPrefix("HTTP/1.1 416 Range Not Satisfiable\r\n"))

        #expect(WebResponse.keptFile(file.appendingPathExtension("gone"), type: "video/mp4", range: nil) == nil)
    }
}
