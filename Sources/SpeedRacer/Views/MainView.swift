import SpeedRacerCore
import SwiftUI

/// The views the window turns between with the buttons at its top.
enum AppSection: String, CaseIterable, Identifiable {
    case chat, images, workflows, automations, models, imageModels

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat: return "Chat"
        case .images: return "Images"
        case .workflows: return "Workflows"
        case .automations: return "Automations"
        case .models: return "Models"
        case .imageModels: return "Image Models"
        }
    }

    /// What the view is for, for the menu and for VoiceOver.
    var purpose: String {
        switch self {
        case .chat: return "Chat with a model"
        case .images: return "Make pictures with an image model"
        case .workflows: return "Put several models to work one after another, for pictures, texts and PDFs"
        case .automations: return "Jobs a model does by itself, such as sorting a folder"
        case .models: return "See, remove and download models"
        case .imageModels: return "See, remove and download image models and their add-ons"
        }
    }

    /// Command and this number turns the window to the view.
    var key: KeyEquivalent { KeyEquivalent(Character(String((Self.allCases.firstIndex(of: self) ?? 0) + 1))) }

    var symbol: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right"
        case .images: return "photo"
        case .workflows: return "point.3.connected.trianglepath.dotted"
        case .automations: return "bolt.horizontal"
        case .models, .imageModels: return "shippingbox"
        }
    }

    /// The button at the top of the window that leads to the view. Chat models and image models are behind one button,
    /// Models: the first four are things to do, and the fifth is where what they need is fetched.
    var button: AppSection { self == .imageModels ? .models : self }

    /// The buttons at the top of the window, in order.
    static let buttons = allCases.filter { $0.button == $0 }

    /// The two views behind the Models button.
    static let modelKinds: [AppSection] = [.models, .imageModels]
}

private struct IsShownKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Whether the view is the one the window shows. The others are kept as they were left, out of sight.
    var isShown: Bool {
        get { self[IsShownKey.self] }
        set { self[IsShownKey.self] = newValue }
    }
}

/// The app's window: the buttons at its top choose a view, whose list fills the sidebar and whose content fills the rest.
struct MainView: View {
    @Environment(AppState.self) private var state
    /// A view to show whatever the window is turned to. For drawing the app's views to pictures, several at a time.
    var fixedSection: AppSection?
    /// The views looked at since the window was opened. Each stays as it was left: what was typed, searched for and scrolled to.
    @ViewState private var opened: Set<AppSection> = []
    /// Which of the two views behind the Models button was looked at last, to come back to.
    @ViewState private var modelKind = AppSection.models
    @ViewState private var anchor = WindowAnchor.Holder()

    var body: some View {
        @Bindable var state = state
        let section = fixedSection ?? state.section
        NavigationSplitView {
            Group {
                switch section {
                case .chat: ChatSidebar()
                case .images: ImagesSidebar()
                case .workflows: WorkflowsSidebar()
                case .automations: AutomationsSidebar()
                case .models: ModelsSidebar().safeAreaInset(edge: .top, spacing: 0) { kindSwitch }
                case .imageModels: ImageModelsSidebar().safeAreaInset(edge: .top, spacing: 0) { kindSwitch }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 380)
        } detail: {
            ZStack {
                ForEach(AppSection.allCases) { each in
                    if each == section || opened.contains(each) {
                        content(of: each)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .modifier(KeptOutOfSight(isShown: each == section))
                    }
                }
            }
            .toolbar {
                // Alone in the toolbar, so that it is never crowded out of it: each view's own controls are in the view.
                ToolbarItem(placement: .principal) {
                    ToolbarSwitch(section: Binding(get: { section }, set: { state.section = $0 == .models ? modelKind : $0 }))
                }
            }
        }
        .navigationTitle(section == .chat ? state.currentConversation?.title ?? "SpeedRacer" : section.title)
        .modifier(TitleLeftOutOfToolbar())
        .background { WindowAnchor(holder: anchor) }
        .onChange(of: section, initial: true) { old, new in
            // Nothing that is out of sight goes on being typed in.
            if old != new { anchor.view?.window?.makeFirstResponder(nil) }
            opened.insert(new)
            if AppSection.modelKinds.contains(new) { modelKind = new }
            state.prepare(new)
        }
    }

    private var kindSwitch: some View {
        ModelKindSwitch(section: Binding(get: { fixedSection ?? state.section }, set: { state.section = $0 }))
    }

    @ViewBuilder private func content(of section: AppSection) -> some View {
        switch section {
        case .chat: ChatView()
        case .images: ImagesContent()
        case .workflows: WorkflowsContent()
        case .automations: AutomationsContent()
        case .models: ModelsContent()
        case .imageModels: ImageModelsContent()
        }
    }
}

/// A view of no size, through which the window it is in can be found.
private struct WindowAnchor: NSViewRepresentable {
    final class Holder {
        weak var view: NSView?
    }

