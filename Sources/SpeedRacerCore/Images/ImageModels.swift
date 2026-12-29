import Foundation

/// What the app needs to know about one image model file.
public struct ImageModelSpec: Codable, Hashable, Sendable {
    public var bytes: Int64
    public var family: ImageFamily
    /// How the weights are stored, for example "Q8_0" or "F16".
    public var precision: String?
    /// True for models made to finish in a handful of steps (Turbo, Lightning, LCM and the like).
    public var isFewStep: Bool
    /// The edge of the square pictures this model was trained on, when it differs from its family's.
    public var edge: Int?

    public init(bytes: Int64, family: ImageFamily, precision: String? = nil, isFewStep: Bool = false, edge: Int? = nil) {
        self.bytes = bytes
        self.family = family
        self.precision = precision
        self.isFewStep = isFewStep
        self.edge = edge
    }

    /// The edge of the square pictures the model makes best. Other shapes keep about this many pixels.
    public var nativeEdge: Int { edge ?? family.nativeEdge }

    /// Stable Diffusion 2 came in two sizes whose files hold the same tensors, so the name has to say which.
    /// The larger was the main release; the smaller is marked as the base, or by its size.
    static func edge(for family: ImageFamily, name: String) -> Int? {
        guard family == .sd2 else { return nil }
        let lowered = name.lowercased()
        return ["512", "base", "turbo"].contains { lowered.contains($0) } ? nil : 768
    }

    /// Builds a spec from what a file holds and what it is called. `nil` when the app cannot make pictures with the file.
    public init?(contents: CheckpointContents, name: String, bytes: Int64) {
        guard contents.isRunnable, var family = contents.family else { return nil }
        let lowered = name.lowercased()
        // FLUX.1's editing model has the same layers as the ordinary one, so its name has to say which it is.
        if family == .flux1, lowered.contains("kontext") { family = .flux1Kontext }
        if !family.isSingleFile, Self.untriedPackings.contains(where: { lowered.contains($0) }) { return nil }
        // The two Z-Image models hold the same layers, so the name has to say which one this is. Only the
        // few-step one is offered: the full model drew blank pictures with the image engine when it was tried.
        if family == .zImage, !lowered.contains("turbo") { return nil }
        // FastWan is the 5B model of Wan 2.2 taught to finish a clip in three steps. It holds the same layers as the
        // model it was made from, so the name has to say which one this is, and it is the only one offered. Tried with the
        // image engine on an M3 Pro, at 832 by 480: FastWan made two seconds of clip in 50 seconds. The model as released
        // took seven minutes over a second and a half at twenty steps, and its clip came out washed out. The small
        // model of Wan 2.1 (1.3B) works on four times as many patches a frame and did not finish a clip in the time given it.
        if family == .wan22, !lowered.contains("fastwan") { return nil }
        let fewStep: Bool
        switch family {
        case .sd1, .sd2, .sdxl: fewStep = ImageRecipe.fewStepKind(in: name) != nil
        case .zImage: fewStep = true
        case .flux1: fewStep = contents.isFewStep ?? lowered.contains("schnell")
        // The few-step model is the main release; the slower one is marked as the base.
        case .flux2Klein4B, .flux2Klein9B, .flux3Klein: fewStep = !lowered.contains("base")
        case .flux1Kontext: fewStep = false
        // Repackagings with a speed-up folded in say so in their names.
        case .qwenImageEdit: fewStep = lowered.contains("lightning") || lowered.contains("rapid")
        case .wan22: fewStep = true
        // Both releases take the full number of steps. A model that someone taught to finish in a few holds the same
        // layers, so its name has to say so: "4step", "Turbo", "DMD".
        case .mossImage: fewStep = ImageRecipe.statedSteps(in: name) != nil || ImageRecipe.fewStepKind(in: name) != nil
        }
        self.init(bytes: bytes, family: family, precision: Quantization.parse(from: name)?.name ?? contents.precision,
                  isFewStep: fewStep, edge: Self.edge(for: family, name: name))
    }

    /// Ways of packing a newer model's weights that were made for other programs and particular graphics cards.
    /// The image engine has not been seen to run them, so they are not offered.
    static let untriedPackings = ["nvfp4", "convrot", "svdq", "nunchaku"]

    /// The size of everything the engine loads for this model: the file itself and the parts its family shares.
    public var loadedBytes: Int64 { bytes + family.companionBytes }
}

/// The settings a model works best with, which differ a great deal between kinds of model.
public struct ImageRecipe: Equatable, Sendable {
    public var steps: Int
    /// How closely the picture follows the prompt. Few-step models are built to run with 1.
    public var guidance: Double
    /// The engine's names for how each step is taken, when the model needs particular ones.
    public var sampler: String?
    public var scheduler: String?
    /// A setting of the schedule that some families need to be given. `nil` leaves it to the engine.
    public var flowShift: Double?
    /// The noise level each step starts from and the one the last step ends at, for a few-step model that was
    /// trained on particular ones. It fits `steps` only: with another number of steps the engine's own schedule is used.
    public var sigmas: [Double]?
    public var guidanceKind: GuidanceKind

    /// What the guidance setting does for a model, which decides whether it and the list of things to avoid are offered.
    public enum GuidanceKind: Equatable, Sendable {
        /// The engine draws each step twice, with and without the prompt, and pushes the picture toward the first.
        /// Things to avoid work, and a step takes twice as long once guidance is above 1.
        case prompt
        /// The model takes the guidance as a number and draws each step once. There is nothing to avoid with.
        case builtIn
        /// The model was made to run without guidance.
        case fixed
    }

