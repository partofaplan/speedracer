import Foundation

/// The kinds of image model the app can run.
///
/// The first three come as one file that holds everything. The newer ones are published as the
/// network that forms the picture alone, and share their other parts with each other: the app
/// fetches those once and keeps them beside the models. See `ImageCompanion`.
///
/// The third row are models made for changing a picture they are shown. See `keepsPersonAndScene`.
/// The fourth row make short clips instead of pictures. See `makesVideo`. The last was added after those.
public enum ImageFamily: String, Codable, CaseIterable, Sendable {
    case sd1, sd2, sdxl
    case zImage, flux1, flux2Klein4B
    case flux2Klein9B, flux3Klein, flux1Kontext, qwenImageEdit
    case wan22
    case mossImage

    public var label: String {
        switch self {
        case .sd1: return "Stable Diffusion 1.5"
        case .sd2: return "Stable Diffusion 2"
        case .sdxl: return "SDXL"
        case .zImage: return "Z-Image Turbo"
        case .flux1: return "FLUX.1"
        case .flux2Klein4B: return "FLUX.2 klein 4B"
        case .flux2Klein9B: return "FLUX.2 klein 9B"
        case .flux3Klein: return "FLUX.3 Klein"
        case .flux1Kontext: return "FLUX.1 Kontext"
        case .qwenImageEdit: return "Qwen Image Edit"
        case .wan22: return "Wan 2.2 (5B)"
        case .mossImage: return "MOSS-Image"
        }
    }

    /// The edge of the square pictures the family was trained on. Other sizes keep about this many pixels.
    public var nativeEdge: Int {
        switch self {
        case .sd1, .sd2: return 512
        case .sdxl, .zImage, .flux1, .flux2Klein4B, .flux2Klein9B, .flux3Klein, .flux1Kontext, .qwenImageEdit, .mossImage: return 1024
        // A clip's frames are far smaller than a picture. See `ImageShape.size(for:)`.
        case .wan22: return 640
        }
    }

    /// True when a model of this family is one file with everything in it.
    public var isSingleFile: Bool { companions.isEmpty }

    /// The other files a model of this family needs, which are the same for every model of the family.
    public var companions: [ImageCompanion] {
        switch self {
        case .sd1, .sd2, .sdxl: return []
        case .zImage: return [.qwen3, .fluxDecoder]
        case .flux1, .flux1Kontext: return [.clipL, .t5, .fluxDecoder]
        case .flux2Klein4B: return [.qwen3, .flux2Decoder]
        case .flux2Klein9B: return [.qwen3Large, .flux2Decoder]
        case .flux3Klein: return [.qwen3Sighted, .flux2Decoder]
        case .qwenImageEdit: return [.qwenSighted, .qwenSightedEyes, .qwenDecoder]
        case .wan22: return [.umt5, .wan22Decoder]
        case .mossImage: return [.qwen35, .mossWords, .flux2Decoder]
        }
    }

    public var companionBytes: Int64 { companions.reduce(0) { $0 + $1.bytes } }
}

/// What a separate part of an image model does.
public enum ImagePartRole: String, Codable, CaseIterable, Sendable {
    /// A language model that reads the prompt.
    case llm
    /// Two older prompt readers that FLUX.1 uses together.
    case clipL, t5xxl
    /// The half of a language model that looks at pictures. Some editing models show it the picture they are to change.
    case llmVision
    /// The list of word pieces a language model reads a prompt as (its tokenizer), for a family whose list is not
    /// the one in the language model's own file.
    case wordList
    /// Turns the finished result into pixels.
    case vae
    /// A small stand-in for that part, which does the same job many times sooner and a little less finely.
    /// The models that make clips use one: see `ImageCompanion.wan22Decoder`.
    case quickDecoder
    /// Takes in a picture that a model is to keep the look of, and the part that hands what it saw on to the model.
    /// These two and the next belong to an `ImageHelper`, and are no part of any model.
    case pictureEncoder, likenessAdapter
    /// Holds a model to the pose that a drawing shows.
    case poseGuide

