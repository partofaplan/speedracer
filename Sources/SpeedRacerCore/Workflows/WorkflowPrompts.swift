import Foundation

/// Words the text steps of a workflow send to their models.
public enum WorkflowPrompts {
    /// A text given to a step, with what it is.
    public struct Material: Equatable, Sendable {
        public var label: String
        public var text: String

        public init(label: String, text: String) {
            self.label = label
            self.text = text
        }
    }

    /// What the prompt a step writes is for.
    public enum Reader: Equatable, Sendable {
        /// Drawing a new picture.
        case drawing(ImageFamily?)
        /// Changing a picture the image model is shown.
        case changing(ImageFamily?)
        /// Drawing over a picture, which needs the whole picture described.
        case drawingOver(ImageFamily?)
    }

    /// The image model that reads the prompt a step writes, when it is known which: its name, how it reads, what the prompt
    /// is for, and the words that the add-ons of its step need to find in the prompt.
    public struct ImageReader: Equatable, Sendable {
        public var modelName: String
        public var family: ImageFamily
        public var style: ImagePromptWriter.Style
        public var purpose: ImagePromptWriter.Purpose
        public var words: [String]

        public init(modelName: String, family: ImageFamily, style: ImagePromptWriter.Style, purpose: ImagePromptWriter.Purpose, words: [String] = []) {
            self.modelName = modelName
            self.family = family
            self.style = style
            self.purpose = purpose
            self.words = words
        }
    }

    /// What the prompt that a step writes is for, going by the picture step that uses it. `family` says which family of model a step has.
    public static func reader(ofPromptFrom stepID: UUID, in workflow: Workflow, family: (WorkflowStep) -> ImageFamily?) -> Reader {
        guard let step = workflow.reader(ofPromptFrom: stepID) else { return .drawing(nil) }
        let family = family(step)
        guard step.kind == .changePicture else { return .drawing(family) }
        return step.keepsPicture(with: family) ? .changing(family) : .drawingOver(family)
    }

    /// What an image model of a family reads best. Stable Diffusion's reader stops after about 75 tokens; the newer
    /// families read whole paragraphs, and do better with them.
    private static func length(for family: ImageFamily?) -> String {
        switch family {
        case .sd1, .sd2, .sdxl:
            return "Write at most 45 words, as short descriptive phrases separated by commas, with the most important first. The image model reads no further than that."
        default:
            return "Write one paragraph of 50 to 120 words in plain, concrete sentences."
        }
    }

    static func system(for step: WorkflowStep, reader: Reader = .drawing(nil), isForDocument: Bool = false, imageReader: ImageReader? = nil) -> String {
        switch step.kind {
        case .writePrompt:
            // The model that reads the prompt is known: the chat model is told which it is and how it reads, as the wand in Images tells it.
            if let imageReader {
                return ImagePromptWriter.system(forInstructions: true, modelName: imageReader.modelName, family: imageReader.family, style: imageReader.style,
                                                purpose: imageReader.purpose, keeping: imageReader.words)
            }
            let job: String
            switch reader {
            case .drawing(let family):
                job = "You write prompts for an image model. It draws exactly what the prompt describes and nothing else reaches it, so the prompt has to say what is seen: "
                    + "the subject, what it is doing, the place, the light and the style. " + length(for: family)
            case .drawingOver(let family):
                job = "You write prompts for an image model that draws over an existing picture. Describe the whole picture as it should look when it is done, "
                    + "with what stays as well as what is new. " + length(for: family)
            case .changing:
                job = "You write instructions for an image model that is shown a picture and changes it. Say only what should be different, as an instruction, "
                    + "and say that everything else stays the same. Write one to three sentences."
            }
            return job + " Write in English, whatever language you are asked in. Answer with the prompt and nothing else: "
                + "no title, no quotation marks, no list, no second version and no explanation."
        case .writeText:
            return "You write one part of a larger job, and your answer is used as it is. Follow the instruction and use the material you are given. "
                + "Do not make up facts, names or numbers that the material does not support. "
                + "Use Markdown where it helps: headings, lists, tables. "
                + (isForDocument ? "Your answer is printed as a document, so start with its title as a level-one heading. " : "")
                + "Answer with the finished text and nothing else: no greeting, no remarks about the task, no offer to do more."
        case .createPDF, .makePicture, .changePicture, .makeTestData, .combineFiles, .summarizePDF:
            return ""
        }
    }

    // MARK: Summaries

