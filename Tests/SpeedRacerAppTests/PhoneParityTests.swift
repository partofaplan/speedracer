import AppKit
import Foundation
import Testing
import WebKit
@testable import SpeedRacer
@testable import SpeedRacerCore

/// A hub on this Mac with one chat model in two versions, a few bytes each. A download can be held back or refused.
final class StandInHub: @unchecked Sendable {
    static let modelID = "tester/Tiny-GGUF"
    static let contents = Data(repeating: 7, count: 4096)

    private let lock = NSLock()
    private var isHeld = false
    private var isMissing = false
    private var server: WebServer?

    func hold() { lock.withLock { isHeld = true } }
    func release() { lock.withLock { isHeld = false } }
    func lose() { lock.withLock { isMissing = true } }
    func find() { lock.withLock { isMissing = false } }

    /// Starts the hub and gives the repository to set up for it.
    func start() async throws -> RepositoryConfig {
        let server = WebServer { [self] request in
            if request.path == "/api/models" {
                return .json([["id": Self.modelID, "downloads": 1200, "gguf": ["total": 1_000_000, "architecture": "llama", "context_length": 4096]]])
            }
            if request.path == "/api/models/\(Self.modelID)/tree/main" {
                return .json([["type": "file", "path": "Tiny-Q4_K_M.gguf", "size": Self.contents.count], ["type": "file", "path": "Tiny-Q8_0.gguf", "size": Self.contents.count * 2]])
            }
            guard request.path.hasPrefix("/\(Self.modelID)/resolve/main/") else { return .problem(404, "Not here") }
            while lock.withLock({ isHeld }) { try? await Task.sleep(for: .milliseconds(10)) }
            if lock.withLock({ isMissing }) { return .problem(404, "Not here") }
            return WebResponse(type: "application/octet-stream", body: request.path.contains("Q8") ? Self.contents + Self.contents : Self.contents)
        }
        self.server = server
        let port = try await server.start(port: 0)
        return RepositoryConfig(name: "Stand-in Hub", kind: .huggingFace, location: "http://127.0.0.1:\(port)", token: "hub-secret-token")
    }

    func stop() {
        release()
        server?.stop()
    }
}

/// Running in the background: when the app is in the Dock and when it is only in the menu bar.
@MainActor
@Suite struct BackgroundTests {
    @Test func theAppLeavesTheDockOnlyInTheBackgroundWithNoWindowOpen() {
        _ = NSApplication.shared
        func window(_ kind: NSWindow.Type = NSWindow.self, style: NSWindow.StyleMask = [.titled, .closable]) -> NSWindow {
            let made = kind.init(contentRect: NSRect(x: -20000, y: -20000, width: 300, height: 200), styleMask: style, backing: .buffered, defer: false)
            made.isReleasedWhenClosed = false
            return made
        }
        let main = window(), settings = window(), panel = window(NSPanel.self), bare = window(style: [.borderless])
        var open: [NSWindow] = []
        var policy = NSApplication.ActivationPolicy.regular
        var changes: [NSApplication.ActivationPolicy] = []
        let presence = DockPresence()
        presence.windows = { open }
        presence.policy = { policy }
        presence.setPolicy = { policy = $0; changes.append($0) }
        var background = BackgroundSettings()
        defer { for each in [main, settings, panel, bare] { each.orderOut(nil) } }

        // Not set to run in the background, the app stays in the Dock with no window at all.
        presence.settle(background)
        #expect(changes.isEmpty && !presence.hasOpenWindow())

        // Set to, it leaves the Dock when there is no window, and comes back with one.
        background.isOn = true
        presence.settle(background)
        #expect(changes == [.accessory])
        main.orderFrontRegardless()
        open = [main]
        presence.settle(background)
        #expect(changes == [.accessory, .regular] && presence.hasOpenWindow())
        presence.settle(background)
        #expect(changes.count == 2)

        // A window that is about to close is still open when asked about, so it is left out. Another window keeps the app in the Dock.
        settings.orderFrontRegardless()
        open = [main, settings]
        presence.settle(background, closing: main)
        #expect(changes.count == 2)
        presence.settle(background, closing: settings)
        #expect(changes.count == 2)
        settings.orderOut(nil)
        presence.settle(background, closing: main)
        #expect(changes == [.accessory, .regular, .accessory])

        // A panel, such as the one a file is chosen in, a window that cannot be the main one, such as the menu bar item's,
        // and a window that is not in sight are not windows of the app's to come back for.
        main.orderOut(nil)
        panel.orderFrontRegardless()
        bare.orderFrontRegardless()
        open = [main, panel, bare]
        #expect(!presence.hasOpenWindow())
        presence.settle(background)
        #expect(changes.count == 3)

        // Turned off again, the app is back in the Dock at the next change.
        background.isOn = false
        presence.settle(background)
        #expect(changes.last == .regular && changes.count == 4)
    }

    @Test func runningInTheBackgroundIsKeptWithTheSettings() throws {
        var settings = AppSettings()
        #expect(!settings.background.isOn && !settings.background.startsHidden && !settings.background.startsWithoutWindow)
        // Starting without a window counts only while the app runs in the background: otherwise there would be no way in.
        settings.background.startsHidden = true
        #expect(!settings.background.startsWithoutWindow && settings.background.showsInDock(hasWindow: false))
        settings.background.isOn = true
        #expect(settings.background.startsWithoutWindow && !settings.background.showsInDock(hasWindow: false) && settings.background.showsInDock(hasWindow: true))
        let saved = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(AppSettings.self, from: saved).background == settings.background)
        // Settings saved before there was a choice, or damaged ones, leave the app as it was: in the Dock, with its window.
        var fields = try #require(try JSONSerialization.jsonObject(with: saved) as? [String: Any])
        fields["background"] = nil
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: fields)).background == BackgroundSettings())
        fields["background"] = ["isOn": "yes"]
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: fields)).background == BackgroundSettings())
        fields["background"] = ["isOn": true]
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: fields)).background.isOn)
    }
}

