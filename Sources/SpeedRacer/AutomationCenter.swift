import AppKit
import Foundation
import Observation
import SpeedRacerCore

/// Runs the user's automations: watches for what sets each one off, has a model carry out the
/// job with the tools the automation was granted, and keeps a record of every run.
///
/// Runs happen one at a time. Nothing is watched or scheduled until `activate()` is called, which
/// the app does at launch; tests and previews never call it.
@MainActor
@Observable
final class AutomationCenter {
    enum TriggerState: Equatable {
        case off
        case active
        case problem(String)
    }

    /// The run in progress.
    struct Working: Equatable {
        var automationID: UUID
        var runID: UUID
        var stage: String
    }

    private struct Job {
        var automationID: UUID
        var event: AutomationEvent
    }

    /// Gathers a run's steps, which are reported from outside the main actor.
    private final class StepLog: @unchecked Sendable {
        private let lock = NSLock()
        private var steps: [RunStep] = []
        func add(_ step: RunStep) { lock.withLock { steps.append(step) } }
        var all: [RunStep] { lock.withLock { steps } }
    }

    private(set) var automations: [Automation]
    /// Newest first.
    private(set) var runs: [AutomationRun]
    private(set) var logins: [Credential]
    private(set) var triggerStates: [UUID: TriggerState] = [:]
    private(set) var nextFires: [UUID: Date] = [:]
    private(set) var working: Working?
    private(set) var queuedCount = 0

    /// A second engine for automations whose model is not the one loaded for chat.
    let engine = EngineServer(name: AutomationCenter.engineName)
    static let engineName = "automation-engine"
    /// Context for the automation engine: room for a job's instructions and a run of tool results.
    static let contextSize = 8192

    let vault: CredentialVault
    /// Moves a file to the Trash and says where it went. Tests pass one that uses a folder of their own.
    private let trasher: (URL) throws -> URL

    @ObservationIgnored private var watchers: [UUID: FolderWatcher] = [:]
    @ObservationIgnored private var jobs: [Job] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var currentRun: Task<Void, Never>?
    @ObservationIgnored private var scheduler: Task<Void, Never>?
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    @ObservationIgnored private var isActive = false
    /// For tests: answers in place of a model, so runs can be exercised without an engine.
    @ObservationIgnored var scriptedModel: AutomationAgent.Completer?
    /// True when an automation loaded the chat engine and no chat has used it since.
    @ObservationIgnored private var borrowedChatEngine = false

    init(vault: CredentialVault = CredentialVault(), trasher: @escaping (URL) throws -> URL = FileWorkspace.moveToTrash) {
        self.vault = vault
        self.trasher = trasher
        automations = AutomationStore.loadAutomations()
        logins = vault.list()
        var saved = AutomationStore.loadRuns()
        // A run cut off by the app quitting can never finish.
        for index in saved.indices where saved[index].status == .running {
            saved[index].status = .stopped
            saved[index].detail = "SpeedRacer quit while this was running."
        }
        runs = saved
    }

    // MARK: Lifecycle

