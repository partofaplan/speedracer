import Foundation
import SpeedRacerCore

/// The Models tab of the page a phone opens: what is on the Mac, what is being downloaded, and the hubs to find more on.
///
/// A phone only looks and chooses. The Mac asks the hubs, rates each model for itself, and downloads what is chosen into
/// its own library, as it does for a download begun in the window. Nothing of a hub's access token goes to the phone.
@MainActor
final class PhoneModelShelf {
    /// What is being looked for.
    enum Kind: String {
        case chat, image
        /// Add-ons for the image model pictures are made with.
        case addOn = "addon"
    }

    private enum Detail {
        case chat(ModelDetail)
        case image(ImageModelDetail)
        /// With the image model the add-ons were looked up for.
        case addOn(AddOnDetail, model: InstalledImageModel)
    }

    /// Something a phone was shown and may ask to have downloaded.
    private enum Offer {
        case chat(ModelVariant, RepoModel)
        case image(ImageVariant, RepoModel)
        case addOn(AddOnVariant, RepoModel, AddOnDetail, model: InstalledImageModel)
    }

    /// The models that searches found, so that one can be opened by its name alone.
    private var found: [String: RepoModel] = [:]
    /// What the hubs said about the models that were opened, kept a while: the page asks again each second while one is open.
    private var details: [String: (read: Date, detail: Detail)] = [:]
    private var offers: [String: Offer] = [:]

    /// How long what a hub said about a model is gone by before the hub is asked again.
    static let detailLife: TimeInterval = 600
    /// The most that is remembered of each before the oldest is let go.
    private static let shelfLimit = 1500

    private static let done = WebResponse.json(["ok": true])

    func answer(_ request: WebRequest) async -> WebResponse {
        let app = AppState.shared
        let fields = request.fields
        switch (request.method, request.path) {
        case ("GET", "/api/models"): return .json(overview())
        case ("GET", "/api/models/search"): return await search(request)
        case ("GET", "/api/models/detail"): return await detail(request)
        case ("POST", "/api/models/download"): return download(fields["id"] as? String)
        case ("POST", "/api/models/cancel"):
            guard let id = fields["id"] as? String, app.downloads[id] != nil else { return .problem(404, "That download is no longer under way.") }
            app.cancelDownload(id)
            return Self.done
        case ("POST", "/api/models/retry"):
            guard let id = fields["id"] as? String, let state = app.downloads[id] else { return .problem(404, "That download is no longer on the list.") }
            if !state.isRunning { app.retryDownload(id) }
            return Self.done
        case ("POST", "/api/models/parts"):
            guard let model = app.images.installed.first(where: { $0.id == fields["id"] as? String }) else { return .problem(404, "That model is no longer on the Mac.") }
            // Asked here, since the app would say so in a window on the Mac, where nobody may be looking.
            guard app.firstHub != nil else { return .problem(409, "There is no hub to get the parts from. Add a Hugging Face–compatible repository in SpeedRacer on the Mac.") }
            app.downloadParts(for: model)
            return Self.done
        default:
            return .problem(404, "There is nothing at that address.")
        }
    }

    // MARK: On the Mac

    private static func tone(_ verdict: Verdict) -> String {
        switch verdict {
        case .great, .good: return "good"
        case .slow, .tight: return "warn"
        case .tooLarge: return "bad"
        }
    }

    private static func tone(_ fit: ImageEstimate.Fit) -> String {
        switch fit {
        case .comfortable: return "good"
        case .tight: return "warn"
        case .tooLarge: return "bad"
        }
    }

    private static func pill(_ estimate: RunEstimate, showsSpeed: Bool = true) -> [String: Any] {
        ["label": showsSpeed ? estimate.headline : estimate.verdict.label, "tone": tone(estimate.verdict)]
    }

    private static func pill(_ estimate: ImageEstimate) -> [String: Any] {
        ["label": estimate.fit.label, "tone": tone(estimate.fit)]
    }