    private static let pdfNote = "The text was read from the pages of a PDF, so lines may break in odd places, tables may be jumbled, and page headers and footers repeat. "

    /// What a model is sent to summarize a PDF that it can read in one go.
    public static func summaryTurns(instruction: String, name: String, text: String) -> [ChatClient.Turn] {
        let system = "You summarize documents. " + pdfNote
            + "Follow the instruction. Keep to what the document says: do not add facts, names, dates or figures that are not in it, and say so when something it should say is missing. "
            + "Use Markdown where it helps: short headings, lists, bold for the terms that matter. "
            + "Answer with the summary and nothing else: no greeting, no remarks about the task, no offer to do more."
        return [ChatClient.Turn(role: "system", content: system),
                ChatClient.Turn(role: "user", content: message(instruction: instruction, materials: [Material(label: "The document, “\(name)”:", text: text)]))]
    }

    /// What a model is sent for one part of a PDF that is too long to read at once. It takes notes, which a summary is written from afterward.
    public static func notesTurns(instruction: String, name: String, text: String, part: Int, of count: Int) -> [ChatClient.Turn] {
        let system = "You take notes on one part of a long document, for someone who will write a summary of the whole from the notes of all its parts and will not see the document. "
            + pdfNote
            + "Note what this part says: its points, and the names, dates, figures and decisions that matter, as a plain list of full sentences. "
            + "Keep to what the text says, and leave out what is only layout. Answer with the notes and nothing else."
        let wanted = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = "This is part \(part) of \(count) of “\(name)”."
            + (wanted.isEmpty ? "" : " The summary that will be written from your notes is to follow this instruction, so note what it needs: \(wanted)")
        return [ChatClient.Turn(role: "system", content: system),
                ChatClient.Turn(role: "user", content: message(instruction: user, materials: [Material(label: "Part \(part):", text: text)]))]
    }

    /// What a model is sent to write the summary of a long PDF from the notes on its parts. `isFinal` is false when the notes are
    /// themselves too long and are only being shortened.
    public static func summaryTurns(instruction: String, name: String, notes: [String], isFinal: Bool = true) -> [ChatClient.Turn] {
        let system = isFinal
            ? "You write the summary of a long document from notes that were taken on its parts, in order. Follow the instruction. "
                + "Keep to what the notes say: do not add facts, names, dates or figures. Do not mention the notes or the parts: write about the document. "
                + "Use Markdown where it helps. Answer with the summary and nothing else: no greeting, no remarks about the task, no offer to do more."
            : "You are given notes that were taken on parts of a long document, in order. Shorten them to about half their length as one plain list, "
                + "keeping the points, names, dates and figures that matter most. Answer with the shorter notes and nothing else."
        let materials = notes.enumerated().map { Material(label: "Notes on part \($0 + 1):", text: $1) }
        return [ChatClient.Turn(role: "system", content: system),
                ChatClient.Turn(role: "user", content: message(instruction: isFinal ? "The document is “\(name)”. \(instruction)" : "", materials: materials))]
    }

    // MARK: Test data

    /// What a model is sent to think up values for a column of test data.
    public static func valuesTurns(description: String, column: String, count: Int) -> [ChatClient.Turn] {
        let system = "You make up values for a column of test data. Answer with \(count) different values, one to a line, and nothing else: "
            + "no numbering, no bullets, no quotation marks, no heading and no explanation. Each value is short and fits on its line."
        return [ChatClient.Turn(role: "system", content: system),
                ChatClient.Turn(role: "user", content: "The column is called “\(column)”. It holds: \(description.trimmingCharacters(in: .whitespacesAndNewlines))")]
    }

