import AppKit
import Foundation
@testable import SpeedRacer
@testable import SpeedRacerCore

/// A small program in place of both engines. It answers as they do, writes down what it was asked, and waits when it is told to.
@MainActor
final class StandInEngines {
    enum Stage: String { case loading, writing, drawing, ending }

    let binary: EngineBinary
    private let folder: URL

    init(in parent: URL) throws {
        folder = parent.appendingPathComponent("Engine")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let program = folder.appendingPathComponent("engine")
        FileManager.default.createFile(atPath: program.path, contents: Data(Self.program.utf8), attributes: [.posixPermissions: 0o700])
        binary = EngineBinary(url: program, origin: .custom, version: nil)
    }

    private func setFile(_ name: String, _ text: String?) {
        let file = folder.appendingPathComponent(name)
        if let text { try? Data(text.utf8).write(to: file, options: .atomic) } else { try? FileManager.default.removeItem(at: file) }
    }

    /// Has engines stop short at a stage, until it is released.
    func hold(_ stage: Stage) { setFile("hold-\(stage.rawValue)", "") }
    func release(_ stage: Stage) { setFile("hold-\(stage.rawValue)", nil) }
    func setAnswer(_ text: String) { setFile("answer", text) }
    /// How many tokens there are in a request, whatever is in it. One that is longer than the context the engine was started with is turned down.
    func setRequestSize(_ tokens: Int?) { setFile("tokens", tokens.map(String.init)) }
    /// Has answers end because the model can hold no more.
    func cutAnswersOff(_ isOn: Bool) { setFile("cut-off", isOn ? "" : nil) }
    /// Has an engine give up on loading a model, as it does on a damaged file.
    func breakModel(_ name: String) { setFile("broken-" + name, "") }