    /// Starts watching and scheduling for every automation that is switched on.
    func activate() {
        guard !isActive else { return }
        isActive = true
        EngineServer.reapOrphan(name: Self.engineName)
        for automation in automations { syncTrigger(for: automation) }
        scheduler = Task { [weak self] in
            // A short tick against the wall clock keeps schedules right across sleep and clock changes.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                self?.fireDueSchedules()
            }
        }
    }

    /// For app shutdown.
    func shutDown() {
        isActive = false
        scheduler?.cancel()
        worker?.cancel()
        currentRun?.cancel()
        watchers.values.forEach { $0.stop() }
        watchers.removeAll()
        engine.stopImmediately()
    }

    // MARK: Automations

    func automation(_ id: UUID) -> Automation? {
        automations.first { $0.id == id }
    }

    var hasEnabledAutomation: Bool { automations.contains { $0.isEnabled && $0.trigger != .manual } }

    /// Adds or replaces an automation.
    func save(_ automation: Automation) {
        if let index = automations.firstIndex(where: { $0.id == automation.id }) {
            let old = automations[index]
            guard old != automation else { return }
            automations[index] = automation
            if old.isEnabled != automation.isEnabled || old.trigger != automation.trigger { syncTrigger(for: automation) }
        } else {
            automations.append(automation)
            syncTrigger(for: automation)
        }
        AutomationStore.save(automations)
    }

    func delete(_ id: UUID) {
        watchers[id]?.stop()
        watchers[id] = nil
        triggerStates[id] = nil
        nextFires[id] = nil
        jobs.removeAll { $0.automationID == id }
        queuedCount = jobs.count
        if working?.automationID == id { currentRun?.cancel() }
        automations.removeAll { $0.id == id }
        runs.removeAll { $0.automationID == id }
        AutomationStore.save(automations)
        AutomationStore.save(runs)
    }

    func triggerState(_ id: UUID) -> TriggerState { triggerStates[id] ?? .off }

    /// What must be fixed before an automation can do its job, most important first.
    func setupProblems(_ automation: Automation) -> [String] {
        var problems: [String] = []
        if automation.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { problems.append("Write what it should do.") }
        if case .newFile(let path) = automation.trigger {
            if path.isEmpty {
                problems.append("Choose the folder to watch.")
            } else if (try? PathPolicy(grants: automation.folders).resolve(path, for: .read)) == nil {
                problems.append("It watches \(FileManager.default.displayName(atPath: path)) but has not been given that folder, so it could not see the new file.")
            }
        }
        if automation.folders.isEmpty, automation.websites.isEmpty, automation.credentialIDs.isEmpty {
            problems.append("It has not been given any folders or websites, so it cannot do anything yet.")
        }
        for grant in automation.folders {
            if let problem = PathPolicy.grantProblem(grant.url) { problems.append("\(grant.displayPath): \(problem)") }
        }
        if let problem = modelProblem(automation) { problems.append(problem) }
        return problems
    }

    private func syncTrigger(for automation: Automation) {
        let id = automation.id
        watchers[id]?.stop()
        watchers[id] = nil
        nextFires[id] = nil
        guard isActive, automation.isEnabled else {
            triggerStates[id] = .off
            return
        }
        switch automation.trigger {
        case .manual:
            triggerStates[id] = .off
        case .every, .daily:
            nextFires[id] = automation.trigger.nextFire(after: Date())
            triggerStates[id] = .active
        case .newFile(let path):
            guard let folder = automation.trigger.watchedFolder else {
                triggerStates[id] = .problem("Choose the folder to watch.")
                return
            }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                triggerStates[id] = .problem("The folder \((path as NSString).abbreviatingWithTildeInPath) does not exist.")
                return
            }
            let watcher = FolderWatcher(
                folder: folder,
                onSettled: { [weak self] files in
                    Task { @MainActor in
                        for file in files { self?.enqueue(Job(automationID: id, event: .newFile(file))) }
                    }
                },
                onFailure: { [weak self] message in
                    Task { @MainActor in self?.watcherFailed(id, message) }
                })
            do {
                try watcher.start()
                watchers[id] = watcher
                triggerStates[id] = .active
            } catch {
                triggerStates[id] = .problem(error.localizedDescription)
            }
        }
    }

    private func watcherFailed(_ id: UUID, _ message: String) {
        watchers[id] = nil
        triggerStates[id] = .problem(message)
    }

    private func fireDueSchedules() {
        let now = Date()
        for automation in automations where automation.isEnabled {
            guard let due = nextFires[automation.id], now >= due else { continue }
            nextFires[automation.id] = automation.trigger.nextFire(after: now)
            // A run that is still going, or still queued, is not stacked on.
            let busy = working?.automationID == automation.id || jobs.contains { $0.automationID == automation.id }
            if !busy { enqueue(Job(automationID: automation.id, event: .scheduled(at: now))) }
        }
    }

    // MARK: Queue

    func runNow(_ id: UUID) {
        enqueue(Job(automationID: id, event: .manual))
    }

    /// Runs an automation once for each of these files, as if each had just arrived.
    func run(_ id: UUID, on files: [URL]) {
        for file in files { enqueue(Job(automationID: id, event: .newFile(file))) }
    }

    /// The files sitting directly in the folder an automation watches: the ones it would have been
    /// run for had they arrived while it was on.
    func filesWaiting(for automation: Automation) -> [URL] {
        guard let folder = automation.trigger.watchedFolder, let listing = try? FileSnapshot.listing(of: folder) else { return [] }
        return listing.filter(FolderTracker.isCandidate).map(\.name)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { folder.appendingPathComponent($0) }
    }

    func isBusy(_ id: UUID) -> Bool {
        working?.automationID == id || jobs.contains { $0.automationID == id }
    }

    func queued(for id: UUID) -> Int { jobs.filter { $0.automationID == id }.count }

    /// Stops the run in progress and drops this automation's queued ones.
    func stop(_ id: UUID) {
        jobs.removeAll { $0.automationID == id }
        queuedCount = jobs.count
        if working?.automationID == id { currentRun?.cancel() }
    }

    private func enqueue(_ job: Job) {
        guard automation(job.automationID) != nil else { return }
        jobs.append(job)
        queuedCount = jobs.count
        guard worker == nil else { return }
        idleTask?.cancel()
        worker = Task {
            while !jobs.isEmpty, !Task.isCancelled {
                let job = jobs.removeFirst()
                queuedCount = jobs.count
                let run = Task { await self.process(job) }
                currentRun = run
                await run.value
                currentRun = nil
            }
            working = nil
            worker = nil
            scheduleIdleUnload()
        }
    }

    private func process(_ job: Job) async {
        guard let automation = automation(job.automationID) else { return }
        var run = AutomationRun(automationID: automation.id, cause: job.event.cause, eventText: job.event.text)
        run.modelName = scriptedModel == nil ? resolveModel(automation)?.name : nil
        let runID = run.id
        runs.insert(run, at: 0)
        persistRuns()
        working = Working(automationID: automation.id, runID: runID, stage: "Getting the model ready")

        let started = Date()
        let granted = logins.filter { automation.credentialIDs.contains($0.id) }
        let workspace = makeWorkspace(for: automation, plansOnly: automation.asksBeforeChanging)
        let log = StepLog()
        var status = AutomationRun.Status.finished
        var summary: String?
        var detail: String?

        do {
            guard !automation.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw EngineError("This automation has no instruction yet. Write what it should do in Setup.")
            }
            var endpoint: EngineEndpoint?
            var contextTokens = Self.contextSize
            if scriptedModel == nil { (endpoint, contextTokens) = try await acquireEndpoint(for: automation) }
            working?.stage = "Working"

            let sites = automation.websites + granted.flatMap(\.hosts)
            let vault = vault
            let web = WebPolicy.normalized(sites).isEmpty ? nil : WebClient(
                hosts: sites, canPost: automation.canPostToWeb, logins: granted, secretFor: { try vault.secret(for: $0) })
            let toolbox = AutomationToolbox(automation: automation, workspace: workspace, web: web,
                                            readLimit: AutomationToolbox.readLimit(forContext: contextTokens))
            let thinks = automation.thinksFirst
            // A reply may not use more than its share of the context, or nothing is left for the job itself.
            let replyTokens = min(thinks ? 6000 : 1500, contextTokens / (thinks ? 3 : 6))

            let outcome = try await AutomationAgent.run(
                automation: automation, event: job.event, toolbox: toolbox, logins: granted, contextTokens: contextTokens,
                reserveTokens: replyTokens,
                complete: { [scriptedModel] messages, tools in
                    if let scriptedModel { return try await scriptedModel(messages, tools) }
                    guard let endpoint else { throw EngineError("The model is not loaded.") }
                    return try await ChatClient.completeTools(
                        endpoint: endpoint, messages: messages, tools: tools, temperature: 0.2,
                        maxTokens: replyTokens, allowsThinking: thinks)
                },
                onStep: { step in
                    log.add(step)
                    Task { @MainActor [weak self] in self?.showProgress(runID, log.all) }
                })
            summary = outcome.summary.isEmpty ? nil : outcome.summary
            if let problem = outcome.problem {
                detail = problem
                status = .failed
            }
        } catch {
            let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
            status = cancelled ? .stopped : .failed
            detail = cancelled ? "Stopped before it finished." : error.localizedDescription
        }

        // Whatever happened, what the run changed or planned is recorded, so it can be undone or reviewed.
        update(runID) { run in
            run.steps = log.all
            run.changes = workspace.changes
            run.planned = workspace.planned
            run.summary = summary
            run.detail = detail
            run.seconds = Date().timeIntervalSince(started)
            run.status = status == .stopped ? .stopped : (workspace.planned.isEmpty ? status : .needsApproval)
        }
    }

    /// Shows a run's steps as they happen.
    private func showProgress(_ runID: UUID, _ steps: [RunStep]) {
        guard let index = runs.firstIndex(where: { $0.id == runID }), runs[index].status == .running, steps.count > runs[index].steps.count else { return }
        runs[index].steps = steps
    }

    /// The files an automation may work with. Anything it puts in place is hidden from the folder
    /// watchers, so automations do not set each other, or themselves, off.
    private func makeWorkspace(for automation: Automation, plansOnly: Bool) -> FileWorkspace {
        let workspace = FileWorkspace(grants: automation.folders, canTrash: automation.canTrash, plansOnly: plansOnly, trasher: trasher)
        let watching = Array(watchers.values)
        workspace.onTouch = { url in watching.forEach { $0.ignore(url) } }
        return workspace
    }

    // MARK: Engine

    /// The model an automation uses: its own choice, or the one selected for chat.
    func resolveModel(_ automation: Automation) -> InstalledModel? {
        let app = AppState.shared
        if let path = automation.modelPath { return app.chatModels.first { $0.id == path } }
        return app.selectedModel
    }

    /// Explains, before anything runs, why an automation's model could not be used. `nil` means it can.
    func modelProblem(_ automation: Automation) -> String? {
        let app = AppState.shared
        guard app.engineBinary != nil else { return "The engine is not installed yet. Install it from the main window." }
        guard let model = resolveModel(automation) else {
            return automation.modelPath == nil ? "No model is selected for chat. Choose a model for this automation."
                                               : "The chosen model is no longer installed. Choose another."
        }
        let need = app.estimator.estimate(model.spec, requestedContext: Self.contextSize)
        if !need.fits { return "\(model.name) is too large for this Mac." }
        if let chat = app.selectedModel, chat.id != model.id {
            let chatNeed = app.estimate(chat.spec)
            if chatNeed.memoryBytes + need.memoryBytes > need.budgetBytes {
                return "\(model.name) and your chat model \(chat.name) do not fit in memory together "
                    + "(\(ByteFormat.gigabytes(chatNeed.memoryBytes + need.memoryBytes)) of \(ByteFormat.gigabytes(need.budgetBytes, decimals: 0))). "
                    + "This automation will only run while the chat model is unloaded."
            }
        }
        return nil
    }

    /// Makes sure the automation's model is loaded somewhere and says where, and how much context it has.
    private func acquireEndpoint(for automation: Automation) async throws -> (EngineEndpoint, Int) {
        let app = AppState.shared
        guard let binary = app.engineBinary else { throw EngineError("The engine is not installed.") }
        guard let model = resolveModel(automation) else {
            throw EngineError(automation.modelPath == nil ? "No model is selected. Choose one for this automation." : "The chosen model is no longer installed.")
        }

        // The chat engine already holds this model, or is loading it: share it.
        if app.engine.loadedModelPath == model.id {
            while case .loading = app.engine.state { try? await Task.sleep(for: .milliseconds(150)) }
            if case .ready(let path) = app.engine.state, path == model.id, let endpoint = app.engine.endpoint { return (endpoint, app.engine.contextSize) }
        }
        if case .ready(let path) = engine.state, path == model.id, let endpoint = engine.endpoint { return (endpoint, engine.contextSize) }

        // The model selected for chat goes into the chat engine, so a chat started later finds it loaded.
        if model.id == app.settings.selectedModelPath, app.engine.loadedModelPath == nil {
            working?.stage = "Loading \(model.name)"
            borrowedChatEngine = true
            if await app.loadSelectedModel(), let endpoint = app.engine.endpoint { return (endpoint, app.engine.contextSize) }
            borrowedChatEngine = false
            if let refusal = app.loadRefusal { throw EngineError(refusal) }
            if case .failed(let message) = app.engine.state { throw EngineError(message) }
            throw EngineError("\(model.name) could not be loaded.")
        }

        let need = app.estimator.estimate(model.spec, requestedContext: Self.contextSize)
        guard need.fits else { throw EngineError("\(model.name) is too large for this Mac.") }
        if let chatPath = app.engine.loadedModelPath, let chat = app.installed.first(where: { $0.id == chatPath }) {
            let chatNeed = app.estimate(chat.spec)
            if chatNeed.memoryBytes + need.memoryBytes > need.budgetBytes {
                throw EngineError("Not enough memory to load \(model.name) while \(chat.name) is loaded for chat. "
                    + "Use the same model for this automation, or unload the chat model.")
            }
        }
        if let refusal = await app.images.giveWay(toBytes: need.memoryBytes, budget: need.budgetBytes) { throw EngineError(refusal) }
        working?.stage = "Loading \(model.name)"
        try await engine.start(binary: binary, model: model.url, contextSize: app.estimator.contextSize(for: model.spec, requested: Self.contextSize),
                               options: app.settings.loading)
        guard let endpoint = engine.endpoint else { throw EngineError("\(model.name) could not be loaded.") }
        return (endpoint, engine.contextSize)
    }

    /// Chat calls this when it uses its engine, which then stays loaded like any chat model.
    func chatDidUseEngine() {
        borrowedChatEngine = false
    }

    /// Frees the memory an automation's model holds once nothing has run for a while.
    private func scheduleIdleUnload() {
        idleTask?.cancel()
        let minutes = AppState.shared.settings.automationIdleMinutes
        guard minutes > 0 else { return }
        idleTask = Task {
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled, worker == nil else { return }
            if engine.loadedModelPath != nil { await engine.stop() }
            let app = AppState.shared
            if borrowedChatEngine, app.generatingConversationID == nil {
                borrowedChatEngine = false
                await app.engine.stop()
            }
        }
    }

    // MARK: Runs

    func runs(for id: UUID) -> [AutomationRun] {
        runs.filter { $0.automationID == id }
    }

    var waitingCount: Int { runs.filter { $0.status == .needsApproval }.count }

    func waitingCount(for id: UUID) -> Int {
        runs.filter { $0.automationID == id && $0.status == .needsApproval }.count
    }

    private func update(_ runID: UUID, _ change: (inout AutomationRun) -> Void) {
        guard let index = runs.firstIndex(where: { $0.id == runID }) else { return }
        change(&runs[index])
        persistRuns()
    }

    private func persistRuns() {
        runs = AutomationStore.trimmed(runs)
        AutomationStore.save(runs)
    }

    /// Carries out the changes a run planned. Each is checked against the automation's limits again, as they stand now.
    func approve(_ runID: UUID) {
        guard let run = runs.first(where: { $0.id == runID }), run.status == .needsApproval, let automation = automation(run.automationID) else { return }
        let workspace = makeWorkspace(for: automation, plansOnly: false)
        var outcomes: [String?] = []
        for operation in run.planned {
            do {
                try workspace.perform(operation)
                outcomes.append(nil)
            } catch {
                outcomes.append(error.localizedDescription)
            }
        }
        let failures = outcomes.compactMap { $0 }
        update(runID) { run in
            // The planned steps are the planned changes, in the same order.
            var next = 0
            for index in run.steps.indices where run.steps[index].state == .planned && next < outcomes.count {
                run.steps[index].state = outcomes[next] == nil ? .done : .failed
                run.steps[index].detail = outcomes[next]
                next += 1
            }
            run.changes += workspace.changes
            run.planned = []
            run.status = .finished
            if !failures.isEmpty {
                run.detail = failures.count == 1 ? "One change could not be made: \(failures[0])" : "\(failures.count) changes could not be made. See the steps."
            }
        }
    }

    func approveAll(_ id: UUID) {
        // Oldest first, so changes that build on each other happen in the order they were planned.
        for run in runs.reversed() where run.automationID == id && run.status == .needsApproval { approve(run.id) }
    }

    /// Turns down a run's planned changes. Nothing was changed, so nothing needs undoing.
    func dismiss(_ runID: UUID) {
        update(runID) { run in
            guard run.status == .needsApproval else { return }
            run.status = .dismissed
            run.planned = []
        }
    }

    /// Reverses everything a run changed.
    func undo(_ runID: UUID) {
        guard let run = runs.first(where: { $0.id == runID }), run.canUndo else { return }
        let watching = Array(watchers.values)
        // Tell the watchers first, or a file put back would look like a new arrival.
        let problems = FileWorkspace.undo(run.changes, trasher: trasher, willRestore: { url in watching.forEach { $0.ignore(url) } })
        update(runID) { run in
            run.isUndone = true
            run.detail = problems.isEmpty ? nil : "Not everything could be put back: " + problems.joined(separator: " ")
        }
    }

    /// Runs again for the same event as an earlier run.
    func retry(_ runID: UUID) {
        guard let run = runs.first(where: { $0.id == runID }) else { return }
        enqueue(Job(automationID: run.automationID, event: AutomationEvent(cause: run.cause, text: run.eventText)))
    }

    /// Forgets finished runs. Runs still waiting for an answer, or in progress, stay.
    func clearHistory(_ id: UUID) {
        runs.removeAll { $0.automationID == id && $0.status != .needsApproval && $0.status != .running }
        persistRuns()
    }

    // MARK: Logins

    func saveLogin(_ credential: Credential, secret: CredentialSecret?) throws {
        try vault.save(credential, secret: secret)
        logins = vault.list()
    }

    func deleteLogin(_ id: UUID) throws {
        try vault.delete(id)
        logins = vault.list()
        for var automation in automations where automation.credentialIDs.contains(id) {
            automation.credentialIDs.removeAll { $0 == id }
            save(automation)
        }
    }

    /// The automations a login has been given to.
    func automations(using loginID: UUID) -> [Automation] {
        automations.filter { $0.credentialIDs.contains(loginID) }
    }
}
