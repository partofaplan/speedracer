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
        #expect(try await state.hasRoom(for: 1_000_000_000, in: .jobs, as: .automation, unloading: [.image]))
        #expect(center.engine.loadedModelPath == model.id)
        #expect(try await state.hasRoom(for: budget, in: .jobs, as: .automation, unloading: [.image]) == false)
        #expect(center.engine.loadedModelPath == nil)
        #expect(try await state.hasRoom(for: budget, in: .jobs, as: .automation, unloading: [.image]))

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

/// An add-on, from the real hub through the real engine: find the files made for a model's family,
/// download one, draw with it on and off, delete it.
///
/// Needs a model the add-on fits and downloads the add-on itself, so it runs only when asked:
/// `SPEEDRACER_HOME=/some/empty/folder SPEEDRACER_IMAGE_MODEL=/path/to/model SPEEDRACER_IMAGE_ADDON=owner/repository scripts/test.sh --filter ImageAddOnLive`.
/// Set `SPEEDRACER_IMAGE_ENGINE` to an `sd-server` to use that instead of downloading one.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil
    && ProcessInfo.processInfo.environment["SPEEDRACER_IMAGE_MODEL"] != nil
    && ProcessInfo.processInfo.environment["SPEEDRACER_IMAGE_ADDON"] != nil), .serialized)
struct ImageAddOnLiveTests {
    private func wait(upTo seconds: Double, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
    }

