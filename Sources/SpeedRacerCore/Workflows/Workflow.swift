import Foundation

/// A chain of steps, each done by a model or by the app, that turns something typed into pictures, text or a document.
public struct Workflow: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        /// Ends in a picture. Offers only the steps that lead to one, which keeps setting it up short.
        case images
        /// Any steps in any order.
        case other

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .images: return "Images"
            case .other: return "Other"
            }
        }

        /// The kinds of step offered, in the order they are offered.
        public var stepKinds: [WorkflowStep.Kind] {
            switch self {
            case .images: return [.writePrompt, .makePicture, .changePicture]
            case .other: return [.writeText, .createPDF, .summarizePDF, .makeTestData, .combineFiles, .writePrompt, .makePicture, .changePicture]
            }
        }

        /// What a workflow asks for when it is run, until the user words it differently.
        public var usualQuestion: String {
            switch self {
            case .images: return "What should the picture show?"
            case .other: return "What is it about?"
            }
        }
    }

    public var id: UUID
    public var name: String
    public var kind: Kind
    /// What is asked each time the workflow is run.
    public var question: String
    public var steps: [WorkflowStep]
    public var createdAt: Date
    /// True until the setup is gone through once. It is kept from the first page on, so that nothing is lost
    /// when the window is closed, or a model has to be downloaded, half way.
    public var isBeingSetUp: Bool

    public init(id: UUID = UUID(), name: String = "", kind: Kind, question: String? = nil, steps: [WorkflowStep] = [], createdAt: Date = Date(),
                isBeingSetUp: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.question = question ?? kind.usualQuestion
        self.steps = steps
        self.createdAt = createdAt
        self.isBeingSetUp = isBeingSetUp
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(Kind.self, forKey: .kind)
        steps = try container.decode([WorkflowStep].self, forKey: .steps)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        question = try container.decodeIfPresent(String.self, forKey: .question) ?? kind.usualQuestion
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        isBeingSetUp = try container.decodeIfPresent(Bool.self, forKey: .isBeingSetUp) ?? false
    }

    /// The name shown in lists.
    public var title: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? (isBeingSetUp ? "New Workflow" : "Untitled Workflow") : trimmed
    }

    /// Whether running it asks for something to be typed.
    public var needsText: Bool { steps.contains { $0.texts.contains(.start) } }
    /// Whether running it asks for a picture from the gallery.
    public var needsPicture: Bool { steps.contains { $0.pictures.contains(.startPicture) } }
    /// The steps whose words are asked for each time. A PDF in the app's own look has no use for any, and neither has a step that only moves data.
    public var askingSteps: [WorkflowStep] { steps.filter { $0.asksEachTime && $0.takesWords && ($0.needsModel || $0.modelPath != nil) } }
    /// The steps whose folder or file is chosen each time.
    public var placeSteps: [WorkflowStep] { steps.filter { $0.kind.usesFiles && $0.files.origin == .asked } }

    public func index(of stepID: UUID) -> Int? { steps.firstIndex { $0.id == stepID } }

    /// Whether it should end in a picture and has no step yet that makes one.
    public var lacksPicture: Bool { kind == .images && !steps.contains { $0.kind.output == .picture } }
}

/// Something a step works from.
public enum WorkflowSource: Hashable, Sendable {
    /// What was typed when the workflow was started.
    case start
    /// The picture that was chosen when the workflow was started.
    case startPicture
    /// What an earlier step made.
    case step(UUID)
}

extension WorkflowSource: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        switch text {
        case "start": self = .start
        case "startPicture": self = .startPicture
        default:
            guard text.hasPrefix("step:"), let id = UUID(uuidString: String(text.dropFirst(5))) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown source “\(text)”")
            }
            self = .step(id)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .start: try container.encode("start")
        case .startPicture: try container.encode("startPicture")
        case .step(let id): try container.encode("step:\(id.uuidString)")
        }
    }
}

