import Darwin
import Foundation
import UniformTypeIdentifiers

/// A change to files that an automation asks for.
public enum FileOperation: Codable, Hashable, Sendable {
    case move(from: String, to: String)
    case createFolder(path: String)
    case write(path: String, content: String)
    case append(path: String, text: String)
    case trash(path: String)

    /// The change in plain words, for the run's list of steps.
    public var title: String {
        func short(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
        switch self {
        case .move(let from, let to):
            let sameFolder = (from as NSString).deletingLastPathComponent == (to as NSString).deletingLastPathComponent
            return sameFolder ? "Rename \((from as NSString).lastPathComponent) to \((to as NSString).lastPathComponent)"
                              : "Move \((from as NSString).lastPathComponent) to \(short(to))"
        case .createFolder(let path): return "Create the folder \(short(path))"
        case .write(let path, let content): return "Write \(short(path)) (\(ByteFormat.fileSize(Int64(content.utf8.count))))"
        case .append(let path, _): return "Add to \(short(path))"
        case .trash(let path): return "Move \(short(path)) to the Trash"
        }
    }
}

/// A change that was made, with what is needed to reverse it.
public enum FileChange: Codable, Hashable, Sendable {
    case moved(from: String, to: String)
    case createdFolder(path: String)
    /// `backup` is where the previous version was put, when there was one.
    case wrote(path: String, backup: String?)
    case trashed(original: String, trashPath: String)
}

public struct WorkspaceError: LocalizedError, Sendable, Equatable {
    public var message: String
    /// True when the request was outside what the automation is allowed to do, rather than a mistake or a failure.
    public var isRefusal: Bool

    public init(_ message: String, isRefusal: Bool = false) {
        self.message = message
        self.isRefusal = isRefusal
    }

    public var errorDescription: String? { message }

    static func refused(_ message: String) -> WorkspaceError { WorkspaceError(message, isRefusal: true) }
}

/// Decides which paths an automation may see and change.
///
/// Every path a model gives is made absolute, cleared of `..`, and resolved through any links
/// before it is compared with the granted folders, so no spelling of a path can reach outside them.
public struct PathPolicy: Sendable {
    public enum Access: Sendable { case read, change }

    private struct Root: Sendable {
        var path: String
        var canChange: Bool
    }

    private let roots: [Root]
    /// Where relative paths start: the first granted folder.
    public let base: URL?

    public init(grants: [FolderGrant]) {
        roots = grants.filter { !$0.path.isEmpty }.map { Root(path: Self.canonical($0.url.path), canChange: $0.canChange) }
        base = roots.first.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
    }

    private static func parts(_ path: String) -> [String] {
        var parts: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { _ = parts.popLast() } else { parts.append(String(part)) }
        }
        return parts
    }

    /// A path as written, with `.` and `..` removed but links not followed.
    static func lexical(_ path: String) -> String {
        "/" + parts(path).joined(separator: "/")
    }

    /// The real location of a path: `.` and `..` removed, then links resolved as far as the path exists.
    public static func canonical(_ path: String) -> String {
        let parts = parts(path)
        // Resolve links in the part of the path that exists; what follows is taken as written.
        var existing = parts
        var rest: [String] = []
        var info = stat()
        while !existing.isEmpty, lstat("/" + existing.joined(separator: "/"), &info) != 0 {
            rest.insert(existing.removeLast(), at: 0)
        }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let start = "/" + existing.joined(separator: "/")
        let real = realpath(start, &buffer) != nil ? String(cString: buffer) : start
        let joined = ([real == "/" ? "" : real] + rest).joined(separator: "/")
        return joined.isEmpty ? "/" : joined
    }

    private static func contains(_ root: String, _ path: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }

    /// Places no automation may reach, whatever was granted.
    private static var forbidden: [(path: String, why: String)] {
        let home = canonical(NSHomeDirectory())
        return [
            (canonical(AppPaths.root.path), "SpeedRacer's own data"),
            (home + "/Library", "your Library folder, where apps keep their data and passwords"),
            ("/System", "part of macOS"), ("/Library", "part of macOS"), ("/usr", "part of macOS"),
            ("/bin", "part of macOS"), ("/sbin", "part of macOS"), ("/private/etc", "part of macOS"), ("/dev", "part of macOS"),
        ]
    }

