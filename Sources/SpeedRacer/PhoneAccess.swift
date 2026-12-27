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
    @ObservationIgnored private let smallPictures = NSCache<NSString, NSData>()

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
        case ("GET", "/api/pictures"): return .json(pictures())
        case ("POST", "/api/pictures/make"): return make(fields)
        case ("POST", "/api/pictures/stop"):
            app.images.cancel()
            return .json(["ok": true])
        case ("POST", "/api/pictures/model"):
            guard let model = app.images.installed.first(where: { $0.id == fields["id"] as? String }) else { return .problem(404, "That model is no longer on the Mac.") }
            app.images.select(model)
            return .json(["ok": true])
        case ("POST", "/api/pictures/shape"):
            guard let shape = (fields["shape"] as? String).flatMap(ImageShape.init(rawValue:)) else { return .problem(400, "There is no such shape.") }
            app.settings.images.shape = shape
            return .json(["ok": true])
        case ("POST", "/api/pictures/length"):
            guard let seconds = fields["seconds"] as? Int, ClipLength.choices.contains(seconds) else { return .problem(400, "There is no such length.") }
            app.settings.images.clipSeconds = seconds
            return .json(["ok": true])
        case ("POST", "/api/pictures/start"):
            guard let text = fields["id"] as? String else {
                app.images.clearStartingPoint()
                return .json(["ok": true])
            }
            guard let picture = picture(text) else { return .problem(404, "That picture is no longer in the gallery.") }
            app.images.startFrom(picture)
            return .json(["ok": true])
        case ("POST", "/api/pictures/add"): return await add(request)
        case ("POST", "/api/pictures/use"):
            guard let way = (fields["way"] as? String).flatMap(ImageCenter.StartingWay.init(rawValue:)), let model = app.selectedImageModel,
                  app.images.startingWays(for: model).contains(way) else { return .problem(400, "The picture cannot be used that way with this model.") }
            app.images.setStartingWay(way)
            return .json(["ok": true])
        case ("POST", "/api/pictures/rewrite"): return rewrite(fields)
        case ("POST", "/api/pictures/rewrite/stop"):
            app.images.cancelRewrite()
            return .json(["ok": true])
        case ("GET", "/picture"): return pictureFile(request)
        case ("GET", "/clip"):
            guard let clip = picture(request.query["id"])?.clipURL else { return .problem(404, "That clip is no longer in the gallery.") }
            return WebResponse.keptFile(clip, type: "video/mp4", range: request.headers["range"]) ?? .problem(404, "That clip could not be read.")
        case ("GET", "/picture/preview"):
            guard let preview = (app.images.nextJob ?? app.images.job)?.preview else { return .problem(404, "There is no picture on its way.") }
            return WebResponse(type: "image/png", body: preview)
        default:
            return .problem(404, "There is nothing at that address.")
        }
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

    // MARK: Pictures

    private func picture(_ text: String?) -> GeneratedImage? {
        guard let id = text.flatMap(UUID.init(uuidString:)) else { return nil }
        return AppState.shared.images.pictures.first { $0.id == id }
    }

    /// What became of the last prompt the page asked to have rewritten: the request's number, with the prompt, or with why
    /// there is none, or alone when it was stopped.
    @ObservationIgnored private var lastRewrite: [String: Any]?

    /// The most pictures of the gallery the page is told of, newest first.
    static let galleryLimit = 90

    /// Why a picture cannot be asked for right now. `nil` when one can.
    private func pictureProblem() -> String? {
        let app = AppState.shared, images = app.images
        if images.engineBinary == nil { return "The image engine is not installed yet. Install it on the Mac in Settings → Images." }
        if images.installed.isEmpty { return "There is no image model on the Mac yet. Download one in SpeedRacer under Models." }
        guard let model = app.selectedImageModel else { return "Choose a model above." }
        if !model.isReady { return "\(model.name) needs shared parts that are not on the Mac. Get them in SpeedRacer under Models." }
        if images.lacksStartingPicture(model) { return "\(model.name) changes a picture. Add a photo, or open a picture below and choose Start From This." }
        return nil
    }

    private func pictures() -> [String: Any] {
        let app = AppState.shared, images = app.images
        let model = app.selectedImageModel
        var job: Any = NSNull()
        if let current = images.nextJob ?? images.job {
            let isWaiting = images.nextJob != nil
            job = [
                "prompt": current.request.prompt, "model": current.modelName,
                "label": app.waiting[.picture]?.waiting ?? (isWaiting ? "Waiting: a workflow is running" : current.progress.label),
                "fraction": (isWaiting ? nil : current.progress.fraction) ?? NSNull(),
                // Changes with each new look at the picture, so the page knows when to fetch it again.
                "preview": (isWaiting ? nil : current.preview.map { "\($0.count)-\(current.progress.label.hashValue)" }) ?? NSNull(),
                "workflow": current.workflowName ?? NSNull(),
                // Which of several pictures it is, when more than one is made at a time.
                "part": current.part?.label ?? NSNull(),
            ] as [String: Any]
        }
        var start: Any = NSNull()
        if let model, let basis = images.basis(for: model) {
            let isClip = picture(basis.pictureID.uuidString)?.isClip == true
            let what = isClip ? "this clip's last frame" : "this picture"
            // A model that is shown the picture through its likeness files keeps its look, less exactly than one made for editing.
            let keepsLook = basis.use == .keep && !model.spec.family.keepsPersonAndScene
            var use: String, note: String?
            if let editor = images.editor(for: model) {
                use = "\(editor.name) changes \(what), then \(model.name) draws over the result"
                note = "Say what should be different. Two models take turns, so this takes longer."
            } else {
                switch (basis.use, isClip) {
                case (.begin, true): use = "The clip carries on from the end of this one"
                case (.begin, false): use = "The clip begins with this picture"
                case (.keep, _): use = keepsLook ? "Keeps the look of \(what)" : "Keeps the person and scene of \(what)"
                case (.redraw, _): use = "Draws over \(what)"
                }
                if keepsLook {
                    note = "Describe the whole new picture. The person, the clothes and the place come out alike, not identical."
                } else if basis.use == .redraw, !images.canKeep(model), ImageHelper.likeness.isOffered(for: model.spec.family) {
                    note = "To keep the picture's look with \(model.name), get its likeness files in SpeedRacer on the Mac, above the prompt in Images."
                }
            }
            start = [
                "id": basis.pictureID.uuidString, "use": use, "note": note ?? NSNull(),
                "ways": images.startingWays(for: model).map { ["id": $0.rawValue, "label": $0.label] },
                "way": images.startingWay(for: model)?.rawValue ?? NSNull(),
            ] as [String: Any]
        } else if let point = images.startingPicture {
            start = ["id": point.id.uuidString, "use": point.isClip ? "Starts from this clip's last frame" : "Starts from this picture"]
        }
        let makesClips = model?.spec.family.makesVideo == true
        return [
            "models": images.installed.map { ["id": $0.id, "name": $0.name] },
            "model": model?.id ?? NSNull(),
            "shapes": ImageShape.allCases.map { ["id": $0.rawValue, "label": $0.label] },
            "shape": (model.flatMap { images.lockedShape(for: $0) } ?? app.settings.images.shape).rawValue,
            "shapeLocked": model.flatMap { images.lockedShape(for: $0) } != nil,
            "makesClips": makesClips,
            "lengths": ClipLength.choices.map { ["id": $0, "label": ClipLength.label(seconds: $0)] as [String: Any] },
            "length": app.settings.images.clipSeconds,
            "problem": pictureProblem() ?? NSNull(),
            "canMake": images.canGenerate,
            // The chat model that can rewrite the prompt for the image model, when both are chosen, and whether it is at it.
            "writer": (model == nil ? nil : app.selectedModel?.name) ?? NSNull(),
            "canRewrite": images.canRewrite,
            "rewriting": images.rewrite?.stage ?? NSNull(),
            // The last prompt that the page asked to have rewritten, by the number its request was given.
            "rewrite": lastRewrite ?? NSNull(),
            "error": images.lastError ?? NSNull(),
            "job": job,
            "start": start,
            "total": images.pictures.count,
            "pictures": images.pictures.prefix(Self.galleryLimit).map { picture -> [String: Any] in
                ["id": picture.id.uuidString, "prompt": picture.title, "model": picture.modelName,
                 // One of the user's own, which has no prompt to use again.
                 "added": picture.isAdded,
                 "seconds": picture.seconds ?? NSNull(), "width": picture.request.width, "height": picture.request.height,
                 // How long a clip plays. A picture has none.
                 "clip": picture.request.clipSeconds ?? NSNull(), "name": picture.suggestedFileName]
            },
        ]
    }

    private func make(_ fields: [String: Any]) -> WebResponse {
        let images = AppState.shared.images
        let prompt = (fields["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return .problem(400, "Describe what to make first.") }
        if let problem = pictureProblem() { return .problem(409, problem) }
        guard images.canGenerate else { return .problem(409, "Something is already being made. Ask for this when it is finished.") }
        images.generate(prompt)
        return .json(["ok": true])
    }

    /// Has the chat model rewrite the words typed on the page for the image model in use. The answer is the request's
    /// number: loading a chat model can take longer than a phone waits for an answer, so the prompt is handed over with
    /// the next look at the pictures, under that number.
    private func rewrite(_ fields: [String: Any]) -> WebResponse {
        let images = AppState.shared.images
        let typed = (fields["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return .problem(400, "Type what you want to see first.") }
        guard images.canRewrite else { return .problem(409, "The prompt cannot be rewritten right now. Choose a chat model, or wait for it to finish another.") }
        let id = UUID().uuidString
        Task {
            do {
                lastRewrite = ["id": id, "prompt": try await images.rewritten(typed)]
            } catch {
                // Stopping it, on the page or on the Mac, is not a fault to report.
                lastRewrite = ImageCenter.isStop(error) ? ["id": id] : ["id": id, "error": "The prompt was not rewritten: \(error.localizedDescription)"]
            }
        }
        return .json(["id": id])
    }

    /// Adds a photo from the phone to the gallery and makes it the one the next picture starts from. The body is the picture's file.
    private func add(_ request: WebRequest) async -> WebResponse {
        guard !request.body.isEmpty else { return .problem(400, "No picture arrived.") }
        do {
            let picture = try await AppState.shared.images.addPicture(request.body, named: request.query["name"] ?? "")
            return .json(["id": picture.id.uuidString])
        } catch {
            return .problem(400, error.localizedDescription)
        }
    }

    /// A picture of the gallery: the file itself, or a small one for the grid.
    private func pictureFile(_ request: WebRequest) -> WebResponse {
        guard let picture = picture(request.query["id"]) else { return .problem(404, "That picture is no longer in the gallery.") }
        if request.query["size"] == "small" {
            guard let small = small(picture) else { return .problem(404, "That picture could not be read.") }
            return .kept(small, type: "image/jpeg")
        }
        guard let data = try? Data(contentsOf: picture.fileURL) else { return .problem(404, "That picture could not be read.") }
        return .kept(data, type: "image/png")
    }

    /// A picture at the size of the page's grid, which saves a phone from fetching every picture whole.
    private func small(_ picture: GeneratedImage) -> Data? {
        let key = picture.id.uuidString as NSString
        if let cached = smallPictures.object(forKey: key) { return cached as Data }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithURL(picture.fileURL as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        smallPictures.setObject(data, forKey: key)
        return data as Data
    }
}
