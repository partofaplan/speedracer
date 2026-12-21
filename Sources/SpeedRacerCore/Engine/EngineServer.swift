import Darwin
import Foundation
import Observation

/// Where a running engine can be reached.
public struct EngineEndpoint: Sendable, Equatable {
    public var baseURL: URL
    public var apiKey: String
}

/// Runs `llama-server` as a background process and keeps one model loaded in it.
@MainActor
@Observable
public final class EngineServer {
    public enum State: Equatable, Sendable {
        case stopped
        case loading(modelPath: String)
        case ready(modelPath: String)
        case failed(message: String)
    }

    public private(set) var state: State = .stopped
    /// The engine's recent output, newest last.
    public private(set) var log: [String] = []
    public private(set) var contextSize = 0
    /// How the loaded model was loaded.
    public private(set) var loadOptions = LoadOptions()

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var endpointValue: EngineEndpoint?
    /// Increases on every start or stop, so a slow start can tell it has been superseded.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var partialLine = ""

    /// Names the files this engine records its process id and output in, so two engines can run side by side.
    public let name: String
    @ObservationIgnored private var pidFile: URL { Self.pidFile(name) }
    @ObservationIgnored private var logFile: URL { AppPaths.root.appendingPathComponent("\(name).log") }

    public init(name: String = "engine") {
        self.name = name
    }

    private static func pidFile(_ name: String) -> URL { AppPaths.root.appendingPathComponent("\(name).pid") }

    public var endpoint: EngineEndpoint? {
        if case .ready = state { return endpointValue }
        return nil
    }

    public var loadedModelPath: String? {
        switch state {
        case .ready(let path), .loading(let path): return path
        default: return nil
        }
    }

