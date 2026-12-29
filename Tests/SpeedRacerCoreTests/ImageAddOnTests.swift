import Foundation
import Testing
@testable import SpeedRacerCore

/// The tensors of real add-ons, a few from each: the names and shapes are as their files give them.
private enum AddOnLayout {
    typealias Tensors = [String: [Int]]

    /// nerijs/pixel-art-xl: the layout most add-ons for the Stable Diffusion families use.
    static let sdxl: Tensors = [
        "lora_unet_input_blocks_4_1_proj_in.lora_down.weight": [32, 640],
        "lora_unet_input_blocks_4_1_proj_in.lora_up.weight": [640, 32],
        "lora_unet_input_blocks_4_1_transformer_blocks_0_attn2_to_k.lora_down.weight": [32, 2048],
        "lora_unet_input_blocks_4_1_transformer_blocks_0_attn2_to_k.lora_up.weight": [640, 32],
        "lora_unet_input_blocks_4_1_proj_in.alpha": [],
    ]
    /// latent-consistency/lcm-lora-sdv1-5.
    static let sd1: Tensors = [
        "lora_unet_down_blocks_0_attentions_0_proj_in.lora_down.weight": [64, 320, 1, 1],
        "lora_unet_down_blocks_0_attentions_0_transformer_blocks_0_attn2_to_k.lora_down.weight": [64, 768],
        "lora_unet_up_blocks_1_attentions_0_transformer_blocks_0_attn2_to_out_0.lora_down.weight": [64, 1280],
    ]
    static let sd2: Tensors = [
        "lora_unet_down_blocks_0_attentions_0_transformer_blocks_0_attn2_to_v.lora_down.weight": [16, 1024],
        "lora_unet_down_blocks_0_attentions_0_transformer_blocks_0_attn2_to_v.lora_up.weight": [320, 16],
    ]
    /// The same layers as another program writes them.
    static let sdxlOtherNaming: Tensors = [
        "unet.down_blocks.1.attentions.0.transformer_blocks.0.attn2.to_k.lora_A.weight": [8, 2048],
        "unet.down_blocks.1.attentions.0.transformer_blocks.0.attn2.to_k.lora_B.weight": [640, 8],
    ]
    /// aleksa-codes/flux-ghibsky-illustration: FLUX.1 has 19 blocks of one kind and 38 of the other.
    static let flux1: Tensors = [
        "lora_unet_double_blocks_18_img_attn_qkv.lora_down.weight": [16, 3072],
        "lora_unet_double_blocks_18_img_attn_qkv.lora_up.weight": [9216, 16],
        "lora_unet_single_blocks_37_linear1.lora_down.weight": [16, 3072],
        "lora_unet_single_blocks_37_linear1.lora_up.weight": [21504, 16],
    ]
    static let flux1OtherNaming: Tensors = [
        "transformer.transformer_blocks.3.attn.to_q.lora_A.weight": [16, 3072],
        "transformer.single_transformer_blocks.30.attn.to_q.lora_A.weight": [16, 3072],
        "transformer.single_transformer_blocks.30.attn.to_q.lora_B.weight": [3072, 16],
    ]
    /// Sawata97/flux2_4b_koni_animestyle: as wide as FLUX.1, with 5 and 20 blocks and a different layer in each single block.
    static let klein: Tensors = [
        "diffusion_model.double_blocks.0.img_attn.qkv.lora_A.weight": [64, 3072],
        "diffusion_model.double_blocks.4.img_attn.proj.lora_B.weight": [3072, 64],
        "diffusion_model.single_blocks.0.linear1.lora_A.weight": [64, 3072],
        "diffusion_model.single_blocks.0.linear1.lora_B.weight": [27648, 64],
        "diffusion_model.single_blocks.19.linear2.lora_A.weight": [64, 12288],
    ]
    /// Limbicnation/pixel-art-lora: the same model under the other naming, told by how wide the prompt comes in.
    static let kleinOtherNaming: Tensors = [
        "context_embedder.lora_A.weight": [64, 7680],
        "context_embedder.lora_B.weight": [3072, 64],
        "transformer_blocks.1.attn.to_q.lora_A.weight": [64, 3072],
        "single_transformer_blocks.2.attn.to_q.lora_A.weight": [64, 3072],
        "x_embedder.lora_A.weight": [64, 128],
    ]
    /// tarn59/pixel_art_style_lora_z_image_turbo.
    static let zImage: Tensors = [
        "diffusion_model.layers.0.adaLN_modulation.0.lora_A.weight": [32, 256],
        "diffusion_model.layers.0.attention.to_k.lora_A.weight": [32, 3840],
        "diffusion_model.layers.9.feed_forward.w3.lora_B.weight": [10240, 32],
    ]
    /// ByteDance/Hyper-SD's file for Stable Diffusion 3, which the app does not run.
    static let sd3: Tensors = [
        "transformer.context_embedder.lora_A.weight": [64, 4096],
        "transformer.transformer_blocks.19.attn.to_q.lora_A.weight": [64, 1536],
        "transformer.transformer_blocks.19.attn.to_q.lora_B.weight": [1536, 64],
    ]
    /// The full FLUX.2 model, which is wider throughout.
    static let largerFlux: Tensors = [
        "diffusion_model.double_blocks.0.img_attn.qkv.lora_A.weight": [32, 6144],
        "diffusion_model.single_blocks.0.linear1.lora_A.weight": [32, 6144],
    ]
    /// FLUX.2 klein 9B, between the two in width.
    static let kleinNine: Tensors = [
        "diffusion_model.double_blocks.0.img_attn.qkv.lora_A.weight": [32, 4096],
        "diffusion_model.single_blocks.0.linear1.lora_A.weight": [32, 4096],
    ]
    /// Qwen Image, which has sixty blocks of one kind.
    static let qwen: Tensors = [
        "transformer_blocks.0.attn.to_q.lora_A.weight": [64, 3072],
        "transformer_blocks.59.attn.to_q.lora_A.weight": [64, 3072],
        "transformer_blocks.59.attn.to_q.lora_B.weight": [3072, 64],
    ]
    /// XLabs-AI/flux-RealismLora: a layout the image engine refused when it was tried.
    static let unreadable: Tensors = [
        "double_blocks.0.processor.proj_lora1.down.weight": [16, 3072],
        "double_blocks.0.processor.proj_lora1.up.weight": [3072, 16],
    ]

