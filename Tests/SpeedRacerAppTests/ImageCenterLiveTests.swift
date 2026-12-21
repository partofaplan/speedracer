import AppKit
import Foundation
import Testing
@testable import SpeedRacer
import SpeedRacerCore

/// The image center against the real image engine: install, load, draw, stop, unload.
///
/// Runs only when asked, since it downloads the engine and needs a model:
/// `SPEEDRACER_HOME=/some/empty/folder SPEEDRACER_IMAGE_MODEL=/path/to/model.gguf scripts/test.sh --filter ImageCenterLive`.
/// Set `SPEEDRACER_IMAGE_ENGINE` to an `sd-server` to use that instead of downloading one.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil
    && ProcessInfo.processInfo.environment["SPEEDRACER_IMAGE_MODEL"] != nil), .serialized)
struct ImageCenterLiveTests {
    private func wait(upTo seconds: Double, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
    }

    /// Downloads a real model, well over a gigabyte, so it needs asking for by itself: add `SPEEDRACER_IMAGE_DOWNLOAD=1`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_IMAGE_DOWNLOAD"] != nil))
    func downloadsAModelFromTheHub() async throws {
        let state = AppState.shared
        let hub = try #require(state.settings.repositories.first { $0.kind == .huggingFace })
        let listed = RepoModel(id: "second-state/stable-diffusion-v1-5-GGUF", repositoryID: hub.id,
                               name: "stable-diffusion-v1-5-GGUF", author: "second-state")
        let detail = try await HuggingFaceRepository(config: hub).imageDetail(of: listed)
        let variant = try #require(detail.variants.first)
        #expect(variant.spec.family == .sd1)
        #expect(state.installedImageModel(for: variant, of: listed) == nil)

        state.download(variant, of: listed)
        #expect(state.downloads[variant.id]?.status == .downloading)
        try await wait(upTo: 1800) { state.downloads[variant.id]?.status != .downloading }
        #expect(state.downloads[variant.id] == nil, "download ended as \(String(describing: state.downloads[variant.id]))")

        let installed = try #require(state.installedImageModel(for: variant, of: listed))
        #expect(installed.name == variant.label)
        #expect(installed.source == hub.name)
        #expect(installed.isManaged)
        #expect(installed.spec.bytes == variant.bytes)
        #expect(installed.spec.family == .sd1)
        #expect(installed.url.path.hasPrefix(AppPaths.imageModels.path))
        // The only image model is chosen without asking, and it is not offered for chat.
        #expect(state.selectedImageModel == installed)
        #expect(!state.installed.contains { $0.url == installed.url })
        // Nothing is left in the staging folder.
        let staged = (try? FileManager.default.contentsOfDirectory(atPath: DownloadJob.stagingRoot.path)) ?? []
        #expect(staged.isEmpty)

        await state.images.delete(installed)
        #expect(state.installedImageModel(for: variant, of: listed) == nil)
        #expect(!FileManager.default.fileExists(atPath: installed.url.deletingLastPathComponent().path))
    }

