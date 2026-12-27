import CoreText
import Foundation
import PDFKit
import Testing
@testable import SpeedRacerCore

/// A folder of the test's own, removed when the test is over.
private final class DataScratch {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("speedracer-data-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func write(_ name: String, _ text: String) throws -> URL {
        let file = url.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
}

/// A PDF with these texts on its pages, written the way a program writes one, so that the text can be read back out.
func makeTestPDF(pages: [String], at url: URL) throws {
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
}

@Suite struct DataFormatTests {
    private let people = DataTable(header: ["name", "note", "zip"], rows: [
        ["Ann Lee", "said \"hello\", then left", "02134"],
        ["Bo, Jr.", "two\nlines", "97201"],
        ["Élodie", "", "10001"],
    ])

    @Test func aTableComesBackFromEachKindOfFileAsItWentIn() throws {
        for format in DataFormat.allCases {
            let text = DataWriter.text(people, as: format)
            let back = try DataReader.table(from: text, as: format)
            #expect(back.columns == people.columns, "\(format)")
            // A line break cannot be in a tab-separated file, where it would end the row.
            let expected = format == .txt ? people.rows.map { $0.map { $0.replacingOccurrences(of: "\n", with: " ") } } : people.rows
            #expect(back.rows == expected, "\(format): \(text)")
        }
    }

    @Test func aCSVFileIsReadHoweverItWasWritten() throws {
        // Quotes, a quote in a value, a comma in a value, a line break in a value, Windows line ends, and a mark at the start.
        let text = "\u{FEFF}id,name,note\r\n1,\"Lee, Ann\",\"said \"\"hi\"\"\"\r\n2,Bo,\"two\r\nlines\"\r\n\r\n3,  Cy  ,\" kept \"\r\n"
        let table = try DataReader.table(from: try DataReader.text(of: Data(text.utf8)), as: .csv)
        #expect(table.columns == ["id", "name", "note"])
        #expect(table.rows == [["1", "Lee, Ann", "said \"hi\""], ["2", "Bo", "two\r\nlines"], ["3", "Cy", " kept "]])

        // Semicolons, as a spreadsheet writes them where the comma is the decimal sign, and tabs.
        #expect(try DataReader.table(from: "a;b\n1,5;2\n", as: .csv).rows == [["1,5", "2"]])
        #expect(try DataReader.table(from: "a\tb\n1\t2\n", as: .csv).rows == [["1", "2"]])
        // A row that is shorter is filled out, one that is longer gets a column, and names that are missing or there twice get their own.
        let ragged = try DataReader.table(from: "a,,a\n1\n1,2,3,4\n", as: .csv)
        #expect(ragged.columns == ["a", "column 2", "a 2", "column 4"] && ragged.rows == [["1", "", "", ""], ["1", "2", "3", "4"]])
        #expect(try DataReader.table(from: "", as: .csv).columns.isEmpty)

        // What was written is quoted only where it has to be.
        #expect(DataWriter.csv(people).components(separatedBy: "\n")[1] == "Ann Lee,\"said \"\"hello\"\", then left\",02134")
    }

    @Test func aTextFileIsATableWhenItHasTabsAndLinesWhenItHasNone() throws {
        let table = try DataReader.table(from: "name\tage\nAnn\t41\nBo\t\n", as: .txt)
        #expect(table.columns == ["name", "age"] && table.rows == [["Ann", "41"], ["Bo", ""]])
        let lines = try DataReader.table(from: "first line\n\n  second, with a comma\n", as: .txt)
        #expect(lines.columns == [DataTable.lineColumn] && lines.rows == [["first line"], ["  second, with a comma"]])
        // Lines that were never a table are written as lines again, without a heading over them.
        #expect(DataWriter.text(lines, as: .txt) == "first line\n  second, with a comma\n")
        #expect(DataWriter.text(table, as: .txt).hasPrefix("name\tage\n"))
    }

