import AppKit
import SpeedRacerCore
import SwiftUI

/// The sidebar of Automations: the list of them.
struct AutomationsSidebar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var center = state.automations
        List(selection: $center.selectedID) {
            ForEach(center.automations) { automation in
                AutomationRow(automation: automation)
                    .tag(automation.id)
                    .contextMenu {
                        Button("Run Now") { center.runNow(automation.id) }
                        Button("Delete Automation", role: .destructive) { AutomationActions.delete(automation, in: state) }
                    }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Menu {
                    Button("New Automation") { AutomationActions.add(Automation(name: "New Automation"), in: state) }
                    Section("Start from an example") {
                        ForEach(AutomationExample.allCases, id: \.self) { example in
                            Button(example.title + "…") { addExample(example) }
                        }
                    }
                } label: {
                    Label("New Automation", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }

    private func addExample(_ example: AutomationExample) {
        guard let folder = FolderChooser.choose(message: "Choose the folder for “\(example.title)”", prompt: "Choose") else { return }
        AutomationActions.add(example.make(folder: folder), in: state)
    }
}

/// The rest of Automations: the chosen automation's runs and its setup.
struct AutomationsContent: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let center = state.automations
        if let id = center.selectedID, let automation = center.automation(id) {
            AutomationDetail(automation: automation)
                .id(id)
        } else {
            AutomationsIntro(add: { AutomationActions.add(Automation(name: "New Automation"), in: state) })
        }
    }
}

enum FolderChooser {
    /// Asks for a folder, and explains instead when the folder is one automations may not work in.
    @MainActor
    static func choose(message: String, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = message
        panel.prompt = prompt
        guard panel.runModal() == .OK, let folder = panel.url else { return nil }
        if let problem = PathPolicy.grantProblem(folder) {
            let alert = NSAlert()
            alert.messageText = "That folder cannot be given to an automation"
            alert.informativeText = problem
            alert.runModal()
            return nil
        }
        return folder
    }
}

enum AutomationActions {
    /// Saves a new automation and shows it.
    @MainActor
    static func add(_ automation: Automation, in state: AppState) {
        state.automations.save(automation)
        state.automations.selectedID = automation.id
    }

    @MainActor
    static func delete(_ automation: Automation, in state: AppState) {
        let alert = NSAlert()
        alert.messageText = "Delete “\(automation.name)”?"
        alert.informativeText = "Its history is deleted too. Changes it has already made stay as they are."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if state.automations.selectedID == automation.id { state.automations.selectedID = nil }
        state.automations.delete(automation.id)
    }
}