    public init(steps: Int, guidance: Double, sampler: String? = nil, scheduler: String? = nil, flowShift: Double? = nil,
                sigmas: [Double]? = nil, guidanceKind: GuidanceKind = .prompt) {
        self.steps = steps
        self.guidance = guidance
        self.sampler = sampler
        self.scheduler = scheduler
        self.flowShift = flowShift
        self.sigmas = sigmas
        self.guidanceKind = guidanceKind
    }

    enum FewStepKind: Equatable { case turbo, lightning, consistency }

    private static let stepCount = try! NSRegularExpression(pattern: "(\\d{1,2})[ _-]?steps?", options: .caseInsensitive)

    static func fewStepKind(in name: String) -> FewStepKind? {
        let lowered = name.lowercased()
        if lowered.contains("lcm") || lowered.contains("dmd") { return .consistency }
        if lowered.contains("lightning") || lowered.contains("hyper") { return .lightning }
        if lowered.contains("turbo") { return .turbo }
        return nil
    }

    /// The starting settings for a model, from its kind and the hints in its name.
    public static func suggested(for spec: ImageModelSpec, name: String) -> ImageRecipe {
        // The newer families' settings are the image engine's own defaults for each.
        switch spec.family {
        case .zImage:
            return ImageRecipe(steps: 9, guidance: 1, sampler: "euler", guidanceKind: .fixed)
        case .flux1:
            return spec.isFewStep
                ? ImageRecipe(steps: 4, guidance: 1, sampler: "euler", guidanceKind: .fixed)
                : ImageRecipe(steps: 20, guidance: 3.5, sampler: "euler", guidanceKind: .builtIn)
        case .flux2Klein4B, .flux2Klein9B:
            return spec.isFewStep
                ? ImageRecipe(steps: 4, guidance: 1, sampler: "euler", guidanceKind: .fixed)
                : ImageRecipe(steps: 20, guidance: 4, sampler: "euler")
        case .flux3Klein:
            return spec.isFewStep
                ? ImageRecipe(steps: 16, guidance: 1, sampler: "euler", guidanceKind: .fixed)
                : ImageRecipe(steps: 20, guidance: 3.5, sampler: "euler")
        case .flux1Kontext:
            return ImageRecipe(steps: 20, guidance: 2.5, sampler: "euler", guidanceKind: .builtIn)
        case .qwenImageEdit:
            // A file with the Lightning speed-up folded in says how many steps it was made for.
            return spec.isFewStep
                ? ImageRecipe(steps: statedSteps(in: name) ?? 4, guidance: 1, sampler: "euler", flowShift: 3, guidanceKind: .fixed)
                : ImageRecipe(steps: 20, guidance: 2.5, sampler: "euler", flowShift: 3)
        case .wan22:
            // FastWan's three steps and the noise levels it was trained on, from the engine's guide.
            return ImageRecipe(steps: 3, guidance: 1, sampler: "lcm", sigmas: [1, 0.757, 0.522, 0], guidanceKind: .fixed)
        case .mossImage:
            // The publisher's guidance and sampler for both releases. The engine sets the schedule's shift (5) and leaves
            // one layer out of the half of each step that is drawn without the prompt, as the model was made to be run.
            // The publisher's 50 steps would take about 18 minutes on an M3 Pro, at 21 seconds a step, and were not tried:
            // 20 drew finished pictures there, lettering included, in 7½.
            // A few-step model runs without guidance, for the steps its name states.
            return spec.isFewStep
                ? ImageRecipe(steps: statedSteps(in: name) ?? 8, guidance: 1, sampler: "euler", guidanceKind: .fixed)
                : ImageRecipe(steps: 20, guidance: 3, sampler: "euler")
        case .sd1, .sd2, .sdxl:
            break
        }
        guard spec.isFewStep, let kind = fewStepKind(in: name) else {
            return ImageRecipe(steps: spec.family == .sdxl ? 25 : 20, guidance: 7)
        }
        // Names such as "Lightning_8step" say how many steps the model was made for.
        let steps = statedSteps(in: name) ?? (kind == .consistency ? 6 : 4)
        switch kind {
        case .turbo: return ImageRecipe(steps: steps, guidance: 1, sampler: "euler_a")
        case .lightning: return ImageRecipe(steps: steps, guidance: 1, sampler: "euler", scheduler: "sgm_uniform")
        case .consistency: return ImageRecipe(steps: steps, guidance: 1.5, sampler: "lcm")
        }
    }

    /// The number of steps a few-step model's name says it was made for, as in "Lightning_8step".
    static func statedSteps(in name: String) -> Int? {
        let range = NSRange(name.startIndex..., in: name)
        guard let match = stepCount.firstMatch(in: name, range: range), let found = Range(match.range(at: 1), in: name),
              let stated = Int(name[found]), (1...12).contains(stated) else { return nil }
        return stated
    }

    public static let stepRange = 1...60
    public static let guidanceRange = 1.0...15.0
}

