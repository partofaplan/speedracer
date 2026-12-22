import Darwin
import Foundation
import Testing
@testable import SpeedRacerCore

/// Loading, replacing and giving up on a model, with a small program in place of the engine.
///
/// The engine notes its process id and log in the data folder, so this needs a scratch one.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil), .serialized)
struct EngineLaunchTests {
    /// A program that answers once its model is loaded, which it puts off for as long as there is a file named "hold" beside it.
    private static let standIn = """
        #!/usr/bin/python3 -I
        import http.server, os, sys, time
        folder = os.path.dirname(os.path.abspath(__file__))
        open(os.path.join(folder, "started"), "a").write(f"{os.getpid()}\\n")
        while os.path.exists(os.path.join(folder, "hold")): time.sleep(0.02)
        class Answer(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200); self.send_header("Content-Length", "2"); self.end_headers(); self.wfile.write(b"{}")
            def log_message(self, *words): pass
        http.server.HTTPServer(("127.0.0.1", int(sys.argv[sys.argv.index("--port") + 1])), Answer).serve_forever()
        """

    private let folder: URL
    private let engine = EngineServer(name: "launch-test-engine")
    private var binary: EngineBinary { EngineBinary(url: folder.appendingPathComponent("engine"), origin: .custom, version: nil) }

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("engine-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent("engine").path, contents: Data(Self.standIn.utf8), attributes: [.posixPermissions: 0o700])
        AppPaths.ensure(AppPaths.root)
    }

