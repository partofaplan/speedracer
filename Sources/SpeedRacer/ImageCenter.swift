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
        } catch {
            AppState.shared.presentError("Could not delete \(model.name)", error.localizedDescription)
        }
        AppState.shared.refreshLibrary()
    }

    // MARK: Making a picture

    var isWorking: Bool { job != nil }

    var canGenerate: Bool {
        job == nil && engineBinary != nil && AppState.shared.selectedImageModel?.isReady == true
    }

    /// The picture that the current settings would ask a model for.
    func request(prompt: String, for model: InstalledImageModel) -> ImageRequest {
        let settings = AppState.shared.settings.images
        return ImageRequest(prompt: prompt, settings: settings, recipe: model.recipe, size: settings.shape.size(for: model.spec))
    }

    /// How long a picture should take, when one has been made on this Mac with this model or one of its family.
    func expectedSeconds(_ request: ImageRequest, with model: InstalledImageModel) -> Double? {
        timings.expectedSeconds(modelPath: model.id, spec: model.spec, request: request)
    }

    func generate(_ prompt: String) {
        let app = AppState.shared
        guard job == nil, let model = app.selectedImageModel, let binary = engineBinary else { return }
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
                let wasLoaded = try await load(model, binary: binary, megapixels: request.megapixels)
                guard let endpoint = engine.endpoint else { throw EngineError("\(model.name) could not be loaded.") }
                for try await event in ImageClient.generate(endpoint: endpoint, request: request) {
                    switch event {
                    case .progress(let progress): job?.progress = progress
                    case .preview(let data): job?.preview = data
                    case .finished(let result):
                        let picture = GeneratedImage(request: request, modelName: model.name, modelPath: model.id, seconds: result.seconds)
                        try ImageStore.save(picture, png: result.png)
                        pictures.insert(picture, at: 0)
                        selectedPictureID = picture.id
                        timings.record(modelPath: model.id, family: model.spec.family, request: request, result: result, wasAlreadyLoaded: wasLoaded)
                        JSONFile.save(timings, to: AppPaths.imageTimings)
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
    private func load(_ model: InstalledImageModel, binary: EngineBinary, megapixels: Double) async throws -> Bool {
        loadedMegapixels = megapixels
        if case .ready(let path) = engine.state, path == model.id { return true }
        // Looked at again here, in case a part was removed since the list was last read.
        let missing = model.spec.family.companions.filter { !$0.isOnDisk }
        guard missing.isEmpty else {
            throw EngineError("\(model.name) needs \(missing.count == 1 ? "a shared part that is" : "\(missing.count) shared parts that are") not on this Mac "
                + "(\(ByteFormat.gigabytes(missing.reduce(0) { $0 + $1.bytes }))). Get \(missing.count == 1 ? "it" : "them") in the Image Models window.")
        }
        try await makeRoom(for: model, megapixels: megapixels)
        try await engine.startImageServer(binary: binary, files: model.files)
        return false
    }

    // MARK: Sharing memory with the other engines

    /// Memory the loaded image model holds, or zero when none is loaded.
    private var heldBytes: Int64 {
        guard let path = engine.loadedModelPath, let model = installed.first(where: { $0.id == path }) else { return 0 }
        return estimator.estimate(model.spec, megapixels: loadedMegapixels).memoryBytes
    }

    /// Unloads idle chat and automation models when the picture's model would not fit beside them.
    ///
    /// A chat model comes back by itself with the next message. Nothing that is in the middle of
    /// an answer or a job is interrupted: the picture waits for another try instead.
    private func makeRoom(for model: InstalledImageModel, megapixels: Double) async throws {
        let app = AppState.shared
        let need = estimator.estimate(model.spec, megapixels: megapixels)
        guard need.fits else {
            throw EngineError("\(model.name) is too large for this Mac at this picture size: it needs about "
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
        if let model = installed.first(where: { $0.id == picture.modelPath }) {
            app.settings.images.selectedModelPath = model.id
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
