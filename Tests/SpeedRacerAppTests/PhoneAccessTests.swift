import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import SpeedRacer
@testable import SpeedRacerCore

/// The page a phone uses the app through: who is let in, and that a message and a picture asked for there are made here.
/// Most of it asks the app directly, as the server would. One test opens the server and loads the page in WebKit.
extension WorkflowCenterTests {
    @MainActor
    @Suite struct Phone {
        private let place: WorkflowPlace
        private var app: AppState { place.app }
        private var engines: StandInEngines { place.engines }
        private let key = WebKey.make()

        init() async throws {
            place = try await WorkflowPlace()
            // The server stays off: the key is all that answering needs.
            app.settings.phone.key = key
        }

        private struct Answer {
            var response: WebResponse
            var status: Int { response.status }
            var fields: [String: Any] { ((try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]) ?? [:] }
            var text: String { String(decoding: response.body, as: UTF8.self) }
            var problem: String { fields["error"] as? String ?? "" }
        }

        /// Asks as a browser would, with the request written out and read back in.
        private func ask(_ method: String, _ target: String, _ body: [String: Any]? = nil, cookie: String?, fromPage: Bool = true,
                         headers: [String: String] = [:], file: Data? = nil) async throws -> Answer {
            let data = try file ?? body.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data()
            var head = "\(method) \(target) HTTP/1.1\r\nHost: mac.local\r\n"
            for (name, value) in headers { head += "\(name): \(value)\r\n" }
            if let cookie { head += "Cookie: \(PhoneAccess.cookie)=\(cookie)\r\n" }
            if method != "GET", fromPage { head += "X-SpeedRacer: 1\r\n" }
            head += "Content-Length: \(data.count)\r\n\r\n"
            guard case .request(let request) = WebRequestParser.parse(Data(head.utf8) + data) else { throw EngineError("The request could not be read.") }
            return Answer(response: await app.phone.answer(request))
        }

        private func get(_ target: String) async throws -> Answer { try await ask("GET", target, cookie: key) }
        private func post(_ target: String, _ body: [String: Any] = [:]) async throws -> Answer { try await ask("POST", target, body, cookie: key) }

        @Test func onlyAPhoneWithTheKeyIsLetIn() async throws {
            let picture = try place.addPicture("A harbor")
            for target in ["/", "/api/state", "/api/pictures", "/picture?id=\(picture.id)", "/?key=wrong", "/?key="] {
                #expect(try await ask("GET", target, cookie: nil).status == 401, "\(target)")
                #expect(try await ask("GET", target, cookie: "wrong").status == 401, "\(target)")
            }
            #expect(try await ask("POST", "/api/chat/stop", cookie: nil).status == 401)
            // What it is told then holds nothing of the user's.
            let locked = try await ask("GET", "/", cookie: nil)
            #expect(locked.text.contains("not connected") && !locked.text.contains(key) && !locked.text.contains("app.js"))
            // The page's looks and script are for anyone.
            #expect(try await ask("GET", "/app.css", cookie: nil).status == 200)
            #expect(try await ask("GET", "/app.js", cookie: nil).response.headers["Content-Type"] == "text/javascript; charset=utf-8")

            // The link from the code hands over the key, which the phone keeps where scripts and other sites cannot get at it.
            let welcome = try await ask("GET", "/?key=\(key)", cookie: nil)
            #expect(welcome.status == 200 && !welcome.text.contains(key) && welcome.text.contains("url=/"))
            #expect(welcome.response.headers["Set-Cookie"] == "\(PhoneAccess.cookie)=\(key); Max-Age=31536000; Path=/; HttpOnly; SameSite=Strict")

            #expect(try await get("/").text.contains("<script src=\"/app.js\"></script>"))
            #expect(try await get("/api/state").fields["chats"] != nil)
            #expect(try await get("/picture?id=\(picture.id)").response.body == StandInEngines.png)
            #expect(try await get("/nowhere").status == 404)
            // Another site can have the browser send a request, but not one that says it is the page's.
            let forged = try await ask("POST", "/api/chats/new", cookie: key, fromPage: false)
            #expect(forged.status == 403)

            // A new key shuts out the phones that had the old one, and with no key nobody gets in.
            app.settings.phone.key = WebKey.make()
            #expect(try await get("/api/state").status == 401)
            app.settings.phone.key = ""
            #expect(try await ask("GET", "/api/state", cookie: "").status == 401)
            #expect(try await ask("GET", "/?key=", cookie: nil).status == 401)
        }