    @Test func yamlValuesAreQuotedOnlyWhereTheyWouldBeMisread() throws {
        let plain = ["Ann Lee", "42", "-3.5", "true", "ann.lee@example.com", "3f2a9c1e-77b0-4d1c-9a55-0c2e8d1f6a7b", "Oak Street"]
        for value in plain { #expect(DataWriter.yamlScalar(value) == value, "\(value)") }
        let quoted = ["02134", "2024-01-05", "yes", "null", "", "a: b", "# not a comment", " padded", "1e5", "12:30", "- item", "[1, 2]", "it's \"so\""]
        for value in quoted {
            let written = DataWriter.yamlScalar(value)
            #expect(written.hasPrefix("\"") && YAMLRecords.scalar(written) == value, "\(value) → \(written)")
        }
        #expect(DataWriter.text(DataTable(), as: .yaml) == "[]\n")
        #expect(DataWriter.yaml(DataTable(header: ["id", "zip"], rows: [["7", "02134"]])) == "- id: 7\n  zip: \"02134\"\n")
    }

    @Test func yamlIsReadInTheShapesDataComesIn() throws {
        // A list of records, with comments, quotes of both sorts, a nested record and a list of plain values.
        let list = """
            # People
            ---
            - name: Ann Lee   # the first
              motto: 'it''s fine'
              address:
                city: "Portland"
                zip: "97201"
              tags: [a, b]
              pets:
                - cat
                - dog
            - name: Bo
              url: http://example.com/a#b
              note: |
                two
                lines
              empty:
            """
        let table = try DataReader.table(from: list, as: .yaml)
        #expect(table.columns == ["name", "motto", "address.city", "address.zip", "tags", "pets", "url", "note", "empty"])
        #expect(table.rows[0] == ["Ann Lee", "it's fine", "Portland", "97201", "[a, b]", "cat; dog", "", "", ""])
        #expect(table.rows[1] == ["Bo", "", "", "", "", "", "http://example.com/a#b", "two\nlines", ""])

        // The list may have a name, each record may have one, the list may stand right under its name, and a file may be one record.
        #expect(try DataReader.table(from: "people:\n  - name: Ann\n  - name: Bo\n", as: .yaml).rows == [["Ann"], ["Bo"]])
        #expect(try DataReader.table(from: "people:\n- name: Ann\n- name: Bo\n", as: .yaml).rows == [["Ann"], ["Bo"]])
        let named = try DataReader.table(from: "ann:\n  age: 41\nbo:\n  age: 7\n", as: .yaml)
        #expect(named.columns == ["key", "age"] && named.rows == [["ann", "41"], ["bo", "7"]])
        let one = try DataReader.table(from: "name: Ann\nage: 41\n", as: .yaml)
        #expect(one.columns == ["name", "age"] && one.rows == [["Ann", "41"]])
        #expect(try DataReader.table(from: "- red\n- green\n", as: .yaml).rows == [["red"], ["green"]])
        #expect(try DataReader.table(from: "[]\n", as: .yaml).isEmpty && DataReader.table(from: "", as: .yaml).isEmpty)

        // What is not laid out as data says so, and does not come back as nonsense.
        #expect(throws: DataFileError.self) { try DataReader.table(from: "- name: Ann\n  just some words\n", as: .yaml) }
        #expect(throws: DataFileError.self) { try DataReader.table(from: "- name: Ann\n   age: 3\n", as: .yaml) }
    }

    @Test func xmlIsReadInTheShapesDataComesIn() throws {
        let written = DataWriter.xml(DataTable(header: ["first name", "2nd", "a&b"], rows: [["Ann", "x < y", "R&D"]]))
        #expect(written.contains("<first_name>Ann</first_name>") && written.contains("<_2nd>x &lt; y</_2nd>") && written.contains("<a_b>R&amp;D</a_b>"))
        #expect(try DataReader.table(from: written, as: .xml).rows == [["Ann", "x < y", "R&D"]])

        // Fields as attributes, a field given twice, a nested record, text set off as it is, and a wrapper around the rows.
        let export = """
            <?xml version="1.0"?>
            <export>
              <rows>
                <row id="1" kind="person"><name>Ann</name><phone>555-0100</phone><phone>555-0101</phone><address><city>Boise</city></address></row>
                <row id="2"><name><![CDATA[Bo & Co]]></name></row>
              </rows>
            </export>
            """
        let table = try DataReader.table(from: export, as: .xml)
        #expect(table.columns == ["id", "kind", "name", "phone", "address.city"])
        #expect(table.rows == [["1", "person", "Ann", "555-0100; 555-0101", "Boise"], ["2", "", "Bo & Co", "", ""]])

        // A file of plain fields is one row, and a list of plain values is a row each.
        let one = try DataReader.table(from: "<person><name>Ann</name><age>41</age></person>", as: .xml)
        #expect(one.columns == ["name", "age"] && one.rows == [["Ann", "41"]])
        let values = try DataReader.table(from: "<colors><color>red</color><color>green</color></colors>", as: .xml)
        #expect(values.columns == ["color"] && values.rows == [["red"], ["green"]])
        #expect(try DataReader.table(from: "<records></records>", as: .xml).isEmpty)

        do {
            _ = try DataReader.table(from: "<records><record><name>Ann</record></records>", as: .xml)
            Issue.record("A file whose tags do not close was read.")
        } catch let error as DataFileError {
            #expect(error.message.contains("not well-formed"))
        }
    }

    @Test func filesWithDifferentColumnsArePutTogether() throws {
        var table = DataTable()
        table.add(try DataReader.table(from: "id,name\n1,Ann\n2,Bo\n", as: .csv), extra: [("source_file", "a.csv")])
        table.add(try DataReader.table(from: "- name: Cy\n  city: Boise\n", as: .yaml), extra: [("source_file", "b.yaml")])
        table.add([("id", "4"), ("id", "four")])
        #expect(table.columns == ["source_file", "id", "name", "city"] && table.rowCount == 4)
        #expect(table.rows == [["a.csv", "1", "Ann", ""], ["a.csv", "2", "Bo", ""], ["b.yaml", "", "Cy", "Boise"], ["", "4; four", "", ""]])
    }

    @Test func aFileIsReadAsWhatItsNameSays() throws {
        let scratch = try DataScratch()
        #expect(DataFormat.of(URL(fileURLWithPath: "/a/People.CSV")) == .csv && DataFormat.of(URL(fileURLWithPath: "/a/b.yml")) == .yaml)
        #expect(DataFormat.of(URL(fileURLWithPath: "/a/b.tsv")) == .txt && DataFormat.of(URL(fileURLWithPath: "/a/b.pdf")) == nil)
        #expect(try DataReader.table(at: try scratch.write("a.yml", "- n: 1\n")).rows == [["1"]])
        // Text of an older kind is still text. A file that is not text at all is not read as one.
        let latin = scratch.url.appendingPathComponent("latin.csv")
        try Data([0x6E, 0x61, 0x6D, 0x65, 0x0A, 0x45, 0x6C, 0x6F, 0xEF, 0x73, 0x65, 0x0A]).write(to: latin)
        #expect(try DataReader.table(at: latin).rows == [["Eloïse"]])
        let binary = scratch.url.appendingPathComponent("binary.csv")
        try Data([0x50, 0x4B, 0x00, 0x00, 0x01]).write(to: binary)
        #expect(throws: DataFileError.self) { try DataReader.table(at: binary) }
    }
}

@Suite struct TestDataTests {
    private func column(_ kind: DataColumn.Kind, _ name: String? = nil, words: String = "") -> DataColumn { DataColumn(name: name, kind: kind, words: words) }