    let holder: Holder

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        holder.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// The buttons at the top of the window, one for each view, each as wide as its name.
/// The buttons at the top of the window. A view of its own, so that only it is drawn again as downloads get on.
private struct ToolbarSwitch: View {
    @Environment(AppState.self) private var state
    @Binding var section: AppSection

    var body: some View {
        SectionSwitch(section: $section, downloading: state.runningDownloads, stopped: state.failedDownloads)
            .fixedSize()
    }
}

private struct SectionSwitch: NSViewRepresentable {
    @Binding var section: AppSection
    /// How many downloads are under way, and how many stopped with a problem: the Models button shows that there are some.
    var downloading = 0
    var stopped = 0

    final class Coordinator: NSObject {
        var section: Binding<AppSection>
        init(_ section: Binding<AppSection>) { self.section = section }

        @objc func choose(_ sender: NSSegmentedControl) {
            guard AppSection.buttons.indices.contains(sender.selectedSegment) else { return }
            section.wrappedValue = AppSection.buttons[sender.selectedSegment]
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($section) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: AppSection.buttons.map(\.title), trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Coordinator.choose(_:)))
        // SwiftUI's own makes every button as wide as the widest, which leaves the toolbar no room to spare in a small window.
        control.segmentDistribution = .fit
        for (index, each) in AppSection.buttons.enumerated() {
            control.setImage(NSImage(systemSymbolName: each.symbol, accessibilityDescription: nil), forSegment: index)
            control.setToolTip(each == .models ? "See, remove and download chat models and image models" : each.purpose, forSegment: index)
        }
        control.setAccessibilityLabel("View")
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.section = $section
        control.selectedSegment = AppSection.buttons.firstIndex(of: section.button) ?? 0
        // Downloads go on while other views are looked at. The button that leads to them says so.
        if let index = AppSection.buttons.firstIndex(of: .models) {
            let symbol = stopped > 0 ? "exclamationmark.triangle" : downloading > 0 ? "arrow.down.circle" : AppSection.models.symbol
            control.setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), forSegment: index)
            var tip = "See, remove and download chat models and image models"
            if downloading > 0 { tip += downloading == 1 ? ". 1 download is under way" : ". \(downloading) downloads are under way" }
            if stopped > 0 { tip += stopped == 1 ? ". 1 download stopped and waits to be tried again" : ". \(stopped) downloads stopped and wait to be tried again" }
            if downloading + stopped > 0 { tip += ": see Downloads there." }
            control.setToolTip(tip, forSegment: index)
        }
    }
}

/// At the top of the sidebar under Models: which kind of model is listed.
private struct ModelKindSwitch: View {
    @Binding var section: AppSection

    var body: some View {
        Picker("Kind of model", selection: $section) {
            Text("For Chat").tag(AppSection.models)
            Text("For Pictures").tag(AppSection.imageModels)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .help("Chat models write text. Image models draw and change pictures. They are fetched from different places.")
    }
}

/// The buttons say which view this is, and the sidebar which chat, so the toolbar has no need to. macOS 14 cannot leave the title out.
private struct TitleLeftOutOfToolbar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) { content.toolbar(removing: .title) } else { content }
    }
}

