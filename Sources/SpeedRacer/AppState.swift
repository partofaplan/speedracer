import AppKit
import Foundation
import Observation
import SpeedRacerCore

struct DownloadState: Equatable {
    enum Status: Equatable {
        case downloading
        case failed(String)
    }

    var status: Status = .downloading
    var written: Int64 = 0
    var total: Int64
    var bytesPerSecond: Double = 0

    var fraction: Double { total > 0 ? min(1, Double(written) / Double(total)) : 0 }
}

enum EngineInstallState: Equatable {
    case idle
    case checking
    case downloading(Double)
    case upToDate
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .checking, .downloading: return true
        default: return false
        }
    }
}

/// Everything the windows share: this Mac's profile, models, the engine, downloads and conversations.
@MainActor
@Observable
final class AppState {
    static let shared = AppState()

    let hardware = HardwareProfile.detect()
    let engine = EngineServer()
    let automations = AutomationCenter()
    let images = ImageCenter()

    var settings: AppSettings { didSet { if settings != oldValue { JSONFile.save(settings, to: AppPaths.settings, ownerOnly: true) } } }
    var calibration: Calibration { didSet { JSONFile.save(calibration, to: AppPaths.calibration) } }
    var installed: [InstalledModel] = []
    var conversations: [Conversation] = []
    var selectedConversationID: UUID?
    var engineBinary: EngineBinary?
    var engineInstall: EngineInstallState = .idle
    var downloads: [String: DownloadState] = [:]
    /// The conversation an answer is being generated for, if any.
    var generatingConversationID: UUID?
    /// Why the chat model was not loaded, when something other than the engine stood in the way.
    private(set) var loadRefusal: String?
    var freeDiskBytes: Int64?
    /// What the Models and Image Models windows show. Kept here so a menu can open either on its Installed list.
    var browserSource: BrowserSource? = .installed
    var imageBrowserSource: BrowserSource? = .installed
    /// The image model whose add-ons and helpers the Image Models window shows. `nil` means the one pictures are made with.
    var addOnModelPath: String?

    @ObservationIgnored private var generationTask: Task<Void, Never>?
    @ObservationIgnored private var downloadJobs: [String: DownloadJob] = [:]

    private init() {
        settings = JSONFile.load(AppSettings.self, from: AppPaths.settings) ?? AppSettings()
        calibration = JSONFile.load(Calibration.self, from: AppPaths.calibration) ?? Calibration()
        EngineServer.reapOrphan()
        // Partial downloads from a session that ended mid-download cannot be continued.
        try? FileManager.default.removeItem(at: DownloadJob.stagingRoot)
        conversations = ConversationStore.loadAll()
        if let empty = conversations.first(where: { $0.messages.isEmpty }) {
            selectedConversationID = empty.id
        } else {
            newConversation()
        }
        refreshEngineBinary()
        images.refreshEngineBinary(customPath: settings.images.customEnginePath)
        refreshLibrary()
    }

    // MARK: Estimates

    var estimator: Estimator {
        Estimator(hardware: hardware, calibration: calibration.factor, isCalibrated: calibration.samples > 0)
    }

    func estimate(_ spec: ModelSpec) -> RunEstimate {
        estimator.estimate(spec, requestedContext: settings.contextSize)
    }

    /// Speed seen the last time this model answered on this Mac.
    func measuredSpeed(_ model: InstalledModel) -> Double? { calibration.measured[model.id] }

    // MARK: Library

    /// Installed files that can actually answer: everything except helper files.
    var chatModels: [InstalledModel] { installed.filter { !$0.isHelperFile } }

    var selectedModel: InstalledModel? {
        chatModels.first { $0.id == settings.selectedModelPath }
    }

    func refreshLibrary() {
        installed = ModelLibrary.scan(localFolders: settings.repositories)
        freeDiskBytes = AppPaths.freeDiskBytes()
        if selectedModel == nil { settings.selectedModelPath = chatModels.count == 1 ? chatModels[0].id : nil }
        images.installed = ImageLibrary.scan(localFolders: settings.repositories)
        images.sharedParts = ImageLibrary.partsInUse(by: images.installed)
        images.addOns = ImageAddOnLibrary.scan()
        if selectedImageModel == nil { settings.images.selectedModelPath = images.installed.count == 1 ? images.installed[0].id : nil }
    }

