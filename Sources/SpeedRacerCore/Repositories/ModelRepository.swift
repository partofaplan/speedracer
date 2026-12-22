import Foundation

public enum RepositoryKind: String, Codable, CaseIterable, Sendable {
    /// Hugging Face, or any server that speaks the same hub API (mirrors, self-hosted hubs).
    case huggingFace
    /// The Ollama library, or any registry that serves Ollama model manifests.
    case ollamaRegistry
    /// A folder of GGUF files already on this Mac.
    case localFolder

    public var label: String {
        switch self {
        case .huggingFace: return "Hugging Face–compatible hub"
        case .ollamaRegistry: return "Ollama-compatible registry"
        case .localFolder: return "Folder on this Mac"
        }
    }
}

/// A place models come from, as the user configured it.
public struct RepositoryConfig: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: RepositoryKind
    /// Base URL for hubs and registries; a folder path for local folders.
    public var location: String
    /// Access token for private or gated models. Hubs only.
    public var token: String?

    public init(id: UUID = UUID(), name: String, kind: RepositoryKind, location: String, token: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.location = location
        self.token = token
    }

    public static let defaults: [RepositoryConfig] = [
        RepositoryConfig(name: "Hugging Face", kind: .huggingFace, location: "https://huggingface.co"),
        RepositoryConfig(name: "Ollama Library", kind: .ollamaRegistry, location: "https://registry.ollama.ai"),
    ]

    /// Whether this is Hugging Face, and not a mirror of it or a hub of someone's own.
    var isHuggingFaceItself: Bool {
        kind == .huggingFace && URLComponents(string: location.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() == "huggingface.co"
    }

    public func makeRepository() -> any ModelRepository {
        switch kind {
        case .huggingFace: return HuggingFaceRepository(config: self)
        case .ollamaRegistry: return OllamaRegistryRepository(config: self)
        case .localFolder: return LocalFolderRepository(config: self)
        }
    }
}

/// One model as a repository lists it. A model usually comes in several variants (quantizations).
public struct RepoModel: Identifiable, Hashable, Sendable {
    /// Unique within its repository, for example "bartowski/Meta-Llama-3.1-8B-Instruct-GGUF".
    public var id: String
    public var repositoryID: UUID
    public var name: String
    public var author: String?
    public var downloads: Int?
    public var likes: Int?
    public var lastModified: Date?
    public var parameterCount: Double?
    public var activeFraction: Double?
    public var architecture: String?
    public var trainedContext: Int?
    /// What the model is for, by the tag its repository carries on the hub. `nil` when it has none.
    public var task: ModelTask?
    public var webURL: URL?

    public init(id: String, repositoryID: UUID, name: String, author: String? = nil) {
        self.id = id
        self.repositoryID = repositoryID
        self.name = name
        self.author = author
    }
}

/// One file of a variant.
public struct VariantFile: Hashable, Sendable {
    public var url: URL
    /// Name to store it under.
    public var fileName: String
    public var bytes: Int64

    public init(url: URL, fileName: String, bytes: Int64) {
        self.url = url
        self.fileName = fileName
        self.bytes = bytes
    }
}

/// One runnable form of a model: a GGUF file, or a split set of them.
public struct ModelVariant: Identifiable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var files: [VariantFile]
    public var spec: ModelSpec
    /// Set when the variant is already a file on this Mac.
    public var localURL: URL?
    /// HTTP headers the download needs, such as an access token.
    public var headers: [String: String] = [:]

    public init(id: String, label: String, files: [VariantFile], spec: ModelSpec, localURL: URL? = nil, headers: [String: String] = [:]) {
        self.id = id
        self.label = label
        self.files = files
        self.spec = spec
        self.localURL = localURL
        self.headers = headers
    }

    public var bytes: Int64 { spec.bytes }
}

public struct ModelDetail: Sendable {
    public var model: RepoModel
    public var variants: [ModelVariant]
    /// Files the repository has that this app cannot chat with (vision projectors and so on).
    public var skippedFiles: Int = 0
    /// Why there are no variants, when it is not that there are no files.
    public var note: String?

    public init(model: RepoModel, variants: [ModelVariant], skippedFiles: Int = 0, note: String? = nil) {
        self.model = model
        self.variants = variants
        self.skippedFiles = skippedFiles
        self.note = note
    }
}

