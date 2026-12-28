import AppKit
import Foundation
import ImageIO
import SpeedRacerCore

/// The Images tab of the page a phone opens: everything the Images window can set and do, asked for over the network.
///
/// The page keeps the prompt that is typed on the phone. Everything else is the app's own: the chosen model, the starting
/// picture, the pose, the options and the gallery are the ones the window shows, so the two stay in step.
extension PhoneAccess {
    private static let done = WebResponse.json(["ok": true])
    private static let noPicture = WebResponse.problem(404, "That picture is no longer in the gallery.")
    private static let noModel = WebResponse.problem(409, "Choose an image model first.")

    /// Answers a request about pictures. The phone has been let in by now.
    func pictureAnswer(_ request: WebRequest) async -> WebResponse {
        let app = AppState.shared, images = app.images
        let fields = request.fields
        switch (request.method, request.path) {
        case ("GET", "/api/pictures"): return .json(pictures())
        case ("GET", "/api/pictures/choices"): return .json(Self.choices)
        case ("POST", "/api/pictures/make"): return make(fields)
        case ("POST", "/api/pictures/stop"):
            images.cancel()
            return Self.done
        case ("POST", "/api/pictures/model"):
            guard let model = images.installed.first(where: { $0.id == fields["id"] as? String }) else { return .problem(404, "That model is no longer on the Mac.") }
            images.select(model)
            return Self.done
        case ("POST", "/api/pictures/shape"):
            guard let shape = (fields["shape"] as? String).flatMap(ImageShape.init(rawValue:)) else { return .problem(400, "There is no such shape.") }
            app.settings.images.shape = shape
            return Self.done
        case ("POST", "/api/pictures/length"):
            guard let seconds = fields["seconds"] as? Int, ClipLength.choices.contains(seconds) else { return .problem(400, "There is no such length.") }
            app.settings.images.clipSeconds = seconds
            return Self.done
        case ("POST", "/api/pictures/start"):
            guard let text = fields["id"] as? String else {
                images.clearStartingPoint()
                return Self.done
            }
            guard let picture = picture(text) else { return Self.noPicture }
            images.startFrom(picture)
            return Self.done
        case ("POST", "/api/pictures/start/set"): return setStart(fields)
        case ("POST", "/api/pictures/keep"):
            guard let model = images.modelsThatKeep.first(where: { $0.id == fields["model"] as? String }) else {
                return .problem(404, "That model is no longer on the Mac, or cannot keep a picture's person and scene.")
            }
            guard images.startingPicture != nil else { return .problem(409, "There is no picture to start from.") }
            images.keep(with: model)
            return Self.done
        case ("POST", "/api/pictures/add"): return await add(request)
        case ("POST", "/api/pictures/use"):
            guard let way = (fields["way"] as? String).flatMap(ImageCenter.StartingWay.init(rawValue:)), let model = app.selectedImageModel,
                  images.startingWays(for: model).contains(way) else { return .problem(400, "The picture cannot be used that way with this model.") }
            images.setStartingWay(way)
            return Self.done
        case ("POST", "/api/pictures/delete"):
            guard let picture = picture(fields["id"] as? String) else { return Self.noPicture }
            images.delete(picture)
            smallPictures.removeObject(forKey: picture.id.uuidString as NSString)
            return Self.done
        case ("POST", "/api/pictures/reuse"):
            guard let picture = picture(fields["id"] as? String) else { return Self.noPicture }
            guard !picture.isAdded else { return .problem(400, "A picture of your own has no prompt or settings to use again.") }
            // The prompt goes back to the phone, which keeps its own. The one being written in the window is left alone.
            images.reuseSettings(of: picture, fillsDraft: false)
            return .json(["prompt": picture.request.prompt])
        case ("POST", "/api/pictures/options"): return setOptions(fields)
        case ("POST", "/api/pictures/several"): return setSeveral(fields)
        case ("POST", "/api/pictures/pose"): return setPose(fields)
        case ("POST", "/api/pictures/addon"): return setAddOn(fields)
        case ("POST", "/api/pictures/helper"): return getHelper(fields)
        case ("POST", "/api/pictures/unload"):
            images.unloadModel()
            return Self.done
        case ("POST", "/api/pictures/rewrite"): return rewrite(fields)
        case ("POST", "/api/pictures/rewrite/stop"):
            images.cancelRewrite()
            return Self.done
        case ("GET", "/picture"): return pictureFile(request)
        case ("GET", "/clip"):
            guard let picture = picture(request.query["id"]), let clip = picture.clipURL else { return .problem(404, "That clip is no longer in the gallery.") }
            guard var response = WebResponse.keptFile(clip, type: "video/mp4", range: request.headers["range"]) else { return .problem(404, "That clip could not be read.") }
            if request.query["save"] != nil { response.headers["Content-Disposition"] = Self.attachment(named: picture.suggestedFileName) }
            return response
        case ("GET", "/picture/preview"):
            guard let preview = (images.nextJob ?? images.job)?.preview else { return .problem(404, "There is no picture on its way.") }
            return WebResponse(type: "image/png", body: preview)
        case ("GET", "/pose/sketch"):
            guard let sketch = images.poseSketchFile(for: app.selectedImageModel) else { return .problem(404, "There is no pose to show.") }
            return WebResponse(type: "image/png", body: sketch)
        default:
            return .problem(404, "There is nothing at that address.")
        }
    }