    /// The image model pictures are made with.
    var selectedImageModel: InstalledImageModel? {
        images.installed.first { $0.id == settings.images.selectedModelPath }
    }

    func delete(_ model: InstalledModel) async {
        if engine.loadedModelPath == model.id { await engine.stop() }
        if automations.engine.loadedModelPath == model.id { await automations.engine.stop() }
        do {
            try ModelLibrary.delete(model)
        } catch {
            presentError("Could not delete \(model.name)", error.localizedDescription)
        }
        refreshLibrary()
    }

    // MARK: Engine

    func refreshEngineBinary() {
        engineBinary = EngineInstaller.locate(customPath: settings.customEnginePath)
    }

    /// Downloads the current llama.cpp build and makes it the engine.
    func installEngine() async {
        guard !engineInstall.isBusy else { return }
        engineInstall = .checking
        do {
            let release = try await EngineInstaller.latestRelease()
            if let current = engineBinary, current.origin == .managed, current.version == release.version {
                engineInstall = .upToDate
                return
            }
            engineInstall = .downloading(0)
            let reload = engine.loadedModelPath != nil && engineBinary?.origin == .managed
            if reload { await engine.stop() }
            let throttle = Throttle(interval: 0.1)
            _ = try await EngineInstaller.install(release) { fraction in
                guard throttle.shouldFire() || fraction >= 1 else { return }
                Task { @MainActor in
                    if case .downloading = AppState.shared.engineInstall { AppState.shared.engineInstall = .downloading(fraction) }
                }
            }
            engineInstall = .idle
            refreshEngineBinary()
        } catch {
            engineInstall = .failed(error.localizedDescription)
        }
    }

    func select(_ model: InstalledModel) {
        settings.selectedModelPath = model.id
        Task { await loadSelectedModel() }
    }

    /// Makes sure the selected model is the one loaded. Returns false, with the engine state explaining why, on failure.
    @discardableResult
    func loadSelectedModel() async -> Bool {
        loadRefusal = nil
        guard let model = selectedModel, let binary = engineBinary else { return false }
        // A model loaded under other settings is loaded again, which is how a change to them takes effect.
        if case .ready(let path) = engine.state, path == model.id, engine.contextSize == contextSize(for: model),
           engine.loadOptions == settings.loading { return true }
        if case .loading(let path) = engine.state, path == model.id { return await waitUntilLoaded() }
        // The image engine gives way too, unless it is in the middle of a picture.
        let wanted = estimate(model.spec)
        if let refusal = await images.giveWay(toBytes: wanted.memoryBytes, budget: wanted.budgetBytes) {
            loadRefusal = refusal
            return false
        }
        // The automation engine gives way: one model is never loaded twice, and chat comes first when memory is short.
        if let held = automations.engine.loadedModelPath {
            let heldBytes = installed.first { $0.id == held }
                .map { estimator.estimate($0.spec, requestedContext: AutomationCenter.contextSize).memoryBytes } ?? 0
            let need = estimate(model.spec)
            if held == model.id || need.memoryBytes + heldBytes > need.budgetBytes { await automations.engine.stop() }
        }
        do {
            try await engine.start(binary: binary, model: model.url, contextSize: contextSize(for: model), options: settings.loading)
            return true
        } catch {
            return false
        }
    }

    private func waitUntilLoaded() async -> Bool {
        while case .loading = engine.state { try? await Task.sleep(for: .milliseconds(150)) }
        if case .ready = engine.state { return true }
        return false
    }

    private func contextSize(for model: InstalledModel) -> Int {
        estimator.contextSize(for: model.spec, requested: settings.contextSize)
    }

    func unloadModel() {
        Task { await engine.stop() }
    }

    // MARK: Conversations

    var currentConversation: Conversation? {
        conversations.first { $0.id == selectedConversationID }
    }

    func newConversation() {
        if let empty = conversations.first(where: { $0.messages.isEmpty }) {
            selectedConversationID = empty.id
            return
        }
        let conversation = Conversation()
        conversations.insert(conversation, at: 0)
        selectedConversationID = conversation.id
    }

    func deleteConversation(_ id: UUID) {
        if generatingConversationID == id { stopGenerating() }
        conversations.removeAll { $0.id == id }
        ConversationStore.delete(id)
        if selectedConversationID == id {
            selectedConversationID = conversations.first?.id
            if selectedConversationID == nil { newConversation() }
        }
    }