public protocol ModelRepository: Sendable {
    var config: RepositoryConfig { get }
    /// What the search field should say, since each kind of repository is searched differently.
    var searchPrompt: String { get }
    /// An empty query asks for whatever the repository considers a good starting list.
    /// `task` narrows the list to models with that tag, where the repository has tags.
    func search(_ query: String, task: ModelTask?) async throws -> [RepoModel]
    func detail(of model: RepoModel) async throws -> ModelDetail
}

extension ModelRepository {
    public func search(_ query: String) async throws -> [RepoModel] { try await search(query, task: nil) }
}

public struct RepositoryError: LocalizedError, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

enum HTTP {
    static func get(_ url: URL, headers: [String: String] = [:], timeout: TimeInterval = 25) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RepositoryError("Unexpected response from \(url.host ?? "server").") }
        return (data, http)
    }

    static func describe(status: Int, host: String?) -> String {
        let server = host ?? "The server"
        switch status {
        case 401, 403: return "\(server) refused access (HTTP \(status)). The model may be private or gated: add an access token to this repository."
        case 404: return "Not found on \(server)."
        case 429: return "\(server) is rate-limiting requests. Try again in a minute."
        default: return "\(server) answered with HTTP \(status)."
        }
    }
}

/// Tells real versions of a model from the helper files some repositories ship beside them:
/// draft heads for speculative decoding, encoders, and the like. They are valid GGUF files with
/// ordinary-looking names ("mtp-Model-35B-Q8_0.gguf"), but the engine cannot chat with them.
enum HelperFiles {
    /// True when a file is far too small to be the model its name says it is.
    ///
    /// A real quantization of a model with `statedParameters` weights takes roughly
    /// parameters x bits-per-weight. A file at a small fraction of that holds something else.
    static func isHelper(bytes: Int64, quantization: Quantization?, statedParameters: Double?) -> Bool {
        guard let stated = statedParameters, stated > 0, bytes > 0 else { return false }
        let impliedBits = Double(bytes) * 8 / stated
        return impliedBits < (quantization?.bitsPerWeight ?? 3) * 0.35
    }

    /// Splits a repository's files into versions of the model and helper files.
    static func partition(_ variants: [ModelVariant], modelParameters: Double?) -> (versions: [ModelVariant], helpers: Int) {
        // Parameters each file would have if it were a plain quantization: its size over its bits per weight.
        let implied = variants.map { Double($0.bytes) * 8 / ($0.spec.quantization?.bitsPerWeight ?? 4.85) }
        let median = implied.sorted()[implied.count / 2 ..< implied.count].first ?? 0
        var versions: [ModelVariant] = []
        for (variant, impliedParameters) in zip(variants, implied) {
            let stated = ParameterCount.parse(from: variant.label)?.total ?? modelParameters
            let tooSmallForName = isHelper(bytes: variant.bytes, quantization: variant.spec.quantization, statedParameters: stated)
            // With no size in any name, fall back to comparing against the other files.
            let tooSmallForSiblings = stated == nil && variants.count >= 3 && impliedParameters < median * 0.2
            if !(tooSmallForName || tooSmallForSiblings) { versions.append(variant) }
        }
        return (versions, variants.count - versions.count)
    }
}

/// GGUF files that belong together.
enum VariantGrouping {
    private static let split = try! NSRegularExpression(pattern: "^(.*)-(\\d{5})-of-(\\d{5})\\.gguf$", options: .caseInsensitive)

    struct Group {
        var label: String
        /// Parts in load order, with the first part first.
        var paths: [String]
    }

    static func isAuxiliary(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return name.contains("mmproj") || name.hasPrefix("ggml-vocab") || name.contains("imatrix")
    }

    /// Groups `.gguf` paths into variants, merging split files. Returns the groups and how many files were skipped.
    static func group(_ paths: [String]) -> (groups: [Group], skipped: Int) {
        var groups: [String: Group] = [:]
        var order: [String] = []
        var skipped = 0
        for path in paths.sorted() where path.lowercased().hasSuffix(".gguf") {
            if isAuxiliary(path) {
                skipped += 1
                continue
            }
            let range = NSRange(path.startIndex..., in: path)
            let key: String
            if let match = split.firstMatch(in: path, range: range), let prefix = Range(match.range(at: 1), in: path) {
                key = String(path[prefix])
            } else {
                key = String(path.dropLast(5))
            }
            if groups[key] == nil {
                groups[key] = Group(label: (key as NSString).lastPathComponent, paths: [])
                order.append(key)
            }
            groups[key]?.paths.append(path)
        }
        return (order.compactMap { groups[$0] }, skipped)
    }
}
