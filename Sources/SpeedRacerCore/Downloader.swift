import CryptoKit
import Foundation

public struct DownloadError: LocalizedError, Sendable {
    public var message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Downloads one file to disk with progress, and can continue where a failed attempt stopped.
public final class FileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession!
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<Void, Error>?
    private var destination: URL?
    private var moveError: Error?
    private var onProgress: (@Sendable (_ written: Int64, _ expected: Int64) -> Void)?
    /// Data that lets a later attempt continue this download instead of starting over.
    public private(set) var resumeData: Data?

    public override init() {
        super.init()
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60 * 24
        configuration.waitsForConnectivity = true
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    public func download(
        _ url: URL, headers: [String: String] = [:], to destination: URL, resumeFrom: Data? = nil,
        progress: @escaping @Sendable (_ written: Int64, _ expected: Int64) -> Void
    ) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                self.continuation = continuation
                self.destination = destination
                self.onProgress = progress
                self.moveError = nil
                self.resumeData = nil
                let task: URLSessionDownloadTask
                if let resumeFrom {
                    task = session.downloadTask(withResumeData: resumeFrom)
                } else {
                    var request = URLRequest(url: url)
                    for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
                    task = session.downloadTask(with: request)
                }
                self.task = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            lock.lock()
            let task = self.task
            lock.unlock()
            task?.cancel()
        }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                           totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        lock.lock()
        let callback = onProgress
        lock.unlock()
        callback?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file disappears when this method returns, so it must be moved here.
        lock.lock()
        defer { lock.unlock() }
        guard let destination else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            moveError = DownloadError(message: HTTP.describe(status: http.statusCode, host: http.url?.host))
            return
        }
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            moveError = error
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        self.task = nil
        let failure = error ?? moveError
        if let error = error as NSError? {
            resumeData = error.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        }
        lock.unlock()
        if let failure {
            if (failure as NSError).code == NSURLErrorCancelled { continuation?.resume(throwing: CancellationError()) }
            else { continuation?.resume(throwing: failure) }
        } else {
            continuation?.resume()
        }
    }
}

public enum Checksum {
    /// SHA-256 of a file, as lower-case hex, read in chunks so large files do not fill memory.
    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