    /// The values in a model's answer to that: its lines, without the numbers, bullets and quotes a model may add all the same.
    public static func values(from answer: String) -> [String] {
        var seen = Set<String>()
        return WorkflowText.withoutThinking(answer).split(whereSeparator: \.isNewline).compactMap { line -> String? in
            var value = line.trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("```") { return nil }
            if let marker = value.range(of: #"^([-*•]|[0-9]{1,3}[.)])\s+"#, options: .regularExpression) { value.removeSubrange(marker) }
            if value.hasSuffix(",") { value.removeLast() }
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'` ").union(.whitespaces))
            // A line that ends in a colon announces the values, and is not one.
            if value.hasSuffix(":") { return nil }
            return value.isEmpty || value.count > 200 || !seen.insert(value.lowercased()).inserted ? nil : value
        }
    }

    /// What a step that writes sends to its model.
    public static func turns(for step: WorkflowStep, instruction: String, materials: [Material], reader: Reader = .drawing(nil),
                             isForDocument: Bool = false, imageReader: ImageReader? = nil) -> [ChatClient.Turn] {
        [ChatClient.Turn(role: "system", content: system(for: step, reader: reader, isForDocument: isForDocument, imageReader: imageReader)),
         ChatClient.Turn(role: "user", content: message(instruction: instruction, materials: materials))]
    }

    /// The instruction, then each text under what it is.
    static func message(instruction: String, materials: [Material]) -> String {
        let instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let texts = materials
            .map { Material(label: $0.label, text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.text.isEmpty }
            .map { "\($0.label)\n\"\"\"\n\($0.text)\n\"\"\"" }
        return ([instruction].filter { !$0.isEmpty } + texts).joined(separator: "\n\n")
    }

    /// What a model that designs a PDF's pages is sent. Each of `pictures` has the name the page places it by, and what it shows.
    ///
    /// The page is printed with scripts off and nothing fetched, so it is told to keep to what will work: many
    /// models made for web pages otherwise lean on a style library that they load from elsewhere.
    public static func designTurns(instruction: String, materials: [Material], pictures: [(name: String, description: String)],
                                   options: WorkflowDocumentOptions) -> [ChatClient.Turn] {
        var rules = [
            "You design printed pages. Lay out the material you are given as one complete HTML document that will be printed on \(options.paper.label) paper, in portrait.",
            "Rules:",
            "- Put all styling in one <style> element, as plain CSS. Do not use Tailwind, Bootstrap or any other framework, and do not load fonts, scripts, styles or pictures from anywhere. Nothing outside the document can be reached.",
            "- Do not write JavaScript. It is not run.",
            "- Use fonts that every Mac has, such as -apple-system, Helvetica Neue, Georgia or Avenir Next.",
            "- Design for paper: a white page, dark text of 10 to 12 points, no navigation bars, no buttons, no hover effects, no fixed heights and no full-screen sections. Leave the page margins to the printer.",
            "- Give text a plain color, not a gradient, and draw any chart as inline SVG. Filters, masks, conic gradients and CSS columns do not print.",
            "- Use all of the text you are given, word for word. Do not shorten it, add to it or make anything up.",
        ]
        if !pictures.isEmpty {
            rules.append("- Place \(pictures.count == 1 ? "this picture" : "each of these pictures") once, at a sensible size, and use no others:")
            rules += pictures.map { picture in
                let words = picture.description.split(whereSeparator: \.isWhitespace).prefix(25).joined(separator: " ")
                return "  <img src=\"\(picture.name)\">" + (words.isEmpty ? "" : " shows: \(words)")
            }
        } else {
            rules.append("- There are no pictures. Do not add any.")
        }
        rules.append("Answer with the HTML and nothing else, from <!DOCTYPE html> to </html>.")
        return [ChatClient.Turn(role: "system", content: rules.joined(separator: "\n")),
                ChatClient.Turn(role: "user", content: message(instruction: instruction, materials: materials))]
    }

    /// A rough count of the tokens in a request, high rather than low: about three bytes of words each, and one for each digit
    /// and sign, which is how many models read tables of figures and code.
    public static func roughTokens(_ turns: [ChatClient.Turn]) -> Int {
        turns.reduce(turns.count * 8) { $0 + roughTokens(of: $1.content) }
    }

    /// The same count for one text.
    public static func roughTokens(of text: String) -> Int {
        var words = 0, signs = 0
        for byte in text.utf8 {
            switch byte {
            case 0x41...0x5A, 0x61...0x7A, 0x80..., 0x20: words += 1
            default: signs += 1
            }
        }
        return words / 3 + signs
    }

    /// The prompt an image model is given: the texts of a picture step, then its own words.
    ///
    /// `earlierPrompt` is what the picture that is drawn over was made from. A model that draws over a picture is not
    /// told what is in it, so a change alone would leave it guessing at the rest.
    public static func picturePrompt(texts: [String], instruction: String, earlierPrompt: String? = nil) -> String {
        var parts = texts
        if texts.isEmpty, let earlierPrompt { parts.append(earlierPrompt) }
        parts.append(instruction)
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.reduce("") { sentence, part in
            guard !sentence.isEmpty else { return part }
            return sentence + (sentence.last.map { ".!?,;:".contains($0) } == true ? " " : ". ") + part
        }
    }
}

/// Cleans up what a model answered, so that the next step gets the thing itself.
public enum WorkflowText {
    private static func pattern(_ text: String) -> NSRegularExpression { try! NSRegularExpression(pattern: text) }

    // A tag in backticks is one that the text talks about.
    private static let thinking = pattern("(?is)(?<!`)<(think|thinking|reasoning)>.*?</\\1>(?!`)")
    private static let openThinking = pattern("(?is)^\\s*<(think|thinking|reasoning)>.*$")
    private static let closedThinking = pattern("(?is)^.*(?<!`)</(think|thinking|reasoning)>(?!`)")
    /// What may follow the words of a label: a name in brackets, as in "Option 2 (More Dramatic):".
    private static let labelName = "(\\s*\\([^()]{1,120}\\))?"
    /// Words before "prompt" that call it the last word on what was asked for.
    private static let lastWords = "enhanced|expanded|final|improved|optimi[sz]ed|refined|revised|updated"
    /// Those that leave no doubt that it is the prompt which was asked for.
    private static let ownWords = "the|ai|image|picture|text-to-image|generation|main|positive|detailed|full|complete|\(lastWords)"
    /// Any that say nothing about the picture. "Watercolor Version:" may be what to change about it.
    private static let plainWords = "\(ownWords)|alternat(iv)?e|another|other|different|edit|editing|english|bonus|extra|optional|short|shorter|long|longer|simple|simpler|simplified|compact|concise|condensed|midjourney|stable|diffusion|sdxl|flux|dall-e"
    /// "Prompt:", "**Image Prompt 1:**", "Description:" and the like at the start of a line.
    private static let promptLabel = pattern("(?i)^[\\s*_#>\"“]*((the|image|picture|final|revised|edit|editing|detailed|full|complete)\\s+)*(prompt|instruction|description)s?(\\s*#?\\d+)?[*_\\s]*:[*_\\s]*")
    /// The same for the prompt itself, whatever may stand before it.
    private static let ownLabel = pattern("(?i)^[\\s*_#>\"“]*((\(ownWords))\\s+){0,5}((prompt|edit instruction)s?(\\s*#?1)?|(\(lastWords))\\s+((\(ownWords))\\s+){0,5}prompts?\(labelName))[*_\\s]*(:[*_\\s]*|$)")
    /// The start of a prompt or of a version of it: "Shorter Version:", "Midjourney Prompt:", "Option B (Stormy):", "Option 2 – Stormy", or "Option 2" on a line of its own.
    private static let versionLabel = pattern("(?i)^[\\s*_#>\"“]*(((\(plainWords))\\s+){0,5}(prompt|option|version|variation|alternative)s?\(labelName)[*_\\s]*:[*_\\s]*|(prompt|option|version|variation|alternative|idea)\\s*#?(\\d{1,2}|[a-d])\\b\(labelName)[*_\\s]*(:[*_\\s]*|\\s[–—-]\\s+|$))")
    /// The same without a colon, which has to be a heading for any but the usual words.
    private static let versionLine = pattern("(?i)^[\\s*_#>\"“]*(((\(ownWords))\\s+){0,5}prompts?|(option|version|variation|alternative)s?)[*_\\s]*$")
    private static let versionTitle = pattern("(?i)^\\W*((\(plainWords))\\s+){0,5}(prompt|option|version|variation|alternative)s?\(labelName)\\W*$")
    /// "Style Prompt:" and the like, whose words may be a part of the prompt. A sentence such as "a sign with the prompt: go" is no label.
    private static let otherPrompt = pattern("(?i)^([\\s*_#>\"“]*(?!(?:an?|and|at|for|in|of|on|that|to|with)\\b)[a-z-]+(?:\\s+(?!(?:an?|and|at|for|in|of|on|that|to|with)\\b)[a-z-]+)?)\\s+prompts?\(labelName)[*_\\s]*:[*_\\s]*")
    /// The first of several versions with names, and one that only comes after a first: "Option 2:", "Variations:", "Another Version:".
    private static let firstLabel = pattern("(?i)^[\\s*_#>\"“]*((prompt|option|version)\\s*#?(1|a)\\s*[(–—-]|idea\\s*#?(1|a)\\b)")
    private static let laterLabel = pattern("(?i)^[\\s*_#>\"“]*([a-z-]+\\s+){0,5}((prompt|option|version|variation|alternative|idea)\\s*#?([2-9]|\\d\\d|[b-d])\\b|(prompts|options|versions|variations|alternatives)\\b|(alternat(iv)?e|another|other|different|bonus|extra)\\b)")
    /// A heading, or a few words that are bold from the first to the last. A sentence in bold is part of the prompt.
    private static let titleLine = pattern("^(#{1,6}\\s+\\S.*|(\\*\\*|__)[^*_]{0,79}[^*_.,;!?](\\*\\*|__):?)$")
    /// Words that speak of the prompt, such as "Final Prompt for the Image Model".
    private static let aboutPrompt = pattern("(?i)^\\W*([\\w'’-]+\\s+){0,4}(prompt|instruction|description)s?(\\s+(for|to|of)\\b.*)?\\W*$")
    private static let titleLabel = pattern("(?i)^[\\s*_#>\"“]*title[*_\\s]*:[*_\\s]*")
    private static let lineLabel = pattern("(?i)^\\W*(sure|okay|ok|certainly|of course|absolutely|here)\\b[^\\n]{0,120}:\\W*$")
    /// "Sure! Here's your prompt." It has to speak of the prompt, as a picture's description may start with any word.
    private static let opening = pattern("(?i)^\\W*(sure|okay|ok|certainly|of course|absolutely|great|here|i|i'd|i’d|i've|i’ve)\\b[^\\n]{0,120}\\b(prompt|instruction|description)s?\\b[^\\n]{0,60}$")
    /// Words to the reader about the task, such as "Great idea!", "Here are three options for you." or "I came up with two takes on it." With a
    /// prompt on the same line, it is not one: "Sure! A lighthouse at dusk."
    private static let greeting = pattern("(?i)^(?=.{1,300}$)\\W*((sure|okay|ok|certainly|of course|absolutely|alright|got it|great|perfect|understood|sounds good|happy to help|no problem|love it|thanks|thank you)\\W*$|(?=(sure|okay|ok|certainly|of course|absolutely|alright|got it|great|good|nice|lovely|wonderful|fantastic|cool|fun|perfect|understood|thanks|thank you|happy to|here|below|these|this is|i|we|let('|’)s|let me|based on|as requested|your)\\b)(?=[^:]*\\b(prompts?|options?|versions?|variations?|alternatives?|ideas?|takes|(a|my|another) take|request|you|your|let('|’)s (add|build|craft|create|give|make|turn|write)|(i|i('|’)ve) (came|created|focused|imagined|kept|made|tried|wrote)|i can (also )?(add|create|make|write))\\b)[^:]*:?\\W*$)")
    /// Speaks of several and hands them over, as in "Here are two prompts:". They may come as a numbered list.
    private static let several = pattern("(?i)\\b(prompts|options|versions|variations|alternatives)\\b[^:]*:\\W*$")
    private static let number = pattern("^[\\s*_]*(\\d{1,2})[.)][*_]*\\s+")
    /// A line that only sets things apart. Models also copy the quotation marks that a text is given to them in.
    private static let divider = pattern("^([-*_=]{3,}|\"{3})$")
    private static let negativeLine = pattern("(?i)^\\W*((negative|avoid|exclude)(\\s+prompt)?s?\\W*:|((optional|possible|suggested|recommended|example|sample)\\s+)?negative\\s+prompts?\(labelName)\\W*(:|$))")
    /// What a model says when it is done, as if to someone who is reading.
    private static let closing = pattern("(?i)^\\W*(let me know|feel free|i hope|would you like|if you('d|’d| would) like)\\b")
    /// The start of what is said about a prompt after it, or of another one: "Why this prompt works:", "To help me refine it, could you tell me:", "Or, in a more dramatic tone:".
    private static let afterword = pattern("(?i)^\\W*(why (this|these|it|i|the (prompt|version|description|image|picture))\\b[^:.]{0,60}:|to help me\\b[^:]{0,120}:\\W*$|(explanation|rationale)\\W*:|or\\s*:\\W*$|(or\\s*,|alternatively\\b)[^.:]{0,80}:\\W*$|((optional|possible|suggested)\\b|(additional|further|other)\\b[^:]*\\b(consider|optional|desired|refine|enhance|if you)\\b)[^:]{0,100}:\\W*$)")
    /// The same about a prompt.
    private static let remark = pattern("(?i)^\\W*(note|alternatively|if you|let me know|feel free|i hope|would you like|this (image )?(prompt|description))\\b")

    private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func removing(_ expression: NSRegularExpression, from text: String) -> String {
        expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    /// Takes out thinking that a model wrote into its answer. Thinking that never ended leaves nothing, as nothing was answered.
    public static func withoutThinking(_ text: String) -> String {
        guard text.contains("<") else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var result = removing(thinking, from: text)
        // Some models start in the middle of thinking and only mark where it ends.
        result = removing(closedThinking, from: result)
        result = removing(openThinking, from: result)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isFence(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces).hasPrefix("```") }

    /// How much there is in some lines, spaces aside.
    private static func length(_ lines: ArraySlice<String>) -> Int { lines.joined().trimmingCharacters(in: .whitespacesAndNewlines).count }

    /// What is inside a code fence, when the text is one or has one after a few words of introduction.
    /// A text that only has code blocks in it is left alone.
    static func unfenced(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        guard let open = lines.firstIndex(where: isFence), length(lines[..<open]) <= 120 else { return text }
        // The text may start, and even end, on the line of the fence itself. One word there is only the kind of block.
        let ticks = CharacterSet(charactersIn: "` ")
        let first = lines[open].trimmingCharacters(in: ticks)
        func inside(_ rest: String) -> String { first.contains(" ") ? [first, rest].filter { !$0.isEmpty }.joined(separator: "\n") : rest }
        guard let close = lines[(open + 1)...].lastIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "```" }) else {
            return inside(lines[(open + 1)...].joined(separator: "\n").trimmingCharacters(in: ticks.union(.newlines)))
        }
        // With another fence between the two, or more said after them, these are blocks in a longer text.
        guard length(lines[(close + 1)...]) <= 200, !lines[(open + 1)..<close].contains(where: isFence) else { return text }
        return inside(lines[(open + 1)..<close].joined(separator: "\n"))
    }

    /// Whether what is said before and after a block only hands it over: "Here it is:", an offer to change it, or a few words with much more
    /// in the block. Otherwise the block is an example in a longer text.
    private static func isHandedOver(_ block: ArraySlice<String>, before: ArraySlice<String> = [], after: ArraySlice<String>) -> Bool {
        let introduction = before.joined().trimmingCharacters(in: .whitespacesAndNewlines), remark = after.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let said = (introduction.hasSuffix(":") && introduction.count <= 200 ? 0 : introduction.count) + (matches(closing, remark) ? 0 : remark.count)
        return said == 0 || said <= 500 && said * 2 <= length(block)
    }

    /// A document that a model put in a fence marked as Markdown, whatever it says about it. It may have blocks of its own.
    private static func document(in lines: [String]) -> String? {
        guard let open = lines.firstIndex(where: isFence), ["```markdown", "```md"].contains(lines[open].trimmingCharacters(in: .whitespaces).lowercased()) else { return nil }
        // The fences inside come in pairs. One left over is the end of the document, and without one it was not closed.
        let fences = lines.indices.filter { $0 > open && isFence(lines[$0]) }
        let close = fences.count.isMultiple(of: 2) ? lines.count : fences[fences.count - 1]
        let block = lines[(open + 1)..<close]
        return isHandedOver(block, before: lines[..<open], after: lines[min(close + 1, lines.count)...]) ? block.joined(separator: "\n") : nil
    }

    /// What follows a label on its line, or nil when the line does not start with one. Of "Style Prompt: watercolor", it is "Style: watercolor".
    private static func afterLabel(_ line: String) -> String? {
        if matches(versionLabel, line) { return removing(versionLabel, from: line) }
        if matches(otherPrompt, line) { return otherPrompt.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "$1: ") }
        return matches(versionLine, line) || matches(titleLine, line) && matches(versionTitle, line) ? "" : nil
    }

