import AppKit
import Foundation
import PDFKit
import Testing
@testable import SpeedRacer
@testable import SpeedRacerCore

/// Workflows from the outside: set up, run, stopped, done over and deleted, with a scripted stand-in for each model.
///
/// They use the app's shared state, which stops the engine that is noted in the data folder when it starts, so they
/// run only when `SPEEDRACER_HOME` points at a scratch folder. The models are small files that claim a size.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil), .serialized)
struct WorkflowCenterTests {
    @MainActor
    @Suite struct Setup {
        private let place: WorkflowPlace
        private var center: WorkflowCenter { place.center }
        init() async throws { place = try await WorkflowPlace() }

        /// The user's own example, set up the way the window does it.
        @Test func theWizardGivesEachStepAModelThatCanDoIt() throws {
            let reader = try place.addWriter("scan-reader", tag: .imageToText), writer = try place.addWriter("writer")
            let drawer = try place.addPainter("drawer", family: .zImage), editor = try place.addPainter("editor", family: .flux2Klein4B)
            let only = try place.addPainter("only-edits", family: .qwenImageEdit)
            center.add(.images)
            let id = try #require(center.selectedID)
            #expect(center.selected?.isBeingSetUp == true && center.selected?.steps.map(\.kind) == [.writePrompt] && center.selected?.steps[0].modelPath == writer.id)
            // One that is tagged as something else can still be chosen, since tags are now and then wrong, but comes last.
            #expect(center.textModels.map(\.id) == [writer.id, reader.id])

            center.addStep(.makePicture, to: id)
            let make = try #require(center.selected?.steps.last)
            #expect(center.page == .step(make.id) && center.imageModels(for: make).map(\.id) == [drawer.id, editor.id] && make.modelPath == drawer.id)
            center.addStep(.changePicture, to: id)
            let change = try #require(center.selected?.steps.last)
            #expect(center.imageModels(for: change).map(\.id) == [editor.id, only.id] && change.modelPath == editor.id && change.modelName == "editor")

            #expect(center.problems(with: try #require(center.selected)).map(\.text) == ["Say what to change, or have it asked each time."])
            center.updateStep(change.id) { $0.instruction = "Make it night" }
            center.finishSetup(of: id)
            let done = try #require(center.selected)
            #expect(!done.isBeingSetUp && done.name == "Prompt, Picture and Edit" && center.page == nil && center.problems(with: done).isEmpty)
            #expect(center.missingInput(for: done) == "Type something to start from.")
            center.inputs[id] = .init(text: "a lighthouse")
            #expect(center.missingInput(for: done) == nil)

            // It is on disk as it is here, and a second one like it gets a name of its own.
            let saved = try #require(WorkflowCenter(trasher: place.trash).workflow(id))
            #expect(saved.steps == done.steps && saved.title == done.title && !saved.isBeingSetUp)
            center.add(.images)
            let second = try #require(center.selectedID)
            center.addStep(.makePicture, to: second)
            center.finishSetup(of: second)
            center.add(.images)
            let third = try #require(center.selectedID)
            center.addStep(.makePicture, to: third)
            center.finishSetup(of: third)
            #expect(center.workflow(second)?.name == "Prompt and Picture" && center.workflow(third)?.name == "Prompt and Picture 2")
        }