    static func contents(_ tensors: Tensors, metadata: [String: String] = [:]) -> AddOnContents? {
        AddOnContents.classify(tensorNames: tensors.keys, shapes: tensors, metadata: metadata)
    }
}

/// The start of an add-on's file: the length of its header, then the header.
private func addOnFile(_ tensors: [String: [Int]], metadata: [String: String]? = nil) -> Data {
    var object: [String: Any] = [:]
    for (name, shape) in tensors { object[name] = ["dtype": "F16", "shape": shape, "data_offsets": [0, 32]] }
    if let metadata { object["__metadata__"] = metadata }
    let json = try! JSONSerialization.data(withJSONObject: object)
    var data = Data()
    withUnsafeBytes(of: UInt64(json.count).littleEndian) { data.append(contentsOf: $0) }
    return data + json
}

@Suite struct AddOnContentsTests {
    @Test func tellsWhichFamilyAnAddOnWasMadeForFromItsLayers() {
        #expect(AddOnLayout.contents(AddOnLayout.sdxl)?.family == .sdxl)
        #expect(AddOnLayout.contents(AddOnLayout.sdxlOtherNaming)?.family == .sdxl)
        #expect(AddOnLayout.contents(AddOnLayout.sd1)?.family == .sd1)
        #expect(AddOnLayout.contents(AddOnLayout.sd2)?.family == .sd2)
        #expect(AddOnLayout.contents(AddOnLayout.flux1)?.family == .flux1)
        #expect(AddOnLayout.contents(AddOnLayout.flux1OtherNaming)?.family == .flux1)
        #expect(AddOnLayout.contents(AddOnLayout.klein)?.family == .flux2Klein4B)
        #expect(AddOnLayout.contents(AddOnLayout.kleinOtherNaming)?.family == .flux2Klein4B)
        #expect(AddOnLayout.contents(AddOnLayout.zImage)?.family == .zImage)
        #expect(AddOnLayout.contents(AddOnLayout.kleinNine)?.family == .flux2Klein9B)
        #expect(AddOnLayout.contents(AddOnLayout.qwen)?.family == .qwenImageEdit)
    }