    /// Leaves out what a model says before a prompt that has a label. What may be the prompt itself is never given up for something after it.
    private static func fromLabel(_ paragraphs: [String]) -> [String] {
        // Before a prompt that is marked as one there is a title or a friendly word.
        if let own = paragraphs.firstIndex(where: { matches(ownLabel, $0) }), own < paragraphs.count - 1 || !removing(ownLabel, from: paragraphs[own]).isEmpty { return Array(paragraphs[own...]) }
        guard let first = paragraphs.first, afterLabel(first) == nil, let label = paragraphs.firstIndex(where: { afterLabel($0) != nil }) else { return paragraphs }
        let version = [afterLabel(paragraphs[label]) ?? ""].filter { !$0.isEmpty } + paragraphs[(label + 1)...].prefix { afterLabel($0) == nil }
        let before = paragraphs[..<label].filter { !matches(greeting, $0) }
        if !version.isEmpty {
            // With nothing but words to the reader before it, it is the prompt. A title or a remark is kept with it, as it may say something about the picture.
            let isFirst = matches(firstLabel, paragraphs[label]) && !matches(greeting, paragraphs[label - 1])
            let isShort = length(before[...]) <= max(40, length(version[...]) / 2)
            if before.isEmpty || isFirst || isShort && !matches(laterLabel, paragraphs[label]) { return before + version }
        }
        // Otherwise the label starts another version, and so do words to the reader right before it.
        return Array(paragraphs[...(paragraphs[1..<label].lastIndex { !matches(greeting, $0) } ?? 0)])
    }

