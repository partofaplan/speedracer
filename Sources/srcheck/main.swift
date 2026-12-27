import AppKit
import SpeedRacerCore

// Command-line probe of the app's core: the same hardware detection, repository
// clients, estimates and engine control the app uses, without the UI.

let usage = """
usage: srcheck <command>
  hardware                         what this Mac can run
  search <hf|ollama> [query]       search a default repository, with a quick verdict per model
      --tag <tag>                  only models with this tag on the hub, such as text-generation or image-to-text
  detail <hf|ollama> <model id>    every variant of a model with memory, speed and the recommended pick
  local <folder>                   GGUF files in a folder
  release                          which engine build would be installed
  fetch <url> <file>               download a file with the app's downloader and print its SHA-256
  chat <llama-server> <model.gguf> <prompt> [options]
                                   load a model and stream one answer
      --style <precise|balanced|creative>   a named set of the four word-choice settings below
      --temperature <n>  --top-p <n>  --top-k <n>  --min-p <n>  --repeat-penalty <n>
      --seed <n>                   give the same answer every time
      --max-tokens <n>             cut the reply off at this length
      --no-thinking                answer without reasoning first
      --context <tokens>           engine context size (default 4096)
      --cpu                        keep the model off the GPU
      --threads <n>                CPU threads for the engine
      --keep-in-memory             ask macOS not to compress or swap the model
  image-release                    which image engine build would be installed
  image-search [query]             image models on Hugging Face that the app can run
      --for <drawing|changing|filming>
                                   only models that can draw from a prompt, change a picture, or make clips
  image-detail <model id>          the files of a repository that are whole image models, rated for this Mac
  image-inspect <file>             what a model file on this Mac holds
  image <sd-server> <model> <prompt> [options]
                                   make one picture, or one clip with a model that makes clips, and save it
      --out <file>                 where to save it (default: picture.png or clip.mp4 in the current folder)
      --seconds <n>                how long a clip is (default: 3)
      --shape <square|portrait|landscape|tall|wide>
      --steps <n>  --guidance <n>  --seed <n>  --negative <text>
      --no-previews                do not ask for a look at the picture while it is drawn
      --addon <path>[=strength]    apply an add-on from the add-ons folder (repeatable); see addon-list
      --from <picture>             start from a picture or a photo: keep its person and scene (a model made for editing),
                                   draw over it, or begin a clip with it. It is made ready as the app does one that is added
      --redraw <0.2-0.9>           with --from, draw over the picture, changing it this much (the only way for most models)
      --keep <0.3-1>               with --from and an SDXL model, how firmly its look is kept (default: 0.7)
      --pose <picture>             hold the people in the new picture to the pose of those in this one (SDXL, with the pose files)
      --pose-set <json>            hold the person to a pose put in words instead; see pose-set
      --pose-strength <0.4-1>      how firmly (default: 0.8)
  prompt <llama-server> <model.gguf> <image model's name> <what was typed> [options]
                                   have a chat model rewrite a prompt for an image model, as the wand in Images does
      --family <family>            the image model's family (default: sdxl); see addon-search for the names, or wan22
      --for <drawing|likeness|changing|drawingOver|filming|continuing>
                                   what the prompt is for (default: drawing, or filming for a model that makes clips)
      --earlier <prompt>           what the picture it starts from was made from
      --word <word>                a word an add-on needs in the prompt (repeatable)
      --pose                       the pose is given to the image model as a drawing
      --show                       print what the chat model is sent as well
  pose <picture> <out.png>         draw the pose of the people in a picture as the stick figures a model can be made to follow
  pose-set <json> <out.png>        draw the figure for a pose put in words: {"body":"sitting","right_arm":"on_hip"} [--shape <shape>]
  pose-words <llama-server> <model.gguf> <words> <out.png>
                                   have a chat model set the figure to a pose described in words, and draw it [--shape <shape>]
      --shape <square|portrait|landscape|tall|wide>   the shape of the picture it is for (default: the picture's own)
  addon-search <family> [query]    add-ons on Hugging Face for a family: sd1, sd2, sdxl, zImage, flux1, flux2Klein4B,
                                   flux2Klein9B, flux3Klein, flux1Kontext or qwenImageEdit
  addon-detail <family> <model id> the files of a repository that are add-ons for that family
  addon-inspect <file>             which family an add-on file on this Mac was made for
  addon-list                       the add-ons in the app's folder
  pdf <text.md|page.html> <out.pdf> [options]
                                   make a PDF the way a workflow does: from Markdown in the app's own look, or from a page a model designed
      --look <modern|classic>  --paper <letter|a4>
      --picture <file.png>         a picture to put in it (repeatable); the text or page can place it as picture1, picture2…
      --page <file.html>           also save the page the PDF is printed from
  automations                      the saved automations and what each may use
  run <llama-server> <model.gguf> --instruction <text> [options]
                                   run one automation job with a model, printing each step
      --folder <path>              a folder it may read and change (repeatable)
      --read-only <path>           a folder it may only read (repeatable)
      --plan                       record changes instead of making them, as "wait for my OK" does
      --trash                      allow moving things to the Trash
      --site <host>                a website it may read (repeatable); --post lets it send too
      --login <host>=<token>       a bearer token attached to requests for that host (kept in memory only)
      --new-file <path>            run as if this file had just arrived
      --think                      let the model think before each step
      --context <tokens>           engine context size (default 8192)
"""

