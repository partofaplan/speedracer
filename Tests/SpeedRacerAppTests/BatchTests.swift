import Foundation
import Testing
@testable import SpeedRacer
@testable import SpeedRacerCore

/// Several pictures asked for at once in the Images window, and a picture that one model edits before another draws over
/// the result. The engine is the stand-in.
extension WorkflowCenterTests {
    @MainActor
    @Suite(.serialized) struct Batches {
        private let place: WorkflowPlace
        private var app: AppState { place.app }
        private var images: ImageCenter { place.app.images }
        private var engines: StandInEngines { place.engines }

        init() async throws {
            place = try await WorkflowPlace()
            tidy()
        }

        /// The app is one for every test, so what this suite set is put back for the next.
        private func tidy() {
            engines.release(.drawing)
            images.clearStartingPoint()
            images.clearPose()
            images.continuesFromNewest = false
            images.editsFirst = false
            images.editorPath = nil
            images.finishChange = ImageBatch.usualFinish
            images.batchKind = .one
            images.batchLines = ""
            images.batchSetting = .seed
            images.batchCount = 4
            images.lastError = nil
            app.settings.images.seed = nil
            app.settings.images.steps = nil
            app.settings.images.guidance = nil
            place.removeParts(of: .flux2Klein4B)
        }

        /// The pictures made since `count` were in the gallery, oldest first.
        private func made(since count: Int) -> [GeneratedImage] {
            Array(images.pictures.prefix(images.pictures.count - count).reversed())
        }

        @Test func aListMakesAPictureForEachLine() async throws {
            defer { tidy() }
            let painter = try place.addPainter("painter")
            images.select(painter)
            let harbor = try place.addPicture("A harbor")
            images.startFrom(harbor)
            images.continuesFromNewest = true
            images.batchKind = .lines
            // A list with nothing on it yet asks for the one picture.
            #expect(images.variations(of: "a woman", for: painter) == [ImageCenter.Variation(prompt: "a woman")])
            images.batchLines = "standing by the window\n- sitting on the floor\n\n3. lying on the sofa\n"
            #expect(images.pictureCount(for: "a woman.", with: painter) == 3)
            let before = images.pictures.count

            engines.hold(.drawing)
            images.generate("a woman.")
            try await place.until { engines.count("drawing painter") == 1 }
            // It says which of them is on its way, and no other prompt is taken in the meantime.
            #expect(images.job?.part == ImageCenter.Part(place: 1, count: 3) && images.job?.part?.label == "Picture 1 of 3")
            #expect(images.job?.request.prompt == "a woman, standing by the window" && !images.takesPrompt && images.isWorking)
            engines.release(.drawing)
            try await place.until { !images.isWorking }

            let pictures = made(since: before)
            #expect(pictures.map(\.request.prompt) == ["a woman, standing by the window", "a woman, sitting on the floor", "a woman, lying on the sofa"])
            #expect(engines.count("drew painter") == 3 && images.lastError == nil)
            // Each starts from the same picture, which stays the starting point, and the last one made is shown.
            #expect(pictures.allSatisfy { $0.request.basis?.pictureID == harbor.id } && images.startingPoint?.pictureID == harbor.id)
            #expect(images.selectedPictureID == pictures.last?.id && images.job == nil && images.takesPrompt)
            // The seeds are their own, as no seed is fixed.
            #expect(Set(pictures.map(\.request.seed)).count == 3)

            // With no prompt, each line is the whole of one.
            #expect(images.variations(of: "  ", for: painter).map(\.prompt) == ["standing by the window", "sitting on the floor", "lying on the sofa"])
        }

        @Test func oneSettingIsMovedAStepWithEachPicture() async throws {
            defer { tidy() }
            let painter = try place.addPainter("painter")
            images.select(painter)
            images.batchKind = .stepped
            images.batchCount = 3

            // Without a starting picture there is the noise to change, and how strictly the prompt is followed.
            #expect(images.batchSettings(for: painter) == [.seed, .guidance])
            // A setting that is not there to be moved leaves several tries.
            images.batchSetting = .change
            #expect(images.variations(of: "a harbor", for: painter).map(\.setting) == [.seed, .seed, .seed])
            // Tries count on from a fixed seed, so that they can be made again.
            app.settings.images.seed = 40
            #expect(images.variations(of: "a harbor", for: painter).map(\.seed) == [40, 41, 42])
            app.settings.images.seed = nil

            let harbor = try place.addPicture("A harbor")
            images.startFrom(harbor)
            #expect(images.basis(for: painter)?.use == .redraw && images.batchSettings(for: painter) == [.seed, .change, .guidance])
            images.setBatchEnds(first: 0.7, last: 0.3, of: .change)
            let before = images.pictures.count
            images.generate("a harbor at night")
            try await place.until { !images.isWorking }
            let pictures = made(since: before)
            // From the first end to the last, with the same noise and the same prompt.
            #expect(pictures.map { $0.request.basis?.change } == [0.7, 0.5, 0.3] && Set(pictures.map(\.request.seed)).count == 1)
            #expect(pictures.allSatisfy { $0.request.prompt == "a harbor at night" } && images.lastError == nil)

            images.batchSetting = .guidance
            images.setBatchEnds(first: 4, last: 8, of: .guidance)
            #expect(images.plan("a harbor", for: painter).map(\.request.guidance) == [4, 6, 8])
            // Ends that are out of range are brought into it.
            images.setBatchEnds(first: -3, last: 80, of: .guidance)
            #expect(images.batchEnds(of: .guidance) == (1, 12))
        }