        @Test func aMessageFromAPhoneIsAnsweredInItsChat() async throws {
            var state = try await get("/api/state").fields
            #expect((state["problem"] as? String)?.contains("no chat model") == true)
            let writer = try place.addWriter("writer")
            app.settings.selectedModelPath = writer.id
            state = try await get("/api/state").fields
            #expect(state["problem"] is NSNull && state["model"] as? String == writer.id && (state["models"] as? [[String: String]])?.map { $0["name"] } == ["writer"])

            // The window is on a chat of its own, and stays there.
            app.newConversation()
            app.send("From the Mac")
            try await place.until { app.generatingConversationID == nil }
            let shownOnMac = app.selectedConversationID
            let id = try #require(try await post("/api/chats/new").fields["id"] as? String)
            #expect(id != shownOnMac?.uuidString)

            // Letters that take more than one byte, since the phone asks for the rest of an answer by bytes.
            let words = "Ein Leuchtturm — schön, très bien ✓✓ 🌊🌊"
            engines.setAnswer(words)
            engines.hold(.writing)
            #expect(try await post("/api/chat/send", ["id": id, "text": "  "]).status == 400)
            #expect(try await post("/api/chat/send", ["id": UUID().uuidString, "text": "Hello"]).status == 404)
            #expect(try await post("/api/chat/send", ["id": id, "text": "Hello"]).status == 200)
            let second = try await post("/api/chat/send", ["id": id, "text": "And again"])
            #expect(second.status == 409 && second.problem.contains("another answer"))

            let chat = try await get("/api/chat?id=\(id)").fields
            let messages = try #require(chat["messages"] as? [[String: Any]])
            #expect(chat["generating"] as? Bool == true && messages.count == 2 && messages[0]["content"] as? String == "Hello")
            let reply = try #require(messages[1]["id"] as? String)
            var content = messages[1]["content"] as? String ?? "", bytes = messages[1]["bytes"] as? Int ?? -1
            var isGenerating = true
            func follow() async throws {
                let tail = try await get("/api/chat/tail?id=\(id)&message=\(reply)&content=\(bytes)&reasoning=0").fields
                #expect(tail["id"] as? String == reply && tail["fresh"] as? Bool == false)
                content += tail["content"] as? String ?? ""
                bytes = tail["bytes"] as? Int ?? -1
                isGenerating = tail["generating"] as? Bool ?? false
            }
            let half = String(Array(words).prefix(words.count / 2))
            while content != half { try await follow() }
            let writing = try await get("/api/state").fields["generating"] as? String
            #expect(bytes == half.utf8.count && isGenerating && writing == id)
            // With nothing new, the phone is told so after a while instead of at once.
            let asked = Date()
            try await follow()
            #expect(content == half && Date().timeIntervalSince(asked) > PhoneAccess.tailPatience * 0.8)
            engines.release(.writing)
            while isGenerating { try await follow() }
            #expect(content == words && bytes == words.utf8.count)

            // A phone that has lost its place is given the whole answer.
            let whole = try await get("/api/chat/tail?id=\(id)&message=\(UUID())&content=7").fields
            #expect(whole["fresh"] as? Bool == true && whole["content"] as? String == words && whole["model"] as? String == "writer")
            // It is the same chat on the Mac, and the window still shows what it showed.
            let conversation = try #require(app.conversations.first { $0.id.uuidString == id })
            #expect(conversation.title == "Hello" && conversation.messages.map(\.content) == ["Hello", words] && app.selectedConversationID == shownOnMac)
            let listed = try #require((try await get("/api/state").fields["chats"] as? [[String: Any]])?.first { $0["id"] as? String == id })
            #expect(listed["title"] as? String == "Hello" && listed["count"] as? Int == 2)

            // Stopped from the phone, an answer keeps what was written.
            engines.hold(.writing)
            #expect(try await post("/api/chat/send", ["id": id, "text": "More"]).status == 200)
            try await place.until { app.conversations.first { $0.id.uuidString == id }?.messages.last?.content == half }
            #expect(try await post("/api/chat/stop").status == 200)
            try await place.until { app.generatingConversationID == nil }
            engines.release(.writing)
            let stopped = try await get("/api/chat?id=\(id)").fields
            #expect(stopped["generating"] as? Bool == false && (stopped["messages"] as? [[String: Any]])?.last?["content"] as? String == half)
        }