    @Test func makesAPictureFromInstallToUnload() async throws {
        let environment = ProcessInfo.processInfo.environment
        let state = AppState.shared
        let center = state.images
        defer { center.shutDown() }

        // The engine: the app's own install, unless one was named.
        if let custom = environment["SPEEDRACER_IMAGE_ENGINE"] {
            state.settings.images.customEnginePath = custom
            center.refreshEngineBinary(customPath: custom)
            #expect(center.engineBinary?.origin == .custom)
        } else {
            await center.installEngine()
            #expect(center.engineInstall == .idle, "install ended as \(center.engineInstall)")
            let binary = try #require(center.engineBinary)
            #expect(binary.origin == .managed)
            #expect(binary.version?.isEmpty == false)
            #expect(FileManager.default.isExecutableFile(atPath: binary.url.path))
            // Asking again finds nothing newer.
            await center.installEngine()
            #expect(center.engineInstall == .upToDate)
        }

        // The model: a copy-on-write clone in the app's folder, as if it had been put there by hand.
        let source = URL(fileURLWithPath: try #require(environment["SPEEDRACER_IMAGE_MODEL"]))
        let folder = AppPaths.imageModels.appendingPathComponent("By Hand", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(source.lastPathComponent)
        if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.copyItem(at: source, to: target) }
        state.refreshLibrary()
        let model = try #require(center.installed.first { $0.url.lastPathComponent == source.lastPathComponent })
        center.select(model)
        #expect(state.selectedImageModel == model)
        #expect(center.canGenerate)
        // It is not offered as a chat model.
        #expect(!state.installed.contains { $0.url.lastPathComponent == source.lastPathComponent })

        // A picture.
        state.settings.images.shape = .landscape
        state.settings.images.steps = 8
        state.settings.images.seed = 11
        let expected = center.request(prompt: "", for: model)
        #expect(center.expectedSeconds(expected, with: model) == nil)
        center.generate("  a red fox in fresh snow, morning light  ")
        #expect(center.isWorking)
        var sawPreview = false, sawDrawing = false
        try await wait(upTo: 240) {
            if center.job?.preview != nil { sawPreview = true }
            if case .drawing = center.job?.progress.stage { sawDrawing = true }
            return !center.isWorking
        }
        #expect(center.lastError == nil)
        let picture = try #require(center.pictures.first)
        #expect(center.selectedPictureID == picture.id)
        #expect(picture.request.prompt == "a red fox in fresh snow, morning light")
        #expect(picture.request.seed == 11)
        #expect(picture.request.steps == 8)
        #expect(sawDrawing)
        #expect(sawPreview)
        let image = try #require(NSBitmapImageRep(data: try Data(contentsOf: picture.fileURL)))
        #expect(image.pixelsWide == expected.width)
        #expect(image.pixelsHigh == expected.height)
        #expect(center.thumbnail(for: picture) != nil)
        #expect(center.engine.loadedModelPath == model.id)
        #expect(center.expectedSeconds(expected, with: model) != nil)

        // The same seed and settings give the same picture.
        center.generate("a red fox in fresh snow, morning light")
        try await wait(upTo: 240) { !center.isWorking }
        #expect(center.lastError == nil)
        #expect(center.pictures.count == 2)
        let again = try #require(center.pictures.first)
        #expect(try Data(contentsOf: again.fileURL) == Data(contentsOf: picture.fileURL))

        // Stopping part-way leaves no picture and no error, and the engine ready for the next.
        state.settings.images.steps = 30
        center.generate("a lighthouse at dusk")
        try await wait(upTo: 120) {
            if case .drawing(let step, _) = center.job?.progress.stage { return step >= 3 }
            return !center.isWorking
        }
        #expect(center.isWorking)
        center.cancel()
        try await wait(upTo: 30) { !center.isWorking }
        #expect(!center.isWorking)
        #expect(center.lastError == nil)
        #expect(center.pictures.count == 2)
        #expect(center.selectedPictureID == again.id)
        #expect(center.engine.loadedModelPath == model.id)

        // Reusing a picture puts its settings back.
        state.settings.images.seed = nil
        state.settings.images.shape = .square
        center.reuseSettings(of: picture)
        #expect(center.draft == picture.request.prompt)
        #expect(state.settings.images.seed == 11)
        #expect(state.settings.images.steps == 8)
        #expect(state.settings.images.shape == .landscape)

        // Another engine that needs the room gets it; one that does not leaves the image model alone.
        let budget = state.hardware.modelBudgetBytes
        #expect(await center.giveWay(toBytes: 1_000_000_000, budget: budget) == nil)
        #expect(center.engine.loadedModelPath == model.id)
        #expect(await center.giveWay(toBytes: budget, budget: budget) == nil)
        #expect(center.engine.loadedModelPath == nil)

        // Deleting a picture removes its file; deleting the model removes it from the library.
        center.delete(again)
        #expect(center.pictures.count == 1)
        #expect(!FileManager.default.fileExists(atPath: again.fileURL.path))
        await center.delete(model)
        #expect(center.installed.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(state.selectedImageModel == nil)
    }
}

/// A model that comes in parts, from the real hub through the real engine: download with its shared
/// parts, lose a part and fetch it again, draw, delete.
///
/// Downloads about 5 GB, so it runs only when asked:
/// `SPEEDRACER_HOME=/some/empty/folder SPEEDRACER_IMAGE_PARTS=1 scripts/test.sh --filter ImagePartsLive`.
/// Set `SPEEDRACER_IMAGE_ENGINE` to an `sd-server` to use that instead of downloading one.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil
    && ProcessInfo.processInfo.environment["SPEEDRACER_IMAGE_PARTS"] != nil), .serialized)
struct ImagePartsLiveTests {
    private func wait(upTo seconds: Double, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
    }

