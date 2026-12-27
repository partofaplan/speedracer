import AppKit
import Foundation
import Testing
@testable import SpeedRacer
@testable import SpeedRacerCore

/// Keeping a picture's look and following a pose with an SDXL model in the Images window. The engine is the stand-in, and
/// files of the right size stand in for the helpers. They take no room on disk.
extension WorkflowCenterTests {
    @MainActor
    @Suite(.serialized) struct PoseAndLikeness {
        private let place: WorkflowPlace
        private var app: AppState { place.app }
        private var images: ImageCenter { place.app.images }
        private var engines: StandInEngines { place.engines }

        init() async throws {
            place = try await WorkflowPlace()
            images.clearStartingPoint()
            images.clearPose()
            images.continuesFromNewest = false
        }

        private func addFiles(of helper: ImageHelper) throws {
            for part in helper.parts(for: .sdxl) {
                if !part.isOnDisk {
                    try FileManager.default.createDirectory(at: part.folder, withIntermediateDirectories: true)
                    FileManager.default.createFile(atPath: part.localURL.path, contents: nil)
                    let handle = try FileHandle(forWritingTo: part.localURL)
                    try handle.truncate(atOffset: UInt64(part.bytes))
                    try handle.close()
                }
                images.helperPartsHere.insert(part.id)
            }
        }

        /// The app is one for every test, so what this suite set is put back for the next.
        private func removeFiles() {
            images.helperPartsHere = []
            images.clearPose()
            images.clearStartingPoint()
            images.lastError = nil
            for part in ImageHelper.allCases.flatMap({ $0.parts(for: .sdxl) }) {
                try? FileManager.default.removeItem(at: part.localURL)
                try? FileManager.default.removeItem(at: part.folder)
            }
        }

