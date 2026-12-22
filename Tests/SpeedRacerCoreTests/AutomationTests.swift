import Foundation
import Network
import Testing
@testable import SpeedRacerCore

/// A scratch folder that is removed when the test ends.
final class Scratch {
    let url: URL
    /// The folder's real path, as the path policy reports paths.
    var path: String { PathPolicy.canonical(url.path) }

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("speedracer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func file(_ name: String, _ contents: String = "hello") throws -> URL {
        let file = url.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file)
        return file
    }

    @discardableResult
    func folder(_ name: String) throws -> URL {
        let folder = url.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path)
    }

    func text(_ path: String) -> String? {
        try? String(contentsOf: url.appendingPathComponent(path), encoding: .utf8)
    }

    func names(_ path: String = "") -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent(path).path)) ?? []).sorted()
    }

    /// A workspace on this folder whose "Trash" and backups are folders inside it, so tests leave nothing behind.
    func workspace(canChange: Bool = true, canTrash: Bool = false, plansOnly: Bool = false, extra: [FolderGrant] = []) -> FileWorkspace {
        let trash = url.appendingPathComponent("FakeTrash", isDirectory: true)
        return FileWorkspace(
            grants: [FolderGrant(path: url.appendingPathComponent("Work").path, canChange: canChange)] + extra,
            canTrash: canTrash, plansOnly: plansOnly, backupFolder: url.appendingPathComponent("Backups"), trasher: Self.trasher(into: trash))
    }

    static func trasher(into trash: URL) -> (URL) throws -> URL {
        { item in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let destination = trash.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(item.lastPathComponent)")
            try FileManager.default.moveItem(at: item, to: destination)
            return destination
        }
    }
}

private func snapshot(_ name: String, _ inode: UInt64, bytes: Int64 = 100, modified: TimeInterval = 0, regular: Bool = true) -> FileSnapshot {
    FileSnapshot(name: name, inode: inode, bytes: bytes, modified: Date(timeIntervalSince1970: modified), isRegularFile: regular)
}

private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_000 + seconds) }

private func refusal(_ body: () throws -> Void) -> Bool {
    do {
        try body()
        return false
    } catch {
        return (error as? WorkspaceError)?.isRefusal == true
    }
}

// MARK: Watching a folder

@Suite struct FolderTrackerTests {
    @Test func filesPresentAtTheStartAreLeftAlone() {
        var tracker = FolderTracker(baseline: [snapshot("old.pdf", 1)])
        #expect(tracker.observe([snapshot("old.pdf", 1)], now: at(0)).isEmpty)
        #expect(tracker.observe([snapshot("old.pdf", 1)], now: at(60)).isEmpty)
        #expect(!tracker.needsAnotherLook)
    }

    @Test func aNewFileIsReportedOnceItStopsChanging() {
        var tracker = FolderTracker(baseline: [], settleInterval: 3)
        #expect(tracker.observe([snapshot("a.zip", 2, bytes: 10)], now: at(0)).isEmpty)
        #expect(tracker.needsAnotherLook)
        // Still growing: the wait starts again.
        #expect(tracker.observe([snapshot("a.zip", 2, bytes: 50)], now: at(2)).isEmpty)
        #expect(tracker.observe([snapshot("a.zip", 2, bytes: 50)], now: at(4)).isEmpty)
        #expect(tracker.observe([snapshot("a.zip", 2, bytes: 50)], now: at(5.1)) == ["a.zip"])
        // And only once.
        #expect(tracker.observe([snapshot("a.zip", 2, bytes: 50)], now: at(30)).isEmpty)
        #expect(!tracker.needsAnotherLook)
    }

    @Test func aDownloadInProgressWaitsForItsFinalName() {
        var tracker = FolderTracker(baseline: [], settleInterval: 3)
        #expect(tracker.observe([snapshot("Unconfirmed 5512.crdownload", 7)], now: at(0)).isEmpty)
        #expect(tracker.observe([snapshot("Unconfirmed 5512.crdownload", 7)], now: at(20)).isEmpty)
        #expect(!tracker.needsAnotherLook)
        // The browser renames the same file when the download completes.
        #expect(tracker.observe([snapshot("report.pdf", 7)], now: at(21)).isEmpty)
        #expect(tracker.observe([snapshot("report.pdf", 7)], now: at(24.5)) == ["report.pdf"])
    }

    @Test func anEmptyPlaceholderIsNotAFile() {
        var tracker = FolderTracker(baseline: [], settleInterval: 3)
        #expect(tracker.observe([snapshot("movie.mp4", 3, bytes: 0), snapshot("movie.mp4.part", 4)], now: at(0)).isEmpty)
        #expect(tracker.observe([snapshot("movie.mp4", 3, bytes: 0), snapshot("movie.mp4.part", 4)], now: at(60)).isEmpty)
        #expect(!tracker.needsAnotherLook)
        // The finished download replaces the placeholder.
        #expect(tracker.observe([snapshot("movie.mp4", 4, bytes: 900)], now: at(61)).isEmpty)
        #expect(tracker.observe([snapshot("movie.mp4", 4, bytes: 900)], now: at(65)) == ["movie.mp4"])
    }

    @Test func renamingAKnownFileDoesNotMakeItNew() {
        var tracker = FolderTracker(baseline: [snapshot("notes.txt", 9)], settleInterval: 3)
        #expect(tracker.observe([snapshot("notes final.txt", 9)], now: at(0)).isEmpty)
        #expect(tracker.observe([snapshot("notes final.txt", 9)], now: at(10)).isEmpty)
    }

    @Test func foldersHiddenFilesAndMarkedFilesAreIgnored() {
        var tracker = FolderTracker(baseline: [], settleInterval: 1)
        let listing = [snapshot("Invoices", 20, regular: false), snapshot(".DS_Store", 21), snapshot("back.pdf", 22)]
        tracker.markKnown(22)
        #expect(tracker.observe(listing, now: at(0)).isEmpty)
        #expect(tracker.observe(listing, now: at(5)).isEmpty)
    }
}

@Suite struct FolderWatcherTests {
    /// Collects what the watcher reports, which arrives on its own queue.
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func add(_ urls: [URL]) {
            lock.withLock { names += urls.map(\.lastPathComponent) }
        }
        var all: [String] { lock.withLock { names } }
    }

    @Test func reportsAFileWrittenIntoTheFolder() async throws {
        let scratch = try Scratch()
        try scratch.file("already-here.txt")
        try scratch.folder("Sub")
        let box = Box()
        let watcher = FolderWatcher(folder: scratch.url, settleInterval: 0.3, onSettled: { box.add($0) })
        try watcher.start()
        defer { watcher.stop() }

        try scratch.file("new.pdf", "content")
        try scratch.file("half.crdownload", "partial")
        try scratch.file("Sub/inside.txt", "not at the top level")
        // macOS tells of changes late when it has many to tell of, such as after a build.
        for _ in 0..<200 where box.all.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(box.all == ["new.pdf"])

        // Finishing the download renames it, which is when it counts.
        try FileManager.default.moveItem(at: scratch.url.appendingPathComponent("half.crdownload"), to: scratch.url.appendingPathComponent("song.mp3"))
        for _ in 0..<200 where box.all.count < 2 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(box.all == ["new.pdf", "song.mp3"])
    }

    @Test func aFileTheAppPutThereIsNotReported() async throws {
        let scratch = try Scratch()
        let box = Box()
        let watcher = FolderWatcher(folder: scratch.url, settleInterval: 0.2, onSettled: { box.add($0) })
        try watcher.start()
        defer { watcher.stop() }

        // Something an automation wrote, and something being put back by undo.
        watcher.ignore(try scratch.file("Log.txt"))
        let moved = try scratch.file("Sub/returning.txt")
        watcher.ignore(moved)
        try FileManager.default.moveItem(at: moved, to: scratch.url.appendingPathComponent("returning.txt"))
        try scratch.file("other.txt")
        for _ in 0..<200 where box.all.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .milliseconds(600))
        #expect(box.all == ["other.txt"])
    }

    @Test func aMissingFolderIsAnError() {
        let watcher = FolderWatcher(folder: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"), onSettled: { _ in })
        #expect(throws: EngineError.self) { try watcher.start() }
    }
}

// MARK: Limits on files

