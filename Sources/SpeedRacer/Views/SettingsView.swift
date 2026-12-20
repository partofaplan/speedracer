import ServiceManagement
import SpeedRacerCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            ChatSettings()
                .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }
            EngineSettings()
                .tabItem { Label("Engine", systemImage: "engine.combustion") }
            AutomationSettings()
                .tabItem { Label("Automations", systemImage: "bolt.horizontal") }
            LoginSettings()
                .tabItem { Label("Logins", systemImage: "key") }
        }
        .frame(width: 560, height: 440)
    }
}

private struct ChatSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Form {
            Section {
                TextEditor(text: $state.settings.systemPrompt)
                    .font(.body)
                    .frame(height: 90)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
            } header: {
                Text("System prompt")
            } footer: {
                Text("Instructions the model gets before every conversation. Leave empty for the model's default behavior.")
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Temperature") {
                    HStack {
                        Slider(value: $state.settings.temperature, in: 0...1.5, step: 0.05)
                        Text(String(format: "%.2f", state.settings.temperature))
                            .monospacedDigit()
                            .frame(width: 36, alignment: .trailing)
                    }
                }
                Picker("Context size", selection: $state.settings.contextSize) {
                    ForEach(AppSettings.contextChoices, id: \.self) { size in
                        Text("\(Format.context(size)) tokens").tag(size)
                    }
                }
            } footer: {
                Text("Lower temperature gives steadier answers, higher gives more varied ones. Context size is how much conversation the model keeps in mind: larger sizes use more memory, which the ratings in the model browser take into account. A change applies the next time a model loads.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct EngineSettings: View {
    @Environment(AppState.self) private var state
    @ViewState private var showsLog = false

    var body: some View {
        @Bindable var state = state
        Form {
            Section("llama.cpp") {
                if let binary = state.engineBinary {
                    LabeledContent("Version", value: binary.version ?? "Unknown")
                    LabeledContent("Source", value: binary.originLabel)
                    LabeledContent("Location") {
                        Text(binary.url.path)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Not installed").foregroundStyle(.secondary)
                }
                EngineInstallButton(title: state.engineBinary?.origin == .managed ? "Check for Update" : "Install Engine")
            }
            Section {
                HStack {
                    TextField("Custom llama-server", text: $state.settings.customEnginePath, prompt: Text("Leave empty to use the installed engine"))
                    Button("Choose…", action: choose)
                }
                .onChange(of: state.settings.customEnginePath) { state.refreshEngineBinary() }
            } footer: {
                Text("To use your own build of llama.cpp, point this at its llama-server program.")
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Status", value: status)
                HStack {
                    Button("Show Engine Log") { showsLog = true }
                    Button("Unload Model") { state.unloadModel() }
                        .disabled(state.engine.loadedModelPath == nil)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showsLog) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Engine Log").font(.headline)
                ScrollView {
                    Text(state.engine.log.isEmpty ? "The engine has not written anything yet." : state.engine.log.joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.bottom)
                HStack {
                    Spacer()
                    Button("Done") { showsLog = false }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
            .frame(width: 720, height: 460)
        }
    }

    private var status: String {
        switch state.engine.state {
        case .stopped: return "Idle"
        case .loading: return "Loading a model"
        case .ready: return "Running, \(Format.context(state.engine.contextSize))-token context"
        case .failed(let message): return message
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = "Choose a llama-server program"
        if panel.runModal() == .OK, let url = panel.url { state.settings.customEnginePath = url.path }
    }
}

private struct AutomationSettings: View {
    @Environment(AppState.self) private var state
    @ViewState private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @ViewState private var loginError: String?

    /// Login items are registered for an app bundle; a bare program run from a terminal has none.
    private var isBundled: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    var body: some View {
        @Bindable var state = state
        Form {
            Section {
                Picker("Unload an automation's model", selection: $state.settings.automationIdleMinutes) {
                    ForEach(AppSettings.idleChoices, id: \.self) { minutes in
                        Text(Self.label(minutes)).tag(minutes)
                    }
                }
            } footer: {
                Text("When an automation runs, its model is loaded if it is not already. This is how long it then stays in memory with nothing to do. A model you are also chatting with is not unloaded.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Open SpeedRacer at login", isOn: Binding(get: { opensAtLogin }, set: setOpensAtLogin))
                    .disabled(!isBundled)
                if let loginError {
                    Text(loginError).foregroundStyle(.orange).font(.callout)
                }
            } footer: {
                Text("Automations run while SpeedRacer is open. Closing its windows leaves it running, with a menu bar item while any automation is on; quitting stops them.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private static func label(_ minutes: Int) -> String {
        switch minutes {
        case 0: return "Never"
        case 1: return "After 1 idle minute"
        case 60: return "After 1 idle hour"
        default: return "After \(minutes) idle minutes"
        }
    }

    private func setOpensAtLogin(_ wanted: Bool) {
        do {
            if wanted { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "macOS did not accept the change: \(error.localizedDescription)"
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}