    private func model(_ name: String) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try Data("model".utf8).write(to: file)
        return file
    }

    private func hold(_ isHeld: Bool) throws {
        let file = folder.appendingPathComponent("hold")
        if isHeld { try Data().write(to: file) } else { try? FileManager.default.removeItem(at: file) }
    }

    /// The process ids of every engine that was started, and those that still run.
    private var started: [pid_t] { ((try? String(contentsOf: folder.appendingPathComponent("started"), encoding: .utf8)) ?? "").split(separator: "\n").compactMap { pid_t($0) } }
    private var running: [pid_t] { started.filter { kill($0, 0) == 0 } }
    private var pidFile: URL { AppPaths.root.appendingPathComponent("launch-test-engine.pid") }

    private func until(_ what: () -> Bool) async throws {
        for _ in 0..<500 where !what() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(what())
    }

    private func start(_ model: URL, contextSize: Int = 4096) -> Task<Void, Error> {
        Task { try await engine.start(binary: binary, model: model, contextSize: contextSize) }
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    @Test func aModelIsLoadedUntilItIsStopped() async throws {
        defer { cleanUp() }
        let model = try model("a.gguf")
        try await engine.start(binary: binary, model: model, contextSize: 4096)
        #expect(engine.state == .ready(modelPath: model.path) && engine.endpoint != nil && engine.contextSize == 4096 && running.count == 1)
        #expect(FileManager.default.fileExists(atPath: pidFile.path))
        await engine.stop()
        #expect(engine.state == .stopped && engine.endpoint == nil && engine.loadedModelPath == nil && running.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: pidFile.path))
    }

    @Test func aSecondModelTakesTheEngineFromOneThatIsStillLoading() async throws {
        defer { cleanUp() }
        try hold(true)
        let (a, b) = (try model("a.gguf"), try model("b.gguf"))
        let first = start(a)
        try await until { running.count == 1 }
        #expect(engine.loadedModelPath == a.path && engine.endpoint == nil)
        let second = start(b, contextSize: 8192)
        // The engine is the second one's before the first has gone, so nobody takes it for empty in between.
        try await until { engine.loadedModelPath == b.path }
        #expect(engine.contextSize == 8192)
        // Someone whose model was taken out hears why. They did not call it off themselves.
        do {
            try await first.value
            Issue.record("the first model should not have loaded")
        } catch { #expect(!(error is CancellationError) && error.localizedDescription == "The model was unloaded before it had finished loading.") }
        #expect(engine.loadedModelPath == b.path)
        try hold(false)
        try await second.value
        #expect(engine.state == .ready(modelPath: b.path) && started.count == 2 && running.count == 1)
        await engine.stop()
        #expect(running.isEmpty)
    }

    @Test func manyStartsAtOnceLeaveOneEngine() async throws {
        defer { cleanUp() }
        let models = try (0..<6).map { try model("\($0).gguf") }
        let tasks = models.map { start($0) }
        var loaded = 0
        for task in tasks { if (try? await task.value) != nil { loaded += 1 } }
        #expect(loaded == 1 && engine.state == .ready(modelPath: models[5].path) && running.count == 1)
        await engine.stop()
        #expect(running.isEmpty)
    }

    @Test func aLoadThatIsCalledOffEndsTheProgram() async throws {
        defer { cleanUp() }
        try hold(true)
        let model = try model("a.gguf")
        let load = start(model)
        try await until { running.count == 1 }
        load.cancel()
        await #expect(throws: CancellationError.self) { try await load.value }
        #expect(engine.state == .stopped)
        try await until { running.isEmpty }
        // One that was called off before it began starts nothing.
        let never = start(model)
        never.cancel()
        await #expect(throws: CancellationError.self) { try await never.value }
        #expect(started.count == 1 && engine.state == .stopped)
        // The engine is as good as new.
        try hold(false)
        try await engine.start(binary: binary, model: model, contextSize: 4096)
        #expect(engine.state == .ready(modelPath: model.path))
        await engine.stop()
    }

    @Test func unloadingWhileLoadingTellsWhoeverWasWaiting() async throws {
        defer { cleanUp() }
        try hold(true)
        let load = start(try model("a.gguf"))
        try await until { running.count == 1 }
        await engine.stop()
        #expect(engine.state == .stopped && running.isEmpty)
        await #expect(throws: EngineError.self) { try await load.value }
        #expect(engine.state == .stopped)
    }

    @Test func aModelThatIsNotThereIsSaidToBeMissing() async throws {
        defer { cleanUp() }
        let gone = folder.appendingPathComponent("gone.gguf")
        do {
            try await engine.start(binary: binary, model: gone, contextSize: 4096)
            Issue.record("a missing model should not load")
        } catch { #expect(error.localizedDescription == "The model file is missing: gone.gguf") }
        #expect(engine.state == .failed(message: "The model file is missing: gone.gguf") && started.isEmpty)
        // The message stays for the user to read, and the next model loads all the same.
        await engine.stop()
        #expect(engine.state == .failed(message: "The model file is missing: gone.gguf"))
        let model = try model("a.gguf")
        try await engine.start(binary: binary, model: model, contextSize: 4096)
        #expect(engine.state == .ready(modelPath: model.path))
        await engine.stop()
        #expect(engine.state == .stopped)
    }

    @Test func anEngineThatDiesSaysSoAndCanBeStartedAgain() async throws {
        defer { cleanUp() }
        let model = try model("a.gguf")
        try await engine.start(binary: binary, model: model, contextSize: 4096)
        kill(try #require(running.first), SIGKILL)
        try await until { if case .failed = engine.state { return true } else { return false } }
        #expect(engine.endpoint == nil && engine.loadedModelPath == nil)
        try await engine.start(binary: binary, model: model, contextSize: 4096)
        #expect(engine.state == .ready(modelPath: model.path) && running.count == 1)
        await engine.stop()
    }
}

/// What comes back from an engine when an answer is streamed.
@Suite struct StreamedAnswerTests {
    private func answer(_ server: LocalServer) async throws -> (text: String, wasCutOff: Bool) {
        let endpoint = EngineEndpoint(baseURL: try #require(URL(string: "http://127.0.0.1:\(server.port)")), apiKey: "key")
        var text = "", wasCutOff = false
        for try await event in ChatClient.stream(endpoint: endpoint, turns: [ChatClient.Turn(role: "user", content: "Hi")], options: GenerationOptions()) {
            if case .content(let piece) = event { text += piece }
            if case .finished(let stats) = event { wasCutOff = stats.wasCutOff }
        }
        return (text, wasCutOff)
    }

    @Test func aRequestThatIsTooLongIsToldApartFromOtherTrouble() async throws {
        let long = try await LocalServer { _ in
            (400, [:], #"{"error": {"code": 400, "message": "request (9000 tokens) exceeds the available context size", "type": "exceed_context_size_error", "n_prompt_tokens": 9000, "n_ctx": 8192}}"#)
        }
        do {
            _ = try await answer(long)
            Issue.record("this should not have been answered")
        } catch let overflow as ChatClient.ContextOverflow { #expect(overflow.promptTokens == 9000 && overflow.contextTokens == 8192) }
        let broken = try await LocalServer { _ in (500, [:], #"{"error": {"message": "The model is not well.", "type": "server_error"}}"#) }
        do {
            _ = try await answer(broken)
            Issue.record("this should not have been answered")
        } catch { #expect(error is EngineError && error.localizedDescription.contains("not well")) }
    }

    @Test func halfAnAnswerIsNotTakenForAWholeOne() async throws {
        let half = #"data: {"choices": [{"finish_reason": null, "delta": {"content": "A light"}}]}"# + "\n\n"
        await #expect(throws: URLError.self) { _ = try await answer(LocalServer { _ in (200, ["Content-Type": "text/event-stream"], half) }) }
        await #expect(throws: URLError.self) { _ = try await answer(LocalServer { _ in (200, ["Content-Type": "text/event-stream"], "") }) }
        #expect(ServerSentEvents.isEnd("data: [DONE]") && ServerSentEvents.isEnd(#"data: {"choices":[{"finish_reason":"stop","index":0,"delta":{}}]}"#))
        // Words of an answer that read like an ending are not one.
        #expect(!ServerSentEvents.isEnd(#"data: {"choices":[{"finish_reason":null,"delta":{"content":"\"finish_reason\":\"stop\" [DONE]"}}]}"#) && !ServerSentEvents.isEnd(": keep-alive"))
    }

    @Test func piecesAreJoinedAndAnAnswerThatWasCutOffSaysSo() async throws {
        func lines(_ ending: String) -> String {
            #"data: {"choices": [{"delta": {"content": "A light"}}]}"# + "\n\n" + #"data: {"choices": [{"delta": {"content": "house"}}]}"# + "\n\n"
                + #"data: {"choices": [{"delta": {}, "finish_reason": "\#(ending)"}]}"# + "\n\ndata: [DONE]\n\n"
        }
        let whole = lines("stop"), cut = lines("length")
        let first = try await answer(LocalServer { _ in (200, ["Content-Type": "text/event-stream"], whole) })
        #expect(first.text == "A lighthouse" && !first.wasCutOff)
        #expect(try await answer(LocalServer { _ in (200, ["Content-Type": "text/event-stream"], cut) }).wasCutOff)
    }
}
