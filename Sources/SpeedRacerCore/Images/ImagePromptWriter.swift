import Foundation

/// What a chat model is sent to turn the words someone typed into a prompt for one particular image model, and what is
/// made of its answer.
///
/// Image models read prompts differently. Stable Diffusion and SDXL take in short phrases and little past the first
/// fifty words; some SDXL models were trained on tags and want marks of quality in front; the newer families read whole
/// paragraphs. So the chat model is told which model the prompt is for, how that one reads, and what the prompt is for:
/// a new picture, a change to one it is shown, or a clip.
public enum ImagePromptWriter {
    /// How a model was taught to read a prompt.
    public enum Style: Equatable, Sendable {
        /// Short phrases separated by commas: Stable Diffusion and SDXL.
        case phrases
        /// Tags with marks of quality in front: SDXL models of the Pony Diffusion kind.
        case ponyTags
        /// Tags as anime picture boards use them: SDXL models of the Illustrious, NoobAI and Animagine kinds.
        case boardTags
        /// Whole sentences: the families that read a prompt with a language model.
        case sentences
    }

    /// What the prompt is for.
    public enum Purpose: Equatable, Sendable {
        /// A new picture from the prompt alone.
        case drawing
        /// A new picture by a model that is shown an earlier one for its look, and needs the whole of the new one described.
        case likeness
        /// A change to a picture the model is shown, which is told only what is different.
        case changing
        /// A picture drawn over another, which needs the whole picture described.
        case drawingOver
        /// A clip from the prompt alone.
        case filming
        /// A clip that begins with a picture.
        case continuing
    }

    /// The tags a Pony Diffusion model is told to draw well with.
    public static let ponyOpening = "score_9, score_8_up, score_7_up"

    /// How a model reads, going by its family and by what its name says of the kind of SDXL model it is.
    /// `fileName` is asked as well, since a name may have been tidied.
    public static func style(family: ImageFamily, name: String, fileName: String = "") -> Style {
        switch family {
        case .sd1, .sd2: return .phrases
        case .sdxl:
            let names = (name + " " + fileName).lowercased()
            if ["pony", "pdxl"].contains(where: names.contains) { return .ponyTags }
            if ["illustrious", "noobai", "animagine"].contains(where: names.contains) { return .boardTags }
            return .phrases
        case .zImage, .flux1, .flux2Klein4B, .flux2Klein9B, .flux3Klein, .flux1Kontext, .qwenImageEdit, .wan22, .mossImage: return .sentences
        }
    }

    /// What a prompt is for, going by the starting point as the model can use it. See `ImageBasis.resolved(for:likeness:)`.
    public static func purpose(basis: ImageBasis?, family: ImageFamily) -> Purpose {
        switch basis?.use {
        case .keep: return family.keepsPersonAndScene ? .changing : .likeness
        case .redraw: return .drawingOver
        case .begin: return .continuing
        case nil: return family.makesVideo ? .filming : .drawing
        }
    }

    /// What kind of model it is, in words for the chat model.
    private static func kind(_ family: ImageFamily, _ style: Style) -> String {
        switch (family, style) {
        case (.sdxl, .ponyTags): return "an SDXL model of the Pony Diffusion kind"
        case (.sdxl, .boardTags): return "an SDXL model of the kind that was trained on the tags of anime picture boards"
        case (.sdxl, _): return "an SDXL model"
        case (.wan22, _): return "a \(family.label) model, which makes short video clips"
        default: return "a \(family.label) model"
        }
    }

    private static func job(_ purpose: Purpose) -> String {
        switch purpose {
        case .drawing:
            return "It draws a new picture from the prompt alone. Nothing else reaches it, so the prompt has to say what is seen: "
                + "the subject, what it is doing, the place, the light and the kind of picture."
        case .likeness:
            return "It is shown an earlier picture for the look of the person and the place in it, and draws a new picture from the prompt. "
                + "Describe the whole new picture: the same person and place in a few words, and what is different now."
        case .changing:
            return "It is shown a picture and changes it. Write an instruction that says only what should be different, and that everything else stays the same. "
                + "Write one to three plain sentences."
        case .drawingOver:
            return "It draws over an existing picture. Describe the whole picture as it should look when it is done, with what stays as well as what is new."
        case .filming:
            return "It makes a few seconds of video from the prompt alone. Say who or what is seen, what moves and how, the place and the light, and how the camera sees it."
        case .continuing:
            return "It makes a few seconds of video that begin with a picture it is given. Say what happens next: what moves and how, and what the camera does. "
                + "What the picture already shows needs only a few words."
        }
    }

