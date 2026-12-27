import Foundation
import Testing
@testable import SpeedRacerCore

/// A workflow with steps of these kinds, each added at the end as the setup does it.
private func workflow(_ kinds: WorkflowStep.Kind..., kind: Workflow.Kind = .other) -> Workflow {
    var workflow = Workflow(kind: kind)
    kinds.forEach { workflow.append($0) }
    return workflow
}

/// Numbers that look random and are the same every time.
private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}

@Suite struct WorkflowSetupTests {
    @Test func eachNewStepWorksFromWhatComesBeforeIt() {
        // The user's own example: a prompt, a picture made from it, and that picture changed.
        let images = workflow(.writePrompt, .makePicture, .changePicture, kind: .images)
        let ids = images.steps.map(\.id)
        #expect(images.steps[0].texts == [.start] && images.steps[0].pictures.isEmpty)
        #expect(images.steps[1].texts == [.step(ids[0])])
        // The prompt the picture was drawn from says nothing about how to change it.
        #expect(images.steps[2].pictures == [.step(ids[1])] && images.steps[2].texts.isEmpty)
        #expect(images.needsText && !images.needsPicture)
        #expect(images.reader(ofPromptFrom: ids[0])?.id == ids[1])

        // A prompt written after the picture is about changing it.
        let twoPrompts = workflow(.writePrompt, .makePicture, .writePrompt, .changePicture, kind: .images)
        #expect(twoPrompts.steps[3].texts == [.step(twoPrompts.steps[2].id)] && twoPrompts.steps[3].pictures == [.step(twoPrompts.steps[1].id)])
        #expect(twoPrompts.reader(ofPromptFrom: twoPrompts.steps[2].id)?.id == twoPrompts.steps[3].id)
    }

    @Test func aWorkflowCanStartWithAPictureOrWithNothingTyped() {
        let change = workflow(.changePicture, kind: .images)
        #expect(change.steps[0].pictures == [.startPicture] && change.needsPicture && !change.needsText)
        let make = workflow(.makePicture, kind: .images)
        #expect(make.steps[0].texts == [.start] && make.needsText && !make.needsPicture)
    }

    @Test func aPDFTakesTheTextAndTheLastPictureButNotAPrompt() {
        let plain = workflow(.writeText, .createPDF)
        #expect(plain.steps[1].texts == [.step(plain.steps[0].id)] && plain.steps[1].pictures.isEmpty)
        let illustrated = workflow(.writeText, .writePrompt, .makePicture, .createPDF)
        #expect(illustrated.steps[3].texts == [.step(illustrated.steps[0].id)] && illustrated.steps[3].pictures == [.step(illustrated.steps[2].id)])
        // Without a text there is the picture, and with neither there is what was typed.
        let picture = workflow(.writePrompt, .makePicture, .createPDF)
        #expect(picture.steps[2].texts.isEmpty && picture.steps[2].pictures == [.step(picture.steps[1].id)])
        #expect(workflow(.createPDF).steps[0].texts == [.start])
    }

    @Test func theNextStepIsSuggestedInTheUsualOrder() {
        var images = Workflow(kind: .images), kinds: [WorkflowStep.Kind] = []
        for _ in 0..<4 { kinds.append(images.append(images.suggestedNextKind).kind) }
        #expect(kinds == [.writePrompt, .makePicture, .changePicture, .changePicture])
        var other = Workflow(kind: .other)
        kinds = []
        for _ in 0..<3 { kinds.append(other.append(other.suggestedNextKind).kind) }
        #expect(kinds == [.writeText, .createPDF, .writeText])
        // Whatever is suggested is offered.
        #expect(Workflow.Kind.allCases.allSatisfy { $0.stepKinds.contains(Workflow(kind: $0).suggestedNextKind) })
    }