    private func matches(_ value: String, _ pattern: String) -> Bool { value.range(of: "^\(pattern)$", options: .regularExpression) != nil }

    @Test func everyKindOfValueLooksLikeWhatItIs() throws {
        var number = column(.integer), amount = column(.decimal), day = column(.date), moment = column(.dateTime)
        (number.low, number.high) = (-5, 5)
        (amount.low, amount.high, amount.places) = (10, 20, 3)
        let from = Date(timeIntervalSince1970: 1_700_000_000)
        (day.earliest, day.latest, moment.earliest, moment.latest) = (from, from.addingTimeInterval(40 * 86_400), from, from.addingTimeInterval(3600))
        let columns = DataColumn.Kind.allCases.map { kind -> DataColumn in
            switch kind {
            case .integer: return number
            case .decimal: return amount
            case .date: return day
            case .dateTime: return moment
            case .oneOf: return column(kind, words: "new, open , closed")
            case .pattern: return column(kind, words: #"INV-####-??\*"#)
            case .written: return column(kind, words: "names of dinosaurs")
            default: return column(kind)
            }
        }
        let written = try #require(columns.first { $0.kind == .written })
        var maker = TestDataMaker(options: TestDataOptions(columns: columns), lists: [written.id: ["Stegosaurus", "Iguanodon"]], seed: 11)
        let table = maker.table(rows: 200)
        #expect(table.columns == DataColumn.Kind.allCases.map(\.usualName) && table.rowCount == 200)
        func values(_ kind: DataColumn.Kind) -> [String] { table.rows.map { $0[DataColumn.Kind.allCases.firstIndex(of: kind)!] } }

        for (index, row) in table.rows.enumerated() {
            let value = Dictionary(uniqueKeysWithValues: zip(DataColumn.Kind.allCases, row))
            let first = try #require(value[.firstName]), last = try #require(value[.lastName]), email = try #require(value[.email])
            // The values of a row go together.
            #expect(value[.fullName] == "\(first) \(last)" && email.hasPrefix("\(first).\(last)".lowercased()), "\(row)")
            #expect(matches(email, #"[a-z.]+[0-9]{0,2}@([a-z]+\.)?example\.(com|org|net)"#), "\(email)")
            #expect(matches(value[.phone]!, #"\([2-9][0-9]{2}\) 555-01[0-9]{2}"#), "\(value[.phone]!)")
            let place = try #require(TestDataWords.places.first { $0.city == value[.city] && $0.state == value[.state] })
            #expect(matches(value[.zip]!, "[0-9]{5}") && value[.zip]!.hasPrefix(place.zip) && value[.country] == "United States", "\(row)")
            #expect(matches(value[.street]!, "[0-9]{1,4} [A-Z][a-z]+ [A-Z][a-z]+"), "\(value[.street]!)")
            #expect(matches(value[.uuid]!, "[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"), "\(value[.uuid]!)")
            #expect(value[.rowNumber] == String(index + 1))
            #expect((-5...5).contains(try #require(Int(value[.integer]!))))
            #expect((10.0...20.0).contains(try #require(Double(value[.decimal]!))) && matches(value[.decimal]!, #"[0-9]{2}\.[0-9]{3}"#))
            #expect(["true", "false"].contains(value[.boolean]!))
            #expect(matches(value[.date]!, "2023-(11|12)-[0-9]{2}") && matches(value[.dateTime]!, "2023-11-14T2[23]:[0-9]{2}:[0-9]{2}Z"), "\(value[.date]!) \(value[.dateTime]!)")
            #expect(matches(value[.sentence]!, "[A-Z][a-z]+( [a-z]+){4,11}\\.") && matches(value[.word]!, "[a-z]+"))
            #expect(["new", "open", "closed"].contains(value[.oneOf]!) && matches(value[.pattern]!, "INV-[0-9]{4}-[A-Z]{2}\\*"), "\(value[.pattern]!)")
            #expect(["Stegosaurus", "Iguanodon"].contains(value[.written]!) && !value[.company]!.isEmpty && !value[.jobTitle]!.isEmpty)
        }
        // Chance is at work: over two hundred rows a column has more than a handful of values, and no UUID comes twice.
        #expect(Set(values(.firstName)).count > 40 && Set(values(.city)).count > 20 && Set(values(.uuid)).count == 200 && Set(values(.oneOf)).count == 3)
        #expect(Set(values(.boolean)) == ["true", "false"] && Set(values(.integer)).count == 11)
    }

    @Test func theSameSeedGivesTheSameDataAndAnotherGivesOther() {
        let options = TestDataOptions.usual
        var one = TestDataMaker(options: options, seed: 5), same = TestDataMaker(options: options, seed: 5), other = TestDataMaker(options: options, seed: 6)
        let (first, second) = (one.table(rows: 20), one.table(rows: 20))
        #expect(first == same.table(rows: 20) && first != second && first != other.table(rows: 20))
        #expect(options.columns.map(\.name) == ["id", "first_name", "last_name", "email", "street_address"] && !options.needsModel && options.problems.isEmpty)
        // Without a city beside it, a country is any country.
        var abroad = TestDataMaker(options: TestDataOptions(columns: [DataColumn(kind: .country)]), seed: 1)
        #expect(Set(abroad.table(rows: 100).rows.map { $0[0] }).count > 10)
    }

    @Test func theNumbersTypedAreKeptWithinReason() {
        var options = TestDataOptions(fileCount: 0, minRows: 50, maxRows: 20, baseName: " my/data. ")
        #expect(options.files == 1 && options.rows == 20...50 && options.stem == "my-data")
        (options.fileCount, options.minRows, options.maxRows, options.baseName) = (1_000_000, -4, 9_999_999, "")
        #expect(options.files == 5000 && options.rows == 0...100_000 && options.stem == "data")
        var maker = TestDataMaker(options: TestDataOptions(minRows: 3, maxRows: 6), seed: 2)
        #expect(Set((0..<200).map { _ in maker.rowCount() }) == [3, 4, 5, 6])

        #expect(TestDataMaker.fileName(7, of: 300, options: TestDataOptions(format: .yaml)) == "data-007.yaml")
        #expect(TestDataMaker.fileName(12, of: 4000, options: TestDataOptions(format: .txt, baseName: "people")) == "people-0012.txt")
    }

    @Test func whatIsMissingFromTheColumnsIsSaid() {
        var options = TestDataOptions()
        #expect(options.problems == ["Add a column."])
        options.columns = [column(.firstName, "name"), column(.lastName, "name"), column(.oneOf, "status", words: " , "), column(.pattern, "code"), column(.written, "beast"), column(.uuid, " ")]
        #expect(options.problems == ["List the values for “status”.", "Write the pattern for “code”.", "Say what “beast” should hold.", "Give every column a name.",
                                     "Two columns are called “name”. Give each a name of its own."])
        #expect(options.needsModel)
        // A new column gets a name that no other has.
        #expect(options.freeName(for: .oneOf) == "status_2" && options.freeName(for: .oneOf, besides: options.columns[2].id) == "status" && options.freeName(for: .city) == "city")
        #expect(column(.oneOf, words: "a\nb, c\n").listedValues == ["a", "b, c"])
    }