/// The proportions a picture can have. Each keeps about the number of pixels the model was trained on.
public enum ImageShape: String, Codable, CaseIterable, Identifiable, Sendable {
    case square, portrait, landscape, tall, wide

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .square: return "Square"
        case .portrait: return "Portrait"
        case .landscape: return "Landscape"
        case .tall: return "Tall"
        case .wide: return "Wide"
        }
    }

    /// Sizes the SDXL family was trained on, at its 1024-pixel scale.
    private var trainedSize: (width: Int, height: Int) {
        switch self {
        case .square: return (1024, 1024)
        case .portrait: return (896, 1152)
        case .landscape: return (1152, 896)
        case .tall: return (768, 1344)
        case .wide: return (1344, 768)
        }
    }

    /// The picture size for a model family, in pixels. Both sides are multiples of eight, as the engine requires.
    public func size(for family: ImageFamily) -> (width: Int, height: Int) {
        family.makesVideo ? clipSize : size(edge: family.nativeEdge)
    }

    /// The picture size for one model, which can differ from its family's.
    public func size(for spec: ImageModelSpec) -> (width: Int, height: Int) {
        spec.family.makesVideo ? clipSize : size(edge: spec.nativeEdge)
    }

    /// The size of a clip's frames. The video models were trained at about 832 × 480, and take sides that are
    /// multiples of 32 only, so each shape is a size of its own and not a scaled picture size.
    var clipSize: (width: Int, height: Int) {
        switch self {
        case .square: return (640, 640)
        case .portrait: return (544, 736)
        case .landscape: return (736, 544)
        case .tall: return (480, 832)
        case .wide: return (832, 480)
        }
    }

    func size(edge: Int) -> (width: Int, height: Int) {
        let scale = Double(edge) / 1024
        func scaled(_ side: Int) -> Int { max(64, Int((Double(side) * scale / 8).rounded()) * 8) }
        return (scaled(trainedSize.width), scaled(trainedSize.height))
    }
}

/// How the rough look at a picture is shown while the picture is being made.
public enum ImagePreviewLook: String, Codable, CaseIterable, Identifiable, Sendable {
    /// As it comes.
    case shown
    /// Too soft to make anything out but colors and that it is getting on.
    case blurred
    /// Not at all: only how far it has got.
    case hidden

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .shown: return "Show It"
        case .blurred: return "Blur It"
        case .hidden: return "Hide It"
        }
    }
}

/// How pictures are made, as the user last set it.
public struct ImageSettings: Codable, Equatable, Sendable {
    public var selectedModelPath: String?
    /// An `sd-server` to use instead of the one the app installs.
    public var customEnginePath: String = ""
    /// Minutes the image model stays loaded after its last picture. 0 keeps it loaded.
    public var idleMinutes: Int = 5
    public var shape: ImageShape = .square
    /// `nil` uses what suits the model.
    public var steps: Int?
    /// `nil` uses what suits the model.
    public var guidance: Double?
    /// Things to keep out of the picture.
    public var negativePrompt: String = ""
    /// A fixed seed repeats a picture exactly. `nil` picks a new one each time.
    public var seed: Int?
    /// The add-ons turned on for each model, by the model's file path.
    public var addOns: [String: [ImageAddOnUse]] = [:]
    /// A folder that every new picture is also saved to, as a file named after its prompt. Empty keeps pictures in the gallery only.
    public var saveFolder: String = ""
    /// How long a clip is, in seconds, for the models that make clips.
    public var clipSeconds: Int = ClipLength.usual
    /// How a picture is shown in the window while it is being made. A phone has a choice of its own, which starts as this one.
    public var previewLook: ImagePreviewLook = .shown

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        selectedModelPath = try container.decodeIfPresent(String.self, forKey: .selectedModelPath)
        customEnginePath = try container.decodeIfPresent(String.self, forKey: .customEnginePath) ?? ""
        idleMinutes = try container.decodeIfPresent(Int.self, forKey: .idleMinutes) ?? 5
        shape = try container.decodeIfPresent(ImageShape.self, forKey: .shape) ?? .square
        steps = try container.decodeIfPresent(Int.self, forKey: .steps)
        guidance = try container.decodeIfPresent(Double.self, forKey: .guidance)
        negativePrompt = try container.decodeIfPresent(String.self, forKey: .negativePrompt) ?? ""
        seed = try container.decodeIfPresent(Int.self, forKey: .seed)
        addOns = try container.decodeIfPresent([String: [ImageAddOnUse]].self, forKey: .addOns) ?? [:]
        saveFolder = try container.decodeIfPresent(String.self, forKey: .saveFolder) ?? ""
        clipSeconds = try container.decodeIfPresent(Int.self, forKey: .clipSeconds) ?? ClipLength.usual
        // A look written by a later version that this one does not know is shown as it comes.
        previewLook = (try? container.decodeIfPresent(ImagePreviewLook.self, forKey: .previewLook)) ?? .shown
    }

    /// Seeds the engine takes. It reads a negative one as "pick at random".
    public static let seedRange = 0...Int(UInt32.max)
}

extension ImageRequest {
    /// The picture a model is asked for, from what the user set and what suits the model.
    public init(prompt: String, settings: ImageSettings, recipe: ImageRecipe, size: (width: Int, height: Int), addOns: [ImageAddOnUse] = []) {
        let chosen = settings.guidance ?? recipe.guidance
        self.init(prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                  width: size.width, height: size.height, steps: settings.steps ?? recipe.steps, guidance: 1,
                  seed: settings.seed ?? ImageRequest.randomSeed(), sampler: recipe.sampler, scheduler: recipe.scheduler)
        self.flowShift = recipe.flowShift
        // The trained noise levels are one for each step, so they go with the model's own number of steps only.
        if steps == recipe.steps { sigmas = recipe.sigmas }
        self.addOns = addOns
        switch recipe.guidanceKind {
        case .prompt:
            guidance = chosen
            negativePrompt = settings.negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        case .builtIn:
            builtInGuidance = chosen
        case .fixed:
            guidance = recipe.guidance
        }
    }

    /// The guidance as the user set it, whichever way the model takes it.
    public var shownGuidance: Double { builtInGuidance ?? guidance }
}

