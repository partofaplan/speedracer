import Foundation
import Testing
@testable import SpeedRacerCore

/// The web server a phone's page comes from: reading requests, writing answers, and the key.
struct PhoneTests {
    private func parse(_ text: String) -> WebRequestParser.Outcome { WebRequestParser.parse(Data(text.utf8)) }

    @Test func readsARequestOnceAllOfItHasArrived() throws {
        let whole = "POST /api/chat/send?id=A%20b&note=one+two HTTP/1.1\r\nHost: mac.local:8377\r\nCookie: other=1; speedracer_key=abc\r\n"
            + "X-SpeedRacer: 1\r\nContent-Length: 17\r\n\r\n{\"text\":\"héllo\"}"
        // It comes in pieces: nothing is made of it until the last is there.
        let bytes = Data(whole.utf8)
        for cut in [0, 10, 60, bytes.count - 1] { #expect(WebRequestParser.parse(bytes.prefix(cut)) == .incomplete) }
        guard case .request(let request) = WebRequestParser.parse(bytes) else { Issue.record("It was not read."); return }
        #expect(request.method == "POST" && request.path == "/api/chat/send")
        #expect(request.query == ["id": "A b", "note": "one two"])
        #expect(request.headers["host"] == "mac.local:8377" && request.headers["x-speedracer"] == "1")
        #expect(request.cookie("speedracer_key") == "abc" && request.cookie("other") == "1" && request.cookie("none") == nil)
        #expect(request.fields["text"] as? String == "héllo")

        guard case .request(let plain) = parse("GET / HTTP/1.1\r\nHost: x\r\n\r\n") else { Issue.record("It was not read."); return }
        #expect(plain.path == "/" && plain.query.isEmpty && plain.body.isEmpty && plain.fields.isEmpty)
    }

    @Test func turnsDownWhatItDoesNotTake() {
        #expect(parse("hello\r\n\r\n") == .refused(400))
        #expect(parse("GET http://elsewhere/ HTTP/1.1\r\n\r\n") == .refused(400))
        #expect(parse("GET / HTTP/1.1\r\nno colon here\r\n\r\n") == .refused(400))
        #expect(parse("GET /%zz HTTP/1.1\r\n\r\n") == .refused(400))
        #expect(parse("POST / HTTP/1.1\r\nContent-Length: -4\r\n\r\n") == .refused(400))
        #expect(parse("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n") == .refused(501))
        // A body that is too long is turned down before any of it is read.
        #expect(parse("POST / HTTP/1.1\r\nContent-Length: \(WebRequestParser.bodyLimit + 1)\r\n\r\n") == .refused(413))
        #expect(parse("GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: WebRequestParser.headerLimit)) == .refused(431))
        #expect(parse("GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: WebRequestParser.headerLimit) + "\r\n\r\n") == .refused(431))
    }

    @Test func everyAnswerSaysHowItMayBeUsed() throws {
        let text = try #require(String(data: WebResponse.problem(404, "Not\r\nhere").serialized(), encoding: .utf8))
        #expect(text.hasPrefix("HTTP/1.1 404 Not Found\r\n") && text.hasSuffix("\r\n\r\n{\"error\":\"Not\\r\\nhere\"}"))
        for line in ["Connection: close", "Cache-Control: no-store", "X-Content-Type-Options: nosniff", "Content-Length: 23", "Content-Type: application/json; charset=utf-8"] {
            #expect(text.contains("\r\n\(line)\r\n"), "\(line)")
        }
        #expect(text.contains("Content-Security-Policy: default-src 'self'") && text.contains("frame-ancestors 'none'"))
        // A picture may be kept by the browser. A header never brings a line of its own.
        var kept = WebResponse.kept(Data([1, 2]), type: "image/png")
        kept.headers["X-Note"] = "one\r\nSet-Cookie: stolen=1"
        let head = try #require(String(data: kept.serialized().dropLast(2), encoding: .utf8))
        #expect(head.contains("Cache-Control: private, max-age=31536000, immutable\r\n") && !head.contains("\r\nSet-Cookie"))
    }

    @Test func aKeyIsLongAndOnlyItselfMatches() {
        let key = WebKey.make()
        #expect(key.count == 43 && key != WebKey.make())
        #expect(key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        #expect(WebKey.matches(key, key))
        for wrong in [nil, "", String(key.dropLast()), key + "a", String(key.dropFirst()) + "a", WebKey.make()] { #expect(!WebKey.matches(wrong, key)) }
        // Without a key nobody is let in, not even with nothing.
        #expect(!WebKey.matches("", "") && !WebKey.matches(nil, ""))
    }

    @Test func settingsFromBeforeThePageKeepItOff() throws {
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"contextSize": 4096}"#.utf8))
        #expect(old.phone == PhoneSettings() && !old.phone.isOn && old.phone.key.isEmpty && old.phone.port == 8377 && old.images.saveFolder.isEmpty)
        var phone = PhoneSettings()
        phone.key = "abc"
        #expect(phone.link(host: "mac.local") == "http://mac.local:8377/?key=abc")
        let partial = try JSONDecoder().decode(PhoneSettings.self, from: Data(#"{"isOn": true}"#.utf8))
        #expect(partial.isOn && partial.port == 8377 && !partial.keepsAwake)
    }

    @Test func servesRequestsOverTheNetwork() async throws {
        let server = WebServer { request in
            if request.path == "/slow" { try? await Task.sleep(for: .milliseconds(150)) }
            return .json(["method": request.method, "path": request.path, "said": request.fields["said"] as? String ?? "", "q": request.query["q"] ?? ""])
        }
        let port = try await server.start(port: 0)
        defer { server.stop() }
        #expect(port > 0)
        let session = URLSession(configuration: .ephemeral)
        func ask(_ path: String, body: String? = nil) async throws -> (Int, [String: String]) {
            var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)\(path)")))
            if let body {
                request.httpMethod = "POST"
                request.httpBody = Data(body.utf8)
            }
            let (data, response) = try await session.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, try #require(try JSONSerialization.jsonObject(with: data) as? [String: String]))
        }
        let got = try await ask("/a%20page?q=1")
        #expect(got.0 == 200 && got.1 == ["method": "GET", "path": "/a page", "said": "", "q": "1"])
        let posted = try await ask("/say", body: #"{"said": "hello"}"#)
        #expect(posted.1["method"] == "POST" && posted.1["said"] == "hello")
        // Several at once, one of them slow: each has its own answer.
        async let slow = ask("/slow"), first = ask("/1"), second = ask("/2")
        let paths = try await [slow.1["path"], first.1["path"], second.1["path"]]
        #expect(paths == ["/slow", "/1", "/2"])

        // The port is free again once the server has stopped, and a second server cannot have one that is taken.
        let other = WebServer { _ in .problem(404, "") }
        await #expect(throws: (any Error).self) { try await other.start(port: port) }
        server.stop()
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await other.start(port: port) == port)
        other.stop()
    }

    @Test func aPictureIsSavedUnderItsPromptAndNeverOverAnother() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sr-export-\(UUID().uuidString)/Pictures of mine")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let picture = GeneratedImage(request: ImageRequest(prompt: "A harbor at dusk: boats/nets", width: 512, height: 512, steps: 4, guidance: 1, seed: 1),
                                     modelName: "Test", modelPath: "/test.gguf")
        // The folder is made on the way.
        let first = try ImageStore.export(picture, data: Data([1]), to: folder)
        let second = try ImageStore.export(picture, data: Data([2]), to: folder)
        let third = try ImageStore.export(picture, data: Data([3]), to: folder)
        #expect([first, second, third].map(\.lastPathComponent) == ["A harbor at dusk boatsnets.png", "A harbor at dusk boatsnets 2.png", "A harbor at dusk boatsnets 3.png"])
        #expect(try Data(contentsOf: first) == Data([1]) && Data(contentsOf: third) == Data([3]))
        // Somewhere that cannot be written to is an error, not a loop.
        #expect(throws: (any Error).self) { try ImageStore.export(picture, data: Data([1]), to: first.appendingPathComponent("inside a file")) }
    }
}