    @Test func theSampleShowsHowAFileWillBegin() throws {
        var options = TestDataOptions(format: .csv, columns: [column(.rowNumber), column(.written, "beast", words: "dinosaurs")])
        #expect(TestDataMaker.sample(options) == "row,beast\n1,…\n2,…\n3,…\n")
        options.format = .xml
        #expect(TestDataMaker.sample(options, rows: 1).contains("<record>\n    <row>1</row>\n    <beast>…</beast>\n  </record>"))
        // It is the same each time it is shown, and has no part in what the files will hold.
        #expect(TestDataMaker.sample(.usual) == TestDataMaker.sample(.usual))
    }

    @Test func aFolderIsFilledAndFilledFurtherWithoutLosingAnything() async throws {
        let scratch = try DataScratch(), folder = scratch.url.appendingPathComponent("made/here")
        var options = TestDataOptions(fileCount: 12, minRows: 2, maxRows: 9, format: .csv, baseName: "people", columns: TestDataOptions.usual.columns)
        let made = try await TestDataFiles.write(options, seed: 3, to: folder)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names == (1...12).map { String(format: "people-%03d.csv", $0) } && made.fileCount == 12 && made.firstName == "people-001.csv" && made.lastName == "people-012.csv")
        var rows = 0, bytes: Int64 = 0
        for name in names {
            let table = try DataReader.table(at: folder.appendingPathComponent(name))
            #expect(table.columns == options.columns.map(\.name) && (2...9).contains(table.rowCount), "\(name)")
            rows += table.rowCount
            bytes += Int64(try Data(contentsOf: folder.appendingPathComponent(name)).count)
        }
        #expect(made.rowCount == rows && made.bytes == bytes && rows > 24)

        // A second time goes on from the last number. What is there is left as it is.
        let before = try Data(contentsOf: folder.appendingPathComponent("people-003.csv"))
        options.fileCount = 2
        let more = try await TestDataFiles.write(options, seed: 3, to: folder)
        let after = try Data(contentsOf: folder.appendingPathComponent("people-003.csv"))
        #expect(more.firstName == "people-013.csv" && more.lastName == "people-014.csv" && after == before)
        // Files of another kind have numbers of their own.
        options.format = .yaml
        #expect(try await TestDataFiles.write(options, seed: 3, to: folder).firstName == "people-001.yaml")
        #expect(try DataReader.table(at: folder.appendingPathComponent("people-001.yaml")).columns == options.columns.map(\.name))