    @Test func familiesWhoseAddOnsLookAlikeAreToldApartByThePage() {
        // An add-on for FLUX.1 Kontext has FLUX.1's layers. Only its page says which it was made for.
        let file = AddOnLayout.contents(AddOnLayout.flux1)
        #expect(file?.madeFor(stated: nil) == .flux1)
        #expect(file?.madeFor(stated: .flux1Kontext) == .flux1Kontext)
        // A page cannot make a file into something its layers rule out.
        #expect(file?.madeFor(stated: .sdxl) == .flux1)
        // Kontext is FLUX.1 trained further and takes FLUX.1's add-ons too. It does not go the other way.
        #expect(file?.fits(.flux1Kontext) == true)
        #expect(file?.fits(.flux1Kontext, stated: .flux1Kontext) == true)
        #expect(file?.fits(.flux1, stated: .flux1Kontext) == false)
        #expect(file?.fits(.flux1) == true)
        // A file that says nothing goes by its page, and with anything when there is no page either.
        let vague = AddOnContents()
        #expect(vague.madeFor(stated: .flux3Klein) == .flux3Klein)
        #expect(vague.fits(.flux3Klein, stated: .flux3Klein))
        #expect(!vague.fits(.flux2Klein9B, stated: .flux3Klein))
        #expect(vague.fits(.flux3Klein))
        // An add-on on this Mac is matched the same way.
        var installed = ImageAddOn(path: "a.safetensors", url: URL(fileURLWithPath: "/a.safetensors"), name: "a", source: "s", family: .flux1, bytes: 1)
        #expect(installed.fits(.flux1) && installed.fits(.flux1Kontext) && !installed.fits(.qwenImageEdit))
        installed.family = .flux1Kontext
        #expect(installed.fits(.flux1Kontext) && !installed.fits(.flux1))
    }

    @Test func aSecondPromptReaderMarksSDXLWhateverElseIsThere() {
        let tensors = ["lora_te2_text_model_encoder_layers_0_mlp_fc1.lora_down.weight": [8, 1280],
                       "lora_unet_input_blocks_1_0_emb_layers_1.lora_down.weight": [8, 1280]]
        #expect(AddOnLayout.contents(tensors)?.family == .sdxl)
    }

    @Test func anAddOnForThePromptReaderAloneIsToldByItsWidth() {
        #expect(AddOnLayout.contents(["lora_te_text_model_encoder_layers_0_mlp_fc1.lora_down.weight": [32, 768]])?.family == .sd1)
        #expect(AddOnLayout.contents(["lora_te_text_model_encoder_layers_0_mlp_fc1.lora_down.weight": [32, 1024]])?.family == .sd2)
    }

    @Test func addOnsForModelsTheAppDoesNotRunAreNamedAsSuch() {
        let sd3 = AddOnLayout.contents(AddOnLayout.sd3)
        #expect(sd3?.family == nil)
        #expect(sd3?.otherFamily != nil)
        let larger = AddOnLayout.contents(AddOnLayout.largerFlux)
        #expect(larger?.family == nil)
        #expect(larger?.otherFamily != nil)
        for family in ImageFamily.allCases {
            #expect(sd3?.fits(family, stated: family) == false)
            #expect(larger?.fits(family, stated: family) == false)
        }
    }

