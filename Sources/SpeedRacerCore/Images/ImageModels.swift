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

    /// Builds a spec from what a file holds and what it is called. `nil` when the file cannot make pictures alone.
    public init?(contents: CheckpointContents, name: String, bytes: Int64) {
        guard contents.isComplete, let family = contents.family else { return nil }
        self.init(bytes: bytes, family: family, precision: Quantization.parse(from: name)?.name ?? contents.precision,
                  isFewStep: ImageRecipe.fewStepKind(in: name) != nil, edge: Self.edge(for: family, name: name))
    }
}

/// The settings a model works best with, which differ a great deal between kinds of model.
public struct ImageRecipe: Equatable, Sendable {
    public var steps: Int
    /// How closely the picture follows the prompt. Few-step models are built to run with 1.
    public var guidance: Double
    /// The engine's names for how each step is taken, when the model needs particular ones.
    public var sampler: String?
    public var scheduler: String?

    public init(steps: Int, guidance: Double, sampler: String? = nil, scheduler: String? = nil) {
        self.steps = steps
        self.guidance = guidance
        self.sampler = sampler
        self.scheduler = scheduler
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
        guard spec.isFewStep, let kind = fewStepKind(in: name) else {
            return ImageRecipe(steps: spec.family == .sdxl ? 25 : 20, guidance: 7)
        }
        // Names such as "Lightning_8step" say how many steps the model was made for.
        var steps = kind == .consistency ? 6 : 4
        let range = NSRange(name.startIndex..., in: name)
        if let match = stepCount.firstMatch(in: name, range: range), let found = Range(match.range(at: 1), in: name),
           let stated = Int(name[found]), (1...12).contains(stated) {
            steps = stated
        }
        switch kind {
        case .turbo: return ImageRecipe(steps: steps, guidance: 1, sampler: "euler_a")
        case .lightning: return ImageRecipe(steps: steps, guidance: 1, sampler: "euler", scheduler: "sgm_uniform")
        case .consistency: return ImageRecipe(steps: steps, guidance: 1.5, sampler: "lcm")
        }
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
        size(edge: family.nativeEdge)
    }

    /// The picture size for one model, which can differ from its family's.
    public func size(for spec: ImageModelSpec) -> (width: Int, height: Int) {
        size(edge: spec.nativeEdge)
    }

    func size(edge: Int) -> (width: Int, height: Int) {
        let scale = Double(edge) / 1024
        func scaled(_ side: Int) -> Int { max(64, Int((Double(side) * scale / 8).rounded()) * 8) }
        return (scaled(trainedSize.width), scaled(trainedSize.height))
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
    }

    /// Seeds the engine takes. It reads a negative one as "pick at random".
    public static let seedRange = 0...Int(UInt32.max)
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

    public var recipe: ImageRecipe { ImageRecipe.suggested(for: spec, name: url.lastPathComponent) }
}

/// What the app recorded about an image model it downloaded.
public struct ImageDownloadRecord: Codable, Sendable {
    public var name: String
    public var source: String
    public var spec: ImageModelSpec

    public init(name: String, source: String, spec: ImageModelSpec) {
        self.name = name
        self.source = source
        self.spec = spec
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

        for found in files(in: AppPaths.imageModels) where seen.insert(found.url.standardizedFileURL.path).inserted {
            if let record = records[found.relativePath] {
                var spec = record.spec
                spec.bytes = found.bytes
                result.append(InstalledImageModel(url: found.url, name: record.name, source: record.source, spec: spec, isManaged: true))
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
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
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

    /// Deletes a model the app downloaded, and the folders left empty by it.
    public static func delete(_ model: InstalledImageModel) throws {
        guard model.isManaged else { return }
        try FileManager.default.removeItem(at: model.url)
        var directory = model.url.deletingLastPathComponent()
        let root = AppPaths.imageModels.standardizedFileURL.path
        while directory.standardizedFileURL.path != root, directory.standardizedFileURL.path.hasPrefix(root),
              (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: directory)
            directory = directory.deletingLastPathComponent()
        }
    }
}

// MARK: - Finding image models on a hub

/// One downloadable file that is a whole image model.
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
        var tags: [String]?
        var siblings: [Sibling]?
    }

    /// The hub's tags for the model families the app runs from one file.
    private static let familyTags: [String: String] = [
        "diffusers:StableDiffusionXLPipeline": "SDXL",
        "diffusers:StableDiffusionPipeline": "Stable Diffusion",
        "diffusers:LatentConsistencyModelPipeline": "Stable Diffusion",
    ]

    /// Tags for things that are filed under image generation but are not models to generate with.
    private static let addOnTags: Set<String> = ["lora", "controlnet", "textual_inversion", "ip-adapter", "t2i-adapter"]