    /// Why a folder should not be granted to an automation at all, or `nil` if it may be.
    public static func grantProblem(_ folder: URL) -> String? {
        let path = canonical(folder.path)
        let home = canonical(NSHomeDirectory())
        if path == "/" || path == "/Users" || path == "/Volumes" { return "That is too much of the disk. Choose a folder inside your home folder." }
        if path == home { return "Your whole home folder is too broad. Choose a folder inside it, such as Downloads or Documents." }
        for blocked in forbidden where contains(blocked.path, path) || contains(path, blocked.path) {
            return "That folder is, or contains, \(blocked.why), which automations cannot work in."
        }
        if path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { return "Hidden folders cannot be given to an automation." }
        return nil
    }

    /// True when the path is one of the granted folders itself.
    public func isGrantRoot(_ url: URL) -> Bool {
        roots.contains { $0.path == url.path }
    }

    /// Turns a path from a model into a real location it may use, or throws saying why not.
    public func resolve(_ raw: String, for access: Access) throws -> URL {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("\0") else { throw WorkspaceError("No path was given.") }
        guard let base else { throw WorkspaceError.refused("This automation has not been given any folders.") }
        if text == "~" || text.hasPrefix("~/") { text = (text as NSString).expandingTildeInPath }
        if !text.hasPrefix("/") { text = base.path + "/" + text }
        let path = Self.canonical(text)

        // The most specific granted folder decides, so a read-only folder inside a changeable one stays read-only.
        guard let root = roots.filter({ Self.contains($0.path, path) }).max(by: { $0.path.count < $1.path.count }) else {
            // A link inside a granted folder can point anywhere. It is judged by where it leads.
            let written = Self.lexical(text)
            if roots.contains(where: { Self.contains($0.path, written) }) {
                throw WorkspaceError.refused("\(raw) is a link to a place outside the folders this automation may use.")
            }
            throw WorkspaceError.refused("\(raw) is outside the folders this automation may use.")
        }
        let below = path.dropFirst(root.path.count).split(separator: "/")
        if below.contains(where: { $0.hasPrefix(".") }) {
            throw WorkspaceError.refused("\(raw) is a hidden file or folder, which automations may not use.")
        }
        for blocked in Self.forbidden where Self.contains(blocked.path, path) {
            throw WorkspaceError.refused("\(raw) is in \(blocked.why), which automations may not use.")
        }
        if access == .change, !root.canChange {
            throw WorkspaceError.refused("\(raw) is in a folder this automation may read but not change.")
        }
        return URL(fileURLWithPath: path)
    }
}

/// The files an automation can see and change, and the only way it can change them.
///
/// Nothing is ever overwritten without keeping the old version, and nothing is deleted: the
/// strongest removal is a move to the Trash, and only when that is allowed. In plan mode, changes
/// are recorded instead of made, while later steps of the same run see them as if they had happened.
public final class FileWorkspace {
    public struct Entry: Equatable, Sendable {
        public var name: String
        public var isFolder: Bool
        public var bytes: Int64
        public var modified: Date?
    }

    /// The most text a single write may hold.
    public static let writeLimit = 1_000_000
    static let listLimit = 300

    public let policy: PathPolicy
    public let canTrash: Bool
    public let plansOnly: Bool
    private let backupFolder: URL
    private let trasher: (URL) throws -> URL
    /// Called with each place the workspace puts something, so a folder watcher can be told to ignore it.
    public var onTouch: ((URL) -> Void)?

    public private(set) var changes: [FileChange] = []
    public private(set) var planned: [FileOperation] = []

    private enum Virtual {
        case folder
        /// A planned move or rename; the real file is still at this path.
        case movedFrom(String)
        case written(String)
    }

    /// Planned changes, as later steps should see them.
    private var virtual: [String: Virtual] = [:]
    private var gone: Set<String> = []

    public init(grants: [FolderGrant], canTrash: Bool, plansOnly: Bool, backupFolder: URL = AutomationStore.backups,
                trasher: @escaping (URL) throws -> URL = FileWorkspace.moveToTrash) {
        policy = PathPolicy(grants: grants)
        self.canTrash = canTrash
        self.plansOnly = plansOnly
        self.backupFolder = backupFolder
        self.trasher = trasher
    }

    public static func moveToTrash(_ url: URL) throws -> URL {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return (result as URL?) ?? url
    }

    // MARK: Looking