        @Test func aPhoneMakesAPictureAndSeesTheGallery() async throws {
            var state = try await get("/api/pictures").fields
            #expect((state["problem"] as? String)?.contains("no image model") == true && state["canMake"] as? Bool == false)
            #expect(try await post("/api/pictures/make", ["prompt": "A harbor"]).status == 409)
            let painter = try place.addPainter("painter")
            #expect(try await post("/api/pictures/model", ["id": "/nowhere.gguf"]).status == 404)
            #expect(try await post("/api/pictures/model", ["id": painter.id]).status == 200)
            state = try await get("/api/pictures").fields
            #expect(state["problem"] is NSNull && state["canMake"] as? Bool == true && state["model"] as? String == painter.id && state["job"] is NSNull)

            engines.hold(.drawing)
            #expect(try await post("/api/pictures/make", ["prompt": " "]).status == 400)
            #expect(try await post("/api/pictures/make", ["prompt": "A harbor"]).status == 200)
            try await place.until { engines.count("drawing painter") == 1 }
            state = try await get("/api/pictures").fields
            let job = try #require(state["job"] as? [String: Any])
            #expect(job["prompt"] as? String == "A harbor" && job["model"] as? String == "painter" && state["canMake"] as? Bool == false)
            #expect(try await post("/api/pictures/make", ["prompt": "Another"]).status == 409)
            engines.release(.drawing)
            try await place.until { !app.images.isWorking }

            state = try await get("/api/pictures").fields
            let pictures = try #require(state["pictures"] as? [[String: Any]])
            let id = try #require(pictures.first?["id"] as? String)
            #expect(pictures.count == 1 && state["total"] as? Int == 1 && pictures[0]["prompt"] as? String == "A harbor" && state["job"] is NSNull)
            let whole = try await get("/picture?id=\(id)")
            #expect(whole.response.body == StandInEngines.png && whole.response.headers["Content-Type"] == "image/png")
            #expect(whole.response.headers["Cache-Control"]?.contains("immutable") == true)
            let small = try await get("/picture?id=\(id)&size=small")
            #expect(small.response.headers["Content-Type"] == "image/jpeg" && small.response.body.prefix(2) == Data([0xFF, 0xD8]))
            // Only pictures of the gallery are given out, by their names there.
            for other in [UUID().uuidString, "..%2F..%2Fsettings.json", ""] { #expect(try await get("/picture?id=\(other)").status == 404) }

            // The next picture can start from one, as in the window, and that can be taken back.
            #expect(try await post("/api/pictures/start", ["id": id]).status == 200)
            state = try await get("/api/pictures").fields
            #expect((state["start"] as? [String: Any])?["id"] as? String == id && state["shapeLocked"] as? Bool == true)
            #expect(app.images.startingPoint?.pictureID.uuidString == id)
            #expect(try await post("/api/pictures/start").status == 200)
            #expect(try await get("/api/pictures").fields["start"] is NSNull && app.images.startingPoint == nil)
            #expect(try await post("/api/pictures/shape", ["shape": "wide"]).status == 200 && app.settings.images.shape == .wide)
            #expect(try await post("/api/pictures/shape", ["shape": "round"]).status == 400)

            // One that is on its way can be stopped from the phone.
            engines.hold(.drawing)
            #expect(try await post("/api/pictures/make", ["prompt": "A storm"]).status == 200)
            try await place.until { engines.count("drawing painter") == 2 }
            #expect(try await post("/api/pictures/stop").status == 200)
            try await place.until { !app.images.isWorking }
            engines.release(.drawing)
            #expect(app.images.pictures.count == 1 && app.images.lastError == nil)
        }

        @Test func aPhoneHasThePromptRewrittenAndChoosesHowAPictureIsUsed() async throws {
            let images = app.images
            let likeness = ImageHelper.likeness.parts(for: .sdxl)
            defer {
                engines.release(.writing)
                engines.release(.drawing)
                engines.setAnswer("A lighthouse at dusk")
                images.clearStartingPoint()
                images.editsFirst = false
                images.draft = ""
                images.helperPartsHere = []
                app.settings.selectedModelPath = nil
                place.removeParts(of: .flux2Klein4B)
                for part in likeness {
                    try? FileManager.default.removeItem(at: part.localURL)
                    try? FileManager.default.removeItem(at: part.folder)
                }
            }
            /// What became of the request with this number, once the Mac says.
            func outcome(of number: String) async throws -> [String: Any] {
                for _ in 0..<200 {
                    if let done = try await get("/api/pictures").fields["rewrite"] as? [String: Any], done["id"] as? String == number { return done }
                    try await Task.sleep(for: .milliseconds(50))
                }
                throw EngineError("The Mac never said what became of the prompt.")
            }

            let painter = try place.addPainter("realPhoto_ponyV04", family: .sdxl)
            #expect(try await post("/api/pictures/model", ["id": painter.id]).status == 200)
            images.draft = "typed on the Mac"

            // There is nothing to rewrite with until a chat model is chosen.
            app.settings.selectedModelPath = nil
            var state = try await get("/api/pictures").fields
            #expect(state["writer"] is NSNull && state["canRewrite"] as? Bool == false && state["rewrite"] is NSNull)
            #expect(try await post("/api/pictures/rewrite", ["prompt": "a harbor"]).status == 409)
            app.settings.selectedModelPath = try place.addWriter("chat").id
            state = try await get("/api/pictures").fields
            #expect(state["writer"] as? String == "chat" && state["canRewrite"] as? Bool == true && state["rewriting"] is NSNull)
            #expect(try await post("/api/pictures/rewrite", ["prompt": " "]).status == 400)

            // The request is answered at once with its number, and the prompt comes with a later look at the pictures.
            engines.setAnswer("1girl, red hair, window, photo")
            engines.hold(.writing)
            let firstAnswer = try await post("/api/pictures/rewrite", ["prompt": "a red-haired woman by a window"])
            let first = try #require(firstAnswer.fields["id"] as? String)
            try await place.until { engines.count("asked chat") == 1 && images.rewrite?.stage == "Writing" }
            state = try await get("/api/pictures").fields
            #expect(state["rewriting"] as? String == "Writing" && state["canRewrite"] as? Bool == false && state["rewrite"] is NSNull)
            #expect(try await post("/api/pictures/rewrite", ["prompt": "another"]).status == 409)
            engines.release(.writing)
            var done = try await outcome(of: first)
            // Written for the image model in use: a Pony model's tags are in front.
            #expect(done["prompt"] as? String == "score_9, score_8_up, score_7_up, 1girl, red hair, window, photo" && done["error"] == nil)
            // What is being written in the window on the Mac is left alone.
            #expect(images.draft == "typed on the Mac" && images.rewritten == nil && images.rewrite == nil)
            #expect(app.waiting.isEmpty && app.claims.isEmpty && app.chatEngineLoans.isEmpty)

            // Stopped from the phone, there is no prompt and no fault.
            engines.hold(.writing)
            let secondAnswer = try await post("/api/pictures/rewrite", ["prompt": "a harbor"])
            let second = try #require(secondAnswer.fields["id"] as? String)
            try await place.until { engines.count("asked chat") == 2 && images.rewrite?.stage == "Writing" }
            #expect(try await post("/api/pictures/rewrite/stop").status == 200)
            done = try await outcome(of: second)
            #expect(done["prompt"] == nil && done["error"] == nil && images.rewrite == nil)
            engines.release(.writing)

            // A starting picture is drawn over by an SDXL model, until its likeness files are on the Mac.
            let harbor = try place.addPicture("A harbor")
            #expect(try await post("/api/pictures/start", ["id": harbor.id.uuidString]).status == 200)
            func start() async throws -> [String: Any] {
                let fields = try await get("/api/pictures").fields
                return try #require(fields["start"] as? [String: Any])
            }
            func ways(_ start: [String: Any]) -> [String] { (start["ways"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String } }
            var point = try await start()
            #expect(point["use"] as? String == "Draws over this picture" && ways(point).isEmpty && (point["note"] as? String)?.contains("likeness files") == true)
            #expect(try await post("/api/pictures/use", ["way": "keep"]).status == 400)

            for part in likeness {
                try FileManager.default.createDirectory(at: part.folder, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: part.localURL.path, contents: nil)
                let handle = try FileHandle(forWritingTo: part.localURL)
                try handle.truncate(atOffset: UInt64(part.bytes))
                try handle.close()
                images.helperPartsHere.insert(part.id)
            }
            point = try await start()
            #expect(point["use"] as? String == "Keeps the look of this picture" && ways(point) == ["keep", "redraw"] && point["way"] as? String == "keep")
            #expect((point["note"] as? String)?.contains("Describe the whole new picture") == true)
            #expect(try await post("/api/pictures/use", ["way": "redraw"]).status == 200 && images.startingPoint?.use == .redraw)
            point = try await start()
            #expect(point["use"] as? String == "Draws over this picture" && point["way"] as? String == "redraw" && point["note"] is NSNull)
            #expect(try await post("/api/pictures/use", ["way": "editFirst"]).status == 400)
            #expect(try await post("/api/pictures/use", ["way": "sideways"]).status == 400)

            // With a model made for editing on the Mac, the two can take turns, and the page is told which picture is on its way.
            try place.addFilmmaker("editor", family: .flux2Klein4B)
            point = try await start()
            #expect(ways(point) == ["keep", "redraw", "editFirst"])
            #expect(try await post("/api/pictures/use", ["way": "editFirst"]).status == 200 && images.editsFirst)
            point = try await start()
            #expect(point["use"] as? String == "editor changes this picture, then realPhoto_ponyV04 draws over the result" && point["way"] as? String == "editFirst")
            engines.hold(.drawing)
            #expect(try await post("/api/pictures/make", ["prompt": "the same harbor at night"]).status == 200)
            try await place.until { engines.count("drawing editor") == 1 }
            let during = try await get("/api/pictures").fields
            let job = try #require(during["job"] as? [String: Any])
            #expect((job["part"] as? String)?.hasPrefix("Picture 1 of 2") == true && job["model"] as? String == "editor")
            engines.release(.drawing)
            try await place.until { !images.isWorking }
            #expect(images.lastError == nil && images.pictures.count == 3 && images.pictures.first?.modelName == "realPhoto_ponyV04")
            #expect(try await post("/api/pictures/use", ["way": "keep"]).status == 200 && !images.editsFirst && images.startingPoint?.use == .keep)
        }

        @Test func aPhoneAddsAPhotoToStartFrom() async throws {
            // A model that only changes pictures, which is the one that cannot do without.
            let editor = try place.addPainter("only-edits", family: .qwenImageEdit)
            #expect(try await post("/api/pictures/model", ["id": editor.id]).status == 200)
            var state = try await get("/api/pictures").fields
            #expect((state["problem"] as? String)?.contains("Add a photo") == true && state["canMake"] as? Bool == false)

            // Only the page of a phone that was let in can add one, and only a picture.
            let photo = try testPhoto(width: 1182, height: 887)
            #expect(try await ask("POST", "/api/pictures/add?name=IMG_7.jpeg", cookie: nil, file: photo).status == 401)
            #expect(try await ask("POST", "/api/pictures/add?name=IMG_7.jpeg", cookie: key, fromPage: false, file: photo).status == 403)
            let refused = try await ask("POST", "/api/pictures/add?name=notes.txt", cookie: key, file: Data("just words".utf8))
            #expect(refused.status == 400 && refused.problem.contains("not a picture"))
            #expect(try await ask("POST", "/api/pictures/add", cookie: key).status == 400)
            #expect(app.images.pictures.isEmpty && app.images.startingPoint == nil)

            let added = try await ask("POST", "/api/pictures/add?name=IMG_7.jpeg", cookie: key, file: photo)
            let id = try #require(added.fields["id"] as? String)
            #expect(added.status == 200 && app.images.startingPoint?.pictureID.uuidString == id)
            state = try await get("/api/pictures").fields
            #expect(state["problem"] is NSNull && state["canMake"] as? Bool == true && (state["start"] as? [String: Any])?["id"] as? String == id)
            let first = try #require((state["pictures"] as? [[String: Any]])?.first)
            #expect(first["id"] as? String == id && first["added"] as? Bool == true && first["prompt"] as? String == "IMG_7")
            #expect(first["width"] as? Int == 1168 && first["height"] as? Int == 880 && first["name"] as? String == "IMG_7.png")
            // What the phone gets back is the copy the Mac keeps.
            #expect(try await get("/picture?id=\(id)").response.body.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
            #expect(try await post("/api/pictures/start").status == 200 && app.images.startingPoint == nil)
        }

        @Test func everyNewPictureIsAlsoSavedToTheChosenFolder() async throws {
            let scratch = try TemporaryFolder()
            let folder = scratch.url.appendingPathComponent("Made here")
            let painter = try place.addPainter("painter")
            app.settings.images.selectedModelPath = painter.id
            func make(_ prompt: String) async throws {
                app.images.generate(prompt)
                try await place.until { !app.images.isWorking }
            }
            // With no folder chosen, the gallery is the only place.
            try await make("A harbor")
            #expect(app.images.pictures.count == 1 && !FileManager.default.fileExists(atPath: folder.path))

            app.settings.images.saveFolder = folder.path
            try await make("A harbor")
            try await make("A harbor")
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["A harbor 2.png", "A harbor.png"])
            #expect(try Data(contentsOf: folder.appendingPathComponent("A harbor 2.png")) == StandInEngines.png)
            #expect(app.images.pictures.count == 3 && app.images.lastError == nil)

            // A picture deleted from the gallery leaves its file in the folder.
            app.images.delete(try #require(app.images.pictures.first))
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)

            // A folder that cannot be written to: the picture is made and kept, and the window says what went wrong.
            let file = scratch.url.appendingPathComponent("a file")
            try Data("x".utf8).write(to: file)
            app.settings.images.saveFolder = file.appendingPathComponent("inside").path
            try await make("A storm")
            #expect(app.images.pictures.first?.request.prompt == "A storm" && app.images.pictures.count == 3)
            #expect(app.images.lastError?.contains("could not be saved") == true)
            // The next one clears it.
            app.settings.images.saveFolder = ""
            try await make("A calm")
            #expect(app.images.lastError == nil)
        }

        @Test func aPhoneMakesAClipAndIsGivenItInParts() async throws {
            let filmmaker = try place.addFilmmaker("filmmaker"), painter = try place.addPainter("painter")
            defer { place.removeParts(of: .wan22) }
            let still = try place.addPicture("A harbor")
            #expect(try await post("/api/pictures/model", ["id": filmmaker.id]).status == 200)
            var state = try await get("/api/pictures").fields
            #expect(state["makesClips"] as? Bool == true && state["length"] as? Int == ClipLength.usual && state["problem"] is NSNull)
            #expect((state["lengths"] as? [[String: Any]])?.compactMap { $0["id"] as? Int } == ClipLength.choices)
            #expect(try await post("/api/pictures/length", ["seconds": 4]).status == 400)
            #expect(try await post("/api/pictures/length", ["seconds": "2"]).status == 400)
            #expect(try await post("/api/pictures/length", ["seconds": 2]).status == 200 && app.settings.images.clipSeconds == 2)
            #expect(try await get("/api/pictures").fields["length"] as? Int == 2)

            #expect(try await post("/api/pictures/make", ["prompt": "A fox runs"]).status == 200)
            try await place.until { !app.images.isWorking }
            #expect(app.images.lastError == nil && engines.lastAskedFor == "vid_gen")
            state = try await get("/api/pictures").fields
            let listed = try #require(state["pictures"] as? [[String: Any]])
            #expect(listed.count == 2 && listed[1]["clip"] is NSNull && listed[1]["name"] as? String == "A harbor.png")
            let id = try #require(listed[0]["id"] as? String)
            #expect(abs((listed[0]["clip"] as? Double ?? 0) - 49.0 / 24) < 0.01 && listed[0]["name"] as? String == "A fox runs.mp4")

            // The video, whole and in the parts a phone's player asks for.
            let file = try Data(contentsOf: try #require(app.images.pictures.first?.clipURL))
            let whole = try await get("/clip?id=\(id)")
            #expect(whole.status == 200 && whole.response.body == file && whole.response.headers["Content-Type"] == "video/mp4")
            #expect(whole.response.headers["Accept-Ranges"] == "bytes" && whole.response.headers["Cache-Control"]?.contains("immutable") == true)
            let start = try await ask("GET", "/clip?id=\(id)", cookie: key, headers: ["Range": "bytes=0-1"])
            #expect(start.status == 206 && start.response.body == file.prefix(2) && start.response.headers["Content-Range"] == "bytes 0-1/\(file.count)")
            let end = try await ask("GET", "/clip?id=\(id)", cookie: key, headers: ["Range": "bytes=\(file.count - 10)-"])
            #expect(end.status == 206 && end.response.body == file.suffix(10))
            #expect(try await ask("GET", "/clip?id=\(id)", cookie: key, headers: ["Range": "bytes=\(file.count)-"]).status == 416)
            // Its first frame stands for it wherever a picture is asked for.
            let poster = try await get("/picture?id=\(id)")
            #expect(poster.response.headers["Content-Type"] == "image/png" && poster.response.body.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
            #expect(try await get("/picture?id=\(id)&size=small").response.body.prefix(2) == Data([0xFF, 0xD8]))
            // Only clips of the gallery are given out, and only to a phone that was let in.
            for other in [still.id.uuidString, UUID().uuidString, "..%2F..%2Fsettings.json", ""] { #expect(try await get("/clip?id=\(other)").status == 404, "\(other)") }
            #expect(try await ask("GET", "/clip?id=\(id)", cookie: nil).status == 401)

            // The next clip can carry on from it, and a model that makes pictures draws over where it ends.
            #expect(try await post("/api/pictures/start", ["id": id]).status == 200)
            state = try await get("/api/pictures").fields
            #expect(((state["start"] as? [String: Any])?["use"] as? String)?.contains("carries on") == true && state["shapeLocked"] as? Bool == true)
            #expect(try await post("/api/pictures/model", ["id": painter.id]).status == 200)
            state = try await get("/api/pictures").fields
            #expect(((state["start"] as? [String: Any])?["use"] as? String)?.contains("last frame") == true && state["makesClips"] as? Bool == false)
            app.images.clearStartingPoint()
        }

        @Test func aClipPlaysInABrowser() async throws {
            _ = NSApplication.shared
            let filmmaker = try place.addFilmmaker("filmmaker")
            defer { place.removeParts(of: .wan22) }
            app.settings.images.selectedModelPath = filmmaker.id
            app.settings.images.clipSeconds = 2
            try await place.addClip("A fox runs through snow")

            let finder = WebServer { _ in .problem(404, "") }
            let port = Int(try await finder.start(port: 0))
            finder.stop()
            try await Task.sleep(for: .milliseconds(200))
            var phone = PhoneSettings()
            (phone.isOn, phone.port, phone.key) = (true, port, key)
            app.settings.phone = phone
            defer { app.settings.phone.isOn = false }
            try await place.until { app.phone.status == .on(port: port) }

            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.userContentController.addUserScript(WKUserScript(
                source: "Object.defineProperty(document, 'hidden', { get: () => false }); localStorage.setItem('tab', 'pictures');",
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
            let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 390, height: 844), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            view.load(URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/?key=\(key)"))))
            try await untilScript(view, "location.search === '' && !!document.getElementById('make')", is: "true")
            _ = try await script(view, "(document.getElementById('tab-pictures').click(), 1)")

            // The page speaks of clips while a model that makes them is chosen, and marks the clip in the gallery.
            try await untilScript(view, "document.getElementById('make').textContent + ' ' + document.getElementById('length').hidden + ' ' + document.getElementById('length').value",
                                  is: "Make Clip false 2")
            try await untilScript(view, "[...document.querySelectorAll('#gallery .clip')].map(item => item.textContent).join()", is: "▶ 2 s")
            try await shoot(view, "18-phone-clips")

            // Opened, it is a video that the browser can play: it has read how large and how long it is from the Mac.
            _ = try await script(view, "(document.querySelector('#gallery button').click(), 1)")
            try await untilScript(view, "document.getElementById('viewer').open + ' ' + document.getElementById('viewer-title').textContent + ' ' + document.getElementById('viewer-clip').hidden + ' ' + document.getElementById('viewer-picture').hidden",
                                  is: "true Clip false true")
            try await untilScript(view, "document.getElementById('viewer-clip').videoWidth + 'x' + document.getElementById('viewer-clip').videoHeight", is: "64x48")
            let length = Double(try await script(view, "document.getElementById('viewer-clip').duration")) ?? 0
            #expect(abs(length - Double(StandInEngines.clipFrames) / Double(StandInEngines.clipRate)) < 0.1)
            #expect(try await script(view, "document.getElementById('viewer-save').hidden + ' ' + document.getElementById('viewer-save').download") == "false A fox runs through snow.mp4")
            #expect(try await script(view, "document.getElementById('viewer-facts').textContent").contains("2 s long"))
            try await shoot(view, "18-phone-clip")

            // Asked for there, a clip of the length chosen there is made here.
            _ = try await script(view, "(document.getElementById('close-viewer').click(), 1)")
            try await untilScript(view, "document.getElementById('viewer').open + ' ' + document.getElementById('viewer-clip').getAttribute('src')", is: "false null")
            _ = try await script(view, "(document.getElementById('length').value = '5', document.getElementById('length').onchange(), 1)")
            try await place.until { app.settings.images.clipSeconds == 5 }
            _ = try await script(view, "(document.getElementById('prompt').value = 'A heron lands', document.getElementById('prompt-form').requestSubmit(), 1)")
            try await untilScript(view, "document.getElementById('viewer').open + ' ' + document.getElementById('viewer-prompt').textContent", is: "true A heron lands")
            #expect(app.images.pictures.first?.request.frames == 121 && engines.lastRequest(.drawing)?["video_frames"] as? Int == 121)
            app.settings.phone.isOn = false
            try await place.until { app.phone.status == .off }
        }

        @Test func theCodeInSettingsReadsAsTheLink() throws {
            var phone = PhoneSettings()
            phone.key = key
            let link = phone.link(host: "Some-Mac.local")
            let code = try #require(QRCode.image(for: link)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            // Read back as a phone's camera would, from the code at the size it is shown.
            let shown = CIImage(cgImage: code).transformed(by: CGAffineTransform(scaleX: 8, y: 8)).samplingNearest()
            let reader = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
            #expect((reader.features(in: shown) as? [CIQRCodeFeature])?.map(\.messageString) == [link])
        }

        // MARK: In a browser

        private func script(_ view: WKWebView, _ source: String) async throws -> String {
            try await withCheckedThrowingContinuation { continuation in
                view.evaluateJavaScript("String(\(source))") { value, error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: value as? String ?? "") }
                }
            }
        }

        private func untilScript(_ view: WKWebView, _ source: String, is wanted: String) async throws {
            var last = ""
            for _ in 0..<600 {
                last = (try? await script(view, source)) ?? ""
                if last == wanted { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            Issue.record("\(source) stayed “\(last)”, not “\(wanted)”.")
            throw CancellationError()
        }

        private var shots: URL? {
            ProcessInfo.processInfo.environment["SPEEDRACER_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        }

        private func save(_ image: NSImage?, _ name: String) throws {
            guard let shots, let tiff = image?.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
            try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
            try png.write(to: shots.appendingPathComponent("\(name).png"))
        }

        private func shoot(_ view: WKWebView, _ name: String) async throws {
            guard shots != nil else { return }
            try await Task.sleep(for: .milliseconds(400))
            let image: NSImage? = await withCheckedContinuation { continuation in
                view.takeSnapshot(with: nil) { image, _ in continuation.resume(returning: image) }
            }
            try save(image, name)
        }

        @Test func thePageWorksInABrowser() async throws {
            _ = NSApplication.shared
            let writer = try place.addWriter("writer"), painter = try place.addPainter("painter")
            app.settings.selectedModelPath = writer.id
            app.settings.images.selectedModelPath = painter.id
            try place.addPicture("A lighthouse on a cliff")

            // A port that is free: one the system hands out, given back at once.
            let finder = WebServer { _ in .problem(404, "") }
            let port = Int(try await finder.start(port: 0))
            finder.stop()
            try await Task.sleep(for: .milliseconds(200))
            var phone = PhoneSettings()
            (phone.isOn, phone.port, phone.key) = (true, port, key)
            app.settings.phone = phone
            defer { app.settings.phone.isOn = false }
            try await place.until { app.phone.status == .on(port: port) }
            // Once it is on, it finds out whether it can be reached from the network, one way or the other.
            try await place.until { app.phone.reach != .checking }

            // Over the network it is as closed as it is when asked directly.
            let session = URLSession(configuration: .ephemeral)
            let home = try #require(URL(string: "http://127.0.0.1:\(port)/"))
            let (lockedPage, refusal) = try await session.data(from: home)
            #expect((refusal as? HTTPURLResponse)?.statusCode == 401 && String(decoding: lockedPage, as: UTF8.self).contains("not connected"))
            #expect(((try await session.data(from: home.appendingPathComponent("api/state"))).1 as? HTTPURLResponse)?.statusCode == 401)

            // A phone's browser: the size of a phone, with nothing kept from before.
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            // The window is kept off the screen, where a page counts as put away and would stop keeping up. This one is told it is in sight.
            configuration.userContentController.addUserScript(WKUserScript(
                source: "Object.defineProperty(document, 'hidden', { get: () => false });", injectionTime: .atDocumentStart, forMainFrameOnly: true))
            let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 390, height: 844), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }

            // The link from the code lets it in and leaves the key out of the address.
            view.load(URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/?key=\(key)"))))
            try await untilScript(view, "location.search === '' && !!document.getElementById('send') && document.getElementById('chat-model').value !== ''", is: "true")
            #expect(try await script(view, "document.getElementById('chat-model').selectedOptions[0].textContent") == "writer")
            #expect(try await script(view, "document.cookie") == "")
            try await shoot(view, "17-phone-empty")

            // A message written there is answered here and shown there.
            engines.setAnswer("A lighthouse at dusk.\n```\nlet light = true\n```\nThat is all.")
            _ = try await script(view, "(document.getElementById('message').value = 'Hello from the phone', document.getElementById('composer').requestSubmit(), 1)")
            try await untilScript(view, "[...document.querySelectorAll('.message.assistant .words')].map(item => item.textContent).join('|')", is: "A lighthouse at dusk.|That is all.")
            #expect(try await script(view, "document.querySelector('.message.user').textContent") == "Hello from the phone")
            #expect(try await script(view, "document.querySelector('.message.assistant pre').textContent") == "let light = true")
            #expect(try await script(view, "document.querySelector('.message.assistant .facts').textContent").hasPrefix("writer"))
            try await untilScript(view, "document.getElementById('send').textContent + document.getElementById('send').disabled", is: "Sendfalse")
            let conversation = try #require(app.conversations.first { $0.title == "Hello from the phone" })
            #expect(conversation.messages.count == 2 && conversation.messages[1].error == nil)
            try await shoot(view, "17-phone-chat")

            // What a model writes is shown as text, whatever it looks like.
            engines.setAnswer("<img src=x onerror=\"document.title='broken in'\"><b>bold</b>")
            _ = try await script(view, "(document.getElementById('message').value = 'Again', document.getElementById('composer').requestSubmit(), 1)")
            try await untilScript(view, "[...document.querySelectorAll('.message.assistant')].map(item => item.querySelector('.words')?.textContent)[1]",
                                  is: "<img src=x onerror=\"document.title='broken in'\"><b>bold</b>")
            try await untilScript(view, "document.getElementById('send').textContent + document.getElementById('send').disabled", is: "Sendfalse")
            #expect(try await script(view, "document.title + document.querySelectorAll('.message img, .message b').length") == "SpeedRacer0")

            // The chat is in the list, and is the one that opens when the page is opened again.
            _ = try await script(view, "(document.getElementById('open-chats').click(), 1)")
            try await untilScript(view, "[...document.querySelectorAll('#chat-list button.on')].map(item => item.textContent).join()", is: "Hello from the phone")
            try await shoot(view, "17-phone-chats")
            _ = try await script(view, "(document.getElementById('close-chats').click(), 1)")
            view.reload()
            try await untilScript(view, "document.querySelectorAll('.message').length", is: "4")

            // A picture asked for there is made here, and shown there when it is done.
            _ = try await script(view, "(document.getElementById('tab-pictures').click(), 1)")
            try await untilScript(view, "document.querySelectorAll('#gallery img').length + ' ' + document.getElementById('make').disabled", is: "1 false")
            #expect(try await script(view, "document.getElementById('picture-model').selectedOptions[0].textContent") == "painter")
            engines.hold(.drawing)
            _ = try await script(view, "(document.getElementById('prompt').value = 'A harbor in fog', document.getElementById('prompt-form').requestSubmit(), 1)")
            try await untilScript(view, "document.getElementById('job').hidden + ' ' + document.getElementById('job-prompt').textContent", is: "false A harbor in fog")
            try await shoot(view, "17-phone-making")
            engines.release(.drawing)
            try await untilScript(view, "document.getElementById('viewer').open + ' ' + document.getElementById('viewer-prompt').textContent", is: "true A harbor in fog")
            try await untilScript(view, "document.querySelectorAll('#gallery img').length + ' ' + document.getElementById('viewer-picture').naturalWidth", is: "2 64")
            #expect(app.images.pictures.first?.request.prompt == "A harbor in fog")
            try await shoot(view, "17-phone-picture")

            // From the picture, the next one can start from it.
            _ = try await script(view, "(document.getElementById('viewer-start').click(), 1)")
            try await untilScript(view, "document.getElementById('viewer').open + ' ' + document.getElementById('start').hidden", is: "false false")
            #expect(app.images.startingPoint?.pictureID == app.images.pictures.first?.id)
            try await shoot(view, "17-phone-images")

            // The chat model rewrites what was typed there for the image model, and what was typed can be had back.
            engines.setAnswer("Prompt: a harbor at night, lit windows, photograph")
            try await untilScript(view, "document.getElementById('rewrite').hidden + ' ' + document.getElementById('rewrite').disabled", is: "false false")
            _ = try await script(view, "(document.getElementById('prompt').value = 'a harbor at night', document.getElementById('rewrite').click(), 1)")
            try await untilScript(view, "document.getElementById('prompt').value + '|' + document.getElementById('rewrite-back').hidden + '|' + document.getElementById('rewrite-text').textContent",
                                  is: "a harbor at night, lit windows, photograph|false|Rewritten by writer.")
            #expect(try await script(view, "document.getElementById('prompt').readOnly + ' ' + document.getElementById('rewrite').textContent") == "false Rewrite")
            try await shoot(view, "17-phone-rewritten")
            _ = try await script(view, "(document.getElementById('rewrite-back').click(), 1)")
            #expect(try await script(view, "document.getElementById('prompt').value + '|' + document.getElementById('rewrite-note').hidden") == "a harbor at night|true")
            _ = try await script(view, "(document.getElementById('prompt').value = '', 1)")

            // A photo chosen on the phone is made small there, sent, and started from. This one is drawn in the page, larger than is kept.
            _ = try await script(view, "(document.getElementById('close-viewer').click(), 1)")
            _ = try await script(view, """
                ((async () => {
                  const canvas = document.createElement('canvas');
                  canvas.width = 2400; canvas.height = 1800;
                  const paper = canvas.getContext('2d');
                  paper.fillStyle = '#c0392b'; paper.fillRect(0, 0, 2400, 1800);
                  paper.fillStyle = '#f5d76e'; paper.fillRect(800, 500, 800, 800);
                  const blob = await new Promise(done => canvas.toBlob(done, 'image/png'));
                  await addPhoto(new File([blob], 'IMG_7.png', { type: 'image/png' }));
                })(), 1)
                """)
            try await untilScript(view, "document.querySelectorAll('#gallery img').length + ' ' + document.getElementById('start').hidden + ' ' + document.getElementById('add-photo').disabled", is: "3 false false")
            let photo = try #require(app.images.pictures.first)
            #expect(photo.isAdded && photo.title == "IMG_7" && app.images.startingPoint?.pictureID == photo.id)
            #expect((photo.request.width, photo.request.height) == (1168, 880))
            #expect(try await script(view, "document.getElementById('picture-problem').hidden") == "true")
            try await shoot(view, "17-phone-photo")
            // In the viewer it is told apart from the pictures made here, and has no prompt to use again.
            _ = try await script(view, "(document.querySelector('#gallery button').click(), 1)")
            try await untilScript(view, "document.getElementById('viewer').open + ' ' + document.getElementById('viewer-prompt-again').hidden + ' ' + document.getElementById('viewer-facts').textContent",
                                  is: "true true A picture of your own · 1168 × 880")
            _ = try await script(view, "(document.getElementById('close-viewer').click(), 1)")

            // The tab in Settings, with the code that a phone scans, and as it is when the firewall is in the way.
            for (reach, name) in [(PhoneAccess.Reach.open, "7-settings-phone"), (.blocked, "7-settings-phone-blocked")] where shots != nil {
                let host = NSHostingView(rootView: PhoneSettingsTab().environment(app).frame(width: 620, height: 760).background(Color(nsColor: .windowBackgroundColor)))
                let settings = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 620, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
                settings.contentView = host
                settings.orderFrontRegardless()
                // The tab looks for itself when it is opened. What it is to show is set once it has.
                try await Task.sleep(for: .milliseconds(300))
                try await place.until { app.phone.reach != .checking }
                app.phone.show(reach: reach)
                try await Task.sleep(for: .seconds(1))
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let picture = NSImage(size: host.bounds.size)
                picture.addRepresentation(bitmap)
                try save(picture, name)
                settings.orderOut(nil)
            }

            // Turned off, it is gone, and the page says that the Mac is not answering.
            app.settings.phone.isOn = false
            try await place.until { app.phone.status == .off && app.phone.reach == .unknown }
            try await Task.sleep(for: .milliseconds(200))
            await #expect(throws: (any Error).self) { try await session.data(from: home) }
            try await untilScript(view, "document.getElementById('offline').hidden", is: "false")
            app.images.clearStartingPoint()
        }
    }
}