    @Test func whatTheTrainingProgramWroteDownComesFirst() {
        // The layers alone would say FLUX.2 klein 4B, and so does the note.
        #expect(AddOnLayout.contents(AddOnLayout.klein, metadata: ["ss_base_model_version": "flux2_klein_4b"])?.family == .flux2Klein4B)
        #expect(AddOnLayout.contents(AddOnLayout.kleinNine, metadata: ["ss_base_model_version": "flux2_klein_9b"])?.family == .flux2Klein9B)
        // A file whose layers settle nothing is placed by its note.
        let vague = ["lora_unet_down_blocks_0_resnets_0_conv1.lora_down.weight": [8, 320, 3, 3]]
        #expect(AddOnLayout.contents(vague)?.family == nil)
        #expect(AddOnLayout.contents(vague, metadata: ["ss_base_model_version": "sd_v1"])?.family == .sd1)
        #expect(AddOnLayout.contents(vague, metadata: ["ss_base_model_version": "sdxl_base_v0-9"])?.family == .sdxl)
        #expect(AddOnLayout.contents(vague, metadata: ["modelspec.architecture": "stable-diffusion-xl-v1-base/lora"])?.family == .sdxl)
        #expect(AddOnLayout.contents(vague, metadata: ["ss_v2": "True"])?.family == .sd2)
        #expect(AddOnLayout.contents(vague, metadata: ["ss_v2": "False"])?.family == nil)
        #expect(AddOnLayout.contents(AddOnLayout.zImage, metadata: ["ss_base_model_version": "zimage"])?.family == .zImage)
        #expect(AddOnLayout.contents(AddOnLayout.flux1, metadata: ["ss_base_model_version": "flux1"])?.family == .flux1)
        // What was written down wins over the layers, and a klein model of no stated size is not guessed at.
        #expect(AddOnLayout.contents(AddOnLayout.klein, metadata: ["ss_base_model_version": "flux2_klein_9b"])?.family == .flux2Klein9B)
        #expect(AddOnLayout.contents(AddOnLayout.klein, metadata: ["ss_base_model_version": "flux2_klein"])?.otherFamily != nil)
        #expect(AddOnLayout.contents(vague, metadata: ["ss_base_model_version": "qwen_image"])?.family == .qwenImageEdit)
        #expect(AddOnLayout.contents(vague, metadata: ["modelspec.architecture": "flux-3-image-klein/lora"])?.family == .flux3Klein)
        #expect(AddOnLayout.contents(AddOnLayout.sd3, metadata: ["ss_base_model_version": "sd3"])?.otherFamily == "Stable Diffusion 3")
    }

    @Test func blocksSeveralModelsShareSettleNothingByThemselves() {
        // FLUX.1 and Qwen Image both name blocks this way and are equally wide, so for a block both have the page has to say.
        let shared = ["transformer_blocks.10.attn.to_q.lora_A.weight": [16, 3072]]
        let contents = AddOnLayout.contents(shared)
        #expect(contents != nil)
        #expect(contents?.family == nil && contents?.otherFamily == nil)
        #expect(contents?.fits(.flux1, stated: .flux1) == true)
        #expect(contents?.fits(.flux1, stated: .sdxl) == false)
        #expect(contents?.fits(.flux1) == true)
    }

    @Test func filesThatAreNotAddOnsAreNotTakenForThem() {
        #expect(AddOnLayout.contents(["model.diffusion_model.input_blocks.0.0.weight": [320, 4, 3, 3]]) == nil)
        #expect(AddOnLayout.contents(["first_stage_model.decoder.conv_in.weight": [512, 4, 3, 3]]) == nil)
        // A learned word, which is filed beside add-ons on hubs but is a different thing.
        #expect(AddOnLayout.contents(["emb_params": [8, 768]]) == nil)
        // A layout the image engine does not read is not offered either.
        #expect(AddOnLayout.contents(AddOnLayout.unreadable) == nil)
    }

