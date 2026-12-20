import Darwin
import Foundation

/// One entry directly inside a watched folder.
public struct FileSnapshot: Equatable, Sendable {
    public var name: String
    /// The file's identity on disk. It survives a rename, so a renamed file is not mistaken for a new one.
    public var inode: UInt64
    public var bytes: Int64
    public var modified: Date
    public var isRegularFile: Bool

    public init(name: String, inode: UInt64, bytes: Int64, modified: Date, isRegularFile: Bool = true) {
        self.name = name
        self.inode = inode
        self.bytes = bytes
        self.modified = modified
        self.isRegularFile = isRegularFile
    }

    public static func of(_ url: URL) -> FileSnapshot? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return FileSnapshot(
            name: url.lastPathComponent, inode: UInt64(info.st_ino), bytes: Int64(info.st_size),
            modified: Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9),
            isRegularFile: (info.st_mode & S_IFMT) == S_IFREG)
    }

    /// Everything directly inside a folder. Throws when the folder cannot be read.
    public static func listing(of folder: URL) throws -> [FileSnapshot] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).compactMap { of(folder.appendingPathComponent($0)) }
    }
}

/// Decides which files in a folder are new and finished arriving.
///
/// A browser writes a download under a temporary name and renames it when done, and a copy grows
/// for a while before it is complete. A file counts as arrived once it has a final name and its
/// size and date have stopped changing.
public struct FolderTracker: Sendable {
    /// Extensions browsers and download tools give unfinished files.
    public static let temporaryExtensions: Set<String> = ["crdownload", "download", "part", "partial", "tmp", "opdownload", "aria2", "!ut"]

    public var settleInterval: TimeInterval
    /// Files already dealt with or present from the start.
    private var known: Set<UInt64>
    private var pending: [UInt64: Pending] = [:]

    private struct Pending: Sendable {
        var bytes: Int64
        var modified: Date
        var unchangedSince: Date
    }

    /// `baseline` is what the folder held when watching began; those files are left alone.
    public init(baseline: [FileSnapshot], settleInterval: TimeInterval = 3) {
        self.settleInterval = settleInterval
        known = Set(baseline.filter(Self.isCandidate).map(\.inode))
    }

    /// True for a visible, ordinary file with a finished-looking name.
    public static func isCandidate(_ file: FileSnapshot) -> Bool {
        guard file.isRegularFile, !file.name.hasPrefix(".") else { return false }
        let ext = (file.name as NSString).pathExtension.lowercased()
        return !temporaryExtensions.contains(ext)
    }

    /// Takes the folder's current contents and returns the names of files that have just finished arriving.
    public mutating func observe(_ listing: [FileSnapshot], now: Date = Date()) -> [String] {
        let candidates = listing.filter(Self.isCandidate)
        let present = Set(candidates.map(\.inode))
        pending = pending.filter { present.contains($0.key) }

        var settled: [String] = []
        for file in candidates where !known.contains(file.inode) {
            guard let seen = pending[file.inode], seen.bytes == file.bytes, seen.modified == file.modified else {
                pending[file.inode] = Pending(bytes: file.bytes, modified: file.modified, unchangedSince: now)
                continue
            }
            // An empty file is a placeholder some browsers leave while the real download runs.
            guard file.bytes > 0, now.timeIntervalSince(seen.unchangedSince) >= settleInterval else { continue }
            pending[file.inode] = nil
            known.insert(file.inode)
            settled.append(file.name)
        }
        return settled.sorted()
    }

    /// True while a file is still arriving, so the folder is worth looking at again shortly.
    public var needsAnotherLook: Bool {
        pending.values.contains { $0.bytes > 0 }
    }

    /// Stops a file from being reported, for example one the user has just put back.
    public mutating func markKnown(_ inode: UInt64) {
        known.insert(inode)
        pending[inode] = nil
    }
}

/// Watches the top level of one folder and reports files once they have finished arriving.
///
/// The system notifies the watcher when the folder's list of entries changes, so it does no work
/// while nothing happens. Subfolders are not watched.
public final class FolderWatcher: @unchecked Sendable {
    public let folder: URL
    private let queue = DispatchQueue(label: "dev.speedracer.folder-watcher")
    private let onSettled: @Sendable ([URL]) -> Void
    private let onFailure: @Sendable (String) -> Void
    private let settleInterval: TimeInterval
    private var tracker: FolderTracker?
    private var source: DispatchSourceFileSystemObject?
    private var lookScheduled = false
    private var isStopped = false

    public init(folder: URL, settleInterval: TimeInterval = 3,
                onSettled: @escaping @Sendable ([URL]) -> Void,
                onFailure: @escaping @Sendable (String) -> Void = { _ in }) {
        self.folder = folder
        self.settleInterval = settleInterval
        self.onSettled = onSettled
        self.onFailure = onFailure
    }

    deinit { source?.cancel() }

    /// Starts watching. Files already in the folder are not reported.
    public func start() throws {
        let baseline: [FileSnapshot]
        do {
            baseline = try FileSnapshot.listing(of: folder)
        } catch {
            throw EngineError(Self.explain(error, folder: folder))
        }
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else {
            throw EngineError("Could not watch \(folder.lastPathComponent): \(String(cString: strerror(errno))).")
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .rename, .delete, .link], queue: queue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            if !source.data.isDisjoint(with: [.delete, .rename]), !FileManager.default.fileExists(atPath: self.folder.path) {
                self.fail("The folder was moved or deleted.")
            } else {
                self.look()
            }
        }
        source.setCancelHandler { close(descriptor) }
        queue.sync {
            self.tracker = FolderTracker(baseline: baseline, settleInterval: settleInterval)
            self.source = source
            self.isStopped = false
        }
        source.resume()
    }

    public func stop() {
        queue.sync {
            isStopped = true
            source?.cancel()
            source = nil
            tracker = nil
        }
    }

    /// Keeps a file from being reported as new. Call it before putting a file back into the folder.
    public func ignore(_ file: URL) {
        guard let snapshot = FileSnapshot.of(file) else { return }
        queue.sync { tracker?.markKnown(snapshot.inode) }
    }

    private func look() {
        guard !isStopped, var tracker else { return }
        let listing: [FileSnapshot]
        do {
            listing = try FileSnapshot.listing(of: folder)
        } catch {
            fail(Self.explain(error, folder: folder))
            return
        }
        let settled = tracker.observe(listing)
        self.tracker = tracker
        if !settled.isEmpty { onSettled(settled.map { folder.appendingPathComponent($0) }) }
        // A growing file changes no directory entry, so nothing would announce that it has finished.
        if tracker.needsAnotherLook, !lookScheduled {
            lookScheduled = true
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.lookScheduled = false
                self?.look()
            }
        }
    }

    private func fail(_ message: String) {
        guard !isStopped else { return }
        isStopped = true
        source?.cancel()
        source = nil
        tracker = nil
        onFailure(message)
    }

    static func explain(_ error: Error, folder: URL) -> String {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoPermissionError {
            return "SpeedRacer is not allowed to read \(folder.lastPathComponent). Allow it in System Settings → Privacy & Security → Files and Folders."
        }
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError {
            return "The folder \(folder.lastPathComponent) no longer exists."
        }
        return "Could not read \(folder.lastPathComponent): \(error.localizedDescription)"
    }
}