/// One step of a workflow: what is done, by which model, and with what.
public struct WorkflowStep: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        /// A text model writes the prompt for a picture.
        case writePrompt
        /// An image model draws a picture from a prompt.
        case makePicture
        /// An image model makes a new picture from an earlier one.
        case changePicture
        /// A text model writes something.
        case writeText
        /// The app makes a PDF from what the steps before it made.
        case createPDF
        /// The app fills a folder with files of made-up data.
        case makeTestData
        /// The app reads the data files in a folder and writes their rows as one file.
        case combineFiles
        /// A text model reads a PDF and writes a summary of it.
        case summarizePDF

        public var id: String { rawValue }

        /// What a step leaves for the steps after it.
        public enum Output: Sendable {
            case text, picture
            /// A PDF, kept with the run.
            case document
            /// A folder of files, wherever the user wanted them.
            case folder
            /// A data file, kept with the run.
            case file
        }

        public var output: Output {
            switch self {
            case .writePrompt, .writeText, .summarizePDF: return .text
            case .makePicture, .changePicture: return .picture
            case .createPDF: return .document
            case .makeTestData: return .folder
            case .combineFiles: return .file
            }
        }

        /// Whether the step works with a folder or a file on this Mac.
        public var usesFiles: Bool { self == .makeTestData || self == .combineFiles || self == .summarizePDF }

        public var label: String {
            switch self {
            case .writePrompt: return "Write a Prompt"
            case .makePicture: return "Make a Picture"
            case .changePicture: return "Change a Picture"
            case .writeText: return "Write Text"
            case .createPDF: return "Create a PDF"
            case .makeTestData: return "Make Test Data"
            case .combineFiles: return "Combine Files"
            case .summarizePDF: return "Summarize a PDF"
            }
        }

        /// What the step does, for choosing one.
        public var explanation: String {
            switch self {
            case .writePrompt: return "A text model turns a few words into a detailed prompt for an image model."
            case .makePicture: return "An image model draws a picture from a prompt."
            case .changePicture: return "An image model changes a picture from an earlier step, or one you choose."
            case .writeText: return "A text model writes, rewrites, summarizes or translates."
            case .createPDF: return "Turns the text and pictures so far into a PDF."
            case .makeTestData: return "Fills a folder with files of made-up data: names, addresses, numbers, dates, or whatever you list."
            case .combineFiles: return "Reads the data files in a folder and puts their rows together in one file."
            case .summarizePDF: return "A text model reads a PDF, or each PDF in a folder, and writes a summary."
            }
        }

        /// The hub's tags that models for this step carry, best first.
        public var tasks: [ModelTask] {
            switch self {
            case .writePrompt: return [.textGeneration, .imageTextToText, .anyToAny]
            case .writeText: return [.textGeneration, .imageTextToText, .anyToAny, .translation]
            case .makePicture: return [.textToImage]
            case .changePicture: return [.imageToImage, .imageTextToImage]
            case .createPDF, .makeTestData, .combineFiles: return [.textGeneration]
            case .summarizePDF: return [.textGeneration, .summarization, .imageTextToText, .anyToAny]
            }
        }
    }

    public var id: UUID
    public var kind: Kind
    /// A name of the user's own, for telling steps of the same kind apart.
    public var name: String
    /// The model's file. `nil` when none is chosen, and for a PDF that the app lays out itself.
    public var modelPath: String?
    /// The model's name when it was chosen, for saying which one is missing once it is gone.
    public var modelName: String?
    /// What the model is told: how to write, what to change, or words added to a prompt.
    public var instruction: String
    /// Asks for the instruction each time the workflow is run.
    public var asksEachTime: Bool
    /// The texts the step works from, in the order they are given.
    public var texts: [WorkflowSource]
    /// The pictures the step works from: the one to change, or those to put in a document.
    public var pictures: [WorkflowSource]
    public var picture: WorkflowPictureOptions
    public var document: WorkflowDocumentOptions
    /// Lets a text model that can think do so before it answers.
    public var thinksFirst: Bool
    /// The folder or file the step works with, for a step that works with one.
    public var files: WorkflowFiles
    /// The test data a step makes.
    public var data: TestDataOptions
    /// How a step puts files together.
    public var combine: CombineOptions

    public init(id: UUID = UUID(), kind: Kind, name: String = "", modelPath: String? = nil, modelName: String? = nil, instruction: String? = nil,
                asksEachTime: Bool = false, texts: [WorkflowSource] = [], pictures: [WorkflowSource] = [],
                picture: WorkflowPictureOptions = WorkflowPictureOptions(), document: WorkflowDocumentOptions = WorkflowDocumentOptions(),
                thinksFirst: Bool = false, files: WorkflowFiles = WorkflowFiles(), data: TestDataOptions? = nil, combine: CombineOptions = CombineOptions()) {
        self.files = files
        // A step that makes test data starts with a table to change. The others carry none.
        self.data = data ?? (kind == .makeTestData ? .usual : TestDataOptions())
        self.combine = combine
        self.id = id
        self.kind = kind
        self.name = name
        self.modelPath = modelPath
        self.modelName = modelName
        self.instruction = instruction ?? kind.usualInstruction
        self.asksEachTime = asksEachTime
        self.texts = texts
        self.pictures = pictures
        self.picture = picture
        self.document = document
        self.thinksFirst = thinksFirst
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(Kind.self, forKey: .kind)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        modelPath = try container.decodeIfPresent(String.self, forKey: .modelPath)
        modelName = try container.decodeIfPresent(String.self, forKey: .modelName)
        instruction = try container.decodeIfPresent(String.self, forKey: .instruction) ?? ""
        asksEachTime = try container.decodeIfPresent(Bool.self, forKey: .asksEachTime) ?? false
        texts = try container.decodeIfPresent([WorkflowSource].self, forKey: .texts) ?? []
        pictures = try container.decodeIfPresent([WorkflowSource].self, forKey: .pictures) ?? []
        picture = try container.decodeIfPresent(WorkflowPictureOptions.self, forKey: .picture) ?? WorkflowPictureOptions()
        document = try container.decodeIfPresent(WorkflowDocumentOptions.self, forKey: .document) ?? WorkflowDocumentOptions()
        thinksFirst = try container.decodeIfPresent(Bool.self, forKey: .thinksFirst) ?? false
        files = try container.decodeIfPresent(WorkflowFiles.self, forKey: .files) ?? WorkflowFiles()
        data = try container.decodeIfPresent(TestDataOptions.self, forKey: .data) ?? TestDataOptions()
        combine = try container.decodeIfPresent(CombineOptions.self, forKey: .combine) ?? CombineOptions()
    }

    /// The step's own name, or what its kind is called.
    public var title: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? kind.label : trimmed
    }

    /// Whether the step cannot be done without a model. Test data needs one only for values that a model is to think up.
    public var needsModel: Bool {
        switch kind {
        case .createPDF, .combineFiles: return false
        case .makeTestData: return data.needsModel
        case .writePrompt, .writeText, .makePicture, .changePicture, .summarizePDF: return true
        }
    }

    /// Whether a text model does the step, or a part of it.
    public var usesTextModel: Bool {
        switch kind {
        case .writePrompt, .writeText, .summarizePDF: return true
        case .createPDF: return modelPath != nil
        case .makeTestData: return data.needsModel
        case .combineFiles, .makePicture, .changePicture: return false
        }
    }

    public var usesImageModel: Bool { kind == .makePicture || kind == .changePicture }
    /// Whether any model has a part in the step as it is set up.
    public var usesModel: Bool { usesTextModel || usesImageModel }
    /// Whether the step is told something in words.
    public var takesWords: Bool { kind != .makeTestData && kind != .combineFiles }
}

