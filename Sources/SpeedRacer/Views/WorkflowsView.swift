import AppKit
import SpeedRacerCore
import SwiftUI

/// What stands for workflows wherever the app shows them.
let workflowSymbol = "point.3.connected.trianglepath.dotted"

extension Workflow.Kind {
    var symbol: String { self == .images ? "photo.on.rectangle.angled" : "square.stack.3d.up" }
}

extension WorkflowStep.Kind {
    var symbol: String {
        switch self {
        case .writePrompt: return "text.quote"
        case .makePicture: return "paintbrush"
        case .changePicture: return "wand.and.stars"
        case .writeText: return "text.alignleft"
        case .createPDF: return "doc.richtext"
        case .makeTestData: return "tablecells.badge.ellipsis"
        case .combineFiles: return "arrow.triangle.merge"
        case .summarizePDF: return "doc.text.magnifyingglass"
        }
    }
}

/// The sidebar of Workflows: the list of them.
struct WorkflowsSidebar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var center = state.workflows
        List(selection: $center.selectedID) {
            ForEach(center.workflows) { workflow in
                WorkflowRow(workflow: workflow)
                    .tag(workflow.id)
                    .contextMenu {
                        Button("Delete Workflow…", role: .destructive) { WorkflowActions.delete(workflow, in: state) }
                    }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                if center.unreadableCount > 0 {
                    Text(center.unreadableCount == 1 ? "1 workflow could not be read. Its file has been left alone."
                                                     : "\(center.unreadableCount) workflows could not be read. Their files have been left alone.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                Button {
                    center.selectedID = nil
                } label: {
                    Label("New Workflow", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderless)
            }
            .padding(12)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }
}

/// The rest of Workflows: the chosen workflow's runs or its setup, or the start of a new one.
struct WorkflowsContent: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if let workflow = state.workflows.selected {
            Group {
                if workflow.isBeingSetUp { WorkflowSetupView(workflow: workflow) } else { WorkflowDetail(workflow: workflow) }
            }
            .id(workflow.id)
        } else {
            NewWorkflowView()
        }
    }
}

enum WorkflowActions {
    @MainActor
    static func delete(_ workflow: Workflow, in state: AppState) {
        let center = state.workflows
        let documents = center.documentCount(ofWorkflow: workflow.id), runs = center.runs(for: workflow.id).count
        // One that was only started has nothing in it to ask about.
        if runs > 0 || !workflow.isBeingSetUp || workflow.steps.count > 1 {
            let alert = NSAlert()
            alert.messageText = "Delete “\(workflow.title)”?"
            alert.informativeText = runs == 0 ? "It has not been run, so there is nothing else to lose."
                : (runs == 1 ? "Its run is" : "Its \(runs) runs are") + " deleted too. " + kept(documents, madeTestData: workflow.steps.contains { $0.kind == .makeTestData })
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        Task {
            do { try await center.delete(workflow.id) } catch { state.presentError("Could not delete “\(workflow.title)”", error.localizedDescription) }
        }
    }

    @MainActor
    static func delete(_ run: WorkflowRun, in state: AppState) {
        let alert = NSAlert()
        alert.messageText = "Delete this run?"
        alert.informativeText = "What was typed and written for it is deleted. " + kept(run.documentNames.count, madeTestData: run.steps.contains { $0.folderPath != nil })
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do { try state.workflows.delete(run) } catch { state.presentError("Could not delete the run", error.localizedDescription) }
    }

    private static func kept(_ documents: Int, madeTestData: Bool) -> String {
        (documents == 0 ? "" : documents == 1 ? "The file it made goes to the Trash. " : "The \(documents) files made go to the Trash. ")
            + (madeTestData ? "Pictures stay in the gallery, and test data in its folder." : "Pictures stay in the gallery.")
    }
}

private struct WorkflowRow: View {
    @Environment(AppState.self) private var state
    let workflow: Workflow

    var body: some View {
        let working = state.workflows.working?.workflowID == workflow.id
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(workflow.title)
                    .lineLimit(1)
                Text(working ? "Running" : workflow.isBeingSetUp ? "Being set up" : workflow.steps.count == 1 ? "1 step" : "\(workflow.steps.count) steps")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } icon: {
            if working { ProgressView().controlSize(.small) } else { Image(systemName: workflow.kind.symbol) }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Starting one

/// The first question of a new workflow: is it about pictures, or something else?
private struct NewWorkflowView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Image(systemName: workflowSymbol)
                    .font(.system(size: 38))
                    .foregroundStyle(.secondary)
                Text("Put models to work one after another")
                    .font(.title2.weight(.semibold))
                Text("A workflow is a row of steps, each done by the model you choose for it. What one step makes, the next one works from. Set it up once, then run it as often as you like.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 520)
                HStack(alignment: .top, spacing: 14) {
                    KindCard(kind: .images, text: "Ends in a picture. You choose the steps and a model for each.",
                             example: [.writePrompt, .makePicture, .changePicture], note: needsNewerSystem ? "Pictures need macOS 26 or later." : nil)
                    KindCard(kind: .other, text: "Any steps in any order: writing, pictures, PDFs, and files of data, each working from any step before it.",
                             example: [.writeText, .createPDF], note: nil)
                }
                .frame(maxWidth: 640)
                .padding(.top, 8)
            }
            .padding(30)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The published image engine runs on macOS 26 and later. Someone with a build of their own knows better.
    private var needsNewerSystem: Bool {
        if #available(macOS 26, *) { return false }
        return state.images.engineBinary?.origin != .custom
    }
}

private struct KindCard: View {
    @Environment(AppState.self) private var state
    let kind: Workflow.Kind
    let text: String
    let example: [WorkflowStep.Kind]
    let note: String?
    @ViewState private var isHovering = false

