import Foundation

/// What a model is for, going by the tag its repository carries on Hugging Face: "text-generation",
/// "image-to-image" and so on.
///
/// The tag is the uploader's own word. About one repository in six has none, and some have the
/// wrong one, so it is shown and it narrows a search, but whether a file can run is always decided
/// by looking at the file.
public struct ModelTask: Hashable, Sendable {
    /// The tag as the hub writes it, for example "image-to-image".
    public let tag: String

    public init?(_ tag: String?) {
        guard let tag = tag?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !tag.isEmpty else { return nil }
        self.tag = tag
    }

    private init(known tag: String) { self.tag = tag }

    public static let textGeneration = ModelTask(known: "text-generation")
    public static let imageTextToText = ModelTask(known: "image-text-to-text")
    public static let imageToText = ModelTask(known: "image-to-text")
    public static let anyToAny = ModelTask(known: "any-to-any")
    public static let translation = ModelTask(known: "translation")
    public static let summarization = ModelTask(known: "summarization")
    public static let questionAnswering = ModelTask(known: "question-answering")
    public static let textToImage = ModelTask(known: "text-to-image")
    public static let imageToImage = ModelTask(known: "image-to-image")
    public static let imageTextToImage = ModelTask(known: "image-text-to-image")
    public static let textToVideo = ModelTask(known: "text-to-video")
    public static let imageToVideo = ModelTask(known: "image-to-video")

    /// The kinds of chat model a search can be narrowed to, the most useful here first.
    public static let textFilters: [ModelTask] = [.textGeneration, .imageTextToText, .anyToAny, .translation, .summarization, .questionAnswering, .imageToText]

    // MARK: Words for it

    /// Tags whose names on the hub do not follow from the tag itself.
    private static let irregularLabels = [
        "fill-mask": "Fill-Mask",
        "zero-shot-classification": "Zero-Shot Classification",
        "zero-shot-image-classification": "Zero-Shot Image Classification",
        "zero-shot-object-detection": "Zero-Shot Object Detection",
    ]

    /// The tag as the hub's own pages show it, for example "Image-to-Image".
    public var label: String {
        if let known = Self.irregularLabels[tag] { return known }
        let words = tag.split(separator: "-").map(String.init)
        // "text-to-image" keeps its hyphens on the hub. A tag that is only a name, such as "text-ranking", does not.
        let isConversion = words.dropFirst().dropLast().contains("to")
        return words.map { word in
            if word == "to", isConversion { return word }
            return word == "3d" ? "3D" : word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: isConversion ? "-" : " ")
    }

    /// What goes in and what comes out, in plain words. `nil` for a tag this version does not know.
    public var explanation: String? {
        switch tag {
        case "text-generation": return "Reads text and writes text."
        case "image-text-to-text": return "Reads text and pictures, and writes text."
        case "image-to-text": return "Reads a picture and writes text, such as a description or the words in a scan."
        case "any-to-any": return "Reads more than one kind of thing, such as text, pictures and sound, and may make more than one."
        case "audio-text-to-text": return "Listens to a recording and answers in text."
        case "video-text-to-text": return "Watches a video and answers in text."
        case "visual-question-answering": return "Answers questions about a picture."
        case "document-question-answering": return "Answers questions about a scanned page."
        case "translation": return "Translates text from one language to another."
        case "summarization": return "Shortens text."
        case "question-answering": return "Answers questions about a text you give it."
        case "text-to-image": return "Draws a picture from a prompt."
        case "image-to-image": return "Changes a picture you give it."
        case "image-text-to-image": return "Makes a new picture from a picture and a prompt."
        case "text-to-video": return "Makes a video from a prompt."
        case "image-to-video", "image-text-to-video": return "Makes a video from a picture."
        case "text-to-speech": return "Reads text aloud."
        case "text-to-audio": return "Makes sound or music from a prompt."
        case "automatic-speech-recognition": return "Writes down what is said in a recording."
        case "feature-extraction", "sentence-similarity": return "Turns text into numbers that say how alike two texts are, for searching."
        case "text-ranking": return "Sorts search results by how well they match."
        case "text-classification", "token-classification", "zero-shot-classification": return "Sorts text into categories."
        case "fill-mask": return "Fills in a missing word."
        default: return nil
        }
    }

    /// What SpeedRacer can do with a model of this kind.
    public enum Use: Sendable {
        /// Text in, text out: chat, automations, and the writing steps of a workflow.
        case text
        /// Meant to be shown pictures, sound or video as well, which SpeedRacer does not do. Its text side works.
        case textOnly
        /// The point of the model is something SpeedRacer cannot give it, such as a picture to read.
        case poorFit
        /// Makes or changes pictures, in the Images window and the picture steps of a workflow.
        case pictures
        /// Makes clips. The Images window runs one model of this kind.
        case video
        /// Nothing: SpeedRacer has no engine for it, or this version does not know the tag.
        case none
    }

    public var use: Use {
        switch tag {
        case "text-generation", "translation", "summarization", "question-answering", "table-question-answering": return .text
        case "image-text-to-text", "any-to-any", "audio-text-to-text", "video-text-to-text": return .textOnly
        case "image-to-text", "visual-question-answering", "document-question-answering": return .poorFit
        case "text-to-image", "image-to-image", "image-text-to-image": return .pictures
        case "text-to-video", "image-to-video", "image-text-to-video": return .video
        default: return .none
        }
    }

    /// Whether a model of this kind can be asked to write something. One with a tag this version does not know is given the benefit of the doubt.
    public var canWrite: Bool {
        switch use {
        case .text, .textOnly: return true
        case .poorFit, .pictures, .video: return false
        case .none: return explanation == nil
        }
    }

    /// What SpeedRacer can do with a model of this kind, as a sentence. `nil` when there is nothing certain to say.
    public var useNote: String? {
        switch use {
        case .text: return "SpeedRacer uses models like this for chat, automations and the writing steps of a workflow."
        case .textOnly: return "SpeedRacer gives it text only: it chats and writes like any other model, but cannot be shown a picture or a recording."
        case .poorFit: return "SpeedRacer cannot show a model a picture, so a model like this is of little use here."
        case .pictures: return "SpeedRacer runs models like this in Images and in the picture steps of a workflow."
        case .video: return "SpeedRacer runs one model of this kind, FastWan 2.2 (5B), in Images, where it makes clips of a few seconds. Most video models are too large for a laptop."
        case .none: return nil
        }
    }
}

extension ModelTask: Codable {
    /// Kept as the bare tag.
    public init(from decoder: Decoder) throws {
        tag = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(tag)
    }
}