    /// How the model reads, as rules for the chat model. A model that changes a picture is given an instruction, which has no other rules.
    private static func reading(_ family: ImageFamily, _ style: Style, _ purpose: Purpose) -> [String] {
        guard purpose != .changing else { return [] }
        let late = "It takes little notice of what comes later, so the most important comes first."
        let plain = "Use no weights, brackets or other marks."
        switch style {
        case .phrases:
            return ["Write short descriptive phrases separated by commas, not sentences: the subject, what it is doing, the place, the light, then the kind of picture, "
                        + "such as a photograph or an oil painting.",
                    "Write at most \(family == .sdxl ? 50 : 40) words, and say each thing once. " + late, plain,
                    "For example, “a tall man fishing from a pier at dawn” becomes: a tall man fishing from a wooden pier, calm sea, dawn, soft golden light, wide shot, photograph"]
        case .ponyTags:
            return ["Begin with exactly these tags, which tell it to draw well: \(ponyOpening)",
                    "Then write lowercase tags and short phrases separated by commas, not sentences, the way picture boards tag their pictures: how many people there are "
                        + "(1girl, 1boy, 2girls, no humans), their looks and clothes, what they are doing, the place, the light and the framing.",
                    "Add tags for the look that is asked for: photo, realistic for a photograph, or source_anime or source_cartoon for a drawing. "
                        + "When no look is asked for, go by the model's name.",
                    "Write at most 50 words after the first three tags, and say each thing once. " + late, plain,
                    "For example, “a tall man fishing from a pier at dawn” becomes: \(ponyOpening), 1boy, tall man, fishing, holding fishing rod, pier, sea, dawn, soft light, wide shot"]
        case .boardTags:
            return ["Write lowercase tags separated by commas, not sentences, the way anime picture boards tag their pictures: how many people there are "
                        + "(1girl, 1boy, 2girls, no humans), their looks and clothes, what they are doing, the place, the light and the framing. "
                        + "Use a short phrase where no tag fits.",
                    "End with exactly these tags, which tell it to draw well: masterpiece, best quality",
                    "Write at most 50 words, and say each thing once. " + late, plain,
                    "For example, “a tall man fishing from a pier at dawn” becomes: 1boy, tall, fishing, holding fishing rod, pier, ocean, dawn, soft lighting, wide shot, masterpiece, best quality"]
        case .sentences:
            return ["It reads whole sentences. Write one paragraph of \(family.makesVideo ? "50 to 100" : "50 to 120") words in plain, concrete sentences, "
                        + "the way one would describe it to somebody who cannot see it. Say only what can be seen.",
                    "Say what kind of picture it is, such as a photograph or an oil painting. Lists of tags, and words of praise such as “masterpiece” or “8k”, do nothing for it.",
                    "Words that are to be written in the picture go in quotation marks."]
        }
    }