    private func update(_ conversationID: UUID, _ change: (inout Conversation) -> Void) {
        guard let index = conversations.firstIndex(where: { $0.id == conversationID }) else { return }
        change(&conversations[index])
    }

    private func updateMessage(_ conversationID: UUID, _ messageID: UUID, _ change: (inout ChatMessage) -> Void) {
        update(conversationID) { conversation in
            guard let index = conversation.messages.lastIndex(where: { $0.id == messageID }) else { return }
            change(&conversation.messages[index])
        }
    }

    private func persist(_ conversationID: UUID) {
        if let conversation = conversations.first(where: { $0.id == conversationID }) { ConversationStore.save(conversation) }
    }

    var canSend: Bool {
        generatingConversationID == nil && selectedModel != nil && engineBinary != nil
    }

    func send(_ text: String) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, canSend, let conversationID = selectedConversationID, let model = selectedModel else { return }

        var reply = ChatMessage(role: .assistant, content: "")
        reply.modelName = model.name
        let replyID = reply.id
        update(conversationID) { conversation in
            if conversation.messages.isEmpty { conversation.title = Self.title(from: prompt) }
            conversation.messages.append(ChatMessage(role: .user, content: prompt))
            conversation.messages.append(reply)
            conversation.updatedAt = Date()
        }
        conversations.sort { $0.updatedAt > $1.updatedAt }
        persist(conversationID)
        generatingConversationID = conversationID
        automations.chatDidUseEngine()