/// Keeps a view that is not the one shown, so that it is found again as it was left, where it can be neither seen nor used.
private struct KeptOutOfSight: ViewModifier {
    let isShown: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            // Beyond the window's edge, where no pointer comes across what is left of it.
            .offset(x: isShown ? 0 : 20_000)
            .allowsHitTesting(isShown)
            // Its keyboard shortcuts are for the view that is shown, and the Tab key stays there.
            .disabled(!isShown)
            .accessibilityHidden(!isShown)
            .environment(\.isShown, isShown)
    }
}

/// The chats, and the engine's state beneath them.
struct ChatSidebar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        List(selection: $state.selectedConversationID) {
            ForEach(state.conversations) { conversation in
                Label(conversation.title, systemImage: "bubble.left")
                    .lineLimit(1)
                    .tag(conversation.id)
                    .contextMenu {
                        Button("Delete Chat", role: .destructive) { state.deleteConversation(conversation.id) }
                    }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            EngineStatusView()
        }
        .toolbar {
            ToolbarItem {
                Button {
                    state.newConversation()
                } label: {
                    Label("New Chat", systemImage: "square.and.pencil")
                }
                .help("New Chat")
            }
        }
    }
}

/// The menu under the message box for choosing which installed model answers.
struct ModelPicker: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Menu {
            if state.chatModels.isEmpty {
                Text("No models installed yet")
            }
            ForEach(state.chatModels) { model in
                let estimate = state.estimate(model.spec)
                Button {
                    state.select(model)
                } label: {
                    if model.id == state.settings.selectedModelPath {
                        Label("\(model.name) — \(speedText(model, estimate))", systemImage: "checkmark")
                    } else {
                        Text("\(model.name) — \(speedText(model, estimate))")
                    }
                }
            }
            Divider()
            Button("Manage Installed Models…") {
                state.browserSource = .installed
                state.show(.models)
            }
            Button("Get More Models…") {
                if state.browserSource == .installed, let first = state.settings.repositories.first {
                    state.browserSource = .repository(first.id)
                }
                state.show(.models)
            }
        } label: {
            Label(state.selectedModel?.name ?? "Choose a Model", systemImage: "cpu")
                .labelStyle(.titleAndIcon)
        }
        .fixedSize()
        .help("Choose which model answers")
    }

    private func speedText(_ model: InstalledModel, _ estimate: RunEstimate) -> String {
        if let measured = state.measuredSpeed(model) { return "\(RunEstimate.format(measured)) tok/s measured" }
        return estimate.headline
    }
}

/// The engine's state at the foot of the sidebar.
struct EngineStatusView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        HStack(spacing: 8) {
            indicator
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            if case .ready = state.engine.state {
                Button {
                    state.unloadModel()
                } label: {
                    Image(systemName: "eject.fill")
                }
                .buttonStyle(.borderless)
                .disabled(state.isInUse(.chat))
                .help(state.isInUse(.chat) ? "The model is in use" : "Unload the model and free its memory")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder private var indicator: some View {
        switch state.engine.state {
        case .loading:
            ProgressView().controlSize(.small)
        case .ready:
            Image(systemName: "circle.fill").foregroundStyle(.green).imageScale(.small)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .stopped:
            Image(systemName: "circle").foregroundStyle(.secondary).imageScale(.small)
        }
    }

    private func name(_ path: String) -> String {
        state.installed.first { $0.id == path }?.name ?? (path as NSString).lastPathComponent
    }

    private var title: String {
        switch state.engine.state {
        case .loading: return "Loading model…"
        case .ready: return "Engine ready"
        case .failed: return "Engine problem"
        case .stopped: return state.engineBinary == nil ? "Engine not installed" : "Engine idle"
        }
    }

    private var subtitle: String {
        switch state.engine.state {
        case .loading(let path): return name(path)
        case .ready(let path): return "\(name(path)) · \(Format.context(state.engine.contextSize)) context"
        case .failed(let message): return message
        case .stopped:
            return state.engineBinary == nil ? "Install it to start chatting" : "The model loads when you send a message"
        }
    }
}
