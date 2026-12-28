import ServiceManagement
import SpeedRacerCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            ChatSettings()
                .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }
            ModelSettings()
                .tabItem { Label("Model", systemImage: "slider.horizontal.3") }
            EngineSettings()
                .tabItem { Label("Engine", systemImage: "engine.combustion") }
            ImageEngineSettings()
                .tabItem { Label("Images", systemImage: "photo") }
            AutomationSettings()
                .tabItem { Label("Automations", systemImage: "bolt.horizontal") }
            LoginSettings()
                .tabItem { Label("Logins", systemImage: "key") }
            PhoneSettingsTab()
                .tabItem { Label("Phone", systemImage: "iphone") }
        }
        // Wide enough for eight tabs side by side.
        .frame(width: 680, height: 500)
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
                Toggle("Let the model think before answering", isOn: $state.settings.generation.allowsThinking)
                Picker("Longest reply", selection: $state.settings.generation.maxTokens) {
                    ForEach(GenerationOptions.maxTokenChoices, id: \.self) { tokens in
                        Text(tokens == 0 ? "No limit" : "\(tokens.formatted()) tokens").tag(tokens)
                    }
                }
            } header: {
                Text("Replies")
            } footer: {
                Text("Thinking only concerns models that reason before they answer: without it they reply sooner and with less care. A reply that reaches the limit is cut off there, and thinking counts toward it. A token is about three quarters of a word.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// How the model chooses its words, and how the engine loads it.
struct ModelSettings: View {
    @Environment(AppState.self) private var state
    /// The sliders behind a style and the loading switches are for those who know what they want from them.
    @ViewState private var showsSliders = false
    @ViewState private var showsLoading = false

    var body: some View {
        @Bindable var state = state
        let chosen = AnswerStyle.matching(state.settings.generation)
        Form {
            Section {
                Picker("Style", selection: style) {
                    ForEach(AnswerStyle.allCases) { style in
                        Text(style.label).tag(AnswerStyle?.some(style))
                    }
                    if chosen == nil {
                        Divider()
                        Text("Custom").tag(AnswerStyle?.none)
                    }
                }
                Text(chosen?.summary ?? "Set by hand with the sliders below.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                DisclosureGroup("Adjust by Hand", isExpanded: slidersShown) {
                TuningSlider(title: "Temperature", value: $state.settings.generation.temperature, range: 0...2, step: 0.05,
                             help: "How adventurous the wording is. Low gives steady, predictable answers; high gives varied ones, and past about 1.3 they start to ramble.")
                TuningSlider(title: "Top-p", value: $state.settings.generation.topP, range: 0.05...1, step: 0.05, offValue: 1,
                             help: "Keeps the likeliest next words that together cover this share of the probability, and drops the rest. 1 switches it off.")
                TuningSlider(title: "Top-k", value: topK, range: 0...200, step: 5, decimals: 0, offValue: 0,
                             help: "Keeps only this many of the likeliest next words. 0 switches it off.")
                TuningSlider(title: "Min-p", value: $state.settings.generation.minP, range: 0...0.3, step: 0.01, offValue: 0,
                             help: "Drops any word less than this fraction as likely as the likeliest one. 0 switches it off.")
                TuningSlider(title: "Repeat penalty", value: $state.settings.generation.repeatPenalty, range: 1...1.5, step: 0.01, offValue: 1,
                             help: "Discourages words the model has just used. Raise it a little if answers loop or repeat themselves; too much makes the wording strained. 1 switches it off.")
                }
            } header: {
                Text("Word choice").explained(.wordChoice)
            } footer: {
                Text("How predictable or varied the model's wording is. A style is all most people need, and it applies from your next message.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Give the same answer every time", isOn: hasSeed)
                if state.settings.generation.seed != nil {
                    TextField("Seed", value: seed, format: .number.grouping(.never))
                }
            } footer: {
                Text("Normally the model's choices have chance in them, so asking twice gives two answers. With a seed, the same conversation and settings give the same answer; another seed gives another.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker(selection: $state.settings.contextSize) {
                    ForEach(AppSettings.contextChoices, id: \.self) { size in
                        Text("\(Format.context(size)) tokens").tag(size)
                    }
                } label: {
                    Text("Context size").explained(.context)
                }
                DisclosureGroup("How the Model Is Loaded", isExpanded: $showsLoading) {
                    Toggle("Run on the GPU", isOn: $state.settings.loading.usesGPU)
                    Picker("CPU threads", selection: $state.settings.loading.threads) {
                        ForEach(threadChoices, id: \.self) { count in
                            Text(threadLabel(count)).tag(count)
                        }
                    }
                    Toggle("Keep the model in memory", isOn: $state.settings.loading.keepsInMemory)
                    Text("The ratings in Models assume the GPU. Without it a model runs several times slower, and that is when the thread count matters. Keeping the model in memory stops macOS from compressing or swapping it out while other apps are busy.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Memory")
            } footer: {
                Text("Context size is how much conversation the model keeps in mind. Larger sizes use more memory, which the ratings in Models take into account. A change here reloads the model before your next message.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("Restore Defaults", action: restoreDefaults)
                    .disabled(isDefault)
            }
        }
        .formStyle(.grouped)
    }

    /// The sliders are in sight whenever they say something a style does not: after they were opened, or set by hand.
    private var slidersShown: Binding<Bool> {
        Binding(get: { showsSliders || AnswerStyle.matching(state.settings.generation) == nil || state.settings.generation.repeatPenalty != AppSettings().generation.repeatPenalty },
                set: { showsSliders = $0 })
    }

    private var style: Binding<AnswerStyle?> {
        Binding(get: { AnswerStyle.matching(state.settings.generation) },
                set: { $0?.apply(to: &state.settings.generation) })
    }

    private var topK: Binding<Double> {
        Binding(get: { Double(state.settings.generation.topK) }, set: { state.settings.generation.topK = Int($0.rounded()) })
    }

    private var hasSeed: Binding<Bool> {
        Binding(get: { state.settings.generation.seed != nil }, set: { state.settings.generation.seed = $0 ? 1 : nil })
    }

    private var seed: Binding<Int> {
        Binding(get: { state.settings.generation.seed ?? 1 },
                set: { state.settings.generation.seed = min(max($0, GenerationOptions.seedRange.lowerBound), GenerationOptions.seedRange.upperBound) })
    }

    private var threadChoices: [Int] {
        LoadOptions.threadChoices(performanceCores: state.hardware.performanceCores, efficiencyCores: state.hardware.efficiencyCores,
                                  current: state.settings.loading.threads)
    }

    private func threadLabel(_ count: Int) -> String {
        if count == 0 { return "Automatic" }
        let hardware = state.hardware
        // On Macs with a single kind of core the two counts are the same, and "all" says it better.
        if count == hardware.performanceCores + hardware.efficiencyCores { return "\(count) (all cores)" }
        if count == hardware.performanceCores { return "\(count) (the performance cores)" }
        return "\(count)"
    }

    /// This tab's settings as they are in a fresh install. Thinking and reply length belong to the Chat tab.
    private var defaults: AppSettings {
        var settings = state.settings
        let fresh = AppSettings()
        var generation = fresh.generation
        generation.allowsThinking = settings.generation.allowsThinking
        generation.maxTokens = settings.generation.maxTokens
        settings.generation = generation
        settings.contextSize = fresh.contextSize
        settings.loading = fresh.loading
        return settings
    }

    private var isDefault: Bool { state.settings == defaults }

    private func restoreDefaults() { state.settings = defaults }
}

/// A labeled slider with its value beside it, reading "Off" at the value that disables the setting.
private struct TuningSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var decimals = 2
    var offValue: Double?
    let help: String

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $value, in: range, step: step)
                Text(label)
                    .monospacedDigit()
                    .foregroundStyle(isOff ? .secondary : .primary)
                    .frame(width: 36, alignment: .trailing)
            }
        }
        .help(help)
    }

    private var isOff: Bool { offValue.map { abs(value - $0) < step / 2 } ?? false }

    private var label: String { isOff ? "Off" : String(format: "%.\(decimals)f", value) }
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
                        .disabled(state.engine.loadedModelPath == nil || state.isInUse(.chat))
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

