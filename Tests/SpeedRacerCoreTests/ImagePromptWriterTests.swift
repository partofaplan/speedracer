import Foundation
import Testing
@testable import SpeedRacerCore

/// What a chat model is told when it rewrites a prompt for an image model, and what is made of its answer.
@Suite struct ImagePromptWriterTests {
    private typealias Writer = ImagePromptWriter

    @Test func aModelsNameSaysWhichKindOfSDXLModelItIs() {
        #expect(Writer.style(family: .sdxl, name: "Juggernaut XL") == .phrases)
        #expect(Writer.style(family: .sdxl, name: "Real Photo", fileName: "realPhoto_ponyV04.safetensors") == .ponyTags)
        #expect(Writer.style(family: .sdxl, name: "Pony Diffusion V6 XL") == .ponyTags)
        #expect(Writer.style(family: .sdxl, name: "NoobAI XL") == .boardTags && Writer.style(family: .sdxl, name: "Illustrious-XL v1") == .boardTags)
        // Only SDXL has these kinds. A name says nothing about how another family reads.
        #expect(Writer.style(family: .sd1, name: "Pony for 1.5") == .phrases && Writer.style(family: .flux1, name: "Pony Flux") == .sentences)
        for family in ImageFamily.allCases where ![.sd1, .sd2, .sdxl].contains(family) { #expect(Writer.style(family: family, name: "A model") == .sentences) }
    }

    @Test func whatAPromptIsForGoesByTheStartingPoint() {
        func basis(_ use: ImageBasis.Use) -> ImageBasis { ImageBasis(pictureID: UUID(), use: use, change: 0.6) }
        #expect(Writer.purpose(basis: nil, family: .sdxl) == .drawing && Writer.purpose(basis: nil, family: .wan22) == .filming)
        #expect(Writer.purpose(basis: basis(.keep), family: .flux1Kontext) == .changing)
        // An SDXL model is shown the picture for its look, and has to be told the whole of the new one.
        #expect(Writer.purpose(basis: basis(.keep), family: .sdxl) == .likeness)
        #expect(Writer.purpose(basis: basis(.redraw), family: .sdxl) == .drawingOver && Writer.purpose(basis: basis(.begin), family: .wan22) == .continuing)
    }

    @Test func theChatModelIsToldWhichModelThePromptIsForAndHowItReads() {
        let pony = Writer.system(modelName: "realPhoto_ponyV04", family: .sdxl, style: .ponyTags, purpose: .drawing)
        #expect(pony.contains("The image model is “realPhoto_ponyV04”, an SDXL model of the Pony Diffusion kind."))
        #expect(pony.contains("Begin with exactly these tags, which tell it to draw well: score_9, score_8_up, score_7_up"))
        #expect(pony.contains("at most 50 words") && pony.contains("1girl") && !pony.contains("masterpiece"))
        #expect(pony.contains("becomes: score_9, score_8_up, score_7_up, 1boy, tall man"))
        #expect(pony.contains("Answer with the prompt and nothing else"))

        let plain = Writer.system(modelName: "Juggernaut XL", family: .sdxl, style: .phrases, purpose: .drawing)
        #expect(plain.contains("“Juggernaut XL”, an SDXL model.") && plain.contains("short descriptive phrases separated by commas") && !plain.contains("score_9"))
        #expect(Writer.system(modelName: "DreamShaper", family: .sd1, style: .phrases, purpose: .drawing).contains("at most 40 words"))
        #expect(Writer.system(modelName: "NoobAI XL", family: .sdxl, style: .boardTags, purpose: .drawing).contains("End with exactly these tags, which tell it to draw well: masterpiece, best quality"))

        let flux = Writer.system(modelName: "FLUX.2 klein", family: .flux2Klein4B, style: .sentences, purpose: .drawing)
        #expect(flux.contains("a FLUX.2 klein 4B model") && flux.contains("one paragraph of 50 to 120 words") && !flux.contains("separated by commas"))
        let clip = Writer.system(modelName: "FastWan", family: .wan22, style: .sentences, purpose: .filming)
        #expect(clip.contains("which makes short video clips") && clip.contains("a few seconds of video") && clip.contains("50 to 100 words"))
    }

    @Test func itIsToldWhatThePromptIsFor() {
        // A model that changes a picture is given an instruction, whose form is all that it is told.
        let change = Writer.system(modelName: "Kontext", family: .flux1Kontext, style: .sentences, purpose: .changing)
        #expect(change.contains("says only what should be different") && !change.contains("How this model reads a prompt") && !change.contains("50 to 120"))
        let likeness = Writer.system(modelName: "ponyXL", family: .sdxl, style: .ponyTags, purpose: .likeness, holdsPose: true)
        #expect(likeness.contains("Describe the whole new picture") && likeness.contains("score_9"))
        #expect(likeness.contains("How the body is held is given to the model separately, as a drawing. Keep a pose that the person named"))
        #expect(!Writer.system(modelName: "ponyXL", family: .sdxl, style: .ponyTags, purpose: .likeness).contains("as a drawing"))
        #expect(Writer.system(modelName: "XL", family: .sdxl, style: .phrases, purpose: .drawingOver).contains("draws over an existing picture"))
        #expect(Writer.system(modelName: "FastWan", family: .wan22, style: .sentences, purpose: .continuing).contains("begin with a picture it is given"))
    }

    @Test func wordsThatAddOnsNeedAreKept() {
        let one = Writer.system(modelName: "XL", family: .sdxl, style: .phrases, purpose: .drawing, keeping: ["pixel art"])
        #expect(one.contains("This word switches on an add-on, and must be in the prompt exactly as written: pixel art"))
        let two = Writer.system(modelName: "XL", family: .sdxl, style: .phrases, purpose: .drawing, keeping: ["pixel art", "ohwx woman"])
        #expect(two.contains("These words switch on an add-on, and must be in the prompt exactly as written: pixel art, ohwx woman"))
        #expect(!Writer.system(modelName: "XL", family: .sdxl, style: .phrases, purpose: .drawing).contains("add-on"))
    }

    @Test func whatWasTypedIsSentWithWhatTheStartingPictureWasMadeFrom() {
        let turns = Writer.turns(typed: "  now standing by the window ", modelName: "XL", family: .sdxl, style: .phrases, purpose: .likeness,
                                 earlierPrompt: "a red-haired woman on a sofa")
        #expect(turns.map(\.role) == ["system", "user"])
        #expect(turns[1].content == "What the person typed:\n\"\"\"\nnow standing by the window\n\"\"\"\n\n"
            + "What the picture it starts from was made from, for what the person did not say again:\n\"\"\"\na red-haired woman on a sofa\n\"\"\"")
        // A model that is told only the change has no use for the rest, and neither has one that starts from nothing.
        for purpose in [Writer.Purpose.changing, .drawing, .continuing] {
            let turns = Writer.turns(typed: "now standing", modelName: "K", family: .flux1Kontext, style: .sentences, purpose: purpose, earlierPrompt: "a woman on a sofa")
            #expect(turns[1].content == "What the person typed:\n\"\"\"\nnow standing\n\"\"\"")
        }
    }