    @Test func aStepThatDoesSomethingElseStartsAfreshInItsPlace() {
        var workflow = workflow(.writePrompt, .makePicture, .changePicture, kind: .images)
        let ids = workflow.steps.map(\.id)
        workflow.steps[1].modelPath = "/models/painter.gguf"
        workflow.steps[1].instruction = "in watercolor"
        workflow.steps[1].picture.steps = 9
        workflow.setKind(.changePicture, ofStepAt: 1)
        #expect(workflow.steps.map(\.id) == ids && workflow.steps[1].kind == .changePicture)
        #expect(workflow.steps[1].modelPath == nil && workflow.steps[1].instruction.isEmpty && workflow.steps[1].picture.steps == nil)
        // There is no picture before it now, so it starts from one that is chosen. The prompt before it is about the change.
        #expect(workflow.steps[1].pictures == [.startPicture] && workflow.steps[1].texts == [.step(ids[0])] && workflow.needsPicture)
        // Choosing what it does already changes nothing.
        workflow.steps[1].instruction = "keep me"
        workflow.setKind(.changePicture, ofStepAt: 1)
        #expect(workflow.steps[1].instruction == "keep me")
    }

    @Test func aStepWhoseSourceIsGoneGetsTheUsualOne() {
        var workflow = workflow(.writeText, .writeText, .createPDF)
        let ids = workflow.steps.map(\.id)
        #expect(workflow.steps[2].texts == [.step(ids[1])])
        workflow.removeStep(ids[1])
        #expect(workflow.steps.map(\.id) == [ids[0], ids[2]] && workflow.steps[1].texts == [.step(ids[0])])
        // What is still there is kept, and nothing is added beside it.
        var pair = self.pair()
        let kept = pair.steps[0].id
        pair.removeStep(pair.steps[1].id)
        #expect(pair.steps[1].texts == [.step(kept)])
        // One that was given nothing on purpose is left with nothing.
        var alone = Workflow(kind: .images, steps: [WorkflowStep(kind: .makePicture, instruction: "A lighthouse at dusk"), WorkflowStep(kind: .writePrompt, texts: [.start])])
        alone.moveStep(alone.steps[0].id, by: 1)
        #expect(alone.steps[1].texts.isEmpty && alone.steps[1].instruction == "A lighthouse at dusk")
    }

    @Test func stepsThatTradePlacesAreJoinedUpAnew() {
        // Two changes, one after the other. The second is still made to what the first one made.
        var edits = workflow(.makePicture, .changePicture, .changePicture, kind: .images)
        let ids = edits.steps.map(\.id), before = edits
        edits.moveStep(ids[2], by: -1)
        #expect(edits.steps.map(\.id) == [ids[0], ids[2], ids[1]])
        #expect(edits.steps[1].pictures == [.step(ids[0])] && edits.steps[2].pictures == [.step(ids[2])])
        edits.moveStep(ids[2], by: 1)
        #expect(edits == before)

        // A prompt that is put in front of a picture is what the picture is drawn from.
        var late = workflow(.makePicture, .writePrompt, kind: .images)
        let (picture, prompt) = (late.steps[0].id, late.steps[1].id)
        late.moveStep(prompt, by: -1)
        #expect(late.steps[0].texts == [.start] && late.steps[1].id == picture && late.steps[1].texts == [.step(prompt)])
        // There and back changes nothing, by moving or by choosing another kind.
        var chain = workflow(.writePrompt, .makePicture, .changePicture, kind: .images)
        let whole = chain
        chain.moveStep(chain.steps[2].id, by: -1)
        #expect(chain.steps[1].pictures == [.startPicture] && chain.steps[1].texts == [.step(chain.steps[0].id)])
        chain.moveStep(chain.steps[1].id, by: 1)
        #expect(chain == whole && !chain.needsPicture)
        chain.setKind(.makePicture, ofStepAt: 0)
        chain.setKind(.writePrompt, ofStepAt: 0)
        #expect(chain == whole)
    }

    @Test func whatAStepWasGivenOnPurposeIsKeptWhenStepsMove() {
        // The last change is made to the first picture and not to the one before it.
        var workflow = workflow(.makePicture, .changePicture, .changePicture, .writeText)
        let ids = workflow.steps.map(\.id)
        workflow.steps[2].pictures = [.step(ids[0])]
        workflow.moveStep(ids[3], by: -1)
        #expect(workflow.steps[3].id == ids[2] && workflow.steps[3].pictures == [.step(ids[0])] && workflow.steps[3].texts.isEmpty)
        workflow.removeStep(ids[1])
        #expect(workflow.steps.last?.pictures == [.step(ids[0])])
    }