/// What a phone can do that the Images and Models windows can: save and delete a picture, set everything a picture is
/// made with, choose how one on its way is shown, and have the Mac download a model.
extension WorkflowCenterTests.Phone {
    /// What the menu bar item says while the app has no window to say it in.
    @Test func theMenuBarItemSaysWhatTheAppIsDoing() async throws {
        for id in app.downloads.keys { app.cancelDownload(id) }
        #expect(app.backgroundStatus == ["Nothing is being made"] && !app.isBusyInBackground)
        let painter = try place.addPainter("painter")
        app.settings.images.selectedModelPath = painter.id
        engines.hold(.drawing)
        defer { engines.release(.drawing) }
        app.images.generate("A harbor")
        try await place.until { app.images.isWorking }
        #expect(app.backgroundStatus == ["Making a picture…"] && app.isBusyInBackground)
        app.images.cancel()
        try await place.until { !app.images.isWorking }
        #expect(app.backgroundStatus == ["Nothing is being made"] && !app.isBusyInBackground)
    }

    @Test func aPhoneSavesAPictureAndDeletesItFromTheMac() async throws {
        let first = try place.addPicture("A harbor"), second = try place.addPicture("A storm: “loud”")
        let clip = try await place.addClip("A fox runs through snow")

        // Asked for as a file to keep, a picture comes under its name. Shown on the page, it does not.
        let kept = try await get("/picture?id=\(first.id)&save=1")
        #expect(kept.response.headers["Content-Disposition"] == "attachment; filename=\"A harbor.png\"; filename*=UTF-8''A%20harbor.png")
        #expect(kept.response.body == StandInEngines.png)
        #expect(try await get("/picture?id=\(first.id)").response.headers["Content-Disposition"] == nil)
        #expect(try await get("/clip?id=\(clip.id)&save=1").response.headers["Content-Disposition"]?.contains("A fox runs through snow.mp4") == true)
        #expect(try await get("/picture?id=\(clip.id)&save=1").response.headers["Content-Disposition"]?.contains("A fox runs through snow.png") == true)
        #expect(try await get("/clip?id=\(clip.id)").response.headers["Content-Disposition"] == nil)
        // A name is never let out of its place in the header.
        #expect(PhoneAccess.attachment(named: "a\"b\\c\r\nX: y é.png") == "attachment; filename=\"a_b_c__X: y _.png\"; filename*=UTF-8''a%22b%5Cc%0D%0AX%3A%20y%20%C3%A9.png")

        // The page is told what each was made with, as the window says it, and its name as a file.
        var pictures = try #require(try await get("/api/pictures").fields["pictures"] as? [[String: Any]])
        #expect(pictures.map { $0["id"] as? String } == [clip.id.uuidString, second.id.uuidString, first.id.uuidString])
        #expect(pictures[2]["name"] as? String == "A harbor.png" && pictures[2]["facts"] as? String == PictureText.facts(first))
        #expect((pictures[0]["facts"] as? String)?.contains("2 s at") == true)

        // Deleted from the phone, it is gone from the Mac: the gallery, its file, and the start it was.
        #expect(try await post("/api/pictures/start", ["id": second.id.uuidString]).status == 200 && app.images.startingPoint?.pictureID == second.id)
        #expect(try await post("/api/pictures/delete", ["id": second.id.uuidString]).status == 200)
        #expect(app.images.pictures.map(\.id) == [clip.id, first.id] && app.images.startingPoint == nil)
        #expect(!FileManager.default.fileExists(atPath: second.fileURL.path))
        pictures = try #require(try await get("/api/pictures").fields["pictures"] as? [[String: Any]])
        #expect(pictures.count == 2)
        #expect(try await get("/picture?id=\(second.id)").status == 404)
        #expect(try await get("/picture?id=\(second.id)&size=small").status == 404)
        #expect(try await post("/api/pictures/delete", ["id": second.id.uuidString]).status == 404)
        #expect(try await post("/api/pictures/delete").status == 404)
        // Not without the key, and not from another site's page.
        #expect(try await ask("POST", "/api/pictures/delete", ["id": first.id.uuidString], cookie: nil).status == 401)
        #expect(try await ask("POST", "/api/pictures/delete", ["id": first.id.uuidString], cookie: key, fromPage: false).status != 200)
        #expect(try await post("/api/pictures/delete", ["id": clip.id.uuidString]).status == 200)
        #expect(app.images.pictures.map(\.id) == [first.id])
    }