    /// One plain paragraph for an image model: no thinking, introduction, label, quotation marks, list of things to avoid or closing remark.
    public static func prompt(from answer: String) -> String {
        var paragraphs = unfenced(withoutThinking(answer)).components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !matches(divider, $0) }
        if let first = paragraphs.first, matches(greeting, first), matches(several, first) {
            paragraphs = paragraphs.map { number.stringByReplacingMatches(in: $0, range: NSRange($0.startIndex..., in: $0), withTemplate: "Option $1: ") }
        }
        if paragraphs.count > 1, let first = paragraphs.first,
           matches(lineLabel, first) || matches(opening, first) || first.trimmingCharacters(in: CharacterSet(charactersIn: "*_ ")).hasSuffix(":") && first.count <= 80 { paragraphs.removeFirst() }
        if let negative = paragraphs.firstIndex(where: { matches(negativeLine, $0) }), negative > 0 { paragraphs.removeSubrange(negative...) }
        while paragraphs.count > 1, let last = paragraphs.last, matches(remark, last) { paragraphs.removeLast() }
        if let afterword = paragraphs.dropFirst().firstIndex(where: { matches(afterword, $0) }) { paragraphs.removeSubrange(afterword...) }
        paragraphs = fromLabel(paragraphs)
        // The label may have a line of its own.
        if paragraphs.count > 1, let first = paragraphs.first, removing(ownLabel, from: first).isEmpty || afterLabel(first)?.isEmpty == true { paragraphs.removeFirst() }
        // A title that speaks of the prompt is for people who read. Any other may be all that says what the picture shows, or what to change
        // about it, as in "**Make the car blue**" over "Everything else stays the same."
        if paragraphs.count > 1, matches(titleLine, paragraphs[0]), matches(aboutPrompt, paragraphs[0]) { paragraphs.removeFirst() }
        // A second version is not part of the first. "Description:" only starts one when the first has a label as well: it may be a line of a longer one.
        let isLabeled = paragraphs.first.map { matches(promptLabel, $0) } ?? false
        if let second = paragraphs.dropFirst().firstIndex(where: { afterLabel($0) != nil || isLabeled && matches(promptLabel, $0) }) { paragraphs.removeSubrange(second...) }