    /// The image engine's option for a file with this job. `nil` for a helper's file, which a picture's script names itself.
    var flag: String? {
        switch self {
        case .llm: return "--llm"
        case .clipL: return "--clip_l"
        case .t5xxl: return "--t5xxl"
        case .llmVision: return "--llm_vision"
        case .wordList: return "--tokenizer"
        case .vae: return "--vae"
        case .quickDecoder: return "--tae"
        case .pictureEncoder, .likenessAdapter, .poseGuide: return nil
        }
    }

    public var label: String {
        switch self {
        case .vae, .quickDecoder: return "pixel decoder"
        case .llmVision, .pictureEncoder: return "picture reader"
        case .llm, .clipL, .t5xxl: return "prompt reader"
        case .wordList: return "word list"
        case .likenessAdapter: return "likeness adapter"
        case .poseGuide: return "pose guide"
        }
    }
}

/// A file that models of a family need beside their own, and where the app gets it.
///
/// Each is a fixed revision of a file that anyone may download without an account, chosen from
/// those the image engine's own documentation names. The originals of some sit in repositories
/// that ask for a sign-in, which is why the copies used here are other people's.
public struct ImageCompanion: Identifiable, Hashable, Sendable {
    public var role: ImagePartRole
    /// The repository on a Hugging Face–compatible hub, as "owner/name".
    public var repository: String
    public var revision: String
    public var path: String
    public var bytes: Int64

    public var id: String { "\(repository)/\(path)" }
    public var fileName: String { (path as NSString).lastPathComponent }

    /// The folder the file is kept in on this Mac: one per repository, so equal names never collide.
    public var folder: URL {
        AppPaths.imageParts.appendingPathComponent(repository.replacingOccurrences(of: "/", with: " - "), isDirectory: true)
    }

    public var localURL: URL { folder.appendingPathComponent(fileName) }