func repository(_ name: String) -> any ModelRepository {
    let kind: RepositoryKind = name == "ollama" ? .ollamaRegistry : .huggingFace
    return RepositoryConfig.defaults.first { $0.kind == kind }!.makeRepository()
}

func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

/// Takes an option with a value out of a list of words.
func taking(_ flag: String, from words: [String]) -> (rest: [String], value: String?) {
    guard let index = words.firstIndex(of: flag), index + 1 < words.count else { return (words, nil) }
    var rest = words
    rest.removeSubrange(index...(index + 1))
    return (rest, words[index + 1])
}

/// Collects download progress callbacks, which arrive on a background thread.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var count = 0
    private(set) var written: Int64 = 0
    private(set) var expected: Int64 = 0

    func record(written: Int64, expected: Int64) {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        self.written = written
        self.expected = expected
    }
}

@MainActor
func run() async -> Int32 {
    let arguments = Array(CommandLine.arguments.dropFirst())
    let hardware = HardwareProfile.detect()
    let estimator = Estimator(hardware: hardware)

    do {
        switch arguments.first {
        case "hardware":
            print(hardware.summary)
            print("Cores: \(hardware.performanceCores) performance + \(hardware.efficiencyCores) efficiency")
            print("Memory for models: about \(ByteFormat.gigabytes(hardware.modelBudgetBytes, decimals: 0))")
            print(estimator.capacitySummary)
            print(estimator.basisDescription)
            for billions in [1.0, 3, 8, 14, 32, 70] {
                let estimate = estimator.quickEstimate(parameters: billions * 1e9)
                print("  \(pad(ParameterCount.label(billions * 1e9) + " at 4-bit", 16)) \(pad(ByteFormat.gigabytes(estimate.memoryBytes), 8)) \(estimate.headline)")
            }

        case "search" where arguments.count >= 2:
            let (words, tag) = taking("--tag", from: Array(arguments.dropFirst(2)))
            let models = try await repository(arguments[1]).search(words.joined(separator: " "), task: ModelTask(tag))
            for model in models.prefix(25) {
                let verdict = model.parameterCount.map {
                    estimator.quickEstimate(parameters: $0, activeFraction: model.activeFraction, trainedContext: model.trainedContext).headline
                } ?? "size unknown"
                let size = model.parameterCount.map(ParameterCount.label) ?? "?"
                print("\(pad(model.id, 58)) \(pad(size, 6)) \(pad(model.task?.label ?? "no tag", 20)) \(verdict)")
            }
            print("\(models.count) models")

        case "detail" where arguments.count >= 3:
            let repo = repository(arguments[1])
            let model = RepoModel(id: arguments[2], repositoryID: repo.config.id, name: arguments[2].components(separatedBy: "/").last ?? arguments[2])
            let detail = try await repo.detail(of: model)
            let pick = estimator.recommend(detail.variants.map { (id: $0.id, spec: $0.spec) })
            print("\(detail.model.id)  arch=\(detail.model.architecture ?? "?")  trained context=\(detail.model.trainedContext.map(String.init) ?? "?")  skipped files=\(detail.skippedFiles)")
            for variant in detail.variants {
                let estimate = estimator.estimate(variant.spec)
                let quant = variant.spec.quantization?.name ?? "?"
                print("\(variant.id == pick ? "★" : " ") \(pad(quant, 8)) \(pad(ByteFormat.gigabytes(variant.bytes), 9)) needs \(pad(ByteFormat.gigabytes(estimate.memoryBytes), 7)) \(pad(estimate.headline, 30)) \(variant.files.count > 1 ? "\(variant.files.count) parts" : "")")
            }
            if let note = detail.note {
                print("\n" + note)
            } else if let variant = detail.variants.first(where: { $0.id == pick }) {
                print("\nRecommended: \(variant.label)")
                estimator.estimate(variant.spec).explanation.forEach { print("  " + $0) }
                if let quant = variant.spec.quantization { print("  \(quant.name): \(quant.qualityNote)") }
            } else {
                let anyFits = detail.variants.contains { estimator.estimate($0.spec).fits }
                print(anyFits ? "\nNo recommendation: only heavily compressed versions fit this Mac." : "\nNo version fits this Mac.")
            }

        case "local" where arguments.count >= 2:
            for found in LocalScan.models(in: URL(fileURLWithPath: arguments[1])) {
                print("\(pad(found.label, 50)) \(pad(ByteFormat.gigabytes(found.spec.bytes), 9)) \(estimator.estimate(found.spec).headline)")
            }

        case "release":
            let release = try await EngineInstaller.latestRelease()
            print("\(release.version)  \(release.assetName)  \(ByteFormat.gigabytes(release.bytes))  sha256=\(release.sha256 ?? "none")")
            print(release.downloadURL.absoluteString)

        case "fetch" where arguments.count >= 3:
            guard let url = URL(string: arguments[1]) else { throw EngineError("not a URL") }
            let destination = URL(fileURLWithPath: arguments[2])
            let started = Date()
            let reports = Counter()
            try await FileDownloader().download(url, to: destination) { written, expected in
                reports.record(written: written, expected: expected)
            }
            let size = (try FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
            print(String(format: "%lld bytes in %.1fs, %d progress reports, last report %lld of %lld",
                         size, Date().timeIntervalSince(started), reports.count, reports.written, reports.expected))
            print("sha256 \(try Checksum.sha256(of: destination))")

        case "chat" where arguments.count >= 4:
            func value(_ flag: String) -> String? {
                arguments.indices.first { arguments[$0] == flag && $0 + 1 < arguments.count }.map { arguments[$0 + 1] }
            }
            var options = GenerationOptions()
            if let name = value("--style") {
                guard let style = AnswerStyle(rawValue: name) else { throw EngineError("--style takes precise, balanced or creative") }
                style.apply(to: &options)
            }
            options.temperature = value("--temperature").flatMap(Double.init) ?? options.temperature
            options.topP = value("--top-p").flatMap(Double.init) ?? options.topP
            options.topK = value("--top-k").flatMap(Int.init) ?? options.topK
            options.minP = value("--min-p").flatMap(Double.init) ?? options.minP
            options.repeatPenalty = value("--repeat-penalty").flatMap(Double.init) ?? options.repeatPenalty
            options.seed = value("--seed").flatMap(Int.init)
            options.maxTokens = value("--max-tokens").flatMap(Int.init) ?? 0
            options.allowsThinking = !arguments.contains("--no-thinking")
            var loading = LoadOptions()
            loading.usesGPU = !arguments.contains("--cpu")
            loading.threads = value("--threads").flatMap(Int.init) ?? 0
            loading.keepsInMemory = arguments.contains("--keep-in-memory")

            // A name of its own, so this never takes over the record of an engine the app is running.
            let engine = EngineServer(name: "srcheck-engine")
            let binary = EngineBinary(url: URL(fileURLWithPath: arguments[1]), origin: .custom, version: nil)
            let started = Date()
            try await engine.start(binary: binary, model: URL(fileURLWithPath: arguments[2]),
                                   contextSize: value("--context").flatMap(Int.init) ?? 4096, options: loading)
            print(String(format: "engine ready in %.1fs", Date().timeIntervalSince(started)))
            guard let endpoint = engine.endpoint else { throw EngineError("no endpoint") }
            let turns = [ChatClient.Turn(role: "user", content: arguments[3])]
            for try await event in ChatClient.stream(endpoint: endpoint, turns: turns, options: options) {
                switch event {
                case .content(let text): print(text, terminator: "")
                case .reasoning(let text): print("[thinking: \(text)]", terminator: "")
                case .finished(let stats):
                    print("\n-- \(stats.tokens ?? 0) tokens, \(stats.tokensPerSecond.map { String(format: "%.1f", $0) } ?? "?") tok/s, reported by engine: \(stats.isMeasuredByEngine)"
                        + (stats.wasCutOff ? ", cut off at the length limit" : ""))
                }
                fflush(stdout)
            }
            await engine.stop()
            print("engine state after stop: \(engine.state)")

        case "pdf" where arguments.count >= 3:
            var (words, look) = taking("--look", from: Array(arguments.dropFirst()))
            var paper: String?, saved: String?, pictures: [WorkflowDocument.Picture] = []
            (words, paper) = taking("--paper", from: words)
            (words, saved) = taking("--page", from: words)
            while case let (rest, file?) = taking("--picture", from: words) {
                words = rest
                pictures.append(WorkflowDocument.Picture(name: WorkflowDocument.pictureName(pictures.count), png: try Data(contentsOf: URL(fileURLWithPath: file))))
            }
            let options = WorkflowDocumentOptions(look: look.flatMap(WorkflowDocumentOptions.Look.init(rawValue:)) ?? .modern,
                                                  paper: paper.flatMap(WorkflowDocumentOptions.Paper.init(rawValue:)) ?? .usual)
            let source = try String(contentsOfFile: words[0], encoding: .utf8)
            let title = WorkflowText.title(ofMarkdown: source) ?? WorkflowText.title(ofHTML: source) ?? "Document"
            var page = WorkflowDocument.page(texts: [source], pictures: pictures, options: options, title: title)
            if words[0].lowercased().hasSuffix("html") {
                let designed = WorkflowDocument.page(designed: source, pictures: pictures, options: options, title: title)
                page = designed.html
                if let note = designed.note { print(note) }
            }
            if let saved { try page.write(toFile: saved, atomically: true, encoding: .utf8) }
            // Printing needs an application, though nothing of it is shown.
            NSApplication.shared.setActivationPolicy(.prohibited)
            let started = Date()
            let result = try await PDFMaker.make(html: page, options: options, title: title, to: URL(fileURLWithPath: words[1]))
            print("\(result.pageCount) page\(result.pageCount == 1 ? "" : "s") in \(String(format: "%.2f", Date().timeIntervalSince(started)))s" + (result.note.map { ". \($0)" } ?? ""))

        case "image-release":
            let release = try await EngineInstaller.latestRelease(of: .image)
            print("\(release.version): \(release.assetName), \(ByteFormat.fileSize(release.bytes)), checksum \(release.sha256 == nil ? "not published" : "published")")
            print(release.downloadURL.absoluteString)

        case "image-search":
            guard let hub = repository("hf") as? HuggingFaceRepository else { throw EngineError("no hub") }
            let (words, purpose) = taking("--for", from: Array(arguments.dropFirst()))
            let found = try await hub.searchImageModels(words.joined(separator: " "), for: purpose.flatMap(ImageModelPurpose.init(rawValue:)))
            for model in found {
                print("\(pad(model.id, 56)) \(pad(model.architecture ?? "", 18)) \(pad(model.task?.label ?? "no tag", 20)) \(model.downloads.map { "\($0) downloads" } ?? "")")
            }
            print("\(found.count) models")

        case "image-detail" where arguments.count >= 2:
            guard let hub = repository("hf") as? HuggingFaceRepository else { throw EngineError("no hub") }
            let estimator = ImageEstimator(hardware: HardwareProfile.detect())
            let parts = arguments[1].split(separator: "/", maxSplits: 1).map(String.init)
            let detail = try await hub.imageDetail(of: RepoModel(id: arguments[1], repositoryID: hub.config.id, name: parts.last ?? arguments[1]))
            let pick = estimator.recommend(detail.variants.map { (id: $0.id, spec: $0.spec) })
            for variant in detail.variants {
                let estimate = estimator.estimate(variant.spec)
                let recipe = variant.recipe
                print("\(pad(variant.file.fileName, 52)) \(pad(ByteFormat.gigabytes(variant.bytes), 9)) \(pad(variant.spec.family.label, 21)) "
                    + "\(pad(variant.spec.precision ?? "?", 6)) \(pad(estimate.fit.label, 10)) needs \(pad(ByteFormat.gigabytes(estimate.memoryBytes), 8)) \(recipe.steps) steps, guidance \(recipe.guidance)"
                    + (variant.id == pick ? "  <- recommended" : ""))
            }
            print("\(detail.variants.count) usable, \(detail.unusableFiles) other model files" + (detail.note.map { ". \($0)" } ?? ""))

        case "image-inspect" where arguments.count >= 2:
            let url = URL(fileURLWithPath: arguments[1])
            guard let contents = CheckpointContents.read(fileAt: url) else {
                print("Neither a GGUF nor a safetensors file.")
                break
            }
            print("family: \(contents.family?.label ?? "unknown"), precision: \(contents.precision ?? "unknown")")
            print("picture model: \(contents.hasPictureModel), prompt reader: \(contents.hasPromptReader), pixel decoder: \(contents.hasPixelDecoder)")
            if let problem = contents.problem {
                print(problem)
            } else if let family = contents.family, !family.isSingleFile {
                print("The picture network of a \(family.label) model. It runs with these shared parts:")
                for part in family.companions {
                    print("  \(part.role.label): \(part.id) (\(ByteFormat.gigabytes(part.bytes)))\(part.isOnDisk ? ", on this Mac" : "")")
                }
            } else {
                print("A whole model: it can make pictures by itself.")
            }

        case "prompt" where arguments.count >= 5:
            func value(_ flag: String) -> String? {
                arguments.indices.first { arguments[$0] == flag && $0 + 1 < arguments.count }.map { arguments[$0 + 1] }
            }
            guard let family = ImageFamily(rawValue: value("--family") ?? "sdxl") else { throw EngineError("--family takes one of: " + ImageFamily.allCases.map(\.rawValue).joined(separator: ", ")) }
            let purposes: [String: ImagePromptWriter.Purpose] = ["drawing": .drawing, "likeness": .likeness, "changing": .changing, "drawingOver": .drawingOver,
                                                                 "filming": .filming, "continuing": .continuing]
            guard let purpose = value("--for").map({ purposes[$0] }) ?? (family.makesVideo ? .filming : .drawing) else {
                throw EngineError("--for takes drawing, likeness, changing, drawingOver, filming or continuing")
            }
            let words = arguments.indices.filter { arguments[$0] == "--word" && $0 + 1 < arguments.count }.map { arguments[$0 + 1] }
            let style = ImagePromptWriter.style(family: family, name: arguments[3])
            let turns = ImagePromptWriter.turns(typed: arguments[4], modelName: arguments[3], family: family, style: style, purpose: purpose,
                                                holdsPose: arguments.contains("--pose"), keeping: words, earlierPrompt: value("--earlier"))
            if arguments.contains("--show") { for turn in turns { print("[\(turn.role)]\n\(turn.content)\n") } }
            // A name of its own, so this never takes over the record of an engine the app is running.
            let engine = EngineServer(name: "srcheck-engine")
            try await engine.start(binary: EngineBinary(url: URL(fileURLWithPath: arguments[1]), origin: .custom, version: nil),
                                   model: URL(fileURLWithPath: arguments[2]), contextSize: 4096, options: LoadOptions())
            guard let endpoint = engine.endpoint else { throw EngineError("no endpoint") }
            // As the app asks: the usual choice of words, no thinking first, and an end to one that goes on and on.
            var options = GenerationOptions()
            options.allowsThinking = false
            options.maxTokens = 1200
            let started = Date()
            var answer = ""
            for try await event in ChatClient.stream(endpoint: endpoint, turns: turns, options: options) {
                if case .content(let text) = event { answer += text }
            }
            await engine.stop()
            let prompt = ImagePromptWriter.prompt(from: answer, style: style, purpose: purpose)
            print("style: \(style), for: \(purpose), \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
            if prompt != answer.trimmingCharacters(in: .whitespacesAndNewlines) { print("answer:\n\(answer)\n") }
            print("prompt (\(prompt.split(whereSeparator: \.isWhitespace).count) words):\n\(prompt)")

        case "pose" where arguments.count >= 3:
            let (words, shapeName) = taking("--shape", from: Array(arguments.dropFirst()))
            guard words.count >= 2 else { throw EngineError("pose needs a picture and a file to save the drawing to") }
            let picture = try Data(contentsOf: URL(fileURLWithPath: words[0]))
            guard let own = ImageBasisPicture.size(of: picture) else { throw EngineError("That is not a picture.") }
            let size = shapeName.flatMap(ImageShape.init(rawValue:))?.size(for: .sdxl) ?? own
            let figures = try PoseSketch.figures(in: picture)
            for (index, figure) in figures.enumerated() {
                let named = PoseSketch.Joint.allCases.filter { figure[$0] != nil }.map { "\($0)" }.joined(separator: " ")
                print("person \(index + 1): \(figure.found) of \(PoseSketch.Joint.allCases.count) points: \(named)")
            }
            try PoseSketch.sketch(of: picture, width: size.width, height: size.height).write(to: URL(fileURLWithPath: words[1]))
            print("\(figures.count) \(figures.count == 1 ? "person" : "people"), drawn at \(size.width) × \(size.height)")

        case "pose-set" where arguments.count >= 3:
            // The figure a described pose gives, from the JSON a chat model answers with.
            let (words, shapeName) = taking("--shape", from: Array(arguments.dropFirst()))
            guard words.count >= 2 else { throw EngineError("pose-set needs the pose as JSON and a file to save the drawing to") }
            guard let pose = PoseWriter.description(from: words[0]) else { throw EngineError("There is no pose in that.") }
            let size = (shapeName.flatMap(ImageShape.init(rawValue:)) ?? .square).size(for: .sdxl)
            let figure = pose.figure(aspect: Double(size.width) / Double(size.height))
            guard let png = PoseSketch.png(of: [figure], pictureSize: CGSize(width: size.width, height: size.height), width: size.width, height: size.height) else {
                throw EngineError("The pose could not be drawn.")
            }
            try png.write(to: URL(fileURLWithPath: words[1]))
            print("\(pose.summary)\n\(figure.found) of \(PoseSketch.Joint.allCases.count) points, drawn at \(size.width) × \(size.height)")

        case "pose-words" where arguments.count >= 5:
            // Has a chat model set the figure to a pose put in words, as the app does.
            let (words, shapeName) = taking("--shape", from: Array(arguments.dropFirst()))
            guard words.count >= 4 else { throw EngineError("pose-words needs llama-server, a chat model, the pose in words and a file to save the drawing to") }
            let turns = PoseWriter.turns(words: words[2])
            let engine = EngineServer(name: "srcheck-engine")
            try await engine.start(binary: EngineBinary(url: URL(fileURLWithPath: words[0]), origin: .custom, version: nil),
                                   model: URL(fileURLWithPath: words[1]), contextSize: 4096, options: LoadOptions())
            guard let endpoint = engine.endpoint else { throw EngineError("no endpoint") }
            var options = GenerationOptions()
            options.allowsThinking = false
            options.maxTokens = 300
            let started = Date()
            var answer = ""
            for try await event in ChatClient.stream(endpoint: endpoint, turns: turns, options: options) {
                if case .content(let text) = event { answer += text }
            }
            await engine.stop()
            print("answer (\(String(format: "%.1f", Date().timeIntervalSince(started)))s): \(answer.trimmingCharacters(in: .whitespacesAndNewlines))")
            guard let pose = PoseWriter.description(from: answer) else { throw EngineError("There is no pose in that answer.") }
            let size = (shapeName.flatMap(ImageShape.init(rawValue:)) ?? .square).size(for: .sdxl)
            let figure = pose.figure(aspect: Double(size.width) / Double(size.height))
            guard let png = PoseSketch.png(of: [figure], pictureSize: CGSize(width: size.width, height: size.height), width: size.width, height: size.height) else {
                throw EngineError("The pose could not be drawn.")
            }
            try png.write(to: URL(fileURLWithPath: words[3]))
            print("\(pose.summary)\n\(figure.found) of \(PoseSketch.Joint.allCases.count) points, drawn at \(size.width) × \(size.height)")

        case "image" where arguments.count >= 4:
            func value(_ flag: String) -> String? {
                arguments.indices.first { arguments[$0] == flag && $0 + 1 < arguments.count }.map { arguments[$0 + 1] }
            }
            let modelURL = URL(fileURLWithPath: arguments[2])
            let bytes = (try FileManager.default.attributesOfItem(atPath: modelURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            guard let contents = CheckpointContents.read(fileAt: modelURL),
                  let spec = ImageModelSpec(contents: contents, name: modelURL.lastPathComponent, bytes: bytes) else {
                throw EngineError(CheckpointContents.read(fileAt: modelURL)?.problem ?? "Not a model file the image engine loads.")
            }
            let recipe = ImageRecipe.suggested(for: spec, name: modelURL.lastPathComponent)
            let shape = value("--shape").flatMap(ImageShape.init(rawValue:)) ?? .square
            let size = shape.size(for: spec)
            var settings = ImageSettings()
            settings.steps = value("--steps").flatMap(Int.init)
            settings.guidance = value("--guidance").flatMap(Double.init)
            settings.negativePrompt = value("--negative") ?? ""
            settings.seed = value("--seed").flatMap(Int.init)
            let installed = ImageAddOnLibrary.scan()
            let uses = try arguments.indices.filter { arguments[$0] == "--addon" && $0 + 1 < arguments.count }.map { index -> ImageAddOnUse in
                let parts = arguments[index + 1].split(separator: "=", maxSplits: 1).map(String.init)
                guard let addOn = installed.first(where: { $0.path == parts[0] || $0.name == parts[0] }) else {
                    throw EngineError("No add-on “\(parts[0])” in \(AppPaths.imageAddOns.path). Run addon-list to see what is there.")
                }
                if !addOn.fits(spec.family) { print("note: \(addOn.name): \(addOn.familyLabel)") }
                return ImageAddOnUse(path: addOn.path, name: addOn.name, strength: parts.count > 1 ? Double(parts[1]) ?? 1 : 1)
            }
            var request = ImageRequest(prompt: arguments[3], settings: settings, recipe: recipe, size: size, addOns: uses)
            request.setClip(seconds: value("--seconds").flatMap(Int.init) ?? ClipLength.usual, family: spec.family)
            var basisPNG: Data?
            if let from = value("--from") {
                // Made ready as the app does a picture that is added to its gallery, so a photo straight from a camera can be given.
                let ready = try ImageBasisPicture.prepared(try Data(contentsOf: URL(fileURLWithPath: from)))
                let data = ready.png, fromSize = (width: ready.width, height: ready.height)
                let asked = ImageBasis(pictureID: UUID(), use: value("--redraw") == nil ? .keep : .redraw,
                                       change: value("--redraw").flatMap(Double.init) ?? ImageBasis.usualChange,
                                       firmness: value("--keep").flatMap(Double.init) ?? ImageBasis.usualFirmness)
                let basis = asked.resolvedForThisMac(spec.family)
                if basis.use != asked.use, basis.use != .begin {
                    let lacking = ImageHelper.likeness.missingParts(for: spec.family)
                    print(basis.use == .redraw
                        ? lacking.isEmpty
                            ? "note: \(spec.family.label) models cannot keep a picture's person and scene, so this one is drawn over."
                            : "note: \(spec.family.label) models keep a picture's person and scene only with files that are not here, so this one is drawn over:\n"
                                + lacking.map { "  \($0.localURL.path)  (\($0.id))" }.joined(separator: "\n")
                        : "note: \(spec.family.label) models only keep a picture's person and scene; they do not draw over one.")
                }
                if basis.use != .keep {
                    // A picture drawn over another keeps its proportions, unless a shape was asked for. So does a clip that begins with one.
                    let kept = value("--shape") == nil ? ImageShape.nearest(toWidth: fromSize.width, height: fromSize.height).size(for: spec) : size
                    request.width = kept.width
                    request.height = kept.height
                    basisPNG = ImageBasisPicture.fitted(data, width: request.width, height: request.height)
                } else {
                    basisPNG = data
                }
                request.basis = basis
            } else if spec.family.needsStartingPicture {
                throw EngineError("\(spec.family.label) models only change pictures. Give one to start from with --from.")
            }
            var posePNG: Data?
            if let from = value("--pose") {
                guard ImageHelper.pose.isOffered(for: spec.family) else { throw EngineError("\(spec.family.label) models cannot follow a pose. Only SDXL models can.") }
                request.pose = ImagePose(pictureID: UUID(), strength: value("--pose-strength").flatMap(Double.init) ?? ImagePose.usualStrength)
                posePNG = try PoseSketch.sketch(of: try Data(contentsOf: URL(fileURLWithPath: from)), width: request.width, height: request.height)
            }
            if let json = value("--pose-set") {
                guard ImageHelper.pose.isOffered(for: spec.family) else { throw EngineError("\(spec.family.label) models cannot follow a pose. Only SDXL models can.") }
                guard let described = PoseWriter.description(from: json) else { throw EngineError("There is no pose in what --pose-set was given.") }
                request.pose = ImagePose(described: described, strength: value("--pose-strength").flatMap(Double.init) ?? ImagePose.usualStrength)
                posePNG = described.png(width: request.width, height: request.height)
                print("pose: \(described.summary)")
            }
            let helpers = ImageScript.helpers(for: request, family: spec.family)
            let missing = (spec.family.companions + helpers.flatMap { $0.parts(for: spec.family) }).filter { !$0.isOnDisk }
            guard missing.isEmpty else {
                throw EngineError("\(spec.family.label) models need parts for this that are not here:\n" + missing.map { "  \($0.localURL.path)  (\($0.id))" }.joined(separator: "\n"))
            }
            let helperBytes = helpers.reduce(0) { $0 + $1.bytes(for: spec.family) }
            let estimate = ImageEstimator(hardware: HardwareProfile.detect()).estimate(spec, megapixels: request.workload, addOnBytes: helperBytes)
            print("\(spec.family.label)\(spec.isFewStep ? " (few-step)" : ""), \(spec.precision ?? "unknown precision"), \(ByteFormat.gigabytes(spec.bytes))"
                + (spec.family.isSingleFile ? "" : " + \(ByteFormat.gigabytes(spec.family.companionBytes)) of shared parts") + ". \(estimate.explanation)")
            print("\(request.width)x\(request.height), \(request.steps) steps, guidance \(request.shownGuidance), seed \(request.seed)"
                + (request.frames.map { ", \($0) frames at \(request.fps ?? 0) a second" } ?? "")
                + (uses.isEmpty ? "" : ", with \(uses.map(\.label).joined(separator: ", "))")
                + (request.basis.map { ", \($0.summary)" } ?? "")
                + (request.pose.map { ", \($0.summary)" } ?? "")
                + (helpers.isEmpty ? "" : ", asked for as a program with \(ByteFormat.gigabytes(helperBytes)) of helper files"))

            let engine = EngineServer(name: "srcheck-image-engine", settingsTab: "Images")
            let binary = EngineBinary(url: URL(fileURLWithPath: arguments[1]), origin: .custom, version: nil)
            let started = Date()
            try await engine.startImageServer(binary: binary, files: ImageModelFiles(model: modelURL, family: spec.family))
            print(String(format: "engine ready in %.1fs", Date().timeIntervalSince(started)))
            guard let endpoint = engine.endpoint else { throw EngineError("no endpoint") }
            var previews = 0
            var last = ""
            do {
                for try await event in ImageClient.generate(endpoint: endpoint, request: request, basisPNG: basisPNG, posePNG: posePNG,
                                                            files: ImageModelFiles(model: modelURL, family: spec.family), previews: !arguments.contains("--no-previews")) {
                    switch event {
                    case .progress(let progress):
                        let label = progress.label(isClip: request.isClip)
                        if label != last { print(label) }
                        last = label
                    case .preview: previews += 1
                    case .finished(let result):
                        let out = URL(fileURLWithPath: value("--out") ?? (result.clip == nil ? "picture.png" : "clip.mp4"))
                        let data = result.clip?.mp4 ?? result.png
                        try data.write(to: out)
                        if let clip = result.clip {
                            print(String(format: "a clip of %d frames at %g a second, %dx%d, %.2fs long", clip.frameCount, clip.fps, clip.width, clip.height, clip.seconds))
                        }
                        print(String(format: "done in %.1fs (%.1fs drawing), %d previews, %@ saved to %@", result.seconds, result.drawingSeconds,
                                     previews, ByteFormat.fileSize(Int64(data.count)), out.path))
                    }
                }
            } catch {
                await engine.stop()
                throw error
            }
            await engine.stop()
            print("engine state after stop: \(engine.state)")

        case "addon-search" where arguments.count >= 2:
            guard let hub = repository("hf") as? HuggingFaceRepository else { throw EngineError("no hub") }
            guard let family = ImageFamily(rawValue: arguments[1]) else { throw EngineError("Families: \(ImageFamily.allCases.map(\.rawValue).joined(separator: ", "))") }
            let found = try await hub.searchAddOns(arguments.dropFirst(2).joined(separator: " "), for: family)
            for model in found {
                print("\(pad(model.id, 72)) \(model.downloads.map { "\($0) downloads" } ?? "")")
            }
            print("\(found.count) repositories with add-ons for \(family.label)")

        case "addon-detail" where arguments.count >= 3:
            guard let hub = repository("hf") as? HuggingFaceRepository else { throw EngineError("no hub") }
            guard let family = ImageFamily(rawValue: arguments[1]) else { throw EngineError("Families: \(ImageFamily.allCases.map(\.rawValue).joined(separator: ", "))") }
            let parts = arguments[2].split(separator: "/", maxSplits: 1).map(String.init)
            let detail = try await hub.addOnDetail(of: RepoModel(id: arguments[2], repositoryID: hub.config.id, name: parts.last ?? arguments[2]), for: family)
            for variant in detail.variants {
                print("\(pad(variant.file.fileName, 64)) \(pad(ByteFormat.fileSize(variant.bytes), 10)) "
                    + (variant.contents.family.map { "file says \($0.label)" } ?? "file does not say; page says \(detail.statedFamily?.label ?? "nothing")"))
            }
            print("\(detail.variants.count) add-ons for \(family.label), \(detail.otherFiles) other files, \(detail.uncheckedFiles) not checked. Page names: \(detail.statedFamily?.label ?? "no family the app runs")."
                + (detail.triggerWords.isEmpty ? "" : " Words to use: \(detail.triggerWords.joined(separator: ", ")).") + (detail.note.map { " \($0)" } ?? ""))

        case "addon-inspect" where arguments.count >= 2:
            guard let contents = AddOnContents.read(fileAt: URL(fileURLWithPath: arguments[1])) else {
                print("Not an add-on file the app recognizes.")
                break
            }
            print(contents.family.map { "An add-on for \($0.label) models." }
                ?? contents.otherFamily.map { "An add-on for \($0), which SpeedRacer does not run." }
                ?? "An add-on, but its file does not settle which models it fits.")

        case "addon-list":
            let addOns = ImageAddOnLibrary.scan()
            for addOn in addOns {
                print("\(pad(addOn.path, 84)) \(pad(ByteFormat.fileSize(addOn.bytes), 10)) \(addOn.familyLabel)"
                    + (addOn.triggerWords.isEmpty ? "" : " · words: \(addOn.triggerWords.joined(separator: ", "))"))
            }
            print("\(addOns.count) add-ons in \(AppPaths.imageAddOns.path)")

        case "automations":
            let saved = AutomationStore.loadAutomations()
            if saved.isEmpty { print("no automations saved in \(AppPaths.root.path)") }
            for automation in saved {
                print("\(automation.name)  [\(automation.trigger == .manual ? "run by hand" : (automation.isEnabled ? "on" : "off"))]")
                print("  starts:  \(automation.trigger.summary)")
                for grant in automation.folders { print("  folder:  \(grant.displayPath) (\(grant.canChange ? "read and change" : "read only"))") }
                if !automation.websites.isEmpty { print("  sites:   \(automation.websites.joined(separator: ", "))\(automation.canPostToWeb ? " (may send)" : "")") }
                print("  limits:  \(automation.limitsSummary); \(automation.canTrash ? "may use the Trash" : "no Trash"); "
                    + "\(automation.asksBeforeChanging ? "changes wait for approval" : "changes happen straight away"); \(automation.credentialIDs.count) login(s)")
                print("  job:     \(automation.instruction)")
            }

        case "run" where arguments.count >= 3:
            func values(_ flag: String) -> [String] {
                arguments.indices.filter { arguments[$0] == flag && $0 + 1 < arguments.count }.map { arguments[$0 + 1] }
            }
            guard let instruction = values("--instruction").first else { throw EngineError("run needs --instruction") }
            var automation = Automation(name: "srcheck", instruction: instruction)
            automation.folders = values("--folder").map { FolderGrant(path: $0, canChange: true) }
                + values("--read-only").map { FolderGrant(path: $0, canChange: false) }
            for grant in automation.folders {
                if let problem = PathPolicy.grantProblem(grant.url) { throw EngineError(problem) }
            }
            automation.canTrash = arguments.contains("--trash")
            automation.websites = values("--site")
            automation.canPostToWeb = arguments.contains("--post")
            automation.thinksFirst = arguments.contains("--think")
            automation.asksBeforeChanging = arguments.contains("--plan")
            let contextSize = values("--context").first.flatMap(Int.init) ?? 8192

            // Logins given on the command line live in memory for this run only.
            let secrets = MemorySecretStore()
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("srcheck-\(UUID().uuidString)")
            let vault = CredentialVault(file: scratch.appendingPathComponent("logins.json"), store: secrets)
            for pair in values("--login") {
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { throw EngineError("--login takes host=token") }
                try vault.save(Credential(label: parts[0], hosts: [parts[0]], kind: .bearer), secret: CredentialSecret(username: "", password: parts[1]))
            }
            let logins = vault.list()
            automation.credentialIDs = logins.map(\.id)

            let event = values("--new-file").first.map { AutomationEvent.newFile(URL(fileURLWithPath: $0)) } ?? .manual
            let workspace = FileWorkspace(grants: automation.folders, canTrash: automation.canTrash, plansOnly: automation.asksBeforeChanging,
                                          backupFolder: scratch.appendingPathComponent("Backups"))
            let sites = automation.websites + logins.flatMap(\.hosts)
            let web = WebPolicy.normalized(sites).isEmpty ? nil : WebClient(
                hosts: sites, canPost: automation.canPostToWeb, logins: logins, secretFor: { try vault.secret(for: $0) })
            let toolbox = AutomationToolbox(automation: automation, workspace: workspace, web: web,
                                            readLimit: AutomationToolbox.readLimit(forContext: contextSize))
            print("tools offered: \(toolbox.definitions.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }.joined(separator: ", "))")

            let engine = EngineServer(name: "srcheck-engine")
            let binary = EngineBinary(url: URL(fileURLWithPath: arguments[1]), origin: .custom, version: nil)
            let started = Date()
            try await engine.start(binary: binary, model: URL(fileURLWithPath: arguments[2]), contextSize: contextSize)
            print(String(format: "engine ready in %.1fs", Date().timeIntervalSince(started)))
            guard let endpoint = engine.endpoint else { throw EngineError("no endpoint") }
            let thinks = automation.thinksFirst
            let replyTokens = min(thinks ? 6000 : 1500, contextSize / (thinks ? 3 : 6))
            let jobStarted = Date()
            var failed = false
            do {
                let outcome = try await AutomationAgent.run(
                    automation: automation, event: event, toolbox: toolbox, logins: logins, contextTokens: contextSize,
                    reserveTokens: replyTokens,
                    complete: { messages, tools in
                        let asked = Date()
                        let turn = try await ChatClient.completeTools(
                            endpoint: endpoint, messages: messages, tools: tools, temperature: 0.2,
                            maxTokens: replyTokens, allowsThinking: thinks)
                        let speed = turn.stats.tokensPerSecond.map { String(format: ", %.0f tok/s", $0) } ?? ""
                        let used = turn.promptTokens.map { ", \($0) of \(contextSize) tokens in use" } ?? ""
                        print(String(format: "  [model: %.1fs%@, %d call%@%@%@]", Date().timeIntervalSince(asked), speed, turn.calls.count,
                                     turn.calls.count == 1 ? "" : "s", used, turn.wasCutOff ? ", CUT OFF" : ""))
                        fflush(stdout)
                        return turn
                    },
                    onStep: { step in
                        print("  \(pad(step.state.rawValue, 8)) \(step.title)\(step.detail.map { " — \($0)" } ?? "")")
                        fflush(stdout)
                    })
                print(String(format: "finished in %.1fs", Date().timeIntervalSince(jobStarted)))
                if !outcome.summary.isEmpty { print("summary: \(outcome.summary)") }
                if let problem = outcome.problem {
                    print("problem: \(problem)")
                    failed = true
                }
            } catch {
                print("FAILED: \(error.localizedDescription)")
                failed = true
            }
            for change in workspace.changes { print("changed: \(change)") }
            for operation in workspace.planned { print("planned: \(operation.title)") }
            await engine.stop()
            print("engine state after stop: \(engine.state)")
            try? FileManager.default.removeItem(at: scratch)
            if failed { return 1 }

        default:
            print(usage)
            return 2
        }
        return 0
    } catch {
        print("error: \(error.localizedDescription)")
        return 1
    }
}

let status = await run()
exit(status)