struct ImageEngineSettings: View {
    @Environment(AppState.self) private var state
    @ViewState private var showsLog = false

    var body: some View {
        @Bindable var state = state
        let center = state.images
        let folder = state.settings.images.saveFolder
        Form {
            Section {
                LabeledContent("Save new pictures to") {
                    Text(folder.isEmpty ? "The gallery only" : (folder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .help(folder)
                }
                HStack {
                    Button(folder.isEmpty ? "Choose a Folder…" : "Choose Another…", action: chooseSaveFolder)
                    if !folder.isEmpty {
                        Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: folder, isDirectory: true)) }
                        Button("Gallery Only") { state.settings.images.saveFolder = "" }
                    }
                }
                Picker("While a picture is made", selection: $state.settings.images.previewLook) {
                    ForEach(ImagePreviewLook.allCases) { Text($0.label).tag($0) }
                }
                .help("Whether the rough look at a picture is shown while it is drawn. A phone has a choice of its own, which starts as this one.")
            } header: {
                Text("Pictures")
            } footer: {
                Text("Every picture is kept in the gallery. With a folder chosen, each new picture is also saved there as a PNG file named after its prompt, where Finder, Photos and other apps can reach it. Deleting a picture from the gallery leaves that file.")
                    .foregroundStyle(.secondary)
            }
            Section {
                if let binary = center.engineBinary {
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
                EngineInstallButton(title: center.engineBinary?.origin == .managed ? "Check for Update" : "Install Image Engine", kind: .image)
            } header: {
                Text("stable-diffusion.cpp")
            } footer: {
                Text("Pictures are drawn by an engine of their own, separate from the chat engine. It needs macOS 26 or later.")
                    .foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    TextField("Custom sd-server", text: $state.settings.images.customEnginePath, prompt: Text("Leave empty to use the installed engine"))
                    Button("Choose…", action: choose)
                }
                .onChange(of: state.settings.images.customEnginePath) {
                    center.refreshEngineBinary(customPath: state.settings.images.customEnginePath)
                }
            } footer: {
                Text("To use your own build of stable-diffusion.cpp, point this at its sd-server program.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Unload the image model", selection: $state.settings.images.idleMinutes) {
                    ForEach(AppSettings.idleChoices, id: \.self) { minutes in
                        Text(IdleLabel.text(minutes)).tag(minutes)
                    }
                }
                LabeledContent("Status", value: status)
                HStack {
                    Button("Show Engine Log") { showsLog = true }
                    Button("Unload Model") { center.unloadModel() }
                        .disabled(center.engine.loadedModelPath == nil || center.isWorking)
                }
            } footer: {
                Text("The image model stays in memory this long after a picture, so the next one starts at once. It is also unloaded when a chat model needs the room, and comes back with the next picture.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showsLog) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Image Engine Log").font(.headline)
                ScrollView {
                    Text(center.engine.log.isEmpty ? "The image engine has not written anything yet." : center.engine.log.joined(separator: "\n"))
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
        switch state.images.engine.state {
        case .stopped: return "Idle"
        case .loading: return "Starting"
        case .ready: return state.images.isWorking ? "Making a picture" : "Ready, model loaded"
        case .failed(let message): return message
        }
    }

    private func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.message = "Choose the folder that new pictures are saved to"
        let current = state.settings.images.saveFolder
        panel.directoryURL = current.isEmpty ? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first : URL(fileURLWithPath: current, isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.settings.images.saveFolder = url.path
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = "Choose an sd-server program"
        if panel.runModal() == .OK, let url = panel.url { state.settings.images.customEnginePath = url.path }
    }
}

/// "After 5 idle minutes" and the like, for the unload pickers.
enum IdleLabel {
    static func text(_ minutes: Int) -> String {
        switch minutes {
        case 0: return "Never"
        case 1: return "After 1 idle minute"
        case 60: return "After 1 idle hour"
        default: return "After \(minutes) idle minutes"
        }
    }
}

/// How the app is there when its window is not: in the background, and at login.
struct GeneralSettings: View {
    @Environment(AppState.self) private var state
    @ViewState private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @ViewState private var loginError: String?

    /// Login items are registered for an app bundle; a bare program run from a terminal has none.
    private var isBundled: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    var body: some View {
        @Bindable var state = state
        Form {
            Section {
                Toggle("Run in the background", isOn: $state.settings.background.isOn)
                Toggle("Start without opening the window", isOn: $state.settings.background.startsHidden)
                    .disabled(!state.settings.background.isOn)
            } footer: {
                Text("In the background, SpeedRacer leaves the Dock when you close its window and stays in the menu bar as \(Image(systemName: "bolt.horizontal")). It goes on answering your phone, running automations and workflows, and downloading. Open it again from the menu bar, or as you open any app. Quit it from the menu bar.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Open SpeedRacer at login", isOn: Binding(get: { opensAtLogin }, set: setOpensAtLogin))
                    .disabled(!isBundled)
                if let loginError {
                    Text(loginError).foregroundStyle(.orange).font(.callout)
                }
            } footer: {
                Text("With all three on, SpeedRacer is there after a restart without showing itself: the page for your phone and your automations are on as soon as you log in.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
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

private struct AutomationSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Form {
            Section {
                Picker("Unload the model of an automation or a workflow", selection: $state.settings.automationIdleMinutes) {
                    ForEach(AppSettings.idleChoices, id: \.self) { minutes in
                        Text(IdleLabel.text(minutes)).tag(minutes)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("When an automation or a workflow runs, its text model is loaded if it is not already. This is how long it then stays in memory with nothing to do. A model you are also chatting with is not unloaded, and image models have a setting of their own under Images.")
                    Text("Automations run while SpeedRacer is open. Closing its window leaves it running, with a menu bar item while any automation is on; quitting stops them. To have them on after a restart, turn on Open SpeedRacer at login under General.")
                }
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
