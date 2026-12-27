import Foundation
import Observation
import SpeedRacerCore

/// Keeps the user's workflows and runs them: one step after another, each with a model of its own.
///
/// One run happens at a time. A writing step borrows a text engine and a picture step uses the image engine, each for
/// only as long as it works, so a workflow can use more models than fit in this Mac's memory together.
@MainActor
@Observable
final class WorkflowCenter {
    /// The run in progress.
    struct Working: Equatable {
        var workflowID: UUID
        var runID: UUID
        var stepID: UUID
        var stage: String
        /// Which of several things the step is on: "Part 3 of 9", or the name of a file.
        var part = ""

        /// Both, for showing.
        var label: String { part.isEmpty ? stage : "\(part): \(stage)" }
    }

    /// What a workflow is given when it is run.
    struct Input: Equatable {
        var text = ""
        var pictureID: UUID?
        /// Words for the steps that ask each time, by the step's id.
        var answers: [String: WorkflowAnswer] = [:]
        /// The folder or file for the steps that ask for one each time, by the step's id.
        var places: [String: String] = [:]
    }

    /// A page of a workflow's setup: its name and what it asks for, or one of its steps.
    enum Page: Hashable {
        case general
        case step(UUID)
    }

    private(set) var workflows: [Workflow]
    /// Newest first.
    private(set) var runs: [WorkflowRun]
    private(set) var working: Working?
    /// What the text model at work has written so far. Apart from `working`, since it changes many times a second.
    private(set) var draft = ""
    /// Workflows whose files could not be read. The files are left as they are.
    let unreadableCount: Int

    /// The workflow the window shows. `nil` shows the start of a new one.
    var selectedID: UUID? { didSet { if selectedID != oldValue { page = nil } } }
    /// The page of its setup that is open. `nil` leaves the choice to the window.
    var page: Page?
    /// What was last typed and chosen for each workflow, kept while the app is open.
    var inputs: [UUID: Input] = [:]
    /// The step that a model is being looked for in the model windows.
    var searchingStepID: UUID?

    /// Moves a file to the Trash. Tests pass one that uses a folder of their own.
    private let trasher: (URL) throws -> URL
    @ObservationIgnored private var task: Task<Void, Never>?
    /// What steps were like before their kind was changed, so that a click on the wrong kind loses nothing.
    @ObservationIgnored private var formerSelves: [UUID: [WorkflowStep.Kind: WorkflowStep]] = [:]
    /// What the steps of a row worked from when the row was last changed, by the ids and kinds in it.
    @ObservationIgnored private var formerSources: [[String]: [UUID: (texts: [WorkflowSource], pictures: [WorkflowSource])]] = [:]
    /// For tests: these answer in place of the engines.
    @ObservationIgnored var scriptedWriter: (([ChatClient.Turn]) async throws -> String)?
    @ObservationIgnored var scriptedPainter: ((ImageRequest) async throws -> GeneratedImage)?
    /// For tests: makes test data come out the same each time.
    @ObservationIgnored var testDataSeed: UInt64?
    /// How much of a PDF a model is given to read at once, in tokens. A longer one is read in parts. Tests make it small.
    @ObservationIgnored var readingRoom = Room.reading

    init(trasher: @escaping (URL) throws -> URL = FileWorkspace.moveToTrash) {
        self.trasher = trasher
        let saved = WorkflowStore.loadWorkflows()
        workflows = saved.workflows
        unreadableCount = saved.unreadable
        var runs = WorkflowStore.loadRuns()
        for index in runs.indices where runs[index].status == .running {
            runs[index].markInterrupted()
            WorkflowStore.save(runs[index])
        }
        self.runs = runs
        selectedID = saved.workflows.first?.id
    }

    /// For app shutdown. A run that is cut off says so when the app is next opened.
    func shutDown() {
        task?.cancel()
        for index in runs.indices where runs[index].status == .running {
            runs[index].markInterrupted()
            WorkflowStore.save(runs[index])
        }
    }

    // MARK: Workflows

    func workflow(_ id: UUID?) -> Workflow? { workflows.first { $0.id == id } }

    var selected: Workflow? { workflow(selectedID) }

    /// Starts a workflow with the step that its kind usually begins with, and opens its setup.
    func add(_ kind: Workflow.Kind) {
        let workflow = Workflow(kind: kind, isBeingSetUp: true)
        workflows.append(workflow)
        selectedID = workflow.id
        addStep(workflow.suggestedNextKind, to: workflow.id)
    }

    /// Changes a workflow and saves it.
    func update(_ id: UUID, _ change: (inout Workflow) -> Void) {
        guard let index = workflows.firstIndex(where: { $0.id == id }) else { return }
        var workflow = workflows[index]
        change(&workflow)
        restoreSources(in: &workflow, before: workflows[index])
        guard workflow != workflows[index] else { return }
        workflows[index] = workflow
        WorkflowStore.save(workflow)
    }

    /// Lets every step work from what it did before when a row of steps is as it was again.
    ///
    /// A step that is moved, or made into another kind, can take away what a later one works from. It is put back when the step
    /// is, so that a wrong click costs nothing. What has been chosen by hand since then stays.
    private func restoreSources(in workflow: inout Workflow, before: Workflow) {
        func row(_ workflow: Workflow) -> [String] { workflow.steps.map { "\($0.id) \($0.kind)" } }
        guard row(workflow) != row(before) else {
            for (old, new) in zip(before.steps, workflow.steps) where old.texts != new.texts || old.pictures != new.pictures {
                for row in formerSources.keys { formerSources[row]?[new.id] = nil }
            }
            return
        }
        formerSources[row(before)] = Dictionary(uniqueKeysWithValues: before.steps.map { ($0.id, ($0.texts, $0.pictures)) })
        for index in workflow.steps.indices {
            guard let former = formerSources[row(workflow)]?[workflow.steps[index].id] else { continue }
            (workflow.steps[index].texts, workflow.steps[index].pictures) = former
        }
    }

    func updateStep(_ stepID: UUID, _ change: (inout WorkflowStep) -> Void) {
        guard let workflow = workflow(with: stepID), let index = workflow.index(of: stepID) else { return }
        update(workflow.id) { workflow in
            change(&workflow.steps[index])
            // Test data needs a model from the moment one of its columns is to be thought up by one.
            if workflow.steps[index].kind == .makeTestData, workflow.steps[index].needsModel, workflow.steps[index].modelPath == nil {
                giveModel(to: &workflow.steps[index], in: workflow)
            }
        }
    }

    func workflow(with stepID: UUID) -> Workflow? { workflows.first { $0.index(of: stepID) != nil } }

    /// Adds a step at the end, with a model to start from, and opens its page.
    func addStep(_ kind: WorkflowStep.Kind, to id: UUID) {
        update(id) { workflow in
            var step = workflow.append(kind)
            giveModel(to: &step, in: workflow)
            workflow.steps[workflow.steps.count - 1] = step
            page = .step(step.id)
        }
    }

