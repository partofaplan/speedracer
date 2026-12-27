import AppKit
import PDFKit
import SpeedRacerCore
import SwiftUI
import UniformTypeIdentifiers

/// The Run page of a workflow: what it asks for, and below that what each run made.
struct WorkflowRunsView: View {
    @Environment(AppState.self) private var state
    let workflow: Workflow
    /// Runs the user opened or closed by hand. The newest is open until then.
    @ViewState private var isOpen: [UUID: Bool] = [:]

    var body: some View {
        let center = state.workflows
        let runs = center.runs(for: workflow.id)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                let problems = center.problems(with: workflow)
                if !problems.isEmpty {
                    VStack(alignment: .leading, spacing: 8) { WorkflowProblems(workflow: workflow, problems: problems) }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                }
                RunForm(workflow: workflow, isBlocked: !problems.isEmpty)
                if runs.isEmpty {
                    Text("What each step makes will appear here, and is kept until you delete it.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 20)
                }
                ForEach(runs) { run in
                    RunCard(run: run, workflow: workflow, isOpen: Binding(get: { isOpen[run.id] ?? (run.id == runs.first?.id) }, set: { isOpen[run.id] = $0 }))
                }
            }
            .padding(20)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }
}

// MARK: - Starting a run

private struct RunForm: View {
    @Environment(AppState.self) private var state
    let workflow: Workflow
    let isBlocked: Bool

    private var input: Binding<WorkflowCenter.Input> {
        Binding(get: { state.workflows.input(for: workflow) }, set: { state.workflows.inputs[workflow.id] = $0 })
    }