    /// The image model that add-ons are looked for: the one pictures are made with, or else the first that takes any.
    private var addOnModel: InstalledImageModel? {
        let app = AppState.shared
        if let chosen = app.selectedImageModel, chosen.spec.family.hasAddOns { return chosen }
        return app.images.installed.first { $0.spec.family.hasAddOns }
    }

    /// What is on the Mac and what is on its way there.
    private func overview() -> [String: Any] {
        let app = AppState.shared, images = app.images
        var engines: [[String: Any]] = []
        if case .downloading(let fraction) = app.engineInstall { engines.append(["name": "The chat engine", "fraction": fraction]) }
        if case .downloading(let fraction) = images.engineInstall { engines.append(["name": "The image engine", "fraction": fraction]) }
        // A folder on the Mac has nothing to download.
        let hubs: [[String: Any]] = app.settings.repositories.filter { $0.kind != .localFolder }.map { hub in
            ["id": hub.id.uuidString, "name": hub.name, "searches": hub.kind == .huggingFace, "prompt": hub.makeRepository().searchPrompt]
        }
        let chat: [[String: Any]] = app.installed.map { model in
            let estimate = app.estimate(model.spec)
            var facts = [ParameterCount.label(model.spec.effectiveParameters) + " parameters"]
            if let quant = model.spec.quantization { facts.append(quant.name) }
            facts += [ByteFormat.gigabytes(model.spec.bytes), model.source]
            let pill: [String: Any] = model.isHelperFile ? ["label": "A helper file, not a chat model", "tone": "warn"] : Self.pill(estimate)
            let isLoaded = app.engine.loadedModelPath == model.id || app.automations.engine.loadedModelPath == model.id
            return ["id": model.id, "name": model.name, "facts": facts.joined(separator: " · "), "pill": pill,
                    "chosen": app.settings.selectedModelPath == model.id, "loaded": isLoaded, "usable": !model.isHelperFile]
        }
        let image: [[String: Any]] = images.installed.map { model in
            let missing = model.missingParts.reduce(0) { $0 + $1.bytes }
            // The shared parts it lacks, which it cannot run without.
            let parts: Any = model.isReady ? NSNull() : "Get Parts · \(ByteFormat.gigabytes(missing))"
            return ["id": model.id, "name": model.name, "facts": ImageModelText.facts(model.spec, extra: [model.source]),
                    "pill": Self.pill(images.estimator.estimate(model.spec)),
                    "chosen": app.settings.images.selectedModelPath == model.id,
                    "loaded": images.engine.loadedModelPath == model.id,
                    "parts": parts, "partsDownload": PhoneAccess.download(AppState.partsDownloadID(model))]
        }
        let downloads: [[String: Any]] = app.downloadList.map { item in
            var failed: Any = NSNull()
            if case .failed(let message) = item.state.status { failed = message }
            return ["id": item.id, "name": item.state.name, "kind": item.state.kind, "fraction": item.state.fraction,
                    "text": item.state.progressText, "failed": failed]
        }
        let finished: [[String: Any]] = app.finishedDownloads.map { ["id": $0.id, "name": $0.name, "kind": $0.kind, "size": ByteFormat.gigabytes($0.bytes)] }
        let free: Any = app.freeDiskBytes.map { "\(ByteFormat.gigabytes($0)) free on the Mac's disk" } ?? NSNull()
        // The model that add-ons are found for, when there is one that takes any.
        let target: Any = addOnModel.map { ["id": $0.id, "name": $0.name, "family": $0.spec.family.label] } ?? NSNull()
        var answer: [String: Any] = ["mac": app.hardware.summary, "free": free, "hubs": hubs, "chat": chat, "image": image]
        answer["room"] = "A model can use about \(ByteFormat.gigabytes(app.hardware.modelBudgetBytes, decimals: 0)) of this Mac's memory. \(app.estimator.capacitySummary)"
        answer["downloads"] = downloads
        answer["engines"] = engines
        answer["finished"] = finished
        answer["running"] = app.runningDownloads
        answer["stopped"] = app.failedDownloads
        answer["addOnModel"] = target
        return answer
    }

    // MARK: On a hub