/// An image model file on this Mac that the image engine can load.
public struct InstalledImageModel: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public var url: URL
    public var name: String
    /// Where it came from: a repository's name, or the folder it sits in.
    public var source: String
    public var spec: ImageModelSpec
    /// True for files in the app's own folder, which the app may delete.
    public var isManaged: Bool
    /// Parts the model's family needs that are not on this Mac. The model cannot run until they are.
    public var missingParts: [ImageCompanion] = []
    /// What the model is for, by its tag on the hub it was downloaded from.
    public var task: ModelTask?

    public var recipe: ImageRecipe { ImageRecipe.suggested(for: spec, name: url.lastPathComponent) }
    public var files: ImageModelFiles { ImageModelFiles(model: url, family: spec.family) }
    public var isReady: Bool { missingParts.isEmpty }
}

/// What the app recorded about an image model it downloaded.
public struct ImageDownloadRecord: Codable, Sendable {
    public var name: String
    public var source: String
    public var spec: ImageModelSpec
    /// What the model is for, by its tag on the hub.
    public var task: ModelTask?
    /// True once the hub has been asked for the tag, so a model that has none is not asked about again.
    public var isTaskKnown: Bool?

    public init(name: String, source: String, spec: ImageModelSpec, task: ModelTask? = nil, isTaskKnown: Bool = false) {
        self.name = name
        self.source = source
        self.spec = spec
        self.task = task
        self.isTaskKnown = isTaskKnown ? true : nil
    }
}

public enum ImageLibrary {
    static let extensions: Set<String> = ["gguf", "safetensors"]
    /// Smaller files are add-ons (style adapters, decoders), never whole models.
    static let smallestModel: Int64 = 500_000_000

    /// Lists every image model that can be used: the app's downloads, plus whole models found in the user's folders.
    public static func scan(localFolders: [RepositoryConfig]) -> [InstalledImageModel] {
        AppPaths.ensure(AppPaths.imageModels)
        let records = JSONFile.load([String: ImageDownloadRecord].self, from: AppPaths.imageModelIndex) ?? [:]
        var seen = Set<String>()
        var result: [InstalledImageModel] = []

        // Parts and add-ons live under the same folder and are not models to pick.
        let apart = [AppPaths.imageParts, AppPaths.imageAddOns].map { $0.standardizedFileURL.path + "/" }
        for found in files(in: AppPaths.imageModels) where !apart.contains(where: { found.url.standardizedFileURL.path.hasPrefix($0) })
            && seen.insert(found.url.standardizedFileURL.path).inserted {
            if let record = records[found.relativePath] {
                var spec = record.spec
                spec.bytes = found.bytes
                result.append(InstalledImageModel(url: found.url, name: record.name, source: record.source, spec: spec, isManaged: true, task: record.task))
            } else if let spec = spec(of: found) {
                result.append(InstalledImageModel(url: found.url, name: found.label, source: "Added by hand", spec: spec, isManaged: true))
            }
        }
        for config in localFolders where config.kind == .localFolder {
            let folder = URL(fileURLWithPath: (config.location as NSString).expandingTildeInPath, isDirectory: true)
            for found in files(in: folder) where found.bytes >= smallestModel && seen.insert(found.url.standardizedFileURL.path).inserted {
                guard let spec = spec(of: found) else { continue }
                result.append(InstalledImageModel(url: found.url, name: found.label, source: config.name, spec: spec, isManaged: false))
            }
        }
        // Whether each shared part is here is looked up once, not once per model that needs it.
        var onDisk: [String: Bool] = [:]
        for index in result.indices {
            result[index].missingParts = result[index].spec.family.companions.filter { part in
                if let known = onDisk[part.id] { return !known }
                let here = part.isOnDisk
                onDisk[part.id] = here
                return !here
            }
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The shared parts on this Mac that the listed models use between them, and the helper files that they can use.
    public static func partsInUse(by models: [InstalledImageModel]) -> [ImageCompanion] {
        var seen = Set<String>()
        return (models.flatMap(\.spec.family.companions) + helperParts(for: models)).filter { seen.insert($0.id).inserted && $0.isOnDisk }
    }

    /// Every file of a helper that one of the listed models could use, whether it is on this Mac or not. See `ImageHelper`.
    public static func helperParts(for models: [InstalledImageModel]) -> [ImageCompanion] {
        var seen = Set<String>()
        let families = Set(models.map(\.spec.family))
        return ImageHelper.allCases.flatMap { helper in families.flatMap { helper.parts(for: $0) } }.filter { seen.insert($0.id).inserted }
    }

    /// The parts and helper files that only this model uses, which go when it is deleted.
    public static func partsFreed(byDeleting model: InstalledImageModel, among models: [InstalledImageModel]) -> [ImageCompanion] {
        guard model.isManaged else { return [] }
        let others = models.filter { $0.id != model.id }
        let kept = Set((others.flatMap(\.spec.family.companions) + helperParts(for: others)).map(\.id))
        return (model.spec.family.companions + helperParts(for: [model])).filter { !kept.contains($0.id) && $0.isOnDisk }
    }

    struct Found {
        var url: URL
        var relativePath: String
        var label: String
        var bytes: Int64
        var modified: Date?
    }

    static func files(in folder: URL) -> [Found] {
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey], options: [.skipsHiddenFiles]) else { return [] }
        let root = folder.standardizedFileURL.path
        var found: [Found] = []
        for case let url as URL in enumerator where extensions.contains(url.pathExtension.lowercased()) {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey])
            guard values?.isRegularFile == true else { continue }
            var relative = url.standardizedFileURL.path
            if relative.hasPrefix(root) { relative = String(relative.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
            found.append(Found(url: url, relativePath: relative, label: url.deletingPathExtension().lastPathComponent,
                               bytes: Int64(values?.fileSize ?? 0), modified: values?.contentModificationDate))
        }
        return found
    }

