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
    /// What is fetched, for the list of downloads: "Qwen3 4B · Q4_K_M".
    var name = ""
    /// What kind of thing that is and where it comes from: "Chat model from Hugging Face".
    var kind = ""
    /// When it was first asked for. A download that is tried again keeps its place in the list.
    var started = Date()

    var fraction: Double { total > 0 ? min(1, Double(written) / Double(total)) : 0 }
    var isRunning: Bool { status == .downloading }

    /// "42% · 2.0 of 4.7 GB · 12.3 MB/s · 4 min left", with as much of that as is known.
    var progressText: String {
        var parts = ["\(Int(fraction * 100))%", "\(ByteFormat.gigabytes(written)) of \(ByteFormat.gigabytes(total))"]
        if bytesPerSecond > 0 {
            parts.append(Format.rate(bytesPerSecond))
            if let left = Format.remaining(bytes: total - written, rate: bytesPerSecond) { parts.append(left) }
        }
        return parts.joined(separator: " · ")
    }
}

/// A download that got done since the app was opened, for the list of downloads.
struct FinishedDownload: Identifiable, Equatable {
    let id: String
    var name: String
    var kind: String
    var bytes: Int64
    var finished = Date()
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

    static let isInUse = EngineError("There is a newer build, but the engine is in use. Try again when it has finished.")
}

/// Everything the window's views share: this Mac's profile, models, the engine, downloads and conversations.
@MainActor
@Observable
final class AppState {
    static let shared = AppState()

