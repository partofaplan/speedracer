import Foundation
import SpeedRacerCore

// Command-line probe of the app's core: the same hardware detection, repository
// clients, estimates and engine control the app uses, without the UI.

let usage = """
usage: srcheck <command>
  hardware                         what this Mac can run
  search <hf|ollama> [query]       search a default repository, with a quick verdict per model
  detail <hf|ollama> <model id>    every variant of a model with memory, speed and the recommended pick
  local <folder>                   GGUF files in a folder
  release                          which engine build would be installed
  fetch <url> <file>               download a file with the app's downloader and print its SHA-256
  chat <llama-server> <model.gguf> <prompt>   load a model and stream one answer
"""

func repository(_ name: String) -> any ModelRepository {
    let kind: RepositoryKind = name == "ollama" ? .ollamaRegistry : .huggingFace
    return RepositoryConfig.defaults.first { $0.kind == kind }!.makeRepository()
}

func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

/// Collects download progress callbacks, which arrive on a background thread.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var count = 0
    private(set) var written: Int64 = 0
    private(set) var expected: Int64 = 0

    func record(written: Int64, expected: Int64) {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        self.written = written
        self.expected = expected
    }
}

@MainActor
func run() async -> Int32 {
    let arguments = Array(CommandLine.arguments.dropFirst())
    let hardware = HardwareProfile.detect()
    let estimator = Estimator(hardware: hardware)

    do {
        switch arguments.first {
        case "hardware":
            print(hardware.summary)
            print("Cores: \(hardware.performanceCores) performance + \(hardware.efficiencyCores) efficiency")
            print("Memory for models: about \(ByteFormat.gigabytes(hardware.modelBudgetBytes, decimals: 0))")
            print(estimator.capacitySummary)
            print(estimator.basisDescription)
            for billions in [1.0, 3, 8, 14, 32, 70] {
                let estimate = estimator.quickEstimate(parameters: billions * 1e9)
                print("  \(pad(ParameterCount.label(billions * 1e9) + " at 4-bit", 16)) \(pad(ByteFormat.gigabytes(estimate.memoryBytes), 8)) \(estimate.headline)")
            }

        case "search" where arguments.count >= 2:
            let models = try await repository(arguments[1]).search(arguments.dropFirst(2).joined(separator: " "))
            for model in models.prefix(25) {
                let verdict = model.parameterCount.map {
                    estimator.quickEstimate(parameters: $0, activeFraction: model.activeFraction, trainedContext: model.trainedContext).headline
                } ?? "size unknown"
                let size = model.parameterCount.map(ParameterCount.label) ?? "?"
                print("\(pad(model.id, 58)) \(pad(size, 6)) \(verdict)")
            }
            print("\(models.count) models")

        case "detail" where arguments.count >= 3:
            let repo = repository(arguments[1])
            let model = RepoModel(id: arguments[2], repositoryID: repo.config.id, name: arguments[2].components(separatedBy: "/").last ?? arguments[2])
            let detail = try await repo.detail(of: model)
            let pick = estimator.recommend(detail.variants.map { (id: $0.id, spec: $0.spec) })
            print("\(detail.model.id)  arch=\(detail.model.architecture ?? "?")  trained context=\(detail.model.trainedContext.map(String.init) ?? "?")  skipped files=\(detail.skippedFiles)")
            for variant in detail.variants {
                let estimate = estimator.estimate(variant.spec)
                let quant = variant.spec.quantization?.name ?? "?"
                print("\(variant.id == pick ? "★" : " ") \(pad(quant, 8)) \(pad(ByteFormat.gigabytes(variant.bytes), 9)) needs \(pad(ByteFormat.gigabytes(estimate.memoryBytes), 7)) \(pad(estimate.headline, 30)) \(variant.files.count > 1 ? "\(variant.files.count) parts" : "")")
            }
            if let variant = detail.variants.first(where: { $0.id == pick }) {
                print("\nRecommended: \(variant.label)")
                estimator.estimate(variant.spec).explanation.forEach { print("  " + $0) }
                if let quant = variant.spec.quantization { print("  \(quant.name): \(quant.qualityNote)") }
            } else {
                let anyFits = detail.variants.contains { estimator.estimate($0.spec).fits }
                print(anyFits ? "\nNo recommendation: only heavily compressed versions fit this Mac." : "\nNo version fits this Mac.")
            }

        case "local" where arguments.count >= 2:
            for found in LocalScan.models(in: URL(fileURLWithPath: arguments[1])) {
                print("\(pad(found.label, 50)) \(pad(ByteFormat.gigabytes(found.spec.bytes), 9)) \(estimator.estimate(found.spec).headline)")
            }

        case "release":
            let release = try await EngineInstaller.latestRelease()
            print("\(release.version)  \(release.assetName)  \(ByteFormat.gigabytes(release.bytes))  sha256=\(release.sha256 ?? "none")")
            print(release.downloadURL.absoluteString)

        case "fetch" where arguments.count >= 3:
            guard let url = URL(string: arguments[1]) else { throw EngineError("not a URL") }
            let destination = URL(fileURLWithPath: arguments[2])
            let started = Date()
            let reports = Counter()
            try await FileDownloader().download(url, to: destination) { written, expected in
                reports.record(written: written, expected: expected)
            }
            let size = (try FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
            print(String(format: "%lld bytes in %.1fs, %d progress reports, last report %lld of %lld",
                         size, Date().timeIntervalSince(started), reports.count, reports.written, reports.expected))
            print("sha256 \(try Checksum.sha256(of: destination))")

        case "chat" where arguments.count >= 4:
            let engine = EngineServer()
            let binary = EngineBinary(url: URL(fileURLWithPath: arguments[1]), origin: .custom, version: nil)
            let started = Date()
            try await engine.start(binary: binary, model: URL(fileURLWithPath: arguments[2]), contextSize: 4096)
            print(String(format: "engine ready in %.1fs", Date().timeIntervalSince(started)))
            guard let endpoint = engine.endpoint else { throw EngineError("no endpoint") }
            let turns = [ChatClient.Turn(role: "user", content: arguments[3])]
            for try await event in ChatClient.stream(endpoint: endpoint, turns: turns, temperature: 0.7) {
                switch event {
                case .content(let text): print(text, terminator: "")
                case .reasoning(let text): print("[thinking: \(text)]", terminator: "")
                case .finished(let stats):
                    print("\n-- \(stats.tokens ?? 0) tokens, \(stats.tokensPerSecond.map { String(format: "%.1f", $0) } ?? "?") tok/s, reported by engine: \(stats.isMeasuredByEngine)")
                }
                fflush(stdout)
            }
            await engine.stop()
            print("engine state after stop: \(engine.state)")

        default:
            print(usage)
            return 2
        }
        return 0
    } catch {
        print("error: \(error.localizedDescription)")
        return 1
    }
}

let status = await run()
exit(status)
