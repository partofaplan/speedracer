import Foundation
import Testing
@testable import SpeedRacer
@testable import SpeedRacerCore

/// Having the chosen chat model rewrite a prompt in the Images window for the chosen image model. The engines are the stand-in.
extension WorkflowCenterTests {
    @MainActor
    @Suite(.serialized) struct PromptRewrite {
        private let place: WorkflowPlace
        private var app: AppState { place.app }
        private var images: ImageCenter { place.app.images }
        private var engines: StandInEngines { place.engines }

        init() async throws {
            place = try await WorkflowPlace()
            images.clearStartingPoint()
            images.clearPose()
            images.draft = ""
        }

        /// The app is one for every test, so what this suite set is put back for the next.
        private func tidy() {
            images.draft = ""
            images.lastError = nil
            images.scriptedPromptWriter = nil
            images.clearStartingPoint()
        }

        private func isAllGivenBack() -> Bool {
            app.waiting.isEmpty && app.claims.isEmpty && app.chatEngineLoans.isEmpty && app.automations.engineUser == nil
        }

        private func system(of request: [String: Any]?) -> String? {
            ((request?["messages"] as? [[String: Any]])?.first { $0["role"] as? String == "system" })?["content"] as? String
        }

        @Test func theChatModelRewritesThePromptForTheImageModelInUse() async throws {
            defer { tidy() }
            let chat = try place.addWriter("chat"), painter = try place.addPainter("realPhoto_ponyV04", family: .sdxl)
            // Nothing to rewrite with, or for, until both are chosen.
            images.draft = "a red-haired woman by a window"
            #expect(!images.canRewrite)
            app.settings.selectedModelPath = chat.id
            #expect(!images.canRewrite)
            images.select(painter)
            #expect(images.canRewrite && images.rewritten == nil)

            engines.setAnswer("**Prompt:** \"1girl, red hair, standing by window, photo, realistic.\"\n\nLet me know if you want changes.")
            images.rewriteDraft()
            #expect(images.rewrite?.writerName == "chat" && !images.canRewrite)
            try await place.until { images.rewrite == nil }
            #expect(images.lastError == nil)
            // The tags a Pony model is told to draw well with are there, whatever the chat model wrote.
            #expect(images.draft == "score_9, score_8_up, score_7_up, 1girl, red hair, standing by window, photo, realistic")
            #expect(images.showsRewritten && images.rewritten?.typed == "a red-haired woman by a window" && images.rewritten?.modelName == "realPhoto_ponyV04")
            #expect(engines.count("asked chat") == 1 && app.engine.loadedModelPath == chat.id && isAllGivenBack())

            // It was told which model, without being asked, and was not let think first.
            let sent = try #require(engines.lastRequest(.writing))
            let told = try #require(system(of: sent))
            #expect(told.contains("The image model is “realPhoto_ponyV04”, an SDXL model of the Pony Diffusion kind.") && told.contains("score_9, score_8_up, score_7_up"))
            #expect((sent["messages"] as? [[String: Any]])?.last?["content"] as? String == "What the person typed:\n\"\"\"\na red-haired woman by a window\n\"\"\"")
            #expect(sent["max_tokens"] as? Int == 1200 && (sent["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool == false)

            // The prompt goes to the image model as it stands, and what was typed can be had back until it is changed.
            images.generate(images.draft)
            try await place.until { !images.isWorking }
            #expect(images.pictures.first?.request.prompt == images.draft && images.showsRewritten)
            images.putBackDraft()
            #expect(images.draft == "a red-haired woman by a window" && images.rewritten == nil && !images.showsRewritten)
        }

