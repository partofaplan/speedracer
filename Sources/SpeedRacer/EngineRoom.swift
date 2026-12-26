import Foundation
import SpeedRacerCore

// How the three engines share this Mac's memory.
//
// Whether there is room for a model is decided in one place, here. A model that is loaded but idle gives way.
// One that is in use never does: whatever wants its room waits, holding nothing while it does, so that two can
// never wait for each other. What a person asked for goes before a workflow's next step, and both go before the
// next automation in the queue.
//
// Everything here runs on the main actor, and a decision only holds until the next `await`. So each of these
// functions looks again from the start after every wait, and starts an engine in the same turn as it found room.

/// Who is using an engine.
enum EngineUser: Hashable {
    /// `picture` is one asked for in the Images window. A picture for a workflow is the workflow's.
    /// `prompt` is a picture's prompt that the chat model is asked to rewrite there.
    case chat, prompt, picture, workflow, automation

    var activity: String {
        switch self {
        case .chat: return "a chat answer is being written"
        case .prompt: return "a picture's prompt is being rewritten"
        case .picture: return "a picture is being made"
        case .workflow: return "a workflow is running"
        case .automation: return "an automation is running"
        }
    }
}

/// Thrown when a model cannot be loaded before someone else is done.
struct NoRoom: Error, Equatable {
    /// Who that is. `nil` when it is a model that sits idle but is not the asker's to unload.
    var user: EngineUser?

    /// What to show in the meantime.
    var waiting: String { "Waiting: " + (user?.activity ?? "another model is loaded") }
}

extension AppState {
    /// The places a model can be loaded in.
    enum Seat: CaseIterable {
        /// The chat engine. Automations and workflows share it when it holds their model.
        case chat
        /// The second text engine, for automations and workflows that use another model.
        case jobs
        case image
    }

    /// Room that is being made in a seat for a model that is about to be loaded there.
    struct Claim {
        var user: EngineUser
        var bytes: Int64
    }

    enum Room: Equatable {
        case free
        /// There is room once this idle model has been unloaded, or one more after it.
        case after(Seat)
        case none(NoRoom)
    }

    func server(_ seat: Seat) -> EngineServer {
        switch seat {
        case .chat: return engine
        case .jobs: return automations.engine
        case .image: return images.engine
        }
    }

    /// Who is using the model in a seat, or is about to load one there. Empty when the seat is idle.
    func users(of seat: Seat) -> [EngineUser] {
        var users: [EngineUser] = []
        switch seat {
        case .chat:
            if generatingConversationID != nil, waiting[.chat] == nil { users = [.chat] }
            users += [.prompt, .workflow, .automation].filter(chatEngineLoans.contains)
        case .jobs:
            if let user = automations.engineUser { users = [user] }
        case .image:
            if let job = images.job {
                if job.workflowName != nil { users = [.workflow] } else if waiting[.picture] == nil { users = [.picture] }
            }
        }
        if let claim = claims[seat], !users.contains(claim.user) { users.append(claim.user) }
        return users
    }

    func isInUse(_ seat: Seat) -> Bool { !users(of: seat).isEmpty }

    /// Memory the model in a seat takes, counted from the moment that room is made for it.
    func heldBytes(_ seat: Seat) -> Int64 {
        max(loadedBytes(seat), claims[seat]?.bytes ?? 0)
    }

    private func loadedBytes(_ seat: Seat) -> Int64 {
        if seat == .image { return images.heldBytes }
        let server = server(seat)
        guard let path = server.loadedModelPath, let model = installed.first(where: { $0.id == path }) else { return 0 }
        return estimator.estimate(model.spec, requestedContext: server.contextSize).memoryBytes
    }

    /// Whether a model of `bytes` can go into a seat now, taking the place of what is there.
    ///
    /// `idle` lists the other seats whose models may be unloaded for it, in the order they should go. Nothing is unloaded
    /// for a model that would not fit even then.
    func room(for bytes: Int64, in seat: Seat, unloading idle: [Seat]) -> Room {
        // A model that has the memory to itself is let try, whatever its size.
        func fits(beside seats: [Seat]) -> Bool { seats.isEmpty || seats.reduce(bytes) { $0 + heldBytes($1) } <= hardware.modelBudgetBytes }
        let others = Seat.allCases.filter { $0 != seat && heldBytes($0) > 0 }
        if fits(beside: others) { return .free }

        let staying = others.filter { isInUse($0) || !idle.contains($0) }
        guard fits(beside: staying) else {
            // Named is whoever has to be done first. When that is more than one, it is one of them.
            let busy = staying.filter(isInUse)
            let first = busy.first { seat in fits(beside: staying.filter { $0 != seat }) } ?? busy.first
            return .none(NoRoom(user: first.flatMap { users(of: $0).first }))
        }
        guard let next = idle.first(where: { others.contains($0) && !staying.contains($0) }) else { return .free }
        return .after(next)
    }