    private func key(_ kind: Kind, _ hub: RepositoryConfig, _ id: String) -> String { "\(kind.rawValue)|\(hub.id.uuidString)|\(id)" }

    private func hub(_ request: WebRequest) -> RepositoryConfig? {
        guard let id = request.query["hub"].flatMap(UUID.init(uuidString:)), let hub = AppState.shared.repository(id), hub.kind != .localFolder else { return nil }
        return hub
    }

    private static let noHub = WebResponse.problem(404, "That repository is no longer set up on the Mac.")
    private static let hubsOnly = WebResponse.problem(400, "Image models and add-ons are found on Hugging Face–compatible hubs only.")

    /// Asks a hub for models, and rates the chat models among them for the Mac from their stated size.
    private func search(_ request: WebRequest) async -> WebResponse {
        let app = AppState.shared
        guard let hub = hub(request) else { return Self.noHub }
        guard let kind = Kind(rawValue: request.query["kind"] ?? "chat") else { return .problem(400, "There is no such kind of model.") }
        let query = request.query["q"] ?? ""
        let fitsOnly = request.query["fits"] == "1"
        var models: [RepoModel]
        var hidden = 0
        do {
            switch kind {
            case .chat:
                // A registry has no search: a model is looked up by its exact name.
                if hub.kind == .ollamaRegistry, query.trimmingCharacters(in: .whitespaces).isEmpty { return .json(["models": [], "hidden": 0, "byName": true]) }
                models = try await hub.makeRepository().search(query, task: nil)
                if fitsOnly {
                    let all = models.count
                    models = models.filter { model in
                        guard let parameters = model.parameterCount else { return true }
                        return app.estimator.quickEstimate(parameters: parameters, activeFraction: model.activeFraction).fits
                    }
                    hidden = all - models.count
                }
            case .image:
                guard hub.kind == .huggingFace else { return Self.hubsOnly }
                models = try await HuggingFaceRepository(config: hub).searchImageModels(query, for: request.query["purpose"].flatMap(ImageModelPurpose.init(rawValue:)))
            case .addOn:
                guard hub.kind == .huggingFace else { return Self.hubsOnly }
                guard let model = addOnModel else { return .problem(409, "Add-ons go with an image model. Get an image model first.") }
                models = try await HuggingFaceRepository(config: hub).searchAddOns(query, for: model.spec.family)
            }
        } catch {
            return .problem(502, "\(hub.name) could not be asked: \(error.localizedDescription)")
        }
        if found.count > Self.shelfLimit { found = [:] }
        for model in models { found[key(kind, hub, model.id)] = model }
        return .json([
            "hidden": hidden,
            "byName": false,
            "models": models.map { model -> [String: Any] in
                var facts: [String] = []
                if let author = model.author { facts.append(author) }
                var pill: Any = NSNull()
                switch kind {
                case .chat:
                    if let parameters = model.parameterCount {
                        facts.append(ParameterCount.label(parameters) + " parameters")
                        // Before the files are listed, the model is rated at 4-bit, the most common download.
                        pill = Self.pill(app.estimator.quickEstimate(parameters: parameters, activeFraction: model.activeFraction, trainedContext: model.trainedContext))
                    }
                case .image:
                    if let family = model.architecture { facts.append(family) }
                case .addOn:
                    break
                }
                if let downloads = model.downloads { facts.append("\(Format.count(downloads)) downloads") }
                return ["id": model.id, "name": model.name, "facts": facts.joined(separator: " · "), "pill": pill, "task": model.task?.label ?? NSNull()]
            },
        ] as [String: Any])
    }

