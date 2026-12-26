import AppKit
import Foundation
import ImageIO
import Observation
import SpeedRacerCore
import UniformTypeIdentifiers

/// Everything about making pictures: the image engine, the image models on this Mac, the
/// picture being made, and the ones already made.
///
/// Pictures use an engine of their own (stable-diffusion.cpp), since the chat engine cannot run
/// image models. The three engines share this Mac's memory, so each makes room for the others
/// when it is not in the middle of something.
@MainActor
@Observable
final class ImageCenter {
    /// A picture on its way.
    struct Job: Equatable {
        var request: ImageRequest
        var modelName: String
        var progress = ImageProgress(stage: .loading)
        /// A rough look at the picture so far, as a PNG.
        var preview: Data?
        var started = Date()
        /// The workflow that asked for it. `nil` for one asked for in the Images window.
        var workflowName: String?
        /// The memory it takes, model included.
        var memoryBytes: Int64 = 0
    }

    let engine = EngineServer(name: ImageCenter.engineName, settingsTab: "Images")
    static let engineName = "image-engine"

    /// Image models the engine can load. Set by `AppState.refreshLibrary`.
    var installed: [InstalledImageModel] = []
    /// Newest first.
    private(set) var pictures: [GeneratedImage]
    var selectedPictureID: UUID?
    private(set) var job: Job?
    /// A picture asked for in the Images window while one is being made for a workflow. It comes next, before the workflow goes on.
    private(set) var nextJob: Job?
    /// Why the last picture was not made.
    var lastError: String?
    /// The prompt being written. Kept here so an earlier picture's prompt can be put back.
    var draft = ""
    var engineBinary: EngineBinary?
    var engineInstall: EngineInstallState = .idle
    private(set) var timings: ImageTimings

    @ObservationIgnored private var task: Task<GeneratedImage, Error>?
    @ObservationIgnored private var nextTask: Task<Void, Never>?
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    @ObservationIgnored private let thumbnails = NSCache<NSString, NSImage>()
    /// The size of the last picture asked of the loaded model, for knowing how much memory it holds.
    @ObservationIgnored private var loadedMegapixels: Double?
    /// The size of the add-ons that picture used, which the engine holds beside the model.
    @ObservationIgnored private var loadedAddOnBytes: Int64 = 0

    init() {
        pictures = ImageStore.loadAll()
        timings = JSONFile.load(ImageTimings.self, from: AppPaths.imageTimings) ?? ImageTimings()
        selectedPictureID = pictures.first?.id
    }

    // MARK: Lifecycle

    func activate() {
        EngineServer.reapOrphan(name: Self.engineName, program: EngineProject.image.serverName)
    }

    /// For app shutdown.
    func shutDown() {
        rewriteTask?.cancel()
        nextTask?.cancel()
        task?.cancel()
        engine.stopImmediately()
    }

    // MARK: Engine

    func refreshEngineBinary(customPath: String) {
        engineBinary = EngineInstaller.locate(customPath: customPath, project: .image)
    }

    /// Downloads the current stable-diffusion.cpp build and makes it the image engine. Not while a picture is being made.
    /// Tests say what the current build is.
    func installEngine(latest: () async throws -> EngineInstaller.Release = { try await EngineInstaller.latestRelease(of: .image) }) async {
        guard !engineInstall.isBusy, !isWorking else { return }
        engineInstall = .checking
        do {
            let release = try await latest()
            if let current = engineBinary, current.origin == .managed, current.version == release.version {
                engineInstall = .upToDate
                return
            }
            // Looked at again, since a picture may have been begun while GitHub was asked.
            guard !isWorking else { throw EngineInstallState.isInUse }
            engineInstall = .downloading(0)
            if engineBinary?.origin == .managed { await engine.stop() }
            let throttle = Throttle(interval: 0.1)
            _ = try await EngineInstaller.install(release, project: .image) { fraction in
                guard throttle.shouldFire() || fraction >= 1 else { return }
                Task { @MainActor in
                    let center = AppState.shared.images
                    if case .downloading = center.engineInstall { center.engineInstall = .downloading(fraction) }
                }
            }
            engineInstall = .idle
            refreshEngineBinary(customPath: AppState.shared.settings.images.customEnginePath)
        } catch {
            engineInstall = .failed(error.localizedDescription)
        }
    }

    func unloadModel() {
        guard !isWorking else { return }
        Task { await engine.stop() }
    }

    // MARK: Models

    var estimator: ImageEstimator { ImageEstimator(hardware: AppState.shared.hardware) }

    func select(_ model: InstalledImageModel) {
        let app = AppState.shared
        // Steps and guidance set by hand for one kind of model would be wrong for another: thirty steps
        // suit a model made for thirty, and make a four-step model many times slower for nothing.
        if let current = app.selectedImageModel, current.id != model.id, current.recipe != model.recipe {
            app.settings.images.steps = nil
            app.settings.images.guidance = nil
        }
        app.settings.images.selectedModelPath = model.id
    }

    /// The parts on this Mac that image models share. Set by `AppState.refreshLibrary`.
    var sharedParts: [ImageCompanion] = []

