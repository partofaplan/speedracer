import AppKit
import Foundation
import ImageIO
import Network
import Observation
import SpeedRacerCore

/// Lets a phone on the same network chat and make pictures, through a web page this Mac serves.
///
/// The page is another view of the app, like the window: the same conversations, the same gallery,
/// the same chosen models. Everything runs on this Mac. Off until it is turned on in Settings.
@MainActor
@Observable
final class PhoneAccess {
    enum Status: Equatable {
        case off
        case starting
        case on(port: Int)
        case failed(String)
    }

    /// Whether a device on the network can get through to the page.
    enum Reach: Equatable {
        case unknown
        case checking
        case open
        /// The page is on, but a request to this Mac's network number is not answered: the Mac's firewall drops it.
        case blocked
    }

    private(set) var status: Status = .off
    private(set) var reach: Reach = .unknown

    @ObservationIgnored private var server: WebServer?
    /// Goes up each time the server is started or stopped, so that a start that was overtaken changes nothing.
    @ObservationIgnored private var round = 0
    @ObservationIgnored private var awake: NSObjectProtocol?
    /// The pictures of the gallery at the size of the page's grid.
    @ObservationIgnored let smallPictures = NSCache<NSString, NSData>()
    /// What became of the last prompt the page asked to have rewritten: the request's number, with the prompt, or with why
    /// there is none, or alone when it was stopped.
    @ObservationIgnored var lastRewrite: [String: Any]?
    /// What the page is shown of the models on hubs, and what it may have downloaded from them.
    @ObservationIgnored let models = PhoneModelShelf()

    /// The cookie a phone keeps the key in.
    static let cookie = "speedracer_key"

    // MARK: Turning on and off

    /// For app launch.
    func activate() {
        let app = AppState.shared
        if app.settings.phone.isOn, app.settings.phone.key.isEmpty { app.settings.phone.key = WebKey.make() }
        apply(app.settings.phone)
    }

    /// For app shutdown.
    func shutDown() {
        apply(PhoneSettings())
    }

    /// Brings the server in step with the settings.
    func apply(_ settings: PhoneSettings) {
        stayAwake(settings.isOn && settings.keepsAwake)
        guard settings.isOn else {
            round += 1
            server?.stop()
            server = nil
            status = .off
            reach = .unknown
            return
        }
        if case .on(let port) = status, port == settings.port { return }
        if case .starting = status { return restart(settings) }
        restart(settings)
    }

    private func restart(_ settings: PhoneSettings) {
        round += 1
        let round = round
        server?.stop()
        guard PhoneSettings.portRange.contains(settings.port) else {
            server = nil
            status = .failed("Choose a port from \(PhoneSettings.portRange.lowerBound) to \(PhoneSettings.portRange.upperBound).")
            return
        }
        let server = WebServer { request in await AppState.shared.phone.answer(request) }
        self.server = server
        status = .starting
        reach = .unknown
        Task {
            do {
                let port = try await server.start(port: UInt16(settings.port))
                guard round == self.round else { return server.stop() }
                status = .on(port: Int(port))
                checkReach()
            } catch {
                guard round == self.round else { return }
                self.server = nil
                status = .failed(Self.reason(for: error, port: settings.port))
            }
        }
    }

    private static func reason(for error: Error, port: Int) -> String {
        if case .posix(let code) = error as? NWError, code == .EADDRINUSE {
            return "Port \(port) is in use by another program. Choose another port."
        }
        return "The page could not be opened on port \(port): \(error.localizedDescription)"
    }

    /// How long the page is given to answer at this Mac's own number.
    static let reachPatience: TimeInterval = 4