    /// Loads a model, replacing whatever was loaded. Returns once the engine answers, or throws.
    public func start(binary: EngineBinary, model: URL, contextSize: Int, options: LoadOptions = LoadOptions()) async throws {
        await stop()
        generation += 1
        let myGeneration = generation
        log.removeAll()
        partialLine = ""

        guard FileManager.default.fileExists(atPath: model.path) else {
            state = .failed(message: "The model file is missing: \(model.lastPathComponent)")
            throw EngineError("The model file is missing: \(model.lastPathComponent)")
        }
        guard let port = Self.freePort() else {
            state = .failed(message: "No free network port for the engine.")
            throw EngineError("No free network port for the engine.")
        }
        // A fresh key per launch keeps other local programs from using the engine.
        let key = UUID().uuidString
        let process = Process()
        process.executableURL = binary.url
        process.currentDirectoryURL = binary.url.deletingLastPathComponent()
        process.arguments = Self.arguments(model: model, port: port, contextSize: contextSize, options: options)
        var environment = ProcessInfo.processInfo.environment
        environment["LLAMA_API_KEY"] = key  // passed by environment so it does not show in process listings
        environment.merge(options.environment) { _, ours in ours }
        process.environment = environment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.appendLog(text, generation: myGeneration) }
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { @MainActor in self?.processEnded(status: status, generation: myGeneration) }
        }

        state = .loading(modelPath: model.path)
        self.contextSize = contextSize
        loadOptions = options
        do {
            try process.run()
        } catch {
            state = .failed(message: "Could not start the engine: \(error.localizedDescription)")
            throw EngineError("Could not start the engine: \(error.localizedDescription)")
        }
        self.process = process
        try? "\(process.processIdentifier)".write(to: pidFile, atomically: true, encoding: .utf8)
        let endpoint = EngineEndpoint(baseURL: URL(string: "http://127.0.0.1:\(port)")!, apiKey: key)
        endpointValue = endpoint

        // Large models can take minutes to read from disk.
        let deadline = Date().addingTimeInterval(15 * 60)
        while Date() < deadline {
            guard generation == myGeneration else { throw CancellationError() }
            if case .failed(let message) = state { throw EngineError(message) }
            if await Self.isHealthy(endpoint) {
                guard generation == myGeneration, process.isRunning else { continue }
                state = .ready(modelPath: model.path)
                saveLog()
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        await stop()
        state = .failed(message: "The engine did not finish loading the model in time.")
        throw EngineError("The engine did not finish loading the model in time.")
    }

    static func arguments(model: URL, port: Int, contextSize: Int, options: LoadOptions) -> [String] {
        [
            "--model", model.path,
            "--host", "127.0.0.1",
            "--port", String(port),
            "--ctx-size", String(contextSize),
            "--parallel", "1",
        ] + options.arguments
    }

    /// Unloads the model and ends the engine process.
    public func stop() async {
        generation += 1
        guard let process else {
            if case .loading = state { state = .stopped }
            if case .ready = state { state = .stopped }
            return
        }
        self.process = nil
        endpointValue = nil
        state = .stopped
        guard process.isRunning else { return }
        process.terminate()
        for _ in 0..<30 where process.isRunning {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        try? FileManager.default.removeItem(at: pidFile)
    }

    /// For app shutdown, where there is no time to wait.
    public func stopImmediately() {
        generation += 1
        if let process, process.isRunning { process.terminate() }
        process = nil
        try? FileManager.default.removeItem(at: pidFile)
    }

    private func processEnded(status: Int32, generation endedGeneration: Int) {
        guard endedGeneration == generation else { return }
        process = nil
        endpointValue = nil
        try? FileManager.default.removeItem(at: pidFile)
        if !partialLine.isEmpty {
            log.append(partialLine)
            partialLine = ""
        }
        saveLog()
        let reason = Self.failureReason(in: log) ?? "The engine stopped unexpectedly (exit code \(status)). See Settings → Engine → Show Engine Log."
        state = .failed(message: reason)
    }

    private func appendLog(_ text: String, generation logGeneration: Int) {
        guard logGeneration == generation else { return }
        var lines = (partialLine + text).components(separatedBy: "\n")
        partialLine = lines.removeLast()
        log.append(contentsOf: lines.filter { !$0.isEmpty })
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    /// Removes the timestamp and level llama.cpp puts before each line: "0.05.602.473 E srv  text".
    static func clean(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        if let range = text.range(of: #"^\d+\.\d+\.\d+\.\d+\s+[A-Z]\s+"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Explains a failed load from the engine's output.
    ///
    /// The engine's last word is usually a generic "exiting due to model loading error". The
    /// cause is in an earlier line, so the first specific error is the one worth showing.
    static func failureReason(in log: [String]) -> String? {
        let lines = log.suffix(300).map(clean)
        func mentions(_ line: String, _ words: [String]) -> Bool {
            words.contains { line.localizedCaseInsensitiveContains($0) }
        }
        if let line = lines.last(where: { mentions($0, ["out of memory", "failed to allocate", "insufficient memory"]) }) {
            return "The engine ran out of memory loading this model. Try a smaller version or a smaller context size. (\(line))"
        }
        for line in lines {
            guard let range = line.range(of: #"unknown model architecture: '[^']+'"#, options: .regularExpression) else { continue }
            let architecture = line[range].split(separator: "'").last.map(String.init) ?? "unknown"
            return "The engine does not know this file's model type (“\(architecture)”). It is either a helper file "
                + "rather than a chat model, or newer than the engine: try Settings → Engine → Check for Update."
        }
        let errors = lines.filter { mentions($0, ["error", "failed", "invalid", "unsupported", "cannot", "unable"]) }
        guard let line = errors.first(where: { !isAnnouncement($0) }) ?? errors.first else { return nil }
        return "The engine could not load this model: \(line)"
    }

    /// True for lines that only announce that loading failed, without saying why.
    private static func isAnnouncement(_ line: String) -> Bool {
        let lowered = line.lowercased()
        if lowered.contains("exiting due to") || lowered.contains("failed to load model") || lowered.contains("unable to load model") {
            return true
        }
        // "error loading model" is an announcement unless a cause follows it on the same line.
        if let range = lowered.range(of: "error loading model") {
            return lowered[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " :.")).count < 8
        }
        return false
    }

    /// Keeps the latest engine output on disk, so a failure can be looked into after the fact.
    private func saveLog() {
        try? log.joined(separator: "\n").write(to: logFile, atomically: true, encoding: .utf8)
    }

    private static func isHealthy(_ endpoint: EngineEndpoint) async -> Bool {
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent("health"))
        request.timeoutInterval = 2
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// Asks the system for an unused local TCP port.
    static func freePort() -> Int? {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) }
        }
        guard bound == 0 else { return nil }
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        guard named == 0 else { return nil }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    /// Ends an engine left running by a previous session that crashed.
    ///
    /// Only a process whose id this app recorded, and which is still a `llama-server`, is touched.
    public static func reapOrphan(name: String = "engine") {
        let pidFile = pidFile(name)
        defer { try? FileManager.default.removeItem(at: pidFile) }
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { return }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return }
        let path = String(cString: buffer)
        guard (path as NSString).lastPathComponent == "llama-server" else { return }
        kill(pid, SIGTERM)
    }
}