    /// What the chat model is told before it is given the words to turn into a prompt.
    ///
    /// `words` are those that add-ons in use need to find in the prompt, and `holdsPose` says that the pose is given to the
    /// image model as a drawing. With more than one of `versions`, it is asked for that many prompts to choose among.
    ///
    /// `forInstructions` is for a step of a workflow, which is given an instruction and material to write the prompt from,
    /// where the wand is given the words a person typed for the picture itself.
    public static func system(forInstructions: Bool = false, modelName: String, family: ImageFamily, style: Style, purpose: Purpose, holdsPose: Bool = false,
                              keeping words: [String] = [], versions: Int = 1) -> String {
        var keep = forInstructions ? [
            "What the instruction and the material say is to be seen. Do not add people, things or happenings that they do not call for. "
                + "Where they leave the look open, you may add what makes a good picture: light, framing, texture.",
            "Names and unusual words, as they are written there.",
        ] : [
            "Everything the person asked for. Do not add people, things or happenings that they did not ask for, and leave none out. "
                + "Where they left the look open, you may add what makes a good picture: light, framing, texture.",
            "Names and unusual words, as the person wrote them.",
        ]
        if !words.isEmpty {
            keep.append("\(words.count == 1 ? "This word switches" : "These words switch") on an add-on, and must be in the prompt exactly as written: " + words.joined(separator: ", "))
        }
        if holdsPose {
            keep.append("How the body is held is given to the model separately, as a drawing. Keep a pose that the person named, in a few words, and do not make one up.")
        }
        func list(_ rules: [String]) -> String { rules.map { "- " + $0 }.joined(separator: "\n") }
        let reading = reading(family, style, purpose)
        return [
            forInstructions
                ? "You write a prompt for one particular image model, as one step of a larger job. Follow the instruction and use the material you are given. "
                    + "Your prompt says what is to be seen in the way this model reads best."
                : "You turn what a person typed into a prompt for one particular image model. Their words say what they want to see. "
                    + "Your prompt says the same in the way this model reads best.",
            "The image model is “\(modelName)”, \(kind(family, style)). " + job(purpose),
            reading.isEmpty ? "" : "How this model reads a prompt:\n" + list(reading),
            "What to keep:\n" + list(keep),
            versions > 1
                ? "Write in English, whatever language the person wrote in. Write \(versions) versions of the prompt for the person to choose among. "
                    + "Each keeps everything they asked for. The versions differ in what they left open, such as the framing, the light, the time of day or the mood. "
                    + "Number them \((1...versions).map { "\($0)." }.joined(separator: ", ")), each on a line of its own, and write nothing else: "
                    + "no titles, no quotation marks, no list of things to avoid and no explanation."
                : "Write in English, whatever language \(forInstructions ? "you are asked in" : "the person wrote in"). Answer with the prompt and nothing else: "
                    + "no title, no quotation marks around it, no second version, no list of things to avoid and no explanation.",
        ].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// What the chat model is sent. `earlierPrompt` is what the starting picture was made from, when that is known: a model
    /// that needs the whole picture described is otherwise left guessing at what the person did not say again.
    public static func turns(typed: String, modelName: String, family: ImageFamily, style: Style, purpose: Purpose, holdsPose: Bool = false,
                             keeping words: [String] = [], earlierPrompt: String? = nil, versions: Int = 1) -> [ChatClient.Turn] {
        var materials = [WorkflowPrompts.Material(label: "What the person typed:", text: typed)]
        if let earlierPrompt, purpose == .likeness || purpose == .drawingOver {
            materials.append(WorkflowPrompts.Material(label: "What the picture it starts from was made from, for what the person did not say again:", text: earlierPrompt))
        }
        return [ChatClient.Turn(role: "system", content: system(modelName: modelName, family: family, style: style, purpose: purpose, holdsPose: holdsPose, keeping: words,
                                                                versions: versions)),
                ChatClient.Turn(role: "user", content: WorkflowPrompts.message(instruction: "", materials: materials))]
    }

    /// The most words that are kept of a prompt made of phrases. A small chat model may go on listing well past what it was
    /// asked for, and the image model reads little of that.
    static let mostWords = 70

    /// A prompt made of phrases with each said once, and no more of them than come to `words` words. A model that has run
    /// out of things to say tends to say the same ones again.
    static func withoutRepeats(_ prompt: String, words: Int) -> String {
        var seen: Set<String> = [], kept: [String] = [], count = 0
        for phrase in prompt.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !phrase.isEmpty {
            guard seen.insert(phrase.lowercased()).inserted else { continue }
            count += phrase.split(whereSeparator: \.isWhitespace).count
            // What comes first is kept whole, however long it is.
            if count > words, !kept.isEmpty { break }
            kept.append(phrase)
        }
        return kept.joined(separator: ", ")
    }

    /// The prompt in a chat model's answer, without what it may have said around it. A Pony Diffusion model's has the tags
    /// it is told to draw well with in front, whether or not the chat model wrote them.
    public static func prompt(from answer: String, style: Style, purpose: Purpose) -> String {
        var prompt = WorkflowText.prompt(from: answer)
        if style != .sentences, purpose != .changing {
            // A list of tags has no use for a full stop.
            while prompt.hasSuffix(".") || prompt.hasSuffix(",") { prompt = String(prompt.dropLast()).trimmingCharacters(in: .whitespaces) }
            prompt = withoutRepeats(prompt, words: mostWords)
        }
        if style == .ponyTags, purpose != .changing, !prompt.isEmpty, !prompt.lowercased().contains("score_9") {
            prompt = ponyOpening + ", " + prompt
        }
        return prompt
    }

    /// The most versions of a prompt that are asked for at once, and taken from an answer.
    public static let mostVersions = 4

    /// Where a version begins: "2.", "2)", "**2.**", or "Version 2:" with or without the prompt after it on the line.
    private static let versionStart = try! NSRegularExpression(
        pattern: "(?i)^[\\s*_#>]*(?:(?:\\d{1,2}[.)])|(?:(?:version|option|prompt|variation)\\s*#?\\d{1,2}\\s*[:.)–—-]?))[*_]*(?:\\s+|$)")

    /// The prompts in an answer that was asked for several, each cleaned as `prompt(from:style:purpose:)` cleans one, with
    /// none said twice. An answer that numbers nothing is taken for one prompt.
    public static func prompts(from answer: String, style: Style, purpose: Purpose) -> [String] {
        let lines = WorkflowText.unfenced(WorkflowText.withoutThinking(answer)).components(separatedBy: "\n")
        var items: [String] = []
        for line in lines {
            let range = NSRange(line.startIndex..., in: line)
            if let match = versionStart.firstMatch(in: line, range: range), let end = Range(match.range, in: line)?.upperBound {
                items.append(String(line[end...]))
            } else if !items.isEmpty {
                // What comes before the first number is said to the reader. What comes after one belongs to it.
                items[items.count - 1] += "\n" + line
            }
        }
        guard items.count > 1 else { return [prompt(from: answer, style: style, purpose: purpose)].filter { !$0.isEmpty } }
        var seen: Set<String> = [], prompts: [String] = []
        for item in items {
            let prompt = prompt(from: item, style: style, purpose: purpose)
            if !prompt.isEmpty, seen.insert(prompt.lowercased()).inserted { prompts.append(prompt) }
        }
        return Array(prompts.prefix(mostVersions))
    }
}