private struct AutomationsIntro: View {
    let add: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "bolt.horizontal")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("Have a model do a job by itself")
                .font(.title2.weight(.semibold))
            Text("An automation is a job you describe in plain words. Something sets it off, such as a new file in a folder or a time of day, and a model on this Mac carries it out with the tools you allow: reading and changing files in the folders you choose, and reaching the websites you list.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 480)
            Button("New Automation", action: add)
                .controlSize(.large)
                .padding(.top, 4)
            Text("It can touch nothing until you give it something, and it asks before changing files unless you say otherwise.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct AutomationRow: View {
    @Environment(AppState.self) private var state
    let automation: Automation

    var body: some View {
        let center = state.automations
        HStack(spacing: 8) {
            indicator(center)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(automation.name.isEmpty ? "Untitled" : automation.name)
                    .lineLimit(1)
                Text(subtitle(center))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            let waiting = center.waitingCount(for: automation.id)
            if waiting > 0 {
                Text("\(waiting)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.tint.opacity(0.2), in: Capsule())
                    .accessibilityLabel("\(waiting) waiting for approval")
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private func indicator(_ center: AutomationCenter) -> some View {
        if center.working?.automationID == automation.id {
            ProgressView().controlSize(.small)
        } else {
            switch center.triggerState(automation.id) {
            case .active: Image(systemName: "circle.fill").foregroundStyle(.green).imageScale(.small)
            case .problem: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).imageScale(.small)
            case .off: Image(systemName: "circle").foregroundStyle(.secondary).imageScale(.small)
            }
        }
    }

    private func subtitle(_ center: AutomationCenter) -> String {
        if case .problem = center.triggerState(automation.id) { return "Needs attention" }
        if automation.trigger == .manual { return "Run by hand" }
        return automation.isEnabled ? automation.trigger.summary : "Off"
    }
}

struct AutomationDetail: View {
    enum Tab: String, CaseIterable {
        case runs = "Runs"
        case setup = "Setup"
    }

    @Environment(AppState.self) private var state
    let automation: Automation
    @ViewState private var chosenTab: Tab?

    init(automation: Automation, initialTab: Tab? = nil) {
        self.automation = automation
        _chosenTab = ViewState(initialValue: initialTab)
    }

    /// A new automation opens on its setup; one that has run opens on what it did.
    private var tab: Tab {
        chosenTab ?? (state.automations.runs(for: automation.id).isEmpty ? .setup : .runs)
    }

    var body: some View {
        let center = state.automations
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(automation.name.isEmpty ? "Untitled" : automation.name)
                        .font(.title2.weight(.semibold))
                        .lineLimit(1)
                    Text(statusLine(center))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 12)
                Picker("View", selection: Binding(get: { tab }, set: { chosenTab = $0 })) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                if center.isBusy(automation.id) {
                    Button("Stop") { center.stop(automation.id) }
                } else if automation.trigger.watchedFolder != nil {
                    // This kind of automation works on one file at a time, so running it by hand needs to know which.
                    Menu("Run Now") {
                        Button("For Files I Choose…", action: runOnChosenFiles)
                        Button("For Every File Already in the Folder…", action: runOnWaitingFiles)
                    }
                    .fixedSize()
                    .help("Run this automation now, for files that are already there")
                } else {
                    Button("Run Now") {
                        center.runNow(automation.id)
                        chosenTab = .runs
                    }
                    .help("Run this automation once, now")
                }
                if automation.trigger != .manual {
                    Toggle("On", isOn: Binding(
                        get: { automation.isEnabled },
                        set: { isOn in
                            var copy = automation
                            copy.isEnabled = isOn
                            center.save(copy)
                        }))
                        .toggleStyle(.switch)
                        .help(automation.isEnabled ? "Stop it running by itself" : "Let it run by itself")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            Divider()
            switch tab {
            case .runs: AutomationRunsView(automation: automation)
            case .setup: AutomationSetupView(automation: automation)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// The folder is looked at only now, when asked: looking at Downloads, Desktop or Documents
    /// can make macOS ask for permission, which merely looking at an automation should not.
    private func runOnWaitingFiles() {
        let waiting = state.automations.filesWaiting(for: automation)
        let folder = automation.trigger.watchedFolder.map { FileManager.default.displayName(atPath: $0.path) } ?? "the folder"
        let alert = NSAlert()
        guard !waiting.isEmpty else {
            alert.messageText = "There are no files directly in \(folder)"
            alert.informativeText = "Files inside its subfolders are not counted."
            alert.runModal()
            return
        }
        alert.messageText = waiting.count == 1 ? "Run “\(automation.name)” for the 1 file in \(folder)?" : "Run “\(automation.name)” for each of the \(waiting.count) files in \(folder)?"
        alert.informativeText = (automation.asksBeforeChanging || !automation.canChangeFiles
            ? "It runs once per file, one after another. Nothing is changed until you approve each run."
            : "It runs once per file, one after another, and makes its changes straight away. Each run can be undone.")
            + " Stop cancels the ones still waiting."
        alert.addButton(withTitle: "Run")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        state.automations.run(automation.id, on: waiting)
        chosenTab = .runs
    }

    private func runOnChosenFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = automation.trigger.watchedFolder
        panel.message = "Choose the files to run “\(automation.name)” for. It runs once for each."
        panel.prompt = "Run"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        state.automations.run(automation.id, on: panel.urls)
        chosenTab = .runs
    }

    private func statusLine(_ center: AutomationCenter) -> String {
        if case .problem(let message) = center.triggerState(automation.id) { return message }
        if automation.trigger == .manual { return "Runs only when you choose Run Now." }
        guard automation.isEnabled else { return "Off. \(automation.trigger.summary) once switched on." }
        if let next = center.nextFires[automation.id] {
            return "\(automation.trigger.summary). Next run \(next.formatted(date: .omitted, time: .shortened))."
        }
        return center.triggerState(automation.id) == .active ? "\(automation.trigger.summary)." : "Starts when SpeedRacer opens."
    }
}

// MARK: Setup

private struct AutomationSetupView: View {
    private enum TriggerKind: String, CaseIterable {
        case manual = "Only when I run it"
        case newFile = "When a file arrives in a folder"
        case every = "Repeatedly"
        case daily = "Every day at a set time"
    }

    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings
    let automation: Automation

    private func binding<Value>(_ keyPath: WritableKeyPath<Automation, Value>) -> Binding<Value> {
        Binding(
            get: { automation[keyPath: keyPath] },
            set: { value in
                var copy = automation
                copy[keyPath: keyPath] = value
                state.automations.save(copy)
            })
    }

    private func change(_ edit: (inout Automation) -> Void) {
        var copy = automation
        edit(&copy)
        state.automations.save(copy)
    }

    var body: some View {
        let center = state.automations
        Form {
            let problems = center.setupProblems(automation)
            if !problems.isEmpty {
                Section {
                    ForEach(problems, id: \.self) { problem in
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section {
                TextField("Name", text: binding(\.name))
            }

            Section {
                TextEditor(text: binding(\.instruction))
                    .font(.body)
                    .frame(height: 110)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
            } header: {
                Text("What it should do")
            } footer: {
                Text("The job, in plain words, as you would explain it to a careful assistant. Say what to look at, what to do, and what to leave alone. The model does it using the tools its limits allow.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Starts", selection: Binding(get: { triggerKind }, set: setTriggerKind)) {
                    ForEach(TriggerKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                switch automation.trigger {
                case .manual:
                    EmptyView()
                case .newFile(let path):
                    LabeledContent("Folder to watch") {
                        HStack {
                            Text(path.isEmpty ? "None chosen" : (path as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(.secondary)
                            Button("Choose…", action: chooseWatchedFolder)
                        }
                    }
                case .every(let minutes):
                    Picker("How often", selection: Binding(get: { minutes }, set: { value in change { $0.trigger = .every(minutes: value) } })) {
                        ForEach([5, 15, 30, 60, 120, 360, 720], id: \.self) { Text(AutomationTrigger.every(minutes: $0).summary).tag($0) }
                        if ![5, 15, 30, 60, 120, 360, 720].contains(minutes) { Text(AutomationTrigger.every(minutes: minutes).summary).tag(minutes) }
                    }
                case .daily(let hour, let minute):
                    DatePicker("Time", selection: Binding(
                        get: { Calendar.current.date(from: DateComponents(hour: hour, minute: minute)) ?? Date() },
                        set: { date in
                            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                            change { $0.trigger = .daily(hour: parts.hour ?? 9, minute: parts.minute ?? 0) }
                        }), displayedComponents: .hourAndMinute)
                }
            } header: {
                Text("When it runs")
            } footer: {
                Text(triggerNote)
                    .foregroundStyle(.secondary)
            }

            Section {
                ForEach(automation.folders) { grant in
                    HStack {
                        Image(systemName: "folder")
                            .foregroundStyle(.secondary)
                        Text(grant.displayPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Picker("Access", selection: Binding(
                            get: { grant.canChange },
                            set: { value in change { automation in
                                if let index = automation.folders.firstIndex(where: { $0.id == grant.id }) { automation.folders[index].canChange = value }
                            } })) {
                            Text("Read only").tag(false)
                            Text("Read and change").tag(true)
                        }
                        .labelsHidden()
                        .fixedSize()
                        Button {
                            change { $0.folders.removeAll { $0.id == grant.id } }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Take this folder away")
                    }
                }
                Button("Add a Folder…", action: addFolder)
                Toggle("May move things to the Trash", isOn: binding(\.canTrash))
                    .disabled(!automation.canChangeFiles)
                Picker("Changes to files", selection: binding(\.asksBeforeChanging)) {
                    Text("List them and wait for my OK").tag(true)
                    Text("Make them straight away").tag(false)
                }
                .disabled(!automation.canChangeFiles)
            } header: {
                Text("Files it may use")
            } footer: {
                Text("These folders, with everything inside them, are all it can see on this Mac. Hidden files, your Library and system folders stay out of reach whatever is listed. It can move, rename, create and write, but never overwrite without keeping the old version and never delete: at most it moves things to the Trash, if you allow that. Every run's changes can be undone.")
                    .foregroundStyle(.secondary)
            }

            Section {
                SitesField(automation: automation)
                Toggle("May send data to these sites, not only read them", isOn: binding(\.canPostToWeb))
                    .disabled(automation.websites.isEmpty && automation.credentialIDs.isEmpty)
                if center.logins.isEmpty {
                    LabeledContent("Saved logins") {
                        Button("Add One in Settings…") { openSettings() }
                    }
                } else {
                    ForEach(center.logins) { login in
                        Toggle(isOn: Binding(
                            get: { automation.credentialIDs.contains(login.id) },
                            set: { isOn in change { automation in
                                automation.credentialIDs.removeAll { $0 == login.id }
                                if isOn { automation.credentialIDs.append(login.id) }
                            } })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Use the login “\(login.label)”")
                                Text(login.hosts.joined(separator: ", "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("Websites it may use")
            } footer: {
                Text("Leave the sites empty for no internet access. A listed site covers its subdomains, and only secure (https) addresses are used. A saved login is attached by SpeedRacer to requests for its own site; the model never sees the password and cannot send it anywhere else. Manage logins in Settings → Logins.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Model", selection: binding(\.modelPath)) {
                    Text(state.selectedModel.map { "Same as chat (\($0.name))" } ?? "Same as chat (none selected)").tag(String?.none)
                    ForEach(state.chatModels) { model in
                        Text("\(model.name) — \(speed(model))").tag(String?.some(model.id))
                    }
                    if let path = automation.modelPath, !state.chatModels.contains(where: { $0.id == path }) {
                        Text("Missing: \((path as NSString).lastPathComponent)").tag(String?.some(path))
                    }
                }
                Toggle("Let the model think before each step", isOn: binding(\.thinksFirst))
            } header: {
                Text("Model")
            } footer: {
                Text("Use a model that supports tool calling; most recent chat models do. Thinking makes a model that can reason more careful and several times slower. When this is the model loaded for chat, the two share it. Otherwise it loads when the automation runs and unloads after a few idle minutes (Settings → Automations).")
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("Delete Automation…", role: .destructive) { AutomationActions.delete(automation, in: state) }
            }
        }
        .formStyle(.grouped)
    }

    private var triggerKind: TriggerKind {
        switch automation.trigger {
        case .manual: return .manual
        case .newFile: return .newFile
        case .every: return .every
        case .daily: return .daily
        }
    }

    private func setTriggerKind(_ kind: TriggerKind) {
        guard kind != triggerKind else { return }
        change { automation in
            switch kind {
            case .manual: automation.trigger = .manual
            case .newFile: automation.trigger = .newFile(folderPath: automation.folders.first?.path ?? "")
            case .every: automation.trigger = .every(minutes: 60)
            case .daily: automation.trigger = .daily(hour: 9, minute: 0)
            }
        }
    }

    private var triggerNote: String {
        switch automation.trigger {
        case .manual:
            return "Use Run Now at the top of this window."
        case .newFile:
            return "It runs once for each file placed directly in the folder, a few seconds after the file has finished arriving, and is told which file it was. Files that automations themselves put there do not set it off. Run Now does the same for files already there."
        case .every, .daily:
            return "It runs while SpeedRacer is open. A run that falls while the app is closed, or while the last one is still going, is skipped."
        }
    }

    private func chooseWatchedFolder() {
        guard let folder = FolderChooser.choose(message: "Choose the folder to watch for new files", prompt: "Watch") else { return }
        change { automation in
            automation.trigger = .newFile(folderPath: folder.path)
            // It has to be able to see the files it is told about. Changing them is a separate choice.
            if (try? PathPolicy(grants: automation.folders).resolve(folder.path, for: .read)) == nil {
                automation.folders.append(FolderGrant(path: folder.path, canChange: false))
            }
        }
    }

    private func addFolder() {
        guard let folder = FolderChooser.choose(message: "Choose a folder this automation may use", prompt: "Add") else { return }
        guard !automation.folders.contains(where: { $0.url.path == folder.path }) else { return }
        change { $0.folders.append(FolderGrant(path: folder.path, canChange: false)) }
    }

    private func speed(_ model: InstalledModel) -> String {
        if let measured = state.measuredSpeed(model) { return "\(RunEstimate.format(measured)) tok/s measured" }
        return state.estimate(model.spec).headline
    }
}

/// The list of sites, typed as text. Kept as the user typed it; what counts as a site is decided when it is used.
private struct SitesField: View {
    @Environment(AppState.self) private var state
    let automation: Automation
    @ViewState private var text: String

    init(automation: Automation) {
        self.automation = automation
        _text = ViewState(initialValue: automation.websites.joined(separator: ", "))
    }

    var body: some View {
        TextField("Sites", text: $text, prompt: Text(verbatim: "api.github.com, example.org"))
            .onChange(of: text) {
                var copy = automation
                copy.websites = text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }).map(String.init)
                state.automations.save(copy)
            }
        let unusable = automation.websites.filter { WebPolicy.normalized([$0]).isEmpty }
        if !unusable.isEmpty {
            Text("Not a site name: \(unusable.joined(separator: ", "))")
                .font(.callout)
                .foregroundStyle(.orange)
        }
    }
}

// MARK: Runs

private struct AutomationRunsView: View {
    @Environment(AppState.self) private var state
    let automation: Automation

    var body: some View {
        let center = state.automations
        let runs = center.runs(for: automation.id)
        let waiting = runs.filter { $0.status == .needsApproval }.count
        VStack(spacing: 0) {
            let problems = center.setupProblems(automation)
            if let problem = problems.first {
                Label(problems.count == 1 ? problem : "\(problem) (\(problems.count - 1) more in Setup.)", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                Divider()
            }
            if runs.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text("No runs yet")
                        .font(.headline)
                    Text(automation.trigger.watchedFolder == nil
                        ? "Each run appears here with the steps the model took and what it changed. Use Run Now to try it."
                        : "Each run appears here with the steps the model took and what it changed. Use Run Now to try it on a file that is already in the folder.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 380)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(runs) { run in
                        RunRow(run: run)
                    }
                }
                .listStyle(.inset)
                Divider()
                HStack {
                    let queued = center.queued(for: automation.id)
                    Text(waiting > 0 ? "\(waiting) waiting for your OK" : (queued > 0 ? "\(queued) more queued" : "\(runs.count) in history"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear History") { center.clearHistory(automation.id) }
                    if waiting > 1 {
                        Button("Approve All \(waiting)") { center.approveAll(automation.id) }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
            }
        }
    }
}

private struct RunRow: View {
    @Environment(AppState.self) private var state
    let run: AutomationRun
    @ViewState private var showsSteps: Bool?

    /// Steps are open while they matter: during the run, and while changes wait for an answer.
    private var stepsOpen: Bool {
        showsSteps ?? (run.status == .running || run.status == .needsApproval || run.status == .failed)
    }

    var body: some View {
        let center = state.automations
        HStack(alignment: .top, spacing: 10) {
            Group {
                if run.status == .running {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: symbol)
                        .foregroundStyle(color)
                        .font(.title3)
                }
            }
            .frame(width: 24)
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                Text(run.cause)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(headline(center))
                    .foregroundStyle(run.status == .needsApproval ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                if let summary = run.summary {
                    // The line above is the app's own record. This one is the model's account, and is labelled as such.
                    Text("The model's report: \(summary)")
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
                if let detail = run.detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .lineLimit(4)
                }
                if !run.steps.isEmpty {
                    // A plain button and an ordinary stack: a disclosure group inside a list row does not
                    // reliably show its contents.
                    Button {
                        showsSteps = !stepsOpen
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: stepsOpen ? "chevron.down" : "chevron.right")
                                .imageScale(.small)
                                .frame(width: 10)
                            Text(run.steps.count == 1 ? "1 step" : "\(run.steps.count) steps")
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(stepsOpen ? "Hide steps" : "Show steps")
                    if stepsOpen {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(run.steps) { step in
                                StepLine(step: step)
                            }
                        }
                        .padding(.leading, 14)
                    }
                }
                Text(footnote)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            actions(center)
        }
        .padding(.vertical, 5)
    }

    @ViewBuilder private func actions(_ center: AutomationCenter) -> some View {
        switch run.status {
        case .running:
            Button("Stop") { center.stop(run.automationID) }
        case .needsApproval:
            HStack(spacing: 6) {
                Button("Dismiss") { center.dismiss(run.id) }
                Button(run.planned.count == 1 ? "Approve 1 Change" : "Approve \(run.planned.count) Changes") { center.approve(run.id) }
                    .keyboardShortcut(.defaultAction)
            }
        case .finished:
            if run.canUndo {
                Button(run.changes.count == 1 ? "Undo" : "Undo All") { center.undo(run.id) }
            }
        case .failed, .stopped:
            HStack(spacing: 6) {
                if run.canUndo { Button("Undo") { center.undo(run.id) } }
                Button("Try Again") { center.retry(run.id) }
            }
        case .dismissed:
            EmptyView()
        }
    }

    private func headline(_ center: AutomationCenter) -> String {
        switch run.status {
        case .running:
            return center.working?.runID == run.id ? (center.working?.stage ?? "Working") + "…" : "Working…"
        case .needsApproval:
            return run.planned.count == 1 ? "Wants to make 1 change" : "Wants to make \(run.planned.count) changes"
        case .finished:
            if run.isUndone { return "Done, then undone" }
            return run.changes.isEmpty ? "Done, nothing changed" : (run.changes.count == 1 ? "Done, 1 change made" : "Done, \(run.changes.count) changes made")
        case .dismissed: return "Dismissed, nothing changed"
        case .failed: return run.isUndone ? "Did not finish, then undone" : "Did not finish"
        case .stopped: return run.isUndone ? "Stopped, then undone" : "Stopped"
        }
    }

    private var symbol: String {
        switch run.status {
        case .running: return "circle"
        case .needsApproval: return "questionmark.circle.fill"
        case .finished: return run.isUndone ? "arrow.uturn.backward.circle" : "checkmark.circle.fill"
        case .dismissed: return "xmark.circle"
        case .failed: return "exclamationmark.triangle.fill"
        case .stopped: return "stop.circle"
        }
    }

    private var color: Color {
        switch run.status {
        case .needsApproval: return .accentColor
        case .finished: return run.isUndone ? .secondary : .green
        case .failed: return .orange
        case .running, .dismissed, .stopped: return .secondary
        }
    }

    private var footnote: String {
        var parts = [run.date.formatted(date: .abbreviated, time: .shortened)]
        if let model = run.modelName { parts.append(model) }
        if let seconds = run.seconds { parts.append(seconds < 90 ? String(format: "%.0f s", seconds) : String(format: "%.1f min", seconds / 60)) }
        return parts.joined(separator: " · ")
    }
}

private struct StepLine: View {
    let step: RunStep

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .imageScale(.small)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(step.title)
                    .font(.callout)
                    .lineLimit(2)
                    .truncationMode(.middle)
                if let detail = step.detail {
                    Text(step.state == .refused ? "Not allowed: \(detail)" : detail)
                        .font(.caption)
                        .foregroundStyle(step.state == .done ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                        .lineLimit(3)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch step.state {
        case .done: return ["list_folder", "read_file", "fetch_url"].contains(step.tool) ? "eye" : "checkmark"
        case .planned: return "clock"
        case .refused: return "hand.raised.fill"
        case .failed: return "xmark"
        }
    }

    private var color: Color {
        switch step.state {
        case .done: return .secondary
        case .planned: return .accentColor
        case .refused, .failed: return .orange
        }
    }
}

// MARK: Menu bar

/// The menu bar item shown while any automation is set to run by itself.
struct AutomationMenu: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let center = state.automations
        // What the app is doing with no window to show it: only said while it runs in the background.
        if state.settings.background.isOn {
            ForEach(state.backgroundStatus, id: \.self) { Text($0) }
            Divider()
        }
        if let working = center.working, let automation = center.automation(working.automationID) {
            Text("Running “\(automation.name)”")
        } else {
            let active = center.automations.filter { center.triggerState($0.id) == .active }
            Text(active.isEmpty ? "No automation is on" : (active.count == 1 ? "“\(active[0].name)” is on" : "\(active.count) automations are on"))
        }
        let waiting = center.waitingCount
        if waiting > 0 {
            Button(waiting == 1 ? "1 Run Waiting for Your OK…" : "\(waiting) Runs Waiting for Your OK…", action: showAutomations)
        }
        let recent = center.runs.filter { $0.status == .finished || $0.status == .failed }.prefix(5)
        if !recent.isEmpty {
            Divider()
            Text("Recent runs")
            ForEach(Array(recent)) { run in
                Button("\(run.status == .failed ? "⚠︎ " : "")\(center.automation(run.automationID)?.name ?? "Automation"): \(run.cause)", action: showAutomations)
            }
        }
        Divider()
        Button("Automations…", action: showAutomations)
        Button("Open SpeedRacer") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        if state.settings.background.isOn {
            // Out of the Dock there is no app menu, so Settings is reached from here.
            SettingsLink { Text("Settings…") }
        }
        Divider()
        Button("Quit SpeedRacer") { NSApp.terminate(nil) }
    }

    private func showAutomations() {
        state.show(.automations)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