    /// What a hub has of one model, each version rated for the Mac, with what can be done about it now.
    private func detail(_ request: WebRequest) async -> WebResponse {
        guard let hub = hub(request) else { return Self.noHub }
        guard let kind = Kind(rawValue: request.query["kind"] ?? "chat"), let id = request.query["id"], !id.isEmpty else { return .problem(400, "Which model?") }
        let key = key(kind, hub, id)
        var model = found[key] ?? RepoModel(id: id, repositoryID: hub.id, name: id.split(separator: "/").last.map(String.init) ?? id)
        let detail: Detail
        // What was read for another image model's add-ons is not this one's.
        if let kept = details[key], Date().timeIntervalSince(kept.read) < Self.detailLife, !isStale(kept.detail) {
            detail = kept.detail
        } else {
            do {
                switch kind {
                case .chat: detail = .chat(try await hub.makeRepository().detail(of: model))
                case .image:
                    guard hub.kind == .huggingFace else { return Self.hubsOnly }
                    detail = .image(try await HuggingFaceRepository(config: hub).imageDetail(of: model))
                case .addOn:
                    guard hub.kind == .huggingFace else { return Self.hubsOnly }
                    guard let target = addOnModel else { return .problem(409, "Add-ons go with an image model. Get an image model first.") }
                    detail = .addOn(try await HuggingFaceRepository(config: hub).addOnDetail(of: model, for: target.spec.family), model: target)
                }
            } catch {
                return .problem(502, "\(hub.name) could not be asked: \(error.localizedDescription)")
            }
            if details.count > Self.shelfLimit / 10 { details = [:] }
            details[key] = (Date(), detail)
        }
        if offers.count > Self.shelfLimit { offers = [:] }
        var answer: [String: Any]
        switch detail {
        case .chat(let read):
            model = read.model
            answer = chat(read, hub: hub)
        case .image(let read): answer = image(read, model: model)
        case .addOn(let read, let target): answer = addOn(read, repo: model, for: target)
        }
        answer["id"] = model.id
        answer["name"] = model.name
        answer["page"] = model.webURL?.absoluteString ?? NSNull()
        answer["task"] = model.task?.label ?? NSNull()
        return .json(answer)
    }

    private func isStale(_ detail: Detail) -> Bool {
        if case .addOn(_, let model) = detail { return model.id != addOnModel?.id }
        return false
    }

    /// What can be done about something a hub has: it is on the Mac, on its way, stopped, or there to be downloaded.
    private func state(of id: String, installed: Bool, fits: Bool = true) -> [String: Any] {
        if installed { return ["is": "here"] }
        if let download = AppState.shared.downloads[id] {
            if case .failed(let message) = download.status { return ["is": "stopped", "failed": message] }
            return ["is": "coming", "fraction": download.fraction, "text": download.progressText]
        }
        return ["is": fits ? "there" : "tooLarge"]
    }