    @Test func anAddOnIsOfferedOnlyWithItsOwnFamily() {
        let sdxl = AddOnContents(family: .sdxl)
        #expect(sdxl.fits(.sdxl))
        #expect(!sdxl.fits(.sd1))
        // What the file says outweighs what its page says.
        #expect(!sdxl.fits(.flux1, stated: .flux1))
        #expect(sdxl.fits(.sdxl, stated: .flux1))
    }

    @Test func readsAnAddOnFromTheStartOfItsFile() throws {
        let data = addOnFile(AddOnLayout.zImage, metadata: ["format": "pt", "ss_base_model_version": "zimage"])
        #expect(AddOnContents.parse(data)?.family == .zImage)
        let header = try #require(SafetensorsHeader.parseWhole(data))
        #expect(header.shapes["diffusion_model.layers.0.attention.to_k.lora_A.weight"] == [32, 3840])
        #expect(header.metadata["ss_base_model_version"] == "zimage")
        // Cut short, there is nothing to go on.
        #expect(AddOnContents.parse(data.prefix(40)) == nil)
        #expect(AddOnContents.parse(Data("GGUF".utf8) + Data(count: 64)) == nil)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("addon-\(UUID().uuidString).safetensors")
        defer { try? FileManager.default.removeItem(at: url) }
        try (addOnFile(AddOnLayout.sdxl) + Data(count: 4096)).write(to: url)
        #expect(AddOnContents.read(fileAt: url)?.family == .sdxl)
    }
}

@Suite struct AddOnHubTests {
    @Test func aPagesBaseModelNamesTheFamily() {
        #expect(ImageFamily.ofAddOn(tags: ["lora", "base_model:adapter:stabilityai/stable-diffusion-xl-base-1.0"]) == .sdxl)
        #expect(ImageFamily.ofAddOn(tags: ["base_model:runwayml/stable-diffusion-v1-5"]) == .sd1)
        #expect(ImageFamily.ofAddOn(tags: ["base_model:adapter:Tongyi-MAI/Z-Image-Turbo"]) == .zImage)
        #expect(ImageFamily.ofAddOn(tags: ["base_model:adapter:black-forest-labs/FLUX.1-dev"]) == .flux1)
        #expect(ImageFamily.ofAddOn(tags: ["base_model:adapter:black-forest-labs/flux.2-klein-base-4b"]) == .flux2Klein4B)
        #expect(ImageFamily.ofAddOn(tags: ["base_model:adapter:black-forest-labs/FLUX.2-klein-9B"]) == .flux2Klein9B)
        #expect(ImageFamily.ofAddOn(tags: ["base_model:adapter:black-forest-labs/FLUX.1-Kontext-dev"]) == .flux1Kontext)
        #expect(ImageFamily.ofAddOn(tags: ["base_model:adapter:Qwen/Qwen-Image-Edit-2511"]) == .qwenImageEdit)
        #expect(ImageFamily.ofAddOn(tags: ["base_model:adapter:black-forest-labs/flux-3-image-klein"]) == .flux3Klein)
        // Models the app does not run, and pages that name none.
        #expect(ImageFamily.ofAddOn(tags: ["base_model:adapter:black-forest-labs/FLUX.2-dev"]) == nil)
        #expect(ImageFamily.ofAddOn(tags: ["base_model:adapter:Qwen/Qwen-Image"]) == nil)
        #expect(ImageFamily.ofAddOn(tags: ["lora", "text-to-image"]) == nil)
    }

    @Test func everyFamilyHasModelsToSearchBy() {
        // The families that make clips take no add-ons here, nor does MOSS-Image, whose add-ons were not tried.
        #expect(ImageFamily.allCases.filter { !$0.hasAddOns } == [.wan22, .mossImage])
        for family in ImageFamily.allCases where family.hasAddOns {
            #expect(ImageFamily.ofAddOn(tags: ["base_model:adapter:" + family.baseModelIDs[0]]) == family)
        }
        // No model is claimed by two families, or an add-on would be offered with the wrong one.
        let all = ImageFamily.allCases.flatMap(\.baseModelIDs).map { $0.lowercased() }
        #expect(Set(all).count == all.count)
    }

