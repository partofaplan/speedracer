import SpeedRacerCore
import SwiftUI

struct MainView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var state = state
        NavigationSplitView {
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
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 340)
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
        } detail: {
            ChatView()
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        ModelPicker()
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            openWindow(id: "images")
                        } label: {
                            Label("Images", systemImage: "photo")
                        }
                        .help("Make pictures with an image model")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            openWindow(id: "workflows")
                        } label: {
                            Label("Workflows", systemImage: workflowSymbol)
                        }
                        .help("Put several models to work one after another, for pictures, texts and PDFs")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            openWindow(id: "automations")
                        } label: {
                            Label("Automations", systemImage: "bolt.horizontal")
                        }
                        .help("Jobs a model does by itself, such as sorting a folder")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            openWindow(id: "models")
                        } label: {
                            Label("Models", systemImage: "square.stack.3d.up")
                        }
                        .help("See, remove and download models")
                    }
                }
        }
        .navigationTitle(state.currentConversation?.title ?? "SpeedRacer")
    }
}

/// The toolbar menu for choosing which installed model answers.
struct ModelPicker: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow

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
                openWindow(id: "models")
            }
            Button("Get More Models…") {
                if state.browserSource == .installed, let first = state.settings.repositories.first {
                    state.browserSource = .repository(first.id)
                }
                openWindow(id: "models")
            }
        } label: {
            Label(state.selectedModel?.name ?? "Choose a Model", systemImage: "cpu")
                .labelStyle(.titleAndIcon)
        }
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