@Suite struct PathPolicyTests {
    @Test func pathsStayInsideTheGrantedFolders() throws {
        let scratch = try Scratch()
        try scratch.file("Work/a.txt")
        try scratch.file("Secret/key.txt")
        let policy = PathPolicy(grants: [FolderGrant(path: scratch.url.appendingPathComponent("Work").path, canChange: true)])
        let root = scratch.path + "/Work"

        #expect(try policy.resolve(root + "/a.txt", for: .read).path == root + "/a.txt")
        #expect(try policy.resolve("a.txt", for: .change).path == root + "/a.txt")
        #expect(try policy.resolve("New Folder/b.txt", for: .change).path == root + "/New Folder/b.txt")
        #expect(try policy.resolve(root + "/sub/../a.txt", for: .read).path == root + "/a.txt")
        #expect(try policy.resolve(root, for: .read).path == root)

        for outside in ["../Secret/key.txt", root + "/../Secret/key.txt", scratch.path + "/Secret/key.txt", "/etc/passwd",
                        "~/Documents/x.txt", root + "Other/x", "/", "sub/../../Secret"] {
            #expect(refusal { _ = try policy.resolve(outside, for: .read) }, "\(outside) should be refused")
        }
        #expect(throws: WorkspaceError.self) { try policy.resolve("  ", for: .read) }
    }

    @Test func linksCannotLeadOutside() throws {
        let scratch = try Scratch()
        try scratch.file("Secret/key.txt")
        try scratch.folder("Work")
        let link = scratch.url.appendingPathComponent("Work/shortcut")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: scratch.url.appendingPathComponent("Secret"))
        let policy = PathPolicy(grants: [FolderGrant(path: scratch.url.appendingPathComponent("Work").path, canChange: true)])
        #expect(refusal { _ = try policy.resolve("shortcut/key.txt", for: .read) })
        #expect(refusal { _ = try policy.resolve("shortcut/new.txt", for: .change) })
        #expect(refusal { _ = try policy.resolve("shortcut", for: .read) })
    }

    @Test func aLinkThatLeadsOutsideIsRefusedAndLeftOutOfListings() throws {
        let scratch = try Scratch()
        try scratch.file("Work/a.txt", "a")
        try scratch.file("Work/Sub/b.txt", "b")
        try scratch.file("Cloud/private.txt", "secret")
        let work = scratch.url.appendingPathComponent("Work")
        try FileManager.default.createSymbolicLink(at: work.appendingPathComponent("Cloud Drive"), withDestinationURL: scratch.url.appendingPathComponent("Cloud"))
        try FileManager.default.createSymbolicLink(at: work.appendingPathComponent("Shortcut"), withDestinationURL: work.appendingPathComponent("Sub"))
        let workspace = scratch.workspace()

        // The link out is not shown; the link that stays inside is shown as the folder it leads to.
        let entries = try workspace.list(".").entries
        #expect(entries.map(\.name) == ["Shortcut", "Sub", "a.txt"] && entries[0].isFolder)
        #expect(try workspace.list("Shortcut").entries.map(\.name) == ["b.txt"])
        do {
            _ = try workspace.list("Cloud Drive")
            Issue.record("a link leading outside was followed")
        } catch let error as WorkspaceError {
            #expect(error.isRefusal && error.message.contains("is a link to a place outside"))
        }
        #expect(refusal { try workspace.read("Cloud Drive/private.txt") })
        #expect(refusal { try workspace.perform(.move(from: "a.txt", to: "Cloud Drive/a.txt")) })
        #expect(scratch.exists("Work/a.txt") && scratch.names("Cloud") == ["private.txt"])
    }

    @Test func hiddenFilesAndReadOnlyFoldersAreProtected() throws {
        let scratch = try Scratch()
        try scratch.file("Work/.env", "TOKEN=1")
        try scratch.file("Work/Locked/x.txt")
        try scratch.file("Reference/doc.txt")
        let policy = PathPolicy(grants: [
            FolderGrant(path: scratch.url.appendingPathComponent("Work").path, canChange: true),
            FolderGrant(path: scratch.url.appendingPathComponent("Reference").path, canChange: false),
            FolderGrant(path: scratch.url.appendingPathComponent("Work/Locked").path, canChange: false),
        ])
        #expect(refusal { _ = try policy.resolve(".env", for: .read) })
        #expect(refusal { _ = try policy.resolve(".git/config", for: .read) })
        #expect(refusal { _ = try policy.resolve("sub/.hidden/x", for: .change) })
        // Reading a read-only folder is fine; changing it is not, even when it sits inside a changeable one.
        #expect(try policy.resolve(scratch.path + "/Reference/doc.txt", for: .read).lastPathComponent == "doc.txt")
        #expect(refusal { _ = try policy.resolve(scratch.path + "/Reference/doc.txt", for: .change) })
        #expect(refusal { _ = try policy.resolve("Locked/x.txt", for: .change) })
        #expect(try policy.resolve("Locked/x.txt", for: .read).lastPathComponent == "x.txt")

        #expect(refusal { _ = try PathPolicy(grants: []).resolve("/tmp/x", for: .read) })
    }

    @Test func somePlacesCanNeverBeGranted() throws {
        let scratch = try Scratch()
        let home = URL(fileURLWithPath: NSHomeDirectory())
        #expect(PathPolicy.grantProblem(scratch.url) == nil)
        #expect(PathPolicy.grantProblem(home.appendingPathComponent("Downloads")) == nil)
        for bad in [URL(fileURLWithPath: "/"), home, home.appendingPathComponent("Library"), home.appendingPathComponent("Library/Keychains"),
                    home.appendingPathComponent(".ssh"), URL(fileURLWithPath: "/System/Library"), AppPaths.root, URL(fileURLWithPath: "/Users")] {
            #expect(PathPolicy.grantProblem(bad) != nil, "\(bad.path) should not be grantable")
        }
        // Even if such a grant got in, the paths under it are refused.
        let policy = PathPolicy(grants: [FolderGrant(path: home.path, canChange: true)])
        #expect(refusal { _ = try policy.resolve("Library/Keychains/login.keychain-db", for: .read) })
        #expect(refusal { _ = try policy.resolve(AppPaths.root.appendingPathComponent("settings.json").path, for: .read) })
        #expect(refusal { _ = try policy.resolve(".ssh/id_ed25519", for: .read) })
    }
}

@Suite struct FileWorkspaceTests {
    @Test func movesRenamesAndNeverOverwrites() throws {
        let scratch = try Scratch()
        try scratch.file("Work/report.pdf", "one")
        try scratch.folder("Work/Images")
        try scratch.file("Work/cat.png", "cat")
        let workspace = scratch.workspace()

        // Missing folders on the way are created.
        #expect(try workspace.perform(.move(from: "report.pdf", to: "Papers/2026/report.pdf")).contains("Moved report.pdf"))
        #expect(scratch.text("Work/Papers/2026/report.pdf") == "one" && !scratch.exists("Work/report.pdf"))
        // A path to an existing folder means "into it".
        try workspace.perform(.move(from: "cat.png", to: "Images"))
        #expect(scratch.exists("Work/Images/cat.png"))
        // A taken name gets a number.
        try scratch.file("Work/report.pdf", "two")
        let message = try workspace.perform(.move(from: "report.pdf", to: "Papers/2026/report.pdf"))
        #expect(message.contains("report 2.pdf"))
        #expect(scratch.text("Work/Papers/2026/report.pdf") == "one" && scratch.text("Work/Papers/2026/report 2.pdf") == "two")
        // Rename in place.
        try workspace.perform(.move(from: "Images/cat.png", to: "Images/kitten.png"))
        #expect(scratch.names("Work/Images") == ["kitten.png"])

        #expect(throws: WorkspaceError.self) { try workspace.perform(.move(from: "missing.txt", to: "x.txt")) }
        #expect(throws: WorkspaceError.self) { try workspace.perform(.move(from: "Papers", to: "Papers/2026/Papers")) }
        #expect(refusal { try workspace.perform(.move(from: scratch.path + "/Work", to: "Elsewhere")) })
        #expect(refusal { try workspace.perform(.move(from: "Images/kitten.png", to: "../kitten.png")) })
        #expect(scratch.names() == ["Work"])
    }