        // It is not let into places where it would do harm, and says what is wrong with its columns.
        #expect(TestDataFiles.problem(with: URL(fileURLWithPath: NSHomeDirectory())) != nil && TestDataFiles.problem(with: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Preferences")) != nil)
        #expect(TestDataFiles.problem(with: AppPaths.root.appendingPathComponent("Workflows")) != nil && TestDataFiles.problem(with: folder) == nil)
        await #expect(throws: DataFileError("Add a column.")) { try await TestDataFiles.write(TestDataOptions(), to: folder) }
    }

    @Test func fillingStopsWhenItIsToldTo() async throws {
        let scratch = try DataScratch()
        let options = TestDataOptions(fileCount: 5000, minRows: 200, maxRows: 200, columns: TestDataOptions.usual.columns)
        let task = Task { try await TestDataFiles.write(options, to: scratch.url) }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        // What was written until then is whole, and stays.
        let names = scratch.names
        #expect(!names.isEmpty && names.count < 5000)
        #expect(try DataReader.table(at: scratch.url.appendingPathComponent(try #require(names.last))).rowCount == 200)
    }
}

@Suite struct DataCombinerTests {
    @Test func theFilesOfAFolderBecomeOneFile() async throws {
        let scratch = try DataScratch()
        try scratch.write("people-2.csv", "id,name\n3,Cy\n")
        try scratch.write("people-10.csv", "id,name\n4,Di\n")
        try scratch.write("people-1.csv", "id,name\n1,Ann\n2,Bo\n")
        try scratch.write("towns.yaml", "- name: Boise\n  state: ID\n")
        try scratch.write("notes.txt", "a line\n")
        try scratch.write("staff.xml", "<staff><person><name>Eve</name><role>Chef</role></person></staff>")
        try scratch.write("broken.xml", "<staff><person>")
        try scratch.write("picture.png", "not data")
        try scratch.write(".hidden.csv", "id\n9\n")
        try scratch.write("inner/people-3.csv", "id,name\n5,Flo\n")

        // In the order of their names as a person reads them, and without what is not data.
        var options = CombineOptions(formats: [.csv], namesSource: true)
        let files = try DataCombiner.files(in: scratch.url, options: options)
        #expect(files.map(\.lastPathComponent) == ["people-1.csv", "people-2.csv", "people-10.csv"])
        let results = try DataScratch(), out = results.url.appendingPathComponent("out/combined.csv")
        let made = try await DataCombiner.combine(files, options: options, to: out)
        #expect(made == DataCombiner.Made(fileCount: 3, rowCount: 4, columnCount: 3, bytes: Int64(try Data(contentsOf: out).count), skipped: []))
        #expect(try String(contentsOf: out, encoding: .utf8) == "source_file,id,name\npeople-1.csv,1,Ann\npeople-1.csv,2,Bo\npeople-2.csv,3,Cy\npeople-10.csv,4,Di\n")

        // Every kind at once, with the folders inside, into a file of another kind. The one that cannot be read is named and left out.
        options = CombineOptions(includesSubfolders: true, output: .yaml, name: "all")
        #expect(options.reads == DataFormat.allCases && options.fileName == "all.yaml")
        let all = try DataCombiner.files(in: scratch.url, options: options)
        #expect(all.map(\.lastPathComponent) == ["broken.xml", "people-3.csv", "notes.txt", "people-1.csv", "people-2.csv", "people-10.csv", "staff.xml", "towns.yaml"])
        let everything = try await DataCombiner.combine(all, options: options, to: results.url.appendingPathComponent("out/all.yaml"))
        #expect(everything.fileCount == 7 && everything.rowCount == 8 && everything.skipped.count == 1 && everything.skipped[0].hasPrefix("broken.xml: It is not well-formed XML"))
        let table = try DataReader.table(at: results.url.appendingPathComponent("out/all.yaml"))
        #expect(table.columns == ["id", "name", "text", "role", "state"] && table.rowCount == 8)
        #expect(table.rows.first == ["5", "Flo", "", "", ""] && table.rows.last == ["", "Boise", "", "", "ID"] && table.rows.contains(["", "", "a line", "", ""]))

        // A copy of the result that was put among the files is not read as one of them the next time, numbered or not.
        try scratch.write("combined.csv", "id,name\n")
        try scratch.write("combined 2.csv", "id,name\n")
        try scratch.write("combined notes.csv", "id,name\n7,Gus\n")
        options = CombineOptions(formats: [.csv])
        #expect(try DataCombiner.files(in: scratch.url, options: options, besides: "combined.csv").map(\.lastPathComponent) == ["combined notes.csv", "people-1.csv", "people-2.csv", "people-10.csv"])
        #expect(try DataCombiner.files(in: scratch.url, options: options).count == 6)
        #expect(DataCombiner.freeURL(for: "combined.csv", in: scratch.url).lastPathComponent == "combined 3.csv" && DataCombiner.freeURL(for: "new.csv", in: scratch.url).lastPathComponent == "new.csv")
    }