    private func isGone(_ path: String) -> Bool {
        gone.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    private func reallyExists(_ path: String) -> (exists: Bool, isFolder: Bool) {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        return (exists, isDirectory.boolValue)
    }

    private func exists(_ url: URL) -> Bool {
        virtual[url.path] != nil || (!isGone(url.path) && reallyExists(url.path).exists)
    }

    private func isFolder(_ url: URL) -> Bool {
        if let planned = virtual[url.path] {
            if case .folder = planned { return true }
            if case .movedFrom(let source) = planned { return reallyExists(source).isFolder }
            return false
        }
        return !isGone(url.path) && reallyExists(url.path).isFolder
    }

    /// What a folder holds, hidden files left out.
    public func list(_ raw: String) throws -> (folder: URL, entries: [Entry], truncated: Bool) {
        let folder = try policy.resolve(raw, for: .read)
        guard exists(folder) else { throw WorkspaceError("There is no folder at \(raw).") }
        guard isFolder(folder) else { throw WorkspaceError("\(raw) is a file, not a folder. Use read_file for files.") }
        var entries: [Entry] = []
        if virtual[folder.path] == nil {
            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey]
            let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
            for item in found where !isGone(folder.appendingPathComponent(item.lastPathComponent).path) {
                var values = try? item.resourceValues(forKeys: Set(keys))
                if values?.isSymbolicLink == true {
                    // A link is listed as what it leads to, and not at all when that is somewhere off limits.
                    guard let target = try? policy.resolve(item.path, for: .read) else { continue }
                    values = try? target.resourceValues(forKeys: Set(keys))
                }
                entries.append(Entry(name: item.lastPathComponent, isFolder: values?.isDirectory == true,
                                     bytes: Int64(values?.fileSize ?? 0), modified: values?.contentModificationDate))
            }
        }
        for (path, planned) in virtual where (path as NSString).deletingLastPathComponent == folder.path {
            let name = (path as NSString).lastPathComponent
            guard !entries.contains(where: { $0.name == name }) else { continue }
            switch planned {
            case .folder: entries.append(Entry(name: name, isFolder: true, bytes: 0, modified: nil))
            case .written(let content): entries.append(Entry(name: name, isFolder: false, bytes: Int64(content.utf8.count), modified: nil))
            case .movedFrom(let source):
                let snapshot = FileSnapshot.of(URL(fileURLWithPath: source))
                entries.append(Entry(name: name, isFolder: reallyExists(source).isFolder, bytes: snapshot?.bytes ?? 0, modified: snapshot?.modified))
            }
        }
        entries.sort {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        return (folder, Array(entries.prefix(Self.listLimit)), entries.count > Self.listLimit)
    }

    /// Where a file's bytes really are, allowing for planned moves, or its planned text.
    private func source(of url: URL) throws -> (file: URL?, text: String?) {
        if let planned = virtual[url.path] {
            switch planned {
            case .written(let content): return (nil, content)
            case .movedFrom(let source): return (URL(fileURLWithPath: source), nil)
            case .folder: throw WorkspaceError("\(url.lastPathComponent) is a folder. Use list_folder for folders.")
            }
        }
        let real = reallyExists(url.path)
        guard real.exists, !isGone(url.path) else { throw WorkspaceError("There is no file at \(url.path).") }
        guard !real.isFolder else { throw WorkspaceError("\(url.lastPathComponent) is a folder. Use list_folder for folders.") }
        return (url, nil)
    }

    /// The facts about a file, with the start of its text.
    public func read(_ raw: String, limit: Int = 6000) throws -> (url: URL, facts: FileFacts, text: String?, truncated: Bool) {
        let url = try policy.resolve(raw, for: .read)
        let found = try source(of: url)
        if let text = found.text {
            let cut = String(text.prefix(limit))
            return (url, FileFacts(name: url.lastPathComponent, kind: "Text", bytes: Int64(text.utf8.count)), cut, cut.count < text.count)
        }
        var facts = FileFacts.gather(found.file!, readsContents: false)
        facts.name = url.lastPathComponent
        let text = FileFacts.text(of: found.file!, limit: limit)
        return (url, facts, text?.text, text?.truncated ?? false)
    }

    // MARK: Changing

    /// Carries out a change, or in plan mode records it. Returns what to tell the model.
    @discardableResult
    public func perform(_ operation: FileOperation) throws -> String {
        switch operation {
        case .move(let from, let to): return try move(from, to)
        case .createFolder(let path): return try createFolder(path)
        case .write(let path, let content): return try write(path, content, appending: false)
        case .append(let path, let text): return try write(path, text, appending: true)
        case .trash(let path): return try trash(path)
        }
    }

    private var planNote: String { plansOnly ? " This is planned and waits for the user's OK; carry on as if it were done." : "" }

    private func record(_ operation: FileOperation) {
        if plansOnly { planned.append(operation) }
    }

    /// Makes sure the folder a new item goes in exists, creating what is missing.
    private func ensureParent(of url: URL) throws {
        var missing: [URL] = []
        var folder = url.deletingLastPathComponent()
        while !exists(folder), folder.path != "/" {
            missing.insert(folder, at: 0)
            folder.deleteLastPathComponent()
        }
        guard isFolder(folder) else { throw WorkspaceError("\(folder.lastPathComponent) is a file, so nothing can be put inside it.") }
        for folder in missing {
            if plansOnly {
                virtual[folder.path] = .folder
            } else {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                changes.append(.createdFolder(path: folder.path))
                onTouch?(folder)
            }
        }
    }

    /// `url` if nothing is there, otherwise the same name with " 2", " 3"… before the extension.
    private func freeName(_ url: URL) -> URL {
        var candidate = url
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var number = 2
        // lstat also sees broken links, which the existence check reports as missing.
        while exists(candidate) || (!isGone(candidate.path) && FileSnapshot.of(candidate) != nil) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return candidate
    }

    private func move(_ from: String, _ to: String) throws -> String {
        let source = try policy.resolve(from, for: .change)
        guard exists(source) else { throw WorkspaceError("There is nothing at \(from) to move.") }
        guard !policy.isGrantRoot(source) else { throw WorkspaceError.refused("A folder the automation was given cannot itself be moved.") }
        var destination = try policy.resolve(to, for: .change)
        // "Move x into this folder" is what a path to an existing folder means.
        if to.hasSuffix("/") || isFolder(destination) {
            destination = try policy.resolve(destination.appendingPathComponent(source.lastPathComponent).path, for: .change)
        }
        guard destination.path != source.path else { return "\(source.lastPathComponent) is already there. Nothing was changed." }
        guard !destination.path.hasPrefix(source.path + "/") else { throw WorkspaceError("A folder cannot be moved inside itself.") }
        try ensureParent(of: destination)
        let wanted = destination.lastPathComponent
        destination = freeName(destination)

        if plansOnly {
            let origin: Virtual
            if let planned = virtual.removeValue(forKey: source.path) {
                origin = planned
            } else {
                origin = .movedFrom(source.path)
                gone.insert(source.path)
            }
            virtual[destination.path] = origin
        } else {
            try FileManager.default.moveItem(at: source, to: destination)
            changes.append(.moved(from: source.path, to: destination.path))
            onTouch?(destination)
        }
        record(.move(from: source.path, to: destination.path))
        let note = destination.lastPathComponent == wanted ? "" : " The name \(wanted) was taken, so it is now \(destination.lastPathComponent)."
        return "Moved \(source.lastPathComponent) to \(destination.path)." + note + planNote
    }

    private func createFolder(_ raw: String) throws -> String {
        let folder = try policy.resolve(raw, for: .change)
        if exists(folder) {
            guard isFolder(folder) else { throw WorkspaceError("A file named \(folder.lastPathComponent) is already there.") }
            return "The folder \(folder.path) already exists."
        }
        try ensureParent(of: folder)
        if plansOnly {
            virtual[folder.path] = .folder
        } else {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            changes.append(.createdFolder(path: folder.path))
            onTouch?(folder)
        }
        record(.createFolder(path: folder.path))
        return "Created the folder \(folder.path)." + planNote
    }

    private func write(_ raw: String, _ text: String, appending: Bool) throws -> String {
        let file = try policy.resolve(raw, for: .change)
        guard !isFolder(file) else { throw WorkspaceError("\(file.lastPathComponent) is a folder, so it cannot be written as a file.") }
        guard !policy.isGrantRoot(file) else { throw WorkspaceError("That path is a folder the automation was given, not a file.") }

        var content = text
        if appending, exists(file) {
            let found = try source(of: file)
            var existing = found.text ?? ""
            if let real = found.file {
                guard let data = try? Data(contentsOf: real), !data.contains(0), let decoded = String(data: data, encoding: .utf8) else {
                    throw WorkspaceError("\(file.lastPathComponent) is not a text file, so text cannot be added to it.")
                }
                existing = decoded
            }
            if !existing.isEmpty, !existing.hasSuffix("\n") { existing += "\n" }
            content = existing + text
        }
        guard content.utf8.count <= Self.writeLimit else {
            throw WorkspaceError("That is too much text for one file (the limit is \(ByteFormat.fileSize(Int64(Self.writeLimit)))).")
        }
        try ensureParent(of: file)
        let replaced = exists(file)

        if plansOnly {
            if virtual[file.path] == nil, replaced { gone.insert(file.path) }
            virtual[file.path] = .written(content)
        } else {
            var backup: URL?
            if replaced {
                // The old version is kept, so the write can be undone.
                try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true)
                backup = backupFolder.appendingPathComponent("\(UUID().uuidString)-\(file.lastPathComponent)")
                try FileManager.default.moveItem(at: file, to: backup!)
            }
            do {
                try Data(content.utf8).write(to: file, options: .withoutOverwriting)
            } catch {
                if let backup { try? FileManager.default.moveItem(at: backup, to: file) }
                throw error
            }
            changes.append(.wrote(path: file.path, backup: backup?.path))
            onTouch?(file)
        }
        record(appending ? .append(path: file.path, text: text) : .write(path: file.path, content: text))
        let verb = appending ? (replaced ? "Added the text to" : "Created") : (replaced ? "Replaced" : "Created")
        return "\(verb) \(file.path)." + (replaced && !appending ? " The previous version was kept and can be restored." : "") + planNote
    }