    /// Reading a header means opening a multi-gigabyte file, so each file is looked at once per change.
    private static let cache = HeaderCache()

    private final class HeaderCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: ImageModelSpec?] = [:]

        func spec(for key: String, read: () -> ImageModelSpec?) -> ImageModelSpec? {
            lock.lock()
            if let known = entries[key] {
                lock.unlock()
                return known
            }
            lock.unlock()
            let value = read()
            lock.lock()
            entries[key] = .some(value)
            lock.unlock()
            return value
        }
    }

    private static func spec(of found: Found) -> ImageModelSpec? {
        let key = "\(found.url.path)|\(found.bytes)|\(found.modified?.timeIntervalSince1970 ?? 0)"
        return cache.spec(for: key) {
            guard let contents = CheckpointContents.read(fileAt: found.url) else { return nil }
            return ImageModelSpec(contents: contents, name: found.url.lastPathComponent, bytes: found.bytes)
        }
    }

    public static func record(_ record: ImageDownloadRecord, forRelativePath path: String) {
        var records = JSONFile.load([String: ImageDownloadRecord].self, from: AppPaths.imageModelIndex) ?? [:]
        records[path] = record
        JSONFile.save(records, to: AppPaths.imageModelIndex)
    }

    /// Deletes a model the app downloaded, the shared parts no other model in `models` uses, and the folders left empty.
    public static func delete(_ model: InstalledImageModel, among models: [InstalledImageModel] = []) throws {
        guard model.isManaged else { return }
        let orphans = partsFreed(byDeleting: model, among: models)
        try FileManager.default.removeItem(at: model.url)
        removeEmptyFolders(from: model.url.deletingLastPathComponent())
        for part in orphans {
            try? FileManager.default.removeItem(at: part.localURL)
            removeEmptyFolders(from: part.folder)
        }
    }

    private static func removeEmptyFolders(from folder: URL) {
        var directory = folder
        let root = AppPaths.imageModels.standardizedFileURL.path
        while directory.standardizedFileURL.path != root, directory.standardizedFileURL.path.hasPrefix(root),
              (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: directory)
            directory = directory.deletingLastPathComponent()
        }
    }
}

// MARK: - Finding image models on a hub

/// One downloadable file the app can make pictures with: a whole model, or the picture network of a family whose other parts the app fetches.
public struct ImageVariant: Identifiable, Hashable, Sendable {
    public var id: String
    /// The file's name without its extension.
    public var label: String
    public var file: VariantFile
    public var spec: ImageModelSpec
    /// HTTP headers the download needs, such as an access token.
    public var headers: [String: String] = [:]

    public var bytes: Int64 { spec.bytes }
    public var recipe: ImageRecipe { ImageRecipe.suggested(for: spec, name: file.fileName) }
    /// The shared parts that would have to be fetched with the file.
    public var missingParts: [ImageCompanion] { spec.family.companions.filter { !$0.isOnDisk } }
}

public struct ImageModelDetail: Sendable {
    public var model: RepoModel
    public var variants: [ImageVariant]
    /// Model files in the repository that cannot make pictures by themselves, or that the app cannot run.
    public var unusableFiles: Int
    /// Why there is nothing to download, when there is nothing.
    public var note: String?
}

extension HuggingFaceRepository {
    private struct ImageListing: Decodable {
        struct Sibling: Decodable { var rfilename: String }
        var id: String
        var downloads: Int?
        var likes: Int?
        var lastModified: String?
        var pipeline_tag: String?
        var tags: [String]?
        var siblings: [Sibling]?
        var gguf: GGUF?

        struct GGUF: Decodable { var architecture: String? }
    }

    /// A family as a listing names it. The hub does not always say which size or release a model is, so `family` may be a
    /// sibling of the real one. Siblings can do the same things.
    struct ListedFamily: Equatable {
        var label: String
        var family: ImageFamily

        init(_ family: ImageFamily, label: String? = nil) {
            self.family = family
            self.label = label ?? family.label
        }
    }

    /// The hub's tags for the model families the app runs.
    private static let familyTags: [String: ListedFamily] = [
        "diffusers:StableDiffusionXLPipeline": ListedFamily(.sdxl, label: "SDXL"),
        "diffusers:StableDiffusionPipeline": ListedFamily(.sd1, label: "Stable Diffusion"),
        "diffusers:LatentConsistencyModelPipeline": ListedFamily(.sd1, label: "Stable Diffusion"),
        "diffusers:ZImagePipeline": ListedFamily(.zImage, label: "Z-Image"),
        "diffusers:FluxPipeline": ListedFamily(.flux1, label: "FLUX.1"),
        "diffusers:Flux2KleinPipeline": ListedFamily(.flux2Klein4B, label: "FLUX.2 klein"),
        "diffusers:FluxKontextPipeline": ListedFamily(.flux1Kontext, label: "FLUX.1 Kontext"),
        "diffusers:QwenImageEditPlusPipeline": ListedFamily(.qwenImageEdit, label: "Qwen Image Edit"),
    ]