    @Test func whatCannotBeCombinedIsSaid() async throws {
        let scratch = try DataScratch()
        try scratch.write("notes.txt", "a line\n")
        try scratch.write("bad.xml", "<a>")
        #expect(throws: DataFileError.self) { try DataCombiner.files(in: scratch.url.appendingPathComponent("nowhere"), options: CombineOptions()) }
        let none = try DataCombiner.files(in: scratch.url, options: CombineOptions(formats: [.csv, .yaml]))
        await #expect(throws: DataFileError("There are no .csv or .yaml files in the folder.")) { try await DataCombiner.combine(none, options: CombineOptions(formats: [.csv, .yaml]), to: scratch.url.appendingPathComponent("o.csv")) }
        let bad = try DataCombiner.files(in: scratch.url, options: CombineOptions(formats: [.xml]))
        do {
            _ = try await DataCombiner.combine(bad, options: CombineOptions(formats: [.xml]), to: scratch.url.appendingPathComponent("o.csv"))
            Issue.record("A folder with nothing readable in it was combined.")
        } catch let error as DataFileError {
            #expect(error.message.hasPrefix("None of the files could be read. bad.xml:"))
        }
        #expect(!FileManager.default.fileExists(atPath: scratch.url.appendingPathComponent("o.csv").path))
        // One file can stand in for a folder.
        #expect(try DataCombiner.files(in: scratch.url.appendingPathComponent("notes.txt"), options: CombineOptions()).count == 1)
    }
}

@Suite struct PDFTextTests {
    @Test func thePagesOfAPDFAreReadAsText() throws {
        let scratch = try DataScratch(), file = scratch.url.appendingPathComponent("report.pdf")
        try makeTestPDF(pages: ["The harbor report for March.\nCargo rose by a tenth.", "", "Page three names the new pilot, Ines Okafor."], at: file)
        let pages = try PDFText.pages(of: file)
        #expect(pages.count == 3 && pages[0].contains("Cargo rose by a tenth.") && pages[1].isEmpty && pages[2].contains("Ines Okafor"))

        #expect(try PDFText.files(at: file) == [file])
        try makeTestPDF(pages: ["Second."], at: scratch.url.appendingPathComponent("b 10.pdf"))
        try makeTestPDF(pages: ["First."], at: scratch.url.appendingPathComponent("b 2.PDF"))
        try scratch.write("notes.txt", "not one")
        #expect(try PDFText.files(at: scratch.url).map(\.lastPathComponent) == ["b 2.PDF", "b 10.pdf", "report.pdf"])

        // What cannot be read says why.
        func message(_ work: () throws -> Void) -> String {
            do { try work() } catch { return error.localizedDescription }
            return ""
        }
        let blank = scratch.url.appendingPathComponent("scan.pdf")
        try makeTestPDF(pages: ["", ""], at: blank)
        #expect(message { _ = try PDFText.pages(of: blank) }.contains("has no text in it"))
        #expect(message { _ = try PDFText.pages(of: try scratch.write("fake.pdf", "not a PDF")) }.contains("could not be opened as a PDF"))
        #expect(message { _ = try PDFText.files(at: try scratch.write("notes.md", "x")) } == "notes.md is not a PDF.")
        #expect(message { _ = try PDFText.files(at: scratch.url.appendingPathComponent("nowhere.pdf")) }.hasSuffix("is not there."))
        let empty = scratch.url.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        #expect(message { _ = try PDFText.files(at: empty) } == "There are no PDFs in the folder empty.")
    }

    @Test func aLongPDFIsDividedWherePagesAndParagraphsEnd() {
        let page = { (name: String, sentences: Int) in (1...sentences).map { "\(name) sentence \($0) goes on a little." }.joined(separator: " ") }
        let pages = [page("One", 4), "", page("Two", 4), page("Three", 4), page("Four", 30)]
        let parts = PDFText.parts(of: pages, limit: 330)
        // Pages that fit together stay together, and none is cut that fits by itself.
        #expect(parts[0] == pages[0] + "\n\n" + pages[2] && parts[1] == pages[3])
        #expect(parts.allSatisfy { $0.count <= 330 && !$0.isEmpty })
        // The long page is divided where sentences end, and nothing of it is lost.
        #expect(parts.dropFirst(2).dropLast().allSatisfy { $0.hasSuffix(".") && $0.hasPrefix("Four sentence") })
        #expect(parts.joined(separator: " ").split(whereSeparator: \.isWhitespace).count == pages.joined(separator: " ").split(whereSeparator: \.isWhitespace).count)
        // Everything at once when it fits, and nothing from nothing.
        #expect(PDFText.parts(of: pages, limit: 100_000).count == 1 && PDFText.parts(of: ["", ""], limit: 500).isEmpty)
        // A text without a place to divide it is cut all the same.
        #expect(PDFText.parts(of: [String(repeating: "x", count: 1000)], limit: 300).map(\.count) == [300, 300, 300, 100])
    }
}

/// The three kinds of step that work with files, as far as the setup of a workflow goes.
@Suite struct WorkflowFileStepTests {
    private func workflow(_ kinds: WorkflowStep.Kind...) -> Workflow {
        var workflow = Workflow(kind: .other)
        kinds.forEach { workflow.append($0) }
        return workflow
    }