    @Test func theWordsToUseAreSplitAndJunkIsLeftOut() {
        #expect(HuggingFaceRepository.triggerWords(from: "pixel art") == ["pixel art"])
        #expect(HuggingFaceRepository.triggerWords(from: "ColoringBookAF, Coloring Book") == ["ColoringBookAF", "Coloring Book"])
        #expect(HuggingFaceRepository.triggerWords(from: " Pixel Art ,pixel art, ") == ["Pixel Art"])
        #expect(HuggingFaceRepository.triggerWords(from: nil).isEmpty)
        #expect(HuggingFaceRepository.triggerWords(from: "").isEmpty)
        // A long list of topics is not a set of words to type.
        #expect(HuggingFaceRepository.triggerWords(from: "base model, photorealistic, photo, cinematic, characters, art, people, diffusion").isEmpty)
    }

    @Test func addOnsAreKeptOneFolderToARepository() {
        #expect(ImageAddOnLibrary.relativePath(repository: "nerijs/pixel-art-xl", fileName: "pixel-art-xl.safetensors")
            == "nerijs - pixel-art-xl/pixel-art-xl.safetensors")
    }
}

@Suite struct AddOnRequestTests {
    private func request(_ addOns: [ImageAddOnUse]) -> ImageRequest {
        var request = ImageRequest(prompt: "a fox", width: 1024, height: 1024, steps: 4, guidance: 1, seed: 7)
        request.addOns = addOns
        return request
    }

