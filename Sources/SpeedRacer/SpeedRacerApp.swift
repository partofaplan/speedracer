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
                OpenAutomationsCommand()
            }
        }

        Window("Models", id: "models") {
            ModelBrowserView()
                .environment(state)
                .frame(minWidth: 940, minHeight: 520)
        }
        .defaultSize(width: 1180, height: 720)

        Window("Automations", id: "automations") {
            AutomationsView()
                .environment(state)
                .frame(minWidth: 880, minHeight: 520)
        }
        .defaultSize(width: 1040, height: 680)

        // Automations keep running with every window closed; this is how to reach them then.
        MenuBarExtra("SpeedRacer", systemImage: state.automations.working == nil ? "bolt.horizontal" : "bolt.horizontal.fill",
                     isInserted: Binding(get: { state.automations.hasEnabledAutomation }, set: { _ in })) {
            AutomationMenu()
                .environment(state)
        }

        Settings {
            SettingsView()
                .environment(state)
        }
    }
}

private struct OpenAutomationsCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Automations…") { openWindow(id: "automations") }
            .keyboardShortcut("a", modifiers: [.command, .shift])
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
        MainActor.assumeIsolated { AppState.shared.automations.activate() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // The engine is a child process holding gigabytes of memory: never leave it behind.
        MainActor.assumeIsolated {
            AppState.shared.engine.stopImmediately()
            AppState.shared.automations.shutDown()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