    /// True when the whole file is here.
    public var isOnDisk: Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? NSNumber)?.int64Value
        return size == bytes
    }

    /// Qwen3 4B, an ordinary chat model that Z-Image and FLUX.2 klein 4B both read prompts with.
    static let qwen3 = ImageCompanion(
        role: .llm, repository: "unsloth/Qwen3-4B-Instruct-2507-GGUF", revision: "a06e946bb6b655725eafa393f4a9745d460374c9",
        path: "Qwen3-4B-Instruct-2507-Q4_K_M.gguf", bytes: 2_497_281_120)
    /// The FLUX.1 decoder, which Z-Image uses too.
    static let fluxDecoder = ImageCompanion(
        role: .vae, repository: "Comfy-Org/z_image_turbo", revision: "6fc90a3b1b653e935a0d175e260736de25b84df5",
        path: "split_files/vae/ae.safetensors", bytes: 335_304_388)
    static let flux2Decoder = ImageCompanion(
        role: .vae, repository: "Comfy-Org/flux2-klein-4B", revision: "5b3abca5c0dc1ecd4eaf3340868d09063fc1c965",
        path: "split_files/vae/flux2-vae.safetensors", bytes: 336_211_292)
    static let clipL = ImageCompanion(
        role: .clipL, repository: "comfyanonymous/flux_text_encoders", revision: "6af2a98e3f615bdfa612fbd85da93d1ed5f69ef5",
        path: "clip_l.safetensors", bytes: 246_144_152)
    static let t5 = ImageCompanion(
        role: .t5xxl, repository: "city96/t5-v1_1-xxl-encoder-gguf", revision: "005a6ea51a7d0b84d677b3e633bb52a8c85a83d9",
        path: "t5-v1_1-xxl-encoder-Q5_K_M.gguf", bytes: 3_386_856_640)
    /// Qwen3 8B, which FLUX.2 klein 9B reads prompts with.
    static let qwen3Large = ImageCompanion(
        role: .llm, repository: "unsloth/Qwen3-8B-GGUF", revision: "a6adef130ffb23ddaf1a62fec9dced968c9bc482",
        path: "Qwen3-8B-Q4_K_M.gguf", bytes: 5_027_784_512)
    /// Qwen3-VL 4B, which FLUX.3 Klein reads prompts with.
    static let qwen3Sighted = ImageCompanion(
        role: .llm, repository: "Qwen/Qwen3-VL-4B-Instruct-GGUF", revision: "1cd86afb9a95c410a6038ab3b40d8b578c892266",
        path: "Qwen3VL-4B-Instruct-Q4_K_M.gguf", bytes: 2_497_281_664)
    /// Qwen2.5-VL 7B, which Qwen Image Edit reads prompts with, and the half of it
    /// that looks at the picture it is to change.
    static let qwenSighted = ImageCompanion(
        role: .llm, repository: "mradermacher/Qwen2.5-VL-7B-Instruct-GGUF", revision: "cfa2baa09946b211c107e6e104948987a64dd2c1",
        path: "Qwen2.5-VL-7B-Instruct.Q4_K_M.gguf", bytes: 4_683_072_512)
    static let qwenSightedEyes = ImageCompanion(
        role: .llmVision, repository: "mradermacher/Qwen2.5-VL-7B-Instruct-GGUF", revision: "cfa2baa09946b211c107e6e104948987a64dd2c1",
        path: "Qwen2.5-VL-7B-Instruct.mmproj-Q8_0.gguf", bytes: 853_119_712)
    static let qwenDecoder = ImageCompanion(
        role: .vae, repository: "Comfy-Org/Qwen-Image", revision: "1f12b17be14c89b026c51a91d67c32f84bb047bc",
        path: "split_files/vae/qwen_image_vae.safetensors", bytes: 253_806_246)
    /// Qwen3.5 9B, which MOSS-Image reads prompts with.
    static let qwen35 = ImageCompanion(
        role: .llm, repository: "unsloth/Qwen3.5-9B-GGUF", revision: "3885219b6810b007914f3a7950a8d1b469d598a5",
        path: "Qwen3.5-9B-Q4_K_M.gguf", bytes: 5_680_522_464)
    /// The word pieces MOSS-Image was trained to read prompts as, from the model's own repository. The engine's guide
    /// has it passed beside the language model, whose file holds another list.
    static let mossWords = ImageCompanion(
        role: .wordList, repository: "OpenMOSS-Team/MOSS-Image-Base", revision: "85975793d8b3d432f1b6e27f352abaa4c2a4c0d3",
        path: "tokenizer/tokenizer.json", bytes: 19_989_325)
    /// UMT5-XXL, which the Wan models read prompts with.
    static let umt5 = ImageCompanion(
        role: .t5xxl, repository: "city96/umt5-xxl-encoder-gguf", revision: "b535255bee98c2b0a59ea7c0ae2dcd0c6657b3b7",
        path: "umt5-xxl-encoder-Q5_K_M.gguf", bytes: 4_145_878_880)
    /// The small decoder for clips of the 5B model of Wan 2.2 (TAEHV).
    ///
    /// The decoder the model was released with is too slow on a Mac to be of use. Measured on an M3 Pro, for a clip
    /// of 832 × 480: on the graphics chip, 33 frames were not done after six minutes, and in tiles not one tile of
    /// ten after three; on the processor the engine asked for 21.7 GB to decode 17 frames. The small one decodes
    /// 49 frames in two seconds, a little softer.
    static let wan22Decoder = ImageCompanion(
        role: .quickDecoder, repository: "lightx2v/Autoencoders", revision: "043793f3b3a2ea8db7d0ed8b5a0e8134436d529b",
        path: "taew2_2.safetensors", bytes: 22_848_048)

    /// The picture reader that IP-Adapter was trained with (OpenCLIP ViT-H/14), from the adapter's own repository.
    public static let clipVisionH = ImageCompanion(
        role: .pictureEncoder, repository: "h94/IP-Adapter", revision: "018e402774aeeddd60609b4ecdb7e298259dc729",
        path: "models/image_encoder/model.safetensors", bytes: 2_528_373_448)
    /// IP-Adapter Plus for SDXL, which hands the model sixteen tokens of what the reader saw: enough for a person's look,
    /// clothes and surroundings. The plain adapter hands over four.
    public static let likenessSDXL = ImageCompanion(
        role: .likenessAdapter, repository: "h94/IP-Adapter", revision: "018e402774aeeddd60609b4ecdb7e298259dc729",
        path: "sdxl_models/ip-adapter-plus_sdxl_vit-h.safetensors", bytes: 847_517_512)
    /// ControlNet Union for SDXL (ProMax), one file that follows a pose and several other kinds of drawing.
    public static let poseSDXL = ImageCompanion(
        role: .poseGuide, repository: "xinsir/controlnet-union-sdxl-1.0", revision: "801a4a3fa3d4c936f4feea95b98607bc6726f80c",
        path: "diffusion_pytorch_model_promax.safetensors", bytes: 2_513_342_408)
}