/// The folder or file a step works with: where test data goes, where the files to combine are, or the PDF to read.
public struct WorkflowFiles: Codable, Hashable, Sendable {
    public enum Origin: String, Codable, Sendable {
        /// Chosen in the step's setup, and the same every time.
        case chosen
        /// Chosen each time the workflow is run.
        case asked
        /// What an earlier step made: the folder it filled, or its PDF.
        case step
    }

    public var origin: Origin
    /// The folder or file that was chosen in the setup.
    public var path: String
    /// The earlier step, when it is that one's.
    public var stepID: UUID?

    public init(origin: Origin = .chosen, path: String = "", stepID: UUID? = nil) {
        self.origin = origin
        self.path = path
        self.stepID = stepID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        origin = try container.decodeIfPresent(Origin.self, forKey: .origin) ?? .chosen
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        stepID = try container.decodeIfPresent(UUID.self, forKey: .stepID)
    }
}

extension WorkflowStep.Kind {
    /// What a new step of this kind is told, for the user to change.
    public var usualInstruction: String {
        switch self {
        case .writePrompt: return "Turn the idea into one detailed picture prompt: the subject, what it is doing, the place, the light and the style."
        case .makePicture, .changePicture: return ""
        case .writeText: return "Write a clear, well-organized text about this, with a title and short sections."
        case .createPDF, .makeTestData, .combineFiles: return ""
        case .summarizePDF: return "Say in a sentence or two what the document is, then give its main points as a short list, and end with anything that has to be done or decided."
        }
    }
}