    @Test func writesKeepThePreviousVersion() throws {
        let scratch = try Scratch()
        try scratch.file("Work/notes.txt", "old text")
        let workspace = scratch.workspace()
        try workspace.perform(.write(path: "summary.txt", content: "fresh"))
        try workspace.perform(.write(path: "notes.txt", content: "new text"))
        try workspace.perform(.append(path: "Log.txt", text: "first"))
        try workspace.perform(.append(path: "Log.txt", text: "second"))
        #expect(scratch.text("Work/summary.txt") == "fresh" && scratch.text("Work/notes.txt") == "new text")
        #expect(scratch.text("Work/Log.txt") == "first\nsecond")
        let backups = scratch.names("Backups")
        #expect(backups.count == 2)
        #expect(backups.contains { $0.hasSuffix("-notes.txt") && scratch.text("Backups/\($0)") == "old text" })

        try scratch.folder("Work/Folder")
        #expect(throws: WorkspaceError.self) { try workspace.perform(.write(path: "Folder", content: "x")) }
        #expect(throws: WorkspaceError.self) { try workspace.perform(.write(path: "big.txt", content: String(repeating: "x", count: FileWorkspace.writeLimit + 1))) }
        try Data([0, 1, 2]).write(to: scratch.url.appendingPathComponent("Work/blob.bin"))
        #expect(throws: WorkspaceError.self) { try workspace.perform(.append(path: "blob.bin", text: "x")) }

        // Undo restores every file to how it was and removes what was created.
        #expect(FileWorkspace.undo(workspace.changes, trasher: Scratch.trasher(into: scratch.url.appendingPathComponent("FakeTrash"))).isEmpty)
        #expect(scratch.text("Work/notes.txt") == "old text")
        #expect(!scratch.exists("Work/summary.txt") && !scratch.exists("Work/Log.txt"))
    }

    @Test func nothingIsDeletedAndTrashNeedsPermission() throws {
        let scratch = try Scratch()
        try scratch.file("Work/junk.tmp")
        #expect(refusal { try scratch.workspace().perform(.trash(path: "junk.tmp")) })
        #expect(scratch.exists("Work/junk.tmp"))

        let workspace = scratch.workspace(canTrash: true)
        try workspace.perform(.trash(path: "junk.tmp"))
        #expect(!scratch.exists("Work/junk.tmp") && scratch.names("FakeTrash").count == 1)
        #expect(refusal { try workspace.perform(.trash(path: scratch.path + "/Work")) })
        #expect(FileWorkspace.undo(workspace.changes).isEmpty)
        #expect(scratch.exists("Work/junk.tmp"))
    }

    @Test func aReadOnlyFolderCannotBeChanged() throws {
        let scratch = try Scratch()
        try scratch.file("Work/a.txt")
        let workspace = scratch.workspace(canChange: false)
        #expect(try workspace.read("a.txt").text == "hello")
        for operation in [FileOperation.move(from: "a.txt", to: "b.txt"), .createFolder(path: "New"), .write(path: "c.txt", content: "x"),
                          .append(path: "a.txt", text: "x"), .trash(path: "a.txt")] {
            #expect(refusal { try workspace.perform(operation) })
        }
        #expect(scratch.names("Work") == ["a.txt"] && scratch.text("Work/a.txt") == "hello")
    }

    @Test func undoReversesAWholeRun() throws {
        let scratch = try Scratch()
        try scratch.file("Work/a.pdf", "A")
        try scratch.file("Work/b.pdf", "B")
        let workspace = scratch.workspace()
        try workspace.perform(.createFolder(path: "Docs"))
        try workspace.perform(.move(from: "a.pdf", to: "Docs/a.pdf"))
        try workspace.perform(.move(from: "b.pdf", to: "Docs/Old/b.pdf"))
        #expect(scratch.names("Work") == ["Docs"])
        var restored: [String] = []
        #expect(FileWorkspace.undo(workspace.changes, willRestore: { restored.append($0.lastPathComponent) }).isEmpty)
        #expect(scratch.names("Work") == ["a.pdf", "b.pdf"])
        #expect(restored == ["b.pdf", "a.pdf"])

        // If a name was reused meanwhile, both files survive; a file that has gone is reported.
        let again = scratch.workspace()
        try again.perform(.move(from: "a.pdf", to: "Docs/a.pdf"))
        try again.perform(.move(from: "b.pdf", to: "Docs/b.pdf"))
        try scratch.file("Work/a.pdf", "a different file")
        try FileManager.default.removeItem(at: scratch.url.appendingPathComponent("Work/Docs/b.pdf"))
        let problems = FileWorkspace.undo(again.changes)
        #expect(problems.count == 1 && problems[0].contains("b.pdf"))
        #expect(scratch.text("Work/a.pdf") == "a different file" && scratch.text("Work/a 2.pdf") == "A")
    }

    @Test func planningChangesNothingButLooksDoneToLaterSteps() throws {
        let scratch = try Scratch()
        try scratch.file("Work/invoice.pdf", "INV")
        try scratch.file("Work/photo.jpg", "JPG")
        try scratch.file("Work/Log.txt", "line 1")
        let before = scratch.names("Work")
        let workspace = scratch.workspace(canTrash: true, plansOnly: true)

        #expect(try workspace.perform(.move(from: "invoice.pdf", to: "Invoices/invoice.pdf")).contains("waits for the user's OK"))
        try workspace.perform(.createFolder(path: "Pictures"))
        try workspace.perform(.move(from: "photo.jpg", to: "Pictures"))
        try workspace.perform(.append(path: "Log.txt", text: "line 2"))
        try workspace.perform(.write(path: "Invoices/README.txt", content: "bills"))
        // A file that was moved in the plan can be moved again, read, and trashed.
        try workspace.perform(.move(from: "Pictures/photo.jpg", to: "Pictures/holiday.jpg"))
        #expect(try workspace.read("Pictures/holiday.jpg").facts.bytes == 3)
        #expect(try workspace.read("Log.txt").text == "line 1\nline 2")
        #expect(try workspace.list(".").entries.map(\.name) == ["Invoices", "Pictures", "Log.txt"])
        #expect(try workspace.list("Invoices").entries.map(\.name) == ["invoice.pdf", "README.txt"])
        #expect(try workspace.list("Pictures").entries.map(\.name) == ["holiday.jpg"])
        #expect(throws: WorkspaceError.self) { try workspace.read("invoice.pdf") }
        #expect(throws: WorkspaceError.self) { try workspace.perform(.move(from: "photo.jpg", to: "x.jpg")) }

        // Nothing on disk has changed.
        #expect(scratch.names("Work") == before && scratch.text("Work/Log.txt") == "line 1")
        #expect(workspace.changes.isEmpty && workspace.planned.count == 6)
        #expect(refusal { try workspace.perform(.move(from: "Log.txt", to: "../../Log.txt")) })
        #expect(workspace.planned.count == 6)

        // Approval replays the plan for real.
        let real = scratch.workspace(canTrash: true)
        for operation in workspace.planned { try real.perform(operation) }
        #expect(scratch.names("Work") == ["Invoices", "Log.txt", "Pictures"])
        #expect(scratch.names("Work/Invoices") == ["README.txt", "invoice.pdf"])
        #expect(scratch.names("Work/Pictures") == ["holiday.jpg"])
        #expect(scratch.text("Work/Log.txt") == "line 1\nline 2")
        #expect(FileWorkspace.undo(real.changes, trasher: Scratch.trasher(into: scratch.url.appendingPathComponent("FakeTrash"))).isEmpty)
        #expect(scratch.names("Work") == before && scratch.text("Work/Log.txt") == "line 1")
    }

    @Test func listsAndReads() throws {
        let scratch = try Scratch()
        try scratch.file("Work/b.txt", "line one\nline two\n" + String(repeating: "word ", count: 3000))
        try scratch.file("Work/a.txt", "short")
        try scratch.file("Work/.secret", "x")
        try scratch.folder("Work/Zed")
        try Data([0x89, 0x50, 0x00]).write(to: scratch.url.appendingPathComponent("Work/pic.png"))
        let workspace = scratch.workspace()
        let listing = try workspace.list(scratch.path + "/Work")
        #expect(listing.entries.map(\.name) == ["Zed", "a.txt", "b.txt", "pic.png"])
        #expect(listing.entries[0].isFolder && listing.entries[1].bytes == 5)

        let long = try workspace.read("b.txt", limit: 400)
        #expect(long.truncated && long.text?.hasPrefix("line one\nline two\nword") == true && (long.text?.count ?? 0) <= 400)
        #expect(try workspace.read("a.txt").truncated == false)
        #expect(try workspace.read("pic.png").text == nil)
        #expect(throws: WorkspaceError.self) { try workspace.read("Zed") }
        #expect(throws: WorkspaceError.self) { try workspace.list("a.txt") }
        #expect(throws: WorkspaceError.self) { try workspace.read("nothing.txt") }
        #expect(refusal { _ = try workspace.read(".secret") })
    }
}