    /// Names the family of a repository that says which model it was made from, as repacked models do.
    static func family(fromBaseModels tags: [String]) -> ListedFamily? {
        let bases = tags.filter { $0.hasPrefix("base_model:") }.map { $0.lowercased() }
        if bases.contains(where: { $0.contains("z-image-turbo") }) { return ListedFamily(.zImage, label: "Z-Image Turbo") }
        if bases.contains(where: { $0.contains("flux.2-klein") && $0.contains("4b") }) { return ListedFamily(.flux2Klein4B, label: "FLUX.2 klein") }
        if bases.contains(where: { $0.contains("flux.2-klein") && $0.contains("9b") }) { return ListedFamily(.flux2Klein9B) }
        // FLUX.3 Klein is published beside a small language model that rewrites prompts for it, which is not an image model.
        if bases.contains(where: { $0.contains("flux-3-image-klein") && !$0.contains("-pup") && !$0.contains("upsampler") }) { return ListedFamily(.flux3Klein) }
        if bases.contains(where: { $0.contains("flux.1-kontext") }) { return ListedFamily(.flux1Kontext) }
        if bases.contains(where: { $0.contains("flux.1-schnell") || $0.contains("flux.1-dev") }) { return ListedFamily(.flux1, label: "FLUX.1") }
        if bases.contains(where: { $0.contains("qwen-image-edit-2511") }) { return ListedFamily(.qwenImageEdit) }
        if bases.contains(where: { $0.contains("/moss-image-base") || $0.contains("/moss-image-sft") }) { return ListedFamily(.mossImage) }
        // FastWan, the one model that makes clips here. The model it was made from is filed under its own name, and is not offered.
        if bases.contains(where: { $0.contains("fastwan2.2-ti2v-5b") }) { return ListedFamily(.wan22, label: Self.filmingLabel) }
        return nil
    }

    /// Names the family of a repository of video models that does not say what it was made from, by its own name.
    /// FastWan is mostly published that way.
    static func videoFamily(named id: String) -> ListedFamily? {
        let name = id.lowercased()
        return name.contains("fastwan") && name.contains("ti2v-5b") ? ListedFamily(.wan22, label: filmingLabel) : nil
    }

    /// How the hub lists the model that makes clips: under the model it was made from, and by its name.
    private static let filmingFilters = ["base_model:quantized:FastVideo/FastWan2.2-TI2V-5B-FullAttn-Diffusers"]
    private static let filmingName = "FastWan2.2-TI2V-5B"
    private static let filmingLabel = "FastWan 2.2"

    /// How the hub lists the models for changing pictures, whatever tag their uploaders gave them: the originals by the pipeline
    /// they are for, and those made from them by the model they come from. Repacked ones are filed as made from it in either way.
    private static let editingFilters = ["diffusers:Flux2KleinPipeline", "diffusers:FluxKontextPipeline"] + [
        "black-forest-labs/FLUX.2-klein-4B", "black-forest-labs/FLUX.2-klein-9B", "black-forest-labs/flux-3-image-klein",
        "black-forest-labs/FLUX.1-Kontext-dev", "Qwen/Qwen-Image-Edit-2511",
    ].flatMap { ["base_model:quantized:" + $0, "base_model:finetune:" + $0] }

    /// Where a shared part is downloaded from on this hub.
    public func url(for part: ImageCompanion) -> URL? {
        func encoded(_ text: String) -> String {
            text.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
        }
        return URL(string: "\(base)/\(encoded(part.repository))/resolve/\(part.revision)/\(encoded(part.path))?download=true")
    }

    /// The headers a download from this hub needs, such as an access token.
    public var downloadHeaders: [String: String] { headers }

    /// Tags for things that are filed under image generation but are not models to generate with.
    private static let addOnTags: Set<String> = ["lora", "controlnet", "textual_inversion", "ip-adapter", "t2i-adapter"]

    /// Names of repositories and files that say a model is packed for another program, or is only the part that reads the prompt.
    /// The hub lists them under the model they were made from, and the app would turn them down one by one.
    private static let otherProgramMarks = ["nunchaku", "svdq", "mflux", "mlx", "df11", "sdnq", "exl3", "bnb-4bit", "nvfp4", "openflm", "ilgpu", "sglang"]
    private static let promptReaderMark = "text-encoder"

    static func isForOtherPrograms(_ name: String) -> Bool {
        let name = name.lowercased().replacingOccurrences(of: "_", with: "-")
        return isPromptReader(name) || otherProgramMarks.contains { name.contains($0) }
    }

    private static func isPromptReader(_ name: String) -> Bool { name.lowercased().replacingOccurrences(of: "_", with: "-").contains(promptReaderMark) }

    /// Folders a repository keeps a model's separate parts in.
    static let partFolders: Set<String> = [
        "unet", "vae", "vae_encoder", "vae_decoder", "text_encoder", "text_encoder_2", "text_encoder_3", "transformer",
        "tokenizer", "tokenizer_2", "scheduler", "safety_checker", "feature_extractor", "image_encoder", "controlnet",
        // The same in the layout of another program that many repositories are packed for.
        "text_encoders", "clip", "clip_vision", "loras",
    ]

    /// True for a path that could be a single-file model, going by its name and place alone.
    static func mayBeWholeImageModel(_ path: String) -> Bool {
        let lowered = path.lowercased()
        guard ImageLibrary.extensions.contains((lowered as NSString).pathExtension) else { return false }
        let folders = lowered.split(separator: "/").dropLast()
        if folders.contains(where: { partFolders.contains(String($0)) }) { return false }
        let name = (lowered as NSString).lastPathComponent
        // These work only with a mask, beside another model, or as an add-on, whatever else the file holds.
        return !["inpaint", "lora", "refiner", "controlnet"].contains { name.contains($0) }
    }