/// How a picture step makes its picture. Anything left `nil` is what suits the model.
public struct WorkflowPictureOptions: Codable, Hashable, Sendable {
    /// `nil` keeps the shape of the picture that is changed, and is square for a new one.
    public var shape: ImageShape?
    public var steps: Int?
    public var guidance: Double?
    public var negativePrompt: String
    /// A fixed seed gives the same picture for the same prompt.
    public var seed: Int?
    /// The add-ons used for this step. What is turned on in the Images window has no part in it.
    public var addOns: [ImageAddOnUse]
    /// How the picture that is changed is used.
    public var use: ImageBasis.Use
    /// For drawing over a picture: how far the new one may move from it.
    public var change: Double
    /// For a model that keeps a picture's look through its likeness files: how firmly it is held to it.
    public var firmness: Double

    public init(shape: ImageShape? = nil, steps: Int? = nil, guidance: Double? = nil, negativePrompt: String = "", seed: Int? = nil,
                addOns: [ImageAddOnUse] = [], use: ImageBasis.Use = .keep, change: Double = ImageBasis.usualChange,
                firmness: Double = ImageBasis.usualFirmness) {
        self.firmness = firmness
        self.shape = shape
        self.steps = steps
        self.guidance = guidance
        self.negativePrompt = negativePrompt
        self.seed = seed
        self.addOns = addOns
        self.use = use
        self.change = change
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        shape = try container.decodeIfPresent(ImageShape.self, forKey: .shape)
        steps = try container.decodeIfPresent(Int.self, forKey: .steps)
        guidance = try container.decodeIfPresent(Double.self, forKey: .guidance)
        negativePrompt = try container.decodeIfPresent(String.self, forKey: .negativePrompt) ?? ""
        seed = try container.decodeIfPresent(Int.self, forKey: .seed)
        addOns = try container.decodeIfPresent([ImageAddOnUse].self, forKey: .addOns) ?? []
        use = try container.decodeIfPresent(ImageBasis.Use.self, forKey: .use) ?? .keep
        change = try container.decodeIfPresent(Double.self, forKey: .change) ?? ImageBasis.usualChange
        firmness = try container.decodeIfPresent(Double.self, forKey: .firmness) ?? ImageBasis.usualFirmness
    }

    /// These options in the form the Images window keeps its own in, which is what a request is built from.
    public var asImageSettings: ImageSettings {
        var settings = ImageSettings()
        settings.steps = steps
        settings.guidance = guidance
        settings.negativePrompt = negativePrompt
        settings.seed = seed
        return settings
    }
}

/// How a PDF looks.
public struct WorkflowDocumentOptions: Codable, Hashable, Sendable {
    public enum Look: String, Codable, CaseIterable, Identifiable, Sendable {
        case modern, classic

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .modern: return "Modern"
            case .classic: return "Classic"
            }
        }
    }

    public enum Paper: String, Codable, CaseIterable, Identifiable, Sendable {
        case letter, a4

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .letter: return "US Letter"
            case .a4: return "A4"
            }
        }

        /// In points, 72 to the inch.
        public var size: CGSize {
            switch self {
            case .letter: return CGSize(width: 612, height: 792)
            case .a4: return CGSize(width: 595, height: 842)
            }
        }

        /// The paper used where this Mac is set up to be.
        public static var usual: Paper { Locale.current.measurementSystem == .us ? .letter : .a4 }
    }

    public var look: Look
    public var paper: Paper
    public var numbersPages: Bool

    public init(look: Look = .modern, paper: Paper = .usual, numbersPages: Bool = true) {
        self.look = look
        self.paper = paper
        self.numbersPages = numbersPages
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        look = try container.decodeIfPresent(Look.self, forKey: .look) ?? .modern
        paper = try container.decodeIfPresent(Paper.self, forKey: .paper) ?? .usual
        numbersPages = try container.decodeIfPresent(Bool.self, forKey: .numbersPages) ?? true
    }
}

// MARK: - Models and pictures

extension WorkflowStep {
    /// What the step's image model has to be able to do. `nil` for a step without one.
    public var purpose: ImageModelPurpose? {
        switch kind {
        case .makePicture: return .drawing
        // Any model that draws can draw over a picture. Only some can be shown one and keep what is in it.
        case .changePicture: return picture.use == .keep ? .changing : .drawing
        case .writePrompt, .writeText, .createPDF, .makeTestData, .combineFiles, .summarizePDF: return nil
        }
    }