    @Test func aPDFHasItsTextsInTheOrderTheyAreWritten() {
        var workflow = workflow(.writeText, .writeText, .createPDF)
        let ids = workflow.steps.map(\.id)
        (workflow.steps[1].texts, workflow.steps[2].texts) = ([.start], [.step(ids[0]), .step(ids[1])])
        workflow.moveStep(ids[1], by: -1)
        #expect(workflow.steps.map(\.id) == [ids[1], ids[0], ids[2]] && workflow.steps[2].texts == [.step(ids[1]), .step(ids[0])])
    }

    @Test func onlyAStepWithAModelAsksForWords() {
        var workflow = workflow(.writeText, .createPDF)
        for index in workflow.steps.indices { workflow.steps[index].asksEachTime = true }
        // SpeedRacer's own look has no use for a description of the page.
        #expect(workflow.askingSteps.map(\.kind) == [.writeText])
        workflow.steps[1].modelPath = "/models/writer.gguf"
        #expect(workflow.askingSteps.map(\.kind) == [.writeText, .createPDF])
    }

    @Test func anImagesWorkflowIsMeantToEndInAPicture() {
        #expect(workflow(.writePrompt, kind: .images).lacksPicture && Workflow(kind: .images).lacksPicture)
        #expect(!workflow(.writePrompt, .makePicture, kind: .images).lacksPicture && !workflow(.changePicture, kind: .images).lacksPicture)
        #expect(!workflow(.writePrompt).lacksPicture && !workflow(.writeText).lacksPicture)
    }

    private func pair() -> Workflow {
        var workflow = workflow(.writeText, .writeText, .writeText)
        workflow.steps[2].texts = [.step(workflow.steps[0].id), .step(workflow.steps[1].id)]
        return workflow
    }

    /// Whatever is added, moved, changed and removed, no step is ever left working from one that comes later or is gone,
    /// or from the wrong sort of thing.
    @Test func noStepEverWorksFromALaterOne() {
        for seed in 1...300 {
            var dice = Dice(state: UInt64(seed)), workflow = Workflow(kind: .other)
            for move in 0..<25 {
                let any = workflow.steps.randomElement(using: &dice)?.id, kind = WorkflowStep.Kind.allCases.randomElement(using: &dice)!
                switch Int.random(in: 0..<6, using: &dice) {
                case 0, 1: workflow.append(kind)
                case 2: if let any { workflow.moveStep(any, by: Bool.random(using: &dice) ? 1 : -1) }
                case 3: if let any { workflow.removeStep(any) }
                case 4: if let any, let index = workflow.index(of: any) { workflow.setKind(kind, ofStepAt: index) }
                default:
                    if let any, let index = workflow.index(of: any) {
                        workflow.steps[index].texts = workflow.textSources(before: index).filter { _ in Bool.random(using: &dice) }
                        workflow.steps[index].pictures = workflow.pictureSources(before: index).filter { _ in Bool.random(using: &dice) }
                    }
                }
                for (index, step) in workflow.steps.enumerated() {
                    let earlier = workflow.steps.prefix(index)
                    func made(_ source: WorkflowSource) -> WorkflowStep.Kind.Output? {
                        guard case .step(let id) = source else { return nil }
                        return earlier.first { $0.id == id }?.kind.output ?? .document
                    }
                    let isSound = step.texts.allSatisfy { $0 == .start || made($0) == .text } && step.pictures.allSatisfy { $0 == .startPicture || made($0) == .picture }
                    #expect(isSound && Set(step.texts).count == step.texts.count, "seed \(seed), move \(move), step \(index)")
                    // Files are taken from an earlier step that makes the right sort, or from none.
                    if step.files.origin == .step {
                        let from = earlier.first { $0.id == step.files.stepID }
                        #expect(step.kind == .combineFiles ? from?.kind.output == .folder : step.kind == .summarizePDF && from?.kind.output == .document, "seed \(seed), move \(move), step \(index)")
                    } else {
                        #expect(step.files.stepID == nil, "seed \(seed), move \(move), step \(index)")
                    }
                }
            }
        }
    }

