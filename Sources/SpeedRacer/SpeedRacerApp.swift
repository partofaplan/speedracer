import AppKit
import SpeedRacerCore
import SwiftUI

@main
struct SpeedRacerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ViewState private var state = AppState.shared

    var body: some Scene {
        // The one window. Its views are chosen with the buttons at its top.
        Window("SpeedRacer", id: "main") {
            MainView()
                .environment(state)
                .frame(minWidth: 940, minHeight: 560)
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                NewChatCommand()
                AddPhotoCommand()
            }
            CommandGroup(after: .sidebar) {
                SectionCommands()
            }
            CommandGroup(replacing: .help) {
                HelpCommands()
            }
        }

        // The words the app uses, explained. Reached from the Help menu and from any info button.
        Window("Glossary", id: GlossaryView.windowID) {
            GlossaryView()
        }
        .defaultSize(width: 460, height: 620)
        .windowResizability(.contentMinSize)

        // Automations keep running with the window closed; this is how to reach them then.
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

private struct NewChatCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("New Chat") {
            AppState.shared.newConversation()
            AppState.shared.show(.chat)
            openWindow(id: "main")
        }
        .keyboardShortcut("n")
    }
}

/// The File menu's way to start from a picture of the user's own, from any view.
private struct AddPhotoCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Add a Photo to Images…") {
            AppState.shared.show(.images)
            openWindow(id: "main")
            PictureImport.choose()
        }
        .keyboardShortcut("o")
        .help(PictureImport.help)
    }
}

/// The View menu's way to each of the window's views. It opens the window when it has been closed.
private struct SectionCommands: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Divider()
        ForEach(AppSection.allCases) { section in
            Button(section.title) {
                AppState.shared.show(section)
                openWindow(id: "main")
            }
            .keyboardShortcut(section.key, modifiers: .command)
            .help(section.purpose)
        }
    }
}

private struct HelpCommands: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("SpeedRacer Guide") {
            if let guide = URL(string: "https://github.com/partofaplan/speedracer#readme") { openURL(guide) }
        }
        .help("Opens the guide in your browser")
        Button("Glossary") { openWindow(id: GlossaryView.windowID) }
            .help("What the words in SpeedRacer mean")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when the binary is run outside an app bundle, harmless inside one.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        MainActor.assumeIsolated {
            AppState.shared.automations.activate()
            AppState.shared.images.activate()
            AppState.shared.phone.activate()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Each engine is a child process holding gigabytes of memory: never leave one behind.
        MainActor.assumeIsolated {
            AppState.shared.saveUnfinishedAnswer()
            AppState.shared.workflows.shutDown()
            AppState.shared.engine.stopImmediately()
            AppState.shared.automations.shutDown()
            AppState.shared.images.shutDown()
            AppState.shared.phone.shutDown()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