    @Test func downloadsAModelWithItsPartsAndDrawsWithIt() async throws {
        let environment = ProcessInfo.processInfo.environment
        let state = AppState.shared
        let center = state.images
        defer { center.shutDown() }

        if let custom = environment["SPEEDRACER_IMAGE_ENGINE"] {
            state.settings.images.customEnginePath = custom
            center.refreshEngineBinary(customPath: custom)
        } else {
            await center.installEngine()
        }
        #expect(center.engineBinary != nil)

        // The smallest file of a small family, found the way the Image Models window finds it.
        let hub = try #require(state.settings.repositories.first { $0.kind == .huggingFace })
        let listed = RepoModel(id: "leejet/FLUX.2-klein-4B-GGUF", repositoryID: hub.id, name: "FLUX.2-klein-4B-GGUF", author: "leejet")
        let detail = try await HuggingFaceRepository(config: hub).imageDetail(of: listed)
        let variant = try #require(detail.variants.first)
        #expect(variant.spec.family == .flux2Klein4B)
        #expect(variant.spec.isFewStep)
        #expect(variant.missingParts.count == 2)
        #expect(center.estimator.estimate(variant.spec).weightBytes == variant.bytes + ImageFamily.flux2Klein4B.companionBytes)

        // One download brings the file and both parts, each to its own place.
        state.download(variant, of: listed)
        #expect(state.downloads[variant.id]?.total == variant.bytes + ImageFamily.flux2Klein4B.companionBytes)
        try await wait(upTo: 3600) { state.downloads[variant.id]?.status != .downloading }
        #expect(state.downloads[variant.id] == nil, "download ended as \(String(describing: state.downloads[variant.id]))")
        var model = try #require(state.installedImageModel(for: variant, of: listed))
        #expect(model.isReady)
        #expect(model.spec.family == .flux2Klein4B)
        #expect(ImageFamily.flux2Klein4B.companions.allSatisfy { $0.isOnDisk })
        #expect(center.sharedParts.count == 2)
        #expect(variant.missingParts.isEmpty)
        // The parts are neither image models nor chat models to pick.
        #expect(center.installed.count == 1)
        #expect(!state.installed.contains { $0.url.path.hasPrefix(AppPaths.imageModels.path) })
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: DownloadJob.stagingRoot.path)) ?? []).isEmpty)
        #expect(state.selectedImageModel == model)
        #expect(center.canGenerate)

        // A part that goes missing is noticed, said plainly, and can be fetched alone.
        let decoder = try #require(ImageFamily.flux2Klein4B.companions.first { $0.role == .vae })
        try FileManager.default.removeItem(at: decoder.localURL)
        center.generate("a paper boat")
        try await wait(upTo: 30) { !center.isWorking }
        #expect(center.lastError?.contains("not on this Mac") == true)
        #expect(center.pictures.isEmpty)
        state.refreshLibrary()
        model = try #require(center.installed.first)
        #expect(!model.isReady)
        #expect(model.missingParts == [decoder])
        #expect(!center.canGenerate)
        state.downloadParts(for: model)
        let partsID = AppState.partsDownloadID(model)
        #expect(state.downloads[partsID]?.total == decoder.bytes)
        try await wait(upTo: 1800) { state.downloads[partsID]?.status != .downloading }
        #expect(state.downloads[partsID] == nil, "parts download ended as \(String(describing: state.downloads[partsID]))")
        model = try #require(center.installed.first)
        #expect(model.isReady)
        #expect(center.canGenerate)

        // A picture. Guidance and a list of things to avoid, left over from another model, are not sent to this one.
        state.settings.images.guidance = 7
        state.settings.images.negativePrompt = "fog"
        state.settings.images.seed = 5
        center.lastError = nil
        center.generate("a paper boat on a puddle reflecting city lights at night, macro photo")
        var sawPreview = false, sawDrawing = false
        try await wait(upTo: 600) {
            if center.job?.preview != nil { sawPreview = true }
            if case .drawing = center.job?.progress.stage { sawDrawing = true }
            return !center.isWorking
        }
        #expect(center.lastError == nil)
        let picture = try #require(center.pictures.first)
        #expect(picture.request.steps == 4)
        #expect(picture.request.guidance == 1)
        #expect(picture.request.negativePrompt.isEmpty)
        #expect(sawDrawing)
        #expect(sawPreview)
        let image = try #require(NSBitmapImageRep(data: try Data(contentsOf: picture.fileURL)))
        #expect(image.pixelsWide == 1024 && image.pixelsHigh == 1024)
        #expect(center.engine.loadedModelPath == model.id)
        if let copy = environment["SPEEDRACER_IMAGE_COPY"] {
            try? FileManager.default.copyItem(at: picture.fileURL, to: URL(fileURLWithPath: copy))
        }

        // Deleting the only model that uses the parts takes them with it.
        await center.delete(model)
        #expect(center.installed.isEmpty)
        #expect(center.engine.loadedModelPath == nil)
        #expect(!ImageFamily.flux2Klein4B.companions.contains { $0.isOnDisk })
        #expect(!FileManager.default.fileExists(atPath: AppPaths.imageParts.path))
        #expect(center.sharedParts.isEmpty)
    }
}
