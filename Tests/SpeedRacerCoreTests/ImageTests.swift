import Foundation
import Testing
@testable import SpeedRacerCore

private let m3Pro = HardwareProfile(
    chipName: "Apple M3 Pro", isAppleSilicon: true, totalMemoryBytes: 36 << 30,
    performanceCores: 6, efficiencyCores: 6, gpuCores: 18, gpuWorkingSetBytes: 28 << 30)

/// Tensor names as the three kinds of single-file model lay them out.
private enum Layout {
    static let network = ["model.diffusion_model.input_blocks.0.0.weight", "model.diffusion_model.out.2.bias"]
    static let decoder = ["first_stage_model.decoder.conv_in.weight"]
    static let sd1 = network + decoder + ["cond_stage_model.transformer.text_model.embeddings.position_embedding.weight"]
    static let sd2 = network + decoder + ["cond_stage_model.model.ln_final.weight"]
    static let sdxl = network + decoder + [
        "conditioner.embedders.0.transformer.text_model.final_layer_norm.weight",
        "conditioner.embedders.1.model.ln_final.weight",
    ]
}

/// A safetensors file's start: the length of the JSON, then the JSON.
private func safetensors(_ names: [String], dtype: String = "F16", metadata: Bool = true, shapes: [String: [Int]] = [:]) -> Data {
    var object: [String: Any] = [:]
    for name in names { object[name] = ["dtype": dtype, "shape": shapes[name] ?? [4, 4], "data_offsets": [0, 32]] }
    if metadata { object["__metadata__"] = ["format": "pt"] }
    let json = try! JSONSerialization.data(withJSONObject: object)
    var data = Data()
    withUnsafeBytes(of: UInt64(json.count).littleEndian) { data.append(contentsOf: $0) }
    return data + json
}

/// A GGUF file's start with no keys, as the image engine's own converter writes one.
private func gguf(_ names: [String], type: UInt32 = 8, declared: UInt64? = nil, shapes: [String: [UInt64]] = [:]) -> Data {
    var data = Data()
    func raw<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    func text(_ value: String) { raw(UInt64(value.utf8.count)); data.append(contentsOf: value.utf8) }
    raw(UInt32(0x4655_4747))
    raw(UInt32(3))
    raw(declared ?? UInt64(names.count))
    raw(UInt64(0))
    for name in names {
        text(name)
        let shape = shapes[name] ?? [4, 4]
        raw(UInt32(shape.count))
        shape.forEach { raw($0) }
        raw(type)
        raw(UInt64(0))
    }
    return data
}

@Suite struct CheckpointTests {
    @Test func tellsTheFamiliesApart() {
        #expect(CheckpointContents.classify(tensorNames: Layout.sd1).family == .sd1)
        #expect(CheckpointContents.classify(tensorNames: Layout.sd2).family == .sd2)
        #expect(CheckpointContents.classify(tensorNames: Layout.sdxl).family == .sdxl)
        for names in [Layout.sd1, Layout.sd2, Layout.sdxl] {
            let contents = CheckpointContents.classify(tensorNames: names)
            #expect(contents.isComplete)
            #expect(contents.problem == nil)
        }
    }

    @Test func aPartOfAModelIsNotAWholeOne() {
        // What a repository's "unet" file holds: the picture model alone.
        let alone = CheckpointContents.classify(tensorNames: Layout.network)
        #expect(!alone.isComplete)
        #expect(alone.isImageModel)
        #expect(alone.problem?.contains("reads the prompt") == true)
        #expect(alone.problem?.contains("into pixels") == true)

        let decoder = CheckpointContents.classify(tensorNames: Layout.decoder)
        #expect(!decoder.isComplete)
        #expect(decoder.problem == "A part of an image model, not one that makes pictures by itself.")
        #expect(ImageModelSpec(contents: decoder, name: "vae.safetensors", bytes: 1) == nil)
    }

    @Test func aNewerFamilyIsRecognizedAsOneTheAppCannotRun() {
        // Newer families keep the same prefix for a different kind of network.
        let names = ["model.diffusion_model.double_blocks.0.img_attn.qkv.weight", "first_stage_model.decoder.conv_in.weight",
                     "cond_stage_model.transformer.text_model.final_layer_norm.weight"]
        let contents = CheckpointContents.classify(tensorNames: names)
        #expect(contents.family == nil)
        #expect(!contents.isComplete)
        #expect(contents.problem == "A kind of image model SpeedRacer does not run yet.")
    }

