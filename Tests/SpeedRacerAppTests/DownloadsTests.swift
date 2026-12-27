import Foundation
import Testing
@testable import SpeedRacer
@testable import SpeedRacerCore

/// The list of downloads: what each is called, how many are under way, that one that failed waits to be tried again from
/// the list, and that the ones that got done are remembered. The files come from a server on this Mac, a few bytes each.
extension WorkflowCenterTests {
    @MainActor
    @Suite struct Downloads {
        private let place: WorkflowPlace
        private var app: AppState { place.app }

        init() async throws { place = try await WorkflowPlace() }

        /// What the stand-in hub does with each file: holds it back, refuses it, or hands it over.
        private final class Hub: @unchecked Sendable {
            private let lock = NSLock()
            private var held: Set<String> = []
            private var missing: Set<String> = []

            func hold(_ name: String) { lock.withLock { _ = held.insert(name) } }
            func release(_ name: String) { lock.withLock { _ = held.remove(name) } }
            func lose(_ name: String) { lock.withLock { _ = missing.insert(name) } }
            func find(_ name: String) { lock.withLock { _ = missing.remove(name) } }
            func releaseAll() { lock.withLock { held = [] } }
            func isHeld(_ name: String) -> Bool { lock.withLock { held.contains(name) } }
            func isMissing(_ name: String) -> Bool { lock.withLock { missing.contains(name) } }
        }

        private static let contents = Data(repeating: 7, count: 4096)

        private func variant(_ name: String, port: UInt16) throws -> ModelVariant {
            let url = try #require(URL(string: "http://127.0.0.1:\(port)/\(name).gguf"))
            return ModelVariant(id: "downloads-test/\(name)", label: name,
                                files: [VariantFile(url: url, fileName: "\(name).gguf", bytes: Int64(Self.contents.count))],
                                spec: ModelSpec(bytes: Int64(Self.contents.count), quantization: Quantization.parse(from: "Q4_K_M")))
        }

        @Test func downloadsAreListedTriedAgainAndRemembered() async throws {
            let hub = Hub()
            let server = WebServer { request in
                let name = String(request.path.dropFirst().dropLast(".gguf".count))
                while hub.isHeld(name) { try? await Task.sleep(for: .milliseconds(10)) }
                if hub.isMissing(name) { return .problem(404, "Not here") }
                return WebResponse(type: "application/octet-stream", body: Self.contents)
            }
            let port = try await server.start(port: 0)
            defer {
                hub.releaseAll()
                server.stop()
            }
            let repository = RepositoryConfig(name: "Stand-in Hub", kind: .huggingFace, location: "http://127.0.0.1:\(port)")
            app.settings.repositories = [repository]
            let model = RepoModel(id: "tester/Tiny-GGUF", repositoryID: repository.id, name: "Tiny-GGUF", author: "tester")
            let folder = DownloadJob.folder(repository: repository, modelID: model.id)
            defer { try? FileManager.default.removeItem(at: AppPaths.models.appendingPathComponent(DownloadJob.sanitize(repository.name))) }
            for id in app.downloads.keys { app.cancelDownload(id) }
            app.finishedDownloads = []
            #expect(app.runningDownloads == 0 && app.failedDownloads == 0 && app.downloadList.isEmpty)

            // One that is under way is listed by its name, with where it comes from.
            let first = try variant("first", port: port), second = try variant("second", port: port), third = try variant("third", port: port)
            hub.hold("first")
            app.download(first, of: model)
            let running = try #require(app.downloads[first.id])
            #expect(running.isRunning && running.name == "Tiny · Q4_K_M" && running.kind == "Chat model from Stand-in Hub" && running.total == 4096)
            #expect(app.runningDownloads == 1 && app.failedDownloads == 0 && app.downloadList.map(\.id) == [first.id])

            // One the hub refuses stops, stays on the list after the first, and says why.
            hub.lose("second")
            app.download(second, of: model)
            try await place.until { app.downloads[second.id]?.isRunning == false }
            let stopped = try #require(app.downloads[second.id])
            guard case .failed(let message) = stopped.status else { throw EngineError("The download did not fail.") }
            #expect(message.contains("404") || message.localizedCaseInsensitiveContains("not found"), "\(message)")
            #expect(app.runningDownloads == 1 && app.failedDownloads == 1 && app.downloadList.map(\.id) == [first.id, second.id])

            // The first gets done: it leaves the list, is remembered, and its file is in the library's folder.
            hub.release("first")
            try await place.until { app.downloads[first.id] == nil }
            #expect(app.finishedDownloads.map(\.id) == [first.id] && app.finishedDownloads.first?.name == "Tiny · Q4_K_M" && app.finishedDownloads.first?.bytes == 4096)
            #expect(try Data(contentsOf: folder.appendingPathComponent("first.gguf")) == Self.contents)
            #expect(app.runningDownloads == 0 && app.failedDownloads == 1)

            // The one that stopped is tried again from the list, where it kept its place and its name.
            hub.find("second")
            hub.hold("second")
            app.retryDownload(second.id)
            let again = try #require(app.downloads[second.id])
            #expect(again.isRunning && again.started == stopped.started && again.name == stopped.name && app.failedDownloads == 0)
            hub.release("second")
            try await place.until { app.downloads[second.id] == nil }
            #expect(app.finishedDownloads.map(\.id) == [second.id, first.id])
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("second.gguf").path))

            // One that is cancelled is gone: not listed, not remembered, not to be tried again, and nothing of it is kept.
            hub.hold("third")
            app.download(third, of: model)
            #expect(app.runningDownloads == 1)
            app.cancelDownload(third.id)
            app.retryDownload(third.id)
            #expect(app.downloads[third.id] == nil && app.runningDownloads == 0 && app.finishedDownloads.count == 2)
            hub.release("third")
            try await Task.sleep(for: .milliseconds(300))
            #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("third.gguf").path) && app.downloads.isEmpty)

            // An engine that is being fetched counts as a download too.
            app.engineInstall = .downloading(0.4)
            #expect(app.runningDownloads == 1)
            app.engineInstall = .idle

            // How far one has got, in words.
            var state = DownloadState(written: 2_000_000_000, total: 4_700_000_000)
            #expect(state.progressText == "42% · 2.0 GB of 4.7 GB")
            state.bytesPerSecond = 12_300_000
            #expect(state.progressText == "42% · 2.0 GB of 4.7 GB · 12.3 MB/s · 4 min left")
        }
    }
}
