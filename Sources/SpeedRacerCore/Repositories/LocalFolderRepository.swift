import Foundation

/// A folder of GGUF files that are already on this Mac, such as another app's model directory.
public struct LocalFolderRepository: ModelRepository {
    public let config: RepositoryConfig

    public init(config: RepositoryConfig) { self.config = config }

    public var searchPrompt: String { "Filter files in this folder" }

    private var folder: URL {
        URL(fileURLWithPath: (config.location as NSString).expandingTildeInPath, isDirectory: true)
    }

    public func search(_ query: String, task: ModelTask?) async throws -> [RepoModel] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw RepositoryError("The folder \(folder.path) does not exist.")
        }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return LocalScan.models(in: folder)
            .filter { needle.isEmpty || $0.relativePath.lowercased().contains(needle) }
            .map { found in
                var model = RepoModel(id: found.url.path, repositoryID: config.id, name: found.label)
                model.parameterCount = found.spec.parameterCount
                model.activeFraction = found.spec.activeFraction
                model.trainedContext = found.spec.trainedContext
                model.architecture = found.architecture
                return model
            }
    }

    public func detail(of model: RepoModel) async throws -> ModelDetail {
        let url = URL(fileURLWithPath: model.id)
        guard let found = LocalScan.model(at: url) else {
            throw RepositoryError("\(url.lastPathComponent) is no longer there, or is not a GGUF model.")
        }
        let variant = ModelVariant(id: model.id, label: found.label, files: [], spec: found.spec, localURL: url)
        return ModelDetail(model: model, variants: [variant])
    }
}

/// Finds GGUF models on disk and reads their headers.
public enum LocalScan {
    public struct Found: Sendable {
        /// The file to hand the engine: the only file, or the first part of a split model.
        public var url: URL
        public var relativePath: String
        public var label: String
        public var architecture: String?
        public var spec: ModelSpec
    }

    public static func models(in folder: URL) -> [Found] {
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var sizes: [String: Int64] = [:]
        let root = folder.standardizedFileURL.path
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "gguf" {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            var relative = url.standardizedFileURL.path
            if relative.hasPrefix(root) { relative = String(relative.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
            sizes[relative] = Int64(values?.fileSize ?? 0)
        }
        return VariantGrouping.group(Array(sizes.keys)).groups.compactMap { group in
            guard let first = group.paths.first else { return nil }
            let bytes = group.paths.reduce(Int64(0)) { $0 + (sizes[$1] ?? 0) }
            return describe(url: folder.appendingPathComponent(first), relativePath: first, label: group.label, bytes: bytes)
        }
    }

    public static func model(at url: URL) -> Found? {
        let folder = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        // Rescan the folder so the other parts of a split model are counted.
        if let match = models(in: folder).first(where: { $0.url.lastPathComponent == name }) { return match }
        return nil
    }

    /// What image models converted to GGUF call their architecture. The chat engine cannot load them.
    static let imageArchitectures: Set<String> = [
        "sd1", "sd2", "sdxl", "sd3", "flux", "aura", "hidream", "cosmos", "ltxv", "hyvid", "wan", "lumina2",
        "qwen_image", "qwen_image21", "moss_image", "ideogram",
    ]

    /// Image models come as GGUF files too, and belong in the image library, not among the chat models.
    private static func isImageModel(_ meta: GGUFMetadata, at url: URL) -> Bool {
        if let architecture = meta.architecture { return imageArchitectures.contains(architecture.lowercased()) }
        // Files made by the image engine's own converter say nothing about themselves, so look at what they hold.
        return CheckpointContents.read(fileAt: url)?.isImageModel == true
    }

    private static func describe(url: URL, relativePath: String, label: String, bytes: Int64) -> Found? {
        guard let meta = GGUFMetadata.read(fileAt: url), !isImageModel(meta, at: url) else { return nil }
        let named = ParameterCount.parse(from: label)
        var spec = ModelSpec(bytes: bytes, parameterCount: named?.total, activeFraction: named?.activeFraction,
                             quantization: Quantization.parse(from: label))
        spec.merge(meta)
        return Found(url: url, relativePath: relativePath, label: label, architecture: meta.architecture, spec: spec)
    }
}