    func delete(_ model: InstalledImageModel) async {
        if engine.loadedModelPath == model.id {
            task?.cancel()
            await engine.stop()
        }
        do {
            try ImageLibrary.delete(model, among: installed)
            AppState.shared.settings.images.addOns[model.id] = nil
        } catch {
            AppState.shared.presentError("Could not delete \(model.name)", error.localizedDescription)
        }
        AppState.shared.refreshLibrary()
    }

    // MARK: Add-ons

    /// The add-on files on this Mac. Set by `AppState.refreshLibrary`.
    var addOns: [ImageAddOn] = []

    /// The add-ons that can be used with a model: those made for its family.
    func addOns(for model: InstalledImageModel) -> [ImageAddOn] {
        addOns.filter { $0.fits(model.spec.family) }
    }

    /// The add-ons turned on for a model that are still here and still fit it.
    func uses(for model: InstalledImageModel) -> [ImageAddOnUse] {
        let fitting = Set(addOns(for: model).map(\.path))
        return (AppState.shared.settings.images.addOns[model.id] ?? []).filter { fitting.contains($0.path) }
    }

    func isOn(_ addOn: ImageAddOn, for model: InstalledImageModel) -> Bool {
        uses(for: model).contains { $0.path == addOn.path }
    }

    func setOn(_ on: Bool, _ addOn: ImageAddOn, for model: InstalledImageModel) {
        var uses = AppState.shared.settings.images.addOns[model.id] ?? []
        uses.removeAll { $0.path == addOn.path }
        if on { uses.append(ImageAddOnUse(path: addOn.path, name: addOn.name)) }
        AppState.shared.settings.images.addOns[model.id] = uses.isEmpty ? nil : uses
    }

    func strength(of addOn: ImageAddOn, for model: InstalledImageModel) -> Double {
        uses(for: model).first { $0.path == addOn.path }?.strength ?? ImageAddOnUse.usualStrength
    }

    func setStrength(_ strength: Double, of addOn: ImageAddOn, for model: InstalledImageModel) {
        guard var uses = AppState.shared.settings.images.addOns[model.id], let index = uses.firstIndex(where: { $0.path == addOn.path }) else { return }
        uses[index].strength = min(max(strength, ImageAddOnUse.strengthRange.lowerBound), ImageAddOnUse.strengthRange.upperBound)
        AppState.shared.settings.images.addOns[model.id] = uses
    }

