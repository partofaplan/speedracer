import AppKit
import CoreText
import SwiftUI
import Testing
@testable import SpeedRacer
@testable import SpeedRacerCore

/// Draws the app's main views into PNG files so the UI can be reviewed without launching the app
/// or granting screen-recording permission.
///
/// Runs only when asked: `SPEEDRACER_SNAPSHOT_DIR=/some/folder scripts/test.sh`. Set
/// `SPEEDRACER_HOME` too, to render a prepared data folder instead of your real one.
/// The repository views fetch from the network, as they do in the app.
///
/// One at a time: they all show the app's one state, and side by side each would draw what another had set up.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_SNAPSHOT_DIR"] != nil))
struct SnapshotTests {
    private let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SPEEDRACER_SNAPSHOT_DIR"] ?? NSTemporaryDirectory())

    /// Gives AppKit one more turn of the run loop to finish drawing.
    private func settle() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }

    /// Offscreen, AppKit cannot draw the translucent highlight a sidebar gives its selected row, and
    /// leaves a black bar in its place. The plain highlight draws, so renders use that instead.
    private func plainSelection(in view: NSView) {
        if let table = view as? NSTableView, table.selectionHighlightStyle == .sourceList {
            table.selectionHighlightStyle = .regular
        }
        view.subviews.forEach(plainSelection)
    }

    /// The app's window, turned to one of its views. Its toolbar, where the views are chosen, is not part of what is drawn.
    /// The view is fixed, since these tests run side by side and the app's state has room for one choice only.
    private func window(_ section: AppSection) -> MainView { MainView(fixedSection: section) }

    private func render(_ view: some View, width: CGFloat, height: CGFloat, name: String, wait: TimeInterval = 1.5,
                        appearance: NSAppearance.Name = .aqua) async throws {
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        // A window's own background is not among the views that are drawn here, so it is put behind them.
        let host = NSHostingView(rootView: view.environment(AppState.shared).frame(width: width, height: height)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        window.orderFrontRegardless()
        // Suspending, rather than blocking, lets the views' own tasks and network loads run meanwhile.
        try await Task.sleep(for: .seconds(wait))
        settle()
        plainSelection(in: host)
        settle()
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try png.write(to: output.appendingPathComponent("\(name).png"))
        window.orderOut(nil)
    }

    /// Fills a scratch data folder with a few automations and runs, so their views have something to show.
    /// Does nothing to a real data folder, or to one that already has automations.
    private func seedAutomations() async throws {
        let center = AppState.shared.automations
        guard ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil, center.automations.isEmpty else { return }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("SpeedRacer Snapshot/Downloads").resolvingSymlinksInPath()
        try? FileManager.default.removeItem(at: work)
        try FileManager.default.createDirectory(at: work.appendingPathComponent("Invoices"), withIntermediateDirectories: true)
        for name in ["acme-invoice-0042.pdf", "holiday.jpg", "notes.txt"] {
            try Data("sample".utf8).write(to: work.appendingPathComponent(name))
        }
        func run(_ automation: Automation, _ calls: [(String, String)], summary: String) async throws {
            var remaining = calls
            center.scriptedModel = { _, _ in
                guard !remaining.isEmpty else { return ChatClient.ToolTurn(content: summary) }
                let next = remaining.removeFirst()
                return ChatClient.ToolTurn(content: "", calls: [ChatClient.ToolCall(id: UUID().uuidString, name: next.0, arguments: next.1)])
            }
            center.runNow(automation.id)
            for _ in 0..<300 where center.isBusy(automation.id) { try await Task.sleep(for: .milliseconds(10)) }
        }

        var sorter = AutomationExample.sortNewFiles.make(folder: work)
        sorter.credentialIDs = center.logins.prefix(1).map(\.id)
        sorter.websites = ["api.example.org"]
        center.save(sorter)
        try await run(sorter, [("list_folder", #"{"path": "."}"#), ("create_folder", #"{"path": "Pictures"}"#),
                               ("move_file", #"{"from": "holiday.jpg", "to": "Pictures/holiday.jpg"}"#)], summary: "Moved holiday.jpg into a new Pictures folder.")
        try await run(sorter, [("read_file", #"{"path": "acme-invoice-0042.pdf"}"#),
                               ("move_file", #"{"from": "acme-invoice-0042.pdf", "to": "Invoices/acme-invoice-0042.pdf"}"#),
                               ("read_file", #"{"path": "/etc/passwd"}"#)], summary: "Filed the invoice under Invoices.")

        var log = AutomationExample.logNewFiles.make(folder: work)
        log.asksBeforeChanging = false
        center.save(log)
        try await run(log, [("append_to_file", #"{"path": "Log.txt", "text": "notes.txt, a short text note"}"#)], summary: "Added notes.txt to the log.")
        center.scriptedModel = { _, _ in throw EngineError("The model could not be loaded: not enough memory.") }
        center.runNow(log.id)
        for _ in 0..<300 where center.isBusy(log.id) { try await Task.sleep(for: .milliseconds(10)) }

        center.save(AutomationExample.dailyTidy.make(folder: work))
        center.scriptedModel = nil
    }

    /// A picture to stand in for a made one: soft bands of color, drawn here.
    private func samplePicture(width: Int, height: Int, hue: CGFloat) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let gradient = NSGradient(colors: [
            NSColor(hue: hue, saturation: 0.55, brightness: 0.95, alpha: 1),
            NSColor(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.55, alpha: 1),
        ])
        gradient?.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 60)
        NSColor.white.withAlphaComponent(0.35).setFill()
        NSBezierPath(ovalIn: NSRect(x: Double(width) * 0.55, y: Double(height) * 0.5, width: Double(width) * 0.3, height: Double(width) * 0.3)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    /// Fills a scratch data folder's gallery. Does nothing to a real data folder, or to a gallery with pictures in it.
    /// `SPEEDRACER_SNAPSHOT_PICTURES` can name a folder of PNG files to use instead of drawn ones.
    private func seedPictures() throws {
        let center = AppState.shared.images
        guard ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil, center.pictures.isEmpty else { return }
        let model = center.installed.first
        let name = model?.name ?? "DreamShaper 8"
        let path = model?.id ?? "/models/dreamshaper-8.safetensors"
        let prompts = [
            "A lighthouse on a rocky coast at dusk, oil painting",
            "A red fox in fresh snow, morning light, shallow depth of field",
            "Isometric cutaway of a tiny bookshop, warm lamps, rain outside",
            "A bowl of ramen seen from above, studio photograph",
            "Watercolor map of an imaginary island with mountains and a harbor",
        ]
        var supplied: [Data] = []
        if let folder = ProcessInfo.processInfo.environment["SPEEDRACER_SNAPSHOT_PICTURES"] {
            let files = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)) ?? []
            supplied = files.filter { $0.pathExtension == "png" }.sorted { $0.path < $1.path }.compactMap { try? Data(contentsOf: $0) }
        }
        let shapes: [ImageShape] = [.square, .landscape, .portrait, .square, .wide]
        for (index, prompt) in prompts.enumerated().reversed() {
            var size = shapes[index].size(for: .sd1)
            var png = try samplePicture(width: size.width, height: size.height, hue: CGFloat(index) * 0.17 + 0.05)
            if index < supplied.count, let image = NSBitmapImageRep(data: supplied[index]) {
                png = supplied[index]
                size = (image.pixelsWide, image.pixelsHigh)
            }
            let request = ImageRequest(prompt: prompt, negativePrompt: index == 1 ? "blurry, text" : "", width: size.width, height: size.height,
                                       steps: 20, guidance: 7, seed: 1_000_003 * (index + 1))
            try center.add(GeneratedImage(request: request, modelName: name, modelPath: path, seconds: 14.6 + Double(index) * 3), png: png)
        }
    }

    /// Settings with the General tab in front, where running in the background is turned on.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil)) func renderBackgroundSettings() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let before = state.settings.background
        defer { state.settings.background = before }
        state.settings.background = BackgroundSettings()
        try await render(SettingsView(), width: 680, height: 500, name: "27-settings-general")
        state.settings.background.isOn = true
        try await render(SettingsView(), width: 680, height: 500, name: "27-settings-general-on")
        try await render(SettingsView(), width: 680, height: 500, name: "27-settings-general-on-dark", appearance: .darkAqua)
    }

    /// A picture on its way, shown as it comes, blurred, and hidden.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil)) func renderPreviewLooks() async throws {
        _ = NSApplication.shared
        let state = AppState.shared, center = state.images
        let before = state.settings.images.previewLook
        defer {
            state.settings.images.previewLook = before
            center.showJob(nil)
        }
        let size = ImageShape.landscape.size(for: .sd1)
        var job = ImageCenter.Job(
            request: ImageRequest(prompt: "A harbor town at night, lanterns, rain", width: size.width, height: size.height, steps: 20, guidance: 7, seed: 7),
            modelName: "DreamShaper 8")
        job.progress = ImageProgress(stage: .drawing(step: 8, of: 20))
        job.preview = try samplePicture(width: size.width / 8, height: size.height / 8, hue: 0.6)
        center.showJob(job)
        for look in ImagePreviewLook.allCases {
            state.settings.images.previewLook = look
            try await render(window(.images), width: 1120, height: 760, name: "26-images-preview-\(look.rawValue)")
        }
        try await render(window(.images), width: 1120, height: 760, name: "26-images-preview-hidden-dark", appearance: .darkAqua)
    }

    /// Images and Image Models. The hub views fetch from the network, as they do in the app.
    @Test func renderImages() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let center = state.images

        try await render(window(.images), width: 1120, height: 760, name: "20-images-empty")
        try seedPictures()
        try await render(window(.images), width: 1120, height: 760, name: "21-images")
        try await render(window(.images), width: 1120, height: 760, name: "21-images-dark", appearance: .darkAqua)
        if let last = center.pictures.last {
            center.selectedPictureID = last.id
            try await render(window(.images), width: 900, height: 600, name: "21-images-small-window")
        }

        let size = ImageShape.landscape.size(for: .sd1)
        var job = ImageCenter.Job(
            request: ImageRequest(prompt: "A harbor town at night, lanterns, rain", width: size.width, height: size.height, steps: 20, guidance: 7, seed: 7),
            modelName: center.installed.first?.name ?? "DreamShaper 8")
        center.showJob(job)
        try await render(window(.images), width: 1120, height: 760, name: "22-images-loading")
        job.progress = ImageProgress(stage: .drawing(step: 8, of: 20))
        job.preview = try samplePicture(width: size.width / 8, height: size.height / 8, hue: 0.6)
        center.showJob(job)
        try await render(window(.images), width: 1120, height: 760, name: "22-images-drawing")
        center.showJob(nil)

        center.lastError = "A chat answer is being written, and there is not enough memory for the chat model and DreamShaper 8 together. Try again when it has finished."
        try await render(window(.images), width: 1120, height: 760, name: "23-images-error")
        center.lastError = nil

        try await render(ImageWelcomeView(), width: 760, height: 520, name: "24-images-welcome")
        try await render(ImageOptions(), width: 380, height: 470, name: "24-images-options")
        state.settings.images.steps = 30
        state.settings.images.seed = 1_000_003
        try await render(ImageOptions(), width: 380, height: 520, name: "24-images-options-set")
        try await render(window(.images), width: 1120, height: 760, name: "24-images-options-set-window")
        state.settings.images.steps = nil
        state.settings.images.seed = nil
        try await render(window(.imageModels), width: 1180, height: 700, name: "25-image-models-installed")
        try await render(window(.imageModels), width: 1180, height: 700, name: "25-image-models-installed-dark", appearance: .darkAqua)
        // A few-step model of a newer family has no use for guidance or a list of things to avoid.
        if let turbo = center.installed.first(where: { !$0.spec.family.isSingleFile && $0.spec.isFewStep && $0.isReady }) {
            let before = state.settings.images.selectedModelPath
            center.select(turbo)
            try await render(ImageOptions(), width: 380, height: 470, name: "24-images-options-few-step")
            try await render(window(.images), width: 1120, height: 760, name: "21-images-model-in-parts")
            state.settings.images.selectedModelPath = before
        }
        if let lacking = center.installed.first(where: { !$0.isReady }) {
            let before = state.settings.images.selectedModelPath
            center.select(lacking)
            try await render(window(.images), width: 1120, height: 760, name: "21-images-model-lacks-parts")
            state.settings.images.selectedModelPath = before
        }
        try await render(ImageEngineSettings(), width: 560, height: 560, name: "26-settings-images")

        // A model that only changes pictures says what it needs until it is given one.
        if let editor = center.installed.first(where: { $0.spec.family.needsStartingPicture && $0.isReady }) {
            let before = state.settings.images.selectedModelPath
            center.select(editor)
            try await render(window(.images), width: 1120, height: 760, name: "37-editor-needs-a-picture")
            try await render(window(.images), width: 900, height: 600, name: "37-editor-needs-a-picture-small-window")
            state.settings.images.selectedModelPath = before
        }

        // The next picture starting from an earlier one: with a model that can keep its person and scene, and with one that cannot.
        if let source = center.pictures.first(where: { $0.request.width != $0.request.height }) ?? center.pictures.first {
            let before = state.settings
            center.selectedPictureID = source.id
            center.startFrom(source)
            for model in center.installed where model.isReady {
                center.select(model)
                try await render(window(.images), width: 1120, height: 760, name: "36-start-from-\(model.spec.family.rawValue)")
            }
            if let keeper = center.modelsThatKeep.first {
                center.select(keeper)
                center.startingPoint?.use = .redraw
                center.startingPoint?.change = 0.35
                try await render(window(.images), width: 1120, height: 760, name: "36-start-from-draw-over")
                try await render(window(.images), width: 900, height: 600, name: "36-start-from-small-window")
                try await render(window(.images), width: 1120, height: 760, name: "36-start-from-dark", appearance: .darkAqua)
                center.startingPoint?.use = .keep
                // A picture made that way, and one being made.
                var request = center.request(prompt: "the same lighthouse in a winter storm, waves over the rocks", for: keeper)
                request.seed = 77
                let size = (request.width, request.height)
                try center.add(GeneratedImage(request: request, modelName: keeper.name, modelPath: keeper.id, seconds: 96),
                               png: try samplePicture(width: size.0, height: size.1, hue: 0.58))
                try await render(window(.images), width: 1120, height: 760, name: "36-made-from-a-picture")
                var job = ImageCenter.Job(request: request, modelName: keeper.name)
                job.progress = ImageProgress(stage: .studyingPicture)
                center.showJob(job)
                try await render(window(.images), width: 1120, height: 760, name: "36-start-from-working")
                center.showJob(nil)
                if let made = center.pictures.first { center.delete(made) }
            }
            center.clearStartingPoint()
            state.settings = before
        }

        // What goes with a model: its helpers, the add-ons here that fit it, and those on the hub.
        let hubs = state.settings.repositories.filter { $0.kind == .huggingFace }
        for (index, model) in center.installed.enumerated() {
            state.showAddOns(for: model)
            try await render(window(.imageModels), width: 1180, height: 760, name: "32-addons-page-\(index + 1)-\(model.spec.family.rawValue)", wait: 8)
        }
        if let model = center.installed.first(where: { !center.addOns(for: $0).isEmpty }), let addOn = center.addOns(for: model).first {
            let before = state.settings
            state.showAddOns(for: model)
            try await render(window(.imageModels), width: 1180, height: 760, name: "32-addons-page-dark", wait: 8, appearance: .darkAqua)
            try await render(InstalledAddOnDetail(addOn: addOn, model: model) {}, width: 640, height: 420, name: "33-addon-off")
            center.setOn(true, addOn, for: model)
            center.setStrength(0.7, of: addOn, for: model)
            center.select(model)
            try await render(InstalledAddOnDetail(addOn: addOn, model: model) {}, width: 640, height: 460, name: "33-addon-on")
            try await render(ImageAddOnsPopover(model: model), width: 380, height: 360, name: "34-addons-popover")
            try await render(window(.images), width: 1120, height: 760, name: "34-images-with-add-on")
            try await render(window(.imageModels), width: 1180, height: 760, name: "32-addons-page-on", wait: 8)
            state.imageBrowserSource = .installed
            try await render(window(.imageModels), width: 1180, height: 700, name: "25-image-models-installed-add-ons")
            if let hub = hubs.first {
                var repo = RepoModel(id: "artificialguybr/pixelartredmond-1-5v-pixel-art-loras-for-sd-1-5", repositoryID: hub.id,
                                     name: "pixelartredmond-1-5v-pixel-art-loras-for-sd-1-5", author: "artificialguybr")
                repo.downloads = 3991
                repo.webURL = URL(string: "https://huggingface.co/\(repo.id)")
                try await render(AddOnRepoDetailView(repo: repo, config: hub, model: model), width: 720, height: 520, name: "35-addon-on-hub", wait: 8)
            }
            state.settings = before
        }
        // An add-on made for a model the page is not showing: with a model it fits on this Mac, and without.
        for model in center.installed {
            if let stray = center.addOns.first(where: { !$0.fits(model.spec.family) }) {
                let hasHome = center.installed.contains { stray.fits($0.spec.family) }
                try await render(InstalledAddOnDetail(addOn: stray, model: model) {}, width: 640, height: 360,
                                 name: "33-addon-elsewhere-\(hasHome ? "has-model" : "no-model")-\(model.spec.family.rawValue)")
            }
        }
        if let model = center.installed.first(where: { center.addOns(for: $0).isEmpty && $0.isReady }) {
            try await render(ImageAddOnsPopover(model: model), width: 380, height: 220, name: "34-addons-popover-none")
        }
        state.imageBrowserSource = .installed

        if let hub = state.settings.repositories.first(where: { $0.kind == .huggingFace }) {
            try await render(ImageHubPane(config: hub), width: 980, height: 700, name: "27-image-hub", wait: 8)
            func model(_ id: String, family: String?) -> RepoModel {
                let parts = id.split(separator: "/").map(String.init)
                var model = RepoModel(id: id, repositoryID: hub.id, name: parts[1], author: parts[0])
                model.architecture = family
                model.webURL = URL(string: "https://huggingface.co/\(id)")
                return model
            }
            // Several precisions of one model, one file of a large model, and a model that comes in parts.
            let several = model("second-state/stable-diffusion-v1-5-GGUF", family: "Stable Diffusion")
            try await render(ImageModelDetailView(model: several, config: hub), width: 760, height: 900, name: "28-image-detail", wait: 10)
            try await render(ImageModelDetailView(model: several, config: hub), width: 760, height: 900, name: "28-image-detail-dark", wait: 10, appearance: .darkAqua)
            let large = model("stabilityai/stable-diffusion-xl-base-1.0", family: "SDXL")
            try await render(ImageModelDetailView(model: large, config: hub), width: 760, height: 700, name: "29-image-detail-sdxl", wait: 10)
            // A model that comes in parts, and one of a family the app does not run.
            let parts = model("leejet/Z-Image-Turbo-GGUF", family: "Z-Image Turbo")
            try await render(ImageModelDetailView(model: parts, config: hub), width: 760, height: 900, name: "30-image-detail-in-parts", wait: 10)
            let other = model("QuantStack/Qwen-Image-GGUF", family: nil)
            try await render(ImageModelDetailView(model: other, config: hub), width: 760, height: 400, name: "31-image-detail-not-run", wait: 8)
        }
    }

    /// Workflows, from the first question to finished runs, in a scratch data folder that has no workflows yet.
    /// The models that are in it are offered as they would be. What they make is stood in for here.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil)) func renderWorkflows() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let center = state.workflows
        guard center.workflows.isEmpty else { return }
        func shot(_ name: String, width: CGFloat = 1080, height: CGFloat = 760, appearance: NSAppearance.Name = .aqua) async throws {
            try await render(window(.workflows), width: width, height: height, name: name, appearance: appearance)
        }
        func settled() async throws { for _ in 0..<600 where center.working != nil { try await Task.sleep(for: .milliseconds(50)) } }

        try await shot("40-workflows-start")
        try await shot("40-workflows-start-dark", appearance: .darkAqua)
        try await shot("40-workflows-start-small", width: 900, height: 560)

        // Images: a prompt, a picture made from it, and a change to that picture.
        center.add(.images)
        let images = try #require(center.selectedID)
        try await shot("41-wizard-prompt")
        try await shot("41-wizard-prompt-dark", appearance: .darkAqua)
        try await shot("41-wizard-prompt-small", width: 900, height: 560)
        center.addStep(.makePicture, to: images)
        try await shot("41-wizard-picture")
        center.addStep(.changePicture, to: images)
        try await shot("41-wizard-change")
        try await shot("41-wizard-change-small", width: 900, height: 560)
        let change = try #require(center.workflow(images)?.steps.last)
        center.updateStep(change.id) { $0.instruction = "Make it a rainy evening, and light the lamps." }
        center.page = .general
        try await shot("41-wizard-name")
        center.finishSetup(of: images)
        try await shot("42-run-empty")

        // Runs that finish, fail and are under way.
        let prompt = "A small harbor town at dawn, fishing boats at rest on still water, pastel houses climbing a green hillside, soft golden light from the left, thin mist over the bay, painted in loose watercolor."
        var hue: CGFloat = 0.55
        center.scriptedWriter = { _ in prompt }
        center.scriptedPainter = { request in
            hue += 0.1
            let picture = GeneratedImage(request: request, modelName: "flux-2-klein-4b", modelPath: "/models/klein", seconds: 41)
            try state.images.add(picture, png: try self.samplePicture(width: request.width, height: request.height, hue: hue))
            return picture
        }
        let workflow = try #require(center.workflow(images))
        let isReady = center.problems(with: workflow).isEmpty
        center.run(workflow, with: .init(text: "a harbor at dawn"))
        try await settled()
        try await shot("43-run-finished", height: 1300)
        try await shot("43-run-finished-dark", height: 1300, appearance: .darkAqua)
        center.scriptedPainter = { request in
            if request.basis != nil { throw EngineError("The image engine stopped before the picture was done. It may have run out of memory.") }
            let picture = GeneratedImage(request: request, modelName: "flux-2-klein-4b", modelPath: "/models/klein", seconds: 41)
            try state.images.add(picture, png: try self.samplePicture(width: request.width, height: request.height, hue: 0.1))
            return picture
        }
        center.run(workflow, with: .init(text: "an old bookshop on a corner, with a cat asleep in the window and books piled up to the ceiling behind it"))
        try await settled()
        try await shot("43-run-failed", height: 1300)
        center.scriptedPainter = { request in
            var job = ImageCenter.Job(request: request, modelName: "flux-2-klein-4b", workflowName: "Prompt, Picture and Edit")
            job.progress = ImageProgress(stage: .drawing(step: 2, of: 4))
            job.preview = try self.samplePicture(width: 128, height: 128, hue: 0.4)
            state.images.showJob(job)
            defer { state.images.showJob(nil) }
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        }
        center.run(workflow, with: .init(text: "a red fox in fresh snow"))
        try await Task.sleep(for: .seconds(0.5))
        try await shot("43-run-drawing", height: 1000)
        try await render(window(.images), width: 1120, height: 760, name: "43-images-window-meanwhile")
        center.stop()
        try await settled()
        try await shot("43-run-stopped", height: 1000)

        // The setup of a workflow that is there already.
        center.page = .general
        try await shot("44-setup-general")
        center.page = .step(change.id)
        try await shot("44-setup-change")
        for (index, step) in workflow.steps.enumerated() {
            center.page = .step(step.id)
            try await render(WorkflowSetupView(workflow: workflow, showsOptions: true), width: 820, height: 1250, name: "44-setup-step-\(index + 1)-options")
        }
        center.updateStep(change.id) { $0.picture.use = .redraw }
        if let redraw = center.workflow(images) {
            center.page = .step(change.id)
            try await render(WorkflowSetupView(workflow: redraw, showsOptions: true), width: 820, height: 1150, name: "44-setup-change-draw-over")
        }
        center.updateStep(change.id) { $0.picture.use = .keep }

        // Other: a text, made into a PDF.
        center.add(.other)
        let other = try #require(center.selectedID)
        try await shot("45-other-text")
        center.addStep(.createPDF, to: other)
        try await shot("45-other-pdf")
        let pdf = try #require(center.workflow(other)?.steps.last)
        center.setDesigned(true, for: pdf.id)
        try await shot("45-other-pdf-designed", height: 1100)
        center.setDesigned(false, for: pdf.id)
        center.finishSetup(of: other)
        center.scriptedWriter = { _ in
            """
            # Welcome to the Garden Crew

            Thank you for giving your Saturday mornings to the community garden. This sheet has what you need for your first day.

            ## What to bring

            - Gloves and closed shoes
            - A water bottle
            - A hat, from May on

            ## The first morning

            | Time | What happens |
            | --- | --- |
            | 9:00 | Meet at the tool shed |
            | 9:15 | Walk around the beds |
            | 10:30 | Tea |

            Ask anyone in a green apron if you are unsure. There is no wrong question on a first day.
            """
        }
        if let workflow = center.workflow(other) {
            center.run(workflow, with: .init(text: "a welcome sheet for new volunteers in a community garden"))
            try await settled()
            try await shot("46-other-finished", height: 1000)
        }
        // Something to put right first: a model that has gone, and one that was never chosen.
        if let step = center.workflow(other)?.steps.first {
            center.updateStep(step.id) { ($0.modelPath, $0.modelName) = ("/models/gone.gguf", "Old Writer 7B") }
            try await shot("47-problems")
            center.page = .step(step.id)
            try await shot("47-problems-step")
        }

        // The model views, while a model is being looked for on a step's behalf.
        if let step = center.workflow(other)?.steps.first {
            center.searchingStepID = step.id
            state.browserSource = .installed
            try await render(window(.models), width: 1180, height: 700, name: "48-models-for-a-step")
        }
        center.searchingStepID = change.id
        state.imageBrowserSource = .installed
        try await render(window(.imageModels), width: 1180, height: 700, name: "48-image-models-for-a-step")
        center.searchingStepID = nil
        try await render(window(.chat), width: 1080, height: 700, name: "49-main-window")
        #expect(isReady || state.images.engineBinary == nil || state.engineBinary == nil || state.chatModels.isEmpty || state.images.installed.isEmpty)
    }

    /// The Images window with a model that makes clips: the length to choose, a clip in the gallery, one on its way,
    /// and one that the next carries on from.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil)) func renderClips() async throws {
        _ = NSApplication.shared
        let state = AppState.shared, center = state.images
        let before = (settings: state.settings, engine: center.engineBinary, start: center.startingPoint, selected: center.selectedPictureID)
        // A file of the model's size, and of each part it shares, that takes no room on disk. The library finds them as it would the real ones.
        func placeholder(at url: URL, bytes: Int64) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(bytes))
            try handle.close()
        }
        let spec = ImageModelSpec(bytes: 5_412_844_128, family: .wan22, precision: "Q8_0", isFewStep: true)
        let relative = "Green-Sky - FastWan2.2-TI2V-5B-FullAttn-GGUF/FastWan2.2-TI2V-5B-q8_0.gguf"
        let file = AppPaths.imageModels.appendingPathComponent(relative)
        try placeholder(at: file, bytes: spec.bytes)
        let stoodIn = ImageFamily.wan22.companions.filter { !$0.isOnDisk }
        for part in stoodIn { try placeholder(at: part.localURL, bytes: part.bytes) }
        ImageLibrary.record(ImageDownloadRecord(name: "FastWan2.2-TI2V-5B-q8_0", source: "Hugging Face", spec: spec), forRelativePath: relative)
        state.refreshLibrary()
        defer {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            for part in stoodIn { try? FileManager.default.removeItem(at: part.folder) }
            state.refreshLibrary()
        }
        let model = try #require(center.installed.first { $0.spec.family == .wan22 })
        if center.engineBinary == nil { center.engineBinary = EngineBinary(url: URL(fileURLWithPath: "/usr/bin/true"), origin: .custom, version: nil) }
        center.select(model)
        center.clearStartingPoint()
        state.settings.images.shape = .wide
        try await render(window(.images), width: 1120, height: 760, name: "60-clips-composer")

        let size = ImageShape.wide.size(for: .wan22)
        let frames = try (0..<9).map { index -> Data in
            let png = try samplePicture(width: size.width, height: size.height, hue: 0.05 + 0.02 * CGFloat(index))
            return try #require(NSBitmapImageRep(data: png)?.representation(using: .jpeg, properties: [.compressionFactor: 0.9]))
        }
        var request = ImageRequest(prompt: "A red fox trots across a snowy field at sunrise, steady camera", width: size.width, height: size.height,
                                   steps: 3, guidance: 1, seed: 7)
        request.setClip(seconds: 3, family: .wan22)
        let clip = GeneratedImage(request: request, modelName: model.name, modelPath: model.id, seconds: 84)
        try center.add(clip, png: Data(), clip: try await Clip.make(fromAVI: StandInEngines.avi(frames: frames, rate: 24, width: size.width, height: size.height)))
        try await render(window(.images), width: 1120, height: 760, name: "60-clips", wait: 3)
        try await render(window(.images), width: 1120, height: 760, name: "60-clips-dark", wait: 3, appearance: .darkAqua)
        try await render(window(.images), width: 900, height: 600, name: "60-clips-small-window", wait: 3)

        center.startFrom(clip)
        try await render(window(.images), width: 1120, height: 760, name: "60-clips-carry-on")
        center.clearStartingPoint()
        if let picture = center.pictures.first(where: { !$0.isClip }) {
            center.startFrom(picture)
            try await render(window(.images), width: 1120, height: 760, name: "60-clips-begin-with-a-picture")
            center.clearStartingPoint()
        }

        var job = ImageCenter.Job(request: request, modelName: model.name)
        job.progress = ImageProgress(stage: .drawing(step: 2, of: 3))
        job.preview = try samplePicture(width: size.width / 8, height: size.height / 8, hue: 0.07)
        center.showJob(job)
        try await render(window(.images), width: 1120, height: 760, name: "60-clips-drawing")
        job.progress = ImageProgress(stage: .finishing)
        center.showJob(job)
        try await render(window(.images), width: 1120, height: 760, name: "60-clips-finishing")
        center.showJob(nil)

        try await render(ImageOptions(), width: 380, height: 470, name: "60-clips-options")
        state.imageBrowserSource = .installed
        try await render(window(.imageModels), width: 1180, height: 700, name: "60-clips-models")
        state.showAddOns(for: model)
        try await render(window(.imageModels), width: 1180, height: 700, name: "60-clips-add-ons")
        state.imageBrowserSource = .installed

        center.delete(clip)
        (state.settings, center.engineBinary, center.startingPoint, center.selectedPictureID) = (before.settings, before.engine, before.start, before.selected)
    }

    /// The Images window with a photo of the user's own: in the gallery, shown, and what the next picture starts from.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil)) func renderAddedPhoto() async throws {
        _ = NSApplication.shared
        let state = AppState.shared, center = state.images
        let before = (settings: state.settings, engine: center.engineBinary, start: center.startingPoint, selected: center.selectedPictureID)
        // A file of the model's size, and of each part it shares, that takes no room on disk. The library finds them as it would the real ones.
        func placeholder(at url: URL, bytes: Int64) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(bytes))
            try handle.close()
        }
        let spec = ImageModelSpec(bytes: 4_300_000_000, family: .flux2Klein4B, precision: "Q8_0", isFewStep: true)
        let relative = "A Photo Test - FLUX.2-klein-4B-GGUF/flux-2-klein-4b-Q8_0.gguf"
        let file = AppPaths.imageModels.appendingPathComponent(relative)
        try placeholder(at: file, bytes: spec.bytes)
        let stoodIn = ImageFamily.flux2Klein4B.companions.filter { !$0.isOnDisk }
        for part in stoodIn { try placeholder(at: part.localURL, bytes: part.bytes) }
        ImageLibrary.record(ImageDownloadRecord(name: "flux-2-klein-4b-Q8_0", source: "Hugging Face", spec: spec), forRelativePath: relative)
        state.refreshLibrary()
        defer {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            for part in stoodIn { try? FileManager.default.removeItem(at: part.localURL) }
            state.refreshLibrary()
        }
        let model = try #require(center.installed.first { $0.id == file.path })
        if center.engineBinary == nil { center.engineBinary = EngineBinary(url: URL(fileURLWithPath: "/usr/bin/true"), origin: .custom, version: nil) }
        try seedPictures()
        center.select(model)
        center.clearStartingPoint()

        let photo = try await center.addPicture(try samplePicture(width: 1600, height: 1200, hue: 0.08), named: "IMG_4032.HEIC")
        center.draft = "the same scene on a winter evening, snow on the ground"
        try await render(window(.images), width: 1120, height: 760, name: "61-added-photo")
        try await render(window(.images), width: 1120, height: 760, name: "61-added-photo-dark", appearance: .darkAqua)
        try await render(window(.images), width: 900, height: 600, name: "61-added-photo-small-window")
        center.draft = ""

        center.delete(photo)
        (state.settings, center.engineBinary, center.startingPoint, center.selectedPictureID) = (before.settings, before.engine, before.start, before.selected)
    }

    /// The Images window with an SDXL model that keeps a picture's look and is held to a pose: before the helper files
    /// are here, and with them. With `SPEEDRACER_SNAPSHOT_PICTURES`, the first picture is the one started from and the
    /// second the one the pose is taken from; a drawn sample has nobody in it, so its pose is put in place unread.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil)) func renderPoseAndLikeness() async throws {
        _ = NSApplication.shared
        let state = AppState.shared, center = state.images
        let before = (settings: state.settings, engine: center.engineBinary, start: center.startingPoint, selected: center.selectedPictureID)
        func placeholder(at url: URL, bytes: Int64) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(bytes))
            try handle.close()
        }
        let spec = ImageModelSpec(bytes: 6_940_000_000, family: .sdxl, precision: "fp16")
        let relative = "A Pose Test - sdxl/photo-sdxl.safetensors"
        let file = AppPaths.imageModels.appendingPathComponent(relative)
        try placeholder(at: file, bytes: spec.bytes)
        ImageLibrary.record(ImageDownloadRecord(name: "Photo SDXL", source: "Hugging Face", spec: spec), forRelativePath: relative)
        let helperParts = ImageHelper.allCases.flatMap { $0.parts(for: .sdxl) }
        let hadParts = helperParts.filter(\.isOnDisk).map(\.id)
        state.refreshLibrary()
        defer {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            for part in helperParts where !hadParts.contains(part.id) { try? FileManager.default.removeItem(at: part.localURL) }
            center.clearPose()
            state.refreshLibrary()
        }
        let model = try #require(center.installed.first { $0.id == file.path })
        if center.engineBinary == nil { center.engineBinary = EngineBinary(url: URL(fileURLWithPath: "/usr/bin/true"), origin: .custom, version: nil) }
        try seedPictures()
        center.select(model)
        let pictures = center.pictures.filter { !$0.isClip }
        let person = try #require(pictures.first), posed = try #require(pictures.dropFirst().first)
        center.selectedPictureID = person.id
        center.startFrom(person)
        center.draft = "photo of the same woman in the same living room, standing, one arm raised, a hand on her hip"

        func takePose() async throws {
            center.takePose(from: posed)
            // Read in a moment, or refused when nobody is in the picture.
            for _ in 0..<40 where center.poseSketch == nil && center.poseGuide != nil { try await Task.sleep(for: .milliseconds(100)) }
            if center.poseGuide == nil {
                center.poseGuide = ImagePose(pictureID: posed.id)
                center.lastError = nil
            }
        }

        // Nothing fetched yet: the model can only draw over the picture, and is offered the files.
        if hadParts.isEmpty {
            try await takePose()
            try await render(window(.images), width: 1120, height: 760, name: "62-pose-files-to-get")
        }
        for part in helperParts where !part.isOnDisk { try placeholder(at: part.localURL, bytes: part.bytes) }
        state.refreshLibrary()
        try await takePose()
        try await render(window(.images), width: 1120, height: 760, name: "62-pose-and-likeness")
        try await render(window(.images), width: 1120, height: 760, name: "62-pose-and-likeness-dark", appearance: .darkAqua)
        try await render(window(.images), width: 900, height: 600, name: "62-pose-and-likeness-small-window")
        center.selectedPictureID = posed.id
        try await render(window(.images), width: 1120, height: 760, name: "62-pose-picture-shown")
        try await render(window(.imageModels), width: 1120, height: 760, name: "62-pose-image-models")
        center.draft = ""

        center.clearPose()
        (state.settings, center.engineBinary, center.startingPoint, center.selectedPictureID) = (before.settings, before.engine, before.start, before.selected)
    }

    /// The Images window with a picture that one model edits before another draws over it, and with several pictures asked for at once.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil)) func renderBatches() async throws {
        _ = NSApplication.shared
        let state = AppState.shared, center = state.images
        let before = (settings: state.settings, engine: center.engineBinary, start: center.startingPoint, selected: center.selectedPictureID)
        func placeholder(at url: URL, bytes: Int64) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(bytes))
            try handle.close()
        }
        let painterSpec = ImageModelSpec(bytes: 6_940_000_000, family: .sdxl, precision: "fp16")
        let painterPath = "A Batch Test - sdxl/realPhoto_ponyV04.safetensors"
        let painterFile = AppPaths.imageModels.appendingPathComponent(painterPath)
        try placeholder(at: painterFile, bytes: painterSpec.bytes)
        ImageLibrary.record(ImageDownloadRecord(name: "realPhoto_ponyV04", source: "Hugging Face", spec: painterSpec), forRelativePath: painterPath)
        let editorSpec = ImageModelSpec(bytes: 4_300_000_000, family: .flux2Klein4B, precision: "Q8_0")
        let editorPath = "A Batch Test - klein/flux-2-klein-4b-Q8_0.gguf"
        let editorFile = AppPaths.imageModels.appendingPathComponent(editorPath)
        try placeholder(at: editorFile, bytes: editorSpec.bytes)
        ImageLibrary.record(ImageDownloadRecord(name: "FLUX.2 klein 4B", source: "Hugging Face", spec: editorSpec), forRelativePath: editorPath)
        let parts = ImageFamily.flux2Klein4B.companions
        let hadParts = parts.filter(\.isOnDisk).map(\.id)
        for part in parts where !part.isOnDisk { try placeholder(at: part.localURL, bytes: part.bytes) }
        state.refreshLibrary()
        func tidy() {
            (center.editsFirst, center.batchKind, center.batchLines, center.batchSetting, center.draft) = (false, .one, "", .seed, "")
            center.showJob(nil)
        }
        defer {
            try? FileManager.default.removeItem(at: painterFile.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: editorFile.deletingLastPathComponent())
            for part in parts where !hadParts.contains(part.id) { try? FileManager.default.removeItem(at: part.localURL) }
            tidy()
            state.refreshLibrary()
        }
        let painter = try #require(center.installed.first { $0.id == painterFile.path })
        let editor = try #require(center.installed.first { $0.id == editorFile.path })
        if center.engineBinary == nil { center.engineBinary = EngineBinary(url: URL(fileURLWithPath: "/usr/bin/true"), origin: .custom, version: nil) }
        try seedPictures()
        center.select(painter)
        center.clearPose()
        let person = try #require(center.pictures.first { !$0.isClip })
        center.selectedPictureID = person.id
        center.startFrom(person)

        // Edited first by the model made for editing, then drawn over by the chosen one.
        center.editsFirst = true
        #expect(center.editor(for: painter)?.id == editor.id)
        center.draft = "now standing by the window, one hand on the frame"
        try await render(window(.images), width: 1120, height: 760, name: "65-edit-first")
        try await render(window(.images), width: 1120, height: 760, name: "65-edit-first-dark", appearance: .darkAqua)
        try await render(window(.images), width: 900, height: 600, name: "65-edit-first-small-window")

        // Several at once: a list, and a setting moved in steps.
        center.batchKind = .lines
        center.batchLines = "standing by the window\nsitting on the floor with a book\nlying on the sofa\nreaching for the top shelf"
        center.draft = "the same woman, now"
        try await render(ImageBatchOptions(model: painter), width: 360, height: 400, name: "66-batch-lines")
        try await render(window(.images), width: 1120, height: 760, name: "66-batch-window")
        center.batchKind = .stepped
        center.batchSetting = .finish
        try await render(ImageBatchOptions(model: painter), width: 360, height: 400, name: "66-batch-stepped")
        try await render(ImageBatchOptions(model: painter), width: 360, height: 400, name: "66-batch-stepped-dark", appearance: .darkAqua)
        center.batchSetting = .seed
        try await render(ImageBatchOptions(model: painter), width: 360, height: 300, name: "66-batch-tries")
        center.batchKind = .one
        try await render(ImageBatchOptions(model: painter), width: 360, height: 140, name: "66-batch-one")

        // One of several on its way.
        var request = center.request(prompt: "the same woman, now sitting on the floor with a book", for: editor)
        request.basis = ImageBasis(pictureID: person.id, use: .keep)
        center.showJob(ImageCenter.Job(request: request, modelName: editor.name, progress: ImageProgress(stage: .drawing(step: 3, of: 4)),
                                       part: ImageCenter.Part(place: 2, count: 8, note: "\(editor.name) changes the picture")))
        try await render(window(.images), width: 1120, height: 760, name: "66-batch-being-made")
        tidy()

        (state.settings, center.engineBinary, center.startingPoint, center.selectedPictureID) = (before.settings, before.engine, before.start, before.selected)
    }

    /// A pose put in words: the editor behind the Pose button, and the strip above the prompt once the figure is set.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil)) func renderDescribedPose() async throws {
        _ = NSApplication.shared
        let state = AppState.shared, center = state.images
        let before = (settings: state.settings, engine: center.engineBinary, start: center.startingPoint, selected: center.selectedPictureID, helpers: center.helperPartsHere)
        let spec = ImageModelSpec(bytes: 6_940_000_000, family: .sdxl, precision: "fp16")
        let relative = "A Pose Test - sdxl/realPhoto_ponyV04.safetensors"
        let file = AppPaths.imageModels.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(spec.bytes))
        try handle.close()
        ImageLibrary.record(ImageDownloadRecord(name: "realPhoto_ponyV04", source: "Hugging Face", spec: spec), forRelativePath: relative)
        state.refreshLibrary()
        defer {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            center.clearPose()
            center.poseError = nil
            center.draft = ""
            center.helperPartsHere = before.helpers
            state.refreshLibrary()
            (state.settings, center.engineBinary, center.startingPoint, center.selectedPictureID) = (before.settings, before.engine, before.start, before.selected)
        }
        let painter = try #require(center.installed.first { $0.id == file.path })
        if center.engineBinary == nil { center.engineBinary = EngineBinary(url: URL(fileURLWithPath: "/usr/bin/true"), origin: .custom, version: nil) }
        try seedPictures()
        center.select(painter)
        center.clearStartingPoint()
        center.clearPose()
        // The pose files count as here, so that the strip shows how firmly the pose is held.
        for part in ImageHelper.pose.parts(for: .sdxl) { center.helperPartsHere.insert(part.id) }
        state.settings.images.shape = .portrait

        // Before anything is described: the figure stands, dimmed, with the menus to set it by hand.
        try await render(PoseEditor(model: painter), width: 470, height: 400, name: "67-pose-editor-empty")
        try await render(window(.images), width: 1120, height: 760, name: "67-pose-button")

        // Set from words.
        center.setPose(PoseDescription(body: .sitting, facing: .frontLeft, leftArm: .toFace, rightLeg: .crossed),
                       words: "sitting on a chair, legs crossed, one hand at her chin")
        center.draft = "photo of a woman in a grey suit sitting on a wooden chair, legs crossed, one hand at her chin, studio"
        try await render(PoseEditor(model: painter), width: 470, height: 400, name: "67-pose-editor")
        try await render(PoseEditor(model: painter), width: 470, height: 400, name: "67-pose-editor-dark", appearance: .darkAqua)
        try await render(window(.images), width: 1120, height: 760, name: "67-pose-described")
        try await render(window(.images), width: 900, height: 600, name: "67-pose-described-small-window")

        // The chat model's answer had no pose in it.
        center.poseError = "The pose was not set: Qwen3 4B did not answer with a pose. Try again, say it another way, or set the pose by hand."
        try await render(PoseEditor(model: painter), width: 470, height: 420, name: "67-pose-editor-error")
        center.poseError = nil

        // Set by hand, lying down, in a wide picture.
        state.settings.images.shape = .landscape
        center.clearPose()
        center.setPose(PoseDescription(body: .lyingSide, rightArm: .proppingHead, leftArm: .inLap, leftLeg: .bent))
        try await render(PoseEditor(model: painter), width: 470, height: 400, name: "67-pose-editor-lying")
        try await render(window(.images), width: 1120, height: 760, name: "67-pose-by-hand")
    }

    /// The Images window while the chat model rewrites a prompt for the image model, and with the prompt it wrote.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil)) func renderPromptRewrite() async throws {
        _ = NSApplication.shared
        let state = AppState.shared, center = state.images
        let before = (settings: state.settings, engine: center.engineBinary, start: center.startingPoint, selected: center.selectedPictureID)
        func placeholder(at url: URL, bytes: Int64) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(bytes))
            try handle.close()
        }
        let spec = ImageModelSpec(bytes: 6_940_000_000, family: .sdxl, precision: "fp16")
        let relative = "A Prompt Test - sdxl/realPhoto_ponyV04.safetensors"
        let file = AppPaths.imageModels.appendingPathComponent(relative)
        try placeholder(at: file, bytes: spec.bytes)
        ImageLibrary.record(ImageDownloadRecord(name: "realPhoto_ponyV04", source: "Hugging Face", spec: spec), forRelativePath: relative)
        // A chat model to write with. It is a file of the right size and no more, which is all that is asked of it here.
        let writerFile = AppPaths.models.appendingPathComponent("A Prompt Test/Qwen3-4B-Q4_K_M.gguf")
        try placeholder(at: writerFile, bytes: 2_500_000_000)
        // The start of a model file with nothing in it: the mark, the version, and no tensors or keys.
        let start = [UInt32(0x4655_4747), 3, 0, 0, 0, 0].reduce(into: Data()) { data, value in withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let handle = try FileHandle(forWritingTo: writerFile)
        try handle.write(contentsOf: start)
        try handle.close()
        state.refreshLibrary()
        defer {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: writerFile.deletingLastPathComponent())
            center.scriptedPromptWriter = nil
            state.refreshLibrary()
        }
        let model = try #require(center.installed.first { $0.id == file.path })
        if center.engineBinary == nil { center.engineBinary = EngineBinary(url: URL(fileURLWithPath: "/usr/bin/true"), origin: .custom, version: nil) }
        try seedPictures()
        center.select(model)
        center.clearStartingPoint()
        center.clearPose()
        let writer = try #require(state.chatModels.first { $0.url.lastPathComponent == writerFile.lastPathComponent })
        state.settings.selectedModelPath = writer.id

        center.draft = "a red-haired woman in a green turtleneck reading on a sofa, evening"
        try await render(window(.images), width: 1120, height: 760, name: "63-prompt-typed")

        var isHeld = true
        center.scriptedPromptWriter = { _ in
            while isHeld { try await Task.sleep(for: .milliseconds(50)) }
            return "1girl, solo, long red hair, green turtleneck sweater, sitting on sofa, reading book, living room, evening, warm lamp light, photo, realistic"
        }
        center.rewriteDraft()
        try await render(window(.images), width: 1120, height: 760, name: "63-prompt-being-rewritten")
        isHeld = false
        for _ in 0..<100 where center.rewrite != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(center.showsRewritten)
        try await render(window(.images), width: 1120, height: 760, name: "63-prompt-rewritten")
        try await render(window(.images), width: 1120, height: 760, name: "63-prompt-rewritten-dark", appearance: .darkAqua)
        try await render(window(.images), width: 900, height: 600, name: "63-prompt-rewritten-small-window")
        center.putBackDraft()

        // Several versions to choose among: laid out above the prompt, with what was typed still in it.
        center.scriptedPromptWriter = { _ in
            """
            1. 1girl, solo, long red hair, green turtleneck sweater, sitting on sofa, reading book, living room, evening, warm lamp light, photo, realistic
            2. 1girl, solo, red hair, green turtleneck, curled up on sofa, open book, window behind, blue dusk light, lamp glow, close-up, photo, realistic
            3. 1girl, solo, red hair in a bun, green turtleneck, lying on sofa, reading, blanket, bookshelf, evening, soft shadows, wide shot, photo, realistic
            """
        }
        center.rewriteDraft(versions: ImageCenter.versionCount)
        for _ in 0..<100 where center.rewrite != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(center.offersVersions)
        try await render(window(.images), width: 1120, height: 760, name: "64-prompt-versions")
        try await render(window(.images), width: 1120, height: 760, name: "64-prompt-versions-dark", appearance: .darkAqua)
        try await render(window(.images), width: 900, height: 600, name: "64-prompt-versions-small-window")
        center.choose(version: 1)
        try await render(window(.images), width: 1120, height: 760, name: "64-prompt-version-chosen")
        center.putBackDraft()
        center.draft = ""

        (state.settings, center.engineBinary, center.startingPoint, center.selectedPictureID) = (before.settings, before.engine, before.start, before.selected)
    }

    /// A message and a picture that have to wait before there is an engine for them.
    @Test func renderWaiting() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        var conversation = Conversation()
        conversation.title = "A picnic in the hills"
        conversation.messages = [ChatMessage(role: .user, content: "What should we bring for a picnic in the hills?"), ChatMessage(role: .assistant, content: "")]
        state.conversations.insert(conversation, at: 0)
        (state.selectedConversationID, state.generatingConversationID) = (conversation.id, conversation.id)
        let request = ImageRequest(prompt: "a red fox in fresh snow", width: 1024, height: 768, steps: 4, guidance: 1, seed: 1)
        state.images.showJob(ImageCenter.Job(request: request, modelName: "flux-2-klein-4b"))
        state.waiting = [.chat: NoRoom(user: .workflow), .picture: NoRoom(user: .automation)]
        try await render(window(.chat), width: 1080, height: 700, name: "50-message-waiting")
        try await render(window(.images), width: 1120, height: 760, name: "50-picture-waiting")
        (state.waiting, state.generatingConversationID) = ([:], nil)
        state.images.showJob(nil)
        state.deleteConversation(conversation.id)
    }

    /// The list of downloads in Models: some under way, one that stopped, and what got done.
    @Test func renderDownloads() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let (before, beforeImages) = (state.browserSource, state.imageBrowserSource)
        (state.browserSource, state.imageBrowserSource) = (.downloads, .downloads)
        try await render(window(.models), width: 1080, height: 700, name: "68-downloads-none")

        let start = Date().addingTimeInterval(-600)
        state.downloads = [
            "a": DownloadState(written: 2_000_000_000, total: 4_700_000_000, bytesPerSecond: 12_300_000,
                               name: "Qwen3-4B-Instruct-2507 · Q4_K_M", kind: "Chat model from Hugging Face", started: start),
            "b": DownloadState(written: 1_100_000_000, total: 10_200_000_000, bytesPerSecond: 8_600_000,
                               name: "FLUX.2-klein-4B · Q8_0", kind: "Image model from Hugging Face, with the 2 parts it needs", started: start.addingTimeInterval(60)),
            "c": DownloadState(status: .failed("The connection was lost while downloading."), written: 3_300_000_000, total: 6_900_000_000,
                               name: "RealVisXL V4.0", kind: "Image model from Hugging Face", started: start.addingTimeInterval(120)),
            "d": DownloadState(status: .failed("Not enough disk space: this needs 22.4 GB and 9.8 GB is free."), total: 22_400_000_000,
                               name: "Meta-Llama-3.1-70B-Instruct · Q2_K", kind: "Chat model from Hugging Face", started: start.addingTimeInterval(180)),
            "e": DownloadState(written: 310_000_000, total: 3_400_000_000, bytesPerSecond: 0,
                               name: "Likeness files for SDXL models", kind: "Lets them keep the look of the person and scene in a picture", started: start.addingTimeInterval(240)),
        ]
        state.images.engineInstall = .downloading(0.62)
        state.finishedDownloads = [
            FinishedDownload(id: "f", name: "Pixel Art Redmond", kind: "Add-on for DreamShaper 8", bytes: 151_000_000, finished: start.addingTimeInterval(400)),
            FinishedDownload(id: "g", name: "DreamShaper 8", kind: "Image model from Hugging Face", bytes: 2_130_000_000, finished: start.addingTimeInterval(300)),
        ]
        try await render(window(.models), width: 1080, height: 700, name: "68-downloads")
        try await render(window(.models), width: 1080, height: 700, name: "68-downloads-dark", appearance: .darkAqua)
        try await render(window(.models), width: 900, height: 600, name: "68-downloads-small-window")
        try await render(window(.imageModels), width: 1080, height: 700, name: "68-downloads-image-models")

        (state.downloads, state.finishedDownloads, state.images.engineInstall) = ([:], [], .idle)
        (state.browserSource, state.imageBrowserSource) = (before, beforeImages)
    }

    /// The steps of a workflow that work with files: test data, files put together, and a PDF summarized. The files are real, in a
    /// folder of the render's own, and the workflows are deleted again when the pictures are taken.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil)) func renderFileSteps() async throws {
        _ = NSApplication.shared
        let state = AppState.shared, center = state.workflows
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("speedracer-shots-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let (models, selected) = (state.installed, center.selectedID)
        var made: [UUID] = []
        defer {
            try? FileManager.default.removeItem(at: scratch)
            state.installed = models
            (center.scriptedWriter, center.testDataSeed) = (nil, nil)
        }
        func shot(_ name: String, width: CGFloat = 1080, height: CGFloat = 760, appearance: NSAppearance.Name = .aqua) async throws {
            try await render(window(.workflows), width: width, height: height, name: name, appearance: appearance)
        }
        func page(_ name: String, height: CGFloat) async throws {
            guard let workflow = center.selected else { return }
            try await render(WorkflowSetupView(workflow: workflow), width: 820, height: height, name: name)
        }
        func settled() async throws { for _ in 0..<600 where center.working != nil { try await Task.sleep(for: .milliseconds(50)) } }
        // A text model to choose, as one would be there.
        let file = scratch.appendingPathComponent("writer.gguf")
        try Data("model".utf8).write(to: file)
        state.installed.append(InstalledModel(url: file, name: "Qwen3-4B-Instruct-2507 · Q4_K_M", source: "Test", architecture: "qwen3",
                                              spec: ModelSpec(bytes: 2_500_000_000), isManaged: false, task: .textGeneration))

        // Test data, and its files put together.
        center.add(.other)
        let data = try #require(center.selectedID)
        made.append(data)
        try await shot("70-files-kinds", height: 900)
        let first = try #require(center.selected?.steps[0].id)
        center.setKind(.makeTestData, of: first)
        try await shot("70-testdata-new", height: 1250)
        try await shot("70-testdata-new-small", width: 900, height: 560)
        center.updateStep(first) { step in
            step.files.path = scratch.appendingPathComponent("Customers").path
            (step.data.fileCount, step.data.minRows, step.data.maxRows, step.data.baseName) = (300, 20, 400, "customers")
            step.data.columns += [
                DataColumn(name: "city", kind: .city), DataColumn(name: "state", kind: .state), DataColumn(name: "orders", kind: .integer, low: 0, high: 60),
                DataColumn(name: "balance", kind: .decimal, low: -250, high: 5000), DataColumn(name: "joined", kind: .date),
                DataColumn(name: "plan", kind: .oneOf, words: "free, plus, team"), DataColumn(name: "invoice", kind: .pattern, words: "INV-####-??"),
            ]
        }
        try await page("70-testdata-columns", height: 1500)
        center.updateStep(first) { $0.data.format = .yaml }
        try await page("70-testdata-yaml", height: 1500)
        center.updateStep(first) { step in
            step.data.format = .csv
            step.data.columns.append(DataColumn(name: "favorite_dinosaur", kind: .written, words: "names of dinosaurs"))
        }
        try await page("70-testdata-written", height: 1900)
        center.updateStep(first) { step in
            step.data.columns.removeLast()
            (step.data.fileCount, step.data.minRows, step.data.maxRows) = (40, 20, 400)
        }
        center.addStep(.combineFiles, to: data)
        try await shot("71-combine-new", height: 1100)
        try await shot("71-combine-new-dark", height: 1100, appearance: .darkAqua)
        center.page = .general
        try await shot("71-files-name")
        center.finishSetup(of: data)
        try await shot("72-files-run-empty")
        center.testDataSeed = 4
        if let workflow = center.workflow(data) {
            center.run(workflow, with: center.input(for: workflow))
            try await settled()
            try await shot("72-files-run-finished", height: 900)
            try await shot("72-files-run-finished-dark", height: 900, appearance: .darkAqua)
            try await shot("72-files-run-finished-small", width: 900, height: 600)
        }
        center.page = .general
        try await shot("72-files-setup-general")

        // A PDF, summarized. The folder is asked for when the workflow is run.
        center.add(.other)
        let summary = try #require(center.selectedID)
        made.append(summary)
        let step = try #require(center.selected?.steps[0].id)
        center.setKind(.summarizePDF, of: step)
        try await shot("73-summary-new", height: 1150)
        center.finishSetup(of: summary)
        try await shot("73-summary-run-empty")
        let report = scratch.appendingPathComponent("Harbor Report 2026.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        if let context = CGContext(report as CFURL, mediaBox: &box, nil) {
            for number in 1...14 {
                context.beginPDFPage(nil)
                let text = NSAttributedString(string: "Page \(number) of the harbor report. Cargo rose by a tenth.", attributes: [.font: NSFont.systemFont(ofSize: 11)])
                CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text), CFRange(location: 0, length: 0), CGPath(rect: box.insetBy(dx: 54, dy: 54), transform: nil), nil), context)
                context.endPDFPage()
            }
            context.closePDF()
        }
        center.inputs[summary] = .init(places: [step.uuidString: report.path])
        try await shot("73-summary-run-chosen")
        center.scriptedWriter = { _ in
            """
            The harbor authority's report for 2026 says the port had its busiest year since it was rebuilt, and asks the council for money to dredge the north channel.

            - **Cargo rose by a tenth**, to 2.4 million tonnes, most of it grain and timber.
            - **Two new berths opened** in May, which ended the queue of ships at anchor.
            - **The north channel is silting up** faster than expected, and large ships now wait for the tide.

            **To decide:** whether to fund the dredging, at 3.1 million, before the autumn storms.
            """
        }
        if let workflow = center.workflow(summary) {
            center.run(workflow, with: center.input(for: workflow))
            try await settled()
            try await shot("73-summary-run-finished", height: 900)
        }
        for id in made { try await center.delete(id) }
        center.selectedID = selected
    }

    /// The tags models carry on the hub: on models that are here, and as a filter when looking for more.
    @Test func renderTags() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        state.browserSource = .installed
        try await render(window(.models), width: 1180, height: 700, name: "50-tags-installed")
        state.imageBrowserSource = .installed
        try await render(window(.imageModels), width: 1180, height: 700, name: "50-tags-image-models")
        guard let hub = state.settings.repositories.first(where: { $0.kind == .huggingFace }) else { return }
        state.browserSource = .repository(hub.id)
        try await render(window(.models), width: 1180, height: 760, name: "51-tags-hub", wait: 8)
        try await render(window(.models), width: 1180, height: 760, name: "51-tags-hub-dark", wait: 8, appearance: .darkAqua)
        state.imageBrowserSource = .repository(hub.id)
        try await render(window(.imageModels), width: 1180, height: 760, name: "51-tags-image-hub", wait: 8)
        for purpose in ImageModelPurpose.allCases {
            state.showImageModelSearch(for: purpose)
            try await render(window(.imageModels), width: 1180, height: 760, name: "51-tags-image-hub-\(purpose.rawValue)", wait: 8)
        }
        state.browserSource = .installed
        state.imageBrowserSource = .installed
    }

    @Test func renderWindows() async throws {
        _ = NSApplication.shared
        let state = AppState.shared

        // An empty chat shows the welcome screen; the seeded conversation shows message rendering.
        state.newConversation()
        try await render(ChatView(), width: 840, height: 640, name: "1-welcome")
        if let seeded = state.conversations.first(where: { !$0.messages.isEmpty }) {
            state.selectedConversationID = seeded.id
            try await render(window(.chat), width: 1080, height: 700, name: "2-chat")
            try await render(window(.chat), width: 1080, height: 700, name: "2-chat-dark", appearance: .darkAqua)
        }
        try await render(window(.models), width: 1180, height: 700, name: "3-browser-installed")

        if let hub = state.settings.repositories.first(where: { $0.kind == .huggingFace }) {
            try await render(RepositoryPane(config: hub), width: 980, height: 700, name: "4-hub-search", wait: 6)
            var model = RepoModel(id: "bartowski/Meta-Llama-3.1-8B-Instruct-GGUF", repositoryID: hub.id,
                                  name: "Meta-Llama-3.1-8B-Instruct-GGUF", author: "bartowski")
            model.parameterCount = 8e9
            try await render(ModelDetailView(model: model, config: hub), width: 760, height: 1100, name: "5-hub-detail", wait: 8)
            try await render(ModelDetailView(model: model, config: hub), width: 760, height: 1100, name: "5-hub-detail-dark", wait: 8, appearance: .darkAqua)
            var big = RepoModel(id: "bartowski/Meta-Llama-3.1-70B-Instruct-GGUF", repositoryID: hub.id,
                                name: "Meta-Llama-3.1-70B-Instruct-GGUF", author: "bartowski")
            big.parameterCount = 70e9
            try await render(ModelDetailView(model: big, config: hub), width: 760, height: 1100, name: "6-hub-detail-too-big", wait: 8)
        }
        if let hub = state.settings.repositories.first(where: { $0.kind == .huggingFace }) {
            // A repository that ships helper files beside a model too large for most Macs.
            var model = RepoModel(id: "unsloth/Qwen4-35B-A3B-GGUF", repositoryID: hub.id, name: "Qwen4-35B-A3B-GGUF", author: "unsloth")
            model.parameterCount = 35e9
            try await render(ModelDetailView(model: model, config: hub), width: 760, height: 900, name: "9-helper-files-hidden", wait: 8)
        }
        try await seedAutomations()
        try await render(window(.automations), width: 1040, height: 680, name: "10-automations")
        try await render(window(.automations), width: 1040, height: 680, name: "10-automations-dark", appearance: .darkAqua)
        if let first = state.automations.automations.first {
            try await render(AutomationDetail(automation: first, initialTab: .setup), width: 780, height: 1500, name: "11-automation-setup")
            try await render(AutomationDetail(automation: first, initialTab: .setup), width: 780, height: 1500, name: "11-automation-setup-dark", appearance: .darkAqua)
        }
        for (index, automation) in state.automations.automations.dropFirst().enumerated() {
            try await render(AutomationDetail(automation: automation, initialTab: .runs), width: 780, height: 560, name: "12-automation-runs-\(index + 1)")
        }
        try await render(AutomationDetail(automation: Automation(name: "New Automation")), width: 780, height: 1300, name: "13-new-automation")
        try await render(LoginSettings(), width: 560, height: 440, name: "14-logins")
        try await render(LoginEditor(draft: LoginDraft()), width: 500, height: 470, name: "15-add-login")
        var formDraft = LoginDraft()
        formDraft.kind = .form
        try await render(LoginEditor(draft: formDraft), width: 500, height: 560, name: "15-add-login-form")
        try await render(SettingsView(), width: 680, height: 500, name: "7-settings")
        try await render(ModelSettings(), width: 560, height: 1000, name: "7-settings-model")
        try await render(ImageEngineSettings(), width: 560, height: 900, name: "7-settings-images")
        try await render(PhoneSettingsTab(), width: 560, height: 500, name: "7-settings-phone-off")
        try await render(ModelSettings(), width: 560, height: 1000, name: "7-settings-model-dark", appearance: .darkAqua)
        let blank = RepositoryConfig(name: "", kind: .huggingFace, location: "https://")
        try await render(RepositoryEditor(original: blank) { _ in }, width: 480, height: 300, name: "8-add-repository")
        try await render(GlossaryView(), width: 460, height: 1900, name: "16-glossary")
    }
}