/// Something that models of a family can do only with files of its own beside them. The files are no part of any model:
/// they are fetched once, when the ability is first wanted, and every model of the family uses the same ones.
///
/// Only the SDXL family has any. The models made for editing keep a person and scene by themselves, and nothing the image
/// engine runs holds them to a pose.
public enum ImageHelper: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Looking at a picture, to draw a new one with the look of the person and place in it (IP-Adapter).
    case likeness
    /// Following the pose of the people in a picture (a Control Net).
    case pose

    public var id: String { rawValue }

    /// The files it needs for a family. Empty when models of the family cannot do it.
    public func parts(for family: ImageFamily) -> [ImageCompanion] {
        guard family == .sdxl else { return [] }
        switch self {
        case .likeness: return [.clipVisionH, .likenessSDXL]
        case .pose: return [.poseSDXL]
        }
    }

    public func isOffered(for family: ImageFamily) -> Bool { !parts(for: family).isEmpty }

    /// The files of it that are not on this Mac.
    public func missingParts(for family: ImageFamily) -> [ImageCompanion] { parts(for: family).filter { !$0.isOnDisk } }

    /// True when models of the family can do it now: it is offered for them and its files are here.
    public func isReady(for family: ImageFamily) -> Bool { isOffered(for: family) && missingParts(for: family).isEmpty }

    public func bytes(for family: ImageFamily) -> Int64 { parts(for: family).reduce(0) { $0 + $1.bytes } }

    /// What it lets a model do, to finish "… lets SDXL models".
    public var ability: String {
        switch self {
        case .likeness: return "keep the look of the person and scene in a picture"
        case .pose: return "follow the pose of a person in a picture"
        }
    }

    /// A name for its files, as in "Get the Likeness Parts".
    public var label: String {
        switch self {
        case .likeness: return "Likeness"
        case .pose: return "Pose"
        }
    }
}

/// The files the image engine is started with for one model.
public struct ImageModelFiles: Hashable, Sendable {
    public var model: URL
    public var family: ImageFamily

    public init(model: URL, family: ImageFamily) {
        self.model = model
        self.family = family
    }

    /// The engine's options for these files. A file with everything in it goes in whole; otherwise
    /// each part is named for the job it does.
    var arguments: [String] {
        if family.isSingleFile { return ["--model", model.path] }
        var arguments = ["--diffusion-model", model.path] + family.companions.flatMap { part in part.role.flag.map { [$0, part.localURL.path] } ?? [] }
        // The engine's own guide for Qwen Image Edit 2511, the release the app offers: without this
        // "image editing quality will degrade significantly".
        //
        // Its part that turns the result into pixels is the one kind the engine runs slowly on a Mac's
        // graphics chip. Measured on an M3 Pro at 1024 pixels square: 97 seconds to take the starting
        // picture in and 150 to write the new one out there, against 46 and 69 on the processor.
        if family == .qwenImageEdit {
            arguments += ["--model-args", "qwen_image_zero_cond_t=true", "--backend", "vae=cpu"]
        }
        return arguments
    }
}

/// What a model file holds, worked out from the names of its tensors.
///
/// An image model has three parts: one that reads the prompt, one that forms the picture, and one
/// that turns the result into pixels. Older families ship all three in one file. Newer ones ship
/// the picture network alone, and the app supplies the rest when it knows the family.
public struct CheckpointContents: Equatable, Sendable {
    public var hasPictureModel = false
    public var hasPromptReader = false
    public var hasPixelDecoder = false
    public var family: ImageFamily?
    /// How the weights are stored, for example "Q8_0" or "F16", when the file says.
    public var precision: String?
    /// Whether the model was made to finish in a few steps, when the file's own layers settle it.
    public var isFewStep: Bool?

    public init() {}

    /// True when the file holds all three parts, of a kind of model the app knows.
    public var isComplete: Bool { family != nil && hasPictureModel && hasPromptReader && hasPixelDecoder }