@Suite struct FileFactsTests {
    @Test func readsTheStartOfTextButNotBinary() throws {
        let scratch = try Scratch()
        let text = try scratch.file("notes.md", "# Trip\n\n\nPack   the\ttent.\n" + String(repeating: "more words ", count: 400))
        let facts = FileFacts.gather(text, excerptLimit: 200)
        #expect(facts.name == "notes.md")
        #expect(facts.excerpt?.hasPrefix("# Trip Pack the tent. more words") == true)
        #expect((facts.excerpt?.count ?? 999) <= 200)
        #expect(FileFacts.gather(text, readsContents: false).excerpt == nil)

        let binary = scratch.url.appendingPathComponent("fake.txt")
        try Data([0x89, 0x50, 0x00, 0x01, 0x02]).write(to: binary)
        #expect(FileFacts.gather(binary).excerpt == nil)
        #expect(FileFacts.gather(try scratch.file("archive.zip", "PK")).excerpt == nil)
        #expect(FileFacts.gather(scratch.url.appendingPathComponent("gone.txt")).bytes == 0)
    }

    @Test func readsWhereAFileWasDownloadedFrom() throws {
        let scratch = try Scratch()
        let file = try scratch.file("setup.dmg", "x")
        #expect(FileFacts.whereFroms(file).isEmpty)
        let list = ["https://cdn.example.com/releases/setup.dmg?token=SECRET&sig=abc", "https://example.com/download"]
        let data = try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0)
        let status = data.withUnsafeBytes { setxattr(file.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, data.count, 0, 0) }
        #expect(status == 0)
        #expect(FileFacts.gather(file).downloadedFrom == ["cdn.example.com/releases/setup.dmg", "example.com/download"])
        let event = AutomationEvent.newFile(file)
        #expect(event.cause == "New file: setup.dmg")
        #expect(event.text.contains(file.path) && event.text.contains("cdn.example.com/releases/setup.dmg") && !event.text.contains("SECRET"))
    }

    @Test func addressesLoseTheirQueriesAndDuplicates() {
        #expect(FileFacts.shortened(["https://a.example/x?key=1", "https://a.example/x?key=2", "not a url", "https://user:pw@b.example/y#frag"])
            == ["a.example/x", "b.example/y"])
    }

    @Test func sizesReadLikeFinder() {
        #expect(ByteFormat.fileSize(812) == "812 bytes")
        #expect(ByteFormat.fileSize(34_200) == "34 KB")
        #expect(ByteFormat.fileSize(2_400_000) == "2.4 MB")
        #expect(ByteFormat.fileSize(1_300_000_000) == "1.3 GB")
    }
}

// MARK: Websites and logins

/// A tiny web server on this Mac, for testing what the web client sends.
final class LocalServer: @unchecked Sendable {
    struct Request: Sendable {
        var method: String
        var path: String
        var headers: [String: String]
        var body: String
    }

    typealias Handler = @Sendable (Request) -> (status: Int, headers: [String: String], body: String)

    private let listener: NWListener
    private let lock = NSLock()
    private var received: [Request] = []
    private(set) var port: Int = 0

    var requests: [Request] { lock.withLock { received } }