        @Test func anSDXLModelDrawsOverAPictureUntilItsLikenessFilesAreHere() async throws {
            defer { removeFiles() }
            let painter = try place.addPainter("painter", family: .sdxl)
            images.select(painter)
            let harbor = try place.addPicture("A harbor")
            images.startFrom(harbor)

            // Without the files it can only draw over the picture, as before.
            #expect(!images.canKeep(painter) && images.basis(for: painter)?.use == .redraw)
            #expect(!images.modelsThatKeep.contains { $0.id == painter.id })
            images.generate("The harbor at night")
            try await place.until { !images.isWorking }
            #expect(images.lastError == nil && engines.lastAskedFor == "img_gen")
            #expect(images.pictures.first?.request.basis?.use == .redraw)

            // With them it is shown the picture, and asked for the new one as a program.
            try addFiles(of: .likeness)
            images.startFrom(harbor)
            #expect(images.canKeep(painter) && images.basis(for: painter)?.use == .keep)
            #expect(images.modelsThatKeep.contains { $0.id == painter.id })
            #expect(images.lockedShape(for: painter) == nil && images.canGenerate)
            images.generate("The harbor at night, seen from the pier")
            try await place.until { !images.isWorking }
            #expect(images.lastError == nil && engines.lastAskedFor == "dgl")
            let made = try #require(images.pictures.first)
            #expect(made.request.prompt == "The harbor at night, seen from the pier" && made.request.basis?.use == .keep && made.request.pose == nil)
            #expect(try Data(contentsOf: made.fileURL) == StandInEngines.png)

            let sent = try #require(engines.lastRequest(.drawing))
            let source = try #require(sent["source"] as? String)
            #expect(source.contains("model_path = \(ImageScript.literal(painter.url.path))"))
            #expect(source.contains("ip_adapter::apply") && !source.contains("controlnet"))
            #expect(source.contains("likeness_path = \(ImageScript.literal(ImageCompanion.likenessSDXL.localURL.path))"))
            let inputs = try #require(sent["inputs"] as? [String: [String: String]])
            #expect(inputs["prompt"]?["value"] == "The harbor at night, seen from the pier")
            // The picture is shown as it is, not cut to the new one's shape.
            #expect(inputs["shown"]?["value"] == StandInEngines.png.base64EncodedString())

            // Held as firmly as the slider says, which the next starting picture keeps.
            #expect(source.contains("strength = 0.7, end_sigma"))
            images.startingPoint?.firmness = 0.9
            images.generate("The harbor at night, from the water")
            try await place.until { !images.isWorking }
            #expect(images.pictures.first?.request.basis?.firmness == 0.9)
            #expect((try #require(engines.lastRequest(.drawing))["source"] as? String)?.contains("strength = 0.9, end_sigma") == true)
            images.startFrom(try #require(images.pictures.first))
            #expect(images.startingPoint?.firmness == 0.9)
            images.startFrom(harbor)

            // Drawing over it stays a choice, and is asked for the ordinary way.
            images.startingPoint?.use = .redraw
            #expect(images.basis(for: painter)?.use == .redraw && images.lockedShape(for: painter) != nil)
            images.generate("The harbor in fog")
            try await place.until { !images.isWorking }
            #expect(images.lastError == nil && engines.lastAskedFor == "img_gen")
        }

        @Test func aPoseWaitsForItsFileAndIsLeftOutForModelsThatCannotFollowOne() async throws {
            defer { removeFiles() }
            let painter = try place.addPainter("painter", family: .sdxl)
            let other = try place.addPainter("other", family: .sd1)
            let figure = try place.addPicture("A dancer")
            images.select(painter)
            images.poseGuide = ImagePose(pictureID: figure.id, strength: 0.6)
            #expect(images.posePicture?.id == figure.id)

            // The file that follows a pose is not here yet: nothing is made until it is.
            #expect(images.pose(for: painter)?.strength == 0.6 && images.missingHelpers(for: painter) == [.pose])
            #expect(!images.canGenerate)
            #expect(images.request(prompt: "A dancer on a beach", for: painter).pose == images.poseGuide)

            // A model of a family that cannot follow one makes its picture without it.
            images.select(other)
            #expect(images.pose(for: other) == nil && images.missingHelpers(for: other).isEmpty && images.canGenerate)
            #expect(images.request(prompt: "A dancer on a beach", for: other).pose == nil)

            images.select(painter)
            try addFiles(of: .pose)
            #expect(images.isReady(.pose, for: painter) && images.missingHelpers(for: painter).isEmpty && images.canGenerate)
            // The helper's size is counted in what the picture needs.
            #expect(images.besideBytes(images.request(prompt: "A dancer", for: other), with: painter) == 0)
            #expect(images.besideBytes(images.request(prompt: "A dancer", for: painter), with: painter) == ImageHelper.pose.bytes(for: .sdxl))

            // The pose goes with the picture it was taken from.
            images.delete(figure)
            #expect(images.poseGuide == nil && images.pose(for: painter) == nil)
        }

        @Test func aWorkflowKeepsALookWithAnSDXLModelAndSaysWhichModelReadsThePrompt() async throws {
            defer {
                engines.setAnswer("A lighthouse at dusk")
                removeFiles()
            }
            let center = place.center
            let writer = try place.addWriter("writer"), painter = try place.addPainter("realPhoto_ponyV04", family: .sdxl)
            var workflow = Workflow(name: "Same person", kind: .images)
            workflow.append(.writePrompt)
            workflow.steps[0].modelPath = writer.id
            workflow.append(.makePicture)
            workflow.steps[1].modelPath = painter.id
            workflow.append(.changePicture)
            workflow.steps[2].modelPath = painter.id
            workflow.steps[2].texts = []
            workflow.steps[2].instruction = "standing by the window now"
            workflow.steps[2].picture.firmness = 0.85
            #expect(workflow.steps[2].picture.use == .keep)
            workflow = try place.add(workflow)
            let change = workflow.steps[2]

            // Without the likeness files an SDXL model cannot keep a picture, and the step says what it lacks.
            #expect(!change.suits(.sdxl) && !change.keepsPicture(with: .sdxl) && !center.imageModels(for: change).contains(painter))
            #expect(center.problems(with: workflow).contains { $0.stepID == change.id && $0.text.contains("needs its likeness files") })

            // With them it does, and is listed for the step.
            try addFiles(of: .likeness)
            #expect(change.suits(.sdxl) && change.keepsPicture(with: .sdxl) && change.keepsLook(with: .sdxl) && !change.keepsLook(with: .flux2Klein4B))
            #expect(center.imageModels(for: change).contains(painter) && center.problems(with: workflow).isEmpty)
            #expect(change.promptPurpose(with: .sdxl) == .likeness && workflow.steps[1].promptPurpose(with: .sdxl) == .drawing)
            let example = center.exampleRequest(for: change, with: painter)
            #expect(example.basis?.use == .keep && example.basis?.firmness == 0.85)

            // The step that writes the prompt is told which image model reads it, and how that one reads, without being asked to.
            let reader = try #require(center.imageReader(ofPromptFrom: workflow.steps[0], in: workflow))
            #expect(reader == WorkflowPrompts.ImageReader(modelName: "realPhoto_ponyV04", family: .sdxl, style: .ponyTags, purpose: .drawing))
            engines.setAnswer("**Prompt:** 1girl, red hair, green sweater, sitting on sofa, living room, photo.")
            let run = try await place.finished(center.run(workflow, with: .init(text: "a red-haired woman on a sofa")))
            #expect(run.status == .finished, "\(run.steps.compactMap(\.problem))")
            let asked = try #require(engines.lastRequest(.writing))
            let told = try #require(((asked["messages"] as? [[String: Any]])?.first { $0["role"] as? String == "system" })?["content"] as? String)
            #expect(told.contains("You write a prompt for one particular image model, as one step of a larger job."))
            #expect(told.contains("The image model is “realPhoto_ponyV04”, an SDXL model of the Pony Diffusion kind.") && told.contains("score_9, score_8_up, score_7_up"))
            // Its prompt is tidied as the wand's is: the tags a Pony model draws well with are in front.
            let prompt = "score_9, score_8_up, score_7_up, 1girl, red hair, green sweater, sitting on sofa, living room, photo"
            #expect(run.steps[0].text == prompt && run.steps[1].prompt == prompt)

            // The picture is shown to the model for its look, as a program, with what it showed said again before the change.
            #expect(engines.lastAskedFor == "dgl")
            let sent = try #require(engines.lastRequest(.drawing))
            let source = try #require(sent["source"] as? String)
            #expect(source.contains("ip_adapter::apply") && source.contains("strength = 0.85, end_sigma"))
            let inputs = try #require(sent["inputs"] as? [String: [String: String]])
            #expect(inputs["prompt"]?["value"] == prompt + ". standing by the window now")
            let made = try #require(images.pictures.first)
            let first = try #require(run.steps[1].pictureID)
            #expect(made.id == run.steps[2].pictureID && made.request.basis == ImageBasis(pictureID: first, use: .keep, firmness: 0.85))
        }

        @Test func aPoseIsSetFromWordsByTheChatModelOrByHand() async throws {
            defer {
                engines.release(.writing)
                images.poseError = nil
                app.settings.selectedModelPath = nil
                removeFiles()
            }
            let chat = try place.addWriter("chat"), painter = try place.addPainter("painter", family: .sdxl)
            images.select(painter)
            try addFiles(of: .pose)

            // There is nobody to ask until a chat model is chosen.
            app.settings.selectedModelPath = nil
            #expect(!images.canDescribePose)
            images.describePose("sitting, legs crossed")
            #expect(images.poseWriting == nil && images.poseGuide == nil)
            app.settings.selectedModelPath = chat.id
            #expect(images.canDescribePose)

            let words = "sitting on a chair, legs crossed, a hand at her chin"
            engines.setAnswer("```json\n{\"body\":\"sitting\",\"facing\":\"front_left\",\"right_leg\":\"crossed\",\"left_arm\":\"to_face\"}\n```")
            images.describePose(" \(words) \n")
            // One thing at a time is asked of the chat model.
            #expect(images.poseWriting?.writerName == "chat" && !images.canDescribePose && !images.canRewrite)
            try await place.until { images.poseWriting == nil }
            let described = PoseDescription(body: .sitting, facing: .frontLeft, leftArm: .toFace, rightLeg: .crossed)
            #expect(images.poseError == nil && images.poseGuide?.described == described && images.poseGuide?.words == words)
            #expect(images.posePicture == nil && images.pose(for: painter)?.described == described && images.canGenerate)
            #expect(images.poseSketch(for: painter) != nil)
            #expect(app.waiting.isEmpty && app.claims.isEmpty && app.chatEngineLoans.isEmpty)

            // It was sent the words, and those it may choose among, and was not let think first.
            let asked = try #require(engines.lastRequest(.writing))
            let messages = try #require(asked["messages"] as? [[String: Any]])
            #expect(messages.first?["content"] as? String == PoseWriter.system && messages.last?["content"] as? String == words)
            #expect(asked["max_tokens"] as? Int == 300 && (asked["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool == false)
            #expect(engines.count("asked chat") == 1)

            // The picture is held to the figure, drawn at the picture's own size.
            images.poseGuide?.strength = 0.6
            images.generate("A woman on a chair")
            try await place.until { !images.isWorking }
            #expect(images.lastError == nil && engines.lastAskedFor == "dgl")
            let made = try #require(images.pictures.first)
            #expect(made.request.pose?.described == described && made.request.pose?.words == words && made.request.pose?.strength == 0.6)
            let drawn = try #require(engines.lastRequest(.drawing))
            let inputs = try #require(drawn["inputs"] as? [String: [String: String]])
            let figure = try #require(described.png(width: made.request.width, height: made.request.height))
            #expect(inputs["pose"]?["value"] == figure.base64EncodedString())

            // Changed by hand, it keeps its words and how firmly it is held.
            var changed = described
            changed.rightArm = .onHip
            images.setPose(changed)
            #expect(images.poseGuide?.described == changed && images.poseGuide?.words == words && images.poseGuide?.strength == 0.6)

            // An answer with no pose in it leaves the pose as it was, and says so where the pose is set.
            engines.setAnswer("I am not sure what you mean.")
            images.describePose("something else")
            try await place.until { images.poseWriting == nil }
            #expect(images.poseError?.contains("chat did not answer with a pose") == true && images.lastError == nil)
            #expect(images.poseGuide?.described == changed)

            // Stopped while the chat model writes, nothing is set and nothing is said.
            let before = engines.count("asked chat")
            engines.hold(.writing)
            images.describePose("lying down")
            #expect(images.poseError == nil)
            try await place.until { engines.count("asked chat") == before + 1 && images.poseWriting?.stage == "Writing" }
            images.cancelPoseWriting()
            try await place.until { images.poseWriting == nil }
            #expect(images.poseError == nil && images.poseGuide?.described == changed)
            #expect(app.waiting.isEmpty && app.claims.isEmpty && app.chatEngineLoans.isEmpty)
            engines.release(.writing)

            // A pose taken from a picture takes its place. The described one comes back with the settings of a picture made with it.
            let dancer = try place.addPicture("A dancer")
            images.poseGuide = ImagePose(pictureID: dancer.id)
            #expect(images.pose(for: painter)?.described == nil && images.posePicture?.id == dancer.id)
            images.reuseSettings(of: made)
            #expect(images.poseGuide == made.request.pose && images.posePicture == nil && images.pose(for: painter)?.described == described)
            // It is no picture's pose, so deleting a picture leaves it.
            images.delete(dancer)
            #expect(images.poseGuide?.described == described)

            // By hand, without a chat model at all.
            images.clearPose()
            app.settings.selectedModelPath = nil
            images.setPose(PoseDescription(body: .kneeling))
            #expect(images.poseGuide?.words == nil && images.poseGuide?.strength == ImagePose.usualStrength)
            #expect(images.request(prompt: "x", for: painter).pose?.described?.body == .kneeling)
            // A model that cannot follow a pose leaves it out, as it does one from a picture.
            let other = try place.addPainter("other", family: .sd1)
            #expect(images.pose(for: other) == nil && images.request(prompt: "x", for: other).pose == nil)
        }

        @Test func aPictureWithNobodyInItIsRefusedAsAPose() async throws {
            defer { removeFiles() }
            let painter = try place.addPainter("painter", family: .sdxl)
            images.select(painter)
            try addFiles(of: .pose)
            let harbor = try place.addPicture("A harbor")

            // It is read when it is chosen, and the stand-in's picture is a plain colour.
            images.takePose(from: harbor)
            #expect(images.poseGuide?.pictureID == harbor.id && images.poseGuide?.strength == ImagePose.usualStrength)
            try await place.until { images.poseGuide == nil }
            #expect(images.lastError?.contains("No person could be made out") == true && images.poseSketch == nil)

            // And again when a picture is made, should it be asked for anyway: nothing reaches the engine.
            let drawn = engines.count("drawing painter")
            images.lastError = nil
            images.poseGuide = ImagePose(pictureID: harbor.id)
            images.generate("A dancer on a beach")
            try await place.until { !images.isWorking }
            #expect(images.lastError?.contains("No person could be made out") == true)
            #expect(engines.count("drawing painter") == drawn)
        }
    }
}