    @Test func whatIsMissingFromAStepIsSaid() {
        func problems(_ step: WorkflowStep) -> [String] { Workflow(kind: .other, steps: [step]).problems(ofStepAt: 0) }
        #expect(problems(WorkflowStep(kind: .writeText, instruction: " \n")).count == 1)
        #expect(problems(WorkflowStep(kind: .writeText, instruction: "", texts: [.start])).isEmpty)
        #expect(problems(WorkflowStep(kind: .writeText, instruction: "", asksEachTime: true)).isEmpty)
        #expect(problems(WorkflowStep(kind: .makePicture)).count == 1)
        #expect(problems(WorkflowStep(kind: .makePicture, instruction: "A lighthouse")).isEmpty)
        // A change needs both a picture and what to do with it.
        #expect(problems(WorkflowStep(kind: .changePicture)).count == 2)
        #expect(problems(WorkflowStep(kind: .changePicture, instruction: "Make it night", pictures: [.startPicture])).isEmpty)
        #expect(problems(WorkflowStep(kind: .createPDF)).count == 1 && problems(WorkflowStep(kind: .createPDF, pictures: [.startPicture])).isEmpty)
        #expect(Workflow(kind: .other).problems(ofStepAt: 3).isEmpty)
        // A step as it is first added is only short of what the user has to say.
        #expect(workflow(.writePrompt, .makePicture, .changePicture, kind: .images).problems(ofStepAt: 2) == ["Say what to change, or have it asked each time."])
        for kinds in [[WorkflowStep.Kind.writeText, .createPDF], [.writePrompt, .makePicture]] {
            var added = Workflow(kind: .other)
            kinds.forEach { added.append($0) }
            #expect(added.steps.indices.allSatisfy { added.problems(ofStepAt: $0).isEmpty })
        }
    }

    @Test func namesAreMadeOfWhatTheStepsDo() {
        #expect(workflow(.writePrompt, .makePicture, .changePicture, kind: .images).suggestedName == "Prompt, Picture and Edit")
        #expect(workflow(.writePrompt, .makePicture, kind: .images).suggestedName == "Prompt and Picture")
        #expect(workflow(.makePicture, .changePicture, kind: .images).suggestedName == "Picture and Edit")
        #expect(workflow(.writePrompt, .changePicture, kind: .images).suggestedName == "Picture Edit")
        #expect(workflow(.makePicture, kind: .images).suggestedName == "Picture")
        #expect(workflow(.writeText, .createPDF).suggestedName == "Written PDF")
        #expect(workflow(.writeText, .makePicture, .createPDF).suggestedName == "Illustrated PDF")
        #expect(workflow(.writeText).suggestedName == "Writing")
        #expect(Workflow(name: "  ", kind: .images).title == "Untitled Workflow" && Workflow(kind: .images, isBeingSetUp: true).title == "New Workflow")
        #expect(WorkflowStep(kind: .writePrompt).title == "Write a Prompt" && WorkflowStep(kind: .writePrompt, name: " Mood ").title == "Mood")
    }
}

@Suite struct WorkflowFileTests {
    @Test func aWorkflowIsReadBackAsItWasWritten() throws {
        var workflow = workflow(.writeText, .writePrompt, .makePicture, .changePicture, .createPDF)
        workflow.name = "Field Notes"
        workflow.question = "Which bird?"
        workflow.steps[2].picture = WorkflowPictureOptions(shape: .wide, steps: 6, guidance: 2.5, negativePrompt: "text", seed: 7,
                                                           addOns: [ImageAddOnUse(path: "/add-ons/ink.safetensors", name: "Ink", strength: 0.6)], use: .redraw, change: 0.3)
        workflow.steps[4].document = WorkflowDocumentOptions(look: .classic, paper: .a4, numbersPages: false)
        workflow.steps[4].modelPath = "/models/writer.gguf"
        workflow.steps[4].thinksFirst = true
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        (encoder.dateEncodingStrategy, decoder.dateDecodingStrategy) = (.iso8601, .iso8601)
        workflow.createdAt = Date(timeIntervalSince1970: 1_798_000_000)
        #expect(try decoder.decode(Workflow.self, from: encoder.encode(workflow)) == workflow)
    }

