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
        /// Where it stands among several that were asked for at once. `nil` for one by itself.
        var part: Part?
    }

    /// Where a picture stands among several that are made one after another, and what it is for when the pictures are not all alike.
    struct Part: Equatable {
        var place: Int
        var count: Int
        var note: String?

        var label: String { "Picture \(place) of \(count)" + (note.map { " · \($0)" } ?? "") }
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
        startingPoint = ImageBasis(pictureID: picture.id, use: startingPoint?.use ?? .keep, change: startingPoint?.change ?? ImageBasis.usualChange,
                                   firmness: startingPoint?.firmness ?? ImageBasis.usualFirmness)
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
        // A picture that is edited first is a new one of any shape, and the model that finishes it keeps that shape.
        guard editor(for: model) == nil, let use = basis(for: model)?.use, use != .keep, let source = startingPicture else { return nil }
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

    /// The pose the next picture is held to: that of a picture, or one that was described. Not kept between launches.
    var poseGuide: ImagePose?

    var posePicture: GeneratedImage? {
        guard let guide = poseGuide else { return nil }
        return pictures.first { $0.id == guide.pictureID }
    }

    /// The pose as it was read from that picture: the drawing the model is held to, small, to show beside the prompt.
    private(set) var poseSketch: NSImage?
    private var poseSketchID: UUID?
    /// The same drawing as a PNG file, for the page a phone shows.
    @ObservationIgnored private var poseSketchPNG: Data?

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
        poseSketchPNG = nil
        poseSketchID = nil
    }

    /// Holds the next picture to a pose that was described: by a chat model that read `words`, or by hand. How firmly the
    /// last pose was held is kept, and so are the words of a described pose that is only being adjusted.
    func setPose(_ described: PoseDescription, words: String? = nil) {
        let words = words ?? (poseGuide?.described != nil ? poseGuide?.words : nil)
        poseGuide = ImagePose(described: described, words: words, strength: poseGuide?.strength ?? ImagePose.usualStrength)
        poseSketch = nil
        poseSketchPNG = nil
        poseSketchID = nil
        lastError = nil
    }

    @ObservationIgnored private var describedSketch: (pose: PoseDescription, width: Int, height: Int, image: NSImage, png: Data)?

    /// The drawing of the pose to show beside the prompt: as it was read from its picture, or the described figure as it
    /// comes out in the shape the next picture would have with `model`.
    func poseSketch(for model: InstalledImageModel?) -> NSImage? {
        guard let described = poseGuide?.described else { return poseSketch }
        return sketch(of: described, for: model)
    }

    /// The figure of a described pose, small, in the shape the next picture would have with `model`.
    func sketch(of described: PoseDescription, for model: InstalledImageModel?) -> NSImage? {
        let shape = model.flatMap { lockedShape(for: $0) } ?? AppState.shared.settings.images.shape
        let size = model.map { shape.size(for: $0.spec) } ?? shape.size(for: .sdxl)
        let scale = 240 / Double(max(size.width, size.height, 1))
        let width = max(16, Int(Double(size.width) * scale)), height = max(16, Int(Double(size.height) * scale))
        if let drawn = describedSketch, drawn.pose == described, drawn.width == width, drawn.height == height { return drawn.image }
        guard let png = described.png(width: width, height: height), let image = NSImage(data: png) else { return nil }
        describedSketch = (described, width, height, image, png)
        return image
    }

    /// The drawing of the pose as a PNG file, for the page a phone shows: the one `poseSketch(for:)` gives. `nil` while
    /// a picture's pose is still being read, and when there is no pose.
    func poseSketchFile(for model: InstalledImageModel?) -> Data? {
        guard let described = poseGuide?.described else { return poseSketchPNG }
        guard sketch(of: described, for: model) != nil, describedSketch?.pose == described else { return nil }
        return describedSketch?.png
    }

    /// A pose that the chat model is setting from words.
    private(set) var poseWriting: Rewrite?
    /// Why the last pose was not set from words.
    var poseError: String?
    @ObservationIgnored private var poseTask: Task<Void, Never>?
    /// The most a pose may run to, in tokens. It is eight words in a small form.
    private static let poseRoom = 300

    /// Whether the chat model can be asked to set a pose: one is chosen, and it is not writing a prompt or another pose.
    var canDescribePose: Bool {
        let app = AppState.shared
        return poseWriting == nil && rewrite == nil && app.selectedModel != nil && (app.engineBinary != nil || scriptedPromptWriter != nil)
    }

    /// Has the chosen chat model set the pose from words: “sitting on a chair, legs crossed, one hand at her chin”. The
    /// model only chooses among the words a pose is made of; the figure is drawn from those. See `PoseDescription`.
    func describePose(_ words: String) {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canDescribePose, !words.isEmpty, let writer = AppState.shared.selectedModel else { return }
        poseError = nil
        poseWriting = Rewrite(writerName: writer.name)
        poseTask = Task {
            defer {
                poseWriting = nil
                poseTask = nil
            }
            do {
                let answer = try await answer(to: PoseWriter.turns(words: words), from: writer, room: Self.poseRoom) { self.poseWriting?.stage = $0 }
                guard let described = PoseWriter.description(from: answer.text) else {
                    throw EngineError("\(writer.name) did not answer with a pose. Try again, say it another way, or set the pose by hand.")
                }
                setPose(described, words: words)
            } catch {
                if !Self.isStop(error), !Task.isCancelled { poseError = "The pose was not set: \(error.localizedDescription)" }
            }
        }
    }

    func cancelPoseWriting() {
        poseTask?.cancel()
    }

    /// Draws the small pose shown beside the prompt, and drops a pose that cannot be read.
    private func readPose(of picture: GeneratedImage) {
        guard poseSketchID != picture.id else { return }
        poseSketch = nil
        poseSketchPNG = nil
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
                poseSketchPNG = png
            case .failure(let error):
                clearPose()
                lastError = error.localizedDescription
            }
        }
    }

    /// The pose as a model can follow it. `nil` when none is chosen, or the model's family cannot follow one.
    /// A model whose pose files have yet to be fetched has one, and `missingHelpers` says what it waits for.
    func pose(for model: InstalledImageModel) -> ImagePose? {
        guard let guide = poseGuide, guide.described != nil || posePicture != nil, ImageHelper.pose.isOffered(for: model.spec.family) else { return nil }
        return guide
    }

    /// The helpers that the next picture would use and whose files are not here yet. Nothing is made until they are.
    func missingHelpers(for model: InstalledImageModel) -> [ImageHelper] {
        // A picture that is edited first is not held to a pose.
        editor(for: model) == nil && pose(for: model) != nil && !isReady(.pose, for: model) ? [.pose] : []
    }

    /// Turns to one of those models and has it keep the person and scene of the starting picture.
    func keep(with model: InstalledImageModel) {
        select(model)
        startingPoint?.use = .keep
    }

    // MARK: Editing first, with another model

    /// Has a model made for editing change the starting picture before the chosen model draws over the result: the first
    /// keeps the person and the place, and the second gives the picture its own look. Not kept between launches.
    var editsFirst = false
    /// How far the chosen model may move from the edited picture.
    var finishChange = ImageBatch.usualFinish
    /// The model that edits, when several could. `nil` takes the first.
    var editorPath: String?

    /// The models here that change a picture and keep its person and place by themselves.
    var editors: [InstalledImageModel] {
        installed.filter { $0.spec.family.keepsPersonAndScene && $0.isReady }
    }

    /// Whether a model could have another edit the picture first: it cannot keep a person and place as those do, and one of those is here.
    func canEditFirst(_ model: InstalledImageModel) -> Bool {
        let family = model.spec.family
        return !family.keepsPersonAndScene && !family.makesVideo && !editors.isEmpty
    }

    /// The model that edits the starting picture before `model` draws over the result, when the next picture is made that way.
    func editor(for model: InstalledImageModel) -> InstalledImageModel? {
        guard editsFirst, startingPicture != nil, canEditFirst(model) else { return nil }
        return editors.first { $0.id == editorPath } ?? editors.first
    }

    /// What a picture shows, in the words of the prompt it was made from, when that was a description of it. A model made
    /// for editing is told only what to change, so for a picture it made, and for one that was drawn over its edit, the
    /// picture that was started from is asked instead, and so on back. `nil` when that leads to a photo that was added.
    func description(of picture: GeneratedImage) -> String? {
        func wasToldAChange(_ picture: GeneratedImage) -> Bool {
            guard !picture.isAdded, picture.request.basis?.use == .keep else { return false }
            // A model that is no longer here is taken for one made for editing: the picture before it describes as much.
            return installed.first { $0.id == picture.modelPath }?.spec.family.keepsPersonAndScene ?? true
        }
        func source(of picture: GeneratedImage) -> GeneratedImage? {
            picture.request.basis.flatMap { basis in pictures.first { $0.id == basis.pictureID } }
        }
        var current = picture, seen: Set<UUID> = []
        while seen.insert(current.id).inserted {
            if current.isAdded { return nil }
            if wasToldAChange(current) {
                guard let before = source(of: current) else { return nil }
                current = before
            } else if current.request.basis?.use == .redraw, let edit = source(of: current), wasToldAChange(edit) {
                current = edit
            } else {
                return current.request.prompt
            }
        }
        return nil
    }

    /// The prompt the second model draws over the edited picture with: what was asked of the first, then what the starting
    /// picture shows, when that is known. It moves little from the edited picture, and without a description it lets the
    /// colors of hair and clothes drift. Tags that tell a model to draw well stay in front, and a Pony Diffusion model
    /// gets its own when there are none.
    static func finishPrompt(_ typed: String, describing description: String?, for model: InstalledImageModel) -> String {
        var front = "", rest = description ?? ""
        if let marks = rest.range(of: "^\\s*((score_\\d+(_up)?|masterpiece|best quality)\\s*,\\s*)+", options: [.regularExpression, .caseInsensitive]) {
            (front, rest) = (String(rest[marks]), String(rest[marks.upperBound...]))
        }
        if front.isEmpty, promptStyle(of: model) == .ponyTags, !typed.lowercased().contains("score_9") { front = ImagePromptWriter.ponyOpening }
        let trimmed = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ","))
        return [front, typed, rest].map { $0.trimmingCharacters(in: trimmed) }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    // MARK: Several pictures at once

    /// How the next pictures differ, when several are asked for at once. Not kept between launches.
    var batchKind = ImageBatch.Kind.one
    /// What differs from picture to picture, one to a line, each added to the prompt.
    var batchLines = ""
    /// The setting that is moved a step with each picture, how many pictures there are, and the ends it is moved between.
    var batchSetting = ImageBatch.Setting.seed
    var batchCount = 4
    private var batchEnds: [ImageBatch.Setting: (first: Double, last: Double)] = [:]

    /// The ends a setting is moved between: as they were last set, or else all of its range.
    func batchEnds(of setting: ImageBatch.Setting) -> (first: Double, last: Double) {
        guard let range = setting.range else { return (0, 0) }
        return batchEnds[setting] ?? (range.lowerBound, range.upperBound)
    }

    func setBatchEnds(first: Double, last: Double, of setting: ImageBatch.Setting) {
        guard let range = setting.range else { return }
        func within(_ value: Double) -> Double { min(max(value, range.lowerBound), range.upperBound) }
        batchEnds[setting] = (within(first), within(last))
    }

    /// The settings that can be moved in steps for the next picture, as it would be made now.
    func batchSettings(for model: InstalledImageModel) -> [ImageBatch.Setting] {
        var settings: [ImageBatch.Setting] = [.seed]
        if editor(for: model) != nil {
            settings.append(.finish)
        } else {
            let basis = basis(for: model)
            if basis?.use == .keep, !model.spec.family.keepsPersonAndScene { settings.append(.firmness) }
            if basis?.use == .redraw { settings.append(.change) }
            if pose(for: model) != nil, isReady(.pose, for: model) { settings.append(.pose) }
        }
        if model.recipe.guidanceKind != .fixed { settings.append(.guidance) }
        return settings
    }

    /// One of the pictures asked for at once: its prompt, and what is set otherwise for it alone.
    struct Variation: Equatable {
        var prompt: String
        /// `nil` takes the seed from Settings, or a new one.
        var seed: Int?
        var setting: ImageBatch.Setting?
        var value: Double?
    }

    /// The pictures that the prompt asks for as things stand: one, or one for each line or step.
    func variations(of prompt: String, for model: InstalledImageModel) -> [Variation] {
        let fixed = AppState.shared.settings.images.seed
        switch batchKind {
        case .one:
            return [Variation(prompt: prompt)]
        case .lines:
            let lines = ImageBatch.lines(of: batchLines)
            guard !lines.isEmpty else { return [Variation(prompt: prompt)] }
            return lines.map { Variation(prompt: ImageBatch.prompt(common: prompt, line: $0), seed: fixed) }
        case .stepped:
            let setting = batchSettings(for: model).contains(batchSetting) ? batchSetting : .seed
            guard let range = setting.range else {
                // Several tries: a seed that was fixed is counted on from, so that the tries can be made again.
                let count = min(max(batchCount, ImageBatch.countRange.lowerBound), ImageBatch.countRange.upperBound)
                return (0..<count).map { index in
                    Variation(prompt: prompt, seed: fixed.map { min($0 + index, ImageSettings.seedRange.upperBound) }, setting: .seed)
                }
            }
            // The same noise for all of them, so that the setting is all that differs.
            let seed = fixed ?? ImageRequest.randomSeed(), ends = batchEnds(of: setting)
            return ImageBatch.values(from: ends.first, to: ends.last, count: batchCount, step: setting.step, in: range).map {
                Variation(prompt: prompt, seed: seed, setting: setting, value: $0)
            }
        }
    }

    /// How many pictures the next press of Return makes, the ones in between included.
    func pictureCount(for prompt: String, with model: InstalledImageModel) -> Int {
        plan(prompt, for: model).count
    }

    /// A picture that has yet to be made, among several.
    struct Planned: Equatable {
        var request: ImageRequest
        var model: InstalledImageModel
        /// The place of the picture this one starts from, when it starts from one of those made with it.
        var startsFromPlace: Int?
        /// What it is for, when the pictures are not all alike.
        var note: String?
    }

    /// The pictures to make for a prompt, in the order they are made.
    func plan(_ prompt: String, for model: InstalledImageModel) -> [Planned] {
        let variations = variations(of: prompt, for: model)
        guard let editor = editor(for: model), let point = startingPoint else {
            return variations.map { Planned(request: request(for: $0, with: model), model: model) }
        }
        let settings = AppState.shared.settings.images
        let description = startingPicture.flatMap(description(of:))
        var edits: [Planned] = [], finishes: [Planned] = []
        for variation in variations {
            // The model that edits takes its own steps and guidance: those set are the chosen model's.
            var own = settings
            (own.steps, own.guidance, own.seed) = (nil, nil, variation.seed ?? settings.seed)
            var edit = ImageRequest(prompt: variation.prompt, settings: own, recipe: editor.recipe, size: settings.shape.size(for: editor.spec),
                                    addOns: uses(for: editor))
            edit.basis = ImageBasis(pictureID: point.pictureID, use: .keep).resolved(for: editor.spec.family)
            // Pictures that differ only in how they are finished are finished from the same edit: it would come out the same each time.
            let place: Int
            if let same = edits.firstIndex(where: { $0.request == edit }) {
                place = same + 1
            } else {
                edits.append(Planned(request: edit, model: editor, note: "\(editor.name) changes the picture"))
                place = edits.count
            }

            var finish = request(for: Variation(prompt: Self.finishPrompt(variation.prompt, describing: description, for: model), seed: edit.seed,
                                                setting: variation.setting == .guidance ? .guidance : nil, value: variation.value), with: model)
            // Drawn over the edited picture, which stands in for the starting one here. Its place is filled in when it is made.
            finish.basis = ImageBasis(pictureID: point.pictureID, use: .redraw, change: variation.setting == .finish ? variation.value ?? finishChange : finishChange)
            finish.pose = nil
            finishes.append(Planned(request: finish, model: model, startsFromPlace: place, note: "\(model.name) gives it its look"))
        }
        // All of the first model's pictures come before the second's, so that each model is loaded once.
        return edits + finishes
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

    /// What the chat model last wrote, and the words it was made of, for putting those back.
    struct Rewritten: Equatable {
        var typed: String
        /// The prompts it wrote: one, or several to choose among.
        var versions: [String]
        /// Which of them is in the prompt. `nil` while several are offered and none is chosen yet.
        var chosen: Int?
        var writerName: String
        var modelName: String

        var prompt: String? { chosen.flatMap { versions.indices.contains($0) ? versions[$0] : nil } }
    }

    private(set) var rewrite: Rewrite?
    private(set) var rewritten: Rewritten?
    @ObservationIgnored private var rewriteTask: Task<Void, Never>?
    /// For tests: answers in place of the chat model.
    @ObservationIgnored var scriptedPromptWriter: (([ChatClient.Turn]) async throws -> String)?

    /// The most a rewritten prompt may run to, in tokens. A prompt is short, so one that goes on and on is stopped.
    private static let promptRoom = 1200
    /// How many versions are asked for when several are.
    static let versionCount = 3

    /// Whether the chat model can be asked to rewrite a prompt: one is chosen, and so is the image model it writes for.
    var canRewrite: Bool {
        let app = AppState.shared
        return rewrite == nil && poseWriting == nil && app.selectedModel != nil && app.selectedImageModel != nil
            && (app.engineBinary != nil || scriptedPromptWriter != nil)
    }

    /// The model that reads the prompt, and what the prompt is for, as the next picture would be made. A picture that is
    /// edited first has its prompt read by the model that edits, as an instruction.
    func promptReader(for model: InstalledImageModel) -> (model: InstalledImageModel, purpose: ImagePromptWriter.Purpose) {
        if let editor = editor(for: model) { return (editor, .changing) }
        return (model, ImagePromptWriter.purpose(basis: basis(for: model), family: model.spec.family))
    }

    /// What the chat model is sent to rewrite some words for a model, as the next picture would be made.
    func rewriteTurns(for typed: String, with model: InstalledImageModel, versions: Int = 1) -> [ChatClient.Turn] {
        let reader = promptReader(for: model), isEdited = reader.model.id != model.id
        // What a picture that was added shows is not known.
        let earlier = startingPicture.flatMap { $0.isAdded ? nil : $0.request.prompt }
        let words = uses(for: reader.model).flatMap { use in addOns.first { $0.path == use.path }?.triggerWords ?? [] }
        return ImagePromptWriter.turns(typed: typed, modelName: reader.model.name, family: reader.model.spec.family, style: Self.promptStyle(of: reader.model),
                                       purpose: reader.purpose, holdsPose: !isEdited && pose(for: model) != nil, keeping: words,
                                       earlierPrompt: basis(for: model) == nil ? nil : earlier, versions: versions)
    }

    static func promptStyle(of model: InstalledImageModel) -> ImagePromptWriter.Style {
        ImagePromptWriter.style(family: model.spec.family, name: model.name, fileName: model.url.lastPathComponent)
    }

    /// Has the chosen chat model rewrite the prompt being written into one that suits the chosen image model.
    /// The prompt takes the place of what was typed, which `putBackDraft` brings back.
    ///
    /// With more than one of `versions`, it writes that many to choose among, and what was typed stays until one is chosen.
    /// The words rewritten are those that were typed, also when one of the versions is in their place.
    func rewriteDraft(versions: Int = 1) {
        let app = AppState.shared
        let typed = showsRewritten ? rewritten?.typed ?? draft : draft
        guard canRewrite, !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let writer = app.selectedModel,
              let model = app.selectedImageModel else { return }
        let versions = min(max(versions, 1), ImagePromptWriter.mostVersions)
        let turns = rewriteTurns(for: typed, with: model, versions: versions)
        let reader = promptReader(for: model)
        let style = Self.promptStyle(of: reader.model), purpose = reader.purpose
        lastError = nil
        rewritten = nil
        draft = typed
        rewrite = Rewrite(writerName: writer.name)
        rewriteTask = Task {
            defer {
                rewrite = nil
                rewriteTask = nil
            }
            do {
                let answer = try await answer(to: turns, from: writer)
                let prompts = versions > 1 ? ImagePromptWriter.prompts(from: answer.text, style: style, purpose: purpose)
                    : [ImagePromptWriter.prompt(from: answer.text, style: style, purpose: purpose)].filter { !$0.isEmpty }
                // A list that was cut off may still have whole versions in it. A single prompt that was is not one.
                if answer.wasCutOff, prompts.count < 2 { throw EngineError("\(writer.name) went on writing without coming to an end. Try again, or choose another chat model.") }
                guard !prompts.isEmpty else { throw EngineError("\(writer.name) gave an empty answer. Try again, or choose another chat model.") }
                // Not when other words were put in the prompt's place while it was written.
                guard draft == typed else { return }
                // The last of a list that was cut off is left out, as it may not be whole.
                let whole = answer.wasCutOff ? Array(prompts.dropLast()) : prompts
                rewritten = Rewritten(typed: typed, versions: whole, chosen: whole.count == 1 ? 0 : nil, writerName: writer.name, modelName: reader.model.name)
                if whole.count == 1 { draft = whole[0] }
            } catch {
                if !Self.isStop(error), !Task.isCancelled { lastError = "The prompt was not rewritten: \(error.localizedDescription)" }
            }
        }
    }

    func cancelRewrite() {
        rewriteTask?.cancel()
        remoteRewriteTask?.cancel()
    }

    @ObservationIgnored private var remoteRewriteTask: Task<[String], Error>?

    /// Has the chosen chat model rewrite words that were typed somewhere other than the Images window, as the page for a
    /// phone has it do, for the chosen image model and the way the next picture would be made. The prompt being written in
    /// the window is left as it is. Throws when there is nothing to rewrite with, or the chat model's answer is no prompt.
    func rewritten(_ typed: String) async throws -> String {
        try await rewritten(typed, versions: 1)[0]
    }

    /// The same in several versions to choose among, as `rewriteDraft(versions:)` offers them in the window. There may be
    /// fewer than were asked for, and there is always one.
    func rewritten(_ typed: String, versions: Int) async throws -> [String] {
        let app = AppState.shared
        guard let writer = app.selectedModel else { throw EngineError("Choose a chat model first: it is the one that rewrites the prompt.") }
        guard let model = app.selectedImageModel else { throw EngineError("Choose an image model first: the prompt is rewritten for it.") }
        guard canRewrite else { throw EngineError("\(writer.name) is busy with another prompt. Try again in a moment.") }
        let versions = min(max(versions, 1), ImagePromptWriter.mostVersions)
        let turns = rewriteTurns(for: typed, with: model, versions: versions)
        let reader = promptReader(for: model)
        let style = Self.promptStyle(of: reader.model), purpose = reader.purpose
        rewrite = Rewrite(writerName: writer.name)
        let task = Task { () throws -> [String] in
            defer {
                rewrite = nil
                remoteRewriteTask = nil
            }
            let answer = try await answer(to: turns, from: writer)
            let prompts = versions > 1 ? ImagePromptWriter.prompts(from: answer.text, style: style, purpose: purpose)
                : [ImagePromptWriter.prompt(from: answer.text, style: style, purpose: purpose)].filter { !$0.isEmpty }
            // A list that was cut off may still have whole versions in it. A single prompt that was is not one.
            if answer.wasCutOff, prompts.count < 2 { throw EngineError("\(writer.name) went on writing without coming to an end. Try again, or choose another chat model.") }
            guard !prompts.isEmpty else { throw EngineError("\(writer.name) gave an empty answer. Try again, or choose another chat model.") }
            // The last of a list that was cut off is left out, as it may not be whole.
            return answer.wasCutOff ? Array(prompts.dropLast()) : prompts
        }
        remoteRewriteTask = task
        return try await task.value
    }

    /// The ways the starting picture can be used with a model, for a place that offers them as a plain choice. Empty when
    /// there is no choice: no starting picture, a clip that begins with it, or a model that only changes pictures.
    enum StartingWay: String, CaseIterable {
        case keep, redraw, editFirst

        var label: String {
            switch self {
            case .keep: return ImageBasis.Use.keep.label
            case .redraw: return ImageBasis.Use.redraw.label
            case .editFirst: return "Edit It First"
            }
        }
    }

    func startingWays(for model: InstalledImageModel) -> [StartingWay] {
        guard let basis = basis(for: model), basis.use != .begin, !model.spec.family.needsStartingPicture else { return [] }
        let ways: [StartingWay] = (canKeep(model) ? [.keep, .redraw] : [.redraw]) + (canEditFirst(model) ? [.editFirst] : [])
        return ways.count > 1 ? ways : []
    }

    /// The way that is chosen now.
    func startingWay(for model: InstalledImageModel) -> StartingWay? {
        guard let basis = basis(for: model) else { return nil }
        if editor(for: model) != nil { return .editFirst }
        return basis.use == .keep ? .keep : basis.use == .redraw ? .redraw : nil
    }

    func setStartingWay(_ way: StartingWay) {
        editsFirst = way == .editFirst
        if way == .keep { startingPoint?.use = .keep }
        if way == .redraw { startingPoint?.use = .redraw }
    }

    /// Whether the prompt being written is one the chat model wrote, untouched since.
    var showsRewritten: Bool { rewritten?.prompt != nil && rewritten?.prompt == draft }

    /// Whether versions are laid out to choose among: none is chosen yet, and what was typed is as it was.
    var offersVersions: Bool {
        guard let rewritten else { return false }
        return rewritten.chosen == nil && rewritten.versions.count > 1 && rewritten.typed == draft
    }

    /// Puts one of the versions in the prompt.
    func choose(version index: Int) {
        guard let offered = rewritten, offered.versions.indices.contains(index), offersVersions || showsRewritten else { return }
        rewritten?.chosen = index
        draft = offered.versions[index]
    }

    /// Lays the versions out again after one was chosen, with what was typed back in the prompt.
    func showVersions() {
        guard let offered = rewritten, offered.versions.count > 1, showsRewritten else { return }
        draft = offered.typed
        rewritten?.chosen = nil
    }

    /// Puts back the words that the prompt was rewritten from, or puts the versions away unchosen.
    func putBackDraft() {
        guard let rewritten, showsRewritten || offersVersions else { return }
        draft = rewritten.typed
        self.rewritten = nil
    }

    /// Has the chat model answer, in whichever engine has room for it, and says what is going on in the meantime.
    private func answer(to turns: [ChatClient.Turn], from writer: InstalledModel, room: Int? = nil,
                        stage: ((String) -> Void)? = nil) async throws -> (text: String, wasCutOff: Bool) {
        if let scriptedPromptWriter { return (try await scriptedPromptWriter(turns), false) }
        let app = AppState.shared
        let stage = stage ?? { self.rewrite?.stage = $0 }
        let loan = try await app.borrowTextEngine(for: writer, as: .prompt, stage: stage)
        defer { app.giveBack(loan) }
        // Words are chosen the way Settings has it for chat. A prompt is a short form, which is not thought about first.
        var options = app.settings.generation
        options.allowsThinking = false
        options.maxTokens = room ?? Self.promptRoom
        stage("Reading")
        var text = "", wasCutOff = false
        for try await event in ChatClient.stream(endpoint: loan.endpoint, turns: turns, options: options) {
            switch event {
            case .content(let piece):
                if text.isEmpty { stage("Writing") }
                text += piece
            // Some models think whatever they are told.
            case .reasoning: if text.isEmpty { stage("Thinking") }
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
        request(for: Variation(prompt: prompt), with: model)
    }

    /// The same for one of several pictures, with what is set for it alone.
    func request(for variation: Variation, with model: InstalledImageModel) -> ImageRequest {
        var settings = AppState.shared.settings.images
        if let seed = variation.seed { settings.seed = seed }
        if variation.setting == .guidance, let value = variation.value { settings.guidance = value }
        let shape = lockedShape(for: model) ?? settings.shape
        var request = ImageRequest(prompt: variation.prompt, settings: settings, recipe: model.recipe, size: shape.size(for: model.spec),
                                   addOns: uses(for: model))
        request.basis = basis(for: model)
        request.pose = pose(for: model)
        if let value = variation.value {
            switch variation.setting {
            case .firmness: request.basis?.firmness = value
            case .change: request.basis?.change = value
            case .pose: request.pose?.strength = value
            case .seed, .finish, .guidance, nil: break
            }
        }
        request.setClip(seconds: settings.clipSeconds, family: model.spec.family)
        return request
    }

    /// How long a picture should take, when one has been made on this Mac with this model or one of its family.
    func expectedSeconds(_ request: ImageRequest, with model: InstalledImageModel) -> Double? {
        timings.expectedSeconds(modelPath: model.id, spec: model.spec, request: request)
    }

    /// The pictures of a run that have yet to be begun, and the ones it has made, by their place in it.
    @ObservationIgnored private var planned: [Planned] = []
    @ObservationIgnored private var made: [Int: UUID] = [:]

    /// Makes the pictures a prompt asks for in the Images window, one after another, as soon as one that is being made for a
    /// workflow is finished. It is one picture unless several were asked for at once, or the picture is edited first.
    func generate(_ prompt: String) {
        let app = AppState.shared
        guard takesPrompt, let model = app.selectedImageModel, !lacksStartingPicture(model), missingHelpers(for: model).isEmpty else { return }
        let plan = plan(prompt, for: model)
        guard let first = plan.first, plan.allSatisfy({ !$0.request.prompt.isEmpty }) else { return }
        lastError = nil
        let shownBefore = selectedPictureID
        selectedPictureID = nil
        let startedFrom = startingPoint?.pictureID
        planned = Array(plan.dropFirst())
        made = [:]
        func part(_ place: Int, _ note: String?) -> Part? { plan.count > 1 ? Part(place: place, count: plan.count, note: note) : nil }
        func whenDone(_ result: Result<GeneratedImage, Error>, place: Int) {
            switch result {
            case .success(let picture):
                made[place] = picture.id
                if !planned.isEmpty {
                    var next = planned.removeFirst()
                    if let from = next.startsFromPlace, let id = made[from] {
                        next.request.basis?.pictureID = id
                    }
                    start(next.request, with: next.model, part: part(place + 1, next.note)) { whenDone($0, place: place + 1) }
                    // The picture it starts from is shown until the first rough view of the new one.
                    if let from = next.startsFromPlace, let id = made[from], let source = pictures.first(where: { $0.id == id }) {
                        job?.preview = try? Data(contentsOf: source.fileURL)
                    }
                    return
                }
                selectedPictureID = picture.id
                // Not when another starting point was chosen while this one was being made, and not after a batch, whose
                // pictures all start from the same one.
                let isOnePicture = plan.count == 1 || (plan.count == 2 && plan[1].startsFromPlace != nil)
                if isOnePicture, continuesFromNewest, startingPoint != nil, startingPoint?.pictureID == startedFrom { startingPoint?.pictureID = picture.id }
            case .failure(let error):
                let left = planned.count
                planned = []
                if Self.isStop(error) {
                    lastError = nil
                } else {
                    lastError = plan.count > 1 ? "Picture \(place) of \(plan.count) was not made\(left > 0 ? ", and the \(left) after it were not begun" : ""): \(reason(for: error))"
                        : reason(for: error)
                }
                // Go back to the last picture that was made, or else to the one that was showing.
                if selectedPictureID == nil {
                    let last = (1..<place).reversed().compactMap { made[$0] }.first { id in pictures.contains { $0.id == id } }
                    selectedPictureID = last ?? (pictures.contains { $0.id == shownBefore } ? shownBefore : pictures.first?.id)
                }
            }
        }
        guard job != nil else {
            start(first.request, with: first.model, part: part(1, first.note)) { whenDone($0, place: 1) }
            return
        }
        nextJob = newJob(first.request, with: first.model, part: part(1, first.note))
        nextTask = Task {
            do {
                while job != nil { try await app.wait(for: NoRoom(user: .workflow), as: .picture) }
                try Task.checkCancellation()
                nextJob = nil
                start(first.request, with: first.model, part: part(1, first.note)) { whenDone($0, place: 1) }
            } catch {
                nextJob = nil
                whenDone(.failure(error), place: 1)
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
    private func start(_ request: ImageRequest, with model: InstalledImageModel, for workflow: String? = nil, part: Part? = nil,
                       whenDone: @escaping (Result<GeneratedImage, Error>) -> Void) -> Task<GeneratedImage, Error> {
        idleTask?.cancel()
        job = newJob(request, with: model, for: workflow, part: part)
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

    private func newJob(_ request: ImageRequest, with model: InstalledImageModel, for workflow: String? = nil, part: Part? = nil) -> Job {
        Job(request: request, modelName: model.name, workflowName: workflow, memoryBytes: (try? bytesNeeded(for: request, with: model)) ?? 0, part: part)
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
        if let described = request.pose?.described {
            guard let png = described.png(width: request.width, height: request.height) else { throw EngineError("The pose could not be drawn.") }
            posePNG = png
        } else if let pose = request.pose {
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
        // The pictures that were to come after it are not begun.
        planned = []
        if nextJob != nil { nextTask?.cancel() } else { task?.cancel() }
    }

    static func isStop(_ error: Error) -> Bool {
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

    /// Puts a picture's prompt and settings back, to make it again or change it a little. Without `fillsDraft` the prompt
    /// being written in the window is left alone, for a place that keeps a prompt of its own, as the page for a phone does.
    func reuseSettings(of picture: GeneratedImage, fillsDraft: Bool = true) {
        // A picture that was added has none.
        guard !picture.isAdded else { return }
        let app = AppState.shared
        if fillsDraft { draft = picture.request.prompt }
        app.settings.images.negativePrompt = picture.request.negativePrompt
        app.settings.images.steps = picture.request.steps
        app.settings.images.guidance = picture.request.shownGuidance
        app.settings.images.seed = picture.request.seed
        if let seconds = picture.request.clipSeconds {
            app.settings.images.clipSeconds = ClipLength.choices.min { abs(Double($0) - seconds) < abs(Double($1) - seconds) } ?? ClipLength.usual
        }
        // The picture it started from, when it started from one that is still here.
        startingPoint = picture.request.basis.flatMap { basis in pictures.contains { $0.id == basis.pictureID } ? basis : nil }
        if let pose = picture.request.pose, pose.described != nil {
            poseGuide = pose
            poseSketch = nil
            poseSketchPNG = nil
            poseSketchID = nil
        } else if let pose = picture.request.pose, let from = pictures.first(where: { $0.id == pose.pictureID }) {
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
