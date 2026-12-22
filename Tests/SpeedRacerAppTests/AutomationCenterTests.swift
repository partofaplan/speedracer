import Foundation
import Testing
@testable import SpeedRacer
import SpeedRacerCore

/// The automation runner from the outside: runs are queued, recorded, approved, dismissed and undone.
///
/// A scripted stand-in answers in place of a model, so no engine is needed. These tests write
/// automations and run history to the app's data folder, so they run only when `SPEEDRACER_HOME`
/// points at a scratch folder: `SPEEDRACER_HOME=/some/empty/folder scripts/test.sh`. What a run
/// moves to the Trash goes to a folder of the test's own instead, removed with its other files
/// when the test ends.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil), .serialized)
struct AutomationCenterTests {
    private let scratch: TemporaryFolder
    private let center: AutomationCenter

    init() throws {
        let scratch = try TemporaryFolder()
        self.scratch = scratch
        // Logins go to memory, never to the real keychain, and trashed files to the test's own folder.
        center = AutomationCenter(vault: CredentialVault(file: scratch.url.appendingPathComponent("logins.json"), store: MemorySecretStore()),
                                  trasher: Self.trasher(into: scratch.url.appendingPathComponent("Trash")))
    }

    /// Moves a file into `trash` in place of the real Trash, as the core tests do.
    private nonisolated static func trasher(into trash: URL) -> (URL) throws -> URL {
        { item in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let destination = trash.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(item.lastPathComponent)")
            try FileManager.default.moveItem(at: item, to: destination)
            return destination
        }
    }

    private var folder: URL { scratch.url }
    private var work: URL { folder.appendingPathComponent("Work") }