    /// Folders a repository keeps a model's separate parts in.
    static let partFolders: Set<String> = [
        "unet", "vae", "vae_encoder", "vae_decoder", "text_encoder", "text_encoder_2", "text_encoder_3", "transformer",
        "tokenizer", "tokenizer_2", "scheduler", "safety_checker", "feature_extractor", "image_encoder", "controlnet",
    ]

    /// True for a path that could be a single-file model, going by its name and place alone.
    static func mayBeWholeImageModel(_ path: String) -> Bool {
        let lowered = path.lowercased()
        guard ImageLibrary.extensions.contains((lowered as NSString).pathExtension) else { return false }
        let folders = lowered.split(separator: "/").dropLast()
        if folders.contains(where: { partFolders.contains(String($0)) }) { return false }
        let name = (lowered as NSString).lastPathComponent
        // These work only with a mask or as an add-on, whatever else the file holds.
        return !["inpaint", "lora", "refiner", "controlnet"].contains { name.contains($0) }
    }

    /// Searches the hub for image models that come as one file.
    ///
    /// An empty query lists the most downloaded models of the families the app runs.
    public func searchImageModels(_ query: String) async throws -> [RepoModel] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // The hub's general list is mostly models that come in several files, so the starting list asks by family.
        let filters: [String?] = trimmed.isEmpty ? ["diffusers:StableDiffusionXLPipeline", "diffusers:StableDiffusionPipeline"] : [nil]
        var listings: [ImageListing] = []
        for filter in filters {
            listings += try await imageListings(search: trimmed, filter: filter)
        }
        var seen = Set<String>()
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return listings
            .sorted { ($0.downloads ?? 0) > ($1.downloads ?? 0) }
            .compactMap { listing in
                guard seen.insert(listing.id).inserted else { return nil }
                let tags = listing.tags ?? []
                if tags.contains(where: { Self.addOnTags.contains($0.lowercased()) }) { return nil }
                // A repository tagged for another family's pipeline holds a model in parts.
                let pipelines = tags.filter { $0.hasPrefix("diffusers:") }
                let family = pipelines.compactMap { Self.familyTags[$0] }.first
                if !pipelines.isEmpty, family == nil { return nil }
                guard let files = listing.siblings, files.contains(where: { Self.mayBeWholeImageModel($0.rfilename) }) else { return nil }

                let parts = listing.id.split(separator: "/", maxSplits: 1).map(String.init)
                var model = RepoModel(id: listing.id, repositoryID: config.id, name: parts.last ?? listing.id, author: parts.count > 1 ? parts[0] : nil)
                model.downloads = listing.downloads
                model.likes = listing.likes
                model.lastModified = listing.lastModified.flatMap(dates.date(from:))
                model.architecture = family
                model.task = "text-to-image"
                model.webURL = URL(string: base + "/" + listing.id)
                return model
            }
    }

    private func imageListings(search: String, filter: String?) async throws -> [ImageListing] {
        guard var components = URLComponents(string: base + "/api/models") else {
            throw RepositoryError("“\(config.location)” is not a valid hub address.")
        }
        var items = [
            URLQueryItem(name: "pipeline_tag", value: "text-to-image"),
            URLQueryItem(name: "sort", value: "downloads"),
            URLQueryItem(name: "direction", value: "-1"),
            URLQueryItem(name: "limit", value: "50"),
        ]
        for field in ["downloads", "likes", "lastModified", "tags", "siblings"] {
            items.append(URLQueryItem(name: "expand[]", value: field))
        }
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
        // Files at the top of the repository first: that is where whole models are kept.
        let candidates = modelFiles
            .filter { ($0.size ?? 0) >= ImageLibrary.smallestModel && Self.mayBeWholeImageModel($0.path) }
            .sorted { ($0.path.filter { $0 == "/" }.count, $0.path) < ($1.path.filter { $0 == "/" }.count, $1.path) }
            .prefix(Self.inspectionLimit)

        let requestHeaders = headers
        let base = base
        let inspected: [ImageVariant?] = await withTaskGroup(of: (Int, ImageVariant?).self) { group in
            for (index, entry) in candidates.enumerated() {
                group.addTask {
                    let encoded = entry.path.split(separator: "/").map {
                        $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
                    }.joined(separator: "/")
                    guard let fileURL = URL(string: "\(base)/\(encodedID)/resolve/main/\(encoded)?download=true"),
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
        if variants.isEmpty {
            note = modelFiles.isEmpty
                ? "This repository has no model files in a format the image engine loads (safetensors or GGUF)."
                : "Nothing here can make pictures by itself. The files are parts of a model, add-ons, or a kind of model SpeedRacer does not run yet."
        }
        return ImageModelDetail(model: model, variants: variants, unusableFiles: modelFiles.count - variants.count, note: note)
    }
}