    /// True when the app can make pictures with the file: alone, or with the parts it fetches for the family.
    public var isRunnable: Bool {
        guard let family else { return false }
        return family.isSingleFile ? isComplete : hasPictureModel
    }

    /// True when the file is some part of an image model, even one the app cannot use.
    public var isImageModel: Bool { hasPictureModel || hasPixelDecoder || hasPromptReader }

    /// Why the file cannot be used, in a sentence. `nil` when it can.
    public var problem: String? {
        if isRunnable { return nil }
        if hasPictureModel, hasPromptReader, hasPixelDecoder {
            return "A kind of image model SpeedRacer does not run yet."
        }
        if hasPictureModel {
            var missing: [String] = []
            if !hasPromptReader { missing.append("the part that reads the prompt") }
            if !hasPixelDecoder { missing.append("the part that turns the result into pixels") }
            return "Only part of a model: it lacks \(missing.joined(separator: " and ")), and it is not of a family SpeedRacer knows how to complete."
        }
        if hasPixelDecoder || hasPromptReader { return "A part of an image model, not one that makes pictures by itself." }
        return "Not an image model SpeedRacer recognizes."
    }

    /// `shapes` gives the dimensions of the tensors that have any bearing, by name. Without them a file
    /// in the image engine's own layout is taken for Stable Diffusion 1.5, the commoner of the two it could be.
    public static func classify(tensorNames: some Sequence<String>, shapes: [String: [Int]] = [:]) -> CheckpointContents {
        var contents = CheckpointContents()
        var classicNetwork = false, firstReader = false, secondReader = false, plainReader = false, openReader = false
        var readerWidth: Int?, loneReaderWidth: Int?
        var bare = BareNetwork()
        for name in tensorNames {
            if name.hasPrefix("model.diffusion_model.") {
                contents.hasPictureModel = true
                if name.hasPrefix("model.diffusion_model.input_blocks.") { classicNetwork = true }
                bare.note(String(name.dropFirst("model.diffusion_model.".count)), shape: shapes[name])
            } else if bare.note(name, shape: shapes[name]) {
                continue
            } else if name.hasPrefix("text_encoders.") || name.hasPrefix("vae.") {
                // A newer family packed into one file, which is not how the app loads those.
                bare.hasOtherParts = true
            } else if name.hasPrefix("first_stage_model.") {
                contents.hasPixelDecoder = true
            } else if name.hasPrefix("cond_stage_model.") {
                contents.hasPromptReader = true
                // Files converted by the image engine keep a second prompt reader under "1".
                if name.hasPrefix("cond_stage_model.1.") {
                    secondReader = true
                } else if name.hasPrefix("cond_stage_model.transformer.") {
                    plainReader = true
                    firstReader = true
                    if name.hasSuffix(GGUFMetadata.shapeSuffix), let shape = shapes[name] {
                        // The table has one row per word and one column per number in a word's vector.
                        readerWidth = shape.filter { $0 < 4096 }.max()
                    }
                } else if name.hasPrefix("cond_stage_model.model.") {
                    openReader = true
                }
            } else if name.hasPrefix("conditioner.embedders.") {
                contents.hasPromptReader = true
                if name.hasPrefix("conditioner.embedders.0.") {
                    firstReader = true
                    if name.hasSuffix(GGUFMetadata.shapeSuffix), let shape = shapes[name] { loneReaderWidth = shape.filter { $0 < 4096 }.max() }
                }
                if name.hasPrefix("conditioner.embedders.1.") { secondReader = true }
            }
        }
        // Newer families reuse the first prefix for a different kind of network, so the classic layout is checked too.
        if classicNetwork {
            if firstReader, secondReader { contents.family = .sdxl }
            else if openReader { contents.family = .sd2 }
            // Converted files name both older families' readers alike; version 2's is the wider one.
            else if plainReader { contents.family = (readerWidth ?? 768) >= 1024 ? .sd2 : .sd1 }
            // A few version 2 models are saved in the newer layout, with their one reader in the first place.
            // SDXL's refiner looks the same but for the reader's width, and cannot make pictures from a prompt alone.
            else if firstReader, loneReaderWidth == 1024 { contents.family = .sd2 }
        } else if !contents.hasPromptReader, !contents.hasPixelDecoder, let found = bare.family {
            contents.hasPictureModel = true
            contents.family = found.family
            contents.isFewStep = found.isFewStep
        }
        return contents
    }