    /// Whether an image model of this family can do the step.
    public func suits(_ family: ImageFamily) -> Bool {
        // A family that keeps a picture's look through helper files can do so once those are on this Mac.
        if kind == .changePicture, picture.use == .keep, ImageHelper.likeness.isReady(for: family) { return true }
        return purpose?.suits(family) ?? false
    }

    /// Whether the picture that is changed is shown to the model, which keeps its person and scene, and not drawn over.
    public func keepsPicture(with family: ImageFamily?) -> Bool {
        guard kind == .changePicture else { return false }
        guard let family else { return picture.use == .keep }
        return basis(from: id, for: family).use == .keep
    }

    /// Whether the model keeps the picture through its likeness files. It is then shown the picture for its look only,
    /// and has to be told the whole of the new one, where a model made for editing is told what to change.
    public func keepsLook(with family: ImageFamily?) -> Bool {
        guard let family else { return false }
        return keepsPicture(with: family) && !family.keepsPersonAndScene
    }

    /// How a picture is started from, as a model of a family on this Mac can do it.
    func basis(from pictureID: UUID, for family: ImageFamily) -> ImageBasis {
        ImageBasis(pictureID: pictureID, use: picture.use, change: picture.change, firmness: picture.firmness).resolvedForThisMac(family)
    }

    /// What the prompt for the step's picture is for, in the terms a chat model is told of it.
    public func promptPurpose(with family: ImageFamily) -> ImagePromptWriter.Purpose {
        ImagePromptWriter.purpose(basis: kind == .changePicture ? basis(from: id, for: family) : nil, family: family)
    }

    /// The picture the step asks a model for. `source` is the one it changes, for a step that changes one.
    ///
    /// Everything comes from the step's own options. What is set in the Images window has no part in it.
    public func pictureRequest(prompt: String, for model: InstalledImageModel, source: GeneratedImage? = nil, addOns: [ImageAddOnUse] = []) -> ImageRequest {
        let basis = source.map { basis(from: $0.id, for: model.spec.family) }
        let same = source.map { ImageShape.nearest(toWidth: $0.request.width, height: $0.request.height) }
        // A picture drawn over another has to have its proportions. One that is only shown it can have any, and has the same unless told otherwise.
        let shape = (basis?.use == .redraw ? same : picture.shape ?? same) ?? .square
        var request = ImageRequest(prompt: prompt, settings: picture.asImageSettings, recipe: model.recipe, size: shape.size(for: model.spec), addOns: addOns)
        request.basis = basis
        return request
    }
}

// MARK: - What each step works from

extension Workflow {
    /// The texts a step at `index` could work from, nearest first.
    public func textSources(before index: Int) -> [WorkflowSource] {
        steps.prefix(max(0, index)).reversed().filter { $0.kind.output == .text }.map { .step($0.id) } + [.start]
    }

    /// The pictures a step at `index` could work from, nearest first.
    public func pictureSources(before index: Int) -> [WorkflowSource] {
        steps.prefix(max(0, index)).reversed().filter { $0.kind.output == .picture }.map { .step($0.id) } + [.startPicture]
    }

    /// What a new step is given until the user chooses otherwise.
    public func usualSources(for kind: WorkflowStep.Kind, at index: Int) -> (texts: [WorkflowSource], pictures: [WorkflowSource]) {
        let texts = textSources(before: index), pictures = pictureSources(before: index)
        switch kind {
        case .writePrompt, .writeText, .makePicture:
            return (texts.prefix(1).map { $0 }, [])
        case .changePicture:
            // A prompt written since the last picture was made is about how to change it. One written before
            // the picture is what the picture was drawn from, and drawing it again is not a change.
            let earlier = steps.prefix(max(0, index))
            let lastPicture = earlier.lastIndex { $0.kind.output == .picture } ?? -1
            let since = earlier.lastIndex { $0.kind.output == .text }.flatMap { $0 > lastPicture ? steps[$0].id : nil }
            return (since.map { [.step($0)] } ?? [], pictures.prefix(1).map { $0 })
        case .createPDF:
            // Prompts are for image models, not for reading, so they are left out unless there is nothing else.
            let written = steps.prefix(max(0, index)).last { $0.kind == .writeText || $0.kind == .summarizePDF }.map { WorkflowSource.step($0.id) }
            let made = steps.prefix(max(0, index)).last { $0.kind.output == .picture }.map { WorkflowSource.step($0.id) }
            return ([written ?? (made == nil ? texts.first ?? .start : nil)].compactMap { $0 }, [made].compactMap { $0 })
        case .makeTestData, .combineFiles, .summarizePDF:
            // These work with files, and are given a folder or a file in place of a text.
            return ([], [])
        }
    }

