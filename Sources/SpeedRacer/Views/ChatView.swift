import SpeedRacerCore
import SwiftUI

struct ChatView: View {
    @Environment(AppState.self) private var state
    @Environment(\.isShown) private var isShown
    @ViewState private var draft = ""
    @FocusState private var composerFocused: Bool

    var body: some View {
        Group {
            if let conversation = state.currentConversation, !conversation.messages.isEmpty {
                GeometryReader { viewport in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(conversation.messages) { message in
                                let isStreaming = isStreaming(message, in: conversation)
                                MessageRow(message: message, isStreaming: isStreaming, waiting: isStreaming ? state.chatWait : nil)
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 20)
                        .frame(maxWidth: 860)
                        // A short conversation starts at the top; a long one stays pinned to its newest message.
                        .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
                    }
                    .defaultScrollAnchor(.bottom)
                }
                .id(conversation.id)
            } else {
                WelcomeView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .onAppear { composerFocused = true }
        .onChange(of: state.selectedConversationID) { composerFocused = true }
        // Back from another view, the next thing typed is a message again.
        .onChange(of: isShown) { if isShown { composerFocused = true } }
    }

    private func isStreaming(_ message: ChatMessage, in conversation: Conversation) -> Bool {
        state.generatingConversationID == conversation.id && message.id == conversation.messages.last?.id
    }

    private var isGenerating: Bool { state.generatingConversationID != nil }

    private var composer: some View {
        VStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                // Return starts a new line, as it does wherever a text of several lines is typed.
                TextBox(title: "Message", text: $draft, prompt: placeholder, lines: 1...8)
                    .focused($composerFocused)
                    .disabled(state.selectedModel == nil || state.engineBinary == nil)

                if isGenerating {
                    Button(action: state.stopGenerating) {
                        Image(systemName: "stop.circle.fill").font(.system(size: 26))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Stop generating")
                    .keyboardShortcut(".", modifiers: .command)
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 26))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.5))
                    .disabled(!canSend)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Send (Command-Return). Return starts a new line.")
                }
            }
            HStack(spacing: 8) {
                ModelPicker()
                    .controlSize(.small)
                if let model = state.selectedModel {
                    Text(footer(model))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(maxWidth: 860)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var placeholder: String {
        if state.engineBinary == nil { return "Install the engine to start chatting" }
        if state.selectedModel == nil { return "Choose a model to start chatting" }
        return "Message \(state.selectedModel?.name ?? "the model")"
    }

    private var canSend: Bool {
        state.canSend && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        state.send(draft)
        draft = ""
    }

    private func footer(_ model: InstalledModel) -> String {
        let estimate = state.estimate(model.spec)
        let speed = state.measuredSpeed(model).map { "\(RunEstimate.format($0)) tok/s on this Mac" } ?? "\(estimate.speedLabel) expected"
        return "\(speed) · runs entirely on this Mac"
    }
}

struct MessageRow: View {
    let message: ChatMessage
    let isStreaming: Bool
    /// What the answer is waiting for, before it has begun.
    var waiting: String?
    @ViewState private var showsReasoning = false
    @ViewState private var isHovering = false

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 60)
                Text(message.content)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let reasoning = message.reasoning, !reasoning.isEmpty {
                    DisclosureGroup(isExpanded: $showsReasoning) {
                        Text(reasoning)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    } label: {
                        Text(isStreaming && message.content.isEmpty ? "Thinking…" : "Thought process")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                if !message.content.isEmpty {
                    MarkdownText(text: message.content)
                } else if isStreaming, message.reasoning == nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(waiting ?? "Working…").foregroundStyle(.secondary)
                    }
                }
                if let error = message.error {
                    Label(error, systemImage: error == "Stopped." ? "stop.circle" : "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(error == "Stopped." ? Color.secondary : Color.orange)
                }
                if !isStreaming, message.error == nil || !message.content.isEmpty {
                    HStack(spacing: 10) {
                        Text(stats)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.content, forType: .string)
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .opacity(isHovering ? 1 : 0)
                    }
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onHover { isHovering = $0 }
        }
    }

    private var stats: String {
        var parts: [String] = []
        if let name = message.modelName { parts.append(name) }
        if let speed = message.tokensPerSecond { parts.append("\(RunEstimate.format(speed)) tok/s") }
        if let tokens = message.tokenCount { parts.append("\(tokens) tokens") }
        if message.wasCutOff == true { parts.append("cut off at the length limit") }
        return parts.joined(separator: " · ")
    }
}

/// Renders a model's answer: paragraphs with inline formatting, headings, and code blocks.
struct MarkdownText: View {
    let text: String