    /// The marks of a newer family's picture network, which is published without the other parts.
    ///
    /// The families share most of their layer names, so they are told apart by how wide the layers
    /// are that take in the prompt and the picture: each family reads prompts with a different
    /// model, and that model's width shows there.
    private struct BareNetwork {
        var doubleBlocks = false, singleBlocks = false, pooledPrompt = false, guidance = false
        var captions = false, refiner = false, hasOtherParts = false
        var plainBlocks = false, promptNorm = false, modeBlocks = false, editsFromClean = false
        /// A MOSS-Image network: the layer every block takes its timing from, and those that take in the prompt and the picture.
        var sharedTiming = false
        var mossPromptWidths: [Int] = [], mossPictureWidths: [Int] = []
        var promptWidths: [Int] = [], pictureWidths: [Int] = [], captionWidths: [Int] = []
        /// A Wan video network: its blocks, and the layers that take in the prompt and the frames and hand the result back.
        var videoBlocks = false, videoExtras = false
        var videoPromptWidths: [Int] = [], videoOutWidths: [Int] = [], videoInSizes: [Int] = []

        /// Takes a tensor's name, less any prefix. Returns whether it belongs to one of these networks.
        @discardableResult
        mutating func note(_ name: String, shape: [Int]?) -> Bool {
            if name.hasPrefix("double_blocks.") { doubleBlocks = true }
            else if name.hasPrefix("single_blocks.") { singleBlocks = true }
            else if name.hasPrefix("vector_in.") { pooledPrompt = true }
            else if name.hasPrefix("guidance_in.") { guidance = true }
            else if name.hasPrefix("noise_refiner.") { refiner = true }
            else if name.hasPrefix("transformer_blocks.") { plainBlocks = true }
            else if name.hasPrefix("txt_norm.") { promptNorm = true }
            else if name == "__index_timestep_zero__" { editsFromClean = true }
            else if name.hasPrefix("content_mode_blocks.") || name.hasPrefix("txt_mode_blocks.") { modeBlocks = true }
            else if name == "txt_in.weight" { promptWidths = shape ?? [] }
            else if name == "img_in.weight" { pictureWidths = shape ?? [] }
            else if name.hasPrefix("shared_block_modulation.") { sharedTiming = true }
            else if name == "text_embedder.proj.weight" { mossPromptWidths = shape ?? [] }
            else if name == "video_embedder.weight" { mossPictureWidths = shape ?? [] }
            else if name.hasPrefix("blocks.") { if name.contains(".self_attn.") { videoBlocks = true } }
            else if name.hasPrefix("time_embedding.") || name.hasPrefix("time_projection.") {}
            else if name == "text_embedding.0.weight" { videoPromptWidths = shape ?? [] }
            else if name == "head.head.weight" { videoOutWidths = shape ?? [] }
            else if name == "patch_embedding.weight" { videoInSizes = shape ?? [] }
            else if name.hasPrefix("text_embedding.") || name.hasPrefix("head.") || name.hasPrefix("patch_embedding.") {}
            // Layers for a picture to copy, a pose to follow or a voice to match: other models than the two that are run.
            else if name.hasPrefix("vace_") || name.hasPrefix("img_emb.") || name.hasPrefix("control_adapter.") || name.hasPrefix("ref_conv.")
                || name.hasPrefix("casual_audio_encoder.") || name.hasPrefix("audio_injector.") { videoExtras = true }
            else if name.hasPrefix("cap_embedder.") {
                captions = true
                if name == "cap_embedder.1.weight" { captionWidths = shape ?? [] }
            } else {
                return false
            }
            return true
        }