    /// The earlier steps whose files a step at `index` could work with, nearest first: folders that were filled for a step that
    /// combines files, and PDFs for one that reads them.
    public func fileSources(for kind: WorkflowStep.Kind, before index: Int) -> [UUID] {
        steps.prefix(max(0, index)).reversed().filter { earlier in
            switch kind {
            case .combineFiles: return earlier.kind.output == .folder
            case .summarizePDF: return earlier.kind.output == .document
            default: return false
            }
        }.map(\.id)
    }

    /// Where a new step's files are until the user chooses otherwise: what the nearest earlier step made, when one made the right thing.
    /// Otherwise a PDF to read is asked for each time, since reading the same one again would be of little use, and a folder is chosen once.
    public func usualFiles(for kind: WorkflowStep.Kind, at index: Int) -> WorkflowFiles {
        if let earlier = fileSources(for: kind, before: index).first { return WorkflowFiles(origin: .step, stepID: earlier) }
        return WorkflowFiles(origin: kind == .summarizePDF ? .asked : .chosen)
    }

    /// Adds a step at the end, wired to what comes before it.
    @discardableResult
    public mutating func append(_ kind: WorkflowStep.Kind) -> WorkflowStep {
        var step = WorkflowStep(kind: kind)
        (step.texts, step.pictures) = usualSources(for: kind, at: steps.count)
        step.files = usualFiles(for: kind, at: steps.count)
        steps.append(step)
        return step
    }

    /// Changes what a step does. What it was told belongs to what it did, so it starts afresh, in the same place.
    public mutating func setKind(_ kind: WorkflowStep.Kind, ofStepAt index: Int) {
        guard steps.indices.contains(index), steps[index].kind != kind else { return }
        rearrange { steps in
            steps[index] = WorkflowStep(id: steps[index].id, kind: kind)
        }
        (steps[index].texts, steps[index].pictures) = usualSources(for: kind, at: index)
        steps[index].files = usualFiles(for: kind, at: index)
    }

    public mutating func removeStep(_ id: UUID) {
        rearrange { $0.removeAll { $0.id == id } }
    }

    /// Swaps a step with the one before or after it.
    public mutating func moveStep(_ id: UUID, by offset: Int) {
        guard let from = index(of: id), steps.indices.contains(from + offset) else { return }
        rearrange { $0.swapAt(from, from + offset) }
    }

    /// Changes the row of steps, and what they work from with it.
    ///
    /// A step that worked from just what a new one in its place would be given goes on doing so wherever it ends up. So a prompt
    /// that is put in front of a picture is what the picture is drawn from, and when two changes trade places the second still
    /// builds on the first. A step that was given something else keeps that for as long as it comes earlier.
    private mutating func rearrange(_ change: (inout [WorkflowStep]) -> Void) {
        let usual = Set(steps.enumerated().filter { index, step in
            let given = usualSources(for: step.kind, at: index)
            return step.texts == given.texts && step.pictures == given.pictures
        }.map(\.element.id))
        // The same goes for files: a step that took them from where a new one would goes on doing so. A folder chosen by hand is not given up.
        let usualFiles = Set(steps.enumerated().filter { index, step in
            let given = usualFiles(for: step.kind, at: index)
            return step.kind.usesFiles && step.files.origin == given.origin && step.files.stepID == given.stepID && step.files.path.isEmpty
        }.map(\.element.id))
        change(&steps)
        for (index, step) in steps.enumerated() where usual.contains(step.id) {
            (steps[index].texts, steps[index].pictures) = usualSources(for: step.kind, at: index)
        }
        for (index, step) in steps.enumerated() where usualFiles.contains(step.id) {
            steps[index].files = self.usualFiles(for: step.kind, at: index)
        }
        repairSources()
    }