    /// The image engine's converter renames the prompt readers, so its files need other signs.
    @Test func readsTheLayoutOfConvertedFiles() throws {
        let words = "cond_stage_model.transformer.text_model.embeddings.token_embedding.weight"
        let converted = Layout.network + Layout.decoder + [words, "cond_stage_model.transformer.text_model.final_layer_norm.weight"]

        // GGUF lists a tensor's dimensions innermost first; safetensors the other way round.
        #expect(CheckpointContents.parse(gguf(converted, shapes: [words: [768, 49408]]))?.family == .sd1)
        #expect(CheckpointContents.parse(gguf(converted, shapes: [words: [1024, 49408]]))?.family == .sd2)
        #expect(CheckpointContents.parse(safetensors(converted, shapes: [words: [49408, 768]]))?.family == .sd1)
        #expect(CheckpointContents.parse(safetensors(converted, shapes: [words: [49408, 1024]]))?.family == .sd2)

        // A second reader under "1" is what makes it SDXL, whatever the first one's width.
        let larger = converted + ["cond_stage_model.1.transformer.text_model.final_layer_norm.weight"]
        let contents = try #require(CheckpointContents.parse(gguf(larger, shapes: [words: [768, 49408]])))
        #expect(contents.family == .sdxl)
        #expect(contents.isComplete)
    }

    @Test func tellsAVersionTwoModelInTheNewerLayoutFromTheRefiner() {
        let words = "conditioner.embedders.0.model.token_embedding.weight"
        let names = Layout.network + Layout.decoder + [words, "conditioner.embedders.0.model.ln_final.weight"]
        #expect(CheckpointContents.parse(safetensors(names, shapes: [words: [49408, 1024]]))?.family == .sd2)
        // SDXL's refiner: the same names, a wider reader, and no use without a picture to refine.
        let refiner = CheckpointContents.parse(safetensors(names, shapes: [words: [49408, 1280]]))
        #expect(refiner?.family == nil)
        #expect(refiner?.isComplete == false)
        #expect(refiner?.problem == "A kind of image model SpeedRacer does not run yet.")
    }