    @Test func aPhoneSetsWhatTheImagesWindowSets() async throws {
        let painter = try place.addPainter("painter", family: .sdxl)
        app.settings.images.selectedModelPath = painter.id
        // No hub, so that nothing is fetched from the network.
        app.settings.repositories = []
        defer {
            app.images.clearPose()
            app.images.clearStartingPoint()
            app.images.batchKind = .one
            app.images.batchLines = ""
        }
        func state() async throws -> [String: Any] { try await get("/api/pictures").fields }
        func part(_ name: String) async throws -> [String: Any] { try #require(try await state()[name] as? [String: Any]) }

        // Options: steps, guidance, the seed and what to leave out, each given back to the model with null.
        var options = try await part("options")
        #expect(options["own"] as? Bool == false && options["seed"] is NSNull && options["set"] as? Int == 0)
        #expect(try await post("/api/pictures/options", ["steps": 12, "guidance": 4.3, "leaveOut": "blurry"]).status == 200)
        #expect(app.settings.images.steps == 12 && app.settings.images.guidance == 4.5 && app.settings.images.negativePrompt == "blurry")
        options = try await part("options")
        #expect(options["steps"] as? Int == 12 && options["guidance"] as? Double == 4.5 && options["own"] as? Bool == true && options["leaveOut"] as? String == "blurry")
        #expect(try await post("/api/pictures/options", ["steps": 9999]).status == 400 && app.settings.images.steps == 12)
        #expect(try await post("/api/pictures/options", ["steps": true]).status == 400)
        #expect(try await post("/api/pictures/options", ["seed": 77]).status == 200 && app.settings.images.seed == 77)
        #expect(try await post("/api/pictures/options", ["seed": -1]).status == 400 && app.settings.images.seed == 77)
        #expect(try await post("/api/pictures/options", ["seed": NSNull(), "steps": NSNull(), "guidance": NSNull()]).status == 200)
        #expect(app.settings.images.seed == nil && app.settings.images.steps == nil && app.settings.images.guidance == nil)
        // "Make the same picture again" takes the seed of the last one made.
        var request = ImageRequest(prompt: "A harbor", width: 512, height: 512, steps: 4, guidance: 1, seed: 4242)
        let harbor = try place.addPicture(request)
        #expect(try await post("/api/pictures/options", ["seed": "keep"]).status == 200 && app.settings.images.seed == 4242)
        #expect(try await post("/api/pictures/options", ["seed": NSNull()]).status == 200)

        // Several: a picture for each line, or the same one with a setting moved in steps.
        var all = try await state()
        #expect(all["asked"] as? Int == 1 && all["linesAlone"] as? Bool == false)
        #expect(try await post("/api/pictures/several", ["kind": "lines", "lines": "standing\nsitting\n\nwaving"]).status == 200)
        all = try await state()
        #expect(all["asked"] as? Int == 3 && all["linesAlone"] as? Bool == true && app.images.batchKind == .lines)
        #expect((all["several"] as? [String: Any])?["summary"] is String)
        #expect(try await post("/api/pictures/several", ["kind": "stepped", "setting": "seed", "count": 4]).status == 200)
        all = try await state()
        #expect(all["asked"] as? Int == 4 && app.images.batchKind == .stepped && app.images.batchCount == 4)
        #expect(try await post("/api/pictures/several", ["count": 99]).status == 200 && app.images.batchCount == ImageBatch.countRange.upperBound)
        #expect(try await post("/api/pictures/several", ["kind": "dozens"]).status == 400)
        #expect(try await post("/api/pictures/several", ["setting": "nothing"]).status == 400)
        // A setting with a range is moved between two ends.
        #expect(try await post("/api/pictures/several", ["setting": "guidance", "first": 3, "last": 9]).status == 200)
        let range = try #require((try await part("several"))["range"] as? [String: Any])
        #expect(range["first"] as? Double == 3 && range["last"] as? Double == 9 && app.images.batchSetting == .guidance)
        #expect(try await post("/api/pictures/several", ["kind": "one"]).status == 200)
        #expect(try await state()["asked"] as? Int == 1)

        // The starting picture: how far the next one may move from it, and whether each new one becomes the start.
        #expect(try await post("/api/pictures/start/set", ["continues": true]).status == 409)
        #expect(try await post("/api/pictures/start", ["id": harbor.id.uuidString]).status == 200)
        var start = try await part("start")
        let sliders = try #require(start["sliders"] as? [[String: Any]])
        #expect(sliders.map { $0["key"] as? String } == ["change"] && start["continues"] as? Bool == false)
        #expect(try await post("/api/pictures/start/set", ["change": 0.45, "continues": true]).status == 200)
        #expect(app.images.startingPoint?.change == 0.45 && app.images.continuesFromNewest)
        #expect(try await post("/api/pictures/start/set", ["change": 7]).status == 200 && app.images.startingPoint?.change == ImageBasis.changeRange.upperBound)
        start = try await part("start")
        #expect(start["continues"] as? Bool == true && (start["sliders"] as? [[String: Any]])?.first?["value"] as? Double == ImageBasis.changeRange.upperBound)
        #expect(try await post("/api/pictures/start/set", ["editor": "/nowhere.gguf"]).status == 404)
        #expect(try await post("/api/pictures/start/set", ["continues": false]).status == 200 && !app.images.continuesFromNewest)

        // A picture's prompt and settings are used again: the settings on the Mac, the prompt handed back to the phone.
        request.steps = 9
        request.negativePrompt = "fog"
        let again = try place.addPicture(request)
        let reused = try await post("/api/pictures/reuse", ["id": again.id.uuidString])
        #expect(reused.status == 200 && reused.fields["prompt"] as? String == "A harbor")
        #expect(app.settings.images.steps == 9 && app.settings.images.negativePrompt == "fog" && app.settings.images.seed == 4242)
        #expect(try await post("/api/pictures/reuse", ["id": UUID().uuidString]).status == 404)
        app.settings.images.seed = nil

        // A pose is set part by part, held more or less firmly, and cleared.
        let choices = try await get("/api/pictures/choices").fields
        let parts = try #require(choices["pose"] as? [[String: Any]])
        #expect(parts.map { $0["key"] as? String } == ["body", "facing", "shot", "head", "right_arm", "left_arm", "right_leg", "left_leg"])
        #expect((choices["looks"] as? [[String: Any]])?.map { $0["id"] as? String } == ["shown", "blurred", "hidden"])
        var pose = try await part("pose")
        #expect(pose["offered"] as? Bool == true && pose["guide"] is NSNull)
        var figure = try #require(pose["plain"] as? [String: Any])
        let bodies = try #require(parts[0]["options"] as? [[String: Any]]).compactMap { $0["id"] as? String }
        let other = try #require(bodies.first { $0 != figure["body"] as? String })
        figure["body"] = other
        #expect(try await post("/api/pictures/pose", ["described": figure]).status == 200)
        pose = try await part("pose")
        var guide = try #require(pose["guide"] as? [String: Any])
        #expect((guide["described"] as? [String: Any])?["body"] as? String == other && guide["summary"] is String && guide["title"] is String)
        #expect(app.images.poseGuide?.described?.body.rawValue == other)
        #expect(try await post("/api/pictures/pose", ["strength": 0.55]).status == 200 && app.images.poseGuide?.strength == 0.55)
        #expect(try await post("/api/pictures/pose", ["described": ["body": "flying"]]).status == 400)
        // The drawing of the figure is given out as a picture.
        guide = try #require(try await part("pose")["guide"] as? [String: Any])
        if guide["sketch"] is String {
            let sketch = try await get("/pose/sketch")
            #expect(sketch.status == 200 && sketch.response.headers["Content-Type"] == "image/png" && sketch.response.body.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
        }
        // The file that lets the model follow it is not on the Mac, and there is no hub to get it from: that is said, not shown in a window on the Mac.
        #expect(guide["helper"] as? String == "pose")
        #expect((try await state()["helpers"] as? [String: Any])?["pose"] != nil)
        let refused = try await post("/api/pictures/helper", ["helper": "pose"])
        #expect(refused.status == 409 && refused.problem.contains("no hub") && app.downloads.isEmpty)
        #expect(try await post("/api/pictures/helper", ["helper": "wings"]).status == 400)
        // A pose is taken from a picture, not from a clip.
        #expect(try await post("/api/pictures/pose", ["picture": harbor.id.uuidString]).status == 200 && app.images.posePicture?.id == harbor.id)
        #expect(try await post("/api/pictures/pose", ["picture": UUID().uuidString]).status == 404)
        #expect(try await post("/api/pictures/pose", ["clear": true]).status == 200 && app.images.poseGuide == nil)
        #expect(try await part("pose")["guide"] is NSNull)
        #expect(try await get("/pose/sketch").status == 404)
        #expect(try await post("/api/pictures/pose", ["strength": 0.5]).status == 409)

        // Add-ons: the family takes them, none is on the Mac, and one that is not cannot be turned on.
        #expect((try await state()["addOns"] as? [Any])?.isEmpty == true)
        #expect(try await post("/api/pictures/addon", ["id": "/nowhere.safetensors", "on": true]).status == 404)

        // How a picture on its way is shown is the Mac's setting, which the page follows until told otherwise.
        #expect(try await state()["previewLook"] as? String == "shown")
        app.settings.images.previewLook = .hidden
        #expect(try await state()["previewLook"] as? String == "hidden")
        // The engine can be told to let its model go.
        #expect(try await post("/api/pictures/unload").status == 200)
        #expect((try await part("engine"))["title"] is String)
    }

    @Test func howAPictureOnItsWayIsShownIsKeptWithTheSettings() throws {
        var settings = ImageSettings()
        #expect(settings.previewLook == .shown)
        settings.previewLook = .blurred
        let saved = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(ImageSettings.self, from: saved).previewLook == .blurred)
        // Settings saved before there was a choice, or with one that is no longer known, show the picture.
        var fields = try #require(try JSONSerialization.jsonObject(with: saved) as? [String: Any])
        fields["previewLook"] = nil
        #expect(try JSONDecoder().decode(ImageSettings.self, from: JSONSerialization.data(withJSONObject: fields)).previewLook == .shown)
        fields["previewLook"] = "pixelated"
        #expect(try JSONDecoder().decode(ImageSettings.self, from: JSONSerialization.data(withJSONObject: fields)).previewLook == .shown)
        #expect(ImagePreviewLook.allCases.map(\.label) == ["Show It", "Blur It", "Hide It"])
    }

