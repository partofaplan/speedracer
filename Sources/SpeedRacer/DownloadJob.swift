import Foundation
import SpeedRacerCore

/// Downloads every file of one model variant, then moves them into the library together.
///
/// Files are fetched into a staging folder first, so a half-finished model never shows up as
/// installed. A failed job keeps what it has and continues from there when started again.
@MainActor
final class DownloadJob {
    let variant: ModelVariant
    let model: RepoModel
    let repository: RepositoryConfig

    private let staging: URL
    private var finishedFiles: Set<Int> = []
    private var resumeData: Data?
    private var task: Task<Void, Never>?

    static var stagingRoot: URL { AppPaths.root.appendingPathComponent("Downloads", isDirectory: true) }

    init(variant: ModelVariant, model: RepoModel, repository: RepositoryConfig) {
        self.variant = variant
        self.model = model
        self.repository = repository
        staging = Self.stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    /// Bytes already safely on disk from earlier attempts.
    var completedBytes: Int64 {
        finishedFiles.reduce(0) { $0 + variant.files[$1].bytes }
    }

    /// Turns a repository or model name into a safe folder name.
    static func sanitize(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_ "))
        var name = String(text.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        while name.hasPrefix(".") || name.hasPrefix(" ") { name.removeFirst() }
        return name.isEmpty ? "_" : name
    }

    /// The library folder a model's files go in: Models/<repository>/<model path>.
    static func folder(repository: RepositoryConfig, modelID: String) -> URL {
        var url = AppPaths.models.appendingPathComponent(sanitize(repository.name), isDirectory: true)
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

        for (index, file) in variant.files.enumerated() where !finishedFiles.contains(index) {
            try Task.checkCancellation()
            let base = completedBytes
            let target = staging.appendingPathComponent(Self.sanitize(file.fileName))
            let downloader = FileDownloader()
            let meter = SpeedMeter()
            let resume = resumeData
            resumeData = nil
            do {
                try await downloader.download(file.url, headers: variant.headers, to: target, resumeFrom: resume) { written, _ in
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

        let folder = Self.folder(repository: repository, modelID: model.id)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in variant.files {
            let name = Self.sanitize(file.fileName)
            let destination = folder.appendingPathComponent(name)
            try? manager.removeItem(at: destination)
            try manager.moveItem(at: staging.appendingPathComponent(name), to: destination)
        }
        try? manager.removeItem(at: staging)

        if let first = variant.files.first {
            let path = folder.appendingPathComponent(Self.sanitize(first.fileName)).standardizedFileURL.path
            let root = AppPaths.models.standardizedFileURL.path
            let relative = path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
            let name = variant.spec.quantization.map { "\(model.name) · \($0.name)" } ?? variant.label
            ModelLibrary.record(
                DownloadRecord(name: name.replacingOccurrences(of: "-GGUF", with: "", options: .caseInsensitive),
                               source: repository.name, parameterCount: variant.spec.parameterCount,
                               activeFraction: variant.spec.activeFraction, quantization: variant.spec.quantization),
                forRelativePath: relative)
        }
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
