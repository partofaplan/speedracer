import Darwin
import Foundation
import Observation

/// Where a running engine can be reached.
public struct EngineEndpoint: Sendable, Equatable {
    public var baseURL: URL
    public var apiKey: String
}

/// Runs an engine's server as a background process and keeps one model loaded in it:
/// `llama-server` for chat, or `sd-server` for images.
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
    /// Finishes when every process that was told to end has done so.
    @ObservationIgnored private var ending: Task<Void, Never>?
    @ObservationIgnored private var endpointValue: EngineEndpoint?
    /// Increases on every start or stop, so a slow start can tell it has been superseded.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var partialLine = ""

    /// Names the files this engine records its process id and output in, so two engines can run side by side.
    public let name: String
    /// The Settings tab that shows this engine's log, for messages that point there.
    public let settingsTab: String
    @ObservationIgnored private var pidFile: URL { Self.pidFile(name) }
    @ObservationIgnored private var logFile: URL { AppPaths.root.appendingPathComponent("\(name).log") }
    @ObservationIgnored private var keyFile: URL { AppPaths.root.appendingPathComponent("\(name).key") }

    public init(name: String = "engine", settingsTab: String = "Engine") {
        self.name = name
        self.settingsTab = settingsTab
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

    /// Loads a chat model, replacing whatever was loaded. Returns once the engine answers, or throws.
    public func start(binary: EngineBinary, model: URL, contextSize: Int, options: LoadOptions = LoadOptions()) async throws {
        try await launch(binary: binary, model: model, healthPath: "health") { port, key in
            // The key is passed by environment so it does not show in process listings.
            var environment = ["LLAMA_API_KEY": key]
            environment.merge(options.environment) { _, ours in ours }
            return (Self.arguments(model: model, port: port, contextSize: contextSize, options: options), environment)
        } loaded: {
            self.contextSize = contextSize
            self.loadOptions = options
        }
    }

    /// Starts the image engine on a model, replacing whatever was loaded. Returns once the engine answers, or throws.
    ///
    /// The image engine reads the model's weights when the first picture is asked for, so this returns quickly.
    public func startImageServer(binary: EngineBinary, files: ImageModelFiles) async throws {
        let model = files.model
        // This engine takes its key from a file, which keeps it out of process listings just the same.
        let keyFile = keyFile
        let work = AppPaths.root.appendingPathComponent("\(name)-work", isDirectory: true)
        try await launch(binary: binary, model: model, healthPath: "sdcpp/v1/capabilities") { port, key in
            let manager = FileManager.default
            for folder in ["models", "output"] {
                try manager.createDirectory(at: work.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
            }
            try manager.createDirectory(at: AppPaths.imageAddOns, withIntermediateDirectories: true)
            manager.createFile(atPath: keyFile.path, contents: Data(key.utf8), attributes: [.posixPermissions: 0o600])
            return (Self.imageArguments(files: files, port: port, keyFile: keyFile, workFolder: work, addOnFolder: AppPaths.imageAddOns), [:])
        } loaded: {
            self.contextSize = 0
            self.loadOptions = LoadOptions()
        }
    }

    /// Starts the server process and waits until it answers.
    ///
    /// `prepare` gets the port and the access key chosen for this launch and returns the command
    /// line and any extra environment. `loaded` records what is being loaded.
    ///
    /// Throws `CancellationError` when the task is cancelled, which also ends the process. Being replaced
    /// or stopped by someone else while loading is an error with a message, not a cancellation.
    private func launch(binary: EngineBinary, model: URL, healthPath: String,
                        prepare: (_ port: Int, _ key: String) throws -> (arguments: [String], environment: [String: String]),
                        loaded: () -> Void) async throws {
        try Task.checkCancellation()
        // The engine is claimed before the old process is waited for. Whoever looks meanwhile sees this model on its
        // way in, not an empty engine, and a second start replaces this one instead of running beside it.
        generation += 1
        let myGeneration = generation
        state = .loading(modelPath: model.path)
        loaded()
        log.removeAll()
        partialLine = ""
        await endProcess()
        try await checkStillWanted(myGeneration)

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
        var environment = ProcessInfo.processInfo.environment
        do {
            let prepared = try prepare(port, key)
            process.arguments = prepared.arguments
            environment.merge(prepared.environment) { _, ours in ours }
        } catch {
            state = .failed(message: "Could not start the engine: \(error.localizedDescription)")
            throw EngineError("Could not start the engine: \(error.localizedDescription)")
        }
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
            try await checkStillWanted(myGeneration)
            if case .failed(let message) = state { throw EngineError(message) }
            if await Self.isHealthy(endpoint, path: healthPath) {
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

    /// Ends a launch that was cancelled, or that something else has taken the place of.
    private func checkStillWanted(_ launch: Int) async throws {
        guard generation == launch else {
            throw Task.isCancelled ? CancellationError() : EngineError("The model was unloaded before it had finished loading.")
        }
        if Task.isCancelled {
            await stop()
            throw CancellationError()
        }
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

    static func imageArguments(files: ImageModelFiles, port: Int, keyFile: URL, workFolder: URL, addOnFolder: URL,
                               modelFolder: URL = AppPaths.imageModels) -> [String] {
        files.arguments + [
            // The engine looks in this folder afresh for every picture, so an add-on downloaded while it runs is found.
            "--lora-model-dir", addOnFolder.path,
            // Left to itself the engine folds an add-on into a second copy of the model's weights, which doubled
            // the memory a 7.8 GB model held when measured (9.7 GB to 16.4 GB). Applied as it draws instead, an
            // add-on costs about its own size in memory and made pictures 3 to 12 percent slower.
            "--lora-apply-mode", "forward",
            "--listen-ip", "127.0.0.1",
            "--listen-port", String(port),
            "--api-key-file", keyFile.path,
            // The engine can also manage a folder of models and keep its own copies of pictures. The app
            // does both itself, so these point at folders of the app's that stay empty.
            "--model-dir", workFolder.appendingPathComponent("models", isDirectory: true).path,
            "--output-dir", workFolder.appendingPathComponent("output", isDirectory: true).path,
            "--no-media-view",
            // A picture that is asked for as a program names its files itself, and the engine reads none but the model
            // it was started with and what is under a folder it was given: the app's, where the helpers and add-ons are.
            // The engine lists only what is in folders with names of its own there, such as "checkpoints".
            // The engine writes such a program into the picture it makes. See `ImageClient.withoutNotes`.
            "--model-dir", modelFolder.path,
        ]
    }

    /// Unloads the model and ends the engine process.
    public func stop() async {
        generation += 1
        let myGeneration = generation
        try? FileManager.default.removeItem(at: keyFile)
        if case .failed = state { return }
        state = .stopped
        await endProcess()
        // A model may have started loading while this waited, and the file is that process's now.
        if generation == myGeneration { try? FileManager.default.removeItem(at: pidFile) }
    }

    /// Asks the running process to end, and waits until it and any asked before it have: a few seconds at most.
    ///
    /// The waiting is a task of its own, so that a cancelled caller waits like any other.
    private func endProcess() async {
        let (process, earlier) = (self.process, ending)
        self.process = nil
        endpointValue = nil
        if let process, process.isRunning { process.terminate() }
        let task = Task {
            await earlier?.value
            guard let process else { return }
            for _ in 0..<30 where process.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        ending = task
        await task.value
    }

    /// For app shutdown, where there is no time to wait.
    public func stopImmediately() {
        generation += 1
        if let process, process.isRunning { process.terminate() }
        process = nil
        try? FileManager.default.removeItem(at: pidFile)
        try? FileManager.default.removeItem(at: keyFile)
    }

    private func processEnded(status: Int32, generation endedGeneration: Int) {
        guard endedGeneration == generation else { return }
        process = nil
        endpointValue = nil
        try? FileManager.default.removeItem(at: pidFile)
        try? FileManager.default.removeItem(at: keyFile)
        if !partialLine.isEmpty {
            log.append(partialLine)
            partialLine = ""
        }
        saveLog()
        let reason = Self.failureReason(in: log) ?? "The engine stopped unexpectedly (exit code \(status)). See Settings → \(settingsTab) → Show Engine Log."
        state = .failed(message: reason)
    }

    private func appendLog(_ text: String, generation logGeneration: Int) {
        guard logGeneration == generation else { return }
        // The image engine redraws a progress bar in place: each redraw ends in a carriage return, not a new line.
        let plain = text.replacingOccurrences(of: "\u{1B}[K", with: "").replacingOccurrences(of: "\r", with: "\n")
        var lines = (partialLine + plain).components(separatedBy: "\n")
        partialLine = lines.removeLast()
        log.append(contentsOf: lines.filter { !$0.isEmpty && !Self.isProgressBar($0) })
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    /// True for one frame of a progress bar, such as "  |=====>      | 4/20 - 1.81it/s".
    static func isProgressBar(_ line: String) -> Bool {
        line.range(of: #"^\s*\|[#=> ]*\|"#, options: .regularExpression) != nil
    }

    /// Removes what the engines put around each line: llama.cpp's timestamp and level
    /// ("0.05.602.473 E srv  text"), or stable-diffusion.cpp's level and source file ("[E] text --- main.cpp:350").
    static func clean(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        for pattern in [#"^\d+\.\d+\.\d+\.\d+\s+[A-Z]\s+"#, #"^\[[A-Z]\]\s+"#, #"\s+---\s+\S+:\d+$"#] {
            if let range = text.range(of: pattern, options: .regularExpression) { text.removeSubrange(range) }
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

    private static func isHealthy(_ endpoint: EngineEndpoint, path: String) async -> Bool {
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent(path))
        request.timeoutInterval = 2
        request.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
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
    /// Only a process whose id this app recorded, and which is still that engine's server, is touched.
    public static func reapOrphan(name: String = "engine", program: String = "llama-server") {
        let pidFile = pidFile(name)
        defer { try? FileManager.default.removeItem(at: pidFile) }
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { return }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return }
        let path = String(cString: buffer)
        guard (path as NSString).lastPathComponent == program else { return }
        kill(pid, SIGTERM)
    }
}