    /// Changes what a step does. It starts afresh, unless it was of that kind before: then it is as it was left.
    func setKind(_ kind: WorkflowStep.Kind, of stepID: UUID) {
        guard let id = workflow(with: stepID)?.id else { return }
        update(id) { workflow in
            guard let index = workflow.index(of: stepID), workflow.steps[index].kind != kind else { return }
            formerSelves[stepID, default: [:]][workflow.steps[index].kind] = workflow.steps[index]
            workflow.setKind(kind, ofStepAt: index)
            if let former = formerSelves[stepID]?[kind] {
                workflow.steps[index] = former
                workflow.repairSources()
            } else {
                giveModel(to: &workflow.steps[index], in: workflow)
            }
        }
    }

    /// Goes on to the page after a step's. A workflow that should end in a picture is led to a step that makes one before it is given a name.
    func goOn(from index: Int, in workflow: Workflow) {
        if index + 1 < workflow.steps.count {
            page = .step(workflow.steps[index + 1].id)
        } else if workflow.lacksPicture {
            addStep(workflow.suggestedNextKind, to: workflow.id)
        } else {
            page = .general
        }
    }

    func removeStep(_ stepID: UUID) {
        guard let workflow = workflow(with: stepID), let index = workflow.index(of: stepID) else { return }
        if searchingStepID == stepID { searchingStepID = nil }
        let beside = index > 0 ? workflow.steps[index - 1].id : workflow.steps.dropFirst().first?.id
        if page == .step(stepID) { page = beside.map(Page.step) ?? .general }
        update(workflow.id) { $0.removeStep(stepID) }
    }

    /// Ends the first setup of a workflow, gives it a name if it has none, and shows where it is run.
    func finishSetup(of id: UUID) {
        update(id) { workflow in
            if workflow.name.isBlank {
                let taken = Set(workflows.map(\.title)), name = workflow.suggestedName
                workflow.name = ([name] + (2...99).map { "\(name) \($0)" }).first { !taken.contains($0) } ?? name
            }
            workflow.isBeingSetUp = false
        }
        page = nil
        if workflow(id)?.steps.contains(where: { $0.id == searchingStepID }) == true { searchingStepID = nil }
    }

    /// How many files a workflow's runs have made and kept, which go to the Trash with it: PDFs, and data files put together.
    func documentCount(ofWorkflow id: UUID) -> Int { runs(for: id).reduce(0) { $0 + $1.documentNames.count } }

    /// Deletes a workflow and its runs. Their PDFs go to the Trash, and their pictures stay in the gallery.
    func delete(_ id: UUID) async throws {
        if working?.workflowID == id {
            task?.cancel()
            await task?.value
        }
        for run in runs(for: id) { try delete(run) }
        workflows.removeAll { $0.id == id }
        inputs[id] = nil
        WorkflowStore.delete(id)
        if selectedID == id { selectedID = workflows.first?.id }
    }

    // MARK: Models

    /// The models for a writing step, or for designing a PDF's pages: every model there is to chat with. Those that are tagged as something else
    /// come last, since the tag is only their uploader's word for it.
    var textModels: [InstalledModel] {
        let models = AppState.shared.chatModels
        return models.filter { $0.isTaggedForWriting } + models.filter { !$0.isTaggedForWriting }
    }

    /// The image models that can do a picture step the way it is set up.
    func imageModels(for step: WorkflowStep) -> [InstalledImageModel] {
        AppState.shared.images.installed.filter { step.suits($0.spec.family) }
    }

    func textModel(for step: WorkflowStep) -> InstalledModel? {
        AppState.shared.chatModels.first { $0.id == step.modelPath }
    }

    func imageModel(for step: WorkflowStep) -> InstalledImageModel? {
        AppState.shared.images.installed.first { $0.id == step.modelPath }
    }

    func choose(_ model: InstalledModel, for stepID: UUID) {
        updateStep(stepID) { step in
            step.modelPath = model.id
            step.modelName = model.name
        }
        if searchingStepID == stepID { searchingStepID = nil }
    }

    func choose(_ model: InstalledImageModel, for stepID: UUID) {
        updateStep(stepID) { give(model, to: &$0) }
        if searchingStepID == stepID { searchingStepID = nil }
    }

    /// Gives a step an image model in place of the one it had. Steps and guidance set by hand suit one kind of model and add-ons are made
    /// for one family, so what does not go with the new one is dropped.
    private func give(_ model: InstalledImageModel?, to step: inout WorkflowStep) {
        if step.modelPath != nil, step.modelPath != model?.id {
            // A model that is gone cannot be asked what suited it.
            if model == nil || imageModel(for: step)?.recipe != model?.recipe { (step.picture.steps, step.picture.guidance) = (nil, nil) }
            let fitting = Set(model.map { AppState.shared.images.addOns(for: $0).map(\.path) } ?? [])
            step.picture.addOns.removeAll { !fitting.contains($0.path) }
        }
        (step.modelPath, step.modelName) = (model?.id, model?.name)
    }

    /// Has a text model design a PDF's pages, or goes back to the app's own look.
    func setDesigned(_ isDesigned: Bool, for stepID: UUID) {
        guard let workflow = workflow(with: stepID) else { return }
        updateStep(stepID) { step in
            // It was asked for, so any model will do when there is no likely one.
            let model = isDesigned ? usualTextModel(in: workflow) ?? textModels.first { fits($0) } ?? textModels.first : nil
            (step.modelPath, step.modelName) = (model?.id, model?.name)
        }
    }

    /// Changes how a picture is changed, with a model that can do it that way when the chosen one cannot.
    func setUse(_ use: ImageBasis.Use, for stepID: UUID) {
        guard let workflow = workflow(with: stepID) else { return }
        updateStep(stepID) { step in
            step.picture.use = use
            if imageModel(for: step).map({ !step.suits($0.spec.family) }) ?? true { giveModel(to: &step, in: workflow) }
        }
    }

    /// Gives a step without a model the likeliest one: a model the workflow has already, which then need not be loaded
    /// anew, or else the one in use in the app, or else the first that fits.
    private func giveModel(to step: inout WorkflowStep, in workflow: Workflow) {
        if step.usesImageModel {
            let app = AppState.shared
            let models = imageModels(for: step).filter { $0.isReady && app.images.estimator.estimate($0.spec).fits }
            let used = workflow.steps.compactMap(\.modelPath)
            give(models.first { used.contains($0.id) } ?? models.first { $0.id == app.settings.images.selectedModelPath } ?? models.first, to: &step)
        } else if step.needsModel {
            let model = usualTextModel(in: workflow)
            (step.modelPath, step.modelName) = (model?.id, model?.name)
        }
    }

    private func usualTextModel(in workflow: Workflow) -> InstalledModel? {
        let app = AppState.shared
        let models = textModels.filter { fits($0) }
        let used = workflow.steps.compactMap(\.modelPath)
        return models.first { used.contains($0.id) } ?? models.first { $0.id == app.settings.selectedModelPath } ?? models.first(where: \.isTaggedForWriting)
    }

    func fits(_ model: InstalledModel) -> Bool {
        AppState.shared.estimator.estimate(model.spec, requestedContext: AutomationCenter.contextSize).fits
    }

    // MARK: Looking for a model

    /// The step a model is being looked for in the Models window, or in Image Models.
    func searchingStep(forPictures: Bool) -> WorkflowStep? {
        guard let id = searchingStepID, let step = workflow(with: id)?.steps.first(where: { $0.id == id }) else { return nil }
        return step.usesImageModel == forPictures ? step : nil
    }