    /// What happened, in order: "start writer", "asked writer", "answered writer", "drawing painter", "drew painter", "called-off painter", "end writer".
    /// A model goes by its file name without the ending.
    var log: [String] { ((try? String(contentsOf: folder.appendingPathComponent("log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

    func count(_ line: String) -> Int { log.filter { $0 == line }.count }

    /// The models that were loaded at the same time, for every moment at which one was started.
    var loadedTogether: [Set<String>] {
        var loaded: Set<String> = [], moments: [Set<String>] = []
        for line in log {
            let words = line.split(separator: " ").map(String.init)
            if words[0] == "start" { loaded.insert(words[1]); moments.append(loaded) }
            if words[0] == "end" { loaded.remove(words[1]) }
        }
        return moments
    }

    /// The last request an engine was sent, as it was sent.
    func lastRequest(_ kind: Stage) -> [String: Any]? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("request-\(kind.rawValue)")) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Which of the image engine's requests the last one was: "img_gen" for a picture, "vid_gen" for a clip, and "dgl" for
    /// a picture asked for as a program.
    var lastAskedFor: String? { try? String(contentsOf: folder.appendingPathComponent("asked-for"), encoding: .utf8) }

    /// The process id of the program that has a model loaded.
    func processID(of model: String) -> pid_t? {
        (try? String(contentsOf: folder.appendingPathComponent("pid-\(model)"), encoding: .utf8)).flatMap { pid_t($0) }
    }

    /// A picture with little in it.
    static let png: Data = {
        let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<64 { for y in 0..<64 { picture.setColor(NSColor(deviceRed: 0.2, green: 0.4, blue: CGFloat(x) / 64, alpha: 1), atX: x, y: y) } }
        return picture.representation(using: .png, properties: [:])!
    }()

    /// A clip with little in it, as the image engine hands one over: a few JPEG frames in an AVI file, going from blue to red.
    static let clipFrames = 9, clipRate = 16
    static let avi: Data = {
        let width = 64, height = 48
        let frames = (0..<clipFrames).map { index -> Data in
            let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                           isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let position = CGFloat(index) / CGFloat(clipFrames - 1)
            for x in 0..<width { for y in 0..<height { picture.setColor(NSColor(deviceRed: position, green: 0.2, blue: 1 - position, alpha: 1), atX: x, y: y) } }
            return picture.representation(using: .jpeg, properties: [:])!
        }
        return avi(frames: frames, rate: clipRate, width: width, height: height)
    }()

    /// JPEG frames in an AVI file, laid out as the image engine writes one.
    static func avi(frames: [Data], rate: Int, width: Int, height: Int) -> Data {
        func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
        func chunk(_ id: String, _ body: Data) -> Data { Data(id.utf8) + number(body.count) + body + (body.count % 2 == 1 ? Data([0]) : Data()) }
        func list(_ kind: String, _ body: Data) -> Data { chunk("LIST", Data(kind.utf8) + body) }
        var main = number(1_000_000 / rate) + Data(count: 12) + number(frames.count) + Data(count: 12) + number(width) + number(height)
        main += Data(count: 56 - main.count)
        var stream = Data("vids".utf8) + Data("MJPG".utf8) + Data(count: 12) + number(1) + number(rate) + Data(count: 4) + number(frames.count)
        stream += Data(count: 56 - stream.count)
        var format = number(40) + number(width) + number(height)
        format += Data(count: 40 - format.count)
        let header = list("hdrl", chunk("avih", main) + list("strl", chunk("strh", stream) + chunk("strf", format)))
        // The engine writes the prompt and where the model is on this Mac into its file.
        let facts = list("INFO", chunk("ICMT", Data("prompt and /Users/someone/Models/painter.gguf".utf8)))
        let body = Data("AVI ".utf8) + header + facts + list("movi", frames.reduce(Data()) { $0 + chunk("00dc", $1) })
        return Data("RIFF".utf8) + number(body.count) + body
    }

    private static let program = """
        #!/usr/bin/python3 -I
        import http.server, json, os, signal, sys, threading, time, uuid
        folder = os.path.dirname(os.path.abspath(__file__))
        def option(*names): return next(sys.argv[sys.argv.index(name) + 1] for name in names if name in sys.argv)
        def path(name): return os.path.join(folder, name)
        model = os.path.splitext(os.path.basename(option("--model", "--diffusion-model")))[0]
        def note(what):
            with open(path("log"), "a") as log: log.write(f"{what} {model}\\n")
        def keep(name, text):
            # Two requests may come at once, so each writes a file of its own before it takes the name.
            new = path("%s-%s.new" % (name, uuid.uuid4().hex))
            with open(new, "w") as file: file.write(text)
            os.replace(new, path(name))
        def wait(stage):
            while os.path.exists(path("hold-" + stage)): time.sleep(0.01)
        def leave(*_):
            wait("ending")
            note("end")
            os._exit(0)
        def follow():
            # A test that comes to an early end does not leave this running.
            while os.getppid() != 1: time.sleep(0.5)
            os._exit(0)
        if os.path.exists(path("broken-" + model)): sys.exit("error: the file is damaged")
        signal.signal(signal.SIGTERM, leave)
        threading.Thread(target=follow, daemon=True).start()
        keep("pid-" + model, str(os.getpid()))
        note("start")
        wait("loading")
        jobs = {}
        # Like the real one, it answers one request at a time.
        turn = threading.Lock()

        def draw(job, result):
            wait("drawing")
            if jobs[job]["status"] == "cancelled": return
            note("drew")
            jobs[job] = {"id": job, "status": "completed", "progress": {"stage": "encoding", "elapsed_ms": 1500}, "result": result}

        class Engine(http.server.BaseHTTPRequestHandler):
            def log_message(self, *words): pass
            def answer(self, status, body):
                data = json.dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            def do_GET(self):
                self.answer(200, jobs.get(self.path.split("/")[-1], {}))
            def do_POST(self):
                body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
                if self.path.endswith("/cancel"):
                    note("called-off")
                    jobs[self.path.split("/")[-2]]["status"] = "cancelled"
                    return self.answer(200, {})
                if self.path.endswith("/dgl/jobs"):
                    # A picture asked for as a program comes back as what the program returned.
                    keep("request-drawing", body.decode())
                    keep("asked-for", "dgl")
                    note("drawing")
                    job = str(len(jobs) + 1)
                    jobs[job] = {"id": job, "kind": "dgl", "status": "generating", "progress": {"stage": "sampling", "completed": 1, "total": 4, "elapsed_ms": 100}}
                    result = {"type": "bytes", "outputs": [], "media": [{"name": "output", "mime_type": "image/png", "b64_json": PICTURE}]}
                    threading.Thread(target=draw, args=(job, result), daemon=True).start()
                    return self.answer(202, {"id": job, "status": "queued"})
                if self.path.endswith("/img_gen") or self.path.endswith("/vid_gen"):
                    # A clip comes back as one file of frames, where pictures come as a list.
                    result = {"images": [{"b64_json": PICTURE}]} if self.path.endswith("/img_gen") else {"b64_json": @CLIP@, "fps": @CLIP_RATE@, "frame_count": @CLIP_FRAMES@}
                    keep("request-drawing", body.decode())
                    keep("asked-for", self.path.split("/")[-1])
                    note("drawing")
                    job = str(len(jobs) + 1)
                    jobs[job] = {"id": job, "status": "running", "progress": {"stage": "sampling", "completed": 1, "total": 4, "elapsed_ms": 100}}
                    threading.Thread(target=draw, args=(job, result), daemon=True).start()
                    return self.answer(202, {"id": job, "status": "queued"})
                keep("request-writing", body.decode())
                note("asked")
                with turn: self.write(json.loads(body))
            def write(self, request):
                size, context = int(open(path("tokens")).read()) if os.path.exists(path("tokens")) else 1, int(option("--ctx-size"))
                if size > context:
                    return self.answer(400, {"error": {"type": "exceed_context_size_error", "message": "too long", "n_prompt_tokens": size, "n_ctx": context}})
                words = open(path("answer")).read() if os.path.exists(path("answer")) else "A lighthouse at dusk"
                ending = "length" if os.path.exists(path("cut-off")) else "stop"
                if not request.get("stream"):
                    wait("writing")
                    note("answered")
                    return self.answer(200, {"choices": [{"message": {"content": words}, "finish_reason": ending}]})
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.end_headers()
                def say(delta, reason=None):
                    self.wfile.write(("data: " + json.dumps({"choices": [{"delta": delta, "finish_reason": reason}]}) + "\\n\\n").encode())
                    self.wfile.flush()
                try:
                    say({"content": words[:len(words) // 2]})
                    wait("writing")
                    say({"content": words[len(words) // 2:]})
                    say({}, ending)
                    self.wfile.write(b"data: [DONE]\\n\\n")
                    note("answered")
                except OSError: note("dropped")

        class Server(http.server.ThreadingHTTPServer):
            daemon_threads = True
            def handle_error(self, *_): pass
        Server(("127.0.0.1", int(option("--port", "--listen-port"))), Engine).serve_forever()
        """.replacingOccurrences(of: "PICTURE", with: "\"" + png.base64EncodedString() + "\"")
        .replacingOccurrences(of: "@CLIP_RATE@", with: String(clipRate)).replacingOccurrences(of: "@CLIP_FRAMES@", with: String(clipFrames))
        .replacingOccurrences(of: "@CLIP@", with: "\"" + avi.base64EncodedString() + "\"")
}