    @Test func aPhoneFindsAModelAndTheMacDownloadsIt() async throws {
        let hub = StandInHub()
        let repository = try await hub.start()
        defer {
            hub.stop()
            for id in app.downloads.keys { app.cancelDownload(id) }
            try? FileManager.default.removeItem(at: AppPaths.models.appendingPathComponent(DownloadJob.sanitize(repository.name)))
        }
        let writer = try place.addWriter("writer"), painter = try place.addPainter("painter")
        app.settings.selectedModelPath = writer.id
        app.settings.repositories = [repository, RepositoryConfig(name: "A Folder", kind: .localFolder, location: "/tmp")]
        for id in app.downloads.keys { app.cancelDownload(id) }
        app.finishedDownloads = []

        // What is on the Mac, each rated for it, and the hubs there are to look on. A hub's token stays on the Mac.
        var overview = try await get("/api/models")
        let chat = try #require(overview.fields["chat"] as? [[String: Any]]), image = try #require(overview.fields["image"] as? [[String: Any]])
        #expect(chat.map { $0["name"] as? String } == ["writer"] && chat[0]["chosen"] as? Bool == true && (chat[0]["pill"] as? [String: Any])?["label"] is String)
        #expect(image.map { $0["id"] as? String } == [painter.id] && image[0]["chosen"] as? Bool == false)
        let hubs = try #require(overview.fields["hubs"] as? [[String: Any]])
        #expect(hubs.map { $0["name"] as? String } == ["Stand-in Hub"] && hubs[0]["searches"] as? Bool == true)
        #expect(!overview.text.contains("hub-secret-token") && overview.fields["running"] as? Int == 0 && overview.fields["mac"] is String)
        #expect(try await ask("GET", "/api/models", cookie: nil).status == 401)

        // Shared parts are asked for by the model that lacks them, and not without a hub to get them from: that is said
        // to the phone, not in a window on the Mac.
        #expect(try await post("/api/models/parts", ["id": "/nowhere.gguf"]).status == 404)
        app.settings.repositories = []
        #expect(try await post("/api/models/parts", ["id": painter.id]).status == 409)
        #expect((try await get("/api/models").fields["hubs"] as? [Any])?.isEmpty == true)
        app.settings.repositories = [repository]

        // A search is the Mac's, asked of the hub: the phone gets names and how each would run.
        let at = "hub=\(repository.id.uuidString)&kind=chat"
        let search = try await get("/api/models/search?\(at)&q=tiny&fits=1")
        let models = try #require(search.fields["models"] as? [[String: Any]])
        #expect(search.status == 200 && models.map { $0["id"] as? String } == [StandInHub.modelID] && models[0]["name"] as? String == "Tiny-GGUF")
        #expect((models[0]["facts"] as? String)?.contains("tester") == true && !search.text.contains("hub-secret-token"))
        #expect(try await get("/api/models/search?hub=\(UUID().uuidString)&kind=chat&q=tiny").status == 404)
        #expect(try await get("/api/models/search?\(at.replacingOccurrences(of: "chat", with: "films"))").status == 400)

        // Opened, a model has its versions, each rated, none of them on the Mac yet.
        func versions() async throws -> [[String: Any]] {
            let detail = try await get("/api/models/detail?\(at)&id=\(StandInHub.modelID)")
            #expect(detail.status == 200 && !detail.text.contains("hub-secret-token"))
            return try #require(detail.fields["versions"] as? [[String: Any]])
        }
        func condition(_ version: [String: Any]) -> String { (version["state"] as? [String: Any])?["is"] as? String ?? "" }
        var found = try await versions()
        #expect(found.count == 2 && found.map(condition) == ["there", "there"] && found.allSatisfy { $0["size"] is String && $0["pill"] is [String: Any] })
        let small = try #require(found[0]["id"] as? String), large = try #require(found[1]["id"] as? String)

        // Only what the phone was shown can be asked for.
        #expect(try await post("/api/models/download", ["id": "someone/else"]).status == 409)
        #expect(try await ask("POST", "/api/models/download", ["id": small], cookie: key, fromPage: false).status != 200)
        #expect(app.downloads.isEmpty)

        // Chosen there, it is downloaded here, and the phone is told how far it has got.
        hub.hold()
        #expect(try await post("/api/models/download", ["id": small]).status == 200)
        #expect(app.downloads[small]?.isRunning == true)
        found = try await versions()
        #expect(found.map(condition) == ["coming", "there"] && (found[0]["state"] as? [String: Any])?["text"] is String)
        overview = try await get("/api/models")
        let downloads = try #require(overview.fields["downloads"] as? [[String: Any]])
        #expect(overview.fields["running"] as? Int == 1 && downloads.map { $0["id"] as? String } == [small] && downloads[0]["failed"] is NSNull)
        #expect((downloads[0]["kind"] as? String)?.contains("Stand-in Hub") == true)

        // It can be stopped from the phone, which leaves nothing of it.
        #expect(try await post("/api/models/cancel", ["id": small]).status == 200 && app.downloads[small] == nil)
        #expect(try await versions().map(condition) == ["there", "there"])
        #expect(try await post("/api/models/cancel", ["id": small]).status == 404)
        hub.release()

        // One the hub refuses stops and says why, and is tried again from the phone.
        hub.lose()
        #expect(try await post("/api/models/download", ["id": large]).status == 200)
        try await place.until { app.downloads[large]?.isRunning == false }
        found = try await versions()
        #expect(condition(found[1]) == "stopped" && (found[1]["state"] as? [String: Any])?["failed"] is String)
        #expect(try await get("/api/models").fields["stopped"] as? Int == 1)
        hub.find()
        #expect(try await post("/api/models/retry", ["id": large]).status == 200)
        try await place.until { app.downloads[large] == nil }
        #expect(app.finishedDownloads.map(\.id) == [large])
        let finished = try #require(try await get("/api/models").fields["finished"] as? [[String: Any]])
        #expect(finished.map { $0["id"] as? String } == [large] && finished[0]["size"] is String)
        let folder = DownloadJob.folder(repository: repository, modelID: StandInHub.modelID)
        #expect(try Data(contentsOf: folder.appendingPathComponent("Tiny-Q8_0.gguf")).count == StandInHub.contents.count * 2)
        #expect(try await post("/api/models/retry", ["id": "nothing"]).status == 404)
    }