    /// Whether there is room for a model of `bytes` in a seat at this moment.
    ///
    /// When an idle model is in the way, it is unloaded first and the answer is no: something else may have changed by then,
    /// so the caller looks again from the start. Until it does, the room is kept for `user`. After a yes, the engine has to
    /// be started without waiting for anything else. Throws `NoRoom` when something in use is in the way.
    func hasRoom(for bytes: Int64, in seat: Seat, as user: EngineUser, unloading idle: [Seat]) async throws -> Bool {
        switch room(for: bytes, in: seat, unloading: idle) {
        case .free: return true
        case .none(let reason): throw reason
        case .after(let next):
            claims[seat] = Claim(user: user, bytes: bytes)
            defer { claims[seat] = nil }
            await server(next).stop()
            return false
        }
    }

    // MARK: Waiting

    /// Who a job lets go first: a person who waits goes before a workflow's next step, and either before the next automation
    /// in the queue. A prompt that waits to be rewritten goes before the picture it is for. Whom they wait for makes no difference. When two are in the way, one of them would otherwise go on with
    /// its next while the other is waited for, and so on in turns.
    func isAhead(of user: EngineUser) -> EngineUser? {
        [.chat, .prompt, .picture, .workflow].prefix { $0 != user }.first { waiting[$0] != nil }
    }

    /// Lets a moment pass before the next look, and says what for. The one who waits must have given back everything.
    func wait(for reason: NoRoom, as user: EngineUser, stage: (String) -> Void = { _ in }) async throws {
        waiting[user] = reason
        defer { waiting[user] = nil }
        stage(reason.waiting)
        try await Task.sleep(for: .milliseconds(300))
    }

    /// Waits for an engine that is loading its model, whoever asked for it. Throws when the waiting task is cancelled.
    func waitWhileLoading(_ seat: Seat) async throws {
        while case .loading = server(seat).state { try await Task.sleep(for: .milliseconds(150)) }
    }

    // MARK: Lending a text engine

    /// A text engine with a model in it, held by a job until it is given back.
    struct TextLoan {
        fileprivate var seat: Seat
        fileprivate var user: EngineUser
        var endpoint: EngineEndpoint
        var contextTokens: Int
    }

    /// Whether an automation that has been in line since `date` has to leave the chat engine's model alone, however idle it is.
    ///
    /// It does when that is the chosen one, loaded for a chat before then. One that a job loaded, or that was left behind
    /// when another was chosen, is like any other idle model. So is one that a chat loaded while the automation was in line:
    /// a message that comes in between goes first, and the queue goes on after it.
    private func isKeptForChat(from date: Date) -> Bool {
        guard engine.loadedModelPath != nil, engine.loadedModelPath == settings.selectedModelPath, let chatModelSince else { return false }
        return chatModelSince <= date
    }