    @Test func theAnswerIsLeftWithThePromptAlone() {
        let said = "Sure! Here's your prompt:\n\n**Prompt:** \"red-haired woman, green turtleneck, standing by a window, soft evening light, photograph.\"\n\nNegative prompt: blurry\n\nLet me know if you want changes."
        #expect(Writer.prompt(from: said, style: .phrases, purpose: .drawing) == "red-haired woman, green turtleneck, standing by a window, soft evening light, photograph")
        #expect(Writer.prompt(from: "<think>tags, then</think>A woman stands by a window. Evening light falls on her.", style: .sentences, purpose: .drawing)
            == "A woman stands by a window. Evening light falls on her.")
        #expect(Writer.prompt(from: "Make her stand by the window. Keep everything else the same.", style: .sentences, purpose: .changing)
            == "Make her stand by the window. Keep everything else the same.")
        #expect(Writer.prompt(from: "<think>never ended", style: .phrases, purpose: .drawing) == "")
    }

    @Test func aPonyPromptAlwaysHasItsOpeningTags() {
        #expect(Writer.prompt(from: "1girl, red hair, green turtleneck, standing, window, photo, realistic", style: .ponyTags, purpose: .likeness)
            == "score_9, score_8_up, score_7_up, 1girl, red hair, green turtleneck, standing, window, photo, realistic")
        // Not twice, and tags with underscores come through as they are.
        let whole = "score_9, score_8_up, score_7_up, source_anime, 1girl, long_hair, looking_at_viewer"
        #expect(Writer.prompt(from: whole + ",", style: .ponyTags, purpose: .drawing) == whole)
        #expect(Writer.prompt(from: "```\n\(whole)\n```", style: .ponyTags, purpose: .drawing) == whole)
        #expect(Writer.prompt(from: "", style: .ponyTags, purpose: .drawing) == "")
        #expect(Writer.prompt(from: "1girl, red hair", style: .boardTags, purpose: .drawing) == "1girl, red hair")
    }

    /// A small chat model that has run out of things to say goes on saying the same ones.
    @Test func phrasesAreSaidOnceAndDoNotGoOnAndOn() {
        #expect(Writer.prompt(from: "a lighthouse, rugged cliffs, Warm Light, rugged cliffs, warm light, sunlit waves,, rugged cliffs", style: .phrases, purpose: .drawing)
            == "a lighthouse, rugged cliffs, Warm Light, sunlit waves")
        let long = (1...40).map { "thing \($0) here" }.joined(separator: ", ")
        let kept = Writer.prompt(from: long, style: .phrases, purpose: .drawing)
        #expect(kept == (1...23).map { "thing \($0) here" }.joined(separator: ", ") && kept.split(separator: " ").count <= Writer.mostWords)
        // A sentence that was written where phrases were asked for is not cut in the middle, and sentences are left as they are.
        let sentence = (1...80).map { "word\($0)" }.joined(separator: " ")
        #expect(Writer.prompt(from: sentence + ", photograph", style: .phrases, purpose: .drawing) == sentence)
        #expect(Writer.prompt(from: "A fox, red, sits. A fox, red, sleeps.", style: .sentences, purpose: .drawing) == "A fox, red, sits. A fox, red, sleeps.")
        #expect(Writer.prompt(from: "Make it night, and keep the lamp, and keep the lamp.", style: .phrases, purpose: .changing) == "Make it night, and keep the lamp, and keep the lamp.")
    }

    @Test func severalVersionsAreAskedForAndReadFromTheAnswer() {
        let one = ImagePromptWriter.system(modelName: "m", family: .sdxl, style: .phrases, purpose: .drawing)
        let three = ImagePromptWriter.system(modelName: "m", family: .sdxl, style: .phrases, purpose: .drawing, versions: 3)
        #expect(one.contains("no second version") && !one.contains("versions of the prompt"))
        #expect(three.contains("Write 3 versions of the prompt") && three.contains("Number them 1., 2., 3.") && !three.contains("no second version"))
        // Everything else it is told is the same.
        #expect(three.components(separatedBy: "\n\n").dropLast() == one.components(separatedBy: "\n\n").dropLast())

        func read(_ answer: String, _ style: ImagePromptWriter.Style = .phrases) -> [String] {
            ImagePromptWriter.prompts(from: answer, style: style, purpose: .drawing)
        }
        #expect(read("1. a harbor at dawn, calm sea, photograph\n2. a harbor at dusk, lit windows, photograph\n3. a harbor in fog, photograph")
            == ["a harbor at dawn, calm sea, photograph", "a harbor at dusk, lit windows, photograph", "a harbor in fog, photograph"])
        // Titles, marks and words to the reader around them are taken off, and a paragraph that runs over lines is kept whole.
        #expect(read("<think>three, then</think>Sure, here are three versions:\n\n**Version 1:**\nA harbor at dawn.\nThe sea is calm.\n\n**Version 2:** \"A harbor at dusk.\"\n\n3) A harbor in fog.\n\nLet me know which you like!", .sentences)
            == ["A harbor at dawn. The sea is calm.", "A harbor at dusk.", "A harbor in fog."])
        // One said twice is offered once, and no more are taken than are ever asked for.
        #expect(read("1. a harbor\n2. A Harbor\n3. a pier") == ["a harbor", "a pier"])
        #expect(read((1...6).map { "\($0). harbor \($0)" }.joined(separator: "\n")).count == ImagePromptWriter.mostVersions)
        // Tags that begin with a number are not taken for the start of a version.
        #expect(read("1girl, red hair, window\n2girls would be wrong") == ["1girl, red hair, window 2girls would be wrong"])
        #expect(read("a harbor at dawn, photograph") == ["a harbor at dawn, photograph"])
        #expect(read("") == [])
        // A Pony model's versions each begin with its tags.
        #expect(read("1. 1girl, window\n2. score_9, score_8_up, score_7_up, 1girl, door", .ponyTags)
            == ["score_9, score_8_up, score_7_up, 1girl, window", "score_9, score_8_up, score_7_up, 1girl, door"])
    }
}
