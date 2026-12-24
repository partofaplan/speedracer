import Foundation

/// Hugging Face and servers that implement the same hub API.
public struct HuggingFaceRepository: ModelRepository {
    public let config: RepositoryConfig

    public init(config: RepositoryConfig) { self.config = config }

    public var searchPrompt: String { "Search models, e.g. “llama 8b” or “qwen coder”" }

    var base: String {
        var text = config.location.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    var headers: [String: String] {
        guard let token = config.token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else { return [:] }
        return ["Authorization": "Bearer \(token)"]
    }

    /// Kinds of GGUF model that are not for chatting.
    private static let nonChatTasks: Set<String> = [
        "feature-extraction", "sentence-similarity", "text-to-image", "image-to-image", "text-to-video",
        "image-to-video", "text-to-speech", "text-to-audio", "automatic-speech-recognition",
        "text-ranking", "fill-mask", "image-classification", "audio-classification",
    ]
    /// Kinds that are often packed for other programs. One is listed only when the hub names a network for it that can chat.
    private static let doubtfulTasks: Set<String> = ["translation", "image-text-to-video"]

    /// Networks that draw pictures, by the name in their files.
    static let pictureNetworks: Set<String> = [
        "flux", "qwen_image", "qwen_image21", "lumina2", "sd1", "sd2", "sd3", "sdxl", "auraflow", "aura", "hidream", "chroma", "krea2",
        "moss_image", "pig", "kandinsky-imagesr", "cosmos", "ideogram",
    ]
    /// The network of the video models the image engine is given, by the name in their files.
    static let videoNetwork = "wan"
    /// Networks that film, listen, speak or translate, which cannot chat either.
    private static let otherNetworks: Set<String> = [
        "wan", "ltxv", "ltx2", "hyvid", "mochi", "minimax_h3", "minimax_h3_causal", "t5", "t5encoder", "marian", "m2m100", "canary",
        "whisper", "parakeet", "audiocpp", "acestep-lm",
    ]
    /// Networks that turn a text into numbers, for searching and sorting.
    private static let embeddingNetworks: Set<String> = [
        "bert", "nomic-bert", "nomic-bert-moe", "modern-bert", "jina-bert-v2", "eurobert", "gemma-embedding", "gemma-embedding2",
    ]
    /// Parts of a name that say a repository holds nothing but models with such a network.
    private static let embeddingNames = ["embed", "bert", "rerank", "minilm", "bge-", "gte-", "e5-"]

    private struct Listing: Decodable {
        struct GGUF: Decodable {
            var total: Double?
            var architecture: String?
            var context_length: Int?
        }
        var id: String
        var downloads: Int?
        var likes: Int?
        var lastModified: String?
        var pipeline_tag: String?
        var gguf: GGUF?
    }

    /// Whether a listing is for someone who wants a model to chat with, going by its tag and its network.
    ///
    /// The hub names the network of one file only, and for some repositories none at all. One that holds several models may
    /// have a small one for searching as that file. A search for a name (`isByName`) finds it all the same, unless its own
    /// name or tag says that such models are all there is.
    private static func canChat(_ listing: Listing, isByName: Bool) -> Bool {
        let network = listing.gguf?.architecture
        if let tag = listing.pipeline_tag, nonChatTasks.contains(tag) || (network == nil && doubtfulTasks.contains(tag)) { return false }
        guard let network else { return true }
        if embeddingNetworks.contains(network) {
            let name = listing.id.lowercased()
            return isByName && ModelTask(listing.pipeline_tag)?.canWrite ?? true && !embeddingNames.contains(where: name.contains)
        }
        return !pictureNetworks.contains(network) && !otherNetworks.contains(network)
    }

    public func search(_ query: String, task: ModelTask?) async throws -> [RepoModel] {
        guard var components = URLComponents(string: base + "/api/models") else {
            throw RepositoryError("“\(config.location)” is not a valid hub address.")
        }
        var items = [
            URLQueryItem(name: "filter", value: "gguf"),
            URLQueryItem(name: "sort", value: "downloads"),
            URLQueryItem(name: "direction", value: "-1"),
            URLQueryItem(name: "limit", value: "50"),
        ]
        for field in ["gguf", "downloads", "likes", "pipeline_tag", "lastModified"] {
            items.append(URLQueryItem(name: "expand[]", value: field))
        }
        // The hub does the narrowing, so the list is the most downloaded models of that kind and not what is left of a mixed one.
        if let task { items.append(URLQueryItem(name: "pipeline_tag", value: task.tag)) }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { items.append(URLQueryItem(name: "search", value: trimmed)) }
        components.queryItems = items
        guard let url = components.url else { throw RepositoryError("“\(config.location)” is not a valid hub address.") }

        let (data, response) = try await HTTP.get(url, headers: headers)
        guard response.statusCode == 200 else {
            throw RepositoryError(HTTP.describe(status: response.statusCode, host: url.host))
        }
        let listings: [Listing]
        do {
            listings = try JSONDecoder().decode([Listing].self, from: data)
        } catch {
            throw RepositoryError("\(url.host ?? "The server") did not answer like a Hugging Face–compatible hub.")
        }
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return listings.compactMap { listing in
            // A mirror that does not know the filter answers with everything.
            if let task, listing.pipeline_tag != task.tag { return nil }
            guard Self.canChat(listing, isByName: !trimmed.isEmpty) else { return nil }
            let parts = listing.id.split(separator: "/", maxSplits: 1).map(String.init)
            var model = RepoModel(
                id: listing.id, repositoryID: config.id,
                name: parts.last ?? listing.id, author: parts.count > 1 ? parts[0] : nil)
            model.downloads = listing.downloads
            model.likes = listing.likes
            model.lastModified = listing.lastModified.flatMap(dates.date(from:))
            model.architecture = listing.gguf?.architecture
            model.trainedContext = listing.gguf?.context_length
            model.task = ModelTask(listing.pipeline_tag)
            model.webURL = URL(string: base + "/" + listing.id)
            (model.parameterCount, model.activeFraction) = Self.parameters(name: model.name, hubTotal: listing.gguf?.total)
            return model
        }
    }

    /// What a hub says when it is asked for one model's tag.
    public enum TagAnswer: Equatable, Sendable {
        case tag(ModelTask)
        /// The model has none, or is gone, so there is nothing to ask about again.
        case untagged
        /// The hub will not say, as for a model that needs an access token. It may answer another time.
        case refused
    }

    /// Asks the hub for one model's tag, for a model that was downloaded before the app kept it.
    /// Throws when the hub could not be asked at all.
    public func tag(ofModel id: String) async throws -> TagAnswer {
        struct Answer: Decodable { var pipeline_tag: String? }
        guard let url = URL(string: "\(base)/api/models/\(Self.encoded(id))?expand%5B%5D=pipeline_tag") else {
            throw RepositoryError("Could not build the address for \(id).")
        }
        let (data, response) = try await HTTP.get(url, headers: headers)
        switch response.statusCode {
        case 401, 403: return .refused
        case 404, 410: return .untagged
        default:
            guard response.statusCode == 200, let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
                throw RepositoryError(HTTP.describe(status: response.statusCode, host: url.host))
            }
            return ModelTask(answer.pipeline_tag).map(TagAnswer.tag) ?? .untagged
        }
    }