    var body: some View {
        let center = state.workflows
        VStack(alignment: .leading, spacing: 12) {
            if workflow.needsText {
                field(workflow.question.isEmpty ? workflow.kind.usualQuestion : workflow.question, text: input.text, lines: 2...10)
            }
            if workflow.needsPicture { PictureChooser(pictureID: input.pictureID) }
            ForEach(workflow.askingSteps) { step in
                field("For “\(step.title)”", text: answer(to: step), lines: 1...8)
            }
            ForEach(workflow.placeSteps) { step in
                RunPlaceField(step: step, path: Binding(get: { input.wrappedValue.places[step.id.uuidString] ?? "" }, set: { input.wrappedValue.places[step.id.uuidString] = $0 }))
            }
            HStack(spacing: 10) {
                Text(hint(center))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("Run") { center.run(workflow, with: input.wrappedValue) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(isBlocked || center.working != nil || center.missingInput(for: workflow) != nil)
                    .help("Run the workflow (Command-Return)")
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    private func field(_ title: String, text: Binding<String>, lines: ClosedRange<Int>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.headline)
            TextBox(title: title, text: text, lines: lines)
        }
    }

    private func answer(to step: WorkflowStep) -> Binding<String> {
        let key = step.id.uuidString
        return Binding(get: { input.wrappedValue.answers[key]?.words ?? "" }, set: { input.wrappedValue.answers[key] = WorkflowAnswer($0, to: step) })
    }

    private func hint(_ center: WorkflowCenter) -> String {
        if let working = center.working {
            return working.workflowID == workflow.id ? "Running now. You can change this for the next run." : "Another workflow is running. One runs at a time."
        }
        if isBlocked { return "See above for what it still needs." }
        return center.missingInput(for: workflow) ?? "Everything runs on this Mac."
    }
}

/// Chooses a picture from the gallery to start from.
private struct PictureChooser: View {
    @Environment(AppState.self) private var state
    @Binding var pictureID: UUID?
    @ViewState private var isChoosing = false

    var body: some View {
        let pictures = state.images.pictures
        let chosen = pictures.first { $0.id == pictureID }
        VStack(alignment: .leading, spacing: 5) {
            Text("Picture to start from")
                .font(.headline)
            HStack(spacing: 10) {
                if let chosen { GalleryThumbnail(picture: chosen, edge: 64) }
                VStack(alignment: .leading, spacing: 4) {
                    if pictures.isEmpty {
                        Text("The gallery is empty. Make a picture in Images first or add a photo there, or start the workflow with a step that makes one.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Button(chosen == nil ? "Choose a Picture…" : "Choose Another…") { isChoosing = true }
                            .popover(isPresented: $isChoosing, arrowEdge: .bottom) {
                                ScrollView {
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 6)], spacing: 6) {
                                        ForEach(pictures) { picture in
                                            Button {
                                                pictureID = picture.id
                                                isChoosing = false
                                            } label: {
                                                GalleryThumbnail(picture: picture, edge: 92)
                                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(picture.id == pictureID ? Color.accentColor : Color.clear, lineWidth: 3))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(12)
                                }
                                .frame(width: 420, height: 360)
                            }
                        if let chosen {
                            Text(chosen.title)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }
    }
}

private struct GalleryThumbnail: View {
    @Environment(AppState.self) private var state
    let picture: GeneratedImage
    let edge: CGFloat

    var body: some View {
        Color.clear
            .frame(width: edge, height: edge)
            .overlay {
                if let image = state.images.thumbnail(for: picture) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .help(picture.title)
            .accessibilityLabel(picture.title)
    }
}

// MARK: - A run

private struct RunCard: View {
    @Environment(AppState.self) private var state
    let run: WorkflowRun
    let workflow: Workflow
    @Binding var isOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    isOpen.toggle()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .imageScale(.small)
                            .foregroundStyle(.secondary)
                            .frame(width: 12)
                        StatusSymbol(status: run.status)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(run.caption)
                                .font(.body.weight(.medium))
                                .lineLimit(1)
                            Text(facts)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if !isOpen { made }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isOpen ? "Hide this run" : "Show this run")
                Menu {
                    Button(run.places.isEmpty ? "Use What Was Typed" : "Use What It Was Given") { state.workflows.useInput(of: run) }
                    if !run.documentNames.isEmpty {
                        Button(run.documentNames.allSatisfy { $0.lowercased().hasSuffix(".pdf") } ? "Show PDFs in Finder" : "Show Files in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting(run.documentNames.map { WorkflowStore.documentURL($0, ofRun: run.id) })
                        }
                    }
                    Divider()
                    Button("Delete Run…", role: .destructive) { WorkflowActions.delete(run, in: state) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(run.status == .running)
                .help("More for this run")
            }
            .padding(12)
            if isOpen {
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    if let started {
                        Text(started)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(6)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                        Divider()
                    }
                    ForEach(Array(run.steps.enumerated()), id: \.element.id) { index, result in
                        if index > 0 { Divider() }
                        StepResultView(run: run, workflow: workflow, result: result, number: index + 1)
                            .padding(12)
                    }
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    /// The whole of what was typed, when the run's heading had to shorten it.
    private var started: String? {
        let text = run.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text == run.caption ? nil : "“\(text)”"
    }

    /// What the run came to, for telling one from another while they are closed.
    @ViewBuilder private var made: some View {
        if let picture = run.steps.last(where: { $0.pictureID != nil }).flatMap({ result in state.images.pictures.first { $0.id == result.pictureID } }) {
            GalleryThumbnail(picture: picture, edge: 34)
        }
        if !run.documentNames.isEmpty {
            Image(systemName: run.documentNames.allSatisfy { $0.lowercased().hasSuffix(".pdf") } ? "doc.richtext" : "tablecells")
                .font(.title2)
                .foregroundStyle(.secondary)
        }
    }

    private var facts: String {
        var parts = [run.date.formatted(date: .abbreviated, time: .shortened)]
        switch run.status {
        case .running: parts.append("running")
        case .finished: break
        case .failed: parts.append("did not finish")
        case .stopped: parts.append("stopped")
        }
        if let seconds = run.seconds { parts.append(Duration.text(seconds)) }
        return parts.joined(separator: " · ")
    }
}

private enum Duration {
    static func text(_ seconds: Double) -> String {
        seconds < 90 ? "\(Int(seconds.rounded(.up))) s" : String(format: "%.1f min", seconds / 60)
    }
}

private struct StatusSymbol: View {
    let status: WorkflowRun.Status

    var body: some View {
        switch status {
        case .running: ProgressView().controlSize(.small)
        case .finished: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .stopped: Image(systemName: "stop.circle").foregroundStyle(.secondary)
        }
    }
}

// MARK: - What a step made

private struct StepResultView: View {
    @Environment(AppState.self) private var state
    let run: WorkflowRun
    let workflow: Workflow
    let result: WorkflowStepResult
    let number: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: result.kind.symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text("\(number). \(result.title)")
                    .font(.headline)
                    .lineLimit(1)
                Text(facts)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if canRedo {
                    Button("Redo from Here") {
                        if let obstacle = state.workflows.obstacle(toRedoing: run.id, from: result.id) {
                            state.presentError("This cannot be done again yet", obstacle)
                        } else {
                            state.workflows.redo(run.id, from: result.id)
                        }
                    }
                    .controlSize(.small)
                    .disabled(state.workflows.working != nil)
                    .help("Do this step and the ones after it again, as the workflow is set up now. This run is kept beside the new one.")
                }
            }
            if result.status == .running { progress }
            // The words that were asked for. A picture's prompt has them in it, and the run's heading may be made of them.
            if result.wasAsked, result.prompt == nil, !result.instruction.isBlank, result.instruction != run.caption {
                Text("“\(result.instruction.trimmingCharacters(in: .whitespacesAndNewlines))”")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // A prompt that an earlier step wrote is there to read already.
            if let prompt = result.prompt, !run.steps.contains(where: { $0.text == prompt }) {
                Text(prompt)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Which PDF a summary is of.
            if result.kind == .summarizePDF, let detail = result.detail {
                Label(detail, systemImage: "doc")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let text = result.text { WrittenText(text: text, isPrompt: result.kind == .writePrompt) }
            if let id = result.pictureID { MadePicture(id: id) }
            if let path = result.folderPath { MadeFolder(path: path, detail: result.detail) }
            if let name = result.documentName {
                if result.kind == .combineFiles {
                    MadeFile(url: WorkflowStore.documentURL(name, ofRun: run.id), detail: result.detail)
                } else {
                    MadeDocument(url: WorkflowStore.documentURL(name, ofRun: run.id), pageCount: result.pageCount)
                }
            }
            if let note = result.note {
                Label(note, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = result.problem {
                Label(problem, systemImage: result.status == .stopped ? "stop.circle" : "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(result.status == .stopped ? Color.secondary : Color.orange)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(result.status == .waiting ? 0.5 : 1)
    }

    /// A step that was done, or was not, can be done again. One that never started comes after one of those.
    private var canRedo: Bool {
        [.done, .failed, .stopped].contains(result.status) && workflow.index(of: result.id) != nil
    }

    private var facts: String {
        var parts = [result.modelName].compactMap { $0 }
        switch result.status {
        case .waiting: parts.append(run.status == .running ? "waiting its turn" : "not started")
        case .running: break
        case .done: if let seconds = result.seconds { parts.append(Duration.text(seconds)) }
        case .failed: parts.append("did not work")
        case .stopped: parts.append("stopped")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var progress: some View {
        let center = state.workflows
        if let working = center.working, working.runID == run.id, working.stepID == result.id {
            if let job = state.images.job, result.kind.output == .picture, job.workflowName != nil {
                HStack(alignment: .top, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6))
                        if let data = job.preview, let image = NSImage(data: data) {
                            Image(nsImage: image).resizable().clipShape(RoundedRectangle(cornerRadius: 8))
                        } else {
                            ProgressView()
                        }
                    }
                    .aspectRatio(CGFloat(job.request.width) / CGFloat(job.request.height), contentMode: .fit)
                    .frame(maxWidth: 220, maxHeight: 220)
                    VStack(alignment: .leading, spacing: 6) {
                        if let fraction = job.progress.fraction { ProgressView(value: fraction) } else { ProgressView().progressViewStyle(.linear) }
                        Text(job.progress.label)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 260)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(working.label + "…").foregroundStyle(.secondary)
                }
                if !center.draft.isEmpty { WritingText() }
            }
        }
    }
}

/// The last lines of what a model is writing. By itself, so that only this is redrawn as the words come in.
private struct WritingText: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Text(state.workflows.draft.suffix(700))
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: 130, alignment: .bottomLeading)
            .fixedSize(horizontal: false, vertical: true)
            .clipped()
    }
}

/// A text a step wrote, shortened until asked for.
private struct WrittenText: View {
    let text: String
    let isPrompt: Bool
    @ViewState private var showsAll = false
    @ViewState private var isCopied = false

    /// Long enough to be worth folding away.
    private var isLong: Bool { !isPrompt && text.count > 1200 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MarkdownText(text: isLong && !showsAll ? Self.beginning(of: text) : text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 12) {
                if isLong { Button(showsAll ? "Show Less" : "Show All") { showsAll.toggle() } }
                Button(isCopied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    isCopied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        isCopied = false
                    }
                }
            }
            .controlSize(.small)
        }
    }

    /// The first paragraphs, ending where one does.
    private static func beginning(of text: String) -> String {
        let start = text.prefix(900)
        let end = start.range(of: "\n", options: .backwards)?.lowerBound ?? start.endIndex
        return String(text[..<end]) + "\n\n…"
    }
}

private struct MadePicture: View {
    @Environment(AppState.self) private var state
    let id: UUID
    @ViewState private var image: NSImage?

    var body: some View {
        if let picture = state.images.pictures.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Rectangle().fill(.quaternary.opacity(0.6))
                            .aspectRatio(CGFloat(picture.request.width) / CGFloat(picture.request.height), contentMode: .fit)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: 380, maxHeight: 380, alignment: .leading)
                .accessibilityLabel(picture.title)
                .task(id: id) { image = NSImage(contentsOf: picture.fileURL) }
                HStack(spacing: 8) {
                    Button("Show in Images") {
                        state.images.selectedPictureID = id
                        state.show(.images)
                    }
                    Button("Copy") { PictureExport.copy(picture) }
                    Button("Save As…") { PictureExport.save(picture) }
                }
                .controlSize(.small)
            }
        } else {
            Label("The picture is no longer in the gallery.", systemImage: "photo")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

private struct MadeDocument: View {
    @Environment(AppState.self) private var state
    let url: URL
    let pageCount: Int?
    @ViewState private var cover: NSImage?
    @ViewState private var isGone = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                if let cover {
                    Image(nsImage: cover).resizable().scaledToFit()
                } else {
                    Rectangle().fill(.quaternary.opacity(0.6)).aspectRatio(0.77, contentMode: .fit)
                }
            }
            .frame(width: 130)
            .overlay(Rectangle().strokeBorder(.separator))
            .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(url.lastPathComponent)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                Text(isGone ? "The file is no longer there. Redo from Here makes it again." : [pageCount.map { $0 == 1 ? "1 page" : "\($0) pages" }, size].compactMap { $0 }.joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button("Open") { NSWorkspace.shared.open(url) }
                    Button("Save As…", action: save)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                .controlSize(.small)
                .disabled(isGone)
            }
        }
        .task(id: url) {
            guard let document = PDFDocument(url: url) else {
                isGone = true
                return
            }
            isGone = false
            cover = document.page(at: 0)?.thumbnail(of: CGSize(width: 390, height: 520), for: .mediaBox)
        }
    }

    private var size: String? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber).map { ByteFormat.fileSize($0.int64Value) }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = url.lastPathComponent
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            state.presentError("Could not save the PDF", error.localizedDescription)
        }
    }
}