        @Test func itIsToldWhatTheNextPictureStartsFromAndFollows() async throws {
            defer { tidy() }
            app.settings.selectedModelPath = try place.addWriter("chat").id
            let painter = try place.addPainter("painter", family: .sdxl), editor = try place.addPainter("editor", family: .flux1Kontext)
            var asked: [[ChatClient.Turn]] = []
            images.scriptedPromptWriter = { turns in asked.append(turns); return "a harbor at night, lit windows, photograph" }

            // An SDXL model draws over the picture, and needs all of it described. What it was made from is sent along.
            images.select(painter)
            images.startFrom(try place.addPicture("A harbor at noon, fishing boats"))
            images.draft = "at night"
            images.rewriteDraft()
            try await place.until { images.rewrite == nil }
            #expect(images.draft == "a harbor at night, lit windows, photograph" && images.lastError == nil)
            #expect(asked.last?[0].content.contains("It draws over an existing picture.") == true)
            #expect(asked.last?[1].content.contains("A harbor at noon, fishing boats") == true)

            // A model made for changing a picture is told the change alone.
            images.select(editor)
            images.draft = "at night"
            images.rewriteDraft()
            try await place.until { images.rewrite == nil }
            #expect(asked.last?[0].content.contains("The image model is “editor”, a FLUX.1 Kontext model. It is shown a picture and changes it.") == true)
            #expect(asked.last?[1].content.contains("A harbor at noon") == false)

            // A photo that was added has no prompt to send.
            images.select(painter)
            try await images.addPicture(StandInEngines.png, named: "photo.png")
            images.draft = "at night"
            images.rewriteDraft()
            try await place.until { images.rewrite == nil }
            #expect(asked.count == 3 && asked.last?[1].content == "What the person typed:\n\"\"\"\nat night\n\"\"\"")
        }

        @Test func severalVersionsAreOfferedToChooseAmong() async throws {
            defer { tidy() }
            app.settings.selectedModelPath = try place.addWriter("chat").id
            images.select(try place.addPainter("realPhoto_ponyV04", family: .sdxl))
            var asked: [[ChatClient.Turn]] = []
            var answer = "Here are three:\n1. 1girl, red hair, window, morning light, photo\n2. 1girl, red hair, window, dusk, photo.\n3. **1girl, red hair, window, rain outside, photo**"
            images.scriptedPromptWriter = { turns in asked.append(turns); return answer }

            images.draft = "a red-haired woman by a window"
            images.rewriteDraft(versions: ImageCenter.versionCount)
            try await place.until { images.rewrite == nil }
            #expect(asked.last?[0].content.contains("Write 3 versions of the prompt for the person to choose among.") == true)
            #expect(asked.last?[0].content.contains("Number them 1., 2., 3., each on a line of its own") == true)
            // What was typed stays until one is chosen. Each version is cleaned as a single prompt is.
            #expect(images.lastError == nil && images.draft == "a red-haired woman by a window" && images.offersVersions && !images.showsRewritten)
            #expect(images.rewritten?.versions == [
                "score_9, score_8_up, score_7_up, 1girl, red hair, window, morning light, photo",
                "score_9, score_8_up, score_7_up, 1girl, red hair, window, dusk, photo",
                "score_9, score_8_up, score_7_up, 1girl, red hair, window, rain outside, photo",
            ])

            images.choose(version: 1)
            #expect(images.draft == "score_9, score_8_up, score_7_up, 1girl, red hair, window, dusk, photo" && images.showsRewritten && !images.offersVersions)
            // The others can be looked at again, and another taken.
            images.showVersions()
            #expect(images.draft == "a red-haired woman by a window" && images.offersVersions)
            images.choose(version: 2)
            #expect(images.draft.hasSuffix("rain outside, photo") && images.showsRewritten)
            images.choose(version: 7)
            #expect(images.draft.hasSuffix("rain outside, photo"))

            // Asking again rewrites what was typed, not the version that stands in its place.
            images.rewriteDraft()
            try await place.until { images.rewrite == nil }
            #expect(asked.last?[1].content == "What the person typed:\n\"\"\"\na red-haired woman by a window\n\"\"\"")
            #expect(asked.last?[0].content.contains("Answer with the prompt and nothing else") == true)

            // Putting the versions away leaves what was typed.
            images.putBackDraft()
            images.rewriteDraft(versions: 3)
            try await place.until { images.rewrite == nil }
            #expect(images.offersVersions)
            images.putBackDraft()
            #expect(images.draft == "a red-haired woman by a window" && images.rewritten == nil && !images.offersVersions)