    private func body(_ request: ImageRequest) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: ImageClient.submissionBody(request, previews: false)) as? [String: Any])
    }

    @Test func addOnsGoToTheEngineAsAListOfItsOwn() throws {
        let uses = [ImageAddOnUse(path: "nerijs - pixel-art-xl/pixel-art-xl.safetensors", name: "pixel-art-xl"),
                    ImageAddOnUse(path: "a - b/c.safetensors", name: "c", strength: 0.6)]
        let sent = try #require(try body(request(uses))["lora"] as? [[String: Any]])
        #expect(sent.count == 2)
        #expect(sent[0]["path"] as? String == "nerijs - pixel-art-xl/pixel-art-xl.safetensors")
        #expect(sent[0]["multiplier"] as? Double == 1)
        #expect(sent[1]["multiplier"] as? Double == 0.6)
        // The engine does not read add-ons out of the prompt, so the prompt goes as written.
        #expect(try body(request(uses))["prompt"] as? String == "a fox")
        #expect(try body(request([]))["lora"] == nil)
    }

    @Test func settingsCarryTheChosenAddOnsIntoTheRequest() {
        var settings = ImageSettings()
        settings.negativePrompt = "blurry"
        let use = ImageAddOnUse(path: "x/y.safetensors", name: "y", strength: 0.8)
        let recipe = ImageRecipe(steps: 4, guidance: 1, sampler: "euler", guidanceKind: .fixed)
        let request = ImageRequest(prompt: " a fox ", settings: settings, recipe: recipe, size: (1024, 1024), addOns: [use])
        #expect(request.addOns == [use])
        #expect(request.prompt == "a fox")
        #expect(ImageRequest(prompt: "a fox", settings: settings, recipe: recipe, size: (1024, 1024)).addOns.isEmpty)
    }

    @Test func picturesAndSettingsSavedBeforeAddOnsStillLoad() throws {
        let old = #"{"prompt":"a fox","negativePrompt":"","width":512,"height":512,"steps":20,"guidance":7,"seed":3}"#
        let request = try JSONDecoder().decode(ImageRequest.self, from: Data(old.utf8))
        #expect(request.addOns.isEmpty)
        #expect(request.steps == 20 && request.sampler == nil && request.builtInGuidance == nil)

        let settings = try JSONDecoder().decode(ImageSettings.self, from: Data(#"{"shape":"wide","idleMinutes":3}"#.utf8))
        #expect(settings.addOns.isEmpty)
        #expect(settings.shape == .wide)

        // And what is saved now comes back as it was.
        var saved = ImageSettings()
        saved.addOns["/models/a.safetensors"] = [ImageAddOnUse(path: "x/y.safetensors", name: "y", strength: 0.45)]
        let again = try JSONDecoder().decode(ImageSettings.self, from: JSONEncoder().encode(saved))
        #expect(again == saved)
        var made = self.request([ImageAddOnUse(path: "x/y.safetensors", name: "y", strength: 0.45)])
        made.builtInGuidance = 3.5
        #expect(try JSONDecoder().decode(ImageRequest.self, from: JSONEncoder().encode(made)) == made)
    }

    @Test func anAddOnsStrengthIsSaidOnlyWhenItIsNotTheUsual() {
        #expect(ImageAddOnUse(path: "p", name: "pixel-art-xl").label == "pixel-art-xl")
        #expect(ImageAddOnUse(path: "p", name: "pixel-art-xl", strength: 0.6).label == "pixel-art-xl at 0.6")
        #expect(ImageAddOnUse(path: "p", name: "pixel-art-xl", strength: 1.25).label == "pixel-art-xl at 1.25")
        #expect(ImageAddOnUse.strengthRange.contains(ImageAddOnUse.usualStrength))
    }

    @Test @MainActor func theEngineIsPointedAtTheAddOnsAndAppliesThemWithoutCopyingTheModel() {
        let arguments = EngineServer.imageArguments(
            files: ImageModelFiles(model: URL(fileURLWithPath: "/models/m.safetensors"), family: .sdxl), port: 51234,
            keyFile: URL(fileURLWithPath: "/data/k"), workFolder: URL(fileURLWithPath: "/data/w"),
            addOnFolder: URL(fileURLWithPath: "/data/Image Models/Add-ons", isDirectory: true))
        func value(_ flag: String) -> String? { arguments.firstIndex(of: flag).map { arguments[$0 + 1] } }
        #expect(value("--lora-model-dir") == "/data/Image Models/Add-ons")
        #expect(value("--lora-apply-mode") == "forward")
        #expect(value("--model") == "/models/m.safetensors")
    }

    @Test func theEnginesRefusalsAreSaidInTermsOfWhatToDo() {
        let wrong = ImageClient.friendly("line 49, column 15: LoRA '/data/Image Models/Add-ons/a - b/Flux_klein_4b_anime_Koni.safetensors' has no matching model weights")
        #expect(wrong.contains("Flux_klein_4b_anime_Koni"))
        #expect(wrong.contains("different kind of model"))
        #expect(!wrong.contains("/data/"))
        #expect(ImageClient.friendly("LoRA has no diffusion or text-encoder targets").contains("does not read"))
    }

    @Test func addOnsAreCountedInTheMemoryAModelNeeds() {
        let hardware = HardwareProfile(chipName: "Apple M3 Pro", isAppleSilicon: true, totalMemoryBytes: 36 << 30,
                                       performanceCores: 6, efficiencyCores: 6, gpuCores: 18, gpuWorkingSetBytes: 28 << 30)
        let estimator = ImageEstimator(hardware: hardware)
        let spec = ImageModelSpec(bytes: 6_938_078_334, family: .sdxl)
        let plain = estimator.estimate(spec)
        let with = estimator.estimate(spec, addOnBytes: 170_543_052)
        #expect(with.memoryBytes - plain.memoryBytes == 170_543_052)
        // Measured with SDXL and a 0.17 GB add-on at 768 pixels square: 8.0 GB at its peak with or without.
        #expect(Double(estimator.estimate(spec, megapixels: 0.59, addOnBytes: 170_543_052).memoryBytes) > 8.0e9)
    }
}

/// The add-ons folder, with small files standing in for real ones. Needs a scratch data folder.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil), .serialized)
struct ImageAddOnLibraryTests {
    private func write(_ data: Data, to relative: String) throws -> URL {
        let url = AppPaths.imageAddOns.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    @Test func listsAddOnsWithWhatIsKnownOfEachAndDeletesThem() throws {
        let manager = FileManager.default
        defer {
            try? manager.removeItem(at: AppPaths.imageAddOns)
            try? manager.removeItem(at: AppPaths.imageAddOnIndex)
        }
        try? manager.removeItem(at: AppPaths.imageAddOns)
        let downloaded = ImageAddOnLibrary.relativePath(repository: "nerijs/pixel-art-xl", fileName: "pixel-art-xl.safetensors")
        _ = try write(addOnFile(AddOnLayout.sdxl), to: downloaded)
        ImageAddOnLibrary.record(ImageAddOnRecord(name: "pixel-art-xl", source: "nerijs/pixel-art-xl", family: .sdxl, triggerWords: ["pixel art"],
                                                  page: URL(string: "https://huggingface.co/nerijs/pixel-art-xl")), forRelativePath: downloaded)
        // One dropped in by hand, one whose file does not say what it is for, and one that is not an add-on.
        _ = try write(addOnFile(AddOnLayout.zImage), to: "mine.safetensors")
        let vague = ImageAddOnLibrary.relativePath(repository: "someone/odd", fileName: "odd.safetensors")
        _ = try write(addOnFile(["transformer_blocks.10.attn.to_q.lora_A.weight": [16, 3072]]), to: vague)
        ImageAddOnLibrary.record(ImageAddOnRecord(name: "odd", source: "someone/odd", family: .flux1), forRelativePath: vague)
        _ = try write(addOnFile(["first_stage_model.decoder.conv_in.weight": [512, 4, 3, 3]]), to: "decoder.safetensors")
        _ = try write(Data("notes".utf8), to: "readme.txt")

        var addOns = ImageAddOnLibrary.scan()
        #expect(addOns.map(\.name).sorted() == ["mine", "odd", "pixel-art-xl"])
        let pixel = try #require(addOns.first { $0.name == "pixel-art-xl" })
        #expect(pixel.path == downloaded)
        #expect(pixel.family == .sdxl && pixel.source == "nerijs/pixel-art-xl" && pixel.triggerWords == ["pixel art"])
        #expect(pixel.fits(.sdxl) && !pixel.fits(.sd1))
        #expect(pixel.bytes > 0 && pixel.page != nil)
        let mine = try #require(addOns.first { $0.name == "mine" })
        #expect(mine.family == .zImage && mine.source == "Added by hand" && mine.path == "mine.safetensors")
        // What the page said places a file that does not say for itself.
        let odd = try #require(addOns.first { $0.name == "odd" })
        #expect(odd.family == .flux1 && odd.fits(.flux1) && !odd.fits(.sdxl))

        // The image models' own list does not take add-ons for models.
        #expect(!ImageLibrary.scan(localFolders: []).contains { $0.url.path.hasPrefix(AppPaths.imageAddOns.path) })

        try ImageAddOnLibrary.delete(pixel)
        addOns = ImageAddOnLibrary.scan()
        #expect(!addOns.contains { $0.name == "pixel-art-xl" })
        #expect(!manager.fileExists(atPath: AppPaths.imageAddOns.appendingPathComponent("nerijs - pixel-art-xl").path))
        let records = JSONFile.load([String: ImageAddOnRecord].self, from: AppPaths.imageAddOnIndex) ?? [:]
        #expect(records[downloaded] == nil && records[vague] != nil)
        // Deleting one from the top of the folder leaves the folder itself.
        try ImageAddOnLibrary.delete(mine)
        #expect(manager.fileExists(atPath: AppPaths.imageAddOns.path))
    }
}