    static func encoded(_ path: String) -> String {
        path.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
    }

    /// Decides a model's size from its name and from the count the hub reports.
    ///
    /// The hub's count describes one file of the repository. When that is a helper file it is far
    /// too small, so the name wins. When it is larger than the name says, the files really do hold
    /// more than the name suggests (extra built-in components), and the larger figure is the one
    /// that predicts memory use.
    static func parameters(name: String, hubTotal: Double?) -> (total: Double?, activeFraction: Double?) {
        let hub = hubTotal.flatMap { $0 >= 50e6 ? $0 : nil }
        guard let named = ParameterCount.parse(from: name) else { return (hub, nil) }
        guard let hub, hub > named.total * 1.15 else { return (named.total, named.activeFraction) }
        // Keep the number of active parameters the name states, as a share of the larger total.
        return (hub, named.activeFraction.map { $0 * named.total / hub })
    }

    private struct TreeEntry: Decodable {
        var type: String
        var path: String
        var size: Int64?
    }

    public func detail(of model: RepoModel) async throws -> ModelDetail {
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
        guard let entries = try? JSONDecoder().decode([TreeEntry].self, from: data) else {
            throw RepositoryError("Could not read the file list of \(model.id).")
        }
        let sizes = Dictionary(entries.filter { $0.type == "file" }.map { ($0.path, $0.size ?? 0) }, uniquingKeysWith: { a, _ in a })
        let (groups, skipped) = VariantGrouping.group(Array(sizes.keys))

        var variants: [ModelVariant] = groups.compactMap { group in
            let files = group.paths.compactMap { path -> VariantFile? in
                let encoded = path.split(separator: "/").map {
                    $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
                }.joined(separator: "/")
                guard let fileURL = URL(string: "\(base)/\(encodedID)/resolve/main/\(encoded)?download=true") else { return nil }
                return VariantFile(url: fileURL, fileName: (path as NSString).lastPathComponent, bytes: sizes[path] ?? 0)
            }
            guard !files.isEmpty else { return nil }
            let bytes = files.reduce(0) { $0 + $1.bytes }
            let named = ParameterCount.parse(from: group.label) ?? ParameterCount.parse(from: model.name)
            let spec = ModelSpec(
                bytes: bytes,
                parameterCount: named?.total ?? model.parameterCount,
                activeFraction: named?.activeFraction ?? model.activeFraction,
                quantization: Quantization.parse(from: group.label),
                trainedContext: model.trainedContext)
            return ModelVariant(id: "\(model.id)/\(group.label)", label: group.label, files: files, spec: spec, headers: headers)
        }
        variants.sort { $0.bytes < $1.bytes }
        // Helper files (draft heads, encoders) are not versions of the model and cannot chat alone.
        let (versions, helpers) = HelperFiles.partition(variants, modelParameters: ParameterCount.parse(from: model.name)?.total)
        variants = versions

        // One ranged read of the smallest version gives the layer count and context length for all of them:
        // quantizations of the same model share an architecture.
        var enriched = model
        var header: GGUFMetadata?
        var foreign = 0
        while let first = variants.first?.files.first {
            header = await GGUFMetadata.fetch(from: first.url, headers: headers)
            // The engine goes by the network's name in the header, and turns down a file that gives none. Such files are packed for another program.
            guard let header, header.isComplete, header.architecture == nil else { break }
            variants.removeFirst()
            foreign += 1
        }
        if variants.isEmpty, foreign > 0 {
            return ModelDetail(model: model, variants: [], skippedFiles: skipped + helpers + foreign,
                               note: "SpeedRacer cannot run the files here. They are GGUF files, but packed for another program: they do not name the network they hold, which is what the engine goes by.")
        }
        if let meta = header {
            for index in variants.indices {
                let quant = variants[index].spec.quantization
                variants[index].spec.merge(meta)
                // The header's file type describes only the file that was read, which is the first one.
                if index > 0 { variants[index].spec.quantization = quant }
            }
            enriched.architecture = meta.architecture ?? enriched.architecture
            enriched.trainedContext = meta.contextLength ?? enriched.trainedContext
        }
        return ModelDetail(model: enriched, variants: variants, skippedFiles: skipped + helpers + foreign)
    }
}
