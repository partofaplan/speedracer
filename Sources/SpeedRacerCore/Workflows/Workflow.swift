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
            case .other: return [.writeText, .createPDF, .writePrompt, .makePicture, .changePicture]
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
    /// The steps whose words are asked for each time. A PDF in the app's own look has no use for any.
    public var askingSteps: [WorkflowStep] { steps.filter { $0.asksEachTime && ($0.needsModel || $0.modelPath != nil) } }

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

        public var id: String { rawValue }

        /// What a step leaves for the steps after it.
        public enum Output: Sendable { case text, picture, document }

        public var output: Output {
            switch self {
            case .writePrompt, .writeText: return .text
            case .makePicture, .changePicture: return .picture
            case .createPDF: return .document
            }
        }

        public var label: String {
            switch self {
            case .writePrompt: return "Write a Prompt"
            case .makePicture: return "Make a Picture"
            case .changePicture: return "Change a Picture"
            case .writeText: return "Write Text"
            case .createPDF: return "Create a PDF"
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
            }
        }

        /// The hub's tags that models for this step carry, best first.
        public var tasks: [ModelTask] {
            switch self {
            case .writePrompt: return [.textGeneration, .imageTextToText, .anyToAny]
            case .writeText: return [.textGeneration, .imageTextToText, .anyToAny, .translation]
            case .makePicture: return [.textToImage]
            case .changePicture: return [.imageToImage, .imageTextToImage]
            case .createPDF: return [.textGeneration]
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

    public init(id: UUID = UUID(), kind: Kind, name: String = "", modelPath: String? = nil, modelName: String? = nil, instruction: String? = nil,
                asksEachTime: Bool = false, texts: [WorkflowSource] = [], pictures: [WorkflowSource] = [],
                picture: WorkflowPictureOptions = WorkflowPictureOptions(), document: WorkflowDocumentOptions = WorkflowDocumentOptions(),
                thinksFirst: Bool = false) {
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
    }

    /// The step's own name, or what its kind is called.
    public var title: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? kind.label : trimmed
    }

    /// Whether the step cannot be done without a model.
    public var needsModel: Bool { kind != .createPDF }
    /// Whether a text model does the step.
    public var usesTextModel: Bool { kind == .writePrompt || kind == .writeText || (kind == .createPDF && modelPath != nil) }
    public var usesImageModel: Bool { kind == .makePicture || kind == .changePicture }
}

extension WorkflowStep.Kind {
    /// What a new step of this kind is told, for the user to change.
    public var usualInstruction: String {
        switch self {
        case .writePrompt: return "Turn the idea into one detailed picture prompt: the subject, what it is doing, the place, the light and the style."
        case .makePicture, .changePicture: return ""
        case .writeText: return "Write a clear, well-organized text about this, with a title and short sections."
        case .createPDF: return ""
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
        case .writePrompt, .writeText, .createPDF: return nil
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
            let written = steps.prefix(max(0, index)).last { $0.kind == .writeText }.map { WorkflowSource.step($0.id) }
            let made = steps.prefix(max(0, index)).last { $0.kind.output == .picture }.map { WorkflowSource.step($0.id) }
            return ([written ?? (made == nil ? texts.first ?? .start : nil)].compactMap { $0 }, [made].compactMap { $0 })
        }
    }

    /// Adds a step at the end, wired to what comes before it.
    @discardableResult
    public mutating func append(_ kind: WorkflowStep.Kind) -> WorkflowStep {
        var step = WorkflowStep(kind: kind)
        (step.texts, step.pictures) = usualSources(for: kind, at: steps.count)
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
        change(&steps)
        for (index, step) in steps.enumerated() where usual.contains(step.id) {
            (steps[index].texts, steps[index].pictures) = usualSources(for: step.kind, at: index)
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
            return steps.last?.kind == .writeText ? .createPDF : .writeText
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
        }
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
            if steps.contains(where: { $0.kind == .createPDF }) { return steps.contains { $0.kind.output == .picture } ? "Illustrated PDF" : "Written PDF" }
            return steps.contains { $0.kind.output == .picture } ? "Text and Pictures" : "Writing"
        }
    }
}