    /// The server on a port of its own, and the page in a phone's browser with nothing kept from before.
    private func openPage() async throws -> (view: WKWebView, window: NSWindow) {
        _ = NSApplication.shared
        // A port that is free: one the system hands out, given back at once.
        let finder = WebServer { _ in .problem(404, "") }
        let port = Int(try await finder.start(port: 0))
        finder.stop()
        try await Task.sleep(for: .milliseconds(200))
        var phone = PhoneSettings()
        (phone.isOn, phone.port, phone.key) = (true, port, key)
        app.settings.phone = phone
        try await place.until { app.phone.status == .on(port: port) }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // The window is kept off the screen, where a page counts as put away and would stop keeping up. This one is told it is in sight.
        configuration.userContentController.addUserScript(WKUserScript(
            source: "Object.defineProperty(document, 'hidden', { get: () => false });", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 390, height: 844), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFrontRegardless()
        view.load(URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/?key=\(key)"))))
        try await untilScript(view, "location.search === '' && !!document.getElementById('send')", is: "true")
        return (view, window)
    }

    private func touch(_ view: WKWebView, _ id: String) async throws {
        _ = try await script(view, "(document.getElementById('\(id)').click(), 1)")
    }

    /// Moves a slider as a finger would: it follows the finger, then is let go.
    private func slide(_ view: WKWebView, _ id: String, to value: Double) async throws {
        _ = try await script(view, """
            ((() => {
              const input = document.getElementById('\(id)');
              input.value = '\(value)';
              input.dispatchEvent(new Event('input', { bubbles: true }));
              input.dispatchEvent(new Event('change', { bubbles: true }));
            })(), 1)
            """)
    }

    private func pick(_ view: WKWebView, _ id: String, _ value: String) async throws {
        _ = try await script(view, "(document.getElementById('\(id)').value = '\(value)', document.getElementById('\(id)').dispatchEvent(new Event('change', { bubbles: true })), 1)")
    }

    @Test func theImagesTabDoesWhatTheWindowDoesInABrowser() async throws {
        let painter = try place.addPainter("painter", family: .sdxl)
        app.settings.images.selectedModelPath = painter.id
        app.settings.repositories = []
        let harbor = try place.addPicture("A harbor at dawn"), cliff = try place.addPicture("A lighthouse on a cliff")
        let (view, window) = try await openPage()
        defer {
            window.orderOut(nil)
            app.settings.phone.isOn = false
            app.images.clearPose()
            app.images.clearStartingPoint()
            app.images.batchKind = .one
            app.images.batchLines = ""
        }
        func text(_ id: String) async throws -> String { try await script(view, "document.getElementById('\(id)').textContent") }

        try await touch(view, "tab-pictures")
        try await untilScript(view, "document.querySelectorAll('#gallery img').length + ' ' + document.getElementById('make').textContent", is: "2 Make Picture")
        #expect(try await script(view, "document.getElementById('open-pose').hidden + ' ' + document.getElementById('open-addons').hidden + ' ' + document.getElementById('engine-text').textContent")
            .hasPrefix("false false Image engine"))

        // Options: a slider that is moved sets the steps on the Mac, and the button says that something is set.
        try await touch(view, "open-options")
        try await untilScript(view, "document.getElementById('options-sheet').open + ' ' + document.getElementById('opt-own').disabled", is: "true true")
        try await slide(view, "opt-steps", to: 9)
        try await place.until { app.settings.images.steps == 9 }
        try await untilScript(view, "document.getElementById('opt-steps-value').textContent + ' ' + document.getElementById('open-options').textContent + ' ' + document.getElementById('opt-own').disabled", is: "9 Options · 1 false")
        try await touch(view, "opt-seed-on")
        try await place.until { app.settings.images.seed != nil }
        try await untilScript(view, "document.getElementById('opt-seed-row').hidden + ' ' + document.getElementById('opt-seed').value", is: "false \(app.settings.images.seed ?? -1)")
        _ = try await script(view, "(document.getElementById('opt-leave-out').value = 'blurry, text', document.getElementById('opt-leave-out').dispatchEvent(new Event('change')), 1)")
        try await place.until { app.settings.images.negativePrompt == "blurry, text" }
        try await shoot(view, "19-phone-options")
        try await touch(view, "opt-seed-on")
        try await place.until { app.settings.images.seed == nil }
        try await touch(view, "opt-own")
        try await place.until { app.settings.images.steps == nil }
        try await touch(view, "close-options")

        // Several: a line for each picture, and the button says how many it makes.
        try await touch(view, "open-several")
        try await pick(view, "sev-kind", "lines")
        try await untilScript(view, "document.getElementById('sev-lines-box').hidden", is: "false")
        _ = try await script(view, "(document.getElementById('sev-lines').value = 'at dawn\\nat dusk\\nin fog', document.getElementById('sev-lines').dispatchEvent(new Event('change')), 1)")
        try await untilScript(view, "document.getElementById('make').textContent + '|' + document.getElementById('open-several').textContent + '|' + document.getElementById('sev-summary').hidden", is: "Make 3 Pictures|Several · 3|false")
        #expect(app.images.batchKind == .lines && ImageBatch.lines(of: app.images.batchLines) == ["at dawn", "at dusk", "in fog"])
        try await shoot(view, "19-phone-several")
        try await pick(view, "sev-kind", "stepped")
        try await untilScript(view, "document.getElementById('sev-stepped-box').hidden + ' ' + document.getElementById('sev-setting').options.length", is: "false \(app.images.batchSettings(for: painter).count)")
        try await pick(view, "sev-count", "5")
        try await untilScript(view, "document.getElementById('make').textContent", is: "Make 5 Pictures")
        try await pick(view, "sev-kind", "one")
        try await untilScript(view, "document.getElementById('make').textContent + '|' + document.getElementById('open-several').textContent", is: "Make Picture|Several")
        try await touch(view, "close-several")

        // A pose is set part by part: the Mac draws the figure, and the card on the page shows it.
        try await touch(view, "open-pose")
        try await untilScript(view, "document.getElementById('pose-sheet').open + ' ' + document.querySelectorAll('#pose-parts select').length + ' ' + document.getElementById('pose-use').hidden", is: "true 8 false")
        let sitting = try await script(view, "document.getElementById('pose-part-body').options[1].value")
        try await pick(view, "pose-part-body", sitting)
        try await place.until { app.images.poseGuide?.described?.body.rawValue == sitting }
        try await untilScript(view, "document.getElementById('pose').hidden + ' ' + document.getElementById('pose-use').hidden + ' ' + document.getElementById('pose-clear-set').hidden + ' ' + document.getElementById('pose-part-body').value",
                              is: "false true false \(sitting)")
        try await slide(view, "pose-hold", to: 0.6)
        try await place.until { app.images.poseGuide?.strength == 0.6 }
        #expect(try await text("pose-hold-value") == "60%")
        #expect(try await text("pose-title").contains("pose"))
        try await shoot(view, "19-phone-pose-sheet")
        try await touch(view, "close-pose")
        try await shoot(view, "19-phone-pose")
        try await touch(view, "pose-clear")
        try await untilScript(view, "document.getElementById('pose').hidden + ' ' + document.getElementById('open-pose').hidden", is: "true false")
        #expect(app.images.poseGuide == nil)

        // A picture on its way is hidden when the phone is told to: it is not even fetched. The Mac's own choice is left alone.
        engines.hold(.drawing)
        _ = try await script(view, "(document.getElementById('prompt').value = 'A harbor in fog', document.getElementById('prompt-form').requestSubmit(), 1)")
        try await untilScript(view, "document.getElementById('job').hidden + ' ' + document.getElementById('preview-look').value", is: "false shown")
        try await pick(view, "preview-look", "hidden")
        try await untilScript(view, "document.getElementById('preview-box').className + ' ' + document.getElementById('preview-hidden').hidden + ' ' + document.getElementById('preview').getAttribute('src') + ' ' + localStorage.getItem('look')",
                              is: "covered false null hidden")
        try await shoot(view, "19-phone-hidden")
        try await pick(view, "preview-look", "blurred")
        try await untilScript(view, "document.getElementById('preview-box').classList.contains('blurred') + ' ' + document.getElementById('preview-hidden').hidden", is: "true true")
        #expect(app.settings.images.previewLook == .shown)
        // A phone that has not chosen follows the Mac.
        _ = try await script(view, "(localStorage.removeItem('look'), 1)")
        app.settings.images.previewLook = .hidden
        try await untilScript(view, "document.getElementById('preview-look').value + ' ' + document.getElementById('preview-hidden').hidden", is: "hidden false")
        app.settings.images.previewLook = .shown
        engines.release(.drawing)
        try await untilScript(view, "document.getElementById('viewer').open + ' ' + document.getElementById('viewer-prompt').textContent", is: "true A harbor in fog")
        let made = try #require(app.images.pictures.first)

        // Opened, a picture can be saved to the phone: the link asks the Mac for the file to keep, under its name.
        #expect(try await script(view, "document.getElementById('viewer-save').getAttribute('href') + ' ' + document.getElementById('viewer-save').download") == "/picture?save=1&id=\(made.id.uuidString) A harbor in fog.png")
        #expect(try await text("viewer-facts") == PictureText.facts(made))
        // Its prompt and settings are taken for the next one.
        app.settings.images.steps = nil
        try await touch(view, "viewer-settings")
        try await untilScript(view, "document.getElementById('viewer').open + ' ' + document.getElementById('prompt').value", is: "false A harbor in fog")
        try await place.until { app.settings.images.steps == made.request.steps && app.settings.images.seed == made.request.seed }
        _ = try await post("/api/pictures/options", ["steps": NSNull(), "seed": NSNull()])

        // Its pose is taken for the next one.
        _ = try await script(view, "(document.querySelectorAll('#gallery button')[2].click(), 1)")
        try await untilScript(view, "document.getElementById('viewer').open + ' ' + document.getElementById('viewer-prompt').textContent + ' ' + document.getElementById('viewer-pose').hidden", is: "true A harbor at dawn false")
        try await touch(view, "viewer-pose")
        try await untilScript(view, "document.getElementById('viewer').open", is: "false")
        // The Mac looks for a person in it. The stand-in picture has none, which it says.
        try await place.until { app.images.posePicture?.id == harbor.id || app.images.lastError != nil }
        try await place.until { app.images.poseGuide == nil }
        try await untilScript(view, "document.getElementById('pose').hidden + ' ' + document.getElementById('picture-problem').hidden", is: "true false")
        app.images.lastError = nil

        // Deleting takes two touches, and shows the picture that is then in its place.
        _ = try await script(view, "(document.querySelectorAll('#gallery button')[1].click(), 1)")
        try await untilScript(view, "document.getElementById('viewer').open + ' ' + document.getElementById('viewer-prompt').textContent", is: "true A lighthouse on a cliff")
        try await touch(view, "viewer-delete")
        #expect(try await script(view, "document.getElementById('viewer-delete').textContent + ' ' + document.getElementById('viewer-delete').classList.contains('armed')") == "Delete From the Mac? true")
        #expect(app.images.pictures.count == 3)
        try await shoot(view, "19-phone-delete")
        try await touch(view, "viewer-delete")
        try await untilScript(view, "document.querySelectorAll('#gallery img').length + ' ' + document.getElementById('viewer').open + ' ' + document.getElementById('viewer-prompt').textContent + ' ' + document.getElementById('viewer-delete').textContent",
                              is: "2 true A harbor at dawn Delete")
        #expect(app.images.pictures.map(\.id) == [made.id, harbor.id] && !FileManager.default.fileExists(atPath: cliff.fileURL.path))
        try await touch(view, "viewer-delete")
        try await touch(view, "viewer-delete")
        try await untilScript(view, "document.querySelectorAll('#gallery img').length + ' ' + document.getElementById('viewer-prompt').textContent", is: "1 A harbor in fog")
        try await touch(view, "viewer-delete")
        try await touch(view, "viewer-delete")
        try await untilScript(view, "document.querySelectorAll('#gallery img').length + ' ' + document.getElementById('viewer').open", is: "0 false")
        #expect(app.images.pictures.isEmpty)
    }

    @Test func aPhoneIsOfferedSeveralVersionsOfAPrompt() async throws {
        let images = app.images
        let painter = try place.addPainter("painter", family: .sdxl)
        app.settings.images.selectedModelPath = painter.id
        app.settings.selectedModelPath = try place.addWriter("chat").id
        app.settings.repositories = []
        images.draft = "typed on the Mac"
        let written = ["a harbor at dawn, photo", "a harbor at dusk, photo", "a harbor in fog, photo"]
        engines.setAnswer("1. \(written[0])\n2. \(written[1])\n3. \(written[2])")
        defer {
            engines.setAnswer("A lighthouse at dusk")
            app.settings.selectedModelPath = nil
            images.draft = ""
        }

        // Asked for several, the Mac hands over that many to choose among, and leaves alone what is typed in its window.
        #expect(try await get("/api/pictures/choices").fields["versions"] as? Int == ImageCenter.versionCount)
        let number = try #require(try await post("/api/pictures/rewrite", ["prompt": "a harbor", "versions": 3]).fields["id"] as? String)
        var done: [String: Any] = [:]
        for _ in 0..<200 {
            if let outcome = try await get("/api/pictures").fields["rewrite"] as? [String: Any], outcome["id"] as? String == number {
                done = outcome
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(done["versions"] as? [String] == written && done["prompt"] == nil && done["error"] == nil)
        #expect(images.draft == "typed on the Mac")

        // On the page they are laid out, one is chosen, the others can be had again, and what was typed can be kept.
        let (view, window) = try await openPage()
        defer {
            window.orderOut(nil)
            app.settings.phone.isOn = false
        }
        try await touch(view, "tab-pictures")
        try await untilScript(view, "document.getElementById('rewrite-several').hidden + ' ' + document.getElementById('rewrite-several').disabled + ' ' + document.getElementById('rewrite-several').textContent", is: "false false 3 Versions")
        _ = try await script(view, "(document.getElementById('prompt').value = 'a harbor', document.getElementById('rewrite-several').click(), 1)")
        try await untilScript(view, "document.getElementById('versions').hidden + ' ' + [...document.querySelectorAll('#version-list button')].map(item => item.textContent).join('|')", is: "false \(written.joined(separator: "|"))")
        #expect(try await script(view, "document.getElementById('prompt').value + '|' + document.getElementById('prompt').readOnly + '|' + document.getElementById('versions-title').textContent") == "a harbor|false|3 versions by chat. Touch one to use it.")
        try await shoot(view, "19-phone-versions")
        _ = try await script(view, "(document.querySelectorAll('#version-list button')[1].click(), 1)")
        #expect(try await script(view, "document.getElementById('prompt').value + '|' + document.getElementById('versions').hidden + '|' + document.getElementById('rewrite-others').hidden + '|' + document.getElementById('rewrite-text').textContent")
            == "\(written[1])|true|false|Rewritten by chat.")
        try await touch(view, "rewrite-others")
        #expect(try await script(view, "document.getElementById('versions').hidden + ' ' + document.querySelectorAll('#version-list button').length") == "false 3")
        try await touch(view, "versions-close")
        #expect(try await script(view, "document.getElementById('prompt').value + '|' + document.getElementById('versions').hidden + '|' + document.getElementById('rewrite-note').hidden") == "a harbor|true|true")
    }

    @Test func theModelsTabFindsAndDownloadsInABrowser() async throws {
        let hub = StandInHub()
        let repository = try await hub.start()
        let writer = try place.addWriter("writer"), other = try place.addWriter("other"), painter = try place.addPainter("painter")
        app.settings.selectedModelPath = writer.id
        app.settings.images.selectedModelPath = painter.id
        app.settings.repositories = [repository]
        for id in app.downloads.keys { app.cancelDownload(id) }
        app.finishedDownloads = []
        let (view, window) = try await openPage()
        defer {
            window.orderOut(nil)
            app.settings.phone.isOn = false
            hub.stop()
            for id in app.downloads.keys { app.cancelDownload(id) }
            try? FileManager.default.removeItem(at: AppPaths.models.appendingPathComponent(DownloadJob.sanitize(repository.name)))
        }
        func names(_ list: String) -> String { "[...document.querySelectorAll('#\(list) .name')].map(item => item.textContent).join()" }

        // What is on the Mac, with the one in use marked, and another chosen from the phone.
        try await touch(view, "tab-models")
        try await untilScript(view, names("chat-models") + " + '|' + " + names("image-models") + " + '|' + document.querySelectorAll('#chat-models .item.on').length", is: "writer,other|painter|1")
        #expect(try await script(view, "document.getElementById('mac-facts').textContent").contains(app.hardware.summary))
        try await shoot(view, "20-phone-models")
        _ = try await script(view, "(document.querySelector('#chat-models .item:not(.on) button').click(), 1)")
        try await place.until { app.settings.selectedModelPath == other.id }
        try await untilScript(view, "document.querySelector('#chat-models .item.on .name').textContent", is: "other")

        // Found on the hub, by the Mac.
        try await touch(view, "models-find")
        try await untilScript(view, "document.getElementById('find').hidden + ' ' + document.getElementById('find-hub').selectedOptions[0].textContent + ' ' + " + names("find-list"), is: "false Stand-in Hub Tiny-GGUF")
        #expect(try await script(view, "[...document.getElementById('find-kind').options].map(item => item.value).join()") == "chat,image,addon")
        try await shoot(view, "20-phone-find")

        // Opened, its versions are listed, and one is chosen: the Mac downloads it and the page shows how far it has got.
        _ = try await script(view, "(document.querySelector('#find-list button').click(), 1)")
        try await untilScript(view, "document.getElementById('model-sheet').open + ' ' + document.querySelectorAll('#model-versions .item').length + ' ' + document.querySelectorAll('#model-versions button.main').length", is: "true 2 2")
        #expect(try await script(view, "document.getElementById('model-name').textContent") == "Tiny-GGUF")
        try await shoot(view, "20-phone-model")
        hub.hold()
        _ = try await script(view, "(document.querySelector('#model-versions button.main').click(), 1)")
        try await place.until { app.downloads.count == 1 }
        let id = try #require(app.downloads.keys.first)
        try await untilScript(view, "document.querySelectorAll('#model-versions progress').length + ' ' + document.querySelector('#model-versions .item .row button').textContent + ' ' + document.getElementById('models-coming').textContent",
                              is: "1 Stop Downloads · 1")
        try await shoot(view, "20-phone-downloading")

        // The list of downloads has it, and it can be stopped there.
        try await touch(view, "close-model")
        try await touch(view, "models-coming")
        try await untilScript(view, "document.getElementById('coming').hidden + ' ' + " + names("download-list") + " + ' ' + document.querySelectorAll('#download-list progress').length", is: "false Tiny · Q4_K_M 1")
        try await shoot(view, "20-phone-downloads")
        _ = try await script(view, "(document.querySelector('#download-list .row button').click(), 1)")
        try await place.until { app.downloads[id] == nil }
        try await untilScript(view, "document.querySelectorAll('#download-list .item').length + ' ' + document.getElementById('models-coming').textContent", is: "0 Downloads")
        hub.release()

        // Chosen again and let through, it gets done and is listed as done.
        try await touch(view, "models-find")
        _ = try await script(view, "(document.querySelector('#find-list button').click(), 1)")
        try await untilScript(view, "document.getElementById('model-sheet').open + ' ' + document.querySelectorAll('#model-versions button.main').length", is: "true 2")
        _ = try await script(view, "(document.querySelector('#model-versions button.main').click(), 1)")
        try await place.until { app.finishedDownloads.map(\.id) == [id] }
        try await touch(view, "close-model")
        try await touch(view, "models-coming")
        try await untilScript(view, "document.getElementById('finished-title').hidden + ' ' + " + names("finished-list"), is: "false Tiny · Q4_K_M")
        #expect(FileManager.default.fileExists(atPath: DownloadJob.folder(repository: repository, modelID: StandInHub.modelID).appendingPathComponent("Tiny-Q4_K_M.gguf").path))
    }
}