        @Test func aModelTaggedAsSomethingElseIsOnlyGivenWhenItIsInUseAlready() throws {
            let odd = try place.addWriter("odd-tag", tag: .imageToText)
            center.add(.other)
            let first = try #require(center.selected?.steps[0].id)
            #expect(center.selected?.steps[0].modelPath == nil && center.textModels.map(\.id) == [odd.id])
            center.choose(odd, for: first)
            center.addStep(.writeText, to: try #require(center.selectedID))
            #expect(center.selected?.steps[1].modelPath == odd.id)
            // It is the one that is chatted with.
            place.app.settings.selectedModelPath = odd.id
            center.add(.other)
            #expect(center.selected?.steps[0].modelPath == odd.id)
        }

        @Test func aNewStepTakesAModelTheWorkflowHasAlready() throws {
            let first = try place.addPainter("a-painter", family: .flux2Klein4B), second = try place.addPainter("b-painter", family: .flux2Klein4B)
            center.add(.images)
            let id = try #require(center.selectedID)
            center.addStep(.makePicture, to: id)
            #expect(center.selected?.steps[1].modelPath == first.id)
            center.choose(second, for: try #require(center.selected?.steps[1].id))
            center.addStep(.changePicture, to: id)
            // One engine load fewer than with the first in the list.
            #expect(center.selected?.steps[2].modelPath == second.id)
        }

        @Test func anotherModelKeepsOnlyTheSettingsThatSuitIt() throws {
            let slow = try place.addPainter("slow", family: .sdxl), quick = try place.addPainter("quick", family: .zImage)
            let ink = ImageAddOnUse(path: "ink.safetensors", name: "Ink")
            place.app.images.addOns = [ImageAddOn(path: ink.path, url: slow.url, name: ink.name, source: "Test", family: .sdxl, bytes: 1)]
            center.add(.images)
            let id = try #require(center.selectedID)
            center.addStep(.makePicture, to: id)
            let step = try #require(center.selected?.steps[1].id)
            center.choose(slow, for: step)
            center.updateStep(step) { $0.picture = WorkflowPictureOptions(shape: .wide, steps: 40, guidance: 9, addOns: [ink]) }
            center.choose(slow, for: step)
            #expect(center.selected?.steps[1].picture.steps == 40 && center.selected?.steps[1].picture.addOns == [ink])
            center.choose(quick, for: step)
            let picture = try #require(center.selected?.steps[1].picture)
            #expect(picture.steps == nil && picture.guidance == nil && picture.addOns.isEmpty && picture.shape == .wide)

            // The model they were for has been deleted, so there is nothing to compare the new one with.
            center.choose(slow, for: step)
            center.updateStep(step) { $0.picture = WorkflowPictureOptions(shape: .wide, steps: 40, guidance: 9, addOns: [ink]) }
            place.app.images.installed.removeAll { $0.id == slow.id }
            center.choose(quick, for: step)
            #expect(center.selected?.steps[1].picture == WorkflowPictureOptions(shape: .wide))
        }

        @Test func anotherWayOfChangingAPictureLeavesTheOldModelsSettingsBehind() throws {
            let editor = try place.addPainter("editor", family: .qwenImageEdit), drawer = try place.addPainter("drawer", family: .sdxl)
            let quick = ImageAddOnUse(path: "quick.safetensors", name: "Four Steps")
            place.app.images.addOns = [ImageAddOn(path: quick.path, url: editor.url, name: quick.name, source: "Test", family: .qwenImageEdit, bytes: 1)]
            center.add(.images)
            let step = try #require(center.selected?.steps[0].id)
            center.setKind(.changePicture, of: step)
            center.updateStep(step) { $0.picture.steps = 4; $0.picture.guidance = 1; $0.picture.addOns = [quick] }
            center.setUse(.redraw, for: step)
            #expect(center.selected?.steps[0].modelPath == drawer.id && center.selected?.steps[0].picture == WorkflowPictureOptions(use: .redraw))
        }

        @Test func aClickOnTheWrongKindLosesNothing() throws {
            let painter = try place.addPainter("painter", family: .flux2Klein4B)
            try place.addWriter("writer")
            center.add(.images)
            let id = try #require(center.selectedID)
            center.addStep(.makePicture, to: id)
            center.addStep(.changePicture, to: id)
            let ids = try #require(center.selected?.steps.map(\.id))
            center.updateStep(ids[2]) { $0.instruction = "Make it night"; $0.name = "Night"; $0.picture.shape = .wide }
            let before = try #require(center.selected)
            center.setKind(.writePrompt, of: ids[2])
            #expect(center.selected?.steps[2].instruction == WorkflowStep.Kind.writePrompt.usualInstruction && center.selected?.steps[2].name.isEmpty == true)
            center.setKind(.changePicture, of: ids[2])
            #expect(center.selected == before && before.steps[2].modelPath == painter.id)
            // What it worked from may be gone by the time it is turned back.
            center.setKind(.writePrompt, of: ids[2])
            center.removeStep(ids[1])
            center.setKind(.changePicture, of: ids[2])
            #expect(center.selected?.steps[1].instruction == "Make it night" && center.selected?.steps[1].pictures == [.startPicture])
        }

        @Test func aStepThatIsMovedThereAndBackTakesNothingFromTheOthers() throws {
            try place.addWriter("writer")
            try place.addPainter("painter", family: .flux2Klein4B)
            center.add(.other)
            let id = try #require(center.selectedID)
            center.addStep(.makePicture, to: id)
            center.addStep(.createPDF, to: id)
            let ids = try #require(center.selected?.steps.map(\.id))
            // Chosen by hand, so it is not simply given what is usual in its place.
            center.updateStep(ids[2]) { $0.texts = [.start, .step(ids[0])] }
            let before = try #require(center.selected)
            #expect(before.steps[2].pictures == [.step(ids[1])])
            center.update(id) { $0.moveStep(ids[1], by: 1) }
            #expect(center.selected?.steps[1].id == ids[2] && center.selected?.steps[1].pictures.isEmpty == true)
            center.update(id) { $0.moveStep(ids[1], by: -1) }
            #expect(center.selected == before)
            center.setKind(.writeText, of: ids[1])
            #expect(center.selected?.steps[2].pictures.isEmpty == true)
            center.setKind(.makePicture, of: ids[1])
            #expect(center.selected == before)
            // What is chosen in the meantime stays.
            center.update(id) { $0.moveStep(ids[1], by: 1) }
            center.updateStep(ids[2]) { $0.texts = [.start] }
            center.update(id) { $0.moveStep(ids[1], by: -1) }
            #expect(center.selected?.steps[2].texts == [.start])
        }

        @Test func aPageIsDesignedByWhateverModelThereIs() throws {
            let odd = try place.addWriter("odd", tag: .imageToText)
            center.add(.other)
            let step = try #require(center.selected?.steps[0].id)
            center.setKind(.createPDF, of: step)
            center.setDesigned(true, for: step)
            #expect(center.selected?.steps[0].modelPath == odd.id)
            center.setDesigned(false, for: step)
            #expect(center.selected?.steps[0].modelPath == nil)
        }

        @Test func anImagesWorkflowIsLedToItsPicture() throws {
            try place.addWriter("writer")
            try place.addPainter("painter", family: .zImage)
            center.add(.images)
            let id = try #require(center.selectedID)
            func problems() -> [WorkflowCenter.Problem] { center.selected.map { center.problems(with: $0) } ?? [] }
            #expect(problems().map(\.fix) == [.addStep] && problems()[0].text.contains("makes a picture"))
            // Continue goes on to the step that is missing, and only then to the name.
            center.goOn(from: 0, in: try #require(center.selected))
            let steps = try #require(center.selected?.steps)
            #expect(steps.map(\.kind) == [.writePrompt, .makePicture] && center.page == .step(steps[1].id) && problems().isEmpty)
            center.page = .step(steps[0].id)
            center.goOn(from: 0, in: try #require(center.selected))
            #expect(center.page == .step(steps[1].id) && center.selected?.steps.count == 2)
            center.goOn(from: 1, in: try #require(center.selected))
            #expect(center.page == .general && center.selected?.steps.count == 2 && center.selectedID == id)
        }

        @Test func howAPictureIsChangedDecidesWhichModelsAreOffered() throws {
            let drawer = try place.addPainter("drawer", family: .zImage), editor = try place.addPainter("editor", family: .qwenImageEdit)
            center.add(.images)
            let id = try #require(center.selectedID), first = try #require(center.selected?.steps[0].id)
            center.setKind(.changePicture, of: first)
            #expect(center.selected?.steps[0].modelPath == editor.id && center.selected?.needsPicture == true && center.selected?.id == id)
            center.setUse(.redraw, for: first)
            #expect(center.selected?.steps[0].modelPath == drawer.id && center.selected?.steps[0].picture.use == .redraw)
            center.setUse(.keep, for: first)
            #expect(center.selected?.steps[0].modelPath == editor.id)
        }

        @Test func whatStandsInTheWayIsSaidWithWhatToDoAboutIt() throws {
            let writer = try place.addWriter("writer"), painter = try place.addPainter("painter", family: .zImage), huge = try place.addWriter("huge", share: 1.5)
            var workflow = Workflow(name: "W", kind: .other, steps: [
                WorkflowStep(kind: .writeText, modelPath: writer.id, modelName: writer.name, texts: [.start]),
                WorkflowStep(kind: .makePicture, modelPath: painter.id, modelName: painter.name, texts: [.start]),
            ])
            func problems() -> [WorkflowCenter.Problem] { center.problems(with: workflow) }
            #expect(problems().isEmpty)
            (place.app.engineBinary, place.app.images.engineBinary) = (nil, nil)
            #expect(problems().map(\.fix) == [.installEngine, .installImageEngine])
            (place.app.engineBinary, place.app.images.engineBinary) = (place.engines.binary, place.engines.binary)

            workflow.steps[0].modelPath = "/gone/old-writer.gguf"
            workflow.steps[0].modelName = "Old Writer"
            #expect(problems().map(\.text) == ["Old Writer is no longer on this Mac. Choose another model."] && problems()[0].stepID == workflow.steps[0].id)
            workflow.steps[0].modelPath = huge.id
            #expect(problems().map(\.text) == ["huge is too large for this Mac. Choose a smaller model."])
            workflow.steps[0].modelPath = nil
            #expect(problems().map(\.text) == ["Choose a model."])
            workflow.steps.removeFirst()

            // The model draws, and was asked to keep what is in a picture.
            workflow.steps[0] = WorkflowStep(id: workflow.steps[0].id, kind: .changePicture, modelPath: painter.id, instruction: "Make it night", pictures: [.startPicture])
            #expect(problems().map(\.text) == ["painter cannot keep the person and scene of a picture. Choose another model."])
            workflow.steps[0].picture.use = .redraw
            #expect(problems().isEmpty)
            let index = try #require(place.app.images.installed.firstIndex { $0.id == painter.id })
            place.app.images.installed[index].missingParts = [.qwen3]
            #expect(problems().map(\.fix) == [.getParts(modelPath: painter.id)])
            #expect(center.problems(with: Workflow(kind: .other)).count == 1)
        }

        @Test func aModelThatIsLookedForComesBackToItsStep() throws {
            center.add(.images)
            let id = try #require(center.selectedID)
            center.addStep(.changePicture, to: id)
            let steps = try #require(center.selected?.steps)
            #expect(steps[1].modelPath == nil)
            center.searchingStepID = steps[1].id
            #expect(center.searchingStep(forPictures: true)?.id == steps[1].id && center.searchingStep(forPictures: false) == nil)
            let drawer = try place.addPainter("drawer", family: .zImage), editor = try place.addPainter("editor", family: .flux2Klein4B)
            #expect(center.searchingStep(wanting: drawer) == nil && center.searchingStep(wanting: editor)?.id == steps[1].id)
            center.add(.other)
            // What Use in Workflow does.
            center.returnToSearchingStep()
            center.choose(editor, for: steps[1].id)
            #expect(center.selectedID == id && center.page == .step(steps[1].id) && center.searchingStepID == nil && center.selected?.steps[1].modelPath == editor.id)

            // A text step is looked for in the other window. Whatever can be chatted with can be used, however it is tagged.
            let writer = try place.addWriter("writer"), reader = try place.addWriter("scan-reader", tag: .imageToText)
            center.searchingStepID = steps[0].id
            #expect(center.searchingStep(wanting: writer)?.id == steps[0].id && center.searchingStep(wanting: reader)?.id == steps[0].id && center.searchingStep(forPictures: true) == nil)
            center.removeStep(steps[0].id)
            #expect(center.searchingStepID == nil && center.selected?.steps.count == 1)
        }

        @Test func theSearchForAModelEndsWhenItIsNoLongerNeeded() throws {
            let writer = try place.addWriter("writer"), painter = try place.addPainter("painter", family: .zImage)
            center.add(.images)
            let id = try #require(center.selectedID)
            center.addStep(.makePicture, to: id)
            let ids = try #require(center.selected?.steps.map(\.id))
            // The step was given a model in its own page after all.
            center.searchingStepID = ids[0]
            center.choose(painter, for: ids[1])
            #expect(center.searchingStepID == ids[0])
            center.choose(writer, for: ids[0])
            #expect(center.searchingStepID == nil)
            center.searchingStepID = ids[1]
            center.choose(painter, for: ids[1])
            #expect(center.searchingStepID == nil)
            // Or the workflow is done with.
            center.searchingStepID = ids[1]
            center.finishSetup(of: id)
            #expect(center.searchingStepID == nil)
        }

        @Test func stepsThatAskEachTimeStartFromWhatTheyWereSetUpWith() throws {
            let picture = try place.addPicture("A harbor")
            var workflow = Workflow(name: "W", kind: .images, steps: [WorkflowStep(kind: .changePicture, name: "Weather", instruction: "Make it rain", asksEachTime: true, pictures: [.startPicture])])
            #expect(center.input(for: workflow).answers == [workflow.steps[0].id.uuidString: WorkflowAnswer("Make it rain", to: workflow.steps[0])])
            #expect(center.missingInput(for: workflow) == "Choose the picture to start from.")
            center.inputs[workflow.id] = .init(pictureID: picture.id)
            #expect(center.missingInput(for: workflow) == nil)
            center.inputs[workflow.id]?.answers[workflow.steps[0].id.uuidString] = WorkflowAnswer(" ", to: workflow.steps[0])
            #expect(center.missingInput(for: workflow) == "Fill in “Weather”.")
            // With a prompt from another step, words of its own are extra.
            workflow.steps[0].texts = [.start]
            center.inputs[workflow.id]?.text = "a storm"
            #expect(center.missingInput(for: workflow) == nil)
        }

        @Test func addOnsAndTheShownPictureCountTowardsTheRoomAModelNeeds() throws {
            // By itself it just fits.
            let editor = try place.addPainter("editor", share: 0.62, family: .flux2Klein4B)
            let heavy = ImageAddOnUse(path: "heavy.safetensors", name: "Heavy")
            place.app.images.addOns = [ImageAddOn(path: heavy.path, url: editor.url, name: heavy.name, source: "Test", family: .flux2Klein4B,
                                                  bytes: Int64(Double(place.app.hardware.modelBudgetBytes) * 0.6))]
            var workflow = Workflow(kind: .images, steps: [WorkflowStep(kind: .makePicture, modelPath: editor.id, modelName: editor.name, texts: [.start])])
            #expect(center.problems(with: workflow).isEmpty)
            workflow.steps[0].picture.addOns = [heavy]
            #expect(center.problems(with: workflow).count == 1 && center.problems(with: workflow)[0].stepID == workflow.steps[0].id)
        }
    }

    @MainActor
    @Suite struct Runs {
        private let place: WorkflowPlace
        private var center: WorkflowCenter { place.center }
        init() async throws { place = try await WorkflowPlace() }

        /// A prompt, a picture made from it, and that picture changed.
        private func chain() throws -> Workflow {
            let writer = try place.addWriter("writer"), drawer = try place.addPainter("drawer", family: .zImage), editor = try place.addPainter("editor", family: .flux2Klein4B)
            var workflow = Workflow(name: "Chain", kind: .images)
            for (kind, path) in [(WorkflowStep.Kind.writePrompt, writer.id), (.makePicture, drawer.id), (.changePicture, editor.id)] {
                workflow.append(kind)
                workflow.steps[workflow.steps.count - 1].modelPath = path
            }
            workflow.steps[2].instruction = "Make it night"
            return try place.add(workflow)
        }

        @Test func eachStepGetsWhatTheOneBeforeItMade() async throws {
            let workflow = try chain()
            var asked: [[ChatClient.Turn]] = [], drawn: [ImageRequest] = []
            center.scriptedWriter = { turns in asked.append(turns); return "**Prompt:** \"A lighthouse at dusk\"\n\nLet me know if you want changes." }
            center.scriptedPainter = { request in drawn.append(request); return try place.addPicture(request) }
            let run = try await place.finished(center.run(workflow, with: .init(text: "a lighthouse")))

            #expect(run.status == .finished && run.steps.map(\.status) == [.done, .done, .done] && center.working == nil && center.draft.isEmpty)
            #expect(asked.count == 1 && asked[0][1].content.contains("What should the picture show?\n\"\"\"\na lighthouse\n\"\"\""))
            #expect(run.steps[0].text == "A lighthouse at dusk")
            #expect(drawn.map(\.prompt) == ["A lighthouse at dusk", "Make it night"] && drawn[0].basis == nil)
            #expect(drawn[1].basis?.pictureID == run.steps[1].pictureID && drawn[1].basis?.use == .keep && run.steps[2].pictureID != run.steps[1].pictureID)
            #expect(run.steps[1].prompt == "A lighthouse at dusk" && run.steps.allSatisfy { $0.seconds != nil })
            // It is all there after the app has been opened again.
            let later = WorkflowCenter(trasher: place.trash)
            #expect(later.run(run.id)?.steps == run.steps && later.input(for: workflow).text == "a lighthouse")
        }

        @Test func aStepThatFailsStopsTheRunAndCanBeDoneAgain() async throws {
            let workflow = try chain()
            var isWell = false, asked = 0
            center.scriptedWriter = { _ in asked += 1; return "A lighthouse at dusk" }
            center.scriptedPainter = { request in
                if request.basis != nil, !isWell { throw EngineError("The image engine ran out of memory.") }
                return try place.addPicture(request)
            }
            let failed = try await place.finished(center.run(workflow, with: .init(text: "a lighthouse")))
            #expect(failed.status == .failed && failed.steps.map(\.status) == [.done, .done, .failed] && failed.steps[2].problem == "The image engine ran out of memory.")

            isWell = true
            let again = try await place.finished(center.redo(failed.id, from: workflow.steps[2].id))
            #expect(again.status == .finished && again.steps[0] == failed.steps[0] && again.steps[1] == failed.steps[1] && asked == 1)
            #expect(center.runs(for: workflow.id).map(\.id) == [again.id, failed.id])

            // The picture it would start from has been deleted, so that one is made again first.
            place.app.images.delete(try #require(place.app.images.pictures.first { $0.id == again.steps[1].pictureID }))
            let third = try await place.finished(center.redo(again.id, from: workflow.steps[2].id))
            #expect(third.status == .finished && third.steps[1].pictureID != again.steps[1].pictureID && third.steps[0] == again.steps[0] && asked == 1)
        }

        @Test func anEmptyOrHalfAnswerIsNotPassedOn() async throws {
            let workflow = try chain()
            center.scriptedWriter = { _ in "<think>Let me see, a lighthouse" }
            center.scriptedPainter = { request in try place.addPicture(request) }
            let run = try await place.finished(center.run(workflow, with: .init(text: "a lighthouse")))
            #expect(run.status == .failed && run.steps[0].problem?.contains("empty answer") == true && run.steps[1].status == .waiting)
        }

        @Test func aRunIsStoppedWhereItIs() async throws {
            let workflow = try chain()
            center.scriptedWriter = { _ in try await Task.sleep(for: .seconds(60)); return "never" }
            let id = try #require(center.run(workflow, with: .init(text: "a lighthouse")))
            try await place.until { center.run(id)?.steps[0].status == .running }
            // One run at a time, and one that is going cannot be deleted from under itself.
            #expect(center.run(workflow, with: .init(text: "another")) == nil && center.redo(id, from: workflow.steps[0].id) == nil)
            try center.delete(try #require(center.run(id)))
            #expect(center.run(id) != nil)
            center.stop()
            let run = try await place.finished(id)
            #expect(run.status == .stopped && run.steps.map(\.status) == [.stopped, .waiting, .waiting] && run.steps[0].problem == nil)
        }

        @Test func aRunCutOffByQuittingIsMarkedWhenTheAppOpensAgain() async throws {
            let workflow = try chain()
            var run = WorkflowRun(workflowID: workflow.id, text: "a lighthouse", steps: workflow.steps.map { WorkflowStepResult(step: $0) })
            run.steps[0].status = .running
            WorkflowStore.save(run)
            let later = WorkflowCenter(trasher: place.trash)
            #expect(later.run(run.id)?.status == .stopped && later.run(run.id)?.steps[0].problem?.contains("quit") == true)
            #expect(WorkflowStore.loadRuns().first { $0.id == run.id }?.status == .stopped)
        }

        @Test func aTextAndAPictureBecomeAPDF() async throws {
            let writer = try place.addWriter("writer"), picture = try place.addPicture("A cardinal on a branch")
            var workflow = Workflow(name: "Bird Sheets", kind: .other, question: "Which bird?")
            workflow.append(.writeText)
            workflow.steps[0].modelPath = writer.id
            workflow.append(.createPDF)
            workflow.steps[1].pictures = [.startPicture]
            workflow = try place.add(workflow)
            #expect(center.problems(with: workflow).isEmpty)
            var asked: [ChatClient.Turn] = []
            center.scriptedWriter = { turns in asked = turns; return "```markdown\n# The Cardinal: A Portrait\n\nIt sings in **every** season.\n```" }
            let run = try await place.finished(center.run(workflow, with: .init(text: "cardinals", pictureID: picture.id)))

            #expect(run.status == .finished && run.steps[1].documentName == "The Cardinal A Portrait.pdf" && run.steps[1].pageCount == 1 && run.steps[1].note == nil)
            #expect(asked[0].content.contains("level-one heading") && asked[1].content.contains("Which bird?"))
            let document = try #require(PDFDocument(url: WorkflowStore.documentURL("The Cardinal A Portrait.pdf", ofRun: run.id)))
            #expect(document.string?.contains("It sings in every season.") == true && document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "The Cardinal: A Portrait")

            // Deleting the workflow takes its runs along. The PDF goes to the Trash, and the picture stays.
            #expect(center.documentCount(ofWorkflow: workflow.id) == 1)
            try await center.delete(workflow.id)
            #expect(center.workflow(workflow.id) == nil && center.runs(for: workflow.id).isEmpty && place.trashed == ["The Cardinal A Portrait.pdf"])
            #expect(!FileManager.default.fileExists(atPath: WorkflowStore.folder(ofRun: run.id).path) && place.app.images.pictures.contains { $0.id == picture.id })
        }

        /// The printer goes on for a moment after it was called off.
        @Test func aRunCanBeStoppedWhileItsPDFIsPrinted() async throws {
            let workflow = try place.add(Workflow(name: "Long", kind: .other, steps: [WorkflowStep(kind: .createPDF, texts: [.start])]))
            let text = (1...120).map { "## Part \($0)\n\n" + Array(repeating: "The cardinal sings from the top of the oak.", count: 30).joined(separator: " ") }.joined(separator: "\n\n")
            var stopped = 0
            for delay in stride(from: 0, through: 400, by: 50) {
                let id = try #require(center.run(workflow, with: .init(text: text)))
                try await place.until { center.working?.stage == "Making the PDF" }
                try await Task.sleep(for: .milliseconds(delay))
                center.stop()
                let run = try await place.finished(id)
                // On a quick Mac it may have been done already.
                if run.status == .finished { continue }
                stopped += 1
                #expect(run.status == .stopped && run.steps[0].documentName == nil && run.steps[0].problem == nil)
                #expect(try FileManager.default.contentsOfDirectory(atPath: WorkflowStore.folder(ofRun: id).path) == ["run.json"])
            }
            #expect(stopped > 1)
            #expect(try await place.finished(center.run(workflow, with: .init(text: "Hi"))).steps[0].pageCount == 1)
        }

        @Test func aPageThatAModelDesignsIsCheckedAgainstItsText() async throws {
            let writer = try place.addWriter("writer")
            var workflow = Workflow(name: "Designed", kind: .other, steps: [WorkflowStep(kind: .createPDF, modelPath: writer.id, instruction: "Two columns.", texts: [.start])])
            workflow.steps[0].document.paper = .letter
            workflow = try place.add(workflow)
            let text = "Cardinals gather sunflower seeds before winter arrives."
            let style = "<style>body { color: black } p { margin: 1em } .a { color: navy } .b { color: green }</style>"
            var page = "```html\n<!DOCTYPE html><html><head>\(style)</head><body><p class=\"a\">\(text)</p></body></html>\n```"
            var asked: [ChatClient.Turn] = []
            center.scriptedWriter = { turns in asked = turns; return page }
            func run() async throws -> WorkflowStepResult { try await place.finished(center.run(workflow, with: .init(text: text))).steps[0] }

            let good = try await run()
            #expect(good.status == .done && good.note == nil && good.documentName == "Designed.pdf" && asked[1].content.contains("Two columns.") && asked[0].content.contains("US Letter"))
            page = "<html><head>\(style)</head><body><p>Birds eat before winter.</p></body></html>"
            let short = try await run()
            #expect(short.status == .done && short.note?.contains("% of the words in the text are not in the PDF") == true)
            page = "I am sorry, but I cannot make a page."
            let none = try await run()
            #expect(none.status == .done && none.note?.contains("did not answer with a page") == true)
            let file = WorkflowStore.documentURL("Designed.pdf", ofRun: try #require(center.runs(for: workflow.id).first?.id))
            #expect(PDFDocument(url: file)?.string?.contains("Cardinals gather sunflower seeds") == true)
        }

        @Test func whatWasTypedForAStepReachesThatStep() async throws {
            let picture = try place.addPicture("A harbor"), editor = try place.addPainter("editor", family: .flux2Klein4B)
            let workflow = try place.add(Workflow(name: "Two Changes", kind: .images, steps: ["Weather", "Season"].map {
                WorkflowStep(kind: .changePicture, name: $0, modelPath: editor.id, instruction: "Unset", asksEachTime: true, pictures: [.startPicture])
            }))
            var drawn: [ImageRequest] = []
            center.scriptedPainter = { request in drawn.append(request); return try place.addPicture(request) }
            let ids = workflow.steps.map(\.id.uuidString), rain = WorkflowAnswer("Rain", to: workflow.steps[0]), autumn = WorkflowAnswer("Autumn", to: workflow.steps[1])
            let run = try await place.finished(center.run(workflow, with: .init(text: "not asked for", pictureID: picture.id, answers: [ids[0]: rain, ids[1]: autumn, "stray": rain])))
            #expect(drawn.map(\.prompt) == ["Rain", "Autumn"] && drawn.allSatisfy { $0.basis?.pictureID == picture.id })
            // Only what the workflow asks for is kept with the run.
            #expect(run.text.isEmpty && run.answers == [ids[0]: rain, ids[1]: autumn] && run.steps.map(\.instruction) == ["Rain", "Autumn"])
        }

        @Test func newWordsInTheSetupAreWhatIsAskedWithNext() async throws {
            let editor = try place.addPainter("editor", family: .flux2Klein4B), picture = try place.addPicture("A harbor")
            let workflow = try place.add(Workflow(name: "Weather", kind: .images, steps: [
                WorkflowStep(kind: .changePicture, modelPath: editor.id, instruction: "Rain", asksEachTime: true, pictures: [.startPicture])]))
            let step = workflow.steps[0].id
            var drawn: [String] = []
            center.scriptedPainter = { request in drawn.append(request.prompt); return try place.addPicture(request) }
            func type(_ words: String) throws {
                let now = try #require(center.workflow(workflow.id))
                var input = center.input(for: now)
                input.answers[step.uuidString] = WorkflowAnswer(words, to: now.steps[0])
                center.inputs[now.id] = input
            }
            func run(typing words: String? = nil) async throws {
                if let words { try type(words) }
                let now = try #require(center.workflow(workflow.id))
                var input = center.input(for: now)
                input.pictureID = picture.id
                _ = try await place.finished(center.run(now, with: input))
            }
            /// What the form has, now and once the app has been opened again.
            func shown() throws -> [String?] {
                let now = try #require(center.workflow(workflow.id))
                return [center, WorkflowCenter(trasher: place.trash)].map { $0.input(for: now).answers[step.uuidString]?.words }
            }
            try await run()
            center.updateStep(step) { $0.instruction = "Snow" }
            try await run()
            try await run(typing: "Fog")
            // What was typed last stands until the setup says something else, and that goes for the next time the app is open, too.
            try await run()
            center.updateStep(step) { $0.instruction = "Sun" }
            try await run()
            #expect(drawn == ["Rain", "Snow", "Fog", "Fog", "Sun"])
            #expect(try shown() == ["Sun", "Sun"])
            try await run(typing: "Hail")
            #expect(try shown() == ["Hail", "Hail"])
            // It makes no difference whether the step asked while its words were changed.
            center.updateStep(step) { $0.asksEachTime = false }
            center.updateStep(step) { $0.asksEachTime = true }
            #expect(try shown() == ["Hail", "Hail"])
            center.updateStep(step) { $0.asksEachTime = false }
            center.updateStep(step) { $0.instruction = "Wind" }
            center.updateStep(step) { $0.asksEachTime = true }
            #expect(try shown() == ["Wind", "Wind"])
            // Words for one kind of step are not for another.
            center.updateStep(step) { $0.instruction = "" }
            try await run(typing: "Mist")
            #expect(try shown() == ["Mist", "Mist"])
            center.setKind(.makePicture, of: step)
            center.updateStep(step) { $0.asksEachTime = true }
            #expect(try shown() == ["", ""])
        }

        @Test func whatARunWasGivenCanBeUsedAgain() async throws {
            let writer = try place.addWriter("writer")
            let workflow = try place.add(Workflow(name: "Mail", kind: .other, steps: [
                WorkflowStep(kind: .writeText, modelPath: writer.id, instruction: "Write a letter.", asksEachTime: true, texts: [.start])]))
            center.scriptedWriter = { _ in "Dear all" }
            func words() throws -> String? { center.input(for: try #require(center.workflow(workflow.id))).answers[workflow.steps[0].id.uuidString]?.words }
            let run = try await place.finished(center.run(workflow, with: .init(text: "bees")))
            // The words were left as they were, and the setup has others now.
            #expect(run.answers.isEmpty)
            center.updateStep(workflow.steps[0].id) { $0.instruction = "Write a poem." }
            #expect(try words() == "Write a poem.")
            center.useInput(of: run)
            #expect(try words() == "Write a letter." && center.inputs[workflow.id]?.text == "bees")
            let now = try #require(center.workflow(workflow.id))
            let again = try await place.finished(center.run(now, with: center.input(for: now)))
            #expect(again.steps[0].instruction == "Write a letter." && again.text == "bees")
            center.inputs[workflow.id] = .init(text: "wasps")
            center.useInput(of: again)
            #expect(try words() == "Write a letter." && center.inputs[workflow.id]?.text == "bees")
        }

        @Test func doingAStepAgainAsksForWhatTheSetupNowNeeds() async throws {
            var workflow = try chain()
            // At first it starts from nothing that is typed.
            center.updateStep(workflow.steps[0].id) { $0.texts = [] }
            workflow = try #require(center.workflow(workflow.id))
            var asked: [String] = [], drawn: [ImageRequest] = []
            center.scriptedWriter = { turns in asked.append(turns[1].content); return "A lighthouse at dusk" }
            center.scriptedPainter = { request in drawn.append(request); return try place.addPicture(request) }
            let first = try await place.finished(center.run(workflow, with: .init()))
            #expect(first.status == .finished && first.text.isEmpty)

            center.updateStep(workflow.steps[0].id) { $0.texts = [.start] }
            #expect(center.redo(first.id, from: workflow.steps[0].id) == nil && center.obstacle(toRedoing: first.id, from: workflow.steps[0].id)?.contains("Type it above") == true)
            // The steps after it have no use for that text.
            #expect(center.obstacle(toRedoing: first.id, from: workflow.steps[1].id) == nil)
            center.inputs[workflow.id] = .init(text: "a fox in a library")
            #expect(center.obstacle(toRedoing: first.id, from: workflow.steps[0].id) == nil)
            let second = try await place.finished(center.redo(first.id, from: workflow.steps[0].id))
            #expect(second.text == "a fox in a library" && asked.last?.contains("a fox in a library") == true)

            // The same with a picture. What the earlier run was given is not replaced.
            let harbor = try place.addPicture("A harbor")
            center.updateStep(workflow.steps[2].id) { $0.pictures = [.startPicture] }
            #expect(center.redo(second.id, from: workflow.steps[2].id) == nil && center.obstacle(toRedoing: second.id, from: workflow.steps[2].id)?.contains("Choose one above") == true)
            center.inputs[workflow.id] = .init(text: "something else", pictureID: harbor.id)
            let third = try await place.finished(center.redo(second.id, from: workflow.steps[2].id))
            #expect(third.status == .finished && third.pictureID == harbor.id && third.text == "a fox in a library" && drawn.last?.basis?.pictureID == harbor.id)

            // And with the words for a step that asks by now, which are the ones in the form.
            center.updateStep(workflow.steps[2].id) { $0.asksEachTime = true; $0.instruction = "" }
            #expect(center.redo(third.id, from: workflow.steps[2].id) == nil && center.obstacle(toRedoing: third.id, from: workflow.steps[2].id)?.contains("Fill them in above") == true)
            func type(_ words: String) throws {
                center.inputs[workflow.id]?.answers[workflow.steps[2].id.uuidString] = WorkflowAnswer(words, to: try #require(center.workflow(workflow.id)?.steps[2]))
            }
            try type("Make it snow")
            let fourth = try await place.finished(center.redo(third.id, from: workflow.steps[2].id))
            #expect(drawn.last?.prompt == "Make it snow" && fourth.steps[2].instruction == "Make it snow")
            // It was asked then, so what is typed for the next run is not for this one.
            try type("Make it rain")
            _ = try await place.finished(center.redo(fourth.id, from: workflow.steps[2].id))
            #expect(drawn.last?.prompt == "Make it snow")
        }

        @Test func doingAStepAgainAsksForWhatIsNoLongerThere() async throws {
            let editor = try place.addPainter("editor", family: .flux2Klein4B), harbor = try place.addPicture("A harbor"), mill = try place.addPicture("A mill")
            let workflow = try place.add(Workflow(name: "Weather", kind: .images, steps: [
                WorkflowStep(kind: .changePicture, modelPath: editor.id, instruction: "Make it rain", asksEachTime: true, pictures: [.startPicture])]))
            let step = workflow.steps[0].id
            var drawn: [ImageRequest] = []
            center.scriptedPainter = { request in drawn.append(request); return try place.addPicture(request) }
            func obstacle(_ run: WorkflowRun) -> String { center.obstacle(toRedoing: run.id, from: step) ?? "" }
            let run = try await place.finished(center.run(workflow, with: .init(pictureID: harbor.id)))

            // The words were left as the setup had them, which has none any more.
            center.updateStep(step) { $0.instruction = "" }
            #expect(obstacle(run).contains("Fill them in above") && center.redo(run.id, from: step) == nil)
            var input = center.input(for: try #require(center.workflow(workflow.id)))
            input.answers[step.uuidString] = WorkflowAnswer("Make it snow", to: try #require(center.workflow(workflow.id)?.steps[0]))
            center.inputs[workflow.id] = input
            #expect(obstacle(run).isEmpty)
            let second = try await place.finished(center.redo(run.id, from: step))
            #expect(second.status == .finished && drawn.last?.prompt == "Make it snow" && drawn.last?.basis?.pictureID == harbor.id)

            // The picture has been deleted.
            place.app.images.delete(harbor)
            #expect(obstacle(second).contains("no longer in the gallery") && center.redo(second.id, from: step) == nil)
            center.inputs[workflow.id]?.pictureID = mill.id
            #expect(obstacle(second).isEmpty)
            let third = try await place.finished(center.redo(second.id, from: step))
            #expect(third.status == .finished && third.pictureID == mill.id && drawn.last?.basis?.pictureID == mill.id && drawn.last?.prompt == "Make it snow")

            // A step that does something else by now has no use for what it was told then.
            center.setKind(.makePicture, of: step)
            center.updateStep(step) { $0.asksEachTime = true; $0.texts = [] }
            #expect(obstacle(third).contains("Fill them in above"))
        }

        @Test func whatKeepsAStepFromBeingDoneAgainIsSaid() async throws {
            let workflow = try chain(), drawer = try #require(place.app.images.installed.first { $0.name == "drawer" })
            center.scriptedWriter = { _ in "A lighthouse at dusk" }
            center.scriptedPainter = { request in try place.addPicture(request) }
            let run = try await place.finished(center.run(workflow, with: .init(text: "a lighthouse")))
            // The model of the second step is gone. The third can be done over all the same, from the picture that is there.
            place.app.images.installed.removeAll { $0.id == drawer.id }
            #expect(center.obstacle(toRedoing: run.id, from: workflow.steps[2].id) == nil)
            #expect(center.obstacle(toRedoing: run.id, from: workflow.steps[1].id)?.hasPrefix("Step 2, Make a Picture: ") == true)
            place.app.images.delete(try #require(place.app.images.pictures.first { $0.id == run.steps[1].pictureID }))
            #expect(center.obstacle(toRedoing: run.id, from: workflow.steps[2].id)?.hasPrefix("Step 2, Make a Picture: ") == true)
            center.removeStep(workflow.steps[2].id)
            #expect(center.obstacle(toRedoing: run.id, from: workflow.steps[2].id) == "The workflow no longer has this step.")
        }

        @Test func stepsThatTradedPlacesAreDoneFromTheFirstOfThem() async throws {
            let workflow = try chain(), ids = workflow.steps.map(\.id)
            center.addStep(.changePicture, to: workflow.id)
            let last = try #require(center.workflow(workflow.id)?.steps.last)
            center.updateStep(last.id) { $0.instruction = "Add an umbrella" }
            var drawn: [ImageRequest] = []
            center.scriptedWriter = { _ in "A street" }
            center.scriptedPainter = { request in drawn.append(request); return try place.addPicture(request) }
            let run = try await place.finished(center.run(try #require(center.workflow(workflow.id)), with: .init(text: "a street")))
            #expect(drawn.map(\.prompt) == ["A street", "Make it night", "Add an umbrella"])
            // The umbrella comes before the night now, so its old picture, which has the night in it, is of no use.
            center.update(workflow.id) { $0.moveStep(last.id, by: -1) }
            drawn = []
            let again = try await place.finished(center.redo(run.id, from: ids[2]))
            #expect(drawn.map(\.prompt) == ["Add an umbrella", "Make it night"] && drawn[0].basis?.pictureID == run.steps[1].pictureID && drawn[1].basis?.pictureID == again.steps[2].pictureID)
        }

        /// A model that changes a picture is told the change alone, which does not say what the picture shows.
        @Test func aChangedPictureIsDescribedFromTheStart() async throws {
            var workflow = try chain()
            let drawer = try #require(place.app.images.installed.first { $0.name == "drawer" }), writer = try #require(place.app.installed.first)
            workflow.append(.changePicture)
            workflow.steps[3].modelPath = drawer.id
            workflow.steps[3].instruction = "In thick oil paint"
            workflow.steps[3].picture.use = .redraw
            let changed = workflow.steps[2].id
            workflow.append(.createPDF)
            workflow.steps[4].modelPath = writer.id
            workflow.steps[4].pictures = [.step(changed)]
            workflow = try place.add(workflow)
            var drawn: [String] = [], design = ""
            center.scriptedWriter = { turns in
                if turns[0].content.contains("You design printed pages") { design = turns[0].content }
                return "A keeper on a cliff"
            }
            center.scriptedPainter = { request in drawn.append(request.prompt); return try place.addPicture(request) }
            let run = try await place.finished(center.run(workflow, with: .init(text: "a keeper")))
            #expect(run.status == .finished && drawn == ["A keeper on a cliff", "Make it night", "A keeper on a cliff. Make it night. In thick oil paint"], "\(drawn)")
            #expect(design.contains("A keeper on a cliff. Make it night"), "\(design)")
        }

        @Test func aWorkflowThatIsChangedWhileItRunsFinishesAsItWas() async throws {
            let workflow = try chain()
            center.scriptedWriter = { [center] _ in
                center.updateStep(workflow.steps[2].id) { $0.instruction = "Make it snow" }
                center.removeStep(workflow.steps[1].id)
                return "A lighthouse at dusk"
            }
            var drawn: [String] = []
            center.scriptedPainter = { request in drawn.append(request.prompt); return try place.addPicture(request) }
            let run = try await place.finished(center.run(workflow, with: .init(text: "a lighthouse")))
            #expect(run.status == .finished && drawn == ["A lighthouse at dusk", "Make it night"] && center.workflow(workflow.id)?.steps.count == 2)
        }

        @Test func aWorkflowCanBeDeletedWhileItRuns() async throws {
            let workflow = try chain()
            center.scriptedWriter = { _ in try await Task.sleep(for: .seconds(60)); return "never" }
            let id = try #require(center.run(workflow, with: .init(text: "a lighthouse")))
            try await place.until { center.run(id)?.steps[0].status == .running }
            try await center.delete(workflow.id)
            #expect(center.working == nil && center.run(id) == nil && center.workflow(workflow.id) == nil && !WorkflowStore.loadRuns().contains { $0.id == id })
        }
    }

    /// The three engines sharing this Mac's memory, with a small program in place of each.
    @MainActor
    @Suite struct Engines {
        private let place: WorkflowPlace
        private var center: WorkflowCenter { place.center }
        private var app: AppState { place.app }
        private var engines: StandInEngines { place.engines }
        init() async throws { place = try await WorkflowPlace() }

        /// A prompt from `writer`, a picture from `drawer`, and that picture drawn over by `editor`.
        private func chain(_ writer: InstalledModel, _ drawer: InstalledImageModel, _ editor: InstalledImageModel? = nil) throws -> Workflow {
            var workflow = Workflow(name: "Chain", kind: .images)
            workflow.append(.writePrompt)
            workflow.steps[0].modelPath = writer.id
            workflow.append(.makePicture)
            workflow.steps[1].modelPath = drawer.id
            if let editor {
                workflow.append(.changePicture)
                workflow.steps[2].modelPath = editor.id
                workflow.steps[2].instruction = "Make it night"
                workflow.steps[2].picture.use = .redraw
            }
            return try place.add(workflow)
        }

        private var isAllGivenBack: Bool {
            app.automations.engineUser == nil && app.chatEngineLoans.isEmpty && app.images.job == nil && app.waiting.isEmpty && app.claims.isEmpty
        }

        @Test func modelsThatDoNotFitTogetherTakeTurns() async throws {
            let writer = try place.addWriter("writer", share: 0.6), drawer = try place.addPainter("drawer", share: 0.6), editor = try place.addPainter("editor", share: 0.6)
            let run = try await place.finished(center.run(try chain(writer, drawer, editor), with: .init(text: "a lighthouse")))
            #expect(run.status == .finished, "\(run.steps.compactMap(\.problem))")
            #expect(engines.loadedTogether == [["writer"], ["drawer"], ["editor"]], "\(engines.log)")
            #expect(run.steps[0].text == "A lighthouse at dusk" && engines.lastRequest(.drawing)?["prompt"] as? String == "A lighthouse at dusk. Make it night")
            #expect(engines.lastRequest(.drawing)?["init_image"] != nil && app.images.pictures.prefix(2).map(\.id) == [run.steps[2].pictureID, run.steps[1].pictureID] && isAllGivenBack)
            #expect(app.images.pictures.first.map { (try? Data(contentsOf: $0.fileURL)) == StandInEngines.png } == true)
        }

        @Test func modelsThatFitTogetherStayLoaded() async throws {
            let workflow = try chain(try place.addWriter("writer"), try place.addPainter("drawer"))
            for _ in 0..<2 { #expect(try await place.finished(center.run(workflow, with: .init(text: "a lighthouse"))).status == .finished) }
            #expect(engines.log == ["start writer", "asked writer", "answered writer", "start drawer", "drawing drawer", "drew drawer",
                                    "asked writer", "answered writer", "drawing drawer", "drew drawer"], "\(engines.log)")
        }

        @Test func theChatModelIsUsedWhereItIsLoaded() async throws {
            let writer = try place.addWriter("writer", share: 0.4)
            app.settings.selectedModelPath = writer.id
            try await app.loadSelectedModel()
            let workflow = try chain(writer, try place.addPainter("drawer", share: 0.1))
            #expect(try await place.finished(center.run(workflow, with: .init(text: "a lighthouse"))).status == .finished)
            #expect(engines.count("start writer") == 1 && app.engine.loadedModelPath == writer.id && app.automations.engine.loadedModelPath == nil && isAllGivenBack)

            // With too little context for the job, it is loaded with more. One model is never loaded twice.
            await app.engine.stop()
            app.settings.contextSize = 1024
            try await app.loadSelectedModel()
            #expect(app.engine.contextSize == 1024)
            #expect(try await place.finished(center.run(workflow, with: .init(text: "a lighthouse"))).status == .finished)
            #expect(engines.loadedTogether.allSatisfy { $0.count <= 2 } && app.engine.loadedModelPath == nil && app.automations.engine.contextSize == AutomationCenter.contextSize)
        }

        @Test func aWorkflowWaitsForAChatAnswerToBeWritten() async throws {
            let chat = try place.addWriter("chat", share: 0.6), writer = try place.addWriter("writer", share: 0.6)
            app.settings.selectedModelPath = chat.id
            try await app.loadSelectedModel()
            app.generatingConversationID = UUID()
            let id = center.run(try chain(writer, try place.addPainter("drawer")), with: .init(text: "a lighthouse"))
            try await place.until { center.working?.stage == "Waiting: a chat answer is being written" }
            try await Task.sleep(for: .milliseconds(400))
            // It holds nothing while it waits, and leaves the chat's model alone.
            #expect(app.waiting == [.workflow: NoRoom(user: .chat)] && app.automations.engineUser == nil && app.chatEngineLoans.isEmpty)
            #expect(app.engine.endpoint != nil && engines.log == ["start chat"])
            app.generatingConversationID = nil
            #expect(try await place.finished(id).status == .finished && engines.loadedTogether.allSatisfy { $0.count == 1 || $0 == ["writer", "drawer"] })
        }

        @Test func aWorkflowWaitsForAPictureFromTheImagesWindow() async throws {
            let writer = try place.addWriter("writer"), drawer = try place.addPainter("drawer")
            app.settings.images.selectedModelPath = drawer.id
            engines.hold(.drawing)
            app.images.generate("A harbor")
            try await place.until { engines.count("drawing drawer") == 1 }
            let id = center.run(try chain(writer, drawer), with: .init(text: "a lighthouse"))
            try await place.until { center.working?.stage == "Waiting: a picture is being made" }
            engines.release(.drawing)
            let run = try await place.finished(id)
            #expect(run.status == .finished && app.images.pictures.count == 2 && app.images.pictures[1].request.prompt == "A harbor")
            // The Images window goes on showing the picture that was made there.
            #expect(app.images.selectedPictureID == app.images.pictures[1].id && app.images.pictures[0].id == run.steps[1].pictureID)
        }

        @Test func anAutomationAndAWorkflowTakeTurnsWithTheSecondEngine() async throws {
            let writer = try place.addWriter("writer"), other = try place.addWriter("other")
            var automation = Automation(name: "Test", instruction: "Say hello.")
            automation.modelPath = other.id
            app.automations.save(automation)
            defer { app.automations.delete(automation.id) }
            engines.hold(.writing)
            for _ in 0..<3 { app.automations.runNow(automation.id) }
            try await place.until { engines.count("asked other") == 1 }
            let id = center.run(try chain(writer, try place.addPainter("drawer")), with: .init(text: "a lighthouse"))
            try await place.until { center.working?.stage == "Waiting: an automation is running" }
            engines.release(.writing)
            #expect(try await place.finished(id).status == .finished)
            // It had its turn after the automation that was running, before the two in the queue.
            let asked = engines.log.filter { $0.hasPrefix("asked") }
            #expect(asked.prefix(2) == ["asked other", "asked writer"], "\(engines.log)")
            try await place.until { app.automations.queued(for: automation.id) == 0 && !app.automations.isBusy(automation.id) }
            #expect(engines.count("asked other") == 3 && app.automations.runs(for: automation.id).allSatisfy { $0.status == .finished } && isAllGivenBack)
        }

        @Test(arguments: [StandInEngines.Stage.loading, .writing, .drawing]) func stoppingFreesTheEngine(at stage: StandInEngines.Stage) async throws {
            let workflow = try chain(try place.addWriter("writer"), try place.addPainter("drawer"))
            engines.hold(stage)
            let id = center.run(workflow, with: .init(text: "a lighthouse"))
            try await place.until {
                switch stage {
                case .loading: return engines.count("start writer") == 1
                case .writing: return !center.draft.isEmpty
                case .drawing: return engines.count("drawing drawer") == 1
                case .ending: return true
                }
            }
            center.stop()
            let run = try await place.finished(id)
            #expect(run.status == .stopped && run.steps.compactMap(\.problem).isEmpty && isAllGivenBack && center.draft.isEmpty)
            if stage == .drawing { try await place.until { engines.count("called-off drawer") == 1 } }
            engines.release(stage)
            #expect(try await place.finished(center.redo(run.id, from: workflow.steps[0].id)).status == .finished && isAllGivenBack)
        }

        @Test func stoppingWhileWaitingEndsTheWait() async throws {
            let chat = try place.addWriter("chat", share: 0.6), writer = try place.addWriter("writer", share: 0.6)
            app.settings.selectedModelPath = chat.id
            try await app.loadSelectedModel()
            app.generatingConversationID = UUID()
            let id = center.run(try chain(writer, try place.addPainter("drawer")), with: .init(text: "a lighthouse"))
            try await place.until { center.working?.stage.hasPrefix("Waiting") == true }
            center.stop()
            #expect(try await place.finished(id).status == .stopped && isAllGivenBack && app.engine.endpoint != nil)
        }

        @Test func aPictureStoppedInTheImagesWindowStopsTheRun() async throws {
            let workflow = try chain(try place.addWriter("writer"), try place.addPainter("drawer"))
            engines.hold(.drawing)
            let id = center.run(workflow, with: .init(text: "a lighthouse"))
            try await place.until { engines.count("drawing drawer") == 1 }
            #expect(app.images.shownJob?.workflowName == "Chain")
            app.images.cancel()
            let run = try await place.finished(id)
            #expect(run.status == .stopped && run.steps[1].problem == "Stopped in Images." && app.images.lastError == nil && isAllGivenBack)
        }

        @Test func troubleWithAnEngineIsSaidInWords() async throws {
            let writer = try place.addWriter("writer"), workflow = try chain(writer, try place.addPainter("drawer"))
            func problem() async throws -> String {
                let run = try await place.finished(center.run(workflow, with: .init(text: "a lighthouse")))
                #expect(run.status == .failed && isAllGivenBack)
                return run.steps[0].problem ?? ""
            }
            engines.setRequestSize(50_000_000)
            #expect(try await problem().hasPrefix("There is too much text here for writer to read at once."))
            engines.setRequestSize(nil)
            engines.cutAnswersOff(true)
            #expect(try await problem().hasPrefix("The model went on writing without coming to an end."))
            engines.cutAnswersOff(false)

            // The engine goes down in the middle of an answer.
            engines.hold(.writing)
            let id = center.run(workflow, with: .init(text: "a lighthouse"))
            try await place.until { !center.draft.isEmpty }
            kill(try #require(engines.processID(of: "writer")), SIGKILL)
            let run = try await place.finished(id)
            #expect(run.status == .failed && run.steps[0].problem?.hasPrefix("The engine stopped before the model had finished.") == true, "\(run.steps[0].problem ?? "")")
            engines.release(.writing)
            #expect(try await place.finished(center.redo(run.id, from: workflow.steps[0].id)).status == .finished)
        }

        @Test func aModelThatIsDeletedOnTheWayIsNamed() async throws {
            let writer = try place.addWriter("writer"), drawer = try place.addPainter("drawer")
            var workflow = try chain(writer, drawer)
            workflow.steps[1].modelName = drawer.name
            engines.hold(.writing)
            let id = center.run(workflow, with: .init(text: "a lighthouse"))
            try await place.until { !center.draft.isEmpty }
            try FileManager.default.removeItem(at: drawer.url)
            engines.release(.writing)
            let run = try await place.finished(id)
            #expect(run.status == .failed && run.steps.map(\.status) == [.done, .failed] && run.steps[1].problem == "drawer was deleted before this step was done.")
        }

        @Test func aLongTextIsGivenTheContextItNeeds() async throws {
            let writer = try place.addWriter("writer")
            var workflow = Workflow(name: "Long", kind: .other)
            workflow.append(.writeText)
            workflow.steps[0].modelPath = writer.id
            workflow = try place.add(workflow)
            engines.setAnswer("# Short\n\nIt is about birds.")
            let long = String(repeating: "The cardinal sings from the top of the oak. ", count: 1200)
            #expect(try await place.finished(center.run(workflow, with: .init(text: long))).status == .finished)
            // Enough for the text, and for an answer that is as long, as a translation is.
            #expect(app.automations.engine.contextSize > long.utf8.count / 2 && app.automations.engine.contextSize % 4096 == 0)
            let request = engines.lastRequest(.writing)
            #expect(request?["stream"] as? Bool == true && (request?["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool == false)
        }

        /// How many tokens there are in a text is a guess until the engine has counted them.
        @Test func aTextThatIsLongerThanItLooksGetsMoreRoom() async throws {
            let writer = try place.addWriter("writer"), workflow = try chain(writer, try place.addPainter("drawer"))
            engines.setRequestSize(20_000)
            #expect(try await place.finished(center.run(workflow, with: .init(text: "a lighthouse"))).status == .finished)
            // Once with the usual context, and once with what the text and the answer need.
            #expect(engines.count("asked writer") == 2 && engines.count("start writer") == 2 && isAllGivenBack, "\(engines.log)")
            #expect((20_000...30_000).contains(app.automations.engine.contextSize))

            // The model that is chatted with, too. It is not loaded twice.
            await app.automations.engine.stop()
            app.settings.selectedModelPath = writer.id
            try await app.loadSelectedModel()
            #expect(app.engine.contextSize < 20_000)
            #expect(try await place.finished(center.run(workflow, with: .init(text: "a lighthouse"))).status == .finished)
            #expect(engines.loadedTogether.allSatisfy { $0.count <= 2 } && app.engine.loadedModelPath == nil && isAllGivenBack, "\(engines.log)")
        }
    }
}

/// The app with nothing in it but what a test puts there, and a workflow center of the test's own.
@MainActor
final class WorkflowPlace {
    let app = AppState.shared
    let center: WorkflowCenter
    let engines: StandInEngines
    let trash: (URL) throws -> URL
    private let scratch: TemporaryFolder

    init() async throws {
        let scratch = try TemporaryFolder()
        self.scratch = scratch
        engines = try StandInEngines(in: scratch.url)
        let bin = scratch.url.appendingPathComponent("Trash")
        trash = { item in
            // Each file in a folder of its own, since two may have the same name.
            let place = bin.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: item, to: place.appendingPathComponent(item.lastPathComponent))
            return place.appendingPathComponent(item.lastPathComponent)
        }
        // What an earlier test left behind.
        for run in WorkflowStore.loadRuns() { try WorkflowStore.delete(run, trasher: trash) }
        for workflow in WorkflowStore.loadWorkflows().workflows { WorkflowStore.delete(workflow.id) }
        try? FileManager.default.removeItem(at: bin)
        for seat in AppState.Seat.allCases { await app.server(seat).stop() }
        for picture in app.images.pictures { app.images.delete(picture) }
        center = WorkflowCenter(trasher: trash)
        app.settings = AppSettings()
        app.settings.automationIdleMinutes = 0
        (app.installed, app.images.installed, app.images.addOns) = ([], [], [])
        (app.engineBinary, app.images.engineBinary) = (engines.binary, engines.binary)
        app.generatingConversationID = nil
        app.images.lastError = nil
    }

    /// The names of the files in the stand-in Trash.
    var trashed: [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: scratch.url.appendingPathComponent("Trash").path)) ?? [])
            .filter { $0.contains("/") }.map { ($0 as NSString).lastPathComponent }.sorted()
    }

    private func file(_ name: String) throws -> URL {
        let file = scratch.url.appendingPathComponent("\(name).gguf")
        try Data("model".utf8).write(to: file)
        return file
    }

    /// Puts a text model on the list. `share` is how much of the memory that this Mac can give to models it takes, about.
    @discardableResult
    func addWriter(_ name: String, share: Double = 0.1, tag: ModelTask? = .textGeneration) throws -> InstalledModel {
        let spec = ModelSpec(bytes: Int64(Double(app.hardware.modelBudgetBytes) * share))
        let model = InstalledModel(url: try file(name), name: name, source: "Test", architecture: "llama", spec: spec, isManaged: false, task: tag)
        app.installed.append(model)
        return model
    }

    @discardableResult
    func addPainter(_ name: String, share: Double = 0.1, family: ImageFamily = .sd1) throws -> InstalledImageModel {
        let spec = ImageModelSpec(bytes: Int64(Double(app.hardware.modelBudgetBytes) * share), family: family)
        let model = InstalledImageModel(url: try file(name), name: name, source: "Test", spec: spec, isManaged: false)
        app.images.installed.append(model)
        return model
    }

    /// Puts a model that makes clips on the list, with files of the right size standing in for the parts it shares. They take
    /// no room on disk. Call `removeParts` when the test is over, so that no other test finds them.
    @discardableResult
    func addFilmmaker(_ name: String, family: ImageFamily = .wan22, share: Double = 0.05) throws -> InstalledImageModel {
        for part in family.companions where !part.isOnDisk {
            try FileManager.default.createDirectory(at: part.folder, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: part.localURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: part.localURL)
            try handle.truncate(atOffset: UInt64(part.bytes))
            try handle.close()
        }
        return try addPainter(name, share: share, family: family)
    }

    func removeParts(of family: ImageFamily) {
        for part in family.companions {
            try? FileManager.default.removeItem(at: part.localURL)
            try? FileManager.default.removeItem(at: part.folder)
        }
    }

    /// Puts a clip in the gallery as if it had been made here.
    @discardableResult
    func addClip(_ prompt: String, seconds: Int = 2, family: ImageFamily = .wan22) async throws -> GeneratedImage {
        var request = ImageRequest(prompt: prompt, width: 832, height: 480, steps: 3, guidance: 1, seed: 1)
        request.setClip(seconds: seconds, family: family)
        let clip = GeneratedImage(request: request, modelName: "Test", modelPath: "/test.gguf", seconds: 51)
        try app.images.add(clip, png: Data(), clip: try await Clip.make(fromAVI: StandInEngines.avi))
        return clip
    }

    @discardableResult
    func addPicture(_ request: ImageRequest) throws -> GeneratedImage {
        let picture = GeneratedImage(request: request, modelName: "Test", modelPath: "/test.gguf", seconds: 1)
        try app.images.add(picture, png: StandInEngines.png)
        return picture
    }

    @discardableResult
    func addPicture(_ prompt: String) throws -> GeneratedImage {
        try addPicture(ImageRequest(prompt: prompt, width: 512, height: 512, steps: 4, guidance: 1, seed: 1))
    }

    /// Puts a workflow in the center as if it had been set up there. It gets an id of its own.
    func add(_ workflow: Workflow) throws -> Workflow {
        center.add(workflow.kind)
        let id = try #require(center.selectedID)
        center.update(id) { ($0.name, $0.question, $0.steps, $0.isBeingSetUp) = (workflow.name, workflow.question, workflow.steps, false) }
        return try #require(center.workflow(id))
    }

    func until(_ what: () -> Bool) async throws {
        for _ in 0..<1500 where !what() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(what(), "It did not come to that in time.")
    }

    /// Waits for a run to end, and gives it as it ended.
    func finished(_ id: UUID?) async throws -> WorkflowRun {
        let id = try #require(id)
        try await until { center.working == nil }
        return try #require(center.run(id))
    }
}