    private enum Block: Hashable {
        case prose(String)
        case heading(String, level: Int)
        case code(String, language: String)
    }

    private var blocks: [Block] {
        var result: [Block] = []
        var prose: [String] = []
        var code: [String]?
        var language = ""
        func flushProse() {
            let joined = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty { result.append(.prose(joined)) }
            prose = []
        }
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let lines = code {
                    result.append(.code(lines.joined(separator: "\n"), language: language))
                    code = nil
                } else {
                    flushProse()
                    code = []
                    language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
            } else if code != nil {
                code?.append(line)
            } else if let level = headingLevel(trimmed) {
                flushProse()
                result.append(.heading(String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces), level: level))
            } else {
                prose.append(line)
            }
        }
        // A fence still open means the answer is mid-stream: show what there is as code.
        if let lines = code { result.append(.code(lines.joined(separator: "\n"), language: language)) }
        flushProse()
        return result
    }

    private func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    private func inline(_ source: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .prose(let source):
                    Text(inline(source))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .heading(let source, let level):
                    Text(inline(source))
                        .font(level <= 1 ? .title2.weight(.semibold) : (level == 2 ? .title3.weight(.semibold) : .headline))
                        .textSelection(.enabled)
                        .padding(.top, 2)
                case .code(let source, let language):
                    CodeBlock(code: source, language: language)
                }
            }
        }
    }
}

private struct CodeBlock: View {
    let code: String
    let language: String
    @ViewState private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            Divider()
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }
}

/// Shown in an empty chat: what this Mac can run, and the two things needed before chatting.
struct WelcomeView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Chat with a model running on this Mac")
                        .font(.title.weight(.semibold))
                    Text("Nothing you type leaves your computer.")
                        .foregroundStyle(.secondary)
                }
                HardwareSummary(showsBasis: true)
                    .padding(14)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 14) {
                    step(done: state.engineBinary != nil, title: "1. Engine", term: .engine) { engineStep }
                    step(done: state.selectedModel != nil, title: "2. Model", term: .model) { modelStep }
                }
                if state.canSend {
                    Text("Ready. Type a message below.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(32)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func step(done: Bool, title: String, term: Term, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(done ? Color.green : Color.secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline).explained(term)
                content()
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var engineStep: some View {
        if let binary = state.engineBinary {
            Text("llama.cpp\(binary.version.map { " \($0)" } ?? "") · \(binary.originLabel)")
                .foregroundStyle(.secondary)
        } else {
            Text("SpeedRacer runs models with llama.cpp, an open-source engine. It is a one-time download of about 18 MB from the project's GitHub releases.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            EngineInstallButton(title: "Install Engine")
        }
    }

    @ViewBuilder private var modelStep: some View {
        if let model = state.selectedModel {
            HStack(spacing: 8) {
                Text(model.name).foregroundStyle(.secondary)
                VerdictBadge(estimate: state.estimate(model.spec), showsSpeed: true)
            }
        } else if state.chatModels.isEmpty {
            Text("A model is the file that writes the answers. Pick one from Hugging Face or the Ollama library: each is rated for this Mac before you download it, and the version that suits it is starred.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Browse Models…") { state.show(.models) }
        } else {
            Text("\(state.chatModels.count) models are installed. Choose one under the message box.")
                .foregroundStyle(.secondary)
        }
    }
}

/// Installs or updates an engine and shows progress in place.
struct EngineInstallButton: View {
    /// Which of the two engines the button is for.
    enum Kind { case chat, image }

    @Environment(AppState.self) private var state
    let title: String
    var kind: Kind = .chat

    private var install: EngineInstallState {
        kind == .chat ? state.engineInstall : state.images.engineInstall
    }

    /// An engine at work is not replaced.
    private var isInUse: Bool {
        kind == .chat ? state.isInUse(.chat) || state.isInUse(.jobs) : state.images.isWorking
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch install {
            case .checking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Finding the current build…").foregroundStyle(.secondary)
                }
            case .downloading(let fraction):
                ProgressView(value: fraction) { Text(kind == .chat ? "Downloading engine…" : "Downloading image engine…").font(.callout) }
                    .frame(maxWidth: 260)
            case .idle, .failed, .upToDate:
                Button(title) {
                    Task {
                        if kind == .chat { await state.installEngine() } else { await state.images.installEngine() }
                    }
                }
                .disabled(isInUse)
                .help(isInUse ? "The engine is in use. Try again when it has finished." : "")
                if install == .upToDate {
                    Text("You have the current build.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if case .failed(let message) = install {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