        @Test func stoppingOrFailingEndsTheWholeBatch() async throws {
            defer { tidy() }
            let painter = try place.addPainter("painter")
            images.select(painter)
            images.batchKind = .lines
            images.batchLines = "one\ntwo\nthree"
            let before = images.pictures.count

            // Stopping the first leaves the others unbegun, and goes back to the picture that was showing.
            let shown = images.selectedPictureID
            engines.hold(.drawing)
            images.generate("a harbor")
            try await place.until { engines.count("drawing painter") == 1 }
            #expect(images.selectedPictureID == nil)
            images.cancel()
            try await place.until { !images.isWorking }
            engines.release(.drawing)
            #expect(images.pictures.count == before && images.lastError == nil && images.selectedPictureID == shown && images.takesPrompt)
            #expect(engines.count("drawing painter") == 1)

            // A model that cannot be loaded ends it at the first, and says how many were left.
            let broken = try place.addPainter("broken")
            engines.breakModel("broken")
            images.select(broken)
            images.generate("a harbor")
            try await place.until { !images.isWorking }
            #expect(images.pictures.count == before)
            #expect(images.lastError?.hasPrefix("Picture 1 of 3 was not made, and the 2 after it were not begun: ") == true, "\(images.lastError ?? "")")

            // What was made before one fails is kept, and the last of it is shown: here the edit that was to be drawn over.
            images.batchKind = .one
            let editor = try place.addFilmmaker("editor", family: .flux2Klein4B)
            images.startFrom(try place.addPicture("A harbor"))
            images.editsFirst = true
            #expect(images.editor(for: broken)?.id == editor.id)
            let count = images.pictures.count
            images.generate("at night")
            try await place.until { !images.isWorking }
            #expect(images.pictures.count == count + 1 && images.pictures.first?.modelName == "editor" && images.selectedPictureID == images.pictures.first?.id)
            #expect(images.lastError?.hasPrefix("Picture 2 of 2 was not made: ") == true, "\(images.lastError ?? "")")
        }

        @Test func aPictureIsEditedByOneModelAndFinishedByAnother() async throws {
            defer { tidy() }
            let painter = try place.addPainter("realPhoto_ponyV04", family: .sdxl)
            images.select(painter)
            let harbor = try place.addPicture("A harbor")
            images.startFrom(harbor)
            // Nothing to edit with until a model made for editing is here.
            #expect(!images.canEditFirst(painter) && images.editors.isEmpty)
            images.editsFirst = true
            #expect(images.editor(for: painter) == nil && images.plan("at night", for: painter).count == 1)

            let editor = try place.addFilmmaker("editor", family: .flux2Klein4B)
            #expect(images.canEditFirst(painter) && images.editor(for: painter)?.id == editor.id && !images.canEditFirst(editor))
            // The picture is a new one of any shape, and is not held to a pose.
            #expect(images.lockedShape(for: painter) == nil && images.batchSettings(for: painter) == [.seed, .finish, .guidance])
            app.settings.images.steps = 30
            images.continuesFromNewest = true
            let before = images.pictures.count

            engines.hold(.drawing)
            images.generate("now at night")
            try await place.until { engines.count("drawing editor") == 1 }
            #expect(images.job?.part?.label == "Picture 1 of 2 · editor changes the picture" && images.job?.modelName == "editor")
            // The model that edits is shown the picture and told what to change, with its own number of steps.
            let first = try #require(engines.lastRequest(.drawing))
            #expect(first["prompt"] as? String == "now at night" && (first["ref_images"] as? [String])?.count == 1 && first["init_image"] == nil)
            #expect((first["sample_params"] as? [String: Any])?["sample_steps"] as? Int == editor.recipe.steps)
            engines.release(.drawing)
            try await place.until { !images.isWorking }

            let pictures = made(since: before)
            #expect(pictures.count == 2 && pictures.map(\.modelName) == ["editor", "realPhoto_ponyV04"] && images.lastError == nil)
            #expect(engines.log.filter { $0.hasPrefix("drawing") }.suffix(2) == ["drawing editor", "drawing realPhoto_ponyV04"])
            // The chosen model draws over the edited picture, a little, with its own steps and the tags it draws well with.
            let edit = try #require(pictures.first), finished = try #require(pictures.last)
            #expect(edit.request.basis == ImageBasis(pictureID: harbor.id, use: .keep))
            #expect(finished.request.basis == ImageBasis(pictureID: edit.id, use: .redraw, change: ImageBatch.usualFinish))
            // It is told what the first was, and then what the starting picture shows, which the first was not told.
            #expect(finished.request.prompt == "score_9, score_8_up, score_7_up, now at night, A harbor" && finished.request.steps == 30)
            #expect(finished.request.seed == edit.request.seed)
            #expect((finished.request.width, finished.request.height) == (edit.request.width, edit.request.height))
            let second = try #require(engines.lastRequest(.drawing))
            #expect(second["strength"] as? Double == ImageBatch.usualFinish && second["init_image"] != nil && second["ref_images"] == nil)
            // The finished picture is shown, and is what the next one starts from when each new one is carried on from.
            #expect(images.selectedPictureID == finished.id && images.startingPoint?.pictureID == finished.id)

            // Several at once: the edits come first, so that each model is loaded once, and each is finished from its own edit.
            images.continuesFromNewest = false
            images.startFrom(harbor)
            images.batchKind = .lines
            images.batchLines = "at dawn\nin fog"
            images.finishChange = 0.5
            #expect(images.pictureCount(for: "", with: painter) == 4)
            let count = images.pictures.count
            images.generate("")
            try await place.until { !images.isWorking }
            let batch = made(since: count)
            #expect(batch.map(\.modelName) == ["editor", "editor", "realPhoto_ponyV04", "realPhoto_ponyV04"] && images.lastError == nil)
            #expect(batch.map(\.request.prompt) == ["at dawn", "in fog", "score_9, score_8_up, score_7_up, at dawn, A harbor",
                                                    "score_9, score_8_up, score_7_up, in fog, A harbor"])
            #expect(batch[2].request.basis == ImageBasis(pictureID: batch[0].id, use: .redraw, change: 0.5))
            #expect(batch[3].request.basis == ImageBasis(pictureID: batch[1].id, use: .redraw, change: 0.5))
            #expect(batch[0].request.basis?.pictureID == harbor.id && batch[1].request.basis?.pictureID == harbor.id)