    /// Makes every step work only from what comes before it, in the order it is made.
    ///
    /// A source that is gone, comes later, or is of the wrong sort is dropped. A step left with nothing
    /// that it had before gets what a new step in its place would be given.
    public mutating func repairSources() {
        for index in steps.indices {
            let usual = usualSources(for: steps[index].kind, at: index)
            let hadTexts = !steps[index].texts.isEmpty, hadPictures = !steps[index].pictures.isEmpty
            steps[index].texts = textSources(before: index).reversed().filter(steps[index].texts.contains)
            steps[index].pictures = pictureSources(before: index).reversed().filter(steps[index].pictures.contains)
            if hadTexts, steps[index].texts.isEmpty { steps[index].texts = usual.texts }
            if hadPictures, steps[index].pictures.isEmpty { steps[index].pictures = usual.pictures }
            // Files of a step that is gone, comes later or no longer makes any give way to what a new step would be given. A folder that was chosen before is kept.
            if steps[index].files.origin == .step, !fileSources(for: steps[index].kind, before: index).contains(where: { $0 == steps[index].files.stepID }) {
                let path = steps[index].files.path
                steps[index].files = usualFiles(for: steps[index].kind, at: index)
                steps[index].files.path = path
            }
        }
    }

    /// The picture step that a prompt is written for: the first later one that uses it.
    public func reader(ofPromptFrom stepID: UUID) -> WorkflowStep? {
        guard let index = index(of: stepID) else { return nil }
        return steps.dropFirst(index + 1).first { $0.usesImageModel && $0.texts.contains(.step(stepID)) }
    }

    /// The next step a wizard would suggest: the first that has not been taken yet of those the kind usually has.
    public var suggestedNextKind: WorkflowStep.Kind {
        switch kind {
        case .images:
            guard let last = steps.last else { return .writePrompt }
            return last.kind == .writePrompt && !steps.contains { $0.kind.output == .picture } ? .makePicture : .changePicture
        case .other:
            switch steps.last?.kind {
            case .writeText, .summarizePDF: return .createPDF
            case .makeTestData: return .combineFiles
            default: return .writeText
            }
        }
    }

    /// What is wrong with how the steps are put together, apart from the models, by step. The text says what to do about it.
    public func problems(ofStepAt index: Int) -> [String] {
        guard steps.indices.contains(index) else { return [] }
        let step = steps[index]
        let hasWords = step.asksEachTime || !step.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch step.kind {
        case .writePrompt, .writeText:
            return hasWords || !step.texts.isEmpty ? [] : ["Say what it should write."]
        case .makePicture:
            return hasWords || !step.texts.isEmpty ? [] : ["Choose where its prompt comes from, or write one."]
        case .changePicture:
            var problems: [String] = []
            if step.pictures.isEmpty { problems.append("Choose the picture to change.") }
            if !hasWords, step.texts.isEmpty { problems.append("Say what to change, or have it asked each time.") }
            return problems
        case .createPDF:
            return step.texts.isEmpty && step.pictures.isEmpty ? ["Choose what goes in the PDF."] : []
        case .makeTestData:
            return (isUnplaced(step) ? ["Choose the folder the files go in."] : []) + step.data.problems
        case .combineFiles:
            return isUnplaced(step) ? ["Choose the folder the files are in."] : []
        case .summarizePDF:
            return isUnplaced(step) ? ["Choose the PDF, or have it asked for each time."] : []
        }
    }

    /// Whether a step's folder or file was to be chosen in its setup and has not been.
    private func isUnplaced(_ step: WorkflowStep) -> Bool {
        step.files.origin == .chosen && step.files.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A name to start from, made of what the steps do.
    public var suggestedName: String {
        switch kind {
        case .images:
            let writes = steps.contains { $0.kind == .writePrompt }, changes = steps.contains { $0.kind == .changePicture }
            let makes = steps.contains { $0.kind == .makePicture }
            switch (writes, makes, changes) {
            case (true, true, true): return "Prompt, Picture and Edit"
            case (true, true, false): return "Prompt and Picture"
            case (_, true, true): return "Picture and Edit"
            case (_, false, true): return "Picture Edit"
            default: return "Picture"
            }
        case .other:
            let kinds = Set(steps.map(\.kind))
            if kinds.contains(.makeTestData) { return kinds.contains(.combineFiles) ? "Test Data, Combined" : "Test Data" }
            if kinds.contains(.combineFiles) { return "Combined Files" }
            if kinds.contains(.summarizePDF) { return "PDF Summary" }
            if steps.contains(where: { $0.kind == .createPDF }) { return steps.contains { $0.kind.output == .picture } ? "Illustrated PDF" : "Written PDF" }
            return steps.contains { $0.kind.output == .picture } ? "Text and Pictures" : "Writing"
        }
    }
}