    let hardware = HardwareProfile.detect()
    let engine = EngineServer()
    let automations = AutomationCenter()
    let images = ImageCenter()
    let workflows = WorkflowCenter()
    let phone = PhoneAccess()

    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            JSONFile.save(settings, to: AppPaths.settings, ownerOnly: true)
            if settings.phone != oldValue.phone { phone.apply(settings.phone) }
        }
    }
    var calibration: Calibration { didSet { JSONFile.save(calibration, to: AppPaths.calibration) } }
    var installed: [InstalledModel] = []
    var conversations: [Conversation] = []
    var selectedConversationID: UUID?
    var engineBinary: EngineBinary?
    var engineInstall: EngineInstallState = .idle
    var downloads: [String: DownloadState] = [:]
    /// The downloads that got done since the app was opened, the latest first.
    var finishedDownloads: [FinishedDownload] = []
    /// The conversation an answer is being generated for, if any.
    var generatingConversationID: UUID?
    /// The automation, workflow or rewriting of a picture's prompt that is using the chat engine at the moment, beside the chat itself.
    var chatEngineLoans: Set<EngineUser> = []
    /// Who is waiting for an engine or for room in memory, and what for. Whoever waits holds nothing.
    var waiting: [EngineUser: NoRoom] = [:]
    /// The room being made for models that are about to be loaded, so that nobody else takes it in the meantime.
    @ObservationIgnored var claims: [Seat: Claim] = [:]
    /// Since when the model in the chat engine has been there for a chat. `nil` when a job loaded it and no chat has used it.
    @ObservationIgnored var chatModelSince: Date?
    /// The job whose request the chat engine had before the message that is being answered.
    private var jobBeforeChat: EngineUser?
    var freeDiskBytes: Int64?
    /// The view the window shows.
    var section: AppSection = .chat
    /// What Models and Image Models show. Kept here so a menu can open either on its Installed list.
    var browserSource: BrowserSource? = .installed
    var imageBrowserSource: BrowserSource? = .installed
    /// The hub tag the search in Models is narrowed to. `nil` lists every kind.
    var browserTask: ModelTask?
    /// What models in Image Models have to be able to do. `nil` lists every kind.
    var imageBrowserPurpose: ImageModelPurpose?
    /// Go up each time Models or Image Models is sent to a new search, which clears what was typed there before.
    var browserVisit = 0
    var imageBrowserVisit = 0
    /// The image model whose add-ons and helpers Image Models shows. `nil` means the one pictures are made with.
    var addOnModelPath: String?

    @ObservationIgnored private var generationTask: Task<Void, Never>?
    @ObservationIgnored private var downloadJobs: [String: DownloadJob] = [:]
    /// Starts each download again as it was asked for, for trying one again from the list of downloads.
    @ObservationIgnored private var downloadRestarts: [String: () -> Void] = [:]
    @ObservationIgnored private var tagTask: Task<Void, Never>?
    /// Models whose hub has answered about their tag since the app was opened, so none is asked about twice.
    @ObservationIgnored private var answeredTags: Set<TagLookup.Question> = []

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
        images.helperPartsHere = Set(ImageLibrary.helperParts(for: images.installed).filter(\.isOnDisk).map(\.id))
        images.addOns = ImageAddOnLibrary.scan()
        if selectedImageModel == nil { settings.images.selectedModelPath = images.installed.count == 1 ? images.installed[0].id : nil }
    }

    /// Asks the hubs for the tags of models that were downloaded before the app kept them. Each is asked about once.
    func learnMissingTags() {
        guard tagTask == nil else { return }
        let questions = TagLookup.questions(hubs: settings.repositories).filter { !answeredTags.contains($0) }
        guard !questions.isEmpty else { return }
        tagTask = Task {
            defer { tagTask = nil }
            var hasLearned = false
            var unreachable: Set<UUID> = []
            for question in questions where !unreachable.contains(question.hub.id) {
                do {
                    let answer = try await HuggingFaceRepository(config: question.hub).tag(ofModel: question.modelID)
                    answeredTags.insert(question)
                    switch answer {
                    case .tag(let task):
                        TagLookup.record(task, for: question)
                        hasLearned = true
                    case .untagged: TagLookup.record(nil, for: question)
                    case .refused: break
                    }
                } catch {
                    // A hub that cannot be reached is not asked about its other models. The next view to be shown tries again.
                    unreachable.insert(question.hub.id)
                }
            }
            if hasLearned { refreshLibrary() }
        }
    }

    // MARK: The window's views

    /// Turns the window to a view.
    func show(_ section: AppSection) {
        self.section = section
    }

    /// Brings a view up to date as it comes into sight.
    func prepare(_ section: AppSection) {
        switch section {
        case .chat:
            break
        case .images:
            refreshLibrary()
        case .workflows:
            refreshLibrary()
            learnMissingTags()
        case .automations:
            if automations.selectedID == nil { automations.selectedID = automations.automations.first?.id }
        case .models:
            refreshLibrary()
            learnMissingTags()
            // With nothing installed yet, open on the first place to get a model.
            if installed.isEmpty, images.installed.isEmpty, browserSource == .installed, let first = settings.repositories.first {
                browserSource = .repository(first.id)
            }
        case .imageModels:
            refreshLibrary()
            learnMissingTags()
            if images.installed.isEmpty, imageBrowserSource == .installed, let first = firstHub {
                imageBrowserSource = .repository(first.id)
            }
        }
    }

    /// The first hub that can be searched for models.
    var firstHub: RepositoryConfig? { settings.repositories.first { $0.kind == .huggingFace } }

    /// Turns Models to a hub's most downloaded models. The caller shows it.
    func showChatModelSearch() {
        browserTask = nil
        browserVisit += 1
        if let hub = firstHub { browserSource = .repository(hub.id) }
    }

    /// Turns Image Models to a hub's models for one purpose: `hubID`'s, or else the first hub's. The caller shows it.
    func showImageModelSearch(for purpose: ImageModelPurpose, onHub hubID: UUID? = nil) {
        imageBrowserPurpose = purpose
        imageBrowserVisit += 1
        if let id = hubID ?? firstHub?.id { imageBrowserSource = .repository(id) }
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

    /// Downloads the current llama.cpp build and makes it the engine. Not while one is at work, which it would cut off.
    /// Tests say what the current build is.
    func installEngine(latest: () async throws -> EngineInstaller.Release = { try await EngineInstaller.latestRelease() }) async {
        guard !engineInstall.isBusy, !isInUse(.chat), !isInUse(.jobs) else { return }
        engineInstall = .checking
        do {
            let release = try await latest()
            if let current = engineBinary, current.origin == .managed, current.version == release.version {
                engineInstall = .upToDate
                return
            }
            // Looked at again, since something may have started while GitHub was asked.
            guard !isInUse(.chat), !isInUse(.jobs) else { throw EngineInstallState.isInUse }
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
        // An answer in progress is left to finish. The next message loads the model.
        guard !isInUse(.chat) else { return }
        Task { try? await loadSelectedModel() }
    }

    /// Makes sure the selected model is the one loaded in the chat engine, and says where to reach it.
    ///
    /// `user` is who wants it, since a model that only they are using is theirs to replace. Throws `NoRoom` when something
    /// that is in use has to be waited for first.
    @discardableResult
    func loadSelectedModel(for user: EngineUser = .chat) async throws -> EngineEndpoint {
        while true {
            try Task.checkCancellation()
            guard let model = selectedModel, let binary = engineBinary else { throw EngineError("The model could not be loaded.") }
            let others = users(of: .chat).filter { $0 != user }
            if engine.loadedModelPath == model.id {
                if case .loading = engine.state {
                    try await waitWhileLoading(.chat)
                    if case .failed(let message) = engine.state { throw EngineError(message) }
                    // Loaded now, or whoever was loading it gave up and it is loaded again.
                    continue
                }
                // A model loaded under other settings is loaded again, which is how a change to them takes effect.
                // Not while a job is using it, though: that would cut the job off.
                let isCurrent = engine.contextSize == contextSize(for: model) && engine.loadOptions == settings.loading
                if isCurrent || !others.isEmpty, let endpoint = engine.endpoint {
                    if user == .chat { chatModelSince = chatModelSince ?? Date() }
                    return endpoint
                }
            } else if let holder = others.first {
                throw NoRoom(user: holder)
            }
            // One model is not kept loaded twice, so an idle copy in the second engine goes.
            if automations.engine.loadedModelPath == model.id, !isInUse(.jobs) {
                await automations.engine.stop()
                continue
            }
            guard try await hasRoom(for: estimate(model.spec).memoryBytes, in: .chat, as: user, unloading: [.image, .jobs]) else { continue }
            chatModelSince = user == .chat ? Date() : nil
            try await engine.start(binary: binary, model: model.url, contextSize: contextSize(for: model), options: settings.loading)
            if let endpoint = engine.endpoint { return endpoint }
        }
    }

    private func contextSize(for model: InstalledModel) -> Int {
        estimator.contextSize(for: model.spec, requested: settings.contextSize)
    }

    func unloadModel() {
        guard !isInUse(.chat) else { return }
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

    /// A conversation with nothing in it yet, for a message that comes from somewhere other than the window.
    /// What the window shows stays as it is.
    func emptyConversationID() -> UUID {
        if let empty = conversations.first(where: { $0.messages.isEmpty }) { return empty.id }
        let conversation = Conversation()
        conversations.insert(conversation, at: 0)
        return conversation.id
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
        if let conversationID = selectedConversationID { send(text, in: conversationID) }
    }

    /// Sends a message in a conversation, which need not be the one the window shows. Returns whether it was taken.
    @discardableResult
    func send(_ text: String, in conversationID: UUID) -> Bool {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, canSend, conversations.contains(where: { $0.id == conversationID }), let model = selectedModel else { return false }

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

        generationTask = Task {
            defer {
                generatingConversationID = nil
                jobBeforeChat = nil
                persist(conversationID)
            }
            var model = model
            let endpoint: EngineEndpoint
            do {
                endpoint = try await engineForChat()
            } catch {
                updateMessage(conversationID, replyID) { $0.error = Task.isCancelled ? "Stopped." : error.localizedDescription }
                return
            }
            // Another model may have been chosen while the message waited. The one that answers is the one named.
            if let loaded = installed.first(where: { $0.id == engine.loadedModelPath }), loaded.id != model.id {
                model = loaded
                updateMessage(conversationID, replyID) { $0.modelName = loaded.name }
            }
            jobBeforeChat = users(of: .chat).first { $0 != .chat }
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
                // A stream that is called off just ends.
                try Task.checkCancellation()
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
        return true
    }

    func stopGenerating() {
        generationTask?.cancel()
    }

    /// For app shutdown: keeps what there is of an answer that is being written, or waited for.
    func saveUnfinishedAnswer() {
        guard let conversationID = generatingConversationID else { return }
        update(conversationID) { conversation in
            guard let last = conversation.messages.indices.last, conversation.messages[last].content.isEmpty else { return }
            conversation.messages[last].error = "Stopped."
        }
        persist(conversationID)
    }

    /// The chat engine with the selected model in it, as soon as that can be had.
    private func engineForChat() async throws -> EngineEndpoint {
        while true {
            do { return try await loadSelectedModel() } catch let reason as NoRoom { try await wait(for: reason, as: .chat) }
        }
    }

    /// What the message being answered is waiting for, if anything. The engine answers one request at a time, so a message
    /// that comes in during a job with the same model has to wait as well.
    var chatWait: String? {
        if let reason = waiting[.chat] { return reason.waiting }
        guard let job = jobBeforeChat, chatEngineLoans.contains(job) else { return nil }
        return NoRoom(user: job).waiting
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
        if error is ChatClient.ContextOverflow || text.localizedCaseInsensitiveContains("context size") || text.localizedCaseInsensitiveContains("context length") {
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
        let name = (variant.spec.quantization.map { "\(model.name) · \($0.name)" } ?? variant.label)
            .replacingOccurrences(of: "-GGUF", with: "", options: .caseInsensitive)
        download(id: variant.id, bytes: variant.bytes, name: name, kind: "Chat model from \(repo.name)") {
            DownloadJob(variant: variant, model: model, repository: repo)
        }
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
        let kind = "Image model from \(repo.name)" + (parts.isEmpty ? "" : ", with the \(parts.count == 1 ? "part" : "\(parts.count) parts") it needs")
        download(id: variant.id, bytes: variant.bytes + parts.reduce(0) { $0 + $1.bytes }, name: variant.label, kind: kind) {
            DownloadJob(variant: variant, parts: parts, model: model, repository: repo)
        }
    }

    /// The model the add-ons page is about: the one it was opened for, or the one pictures are made with.
    var addOnModel: InstalledImageModel? {
        images.installed.first { $0.id == addOnModelPath } ?? selectedImageModel ?? images.installed.first
    }

    /// Turns Image Models to the page of what goes with a model. The caller shows it.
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
        download(id: variant.id, bytes: variant.bytes, name: record.name, kind: "Add-on for \(model.name)") {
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
            presentError("No hub to get the parts from", "Add a Hugging Face–compatible repository in Models, then try again.")
            return
        }
        download(id: Self.partsDownloadID(model), bytes: parts.reduce(0) { $0 + $1.bytes },
                 name: "Parts for \(model.name)", kind: parts.count == 1 ? "1 file that models of its kind share" : "\(parts.count) files that models of its kind share") {
            DownloadJob(parts: parts, repository: repo)
        }
    }

    /// The download that fetches a helper's files for models of one family.
    static func helperDownloadID(_ helper: ImageHelper, family: ImageFamily) -> String { "image-helper:\(helper.rawValue):\(family.rawValue)" }

    /// Fetches the files that let models of a family keep a picture's look or follow a pose, from the first hub.
    func downloadHelper(_ helper: ImageHelper, for family: ImageFamily) {
        let parts = helper.missingParts(for: family)
        guard !parts.isEmpty else { return refreshLibrary() }
        guard let repo = settings.repositories.first(where: { $0.kind == .huggingFace }) else {
            presentError("No hub to get the files from", "Add a Hugging Face–compatible repository in Models, then try again.")
            return
        }
        download(id: Self.helperDownloadID(helper, family: family), bytes: parts.reduce(0) { $0 + $1.bytes },
                 name: "\(helper.label) files for \(family.label) models", kind: "Lets them \(helper.ability)") {
            DownloadJob(parts: parts, repository: repo)
        }
    }

    /// Starts a download, or picks up one that failed, and keeps `downloads` in step with it.
    private func download(id: String, bytes: Int64, name: String, kind: String, makeJob: @escaping () -> DownloadJob) {
        if case .downloading = downloads[id]?.status { return }
        downloadRestarts[id] = { AppState.shared.download(id: id, bytes: bytes, name: name, kind: kind, makeJob: makeJob) }
        let started = downloads[id]?.started ?? Date()
        freeDiskBytes = AppPaths.freeDiskBytes()
        if let free = freeDiskBytes, free < bytes + (Int64(1) << 30) {
            downloads[id] = DownloadState(
                status: .failed("Not enough disk space: this needs \(ByteFormat.gigabytes(bytes)) and \(ByteFormat.gigabytes(free)) is free."),
                total: bytes, name: name, kind: kind, started: started)
            return
        }
        let job = downloadJobs[id] ?? makeJob()
        downloadJobs[id] = job
        downloads[id] = DownloadState(written: job.completedBytes, total: bytes, name: name, kind: kind, started: started)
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
                    state.downloadRestarts[id] = nil
                    state.finishedDownloads.removeAll { $0.id == id }
                    state.finishedDownloads.insert(FinishedDownload(id: id, name: name, kind: kind, bytes: bytes), at: 0)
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
        downloadRestarts[variantID] = nil
        downloads[variantID] = nil
    }

    /// Tries a download that failed again, from where it stopped, wherever in the app it was started.
    func retryDownload(_ id: String) {
        downloadRestarts[id]?()
    }

    /// The downloads that are under way or have failed, in the order they were asked for.
    var downloadList: [(id: String, state: DownloadState)] {
        downloads.map { (id: $0.key, state: $0.value) }.sorted { ($0.state.started, $0.id) < ($1.state.started, $1.id) }
    }

    /// How many downloads are under way, with the engines that are being fetched.
    var runningDownloads: Int {
        var count = downloads.values.count { $0.isRunning }
        if case .downloading = engineInstall { count += 1 }
        if case .downloading = images.engineInstall { count += 1 }
        return count
    }

    /// How many downloads stopped with a problem and wait to be tried again.
    var failedDownloads: Int { downloads.values.count { !$0.isRunning } }

    // MARK: In the background

    /// Whether something is being made, written or fetched, for the menu bar item to show.
    var isBusyInBackground: Bool {
        automations.working != nil || generatingConversationID != nil || images.isWorking
            || workflows.runs.contains { $0.status == .running } || runningDownloads > 0
    }

    /// What the app is doing, a line for each thing, for the menu bar item's menu while there is no window to show it.
    var backgroundStatus: [String] {
        var lines: [String] = []
        switch phone.status {
        case .on: lines.append("Phones can connect")
        case .failed: lines.append("The page for phones could not be turned on")
        case .starting: lines.append("Turning on the page for phones…")
        case .off: break
        }
        if generatingConversationID != nil { lines.append("Writing an answer…") }
        if let job = images.nextJob ?? images.job { lines.append("Making a \(job.request.isClip ? "clip" : "picture")…") }
        if workflows.runs.contains(where: { $0.status == .running }) { lines.append("Running a workflow…") }
        let fetching = runningDownloads
        if fetching > 0 { lines.append(fetching == 1 ? "1 download under way" : "\(fetching) downloads under way") }
        if failedDownloads > 0 { lines.append(failedDownloads == 1 ? "1 download stopped" : "\(failedDownloads) downloads stopped") }
        return lines.isEmpty ? ["Nothing is being made"] : lines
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