    @Test func downloadsAnAddOnAndDrawsWithIt() async throws {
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

        let source = URL(fileURLWithPath: try #require(environment["SPEEDRACER_IMAGE_MODEL"]))
        let folder = AppPaths.imageModels.appendingPathComponent("By Hand", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(source.lastPathComponent)
        if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.copyItem(at: source, to: target) }
        state.refreshLibrary()
        let model = try #require(center.installed.first { $0.url.lastPathComponent == source.lastPathComponent })
        center.select(model)
        #expect(center.canGenerate)
        #expect(center.addOns.isEmpty)

        func draw() async throws -> GeneratedImage {
            let before = center.pictures.count
            center.generate("a lighthouse on a cliff at sunset")
            try await wait(upTo: 600) { !center.isWorking }
            #expect(center.lastError == nil)
            #expect(center.pictures.count == before + 1)
            return try #require(center.pictures.first)
        }

        // A picture with nothing added, to compare with.
        state.settings.images.shape = .square
        state.settings.images.seed = 21
        let plain = try await draw()
        #expect(plain.request.addOns.isEmpty)
        let plainData = try Data(contentsOf: plain.fileURL)
        let expectedBefore = center.expectedSeconds(plain.request, with: model)
        #expect(expectedBefore != nil)

        // The repository, as the Add-ons & Helpers page reads it: only files made for this model's family.
        let hub = try #require(state.settings.repositories.first { $0.kind == .huggingFace })
        let id = try #require(environment["SPEEDRACER_IMAGE_ADDON"])
        let listed = RepoModel(id: id, repositoryID: hub.id, name: String(id.split(separator: "/").last ?? ""), author: id.split(separator: "/").first.map(String.init))
        let detail = try await HuggingFaceRepository(config: hub).addOnDetail(of: listed, for: model.spec.family)
        let variant = try #require(detail.variants.first)
        #expect(variant.contents.fits(model.spec.family, stated: detail.statedFamily))
        #expect(state.installedAddOn(for: variant) == nil)

        // A download lands in the add-ons folder and is turned on for the model it was chosen for.
        state.showAddOns(for: model)
        #expect(state.addOnModel == model)
        state.download(variant, of: listed, detail: detail, for: model)
        #expect(state.downloads[variant.id]?.status == .downloading)
        try await wait(upTo: 1800) { state.downloads[variant.id]?.status != .downloading }
        #expect(state.downloads[variant.id] == nil, "download ended as \(String(describing: state.downloads[variant.id]))")
        let addOn = try #require(state.installedAddOn(for: variant))
        #expect(addOn.url.path.hasPrefix(AppPaths.imageAddOns.path))
        #expect(addOn.bytes == variant.bytes)
        #expect(addOn.source == id)
        #expect(addOn.triggerWords == detail.triggerWords)
        #expect(addOn.fits(model.spec.family))
        #expect(center.addOns(for: model) == [addOn])
        #expect(center.isOn(addOn, for: model))
        #expect(center.uses(for: model).map(\.path) == [addOn.path])
        // It is neither an image model nor a chat model to pick.
        #expect(center.installed.count == 1)
        #expect(!state.installed.contains { $0.url.path.hasPrefix(AppPaths.imageModels.path) })
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: DownloadJob.stagingRoot.path)) ?? []).isEmpty)

        // The same prompt and seed now give a different picture, without the model being loaded again.
        center.setStrength(0.9, of: addOn, for: model)
        let endpoint = try #require(center.engine.endpoint)
        let styled = try await draw()
        #expect(styled.request.addOns == [ImageAddOnUse(path: addOn.path, name: addOn.name, strength: 0.9)])
        let styledData = try Data(contentsOf: styled.fileURL)
        #expect(styledData != plainData)
        #expect(center.engine.endpoint == endpoint)
        #expect(center.engine.loadedModelPath == model.id)
        if let copy = environment["SPEEDRACER_IMAGE_COPY"] {
            let folder = URL(fileURLWithPath: copy, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? plainData.write(to: folder.appendingPathComponent("plain.png"))
            try? styledData.write(to: folder.appendingPathComponent("with-add-on.png"))
        }
        // How long a plain picture takes is not learned from one drawn with an add-on.
        #expect(center.expectedSeconds(plain.request, with: model) == expectedBefore)

        // Off again, the plain picture comes back exactly.
        center.setOn(false, addOn, for: model)
        #expect(center.uses(for: model).isEmpty)
        let back = try await draw()
        #expect(back.request.addOns.isEmpty)
        #expect(try Data(contentsOf: back.fileURL) == plainData)

        // Reusing the styled picture's settings turns its add-on back on, at the strength it had.
        center.reuseSettings(of: styled)
        #expect(center.isOn(addOn, for: model))
        #expect(center.strength(of: addOn, for: model) == 0.9)

        // A file that has gone since the list was read is said plainly, instead of a picture drawn without it.
        let aside = AppPaths.root.appendingPathComponent("aside.safetensors")
        try FileManager.default.moveItem(at: addOn.url, to: aside)
        let count = center.pictures.count
        center.generate("a lighthouse on a cliff at sunset")
        try await wait(upTo: 60) { !center.isWorking }
        #expect(center.pictures.count == count)
        #expect(center.lastError?.contains("no longer on this Mac") == true)
        try FileManager.default.moveItem(at: aside, to: addOn.url)
        center.lastError = nil

        // Deleting it removes the file and its folder and turns it off; the model draws as before.
        center.delete(addOn)
        #expect(center.addOns.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: addOn.url.path))
        #expect(!FileManager.default.fileExists(atPath: addOn.url.deletingLastPathComponent().path))
        #expect(state.settings.images.addOns[model.id] == nil)
        #expect(state.installedAddOn(for: variant) == nil)
        let after = try await draw()
        #expect(try Data(contentsOf: after.fileURL) == plainData)

        await center.delete(model)
        #expect(state.settings.images.addOns[model.id] == nil)
    }
}

/// Starting a picture from an earlier one, through the real engine: keeping its person and scene with a
/// model that can, drawing over it with any model, and making a run of pictures that follow one another.
///
/// Needs a model, and its shared parts in the scratch folder when it is one that comes in parts:
/// `SPEEDRACER_HOME=/some/folder SPEEDRACER_IMAGE_MODEL=/path/to/model SPEEDRACER_IMAGE_START=1 scripts/test.sh --filter ImageStartingPointLive`.
/// Set `SPEEDRACER_IMAGE_ENGINE` to an `sd-server` to use that instead of downloading one, and
/// `SPEEDRACER_IMAGE_COPY` to a folder to keep the pictures in.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil
    && ProcessInfo.processInfo.environment["SPEEDRACER_IMAGE_MODEL"] != nil
    && ProcessInfo.processInfo.environment["SPEEDRACER_IMAGE_START"] != nil), .serialized)
struct ImageStartingPointLiveTests {
    private func wait(upTo seconds: Double, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
    }