    private func chat(_ detail: ModelDetail, hub: RepositoryConfig) -> [String: Any] {
        let app = AppState.shared
        let model = detail.model
        var facts: [String] = []
        if let author = model.author { facts.append("by \(author)") }
        if let parameters = model.parameterCount {
            let label = ParameterCount.label(parameters) + " parameters"
            facts.append(model.activeFraction.map { "\(label), \(ParameterCount.label(parameters * $0)) active per token" } ?? label)
        }
        if let architecture = model.architecture { facts.append(architecture) }
        if let context = model.trainedContext { facts.append("up to \(Format.context(context)) context") }

        let candidates = detail.variants.map { (id: $0.id, spec: $0.spec) }
        let recommended = app.estimator.recommend(candidates, requestedContext: app.settings.contextSize)
        // The few worth choosing between, when there are many.
        let shortlist = detail.variants.count > 4 ? app.estimator.shortlist(candidates, requestedContext: app.settings.contextSize) : []
        var notes: [String] = []
        if recommended == nil, !detail.variants.isEmpty {
            notes.append(detail.variants.contains { app.estimate($0.spec).fits }
                ? "This model is too big to run well on this Mac. Only heavily compressed versions fit, and a smaller model at 4-bit will usually answer better."
                : "No version of this model fits this Mac's memory. Look for a smaller model.")
        }
        if detail.skippedFiles > 0 { notes.append("\(detail.skippedFiles) helper file\(detail.skippedFiles == 1 ? "" : "s") not shown. They are not versions of the model and cannot chat by themselves.") }
        if hub.kind == .ollamaRegistry { notes.append("Ollama keeps a model's chat formatting outside the model file. If replies look malformed, get the same model from a Hugging Face–compatible hub instead.") }
        let prefix = detail.variants.map(\.label).reduce(detail.variants.first?.label ?? "") { $0.commonPrefix(with: $1) }
        return [
            "facts": facts.isEmpty ? hub.name : facts.joined(separator: " · "),
            "note": detail.variants.isEmpty ? (detail.note ?? "This repository has no GGUF files, the format the engine loads.") as Any : NSNull(),
            "notes": notes,
            "shortlist": shortlist.map(\.id),
            "versions": detail.variants.map { variant -> [String: Any] in
                offers[variant.id] = .chat(variant, model)
                let estimate = app.estimate(variant.spec)
                // What to call it: its quantization, or the part of its file name that differs.
                var title = variant.spec.quantization?.name ?? variant.label
                if variant.spec.quantization == nil, detail.variants.count > 1, variant.label.count - prefix.count >= 2 { title = String(variant.label.dropFirst(prefix.count)) }
                var facts = [ByteFormat.gigabytes(variant.bytes)]
                if let quant = variant.spec.quantization { facts.append(quant.qualityLabel) }
                if variant.files.count > 1 { facts.append("\(variant.files.count) parts") }
                facts.append(estimate.fits ? "needs \(ByteFormat.gigabytes(estimate.memoryBytes))" : "needs \(ByteFormat.gigabytes(estimate.memoryBytes)), more than this Mac can give a model")
                let installed = app.installedModel(for: variant, of: model)
                var answer: [String: Any] = [
                    "id": variant.id, "title": title, "facts": facts.joined(separator: " · "), "pill": Self.pill(estimate),
                    "role": (shortlist.first { $0.id == variant.id }?.role ?? (variant.id == recommended ? .recommended : nil))?.label ?? NSNull(),
                    "recommended": variant.id == recommended,
                    "explanation": estimate.explanation,
                    "size": ByteFormat.gigabytes(variant.bytes),
                    "state": state(of: variant.id, installed: installed != nil, fits: estimate.fits),
                ]
                if let installed {
                    answer["use"] = ["kind": "chat", "id": installed.id, "chosen": app.settings.selectedModelPath == installed.id] as [String: Any]
                }
                return answer
            },
        ]
    }

    private func image(_ detail: ImageModelDetail, model: RepoModel) -> [String: Any] {
        let app = AppState.shared, estimator = app.images.estimator
        var facts: [String] = []
        if let author = model.author { facts.append("by \(author)") }
        if let family = detail.variants.first?.spec.family.label ?? model.architecture { facts.append(family) }
        if let downloads = model.downloads { facts.append("\(Format.count(downloads)) downloads") }
        let recommended = estimator.recommend(detail.variants.map { (id: $0.id, spec: $0.spec) })
        var notes: [String] = []
        if recommended == nil, !detail.variants.isEmpty { notes.append("No file of this model fits this Mac's memory. Look for a smaller model.") }
        if detail.unusableFiles > 0, !detail.variants.isEmpty {
            notes.append("\(detail.unusableFiles) other file\(detail.unusableFiles == 1 ? "" : "s") here cannot make pictures alone, or SpeedRacer cannot run \(detail.unusableFiles == 1 ? "it" : "them").")
        }
        return [
            "facts": facts.joined(separator: " · "),
            "note": detail.variants.isEmpty ? (detail.note ?? "Nothing here can make pictures by itself.") as Any : NSNull(),
            "notes": notes,
            "shortlist": recommended.map { [$0] } ?? [],
            "versions": detail.variants.map { variant -> [String: Any] in
                offers[variant.id] = .image(variant, model)
                let estimate = estimator.estimate(variant.spec)
                let extra = variant.missingParts.reduce(0) { $0 + $1.bytes }
                let installed = app.installedImageModel(for: variant, of: model)
                var answer: [String: Any] = [
                    "id": variant.id, "title": variant.label,
                    "facts": ImageModelText.facts(variant.spec, extra: [ImageModelText.format(variant.file.fileName), "needs \(ByteFormat.gigabytes(estimate.memoryBytes))"]),
                    "pill": Self.pill(estimate),
                    "role": variant.id == recommended && detail.variants.count > 1 ? "Recommended" : NSNull() as Any,
                    "recommended": variant.id == recommended,
                    "explanation": [estimate.explanation] + (ImageModelText.partsNote(for: variant).map { [$0] } ?? []),
                    // The shared parts it needs are fetched with it.
                    "size": ByteFormat.gigabytes(variant.bytes + extra),
                    "state": state(of: variant.id, installed: installed != nil, fits: estimate.fits),
                ]
                if let installed {
                    answer["use"] = ["kind": "image", "id": installed.id, "chosen": app.settings.images.selectedModelPath == installed.id] as [String: Any]
                }
                return answer
            },
        ]
    }