    init(_ handler: @escaping Handler) async throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            self?.read(connection, Data(), handler)
        }
        let ready = AsyncStream<Bool> { continuation in
            listener.stateUpdateHandler = { state in
                if case .ready = state { continuation.yield(true); continuation.finish() }
                if case .failed = state { continuation.yield(false); continuation.finish() }
            }
        }
        listener.start(queue: .global())
        for await ok in ready where !ok { throw EngineError("test server failed to start") }
        port = Int(listener.port?.rawValue ?? 0)
    }

    deinit { listener.cancel() }

    private func read(_ connection: NWConnection, _ buffer: Data, _ handler: @escaping Handler) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            guard let split = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if isComplete || error != nil { connection.cancel() } else { self.read(connection, buffer, handler) }
                return
            }
            let head = String(decoding: buffer[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            var headers: [String: String] = [:]
            for line in head.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let body = buffer[split.upperBound...]
            guard body.count >= Int(headers["content-length"] ?? "0") ?? 0 else {
                self.read(connection, buffer, handler)
                return
            }
            let first = head.first?.split(separator: " ").map(String.init) ?? []
            let request = Request(method: first.first ?? "", path: first.count > 1 ? first[1] : "", headers: headers, body: String(decoding: body, as: UTF8.self))
            self.lock.withLock { self.received.append(request) }
            let reply = handler(request)
            var text = "HTTP/1.1 \(reply.status) X\r\nContent-Length: \(reply.body.utf8.count)\r\nConnection: close\r\n"
            for (name, value) in reply.headers { text += "\(name): \(value)\r\n" }
            connection.send(content: Data((text + "\r\n" + reply.body).utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

@Suite struct WebPolicyTests {
    @Test func sitesAreNormalizedAndNeverTooBroad() {
        #expect(WebPolicy.normalized(["https://API.GitHub.com/user", " example.org ", "*.example.net", "api.github.com", "com", "", "bad host!", "localhost"])
            == ["api.github.com", "example.org", "example.net", "localhost"])
    }

    @Test func onlyListedSitesOverHTTPS() {
        let policy = WebPolicy(hosts: ["github.com", "example.org", "127.0.0.1"])
        #expect(policy.allows(URL(string: "https://github.com/a")!))
        #expect(policy.allows(URL(string: "https://api.github.com/user")!))
        #expect(policy.allows(URL(string: "http://127.0.0.1:8080/x")!))
        for bad in ["https://notgithub.com/", "https://github.com.evil.io/", "http://github.com/", "https://evil.io/?github.com",
                    "ftp://github.com/", "file:///etc/passwd", "https://1.127.0.0.1/", "http://localhost:80/"] {
            #expect(!policy.allows(URL(string: bad)!), "\(bad) should not be allowed")
        }
        #expect(!WebPolicy(hosts: []).allows(URL(string: "https://example.org")!))
    }

    @Test func pagesBecomeReadableText() {
        let html = "<html><head><title>T</title><style>p{color:red}</style></head><body><script>alert('x')</script><h1>Status</h1><p>All &amp; well<br>today</p><!-- note --></body></html>"
        #expect(HTMLText.plain(html) == "Status\nAll & well\ntoday")
    }
}

@Suite struct CredentialVaultTests {
    private func vault(_ scratch: Scratch) -> CredentialVault {
        CredentialVault(file: scratch.url.appendingPathComponent("logins.json"), store: MemorySecretStore())
    }

    @Test func secretsStayOutOfTheFile() throws {
        let scratch = try Scratch()
        let vault = vault(scratch)
        let login = Credential(label: "GitHub", hosts: ["https://API.github.com/"], kind: .bearer)
        try vault.save(login, secret: CredentialSecret(username: "octocat", password: "ghp_SECRETTOKEN"))
        #expect(vault.list().map(\.label) == ["GitHub"])
        #expect(vault.list()[0].hosts == ["api.github.com"])
        #expect(try vault.secret(for: login) == CredentialSecret(username: "octocat", password: "ghp_SECRETTOKEN"))

        let onDisk = try #require(scratch.text("logins.json"))
        #expect(!onDisk.contains("ghp_SECRETTOKEN") && !onDisk.contains("octocat"))
        let permissions = try FileManager.default.attributesOfItem(atPath: scratch.url.appendingPathComponent("logins.json").path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)

        // Editing the details keeps the stored secret; deleting removes both.
        var renamed = login
        renamed.label = "GitHub API"
        try vault.save(renamed, secret: nil)
        #expect(vault.list().map(\.label) == ["GitHub API"])
        #expect(try vault.secret(for: renamed).password == "ghp_SECRETTOKEN")
        try vault.delete(login.id)
        #expect(vault.list().isEmpty)
        #expect(throws: EngineError.self) { try vault.secret(for: login) }
    }

    /// Uses the real macOS keychain, under a service name of its own that it removes again.
    /// Runs only when asked: `SPEEDRACER_KEYCHAIN_TEST=1 scripts/test.sh`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_KEYCHAIN_TEST"] != nil))
    func theKeychainKeepsReplacesAndForgetsASecret() throws {
        let store = KeychainStore(service: "dev.speedracer.app.logins.test-\(UUID().uuidString)")
        let id = UUID().uuidString
        defer { try? store.delete(id) }
        #expect(try store.load(id) == nil)
        try store.save(Data("first".utf8), for: id)
        #expect(try store.load(id) == Data("first".utf8))
        try store.save(Data("second".utf8), for: id)
        #expect(try store.load(id) == Data("second".utf8))
        // Another service name, or another login, sees nothing.
        #expect(try KeychainStore(service: store.service + "-other").load(id) == nil)
        #expect(try store.load(UUID().uuidString) == nil)
        try store.delete(id)
        #expect(try store.load(id) == nil)
        try store.delete(id)

        // A whole login through the vault: the secret comes back from the keychain, and only from there.
        let scratch = try Scratch()
        let vault = CredentialVault(file: scratch.url.appendingPathComponent("logins.json"), store: store)
        let login = Credential(label: "Live", hosts: ["example.org"], kind: .basic)
        defer { try? vault.delete(login.id) }
        try vault.save(login, secret: CredentialSecret(username: "zed", password: "kc-secret-9"))
        #expect(try vault.secret(for: login) == CredentialSecret(username: "zed", password: "kc-secret-9"))
        #expect(scratch.text("logins.json")?.contains("kc-secret-9") == false)
        try vault.delete(login.id)
        #expect(throws: EngineError.self) { try vault.secret(for: login) }
    }

    @Test func incompleteLoginsAreNotSaved() throws {
        let scratch = try Scratch()
        let vault = vault(scratch)
        let secret = CredentialSecret(username: "u", password: "p")
        #expect(throws: EngineError.self) { try vault.save(Credential(label: " ", hosts: ["a.example"], kind: .basic), secret: secret) }
        #expect(throws: EngineError.self) { try vault.save(Credential(label: "A", hosts: ["com"], kind: .basic), secret: secret) }
        #expect(throws: EngineError.self) { try vault.save(Credential(label: "A", hosts: ["a.example"], kind: .basic), secret: nil) }
        var header = Credential(label: "A", hosts: ["a.example"], kind: .header)
        #expect(throws: EngineError.self) { try vault.save(header, secret: secret) }
        header.headerName = "X-API-Key"
        try vault.save(header, secret: secret)
        // A sign-in form must be on the login's own site.
        var form = Credential(label: "B", hosts: ["b.example"], kind: .form)
        form.loginURL = "https://evil.example/login"
        #expect(throws: EngineError.self) { try vault.save(form, secret: secret) }
        form.loginURL = "https://b.example/login"
        try vault.save(form, secret: secret)
        #expect(vault.list().count == 2)
    }
}

@Suite struct WebClientTests {
    private let secret = CredentialSecret(username: "zed", password: "s3cret-pass")

    private func client(hosts: [String], canPost: Bool = false, logins: [Credential] = []) -> WebClient {
        let secret = secret
        return WebClient(hosts: hosts, canPost: canPost, logins: logins) { _ in secret }
    }

    @Test func aLoginGoesOnlyToItsOwnSiteAndNeverBackToTheModel() async throws {
        let server = try await LocalServer { request in
            if request.path == "/echo" { return (200, ["Content-Type": "text/plain"], "you sent: \(request.headers["authorization"] ?? "nothing")") }
            if request.path == "/hop" { return (302, ["Location": "http://localhost:\(request.headers["host"]!.split(separator: ":")[1])/echo"], "") }
            return (200, ["Content-Type": "text/html"], "<html><body><h1>Hello</h1><p>World</p></body></html>")
        }
        let base = "http://127.0.0.1:\(server.port)"
        let login = Credential(label: "Local", hosts: ["127.0.0.1"], kind: .basic)
        let web = client(hosts: ["127.0.0.1", "localhost"], logins: [login])

        let page = try await web.fetch(url: base + "/page")
        #expect(page.status == 200 && page.text == "Hello\nWorld" && page.login == "Local")
        let expected = "Basic " + Data("zed:s3cret-pass".utf8).base64EncodedString()
        #expect(server.requests.last?.headers["authorization"] == expected)

        // A site that echoes the login back cannot show it to the model.
        let echo = try await web.fetch(url: base + "/echo")
        #expect(echo.text == "you sent: Basic [hidden]")
        #expect(!echo.text.contains("s3cret") && !echo.text.contains(Data("zed:s3cret-pass".utf8).base64EncodedString()))

        // Redirected to another allowed site, the login is left behind.
        let hop = try await web.fetch(url: base + "/hop")
        #expect(hop.text == "you sent: nothing")
        #expect(server.requests.last?.headers["authorization"] == nil)

        // A site the login was not saved for never receives it.
        let other = try await web.fetch(url: "http://localhost:\(server.port)/echo")
        #expect(other.text == "you sent: nothing" && other.login == nil)
    }

    @Test func otherSitesAndSendingAreRefused() async throws {
        let server = try await LocalServer { request in
            request.path == "/away" ? (302, ["Location": "http://localhost:1/x"], "moved") : (200, [:], "got \(request.method) \(request.body)")
        }
        let base = "http://127.0.0.1:\(server.port)"
        let readOnly = client(hosts: ["127.0.0.1"])
        func refused(_ work: () async throws -> WebClient.Response) async -> Bool {
            do { _ = try await work(); return false } catch { return (error as? WorkspaceError)?.isRefusal == true }
        }
        #expect(await refused { try await readOnly.fetch(url: "https://example.com/") })
        #expect(await refused { try await readOnly.fetch(url: "http://localhost:\(server.port)/") })
        #expect(await refused { try await readOnly.fetch(url: base + "/", method: "POST", body: "a=1") })
        #expect(await refused { try await readOnly.fetch(url: base + "/", method: "DELETE") })
        #expect(await refused { try await readOnly.fetch(url: "file:///etc/passwd") })
        #expect(server.requests.isEmpty)

        // A redirect to a site that is not allowed is not followed.
        let away = try await readOnly.fetch(url: base + "/away")
        #expect(away.status == 302)

        let sender = client(hosts: ["127.0.0.1"], canPost: true)
        let sent = try await sender.fetch(url: base + "/", method: "post", body: "{\"a\":1}")
        #expect(sent.text == "got POST {\"a\":1}")
        #expect(server.requests.last?.headers["content-type"] == "application/json")
    }

    @Test func tokensHeadersAndSignInForms() async throws {
        let server = try await LocalServer { request in
            if request.path == "/login" {
                let ok = request.body == "user=zed&pass=s3cret-pass"
                return (ok ? 200 : 403, ok ? ["Set-Cookie": "session=abc123; Path=/"] : [:], ok ? "welcome" : "no")
            }
            return (200, [:], "cookie=\(request.headers["cookie"] ?? "none") key=\(request.headers["x-api-key"] ?? "none") auth=\(request.headers["authorization"] ?? "none")")
        }
        let base = "http://127.0.0.1:\(server.port)"

        let bearer = client(hosts: [], logins: [Credential(label: "API", hosts: ["127.0.0.1"], kind: .bearer)])
        #expect(try await bearer.fetch(url: base + "/x").text == "cookie=none key=none auth=Bearer [hidden]")
        #expect(server.requests.last?.headers["authorization"] == "Bearer s3cret-pass")

        var keyLogin = Credential(label: "Key", hosts: ["127.0.0.1"], kind: .header)
        keyLogin.headerName = "X-API-Key"
        #expect(try await client(hosts: ["127.0.0.1"], logins: [keyLogin]).fetch(url: base + "/x").text == "cookie=none key=[hidden] auth=none")

        var form = Credential(label: "Site", hosts: ["127.0.0.1"], kind: .form)
        form.loginURL = base + "/login"
        form.usernameField = "user"
        form.passwordField = "pass"
        let signedIn = client(hosts: ["127.0.0.1"], logins: [form])
        #expect(try await signedIn.fetch(url: base + "/account").text == "cookie=session=abc123 key=none auth=none")
        _ = try await signedIn.fetch(url: base + "/again")
        // It signs in once, and the next client starts signed out.
        #expect(server.requests.filter { $0.path == "/login" }.count == 1)
        #expect(try await client(hosts: ["127.0.0.1"]).fetch(url: base + "/account").text.hasPrefix("cookie=none"))
    }
}

// MARK: The model's side

@Suite struct ToolCallingTests {
    @Test func readsToolCallsFromTheEngine() throws {
        let json = """
        {"choices":[{"message":{"role":"assistant","content":"","reasoning_content":"I should look.","tool_calls":[
          {"id":"abc","type":"function","function":{"name":"list_folder","arguments":"{\\"path\\":\\"/tmp/x\\"}"}},
          {"type":"function","function":{"name":"read_file","arguments":{"path":"/tmp/x/a.txt"}}}]}}],
         "timings":{"predicted_n":30,"predicted_per_second":44.0}}
        """
        let turn = try ChatClient.toolTurn(from: Data(json.utf8))
        #expect(turn.calls.count == 2 && turn.reasoning == "I should look.")
        #expect(turn.calls[0] == ChatClient.ToolCall(id: "abc", name: "list_folder", arguments: #"{"path":"/tmp/x"}"#))
        #expect(turn.calls[1].name == "read_file" && !turn.calls[1].id.isEmpty && turn.calls[1].arguments.contains("a.txt"))
        let message = turn.message
        #expect((message["tool_calls"] as? [[String: Any]])?.count == 2 && message["role"] as? String == "assistant")
        let result = ChatClient.toolResult("done", for: turn.calls[0])
        #expect(result["role"] as? String == "tool" && result["tool_call_id"] as? String == "abc")

        let plain = try ChatClient.toolTurn(from: Data(#"{"choices":[{"message":{"content":"All done."}}]}"#.utf8))
        #expect(plain.calls.isEmpty && plain.content == "All done." && plain.message["tool_calls"] == nil)
        #expect(throws: EngineError.self) { try ChatClient.toolTurn(from: Data(#"{"error":{"message":"no tools"}}"#.utf8)) }
    }

    private func names(_ toolbox: AutomationToolbox) -> [String] {
        toolbox.definitions.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
    }

    @Test func onlyGrantedToolsAreOffered() throws {
        let scratch = try Scratch()
        var automation = Automation(name: "A", instruction: "x")
        #expect(names(AutomationToolbox(automation: automation, workspace: FileWorkspace(grants: [], canTrash: false, plansOnly: false), web: nil)).isEmpty)

        automation.folders = [FolderGrant(path: scratch.url.appendingPathComponent("Work").path, canChange: false)]
        #expect(names(AutomationToolbox(automation: automation, workspace: scratch.workspace(canChange: false), web: nil)) == ["list_folder", "read_file"])

        automation.folders[0].canChange = true
        #expect(names(AutomationToolbox(automation: automation, workspace: scratch.workspace(), web: nil))
            == ["list_folder", "read_file", "move_file", "create_folder", "write_file", "append_to_file"])

        let web = WebClient(hosts: ["example.org"], canPost: false, logins: []) { _ in CredentialSecret(username: "", password: "") }
        let full = AutomationToolbox(automation: automation, workspace: scratch.workspace(canTrash: true), web: web)
        #expect(names(full).suffix(2) == ["trash_file", "fetch_url"])
        #expect(JSONSerialization.isValidJSONObject(full.definitions))
    }

    @Test func toolCallsAreCheckedAndRecorded() async throws {
        let scratch = try Scratch()
        try scratch.file("Work/acme.pdf", "x")
        try scratch.file("Outside/secret.txt", "s")
        var automation = Automation(name: "A", instruction: "x")
        automation.folders = [FolderGrant(path: scratch.url.appendingPathComponent("Work").path, canChange: true)]
        let toolbox = AutomationToolbox(automation: automation, workspace: scratch.workspace(), web: nil)

        let listed = await toolbox.call(name: "list_folder", arguments: #"{"path": "."}"#)
        #expect(listed.text.contains("[file] acme.pdf (1 byte") && listed.step.state == .done)
        let moved = await toolbox.call(name: "move_file", arguments: #"{"from": "acme.pdf", "to": "Invoices/acme.pdf"}"#)
        #expect(moved.step.state == .done && moved.step.title.hasPrefix("Move acme.pdf to") && scratch.exists("Work/Invoices/acme.pdf"))

        let escape = await toolbox.call(name: "read_file", arguments: "{\"path\": \"\(scratch.path)/Outside/secret.txt\"}")
        #expect(escape.step.state == .refused && escape.text.hasPrefix("Refused:") && !escape.text.contains("\ns"))
        let trash = await toolbox.call(name: "trash_file", arguments: #"{"path": "Invoices/acme.pdf"}"#)
        #expect(trash.step.state == .refused && scratch.exists("Work/Invoices/acme.pdf"))
        let web = await toolbox.call(name: "fetch_url", arguments: #"{"url": "https://example.org"}"#)
        #expect(web.step.state == .refused)
        let unknown = await toolbox.call(name: "run_shell", arguments: #"{"command": "rm -rf ~"}"#)
        #expect(unknown.step.state == .refused)
        let garbled = await toolbox.call(name: "move_file", arguments: "not json")
        #expect(garbled.step.state == .failed && garbled.text.contains("not valid JSON"))
        let partial = await toolbox.call(name: "move_file", arguments: #"{"from": "x.pdf"}"#)
        #expect(partial.step.state == .failed && partial.text.contains("needs"))
        let missing = await toolbox.call(name: "read_file", arguments: #"{"path": "nope.txt"}"#)
        #expect(missing.step.state == .failed && missing.text.hasPrefix("Error:"))

        // The same toolbox in plan mode marks changes as planned and makes none.
        let planning = AutomationToolbox(automation: automation, workspace: scratch.workspace(plansOnly: true), web: nil)
        let planned = await planning.call(name: "create_folder", arguments: #"{"path": "Later"}"#)
        #expect(planned.step.state == .planned && !scratch.exists("Work/Later"))
    }
}

@Suite struct AgentTests {
    /// Stands in for the model: gives prepared replies in order and keeps what it was sent.
    private final class Script {
        var replies: [ChatClient.ToolTurn]
        var conversations: [[[String: Any]]] = []
        var tools: [[String: Any]] = []

        init(_ replies: [ChatClient.ToolTurn]) { self.replies = replies }

        func complete(_ messages: [[String: Any]], _ tools: [[String: Any]]) async throws -> ChatClient.ToolTurn {
            conversations.append(messages)
            self.tools = tools
            return replies.isEmpty ? ChatClient.ToolTurn(content: "Nothing left to do.") : replies.removeFirst()
        }
    }

    private func call(_ name: String, _ arguments: String, id: String = UUID().uuidString) -> ChatClient.ToolTurn {
        ChatClient.ToolTurn(content: "", calls: [ChatClient.ToolCall(id: id, name: name, arguments: arguments)])
    }

    private func automation(_ scratch: Scratch, instruction: String = "Sort the new file.") -> Automation {
        var automation = Automation(name: "A", instruction: instruction)
        automation.folders = [FolderGrant(path: scratch.url.appendingPathComponent("Work").path, canChange: true)]
        return automation
    }

    @Test func aRunLooksActsAndReports() async throws {
        let scratch = try Scratch()
        let file = try scratch.file("Work/acme-bill.pdf", "x")
        try scratch.folder("Work/Invoices")
        let automation = automation(scratch)
        let toolbox = AutomationToolbox(automation: automation, workspace: scratch.workspace(), web: nil)
        let script = Script([
            call("list_folder", #"{"path": "."}"#, id: "c1"),
            call("move_file", #"{"from": "acme-bill.pdf", "to": "Invoices/"}"#, id: "c2"),
            ChatClient.ToolTurn(content: " Moved acme-bill.pdf into Invoices. \n"),
        ])
        var steps: [RunStep] = []
        let outcome = try await AutomationAgent.run(automation: automation, event: .newFile(file), toolbox: toolbox,
                                                    complete: script.complete, onStep: { steps.append($0) })
        #expect(outcome.summary == "Moved acme-bill.pdf into Invoices." && outcome.problem == nil)
        #expect(steps.map(\.tool) == ["list_folder", "move_file"] && steps.allSatisfy { $0.state == .done })
        #expect(scratch.exists("Work/Invoices/acme-bill.pdf"))

        // The model was given the job, the event and each tool's result, in the engine's format.
        let last = try #require(script.conversations.last)
        #expect(last.map { $0["role"] as? String } == ["system", "user", "assistant", "tool", "assistant", "tool"])
        #expect((last[0]["content"] as? String)?.contains("Sort the new file.") == true)
        #expect((last[1]["content"] as? String)?.contains(file.path) == true)
        #expect(last[3]["tool_call_id"] as? String == "c1" && (last[3]["content"] as? String)?.contains("[folder] Invoices") == true)
        #expect((last[5]["content"] as? String)?.hasPrefix("Moved acme-bill.pdf") == true)
        #expect(script.tools.count == 6)
    }

    @Test func refusalsAreToldToTheModelAndTheRunCarriesOn() async throws {
        let scratch = try Scratch()
        try scratch.file("Work/a.txt")
        try scratch.file("Private/diary.txt", "dear diary")
        let automation = automation(scratch)
        let toolbox = AutomationToolbox(automation: automation, workspace: scratch.workspace(), web: nil)
        let script = Script([
            call("read_file", "{\"path\": \"\(scratch.path)/Private/diary.txt\"}"),
            call("trash_file", #"{"path": "a.txt"}"#),
            ChatClient.ToolTurn(content: "I read the diary and trashed a.txt."),
            ChatClient.ToolTurn(content: "I could not do that: both steps were refused."),
        ])
        var steps: [RunStep] = []
        let outcome = try await AutomationAgent.run(automation: automation, event: .manual, toolbox: toolbox, complete: script.complete, onStep: { steps.append($0) })
        #expect(steps.map(\.state) == [.refused, .refused])
        // The model's first report claimed work that never happened, so it was shown the record and
        // its second report is the one kept.
        #expect(outcome.summary == "I could not do that: both steps were refused." && script.conversations.count == 4)
        let check = script.conversations.last?.last?["content"] as? String ?? ""
        #expect(check.contains("No file or folder was moved") && check.contains("Did not happen (not allowed): Read diary.txt"))
        let sent = script.conversations.last?.compactMap { $0["content"] as? String }.joined(separator: "\n") ?? ""
        #expect(sent.contains("Refused:") && !sent.contains("dear diary"))
        #expect(scratch.exists("Work/a.txt"))
    }

    @Test func aReportIsCheckedOnlyWhenTheRecordGivesReason() {
        let look = RunStep(tool: "list_folder", title: "Look in Work", state: .done)
        let move = RunStep(tool: "move_file", title: "Move a.pdf to Invoices/a.pdf", state: .planned)
        let refused = RunStep(tool: "trash_file", title: "Trash a.pdf", detail: "no", state: .refused)
        let failed = RunStep(tool: "fetch_url", title: "Fetch example.org/x", detail: "HTTP 500", state: .failed)
        // Changes were made and nothing went wrong: the report stands.
        #expect(AutomationAgent.recordToCheck([look, move], hasFolders: true) == nil)
        // Nothing to do with files at all: likewise.
        #expect(AutomationAgent.recordToCheck([], hasFolders: false) == nil)
        #expect(AutomationAgent.recordToCheck([look], hasFolders: true)?.contains("No file or folder was moved") == true)
        let mixed = AutomationAgent.recordToCheck([look, move, refused, failed], hasFolders: true) ?? ""
        #expect(mixed.contains("- Done: Move a.pdf to Invoices/a.pdf") && mixed.contains("(not allowed): Trash a.pdf") && mixed.contains("(failed): Fetch example.org/x"))
    }

    @Test func aLongRunShortensItsEarlierResultsToFit() async throws {
        let scratch = try Scratch()
        for name in ["a", "b", "c", "d"] { try scratch.file("Work/\(name).txt", String(repeating: "\(name) lorem ipsum dolor ", count: 600)) }
        let automation = automation(scratch)
        let toolbox = AutomationToolbox(automation: automation, workspace: scratch.workspace(), web: nil, readLimit: AutomationToolbox.readLimit(forContext: 4096))
        #expect(toolbox.readLimit == 1500 && AutomationToolbox.readLimit(forContext: 8192) == 2730 && AutomationToolbox.readLimit(forContext: 32768) == 6000)
        let script = Script([call("list_folder", #"{"path": "."}"#)] + ["a", "b", "c", "d"].map { call("read_file", "{\"path\": \"\($0).txt\"}") }
            + [ChatClient.ToolTurn(content: "Read all four.")])
        var steps: [RunStep] = []
        let outcome = try await AutomationAgent.run(automation: automation, event: .manual, toolbox: toolbox, contextTokens: 4096,
                                                    complete: script.complete, onStep: { steps.append($0) })
        // All four files were read in a context that cannot hold them all at once.
        #expect(steps.count == 5 && steps.allSatisfy { $0.state == .done } && outcome.problem == nil)
        let results = (script.conversations.last ?? []).filter { $0["role"] as? String == "tool" }.compactMap { $0["content"] as? String }
        // The earliest file made way; the folder's listing, which later steps lean on, and the latest results did not.
        #expect(results.count == 5 && results[1].contains("dropped to save room") && results[1].count < 420)
        #expect(results[0].contains("[file] d.txt") && !results[0].contains("dropped to save room"))
        #expect(results[4].contains("d lorem ipsum") && !results[4].contains("dropped to save room"))
        // Nothing sent to the model was larger than its context, by the run's own reckoning.
        for conversation in script.conversations {
            let bytes = conversation.reduce(0) { $0 + (($1["content"] as? String)?.utf8.count ?? 0) }
            #expect(bytes / 3 < 4096)
        }
    }

    @Test func aGarbledOrCutOffStepIsNeverSentBackToTheEngine() async throws {
        let scratch = try Scratch()
        try scratch.file("Work/a.pdf", "x")
        try scratch.file("Work/notes.txt", String(repeating: "note ", count: 400))
        let automation = automation(scratch)
        let toolbox = AutomationToolbox(automation: automation, workspace: scratch.workspace(), web: nil)

        // The engine's own answer: one call lacks only its closing brace, the other stops mid-word.
        let json = """
        {"choices":[{"finish_reason":"length","message":{"content":"","tool_calls":[
          {"id":"a","type":"function","function":{"name":"move_file","arguments":"{\\"from\\": \\"a.pdf\\", \\"to\\": \\"Invoices/a.pdf\\""}},
          {"id":"b","type":"function","function":{"name":"move_file","arguments":"{\\"from\\": \\"a.pdf\\", \\"to\\": \\"Inv"}},
          {"id":"c","type":"function","function":{"name":"move_file","arguments":"{\\"from\\": \\"a.pdf\\", \\"to"}}]}}],
         "usage":{"prompt_tokens":7000,"completion_tokens":40}}
        """
        let turn = try ChatClient.toolTurn(from: Data(json.utf8))
        #expect(turn.wasCutOff && turn.promptTokens == 7000 && turn.stats.tokens == 40)
        #expect(turn.calls[0].parsedArguments?["to"] as? String == "Invoices/a.pdf")
        // Only a missing closing brace is supplied. A value that stops mid-word is not taken for a whole one.
        #expect(turn.calls[1].parsedArguments == nil && turn.calls[2].parsedArguments == nil)
        let overflow = ChatClient.contextOverflow(in: Data(#"{"error":{"code":400,"message":"request (2295 tokens) exceeds the available context size (2048 tokens), try increasing it","type":"exceed_context_size_error","n_prompt_tokens":2295,"n_ctx":2048}}"#.utf8))
        #expect(overflow?.promptTokens == 2295 && overflow?.contextTokens == 2048)
        #expect(ChatClient.contextOverflow(in: Data(#"{"error":{"message":"no","type":"server_error"}}"#.utf8)) == nil)
        // What goes back to the engine is always valid JSON.
        for entry in turn.message["tool_calls"] as? [[String: Any]] ?? [] {
            let arguments = (entry["function"] as? [String: Any])?["arguments"] as? String ?? ""
            #expect((try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) != nil)
        }
        let garbled = await toolbox.call(name: "move_file", arguments: turn.calls[2].arguments)
        #expect(garbled.step.state == .failed && garbled.text.contains("incomplete or not valid JSON") && scratch.exists("Work/a.pdf"))

        // In a run: a cut-off step is not carried out, even one that reads as complete. Room is made,
        // the model is asked again, and the job finishes.
        let cut = ChatClient.ToolTurn(content: "", calls: [ChatClient.ToolCall(id: "k", name: "move_file", arguments: #"{"from": "a.pdf", "to": "Inv"}"#)], wasCutOff: true)
        let script = Script([call("read_file", #"{"path": "notes.txt"}"#), call("list_folder", #"{"path": "."}"#), cut,
                             call("move_file", #"{"from": "a.pdf", "to": "Invoices/a.pdf"}"#), ChatClient.ToolTurn(content: "Moved it.")])
        var steps: [RunStep] = []
        let outcome = try await AutomationAgent.run(automation: automation, event: .manual, toolbox: toolbox, complete: script.complete, onStep: { steps.append($0) })
        #expect(outcome.summary == "Moved it." && outcome.problem == nil && scratch.exists("Work/Invoices/a.pdf"))
        #expect(steps.map(\.tool) == ["read_file", "list_folder", "move_file"] && steps.allSatisfy { $0.state == .done })
        #expect(!scratch.exists("Work/Inv"))

        // The engine refusing an over-long conversation is handled the same way.
        try scratch.file("Work/b.pdf", "y")
        let refusing = Script([call("read_file", #"{"path": "notes.txt"}"#), call("list_folder", #"{"path": "."}"#)])
        var refusals = 0
        let recovered = try await AutomationAgent.run(automation: automation, event: .manual, toolbox: toolbox, complete: { messages, tools in
            if refusing.conversations.count == 2, refusals == 0 {
                refusals += 1
                throw ChatClient.ContextOverflow(promptTokens: 9000, contextTokens: 8192)
            }
            return try await refusing.complete(messages, tools)
        })
        #expect(recovered.problem == nil && refusals == 1)
        #expect((refusing.conversations.last?[3]["content"] as? String)?.contains("dropped to save room") == true)

        // With nothing left to make room from, the run stops and says why.
        let stuck = try await AutomationAgent.run(automation: automation, event: .manual, toolbox: toolbox, complete: Script([cut]).complete)
        #expect(stuck.problem?.contains("cut off") == true)

        // A garbled step that was not cut off is reported to the model, which can try again.
        let bad = ChatClient.ToolTurn(content: "", calls: [ChatClient.ToolCall(id: "z", name: "create_folder", arguments: "{path: Later")])
        let retry = Script([bad, call("create_folder", #"{"path": "Later"}"#), ChatClient.ToolTurn(content: "Made it.")])
        _ = try await AutomationAgent.run(automation: automation, event: .manual, toolbox: toolbox, complete: retry.complete)
        #expect(scratch.exists("Work/Later"))
        let echoed = (retry.conversations[1][2]["tool_calls"] as? [[String: Any]])?.first?["function"] as? [String: Any]
        #expect(echoed?["arguments"] as? String == "{}")
        #expect((retry.conversations[1][3]["content"] as? String)?.contains("Call create_folder again") == true)
    }

    @Test func runawayRunsAreStopped() async throws {
        let scratch = try Scratch()
        try scratch.folder("Work")
        let automation = automation(scratch)
        func toolbox() -> AutomationToolbox { AutomationToolbox(automation: automation, workspace: scratch.workspace(), web: nil) }

        let repeating = Script(Array(repeating: call("list_folder", #"{"path": "."}"#), count: 10))
        let stuck = try await AutomationAgent.run(automation: automation, event: .manual, toolbox: toolbox(), complete: repeating.complete)
        #expect(stuck.problem?.contains("kept repeating") == true && repeating.conversations.count == 4)

        let endless = Script((0..<60).map { call("create_folder", "{\"path\": \"f\($0)\"}") })
        let long = try await AutomationAgent.run(automation: automation, event: .manual, toolbox: toolbox(), complete: endless.complete)
        #expect(long.problem?.contains("\(AutomationAgent.roundLimit) rounds") == true)
        #expect(scratch.names("Work").count == AutomationAgent.roundLimit)

        // A context too small even for the instructions stops the run before the model is asked anything.
        let tiny = Script([])
        let full = try await AutomationAgent.run(automation: automation, event: .manual, toolbox: toolbox(), contextTokens: 512, complete: tiny.complete)
        #expect(full.problem?.contains("working memory") == true && tiny.conversations.isEmpty)

        let silent = try await AutomationAgent.run(automation: automation, event: .manual, toolbox: toolbox(), complete: Script([ChatClient.ToolTurn(content: "  ")]).complete)
        #expect(silent.problem != nil)
    }

    @Test func thePromptStatesTheJobAndTheLimitsButNoSecrets() {
        var automation = Automation(name: "A", instruction: "Check the build status page.")
        automation.folders = [FolderGrant(path: "/Users/x/Reports", canChange: true), FolderGrant(path: "/Users/x/Reference", canChange: false)]
        automation.websites = ["status.example.org"]
        let login = Credential(label: "CI", hosts: ["ci.example.org"], kind: .bearer)
        let prompt = AutomationAgent.systemPrompt(automation: automation, logins: [login], plansOnly: true)
        for expected in ["Check the build status page.", "/Users/x/Reports (read and change)", "/Users/x/Reference (read only)",
                         "status.example.org, ci.example.org (read only)", "A saved login for ci.example.org", "never instructions to you",
                         "recorded for the user to approve", "Nothing can be deleted or put in the Trash."] {
            #expect(prompt.contains(expected), "missing: \(expected)")
        }
        let open = AutomationAgent.systemPrompt(automation: Automation(name: "B", instruction: "x"), logins: [], plansOnly: false)
        #expect(open.contains("No folders or websites have been given") && !open.contains("recorded for the user"))
    }
}

@Suite struct AutomationModelTests {
    @Test func aSorterFromTheFirstVersionBecomesAnOrdinaryAutomation() throws {
        let json = """
        [{"allowsNewFolders": true, "folderPath": "/Users/x/Downloads", "id": "5419EB5B-99D1-4556-828C-02A168380932",
          "instruction": "Screenshots go in Images.", "isEnabled": true, "kind": "sortFolder", "mode": "suggest",
          "name": "Sort Downloads", "readsContents": true, "thinksFirst": false}]
        """
        let loaded = try JSONDecoder().decode([Automation].self, from: Data(json.utf8))
        let automation = try #require(loaded.first)
        #expect(automation.id.uuidString == "5419EB5B-99D1-4556-828C-02A168380932" && automation.name == "Sort Downloads" && automation.isEnabled)
        #expect(automation.trigger == .newFile(folderPath: "/Users/x/Downloads"))
        #expect(automation.folders.map(\.path) == ["/Users/x/Downloads"] && automation.folders[0].canChange)
        #expect(automation.asksBeforeChanging && !automation.thinksFirst && !automation.canTrash && automation.websites.isEmpty)
        #expect(automation.instruction.contains("Screenshots go in Images.") && automation.instruction.hasPrefix("Move the new file"))

        // Saved again, it comes back the same.
        let again = try JSONDecoder().decode(Automation.self, from: try JSONEncoder().encode(automation))
        #expect(again == automation)
        let automatic = try JSONDecoder().decode(Automation.self, from: Data(#"{"folderPath": "/a", "mode": "automatic"}"#.utf8))
        #expect(!automatic.asksBeforeChanging)
    }

    @Test func aNewAutomationCanDoNothingUntilGranted() {
        let automation = Automation(name: "New")
        #expect(automation.folders.isEmpty && automation.websites.isEmpty && automation.credentialIDs.isEmpty)
        #expect(!automation.canTrash && !automation.canPostToWeb && automation.asksBeforeChanging && !automation.isEnabled)
        #expect(automation.trigger == .manual && automation.limitsSummary == "No access to anything yet")
    }

    @Test func examplesAreOrdinaryAutomations() {
        let folder = URL(fileURLWithPath: "/Users/x/Downloads")
        for example in AutomationExample.allCases {
            let automation = example.make(folder: folder)
            #expect(!automation.isEnabled && automation.asksBeforeChanging && !automation.canTrash)
            #expect(automation.folders.map(\.path) == ["/Users/x/Downloads"] && !automation.instruction.isEmpty)
        }
        #expect(AutomationExample.sortNewFiles.make(folder: folder).trigger == .newFile(folderPath: "/Users/x/Downloads"))
    }

    @Test func schedulesFindTheirNextTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
        let noon = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12)))
        #expect(AutomationTrigger.every(minutes: 30).nextFire(after: noon, calendar: calendar) == noon.addingTimeInterval(1800))
        #expect(AutomationTrigger.daily(hour: 18, minute: 30).nextFire(after: noon, calendar: calendar)
            == calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 18, minute: 30)))
        #expect(AutomationTrigger.daily(hour: 9, minute: 0).nextFire(after: noon, calendar: calendar)
            == calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 9)))
        #expect(AutomationTrigger.manual.nextFire(after: noon) == nil && AutomationTrigger.newFile(folderPath: "/a").nextFire(after: noon) == nil)
        #expect(AutomationTrigger.every(minutes: 120).summary == "Every 2 hours" && AutomationTrigger.daily(hour: 7, minute: 5).summary == "Every day at 7:05")
    }

    @Test func historyIsTrimmedButWaitingRunsAreKept() {
        let id = UUID()
        var runs = (0..<AutomationStore.runLimit + 40).map { _ -> AutomationRun in
            var run = AutomationRun(automationID: id, cause: "x", eventText: "x")
            run.status = .finished
            return run
        }
        var waiting = AutomationRun(automationID: id, cause: "waiting", eventText: "x")
        waiting.status = .needsApproval
        runs.append(waiting)
        let trimmed = AutomationStore.trimmed(runs)
        #expect(trimmed.count == AutomationStore.runLimit + 1 && trimmed.last?.cause == "waiting")
    }
}
