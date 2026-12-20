import Foundation

/// Hugging Face and servers that implement the same hub API.
public struct HuggingFaceRepository: ModelRepository {
    public let config: RepositoryConfig

    public init(config: RepositoryConfig) { self.config = config }

    public var searchPrompt: String { "Search GGUF models, e.g. “llama 8b” or “qwen coder”" }

    private var base: String {
        var text = config.location.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    private var headers: [String: String] {
        guard let token = config.token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else { return [:] }
        return ["Authorization": "Bearer \(token)"]
    }

    /// Kinds of GGUF model that are not for chatting.
    private static let nonChatTasks: Set<String> = [
        "feature-extraction", "sentence-similarity", "text-to-image", "image-to-image", "text-to-video",
        "image-to-video", "text-to-speech", "text-to-audio", "automatic-speech-recognition",
        "text-ranking", "fill-mask", "image-classification", "audio-classification", "translation",
    ]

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

    public func search(_ query: String) async throws -> [RepoModel] {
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
            if let task = listing.pipeline_tag, Self.nonChatTasks.contains(task) { return nil }
            let parts = listing.id.split(separator: "/", maxSplits: 1).map(String.init)
            var model = RepoModel(
                id: listing.id, repositoryID: config.id,
                name: parts.last ?? listing.id, author: parts.count > 1 ? parts[0] : nil)
            model.downloads = listing.downloads
            model.likes = listing.likes
            model.lastModified = listing.lastModified.flatMap(dates.date(from:))
            model.architecture = listing.gguf?.architecture
            model.trainedContext = listing.gguf?.context_length
            model.task = listing.pipeline_tag
            model.webURL = URL(string: base + "/" + listing.id)
            // The name is the better source: the hub's count covers one arbitrary file, sometimes a projector.
            if let parsed = ParameterCount.parse(from: model.name) {
                model.parameterCount = parsed.total
                model.activeFraction = parsed.activeFraction
            } else if let total = listing.gguf?.total, total >= 50e6 {
                model.parameterCount = total
            }
            return model
        }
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

        // One ranged read of the smallest file gives the layer count and context length for every variant:
        // quantizations of the same model share an architecture.
        var enriched = model
        if let first = variants.first?.files.first, let meta = await GGUFMetadata.fetch(from: first.url, headers: headers) {
            for index in variants.indices {
                let quant = variants[index].spec.quantization
                variants[index].spec.merge(meta)
                // The header's file type describes only the file that was read, which is the first one.
                if index > 0 { variants[index].spec.quantization = quant }
            }
            enriched.architecture = meta.architecture ?? enriched.architecture
            enriched.trainedContext = meta.contextLength ?? enriched.trainedContext
        }
        return ModelDetail(model: enriched, variants: variants, skippedFiles: skipped)
    }
}