    private func addOn(_ detail: AddOnDetail, repo: RepoModel, for model: InstalledImageModel) -> [String: Any] {
        let app = AppState.shared
        var facts: [String] = []
        if let author = repo.author { facts.append("by \(author)") }
        facts.append("add-on for \(model.spec.family.label)")
        if let downloads = repo.downloads { facts.append("\(Format.count(downloads)) downloads") }
        var notes = ["Downloading one turns it on for \(model.name)."]
        if !detail.triggerWords.isEmpty { notes.append("Its maker says to put \(detail.triggerWords.count == 1 ? "this" : "these") in the prompt: \(detail.triggerWords.prefix(4).joined(separator: ", ")).") }
        if detail.otherFiles > 0 { notes.append("\(detail.otherFiles) other file\(detail.otherFiles == 1 ? "" : "s") here \(detail.otherFiles == 1 ? "is" : "are") for another kind of model, or not an add-on.") }
        return [
            "facts": facts.joined(separator: " · "),
            "note": detail.variants.isEmpty ? (detail.note ?? "Nothing here is an add-on SpeedRacer can use with \(model.spec.family.label) models.") as Any : NSNull(),
            "notes": detail.variants.isEmpty ? [] : notes,
            "shortlist": [],
            "versions": detail.variants.map { variant -> [String: Any] in
                offers[variant.id] = .addOn(variant, repo, detail, model: model)
                let family = variant.contents.family != nil ? "made for \(model.spec.family.label)" : "its page says \(model.spec.family.label); the file does not say"
                let installed = app.installedAddOn(for: variant)
                var answer: [String: Any] = [
                    "id": variant.id, "title": variant.label, "facts": "\(ByteFormat.fileSize(variant.bytes)) · \(family)",
                    "pill": NSNull(), "role": NSNull(), "recommended": false, "explanation": [],
                    "size": ByteFormat.fileSize(variant.bytes),
                    "state": state(of: variant.id, installed: installed != nil),
                ]
                if let installed {
                    answer["use"] = ["kind": "addon", "id": installed.path, "chosen": app.images.isOn(installed, for: model)] as [String: Any]
                }
                return answer
            },
        ]
    }

    /// Starts the download of something the phone was shown, onto the Mac.
    private func download(_ id: String?) -> WebResponse {
        let app = AppState.shared
        guard let id, let offer = offers[id] else { return .problem(409, "Open the model again and choose from its list: the Mac no longer has it at hand.") }
        let tooLarge = WebResponse.problem(409, "That one needs more memory than this Mac can give a model.")
        switch offer {
        case .chat(let variant, let model):
            guard app.repository(model.repositoryID) != nil else { return Self.noHub }
            guard app.estimate(variant.spec).fits else { return tooLarge }
            app.download(variant, of: model)
        case .image(let variant, let model):
            guard app.repository(model.repositoryID) != nil else { return Self.noHub }
            guard app.images.estimator.estimate(variant.spec).fits else { return tooLarge }
            app.download(variant, of: model)
        case .addOn(let variant, let repo, let detail, let model):
            guard app.images.installed.contains(where: { $0.id == model.id }) else { return .problem(409, "\(model.name) is no longer on the Mac.") }
            app.download(variant, of: repo, detail: detail, for: model)
        }
        return Self.done
    }
}
