import Foundation

/// The Ollama library, or another registry serving Ollama model manifests.
///
/// Registries have no search API, so a model is looked up by its exact name, as in `ollama pull`.
public struct OllamaRegistryRepository: ModelRepository {
    public let config: RepositoryConfig

    public init(config: RepositoryConfig) { self.config = config }

    public var searchPrompt: String { "Exact model name, e.g. “llama3.2:3b” or “gemma3:4b”" }

    private var base: String {
        var text = config.location.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    struct Reference: Equatable {
        var namespace: String
        var name: String
        var tag: String

        var id: String { "\(namespace)/\(name):\(tag)" }
        var display: String { (namespace == "library" ? name : "\(namespace)/\(name)") + ":\(tag)" }

        private static let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")

        /// Parses `name`, `name:tag` or `namespace/name:tag`.
        static func parse(_ text: String) -> Reference? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let tagSplit = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let path = tagSplit[0].split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard (1...2).contains(path.count) else { return nil }
            let reference = Reference(
                namespace: path.count == 2 ? path[0] : "library",
                name: path[path.count - 1],
                tag: tagSplit.count > 1 ? tagSplit[1] : "latest")
            for part in [reference.namespace, reference.name, reference.tag] {
                guard !part.isEmpty, part.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
            }
            return reference
        }
    }

    private struct Manifest: Decodable {
        struct Layer: Decodable {
            var mediaType: String
            var digest: String
            var size: Int64
        }
        var config: Layer?
        var layers: [Layer]
    }

    private struct ImageConfig: Decodable {
        var model_format: String?
        var model_type: String?
        var file_type: String?
    }

    private func manifest(_ reference: Reference) async throws -> Manifest? {
        guard let url = URL(string: "\(base)/v2/\(reference.namespace)/\(reference.name)/manifests/\(reference.tag)") else {
            throw RepositoryError("“\(config.location)” is not a valid registry address.")
        }
        let (data, response) = try await HTTP.get(url, headers: ["Accept": "application/vnd.docker.distribution.manifest.v2+json"])
        if response.statusCode == 404 { return nil }
        guard response.statusCode == 200 else {
            throw RepositoryError(HTTP.describe(status: response.statusCode, host: url.host))
        }
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else {
            throw RepositoryError("\(url.host ?? "The server") did not answer like an Ollama registry.")
        }
        return manifest
    }

    public func search(_ query: String, task: ModelTask?) async throws -> [RepoModel] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let reference = Reference.parse(trimmed) else {
            throw RepositoryError("Type a model name the way Ollama writes it: name, name:tag or user/name:tag.")
        }
        guard try await manifest(reference) != nil else { return [] }
        var model = RepoModel(
            id: reference.id, repositoryID: config.id, name: reference.display,
            author: reference.namespace == "library" ? nil : reference.namespace)
        if let parsed = ParameterCount.parse(from: reference.tag) ?? ParameterCount.parse(from: reference.name) {
            model.parameterCount = parsed.total
            model.activeFraction = parsed.activeFraction
        }
        if base.contains("ollama.ai") || base.contains("ollama.com") {
            let page = reference.namespace == "library" ? "library/\(reference.name)" : "\(reference.namespace)/\(reference.name)"
            model.webURL = URL(string: "https://ollama.com/\(page)")
        }
        return [model]
    }

    public func detail(of model: RepoModel) async throws -> ModelDetail {
        guard let reference = Reference.parse(model.id), let manifest = try await manifest(reference) else {
            throw RepositoryError("\(model.name) is no longer in the registry.")
        }
        let blobBase = "\(base)/v2/\(reference.namespace)/\(reference.name)/blobs/"
        guard let weights = manifest.layers.first(where: { $0.mediaType == "application/vnd.ollama.image.model" }),
              let weightsURL = URL(string: blobBase + weights.digest) else {
            throw RepositoryError("\(model.name) has no model weights in a format this app can run.")
        }

        var spec = ModelSpec(bytes: weights.size, parameterCount: model.parameterCount, activeFraction: model.activeFraction,
                             quantization: Quantization.parse(from: reference.tag))
        // The small config blob names the quantization and size when the tag does not.
        if let digest = manifest.config?.digest, let url = URL(string: blobBase + digest),
           let (data, response) = try? await HTTP.get(url), response.statusCode == 200,
           let image = try? JSONDecoder().decode(ImageConfig.self, from: data) {
            if let format = image.model_format, format.lowercased() != "gguf" {
                throw RepositoryError("\(model.name) is stored as \(format), which this app's engine cannot load.")
            }
            if spec.quantization == nil, let type = image.file_type { spec.quantization = Quantization.named(type) }
            if spec.parameterCount == nil, let type = image.model_type, let parsed = ParameterCount.parse(from: type) {
                spec.parameterCount = parsed.total
            }
        }
        var enriched = model
        if let meta = await GGUFMetadata.fetch(from: weightsURL) {
            spec.merge(meta)
            enriched.architecture = meta.architecture
            enriched.trainedContext = meta.contextLength
        }
        enriched.parameterCount = spec.parameterCount

        let fileName = "\(reference.name)-\(reference.tag).gguf"
        let variant = ModelVariant(
            id: reference.id, label: reference.display,
            files: [VariantFile(url: weightsURL, fileName: fileName, bytes: weights.size)], spec: spec)
        let extras = manifest.layers.filter {
            $0.mediaType == "application/vnd.ollama.image.projector" || $0.mediaType == "application/vnd.ollama.image.adapter"
        }.count
        return ModelDetail(model: enriched, variants: [variant], skippedFiles: extras)
    }
}