    /// The names of the files in the stand-in Trash, without the prefix that keeps them apart.
    private var trashed: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Trash").path)) ?? [])
            .map { String($0.dropFirst(7)) }.sorted()
    }

    private func write(_ name: String, _ text: String) throws {
        try Data(text.utf8).write(to: work.appendingPathComponent(name))
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: work.appendingPathComponent(path).path)
    }

    private func text(_ path: String) -> String? {
        try? String(contentsOf: work.appendingPathComponent(path), encoding: .utf8)
    }

    private func automation(asks: Bool, canChange: Bool = true) -> Automation {
        var automation = Automation(name: "Test \(UUID().uuidString.prefix(6))", instruction: "File the invoice.")
        automation.folders = [FolderGrant(path: work.path, canChange: canChange)]
        automation.asksBeforeChanging = asks
        center.save(automation)
        return automation
    }

    /// Plays a fixed list of tool calls, one per round, then says it is done.
    private func script(_ calls: [(name: String, arguments: String)], summary: String = "Filed it.") {
        var remaining = calls
        center.scriptedModel = { _, _ in
            guard !remaining.isEmpty else { return ChatClient.ToolTurn(content: summary) }
            let next = remaining.removeFirst()
            return ChatClient.ToolTurn(content: "", calls: [ChatClient.ToolCall(id: UUID().uuidString, name: next.name, arguments: next.arguments)])
        }
    }

    private func finish(_ id: UUID) async throws -> AutomationRun {
        for _ in 0..<400 where center.isBusy(id) { try await Task.sleep(for: .milliseconds(10)) }
        return try #require(center.runs(for: id).first)
    }

    @Test func plannedChangesWaitForApprovalAndCanBeUndone() async throws {
        try write("acme.pdf", "INV")
        try write("Log.txt", "first")
        let automation = automation(asks: true)
        script([
            ("list_folder", #"{"path": "."}"#),
            ("move_file", #"{"from": "acme.pdf", "to": "Invoices/acme.pdf"}"#),
            ("append_to_file", #"{"path": "Log.txt", "text": "filed acme.pdf"}"#),
        ])
        center.runNow(automation.id)
        let run = try await finish(automation.id)

        // Nothing has happened yet; the plan is waiting.
        #expect(run.status == .needsApproval && run.planned.count == 2 && run.changes.isEmpty)
        #expect(run.steps.map(\.state) == [.done, .planned, .planned] && run.summary == "Filed it." && run.cause == "Run by hand")
        #expect(exists("acme.pdf") && !exists("Invoices") && text("Log.txt") == "first")
        #expect(center.waitingCount == 1 && center.waitingCount(for: automation.id) == 1)

        center.approve(run.id)
        let approved = try #require(center.runs(for: automation.id).first)
        // Three changes: the folder the move needed, the move, and the added line.
        #expect(approved.status == .finished && approved.planned.isEmpty && approved.changes.count == 3 && approved.canUndo)
        #expect(approved.steps.map(\.state) == [.done, .done, .done])
        #expect(!exists("acme.pdf") && text("Invoices/acme.pdf") == "INV" && text("Log.txt") == "first\nfiled acme.pdf")
        #expect(center.waitingCount == 0)

        center.undo(run.id)
        let undone = try #require(center.runs(for: automation.id).first)
        #expect(undone.isUndone && !undone.canUndo && undone.detail == nil)
        #expect(text("acme.pdf") == "INV" && text("Log.txt") == "first" && !exists("Invoices"))
        // The rewritten log went to the Trash, here the test's own.
        #expect(trashed == ["Log.txt"])

        // What was recorded survives a restart.
        let saved = AutomationStore.loadRuns().first { $0.id == run.id }
        #expect(saved?.isUndone == true && saved?.status == .finished)
        center.delete(automation.id)
        #expect(center.runs(for: automation.id).isEmpty && !AutomationStore.loadAutomations().contains { $0.id == automation.id })
    }

    /// There is a moment between the queue and a run's first step, in which it is busy and can be stopped like at any other.
    @Test func aRunIsBusyFromWhenItIsAskedForUntilItIsDone() async throws {
        let automation = automation(asks: false)
        script([])
        center.runNow(automation.id)
        while center.isBusy(automation.id) { await Task.yield() }
        #expect(center.runs(for: automation.id).map(\.status) == [.finished])

        script([])
        center.runNow(automation.id)
        await Task.yield()
        center.stop(automation.id)
        while center.isBusy(automation.id) { await Task.yield() }
        #expect(center.runs(for: automation.id).map(\.status) == [.stopped, .finished])
        center.delete(automation.id)
    }

    @Test func dismissedPlansChangeNothing() async throws {
        try write("b.pdf", "B")
        let automation = automation(asks: true)
        script([("trash_file", #"{"path": "b.pdf"}"#), ("move_file", #"{"from": "b.pdf", "to": "Old/b.pdf"}"#)])
        center.runNow(automation.id)
        let run = try await finish(automation.id)
        // Trash was not granted, so that step was refused; the move is waiting.
        #expect(run.steps.map(\.state) == [.refused, .planned] && run.status == .needsApproval)
        center.dismiss(run.id)
        let dismissed = try #require(center.runs(for: automation.id).first)
        #expect(dismissed.status == .dismissed && dismissed.planned.isEmpty && exists("b.pdf") && !exists("Old"))
        center.approve(run.id)
        #expect(exists("b.pdf"))
        center.delete(automation.id)
    }

    @Test func withoutAskingChangesHappenStraightAwayAndCanStillBeUndone() async throws {
        try write("c.txt", "old")
        let automation = automation(asks: false)
        script([("write_file", #"{"path": "c.txt", "content": "new"}"#), ("create_folder", #"{"path": "Made"}"#)], summary: "Rewrote it.")
        center.runNow(automation.id)
        let run = try await finish(automation.id)
        #expect(run.status == .finished && run.changes.count == 2 && run.planned.isEmpty && run.steps.map(\.state) == [.done, .done])
        #expect(text("c.txt") == "new" && exists("Made"))
        center.undo(run.id)
        #expect(text("c.txt") == "old" && !exists("Made") && trashed == ["c.txt"])
        center.delete(automation.id)
    }

    @Test func limitsAreCheckedAgainWhenAPlanIsApproved() async throws {
        try write("d.pdf", "D")
        var automation = automation(asks: true)
        script([("move_file", #"{"from": "d.pdf", "to": "Moved/d.pdf"}"#)])
        center.runNow(automation.id)
        let run = try await finish(automation.id)
        #expect(run.status == .needsApproval)

        // The folder is made read-only before the user approves.
        automation.folders[0].canChange = false
        center.save(automation)
        center.approve(run.id)
        let after = try #require(center.runs(for: automation.id).first)
        #expect(after.status == .finished && after.changes.isEmpty && after.steps.first?.state == .failed)
        #expect(after.detail?.contains("could not be made") == true && exists("d.pdf") && !exists("Moved"))
        center.delete(automation.id)
    }

    @Test func aReadOnlyAutomationCannotChangeAnythingWhateverTheModelAsks() async throws {
        try write("e.txt", "E")
        let automation = automation(asks: false, canChange: false)
        script([
            ("write_file", #"{"path": "e.txt", "content": "hacked"}"#),
            ("read_file", "{\"path\": \"\(NSHomeDirectory())/.ssh/id_rsa\"}"),
            ("read_file", #"{"path": "e.txt"}"#),
        ], summary: "Looked only.")
        center.runNow(automation.id)
        let run = try await finish(automation.id)
        #expect(run.status == .finished && run.steps.map(\.state) == [.refused, .refused, .done] && run.changes.isEmpty)
        #expect(text("e.txt") == "E")
        center.delete(automation.id)
    }

    @Test func failuresAreRecordedAndCanBeRetried() async throws {
        var automation = automation(asks: true)
        automation.instruction = "  "
        center.save(automation)
        center.runNow(automation.id)
        let failed = try await finish(automation.id)
        #expect(failed.status == .failed && failed.detail?.contains("no instruction") == true)
        #expect(center.setupProblems(automation).contains("Write what it should do."))

        automation.instruction = "Say hello."
        center.save(automation)
        center.scriptedModel = { _, _ in throw EngineError("The engine went away.") }
        center.retry(failed.id)
        let again = try await finish(automation.id)
        #expect(again.id != failed.id && again.status == .failed && again.detail == "The engine went away." && again.cause == failed.cause)
        #expect(center.runs(for: automation.id).count == 2)

        center.clearHistory(automation.id)
        #expect(center.runs(for: automation.id).isEmpty)
        center.delete(automation.id)
    }

    @Test func loginsAreKeptApartFromTheirSecretsAndRemovedEverywhere() async throws {
        let login = Credential(label: "Example API", hosts: ["https://API.Example.org/v1"], kind: .bearer)
        #expect(throws: (any Error).self) { try center.saveLogin(login, secret: nil) }
        try center.saveLogin(login, secret: CredentialSecret(username: "", password: "tok-12345-secret"))
        #expect(center.logins.map(\.hosts) == [["api.example.org"]])
        let file = try String(contentsOf: folder.appendingPathComponent("logins.json"), encoding: .utf8)
        #expect(file.contains("Example API") && !file.contains("tok-12345-secret"))
        #expect(try center.vault.secret(for: center.logins[0]).password == "tok-12345-secret")

        // Editing the details keeps the stored secret.
        var renamed = center.logins[0]
        renamed.label = "Example"
        try center.saveLogin(renamed, secret: nil)
        #expect(center.logins.count == 1 && center.logins[0].label == "Example")
        #expect(try center.vault.secret(for: center.logins[0]).password == "tok-12345-secret")

        var automation = automation(asks: true)
        automation.credentialIDs = [login.id]
        center.save(automation)
        #expect(center.automations(using: login.id).map(\.id) == [automation.id])
        // The model is told a login exists, and nothing more.
        let prompt = AutomationAgent.systemPrompt(automation: automation, logins: center.logins, plansOnly: true)
        #expect(prompt.contains("api.example.org") && !prompt.contains("tok-12345"))

        try center.deleteLogin(login.id)
        #expect(center.logins.isEmpty && center.automation(automation.id)?.credentialIDs.isEmpty == true)
        #expect(throws: (any Error).self) { try center.vault.secret(for: renamed) }
        center.delete(automation.id)
    }
}

/// A test's own folder in the temporary folder, removed when the test ends.
final class TemporaryFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("sr-center-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Work"), withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}