            // The amount the second model moves can be the setting that is stepped.
            images.batchKind = .stepped
            images.batchSetting = .finish
            images.batchCount = 2
            images.setBatchEnds(first: 0.2, last: 0.6, of: .finish)
            // The edit would come out the same each time, so it is made once and each is finished from it.
            let stepped = images.plan("at night", for: painter)
            #expect(stepped.map(\.model.name) == ["editor", "realPhoto_ponyV04", "realPhoto_ponyV04"] && images.pictureCount(for: "at night", with: painter) == 3)
            #expect(stepped.suffix(2).map { $0.request.basis?.change } == [0.2, 0.6] && stepped.suffix(2).map(\.startsFromPlace) == [1, 1])
            // Tries differ in their noise, so each is edited and finished.
            images.batchSetting = .seed
            #expect(images.plan("at night", for: painter).map(\.startsFromPlace) == [nil, nil, 1, 2])

            // What a picture shows is asked of the one it started from when it was made from an instruction, however far back
            // that is, so a run of edits does not pile their instructions up. A photo that was added has no description.
            #expect(images.description(of: harbor) == "A harbor" && images.description(of: edit) == "A harbor" && images.description(of: finished) == "A harbor")
            images.startFrom(finished)
            #expect(images.plan("in snow", for: painter).last?.request.prompt == "score_9, score_8_up, score_7_up, in snow, A harbor")
            let photo = try await images.addPicture(StandInEngines.png, named: "photo.png")
            #expect(images.description(of: photo) == nil)
            #expect(images.plan("in snow", for: painter).last?.request.prompt == "score_9, score_8_up, score_7_up, in snow")
            // Marks of quality that the description begins with stay in front.
            #expect(ImageCenter.finishPrompt("in a red dress", describing: "score_9, score_8_up, photo, a woman on a sofa", for: painter)
                == "score_9, score_8_up, in a red dress, photo, a woman on a sofa")
            #expect(ImageCenter.finishPrompt("in a red dress", describing: "a woman on a sofa", for: editor) == "in a red dress, a woman on a sofa")
            images.startFrom(harbor)

            // The wand writes for the model that reads the prompt first: an instruction for the one that edits.
            let told = images.rewriteTurns(for: "at night", with: painter)[0].content
            #expect(told.contains("The image model is “editor”, a FLUX.2 klein 4B model. It is shown a picture and changes it."))
            #expect(images.promptReader(for: painter).model.id == editor.id && images.promptReader(for: painter).purpose == .changing)

            // A model that keeps a person and place by itself has no use for another to edit first.
            images.select(editor)
            #expect(images.editor(for: editor) == nil && images.plan("at night", for: editor).count == 2)
            images.batchKind = .one
            #expect(images.plan("at night", for: editor).map(\.model.name) == ["editor"])
        }
    }
}