    var body: some View {
        Button {
            state.workflows.add(kind)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                Label(kind.label, systemImage: kind.symbol)
                    .font(.title3.weight(.semibold))
                Text(text)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("For example")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    ForEach(Array(example.enumerated()), id: \.offset) { index, step in
                        Label("\(index + 1). \(step.label)", systemImage: step.symbol)
                            .font(.callout)
                    }
                }
                if let note {
                    Label(note, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
            .background(isHovering ? AnyShapeStyle(Color.accentColor.opacity(0.12)) : AnyShapeStyle(.quaternary.opacity(0.5)), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isHovering ? Color.accentColor : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Set up a new workflow of this kind")
    }
}

// MARK: - One workflow

struct WorkflowDetail: View {
    private enum Tab: String, CaseIterable {
        case run = "Run"
        case setup = "Setup"
    }

    @Environment(AppState.self) private var state
    let workflow: Workflow

    var body: some View {
        let center = state.workflows
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(workflow.title)
                        .font(.title2.weight(.semibold))
                        .lineLimit(1)
                    StatusLine(workflow: workflow)
                }
                Spacer(minLength: 12)
                // A page of the setup is open or it is not, which is all there is to say about which tab shows.
                Picker("View", selection: Binding(get: { center.page == nil ? Tab.run : .setup }, set: { center.page = $0 == .run ? nil : .general })) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                if center.working?.workflowID == workflow.id {
                    Button("Stop") { center.stop() }
                        .keyboardShortcut(".", modifiers: .command)
                        .help("Stop this run (Command-Period). What the finished steps made is kept.")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            Divider()
            if center.page == nil { WorkflowRunsView(workflow: workflow) } else { WorkflowSetupView(workflow: workflow) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// What a workflow is doing, or its steps while it does nothing. By itself, so that only this is redrawn as a
/// picture comes along.
private struct StatusLine: View {
    @Environment(AppState.self) private var state
    let workflow: Workflow

    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .lineLimit(2)
    }

    private var text: String {
        let center = state.workflows
        guard let working = center.working, working.workflowID == workflow.id, let run = center.run(working.runID),
              let index = run.steps.firstIndex(where: { $0.id == working.stepID }) else {
            return workflow.steps.map(\.title).joined(separator: " → ")
        }
        return "Step \(index + 1) of \(run.steps.count), \(run.steps[index].title): \(stage(of: working))"
    }

    /// Once the image engine has the picture, the picture itself tells how far it is.
    private func stage(of working: WorkflowCenter.Working) -> String {
        guard let job = state.images.job, job.workflowName != nil else { return working.label + "…" }
        if case .drawing = job.progress.stage { return "Drawing…" }
        return job.progress.label
    }
}

// MARK: - From the model views

/// Shown over the model views while a model is being looked for on a workflow's behalf.
struct WorkflowSearchBanner: View {
    @Environment(AppState.self) private var state
    let forPictures: Bool

    var body: some View {
        let center = state.workflows
        if let step = center.searchingStep(forPictures: forPictures), let workflow = center.workflow(with: step.id) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: workflowSymbol)
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Choosing a model for “\(step.title)” in “\(workflow.title)”")
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        Text("Download one if it is not on this Mac yet, then press Use in Workflow.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button("Back to the Workflow") {
                        center.returnToSearchingStep()
                        state.show(.workflows)
                    }
                    Button {
                        center.searchingStepID = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help("Stop choosing a model for the workflow")
                    .accessibilityLabel("Stop choosing")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.1))
                Divider()
            }
        }
    }
}

/// Takes the place of a model's own button while the model is one that a workflow's step could use.
struct UseInWorkflowButton: View {
    @Environment(AppState.self) private var state
    let choose: () -> Void

    var body: some View {
        Button("Use in Workflow") {
            // In this order, since the search is over once the step has its model.
            state.workflows.returnToSearchingStep()
            choose()
            state.show(.workflows)
        }
        .buttonStyle(.borderedProminent)
        .help("Use this model for the step, and go back to the workflow")
    }
}