    func searchingStep(wanting model: InstalledModel) -> WorkflowStep? {
        model.isHelperFile ? nil : searchingStep(forPictures: false)
    }

    func searchingStep(wanting model: InstalledImageModel) -> WorkflowStep? {
        guard let step = searchingStep(forPictures: true), step.suits(model.spec.family) else { return nil }
        return step
    }

    /// Turns Workflows to the step a model was looked for, and ends the search. The caller shows it.
    func returnToSearchingStep() {
        if let id = searchingStepID, let workflow = workflow(with: id) {
            selectedID = workflow.id
            page = .step(id)
        }
        searchingStepID = nil
    }

    // MARK: What is in the way

    /// Something to put right before a workflow can run.
    struct Problem: Identifiable, Equatable {
        /// What the app can offer to do about it.
        enum Fix: Equatable {
            case installEngine, installImageEngine
            /// Fetches the shared parts of an image model.
            case getParts(modelPath: String)
            /// Adds the step that is usually next.
            case addStep
        }

        /// The step it is about. `nil` when it is about more than one.
        var stepID: UUID?
        var text: String
        var fix: Fix?

        var id: String { (stepID?.uuidString ?? "") + text }
    }

    /// Everything that keeps a workflow from running, most basic first.
    func problems(with workflow: Workflow) -> [Problem] {
        let app = AppState.shared
        guard !workflow.steps.isEmpty else { return [Problem(text: "It has no steps yet. Add one.", fix: .addStep)] }
        var problems: [Problem] = []
        if workflow.lacksPicture { problems.append(Problem(text: "None of its steps makes a picture yet. Add one that does.", fix: .addStep)) }
        if app.engineBinary == nil, workflow.steps.contains(where: \.usesTextModel) {
            problems.append(Problem(text: "The engine that runs text models is not installed yet.", fix: .installEngine))
        }
        if app.images.engineBinary == nil, workflow.steps.contains(where: \.usesImageModel) {
            problems.append(Problem(text: "The image engine, which draws the pictures, is not installed yet.", fix: .installImageEngine))
        }
        for (index, step) in workflow.steps.enumerated() {
            if let problem = modelProblem(step) { problems.append(problem) }
            problems += workflow.problems(ofStepAt: index).map { Problem(stepID: step.id, text: $0) }
            if let problem = placeProblem(step) { problems.append(Problem(stepID: step.id, text: problem)) }
        }
        return problems
    }

    /// What is wrong with the folder or file that was chosen in a step's setup. `nil` when nothing is, or when none was chosen there.
    private func placeProblem(_ step: WorkflowStep) -> String? {
        guard step.kind.usesFiles, step.files.origin == .chosen, !step.files.path.isBlank else { return nil }
        let url = Self.url(step.files.path)
        // Test data makes its folder when it is not there.
        if step.kind == .makeTestData { return TestDataFiles.problem(with: url) }
        return FileManager.default.fileExists(atPath: url.path) ? nil : "\(Self.short(url.path)) is no longer there. Choose another."
    }

