import AppKit
import SpeedRacerCore
import SwiftUI

@main
struct SpeedRacerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ViewState private var state = AppState.shared

    var body: some Scene {
        Window("SpeedRacer", id: "main") {
            MainView()
                .environment(state)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1080, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Chat") { state.newConversation() }
                    .keyboardShortcut("n")
            }
            CommandGroup(after: .sidebar) {
                OpenModelsCommand()
            }
        }

        Window("Models", id: "models") {
            ModelBrowserView()
                .environment(state)
                .frame(minWidth: 940, minHeight: 520)
        }
        .defaultSize(width: 1180, height: 720)

        Settings {
            SettingsView()
                .environment(state)
        }
    }
}

private struct OpenModelsCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Models…") { openWindow(id: "models") }
            .keyboardShortcut("m", modifiers: [.command, .shift])
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when the binary is run outside an app bundle, harmless inside one.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        // The engine is a child process holding gigabytes of memory: never leave it behind.
        MainActor.assumeIsolated { AppState.shared.engine.stopImmediately() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