    @Test func aStepTakesItsFilesFromTheStepBeforeItWhenThatMakesTheRightSort() {
        var chain = workflow(.makeTestData, .combineFiles)
        #expect(chain.steps[0].files == WorkflowFiles(origin: .chosen) && chain.steps[1].files == WorkflowFiles(origin: .step, stepID: chain.steps[0].id))
        #expect(chain.steps.allSatisfy { $0.texts.isEmpty && $0.pictures.isEmpty } && !chain.needsText && !chain.needsPicture && chain.placeSteps.isEmpty)
        #expect(chain.suggestedName == "Test Data, Combined" && workflow(.makeTestData).suggestedNextKind == .combineFiles && workflow(.makeTestData).suggestedName == "Test Data")
        #expect(Workflow.Kind.other.stepKinds.contains(.makeTestData) && !Workflow.Kind.images.stepKinds.contains(.combineFiles))

        // Without a step that fills a folder, the folder is chosen once. A PDF is asked for each time, since reading the same one again is of little use.
        #expect(workflow(.combineFiles).steps[0].files.origin == .chosen && workflow(.combineFiles).suggestedName == "Combined Files")
        let summary = workflow(.summarizePDF, .createPDF)
        #expect(summary.steps[0].files.origin == .asked && summary.placeSteps.map(\.id) == [summary.steps[0].id] && summary.suggestedName == "PDF Summary")
        // The summary is a text like any other: the PDF that follows prints it.
        #expect(summary.steps[1].texts == [.step(summary.steps[0].id)] && workflow(.summarizePDF).suggestedNextKind == .createPDF)
        // A PDF made earlier is the one that is read.
        let made = workflow(.writeText, .createPDF, .summarizePDF)
        #expect(made.steps[2].files == WorkflowFiles(origin: .step, stepID: made.steps[1].id) && made.fileSources(for: .summarizePDF, before: 2) == [made.steps[1].id])
        #expect(made.fileSources(for: .combineFiles, before: 2).isEmpty && made.fileSources(for: .writeText, before: 2).isEmpty)

        // When the step the files came from goes, or changes places, the folder has to be chosen. One that was chosen before is still known.
        chain.steps[1].files.path = "/data/older"
        chain.moveStep(chain.steps[1].id, by: -1)
        #expect(chain.steps.map(\.kind) == [.combineFiles, .makeTestData] && chain.steps[0].files == WorkflowFiles(origin: .chosen, path: "/data/older"))
        chain.moveStep(chain.steps[0].id, by: 1)
        #expect(chain.steps[1].files.origin == .chosen, "A folder chosen by hand is not given up for a step's")
        var other = workflow(.makeTestData, .combineFiles)
        other.removeStep(other.steps[0].id)
        #expect(other.steps[0].files == WorkflowFiles(origin: .chosen))
        // One that only ever took what the step before it made does so again when that step is back in front of it.
        var moved = workflow(.makeTestData, .combineFiles)
        moved.moveStep(moved.steps[1].id, by: -1)
        moved.moveStep(moved.steps[0].id, by: 1)
        #expect(moved.steps[1].files == WorkflowFiles(origin: .step, stepID: moved.steps[0].id))
        // A step that becomes another kind starts afresh.
        moved.setKind(.summarizePDF, ofStepAt: 1)
        #expect(moved.steps[1].files == WorkflowFiles(origin: .asked) && moved.steps[1].data.columns.isEmpty)
    }

    @Test func whatAStepStillNeedsIsSaid() {
        var chain = workflow(.makeTestData, .combineFiles, .summarizePDF)
        #expect(chain.problems(ofStepAt: 0) == ["Choose the folder the files go in."] && chain.problems(ofStepAt: 1).isEmpty && chain.problems(ofStepAt: 2).isEmpty)
        chain.steps[0].files.path = "/data/test"
        chain.steps[0].data.columns = []
        #expect(chain.problems(ofStepAt: 0) == ["Add a column."])
        chain.steps[0].files.origin = .asked
        chain.steps[1].files = WorkflowFiles(origin: .chosen, path: "  ")
        chain.steps[2].files = WorkflowFiles(origin: .chosen)
        #expect(chain.problems(ofStepAt: 1) == ["Choose the folder the files are in."] && chain.problems(ofStepAt: 2) == ["Choose the PDF, or have it asked for each time."])
        #expect(chain.placeSteps.map(\.kind) == [.makeTestData])
    }

    @Test func aModelIsNeededOnlyWhereOneHasAPart() {
        var step = WorkflowStep(kind: .makeTestData, modelPath: "/models/a.gguf", modelName: "A")
        #expect(!step.needsModel && !step.usesTextModel && !step.usesModel && !step.takesWords && step.data.columns.count == 5)
        // The model it was given is not named in a run it had no part in.
        #expect(WorkflowStepResult(step: step).modelName == nil)
        step.data.columns.append(DataColumn(kind: .written, words: "names of rivers"))
        #expect(step.needsModel && step.usesTextModel && WorkflowStepResult(step: step).modelName == "A")
        let combine = WorkflowStep(kind: .combineFiles), summary = WorkflowStep(kind: .summarizePDF)
        #expect(!combine.needsModel && !combine.usesModel && combine.data.columns.isEmpty && summary.needsModel && summary.usesTextModel && summary.takesWords)
        #expect(!summary.instruction.isEmpty && combine.instruction.isEmpty && summary.purpose == nil)
        #expect(WorkflowStep.Kind.makeTestData.output == .folder && WorkflowStep.Kind.combineFiles.output == .file && WorkflowStep.Kind.summarizePDF.output == .text)

        // Only a step that is told something in words asks for them.
        var asking = workflow(.makeTestData, .summarizePDF)
        asking.steps[0].asksEachTime = true
        asking.steps[1].asksEachTime = true
        #expect(asking.askingSteps.map(\.kind) == [.summarizePDF] && !WorkflowStepResult(step: asking.steps[0]).wasAsked)
    }

