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
        .opensAtLaunch(!state.settings.background.startsWithoutWindow)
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

        // The app keeps running with the window closed; this is how to reach it then. It is there while an automation
        // is on, and always while the app runs in the background, where it is the only way back in.
        MenuBarExtra("SpeedRacer", systemImage: state.isBusyInBackground ? "bolt.horizontal.fill" : "bolt.horizontal",
                     isInserted: Binding(get: { state.automations.hasEnabledAutomation || state.settings.background.isOn }, set: { _ in })) {
            AutomationMenu()
                .environment(state)
        }

        Settings {
            SettingsView()
                .environment(state)
        }
    }
}

extension Scene {
    /// Whether the scene's window opens when the app starts. Before macOS 15 there is no saying so, and the app's delegate
    /// puts the window away as it comes.
    func opensAtLaunch(_ opens: Bool) -> some Scene {
        if #available(macOS 15.0, *) {
            return defaultLaunchBehavior(opens ? .automatic : .suppressed)
        } else {
            return self
        }
    }
}

/// The way to open the app's window from where SwiftUI gives none: the app's delegate. The menus, which are built when
/// the app starts, put it here.
@MainActor
enum MainWindow {
    static var open: (() -> Void)?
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
        let _ = MainWindow.open = { openWindow(id: "main") }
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

/// Whether the app has a place in the Dock. It has one unless it is set to run in the background and none of its
/// windows is open: then it is out of the Dock and out of the list of open apps, and its menu bar item is the way in.
@MainActor
final class DockPresence {
    /// The windows to go by, and how the app is put in the Dock or taken out. Tests give their own.
    var windows: () -> [NSWindow] = { NSApp.windows }
    var policy: () -> NSApplication.ActivationPolicy = { NSApp.activationPolicy() }
    var setPolicy: (NSApplication.ActivationPolicy) -> Void = { wanted in
        NSApp.setActivationPolicy(wanted)
        // An app that has just come back to the Dock is not in front, and its menus are not up, until it is brought there.
        if wanted == .regular { NSApp.activate(ignoringOtherApps: true) }
    }

    /// Whether a window of the app's own is open: the main one, Settings or the glossary, in sight or in the Dock.
    /// Panels, such as the one a file is chosen in, and the menu bar item's own window do not count.
    func hasOpenWindow(besides closing: NSWindow? = nil) -> Bool {
        windows().contains { $0 !== closing && ($0.isVisible || $0.isMiniaturized) && $0.canBecomeMain && !($0 is NSPanel) }
    }

    /// Puts the app where it belongs. `closing` is a window that is about to close, which still counts as open when asked.
    func settle(_ settings: BackgroundSettings, closing: NSWindow? = nil) {
        let wanted: NSApplication.ActivationPolicy = settings.showsInDock(hasWindow: hasOpenWindow(besides: closing)) ? .regular : .accessory
        if policy() != wanted { setPolicy(wanted) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var observers: [NSObjectProtocol] = []
    /// Whether this start is one without a window. Over once the window that opens at the start has been put away.
    private var startsHidden = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        startsHidden = MainActor.assumeIsolated { AppState.shared.settings.background.startsWithoutWindow }
        // Out of the Dock before anything shows.
        if startsHidden { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !startsHidden {
            // Needed when the binary is run outside an app bundle, harmless inside one.
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        MainActor.assumeIsolated {
            AppState.shared.automations.activate()
            AppState.shared.images.activate()
            AppState.shared.phone.activate()
        }
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated { self?.windowChanged(window, isClosing: name == NSWindow.willCloseNotification) }
            })
        }
        if startsHidden {
            // Before macOS 15 the window opens at the start whatever is asked: it is put away as it comes. A window is
            // brought up to date as soon as it shows, which is the earliest it can be caught.
            let early = center.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { [weak self] note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated { self?.putAwayAtStart(window) }
            }
            MainActor.assumeIsolated { for window in NSApp.windows { putAwayAtStart(window) } }
            // After a moment, a window is one the person asked for.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                center.removeObserver(early)
                self?.startsHidden = false
            }
        }
    }

    @MainActor private let presence = DockPresence()

    /// Closes a window that opened by itself at a start that was to have none.
    @MainActor private func putAwayAtStart(_ window: NSWindow?) {
        guard startsHidden, let window, window.isVisible, window.canBecomeMain, !(window is NSPanel) else { return }
        window.close()
    }

    @MainActor private func windowChanged(_ window: NSWindow?, isClosing: Bool) {
        if startsHidden, !isClosing {
            putAwayAtStart(window)
            return
        }
        presence.settle(AppState.shared.settings.background, closing: isClosing ? window : nil)
    }

    /// Opened again while it runs, from the Dock, the Finder or Spotlight: the window comes back, also from the background.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        startsHidden = false
        guard !flag, let open = MainActor.assumeIsolated({ MainWindow.open }) else { return true }
        // Out of the Dock, a window that opens does not come to the front by itself, so the app is brought back first.
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
        open()
        return false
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