    /// Whether the prompt being written already has a word an add-on's maker says to use.
    func draftContains(_ word: String) -> Bool {
        draft.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// Puts such a word at the front of the prompt, where these words are usually written.
    func addToDraft(_ word: String) {
        guard !draftContains(word) else { return }
        let rest = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = rest.isEmpty ? word + ", " : "\(word), \(rest)"
    }

    private func addOnBytes(_ uses: [ImageAddOnUse]) -> Int64 {
        uses.reduce(0) { total, use in total + (addOns.first { $0.path == use.path }?.bytes ?? 0) }
    }

    /// The size of everything a picture has the engine hold beside the model: its add-ons, and the files of the helpers it uses.
    func besideBytes(_ request: ImageRequest, with model: InstalledImageModel) -> Int64 {
        addOnBytes(request.addOns) + ImageScript.helpers(for: request, family: model.spec.family).reduce(0) { $0 + $1.bytes(for: model.spec.family) }
    }

    /// Deletes an add-on and turns it off wherever it was on. The engine finds add-ons afresh for each picture, so nothing needs restarting.
    func delete(_ addOn: ImageAddOn) {
        do {
            try ImageAddOnLibrary.delete(addOn)
            let app = AppState.shared
            for (path, uses) in app.settings.images.addOns where uses.contains(where: { $0.path == addOn.path }) {
                let kept = uses.filter { $0.path != addOn.path }
                app.settings.images.addOns[path] = kept.isEmpty ? nil : kept
            }
        } catch {
            AppState.shared.presentError("Could not delete \(addOn.name)", error.localizedDescription)
        }
        AppState.shared.refreshLibrary()
    }

    // MARK: Starting from a picture

    /// The picture the next one starts from, and how the user asked for it to be used. Not kept between launches.
    var startingPoint: ImageBasis?
    /// Moves the starting point on to each new picture as it is finished, for making a run of them.
    var continuesFromNewest = false

    var startingPicture: GeneratedImage? {
        guard let point = startingPoint else { return nil }
        return pictures.first { $0.id == point.pictureID }
    }

    /// Makes a picture the one the next starts from, keeping how the last starting point was used.
    func startFrom(_ picture: GeneratedImage) {
        startingPoint = ImageBasis(pictureID: picture.id, use: startingPoint?.use ?? .keep, change: startingPoint?.change ?? ImageBasis.usualChange)
    }

    func clearStartingPoint() {
        startingPoint = nil
    }

    /// The starting point as a model can use it: a model that cannot keep a person and scene draws over the picture instead,
    /// and one that makes clips begins the clip with it.
    func basis(for model: InstalledImageModel) -> ImageBasis? {
        guard let point = startingPoint, startingPicture != nil else { return nil }
        return point.resolved(for: model.spec.family, likeness: isReady(.likeness, for: model))
    }

    /// The shape the next picture has to be: one drawn over another keeps that one's proportions, and so does a clip that begins with one.
    func lockedShape(for model: InstalledImageModel) -> ImageShape? {
        guard let use = basis(for: model)?.use, use != .keep, let source = startingPicture else { return nil }
        return ImageShape.nearest(toWidth: source.request.width, height: source.request.height)
    }

    /// Models on this Mac that can keep a picture's person and scene, for choosing among where a picture is changed that way.
    var modelsThatKeep: [InstalledImageModel] {
        installed.filter { canKeep($0) && $0.isReady }
    }

    /// Whether a model can be shown a picture and asked for a new one with the same person and place: a model made for
    /// editing, or an SDXL model once the files that let it look at a picture are here.
    func canKeep(_ model: InstalledImageModel) -> Bool {
        model.spec.family.keepsPersonAndScene || isReady(.likeness, for: model)
    }

    // MARK: Helpers: a picture's look, and a pose

    /// The helper files on this Mac, by `ImageCompanion.id`. Set by `AppState.refreshLibrary`.
    var helperPartsHere: Set<String> = []

    /// Whether a model can use a helper now: its family is offered it, and the helper's files are here.
    func isReady(_ helper: ImageHelper, for model: InstalledImageModel) -> Bool {
        let parts = helper.parts(for: model.spec.family)
        return !parts.isEmpty && parts.allSatisfy { helperPartsHere.contains($0.id) }
    }

    /// The picture whose pose the next one is held to. Not kept between launches.
    var poseGuide: ImagePose?

    var posePicture: GeneratedImage? {
        guard let guide = poseGuide else { return nil }
        return pictures.first { $0.id == guide.pictureID }
    }

    /// The pose as it was read from that picture: the drawing the model is held to, small, to show beside the prompt.
    private(set) var poseSketch: NSImage?
    private var poseSketchID: UUID?

    /// Holds the next picture to the pose of the people in this one, keeping how firmly the last pose was held.
    /// The pose is read at once, so a picture with nobody to be made out in it is refused here and not after a wait.
    func takePose(from picture: GeneratedImage) {
        poseGuide = ImagePose(pictureID: picture.id, strength: poseGuide?.strength ?? ImagePose.usualStrength)
        lastError = nil
        readPose(of: picture)
    }

    func clearPose() {
        poseGuide = nil
        poseSketch = nil
        poseSketchID = nil
    }

    /// Draws the small pose shown beside the prompt, and drops a pose that cannot be read.
    private func readPose(of picture: GeneratedImage) {
        guard poseSketchID != picture.id else { return }
        poseSketch = nil
        poseSketchID = picture.id
        let file = picture.startingFileURL
        // Small, in the picture's own proportions.
        let scale = 240 / Double(max(picture.request.width, picture.request.height, 1))
        let width = max(16, Int(Double(picture.request.width) * scale)), height = max(16, Int(Double(picture.request.height) * scale))
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try PoseSketch.sketch(of: Data(contentsOf: file), width: width, height: height) }
            }.value
            // Another pose may have been taken, or this one cleared, while it was read.
            guard poseGuide?.pictureID == picture.id else { return }
            switch result {
            case .success(let png):
                poseSketch = NSImage(data: png)
            case .failure(let error):
                clearPose()
                lastError = error.localizedDescription
            }
        }
    }

    /// The pose as a model can follow it. `nil` when none is chosen, or the model's family cannot follow one.
    /// A model whose pose files have yet to be fetched has one, and `missingHelpers` says what it waits for.
    func pose(for model: InstalledImageModel) -> ImagePose? {
        guard let guide = poseGuide, posePicture != nil, ImageHelper.pose.isOffered(for: model.spec.family) else { return nil }
        return guide
    }

    /// The helpers that the next picture would use and whose files are not here yet. Nothing is made until they are.
    func missingHelpers(for model: InstalledImageModel) -> [ImageHelper] {
        pose(for: model) != nil && !isReady(.pose, for: model) ? [.pose] : []
    }

    /// Turns to one of those models and has it keep the person and scene of the starting picture.
    func keep(with model: InstalledImageModel) {
        select(model)
        startingPoint?.use = .keep
    }

    // MARK: Pictures of the user's own

    /// Adds a picture of the user's own to the gallery and makes it the one the next starts from: a photo to change, or to
    /// begin a clip with. What is kept is a copy made ready for the models. See `ImageBasisPicture.prepared`.
    /// Throws when it is not a picture that can be read.
    @discardableResult
    func addPicture(_ data: Data, named name: String) async throws -> GeneratedImage {
        // A large photo takes a moment to read, which the window is not kept waiting for.
        let ready = try await Task.detached(priority: .userInitiated) { try ImageBasisPicture.prepared(data) }.value
        let picture = GeneratedImage(added: Self.title(ofFileNamed: name), width: ready.width, height: ready.height)
        try ImageStore.save(picture, png: ready.png)
        pictures.insert(picture, at: 0)
        selectedPictureID = picture.id
        lastError = nil
        startFrom(picture)
        return picture
    }

    /// A file's name without its ending, when the ending is a picture's. A name that has a point in it and no ending,
    /// as a screenshot's has when it is dragged in, is left whole.
    static func title(ofFileNamed name: String) -> String {
        let ending = (name as NSString).pathExtension
        guard !ending.isEmpty, UTType(filenameExtension: ending)?.conforms(to: .image) == true else { return name }
        return (name as NSString).deletingPathExtension
    }

    /// Adds a picture from a file, and says so when that could not be done.
    func addPicture(at file: URL) async {
        do {
            let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: file, options: .mappedIfSafe) }.value
            try await addPicture(data, named: file.lastPathComponent)
        } catch {
            AppState.shared.presentError("Could not add “\(file.lastPathComponent)”", error.localizedDescription)
        }
    }

    // MARK: Having the chat model write the prompt

    /// A prompt that the chat model is rewriting for the image model.
    struct Rewrite: Equatable {
        var writerName: String
        /// What is going on: the model is being loaded, something is waited for, or it writes.
        var stage = "Starting"
    }

    /// The prompt the chat model last wrote, and the words it was made of, for putting those back.
    struct Rewritten: Equatable {
        var typed: String
        var prompt: String
        var writerName: String
        var modelName: String
    }

    private(set) var rewrite: Rewrite?
    private(set) var rewritten: Rewritten?
    @ObservationIgnored private var rewriteTask: Task<Void, Never>?
    /// For tests: answers in place of the chat model.
    @ObservationIgnored var scriptedPromptWriter: (([ChatClient.Turn]) async throws -> String)?

    /// The most a rewritten prompt may run to, in tokens. A prompt is short, so one that goes on and on is stopped.
    private static let promptRoom = 1200

    /// Whether the chat model can be asked to rewrite a prompt: one is chosen, and so is the image model it writes for.
    var canRewrite: Bool {
        let app = AppState.shared
        return rewrite == nil && app.selectedModel != nil && app.selectedImageModel != nil && (app.engineBinary != nil || scriptedPromptWriter != nil)
    }

    /// What the chat model is sent to rewrite some words for a model, as the next picture would be made.
    func rewriteTurns(for typed: String, with model: InstalledImageModel) -> [ChatClient.Turn] {
        let family = model.spec.family, basis = basis(for: model)
        let purpose = ImagePromptWriter.purpose(basis: basis, family: family)
        // What a picture that was added shows is not known.
        let earlier = startingPicture.flatMap { $0.isAdded ? nil : $0.request.prompt }
        let words = uses(for: model).flatMap { use in addOns.first { $0.path == use.path }?.triggerWords ?? [] }
        return ImagePromptWriter.turns(typed: typed, modelName: model.name, family: family, style: Self.promptStyle(of: model), purpose: purpose,
                                       holdsPose: pose(for: model) != nil, keeping: words, earlierPrompt: basis == nil ? nil : earlier)
    }

    static func promptStyle(of model: InstalledImageModel) -> ImagePromptWriter.Style {
        ImagePromptWriter.style(family: model.spec.family, name: model.name, fileName: model.url.lastPathComponent)
    }

    /// Has the chosen chat model rewrite the prompt being written into one that suits the chosen image model.
    /// The prompt takes the place of what was typed, which `putBackDraft` brings back.
    func rewriteDraft() {
        let app = AppState.shared
        let typed = draft
        guard canRewrite, !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let writer = app.selectedModel,
              let model = app.selectedImageModel else { return }
        let turns = rewriteTurns(for: typed, with: model)
        let style = Self.promptStyle(of: model), purpose = ImagePromptWriter.purpose(basis: basis(for: model), family: model.spec.family)
        lastError = nil
        rewritten = nil
        rewrite = Rewrite(writerName: writer.name)
        rewriteTask = Task {
            defer {
                rewrite = nil
                rewriteTask = nil
            }
            do {
                let answer = try await answer(to: turns, from: writer)
                let prompt = ImagePromptWriter.prompt(from: answer.text, style: style, purpose: purpose)
                if answer.wasCutOff { throw EngineError("\(writer.name) went on writing without coming to an end. Try again, or choose another chat model.") }
                guard !prompt.isEmpty else { throw EngineError("\(writer.name) gave an empty answer. Try again, or choose another chat model.") }
                // Not when other words were put in the prompt's place while it was written.
                guard draft == typed else { return }
                rewritten = Rewritten(typed: typed, prompt: prompt, writerName: writer.name, modelName: model.name)
                draft = prompt
            } catch {
                if !Self.isStop(error), !Task.isCancelled { lastError = "The prompt was not rewritten: \(error.localizedDescription)" }
            }
        }
    }

    func cancelRewrite() {
        rewriteTask?.cancel()
    }

    /// Whether the prompt being written is the one the chat model wrote, untouched since.
    var showsRewritten: Bool { rewritten != nil && rewritten?.prompt == draft }

    /// Puts back the words that the prompt was rewritten from.
    func putBackDraft() {
        guard let rewritten, showsRewritten else { return }
        draft = rewritten.typed
        self.rewritten = nil
    }

    /// Has the chat model answer, in whichever engine has room for it, and says what is going on in the meantime.
    private func answer(to turns: [ChatClient.Turn], from writer: InstalledModel) async throws -> (text: String, wasCutOff: Bool) {
        if let scriptedPromptWriter { return (try await scriptedPromptWriter(turns), false) }
        let app = AppState.shared
        let loan = try await app.borrowTextEngine(for: writer, as: .prompt) { rewrite?.stage = $0 }
        defer { app.giveBack(loan) }
        // Words are chosen the way Settings has it for chat. A prompt is a short form, which is not thought about first.
        var options = app.settings.generation
        options.allowsThinking = false
        options.maxTokens = Self.promptRoom
        rewrite?.stage = "Reading"
        var text = "", wasCutOff = false
        for try await event in ChatClient.stream(endpoint: loan.endpoint, turns: turns, options: options) {
            switch event {
            case .content(let piece):
                if text.isEmpty { rewrite?.stage = "Writing" }
                text += piece
            // Some models think whatever they are told.
            case .reasoning: if text.isEmpty { rewrite?.stage = "Thinking" }
            case .finished(let stats): wasCutOff = stats.wasCutOff
            }
        }
        // A stream that is called off just ends.
        try Task.checkCancellation()
        return (text, wasCutOff)
    }

    // MARK: Making a picture

    var isWorking: Bool { job != nil || nextJob != nil }

    /// Whether the Images window can ask for a picture: one at a time. One that is being made for a workflow is not in the way.
    var takesPrompt: Bool { engineBinary != nil && nextJob == nil && (job == nil || job?.workflowName != nil) }

    var canGenerate: Bool {
        guard takesPrompt, let model = AppState.shared.selectedImageModel, model.isReady else { return false }
        return !lacksStartingPicture(model) && missingHelpers(for: model).isEmpty
    }

    /// True for a model that only changes pictures while it has not been given one to change.
    func lacksStartingPicture(_ model: InstalledImageModel) -> Bool {
        model.spec.family.needsStartingPicture && basis(for: model) == nil
    }

    /// The picture that the current settings would ask a model for.
    func request(prompt: String, for model: InstalledImageModel) -> ImageRequest {
        let settings = AppState.shared.settings.images
        let shape = lockedShape(for: model) ?? settings.shape
        var request = ImageRequest(prompt: prompt, settings: settings, recipe: model.recipe, size: shape.size(for: model.spec),
                                   addOns: uses(for: model))
        request.basis = basis(for: model)
        request.pose = pose(for: model)
        request.setClip(seconds: settings.clipSeconds, family: model.spec.family)
        return request
    }

    /// How long a picture should take, when one has been made on this Mac with this model or one of its family.
    func expectedSeconds(_ request: ImageRequest, with model: InstalledImageModel) -> Double? {
        timings.expectedSeconds(modelPath: model.id, spec: model.spec, request: request)
    }

    /// Makes a picture for the Images window, as soon as one that is being made for a workflow is finished.
    func generate(_ prompt: String) {
        let app = AppState.shared
        guard takesPrompt, let model = app.selectedImageModel, !lacksStartingPicture(model), missingHelpers(for: model).isEmpty else { return }
        let request = request(prompt: prompt, for: model)
        guard !request.prompt.isEmpty else { return }
        lastError = nil
        let shownBefore = selectedPictureID
        selectedPictureID = nil
        let startedFrom = startingPoint?.pictureID
        func whenDone(_ result: Result<GeneratedImage, Error>) {
            switch result {
            case .success(let picture):
                selectedPictureID = picture.id
                // Not when another starting point was chosen while this one was being made.
                if continuesFromNewest, startingPoint != nil, startingPoint?.pictureID == startedFrom { startingPoint?.pictureID = picture.id }
            case .failure(let error):
                lastError = Self.isStop(error) ? nil : reason(for: error)
                // Go back to the picture that was showing.
                if selectedPictureID == nil {
                    selectedPictureID = pictures.contains { $0.id == shownBefore } ? shownBefore : pictures.first?.id
                }
            }
        }
        guard job != nil else {
            start(request, with: model, whenDone: whenDone)
            return
        }
        nextJob = newJob(request, with: model)
        nextTask = Task {
            do {
                while job != nil { try await app.wait(for: NoRoom(user: .workflow), as: .picture) }
                try Task.checkCancellation()
                nextJob = nil
                start(request, with: model, whenDone: whenDone)
            } catch {
                nextJob = nil
                whenDone(.failure(error))
            }
        }
    }

    /// Makes a picture for a workflow, once the image engine is free and there is room for the model.
    ///
    /// The picture goes in the gallery like any other. What the Images window has chosen, and what it shows, stays as it is.
    /// Throws `CancellationError` when it is stopped, from either window.
    func make(_ request: ImageRequest, with model: InstalledImageModel, for workflow: String, stage: (String) -> Void) async throws -> GeneratedImage {
        let app = AppState.shared
        while true {
            try Task.checkCancellation()
            guard engineBinary != nil else { throw EngineError("The image engine is not installed.") }
            let bytes = try bytesNeeded(for: request, with: model)
            do {
                if let first = app.isAhead(of: .workflow) ?? (isWorking ? .picture : nil) { throw NoRoom(user: first) }
                // Idle models in the way go before the picture is begun. From then on the room is the picture's.
                guard try await app.hasRoom(for: bytes, in: .image, as: .workflow, unloading: Self.unloadedFirst) else { continue }
                stage("Starting the picture")
                let drawing = start(request, with: model, for: workflow) { [self] result in
                    // Unless the window shows one that was asked for there in the meantime.
                    if selectedPictureID == nil, nextJob == nil { selectedPictureID = try? result.get().id }
                }
                return try await withTaskCancellationHandler { try await drawing.value } onCancel: { drawing.cancel() }
            } catch let refusal as NoRoom {
                try await app.wait(for: refusal, as: .workflow, stage: stage)
            } catch {
                throw Self.isStop(error) ? CancellationError() : EngineError(reason(for: error))
            }
        }
    }

    /// Sets a picture going. `whenDone` is told how it ended in the same turn as the engine is free again.
    @discardableResult
    private func start(_ request: ImageRequest, with model: InstalledImageModel, for workflow: String? = nil,
                       whenDone: @escaping (Result<GeneratedImage, Error>) -> Void) -> Task<GeneratedImage, Error> {
        idleTask?.cancel()
        job = newJob(request, with: model, for: workflow)
        let drawing = Task {
            let result: Result<GeneratedImage, Error>
            do { result = .success(try await draw(request, with: model)) } catch { result = .failure(Task.isCancelled ? CancellationError() : error) }
            job = nil
            task = nil
            whenDone(result)
            scheduleIdleUnload()
            return try result.get()
        }
        task = drawing
        return drawing
    }

    private func newJob(_ request: ImageRequest, with model: InstalledImageModel, for workflow: String? = nil) -> Job {
        Job(request: request, modelName: model.name, workflowName: workflow, memoryBytes: (try? bytesNeeded(for: request, with: model)) ?? 0)
    }

    private func draw(_ request: ImageRequest, with model: InstalledImageModel) async throws -> GeneratedImage {
        // Looked at again here, in case an add-on was removed in Finder since the list was last read.
        if let gone = request.addOns.first(where: { !FileManager.default.fileExists(atPath: AppPaths.imageAddOns.appendingPathComponent($0.path).path) }) {
            throw EngineError("The add-on “\(gone.name)” is no longer on this Mac. Turn it off under Add-ons, or download it again.")
        }
        var basisPNG: Data?
        if let basis = request.basis {
            // A clip is carried on from where it ends.
            guard let source = pictures.first(where: { $0.id == basis.pictureID }), let data = try? Data(contentsOf: source.startingFileURL) else {
                throw EngineError("The picture to start from is no longer in the gallery. Choose another, or clear the starting point.")
            }
            basisPNG = basis.use == .keep ? data : ImageBasisPicture.fitted(data, width: request.width, height: request.height)
            guard basisPNG != nil else { throw EngineError("The picture to start from could not be read.") }
        }
        // Looked at again here, in case a helper's file was removed since the list was last read.
        for helper in ImageScript.helpers(for: request, family: model.spec.family) {
            let missing = helper.missingParts(for: model.spec.family)
            guard missing.isEmpty else {
                throw EngineError("To \(helper.ability), \(model.spec.family.label) models need \(missing.count == 1 ? "a file that is" : "files that are") not on this Mac "
                    + "(\(ByteFormat.gigabytes(missing.reduce(0) { $0 + $1.bytes }))). Get \(missing.count == 1 ? "it" : "them") above the prompt in Images.")
            }
        }
        var posePNG: Data?
        if let pose = request.pose {
            guard let source = pictures.first(where: { $0.id == pose.pictureID }), let data = try? Data(contentsOf: source.startingFileURL) else {
                throw EngineError("The picture to take the pose from is no longer in the gallery. Choose another, or clear the pose.")
            }
            // Finding the people in a picture takes a moment, which the window is not kept waiting for.
            let (width, height) = (request.width, request.height)
            posePNG = try await Task.detached(priority: .userInitiated) { try PoseSketch.sketch(of: data, width: width, height: height) }.value
        }
        let wasLoaded = try await load(model, for: request)
        guard let endpoint = engine.endpoint else { throw EngineError("\(model.name) could not be loaded.") }
        for try await event in ImageClient.generate(endpoint: endpoint, request: request, basisPNG: basisPNG, posePNG: posePNG, files: model.files) {
            switch event {
            case .progress(let progress): job?.progress = progress
            case .preview(let data): job?.preview = data
            case .finished(let result):
                let picture = GeneratedImage(request: request, modelName: model.name, modelPath: model.id, seconds: result.seconds)
                if let clip = result.clip { try ImageStore.save(picture, clip: clip) } else { try ImageStore.save(picture, png: result.png) }
                pictures.insert(picture, at: 0)
                saveCopy(of: picture, data: result.clip?.mp4 ?? result.png)
                // A picture with add-ons takes a little longer, so it is not what the next plain one is timed by.
                // Nor is one drawn over another, which skips a number of steps the engine does not report exactly,
                // nor one held to a pose, whose every step has the pose guide to run as well.
                if request.addOns.isEmpty, request.basis?.use != .redraw, request.pose == nil {
                    timings.record(modelPath: model.id, family: model.spec.family, request: request, result: result, wasAlreadyLoaded: wasLoaded)
                    JSONFile.save(timings, to: AppPaths.imageTimings)
                }
                return picture
            }
        }
        // The engine's job was called off.
        throw CancellationError()
    }

    /// Saves the picture, or the clip's video, to the folder chosen in Settings as well, when one is. The gallery has it either way.
    private func saveCopy(of picture: GeneratedImage, data: Data) {
        let folder = AppState.shared.settings.images.saveFolder
        guard !folder.isEmpty else { return }
        do {
            try ImageStore.export(picture, data: data, to: URL(fileURLWithPath: folder, isDirectory: true))
        } catch {
            lastError = "The \(picture.isClip ? "clip" : "picture") is in the gallery, but could not be saved to \((folder as NSString).abbreviatingWithTildeInPath): \(error.localizedDescription)"
        }
    }

    /// Stops the picture that the Images window shows: one that was asked for there and is next, or else the one being made.
    func cancel() {
        if nextJob != nil { nextTask?.cancel() } else { task?.cancel() }
    }

    private static func isStop(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private func reason(for error: Error) -> String {
        // When the engine itself went down, its own account of why is the useful one.
        if case .failed(let message) = engine.state { return message }
        if let code = (error as? URLError)?.code, code == .cannotConnectToHost || code == .networkConnectionLost {
            return "The image engine stopped responding. Try again to restart it."
        }
        return error.localizedDescription
    }

    /// Makes sure the model is the one loaded, with room for what the picture needs beside it. Returns whether it already was.
    private func load(_ model: InstalledImageModel, for request: ImageRequest) async throws -> Bool {
        let app = AppState.shared
        let isForWorkflow = job?.workflowName != nil
        while true {
            let isLoaded = engine.endpoint != nil && engine.loadedModelPath == model.id
            if !isLoaded {
                // Looked at again here, in case a part was removed since the list was last read.
                let missing = model.spec.family.companions.filter { !$0.isOnDisk }
                guard missing.isEmpty else {
                    throw EngineError("\(model.name) needs \(missing.count == 1 ? "a shared part that is" : "\(missing.count) shared parts that are") not on this Mac "
                        + "(\(ByteFormat.gigabytes(missing.reduce(0) { $0 + $1.bytes }))). Get \(missing.count == 1 ? "it" : "them") in Image Models.")
                }
            }
            // A loaded model may need more room than it did, for a larger picture or more add-ons, so this is asked each time.
            let bytes = try bytesNeeded(for: request, with: model), heldAddOns = heldAddOnBytes(for: request, with: model)
            do {
                guard try await app.hasRoom(for: bytes, in: .image, as: isForWorkflow ? .workflow : .picture, unloading: Self.unloadedFirst) else { continue }
            } catch let refusal as NoRoom where !isForWorkflow {
                // A workflow's picture is called off instead and begun again later, which leaves the Images window free.
                try await app.wait(for: refusal, as: .picture)
                continue
            }
            loadedAddOnBytes = heldAddOns
            loadedMegapixels = megapixels(request)
            if !isLoaded {
                guard let binary = engineBinary else { throw EngineError("The image engine is not installed.") }
                try await engine.startImageServer(binary: binary, files: model.files)
            }
            return isLoaded
        }
    }

    // MARK: Sharing memory with the other engines

    /// The other engines' models in the order they are unloaded for a picture, when they are idle and in the way.
    /// The chat model comes last. It comes back by itself with the next message.
    private static let unloadedFirst: [AppState.Seat] = [.jobs, .chat]

    /// Memory the loaded image model holds, or will once the picture that was begun has its model. Zero when there is neither.
    var heldBytes: Int64 {
        var bytes: Int64 = 0
        if let path = engine.loadedModelPath, let model = installed.first(where: { $0.id == path }) {
            bytes = estimator.estimate(model.spec, megapixels: loadedMegapixels, addOnBytes: loadedAddOnBytes).memoryBytes
        }
        // One of the window's own takes none while it waits. Beside a workflow's, it is the next one that waits.
        if let job, job.workflowName != nil || AppState.shared.waiting[.picture] == nil { bytes = max(bytes, job.memoryBytes) }
        return bytes
    }

    /// The add-ons and helpers that the engine has in memory with a picture. It keeps those of earlier pictures for as long as it runs.
    private func heldAddOnBytes(for request: ImageRequest, with model: InstalledImageModel) -> Int64 {
        let isLoaded = engine.endpoint != nil && engine.loadedModelPath == model.id
        return max(isLoaded ? loadedAddOnBytes : 0, besideBytes(request, with: model))
    }

    /// The memory that a picture takes now: what it is estimated to take, and the add-ons and helpers that are still held from before.
    private func bytesNeeded(for request: ImageRequest, with model: InstalledImageModel) throws -> Int64 {
        try estimate(request, with: model).memoryBytes + heldAddOnBytes(for: request, with: model) - besideBytes(request, with: model)
    }

    /// The pixels a picture takes room for, or all the frames of a clip that the model holds. A model that is shown a picture
    /// holds that one beside the one it draws. One that is not in the gallery, as it has yet to be made, counts as being the same size.
    private func megapixels(_ request: ImageRequest) -> Double {
        guard let basis = request.basis, basis.use == .keep else { return request.workload }
        return request.megapixels + (pictures.first { $0.id == basis.pictureID }?.request.megapixels ?? request.megapixels)
    }

    /// The memory a picture takes with a model. Throws when that is more than this Mac can give one.
    @discardableResult
    func estimate(_ request: ImageRequest, with model: InstalledImageModel) throws -> ImageEstimate {
        let addOnBytes = addOnBytes(request.addOns), besideBytes = besideBytes(request, with: model)
        let need = estimator.estimate(model.spec, megapixels: megapixels(request), addOnBytes: besideBytes)
        guard need.fits else {
            let beside = besideBytes > addOnBytes ? " with what it is asked to keep or follow" : addOnBytes > 0 ? " with these add-ons" : ""
            throw EngineError("\(model.name) is too large for this Mac at this \(request.isClip ? "clip length" : "picture size")\(beside): it needs about "
                + "\(ByteFormat.gigabytes(need.memoryBytes)) and about \(ByteFormat.gigabytes(need.budgetBytes, decimals: 0)) is available to a model.")
        }
        return need
    }

    /// Frees the memory the image model holds once no picture has been asked for in a while.
    private func scheduleIdleUnload() {
        idleTask?.cancel()
        let minutes = AppState.shared.settings.images.idleMinutes
        guard minutes > 0 else { return }
        idleTask = Task {
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled, !isWorking else { return }
            if engine.loadedModelPath != nil { await engine.stop() }
        }
    }

    // MARK: Pictures

    var selectedPicture: GeneratedImage? {
        pictures.first { $0.id == selectedPictureID }
    }

    /// The job that the Images window shows: the one that was asked for there. One for a workflow is shown when there is no
    /// other, and no picture that was chosen to be looked at.
    var shownJob: Job? {
        if let nextJob { return nextJob }
        guard let job, job.workflowName == nil || selectedPicture == nil else { return nil }
        return job
    }

    func delete(_ picture: GeneratedImage) {
        let index = pictures.firstIndex { $0.id == picture.id }
        pictures.removeAll { $0.id == picture.id }
        ImageStore.delete(picture.id)
        thumbnails.removeObject(forKey: picture.id.uuidString as NSString)
        if startingPoint?.pictureID == picture.id { startingPoint = nil }
        if poseGuide?.pictureID == picture.id { clearPose() }
        if selectedPictureID == picture.id {
            // Stay where the deleted picture was, so deleting several in a row does not jump about.
            selectedPictureID = index.flatMap { pictures.indices.contains($0) ? pictures[$0].id : pictures.last?.id }
        }
    }

    /// Puts a picture's prompt and settings back, to make it again or change it a little.
    func reuseSettings(of picture: GeneratedImage) {
        // A picture that was added has none.
        guard !picture.isAdded else { return }
        let app = AppState.shared
        draft = picture.request.prompt
        app.settings.images.negativePrompt = picture.request.negativePrompt
        app.settings.images.steps = picture.request.steps
        app.settings.images.guidance = picture.request.shownGuidance
        app.settings.images.seed = picture.request.seed
        if let seconds = picture.request.clipSeconds {
            app.settings.images.clipSeconds = ClipLength.choices.min { abs(Double($0) - seconds) < abs(Double($1) - seconds) } ?? ClipLength.usual
        }
        // The picture it started from, when it started from one that is still here.
        startingPoint = picture.request.basis.flatMap { basis in pictures.contains { $0.id == basis.pictureID } ? basis : nil }
        if let pose = picture.request.pose, let from = pictures.first(where: { $0.id == pose.pictureID }) {
            poseGuide = pose
            readPose(of: from)
        } else {
            clearPose()
        }
        if let model = installed.first(where: { $0.id == picture.modelPath }) {
            app.settings.images.selectedModelPath = model.id
            // The add-ons it was made with, less any that have since been deleted.
            let here = Set(addOns(for: model).map(\.path))
            let uses = picture.request.addOns.filter { here.contains($0.path) }
            app.settings.images.addOns[model.id] = uses.isEmpty ? nil : uses
            if let shape = ImageShape.allCases.first(where: { $0.size(for: model.spec) == (picture.request.width, picture.request.height) }) {
                app.settings.images.shape = shape
            }
        }
    }

    /// A small version of a picture for the gallery, read without decoding the whole file.
    func thumbnail(for picture: GeneratedImage, edge: CGFloat = 320) -> NSImage? {
        let key = picture.id.uuidString as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithURL(picture.fileURL as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let thumbnail = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        thumbnails.setObject(thumbnail, forKey: key)
        return thumbnail
    }

    /// For tests and previews: shows a picture as being made, without an engine.
    func showJob(_ job: Job?) {
        self.job = job
        if job != nil { selectedPictureID = nil } else if selectedPictureID == nil { selectedPictureID = pictures.first?.id }
    }

    /// For tests and previews: adds a picture that was made elsewhere, or a clip.
    func add(_ picture: GeneratedImage, png: Data, clip: Clip? = nil) throws {
        if let clip { try ImageStore.save(picture, clip: clip) } else { try ImageStore.save(picture, png: png) }
        pictures.insert(picture, at: 0)
        selectedPictureID = picture.id
    }
}
