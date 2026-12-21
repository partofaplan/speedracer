import AppKit
import Foundation
import ImageIO
import Observation
import SpeedRacerCore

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
    }

    let engine = EngineServer(name: ImageCenter.engineName, settingsTab: "Images")
    static let engineName = "image-engine"

    /// Image models the engine can load. Set by `AppState.refreshLibrary`.
    var installed: [InstalledImageModel] = []
    /// Newest first.
    private(set) var pictures: [GeneratedImage]
    var selectedPictureID: UUID?
    private(set) var job: Job?
    /// Why the last picture was not made.
    var lastError: String?
    /// The prompt being written. Kept here so an earlier picture's prompt can be put back.
    var draft = ""
    var engineBinary: EngineBinary?
    var engineInstall: EngineInstallState = .idle
    private(set) var timings: ImageTimings

    @ObservationIgnored private var task: Task<Void, Never>?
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
        task?.cancel()
        engine.stopImmediately()
    }

    // MARK: Engine

    func refreshEngineBinary(customPath: String) {
        engineBinary = EngineInstaller.locate(customPath: customPath, project: .image)
    }

    /// Downloads the current stable-diffusion.cpp build and makes it the image engine.
    func installEngine() async {
        guard !engineInstall.isBusy else { return }
        engineInstall = .checking
        do {
            let release = try await EngineInstaller.latestRelease(of: .image)
            if let current = engineBinary, current.origin == .managed, current.version == release.version {
                engineInstall = .upToDate
                return
            }
            engineInstall = .downloading(0)
            if engineBinary?.origin == .managed, job == nil { await engine.stop() }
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
        guard job == nil else { return }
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

    /// The starting point as a model can use it: a model that cannot keep a person and scene draws over the picture instead.
    func basis(for model: InstalledImageModel) -> ImageBasis? {
        guard let point = startingPoint, startingPicture != nil else { return nil }
        return point.resolved(for: model.spec.family)
    }

    /// The shape the next picture has to be: a picture drawn over another keeps that one's proportions.
    func lockedShape(for model: InstalledImageModel) -> ImageShape? {
        guard basis(for: model)?.use == .redraw, let source = startingPicture else { return nil }
        return ImageShape.nearest(toWidth: source.request.width, height: source.request.height)
    }

    /// Models on this Mac that can keep a picture's person and scene, for offering one when the chosen model cannot.
    var modelsThatKeep: [InstalledImageModel] {
        installed.filter { $0.spec.family.keepsPersonAndScene && $0.isReady }
    }

    // MARK: Making a picture

    var isWorking: Bool { job != nil }

    var canGenerate: Bool {
        guard job == nil, engineBinary != nil, let model = AppState.shared.selectedImageModel, model.isReady else { return false }
        return !lacksStartingPicture(model)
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
        return request
    }

    /// How long a picture should take, when one has been made on this Mac with this model or one of its family.
    func expectedSeconds(_ request: ImageRequest, with model: InstalledImageModel) -> Double? {
        timings.expectedSeconds(modelPath: model.id, spec: model.spec, request: request)
    }

    func generate(_ prompt: String) {
        let app = AppState.shared
        guard job == nil, let model = app.selectedImageModel, let binary = engineBinary, !lacksStartingPicture(model) else { return }
        let request = request(prompt: prompt, for: model)
        guard !request.prompt.isEmpty else { return }
        lastError = nil
        idleTask?.cancel()
        job = Job(request: request, modelName: model.name)
        let shownBefore = selectedPictureID
        selectedPictureID = nil

        task = Task {
            defer {
                job = nil
                task = nil
                // Stopped or failed: go back to the picture that was showing.
                if selectedPictureID == nil {
                    selectedPictureID = pictures.contains { $0.id == shownBefore } ? shownBefore : pictures.first?.id
                }
                scheduleIdleUnload()
            }
            do {
                // Looked at again here, in case an add-on was removed in Finder since the list was last read.
                if let gone = request.addOns.first(where: { !FileManager.default.fileExists(atPath: AppPaths.imageAddOns.appendingPathComponent($0.path).path) }) {
                    throw EngineError("The add-on “\(gone.name)” is no longer on this Mac. Turn it off under Add-ons, or download it again.")
                }
                var basisPNG: Data?
                var megapixels = request.megapixels
                if let basis = request.basis {
                    guard let source = pictures.first(where: { $0.id == basis.pictureID }), let data = try? Data(contentsOf: source.fileURL) else {
                        throw EngineError("The picture to start from is no longer in the gallery. Choose another, or clear the starting point.")
                    }
                    switch basis.use {
                    case .keep:
                        basisPNG = data
                        // The model holds the picture it is shown beside the one it draws.
                        megapixels += source.request.megapixels
                    case .redraw:
                        basisPNG = ImageBasisPicture.fitted(data, width: request.width, height: request.height)
                    }
                    guard basisPNG != nil else { throw EngineError("The picture to start from could not be read.") }
                }
                let wasLoaded = try await load(model, binary: binary, megapixels: megapixels, addOnBytes: addOnBytes(request.addOns))
                guard let endpoint = engine.endpoint else { throw EngineError("\(model.name) could not be loaded.") }
                for try await event in ImageClient.generate(endpoint: endpoint, request: request, basisPNG: basisPNG) {
                    switch event {
                    case .progress(let progress): job?.progress = progress
                    case .preview(let data): job?.preview = data
                    case .finished(let result):
                        let picture = GeneratedImage(request: request, modelName: model.name, modelPath: model.id, seconds: result.seconds)
                        try ImageStore.save(picture, png: result.png)
                        pictures.insert(picture, at: 0)
                        selectedPictureID = picture.id
                        if continuesFromNewest, startingPoint != nil { startingPoint?.pictureID = picture.id }
                        // A picture with add-ons takes a little longer, so it is not what the next plain one is timed by.
                        // Nor is one drawn over another, which skips a number of steps the engine does not report exactly.
                        if request.addOns.isEmpty, request.basis?.use != .redraw {
                            timings.record(modelPath: model.id, family: model.spec.family, request: request, result: result, wasAlreadyLoaded: wasLoaded)
                            JSONFile.save(timings, to: AppPaths.imageTimings)
                        }
                    }
                }
            } catch {
                let stopped = error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
                if !stopped {
                    // When the engine itself went down, its own account of why is the useful one.
                    if case .failed(let message) = engine.state { lastError = message } else { lastError = Self.friendly(error) }
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    private static func friendly(_ error: Error) -> String {
        if let code = (error as? URLError)?.code, code == .cannotConnectToHost || code == .networkConnectionLost {
            return "The image engine stopped responding. Try again to restart it."
        }
        return error.localizedDescription
    }

    /// Makes sure the model is the one loaded. Returns whether it already was.
    private func load(_ model: InstalledImageModel, binary: EngineBinary, megapixels: Double, addOnBytes: Int64) async throws -> Bool {
        // Add-ons are read when a picture asks for them, so a loaded model may need more room than it did. Asked again each time.
        if case .ready(let path) = engine.state, path == model.id {
            if addOnBytes > loadedAddOnBytes { try await makeRoom(for: model, megapixels: megapixels, addOnBytes: addOnBytes) }
            loadedMegapixels = megapixels
            loadedAddOnBytes = max(loadedAddOnBytes, addOnBytes)
            return true
        }
        loadedMegapixels = megapixels
        loadedAddOnBytes = addOnBytes
        // Looked at again here, in case a part was removed since the list was last read.
        let missing = model.spec.family.companions.filter { !$0.isOnDisk }
        guard missing.isEmpty else {
            throw EngineError("\(model.name) needs \(missing.count == 1 ? "a shared part that is" : "\(missing.count) shared parts that are") not on this Mac "
                + "(\(ByteFormat.gigabytes(missing.reduce(0) { $0 + $1.bytes }))). Get \(missing.count == 1 ? "it" : "them") in the Image Models window.")
        }
        try await makeRoom(for: model, megapixels: megapixels, addOnBytes: addOnBytes)
        try await engine.startImageServer(binary: binary, files: model.files)
        return false
    }

    // MARK: Sharing memory with the other engines

    /// Memory the loaded image model holds, or zero when none is loaded.
    private var heldBytes: Int64 {
        guard let path = engine.loadedModelPath, let model = installed.first(where: { $0.id == path }) else { return 0 }
        return estimator.estimate(model.spec, megapixels: loadedMegapixels, addOnBytes: loadedAddOnBytes).memoryBytes
    }

    /// Unloads idle chat and automation models when the picture's model would not fit beside them.
    ///
    /// A chat model comes back by itself with the next message. Nothing that is in the middle of
    /// an answer or a job is interrupted: the picture waits for another try instead.
    private func makeRoom(for model: InstalledImageModel, megapixels: Double, addOnBytes: Int64 = 0) async throws {
        let app = AppState.shared
        let need = estimator.estimate(model.spec, megapixels: megapixels, addOnBytes: addOnBytes)
        guard need.fits else {
            throw EngineError("\(model.name) is too large for this Mac at this picture size\(addOnBytes > 0 ? " with these add-ons" : ""): it needs about "
                + "\(ByteFormat.gigabytes(need.memoryBytes)) and about \(ByteFormat.gigabytes(need.budgetBytes, decimals: 0)) is available to a model.")
        }
        func chatBytes() -> Int64 {
            guard let path = app.engine.loadedModelPath, let chat = app.installed.first(where: { $0.id == path }) else { return 0 }
            return app.estimate(chat.spec).memoryBytes
        }
        func automationBytes() -> Int64 {
            guard let path = app.automations.engine.loadedModelPath, let held = app.installed.first(where: { $0.id == path }) else { return 0 }
            return app.estimator.estimate(held.spec, requestedContext: AutomationCenter.contextSize).memoryBytes
        }
        func fits() -> Bool { need.memoryBytes + chatBytes() + automationBytes() <= need.budgetBytes }

        if fits() { return }
        if app.automations.working != nil {
            throw EngineError("An automation is running, and there is not enough memory for its model and \(model.name) together. Try again when it has finished.")
        }
        if app.automations.engine.loadedModelPath != nil { await app.automations.engine.stop() }
        if fits() { return }
        if app.generatingConversationID != nil {
            throw EngineError("A chat answer is being written, and there is not enough memory for the chat model and \(model.name) together. Try again when it has finished.")
        }
        await app.engine.stop()
    }

    /// Called before another engine loads a model that needs `bytes`. Unloads the image model when
    /// the two would not fit together, or says why it cannot.
    func giveWay(toBytes bytes: Int64, budget: Int64) async -> String? {
        let held = heldBytes
        guard held > 0, bytes + held > budget else { return nil }
        if job != nil {
            return "A picture is being made, and there is not enough memory for both models at once. Try again when it is done."
        }
        idleTask?.cancel()
        await engine.stop()
        return nil
    }

    /// Frees the memory the image model holds once no picture has been asked for in a while.
    private func scheduleIdleUnload() {
        idleTask?.cancel()
        let minutes = AppState.shared.settings.images.idleMinutes
        guard minutes > 0 else { return }
        idleTask = Task {
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled, job == nil else { return }
            if engine.loadedModelPath != nil { await engine.stop() }
        }
    }

    // MARK: Pictures

    var selectedPicture: GeneratedImage? {
        pictures.first { $0.id == selectedPictureID }
    }

    func delete(_ picture: GeneratedImage) {
        let index = pictures.firstIndex { $0.id == picture.id }
        pictures.removeAll { $0.id == picture.id }
        ImageStore.delete(picture.id)
        thumbnails.removeObject(forKey: picture.id.uuidString as NSString)
        if startingPoint?.pictureID == picture.id { startingPoint = nil }
        if selectedPictureID == picture.id {
            // Stay where the deleted picture was, so deleting several in a row does not jump about.
            selectedPictureID = index.flatMap { pictures.indices.contains($0) ? pictures[$0].id : pictures.last?.id }
        }
    }

    /// Puts a picture's prompt and settings back, to make it again or change it a little.
    func reuseSettings(of picture: GeneratedImage) {
        let app = AppState.shared
        draft = picture.request.prompt
        app.settings.images.negativePrompt = picture.request.negativePrompt
        app.settings.images.steps = picture.request.steps
        app.settings.images.guidance = picture.request.shownGuidance
        app.settings.images.seed = picture.request.seed
        // The picture it started from, when it started from one that is still here.
        startingPoint = picture.request.basis.flatMap { basis in pictures.contains { $0.id == basis.pictureID } ? basis : nil }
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

    /// For tests and previews: adds a picture that was made elsewhere.
    func add(_ picture: GeneratedImage, png: Data) throws {
        try ImageStore.save(picture, png: png)
        pictures.insert(picture, at: 0)
        selectedPictureID = picture.id
    }
}
