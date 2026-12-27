import AppKit
import CoreText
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

/// The steps that work with files, with a real text model: a PDF is summarized, a long one in parts, and a model thinks up the values of a column.
///
/// Runs only when asked, in a data folder that holds the text engine and a text model:
/// `SPEEDRACER_HOME=/that/folder SPEEDRACER_WORKFLOW_FILES=1 scripts/test.sh --filter WorkflowFilesLive`.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil
    && ProcessInfo.processInfo.environment["SPEEDRACER_WORKFLOW_FILES"] != nil), .serialized)
struct WorkflowFilesLiveTests {
    private let state = AppState.shared
    private var center: WorkflowCenter { state.workflows }

    private func run(_ id: UUID, with input: WorkflowCenter.Input) async throws -> (run: WorkflowRun, stages: [String]) {
        let workflow = try #require(center.workflow(id))
        #expect(center.problems(with: workflow).isEmpty, "\(center.problems(with: workflow).map(\.text))")
        center.inputs[id] = input
        #expect(center.missingInput(for: workflow) == nil)
        let runID = try #require(center.run(workflow, with: input))
        var stages: [String] = []
        let deadline = Date().addingTimeInterval(1800)
        while let working = center.working, Date() < deadline {
            if stages.last != working.label { stages.append(working.label) }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(center.working == nil)
        let run = try #require(center.run(runID))
        for step in run.steps { print("LIVE \(step.title): \(step.status.rawValue) in \(Int(step.seconds ?? 0)) s, \(step.detail ?? "")\n\(step.text ?? "")\n\(step.problem ?? step.note ?? "")") }
        print("LIVE stages: \(stages)")
        for seat in AppState.Seat.allCases { await state.server(seat).stop() }
        return (run, stages)
    }

    private func makePDF(_ name: String, pages: [String], in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for page in pages {
            context.beginPDFPage(nil)
            let text = NSAttributedString(string: page, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 10, nil)])
            let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text), CFRange(location: 0, length: 0), CGPath(rect: box.insetBy(dx: 48, dy: 48), transform: nil), nil)
            CTFrameDraw(frame, context)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("speedracer-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A short PDF is read at once. A long one is read in parts, and what its last pages say still reaches the summary.
    @Test func aShortPDFAndALongOneAreSummarized() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        center.add(.other)
        let id = try #require(center.selectedID), first = try #require(center.selected?.steps[0].id)
        center.setKind(.summarizePDF, of: first)
        center.finishSetup(of: id)

        let short = try makePDF("Harbor Notice.pdf", pages: [
            "Notice from the harbor office of Port Alder.\n\nFrom the first of May, the fuel dock is open from six in the morning until eight at night, every day. The north slipway is closed for repairs until the end of June. Boats that need it should use the east slipway and book a time with the office.",
            "Mooring fees rise by four percent on the first of July. Holders of a yearly berth have to renew by the fifteenth of June, or the berth goes to the next name on the waiting list.",
        ], in: folder)
        let (quick, quickStages) = try await run(id, with: .init(places: [first.uuidString: short.path]))
        let brief = try #require(quick.steps[0].text)
        #expect(quick.status == .finished && quick.steps[0].detail == "Harbor Notice.pdf, 2 pages" && !quickStages.contains { $0.contains("Part") })
        #expect(brief.localizedCaseInsensitiveContains("slipway") && brief.localizedCaseInsensitiveContains("June") && brief.count < 2500)

        // A log of forty days, a page each, with what matters most on its last pages.
        let ships = ["Marten", "Solveig", "Kestrel", "Odalys", "Brightwater", "Tamsin", "Halcyon", "Wren", "Corvina", "Ivel"]
        let cargo = ["grain", "timber", "salt", "machine parts", "fertilizer", "cement", "paper", "apples", "wool", "scrap steel"]
        let pages = (1...40).map { day -> String in
            var lines = ["Port Alder harbor log, day \(day) of the spring season."]
            for entry in 0..<22 {
                let ship = ships[(day * 3 + entry * 7) % ships.count], load = cargo[(day + entry * 3) % cargo.count]
                let tonnes = 400 + (day * 37 + entry * 113) % 2600, berth = 1 + (day + entry) % 6, hour = 5 + (entry * 2 + day) % 16
                lines.append("At \(hour):\(entry % 2 == 0 ? "10" : "40") the \(ship) tied up at berth \(berth) with \(tonnes) tonnes of \(load); the pilot reported a calm passage and unloading took \(2 + (day + entry) % 5) hours.")
            }
            if day == 38 { lines.append("Important: the survey of the north channel found that it has silted up to a depth of only four metres, so ships that draw more must now wait for high tide.") }
            if day == 40 { lines.append("Decision needed: the harbor board asks the town council to approve 3.1 million for dredging the north channel before the autumn storms.") }
            return lines.joined(separator: " ")
        }
        let long = try makePDF("Harbor Log.pdf", pages: pages, in: folder)
        let (slow, slowStages) = try await run(id, with: .init(places: [first.uuidString: long.path]))
        let summary = try #require(slow.steps[0].text)
        #expect(slow.status == .finished && slow.steps[0].detail == "Harbor Log.pdf, 40 pages", "\(slow.steps.compactMap(\.problem))")
        #expect(slowStages.contains { $0.contains("Part 1 of") } && slowStages.contains { $0.contains("The summary") }, "\(slowStages)")
        #expect(summary.localizedCaseInsensitiveContains("dredg") && summary.count < 4000)
        try await center.delete(id)
    }

    /// A column that no list covers is filled with what a model thinks up.
    @Test func aModelThinksUpAColumn() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        center.add(.other)
        let id = try #require(center.selectedID), first = try #require(center.selected?.steps[0].id)
        center.setKind(.makeTestData, of: first)
        center.updateStep(first) {
            $0.files = WorkflowFiles(path: folder.appendingPathComponent("beasts").path)
            $0.data = TestDataOptions(fileCount: 3, minRows: 20, maxRows: 60, format: .csv, baseName: "beasts", columns: [
                DataColumn(kind: .uuid), DataColumn(name: "dinosaur", kind: .written, words: "names of dinosaurs"), DataColumn(name: "ticket", kind: .written, words: "short subject lines of customer support tickets for a bicycle shop"),
            ])
        }
        center.finishSetup(of: id)
        let (run, _) = try await run(id, with: .init())
        #expect(run.status == .finished, "\(run.steps.compactMap(\.problem))")
        let table = try DataReader.table(at: folder.appendingPathComponent("beasts/beasts-002.csv"))
        let dinosaurs = Set(table.rows.map { $0[1] }), tickets = Set(table.rows.map { $0[2] })
        print("LIVE dinosaurs: \(dinosaurs.sorted())\nLIVE tickets: \(tickets.sorted())")
        #expect(table.columns == ["id", "dinosaur", "ticket"] && (20...60).contains(table.rowCount))
        #expect(dinosaurs.count >= 8 && tickets.count >= 8 && dinosaurs.allSatisfy { !$0.isEmpty && $0.count < 40 } && tickets.allSatisfy { !$0.isEmpty && $0.count < 120 })
        try await center.delete(id)
    }
}