        var family: (family: ImageFamily, isFewStep: Bool?)? {
            if hasOtherParts { return nil }
            if doubleBlocks, singleBlocks {
                // FLUX.1 reads prompts with T5 (4096 wide) and CLIP. Its full version takes the guidance as an input;
                // the few-step one has no such layer. The editing versions take in a wider picture.
                if pooledPrompt, promptWidths.contains(4096), pictureWidths.contains(64) { return (.flux1, !guidance) }
                // FLUX.2 klein 4B reads prompts with Qwen3 4B, three layers of it side by side; the 9B model with Qwen3 8B.
                if !pooledPrompt, promptWidths.contains(7680), pictureWidths.contains(128) { return (.flux2Klein4B, nil) }
                if !pooledPrompt, promptWidths.contains(12288), pictureWidths.contains(128) { return (.flux2Klein9B, nil) }
                // LongCat Image is laid out like FLUX.1 too, with prompts 3584 wide. It is not offered: its editing
                // model drew noise with the image engine when it was tried, with and without the schedule shift.
                return nil
            }
            // FLUX.3 Klein, which reads prompts with Qwen3-VL 4B, eight layers of it side by side.
            if modeBlocks, singleBlocks, promptWidths.contains(20480) { return (.flux3Klein, nil) }
            // Qwen Image, which reads prompts with Qwen2.5-VL 7B too. The model that draws from a prompt and the three
            // editing releases hold the same layers. Files of the third release (2511), and of models built on it,
            // carry an empty marker that says how the picture to change is to be shown to them. That release is the
            // one that was tried, so the marker is what is looked for.
            if plainBlocks, promptNorm, editsFromClean, promptWidths.contains(3584), pictureWidths.contains(64) { return (.qwenImageEdit, nil) }
            // MOSS-Image, which reads prompts with Qwen3.5 9B (4096 wide) and draws what the FLUX.2 decoder turns into
            // pixels (128 numbers a patch). Its layers are named for video, though it makes pictures.
            if sharedTiming, mossPromptWidths.contains(4096), mossPictureWidths.contains(128) { return (.mossImage, nil) }
            // Z-Image, which also reads prompts with Qwen3 4B. Lumina 2 has the same layers at another width.
            if captions, refiner, captionWidths.contains(2560) { return (.zImage, nil) }
            // Wan, which reads prompts with UMT5 (4096 wide). Its models differ in how wide their own layers are, and the
            // releases in how many numbers stand for a patch of a frame: 16 in, and 64 out for a patch of four, for
            // Wan 2.1, and 48 in and 192 out for the 5B model of Wan 2.2, whose decoder packs a clip more tightly.
            // GGUF files store the first layer flattened, so what it takes in is worked out from its size.
            if videoBlocks, !videoExtras, videoPromptWidths.contains(4096) {
                let size = videoInSizes.reduce(1, *)
                if videoPromptWidths.contains(3072), videoOutWidths.contains(192), size == 3072 * 48 * 4 { return (.wan22, nil) }
            }
            return nil
        }
    }

    // MARK: Reading files

    /// The most of a file's start that is read to find its tensor names.
    static let headerLimit = 8 << 20

    /// Reads a model file on this Mac. `nil` when it is neither GGUF nor safetensors.
    public static func read(fileAt url: URL) -> CheckpointContents? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let start = try? handle.read(upToCount: 1 << 20), start.count >= 16 else { return nil }
        if let wanted = SafetensorsHeader.byteCount(start), wanted > start.count, wanted <= headerLimit {
            try? handle.seek(toOffset: 0)
            guard let whole = try? handle.read(upToCount: wanted) else { return nil }
            return parse(whole)
        }
        if let contents = parse(start) { return contents }
        // A GGUF header does not say how long it is; a short read is the sign to read more.
        try? handle.seek(toOffset: 0)
        guard let more = try? handle.read(upToCount: headerLimit) else { return nil }
        return parse(more, acceptsPartial: true)
    }

    /// Reads a remote model file with one ranged request, or two when its header is long.
    public static func fetch(from url: URL, headers: [String: String] = [:], session: URLSession = .shared) async -> CheckpointContents? {
        guard let start = await RangedRead.start(of: url, headers: headers, maxBytes: 512 << 10, session: session), start.count >= 16 else { return nil }
        if let wanted = SafetensorsHeader.byteCount(start), wanted > start.count {
            guard wanted <= headerLimit, let whole = await RangedRead.start(of: url, headers: headers, maxBytes: wanted, session: session) else { return nil }
            return parse(whole)
        }
        if let contents = parse(start) { return contents }
        guard let more = await RangedRead.start(of: url, headers: headers, maxBytes: 3 << 20, session: session) else { return nil }
        return parse(more, acceptsPartial: true)
    }

    /// `acceptsPartial` classifies a GGUF file from the tensors that were read when the list was cut short.
    static func parse(_ data: Data, acceptsPartial: Bool = false) -> CheckpointContents? {
        if let header = SafetensorsHeader.parse(data) {
            var contents = classify(tensorNames: header.names, shapes: header.shapes)
            contents.precision = header.precision
            return contents
        }
        guard let meta = GGUFMetadata.parse(data, readsTensors: true) else { return nil }
        guard meta.hasAllTensorNames || (acceptsPartial && !meta.tensorNames.isEmpty) else { return nil }
        var contents = classify(tensorNames: meta.tensorNames, shapes: meta.tensorShapes)
        contents.precision = GGUFTensorType.dominant(in: meta.tensorTypes)
        return contents
    }
}

