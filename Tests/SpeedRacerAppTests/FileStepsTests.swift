import CoreText
import Foundation
import PDFKit
import Testing
@testable import SpeedRacer
@testable import SpeedRacerCore

/// The steps of a workflow that work with files: a folder is filled with test data, the files of a folder become one, and
/// PDFs are summarized. The files are real, in a folder of the test's own, and a scripted stand-in answers for the text model.
extension WorkflowCenterTests {
    @MainActor
    @Suite struct FileSteps {
        private let place: WorkflowPlace
        private let scratch: TemporaryFolder
        private var center: WorkflowCenter { place.center }

        init() async throws {
            place = try await WorkflowPlace()
            scratch = try TemporaryFolder()
        }

        private func names(in folder: URL) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }

        /// A PDF with these texts on its pages, written so that the text can be read back out.
        private func makePDF(_ name: String, pages: [String], in folder: URL? = nil) throws -> URL {
            let url = (folder ?? scratch.url).appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var box = CGRect(x: 0, y: 0, width: 612, height: 792)
            let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
            for page in pages {
                context.beginPDFPage(nil)
                let text = NSAttributedString(string: page, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 11, nil)])
                let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text), CFRange(location: 0, length: 0), CGPath(rect: box.insetBy(dx: 54, dy: 54), transform: nil), nil)
                CTFrameDraw(frame, context)
                context.endPDFPage()
            }
            context.closePDF()
            return url
        }

        @Test func aFolderIsFilledWithTestDataAndItsFilesBecomeOne() async throws {
            let folder = scratch.url.appendingPathComponent("people"), copies = scratch.url.appendingPathComponent("results")
            center.add(.other)
            let id = try #require(center.selectedID), first = try #require(center.selected?.steps[0].id)
            // Neither step needs a model, so the workflow runs on a Mac that has none, and without an engine.
            (place.app.engineBinary, place.app.images.engineBinary) = (nil, nil)
            center.setKind(.makeTestData, of: first)
            #expect(center.selected?.steps[0].modelPath == nil && center.selected?.steps[0].data.columns.map(\.kind) == [.uuid, .firstName, .lastName, .email, .street])
            #expect(center.problems(with: try #require(center.selected)).map(\.text) == ["Choose the folder the files go in."])
            center.updateStep(first) { step in
                step.files.path = folder.path
                (step.data.fileCount, step.data.minRows, step.data.maxRows, step.data.baseName) = (12, 3, 8, "people")
            }
            center.addStep(.combineFiles, to: id)
            let second = try #require(center.selected?.steps[1].id)
            #expect(center.selected?.steps[1].files == WorkflowFiles(origin: .step, stepID: first) && center.page == .step(second))
            center.updateStep(second) { $0.combine = CombineOptions(output: .yaml, name: "everyone", namesSource: true, copyFolder: copies.path) }
            center.finishSetup(of: id)
            let workflow = try #require(center.selected)
            #expect(workflow.name == "Test Data, Combined" && center.problems(with: workflow).isEmpty && center.missingInput(for: workflow) == nil)
            #expect(!workflow.needsText && workflow.askingSteps.isEmpty && workflow.placeSteps.isEmpty)

            center.testDataSeed = 9
            let run = try await place.finished(center.run(workflow, with: center.input(for: workflow)))
            #expect(run.status == .finished && run.steps.map(\.status) == [.done, .done], "\(run.steps.compactMap(\.problem))")
            let made = names(in: folder)
            #expect(made == (1...12).map { String(format: "people-%03d.csv", $0) })
            var rows = 0
            for name in made {
                let table = try DataReader.table(at: folder.appendingPathComponent(name))
                #expect(table.columns == ["id", "first_name", "last_name", "email", "street_address"] && (3...8).contains(table.rowCount), "\(name)")
                rows += table.rowCount
            }
            #expect(run.steps[0].folderPath == folder.path && run.steps[0].modelName == nil && run.steps[0].note == "They are people-001.csv to people-012.csv.")
            #expect(run.steps[0].detail?.hasPrefix("12 files · \(rows) rows · ") == true, "\(run.steps[0].detail ?? "")")

            // The one file is kept with the run, and a copy is where it was asked for.
            #expect(run.steps[1].documentName == "everyone.yaml" && run.steps[1].detail == "\(rows) rows in 6 columns, from 12 files" && run.documentNames == ["everyone.yaml"])
            #expect(run.steps[1].note == "A copy is at \(WorkflowCenter.short(copies.appendingPathComponent("everyone.yaml").path)).")
            let combined = try DataReader.table(at: WorkflowStore.documentURL("everyone.yaml", ofRun: run.id))
            #expect(combined.columns == ["source_file", "id", "first_name", "last_name", "email", "street_address"] && combined.rowCount == rows)
            #expect(combined.rows.first?[0] == "people-001.csv" && combined.rows.last?[0] == "people-012.csv" && Set(combined.rows.map { $0[1] }).count == rows)
            #expect(try Data(contentsOf: copies.appendingPathComponent("everyone.yaml")) == Data(contentsOf: WorkflowStore.documentURL("everyone.yaml", ofRun: run.id)))
            #expect(run.caption == run.steps[0].detail)

            // Only the second step done again: the folder is as it was, and the new copy takes no file's place.
            #expect(center.obstacle(toRedoing: run.id, from: second) == nil)
            let again = try await place.finished(center.redo(run.id, from: second))
            #expect(again.status == .finished && again.steps[0] == run.steps[0] && names(in: folder) == made && names(in: copies) == ["everyone 2.yaml", "everyone.yaml"])
            #expect(again.steps[1].detail == run.steps[1].detail)

            // The whole of it again: the folder gets twelve files more, numbered on, and all of them are read.
            let third = try await place.finished(center.run(workflow, with: center.input(for: workflow)))
            #expect(names(in: folder).count == 24 && names(in: folder).last == "people-024.csv" && third.steps[0].note == "They are people-013.csv to people-024.csv.")
            #expect(third.steps[1].detail?.hasSuffix("from 24 files") == true)

            // When the folder is gone, the step that filled it is done again with the one that reads it.
            try FileManager.default.removeItem(at: folder)
            let fourth = try await place.finished(center.redo(third.id, from: second))
            #expect(fourth.status == .finished && names(in: folder).count == 12 && fourth.steps[1].detail?.hasSuffix("from 12 files") == true)

            // Deleting a run puts its file in the Trash. The test data, and the copies, are the user's and stay.
            try center.delete(run)
            #expect(place.trashed == ["everyone.yaml"] && names(in: folder).count == 12 && names(in: copies).count == 4)
        }

        @Test func aTextModelThinksUpWhatNoListCovers() async throws {
            let folder = scratch.url.appendingPathComponent("beasts")
            var workflow = Workflow(name: "Beasts", kind: .other, steps: [WorkflowStep(kind: .makeTestData, files: WorkflowFiles(path: folder.path))])
            workflow.steps[0].data = TestDataOptions(fileCount: 2, minRows: 30, maxRows: 30, format: .xml, baseName: "beasts", columns: [
                DataColumn(kind: .rowNumber), DataColumn(name: "beast", kind: .written, words: "names of dinosaurs"), DataColumn(name: "diet", kind: .oneOf, words: "plants, meat"),
            ])
            workflow = try place.add(workflow)
            // A column that a model is to fill makes the step need one.
            #expect(center.problems(with: workflow).map(\.text) == ["Choose a model."])
            let writer = try place.addWriter("writer")
            center.updateStep(workflow.steps[0].id) { $0.data.baseName = "beast" }
            workflow = try #require(center.workflow(workflow.id))
            #expect(workflow.steps[0].modelPath == writer.id && center.problems(with: workflow).isEmpty)

            var asked: [[ChatClient.Turn]] = []
            center.scriptedWriter = { turns in asked.append(turns); return "Here are some:\n1. Stegosaurus\n2. Iguanodon\n3. Triceratops" }
            let run = try await place.finished(center.run(workflow, with: center.input(for: workflow)))
            #expect(run.status == .finished && run.steps[0].modelName == "writer" && asked.count == 1, "\(run.steps.compactMap(\.problem))")
            #expect(asked[0][0].content.contains("\(WorkflowCenter.madeUpValues) different values") && asked[0][1].content == "The column is called “beast”. It holds: names of dinosaurs")
            #expect(names(in: folder) == ["beast-001.xml", "beast-002.xml"])
            let table = try DataReader.table(at: folder.appendingPathComponent("beast-002.xml"))
            #expect(table.columns == ["row", "beast", "diet"] && table.rowCount == 30 && table.rows[29][0] == "30")
            #expect(Set(table.rows.map { $0[1] }) == ["Stegosaurus", "Iguanodon", "Triceratops"] && Set(table.rows.map { $0[2] }) == ["plants", "meat"])

            // A model that answers with nothing leaves no files of empty values behind.
            center.scriptedWriter = { _ in "\n" }
            let empty = try await place.finished(center.run(workflow, with: center.input(for: workflow)))
            #expect(empty.status == .failed && empty.steps[0].problem?.contains("gave no values for “beast”") == true && names(in: folder).count == 2)

            // Without the column, the step is done by SpeedRacer again, and the model it had is no longer its concern.
            center.updateStep(workflow.steps[0].id) { $0.data.columns.remove(at: 1) }
            place.app.installed = []
            workflow = try #require(center.workflow(workflow.id))
            #expect(center.problems(with: workflow).isEmpty && !workflow.steps[0].usesModel)
            center.scriptedWriter = { _ in Issue.record("No model has a part in this."); return "" }
            let plain = try await place.finished(center.run(workflow, with: center.input(for: workflow)))
            #expect(plain.status == .finished && plain.steps[0].modelName == nil && names(in: folder).count == 4)
        }

        @Test func aFolderOfTheUsersOwnIsCombinedAndWhatIsWrongWithItIsSaid() async throws {
            let folder = scratch.url.appendingPathComponent("exports")
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("older"), withIntermediateDirectories: true)
            try Data("id;name\n1;Ann\n".utf8).write(to: folder.appendingPathComponent("a.csv"))
            try Data("- id: 2\n  name: Bo\n  city: Boise\n".utf8).write(to: folder.appendingPathComponent("b.yaml"))
            try Data("<rows><row><id>3</id></row>".utf8).write(to: folder.appendingPathComponent("c.xml"))
            try Data("id,name\n4,Di\n".utf8).write(to: folder.appendingPathComponent("older/d.csv"))

            // The folder is chosen each time, so the run is not started without one.
            var workflow = Workflow(name: "Exports", kind: .other, steps: [WorkflowStep(kind: .combineFiles, files: WorkflowFiles(origin: .asked))])
            workflow = try place.add(workflow)
            let step = workflow.steps[0].id.uuidString
            #expect(center.problems(with: workflow).isEmpty && center.missingInput(for: workflow) == "Choose the folder for “Combine Files”.")
            center.inputs[workflow.id] = .init(places: [step: scratch.url.appendingPathComponent("nowhere").path])
            #expect(center.missingInput(for: workflow)?.contains("is no longer there. Choose another for “Combine Files”.") == true)
            center.inputs[workflow.id] = .init(places: [step: folder.path])
            #expect(center.missingInput(for: workflow) == nil)

            let run = try await place.finished(center.run(workflow, with: center.input(for: workflow)))
            #expect(run.status == .finished && run.places == [step: folder.path] && run.caption == "exports", "\(run.steps.compactMap(\.problem))")
            #expect(run.steps[0].documentName == "combined.csv" && run.steps[0].detail == "2 rows in 3 columns, from 2 files")
            #expect(run.steps[0].note?.hasPrefix("1 file was left out, as it could not be read. c.xml: It is not well-formed XML") == true, "\(run.steps[0].note ?? "")")
            #expect(try String(contentsOf: WorkflowStore.documentURL("combined.csv", ofRun: run.id), encoding: .utf8) == "id,name,city\n1,Ann,\n2,Bo,Boise\n")

            // The next run starts from the folder of the last, and the form can be put back to a run's.
            center.inputs[workflow.id] = nil
            #expect(center.input(for: workflow).places == [step: folder.path])
            center.inputs[workflow.id] = .init()
            center.useInput(of: run)
            #expect(center.inputs[workflow.id]?.places == [step: folder.path])

            // Set up otherwise: only the tables with commas, and the folders inside. The run from before is done again as the setup is now.
            center.updateStep(workflow.steps[0].id) { $0.combine = CombineOptions(formats: [.csv], includesSubfolders: true, output: .txt, name: "names") }
            let again = try await place.finished(center.redo(run.id, from: workflow.steps[0].id))
            #expect(again.status == .finished && again.steps[0].documentName == "names.txt" && again.steps[0].note == nil && again.places == run.places)
            #expect(try String(contentsOf: WorkflowStore.documentURL("names.txt", ofRun: again.id), encoding: .utf8) == "id\tname\n1\tAnn\n4\tDi\n")

            // A folder chosen in the setup that is gone is said before the run, and one with nothing to read in it when it is run.
            center.updateStep(workflow.steps[0].id) { $0.files = WorkflowFiles(origin: .chosen, path: scratch.url.appendingPathComponent("gone").path) }
            workflow = try #require(center.workflow(workflow.id))
            #expect(center.problems(with: workflow).map(\.text).first?.hasSuffix("gone is no longer there. Choose another.") == true && workflow.placeSteps.isEmpty)
            let bare = scratch.url.appendingPathComponent("bare")
            try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
            center.updateStep(workflow.steps[0].id) { $0.files.path = bare.path }
            workflow = try #require(center.workflow(workflow.id))
            let nothing = try await place.finished(center.run(workflow, with: .init()))
            #expect(nothing.status == .failed && nothing.steps[0].problem == "There are no .csv files in the folder." && nothing.documentNames.isEmpty)
        }

        @Test func aPDFIsSummarizedAtOnceOrInPartsWhenItIsLong() async throws {
            let writer = try place.addWriter("writer")
            center.add(.other)
            let id = try #require(center.selectedID), first = try #require(center.selected?.steps[0].id)
            center.setKind(.summarizePDF, of: first)
            #expect(center.selected?.steps[0].modelPath == writer.id && center.selected?.steps[0].files.origin == .asked)
            center.updateStep(first) { $0.instruction = "Three bullet points." }
            center.finishSetup(of: id)
            let workflow = try #require(center.selected)
            #expect(workflow.name == "PDF Summary" && center.problems(with: workflow).isEmpty && center.missingInput(for: workflow) == "Choose the PDF for “Summarize a PDF”.")

            let report = try makePDF("Harbor Report.pdf", pages: ["The harbor report for March. Cargo rose by a tenth.", "The new pilot is Ines Okafor."])
            var asked: [[ChatClient.Turn]] = []
            center.scriptedWriter = { turns in asked.append(turns); return "<think>Short.</think>\n- Cargo rose by a tenth.\n- Ines Okafor is the new pilot." }
            center.inputs[id] = .init(places: [first.uuidString: report.path])
            let run = try await place.finished(center.run(workflow, with: center.input(for: workflow)))
            #expect(run.status == .finished && run.steps[0].text == "- Cargo rose by a tenth.\n- Ines Okafor is the new pilot." && run.steps[0].note == nil, "\(run.steps.compactMap(\.problem))")
            #expect(run.steps[0].detail == "Harbor Report.pdf, 2 pages" && run.steps[0].modelName == "writer" && run.caption == "Three bullet points.")
            #expect(asked.count == 1 && asked[0][1].content.hasPrefix("Three bullet points.\n\nThe document, “Harbor Report.pdf”:"))
            #expect(asked[0][1].content.contains("Cargo rose by a tenth.") && asked[0][1].content.contains("The new pilot is Ines Okafor."))

            // One that is too long for the model at once is read in parts. The model takes notes on each, and the summary is written from the notes.
            let sentence = { (page: Int, number: Int) in "Page \(page) fact \(number) is that berth \(page * 10 + number) was dredged." }
            let pages = (1...6).map { page in (1...12).map { sentence(page, $0) }.joined(separator: " ") }
            let long = try makePDF("Long Report.pdf", pages: pages)
            center.readingRoom = 600
            (asked, center.inputs[id]) = ([], .init(places: [first.uuidString: long.path]))
            var stages: [String] = []
            center.scriptedWriter = { turns in
                asked.append(turns)
                stages.append(center.working?.part ?? "")
                return turns[0].content.contains("take notes") ? "- Notes \(asked.count)." : "The harbor was dredged."
            }
            let second = try await place.finished(center.run(workflow, with: center.input(for: workflow)))
            #expect(second.status == .finished && second.steps[0].text == "The harbor was dredged." && second.steps[0].detail == "Long Report.pdf, 6 pages", "\(second.steps.compactMap(\.problem))")
            let notes = asked.dropLast()
            #expect(notes.count > 2 && notes.allSatisfy { $0[0].content.contains("take notes") } && notes.first?[1].content.hasPrefix("This is part 1 of \(notes.count) of “Long Report.pdf”.") == true)
            #expect(stages.first == "Part 1 of \(notes.count)" && stages.last == "The summary")
            // Every sentence of the PDF was given to the model, once, and the summary was asked for from all the notes.
            // Lines break where the page is full, so the words are compared without regard to that.
            let given = notes.map { $0[1].content }.joined(separator: "\n").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            for page in 1...6 { for number in [1, 7, 12] { #expect(given.components(separatedBy: sentence(page, number)).count == 2, "page \(page), fact \(number)") } }
            let last = try #require(asked.last)
            #expect(last[0].content.contains("from notes") && last[1].content.hasPrefix("The document is “Long Report.pdf”. Three bullet points."))
            #expect((1...notes.count).allSatisfy { last[1].content.contains("Notes on part \($0):\n\"\"\"\n- Notes \($0).") })
            center.readingRoom = WorkflowCenter.Room.reading

            // A PDF with nothing to read in it says so, and so does a file that is none.
            let scan = try makePDF("Scan.pdf", pages: ["", ""])
            center.inputs[id] = .init(places: [first.uuidString: scan.path])
            let unread = try await place.finished(center.run(workflow, with: center.input(for: workflow)))
            #expect(unread.status == .failed && unread.steps[0].problem?.hasPrefix("Scan.pdf has no text in it.") == true && unread.steps[0].text == nil)
        }

        @Test func everyPDFInAFolderIsSummarizedAndASummaryCanBePrinted() async throws {
            let writer = try place.addWriter("writer")
            let folder = scratch.url.appendingPathComponent("reports")
            _ = try makePDF("2 March.pdf", pages: ["Cargo rose in March."], in: folder)
            _ = try makePDF("10 April.pdf", pages: ["Cargo fell in April."], in: folder)
            _ = try makePDF("Scan.pdf", pages: [""], in: folder)
            var workflow = Workflow(name: "Reports", kind: .other)
            workflow.append(.summarizePDF)
            workflow.steps[0].modelPath = writer.id
            workflow.steps[0].files = WorkflowFiles(origin: .chosen, path: folder.path)
            workflow.append(.createPDF)
            workflow = try place.add(workflow)
            #expect(center.problems(with: workflow).isEmpty && center.missingInput(for: workflow) == nil && workflow.steps[1].texts == [.step(workflow.steps[0].id)])

            center.scriptedWriter = { turns in turns[1].content.contains("March") ? "Cargo rose." : "Cargo fell." }
            let run = try await place.finished(center.run(workflow, with: center.input(for: workflow)))
            #expect(run.status == .finished, "\(run.steps.compactMap(\.problem))")
            // In the order of their names, each under its own, and the one that could not be read is named.
            #expect(run.steps[0].text == "# 2 March.pdf\n\nCargo rose.\n\n# 10 April.pdf\n\nCargo fell." && run.steps[0].detail == "2 PDFs, 2 pages")
            #expect(run.steps[0].note?.hasPrefix("Scan.pdf has no text in it.") == true)
            let name = try #require(run.steps[1].documentName)
            let printed = try #require(PDFDocument(url: WorkflowStore.documentURL(name, ofRun: run.id)))
            #expect(printed.string?.contains("Cargo rose.") == true && printed.string?.contains("10 April.pdf") == true)

            // The PDF that an earlier step made can be the one that is read.
            var round = Workflow(name: "Round Trip", kind: .other)
            round.append(.writeText)
            round.steps[0].modelPath = writer.id
            round.append(.createPDF)
            round.append(.summarizePDF)
            round.steps[2].modelPath = writer.id
            round = try place.add(round)
            #expect(round.steps[2].files == WorkflowFiles(origin: .step, stepID: round.steps[1].id) && round.placeSteps.isEmpty && center.problems(with: round).isEmpty)
            var read = ""
            center.scriptedWriter = { turns in
                if turns[0].content.contains("You summarize documents") { read = turns[1].content; return "It is about herons." }
                return "# Herons\n\nHerons wade in the shallows at dawn."
            }
            let made = try await place.finished(center.run(round, with: .init(text: "herons")))
            #expect(made.status == .finished && made.steps[2].text == "It is about herons." && made.steps[2].detail == "Herons.pdf, 1 page", "\(made.steps.compactMap(\.problem))")
            #expect(read.contains("The document, “Herons.pdf”:") && read.contains("Herons wade in the shallows at dawn."))
        }
    }
}