    @Test func makesPicturesThatStartFromAnEarlierOne() async throws {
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

        let source = URL(fileURLWithPath: try #require(environment["SPEEDRACER_IMAGE_MODEL"]))
        let folder = AppPaths.imageModels.appendingPathComponent("By Hand", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(source.lastPathComponent)
        if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.copyItem(at: source, to: target) }
        state.refreshLibrary()
        let model = try #require(center.installed.first { $0.url.lastPathComponent == source.lastPathComponent })
        #expect(model.isReady, "the model's shared parts are not in the scratch folder")
        center.select(model)
        #expect(center.canGenerate)
        let keeps = model.spec.family.keepsPersonAndScene

        func draw(_ prompt: String) async throws -> (picture: GeneratedImage, png: Data) {
            let before = center.pictures.count
            center.generate(prompt)
            try await wait(upTo: 900) { !center.isWorking }
            #expect(center.lastError == nil)
            #expect(center.pictures.count == before + 1)
            let picture = try #require(center.pictures.first)
            return (picture, try Data(contentsOf: picture.fileURL))
        }
        func keep(_ data: Data, as name: String) {
            guard let copy = environment["SPEEDRACER_IMAGE_COPY"] else { return }
            let folder = URL(fileURLWithPath: copy, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: folder.appendingPathComponent(name))
        }

        // The picture to start from.
        state.settings.images.shape = .landscape
        state.settings.images.seed = 31
        let base = try await draw("photo of an old fisherman with a white beard and a yellow raincoat standing on a wooden pier, fishing boats behind him, overcast morning")
        #expect(base.picture.request.basis == nil)
        keep(base.png, as: "1-base.png")
        let plainRequest = center.request(prompt: "x", for: model)
        let plainExpected = try #require(center.expectedSeconds(plainRequest, with: model))

        // Chosen as the starting point, it is used the best way the model can.
        #expect(center.basis(for: model) == nil)
        center.startFrom(base.picture)
        #expect(center.startingPicture == base.picture)
        let basis = try #require(center.basis(for: model))
        #expect(basis.pictureID == base.picture.id)
        #expect(basis.use == (keeps ? .keep : .redraw))
        #expect(center.modelsThatKeep.contains(model) == keeps)

        if keeps {
            // The person and scene carry into a new picture, which may be another shape.
            #expect(center.lockedShape(for: model) == nil)
            state.settings.images.shape = .portrait
            let asked = center.request(prompt: "x", for: model)
            #expect((asked.width, asked.height) == ImageShape.portrait.size(for: model.spec))
            // Nothing is said yet about how long this kind of picture takes.
            #expect(center.expectedSeconds(asked, with: model) == nil)
            let kept = try await draw("the same man is now sitting on a crate on the pier mending a fishing net, evening light")
            #expect(kept.picture.request.basis == ImageBasis(pictureID: base.picture.id, use: .keep))
            #expect((kept.picture.request.width, kept.picture.request.height) == ImageShape.portrait.size(for: model.spec))
            #expect(kept.png != base.png)
            keep(kept.png, as: "2-kept.png")
            // It is timed apart: slower than a plain picture, which is still expected to take what it did.
            let keptExpected = try #require(center.expectedSeconds(asked, with: model))
            #expect(keptExpected > plainExpected)
            center.clearStartingPoint()
            state.settings.images.shape = .landscape
            #expect(center.expectedSeconds(center.request(prompt: "x", for: model), with: model) == plainExpected)
            center.startFrom(base.picture)
            center.startingPoint?.use = .redraw
        }

        // Drawn over, the new picture keeps the old one's shape whatever shape is set, and takes fewer steps.
        center.startingPoint?.change = 0.5
        state.settings.images.shape = .tall
        #expect(center.lockedShape(for: model) == .landscape)
        let over = center.request(prompt: "x", for: model)
        #expect(over.basis == ImageBasis(pictureID: base.picture.id, use: .redraw, change: 0.5))
        #expect((over.width, over.height) == (base.picture.request.width, base.picture.request.height))
        let drawnOver = try await draw("oil painting of an old fisherman with a white beard and a yellow raincoat standing on a wooden pier, fishing boats behind him, thick brush strokes")
        #expect(drawnOver.picture.request.basis?.use == .redraw)
        #expect((drawnOver.picture.request.width, drawnOver.picture.request.height) == (base.picture.request.width, base.picture.request.height))
        #expect(drawnOver.png != base.png)
        keep(drawnOver.png, as: "3-drawn-over.png")
        // A picture drawn over another is not what plain ones are timed by.
        center.clearStartingPoint()
        state.settings.images.shape = .landscape
        #expect(center.expectedSeconds(center.request(prompt: "x", for: model), with: model) == plainExpected)

        // A run of pictures: each new one becomes the next starting point.
        center.startFrom(drawnOver.picture)
        center.continuesFromNewest = true
        let next = try await draw("oil painting of an old fisherman with a white beard and a yellow raincoat on a wooden pier at night, lanterns on the boats")
        #expect(next.picture.request.basis?.pictureID == drawnOver.picture.id)
        #expect(center.startingPoint?.pictureID == next.picture.id)
        keep(next.png, as: "4-next.png")
        center.continuesFromNewest = false

        // Putting a picture's settings back brings its starting point with them.
        center.clearStartingPoint()
        center.reuseSettings(of: drawnOver.picture)
        #expect(center.startingPoint == drawnOver.picture.request.basis)
        center.reuseSettings(of: base.picture)
        #expect(center.startingPoint == nil)

        // A starting picture that is deleted stops being one, and the next picture is made from the description alone.
        center.startFrom(base.picture)
        center.delete(base.picture)
        #expect(center.startingPoint == nil)
        #expect(center.request(prompt: "x", for: model).basis == nil)
        center.reuseSettings(of: drawnOver.picture)
        #expect(center.startingPoint == nil)

        await center.delete(model)
    }
}

/// Changes a picture with a model made for editing, through the app's own state: the picture is put in
/// the gallery first, as one made earlier with another model would be. This is the way to try a model
/// that only edits, which the test above cannot, since it has the model draw the first picture too.
/// It runs when `SPEEDRACER_HOME`, `SPEEDRACER_IMAGE_MODEL` and `SPEEDRACER_IMAGE_BASE` (a PNG) are set:
///
///     SPEEDRACER_HOME=/tmp/sr-live SPEEDRACER_IMAGE_MODEL=/path/to/Qwen-Rapid-v23_Q4_K.gguf \
///         SPEEDRACER_IMAGE_BASE=/path/to/picture.png scripts/test.sh --filter ImageEditorLive
///
/// The model's shared parts must be in the scratch folder's `Image Models/Parts`. `SPEEDRACER_IMAGE_ENGINE`
/// names an `sd-server` to use, and `SPEEDRACER_IMAGE_COPY` a folder to leave the picture in.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil
    && ProcessInfo.processInfo.environment["SPEEDRACER_IMAGE_MODEL"] != nil
    && ProcessInfo.processInfo.environment["SPEEDRACER_IMAGE_BASE"] != nil), .serialized)
