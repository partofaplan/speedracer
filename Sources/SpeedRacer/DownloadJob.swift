import Foundation
import SpeedRacerCore

/// Downloads every file of one model, then moves them into the library together.
///
/// Files are fetched into a staging folder first, so a half-finished model never shows up as
/// installed. A failed job keeps what it has and continues from there when started again.
@MainActor
final class DownloadJob {
    let files: [VariantFile]
    /// HTTP headers the downloads need, such as an access token.
    let headers: [String: String]
    /// The library folder the files end up in.
    let folder: URL
    /// Files that go somewhere else, by the name they are stored under: the parts image models share.
    private var otherFolders: [String: URL] = [:]
    /// Notes the model in its library's index, once its files are in place. Gets the first file's final location.
    private let record: (URL) -> Void

    private let staging: URL
    private var finishedFiles: Set<Int> = []
    private var resumeData: Data?
    private var task: Task<Void, Never>?

    static var stagingRoot: URL { AppPaths.root.appendingPathComponent("Downloads", isDirectory: true) }

    init(files: [VariantFile], headers: [String: String], folder: URL, record: @escaping (URL) -> Void) {
        self.files = files
        self.headers = headers
        self.folder = folder
        self.record = record
        staging = Self.stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    /// A chat model, into the chat library.
    convenience init(variant: ModelVariant, model: RepoModel, repository: RepositoryConfig) {
        self.init(files: variant.files, headers: variant.headers, folder: Self.folder(repository: repository, modelID: model.id)) { installed in
            let name = variant.spec.quantization.map { "\(model.name) · \($0.name)" } ?? variant.label
            ModelLibrary.record(
                DownloadRecord(name: name.replacingOccurrences(of: "-GGUF", with: "", options: .caseInsensitive),
                               source: repository.name, parameterCount: variant.spec.parameterCount,
                               activeFraction: variant.spec.activeFraction, quantization: variant.spec.quantization,
                               task: model.task, isTaskKnown: true),
                forRelativePath: Self.relativePath(of: installed, in: AppPaths.models))
        }
    }

    /// An image model, into the image library, with the shared parts of its family that are not here yet.
    convenience init(variant: ImageVariant, parts: [ImageCompanion] = [], model: RepoModel, repository: RepositoryConfig) {
        let hub = HuggingFaceRepository(config: repository)
        let extras = parts.compactMap { part in hub.url(for: part).map { (part, VariantFile(url: $0, fileName: part.fileName, bytes: part.bytes)) } }
        self.init(files: [variant.file] + extras.map(\.1), headers: variant.headers,
                  folder: Self.folder(repository: repository, modelID: model.id, root: AppPaths.imageModels)) { installed in
            ImageLibrary.record(ImageDownloadRecord(name: variant.label, source: repository.name, spec: variant.spec, task: model.task, isTaskKnown: true),
                                forRelativePath: Self.relativePath(of: installed, in: AppPaths.imageModels))
        }
        for (part, file) in extras { otherFolders[Self.sanitize(file.fileName)] = part.folder }
    }

    /// Shared parts alone, for an image model that is here without them.
    convenience init(parts: [ImageCompanion], repository: RepositoryConfig) {
        let hub = HuggingFaceRepository(config: repository)
        let extras = parts.compactMap { part in hub.url(for: part).map { (part, VariantFile(url: $0, fileName: part.fileName, bytes: part.bytes)) } }
        self.init(files: extras.map(\.1), headers: hub.downloadHeaders, folder: AppPaths.imageParts) { _ in }
        for (part, file) in extras { otherFolders[Self.sanitize(file.fileName)] = part.folder }
    }

    /// An add-on, into the add-ons folder. `whenInstalled` gets where the file is within that folder.
    convenience init(addOn variant: AddOnVariant, record: ImageAddOnRecord, whenInstalled: @escaping (String) -> Void) {
        let destination = Self.addOnURL(for: variant)
        self.init(files: [variant.file], headers: variant.headers, folder: destination.deletingLastPathComponent()) { installed in
            let path = Self.relativePath(of: installed, in: AppPaths.imageAddOns)
            ImageAddOnLibrary.record(record, forRelativePath: path)
            whenInstalled(path)
        }
    }

    /// Where an add-on's file lives once downloaded.
    static func addOnURL(for variant: AddOnVariant) -> URL {
        variant.relativePath.split(separator: "/").reduce(AppPaths.imageAddOns) { $0.appendingPathComponent(sanitize(String($1))) }
    }

    private static func relativePath(of url: URL, in root: URL) -> String {
        let path = url.standardizedFileURL.path
        let prefix = root.standardizedFileURL.path
        return path.hasPrefix(prefix + "/") ? String(path.dropFirst(prefix.count + 1)) : path
    }

    /// Bytes already safely on disk from earlier attempts.
    var completedBytes: Int64 {
        finishedFiles.reduce(0) { $0 + files[$1].bytes }
    }

    /// Turns a repository or model name into a safe folder name.
    static func sanitize(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_ "))
        var name = String(text.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        while name.hasPrefix(".") || name.hasPrefix(" ") { name.removeFirst() }
        return name.isEmpty ? "_" : name
    }

    /// The library folder a model's files go in: Models/<repository>/<model path>, or the same under another library's root.
    static func folder(repository: RepositoryConfig, modelID: String, root: URL = AppPaths.models) -> URL {
        var url = root.appendingPathComponent(sanitize(repository.name), isDirectory: true)
        for part in modelID.split(separator: "/") {
            url.appendPathComponent(sanitize(String(part)), isDirectory: true)
        }
        return url
    }

    func start(progress: @escaping @MainActor (_ written: Int64, _ bytesPerSecond: Double) -> Void,
               completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        task?.cancel()
        task = Task {
            do {
                try await run(progress: progress)
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }
    }

    private func run(progress: @escaping @MainActor (Int64, Double) -> Void) async throws {
        let manager = FileManager.default
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)

        for (index, file) in files.enumerated() where !finishedFiles.contains(index) {
            try Task.checkCancellation()
            let base = completedBytes
            let target = staging.appendingPathComponent(Self.sanitize(file.fileName))
            let downloader = FileDownloader()
            let meter = SpeedMeter()
            let resume = resumeData
            resumeData = nil
            do {
                try await downloader.download(file.url, headers: headers, to: target, resumeFrom: resume) { written, _ in
                    guard let speed = meter.sample(written) else { return }
                    Task { @MainActor in progress(base + written, speed) }
                }
            } catch {
                resumeData = downloader.resumeData
                throw error
            }
            let size = (try? manager.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value ?? 0
            if file.bytes > 0, size != file.bytes {
                try? manager.removeItem(at: target)
                throw DownloadError(message: "\(file.fileName) arrived incomplete (\(size) of \(file.bytes) bytes). Try again.")
            }
            finishedFiles.insert(index)
            progress(completedBytes, 0)
        }

        for file in files {
            let name = Self.sanitize(file.fileName)
            let home = otherFolders[name] ?? folder
            try manager.createDirectory(at: home, withIntermediateDirectories: true)
            let destination = home.appendingPathComponent(name)
            try? manager.removeItem(at: destination)
            try manager.moveItem(at: staging.appendingPathComponent(name), to: destination)
        }
        try? manager.removeItem(at: staging)

        if let first = files.first { record(folder.appendingPathComponent(Self.sanitize(first.fileName))) }
    }

    func cancel(discard: Bool) {
        task?.cancel()
        task = nil
        if discard { try? FileManager.default.removeItem(at: staging) }
    }
}

/// Smooths download speed and limits how often progress is reported.
final class SpeedMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var lastTime = Date()
    private var lastBytes: Int64 = 0
    private var speed: Double = 0

    /// Returns the current speed a few times a second, nil in between.
    func sample(_ written: Int64) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        let elapsed = now.timeIntervalSince(lastTime)
        guard elapsed >= 0.3 else { return nil }
        let instant = Double(written - lastBytes) / elapsed
        speed = speed == 0 ? instant : speed * 0.7 + instant * 0.3
        lastTime = now
        lastBytes = written
        return max(speed, 0)
    }
}