    nonisolated static func url(_ path: String) -> URL {
        URL(fileURLWithPath: (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath)
    }

    /// A path as it is shown: with a tilde for the home folder.
    nonisolated static func short(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    private func modelProblem(_ step: WorkflowStep) -> Problem? {
        // A step that only moves data has no use for a model, even one it was given while it had.
        guard step.usesModel || step.needsModel || step.kind == .createPDF else { return nil }
        guard let path = step.modelPath else { return step.needsModel ? Problem(stepID: step.id, text: "Choose a model.") : nil }
        let name = step.modelName ?? (path as NSString).lastPathComponent
        let gone = Problem(stepID: step.id, text: "\(name) is no longer on this Mac. Choose another model.")
        if step.usesImageModel {
            guard let model = imageModel(for: step) else { return gone }
            guard step.suits(model.spec.family) else {
                return Problem(stepID: step.id, text: step.kind == .makePicture
                    ? "\(model.name) only changes pictures. Choose a model that draws them."
                    : step.picture.use == .keep && ImageHelper.likeness.isOffered(for: model.spec.family)
                        ? "\(model.name) needs its likeness files to keep the look of a picture. Get them in Images, above the prompt, or choose another model."
                        : "\(model.name) cannot \(step.picture.use == .keep ? "keep the person and scene of a picture" : "draw over a picture"). Choose another model.")
            }
            guard model.isReady else {
                let bytes = model.missingParts.reduce(0) { $0 + $1.bytes }
                return Problem(stepID: step.id, text: "\(model.name) needs parts that are not on this Mac (\(ByteFormat.gigabytes(bytes))).", fix: .getParts(modelPath: model.id))
            }
            guard AppState.shared.images.estimator.estimate(model.spec).fits else {
                return Problem(stepID: step.id, text: "\(model.name) is too large for this Mac. Choose a smaller model.")
            }
            // It may fit by itself and not with its add-ons, or not beside the picture that it is shown.
            do { try AppState.shared.images.estimate(exampleRequest(for: step, with: model), with: model) } catch { return Problem(stepID: step.id, text: error.localizedDescription) }
            return nil
        }
        guard let model = textModel(for: step) else { return gone }
        return fits(model) ? nil : Problem(stepID: step.id, text: "\(model.name) is too large for this Mac. Choose a smaller model.")
    }

    /// A request like those a step will make, for telling beforehand how long a picture takes and whether there is room for it.
    func exampleRequest(for step: WorkflowStep, with model: InstalledImageModel) -> ImageRequest {
        var request = step.pictureRequest(prompt: "", for: model, addOns: step.picture.addOns)
        if step.kind == .changePicture {
            request.basis = ImageBasis(pictureID: step.id, use: step.picture.use, change: step.picture.change, firmness: step.picture.firmness)
                .resolvedForThisMac(model.spec.family)
        }
        return request
    }

    /// What was typed for a workflow, or was given to its last run when nothing has been typed since the app was opened.
    ///
    /// A step that asks starts from the words in its setup. Others that were typed there count until the setup says something else.
    func input(for workflow: Workflow) -> Input {
        var input = inputs[workflow.id] ?? runs(for: workflow.id).first.map { Input(text: $0.text, pictureID: $0.pictureID, answers: $0.answers, places: $0.places) } ?? Input()
        for step in workflow.askingSteps where input.answers[step.id.uuidString]?.isCurrent(for: step) != true {
            input.answers[step.id.uuidString] = WorkflowAnswer(step.instruction, to: step)
        }
        return input
    }

    /// Puts what a run was given in the form, to start from the same again. A step may have been left with the words of its setup,
    /// which has others by now.
    func useInput(of run: WorkflowRun) {
        guard let workflow = workflow(run.workflowID) else { return }
        var input = Input(text: run.text, pictureID: run.pictureID, places: run.places)
        for step in workflow.askingSteps {
            guard let result = run.result(of: step.id), result.wasAsked, result.kind == step.kind else { continue }
            input.answers[step.id.uuidString] = WorkflowAnswer(run.answers[step.id.uuidString]?.words ?? result.instruction, to: step)
        }
        inputs[workflow.id] = input
    }

    /// What still has to be typed or chosen before a workflow can run. `nil` when nothing is missing.
    func missingInput(for workflow: Workflow) -> String? {
        let input = input(for: workflow)
        if workflow.needsText, input.text.isBlank { return "Type something to start from." }
        if workflow.needsPicture, picture(input.pictureID) == nil { return "Choose the picture to start from." }
        for step in workflow.askingSteps where (input.answers[step.id.uuidString]?.words ?? "").isBlank && needsWords(step) { return "Fill in “\(step.title)”." }
        for step in workflow.placeSteps {
            if let problem = Self.placeProblem(input.places[step.id.uuidString], for: step) { return problem }
        }
        return nil
    }

    /// What is wrong with the folder or file a step was given for a run. `nil` when it will do.
    private static func placeProblem(_ path: String?, for step: WorkflowStep) -> String? {
        guard let path, !path.isBlank else { return "Choose \(step.kind == .summarizePDF ? "the PDF" : "the folder") for “\(step.title)”." }
        if step.kind == .makeTestData { return TestDataFiles.problem(with: url(path)) }
        return FileManager.default.fileExists(atPath: url(path).path) ? nil : "\(short(url(path).path)) is no longer there. Choose another for “\(step.title)”."
    }

    /// Whether a step that asks each time can do nothing without an answer.
    private func needsWords(_ step: WorkflowStep) -> Bool {
        switch step.kind {
        case .writePrompt, .writeText: return true
        // A picture that has a prompt from an earlier step does without words of its own.
        case .makePicture, .changePicture: return step.texts.isEmpty
        // A summary has a usual form, which words only change.
        case .createPDF, .summarizePDF, .makeTestData, .combineFiles: return false
        }
    }

    private func picture(_ id: UUID?) -> GeneratedImage? { AppState.shared.images.pictures.first { $0.id == id } }

    // MARK: Runs

    func runs(for id: UUID) -> [WorkflowRun] { runs.filter { $0.workflowID == id } }

    func run(_ id: UUID) -> WorkflowRun? { runs.first { $0.id == id } }

    /// Runs a workflow from the start. Does nothing while another run is going.
    @discardableResult
    func run(_ workflow: Workflow, with input: Input) -> UUID? {
        guard working == nil, !workflow.steps.isEmpty else { return nil }
        // Words that were left as the setup has them were not typed. When the step is done again, it goes by the setup of that time.
        let answers = input.answers.filter { id, answer in workflow.askingSteps.contains { $0.id.uuidString == id && $0.instruction != answer.words } }
        let places = input.places.filter { id, _ in workflow.placeSteps.contains { $0.id.uuidString == id } }
        return start(WorkflowRun(workflowID: workflow.id, text: workflow.needsText ? input.text : "", pictureID: workflow.needsPicture ? input.pictureID : nil,
                                 answers: answers, places: places, steps: workflow.steps.map { WorkflowStepResult(step: $0) }), of: workflow)
    }

    /// Does a step of an earlier run and what follows it over again, as the workflow is set up now. The earlier run stays as it is.
    @discardableResult
    func redo(_ runID: UUID, from stepID: UUID) -> UUID? {
        guard working == nil, let run = run(runID), let workflow = workflow(run.workflowID),
              let next = redone(run, from: stepID, in: workflow), missingInput(for: workflow, in: next) == nil else { return nil }
        // Each run has its PDFs in a folder of its own, so one that is kept is copied there.
        for name in next.documentNames {
            AppPaths.ensure(WorkflowStore.folder(ofRun: next.id))
            try? FileManager.default.copyItem(at: WorkflowStore.documentURL(name, ofRun: run.id), to: WorkflowStore.documentURL(name, ofRun: next.id))
        }
        return start(next, of: workflow)
    }

    /// The run that does a step of an earlier one and what follows it over again. It is given what that one was. What the setup asks for by now
    /// and did not then, and what is no longer there, comes from the form.
    private func redone(_ run: WorkflowRun, from stepID: UUID, in workflow: Workflow) -> WorkflowRun? {
        guard var next = run.redone(from: stepID, in: workflow, isStillThere: { isStillThere($0, in: run) }) else { return nil }
        let input = input(for: workflow)
        if workflow.needsText, next.text.isBlank { next.text = input.text }
        if workflow.needsPicture, picture(next.pictureID) == nil { next.pictureID = input.pictureID ?? next.pictureID }
        for step in workflow.askingSteps where next.result(of: step.id)?.status != .done {
            // What it was told then still goes, unless that was for a step of another kind, or has come to nothing.
            if let asked = run.result(of: step.id), asked.wasAsked, asked.kind == step.kind, !instruction(for: step, in: next).isBlank { continue }
            next.answers[step.id.uuidString] = input.answers[step.id.uuidString].flatMap { $0.words == step.instruction ? nil : $0 }
        }
        // A folder or file that the run was not given, because the step did not ask for one then, comes from the form too.
        for step in workflow.placeSteps where next.result(of: step.id)?.status != .done && (next.places[step.id.uuidString] ?? "").isBlank {
            next.places[step.id.uuidString] = input.places[step.id.uuidString]
        }
        return next
    }

    /// What a run that is done again was not given and its steps need. `nil` when nothing is missing.
    private func missingInput(for workflow: Workflow, in run: WorkflowRun) -> String? {
        let steps = workflow.steps.filter { run.result(of: $0.id)?.status != .done }
        if run.text.isBlank, steps.contains(where: { $0.texts.contains(.start) }) { return "The workflow now starts from something you type. Type it above first." }
        if picture(run.pictureID) == nil, steps.contains(where: { $0.pictures.contains(.startPicture) }) {
            return run.pictureID == nil ? "The workflow now starts from a picture. Choose one above first." : "The picture it started from is no longer in the gallery. Choose another above first."
        }
        if let step = steps.first(where: { $0.asksEachTime && needsWords($0) && instruction(for: $0, in: run).isBlank }) { return "“\(step.title)” asks for words each time. Fill them in above first." }
        for step in steps where step.kind.usesFiles && step.files.origin == .asked {
            if let problem = Self.placeProblem(run.places[step.id.uuidString], for: step) { return problem + " Do that above first." }
        }
        return nil
    }

    /// What has to be put right before a step of an earlier run, and what follows it, can be done over again. `nil` when nothing has.
    /// What is wrong with the steps before it does not matter, as long as what they made is still there.
    func obstacle(toRedoing runID: UUID, from stepID: UUID) -> String? {
        guard let run = run(runID), let workflow = workflow(run.workflowID), let next = redone(run, from: stepID, in: workflow) else { return "The workflow no longer has this step." }
        for problem in problems(with: workflow) {
            guard let id = problem.stepID, let index = workflow.index(of: id) else { return problem.text }
            if next.result(of: id)?.status != .done { return "Step \(index + 1), \(workflow.steps[index].title): \(problem.text)" }
        }
        return missingInput(for: workflow, in: next)
    }

    /// Whether what a step made can still be used: its picture is in the gallery, its file with the run, its folder where it was.
    private func isStillThere(_ result: WorkflowStepResult, in run: WorkflowRun) -> Bool {
        switch result.kind.output {
        case .text: return result.text?.isEmpty == false
        case .picture: return picture(result.pictureID) != nil
        case .folder: return result.folderPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
        case .document, .file: return result.documentName.map { FileManager.default.fileExists(atPath: WorkflowStore.documentURL($0, ofRun: run.id).path) } ?? false
        }
    }

    func stop() { task?.cancel() }

    /// Forgets a run. Its PDFs go to the Trash, and its pictures stay in the gallery.
    func delete(_ run: WorkflowRun) throws {
        guard working?.runID != run.id else { return }
        try WorkflowStore.delete(run, trasher: trasher)
        runs.removeAll { $0.id == run.id }
    }

    /// Changes a run that is still in the list, and saves it.
    private func update(_ runID: UUID, _ change: (inout WorkflowRun) -> Void) {
        guard let index = runs.firstIndex(where: { $0.id == runID }) else { return }
        change(&runs[index])
        WorkflowStore.save(runs[index])
    }

    private func start(_ run: WorkflowRun, of workflow: Workflow) -> UUID? {
        guard let first = run.steps.first(where: { $0.status != .done }) else { return nil }
        runs.insert(run, at: 0)
        WorkflowStore.save(run)
        working = Working(workflowID: workflow.id, runID: run.id, stepID: first.id, stage: "Getting ready")
        task = Task {
            // A run can take many minutes, which this Mac should not sleep through.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Running a workflow")
            await process(run.id, of: workflow)
            ProcessInfo.processInfo.endActivity(activity)
            working = nil
            task = nil
        }
        return run.id
    }

    /// Does the steps of a run that are not done yet, in order, until one goes wrong. The workflow is as it was when the run started.
    private func process(_ runID: UUID, of workflow: Workflow) async {
        var outcome = WorkflowRun.Status.finished
        for step in workflow.steps {
            guard let run = run(runID) else { return }
            guard run.result(of: step.id)?.status != .done else { continue }

            var result = WorkflowStepResult(step: step, status: .running)
            result.instruction = instruction(for: step, in: run)
            func show() {
                update(runID) { run in
                    if let index = run.steps.firstIndex(where: { $0.id == step.id }) { run.steps[index] = result }
                }
            }
            show()
            working = Working(workflowID: workflow.id, runID: runID, stepID: step.id, stage: "Getting ready")
            let started = Date()
            do {
                switch step.kind {
                case .writePrompt, .writeText: try await write(step, of: workflow, in: run, into: &result)
                case .makePicture, .changePicture: try await draw(step, of: workflow, in: run, into: &result)
                case .createPDF: try await printPDF(step, of: workflow, in: run, into: &result)
                case .makeTestData: try await fill(step, in: run, into: &result)
                case .combineFiles: try await combine(step, in: run, into: &result)
                case .summarizePDF: try await summarize(step, in: run, into: &result)
                }
                result.status = .done
            } catch {
                let isStopped = Task.isCancelled || Self.isStop(error)
                outcome = isStopped ? .stopped : .failed
                result.status = isStopped ? .stopped : .failed
                result.problem = Task.isCancelled ? nil : problem(error, with: step)
            }
            draft = ""
            result.seconds = Date().timeIntervalSince(started)
            show()
            if outcome != .finished { break }
        }
        update(runID) { $0.status = outcome }
    }

    private static func isStop(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Why a step ended early, in words. What the user did themselves elsewhere in the app is said as that.
    private func problem(_ error: Error, with step: WorkflowStep) -> String {
        if step.usesModel, let path = step.modelPath, !FileManager.default.fileExists(atPath: path) {
            return "\(step.modelName ?? "The model") was deleted before this step was done."
        }
        if Self.isStop(error) { return step.usesImageModel ? "Stopped in Images." : "Stopped." }
        if let code = (error as? URLError)?.code, code == .cannotConnectToHost || code == .networkConnectionLost {
            return "The engine stopped before the model had finished. Use Redo from Here to try again."
        }
        return error.localizedDescription
    }

    // MARK: What a step works from

    private func instruction(for step: WorkflowStep, in run: WorkflowRun) -> String {
        step.asksEachTime ? run.answers[step.id.uuidString]?.words ?? step.instruction : step.instruction
    }

    /// The texts a step is given, each under what it is. Typed text that is empty is left out.
    ///
    /// `forReading` is for a text that goes on paper as it is, where what was typed keeps its lines.
    private func materials(for step: WorkflowStep, of workflow: Workflow, in run: WorkflowRun, forReading: Bool = false) throws -> [WorkflowPrompts.Material] {
        try step.texts.compactMap { source in
            switch source {
            case .start:
                guard !run.text.isBlank else { return nil }
                return WorkflowPrompts.Material(label: workflow.question, text: forReading ? WorkflowText.keepingLines(run.text) : run.text)
            case .startPicture: return nil
            case .step(let id):
                guard let result = run.result(of: id), let text = result.text, !text.isEmpty else {
                    throw EngineError("The step it takes its text from has not written anything.")
                }
                return WorkflowPrompts.Material(label: "\(result.title):", text: text)
            }
        }
    }

    private func picture(from source: WorkflowSource, in run: WorkflowRun) throws -> GeneratedImage {
        let id: UUID?
        switch source {
        case .startPicture: id = run.pictureID
        case .step(let step): id = run.result(of: step)?.pictureID
        case .start: id = nil
        }
        guard let picture = picture(id) else { throw EngineError("The picture it works from is no longer in the gallery.") }
        return picture
    }

    /// What a picture shows, in the words it was made from. A model that changes a picture is told the change alone, so what the picture was made
    /// from goes before that, back to the first one that was drawn.
    private func description(of picture: GeneratedImage) -> String {
        var prompts = [picture.request.prompt], seen: Set<UUID> = [picture.id], earliest = picture
        while let basis = earliest.request.basis, basis.use == .keep, seen.insert(basis.pictureID).inserted, let earlier = self.picture(basis.pictureID) {
            prompts.insert(earlier.request.prompt, at: 0)
            earliest = earlier
        }
        return WorkflowPrompts.picturePrompt(texts: prompts, instruction: "")
    }

    // MARK: Writing

    /// Room left for an answer beside what a model is given to read, in tokens. A token is about three quarters of a word.
    enum Room {
        static let prompt = 1200
        /// The least a text gets.
        static let text = 4000
        static let thinking = 4000
        /// The styling of a page, beside its text.
        static let design = 5000
        /// What a model is given of a long PDF at a time, so that it fits beside the answer in the context every model is run with.
        static let reading = 6000
        /// The longest PDF that is read in one go, by a model that has the context and this Mac the memory for it.
        static let wholeDocument = 14_000
        static let summary = 1500
        /// The notes on one part of a long PDF.
        static let notes = 700
        /// A list of values for a column of test data.
        static let values = 1200
    }

    fileprivate struct Answer {
        var text = ""
        var wasCutOff = false
        var hasThought = false
    }

    private func write(_ step: WorkflowStep, of workflow: Workflow, in run: WorkflowRun, into result: inout WorkflowStepResult) async throws {
        let isPrompt = step.kind == .writePrompt
        let imageReader = isPrompt ? imageReader(ofPromptFrom: step, in: workflow) : nil
        let turns = WorkflowPrompts.turns(
            for: step, instruction: result.instruction, materials: try materials(for: step, of: workflow, in: run),
            reader: WorkflowPrompts.reader(ofPromptFrom: step.id, in: workflow) { imageModel(for: $0)?.spec.family },
            isForDocument: workflow.steps.contains { $0.kind == .createPDF && $0.texts.first == .step(step.id) }, imageReader: imageReader)
        // Words are chosen the way Settings has it for chat. Whether to think first is the step's own choice.
        var options = AppState.shared.settings.generation
        options.allowsThinking = step.thinksFirst
        // A prompt is short, so one that goes on and on is stopped. A text may take what room there is.
        options.maxTokens = isPrompt && !step.thinksFirst ? Room.prompt : 0
        // A text that is translated or put in other words comes out about as long as it went in.
        let room = isPrompt ? Room.prompt : max(Room.text, WorkflowPrompts.roughTokens(turns) * 3 / 2)
        let answer = try await ask(turns, of: step, room: room + (step.thinksFirst ? Room.thinking : 0), options: options)
        // A prompt for a model that is known is tidied as the wand's is: a Pony Diffusion model's begins with the tags it draws well with.
        let text = imageReader.map { ImagePromptWriter.prompt(from: answer.text, style: $0.style, purpose: $0.purpose) }
            ?? (isPrompt ? WorkflowText.prompt(from: answer.text) : WorkflowText.text(from: answer.text))
        // What there is of a text that was cut off is kept, to be read. The steps after it are not given half a text.
        if !text.isEmpty { result.text = text }
        if answer.wasCutOff {
            throw EngineError(isPrompt ? "The model went on writing without coming to an end. Try again, or choose another model."
                : text.isEmpty ? "The model used all its room for thinking and never got to the answer. Turn off “Let the model think first”, or give it less to work with."
                : "The text was cut off, because it reached the most this model can hold at once. Ask for a shorter one, or give it less to work with.")
        }
        guard !text.isEmpty else { throw EngineError("The model gave an empty answer. Try again, or choose another model.") }
    }

    /// The image model that reads the prompt a step writes: that of the picture step the prompt goes to, when it has one.
    /// The chat model is then told which model it writes for and how that model reads, without being asked to.
    func imageReader(ofPromptFrom step: WorkflowStep, in workflow: Workflow) -> WorkflowPrompts.ImageReader? {
        guard let reader = workflow.reader(ofPromptFrom: step.id), let model = imageModel(for: reader) else { return nil }
        let images = AppState.shared.images
        let words = reader.picture.addOns.flatMap { use in images.addOns.first { $0.path == use.path }?.triggerWords ?? [] }
        return WorkflowPrompts.ImageReader(modelName: model.name, family: model.spec.family, style: ImageCenter.promptStyle(of: model),
                                           purpose: reader.promptPurpose(with: model.spec.family), words: words)
    }

    /// Has a step's text model answer. `room` is what is left for the answer, in tokens.
    fileprivate func ask(_ turns: [ChatClient.Turn], of step: WorkflowStep, room: Int, options: GenerationOptions) async throws -> Answer {
        if let scriptedWriter { return Answer(text: try await scriptedWriter(turns)) }
        guard let model = textModel(for: step) else { throw EngineError(modelProblem(step)?.text ?? "Choose a model.") }
        let app = AppState.shared
        var tokens = context(for: WorkflowPrompts.roughTokens(turns) + room, with: model)
        while true {
            let loan = try await app.borrowTextEngine(for: model, as: .workflow, tokens: tokens) { working?.stage = $0 }
            defer { app.giveBack(loan) }
            do {
                return try await answer(to: turns, from: loan.endpoint, options: options)
            } catch let overflow as ChatClient.ContextOverflow {
                // The size of the text was a guess, and the engine has counted. With more context to be had, it is asked for that.
                let more = context(for: (overflow.promptTokens ?? 0) + room, with: model)
                guard more > max(tokens, loan.contextTokens) else {
                    throw EngineError("There is too much text here for \(model.name) to read at once. Give it less to work with, or choose a model with a longer context.")
                }
                tokens = more
            }
        }
    }

    /// Reads a model's answer, and shows it as it comes.
    private func answer(to turns: [ChatClient.Turn], from endpoint: EngineEndpoint, options: GenerationOptions) async throws -> Answer {
        working?.stage = "Reading"
        var answer = Answer()
        var lastShown = Date.distantPast
        for try await event in ChatClient.stream(endpoint: endpoint, turns: turns, options: options) {
            switch event {
            case .content(let piece):
                if answer.text.isEmpty { working?.stage = "Writing" }
                answer.text += piece
                // A few times a second is enough to follow, and keeps a long text from making the window stutter.
                if Date().timeIntervalSince(lastShown) > 0.15 {
                    draft = answer.text
                    lastShown = Date()
                }
            case .reasoning:
                if !answer.hasThought { working?.stage = "Thinking" }
                answer.hasThought = true
            case .finished(let stats): answer.wasCutOff = stats.wasCutOff
            }
        }
        // A stream that is called off just ends.
        try Task.checkCancellation()
        return answer
    }

    /// The context to ask for: `need` tokens, or as near to that as this Mac has the memory for.
    fileprivate func context(for need: Int, with model: InstalledModel) -> Int {
        guard need > AutomationCenter.contextSize else { return need }
        let block = 4096
        let sizes = stride(from: (need + block - 1) / block * block, to: AutomationCenter.contextSize, by: -block)
        return sizes.first { AppState.shared.estimator.estimate(model.spec, requestedContext: $0).fits } ?? AutomationCenter.contextSize
    }

    // MARK: Pictures

    private func draw(_ step: WorkflowStep, of workflow: Workflow, in run: WorkflowRun, into result: inout WorkflowStepResult) async throws {
        guard let model = imageModel(for: step) else { throw EngineError(modelProblem(step)?.text ?? "Choose a model.") }
        let images = AppState.shared.images
        var source: GeneratedImage?
        if step.kind == .changePicture {
            guard let from = step.pictures.first else { throw EngineError("Choose the picture to change.") }
            source = try picture(from: from, in: run)
        }
        let prompt = WorkflowPrompts.picturePrompt(
            texts: try materials(for: step, of: workflow, in: run).map(\.text), instruction: result.instruction,
            // A model made for editing is told what to change. Any other has to be told the whole picture: one that draws over
            // it, and one that is shown it for its look.
            earlierPrompt: model.spec.family.keepsPersonAndScene && step.keepsPicture(with: model.spec.family) ? nil : source.map(description))
        guard !prompt.isEmpty else { throw EngineError("There is no prompt to draw from.") }

        let here = Set(images.addOns(for: model).map(\.path))
        let missing = step.picture.addOns.filter { !here.contains($0.path) }
        if !missing.isEmpty { result.note = "Made without \(ListFormatter.localizedString(byJoining: missing.map { "“\($0.name)”" })), which \(missing.count == 1 ? "is" : "are") no longer on this Mac." }
        let request = step.pictureRequest(prompt: prompt, for: model, source: source, addOns: step.picture.addOns.filter { here.contains($0.path) })
        result.prompt = request.prompt
        let picture: GeneratedImage
        if let scriptedPainter {
            picture = try await scriptedPainter(request)
        } else {
            picture = try await images.make(request, with: model, for: workflow.title) { working?.stage = $0 }
        }
        result.pictureID = picture.id
    }

    // MARK: PDFs

    private func printPDF(_ step: WorkflowStep, of workflow: Workflow, in run: WorkflowRun, into result: inout WorkflowStepResult) async throws {
        let texts = try materials(for: step, of: workflow, in: run, forReading: true).map(\.text)
        let pictures = try step.pictures.enumerated().map { index, source in
            let picture = try picture(from: source, in: run)
            guard let png = try? Data(contentsOf: picture.fileURL) else { throw EngineError("A picture for the PDF could not be read.") }
            return WorkflowDocument.Picture(name: WorkflowDocument.pictureName(index), png: png, description: description(of: picture))
        }
        guard !texts.isEmpty || !pictures.isEmpty else { throw EngineError("There is nothing to put in the PDF.") }
        let title = texts.lazy.compactMap(WorkflowText.title(ofMarkdown:)).first ?? workflow.title

        var html = WorkflowDocument.page(texts: texts, pictures: pictures, options: step.document, title: title)
        var notes: [String] = []
        if step.modelPath != nil {
            let turns = WorkflowPrompts.designTurns(instruction: result.instruction, materials: try materials(for: step, of: workflow, in: run),
                                                    pictures: pictures.map { ($0.name, $0.description) }, options: step.document)
            var options = AppState.shared.settings.generation
            // A page repeats itself by nature, and one with a slip in it does not come out right.
            (options.temperature, options.repeatPenalty) = (min(options.temperature, 0.4), 1)
            options.allowsThinking = false
            options.maxTokens = 0
            // The model writes out all of the text again, among tags.
            let answer = try await ask(turns, of: step, room: Room.design + WorkflowPrompts.roughTokens(turns) * 3 / 2, options: options)
            if !answer.wasCutOff, let page = WorkflowText.html(from: answer.text) {
                let designed = WorkflowDocument.page(designed: page, pictures: pictures, options: step.document, title: title)
                html = designed.html
                if let note = designed.note { notes.append(note) }
                let missing = WorkflowText.missingShare(of: texts, in: page)
                if missing > 0.1 { notes.append("About \(Int((missing * 100).rounded()))% of the words in the text are not in the PDF. The model may have shortened or reworded it, so compare the two.") }
            } else {
                notes.append("\(answer.wasCutOff ? "The page the model designed was too long for it to finish" : "The model did not answer with a page"), so this PDF has SpeedRacer's own look.")
            }
        }
        working?.stage = "Making the PDF"
        draft = ""
        let name = WorkflowStore.freeDocumentName(WorkflowText.fileName(for: title, extension: "pdf"), ofRun: run.id)
        let made = try await PDFMaker.make(html: html, options: step.document, title: title, to: WorkflowStore.documentURL(name, ofRun: run.id))
        result.documentName = name
        result.pageCount = made.pageCount
        if let note = made.note { notes.append(note) }
        result.note = notes.isEmpty ? nil : notes.joined(separator: " ")
    }
}

// MARK: - Files

extension WorkflowCenter {
    /// How many values a model is asked to think up for a column. They are drawn from by chance, so a few dozen fill any number of rows.
    static let madeUpValues = 40
    /// The most parts a PDF is read in. What follows them is left unread, and the summary says so.
    static let mostParts = 40

    /// The folder or file a step works with in a run.
    private func place(of step: WorkflowStep, in run: WorkflowRun) throws -> URL {
        let path: String
        switch step.files.origin {
        case .chosen: path = step.files.path
        case .asked: path = run.places[step.id.uuidString] ?? ""
        case .step:
            guard let id = step.files.stepID, let result = run.result(of: id) else { throw EngineError("The step it takes its files from is no longer in the workflow.") }
            if let folder = result.folderPath {
                path = folder
            } else if let name = result.documentName {
                path = WorkflowStore.documentURL(name, ofRun: run.id).path
            } else {
                throw EngineError("The step it takes its files from has not made any.")
            }
        }
        guard !path.isBlank else { throw EngineError(step.kind == .summarizePDF ? "No PDF was chosen." : "No folder was chosen.") }
        return Self.url(path)
    }

    /// Says how far a step is, from work that is done off the main thread.
    private func tell(_ stage: String) { working?.stage = stage }

    private static func count(_ number: Int, _ one: String, _ many: String) -> String {
        number == 1 ? "1 \(one)" : "\(number.formatted()) \(many)"
    }

    // MARK: Test data

    fileprivate func fill(_ step: WorkflowStep, in run: WorkflowRun, into result: inout WorkflowStepResult) async throws {
        let folder = try place(of: step, in: run)
        if let problem = step.data.problems.first ?? TestDataFiles.problem(with: folder) { throw EngineError(problem) }
        // What no list here covers, a text model thinks up: a few dozen values, which the rows are then drawn from.
        var lists: [UUID: [String]] = [:]
        for column in step.data.columns where column.kind == .written {
            working?.part = "“\(column.name)”"
            var options = AppState.shared.settings.generation
            (options.allowsThinking, options.maxTokens) = (false, Room.values)
            let answer = try await ask(WorkflowPrompts.valuesTurns(description: column.words, column: column.name, count: Self.madeUpValues), of: step, room: Room.values, options: options)
            let values = WorkflowPrompts.values(from: answer.text)
            guard !values.isEmpty else { throw EngineError("The model gave no values for “\(column.name)”. Try again, or choose another model.") }
            lists[column.id] = values
        }
        draft = ""
        let count = step.data.files
        working?.part = ""
        working?.stage = "Writing \(Self.count(count, "file", "files"))"
        let made = try await TestDataFiles.write(step.data, lists: lists, seed: testDataSeed, to: folder) { done in
            await self.tell("Writing file \(done.formatted()) of \(count.formatted())")
        }
        result.folderPath = folder.path
        result.detail = [Self.count(made.fileCount, "file", "files"), Self.count(made.rowCount, "row", "rows"), ByteFormat.fileSize(made.bytes)].joined(separator: " · ")
        result.note = made.fileCount == 1 ? "It is \(made.firstName)." : "They are \(made.firstName) to \(made.lastName)."
    }

    // MARK: Combining

    fileprivate func combine(_ step: WorkflowStep, in run: WorkflowRun, into result: inout WorkflowStepResult) async throws {
        let folder = try place(of: step, in: run), options = step.combine
        let copyFolder = options.copyFolder.isBlank ? nil : Self.url(options.copyFolder)
        working?.stage = "Looking for files"
        // A copy that an earlier run put among the files is not one of them.
        let copyIsAmongThem = copyFolder.map { copy in
            let inner = PathPolicy.canonical(copy.path), outer = PathPolicy.canonical(folder.path)
            return inner == outer || (options.includesSubfolders && inner.hasPrefix(outer + "/"))
        } ?? false
        let files = try DataCombiner.files(in: folder, options: options, besides: copyIsAmongThem ? options.fileName : nil)
        let name = WorkflowStore.freeDocumentName(options.fileName, ofRun: run.id), count = files.count
        working?.stage = "Reading \(Self.count(count, "file", "files"))"
        let made = try await DataCombiner.combine(files, options: options, to: WorkflowStore.documentURL(name, ofRun: run.id)) { done in
            await self.tell("Reading file \(done.formatted()) of \(count.formatted())")
        }
        result.documentName = name
        result.detail = "\(Self.count(made.rowCount, "row", "rows")) in \(Self.count(made.columnCount, "column", "columns")), from \(Self.count(made.fileCount, "file", "files"))"
        var notes: [String] = []
        if !made.skipped.isEmpty {
            let more = made.skipped.count - 3
            notes.append("\(Self.count(made.skipped.count, "file was", "files were")) left out, as \(made.skipped.count == 1 ? "it" : "they") could not be read. "
                + made.skipped.prefix(3).joined(separator: " ") + (more > 0 ? " And \(more) more." : ""))
        }
        if let copyFolder {
            do {
                try FileManager.default.createDirectory(at: copyFolder, withIntermediateDirectories: true)
                let copy = DataCombiner.freeURL(for: options.fileName, in: copyFolder)
                try FileManager.default.copyItem(at: WorkflowStore.documentURL(name, ofRun: run.id), to: copy)
                notes.append("A copy is at \(Self.short(copy.path)).")
            } catch {
                notes.append("The copy for \(Self.short(copyFolder.path)) could not be written: \(error.localizedDescription)")
            }
        }
        result.note = notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    // MARK: Summaries

    /// Reading a long PDF takes a moment, which the window should not wait for.
    private nonisolated static func pages(of file: URL) async throws -> [String] { try PDFText.pages(of: file) }

    fileprivate func summarize(_ step: WorkflowStep, in run: WorkflowRun, into result: inout WorkflowStepResult) async throws {
        let files = try PDFText.files(at: try place(of: step, in: run))
        var summaries: [(name: String, text: String)] = [], notes: [String] = [], pageCount = 0
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let name = file.lastPathComponent, lead = files.count > 1 ? "PDF \(index + 1) of \(files.count)" : ""
            working?.part = lead
            working?.stage = "Opening \(name)"
            do {
                let pages = try await Self.pages(of: file)
                pageCount += pages.count
                summaries.append((name, try await summary(of: pages, named: name, lead: lead, for: step, instruction: result.instruction, notes: &notes)))
            } catch let error as DataFileError where files.count > 1 {
                // One of several that cannot be read does not cost the others theirs.
                notes.append(error.message)
            }
            draft = ""
            // What is done so far is there to read while the rest is worked on.
            if files.count > 1, !summaries.isEmpty { result.text = summaries.map { "# \($0.name)\n\n\($0.text)" }.joined(separator: "\n\n") }
        }
        guard !summaries.isEmpty else { throw EngineError(notes.isEmpty ? "None of the PDFs could be read." : notes.joined(separator: " ")) }
        if files.count == 1 { result.text = summaries[0].text }
        result.detail = files.count == 1 ? "\(files[0].lastPathComponent), \(Self.count(pageCount, "page", "pages"))"
            : "\(Self.count(summaries.count, "PDF", "PDFs")), \(Self.count(pageCount, "page", "pages"))"
        result.note = notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    /// Whether a step's model can be given so many tokens at once: it was made for as many, and this Mac has the memory.
    private func canRead(_ tokens: Int, with step: WorkflowStep) -> Bool {
        guard let model = textModel(for: step) else { return scriptedWriter != nil }
        return tokens <= (model.spec.trainedContext ?? .max) && context(for: tokens, with: model) >= tokens
    }

    /// The summary of one PDF. One that the model cannot read at once is read in parts: the model takes notes on each, and writes the summary from the notes.
    private func summary(of pages: [String], named name: String, lead: String, for step: WorkflowStep, instruction: String, notes: inout [String]) async throws -> String {
        let text = pages.filter { !$0.isEmpty }.joined(separator: "\n\n")
        var options = AppState.shared.settings.generation
        (options.allowsThinking, options.maxTokens) = (step.thinksFirst, 0)
        let room = Room.summary + (step.thinksFirst ? Room.thinking : 0)

        func finished(_ answer: Answer) throws -> String {
            let summary = WorkflowText.text(from: answer.text)
            guard !summary.isEmpty else {
                throw EngineError(answer.wasCutOff ? "The model used all its room for thinking and never got to the summary. Turn off “Let the model think first”."
                    : "The model gave an empty answer. Try again, or choose another model.")
            }
            if answer.wasCutOff { notes.append("The summary of \(name) was cut off, because it reached the most this model can hold at once.") }
            return summary
        }

        let whole = WorkflowPrompts.summaryTurns(instruction: instruction, name: name, text: text)
        let size = WorkflowPrompts.roughTokens(whole)
        if size <= readingRoom || (readingRoom == Room.reading && size <= Room.wholeDocument && canRead(size + room, with: step)) {
            return try finished(await ask(whole, of: step, room: room, options: options))
        }

        let perToken = Double(text.count) / Double(max(1, WorkflowPrompts.roughTokens(of: text)))
        var parts = PDFText.parts(of: pages, limit: Int(Double(readingRoom) * perToken))
        if parts.count > Self.mostParts {
            notes.append("\(name) is very long, so only about the first \(Self.mostParts * 100 / parts.count)% of it was read.")
            parts = Array(parts.prefix(Self.mostParts))
        }
        var noteOptions = options
        (noteOptions.allowsThinking, noteOptions.maxTokens) = (false, Room.notes)
        var taken: [String] = []
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            working?.part = (lead.isEmpty ? "" : lead + ", ") + "\(lead.isEmpty ? "Part" : "part") \(index + 1) of \(parts.count)"
            let answer = try await ask(WorkflowPrompts.notesTurns(instruction: instruction, name: name, text: part, part: index + 1, of: parts.count), of: step, room: Room.notes, options: noteOptions)
            let written = WorkflowText.text(from: answer.text)
            if !written.isEmpty { taken.append(written) }
            draft = ""
        }
        guard !taken.isEmpty else { throw EngineError("The model gave no notes on \(name). Try again, or choose another model.") }

        // Notes that are too long together are shortened, a few at a time, until a summary can be written from them.
        working?.part = lead.isEmpty ? "The summary" : lead + ", the summary"
        var rounds = 0
        while taken.count > 1, rounds < 3, WorkflowPrompts.roughTokens(WorkflowPrompts.summaryTurns(instruction: instruction, name: name, notes: taken)) > readingRoom {
            var batches: [[String]] = [[]], size = 0
            for note in taken {
                let tokens = WorkflowPrompts.roughTokens(of: note)
                if size + tokens > readingRoom * 3 / 4, !batches[batches.count - 1].isEmpty {
                    batches.append([])
                    size = 0
                }
                batches[batches.count - 1].append(note)
                size += tokens
            }
            var shorter: [String] = []
            for batch in batches {
                try Task.checkCancellation()
                let answer = try await ask(WorkflowPrompts.summaryTurns(instruction: instruction, name: name, notes: batch, isFinal: false), of: step, room: Room.notes, options: noteOptions)
                let written = WorkflowText.text(from: answer.text)
                shorter.append(written.isEmpty ? batch.joined(separator: "\n") : written)
                draft = ""
            }
            taken = shorter
            rounds += 1
        }
        return try finished(await ask(WorkflowPrompts.summaryTurns(instruction: instruction, name: name, notes: taken), of: step, room: room, options: options))
    }
}

extension InstalledModel {
    /// Whether the model's tag speaks for using it to write. One without a tag is given the benefit of the doubt.
    var isTaggedForWriting: Bool { task?.canWrite ?? true }
}

extension String {
    /// Whether there is nothing in it but spaces and line breaks.
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}