    func picture(_ text: String?) -> GeneratedImage? {
        guard let id = text.flatMap(UUID.init(uuidString:)) else { return nil }
        return AppState.shared.images.pictures.first { $0.id == id }
    }

    /// The most pictures of the gallery the page is told of, newest first.
    static let galleryLimit = 90

    // MARK: What the page is told

    /// Why a picture cannot be asked for right now. `nil` when one can.
    private func pictureProblem() -> String? {
        let app = AppState.shared, images = app.images
        if images.engineBinary == nil { return "The image engine is not installed yet. Install it on the Mac in Settings → Images." }
        if images.installed.isEmpty { return "There is no image model on the Mac yet. Find one under Models." }
        guard let model = app.selectedImageModel else { return "Choose a model above." }
        if !model.isReady { return "\(model.name) needs shared parts that are not on the Mac. Get them under Models." }
        if images.lacksStartingPicture(model) { return "\(model.name) changes a picture. Add a photo, or open a picture below and choose Start From This." }
        if let helper = images.missingHelpers(for: model).first { return "\(model.name) needs the \(helper.label.lowercased()) files to follow the pose. Get them above, or clear the pose." }
        return nil
    }

    /// The parts a pose is made of and the looks a picture on its way can have, which never change: asked for once.
    private static let choices: [String: Any] = {
        func row<Value: CaseIterable & RawRepresentable & PoseLabeled>(_ key: String, _ title: String, _: Value.Type) -> [String: Any] where Value.RawValue == String {
            ["key": key, "title": title, "options": Value.allCases.map { ["id": $0.rawValue, "label": $0.label] }]
        }
        return [
            "pose": [
                row("body", "Body", PoseDescription.Body.self), row("facing", "Facing", PoseDescription.Facing.self),
                row("shot", "Shows", PoseDescription.Shot.self), row("head", "Head", PoseDescription.Head.self),
                row("right_arm", "Right arm", PoseDescription.Arm.self), row("left_arm", "Left arm", PoseDescription.Arm.self),
                row("right_leg", "Right leg", PoseDescription.Leg.self), row("left_leg", "Left leg", PoseDescription.Leg.self),
            ],
            "looks": ImagePreviewLook.allCases.map { ["id": $0.rawValue, "label": $0.label] },
            "versions": ImageCenter.versionCount,
        ]
    }()