struct ImageEditorLiveTests {
    private func wait(upTo seconds: Double, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
    }

    @Test func changesAPictureMadeEarlierAndKeepsWhatIsInIt() async throws {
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

        let file = URL(fileURLWithPath: try #require(environment["SPEEDRACER_IMAGE_MODEL"]))
        let folder = AppPaths.imageModels.appendingPathComponent("By Hand", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(file.lastPathComponent)
        if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.copyItem(at: file, to: target) }
        state.refreshLibrary()
        let model = try #require(center.installed.first { $0.url.lastPathComponent == file.lastPathComponent })
        #expect(model.isReady, "the model's shared parts are not in the scratch folder")
        #expect(model.spec.family.keepsPersonAndScene)
        #expect(center.modelsThatKeep.contains(model))
        center.select(model)
        let onlyEdits = model.spec.family.needsStartingPicture

        // A model that only edits has nothing to work on until it is given a picture.
        #expect(center.lacksStartingPicture(model) == onlyEdits)
        #expect(center.canGenerate == !onlyEdits)
        if onlyEdits {
            center.generate("a harbor at night")
            #expect(!center.isWorking)
            #expect(center.pictures.isEmpty)
        }

        // A picture made earlier, with another model.
        let png = try Data(contentsOf: URL(fileURLWithPath: try #require(environment["SPEEDRACER_IMAGE_BASE"])))
        let size = try #require(ImageBasisPicture.size(of: png))
        let earlier = GeneratedImage(request: ImageRequest(prompt: "a picture made earlier", width: size.width, height: size.height, steps: 4, guidance: 1, seed: 1),
                                     modelName: "Another model", modelPath: "/elsewhere/another.gguf", seconds: 40)
        try center.add(earlier, png: png)
        #expect(center.lacksStartingPicture(model) == onlyEdits)

        center.startFrom(earlier)
        #expect(!center.lacksStartingPicture(model))
        #expect(center.canGenerate)
        #expect(center.basis(for: model)?.use == .keep)
        if onlyEdits {
            // Asked to draw over the picture, such a model keeps it all the same, in whatever shape is set.
            center.startingPoint?.use = .redraw
            #expect(center.basis(for: model)?.use == .keep)
            #expect(center.lockedShape(for: model) == nil)
        }
        state.settings.images.shape = .square
        state.settings.images.seed = 11
        let asked = center.request(prompt: "x", for: model)
        #expect(asked.basis?.use == .keep)
        #expect(asked.steps == model.recipe.steps)
        #expect(asked.flowShift == model.recipe.flowShift)

        center.generate("the same woman, now wearing a straw hat")
        try await wait(upTo: 1800) { !center.isWorking }
        #expect(center.lastError == nil)
        #expect(center.pictures.count == 2)
        let changed = try #require(center.pictures.first)
        #expect(changed.request.basis == ImageBasis(pictureID: earlier.id, use: .keep, change: center.startingPoint?.change ?? ImageBasis.usualChange))
        #expect(changed.modelPath == model.id)
        let result = try Data(contentsOf: changed.fileURL)
        #expect(result != png)
        #expect(ImageBasisPicture.size(of: result).map { [$0.width, $0.height] } == [asked.width, asked.height])
        if let copy = environment["SPEEDRACER_IMAGE_COPY"] {
            let folder = URL(fileURLWithPath: copy, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? result.write(to: folder.appendingPathComponent("changed-\(model.spec.family.rawValue).png"))
        }
        // The time this took is kept for pictures of the same kind, so the next is promised honestly.
        #expect(center.expectedSeconds(center.request(prompt: "x", for: model), with: model) != nil)

        // With the starting picture gone, a model that only edits is back to having nothing to work on.
        center.delete(earlier)
        #expect(center.startingPoint == nil)
        #expect(center.lacksStartingPicture(model) == onlyEdits)
        #expect(center.canGenerate == !onlyEdits)

        await center.delete(model)
    }
}

/// Has one model edit a picture and another draw over the result, through the app's own state and the real engine,
/// which loads the two models one after the other. It runs when `SPEEDRACER_HOME`, `SPEEDRACER_IMAGE_MODEL` (the
/// model that finishes: SDXL or another that does not keep a person by itself), `SPEEDRACER_IMAGE_EDITOR` (a model
/// made for editing) and `SPEEDRACER_IMAGE_BASE` (a PNG) are set:
///
///     SPEEDRACER_HOME=/tmp/sr-live SPEEDRACER_IMAGE_MODEL=/path/to/sdxl.safetensors \
///         SPEEDRACER_IMAGE_EDITOR=/path/to/flux-2-klein-4b-Q8_0.gguf \
///         SPEEDRACER_IMAGE_BASE=/path/to/picture.png scripts/test.sh --filter ImageEditFirstLive
///
/// The editing model's shared parts must be in the scratch folder's `Image Models/Parts`. `SPEEDRACER_IMAGE_ENGINE`
/// names an `sd-server` to use, `SPEEDRACER_IMAGE_COPY` a folder to leave the pictures in, and
/// `SPEEDRACER_IMAGE_BASE_PROMPT` says what the starting picture shows.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil
    && ProcessInfo.processInfo.environment["SPEEDRACER_IMAGE_MODEL"] != nil
    && ProcessInfo.processInfo.environment["SPEEDRACER_IMAGE_EDITOR"] != nil
    && ProcessInfo.processInfo.environment["SPEEDRACER_IMAGE_BASE"] != nil), .serialized)
struct ImageEditFirstLiveTests {
    private func wait(upTo seconds: Double, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
    }

    @Test func editsAPictureWithOneModelAndFinishesItWithAnother() async throws {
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

        let folder = AppPaths.imageModels.appendingPathComponent("By Hand", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func install(_ variable: String) throws -> InstalledImageModel {
            let file = URL(fileURLWithPath: try #require(environment[variable]))
            let target = folder.appendingPathComponent(file.lastPathComponent)
            if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.copyItem(at: file, to: target) }
            state.refreshLibrary()
            return try #require(center.installed.first { $0.url.lastPathComponent == file.lastPathComponent })
        }
        let editor = try install("SPEEDRACER_IMAGE_EDITOR")
        let model = try install("SPEEDRACER_IMAGE_MODEL")
        #expect(editor.isReady, "the editing model's shared parts are not in the scratch folder")
        #expect(editor.spec.family.keepsPersonAndScene && !model.spec.family.keepsPersonAndScene)
        center.select(model)

        // A picture made earlier, whose prompt says what it shows.
        let png = try Data(contentsOf: URL(fileURLWithPath: try #require(environment["SPEEDRACER_IMAGE_BASE"])))
        let size = try #require(ImageBasisPicture.size(of: png))
        let shows = environment["SPEEDRACER_IMAGE_BASE_PROMPT"] ?? "photo of a woman sitting on a sofa in a living room"
        let earlier = GeneratedImage(request: ImageRequest(prompt: shows, width: size.width, height: size.height, steps: 25, guidance: 5, seed: 1),
                                     modelName: model.name, modelPath: model.id, seconds: 100)
        try center.add(earlier, png: png)
        center.startFrom(earlier)
        #expect(center.canEditFirst(model))
        center.editsFirst = true
        #expect(center.editor(for: model) == editor)
        #expect(center.batchSettings(for: model).contains(.finish))

        // One edit, and two finishes of it that move from it by different amounts.
        center.batchKind = .stepped
        center.batchSetting = .finish
        center.batchCount = 2
        center.setBatchEnds(first: 0.3, last: 0.45, of: .finish)
        state.settings.images.seed = 77
        let typed = "the same woman, now standing by the window with one hand on the curtain"
        let plan = center.plan(typed, for: model)
        #expect(plan.map(\.model) == [editor, model, model])
        #expect(plan.map(\.startsFromPlace) == [nil, 1, 1])

        center.generate(typed)
        #expect(center.job?.part?.label.hasPrefix("Picture 1 of 3") == true)
        try await wait(upTo: 2400) { !center.isWorking }
        #expect(center.lastError == nil)
        #expect(center.pictures.count == 4)
        let made = Array(center.pictures.prefix(3).reversed())
        let edit = try #require(made.first)
        #expect(edit.modelPath == editor.id && edit.request.prompt == typed)
        #expect(edit.request.basis?.pictureID == earlier.id && edit.request.basis?.use == .keep)
        for (finish, change) in zip(made.dropFirst(), [0.3, 0.45]) {
            #expect(finish.modelPath == model.id)
            #expect(finish.request.basis == ImageBasis(pictureID: edit.id, use: .redraw, change: change))
            #expect(finish.request.prompt.contains(typed) && finish.request.prompt.contains(shows))
            #expect((finish.request.width, finish.request.height) == (edit.request.width, edit.request.height))
        }
        let files = try made.map { try Data(contentsOf: $0.fileURL) }
        #expect(Set(files).count == 3 && !files.contains(png))
        if let copy = environment["SPEEDRACER_IMAGE_COPY"] {
            let folder = URL(fileURLWithPath: copy, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (file, name) in zip(files, ["1-edited.png", "2-finished-30.png", "3-finished-45.png"]) { try? file.write(to: folder.appendingPathComponent(name)) }
        }
        // What the finished picture shows is still known, for the next change to it.
        #expect(center.description(of: try #require(made.last)) == shows)

        // The copies are taken away by hand. Deleting the models as the app does would take the shared parts with them,
        // which were put in the scratch folder for this and are wanted for the next run.
        center.clearStartingPoint()
        for copy in [model, editor] { try? FileManager.default.removeItem(at: copy.url) }
        state.refreshLibrary()
    }
}