    /// Finds out whether a phone can get through, by asking for the page at this Mac's number on the network.
    ///
    /// The Mac's firewall lets a request to `127.0.0.1` through and drops one to that number without a word,
    /// as it would a phone's, so a request that is never answered means it is in the way.
    func checkReach() {
        guard case .on(let port) = status, reach != .checking, let number = LocalAddresses.numbers.first,
              let url = URL(string: "http://\(number):\(port)/app.css") else { return }
        reach = .checking
        let round = round
        Task {
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.reachPatience)
            var found = Reach.unknown
            do {
                let (_, response) = try await URLSession(configuration: .ephemeral).data(for: request)
                if (response as? HTTPURLResponse)?.statusCode == 200 { found = .open }
            } catch {
                if (error as? URLError)?.code == .timedOut { found = .blocked }
            }
            if round == self.round { reach = found }
        }
    }

    /// For tests and previews: shows the page as within reach or not, without asking.
    func show(reach: Reach) {
        self.reach = reach
    }

    private func stayAwake(_ isWanted: Bool) {
        if isWanted, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "A phone may use SpeedRacer")
        } else if !isWanted, let activity = awake {
            ProcessInfo.processInfo.endActivity(activity)
            awake = nil
        }
    }

    // MARK: Requests

    /// Answers one request from a phone.
    func answer(_ request: WebRequest) async -> WebResponse {
        let app = AppState.shared
        let key = app.settings.phone.key
        // The page's own files hold nothing of the user's.
        switch (request.method, request.path) {
        case ("GET", "/app.css"): return .text(PhonePage.css, type: "text/css")
        case ("GET", "/app.js"): return .text(PhonePage.script, type: "text/javascript")
        default: break
        }
        let isLetIn = WebKey.matches(request.cookie(Self.cookie), key)
        if request.method == "GET", request.path == "/" {
            if let offered = request.query["key"] {
                guard WebKey.matches(offered, key) else { return .page(PhonePage.locked, status: 401) }
                // The key goes into a cookie that scripts cannot read and other sites cannot send, and out of the address.
                var response = WebResponse.page(PhonePage.welcome)
                response.headers["Set-Cookie"] = "\(Self.cookie)=\(key); Max-Age=31536000; Path=/; HttpOnly; SameSite=Strict"
                return response
            }
            return isLetIn ? .page(PhonePage.html) : .page(PhonePage.locked, status: 401)
        }
        guard isLetIn else { return .problem(401, "This phone is not connected. Scan the code in SpeedRacer's settings again.") }
        // Only the page itself can add this to a request, so another site cannot have the browser act for it.
        if request.method != "GET", request.headers["x-speedracer"] == nil { return .problem(403, "That request did not come from the page.") }

        let fields = request.fields
        switch (request.method, request.path) {
        case ("GET", "/api/state"): return .json(state())
        case ("POST", "/api/chats/new"): return .json(["id": app.emptyConversationID().uuidString])
        case ("GET", "/api/chat"): return chat(request)
        case ("GET", "/api/chat/tail"): return await tail(request)
        case ("POST", "/api/chat/send"): return send(fields)
        case ("POST", "/api/chat/stop"):
            app.stopGenerating()
            return .json(["ok": true])
        case ("POST", "/api/chat/model"):
            guard let model = app.chatModels.first(where: { $0.id == fields["id"] as? String }) else { return .problem(404, "That model is no longer on the Mac.") }
            app.select(model)
            return .json(["ok": true])
        default: break
        }
        if request.path.hasPrefix("/api/models") { return await models.answer(request) }
        return await pictureAnswer(request)
    }

    // MARK: Chat

    /// What the page needs to draw its frame: the models, the conversations, and whether an answer is being written.
    private func state() -> [String: Any] {
        let app = AppState.shared
        var problem: String?
        if app.engineBinary == nil {
            problem = "The chat engine is not installed yet. Open SpeedRacer on the Mac to install it."
        } else if app.chatModels.isEmpty {
            problem = "There is no chat model on the Mac yet. Download one in SpeedRacer under Models."
        } else if app.selectedModel == nil {
            problem = "Choose a model above."
        }
        return [
            "mac": LocalAddresses.computerName ?? "your Mac",
            "models": app.chatModels.map { ["id": $0.id, "name": $0.name] },
            "model": app.selectedModel?.id ?? NSNull(),
            "problem": problem ?? NSNull(),
            "generating": app.generatingConversationID?.uuidString ?? NSNull(),
            "chats": app.conversations.filter { !$0.messages.isEmpty }.map { conversation -> [String: Any] in
                ["id": conversation.id.uuidString, "title": conversation.title, "count": conversation.messages.count,
                 "updated": Int(conversation.updatedAt.timeIntervalSince1970 * 1000)]
            },
        ]
    }

    private func conversation(_ text: String?) -> Conversation? {
        guard let id = text.flatMap(UUID.init(uuidString:)) else { return nil }
        return AppState.shared.conversations.first { $0.id == id }
    }

    private static let noChat = WebResponse.problem(404, "That chat is no longer on the Mac.")

    private func message(_ message: ChatMessage) -> [String: Any] {
        [
            "id": message.id.uuidString, "role": message.role.rawValue, "content": message.content,
            "reasoning": message.reasoning ?? "", "error": message.error ?? NSNull(), "model": message.modelName ?? NSNull(),
            "speed": message.tokensPerSecond ?? NSNull(), "cutOff": message.wasCutOff ?? false,
            // How much of each the phone has once it has this, for asking for the rest later.
            "bytes": message.content.utf8.count, "reasoningBytes": (message.reasoning ?? "").utf8.count,
        ]
    }

    /// What an answer that is on its way is waiting for, if anything.
    private var chatStatus: String? {
        let app = AppState.shared
        if let wait = app.chatWait { return wait }
        if case .loading = app.engine.state { return "Loading the model…" }
        return nil
    }

    private func chat(_ request: WebRequest) -> WebResponse {
        guard let conversation = conversation(request.query["id"]) else { return Self.noChat }
        let isGenerating = AppState.shared.generatingConversationID == conversation.id
        return .json([
            "id": conversation.id.uuidString, "title": conversation.title, "generating": isGenerating,
            "status": (isGenerating ? chatStatus : nil) ?? NSNull(), "messages": conversation.messages.map(message),
        ])
    }

    /// How long a phone is kept waiting for more of an answer before it is told there is none yet.
    static let tailPatience: TimeInterval = 2

    /// What has been added to a conversation's last message since the phone last asked, as soon as there is something.
    ///
    /// The phone says how many bytes of the answer and of the reasoning it has. An answer only ever grows, so the rest is all it needs.
    private func tail(_ request: WebRequest) async -> WebResponse {
        let app = AppState.shared
        let followed = request.query["message"]
        let hasContent = max(0, Int(request.query["content"] ?? "") ?? 0), hasReasoning = max(0, Int(request.query["reasoning"] ?? "") ?? 0)
        let deadline = Date().addingTimeInterval(Self.tailPatience)
        while true {
            guard let conversation = conversation(request.query["id"]), let last = conversation.messages.last else { return Self.noChat }
            let isGenerating = app.generatingConversationID == conversation.id
            let content = last.content.utf8, reasoning = (last.reasoning ?? "").utf8
            let isFollowed = last.id.uuidString == followed && hasContent <= content.count && hasReasoning <= reasoning.count
            let hasNews = !isFollowed || content.count > hasContent || reasoning.count > hasReasoning || !isGenerating
            if hasNews || Date() >= deadline {
                var answer = message(last)
                // Pieces end where a character ends, so cutting between two of them never splits one.
                answer["content"] = String(decoding: content.dropFirst(isFollowed ? hasContent : 0), as: UTF8.self)
                answer["reasoning"] = String(decoding: reasoning.dropFirst(isFollowed ? hasReasoning : 0), as: UTF8.self)
                answer["fresh"] = !isFollowed
                answer["generating"] = isGenerating
                answer["status"] = (isGenerating ? chatStatus : nil) ?? NSNull()
                answer["count"] = conversation.messages.count
                return .json(answer)
            }
            try? await Task.sleep(for: .milliseconds(60))
        }
    }

    private func send(_ fields: [String: Any]) -> WebResponse {
        let app = AppState.shared
        guard let conversation = conversation(fields["id"] as? String) else { return Self.noChat }
        let text = (fields["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .problem(400, "Write a message first.") }
        guard app.generatingConversationID == nil else { return .problem(409, "The model is writing another answer. Send this when it has finished.") }
        guard app.send(text, in: conversation.id) else { return .problem(409, "The Mac has no model ready to answer.") }
        return .json(["ok": true])
    }
}