    /// Searches the hub for image models the app may be able to run.
    ///
    /// An empty query lists the most downloaded models of the families the app runs, and the
    /// repacked models that most of the newer families are downloaded as. `purpose` keeps to models that can do one thing.
    public func searchImageModels(_ query: String, for purpose: ImageModelPurpose? = nil) async throws -> [RepoModel] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // The hub's general list is mostly models that come in several files, so the starting list asks by family.
        // Models made for changing a picture are filed apart from those that draw from a prompt, under two headings,
        // and one repacked model in eight has no tag at all.
        // Models that make clips are filed under two more, and the quickest of them mostly under none, so it is asked for by name.
        var asked: [(filter: String?, task: String?, name: String?)]
        if !trimmed.isEmpty, purpose == .filming {
            asked = [(nil, "text-to-video", nil), (nil, "image-to-video", nil), ("gguf", nil, nil)]
        } else if !trimmed.isEmpty {
            asked = [(nil, "text-to-image", nil), (nil, "image-to-image", nil), (nil, "image-text-to-image", nil), ("gguf", nil, nil),
                     (nil, "text-to-video", nil), (nil, "image-to-video", nil)]
        } else if purpose == .changing {
            asked = [("gguf", "image-to-image", nil), ("gguf", "image-text-to-image", nil)] + Self.editingFilters.map { ($0, nil, nil) }
        } else if purpose == .filming {
            asked = [("gguf", nil, Self.filmingName)] + Self.filmingFilters.map { ($0, nil, nil) }
        } else {
            asked = [("diffusers:StableDiffusionXLPipeline", "text-to-image", nil), ("diffusers:StableDiffusionPipeline", "text-to-image", nil),
                     ("gguf", "text-to-image", nil), ("gguf", "image-to-image", nil), ("gguf", "image-text-to-image", nil)]
            if purpose == nil { asked += [("gguf", nil, Self.filmingName)] + Self.filmingFilters.map { ($0, nil, nil) } }
        }
        let answers = await withTaskGroup(of: (Int, Result<[ImageListing], Error>).self) { group in
            for (index, heading) in asked.enumerated() {
                group.addTask {
                    do { return (index, .success(try await imageListings(search: heading.name ?? trimmed, filter: heading.filter, task: heading.task))) } catch { return (index, .failure(error)) }
                }
            }
            var answers: [Int: Result<[ImageListing], Error>] = [:]
            for await (index, answer) in group { answers[index] = answer }
            return answers
        }
        // The first heading is where most models are. The others add to it when they can be had.
        var listings = try answers[0]?.get() ?? []
        for index in asked.indices.dropFirst() { listings += (try? answers[index]?.get()) ?? [] }
        var seen = Set<String>()
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return listings
            .sorted { ($0.downloads ?? 0) > ($1.downloads ?? 0) }
            .compactMap { listing in
                guard seen.insert(listing.id).inserted else { return nil }
                let tags = listing.tags ?? []
                if tags.contains(where: { Self.addOnTags.contains($0.lowercased()) }) { return nil }
                // Someone who types a name may mean one of these, and some hold a file that runs here as well.
                if trimmed.isEmpty ? Self.isForOtherPrograms(listing.id) : Self.isPromptReader(listing.id) { return nil }
                // Language models that write or read an image model's prompts are listed as made from it too.
                let task = ModelTask(listing.pipeline_tag)
                if let task, task.use != .pictures, task.use != .video { return nil }
                if task == nil, let network = listing.gguf?.architecture, !Self.pictureNetworks.contains(network), network != Self.videoNetwork { return nil }
                // A repository tagged for another family's pipeline holds a model in parts.
                let pipelines = tags.filter { $0.hasPrefix("diffusers:") }
                var family = pipelines.compactMap { Self.familyTags[$0] }.first ?? Self.family(fromBaseModels: tags)
                // A video model without a word about where it comes from is known by its name, when it is one of the two that are run.
                if family == nil, task?.use != .pictures { family = Self.videoFamily(named: listing.id) }
                // Both sizes of FLUX.2 klein are for the same pipeline.
                if family?.family == .flux2Klein4B, listing.id.lowercased().contains("9b") { family = ListedFamily(.flux2Klein9B) }
                if let family {
                    if let purpose, !purpose.suits(family.family) { return nil }
                } else {
                    // The starting list is for browsing, so it keeps to families the app is known to run. A search shows whatever
                    // matches, as long as it is filed as an image model, and as one for the purpose that is looked for. Without a tag,
                    // the network has to be one that draws, and there is no telling its purpose.
                    let isFiled = task.map { purpose?.suits($0) ?? true } ?? (purpose == nil && listing.gguf?.architecture != nil)
                    guard pipelines.isEmpty, !trimmed.isEmpty, isFiled else { return nil }
                }
                guard let files = listing.siblings, files.contains(where: { Self.mayBeWholeImageModel($0.rfilename) && !Self.isForOtherPrograms($0.rfilename) }) else { return nil }

                let parts = listing.id.split(separator: "/", maxSplits: 1).map(String.init)
                var model = RepoModel(id: listing.id, repositoryID: config.id, name: parts.last ?? listing.id, author: parts.count > 1 ? parts[0] : nil)
                model.downloads = listing.downloads
                model.likes = listing.likes
                model.lastModified = listing.lastModified.flatMap(dates.date(from:))
                model.architecture = family?.label
                model.task = task
                model.webURL = URL(string: base + "/" + listing.id)
                return model
            }
    }

    private func imageListings(search: String, filter: String?, task: String?) async throws -> [ImageListing] {
        guard var components = URLComponents(string: base + "/api/models") else {
            throw RepositoryError("“\(config.location)” is not a valid hub address.")
        }
        var items = [
            URLQueryItem(name: "sort", value: "downloads"),
            URLQueryItem(name: "direction", value: "-1"),
            URLQueryItem(name: "limit", value: "50"),
        ]
        for field in ["downloads", "likes", "lastModified", "pipeline_tag", "tags", "siblings", "gguf"] {
            items.append(URLQueryItem(name: "expand[]", value: field))
        }
        if let task { items.append(URLQueryItem(name: "pipeline_tag", value: task)) }
        if let filter { items.append(URLQueryItem(name: "filter", value: filter)) }
        if !search.isEmpty { items.append(URLQueryItem(name: "search", value: search)) }
        components.queryItems = items
        guard let url = components.url else { throw RepositoryError("“\(config.location)” is not a valid hub address.") }
        let (data, response) = try await HTTP.get(url, headers: headers)
        guard response.statusCode == 200 else {
            throw RepositoryError(HTTP.describe(status: response.statusCode, host: url.host))
        }
        do {
            return try JSONDecoder().decode([ImageListing].self, from: data)
        } catch {
            throw RepositoryError("\(url.host ?? "The server") did not answer like a Hugging Face–compatible hub.")
        }
    }

    private struct ImageTreeEntry: Decodable {
        var type: String
        var path: String
        var size: Int64?
    }

    /// The most files whose headers are read for one repository.
    private static let inspectionLimit = 16

    /// The order candidate files are looked at in, which matters in a repository with more than are read.
    /// Files at the top come first: that is where whole models are kept. A repository that keeps each
    /// release in a folder of its own ("v5", "v23") has its newest looked at first.
    static func isInspectedFirst(_ a: String, _ b: String) -> Bool {
        let depthA = a.filter { $0 == "/" }.count, depthB = b.filter { $0 == "/" }.count
        if depthA != depthB { return depthA < depthB }
        switch (release(ofFolderIn: a), release(ofFolderIn: b)) {
        case let (releaseA?, releaseB?) where releaseA != releaseB: return releaseB.lexicographicallyPrecedes(releaseA)
        case (.some, nil): return true
        case (nil, .some): return false
        default: return a < b
        }
    }

    /// The numbers of a folder named for a release, such as [18, 1] for "v18.1/model.gguf". `nil` for any other folder.
    private static func release(ofFolderIn path: String) -> [Int]? {
        let folders = path.split(separator: "/").dropLast()
        guard var name = folders.last?.lowercased() else { return nil }
        if name.hasPrefix("v") { name.removeFirst() }
        let numbers = name.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return numbers.isEmpty || numbers.contains(nil) ? nil : numbers.compactMap { $0 }
    }

    /// Lists the files of a repository that are whole image models, by reading the start of each candidate.
    public func imageDetail(of model: RepoModel) async throws -> ImageModelDetail {
        let encodedID = model.id.split(separator: "/").map { part in
            part.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(part)
        }.joined(separator: "/")
        guard let url = URL(string: base + "/api/models/" + encodedID + "/tree/main?recursive=true") else {
            throw RepositoryError("Could not build the address for \(model.id).")
        }
        let (data, response) = try await HTTP.get(url, headers: headers)
        guard response.statusCode == 200 else {
            throw RepositoryError(HTTP.describe(status: response.statusCode, host: url.host))
        }
        guard let entries = try? JSONDecoder().decode([ImageTreeEntry].self, from: data) else {
            throw RepositoryError("Could not read the file list of \(model.id).")
        }
        let modelFiles = entries.filter { $0.type == "file" && ImageLibrary.extensions.contains(($0.path.lowercased() as NSString).pathExtension) }
        let candidates = modelFiles
            .filter { ($0.size ?? 0) >= ImageLibrary.smallestModel && Self.mayBeWholeImageModel($0.path) }
            .sorted { Self.isInspectedFirst($0.path, $1.path) }
            .prefix(Self.inspectionLimit)

        let requestHeaders = headers
        let folder = "\(base)/\(encodedID)/resolve/main/"
        let inspected: [ImageVariant?] = await withTaskGroup(of: (Int, ImageVariant?).self) { group in
            for (index, entry) in candidates.enumerated() {
                group.addTask {
                    guard let fileURL = URL(string: "\(folder)\(Self.encoded(entry.path))?download=true"),
                          let contents = await CheckpointContents.fetch(from: fileURL, headers: requestHeaders) else { return (index, nil) }
                    let fileName = (entry.path as NSString).lastPathComponent
                    guard let spec = ImageModelSpec(contents: contents, name: fileName, bytes: entry.size ?? 0) else { return (index, nil) }
                    let file = VariantFile(url: fileURL, fileName: fileName, bytes: entry.size ?? 0)
                    return (index, ImageVariant(id: "image:\(model.id)/\(entry.path)", label: (fileName as NSString).deletingPathExtension,
                                                file: file, spec: spec, headers: requestHeaders))
                }
            }
            var results = [ImageVariant?](repeating: nil, count: candidates.count)
            for await (index, variant) in group { results[index] = variant }
            return results
        }
        let variants = inspected.compactMap { $0 }.sorted { $0.bytes < $1.bytes }
        var note: String?
        if modelFiles.isEmpty {
            note = "This repository has no model files in a format the image engine loads (safetensors or GGUF)."
        } else if variants.isEmpty, let first = candidates.first, let fileURL = URL(string: "\(folder)\(Self.encoded(first.path))?download=true"),
                  await RangedRead.isRefused(fileURL, headers: requestHeaders) {
            // The hub lists the files of such a repository for everyone, so only a request for one of them tells.
            note = "\(config.name) gives these files only to people who have agreed to the publisher's terms. Agree to them on the model's page and add an access token "
                + "to \(config.name) in Models, or look for the same model from another publisher."
        } else if variants.isEmpty {
            note = "Nothing here is a model SpeedRacer can run. The files are add-ons, parts that go with another file, or a family it does not run yet."
        }
        return ImageModelDetail(model: model, variants: variants, unusableFiles: modelFiles.count - variants.count, note: note)
    }
}
