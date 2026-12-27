import SpeedRacerCore
import SwiftUI

/// Where a workflow is put together: its steps in a row at the top, and below them the page of the one that is chosen.
///
/// A new workflow is led through the pages in turn, ending with its name. After that the same pages are there to go back to in any order.
struct WorkflowSetupView: View {
    @Environment(AppState.self) private var state
    let workflow: Workflow
    /// Shows the further options of a step from the start, for looking at them.
    var showsOptions = false

    /// The open page. When none is, a new workflow is on the first step that still needs something, or else on its last.
    private var page: WorkflowCenter.Page {
        switch state.workflows.page {
        case .step(let id) where workflow.index(of: id) != nil: return .step(id)
        case .general: return .general
        default:
            guard workflow.isBeingSetUp else { return .general }
            let unfinished = state.workflows.problems(with: workflow).lazy.compactMap(\.stepID).first
            return (unfinished ?? workflow.steps.last?.id).map { .step($0) } ?? .general
        }
    }

    var body: some View {
        let page = page
        VStack(spacing: 0) {
            if workflow.isBeingSetUp {
                VStack(alignment: .leading, spacing: 2) {
                    Text("New “\(workflow.kind.label)” Workflow")
                        .font(.title2.weight(.semibold))
                    Text("Say what each step does and which model does it.")
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 14)
            }
            StepStrip(workflow: workflow, page: page)
            Divider()
            Form {
                switch page {
                case .general: GeneralPage(workflow: workflow)
                case .step(let id):
                    if let index = workflow.index(of: id) {
                        StepPage(workflow: workflow, index: index, showsOptions: showsOptions)
                            .id(id)
                    }
                }
            }
            .formStyle(.grouped)
            // Each page starts at its top.
            .id(page)
            if workflow.isBeingSetUp {
                Divider()
                WizardBar(workflow: workflow, page: page)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Settled here once. Otherwise the page would turn by itself as soon as its step needed nothing more, in the middle of a word.
        .onAppear { state.workflows.page = page }
    }
}

// MARK: - The row of steps

private struct StepStrip: View {
    @Environment(AppState.self) private var state
    let workflow: Workflow
    let page: WorkflowCenter.Page

    var body: some View {
        let center = state.workflows
        let troubled = Set(center.problems(with: workflow).compactMap(\.stepID))
        HStack(spacing: 0) {
            ScrollViewReader { scroller in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if !workflow.isBeingSetUp { generalChip("Name & Start", detail: "What it asks for") }
                        ForEach(Array(workflow.steps.enumerated()), id: \.element.id) { index, step in
                            if index > 0 { arrow }
                            chip(.step(step.id), symbol: step.kind.symbol, title: "\(index + 1). \(step.title)", detail: detail(step), hasProblem: troubled.contains(step.id))
                        }
                        if workflow.isBeingSetUp {
                            arrow
                            generalChip("Name It", detail: "Last page")
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                }
                .onChange(of: page) { withAnimation { scroller.scrollTo(page) } }
                .onAppear { scroller.scrollTo(page) }
            }
            // Beside the row and not in it, so that it stays in sight however many steps there are.
            if !workflow.isBeingSetUp {
                Divider()
                AddStepMenu(workflow: workflow)
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .padding(.horizontal, 14)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var arrow: some View {
        Image(systemName: "arrow.right")
            .imageScale(.small)
            .foregroundStyle(.tertiary)
    }

    private func generalChip(_ title: String, detail: String) -> some View {
        chip(.general, symbol: "tag", title: title, detail: detail, hasProblem: false)
    }

    private func detail(_ step: WorkflowStep) -> String {
        step.usesModel || step.needsModel ? step.modelName ?? "No model yet" : "By SpeedRacer"
    }

    private func chip(_ target: WorkflowCenter.Page, symbol: String, title: String, detail: String, hasProblem: Bool) -> some View {
        let isOpen = target == page
        return Button {
            state.workflows.page = target
        } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .foregroundStyle(isOpen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.callout.weight(.medium))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: 190, alignment: .leading)
                if hasProblem {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .imageScale(.small)
                        .foregroundStyle(.orange)
                        .help("This step still needs something")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isOpen ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.quaternary.opacity(0.5)), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isOpen ? Color.accentColor : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .id(target)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}

/// The kinds of step that can be added, with the likeliest first.
private struct AddStepMenu: View {
    @Environment(AppState.self) private var state
    let workflow: Workflow

    var body: some View {
        Menu {
            ForEach(workflow.kind.stepKinds) { kind in
                Button {
                    state.workflows.addStep(kind, to: workflow.id)
                } label: {
                    Label(kind.label, systemImage: kind.symbol)
                }
            }
        } label: {
            Label("Add a Step", systemImage: "plus")
        }
        .help("Add a step at the end")
    }
}

// MARK: - The way through a new workflow

/// Leads through the pages of a workflow that is being set up.
private struct WizardBar: View {
    @Environment(AppState.self) private var state
    let workflow: Workflow
    let page: WorkflowCenter.Page

    private var index: Int? {
        if case .step(let id) = page { return workflow.index(of: id) }
        return nil
    }

    var body: some View {
        let center = state.workflows
        HStack(spacing: 10) {
            Button("Cancel") { WorkflowActions.delete(workflow, in: state) }
                .help("Throw this workflow away")
            if let index, workflow.steps.count > 1 {
                Button("Remove This Step") { center.removeStep(workflow.steps[index].id) }
            }
            Spacer(minLength: 8)
            Button("Back") { center.page = previous.map { .step($0) } }
                .disabled(previous == nil)
            if let index, index == workflow.steps.count - 1, !workflow.lacksPicture {
                Button("Add Another Step") { center.addStep(workflow.suggestedNextKind, to: workflow.id) }
                    .help("Add a step that works from what this one makes")
            }
            if let index {
                Button("Continue") { center.goOn(from: index, in: workflow) }
                    .keyboardShortcut(.defaultAction)
                    .help(index + 1 < workflow.steps.count ? "Go to the next step" : workflow.lacksPicture ? "Go on to the step that makes the picture" : "Give the workflow a name")
            } else {
                Button("Finish") { center.finishSetup(of: workflow.id) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var previous: UUID? {
        guard let index else { return workflow.steps.last?.id }
        return index > 0 ? workflow.steps[index - 1].id : nil
    }
}

/// A workflow's name, what it asks for when it is run, and its steps at a glance.
private struct GeneralPage: View {
    @Environment(AppState.self) private var state
    let workflow: Workflow

    var body: some View {
        let center = state.workflows
        Section {
            TextField("Name", text: Binding(get: { workflow.name }, set: { name in center.update(workflow.id) { $0.name = name } }),
                      prompt: Text(workflow.suggestedName))
            if workflow.needsText {
                TextField("It asks", text: Binding(get: { workflow.question }, set: { question in center.update(workflow.id) { $0.question = question } }),
                          prompt: Text(workflow.kind.usualQuestion))
            }
        } header: {
            Text(workflow.isBeingSetUp ? "Give it a name" : "Name")
        } footer: {
            Text(start)
                .foregroundStyle(.secondary)
        }
        Section(workflow.isBeingSetUp ? "What you have put together" : "Steps") {
            ForEach(Array(workflow.steps.enumerated()), id: \.element.id) { index, step in
                Button {
                    center.page = .step(step.id)
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: step.kind.symbol)
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(index + 1). \(step.title)")
                            Text([step.usesModel || step.needsModel ? step.modelName ?? "No model yet" : step.kind == .createPDF ? "Laid out by SpeedRacer" : "Done by SpeedRacer",
                                  workflow.sources(of: step)].compactMap { $0 }.joined(separator: " · "))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .imageScale(.small)
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        let problems = center.problems(with: workflow)
        if !problems.isEmpty {
            Section {
                WorkflowProblems(workflow: workflow, problems: problems)
            } header: {
                Text("Before it can run")
            } footer: {
                if workflow.isBeingSetUp {
                    Text("You can finish now and see to this later.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        if !workflow.isBeingSetUp {
            Section {
                Button("Delete Workflow…", role: .destructive) { WorkflowActions.delete(workflow, in: state) }
            }
        }
    }

    private var start: String {
        var asked: [String] = []
        if workflow.needsText { asked.append("something to be typed") }
        if workflow.needsPicture { asked.append("a picture from the gallery") }
        let steps = workflow.askingSteps.map { "“\($0.title)”" }
        if !steps.isEmpty { asked.append("what to tell \(ListFormatter.localizedString(byJoining: steps))") }
        asked += workflow.placeSteps.map { "\($0.kind == .summarizePDF ? "the PDF" : "the folder") for “\($0.title)”" }
        return asked.isEmpty ? "It asks for nothing when it is run, so it does the same thing each time."
            : "Each time it is run, it asks for \(ListFormatter.localizedString(byJoining: asked))."
    }
}

extension Workflow {
    /// "from what you type and step 1", for a step's line in a list.
    fileprivate func sources(of step: WorkflowStep) -> String? {
        let names = (step.texts + step.pictures).compactMap { source -> String? in
            switch source {
            case .start: return "what you type"
            case .startPicture: return "a picture you choose"
            case .step(let id): return index(of: id).map { "step \($0 + 1)" }
            }
        }
        if step.kind.usesFiles {
            let thing = step.kind == .summarizePDF ? "a PDF" : "a folder"
            switch step.files.origin {
            case .asked: return "\(step.kind == .makeTestData ? "into" : "from") \(thing) you choose"
            case .step: return step.files.stepID.flatMap(index(of:)).map { "from step \($0 + 1)" }
            case .chosen:
                guard !step.files.path.isBlank else { return nil }
                return "\(step.kind == .makeTestData ? "into" : "from") \(WorkflowCenter.short(WorkflowCenter.url(step.files.path).path))"
            }
        }
        return names.isEmpty ? nil : "from " + ListFormatter.localizedString(byJoining: names)
    }
}

/// What keeps a workflow from running, each with a way to put it right where the app has one.
struct WorkflowProblems: View {
    @Environment(AppState.self) private var state
    let workflow: Workflow
    let problems: [WorkflowCenter.Problem]

    var body: some View {
        ForEach(problems) { problem in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(label(problem))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                switch problem.fix {
                case .installEngine: EngineInstallButton(title: "Install Engine")
                case .installImageEngine: EngineInstallButton(title: "Install Image Engine", kind: .image)
                case .getParts(let path):
                    if let model = state.images.installed.first(where: { $0.id == path }) { ImagePartsAction(model: model) }
                case .addStep: Button("Add the Step") { state.workflows.addStep(workflow.suggestedNextKind, to: workflow.id) }
                case nil:
                    if let id = problem.stepID, state.workflows.page != .step(id) {
                        Button("Show the Step") { state.workflows.page = .step(id) }
                    }
                }
            }
        }
    }

    private func label(_ problem: WorkflowCenter.Problem) -> String {
        guard let index = problem.stepID.flatMap(workflow.index(of:)) else { return problem.text }
        return "Step \(index + 1), \(workflow.steps[index].title): \(problem.text)"
    }
}

// MARK: - One step

private struct StepPage: View {
    @Environment(AppState.self) private var state
    let workflow: Workflow
    let index: Int
    @ViewState var showsOptions: Bool

    private var step: WorkflowStep { workflow.steps[index] }

    private func binding<Value>(_ keyPath: WritableKeyPath<WorkflowStep, Value>) -> Binding<Value> {
        let id = step.id
        return Binding(get: { state.workflows.workflow(with: id)?.steps.first { $0.id == id }?[keyPath: keyPath] ?? step[keyPath: keyPath] },
                       set: { value in state.workflows.updateStep(id) { $0[keyPath: keyPath] = value } })
    }

    var body: some View {
        let step = step
        kindSection
        if step.kind == .changePicture { useSection }
        if step.kind == .createPDF { lookSection }
        if step.kind.usesFiles { StepFilesSection(workflow: workflow, index: index) }
        if step.kind == .makeTestData { TestDataSection(step: step) }
        if step.kind == .combineFiles { CombineSection(step: step) }
        // A model that a step was given and has no use for any more is not offered again.
        if step.needsModel || (step.kind == .createPDF && step.modelPath != nil) { StepModelSection(step: step) }
        if step.takesWords, step.kind != .createPDF || step.modelPath != nil { instructionSection }
        if !step.kind.usesFiles { sourcesSection }
        optionsSection
        if !workflow.isBeingSetUp { placeSection }
    }

    // MARK: What it does

    @ViewBuilder private var kindSection: some View {
        let kind = Binding(get: { step.kind }, set: { state.workflows.setKind($0, of: step.id) })
        if workflow.isBeingSetUp {
            Section(index == 0 ? "What should happen first?" : "What should happen next?") {
                ForEach(workflow.kind.stepKinds) { choice in
                    ChoiceRow(isChosen: choice == step.kind) {
                        kind.wrappedValue = choice
                    } label: {
                        Image(systemName: choice.symbol)
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(choice.label)
                            Text(choice.explanation)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        } else {
            Section {
                Picker("Step \(index + 1)", selection: kind) {
                    ForEach(workflow.kind.stepKinds) { Text($0.label).tag($0) }
                }
            } footer: {
                Text(step.kind.explanation)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var useSection: some View {
        Section {
            Picker("How it is changed", selection: Binding(get: { step.picture.use }, set: { state.workflows.setUse($0, for: step.id) })) {
                ForEach(ImageBasis.Use.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if step.picture.use == .redraw {
                LabeledContent("Change") {
                    HStack {
                        Slider(value: binding(\.picture.change), in: ImageBasis.changeRange, step: 0.05)
                        Text("\(Int((step.picture.change * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                }
            } else if keepsLook {
                LabeledContent("Keep") {
                    HStack {
                        Slider(value: binding(\.picture.firmness), in: ImageBasis.firmnessRange, step: 0.05)
                        Text("\(Int((step.picture.firmness * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                }
            }
        } footer: {
            Text(useExplanation)
                .foregroundStyle(.secondary)
        }
    }

    /// True when the step's model keeps a picture's look through its likeness files, as an SDXL model does.
    private var keepsLook: Bool {
        step.keepsLook(with: state.workflows.imageModel(for: step)?.spec.family)
    }

    private var useExplanation: String {
        if keepsLook {
            return "\(state.workflows.imageModel(for: step)?.name ?? "The model") is shown the picture and draws a new one with its look: the person, the clothes and the place, "
                + "alike and not identical. Describe the whole new picture. Keep sets how firmly it is held to the look."
        }
        return step.picture.use == .keep
            ? "The model is shown the picture and draws a new one with the same person and place. Say what should be different. Models made for editing can do this, and SDXL models once their likeness files are on this Mac."
            : "The new picture is drawn over the old one, whose layout and colors carry over. A person's face is not held, and little is left of the picture when the change is large. Most image models can do this."
    }

    private var lookSection: some View {
        Section {
            Picker("Page design", selection: Binding(get: { step.modelPath != nil }, set: { state.workflows.setDesigned($0, for: step.id) })) {
                Text("SpeedRacer's own").tag(false)
                Text("Designed by a text model").tag(true)
            }
            .disabled(step.modelPath == nil && state.workflows.textModels.isEmpty)
            if step.modelPath == nil {
                Picker("Look", selection: binding(\.document.look)) {
                    ForEach(WorkflowDocumentOptions.Look.allCases) { Text($0.label).tag($0) }
                }
            }
        } header: {
            Text("How it looks")
        } footer: {
            Text(step.modelPath == nil
                ? "SpeedRacer lays the text and pictures out and makes the PDF, so this step needs no model."
                : "There are no models that make PDFs themselves, so the text model designs the page the way a web page is designed, and SpeedRacer turns it into a PDF. It suits flyers, menus and one-page sheets. For long texts, SpeedRacer's own look is quicker and doesn't shorten or reword your text.")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: What it is told

    private var instructionSection: some View {
        Section {
            TextBox(title: instructionTitle, text: binding(\.instruction), prompt: instructionPrompt, lines: 3...10)
            Toggle("Ask for this each time it is run", isOn: binding(\.asksEachTime))
        } header: {
            Text(instructionTitle)
        } footer: {
            Text(instructionNote)
                .foregroundStyle(.secondary)
        }
    }

    private var instructionTitle: String {
        switch step.kind {
        case .writePrompt: return "What to tell the model"
        case .makePicture: return "Words to add to the prompt"
        case .changePicture: return step.picture.use == .keep && !keepsLook ? "What to change" : "What the picture should show now"
        case .writeText: return "What to write"
        case .createPDF: return "How the page should look"
        case .summarizePDF: return "How to summarize it"
        case .makeTestData, .combineFiles: return ""
        }
    }

    private var instructionPrompt: String {
        switch step.kind {
        case .writePrompt: return "Turn the idea into one detailed picture prompt"
        case .makePicture: return step.texts.isEmpty ? "For example: a lighthouse at dusk, oil painting" : "Optional, for example: oil painting, soft light"
        case .changePicture: return step.picture.use == .keep && !keepsLook ? "For example: make it a rainy evening and add an umbrella" : "For example: the same street in winter, under snow"
        case .writeText: return "For example: a one-page handout for new volunteers, with a checklist at the end"
        case .createPDF: return "Optional, for example: a one-page flyer with a dark green header and two columns"
        case .summarizePDF: return "Optional, for example: five bullet points for someone who has two minutes"
        case .makeTestData, .combineFiles: return ""
        }
    }

    private var instructionNote: String {
        switch step.kind {
        case .writePrompt: return "SpeedRacer tells the model what a good picture prompt looks like, and which image model it is for. This is where to say what the prompts should have in common."
        case .makePicture: return step.texts.isEmpty ? "This is the whole prompt." : "Added after the prompt from the steps below, for a style you want every time."
        case .changePicture: return step.texts.isEmpty ? "The model gets this along with the picture." : "Added after the text from the steps below. It can be left empty."
        case .writeText: return "The model gets this along with the texts below. Say how long it should be and who it is for."
        case .createPDF: return "The model gets this along with the text and the names of the pictures."
        case .summarizePDF: return "The model gets this along with the text of the PDF. A PDF that is too long for the model to read at once is read in parts: the model takes notes on each, and writes the summary from its notes, which takes longer."
        case .makeTestData, .combineFiles: return ""
        }
    }

    // MARK: What it works from

    @ViewBuilder private var sourcesSection: some View {
        // In the order things happen, with what is typed first.
        let texts = Array(workflow.textSources(before: index).reversed()), pictures = Array(workflow.pictureSources(before: index).reversed())
        Section {
            if step.kind == .changePicture {
                Picker("Picture", selection: Binding(get: { step.pictures.first }, set: { source in state.workflows.updateStep(step.id) { $0.pictures = [source].compactMap { $0 } } })) {
                    if step.pictures.isEmpty { Text("Choose one").tag(WorkflowSource?.none) }
                    ForEach(pictures, id: \.self) { Text(name($0)).tag(WorkflowSource?.some($0)) }
                }
            }
            ForEach(texts, id: \.self) { source in
                Toggle(name(source), isOn: contains(source, \.texts, among: texts))
            }
            if step.kind == .createPDF {
                ForEach(pictures, id: \.self) { source in
                    Toggle(name(source), isOn: contains(source, \.pictures, among: pictures))
                }
            }
        } header: {
            Text("What it works from")
        }
    }

    private func name(_ source: WorkflowSource) -> String {
        switch source {
        case .start: return "What you type when you run it"
        case .startPicture: return "A picture you choose when you run it"
        case .step(let id):
            guard let index = workflow.index(of: id) else { return "A step that is gone" }
            let kind = workflow.steps[index].kind
            let made = kind.output == .picture ? "picture" : kind == .writePrompt ? "prompt" : kind == .summarizePDF ? "summary" : "text"
            return "The \(made) from step \(index + 1), \(workflow.steps[index].title)"
        }
    }

    private func contains(_ source: WorkflowSource, _ list: WritableKeyPath<WorkflowStep, [WorkflowSource]>, among all: [WorkflowSource]) -> Binding<Bool> {
        let id = step.id
        return Binding(get: { step[keyPath: list].contains(source) }, set: { isOn in
            state.workflows.updateStep(id) { step in
                let chosen = Set(step[keyPath: list]).subtracting(isOn ? [] : [source]).union(isOn ? [source] : [])
                step[keyPath: list] = all.filter(chosen.contains)
            }
        })
    }

    // MARK: Options

    private var optionsSection: some View {
        Section {
            // Not a disclosure group, whose contents a grouped form squeezes into one row.
            Button {
                withAnimation { showsOptions.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showsOptions ? 90 : 0))
                    Text("More options")
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsOptions ? "Shown" : "Hidden")
            if showsOptions {
                switch step.kind {
                case .writePrompt, .writeText, .summarizePDF:
                    Toggle("Let the model think first", isOn: binding(\.thinksFirst))
                        .help("Only concerns models that can reason before they answer. It takes several times longer.")
                case .makePicture, .changePicture: PictureOptions(step: step)
                case .createPDF:
                    Picker("Paper", selection: binding(\.document.paper)) {
                        ForEach(WorkflowDocumentOptions.Paper.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Number the pages", isOn: binding(\.document.numbersPages))
                case .makeTestData, .combineFiles: EmptyView()
                }
                TextField("Name of this step", text: binding(\.name), prompt: Text(step.kind.label))
            }
        }
    }

    private var placeSection: some View {
        Section {
            HStack {
                Button("Move Earlier") { state.workflows.update(workflow.id) { $0.moveStep(step.id, by: -1) } }
                    .disabled(index == 0)
                Button("Move Later") { state.workflows.update(workflow.id) { $0.moveStep(step.id, by: 1) } }
                    .disabled(index == workflow.steps.count - 1)
                Spacer()
                Button("Remove Step", role: .destructive) { state.workflows.removeStep(step.id) }
            }
        }
    }
}

/// A row to pick one of several, with a radio button in front.
private struct ChoiceRow<Content: View>: View {
    let isChosen: Bool
    var isEnabled = true
    let choose: () -> Void
    @ViewBuilder let label: Content

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: isChosen ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                HStack(spacing: 10) { label }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

// MARK: - The model

/// The models on this Mac that can do a step, and the way to one that is not here yet.
private struct StepModelSection: View {
    @Environment(AppState.self) private var state
    let step: WorkflowStep

    var body: some View {
        Section {
            if step.usesImageModel {
                let models = state.workflows.imageModels(for: step)
                ForEach(models) { imageRow($0) }
                if models.isEmpty { Text(noImageModel).foregroundStyle(.secondary) }
            } else {
                let models = state.workflows.textModels
                ForEach(models) { textRow($0) }
                if models.isEmpty {
                    Text("There is no text model on this Mac yet. One of 4 to 9 billion parameters writes well and leaves room for an image model.")
                        .foregroundStyle(.secondary)
                }
            }
            if isMissing {
                Label("\(step.modelName ?? "The chosen model") is no longer on this Mac.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            HStack(spacing: 12) {
                Button("Find a Model…", action: find)
                    .help("Look for a model to download, and come back here with it")
                if let progress { Text(progress).font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
            }
        } header: {
            Text("Which model should do it?")
        } footer: {
            if let note { Text(note).foregroundStyle(.secondary) }
        }
    }

    private var isMissing: Bool {
        guard step.modelPath != nil else { return false }
        return step.usesImageModel ? state.workflows.imageModel(for: step) == nil : state.workflows.textModel(for: step) == nil
    }

    private func textRow(_ model: InstalledModel) -> some View {
        let estimate = state.estimate(model.spec)
        let fits = state.workflows.fits(model)
        return ChoiceRow(isChosen: step.modelPath == model.id, isEnabled: fits) {
            state.workflows.choose(model, for: step.id)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(model.name).lineLimit(1)
                    if let task = model.task { TaskPill(task: task) }
                }
                Text([ByteFormat.gigabytes(model.spec.bytes),
                      state.measuredSpeed(model).map { "\(RunEstimate.format($0)) tok/s on this Mac" } ?? "\(estimate.speedLabel) expected"].joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VerdictBadge(estimate: estimate)
        }
    }

    private func imageRow(_ model: InstalledImageModel) -> some View {
        let estimate = state.images.estimator.estimate(model.spec)
        return HStack(spacing: 8) {
            ChoiceRow(isChosen: step.modelPath == model.id, isEnabled: estimate.fits) {
                state.workflows.choose(model, for: step.id)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(model.name).lineLimit(1)
                        if let task = model.task { TaskPill(task: task) }
                    }
                    Text([model.spec.family.label, "needs \(ByteFormat.gigabytes(estimate.memoryBytes))", pace(model)].compactMap { $0 }.joined(separator: " · "))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if model.isReady { ImageFitBadge(estimate: estimate) }
            }
            if !model.isReady { ImagePartsAction(model: model) }
        }
    }

    /// How long a picture takes with a model, when this Mac has made one with it or its family.
    private func pace(_ model: InstalledImageModel) -> String? {
        let request = state.workflows.exampleRequest(for: step, with: model)
        return state.images.expectedSeconds(request, with: model).map { "\(ImageTimings.describe(seconds: $0)) a picture" } ?? "\(request.steps) steps a picture"
    }

    private var noImageModel: String {
        let suggestion = "FLUX.2 klein 4B is a good one to start with: it both draws and edits, in about 5 GB."
        guard !state.images.installed.isEmpty else { return "There is no image model on this Mac yet. \(suggestion)" }
        return step.purpose == .changing ? "None of the image models on this Mac can keep what is in a picture. \(suggestion)" : "None of the image models on this Mac can draw from a prompt alone. \(suggestion)"
    }

    private var note: String? {
        if step.usesImageModel {
            if let model = state.workflows.imageModel(for: step), model.spec.family.needsStartingPicture, (step.picture.steps ?? model.recipe.steps) > 8 {
                return "\(model.name) is very slow at \(step.picture.steps ?? model.recipe.steps) steps: half an hour a picture on an M3 Pro. With its Lightning add-on, 4 steps and guidance 1, under More options, it is several times quicker."
            }
            let others = state.images.installed.count - state.workflows.imageModels(for: step).count
            guard others > 0, others < state.images.installed.count else { return nil }
            return "\(others == 1 ? "1 other image model is" : "\(others) other image models are") not listed, because \(others == 1 ? "it" : "they") cannot \(step.purpose == .changing ? "keep the person and scene of a picture" : "do this step")."
        }
        let others = state.workflows.textModels.count { !$0.isTaggedForWriting }
        guard others > 0 else { return nil }
        return "The last \(others == 1 ? "one is" : "\(others) are") tagged as something other than \(others == 1 ? "a model" : "models") for writing. The tag is only the uploader's word, so \(others == 1 ? "it" : "they") may do well all the same."
    }

    /// How a download that is under way is getting on, for someone who came back here to wait for it.
    private var progress: String? {
        let running = state.downloads.values.filter { $0.status == .downloading }
        guard !running.isEmpty else { return nil }
        let total = running.reduce(0) { $0 + $1.total }, written = running.reduce(0) { $0 + $1.written }
        return "\(running.count == 1 ? "A download is" : "\(running.count) downloads are") at \(total > 0 ? Int(Double(written) / Double(total) * 100) : 0)%"
    }

    private func find() {
        state.workflows.searchingStepID = step.id
        if let purpose = step.purpose {
            state.showImageModelSearch(for: purpose)
            state.show(.imageModels)
        } else {
            state.showChatModelSearch()
            state.show(.models)
        }
    }
}

// MARK: - Picture options

/// How a picture step makes its picture: shape, steps, guidance, seed, what to leave out, and add-ons.
private struct PictureOptions: View {
    @Environment(AppState.self) private var state
    let step: WorkflowStep

    private func change(_ edit: @escaping (inout WorkflowPictureOptions) -> Void) {
        state.workflows.updateStep(step.id) { edit(&$0.picture) }
    }

    var body: some View {
        let options = step.picture
        let model = state.workflows.imageModel(for: step)
        let recipe = model?.recipe
        let isDrawnOver = step.kind == .changePicture && !step.keepsPicture(with: model?.spec.family)
        if !isDrawnOver {
            Picker("Shape", selection: Binding(get: { options.shape }, set: { shape in change { $0.shape = shape } })) {
                Text(step.kind == .changePicture ? "Same as the picture" : "Square").tag(ImageShape?.none)
                ForEach(ImageShape.allCases.filter { step.kind == .changePicture || $0 != .square }) { Text($0.label).tag(ImageShape?.some($0)) }
            }
        }
        if let recipe {
            OptionSlider(title: "Steps", value: options.steps.map(Double.init), usual: Double(recipe.steps),
                         range: Double(ImageRecipe.stepRange.lowerBound)...Double(ImageRecipe.stepRange.upperBound), step: 1, format: "%.0f") { value in
                change { $0.steps = value.map { Int($0.rounded()) } }
            }
            if recipe.guidanceKind != .fixed {
                OptionSlider(title: "Guidance", value: options.guidance, usual: recipe.guidance, range: ImageRecipe.guidanceRange, step: 0.5, format: "%.1f") { value in
                    change { $0.guidance = value }
                }
            }
            if recipe.guidanceKind == .prompt {
                TextField("Leave out", text: Binding(get: { options.negativePrompt }, set: { text in change { $0.negativePrompt = text } }),
                          prompt: Text("For example: blurry, text, extra fingers"))
            }
        }
        Toggle("Use the same seed each time", isOn: Binding(get: { options.seed != nil }, set: { isOn in change { $0.seed = isOn ? ImageRequest.randomSeed() : nil } }))
            .help("The same seed, prompt and settings give the same picture")
        if options.seed != nil {
            TextField("Seed", value: Binding(get: { options.seed ?? 0 }, set: { seed in
                change { $0.seed = min(max(seed, ImageSettings.seedRange.lowerBound), ImageSettings.seedRange.upperBound) }
            }), format: .number.grouping(.never))
        }
        if let model {
            let addOns = state.images.addOns(for: model)
            // Still switched on, though its file is gone. Each run would go on mentioning it.
            ForEach(options.addOns.filter { use in !addOns.contains { $0.path == use.path } }, id: \.path) { use in
                Toggle("Add-on: \(use.name), which is no longer on this Mac", isOn: Binding(get: { true }, set: { _ in change { $0.addOns.removeAll { $0.path == use.path } } }))
            }
            ForEach(addOns) { addOn in
                let use = options.addOns.first { $0.path == addOn.path }
                Toggle("Add-on: \(addOn.name)", isOn: Binding(get: { use != nil }, set: { isOn in
                    change { picture in
                        picture.addOns.removeAll { $0.path == addOn.path }
                        if isOn { picture.addOns.append(ImageAddOnUse(path: addOn.path, name: addOn.name)) }
                    }
                }))
                if let use {
                    OptionSlider(title: "Its strength", value: use.strength, usual: ImageAddOnUse.usualStrength, range: ImageAddOnUse.strengthRange, step: 0.05, format: "%.2f") { value in
                        change { picture in
                            if let index = picture.addOns.firstIndex(where: { $0.path == addOn.path }) { picture.addOns[index].strength = value ?? ImageAddOnUse.usualStrength }
                        }
                    }
                    if !addOn.triggerWords.isEmpty {
                        Text("Its maker says to have these words in the prompt: \(addOn.triggerWords.joined(separator: ", "))")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// A slider for a setting that is the model's own until it is moved.
private struct OptionSlider: View {
    let title: String
    let value: Double?
    let usual: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: String
    let set: (Double?) -> Void

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: Binding(get: { value ?? usual }, set: { set($0) }), in: range, step: step)
                Text(String(format: format, value ?? usual))
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
                Button {
                    set(nil)
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .buttonStyle(.borderless)
                .disabled(value == nil || value == usual)
                .help("Go back to what suits the model")
            }
        }
    }
}