            // Typing over what was typed puts them out of reach, since they are no longer versions of it.
            images.rewriteDraft(versions: 3)
            try await place.until { images.rewrite == nil }
            images.draft = "a lighthouse"
            #expect(!images.offersVersions && !images.showsRewritten)
            images.choose(version: 0)
            #expect(images.draft == "a lighthouse")

            // A model that answers with one prompt where several were asked for has it put in the prompt.
            answer = "1girl, red hair, window, photo"
            images.draft = "a red-haired woman by a window"
            images.rewriteDraft(versions: 3)
            try await place.until { images.rewrite == nil }
            #expect(images.showsRewritten && !images.offersVersions && images.draft == "score_9, score_8_up, score_7_up, 1girl, red hair, window, photo")
        }

        @Test func aRewriteThatIsStoppedOrFailsLeavesWhatWasTyped() async throws {
            defer {
                engines.release(.writing)
                engines.cutAnswersOff(false)
                tidy()
            }
            app.settings.selectedModelPath = try place.addWriter("chat").id
            images.select(try place.addPainter("painter", family: .sdxl))
            images.draft = "a harbor"

            engines.hold(.writing)
            images.rewriteDraft()
            try await place.until { engines.count("asked chat") == 1 && images.rewrite?.stage == "Writing" }
            #expect(app.users(of: .chat) == [.prompt])
            images.cancelRewrite()
            try await place.until { images.rewrite == nil }
            #expect(images.draft == "a harbor" && images.lastError == nil && images.rewritten == nil && isAllGivenBack())
            engines.release(.writing)

            engines.cutAnswersOff(true)
            images.rewriteDraft()
            try await place.until { images.rewrite == nil }
            #expect(images.draft == "a harbor" && images.rewritten == nil && isAllGivenBack())
            #expect(images.lastError == "The prompt was not rewritten: chat went on writing without coming to an end. Try again, or choose another chat model.")
            engines.cutAnswersOff(false)

            // Words that were put in its place in the meantime are not written over.
            engines.hold(.writing)
            images.rewriteDraft()
            #expect(images.lastError == nil)
            try await place.until { images.rewrite?.stage == "Writing" }
            images.draft = "a lighthouse"
            engines.release(.writing)
            try await place.until { images.rewrite == nil }
            #expect(images.draft == "a lighthouse" && images.rewritten == nil && images.lastError == nil)
        }

        /// A share of 0.6 is too much for two models, so one waits for the other.
        @Test func aPictureWaitsForThePromptThatIsBeingRewritten() async throws {
            defer {
                engines.release(.writing)
                tidy()
            }
            let chat = try place.addWriter("chat", share: 0.6), painter = try place.addPainter("painter", share: 0.6, family: .sdxl)
            app.settings.selectedModelPath = chat.id
            images.select(painter)
            images.draft = "a harbor"

            engines.hold(.writing)
            images.rewriteDraft()
            try await place.until { images.rewrite?.stage == "Writing" }
            // A picture asked for in the meantime does not take the chat model's room from under it.
            images.generate("a lighthouse")
            try await place.until { app.waiting[.picture] != nil }
            #expect(app.waiting[.picture]?.waiting == "Waiting: a picture's prompt is being rewritten" && app.engine.loadedModelPath == chat.id)
            engines.release(.writing)
            try await place.until { images.rewrite == nil && !images.isWorking }
            #expect(images.draft == "A lighthouse at dusk" && images.pictures.first?.request.prompt == "a lighthouse" && images.lastError == nil)
            #expect(engines.loadedTogether.allSatisfy { $0.count == 1 } && isAllGivenBack(), "\(engines.log)")

            // And a prompt waits for the picture that is being made.
            engines.hold(.drawing)
            defer { engines.release(.drawing) }
            images.generate("a lighthouse")
            try await place.until { engines.count("drawing painter") == 2 }
            images.draft = "a harbor"
            images.rewriteDraft()
            try await place.until { images.rewrite?.stage == "Waiting: a picture is being made" }
            #expect(app.users(of: .image) == [.picture])
            engines.release(.drawing)
            try await place.until { images.rewrite == nil && !images.isWorking }
            #expect(images.draft == "A lighthouse at dusk" && images.pictures.count == 2 && images.lastError == nil && isAllGivenBack(), "\(engines.log)")
        }
    }
}
