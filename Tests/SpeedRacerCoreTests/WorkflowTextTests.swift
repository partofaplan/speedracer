import Foundation
import Testing
@testable import SpeedRacerCore

/// What becomes of a model's answer before the next step gets it.
@Suite struct WorkflowAnswerTests {
    private let scene = "A lighthouse on a rocky shore at dusk, warm light in the window, soft fog, oil painting"

    @Test func aPromptComesOutPlainWhateverIsPutAroundIt() {
        let answers = [
            scene,
            "  \(scene)\n",
            "\"\(scene)\"",
            "“\(scene)”",
            "Prompt: \(scene)",
            "**Prompt:** \(scene)",
            "**Image Prompt**: \(scene)",
            "### Prompt:\n\(scene)",
            "Sure! Here's a detailed prompt for your picture:\n\n\"\(scene)\"",
            "Here is the prompt:\n\n\(scene)\n\nLet me know if you'd like any changes!",
            "```\n\(scene)\n```",
            "```text\n\(scene)\n```",
            "Certainly! Here you go:\n```\n\(scene)\n```\nThis prompt focuses on mood.",
            "<think>\nThe user wants a lighthouse. Prompt: a boat?\n</think>\n\n\(scene)",
            "They want a lighthouse, so I will describe one.\n</think>\n\(scene)",
            "\(scene)\n\nNegative prompt: text, watermark, people",
            "\(scene)\n\n**Avoid:** text",
            "\(scene)\n\nNote: this works best with a wide picture.",
            "Prompt: \(scene)\n\nEdit prompt: The same lighthouse by day",
            "- \(scene)",
            // What stands before a prompt that is marked as one is a title or a friendly word.
            "Sure! Here's your prompt.\n\n**Prompt:** \(scene)",
            "**Title:** Sunset over the harbor\n\n**Prompt:** \(scene)",
            "I'd be happy to help! Here is a detailed prompt based on your idea.\n\nPrompt: \(scene)",
            "Okay, I will write a prompt for a fox picture.\n\nImage prompt: \(scene)",
            "Concept: a lonely lighthouse\n\n**Detailed Prompt:** \(scene)",
            "Sure! Here's your prompt.\n\n\(scene)",
            "### Prompt\n\n\(scene)",
            "Title: \(scene)",
            "**Final Prompt for the Image Model**\n\n\(scene)",
            "## Detailed Scene Description\n\(scene)",
            "**Scene:**\n\(scene)",
            // A fence that starts, and may end, on the line of the text.
            "```\(scene)```",
            "```\(scene)\n```",
            // One version is enough.
            "**Option 1:** \(scene)\n\n**Option 2:** A boat at sea",
            "Option 1:\n\(scene)\n\nOption 2:\nA boat at sea",
            "**Prompt 1:** \(scene)\n\n**Prompt 2:** A boat at sea",
            "Description: \(scene)\n\nDescription: A boat at sea",
            // The first of several, whatever they are called and whatever is said before them.
            "Here are three options for you.\n\nOption 1: \(scene)\n\nOption 2: A boat at sea",
            "Okay, here are a few options, ranging in mood:\n\n**Option 1 (Detailed & Realistic):**\n\n\(scene)\n\n**Option 2 (Dramatic - leaning towards a slightly threatening mood, with darker colors):**\n\nA boat at sea",
            "Great idea! I came up with two takes on it.\n\n**Version A:** \(scene)\n\n**Version B:** A boat at sea",
            "**Prompt 1 (Quiet):** \(scene)\n\n**Prompt 2 (Stormy):** A boat at sea",
            "\(scene)\n\n**Variation 1 (Night):** The same at night",
            "Here are two prompts:\n\n1. \(scene)\n\n2. A boat at sea",
            "**Option 1 – \(scene)**\n\n**Option 2 – A boat at sea**",
            "\(scene)\n\nHere are a few variations:\n\nVariation 1: The same at night.",
            "\(scene)\n\n**Shorter version:**\nA lighthouse at dusk",
            "\(scene)\n\nOr, in a more dramatic tone:\n\nA lighthouse in a storm",
            // Only a prompt that is marked as the one takes the place of what stands before it. Any other may be a part, or something else.
            "\(scene)\n\nEdit prompt: The same lighthouse by day",
            "\(scene)\n\n**Style Prompt:** loose brushwork, a muted palette of blues and greys, visible canvas, soft edges, thick paint",
            "\(scene)\n\nPrompt (Night): The same lighthouse in the dark, with only one lamp lit and no people on the shore",
            "A lighthouse.\n\n**Refined Prompt:** \(scene)",
            // The label may have words of its own, and ideas may come before it.
            "Okay, let's make it cozy!\n\n**Enhanced Prompt:** \(scene)",
            "**Title:** Sunset over the harbor\n\n**Image Generation Prompt:**\n\n\(scene)",
            "Text-to-Image Prompt: \(scene)",
            "**Prompt (Watercolor):** \(scene)",
            "Okay, here are some ideas.\n\n- A boat at sea, with gulls above it and a storm behind it\n- A harbor at night, with many small lights\n\n**Refined Picture Prompt (Combining Ideas):**\n\n\(scene)",
            "**Prompt:** \(scene)\n\n**Optional Negative Prompt:** blurry, low quality",
            "\(scene)\n\n### Negative Prompt\nblurry, low quality",
            // What is said about it afterwards.
            "**Prompt:**\n\n\"\(scene)\"\n\n**Why this prompt works:**\n\n* **Light:** It sets the mood.\n* **Style:** It is timeless.",
            "\(scene)\n\n---\n\nTo help me refine this further, could you tell me:\n\n* Which season is it?",
            "\"\"\"\n\(scene)\n\"\"\"",
        ]
        for answer in answers { #expect(WorkflowText.prompt(from: answer) == scene, "\(answer)") }
    }

    @Test func aPromptKeepsWhatBelongsToIt() {
        // Lines of one description become one paragraph.
        #expect(WorkflowText.prompt(from: "A lighthouse at dusk.\n\nWarm light in the window.\nSoft fog.") == "A lighthouse at dusk. Warm light in the window. Soft fog.")
        for kept in ["A shop sign that reads: OPEN", "\"Wait\" says the sign, and below it \"Go\"", "Here comes the train, seen from the platform",
                     "Notes of a song drift over a piano", "A picture of a cat, description of joy", "A sign with the prompt: go", "Here is a quiet street in the rain", "'Tis the season, a snowy street in the 1890s"] {
            #expect(WorkflowText.prompt(from: kept) == kept, "\(kept)")
        }
        // Lines that each say one thing do not run into each other, and one that was only wrapped goes on.
        #expect(WorkflowText.prompt(from: "Subject: A red fox\nDescription: It sits in the snow.\nStyle: watercolor") == "Subject: A red fox. Description: It sits in the snow. Style: watercolor")
        #expect(WorkflowText.prompt(from: "A lighthouse on a rocky\nshore at dusk") == "A lighthouse on a rocky shore at dusk")
        // Words that look like a label, or like something said to the reader, may be a part of it.
        for (answer, prompt) in [
            "Remove the login prompt": "Remove the login prompt",
            "Remove the login prompt\nKeep the rest.": "Remove the login prompt. Keep the rest.",
            "Make the sky dark.\nOther notes: keep the house as it is.": "Make the sky dark. Other notes: keep the house as it is.",
            "Here is a quiet street in the rain, with warm light in the windows.\n\nVariation 1: The same at night.": "Here is a quiet street in the rain, with warm light in the windows.",
            "Description (left): A cat.\nDescription (right): A dog.": "Description (left): A cat. Description (right): A dog.",
            "Watercolor version: keep the person and the scene, with softer edges.": "Watercolor version: keep the person and the scene, with softer edges.",
            "Subject: a red fox\nColor variations: rust red and cream\nLight: low sun": "Subject: a red fox. Color variations: rust red and cream. Light: low sun",
            "A museum hall with tall windows.\nOther visitors consider the paintings on the far wall": "A museum hall with tall windows. Other visitors consider the paintings on the far wall",
            "Two photographs of one woman.\nLeft version: young, in red.\nRight version: old, in grey.": "Two photographs of one woman. Left version: young, in red. Right version: old, in grey.",
            // A second version does not take the place of the first, even with a friendly word on the same line.
            "Sure! A lighthouse stands on a rocky cliff at dusk, and its warm beam cuts through thin fog.\n\nShorter version: A lighthouse at dusk": "Sure! A lighthouse stands on a rocky cliff at dusk, and its warm beam cuts through thin fog.",
            "We can see a harbor at dusk with three red boats.\n\nVersion 2: The same at night.": "We can see a harbor at dusk with three red boats.",
            // A title or a remark before the only version stays with it.
            "Red Fox in Snow\n\n**Short Version:** \(scene)": "Red Fox in Snow. \(scene)",
            "This scene calls for warm light.\n\n**Option 1 (Realistic):** \(scene)\n\n**Option 2 (Dramatic):** A boat at sea": "This scene calls for warm light. \(scene)",
            "A poster with three lines of lettering.\nWhy It Matters\nBRIGHT\nIDEAS\nIt hangs on a wall.": "A poster with three lines of lettering. Why It Matters. BRIGHT. IDEAS. It hangs on a wall.",
        ] { #expect(WorkflowText.prompt(from: answer) == prompt, "\(answer)") }
        // Emphasis is for people who read, and means nothing to an image model.
        #expect(WorkflowText.prompt(from: "A **red** lighthouse") == "A red lighthouse" && WorkflowText.prompt(from: "**A red lighthouse**") == "A red lighthouse")
        #expect(WorkflowText.prompt(from: "**A lighthouse at dusk.**\n\nSoft fog.") == "A lighthouse at dusk. Soft fog.")
        #expect(WorkflowText.prompt(from: "**A lighthouse**\n**Soft fog**") == "A lighthouse. Soft fog")
        // A first line that looks like a title may be all that says what to show, or what to change.
        for (answer, prompt) in [
            "**Make the car blue**\nEverything else stays the same.": "Make the car blue. Everything else stays the same.",
            "### Change the sky to night\nKeep the rest.": "Change the sky to night. Keep the rest.",
            "**Golden Retriever Puppy**\n\nSoft light, shallow depth of field, sitting in a field of wildflowers.": "Golden Retriever Puppy. Soft light, shallow depth of field, sitting in a field of wildflowers.",
            "**Put the instruction manual in his hand**\nKeep his face.": "Put the instruction manual in his hand. Keep his face.",
            // A label that nothing follows takes nothing away.
            "Here is a quiet street in the rain\n\nAlternative:": "Here is a quiet street in the rain",
            "**Make the car blue**\n\nStyle prompt: Keep the light soft and the background the same.": "Make the car blue. Style: Keep the light soft and the background the same.",
        ] { #expect(WorkflowText.prompt(from: answer) == prompt, "\(answer)") }
        // Thinking that never came to an end was not an answer.
        #expect(WorkflowText.prompt(from: "<think>\nThe user wants a lighthouse, so").isEmpty && WorkflowText.prompt(from: "").isEmpty)
    }

    @Test func anAnswerFromAModelThatIsStuckTakesNoTime() {
        for piece in [":", ": ", "enhanced ", "* ", "\"", "Here is ", "Option 1 ", "( "] {
            let start = Date()
            _ = WorkflowText.prompt(from: "Here is " + String(repeating: piece, count: 20_000 / piece.count) + "x\n\nOption 2: a boat")
            #expect(Date().timeIntervalSince(start) < 5, "\(piece)")
        }
    }

    @Test func aTextIsLeftAsItWasMeant() {
        let text = "# Birds of Ohio\n\nThe cardinal is the state bird.\n\n```swift\nlet bird = \"cardinal\"\n```\n\nThe end."
        #expect(WorkflowText.text(from: text) == text)
        #expect(WorkflowText.text(from: "<think>Hm.</think>\n\(text)\n") == text)
        #expect(WorkflowText.text(from: "```markdown\n# Birds\n\nThe cardinal.\n```") == "# Birds\n\nThe cardinal.")
        // An answer that is a program stays one.
        #expect(WorkflowText.text(from: "```swift\nlet a = 1\n```") == "```swift\nlet a = 1\n```")
        #expect(WorkflowText.text(from: "5 < 6 and 7 > 6") == "5 < 6 and 7 > 6")
        // The whole document in a fence, blocks of its own and all.
        for wrapped in ["```markdown\n\(text)\n```", "Here is the document you asked for:\n\n```markdown\n\(text)\n```", "```md\n\(text)\n```\n\nLet me know if you'd like any changes!", "```markdown\n\(text)"] {
            #expect(WorkflowText.text(from: wrapped) == text, "\(wrapped)")
        }
        // Whatever is said about it, as long as that is little beside the document.
        let long = text + "\n\nIt stays all winter, and sings from the tops of trees."
        for remark in ["This covers the basics.", "*Note: I kept it short, as you asked.*", "Ich hoffe, das hilft!", "Let me know if you'd like any changes!"] {
            #expect(WorkflowText.text(from: "Sure!\n\nHere is the text:\n\n```markdown\n\(long)\n```\n\n\(remark)") == long, "\(remark)")
            #expect(WorkflowText.text(from: "```\n# Birds of Ohio\n\nThe cardinal is the state bird. It stays all winter, and sings from the tops of trees.\n```\n\n\(remark)").hasPrefix("# Birds"), "\(remark)")
        }
        // A short one with the usual words around it, too.
        #expect(WorkflowText.text(from: "Sure!\n\nHere is your poem:\n\n```markdown\nOld pond\n```\n\nLet me know if you'd like any changes!") == "Old pond")
        // A block that the text is about is a part of it.
        for whole in ["To add a title, write this:\n\n```markdown\n# Title\n```\n\nThen go on with the text.", "# Markdown\n\n```markdown\n# Title\n```",
                      "```\nnpm install\n```\n\nThis puts everything in place."] {
            #expect(WorkflowText.text(from: whole) == whole, "\(whole)")
        }
    }

    @Test func aTextMayTalkAboutThinking() {
        for text in ["Some models open with `<think>` before they answer.\n\n## Why\n\nIt helps.\n\n## The end\n\nThey close with `</think>`.",
                     "It ends at `</think>`, and what follows is the answer.", "Write <think> to start it."] {
            #expect(WorkflowText.text(from: text) == text, "\(text)")
            #expect(WorkflowText.text(from: "<think>They ask about `<think>`.</think>\n\(text)") == text, "\(text)")
        }
    }

    @Test func thePageIsFoundInAnAnswer() {
        let page = "<!DOCTYPE html>\n<html><body><h1>Birds</h1></body></html>"
        for answer in [page, "```html\n\(page)\n```", "Here is the page:\n\n```html\n\(page)\n```\n\nIt uses a serif font.", "<think>I could start with <html>, maybe.</think>\(page)"] {
            #expect(WorkflowText.html(from: answer) == page, "\(answer)")
        }
        #expect(WorkflowText.html(from: "<html><body>Hi</body></html> Done.") == "<html><body>Hi</body></html>")
        // One that was not closed is used as far as it goes, and a piece of a page is a page's contents.
        #expect(WorkflowText.html(from: "<!DOCTYPE html><html><body><p>Hi") == "<!DOCTYPE html><html><body><p>Hi")
        #expect(WorkflowText.html(from: "```html\n<div><p>Hi</p></div>\n```") == "<div><p>Hi</p></div>")
        #expect(WorkflowText.html(from: "I cannot make a page, since 5 < 6.") == nil && WorkflowText.html(from: "") == nil)
    }

    @Test func wordsThatAreNotOnThePageAreCounted() {
        let text = "Cardinals gather sunflower seeds before winter arrives"
        #expect(WorkflowText.missingShare(of: [text], in: "<p>Cardinals <b>gather</b> sunflower&nbsp;seeds</p><p>BEFORE winter arrives</p>") == 0)
        // Words in the styling are not on the page.
        #expect(WorkflowText.missingShare(of: [text], in: "<style>.cardinals, .gather, .sunflower { }</style><p>seeds before winter arrives</p>") > 0.4)
        #expect(WorkflowText.missingShare(of: [text], in: "<p>Birds eat</p>") == 1)
        #expect(WorkflowText.missingShare(of: ["", "a b"], in: "") == 0)
        // Where a link leads is behind its words, and not one of them.
        let linked = "Read the [energy report](https://www.example.org/publications/annual-energy-outlook.html) or see https://example.org/solar/overview for more."
        #expect(WorkflowText.missingShare(of: [linked], in: "<p>Read the <a href=\"https://www.example.org/publications/annual-energy-outlook.html\">energy report</a> or see the site for more.</p>") == 0)
    }

    @Test func titlesAndFileNamesComeFromTheText() {
        #expect(WorkflowText.title(ofMarkdown: "Intro line\n\n## The **Red** Cardinal ##\nText") == "The Red Cardinal")
        #expect(WorkflowText.title(ofMarkdown: "# [Wrens](https://example.org) in `C#`<br>") == "Wrens in C#")
        #expect(WorkflowText.title(ofMarkdown: "#hashtag\n\n#\n\nText") == nil && WorkflowText.title(ofMarkdown: "# ** **\nText") != "")
        #expect(WorkflowText.title(ofHTML: "<html><head><title>Page</title></head><body><h1 class=\"x\">Birds &amp; <em>Bees</em></h1></body>") == "Birds & Bees")
        #expect(WorkflowText.title(ofHTML: "<title>Page</title><p>Hi</p>") == "Page" && WorkflowText.title(ofHTML: "<p>Hi</p>") == nil)

        func name(_ title: String) -> String { WorkflowText.fileName(for: title, extension: "pdf") }
        #expect(name("Birds of Ohio: A Guide") == "Birds of Ohio A Guide.pdf" && name("Vögel in Österreich") == "Vögel in Österreich.pdf")
        // A model chooses the title, so it must not be able to choose a place.
        #expect(name("../../etc/passwd") == "etc passwd.pdf" && name(".hidden") == "hidden.pdf" && name("a\u{0}b\nc") == "a b c.pdf")
        #expect(name("") == "Document.pdf" && name("🙂 / :") == "Document.pdf")
        #expect(name(String(repeating: "long ", count: 60)).count <= 74)
    }

    @Test func typedLinesStayLines() {
        #expect(WorkflowText.keepingLines(" Milk\nEggs\n\nBread \n") == "Milk  \nEggs  \n\nBread  ")
        #expect(MarkdownHTML.render(WorkflowText.keepingLines("Milk\nEggs")) == "<p>Milk<br>\nEggs</p>\n")
    }
}

/// What models are sent.
@Suite struct WorkflowPromptTests {
    private let notes = WorkflowPrompts.Material(label: "What is it about?", text: " cardinals \n")

    @Test func aStepIsToldWhatItsAnswerIsFor() {
        let step = WorkflowStep(kind: .writePrompt)
        func system(_ reader: WorkflowPrompts.Reader) -> String { WorkflowPrompts.system(for: step, reader: reader) }
        // Stable Diffusion's reader stops after a few dozen words. The newer families do better with a paragraph.
        #expect(system(.drawing(.sdxl)).contains("45 words") && system(.drawing(.flux2Klein4B)).contains("50 to 120 words"))
        #expect(system(.changing(.flux2Klein4B)).contains("only what should be different") && system(.drawingOver(.sd1)).contains("whole picture"))
        #expect(system(.drawingOver(.sd1)).contains("45 words"))

        let text = WorkflowStep(kind: .writeText)
        #expect(WorkflowPrompts.system(for: text, isForDocument: true).contains("title as a level-one heading"))
        #expect(!WorkflowPrompts.system(for: text).contains("title as a level-one heading"))
    }

    @Test func eachTextIsGivenUnderWhatItIs() {
        let turns = WorkflowPrompts.turns(for: WorkflowStep(kind: .writeText), instruction: " Write a page. ", materials: [notes, .init(label: "Outline:", text: "1. Food\n2. Nests"), .init(label: "Empty:", text: " \n")])
        #expect(turns.map(\.role) == ["system", "user"])
        #expect(turns[1].content == "Write a page.\n\nWhat is it about?\n\"\"\"\ncardinals\n\"\"\"\n\nOutline:\n\"\"\"\n1. Food\n2. Nests\n\"\"\"")
        #expect(WorkflowPrompts.message(instruction: "", materials: [notes]).hasPrefix("What is it about?"))
    }

    @Test func aDesignerIsToldWhatWillPrint() {
        let pictures = [(name: "picture1", description: "A lighthouse\nat dusk"), (name: "picture2", description: "")]
        let turns = WorkflowPrompts.designTurns(instruction: "Two columns.", materials: [notes], pictures: pictures, options: WorkflowDocumentOptions(paper: .a4))
        #expect(turns[0].content.contains("A4 paper") && turns[0].content.contains("<img src=\"picture1\"> shows: A lighthouse at dusk") && turns[0].content.contains("<img src=\"picture2\">"))
        #expect(turns[1].content.contains("Two columns.") && turns[1].content.contains("cardinals"))
        let plain = WorkflowPrompts.designTurns(instruction: "", materials: [notes], pictures: [], options: WorkflowDocumentOptions(paper: .letter))
        #expect(plain[0].content.contains("There are no pictures") && plain[0].content.contains("US Letter"))
    }

    @Test func aRequestIsCountedHighAndNotLow() {
        // English takes four to five bytes a token. The room for an answer is worked out from this, so it has to err upward.
        let text = String(repeating: "The cardinal is a bird of gardens and woods. ", count: 100)
        #expect(WorkflowPrompts.roughTokens([ChatClient.Turn(role: "user", content: text)]) > text.utf8.count / 4)
        // Many models read every digit as a token of its own, so a table of figures is several times as long as it looks.
        let table = String(repeating: "2024-03-17,North,1284.50,77\n", count: 250)
        #expect(WorkflowPrompts.roughTokens([ChatClient.Turn(role: "user", content: table)]) >= table.filter { !$0.isLetter }.count)
    }

    @Test func aPicturesPromptIsItsTextsAndThenItsOwnWords() {
        func prompt(_ texts: [String], _ words: String, _ earlier: String? = nil) -> String { WorkflowPrompts.picturePrompt(texts: texts, instruction: words, earlierPrompt: earlier) }
        #expect(prompt(["A lighthouse at dusk"], "in watercolor") == "A lighthouse at dusk. in watercolor")
        #expect(prompt(["A lighthouse at dusk. "], " in watercolor ") == "A lighthouse at dusk. in watercolor")
        #expect(prompt(["A lighthouse,", "", "a boat"], "") == "A lighthouse, a boat")
        #expect(prompt([], "Make it night") == "Make it night" && prompt([], " ").isEmpty)
        // A model that draws over a picture is not told what is in it, so it is given what the picture was drawn from.
        #expect(prompt([], "Make it night", "A lighthouse") == "A lighthouse. Make it night")
        #expect(prompt(["The same lighthouse at night"], "", "A lighthouse") == "The same lighthouse at night")
    }
}