    @Test func aFileThatSaysLessIsFilledInAndOneThatSaysSomethingUnknownIsTurnedDown() throws {
        let id = "6F9619FF-8B86-D011-B42D-00C04FC964FF", step = "7F9619FF-8B86-D011-B42D-00C04FC964FF"
        let short = #"{"id": "\#(id)", "kind": "images", "steps": [{"id": "\#(step)", "kind": "makePicture", "texts": ["start"]}]}"#
        let workflow = try JSONDecoder().decode(Workflow.self, from: Data(short.utf8))
        #expect(workflow.question == Workflow.Kind.images.usualQuestion && !workflow.isBeingSetUp && workflow.steps[0].texts == [.start])
        #expect(workflow.steps[0].picture == WorkflowPictureOptions() && workflow.steps[0].document == WorkflowDocumentOptions() && workflow.steps[0].instruction.isEmpty)

        for (from, to) in [("makePicture", "makeMusic"), (#"["start"]"#, #"["somewhere"]"#), (#"["start"]"#, #"["step:12"]"#), (#""images""#, #""movies""#)] {
            #expect(throws: DecodingError.self, "\(to)") { try JSONDecoder().decode(Workflow.self, from: Data(short.replacingOccurrences(of: from, with: to).utf8)) }
        }
        let sources: [WorkflowSource] = [.start, .startPicture, .step(try #require(UUID(uuidString: id)))]
        #expect(String(decoding: try JSONEncoder().encode(sources), as: UTF8.self) == #"["start","startPicture","step:\#(id)"]"#)
    }
}

@Suite struct WorkflowPictureTests {
    private func model(_ family: ImageFamily) -> InstalledImageModel {
        InstalledImageModel(url: URL(fileURLWithPath: "/models/\(family.rawValue).gguf"), name: family.label, source: "Test", spec: ImageModelSpec(bytes: 4_000_000_000, family: family), isManaged: true)
    }

    private func picture(_ width: Int, _ height: Int) -> GeneratedImage {
        GeneratedImage(request: ImageRequest(prompt: "A lighthouse", width: width, height: height, steps: 4, guidance: 1, seed: 1), modelName: "m", modelPath: "/m", seconds: 1)
    }

    @Test func aModelHasToBeAbleToDoTheStep() {
        let make = WorkflowStep(kind: .makePicture)
        var change = WorkflowStep(kind: .changePicture)
        #expect(make.suits(.zImage) && make.suits(.flux2Klein4B) && !make.suits(.qwenImageEdit))
        #expect(change.suits(.flux2Klein4B) && change.suits(.qwenImageEdit) && !change.suits(.zImage) && !change.suits(.sdxl))
        change.picture.use = .redraw
        #expect(change.suits(.zImage) && change.suits(.sdxl) && !change.suits(.qwenImageEdit))
        #expect(!WorkflowStep(kind: .writeText).suits(.zImage) && WorkflowStep(kind: .createPDF).purpose == nil)
        // Every way of changing a picture has a family that can do it, and every family that makes pictures can do something.
        for family in ImageFamily.allCases {
            #expect((make.suits(family) || WorkflowStep(kind: .changePicture).suits(family)) == !family.makesVideo, "\(family)")
        }
    }

    @Test func aPictureStepUsesItsOwnSettings() {
        var step = WorkflowStep(kind: .makePicture)
        let drawer = model(.sdxl)
        let plain = step.pictureRequest(prompt: "A lighthouse", for: drawer)
        #expect(plain.prompt == "A lighthouse" && plain.basis == nil && plain.addOns.isEmpty && plain.width == plain.height)
        #expect(plain.steps == drawer.recipe.steps && plain.guidance == drawer.recipe.guidance && plain.negativePrompt.isEmpty)

        let ink = ImageAddOnUse(path: "/add-ons/ink.safetensors", name: "Ink", strength: 0.6)
        step.picture = WorkflowPictureOptions(shape: .tall, steps: 12, guidance: 3, negativePrompt: "text", seed: 5)
        let set = step.pictureRequest(prompt: "A lighthouse", for: drawer, addOns: [ink])
        #expect(set.steps == 12 && set.guidance == 3 && set.negativePrompt == "text" && set.seed == 5 && set.height > set.width && set.addOns == [ink])
        // A model whose guidance is fixed keeps its own.
        #expect(step.pictureRequest(prompt: "A lighthouse", for: model(.zImage)).guidance == model(.zImage).recipe.guidance)
    }

    @Test func aChangedPictureKeepsItsShapeUnlessItIsShownToTheModelAndToldOtherwise() {
        let wide = picture(1216, 832)
        var step = WorkflowStep(kind: .changePicture, instruction: "Make it night")
        let kept = step.pictureRequest(prompt: "Make it night", for: model(.flux2Klein4B), source: wide)
        #expect(kept.basis?.pictureID == wide.id && kept.basis?.use == .keep && kept.width > kept.height)
        #expect(step.keepsPicture(with: .flux2Klein4B) && step.keepsPicture(with: nil))
        step.picture.shape = .tall
        let tall = step.pictureRequest(prompt: "Make it night", for: model(.flux2Klein4B), source: wide)
        #expect(tall.height > tall.width && tall.basis?.use == .keep)

        // One that is drawn over has to have the same proportions, whatever the step says.
        step.picture.use = .redraw
        step.picture.change = 0.25
        let over = step.pictureRequest(prompt: "Make it night", for: model(.sdxl), source: wide)
        #expect(over.basis?.use == .redraw && over.basis?.change == 0.25 && over.width > over.height && !step.keepsPicture(with: .sdxl))
        // A model that only draws cannot be shown a picture, so it draws over it.
        step.picture.use = .keep
        #expect(!step.keepsPicture(with: .sdxl) && !WorkflowStep(kind: .makePicture).keepsPicture(with: .flux2Klein4B))
    }

    @Test func thePromptIsWrittenForTheModelThatReadsIt() {
        var workflow = workflow(.writePrompt, .makePicture, .writePrompt, .changePicture, kind: .images)
        let (first, second) = (workflow.steps[0].id, workflow.steps[2].id)
        func reader(_ id: UUID, _ family: ImageFamily?) -> WorkflowPrompts.Reader { WorkflowPrompts.reader(ofPromptFrom: id, in: workflow) { _ in family } }
        #expect(reader(first, .sdxl) == .drawing(.sdxl) && reader(second, .flux2Klein4B) == .changing(.flux2Klein4B))
        #expect(reader(second, .sdxl) == .drawingOver(.sdxl))
        workflow.steps[3].picture.use = .redraw
        #expect(reader(second, .flux2Klein4B) == .drawingOver(.flux2Klein4B))
        // One that no picture step uses is written as for drawing.
        workflow.steps[1].texts = [.start]
        #expect(reader(first, .sdxl) == .drawing(nil))
    }
}

@Suite struct WorkflowRunTests {
    /// A finished run of a workflow, in which every step has something to show.
    private func finishedRun(of workflow: Workflow) -> WorkflowRun {
        WorkflowRun(workflowID: workflow.id, text: "a lighthouse", answers: ["x": WorkflowAnswer("y", to: workflow.steps[0])], steps: workflow.steps.map { step in
            var result = WorkflowStepResult(step: step, status: .done)
            switch step.kind.output {
            case .text: result.text = "Text of \(step.title)"
            case .picture: result.pictureID = UUID()
            case .document: result.documentName = "A.pdf"
            case .folder: result.folderPath = "/tmp/test data"
            case .file: result.documentName = "combined.csv"
            }
            result.seconds = 10
            return result
        }, status: .finished)
    }

    @Test func doingAStepAgainKeepsWhatCameBeforeIt() throws {
        var workflow = workflow(.writePrompt, .makePicture, .changePicture, kind: .images)
        let run = finishedRun(of: workflow), ids = workflow.steps.map(\.id)
        workflow.steps[2].instruction = "Make it night"
        let again = try #require(run.redone(from: ids[2], in: workflow))
        #expect(again.id != run.id && again.workflowID == workflow.id && again.status == .running && again.text == run.text && again.answers == run.answers)
        #expect(again.steps[0] == run.steps[0] && again.steps[1] == run.steps[1])
        #expect(again.steps[2].status == .waiting && again.steps[2].pictureID == nil && again.steps[2].instruction == "Make it night")
        #expect(run.redone(from: UUID(), in: workflow) == nil)
    }

    @Test func doingAStepAgainAlsoDoesWhatItWouldOtherwiseMiss() throws {
        var workflow = workflow(.writePrompt, .makePicture, .changePicture, .createPDF)
        var run = finishedRun(of: workflow)
        let ids = workflow.steps.map(\.id)
        // The picture it would work from has been deleted.
        let gone = try #require(run.redone(from: ids[3], in: workflow) { $0.id != ids[1] })
        #expect(gone.steps.map(\.status) == [.done, .waiting, .waiting, .waiting])
        // A step before it failed.
        run.steps[2].status = .failed
        #expect(try #require(run.redone(from: ids[3], in: workflow)).steps.map(\.status) == [.done, .done, .waiting, .waiting])
        // The two before it have traded places, so each was made from something else.
        run = finishedRun(of: workflow)
        var turned = workflow
        turned.moveStep(ids[2], by: -1)
        #expect(try #require(run.redone(from: ids[3], in: turned)).steps.map(\.status) == [.done, .waiting, .waiting, .waiting])
        // A step was added before it since, or does something else now.
        let added = workflow.append(.writeText)
        workflow.moveStep(added.id, by: -1)
        #expect(try #require(run.redone(from: ids[3], in: workflow)).steps.map(\.status) == [.done, .done, .done, .waiting, .waiting])
        workflow.setKind(.changePicture, ofStepAt: 1)
        #expect(try #require(run.redone(from: ids[3], in: workflow)).steps.map(\.status) == [.done, .waiting, .waiting, .waiting, .waiting])
    }

    @Test func aRunCutOffByQuittingSaysSo() {
        let workflow = workflow(.writePrompt, .makePicture, .changePicture, kind: .images)
        var run = finishedRun(of: workflow)
        run.status = .running
        run.steps[1].status = .running
        run.steps[2].status = .waiting
        run.markInterrupted()
        #expect(run.status == .stopped && run.steps.map(\.status) == [.done, .stopped, .waiting])
        #expect(run.steps[1].problem?.contains("quit") == true && run.steps[0].problem == nil)
        var finished = finishedRun(of: workflow)
        let before = finished
        finished.markInterrupted()
        #expect(finished == before)
    }

    @Test func aRunIsToldApartByItsWords() {
        var run = finishedRun(of: workflow(.writePrompt, .makePicture, kind: .images))
        #expect(run.caption == "a lighthouse")
        run.text = "  one\n\n two  "
        #expect(run.caption == "one two")
        run.text = String(repeating: "word ", count: 40)
        #expect(run.caption.count <= 61 && run.caption.hasSuffix("word…"))
        run.text = " "
        #expect(run.caption.hasPrefix("Turn the idea into"))
        run.steps = []
        #expect(run.caption == "Run")
    }

    @Test func theTimeIsOnlyGivenWhenEveryStepWasDone() {
        var run = finishedRun(of: workflow(.writePrompt, .makePicture, kind: .images))
        #expect(run.seconds == 20)
        run.steps[1].seconds = nil
        #expect(run.seconds == nil && WorkflowRun(workflowID: UUID()).seconds == nil)
    }

    @Test func aRunFileThatSaysLessIsFilledIn() throws {
        let id = "6F9619FF-8B86-D011-B42D-00C04FC964FF"
        let short = #"{"id": "\#(id)", "workflowID": "\#(id)", "date": 0, "steps": [{"id": "\#(id)", "kind": "writeText"}]}"#
        let run = try JSONDecoder().decode(WorkflowRun.self, from: Data(short.utf8))
        // What does not say how it ended did not finish.
        #expect(run.status == .stopped && run.steps[0].status == .stopped && run.steps[0].title == "Write Text" && run.text.isEmpty)
    }
}

/// Files of workflows and runs. Needs a scratch data folder.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil), .serialized)
struct WorkflowStoreTests {
    private func permissions(_ url: URL) -> Int? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber).map { $0.intValue & 0o777 }
    }

    @Test func eachWorkflowIsAFileOfItsOwnAndADamagedOneSpoilsNothing() throws {
        let older = Workflow(name: "Older", kind: .images, createdAt: Date(timeIntervalSince1970: 1000)), newer = Workflow(name: "Newer", kind: .other, createdAt: Date(timeIntervalSince1970: 2000))
        defer { [older, newer].forEach { WorkflowStore.delete($0.id) } }
        #expect(WorkflowStore.save(newer) && WorkflowStore.save(older))
        let before = WorkflowStore.loadWorkflows()
        #expect(before.workflows.filter { [older.id, newer.id].contains($0.id) }.map(\.name) == ["Older", "Newer"])
        #expect(permissions(WorkflowStore.folder.appendingPathComponent("\(older.id.uuidString).json")) == 0o600)

        let damaged = WorkflowStore.folder.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: damaged) }
        try Data(#"{"id": "not finis"#.utf8).write(to: damaged)
        let after = WorkflowStore.loadWorkflows()
        #expect(after.workflows == before.workflows && after.unreadable == before.unreadable + 1)
        #expect(FileManager.default.fileExists(atPath: damaged.path))

        WorkflowStore.delete(older.id)
        #expect(!WorkflowStore.loadWorkflows().workflows.contains { $0.id == older.id })
    }