    @Test func workflowsAndRunsFromBeforeTheseStepsStillLoadAndNewOnesComeBackWhole() throws {
        let old = Data(#"{"id": "8E0B5F0A-7B1B-4F53-9C09-0B6A3F0D6F11", "kind": "writeText", "instruction": "Write"}"#.utf8)
        let step = try JSONDecoder().decode(WorkflowStep.self, from: old)
        #expect(step.files == WorkflowFiles() && step.data == TestDataOptions() && step.combine == CombineOptions())
        let run = try JSONDecoder().decode(WorkflowRun.self, from: Data(#"{"id": "8E0B5F0A-7B1B-4F53-9C09-0B6A3F0D6F11", "workflowID": "8E0B5F0A-7B1B-4F53-9C09-0B6A3F0D6F12", "date": 0}"#.utf8))
        #expect(run.places.isEmpty)

        var chain = workflow(.makeTestData, .combineFiles, .summarizePDF)
        chain.steps[0].files.path = "/data/test"
        chain.steps[0].data = TestDataOptions(fileCount: 300, minRows: 1, maxRows: 5000, format: .xml, baseName: "people",
                                              columns: [DataColumn(kind: .oneOf, words: "a, b"), DataColumn(name: "born", kind: .date, low: 3, high: 9, places: 4)])
        chain.steps[1].combine = CombineOptions(formats: [.csv, .xml], includesSubfolders: true, output: .yaml, name: "all", namesSource: true, copyFolder: "/data/out")
        let back = try JSONDecoder().decode(Workflow.self, from: try JSONEncoder().encode(chain))
        #expect(back == chain)

        var made = WorkflowRun(workflowID: chain.id, places: [chain.steps[2].id.uuidString: "/docs/Annual Report.pdf"], steps: chain.steps.map { WorkflowStepResult(step: $0) })
        made.steps[0].folderPath = "/data/test"
        made.steps[0].detail = "300 files · 16,412 rows · 1.2 MB"
        #expect(try JSONDecoder().decode(WorkflowRun.self, from: try JSONEncoder().encode(made)) == made)
        // A run that was given nothing in words is told from the others by the file it was run on, or by what it made.
        #expect(made.caption == "Say in a sentence or two what the document is, then give its main points…" || made.caption.hasPrefix("Say in a sentence"))
        made.steps[2].instruction = ""
        #expect(made.caption == "Annual Report.pdf")
        made.places = [:]
        #expect(made.caption == "300 files · 16,412 rows · 1.2 MB")
        // Done again, it is run on the same file.
        made.places = [chain.steps[2].id.uuidString: "/docs/Annual Report.pdf"]
        #expect(made.redone(from: chain.steps[2].id, in: chain)?.places == made.places)
    }

    @Test func aModelIsToldHowToSummarizeAndWhatToThinkUp() {
        let whole = WorkflowPrompts.summaryTurns(instruction: "Five bullet points.", name: "report.pdf", text: "Cargo rose by a tenth.")
        #expect(whole.map(\.role) == ["system", "user"] && whole[0].content.contains("read from the pages of a PDF") && whole[0].content.contains("do not add facts"))
        #expect(whole[1].content == "Five bullet points.\n\nThe document, “report.pdf”:\n\"\"\"\nCargo rose by a tenth.\n\"\"\"")

        let part = WorkflowPrompts.notesTurns(instruction: "Five bullet points.", name: "report.pdf", text: "Cargo rose.", part: 2, of: 7)
        #expect(part[0].content.contains("take notes on one part") && part[1].content.hasPrefix("This is part 2 of 7 of “report.pdf”.") && part[1].content.contains("Five bullet points."))
        #expect(part[1].content.hasSuffix("Part 2:\n\"\"\"\nCargo rose.\n\"\"\""))
        let last = WorkflowPrompts.summaryTurns(instruction: "Five bullet points.", name: "report.pdf", notes: ["Cargo rose.", "A pilot was hired."])
        #expect(last[0].content.contains("Do not mention the notes") && last[1].content.contains("Notes on part 2:\n\"\"\"\nA pilot was hired."))
        #expect(last[1].content.hasPrefix("The document is “report.pdf”. Five bullet points."))
        let shorter = WorkflowPrompts.summaryTurns(instruction: "Five bullet points.", name: "report.pdf", notes: ["Cargo rose."], isFinal: false)
        #expect(shorter[0].content.contains("Shorten them") && !shorter[1].content.contains("Five bullet points"))

        let values = WorkflowPrompts.valuesTurns(description: " names of dinosaurs ", column: "beast", count: 40)
        #expect(values[0].content.contains("40 different values, one to a line") && values[1].content == "The column is called “beast”. It holds: names of dinosaurs")
        // Whatever a model adds around the values is taken off, and a value is kept once.
        let answer = "<think>Dinosaurs.</think>\nHere they are:\n```\n1. Stegosaurus\n2) \"Iguanodon\",\n- Triceratops\n* stegosaurus\n\n• Allosaurus fragilis\n```"
        #expect(WorkflowPrompts.values(from: answer) == ["Stegosaurus", "Iguanodon", "Triceratops", "Allosaurus fragilis"])
        #expect(WorkflowPrompts.values(from: "  \n").isEmpty)
        #expect(WorkflowPrompts.roughTokens(of: "twelve letters") == 4 && WorkflowPrompts.roughTokens(whole) == 16 + WorkflowPrompts.roughTokens(of: whole[0].content) + WorkflowPrompts.roughTokens(of: whole[1].content))
    }
}