    /// A value as JSON holds it, for what is encoded to JSON already.
    private static func object<Value: Encodable>(_ value: Value) -> Any {
        (try? JSONEncoder().encode(value)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? NSNull()
    }

    /// How a download that the page can start is getting on. `nil` when it is not under way and has not failed.
    static func download(_ id: String) -> Any {
        guard let state = AppState.shared.downloads[id] else { return NSNull() }
        var failed: Any = NSNull()
        if case .failed(let message) = state.status { failed = message }
        return ["id": id, "fraction": state.fraction, "text": state.progressText, "failed": failed] as [String: Any]
    }

    private func pictures() -> [String: Any] {
        let app = AppState.shared, images = app.images
        let model = app.selectedImageModel
        let settings = app.settings.images
        var job: Any = NSNull()
        if let current = images.nextJob ?? images.job {
            let isWaiting = images.nextJob != nil
            job = [
                "prompt": current.request.prompt, "model": current.modelName,
                "label": app.waiting[.picture]?.waiting ?? (isWaiting ? "Waiting: a workflow is running" : current.progress.label(isClip: current.request.isClip)),
                "fraction": (isWaiting ? nil : current.progress.fraction) ?? NSNull(),
                // Changes with each new look at the picture, so the page knows when to fetch it again.
                "preview": (isWaiting ? nil : current.preview.map { "\($0.count)-\(current.progress.label.hashValue)" }) ?? NSNull(),
                "width": current.request.width, "height": current.request.height,
                "workflow": current.workflowName ?? NSNull(),
                // Which of several pictures it is, when more than one is made at a time.
                "part": current.part?.label ?? NSNull(),
            ] as [String: Any]
        }
        let makesClips = model?.spec.family.makesVideo == true
        let product = model?.spec.family.product ?? "picture"
        let asked = model.map { images.variations(of: "", for: $0).count } ?? 1
        var answer: [String: Any] = [
            "models": images.installed.map { ["id": $0.id, "name": $0.name + ($0.isReady ? "" : " (needs parts)")] },
            "model": model?.id ?? NSNull(),
            "shapes": ImageShape.allCases.map { shape -> [String: Any] in
                let size = model.map { shape.size(for: $0.spec) }
                return ["id": shape.rawValue, "label": size.map { "\(shape.label) · \($0.width) × \($0.height)" } ?? shape.label]
            },
            "shape": (model.flatMap { images.lockedShape(for: $0) } ?? settings.shape).rawValue,
            "shapeLocked": model.flatMap { images.lockedShape(for: $0) } != nil,
            "makesClips": makesClips,
            "product": product,
            "lengths": ClipLength.choices.map { ["id": $0, "label": ClipLength.label(seconds: $0)] as [String: Any] },
            "length": settings.clipSeconds,
            "problem": pictureProblem() ?? NSNull(),
            "canMake": images.canGenerate,
            // How many pictures the button makes as things stand, and whether each line of a list is a prompt by itself.
            "asked": asked,
            "linesAlone": images.batchKind == .lines && !ImageBatch.lines(of: images.batchLines).isEmpty,
            // The chat model that can rewrite the prompt for the image model, when both are chosen, and whether it is at it.
            "writer": (model == nil ? nil : app.selectedModel?.name) ?? NSNull(),
            "canRewrite": images.canRewrite,
            "rewriting": images.rewrite?.stage ?? NSNull(),
            // The last prompt that the page asked to have rewritten, by the number its request was given.
            "rewrite": lastRewrite ?? NSNull(),
            "error": images.lastError ?? NSNull(),
            "job": job,
            "start": start(for: model),
            "pose": pose(for: model),
            "options": options(for: model),
            "several": model.map { several(for: $0) } ?? NSNull(),
            "addOns": model.map { addOns(for: $0) } ?? NSNull(),
            "helpers": model.map { helpers(for: $0) } ?? [:],
            "footer": PictureText.footers(app, prompt: "").last ?? "",
            "engine": engine(),
            // How the Mac shows a picture that is on its way, which a phone that has not chosen for itself does too.
            "previewLook": settings.previewLook.rawValue,
            "startID": images.startingPoint?.pictureID.uuidString ?? NSNull(),
            "poseID": images.posePicture?.id.uuidString ?? NSNull(),
            "total": images.pictures.count,
        ]
        let here = Dictionary(images.pictures.map { ($0.id, $0.isClip) }, uniquingKeysWith: { first, _ in first })
        answer["pictures"] = images.pictures.prefix(Self.galleryLimit).map { picture -> [String: Any] in
            let origin = picture.request.basis.flatMap { here[$0.pictureID] == nil ? nil : $0.pictureID }
            return ["id": picture.id.uuidString, "prompt": picture.title, "model": picture.modelName,
                    // One of the user's own, which has no prompt to use again.
                    "added": picture.isAdded,
                    "seconds": picture.seconds ?? NSNull(), "width": picture.request.width, "height": picture.request.height,
                    // How long a clip plays. A picture has none.
                    "clip": picture.request.clipSeconds ?? NSNull(), "name": picture.suggestedFileName,
                    // Everything it was made with, as the window says it.
                    "facts": PictureText.facts(picture),
                    // The earlier picture it was made from, while that is still in the gallery.
                    "origin": origin?.uuidString ?? NSNull(), "originClip": origin.flatMap { here[$0] } ?? false]
        }
        return answer
    }

    /// The starting picture as the chosen model would use it, with what can be set for that.
    private func start(for model: InstalledImageModel?) -> Any {
        let images = AppState.shared.images
        guard let model, let basis = images.basis(for: model) else {
            guard let point = images.startingPicture else { return NSNull() }
            return ["id": point.id.uuidString, "use": point.isClip ? "Starts from this clip's last frame" : "Starts from this picture"]
        }
        let isClip = picture(basis.pictureID.uuidString)?.isClip == true
        let what = isClip ? "this clip's last frame" : "this picture"
        // A model that is shown the picture through its likeness files keeps its look, less exactly than one made for editing.
        let keepsLook = basis.use == .keep && !model.spec.family.keepsPersonAndScene
        let editor = images.editor(for: model), canKeep = images.canKeep(model)
        let offersLikeness = !canKeep && editor == nil && basis.use != .begin && ImageHelper.likeness.isOffered(for: model.spec.family)
        var use: String, note: String?
        if let editor {
            use = "\(editor.name) changes \(what), then \(model.name) draws over the result"
            note = "Say what should be different. Two models take turns, so this takes longer."
        } else {
            switch (basis.use, isClip) {
            case (.begin, true): use = "The clip carries on from the end of this one"
            case (.begin, false): use = "The clip begins with this picture"
            case (.keep, _): use = keepsLook ? "Keeps the look of \(what)" : "Keeps the person and scene of \(what)"
            case (.redraw, _): use = "Draws over \(what)"
            }
            if keepsLook {
                note = "Describe the whole new picture. The person, the clothes and the place come out alike, not identical."
            } else if offersLikeness {
                note = "To keep the picture's look with \(model.name), get its likeness files below."
            }
        }
        // What can be set for the way the picture is used: one slider at most.
        func slider(_ key: String, _ label: String, _ value: Double, _ range: ClosedRange<Double>, _ help: String) -> [String: Any] {
            ["key": key, "label": label, "value": value, "min": range.lowerBound, "max": range.upperBound, "help": help]
        }
        var sliders: [[String: Any]] = []
        if editor != nil {
            sliders.append(slider("finish", "Finish", images.finishChange, ImageBatch.finishRange,
                                  "How far \(model.name) may move from the edited picture. More gives more of its own look, and lets the face drift."))
        } else if basis.use == .redraw {
            sliders.append(slider("change", "Change", basis.change, ImageBasis.changeRange,
                                  "How far the new picture may move from this one. A little keeps it nearly as it is; a lot keeps only the rough layout."))
        } else if keepsLook {
            sliders.append(slider("firmness", "Keep", basis.firmness, ImageBasis.firmnessRange,
                                  "How firmly the new picture is held to this one's look. Higher keeps more, and leaves less room for what the prompt changes."))
        }
        // The other models here that could keep the person and scene: all of them when the chosen one cannot, the rest when it can.
        var keepers: [InstalledImageModel] = []
        if editor == nil, basis.use != .begin {
            if !canKeep { keepers = images.modelsThatKeep } else if basis.use == .keep { keepers = images.modelsThatKeep.filter { $0.id != model.id } }
        }
        return [
            "id": basis.pictureID.uuidString, "use": use, "note": note ?? NSNull(),
            "ways": images.startingWays(for: model).map { ["id": $0.rawValue, "label": $0.label] },
            "way": images.startingWay(for: model)?.rawValue ?? NSNull(),
            "sliders": sliders,
            "continues": images.continuesFromNewest,
            "continueLabel": basis.use == .begin ? "Carry on from each new clip" : "Continue from each new picture",
            // The models that could edit the picture first, when it is edited first and there is a choice.
            "editors": editor != nil && images.editors.count > 1 ? images.editors.map { ["id": $0.id, "name": $0.name] } : [],
            "editor": editor?.id ?? NSNull(),
            "keepers": keepers.map { ["id": $0.id, "name": "\($0.name) — \($0.spec.family.label)"] },
            // The files that would let this model keep the picture's look, when it has none and could.
            "helper": offersLikeness ? ImageHelper.likeness.rawValue : NSNull(),
        ] as [String: Any]
    }

    /// The pose the next picture is held to, and what the chat model has to do with setting one.
    private func pose(for model: InstalledImageModel?) -> Any {
        let app = AppState.shared, images = app.images
        let offered = model.map { ImageHelper.pose.isOffered(for: $0.spec.family) } ?? false
        var guide: Any = NSNull()
        if let pose = images.poseGuide, pose.described != nil || images.posePicture != nil {
            let ready = model.map { images.isReady(.pose, for: $0) } ?? false
            // Changes whenever the drawing of the pose does, so the page knows when to fetch it again.
            var sketch: Any = NSNull()
            if images.poseSketchFile(for: model) != nil {
                let shape = model.flatMap { images.lockedShape(for: $0) } ?? app.settings.images.shape
                sketch = pose.described.map { "\($0.summary)-\(shape.rawValue)-\(model?.spec.family.rawValue ?? "")" } ?? pose.pictureID.uuidString
            }
            guide = [
                "title": PictureText.poseTitle(pose, from: images.posePicture),
                "explanation": PictureText.poseExplanation(pose, with: model, in: images),
                "picture": images.posePicture?.id.uuidString ?? NSNull(),
                "words": pose.words ?? NSNull(),
                "described": pose.described.map(Self.object) ?? NSNull(),
                "summary": pose.described?.summary ?? NSNull(),
                "strength": pose.strength, "min": ImagePose.strengthRange.lowerBound, "max": ImagePose.strengthRange.upperBound,
                "ready": offered && ready,
                "sketch": sketch,
                // The file that would let this model follow the pose, when it could and has none.
                "helper": offered && !ready ? ImageHelper.pose.rawValue : NSNull(),
            ] as [String: Any]
        }
        return [
            "offered": offered,
            "guide": guide,
            // The figure as it stands before anything is set, to begin setting one by hand from.
            "plain": Self.object(PoseDescription()),
            "writer": app.selectedModel?.name ?? NSNull(),
            "canDescribe": images.canDescribePose,
            "writing": images.poseWriting.map { "\($0.writerName): \($0.stage)…" } ?? NSNull(),
            "error": images.poseError ?? NSNull(),
        ] as [String: Any]
    }

    /// The settings behind Options, as they are and as the chosen model would have them.
    private func options(for model: InstalledImageModel?) -> [String: Any] {
        let settings = AppState.shared.settings.images
        let recipe = model?.recipe ?? ImageRecipe(steps: 20, guidance: 7)
        var leaveOutNote: Any = NSNull()
        if recipe.guidanceKind != .prompt {
            leaveOutNote = "This model draws from the prompt alone, so it has no use for a list of things to avoid. Say what you do want in the prompt instead."
        } else if recipe.guidance < 2, settings.guidance == nil {
            leaveOutNote = "This model pays little attention to what is listed here: it runs with almost no guidance."
        }
        return [
            "steps": settings.steps ?? recipe.steps, "stepsMin": ImageRecipe.stepRange.lowerBound, "stepsMax": ImageRecipe.stepRange.upperBound,
            "guidance": settings.guidance ?? recipe.guidance, "guidanceMin": ImageRecipe.guidanceRange.lowerBound, "guidanceMax": ImageRecipe.guidanceRange.upperBound,
            "guidanceUsed": recipe.guidanceKind != .fixed,
            // Whether either is set away from what suits the model, which is what "Use the Model's" takes back.
            "own": settings.steps != nil || (settings.guidance != nil && recipe.guidanceKind != .fixed),
            "note": PictureText.recipeNote(recipe, isFewStep: model?.spec.isFewStep == true),
            "seed": settings.seed ?? NSNull(),
            "leaveOut": settings.negativePrompt, "leaveOutUsed": recipe.guidanceKind == .prompt, "leaveOutNote": leaveOutNote,
            "set": PictureText.optionsSet(settings, for: model),
        ]
    }

    /// Whether the button makes one picture or several, and how those differ.
    private func several(for model: InstalledImageModel) -> [String: Any] {
        let images = AppState.shared.images
        let settings = images.batchSettings(for: model)
        let setting = settings.contains(images.batchSetting) ? images.batchSetting : .seed
        let ends = images.batchEnds(of: setting)
        var range: Any = NSNull()
        if let limits = setting.range {
            range = ["min": limits.lowerBound, "max": limits.upperBound, "step": setting.step, "share": setting.isShare, "first": ends.first, "last": ends.last] as [String: Any]
        }
        return [
            "kind": images.batchKind.rawValue, "lines": images.batchLines,
            "setting": setting.rawValue, "settings": settings.map { ["id": $0.rawValue, "label": $0.label] },
            "count": images.batchCount, "countMin": ImageBatch.countRange.lowerBound, "countMax": ImageBatch.countRange.upperBound,
            "range": range,
            "explanation": PictureText.batchExplanation(of: setting, product: model.spec.family.product, modelName: model.name),
            "summary": images.batchKind == .one ? NSNull() : PictureText.batchSummary(images, prompt: "", for: model, ask: "The button") as Any,
        ]
    }

    /// The add-ons on the Mac that fit the chosen model, each with whether it is on. `nil` for a family that takes none.
    private func addOns(for model: InstalledImageModel) -> Any {
        let images = AppState.shared.images
        guard model.spec.family.hasAddOns else { return NSNull() }
        return images.addOns(for: model).map { addOn -> [String: Any] in
            ["id": addOn.path, "name": addOn.name, "on": images.isOn(addOn, for: model), "strength": images.strength(of: addOn, for: model),
             "min": ImageAddOnUse.strengthRange.lowerBound, "max": ImageAddOnUse.strengthRange.upperBound,
             // The words its maker says to put in the prompt, which the page can add to the one typed there.
             "words": Array(addOn.triggerWords.prefix(4)), "changesSteps": ImageAddOnText.changesSteps(addOn)]
        }
    }

    /// The files that let models of the chosen one's family keep a picture's look or follow a pose: whether they are here, and how fetching them is going.
    private func helpers(for model: InstalledImageModel) -> [String: Any] {
        let family = model.spec.family
        var answer: [String: Any] = [:]
        for helper in ImageHelper.allCases where helper.isOffered(for: family) {
            let missing = helper.missingParts(for: family).reduce(0) { $0 + $1.bytes }
            answer[helper.rawValue] = [
                "label": "Get the \(helper.label) Files · \(ByteFormat.gigabytes(missing))",
                "ready": AppState.shared.images.isReady(helper, for: model),
                "download": Self.download(AppState.helperDownloadID(helper, family: family)),
            ] as [String: Any]
        }
        return answer
    }

    /// The image engine's state, as the foot of the gallery says it in the window.
    private func engine() -> [String: Any] {
        let app = AppState.shared, images = app.images
        func name(_ path: String) -> String { images.installed.first { $0.id == path }?.name ?? (path as NSString).lastPathComponent }
        var title: String, detail: String, canUnload = false
        switch images.engine.state {
        case .loading(let path): (title, detail) = ("Starting image engine…", name(path))
        case .ready(let path):
            (title, detail) = ("Image engine ready", name(path))
            canUnload = !images.isWorking
        case .failed(let message): (title, detail) = ("Image engine problem", message)
        case .stopped:
            title = images.engineBinary == nil ? "Image engine not installed" : "Image engine idle"
            detail = images.engineBinary == nil ? "Install it on the Mac to make pictures"
                : "The model loads when you ask for a \(app.selectedImageModel?.spec.family.product ?? "picture")"
        }
        return ["title": title, "detail": detail, "canUnload": canUnload]
    }

    // MARK: What the page sets

    private static func number(_ value: Any?) -> Double? {
        // A switch is not a number, though JSON's true reads as one.
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue.isFinite ? number.doubleValue : nil
    }

    private static func within(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private func make(_ fields: [String: Any]) -> WebResponse {
        let images = AppState.shared.images
        let prompt = (fields["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // A list of lines can do without a prompt: each line is one then.
        let linesAlone = images.batchKind == .lines && !ImageBatch.lines(of: images.batchLines).isEmpty
        guard !prompt.isEmpty || linesAlone else { return .problem(400, "Describe what to make first.") }
        if let problem = pictureProblem() { return .problem(409, problem) }
        guard images.canGenerate else { return .problem(409, "Something is already being made. Ask for this when it is finished.") }
        images.generate(prompt)
        return Self.done
    }

    /// Has the chat model rewrite the words typed on the page for the image model in use. The answer is the request's
    /// number: loading a chat model can take longer than a phone waits for an answer, so the prompt is handed over with
    /// the next look at the pictures, under that number. With `versions`, several are handed over to choose among.
    private func rewrite(_ fields: [String: Any]) -> WebResponse {
        let images = AppState.shared.images
        let typed = (fields["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return .problem(400, "Type what you want to see first.") }
        guard images.canRewrite else { return .problem(409, "The prompt cannot be rewritten right now. Choose a chat model, or wait for it to finish another.") }
        let versions = fields["versions"] as? Int ?? 1
        let id = UUID().uuidString
        Task {
            do {
                let prompts = try await images.rewritten(typed, versions: versions)
                lastRewrite = prompts.count > 1 ? ["id": id, "versions": prompts] : ["id": id, "prompt": prompts[0]]
            } catch {
                // Stopping it, on the page or on the Mac, is not a fault to report.
                lastRewrite = ImageCenter.isStop(error) ? ["id": id] : ["id": id, "error": "The prompt was not rewritten: \(error.localizedDescription)"]
            }
        }
        return .json(["id": id])
    }

    /// Adds a photo from the phone to the gallery and makes it the one the next picture starts from. The body is the picture's file.
    private func add(_ request: WebRequest) async -> WebResponse {
        guard !request.body.isEmpty else { return .problem(400, "No picture arrived.") }
        do {
            let picture = try await AppState.shared.images.addPicture(request.body, named: request.query["name"] ?? "")
            return .json(["id": picture.id.uuidString])
        } catch {
            return .problem(400, error.localizedDescription)
        }
    }

    /// Sets how the starting picture is used: whether each new picture becomes the next one's start, how far the new one
    /// may move from it, and which model edits it first.
    private func setStart(_ fields: [String: Any]) -> WebResponse {
        let images = AppState.shared.images
        guard images.startingPoint != nil else { return .problem(409, "There is no picture to start from.") }
        if let continues = fields["continues"] as? Bool { images.continuesFromNewest = continues }
        if let change = Self.number(fields["change"]) { images.startingPoint?.change = Self.within(change, ImageBasis.changeRange) }
        if let firmness = Self.number(fields["firmness"]) { images.startingPoint?.firmness = Self.within(firmness, ImageBasis.firmnessRange) }
        if let finish = Self.number(fields["finish"]) { images.finishChange = Self.within(finish, ImageBatch.finishRange) }
        if let path = fields["editor"] as? String {
            guard images.editors.contains(where: { $0.id == path }) else { return .problem(404, "That model is no longer on the Mac.") }
            images.editorPath = path
        }
        return Self.done
    }

    /// Sets what is behind Options: steps, guidance, the seed and what to leave out. `null` gives one back to the model, or to chance.
    private func setOptions(_ fields: [String: Any]) -> WebResponse {
        let app = AppState.shared
        var settings = app.settings.images
        if let steps = fields["steps"] {
            if steps is NSNull { settings.steps = nil } else {
                guard let number = Self.number(steps), ImageRecipe.stepRange.contains(Int(number.rounded())) else { return .problem(400, "That is not a number of steps.") }
                settings.steps = Int(number.rounded())
            }
        }
        if let guidance = fields["guidance"] {
            if guidance is NSNull { settings.guidance = nil } else {
                guard let number = Self.number(guidance) else { return .problem(400, "That is not a guidance.") }
                settings.guidance = (Self.within(number, ImageRecipe.guidanceRange) * 2).rounded() / 2
            }
        }
        if let seed = fields["seed"] {
            if seed is NSNull { settings.seed = nil } else if seed as? String == "keep" {
                // The seed of the last picture made, so that the next is the same one with whatever is changed.
                settings.seed = settings.seed ?? app.images.pictures.first { !$0.isAdded }?.request.seed ?? ImageRequest.randomSeed()
            } else {
                guard let number = Self.number(seed), number == number.rounded(), ImageSettings.seedRange.contains(Int(number)) else {
                    return .problem(400, "A seed is a whole number from 0 to \(ImageSettings.seedRange.upperBound).")
                }
                settings.seed = Int(number)
            }
        }
        if let leaveOut = fields["leaveOut"] as? String { settings.negativePrompt = String(leaveOut.prefix(2000)) }
        app.settings.images = settings
        return Self.done
    }

    /// Sets whether the button makes one picture or several, and how those differ.
    private func setSeveral(_ fields: [String: Any]) -> WebResponse {
        let app = AppState.shared, images = app.images
        if let kind = fields["kind"] as? String {
            guard let kind = ImageBatch.Kind(rawValue: kind) else { return .problem(400, "There is no such way of making several.") }
            images.batchKind = kind
        }
        if let lines = fields["lines"] as? String { images.batchLines = String(lines.prefix(8000)) }
        if let setting = fields["setting"] as? String {
            guard let setting = ImageBatch.Setting(rawValue: setting), app.selectedImageModel.map({ images.batchSettings(for: $0).contains(setting) }) ?? false else {
                return .problem(400, "That cannot be moved in steps as the next picture would be made.")
            }
            images.batchSetting = setting
        }
        if let count = Self.number(fields["count"]) {
            images.batchCount = Int(Self.within(count.rounded(), Double(ImageBatch.countRange.lowerBound)...Double(ImageBatch.countRange.upperBound)))
        }
        // The ends are those of the setting that is moved now.
        let setting = app.selectedImageModel.map { images.batchSettings(for: $0).contains(images.batchSetting) ? images.batchSetting : .seed } ?? .seed
        let ends = images.batchEnds(of: setting)
        let first = Self.number(fields["first"]), last = Self.number(fields["last"])
        if first != nil || last != nil { images.setBatchEnds(first: first ?? ends.first, last: last ?? ends.last, of: setting) }
        return Self.done
    }

    /// Sets, changes or clears the pose the next picture is held to. A pose can be taken from a picture, set part by part,
    /// or put in words for the chat model to set: that one answers at once, and the pose comes with a later look at the pictures.
    private func setPose(_ fields: [String: Any]) -> WebResponse {
        let images = AppState.shared.images
        if fields["clear"] as? Bool == true {
            images.clearPose()
            return Self.done
        }
        if fields["stop"] as? Bool == true {
            images.cancelPoseWriting()
            return Self.done
        }
        if let id = fields["picture"] as? String {
            guard let picture = picture(id) else { return Self.noPicture }
            guard !picture.isClip else { return .problem(400, "A pose is taken from a picture, not from a clip.") }
            images.takePose(from: picture)
            return Self.done
        }
        if let described = fields["described"] {
            guard JSONSerialization.isValidJSONObject(described), let data = try? JSONSerialization.data(withJSONObject: described),
                  let pose = try? JSONDecoder().decode(PoseDescription.self, from: data) else { return .problem(400, "That is not a pose.") }
            images.setPose(pose)
        }
        if let words = fields["words"] as? String {
            guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .problem(400, "Describe the pose first.") }
            guard images.canDescribePose else { return .problem(409, "The pose cannot be set from words right now. Choose a chat model, or wait for it to finish.") }
            images.describePose(String(words.prefix(600)))
        }
        if let strength = Self.number(fields["strength"]) {
            guard images.poseGuide != nil else { return .problem(409, "There is no pose to hold more or less firmly.") }
            images.poseGuide?.strength = Self.within(strength, ImagePose.strengthRange)
        }
        return Self.done
    }

    /// Turns an add-on on or off for the chosen model, or sets how strongly it is applied.
    private func setAddOn(_ fields: [String: Any]) -> WebResponse {
        let app = AppState.shared, images = app.images
        guard let model = app.selectedImageModel else { return Self.noModel }
        guard let addOn = images.addOns(for: model).first(where: { $0.path == fields["id"] as? String }) else {
            return .problem(404, "That add-on is no longer on the Mac, or does not fit \(model.name).")
        }
        if let on = fields["on"] as? Bool { images.setOn(on, addOn, for: model) }
        if let strength = Self.number(fields["strength"]) { images.setStrength(strength, of: addOn, for: model) }
        return Self.done
    }

    /// Fetches the files that let the chosen model's family keep a picture's look or follow a pose. They go to the Mac.
    private func getHelper(_ fields: [String: Any]) -> WebResponse {
        let app = AppState.shared
        guard let model = app.selectedImageModel else { return Self.noModel }
        guard let helper = (fields["helper"] as? String).flatMap(ImageHelper.init(rawValue:)), helper.isOffered(for: model.spec.family) else {
            return .problem(400, "\(model.name) has no use for those files.")
        }
        // Asked here, since the app would say so in a window on the Mac, where nobody may be looking.
        guard app.firstHub != nil else { return .problem(409, "There is no hub to get the files from. Add a Hugging Face–compatible repository in SpeedRacer on the Mac.") }
        app.downloadHelper(helper, for: model.spec.family)
        return Self.done
    }

    // MARK: Files

    /// The header that has a browser save a file under a name and not show it. The name is given twice: plainly, for a
    /// browser that reads no more, and in full.
    static func attachment(named name: String) -> String {
        let plain = String(name.unicodeScalars.map { $0.isASCII && $0 != "\"" && $0 != "\\" && $0.value >= 32 ? Character($0) : "_" })
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let full = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? plain
        return "attachment; filename=\"\(plain)\"; filename*=UTF-8''\(full)"
    }

    /// A picture of the gallery: the file itself, or a small one for the grid. With `save`, the file is one to keep under its name.
    private func pictureFile(_ request: WebRequest) -> WebResponse {
        guard let picture = picture(request.query["id"]) else { return Self.noPicture }
        if request.query["size"] == "small" {
            guard let small = small(picture) else { return .problem(404, "That picture could not be read.") }
            return .kept(small, type: "image/jpeg")
        }
        guard let data = try? Data(contentsOf: picture.fileURL) else { return .problem(404, "That picture could not be read.") }
        var response = WebResponse.kept(data, type: "image/png")
        if request.query["save"] != nil {
            // A clip's picture is its first frame.
            let name = picture.isClip ? (picture.suggestedFileName as NSString).deletingPathExtension + ".png" : picture.suggestedFileName
            response.headers["Content-Disposition"] = Self.attachment(named: name)
        }
        return response
    }

    /// A picture at the size of the page's grid, which saves a phone from fetching every picture whole.
    private func small(_ picture: GeneratedImage) -> Data? {
        let key = picture.id.uuidString as NSString
        if let cached = smallPictures.object(forKey: key) { return cached as Data }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithURL(picture.fileURL as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        smallPictures.setObject(data, forKey: key)
        return data as Data
    }
}
