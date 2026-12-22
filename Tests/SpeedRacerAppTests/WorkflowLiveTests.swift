import AppKit
import Foundation
import PDFKit
import Testing
@testable import SpeedRacer
import SpeedRacerCore

/// Workflows with real engines and models, from a few typed words to pictures and a PDF.
///
/// Runs only when asked, in a data folder that holds both engines, a text model and an image model that can change pictures:
/// `SPEEDRACER_HOME=/that/folder SPEEDRACER_WORKFLOWS=1 scripts/test.sh --filter WorkflowLive`. What they make is left there to be looked at.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil
    && ProcessInfo.processInfo.environment["SPEEDRACER_WORKFLOWS"] != nil), .serialized)
struct WorkflowLiveTests {
    private let state = AppState.shared
    private var center: WorkflowCenter { state.workflows }

    /// Runs a workflow to its end, and gives the run with every stage it went through.
    private func run(_ id: UUID, with input: WorkflowCenter.Input) async throws -> (run: WorkflowRun, stages: [String]) {
        let workflow = try #require(center.workflow(id))
        #expect(center.problems(with: workflow).isEmpty, "\(center.problems(with: workflow).map(\.text))")
        center.inputs[id] = input
        #expect(center.missingInput(for: workflow) == nil)
        let runID = try #require(center.run(workflow, with: input))
        var stages: [String] = [], heldAtMost: Int64 = 0
        let deadline = Date().addingTimeInterval(900)
        while let working = center.working, Date() < deadline {
            if stages.last != working.stage { stages.append(working.stage) }
            heldAtMost = max(heldAtMost, AppState.Seat.allCases.reduce(0) { $0 + state.heldBytes($1) })
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(center.working == nil && heldAtMost <= state.hardware.modelBudgetBytes)
        let run = try #require(center.run(runID))
        for step in run.steps { print("LIVE \(step.title): \(step.status.rawValue) in \(Int(step.seconds ?? 0)) s \(step.text ?? step.prompt ?? step.documentName ?? "") \(step.problem ?? step.note ?? "")") }
        print("LIVE stages: \(stages)")
        // The engines are programs of their own, and would outlive the tests.
        for seat in AppState.Seat.allCases { await state.server(seat).stop() }
        return (run, stages)
    }

    private func picture(_ result: WorkflowStepResult) throws -> (picture: GeneratedImage, image: NSBitmapImageRep) {
        let picture = try #require(state.images.pictures.first { $0.id == result.pictureID })
        let png = try Data(contentsOf: picture.fileURL)
        return (picture, try #require(NSBitmapImageRep(data: png)))
    }

    /// A text model writes the prompt, an image model draws it, and another one changes that picture.
    @Test func aPromptAPictureAndAChange() async throws {
        center.add(.images)
        let id = try #require(center.selectedID)
        center.addStep(.makePicture, to: id)
        center.addStep(.changePicture, to: id)
        let steps = try #require(center.selected?.steps)
        let changer = try #require(state.images.modelsThatKeep.first { !$0.spec.family.needsStartingPicture })
        // The same one does both when there is no other.
        let drawer = state.images.installed.first { $0.isReady && $0.id != changer.id && !$0.spec.family.needsStartingPicture } ?? changer
        center.choose(drawer, for: steps[1].id)
        center.choose(changer, for: steps[2].id)
        center.updateStep(steps[2].id) { $0.instruction = "Make it a snowy winter night, with the lamp in the tower lit. Keep everything else the same." }
        center.finishSetup(of: id)

        let (run, _) = try await run(id, with: .init(text: "a small red lighthouse on a rocky shore"))
        #expect(run.status == .finished)
        let prompt = try #require(run.steps[0].text)
        #expect((15...200).contains(prompt.split(separator: " ").count) && prompt.localizedCaseInsensitiveContains("lighthouse") && !prompt.contains("\n") && !prompt.hasPrefix("\""))
        let (made, first) = try picture(run.steps[1]), (changed, second) = try picture(run.steps[2])
        #expect(run.steps[1].modelName == drawer.name && run.steps[2].modelName == changer.name)
        #expect(made.request.prompt == prompt && changed.request.basis?.pictureID == made.id && changed.request.basis?.use == .keep)
        #expect(first.pixelsWide == second.pixelsWide && first.pixelsHigh == second.pixelsHigh && first.pixelsWide >= 512)
        #expect(state.automations.engineUser == nil && state.chatEngineLoans.isEmpty && state.images.job == nil)
    }

    /// A text with a picture in it, printed in the app's own look and then on a page that the text model designs.
    @Test func aTextAPictureAndAPDF() async throws {
        center.add(.other)
        let id = try #require(center.selectedID)
        for kind in [WorkflowStep.Kind.writePrompt, .makePicture, .createPDF, .createPDF] { center.addStep(kind, to: id) }
        let steps = try #require(center.selected?.steps)
        #expect(steps.map(\.kind) == [.writeText, .writePrompt, .makePicture, .createPDF, .createPDF])
        #expect(steps[1].texts == [.step(steps[0].id)] && steps[3].texts == [.step(steps[0].id)] && steps[3].pictures == [.step(steps[2].id)])
        center.choose(try #require(state.images.modelsThatKeep.first { !$0.spec.family.needsStartingPicture }), for: steps[2].id)
        center.updateStep(steps[0].id) { $0.instruction = "Write a one-page guide for visitors, with a title, two short sections and a small table of opening hours. Say that the hours are an example." }
        center.updateStep(steps[1].id) { $0.instruction = "Write a prompt for one picture that suits this guide." }
        center.updateStep(steps[2].id) { $0.picture.shape = .wide }
        center.setDesigned(true, for: steps[4].id)
        center.updateStep(steps[4].id) { $0.instruction = "Give it a calm look, with the title in dark blue." }
        center.finishSetup(of: id)

        let (run, stages) = try await run(id, with: .init(text: "a lighthouse museum in a small harbor town"))
        #expect(run.status == .finished && stages.contains("Making the PDF"))
        let text = try #require(run.steps[0].text), title = try #require(WorkflowText.title(ofMarkdown: text))
        for step in run.steps.suffix(2) {
            let name = try #require(step.documentName)
            let document = try #require(PDFDocument(url: WorkflowStore.documentURL(name, ofRun: run.id)))
            #expect(document.pageCount == step.pageCount && document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == title)
            #expect(document.string?.localizedCaseInsensitiveContains("lighthouse") == true)
        }
        #expect(Set(run.documentNames).count == 2)
    }
}