/// The start of a safetensors file: a length, then that many bytes of JSON describing every tensor.
enum SafetensorsHeader {
    /// How many bytes the length and the JSON take together, if this looks like a safetensors file.
    static func byteCount(_ data: Data) -> Int? {
        guard data.count >= 9 else { return nil }
        var length: UInt64 = 0
        for (index, byte) in data.prefix(8).enumerated() { length |= UInt64(byte) << (8 * UInt64(index)) }
        // The JSON starts straight after the length. A real header is never this large.
        guard length >= 2, length < 1 << 30, data[data.startIndex + 8] == UInt8(ascii: "{") else { return nil }
        return Int(length) + 8
    }

    /// The tensor names and the number type most of them use. `nil` when the header is not all there.
    static func parse(_ data: Data) -> (names: [String], precision: String?, shapes: [String: [Int]])? {
        guard let count = byteCount(data), data.count >= count,
              let object = try? JSONSerialization.jsonObject(with: data.subdata(in: (data.startIndex + 8)..<(data.startIndex + count))) as? [String: Any] else { return nil }
        var types: [String: Int] = [:]
        var names: [String] = []
        var shapes: [String: [Int]] = [:]
        names.reserveCapacity(object.count)
        for (name, value) in object where name != "__metadata__" {
            names.append(name)
            let entry = value as? [String: Any]
            if let type = entry?["dtype"] as? String { types[type, default: 0] += 1 }
            if GGUFMetadata.keepsShape(of: name), let shape = entry?["shape"] as? [NSNumber] { shapes[name] = shape.map(\.intValue) }
        }
        return (names, types.max { $0.value < $1.value }?.key, shapes)
    }
}

/// The numeric types GGUF stores tensors in, by the format's own numbering.
enum GGUFTensorType {
    private static let names: [UInt32: String] = [
        0: "F32", 1: "F16", 2: "Q4_0", 3: "Q4_1", 6: "Q5_0", 7: "Q5_1", 8: "Q8_0", 9: "Q8_1",
        10: "Q2_K", 11: "Q3_K", 12: "Q4_K", 13: "Q5_K", 14: "Q6_K", 15: "Q8_K", 30: "BF16",
    ]

    /// The type most of the tensors use, which is what a quantized file is named after.
    static func dominant(in counts: [UInt32: Int]) -> String? {
        counts.max { $0.value < $1.value }.flatMap { names[$0.key] }
    }
}

/// Describes how precisely a file stores its weights, for showing beside its size.
public enum ImagePrecision {
    public static func label(_ precision: String?) -> String? {
        guard let precision = precision?.uppercased() else { return nil }
        switch precision {
        case "F32": return "Full quality, 32-bit"
        case "F16", "BF16": return "Full quality, 16-bit"
        default: return Quantization.named(precision)?.qualityLabel ?? precision
        }
    }

    /// Bits per weight, for ordering versions of one model from smallest to best.
    public static func bits(_ precision: String?) -> Double? {
        guard let precision = precision?.uppercased() else { return nil }
        switch precision {
        case "F32": return 32
        case "F16", "BF16": return 16
        default: return Quantization.named(precision)?.bitsPerWeight
        }
    }
}