    @Test func runsFromTheSameSecondKeepTheirOrder() {
        let second = Date(timeIntervalSince1970: 1_000_000), workflow = UUID()
        let runs = (0..<12).map { _ in WorkflowRun(workflowID: workflow, date: second, steps: [], status: .finished) }
        defer { runs.forEach { try? FileManager.default.removeItem(at: WorkflowStore.folder(ofRun: $0.id)) } }
        #expect(runs.allSatisfy { WorkflowStore.save($0) })
        // What is saved again, as every run is while it goes on, does not become newer for it.
        #expect(WorkflowStore.save(runs[3]) && WorkflowStore.loadRuns().filter { $0.workflowID == workflow }.map(\.id) == runs.reversed().map(\.id))
    }

    @Test func aRunGoesWithItsFolderAndItsPDFsGoToTheTrash() throws {
        let manager = FileManager.default
        let trash = manager.temporaryDirectory.appendingPathComponent("workflow-trash-\(UUID().uuidString)")
        try manager.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: trash) }
        let step = WorkflowStep(kind: .createPDF)
        var run = WorkflowRun(workflowID: UUID(), steps: [WorkflowStepResult(step: step, status: .done)], status: .finished)
        run.steps[0].documentName = WorkflowStore.freeDocumentName("Birds.pdf", ofRun: run.id)
        #expect(WorkflowStore.save(run) && run.documentNames == ["Birds.pdf"])
        #expect(permissions(WorkflowStore.folder(ofRun: run.id).appendingPathComponent("run.json")) == 0o600)
        let document = WorkflowStore.documentURL("Birds.pdf", ofRun: run.id)
        try Data("pdf".utf8).write(to: document)
        // A second PDF of the same name does not take the place of the first.
        #expect(WorkflowStore.freeDocumentName("Birds.pdf", ofRun: run.id) == "Birds 2.pdf")
        #expect(WorkflowStore.loadRuns().first { $0.id == run.id }?.steps == run.steps)

        // When a PDF cannot be moved, everything stays.
        #expect(throws: EngineError.self) { try WorkflowStore.delete(run) { _ in throw EngineError("The Trash is full.") } }
        #expect(manager.fileExists(atPath: document.path) && WorkflowStore.loadRuns().contains { $0.id == run.id })

        try WorkflowStore.delete(run) { file in
            let place = trash.appendingPathComponent(file.lastPathComponent)
            try manager.moveItem(at: file, to: place)
            return place
        }
        #expect(!manager.fileExists(atPath: WorkflowStore.folder(ofRun: run.id).path) && !WorkflowStore.loadRuns().contains { $0.id == run.id })
        #expect(manager.fileExists(atPath: trash.appendingPathComponent("Birds.pdf").path))
    }

    @Test func whateverElseIsInARunsFolderGoesToTheTrashToo() throws {
        let manager = FileManager.default
        var run = WorkflowRun(workflowID: UUID(), steps: [WorkflowStepResult(step: WorkflowStep(kind: .createPDF), status: .done)], status: .finished)
        run.steps[0].documentName = "Birds.pdf"
        #expect(WorkflowStore.save(run))
        // The PDF was given a better name in the Finder, and a copy with notes was saved beside it.
        for name in ["Birds of the marsh.pdf", "Birds, with my notes.pdf"] { try Data("pdf".utf8).write(to: WorkflowStore.documentURL(name, ofRun: run.id)) }
        var trashed: [String] = []
        try WorkflowStore.delete(run) { file in
            trashed.append(file.lastPathComponent)
            try manager.removeItem(at: file)
            return file
        }
        #expect(trashed.sorted() == ["Birds of the marsh.pdf", "Birds, with my notes.pdf"])
        #expect(!manager.fileExists(atPath: WorkflowStore.folder(ofRun: run.id).path))
    }
}