    @Test func theSecondVersionsLargerModelsDrawLargerPictures() throws {
        let contents = CheckpointContents.classify(tensorNames: Layout.sd2)
        func spec(_ name: String) throws -> ImageModelSpec { try #require(ImageModelSpec(contents: contents, name: name, bytes: 5_200_000_000)) }
        #expect(try spec("v2-1_768-ema-pruned.safetensors").nativeEdge == 768)
        #expect(try spec("stable-diffusion-v2-1-Q4_0.gguf").nativeEdge == 768)
        #expect(try spec("v2-1_512-ema-pruned.safetensors").nativeEdge == 512)
        #expect(try spec("stable-diffusion-2-1-base-Q8_0.gguf").nativeEdge == 512)
        #expect(try spec("sd_turbo.safetensors").nativeEdge == 512)
        #expect(ImageShape.square.size(for: try spec("v2-1_768-ema-pruned.safetensors")) == (768, 768))
        #expect(ImageShape.landscape.size(for: try spec("v2-1_768-ema-pruned.safetensors")) == (864, 672))
        // Other families go by the family alone.
        let first = CheckpointContents.classify(tensorNames: Layout.sd1)
        #expect(ImageModelSpec(contents: first, name: "dreamshaper_768.safetensors", bytes: 2_000_000_000)?.nativeEdge == 512)
        // Specs saved before this was recorded still load.
        let old = try JSONDecoder().decode(ImageModelSpec.self, from: Data(#"{"bytes":5,"family":"sd2","isFewStep":false}"#.utf8))
        #expect(old.nativeEdge == 512)
    }

    @Test func chatModelsAreNotImageModels() {
        let contents = CheckpointContents.classify(tensorNames: ["token_embd.weight", "blk.0.attn_q.weight", "output.weight"])
        #expect(!contents.isImageModel)
        #expect(contents.problem == "Not an image model SpeedRacer recognizes.")
    }

    @Test func readsSafetensors() throws {
        let contents = try #require(CheckpointContents.parse(safetensors(Layout.sdxl)))
        #expect(contents.family == .sdxl)
        #expect(contents.precision == "F16")
        // The metadata entry is not a tensor.
        #expect(SafetensorsHeader.parse(safetensors(Layout.sd1))?.names.contains("__metadata__") == false)
    }

    @Test func aCutOffSafetensorsHeaderIsNotGuessedAt() {
        let whole = safetensors(Layout.sd1)
        #expect(SafetensorsHeader.byteCount(whole) == whole.count)
        #expect(CheckpointContents.parse(whole.prefix(whole.count - 10)) == nil)
        for length in stride(from: 0, to: whole.count, by: 23) {
            _ = CheckpointContents.parse(Data(whole.prefix(length)))  // must never crash
        }
    }

    @Test func readsTheImageEnginesOwnGGUFFiles() throws {
        let contents = try #require(CheckpointContents.parse(gguf(Layout.sd1)))
        #expect(contents.family == .sd1)
        #expect(contents.precision == "Q8_0")
        #expect(contents.isComplete)
    }

    @Test func aCutOffGGUFIsReadOnlyWhenAskedTo() {
        // The file says it has more tensors than the data that was read lists.
        let cut = gguf(Layout.sd1, declared: 1000)
        #expect(CheckpointContents.parse(cut) == nil)
        #expect(CheckpointContents.parse(cut, acceptsPartial: true)?.family == .sd1)
        let whole = gguf(Layout.sdxl)
        for length in stride(from: 0, to: whole.count, by: 17) {
            _ = CheckpointContents.parse(Data(whole.prefix(length)), acceptsPartial: true)  // must never crash
        }
    }

    @Test func otherFilesAreRefused() {
        #expect(CheckpointContents.parse(Data("this is not a model file at all".utf8)) == nil)
        #expect(CheckpointContents.parse(Data()) == nil)
        #expect(SafetensorsHeader.byteCount(Data([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F, 0x7B])) == nil)
    }

    @Test func readsFilesFromDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("speedracer-checkpoint-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let model = folder.appendingPathComponent("model.safetensors")
        try (safetensors(Layout.sd2) + Data(count: 4096)).write(to: model)
        #expect(CheckpointContents.read(fileAt: model)?.family == .sd2)

        let converted = folder.appendingPathComponent("model-Q8_0.gguf")
        try (gguf(Layout.sd1) + Data(count: 4096)).write(to: converted)
        #expect(CheckpointContents.read(fileAt: converted)?.family == .sd1)

        let junk = folder.appendingPathComponent("junk.safetensors")
        try Data(repeating: 7, count: 4096).write(to: junk)
        #expect(CheckpointContents.read(fileAt: junk) == nil)

        let found = ImageLibrary.files(in: folder)
        #expect(Set(found.map(\.relativePath)) == ["model.safetensors", "model-Q8_0.gguf", "junk.safetensors"])
    }

    @Test func specsTakeTheirPrecisionFromTheNameFirst() throws {
        let contents = try #require(CheckpointContents.parse(gguf(Layout.sdxl, type: 12)))
        let named = try #require(ImageModelSpec(contents: contents, name: "dreamshaper-xl-lightning-Q5_K_M.gguf", bytes: 4_000_000_000))
        #expect(named.precision == "Q5_K_M")
        #expect(named.isFewStep)
        let plain = try #require(ImageModelSpec(contents: contents, name: "model.gguf", bytes: 4_000_000_000))
        #expect(plain.precision == "Q4_K")
        #expect(!plain.isFewStep)
        #expect(ImagePrecision.label("F16") == "Full quality, 16-bit")
        #expect(ImagePrecision.bits("f32") == 32)
        #expect(ImagePrecision.label(nil) == nil)
    }
}

@Suite struct ImageRecipeTests {
    private func spec(_ family: ImageFamily, fewStep: Bool = false) -> ImageModelSpec {
        ImageModelSpec(bytes: 2_000_000_000, family: family, isFewStep: fewStep)
    }

    @Test func ordinaryModelsGetOrdinarySettings() {
        #expect(ImageRecipe.suggested(for: spec(.sd1), name: "v1-5-pruned-emaonly.safetensors") == ImageRecipe(steps: 20, guidance: 7))
        #expect(ImageRecipe.suggested(for: spec(.sdxl), name: "sd_xl_base_1.0.safetensors") == ImageRecipe(steps: 25, guidance: 7))
    }

    @Test func fewStepModelsGetTheirOwn() {
        let turbo = ImageRecipe.suggested(for: spec(.sdxl, fewStep: true), name: "sd_xl_turbo_1.0_fp16.safetensors")
        #expect(turbo == ImageRecipe(steps: 4, guidance: 1, sampler: "euler_a"))
        let lightning = ImageRecipe.suggested(for: spec(.sdxl, fewStep: true), name: "DreamShaperXL_Lightning.safetensors")
        #expect(lightning == ImageRecipe(steps: 4, guidance: 1, sampler: "euler", scheduler: "sgm_uniform"))
        let consistency = ImageRecipe.suggested(for: spec(.sd1, fewStep: true), name: "LCM_Dreamshaper_v7.safetensors")
        #expect(consistency == ImageRecipe(steps: 6, guidance: 1.5, sampler: "lcm"))
    }

    @Test func theNameCanSayHowManySteps() {
        let eight = ImageRecipe.suggested(for: spec(.sdxl, fewStep: true), name: "sdxl_lightning_8step.safetensors")
        #expect(eight.steps == 8)
        let two = ImageRecipe.suggested(for: spec(.sdxl, fewStep: true), name: "Hyper-SDXL-2steps.safetensors")
        #expect(two.steps == 2)
        // A number that is not a believable step count is ignored.
        let many = ImageRecipe.suggested(for: spec(.sdxl, fewStep: true), name: "turbo-50steps-comparison.safetensors")
        #expect(many.steps == 4)
    }

    @Test func shapesKeepAboutTheSameNumberOfPixels() {
        for family in ImageFamily.allCases {
            let native = family.nativeEdge * family.nativeEdge
            for shape in ImageShape.allCases {
                let size = shape.size(for: family)
                #expect(size.width % 8 == 0 && size.height % 8 == 0)
                #expect(abs(Double(size.width * size.height) / Double(native) - 1) < 0.06)
            }
        }
        #expect(ImageShape.square.size(for: .sd1) == (512, 512))
        #expect(ImageShape.landscape.size(for: .sd1) == (576, 448))
        #expect(ImageShape.portrait.size(for: .sdxl) == (896, 1152))
        #expect(ImageShape.wide.size(for: .sdxl) == (1344, 768))
    }
}

@Suite struct ImageSettingsTests {
    @Test func settingsFromBeforeImagesExistedStillLoad() throws {
        let old = #"{"systemPrompt":"Be brief.","contextSize":8192}"#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        #expect(settings.images == ImageSettings())
        #expect(settings.systemPrompt == "Be brief.")
    }

    @Test func aPartialImagesEntryKeepsTheRestAtDefaults() throws {
        let settings = try JSONDecoder().decode(ImageSettings.self, from: Data(#"{"shape":"wide","seed":42}"#.utf8))
        #expect(settings.shape == .wide)
        #expect(settings.seed == 42)
        #expect(settings.idleMinutes == 5)
        #expect(settings.steps == nil)
    }

    @Test func settingsRoundTrip() throws {
        var settings = AppSettings()
        settings.images.selectedModelPath = "/models/a.gguf"
        settings.images.steps = 12
        settings.images.guidance = 4.5
        settings.images.negativePrompt = "blurry"
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.images == settings.images)
    }

    @Test func randomSeedsAreOnesTheEngineTakes() {
        for _ in 0..<200 { #expect(ImageSettings.seedRange.contains(ImageRequest.randomSeed())) }
    }
}

@Suite struct ImageClientTests {
    private let request = ImageRequest(prompt: "a lighthouse", negativePrompt: "fog", width: 576, height: 448, steps: 20,
                                       guidance: 7, seed: 11, sampler: "euler_a")

    private func status(_ json: String) throws -> ImageClient.JobStatus {
        try ImageClient.status(from: Data(json.utf8))
    }

    @Test func asksForWhatWasRequested() throws {
        let body = try #require(JSONSerialization.jsonObject(with: ImageClient.submissionBody(request, previews: true)) as? [String: Any])
        #expect(body["prompt"] as? String == "a lighthouse")
        #expect(body["negative_prompt"] as? String == "fog")
        #expect(body["width"] as? Int == 576)
        #expect(body["height"] as? Int == 448)
        #expect(body["seed"] as? Int == 11)
        #expect(body["batch_count"] as? Int == 1)
        #expect(body["preview"] as? String == "proj")
        let sampling = try #require(body["sample_params"] as? [String: Any])
        #expect(sampling["sample_steps"] as? Int == 20)
        #expect(sampling["sample_method"] as? String == "euler_a")
        #expect(sampling["scheduler"] == nil)
        #expect((sampling["guidance"] as? [String: Any])?["txt_cfg"] as? Double == 7)
    }

    @Test func picturesDoNotCarryThePromptOrTheModelsPath() throws {
        let body = try #require(JSONSerialization.jsonObject(with: ImageClient.submissionBody(request, previews: false)) as? [String: Any])
        #expect(body["embed_image_metadata"] as? Bool == false)
        #expect(body["preview"] as? String == "none")
    }

    @Test func readsProgressWhileDrawing() throws {
        let drawing = try status("""
        {"id":"job1","status":"generating","progress":{"stage":"sampling","completed":4,"total":20,"stage_elapsed_ms":2400,"elapsed_ms":3100},
         "preview":{"pass":0,"step":4,"total_steps":20,"b64_json":"aGVsbG8="}}
        """)
        #expect(drawing.outcome == .running)
        #expect(drawing.progress == ImageProgress(stage: .drawing(step: 5, of: 20)))
        #expect(drawing.drawingSeconds == 2.4)
        #expect(drawing.seconds == 3.1)
        #expect(drawing.preview == Data("hello".utf8))
        #expect(drawing.previewKey != nil)
        #expect(drawing.progress?.fraction == 0.25)
        #expect(drawing.progress?.label == "Step 5 of 20")
    }

    @Test func theLastStepDoesNotCountPastTheTotal() throws {
        let last = try status(#"{"id":"j","status":"generating","progress":{"stage":"sampling","completed":20,"total":20}}"#)
        #expect(last.progress == ImageProgress(stage: .drawing(step: 20, of: 20)))
    }

    @Test func readsTheOtherStages() throws {
        #expect(try status(#"{"id":"j","status":"queued","progress":{"stage":"waiting"}}"#).progress == ImageProgress(stage: .loading))
        #expect(try status(#"{"id":"j","status":"generating","progress":{"stage":"sampling"}}"#).progress == ImageProgress(stage: .loading))
        #expect(try status(#"{"id":"j","status":"generating","progress":{"stage":"conditioning"}}"#).progress == ImageProgress(stage: .readingPrompt))
        #expect(try status(#"{"id":"j","status":"generating","progress":{"stage":"vae_decode"}}"#).progress == ImageProgress(stage: .finishing))
        #expect(try status(#"{"id":"j","status":"queued"}"#).progress == nil)
        #expect(ImageProgress(stage: .loading).fraction == nil)
        #expect(ImageProgress(stage: .finishing).fraction == 1)
    }

    @Test func readsAFinishedPicture() throws {
        let done = try status(#"{"id":"j","status":"completed","progress":{"stage":"encoding","elapsed_ms":15250},"result":{"images":[{"b64_json":"cG5n"}]}}"#)
        #expect(done.outcome == .completed(Data("png".utf8)))
        #expect(done.seconds == 15.25)
    }

    @Test func aFinishedJobWithoutAPictureIsAnError() {
        #expect(throws: EngineError.self) { try status(#"{"id":"j","status":"completed","result":{"images":[]}}"#) }
        #expect(throws: EngineError.self) { try status(#"{"status":"completed"}"#) }
        #expect(throws: EngineError.self) { try status("<html>") }
    }

    @Test func readsFailuresAndCancellations() throws {
        let failed = try status(#"{"id":"j","status":"failed","error":{"code":"generation_failed","message":"bad sampler"}}"#)
        #expect(failed.outcome == .failed("The image engine could not make the picture: bad sampler"))
        let memory = try status(#"{"id":"j","status":"failed","error":{"message":"ggml_metal: failed to allocate buffer"}}"#)
        guard case .failed(let message) = memory.outcome else {
            Issue.record("expected a failure")
            return
        }
        #expect(message.hasPrefix("The image engine ran out of memory. Try a smaller picture"))
        #expect(try status(#"{"id":"j","status":"cancelled"}"#).outcome == .cancelled)
    }
}

@Suite struct ImageEstimatorTests {
    let estimator = ImageEstimator(hardware: m3Pro)

    private func spec(_ gigabytes: Double, _ family: ImageFamily = .sdxl, precision: String? = nil) -> ImageModelSpec {
        ImageModelSpec(bytes: Int64(gigabytes * 1e9), family: family, precision: precision)
    }

    @Test func aSmallModelFitsWithRoom() {
        // Measured: a 1.76 GB Stable Diffusion 1.5 file peaked at 2.1 GB while drawing 512 x 512.
        let estimate = estimator.estimate(spec(1.76, .sd1))
        #expect(estimate.fit == .comfortable)
        #expect((2.0e9...2.5e9).contains(Double(estimate.memoryBytes)))
        #expect(estimate.explanation.contains("plenty of room"))
    }

    @Test func matchesWhatTheEngineWasMeasuredToUse() {
        // Peak footprints on an M3 Pro: 5.4 GB for a 3.94 GB SDXL file at 1024 x 1024,
        // and 2.5 GB for a 2.19 GB Stable Diffusion 2 file at 768 x 768.
        let large = estimator.estimate(spec(3.94, .sdxl))
        #expect((5.4e9...5.8e9).contains(Double(large.memoryBytes)))
        let second = estimator.estimate(ImageModelSpec(bytes: 2_190_000_000, family: .sd2, edge: 768))
        #expect((2.5e9...2.8e9).contains(Double(second.memoryBytes)))
    }

    @Test func aBiggerPictureNeedsALittleMore() {
        let small = estimator.estimate(spec(1.76, .sd1), megapixels: 0.26)
        let large = estimator.estimate(spec(1.76, .sd1), megapixels: 1.05)
        #expect(large.memoryBytes > small.memoryBytes)
        #expect(large.memoryBytes - small.memoryBytes < 400_000_000)
    }

    @Test func ratesAgainstWhatTheMacCanGiveAModel() {
        let budget = Double(m3Pro.modelBudgetBytes) / 1e9
        #expect(estimator.estimate(spec(budget * 0.5)).fit == .comfortable)
        #expect(estimator.estimate(spec(budget * 0.92)).fit == .tight)
        let tooLarge = estimator.estimate(spec(budget * 1.1))
        #expect(tooLarge.fit == .tooLarge)
        #expect(!tooLarge.fits)
        #expect(tooLarge.explanation.hasPrefix("Needs about"))
    }

    @Test func recommendsFullQualityOverTheDoubleSizedFile() {
        // The same model at 32 bits is twice the download for no better pictures.
        let pick = estimator.recommend([
            (id: "f32", spec: spec(13.9, precision: "F32")), (id: "f16", spec: spec(6.9, precision: "F16")),
            (id: "q8", spec: spec(4.1, precision: "Q8_0")), (id: "q4", spec: spec(2.6, precision: "Q4_0")),
        ])
        #expect(pick == "f16")
    }

    @Test func recommendsASmallerVersionOnASmallerMac() {
        var small = m3Pro
        small.totalMemoryBytes = 8 << 30
        small.gpuWorkingSetBytes = 5 << 30
        let pick = ImageEstimator(hardware: small).recommend([
            (id: "f16", spec: spec(6.9, precision: "F16")), (id: "q8", spec: spec(4.1, precision: "Q8_0")),
            (id: "q4", spec: spec(2.6, precision: "Q4_0")),
        ])
        #expect(pick == "q4")
        #expect(ImageEstimator(hardware: small).recommend([(id: "f16", spec: spec(6.9, precision: "F16"))]) == nil)
    }
}

@Suite struct ImageTimingTests {
    private let spec = ImageModelSpec(bytes: 1_760_000_000, family: .sd1)
    private func request(_ width: Int, _ height: Int, steps: Int) -> ImageRequest {
        ImageRequest(prompt: "x", width: width, height: height, steps: steps, guidance: 7, seed: 1)
    }

    @Test func nothingIsPromisedBeforeAPictureHasBeenMade() {
        #expect(ImageTimings().expectedSeconds(modelPath: "/a.gguf", spec: spec, request: request(512, 512, steps: 20)) == nil)
    }

    @Test func theNextPictureIsExpectedToTakeAsLongAsTheLast() throws {
        var timings = ImageTimings()
        timings.record(modelPath: "/a.gguf", family: .sd1, request: request(512, 512, steps: 12),
                       result: ImageResult(png: Data(), seconds: 10.2, drawingSeconds: 8.4), wasAlreadyLoaded: true)
        let same = try #require(timings.expectedSeconds(modelPath: "/a.gguf", spec: spec, request: request(512, 512, steps: 12)))
        #expect(abs(same - 10.2) < 0.01)
        // Twice the steps: twice the drawing, the same time for everything else.
        let more = try #require(timings.expectedSeconds(modelPath: "/a.gguf", spec: spec, request: request(512, 512, steps: 24)))
        #expect(abs(more - 18.6) < 0.01)
    }

    @Test func biggerPicturesAreExpectedToTakeMoreThanInProportion() throws {
        var timings = ImageTimings()
        timings.record(modelPath: "/a.gguf", family: .sd1, request: request(512, 512, steps: 12),
                       result: ImageResult(png: Data(), seconds: 10.2, drawingSeconds: 8.35), wasAlreadyLoaded: true)
        // Measured on an M3 Pro: 52.9 seconds for the same picture at 1024 x 1024.
        let large = try #require(timings.expectedSeconds(modelPath: "/a.gguf", spec: spec, request: request(1024, 1024, steps: 12)))
        #expect((42...62).contains(large))
    }

    @Test func anotherModelOfTheFamilyStandsInUntilThisOneHasRun() throws {
        var timings = ImageTimings()
        timings.record(modelPath: "/a.gguf", family: .sd1, request: request(512, 512, steps: 20),
                       result: ImageResult(png: Data(), seconds: 15, drawingSeconds: 13), wasAlreadyLoaded: true)
        let other = try #require(timings.expectedSeconds(modelPath: "/b.gguf", spec: spec, request: request(512, 512, steps: 20)))
        #expect(other > 15 && other < 18)
        let otherFamily = ImageModelSpec(bytes: 6_900_000_000, family: .sdxl)
        #expect(timings.expectedSeconds(modelPath: "/xl.safetensors", spec: otherFamily, request: request(1024, 1024, steps: 25)) == nil)
    }

    @Test func timeSpentLoadingIsNotCountedTwice() throws {
        var timings = ImageTimings()
        timings.record(modelPath: "/a.gguf", family: .sd1, request: request(512, 512, steps: 20),
                       result: ImageResult(png: Data(), seconds: 15, drawingSeconds: 13), wasAlreadyLoaded: true)
        // The model had to be read from disk again: the extra seconds say nothing about the next picture.
        timings.record(modelPath: "/a.gguf", family: .sd1, request: request(512, 512, steps: 20),
                       result: ImageResult(png: Data(), seconds: 24, drawingSeconds: 13), wasAlreadyLoaded: false)
        let next = try #require(timings.expectedSeconds(modelPath: "/a.gguf", spec: spec, request: request(512, 512, steps: 20)))
        #expect(abs(next - 15) < 0.01)
    }

    @Test func describesTimesInWords() {
        #expect(ImageTimings.describe(seconds: 0.8) == "about a second")
        #expect(ImageTimings.describe(seconds: 14.6) == "about 15 seconds")
        #expect(ImageTimings.describe(seconds: 70) == "about a minute")
        #expect(ImageTimings.describe(seconds: 170) == "about 3 minutes")
    }
}

@Suite struct ImageHubTests {
    @Test func tellsWholeModelFilesFromPartsByNameAndPlace() {
        #expect(HuggingFaceRepository.mayBeWholeImageModel("sd_xl_base_1.0.safetensors"))
        #expect(HuggingFaceRepository.mayBeWholeImageModel("sd_xl_base_1.0_0.9vae.safetensors"))
        #expect(HuggingFaceRepository.mayBeWholeImageModel("stable-diffusion-v1-5-pruned-emaonly-Q8_0.gguf"))
        // The same model split into parts, one folder each.
        #expect(!HuggingFaceRepository.mayBeWholeImageModel("unet/diffusion_pytorch_model.safetensors"))
        #expect(!HuggingFaceRepository.mayBeWholeImageModel("text_encoder_2/model.safetensors"))
        #expect(!HuggingFaceRepository.mayBeWholeImageModel("vae/diffusion_pytorch_model.fp16.safetensors"))
        // Kinds of model that need more than a prompt, and files the engine cannot read.
        #expect(!HuggingFaceRepository.mayBeWholeImageModel("sd-v1-5-inpainting.safetensors"))
        #expect(!HuggingFaceRepository.mayBeWholeImageModel("sd_xl_refiner_1.0.safetensors"))
        #expect(!HuggingFaceRepository.mayBeWholeImageModel("sd_xl_offset_example-lora_1.0.safetensors"))
        #expect(!HuggingFaceRepository.mayBeWholeImageModel("v1-5-pruned.ckpt"))
        #expect(!HuggingFaceRepository.mayBeWholeImageModel("README.md"))
    }
}

@Suite struct ImageEngineTests {
    @Test func picksTheMacBuildOfTheImageEngine() throws {
        let json = """
        {"tag_name":"master-1278-f5917dd","assets":[
          {"name":"sd-master-f5917dd-bin-Linux-Ubuntu-24.04-x86_64.zip","size":1,"browser_download_url":"https://example.com/l"},
          {"name":"sd-master-f5917dd-bin-Darwin-macOS-26.7.3-arm64.zip","size":51200000,"browser_download_url":"https://example.com/a","digest":"sha256:abc"},
          {"name":"sd-master-f5917dd-bin-win-avx2-x64.zip","size":1,"browser_download_url":"https://example.com/w"}]}
        """
        #if arch(arm64)
        let release = try #require(EngineInstaller.release(from: Data(json.utf8), project: .image))
        #expect(release.assetName == "sd-master-f5917dd-bin-Darwin-macOS-26.7.3-arm64.zip")
        #expect(release.sha256 == "abc")
        #expect(release.version == "master-1278-f5917dd")
        #endif
        // A chat-engine release has nothing for the image engine, and the other way round.
        #expect(EngineInstaller.release(from: Data(json.utf8), project: .chat) == nil)
        let chat = #"{"tag_name":"b1","assets":[{"name":"llama-b1-bin-macos-arm64.tar.gz","size":1,"browser_download_url":"https://example.com/m"}]}"#
        #expect(EngineInstaller.release(from: Data(chat.utf8), project: .image) == nil)
    }

    @Test @MainActor func startsTheImageEngineOnThisMacOnly() {
        let model = URL(fileURLWithPath: "/models/My Model.safetensors")
        let key = URL(fileURLWithPath: "/data/image-engine.key")
        let work = URL(fileURLWithPath: "/data/image-engine-work", isDirectory: true)
        let arguments = EngineServer.imageArguments(model: model, port: 51234, keyFile: key, workFolder: work)
        func value(_ flag: String) -> String? { arguments.firstIndex(of: flag).map { arguments[$0 + 1] } }
        #expect(value("--model") == "/models/My Model.safetensors")
        #expect(value("--listen-ip") == "127.0.0.1")
        #expect(value("--listen-port") == "51234")
        // The key goes in a file, not on the command line, where other programs could read it.
        #expect(value("--api-key-file") == "/data/image-engine.key")
        #expect(!arguments.contains("--api-key"))
        #expect(value("--model-dir") == "/data/image-engine-work/models")
        #expect(value("--output-dir") == "/data/image-engine-work/output")
    }

    @Test @MainActor func cleansTheImageEnginesLogLines() {
        #expect(EngineServer.clean("[E] Startup model validation failed: cannot read model family from '/x.safetensors' --- main.cpp:350")
            == "Startup model validation failed: cannot read model family from '/x.safetensors'")
        #expect(EngineServer.clean("[I] loading model from '/x.gguf' --- stable-diffusion.cpp:412") == "loading model from '/x.gguf'")
        // The chat engine's lines are still cleaned as before.
        #expect(EngineServer.clean("0.05.602.473 E srv  load_model: failed") == "srv  load_model: failed")
    }

    @Test @MainActor func progressBarsStayOutOfTheLog() {
        #expect(EngineServer.isProgressBar("  |=====>                                            | 4/20 - 1.81it/s"))
        #expect(EngineServer.isProgressBar("|==================================================| 20/20 - 2.33it/s"))
        #expect(!EngineServer.isProgressBar("[I] sampling completed, taking 8.35s --- stable-diffusion.cpp:900"))
        #expect(!EngineServer.isProgressBar("a | b"))
    }

    @Test @MainActor func explainsAModelTheImageEngineRefuses() {
        let log = ["[I] listening on 127.0.0.1:1234 --- main.cpp:300",
                   "[E] Startup model validation failed: cannot read model family from '/x.safetensors' --- main.cpp:350"]
        #expect(EngineServer.failureReason(in: log)?.contains("cannot read model family") == true)
    }
}

/// These write to the app's data folder, so they run only against a scratch one.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil))
struct ImageStoreTests {
    @Test func picturesAreKeptWithWhatMadeThem() throws {
        let request = ImageRequest(prompt: "A red fox, in snow: \"portrait\"/close-up", width: 512, height: 512, steps: 20, guidance: 7, seed: 99)
        let picture = GeneratedImage(request: request, modelName: "Test Model", modelPath: "/models/test.gguf", seconds: 12.5)
        try ImageStore.save(picture, png: Data("not really a png".utf8))
        defer { ImageStore.delete(picture.id) }

        let loaded = try #require(ImageStore.loadAll().first { $0.id == picture.id })
        #expect(loaded.request == request)
        #expect(loaded.modelName == "Test Model")
        #expect(loaded.seconds == 12.5)
        #expect(try Data(contentsOf: loaded.fileURL) == Data("not really a png".utf8))
        // Names for saving elsewhere never carry path separators or quotes.
        #expect(picture.suggestedFileName == "A red fox in snow portraitclose-up.png")

        ImageStore.delete(picture.id)
        #expect(!ImageStore.loadAll().contains { $0.id == picture.id })
        #expect(!FileManager.default.fileExists(atPath: picture.fileURL.path))
    }

    @Test func aPromptWithNoUsableLettersStillGetsAName() {
        let request = ImageRequest(prompt: "///", width: 512, height: 512, steps: 1, guidance: 1, seed: 1)
        #expect(GeneratedImage(request: request, modelName: "m", modelPath: "/m").suggestedFileName == "Picture.png")
    }
}
