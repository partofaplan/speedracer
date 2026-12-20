import AppKit
import SwiftUI
import Testing
@testable import SpeedRacer
import SpeedRacerCore

/// Draws the app's main views into PNG files so the UI can be reviewed without launching the app
/// or granting screen-recording permission.
///
/// Runs only when asked: `SPEEDRACER_SNAPSHOT_DIR=/some/folder scripts/test.sh`. Set
/// `SPEEDRACER_HOME` too, to render a prepared data folder instead of your real one.
/// The repository views fetch from the network, as they do in the app.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_SNAPSHOT_DIR"] != nil))
struct SnapshotTests {
    private let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SPEEDRACER_SNAPSHOT_DIR"] ?? NSTemporaryDirectory())

    /// Gives AppKit one more turn of the run loop to finish drawing.
    private func settle() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }

    private func render(_ view: some View, width: CGFloat, height: CGFloat, name: String, wait: TimeInterval = 1.5,
                        appearance: NSAppearance.Name = .aqua) async throws {
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: view.environment(AppState.shared).frame(width: width, height: height))
        window.contentView = host
        window.orderFrontRegardless()
        // Suspending, rather than blocking, lets the views' own tasks and network loads run meanwhile.
        try await Task.sleep(for: .seconds(wait))
        settle()
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try png.write(to: output.appendingPathComponent("\(name).png"))
        window.orderOut(nil)
    }

    @Test func renderWindows() async throws {
        _ = NSApplication.shared
        let state = AppState.shared

        // An empty chat shows the welcome screen; the seeded conversation shows message rendering.
        state.newConversation()
        try await render(ChatView(), width: 840, height: 640, name: "1-welcome")
        if let seeded = state.conversations.first(where: { !$0.messages.isEmpty }) {
            state.selectedConversationID = seeded.id
            try await render(MainView(), width: 1080, height: 700, name: "2-chat")
            try await render(MainView(), width: 1080, height: 700, name: "2-chat-dark", appearance: .darkAqua)
        }
        try await render(ModelBrowserView(), width: 1180, height: 700, name: "3-browser-installed")

        if let hub = state.settings.repositories.first(where: { $0.kind == .huggingFace }) {
            try await render(RepositoryPane(config: hub), width: 980, height: 700, name: "4-hub-search", wait: 6)
            var model = RepoModel(id: "bartowski/Meta-Llama-3.1-8B-Instruct-GGUF", repositoryID: hub.id,
                                  name: "Meta-Llama-3.1-8B-Instruct-GGUF", author: "bartowski")
            model.parameterCount = 8e9
            try await render(ModelDetailView(model: model, config: hub), width: 760, height: 1100, name: "5-hub-detail", wait: 8)
            try await render(ModelDetailView(model: model, config: hub), width: 760, height: 1100, name: "5-hub-detail-dark", wait: 8, appearance: .darkAqua)
            var big = RepoModel(id: "bartowski/Meta-Llama-3.1-70B-Instruct-GGUF", repositoryID: hub.id,
                                name: "Meta-Llama-3.1-70B-Instruct-GGUF", author: "bartowski")
            big.parameterCount = 70e9
            try await render(ModelDetailView(model: big, config: hub), width: 760, height: 1100, name: "6-hub-detail-too-big", wait: 8)
        }
        if let hub = state.settings.repositories.first(where: { $0.kind == .huggingFace }) {
            // A repository that ships helper files beside a model too large for most Macs.
            var model = RepoModel(id: "unsloth/Qwen4-35B-A3B-GGUF", repositoryID: hub.id, name: "Qwen4-35B-A3B-GGUF", author: "unsloth")
            model.parameterCount = 35e9
            try await render(ModelDetailView(model: model, config: hub), width: 760, height: 900, name: "9-helper-files-hidden", wait: 8)
        }
        try await render(SettingsView(), width: 560, height: 440, name: "7-settings")
        let blank = RepositoryConfig(name: "", kind: .huggingFace, location: "https://")
        try await render(RepositoryEditor(original: blank) { _ in }, width: 480, height: 300, name: "8-add-repository")
    }
}