    /// Makes sure a text model is loaded somewhere, and holds the engine it is in until `giveBack`.
    ///
    /// The model goes where it does the most good: in the chat engine when that holds it already, or when it is the one
    /// chosen for chat, so that a chat started later finds it loaded; in the second engine otherwise.
    ///
    /// `tokens` is how much context the job needs, when it needs more than usual, and `stage` is told what is going on.
    ///
    /// A job waits for whatever is in use. An automation leaves an idle chat's model loaded, though, and since that can
    /// stay for hours, it gives up when that is in its way. `inLineSince` is when it was set off.
    func borrowTextEngine(for model: InstalledModel, as user: EngineUser, tokens: Int = 0, inLineSince: Date = Date(),
                          stage: (String) -> Void) async throws -> TextLoan {
        let context = estimator.contextSize(for: model.spec, requested: max(AutomationCenter.contextSize, tokens))
        // A model that cannot have as much context as the job would like is used with what it can have.
        let tokens = min(tokens, context)

        while true {
            try Task.checkCancellation()
            guard let binary = engineBinary else { throw EngineError("The engine is not installed.") }
            if let first = isAhead(of: user) {
                try await wait(for: NoRoom(user: first), as: user, stage: stage)
                continue
            }

            if engine.loadedModelPath == model.id {
                guard engine.contextSize >= tokens else {
                    // One model is not kept loaded twice, so this one goes before it is loaded again with more context.
                    if let holder = users(of: .chat).first {
                        try await wait(for: NoRoom(user: holder), as: user, stage: stage)
                    } else {
                        await engine.stop()
                    }
                    continue
                }
                chatEngineLoans.insert(user)
                do {
                    if case .loading = engine.state { stage("Loading \(model.name)") }
                    try await waitWhileLoading(.chat)
                } catch {
                    chatEngineLoans.remove(user)
                    throw error
                }
                if engine.loadedModelPath == model.id, let endpoint = engine.endpoint {
                    return TextLoan(seat: .chat, user: user, endpoint: endpoint, contextTokens: engine.contextSize)
                }
                chatEngineLoans.remove(user)
                if case .failed(let message) = engine.state { throw EngineError(message) }
                // Whoever was loading it gave up, and it is loaded again.
                continue
            }

            // A model that is still in the chat engine from before another was chosen makes way for that one.
            if model.id == settings.selectedModelPath, automations.engine.loadedModelPath != model.id, engine.loadedModelPath == nil || !isInUse(.chat),
               estimator.contextSize(for: model.spec, requested: settings.contextSize) >= tokens {
                stage("Loading \(model.name)")
                chatEngineLoans.insert(user)
                do {
                    let endpoint = try await loadSelectedModel(for: user)
                    if engine.loadedModelPath == model.id {
                        return TextLoan(seat: .chat, user: user, endpoint: endpoint, contextTokens: engine.contextSize)
                    }
                    // Another model was chosen for chat in the meantime.
                    chatEngineLoans.remove(user)
                } catch {
                    chatEngineLoans.remove(user)
                    guard let reason = error as? NoRoom else { throw error }
                    try await wait(for: reason, as: user, stage: stage)
                }
                continue
            }

            // The second engine, which one job has at a time.
            if let holder = automations.engineUser {
                try await wait(for: NoRoom(user: holder), as: user, stage: stage)
                continue
            }
            let need = estimator.estimate(model.spec, requestedContext: context)
            guard need.fits else {
                throw EngineError("\(model.name) is too large for this Mac\(context > AutomationCenter.contextSize ? " with the context this step needs" : "").")
            }
            automations.engineUser = user
            if automations.engine.loadedModelPath == model.id, automations.engine.contextSize >= tokens, let endpoint = automations.engine.endpoint {
                return TextLoan(seat: .jobs, user: user, endpoint: endpoint, contextTokens: automations.engine.contextSize)
            }
            let leavesChatModel = user == .automation && isKeptForChat(from: inLineSince)
            do {
                guard try await hasRoom(for: need.memoryBytes, in: .jobs, as: user, unloading: leavesChatModel ? [.image] : [.image, .chat]) else {
                    automations.engineUser = nil
                    continue
                }
                stage("Loading \(model.name)")
                try await automations.engine.start(binary: binary, model: model.url, contextSize: context, options: settings.loading)
                guard let endpoint = automations.engine.endpoint else { throw EngineError("\(model.name) could not be loaded.") }
                return TextLoan(seat: .jobs, user: user, endpoint: endpoint, contextTokens: context)
            } catch {
                automations.engineUser = nil
                guard let reason = error as? NoRoom else { throw error }
                if leavesChatModel, heldBytes(.chat) + need.memoryBytes > hardware.modelBudgetBytes {
                    let chat = installed.first { $0.id == engine.loadedModelPath }?.name ?? "another model"
                    throw EngineError("Not enough memory to load \(model.name) while \(chat) is loaded for chat. "
                        + "Use the same model for this automation, or unload the chat model.")
                }
                try await wait(for: reason, as: user, stage: stage)
            }
        }
    }

    /// Lets go of an engine. Its model stays loaded for a while, in case it is wanted again.
    func giveBack(_ loan: TextLoan) {
        if loan.seat == .chat { chatEngineLoans.remove(loan.user) } else { automations.engineUser = nil }
        automations.scheduleIdleUnload()
    }
}