        var text = paragraphs.map { line in
            var line = line
            while let mark = line.first, "#>".contains(mark) { line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
            if line.hasPrefix("- ") || line.hasPrefix("* ") { line = String(line.dropFirst(2)) }
            return line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        }.reduce("") { text, line in
            // Lines that each say one thing do not run into each other. One that goes on in small letters was only wrapped.
            guard let end = text.last else { return line }
            return text + (end.isLetter || end.isNumber ? (line.first?.isUppercase == true ? ". " : " ") : " ") + line
        }
        // A label is taken off when something follows it.
        if case let rest = removing(versionLabel, from: text), !rest.isEmpty { text = rest }
        for label in [promptLabel, titleLabel] { text = removing(label, from: text) }
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for (open, close) in [("\"", "\""), ("“", "”"), ("'", "'"), ("`", "`")] where text.count > 2 && text.hasPrefix(open) && text.hasSuffix(close) {
            // Quotation marks around the whole of it, and not around its first and last words.
            let inside = text.dropFirst().dropLast()
            if !inside.contains(open), !inside.contains(close) { text = String(inside) }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A text as the model meant it: no thinking, and no code fence around the whole of it.
    public static func text(from answer: String) -> String {
        let text = withoutThinking(answer)
        let lines = text.components(separatedBy: "\n")
        if let document = document(in: lines) { return document.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let first = lines.first?.trimmingCharacters(in: .whitespaces).lowercased(), ["```", "```text"].contains(first) else { return text }
        // A block with something said about it is a part of the text, and not a wrapping around it.
        if let close = lines.dropFirst().lastIndex(where: isFence), !isHandedOver(lines[1..<close], after: lines[(close + 1)...]) { return text }
        return unfenced(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Typed text as Markdown that keeps its lines. A single line break is only a space in Markdown, which is not what someone typing means by it.
    public static func keepingLines(_ typed: String) -> String {
        typed.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces).isEmpty ? "" : $0 + "  " }.joined(separator: "\n")
    }

    private static func withoutAddresses(_ text: String) -> String {
        text.replacingOccurrences(of: #"\]\([^)\s]*\)|<?https?://[^\s<>)]+>?"#, with: " ", options: .regularExpression)
    }

    /// Whether most of the words in some texts are in a script that is read from right to left, such as Arabic or Hebrew.
    /// One of these may well start with a title or a name in another script.
    static func isRightToLeft(_ texts: [String]) -> Bool {
        var right = 0, left = 0
        for word in withoutAddresses(texts.joined(separator: " ")).split(whereSeparator: { !$0.isLetter }) {
            switch word.unicodeScalars.first?.value ?? 0 {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: right += 1
            default: left += 1
            }
        }
        return right > left
    }

    /// The part of a text's words that a page made from it does not have, from 0 to 1. A model asked to lay out a text may shorten it instead.
    public static func missingShare(of texts: [String], in page: String) -> Double {
        func words(_ text: String) -> Set<Substring> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 3 })
        }
        // Where a link leads is behind its words, and not one of them.
        let wanted = words(withoutAddresses(texts.joined(separator: " ")))
        guard !wanted.isEmpty else { return 0 }
        var visible = page
        for (pattern, replacement) in [("(?is)<style\\b.*?</style\\s*>", " "), ("<[^>]*>", " "), ("&nbsp;", " "), ("&(amp|lt|gt|quot|#39);", " ")] {
            visible = visible.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return Double(wanted.subtracting(words(visible)).count) / Double(wanted.count)
    }

    /// The HTML document in an answer. `nil` when the answer holds none.
    public static func html(from answer: String) -> String? {
        let text = withoutThinking(answer)
        if let start = text.range(of: "<!doctype html", options: .caseInsensitive) ?? text.range(of: "<html", options: .caseInsensitive) {
            let end = text.range(of: "</html>", options: [.caseInsensitive, .backwards])?.upperBound ?? text.endIndex
            return start.lowerBound < end ? String(text[start.lowerBound..<end]) : nil
        }
        // A piece of a page, which the app puts a page around.
        let piece = unfenced(text)
        guard ["<body", "<div", "<section", "<main", "<article", "<header", "<h1", "<h2", "<p>", "<p ", "<table", "<ul"].contains(where: { piece.range(of: $0, options: .caseInsensitive) != nil }) else { return nil }
        return piece.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The first heading of a Markdown text, for naming the document made from it.
    public static func title(ofMarkdown text: String) -> String? {
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let hashes = trimmed.prefix { $0 == "#" }.count
            guard (1...3).contains(hashes), trimmed.dropFirst(hashes).first == " " else { continue }
            // Hashes may close a heading as well. What is between them can have emphasis, links and the like in it.
            let heading = trimmed.dropFirst(hashes).replacingOccurrences(of: #"\s#+$|<[^>]*>"#, with: " ", options: .regularExpression)
            let words = (try? AttributedString(markdown: heading, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map { String($0.characters) } ?? heading
            let title = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !title.isEmpty { return title }
        }
        return nil
    }

    /// The heading or title of a web page, for the same.
    public static func title(ofHTML page: String) -> String? {
        for name in ["h1", "title"] {
            guard let open = page.range(of: "<\(name)\\b[^>]*>", options: [.regularExpression, .caseInsensitive]),
                  let close = page.range(of: "</\(name)", options: .caseInsensitive, range: open.upperBound..<page.endIndex) else { continue }
            var words = page[open.upperBound..<close.lowerBound].replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
            for (code, sign) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] { words = words.replacingOccurrences(of: code, with: sign) }
            words = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !words.isEmpty { return words }
        }
        return nil
    }

    /// A file name made of a title a model wrote: letters, digits and harmless punctuation, not too long, and never hidden.
    public static func fileName(for title: String, extension ending: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_,&'()"))
        let words = String(title.unicodeScalars.map { allowed.contains($0) ? Character($0) : " " }).split(separator: " ").joined(separator: " ")
        let name = String(words.prefix(70)).trimmingCharacters(in: CharacterSet(charactersIn: " -_,"))
        return (name.isEmpty ? "Document" : name) + "." + ending
    }
}