    private func trash(_ raw: String) throws -> String {
        guard canTrash else { throw WorkspaceError.refused("This automation is not allowed to move things to the Trash.") }
        let target = try policy.resolve(raw, for: .change)
        guard exists(target) else { throw WorkspaceError("There is nothing at \(raw).") }
        guard !policy.isGrantRoot(target) else { throw WorkspaceError.refused("A folder the automation was given cannot itself be put in the Trash.") }
        if plansOnly {
            if virtual.removeValue(forKey: target.path) == nil { gone.insert(target.path) }
        } else {
            let trashed = try trasher(target)
            changes.append(.trashed(original: target.path, trashPath: trashed.path))
        }
        record(.trash(path: target.path))
        return "Moved \(target.lastPathComponent) to the Trash." + planNote
    }

    // MARK: Undo

    /// Reverses changes, newest first. Returns a line for each that could not be reversed.
    ///
    /// Undoing never destroys anything either: a file the automation wrote goes to the Trash.
    public static func undo(_ changes: [FileChange], trasher: (URL) throws -> URL = FileWorkspace.moveToTrash,
                            willRestore: (URL) -> Void = { _ in }) -> [String] {
        let manager = FileManager.default
        var problems: [String] = []

        func free(_ url: URL) -> URL {
            var candidate = url
            var number = 2
            while FileSnapshot.of(candidate) != nil {
                let base = url.deletingPathExtension().lastPathComponent
                let name = url.pathExtension.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(url.pathExtension)"
                candidate = url.deletingLastPathComponent().appendingPathComponent(name)
                number += 1
            }
            return candidate
        }

        func putBack(_ current: URL, _ original: URL) {
            guard manager.fileExists(atPath: current.path) else {
                problems.append("\(current.lastPathComponent) is no longer where it was put.")
                return
            }
            do {
                willRestore(current)
                try manager.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.moveItem(at: current, to: free(original))
            } catch {
                problems.append("\(current.lastPathComponent) could not be put back: \(error.localizedDescription)")
            }
        }

        for change in changes.reversed() {
            switch change {
            case .moved(let from, let to):
                putBack(URL(fileURLWithPath: to), URL(fileURLWithPath: from))
            case .trashed(let original, let trashPath):
                putBack(URL(fileURLWithPath: trashPath), URL(fileURLWithPath: original))
            case .createdFolder(let path):
                // Only an empty folder is removed; rmdir refuses anything else.
                let contents = (try? manager.contentsOfDirectory(atPath: path)) ?? ["?"]
                if contents.allSatisfy({ $0 == ".DS_Store" }) {
                    try? manager.removeItem(atPath: path + "/.DS_Store")
                    rmdir(path)
                }
            case .wrote(let path, let backup):
                let file = URL(fileURLWithPath: path)
                if manager.fileExists(atPath: path) {
                    do { _ = try trasher(file) } catch {
                        problems.append("\(file.lastPathComponent) could not be removed: \(error.localizedDescription)")
                        continue
                    }
                }
                if let backup { putBack(URL(fileURLWithPath: backup), file) }
            }
        }
        return problems
    }
}