        generationTask = Task {
            defer {
                generatingConversationID = nil
                persist(conversationID)
            }
            guard await loadSelectedModel(), let endpoint = engine.endpoint else {
                var reason = loadRefusal ?? "The model could not be loaded."
                if loadRefusal == nil, case .failed(let message) = engine.state { reason = message }
                updateMessage(conversationID, replyID) { $0.error = Task.isCancelled ? "Stopped." : reason }
                return
            }
            let turns = self.turns(for: conversationID, excluding: replyID)
            var pendingContent = "", pendingReasoning = ""
            var lastFlush = Date.distantPast
            @MainActor func flush() {
                guard !pendingContent.isEmpty || !pendingReasoning.isEmpty else { return }
                let (content, reasoning) = (pendingContent, pendingReasoning)
                pendingContent = ""
                pendingReasoning = ""
                lastFlush = Date()
                updateMessage(conversationID, replyID) { message in
                    message.content += content
                    if !reasoning.isEmpty { message.reasoning = (message.reasoning ?? "") + reasoning }
                }
            }
            do {
                for try await event in ChatClient.stream(endpoint: endpoint, turns: turns, options: settings.generation) {
                    switch event {
                    case .content(let piece): pendingContent += piece
                    case .reasoning(let piece): pendingReasoning += piece
                    case .finished(let stats):
                        flush()
                        updateMessage(conversationID, replyID) { message in
                            message.tokensPerSecond = stats.tokensPerSecond
                            message.tokenCount = stats.tokens
                            if stats.wasCutOff { message.wasCutOff = true }
                        }
                        record(stats, for: model)
                    }
                    // Redrawing on every token makes long answers stutter; a few dozen updates a second is smooth.
                    if Date().timeIntervalSince(lastFlush) > 0.04 { flush() }
                }
                flush()
            } catch {
                flush()
                let stopped = error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
                updateMessage(conversationID, replyID) { message in
                    if stopped {
                        if message.content.isEmpty { message.error = "Stopped." }
                    } else {
                        message.error = Self.friendly(error)
                    }
                }
            }
        }
    }

    func stopGenerating() {
        generationTask?.cancel()
    }

    /// The history to send, trimmed from the oldest end so it fits the engine's context.
    private func turns(for conversationID: UUID, excluding replyID: UUID) -> [ChatClient.Turn] {
        guard let conversation = conversations.first(where: { $0.id == conversationID }) else { return [] }
        var history = conversation.messages
            .filter { $0.id != replyID && $0.error == nil && !$0.content.isEmpty }
            .map { ChatClient.Turn(role: $0.role.rawValue, content: $0.content) }
        // Rough token count: about three bytes per token. Leave room for the answer.
        let budget = Int(Double(max(engine.contextSize, 2048)) * 0.7) * 3
        var used = history.reduce(0) { $0 + $1.content.utf8.count }
        while history.count > 1, used > budget {
            used -= history.removeFirst().content.utf8.count
        }
        let system = settings.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !system.isEmpty { history.insert(ChatClient.Turn(role: "system", content: system), at: 0) }
        return history
    }

    /// Remembers how fast the model really ran and nudges future estimates toward it.
    private func record(_ stats: GenerationStats, for model: InstalledModel) {
        guard let speed = stats.tokensPerSecond else { return }
        let raw = Estimator(hardware: hardware).estimate(model.spec, requestedContext: settings.contextSize)
        // Short answers and outside timing are too noisy to calibrate on, and the estimates are for a model on the GPU.
        let reliable = stats.isMeasuredByEngine && (stats.tokens ?? 0) >= 24 && raw.fits && model.spec.activeFraction == nil
            && engine.loadOptions.usesGPU
        calibration.record(modelPath: model.id, measured: speed, rawEstimate: raw.tokensPerSecond, isReliable: reliable)
    }

    private static func title(from prompt: String) -> String {
        let line = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
        return line.count > 48 ? String(line.prefix(48)).trimmingCharacters(in: .whitespaces) + "…" : line
    }

    private static func friendly(_ error: Error) -> String {
        let text = error.localizedDescription
        if text.localizedCaseInsensitiveContains("context size") || text.localizedCaseInsensitiveContains("context length") {
            return "This conversation no longer fits in the model's context. Start a new chat, or raise the context size in Settings → Model."
        }
        if (error as? URLError)?.code == .cannotConnectToHost || (error as? URLError)?.code == .networkConnectionLost {
            return "The engine stopped responding. Send the message again to reload the model."
        }
        return text
    }

    // MARK: Repositories

    func repository(_ id: UUID) -> RepositoryConfig? {
        settings.repositories.first { $0.id == id }
    }

    func save(_ repository: RepositoryConfig) {
        if let index = settings.repositories.firstIndex(where: { $0.id == repository.id }) {
            settings.repositories[index] = repository
        } else {
            settings.repositories.append(repository)
        }
        if repository.kind == .localFolder { refreshLibrary() }
    }

    func removeRepository(_ id: UUID) {
        settings.repositories.removeAll { $0.id == id }
        refreshLibrary()
    }

    // MARK: Downloads

    /// Where a variant's first file lives once downloaded.
    func installedURL(for variant: ModelVariant, of model: RepoModel) -> URL? {
        if let local = variant.localURL { return local }
        guard let repo = repository(model.repositoryID), let first = variant.files.first else { return nil }
        return DownloadJob.folder(repository: repo, modelID: model.id).appendingPathComponent(DownloadJob.sanitize(first.fileName))
    }

    func installedModel(for variant: ModelVariant, of model: RepoModel) -> InstalledModel? {
        guard let path = installedURL(for: variant, of: model)?.standardizedFileURL.path else { return nil }
        return installed.first { $0.url.standardizedFileURL.path == path }
    }

    func download(_ variant: ModelVariant, of model: RepoModel) {
        guard let repo = repository(model.repositoryID), !variant.files.isEmpty else { return }
        download(id: variant.id, bytes: variant.bytes) { DownloadJob(variant: variant, model: model, repository: repo) }
    }

    /// Where an image model's file lives once downloaded.
    func installedImageModel(for variant: ImageVariant, of model: RepoModel) -> InstalledImageModel? {
        guard let repo = repository(model.repositoryID) else { return nil }
        let path = DownloadJob.folder(repository: repo, modelID: model.id, root: AppPaths.imageModels)
            .appendingPathComponent(DownloadJob.sanitize(variant.file.fileName)).standardizedFileURL.path
        return images.installed.first { $0.url.standardizedFileURL.path == path }
    }

    func download(_ variant: ImageVariant, of model: RepoModel) {
        guard let repo = repository(model.repositoryID) else { return }
        // The parts a family shares are fetched with its first model, from the same hub.
        let parts = variant.missingParts
        download(id: variant.id, bytes: variant.bytes + parts.reduce(0) { $0 + $1.bytes }) {
            DownloadJob(variant: variant, parts: parts, model: model, repository: repo)
        }
    }

    /// The model the add-ons page is about: the one it was opened for, or the one pictures are made with.
    var addOnModel: InstalledImageModel? {
        images.installed.first { $0.id == addOnModelPath } ?? selectedImageModel ?? images.installed.first
    }

    /// Turns the Image Models window to the page of what goes with a model. The caller opens the window.
    func showAddOns(for model: InstalledImageModel?) {
        addOnModelPath = model?.id
        imageBrowserSource = .addOns
    }

    func installedAddOn(for variant: AddOnVariant) -> ImageAddOn? {
        let path = DownloadJob.addOnURL(for: variant).standardizedFileURL.path
        return images.addOns.first { $0.url.standardizedFileURL.path == path }
    }

    /// Downloads an add-on, and turns it on for the model it was chosen for.
    func download(_ variant: AddOnVariant, of repo: RepoModel, detail: AddOnDetail, for model: InstalledImageModel) {
        let record = ImageAddOnRecord(name: variant.label, source: repo.id, family: variant.contents.madeFor(stated: detail.statedFamily) ?? model.spec.family,
                                      triggerWords: detail.triggerWords, page: repo.webURL)
        let modelPath = model.id
        download(id: variant.id, bytes: variant.bytes) {
            DownloadJob(addOn: variant, record: record) { path in
                var uses = AppState.shared.settings.images.addOns[modelPath] ?? []
                if !uses.contains(where: { $0.path == path }) { uses.append(ImageAddOnUse(path: path, name: record.name)) }
                AppState.shared.settings.images.addOns[modelPath] = uses
            }
        }
    }

    /// The download that fetches the shared parts an installed image model lacks.
    static func partsDownloadID(_ model: InstalledImageModel) -> String { "image-parts:" + model.id }

    /// Fetches the shared parts an installed image model lacks, from the first hub.
    func downloadParts(for model: InstalledImageModel) {
        let parts = model.missingParts
        guard !parts.isEmpty else { return }
        guard let repo = settings.repositories.first(where: { $0.kind == .huggingFace }) else {
            presentError("No hub to get the parts from", "Add a Hugging Face–compatible repository in the Models window, then try again.")
            return
        }
        download(id: Self.partsDownloadID(model), bytes: parts.reduce(0) { $0 + $1.bytes }) {
            DownloadJob(parts: parts, repository: repo)
        }
    }

    /// Starts a download, or picks up one that failed, and keeps `downloads` in step with it.
    private func download(id: String, bytes: Int64, makeJob: () -> DownloadJob) {
        if case .downloading = downloads[id]?.status { return }
        freeDiskBytes = AppPaths.freeDiskBytes()
        if let free = freeDiskBytes, free < bytes + (Int64(1) << 30) {
            downloads[id] = DownloadState(
                status: .failed("Not enough disk space: this needs \(ByteFormat.gigabytes(bytes)) and \(ByteFormat.gigabytes(free)) is free."),
                total: bytes)
            return
        }
        let job = downloadJobs[id] ?? makeJob()
        downloadJobs[id] = job
        downloads[id] = DownloadState(written: job.completedBytes, total: bytes)
        job.start(
            progress: { written, speed in
                guard var state = AppState.shared.downloads[id], state.status == .downloading else { return }
                state.written = written
                state.bytesPerSecond = speed
                AppState.shared.downloads[id] = state
            },
            completion: { result in
                let state = AppState.shared
                switch result {
                case .success:
                    state.downloads[id] = nil
                    state.downloadJobs[id] = nil
                    state.refreshLibrary()
                case .failure(let error):
                    if error is CancellationError {
                        state.downloads[id] = nil
                    } else {
                        state.downloads[id]?.status = .failed(error.localizedDescription)
                    }
                }
            })
    }

    /// Stops a download and throws away what it fetched.
    func cancelDownload(_ variantID: String) {
        downloadJobs[variantID]?.cancel(discard: true)
        downloadJobs[variantID] = nil
        downloads[variantID] = nil
    }

    func presentError(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.runModal()
    }
}

/// Lets a frequent callback through at most once per interval.
final class Throttle: @unchecked Sendable {
    private let lock = NSLock()
    private let interval: TimeInterval
    private var last = Date.distantPast

    init(interval: TimeInterval) { self.interval = interval }

    func shouldFire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        guard now.timeIntervalSince(last) >= interval else { return false }
        last = now
        return true
    }
}
