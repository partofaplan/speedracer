import AppKit
import Foundation
import PDFKit
import Testing
import WebKit
@testable import SpeedRacerCore

@Suite struct MarkdownPageTests {
    @Test func theMarkdownThatModelsWriteBecomesAPage() {
        #expect(MarkdownHTML.render("# Birds\n\nThe **cardinal** is *red* and `loud`.") == "<h1>Birds</h1>\n<p>The <strong>cardinal</strong> is <em>red</em> and <code>loud</code>.</p>\n")
        #expect(MarkdownHTML.render("- one\n- two\n    - deeper\n") == "<ul><li><p>one</p>\n</li>\n<li><p>two</p>\n<ul><li><p>deeper</p>\n</li>\n</ul>\n</li>\n</ul>\n")
        #expect(MarkdownHTML.render("3. three\n4. four").hasPrefix("<ol start=\"3\"><li><p>three"))
        #expect(MarkdownHTML.render("> Said\n\n---\n\n~~gone~~") == "<blockquote><p>Said</p>\n</blockquote>\n<hr>\n<p><del>gone</del></p>\n")
        #expect(MarkdownHTML.render("```swift\nif a < b { }\n\nlet c = 1\n```") == "<pre><code>if a &lt; b { }\n\nlet c = 1</code></pre>\n")
        #expect(MarkdownHTML.render("- [ ] seeds\n- [x] water").contains("☐ seeds") && MarkdownHTML.render("- [x] water").contains("☑ water"))
        #expect(MarkdownHTML.render("").isEmpty)
    }

    @Test func tablesKeepTheirColumnsWhenCellsAreEmpty() {
        let table = MarkdownHTML.render("""
            | Bird | Seen | Note |
            |:-----|-----:|:----:|
            | Cardinal | 3 | red |
            | Wren | | |
            | | 2 | |
            """)
        let rows = table.components(separatedBy: "<tr>").dropFirst().map { $0.components(separatedBy: "</t").count - 1 }
        // Three cells in every row, and the end of the row.
        #expect(rows.count == 4 && rows.allSatisfy { $0 >= 4 }, "\(table)")
        #expect(table.contains("<th style=\"text-align:right\">Seen</th>") && table.contains("<td style=\"text-align:center\">red</td>"))
        #expect(table.contains("<tr><td></td><td style=\"text-align:right\">2</td>"))
    }

    /// A sign-up sheet has rows to write in, which macOS's reader of Markdown leaves out.
    @Test func rowsToWriteInStay() {
        let sheet = MarkdownHTML.render("| Name | Phone |\n|---|---|\n| Ana | 555-0101 |\n| | |\n|  |  |\n\nThank you.")
        #expect(sheet.components(separatedBy: "<tr>").count - 1 == 4 && sheet.contains("<p>Thank you.</p>"), "\(sheet)")
        // A header that was left empty on purpose gets nothing to show.
        let bare = MarkdownHTML.render("| | |\n|---|---|\n| Ana | 555-0101 |")
        #expect(bare.components(separatedBy: "<tr>").count - 1 <= 2 && !bare.contains("&nbsp;") && !bare.contains("\u{A0}") && bare.contains("Ana"), "\(bare)")
        // Bars in code are code.
        #expect(MarkdownHTML.render("```\n| | |\n```") == "<pre><code>| | |</code></pre>\n")
    }

    @Test func aSingleTildeStrikesNothingOut() {
        #expect(MarkdownHTML.render("For 10~20 people and 30~40 chairs") == "<p>For 10~20 people and 30~40 chairs</p>\n")
        #expect(MarkdownHTML.render("~~gone~~ and `a~b~c`") == "<p><del>gone</del> and <code>a~b~c</code></p>\n")
    }

    @Test func nothingInATextCanBecomePartOfThePage() {
        for text in ["<script>alert(1)</script>", "Hi <img src=x onerror=alert(1)> there", "<style>body { display: none }</style>", "<iframe src=\"https://example.org\"></iframe>",
                     "[click](javascript:alert(1))", "[file](file:///etc/passwd)", "`<b>`", "<div onclick=\"x()\">\n\n**bold**\n\n</div>"] {
            let page = MarkdownHTML.render(text)
            #expect(page.range(of: #"<(script|img|style|iframe|div|b|a)\b"#, options: .regularExpression) == nil, "\(page)")
        }
        #expect(MarkdownHTML.render("[Audubon](https://example.org/a?b=1&c=2)").contains("<a href=\"https://example.org/a?b=1&amp;c=2\">Audubon</a>"))
        #expect(MarkdownHTML.render("5 < 6 & \"so on\"").contains("5 &lt; 6 &amp; &quot;so on&quot;"))
        // The few tags that people use where Markdown has no sign of its own.
        #expect(MarkdownHTML.render("H<sub>2</sub>O<br>and<!-- a note --> more") == "<p>H<sub>2</sub>O<br>and more</p>\n")
        // Side by side, where macOS hands them over in one piece.
        #expect(MarkdownHTML.render("Flour<br><br>Water") == "<p>Flour<br><br>Water</p>\n")
        #expect(MarkdownHTML.render("SO<sub>4</sub><sup>2-</sup> is an ion") == "<p>SO<sub>4</sub><sup>2-</sup> is an ion</p>\n")
        let noted = MarkdownHTML.render("<!-- a note --> This sentence stays.")
        #expect(noted.contains("This sentence stays.") && !noted.contains("note"), "\(noted)")
    }

    @Test func aPageReadsFromTheSideItsTextDoes() {
        func side(_ texts: String...) -> String? {
            let page = WorkflowDocument.page(texts: texts, pictures: [], options: .init(), title: "Hi")
            return ["ltr", "rtl"].first { page.contains("<body dir=\"\($0)\">") }
        }
        #expect(side("# Hi") == "ltr" && side("") == "ltr" && side("# 鳥") == "ltr")
        // What most of it is written in counts, and not what it starts with or where its links lead.
        #expect(side("# SpeedRacer\n\nهذا برنامج للدردشة مع النماذج على جهازك.") == "rtl" && side("שלום עולם") == "rtl")
        #expect(side("مرحبا means hello in Arabic.") == "ltr")
        #expect(side("اقرأ [التقرير السنوي](https://www.example.org/publications/annual-energy-outlook.html)") == "rtl")
    }

    @Test func aPictureGoesWhereTheTextPutsIt() {
        let one = WorkflowDocument.Picture(name: "picture1", png: Data("1".utf8), description: "A \"red\" bird"), two = WorkflowDocument.Picture(name: "picture2", png: Data("2".utf8))
        func page(_ texts: [String], _ pictures: [WorkflowDocument.Picture]) -> String { WorkflowDocument.page(texts: texts, pictures: pictures, options: .init(), title: "Birds") }
        func place(_ words: String, in page: String) -> Int? { page.range(of: words).map { page.distance(from: page.startIndex, to: $0.lowerBound) } }
        let first = "data:image/png;base64,MQ==", second = "data:image/png;base64,Mg=="

        // Under the title, with any others at the end.
        let usual = page(["# Birds\n\nThe text."], [one, two])
        #expect(usual.contains("</h1>\n<figure><img src=\"\(first)\" alt=\"A &quot;red&quot; bird\"></figure>"))
        #expect(place(second, in: usual)! > place("The text.", in: usual)!)
        // Above a text without a title, and by itself without a text.
        let untitled = page(["The text."], [one])
        #expect(place(first, in: untitled)! < place("The text.", in: untitled)! && page([], [one]).contains(first))
        // Where the text names it, once.
        let named = page(["# Birds\n\nBefore.\n\n![A bird](picture2)\n\nAfter."], [one, two])
        #expect(place("Before.", in: named)! < place(second, in: named)! && place(second, in: named)! < place("After.", in: named)!)
        #expect(named.components(separatedBy: second).count == 2 && named.components(separatedBy: first).count == 2)
        // One that is made up leaves its words.
        #expect(MarkdownHTML.render("![A wren](https://example.org/wren.png)") == "<p><em>A wren</em></p>\n")
    }

    @Test func bothLooksAreWholePages() {
        let pages = WorkflowDocumentOptions.Look.allCases.map { WorkflowDocument.page(texts: ["# Hi"], pictures: [], options: .init(look: $0), title: "A < B") }
        #expect(pages.allSatisfy { $0.hasPrefix("<!DOCTYPE html>") && $0.contains("<title>A &lt; B</title>") && $0.contains("default-src 'none'") && $0.contains("<h1>Hi</h1>") })
        #expect(pages[0] != pages[1])
    }
}

@Suite struct DesignedPageTests {
    private let bird = WorkflowDocument.Picture(name: "picture1", png: Data("1".utf8), description: "A bird")
    private let source = "data:image/png;base64,MQ=="
    private let style = "<style>body { color: black; } h1 { color: navy; } p { margin: 1em; } td { padding: 2px; }</style>"

    private func page(_ html: String, _ pictures: [WorkflowDocument.Picture] = []) -> (html: String, note: String?) {
        WorkflowDocument.page(designed: html, pictures: pictures, options: .init(), title: "Birds")
    }

    @Test func aGoodPageIsPrintedAsItIs() {
        let made = page("<!DOCTYPE html><html><head><title>B</title>\(style)</head><body><h1>Birds</h1><img class=\"wide\" src=\"picture1\"></body></html>", [bird])
        #expect(made.note == nil && made.html.contains(style) && made.html.contains("<img class=\"wide\" src=\"\(source)\">"))
        // The lock comes before anything the model wrote.
        #expect(made.html.range(of: "default-src 'none'")!.lowerBound < made.html.range(of: "<title>B")!.lowerBound)
    }

    @Test func whatWouldLoadOrRunIsTakenOut() {
        let made = page("""
            <!DOCTYPE html><html><head><base href="https://example.org/">\(style)<style>@import url("https://example.org/a.css"); @page { size: A3; margin: 0 }
            .hero { min-height: 100vh; height:calc(100vh - 2rem); position: fixed; background: url('https://example.org/b.png') } .x { background: url(picture1.png); max-height: 4in }</style>
            <link rel="stylesheet" href="https://example.org/c.css"><script src="https://example.org/d.js"></script><script>document.title = "</p>"</script>
            <meta http-equiv="refresh" content="0; url=https://example.org/"></head>
            <body><iframe src="https://example.org/e"></iframe><form action="https://example.org/f"><p>Text</p></form><object data="g"></object></body></html>
            """, [bird])
        #expect(!made.html.contains("example.org") && made.html.range(of: #"(?i)<(script|link|iframe|form|object|base)\b"#, options: .regularExpression) == nil, "\(made.html)")
        #expect(!made.html.contains("vh") && !made.html.contains("fixed") && !made.html.contains("@page") && made.html.contains("max-height: 4in") && made.html.contains("<p>Text</p>"))
        #expect(made.html.contains("url(\(source))") && made.note == nil)
    }

    /// The address of a set of fonts has semicolons in it. What was left of it would take the next rule along, which is often the one with the colors.
    @Test func whatIsTakenOutOfTheStylesTakesNothingAlong() {
        for address in ["url('https://fonts.example.org/css2?family=Inter:wght@400;600;700&display=swap')", "url(\"https://fonts.example.org/css2?family=Inter:wght@400;600\")",
                        "url(https://fonts.example.org/css2?family=Inter:wght@400;600)", "\"https://fonts.example.org/css2?family=Inter:wght@400;600\" screen"] {
            let made = page("<html><head><style>@import \(address); :root { --accent: #b00; } h1 { color: var(--accent); } p { margin: 1em; }</style></head><body><h1>Birds</h1></body></html>")
            #expect(made.html.contains("<style> :root { --accent: #b00; } h1") && !made.html.contains("600") && made.note == nil, "\(made.html)")
        }
        // Margins of the page's own would have the text run to the edge of the paper, and over the page numbers.
        let made = page("<html><head><style>@page { size: A4; margin: 0; @bottom-center { content: counter(page) } } h1 { color: red } h2 { color: red } p { margin: 1em }</style></head><body><h1>Birds</h1></body></html>")
        #expect(made.html.contains("<style> h1 { color: red }") && !made.html.contains("counter(page)"), "\(made.html)")
    }

    @Test func aPictureIsPlacedHoweverThePageShowsIt() {
        let made = page("""
            <html><head>\(style)</head><body><div style="height: 3in; background-image: url('picture1')"></div><img loading="lazy" src="picture1" srcset="picture1 2x" sizes="100vw" alt="A bird">
            <svg><rect fill="url(#blue)"/><path style="marker-end: url(#arrow)"/></svg></body></html>
            """, [bird])
        // Quotation marks around the address would end the attribute that the style is in.
        #expect(made.html.contains("style=\"height: 3in; background-image: url(\(source))\"") && made.html.contains("<img src=\"\(source)\" alt=\"A bird\">"), "\(made.html)")
        #expect(made.html.contains("fill=\"url(#blue)\"") && made.html.contains("marker-end: url(#arrow)") && made.note == nil)
    }

    /// Paper is about as narrow as what counts as a phone. Two columns would become one.
    @Test func paperIsNoPhone() {
        func rules(_ query: String) -> String { page("<html><head><style>@media \(query) { .columns { color: red } } h1 { color: navy } p { margin: 1em }</style></head><body><p>Text</p></body></html>").html }
        #expect(rules("(max-width: 768px)").contains("@media (max-width: 0) {") && rules("screen and (max-width:40em)").contains("@media screen and (max-width: 0) {"))
        #expect(rules("(min-width: 48rem)").contains("@media (min-width: 0) {") && rules("(min-width: 601px) and (max-width: 899px)").contains("@media (min-width: 0) and (max-width: 0) {"))
        // What is for something wider than paper stays out, and what is for all but that stays in.
        #expect(rules("(min-width: 1200px)").contains("@media (min-width: 1200px) {") && rules("(max-width: 1024px)").contains("@media (max-width: 1024px) {"))
        #expect(rules("print").contains("@media print {"))
    }

    @Test func aPageMayTalkAboutStyles() {
        let words = "Write position: sticky, height: 100vh and url(hero.jpg)."
        let made = page("<html><head>\(style)</head><body><p>\(words)</p><p style=\"position: fixed; height: 100vh; color: red\">Red</p><details><summary>More</summary>Words</details></body></html>")
        #expect(made.html.contains("<p>\(words)</p>") && made.html.contains("<p style=\"position: static; height: 851px; color: red\">") && made.html.contains("<details open>"), "\(made.html)")
    }

    @Test func picturesAreAddedWhenLeftOutAndTakenOutWhenMadeUp() {
        let left = page("<html><head>\(style)</head><body><p>Text</p></body></html>", [bird])
        #expect(left.html.range(of: source)!.lowerBound > left.html.range(of: "<p>Text</p>")!.lowerBound && left.html.range(of: source)!.lowerBound < left.html.range(of: "</body>")!.lowerBound)
        #expect(left.note?.contains("left out a picture") == true)
        let made = page("<html><head>\(style)</head><body><img src=\"https://example.org/wren.png\"><img src='./images/Picture 1.jpg'></body></html>", [bird])
        #expect(made.html.contains(source) && !made.html.contains("wren") && made.note == "A picture the model made up was taken out.")
    }

    @Test func aPageWithoutStylingOfItsOwnGetsTheAppsLook() {
        let own = "border-collapse: collapse"
        let bare = page("<div><h1>Birds</h1><p>Text</p></div>")
        #expect(bare.html.hasPrefix("<!DOCTYPE html>") && bare.html.contains("<div><h1>Birds</h1>") && bare.html.contains(own) && bare.note?.contains("next to no styling") == true)
        let library = page("<html><head><script src=\"https://cdn.tailwindcss.com\"></script>\(style)</head><body class=\"p-8\"><p>Text</p></body></html>")
        #expect(library.html.contains(own) && library.note?.contains("library from the web") == true)
        #expect(!page("<html><head>\(style)</head><body></body></html>").html.contains(own))
    }

    @Test func dollarsAndBackslashesSurvive() {
        // Both mean something in the replacement half of a regular expression.
        let made = page("<html><head>\(style)</head><body><p>It costs $1 or $20, see C:\\birds\\1</p><img src=\"picture1\"></body></html>", [bird])
        #expect(made.html.contains("It costs $1 or $20, see C:\\birds\\1"))
    }
}

/// Pages printed to real files. macOS draws them, and the rules that shut them off from the network are kept in the data folder, so this needs a scratch one.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPEEDRACER_HOME"] != nil), .serialized)
struct PDFMakerTests {
    private let folder: URL

    init() throws {
        // Printing needs an application, though nothing of it is shown.
        NSApplication.shared.setActivationPolicy(.prohibited)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func pages(_ document: PDFDocument) -> [String] { (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" } }

    /// Prints a page and opens the file.
    private func printed(_ html: String) async throws -> (document: PDFDocument, note: String?) {
        let options = WorkflowDocumentOptions(paper: .letter), file = folder.appendingPathComponent("\(UUID().uuidString).pdf")
        let made = try await PDFMaker.make(html: html, options: options, title: "Test", to: file)
        return (try #require(PDFDocument(url: file)), made.note)
    }

    private func page(_ text: String) -> String { WorkflowDocument.page(texts: [text], pictures: [], options: .init(paper: .letter), title: "Test") }

    /// A page as a model might design it.
    private func designed(_ body: String, style: String = "") -> String {
        let style = "<style>body { font: 11pt Helvetica; } h1 { color: navy; } p { margin: 1em 0; } \(style)</style>"
        return WorkflowDocument.page(designed: "<html><head>\(style)</head><body>\(body)</body></html>", pictures: [], options: .init(paper: .letter), title: "Test").html
    }

    /// The letters and digits in a file. Where a long word breaks is up to the printer.
    private func letters(_ document: PDFDocument) -> String { (document.string ?? "").filter { !$0.isWhitespace } }

    @Test func aShortTextIsOnePageOfTheRightSize() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = try #require(Self.square())
        for (paper, look) in [(WorkflowDocumentOptions.Paper.letter, WorkflowDocumentOptions.Look.modern), (.a4, .classic)] {
            let options = WorkflowDocumentOptions(look: look, paper: paper), file = folder.appendingPathComponent("New Folder/\(paper.rawValue).pdf")
            let page = WorkflowDocument.page(texts: ["# Birds of Ohio\n\nThe cardinal is the state bird."], pictures: [.init(name: "picture1", png: png)], options: options, title: "Birds of Ohio")
            let made = try await PDFMaker.make(html: page, options: options, title: "Birds of Ohio", to: file)
            #expect(made == PDFMaker.Result(pageCount: 1, note: nil))
            let document = try #require(PDFDocument(url: file)), text = document.string ?? ""
            #expect(text.contains("Birds of Ohio") && text.contains("The cardinal is the state bird.") && !text.contains("1\n"))
            // macOS knows A4 to a fraction of a point.
            let size = document.page(at: 0)?.bounds(for: .mediaBox).size ?? .zero
            #expect(abs(size.width - paper.size.width) < 1 && abs(size.height - paper.size.height) < 1, "\(size)")
            // The file says what it is, and nothing about who made it on which Mac.
            let details = document.documentAttributes ?? [:]
            #expect(details[PDFDocumentAttribute.titleAttribute] as? String == "Birds of Ohio" && details[PDFDocumentAttribute.creatorAttribute] as? String == "SpeedRacer")
            #expect(details[PDFDocumentAttribute.authorAttribute] == nil)
            let raw = String(decoding: try Data(contentsOf: file), as: Unicode.ASCII.self)
            #expect(!raw.contains(NSUserName()) && !raw.contains("/Users/"))
        }
    }

    @Test func aLongTextIsNumberedAndNoHeadingIsLeftBehind() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var dice = SystemRandomNumberGenerator()
        // Parts of every length, so that headings land everywhere on a page.
        let parts = (1...60).map { number in "## Part \(number)\n\n" + Array(repeating: "The cardinal sings from the top of the oak in every season.", count: Int.random(in: 1...9, using: &dice)).joined(separator: " ") }
        let options = WorkflowDocumentOptions(paper: .letter), file = folder.appendingPathComponent("long.pdf")
        let page = WorkflowDocument.page(texts: ["# Long\n\n" + parts.joined(separator: "\n\n") + "\n\nThese are the closing words."], pictures: [], options: options, title: "Long")
        let made = try await PDFMaker.make(html: page, options: options, title: "Long", to: file)
        let document = try #require(PDFDocument(url: file)), pages = pages(document)
        #expect(made.pageCount == pages.count && pages.count > 3 && made.note == nil && pages.last?.contains("These are the closing words.") == true)
        for (index, page) in pages.enumerated() {
            var lines = page.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            #expect(lines.contains("\(index + 1)"), "page \(index + 1) has no number")
            lines.removeAll { $0 == "\(index + 1)" }
            #expect(lines.last?.hasPrefix("Part ") == false, "page \(index + 1) ends with a heading")
        }
        let everything = pages.joined(separator: "\n")
        #expect((1...60).allSatisfy { everything.contains("Part \($0)\n") })

        let plain = try await PDFMaker.make(html: page, options: WorkflowDocumentOptions(paper: .letter, numbersPages: false), title: "Long", to: file)
        let unnumbered = self.pages(try #require(PDFDocument(url: file)))
        #expect(plain.pageCount == made.pageCount && unnumbered.enumerated().allSatisfy { index, page in !page.components(separatedBy: "\n").contains("\(index + 1)") })
    }

    /// A page asks for things in every way it can. None of it may leave this Mac, and to know that this would be noticed
    /// the same page is first shown by a plain web view, which does ask.
    @Test func nothingIsFetchedForAPage() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer { _ in (200, ["Content-Type": "text/css"], "p { color: red }") }
        func page(_ mark: String) -> String {
            let base = "http://127.0.0.1:\(server.port)/\(mark)"
            return """
                <!DOCTYPE html><html><head><link rel="stylesheet" href="\(base)/link.css"><style>@import url("\(base)/import.css"); p { background: url("\(base)/background.png") }
                @font-face { font-family: Away; src: url("\(base)/font.woff") } p { font-family: Away }</style><script src="\(base)/script.js"></script>
                <script>new Image().src = "\(base)/run.png"; fetch("\(base)/fetch")</script><link rel="preload" as="image" href="\(base)/preload.png"></head>
                <body><p>Text to print.</p><img src="\(base)/picture.png"><iframe src="\(base)/frame.html"></iframe><object data="\(base)/object.svg"></object>
                <video src="\(base)/film.mp4" poster="\(base)/poster.png"></video><embed src="\(base)/embed.pdf"></body></html>
                """
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let plain = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 800), configuration: configuration)
        plain.loadHTMLString(page("open"), baseURL: nil)
        // One of each kind: a picture, a style and what a script asks for.
        let kinds: Set = ["/open/picture.png", "/open/link.css", "/open/run.png"]
        for _ in 0..<400 where !kinds.isSubset(of: server.requests.map(\.path)) { try await Task.sleep(for: .milliseconds(50)) }
        plain.stopLoading()
        #expect(kinds.isSubset(of: server.requests.map(\.path)), "\(server.requests.map(\.path))")

        let file = folder.appendingPathComponent("shut.pdf")
        // The bare page, without the lock that the app's own pages carry, so that the printer's is the only one.
        _ = try await PDFMaker.make(html: page("shut"), options: WorkflowDocumentOptions(), title: "Shut", to: file)
        // And one that would send the reader elsewhere.
        let away = "<meta http-equiv=\"refresh\" content=\"0; url=http://127.0.0.1:\(server.port)/shut/away\"><p>Text to print.</p>"
        _ = try await PDFMaker.make(html: away, options: WorkflowDocumentOptions(), title: "Shut", to: folder.appendingPathComponent("away.pdf"))
        try await Task.sleep(for: .milliseconds(500))
        #expect(!server.requests.contains { $0.path.hasPrefix("/shut") }, "\(server.requests.map(\.path).filter { $0.hasPrefix("/shut") })")
        #expect(PDFDocument(url: file)?.string?.contains("Text to print.") == true)
    }

    /// macOS shrinks a page that is too wide only so far, and cuts off the rest.
    @Test func nothingIsCutOffAtTheEdge() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let words = "These are ordinary words above it."
        func height(of text: String, in document: PDFDocument) throws -> CGFloat {
            let found = try #require(document.findString(text, withOptions: []).first)
            return found.bounds(for: try #require(found.pages.first)).height
        }
        let usual = try height(of: "ordinary", in: try await printed(page(words)).document)
        for count in [8, 15, 30] {
            let heads = (1..<count).map { "Month \($0)" } + ["Finalcolumn"], figures = (1..<count).map { "\($0),234,567" } + ["Finalfigure"]
            let made = try await printed(page("\(words)\n\n| \(heads.joined(separator: " | ")) |\n|\(String(repeating: "---|", count: count))\n| \(figures.joined(separator: " | ")) |"))
            let text = letters(made.document)
            #expect(text.contains("Finalcolumn") && text.contains("Finalfigure") && made.note == nil, "\(count) columns: \(text)")
            // The table is made smaller by itself.
            #expect(abs(try height(of: "ordinary", in: made.document) - usual) < 0.5)
        }

        let command = "docker run --interactive --tty --name builder " + (1...12).map { "--env NAME_\($0)=value" }.joined(separator: " ") + " finalcommand"
        let address = "https://example.org/publications/" + (1...30).map { "chapter-\($0)-of-the-report" }.joined(separator: "_") + "/finaladdress"
        let cards = (1...9).map { "<div style=\"min-width: 220px; border: 1px solid\">Card \($0)</div>" }.joined() + "<div>Finalcard</div>"
        for (body, last) in [("<pre>\(command)</pre>", "finalcommand"), ("<p>See \(address)</p>", "finaladdress"), ("<div style=\"display: flex; gap: 8px\">\(cards)</div>", "Finalcard"),
                             ("<div style=\"height: 2in; overflow: auto\">\((1...60).map { "<p>Line \($0)</p>" }.joined())<p>Finalline</p></div>", "Finalline"),
                             ("<div style=\"width: 2400px\">\((1...300).map { "word\($0)" }.joined(separator: " ")) finalword</div>", "finalword")] {
            let made = try await printed(designed("<h1>Guide</h1>\(body)<p>\(words)</p>"))
            #expect(letters(made.document).contains(last) && letters(made.document).contains("wordsaboveit.") && made.note == nil, "\(last): \(made.document.string ?? "")")
            #expect(made.document.pageCount <= 4, "\(last): \(made.document.pageCount) pages")
        }
    }

    /// A table that is too wide for its card gets smaller, and code goes on the next line. Neither may run over the card beside it.
    @Test func whatIsInACardStaysInIt() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let table = "<table><tr>" + (1...6).map { "<td>Tomatoes\($0)</td>" }.joined() + "<td>Lastcell</td></tr></table>"
        let code = "<pre>let result = try await maker.print(page, on: paper, with: options, and: more) // Lastcell</pre>"
        func cards(_ first: String, _ second: String) -> String { "<div class=\"cards\"><div class=\"card\">\(first)</div><div class=\"card\">\(second)</div></div>" }
        for (name, body) in [("a table", cards(table, "Nextcard")), ("code", cards(code, "Nextcard")), ("cards in a card", cards(cards(table, "Words"), "Nextcard"))] {
            let made = try await printed(designed(body, style: ".cards { display: grid; grid-template-columns: 1fr 1fr; gap: 16px; } .card { border: 1px solid; padding: 12px; } td { padding: 6px; } pre { white-space: pre; }"))
            let page = try #require(made.document.page(at: 0))
            let last = try #require(made.document.findString("Lastcell", withOptions: []).first).bounds(for: page), next = try #require(made.document.findString("Nextcard", withOptions: []).first).bounds(for: page)
            #expect(last.maxX < next.minX && next.maxX < 560 && made.note == nil, "\(name): \(last), \(next)")
        }
    }

    /// Models like to draw sheets of paper on a page, with margins and on a desk of some color.
    @Test func aPartAsTallAsPaperIsOneSheet() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let cover = try await printed(designed("<div class=\"cover\"><h1>Birds</h1><p>Of Ohio</p></div>", style: ".cover { min-height: 11in; padding: 40px; background: #eef; }"))
        #expect(cover.document.pageCount == 1)
        let after = try await printed(designed("<p>Before</p><div class=\"full\"><h2>Whole</h2></div><p>After</p>", style: "body { padding: 2em; } .full { height: 11in; }"))
        #expect(pages(after.document).map { $0.components(separatedBy: "\n")[0] } == ["Before", "Whole", "After"], "\(pages(after.document))")

        let text = Array(repeating: "The cardinal sings from the top of the oak in every season.", count: 45).joined(separator: " ")
        for style in ["section { height: 11in; break-after: page; } section:last-child { break-after: auto; }",
                      "section { min-height: 11in; margin: 20px 0; page-break-after: always; }",
                      "body { background: #ccc; padding: 20px; } section { width: 210mm; min-height: 297mm; padding: 20mm; margin: 0 auto 10mm; background: white; box-sizing: border-box; }",
                      "body { background: #ccc; display: flex; flex-direction: column; align-items: center; gap: 20px; } section { width: 8.5in; height: 11in; padding: 1in; box-sizing: border-box; background: white; }",
                      "section { max-width: 8.5in; min-height: 11in; padding: 0.75in; margin: 0 auto; break-before: page; }"] {
            let sheets = try await printed(designed((1...3).map { "<section><h1>Sheet \($0)</h1><p>\(text)</p></section>" }.joined(), style: style))
            #expect(sheets.document.pageCount == 3 && pages(sheets.document).enumerated().allSatisfy { $1.contains("Sheet \($0 + 1)") } && sheets.note == nil, "\(style): \(pages(sheets.document).map { $0.prefix(20) })")
        }
    }

    /// macOS splits grids and flexboxes anywhere, even through a line of cards.
    @Test func cardsStayInOnePiece() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let cards = (1...24).map { "<div class=\"card\"><h3>Start\($0).</h3><p>" + Array(repeating: "The cardinal sings.", count: 3 + $0 * 7 % 11).joined(separator: " ") + "</p><p>End\($0).</p></div>" }.joined()
        for layout in ["display: grid; grid-template-columns: 1fr 1fr; gap: 12px", "display: grid; grid-template-columns: repeat(3, 1fr); grid-template-rows: repeat(8, 1fr)", "display: grid; gap: 1em",
                       "display: flex; flex-wrap: wrap; gap: 12px", "display: flex; flex-direction: column; align-items: center"] {
            let made = try await printed(designed("<h1>Cards</h1><div class=\"cards\">\(cards)</div><p>After them</p>",
                                                  style: ".cards { \(layout); counter-reset: card; } .card { border: 1px solid green; padding: 8px; width: 170px; } .card:first-child { grid-column: 1 / -1; } .card::after { counter-increment: card; content: 'Number' counter(card) '.'; }"))
            let pages = pages(made.document)
            #expect(pages.count > 1 && made.note == nil && pages.last?.contains("After them") == true)
            for number in 1...24 {
                let page = pages.first { $0.contains("Start\(number).") }
                #expect(page?.contains("End\(number).") == true && page?.contains("Number\(number).") == true, "\(layout): card \(number)")
            }
        }
    }

    /// Pages are often built as one flexbox or grid from top to bottom, in which macOS keeps nothing together.
    @Test func headingsStayWithTheirTextInAColumnToo() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let parts = (1...40).map { "<section><h2>Part \($0)</h2><p>" + Array(repeating: "The cardinal sings from the top of the oak in every season.", count: 1 + $0 * 5 % 9).joined(separator: " ") + "</p></section>" }.joined()
        for layout in ["display: flex; flex-direction: column; gap: 10px", "display: grid; gap: 1rem"] {
            let made = try await printed(designed("<main>\(parts)</main>", style: "main { \(layout) }"))
            let pages = pages(made.document)
            #expect(pages.count > 2 && made.note == nil)
            for (index, page) in pages.enumerated() {
                let last = page.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty && $0 != "\(index + 1)" }
                #expect(last?.hasPrefix("Part ") == false, "\(layout): page \(index + 1) ends with a heading")
            }
        }
    }

    /// What is not split goes to the next page as a whole, and the heading above it has to come along.
    @Test func headingsStayWithWhateverFollowsThem() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let line = "The cardinal sings from the top of the oak in every season of the year. "
        func card(_ end: String) -> String { "<div class=\"card\">" + String(repeating: "<p>\(line)\(line)</p>", count: 4) + "<p>\(end)</p></div>" }
        let things: [(String, (Int) -> String)] = [
            ("a box", { card("Thing\($0).") }), ("a row of boxes", { "<div class=\"row\">\(card("Thing\($0)."))\(card(""))</div>" }), ("a box in a section", { "<section>\(card("Thing\($0)."))</section>" }),
            ("a picture", { "<p><svg width=\"400\" height=\"240\"><rect width=\"400\" height=\"240\" fill=\"teal\"/></svg><br>Thing\($0).</p>" }),
            ("code", { "<pre>" + String(repeating: "let bird = 1\n", count: 14) + "Thing\($0).</pre>" }),
            ("a table", { "<table>" + String(repeating: "<tr><td>Cardinal</td><td>Red</td></tr>", count: 8) + "<tr><td>Thing\($0).</td></tr></table>" }),
            ("a line and a box", { "<p>A few words.</p>\(card("Thing\($0)."))" })]
        for (name, thing) in things {
            let parts = (1...20).map { "<h2>Part\($0).</h2>\(thing($0))<p>" + String(repeating: line, count: 1 + $0 * 5 % 7) + "</p>" }.joined()
            let made = try await printed(designed(parts, style: ".card { border: 1px solid green; padding: 8px; } .row { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }"))
            let pages = pages(made.document)
            #expect(pages.count > 4 && made.note == nil)
            for number in 1...20 { #expect(pages.contains { $0.contains("Part\(number).") && $0.contains("Thing\(number).") }, "\(name): part \(number)") }
        }
        // Not every heading needs the one after it, though.
        let short = try await printed(page("# Many\n\n" + (1...80).map { "## Part\($0).\n\nA few words." }.joined(separator: "\n\n")))
        #expect(pages(short.document).first?.contains("Part5.") == true)
    }

    /// macOS splits the rows of a table as well, between two lines of a cell.
    @Test func tableRowsStayInOnePiece() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let rows = (1...50).map { row in (0..<3).map { "Start\(row). " + String(repeating: "The cardinal sings. ", count: 1 + (row * 7 + $0 * 5) % 13) + "End\(row)." } }
        let own = page("| A | B | C |\n|---|---|---|\n" + rows.map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n"))
        let boxed = designed("<table>" + rows.map { "<tr><td>" + $0.joined(separator: "</td><td>") + "</td></tr>" }.joined() + "</table>", style: "table { border-collapse: collapse; } td { border: 1px solid green; padding: 8px; }")
        for (name, html) in [("own", own), ("boxed", boxed)] {
            let made = try await printed(html), pages = pages(made.document)
            #expect(pages.count > 2 && made.note == nil)
            for row in 1...50 { #expect(pages.filter { $0.contains("Start\(row).") || $0.contains("End\(row).") }.count == 1, "\(name): row \(row)") }
        }
    }

    /// What a page looks like comes from sizes that depend on one another, and making it fit must not undo them.
    @Test func aDesignKeepsItsShape() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // Bars that are a share of their chart, which has labels below it.
        let chart = try await printed(designed("<div class=\"chart\"><div class=\"bar\"><b>Spring</b></div></div><p>Text</p>", style: ".chart { height: 200px; display: flex; align-items: flex-end } .bar { width: 200px; height: 80%; background: #f00; position: relative } b { position: absolute; bottom: -20px }"))
        let drawing = try #require(chart.document.page(at: 0)?.thumbnail(of: CGSize(width: 612, height: 792), for: .mediaBox).tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let color = try #require(drawing.colorAt(x: drawing.pixelsWide * 100 / 612, y: drawing.pixelsHigh * 120 / 792)?.usingColorSpace(.deviceRGB))
        #expect(color.redComponent > 0.8 && color.greenComponent < 0.3 && chart.note == nil, "\(color)")

        // Columns are not so narrow that words break, and prices that float beside a dish are not taken for lost.
        let days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"].map { "<div class=\"day\"><h3>\($0)</h3>Volunteering</div>" }.joined()
        let week = try await printed(designed("<div class=\"week\">\(days)</div><p>Tomato soup<span style=\"float: right\">$9</span></p><p>The end</p>", style: ".week { display: grid; grid-template-columns: repeat(7, 1fr); gap: 8px } .day { padding: 8px; border: 1px solid }"))
        #expect(pages(week.document).count == 1 && pages(week.document)[0].contains("Wednesday") && pages(week.document)[0].contains("Volunteering") && week.note == nil, "\(pages(week.document))")

        // A screen's worth of height is a sheet's.
        let cover = try await printed(designed("<div class=\"cover\">Cover</div><p>Text</p>", style: ".cover { height: 100vh; background: #fea }"))
        #expect(pages(cover.document) == ["Cover\n1", "Text\n2"], "\(pages(cover.document))")
    }

    @Test func aPageWithNothingOnItIsLeftOut() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = try await printed(designed("<p>First</p><div style=\"height: 9in\"></div><p style=\"break-before: page\">&nbsp;</p><p style=\"break-before: page\">Last</p><div style=\"height: 12in\"></div>"))
        #expect(pages(made.document) == ["First\n1", "Last\n2"], "\(pages(made.document))")
        // One with only a line on it has something on it.
        let line = try await printed(designed("<p>First</p><div style=\"break-before: page; border-top: 1px solid #ccc; height: 1in\"></div>"))
        #expect(line.document.pageCount == 2)
    }

    @Test func wordsThatDidNotMakeItOntoPaperAreNamed() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let faint = try await printed(designed("<p>These words are here, <span style=\"opacity: 0\">invisible</span> ones are not.</p><p>And this is how the page ends.</p>"))
        #expect(faint.note == "Not found in the file: “invisible”. Check whether something was cut off.")
        let end = try await printed(designed("<p>These words are here.</p><p style=\"opacity: 0\">These are not</p>"))
        #expect(end.note?.hasPrefix("Its last words were not found") == true)
        // A rule for paper that hides something is no loss.
        #expect(try await printed(designed("<p class=\"tip\">Press the button</p><p>This is the text.</p>", style: "@media print { .tip { display: none; } }")).note == nil)
    }

    @Test func whatOpensOrMovesOnAScreenIsOnPaper() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = try await printed(designed("<p class=\"late\">Fadesin</p><details><summary>More</summary><p>Foldedaway</p></details>",
                                              style: "@keyframes show { from { opacity: 0 } to { opacity: 1 } } .late { opacity: 0; animation: show 20s 1s forwards; }"))
        #expect(letters(made.document).contains("Fadesin") && letters(made.document).contains("Foldedaway"), "\(letters(made.document))")
    }

    @Test func linksCanBeClicked() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let filler = Array(repeating: "The cardinal sings from the top of the oak.", count: 160).joined(separator: " ")
        let made = try await printed(page("See the [energy report](https://example.org/report?a=1&b=2).\n\n\(filler)\n\nWrite to [the authors](mailto:authors@example.org)."))
        let links = (0..<made.document.pageCount).flatMap { index in
            (made.document.page(at: index)?.annotations ?? []).compactMap { link in link.url.map { ($0.absoluteString, made.document.page(at: index)?.selection(for: link.bounds)?.string ?? "") } }
        }
        #expect(links.map(\.0) == ["https://example.org/report?a=1&b=2", "mailto:authors@example.org"], "\(links)")
        // Each lies on its own words.
        #expect(links.first?.1.contains("energy report") == true && links.last?.1.contains("the authors") == true, "\(links)")
        #expect(made.document.pageCount > 1)
    }

    /// A file gives some signs back as others that look the same, which is no sign of anything missing.
    @Test(arguments: ["# 太陽光発電\n\n太陽光発電は、日本で最も早く成長している電源です。費用は十年で半分になりました。",
                      "# 太阳能\n\n太阳能是增长最快的能源。成本在十年内下降了一半。",
                      "# Ηλιακή ενέργεια\n\nΗ ηλιακή ενέργεια είναι η ταχύτερα αναπτυσσόμενη πηγή.",
                      "# الطاقة الشمسية\n\nالطاقة الشمسية هي أسرع مصادر الطاقة نموًا في العالم."]) func aWholeTextGetsNoWarning(_ text: String) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = try await printed(page(text))
        #expect(made.note == nil && made.document.pageCount == 1)
    }

    /// The files that are printed to on the way.
    private static func scratchFiles() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix("speedracer-") && $0.hasSuffix(".pdf") })
    }

    /// The printer goes on for a while after it was called off, and then reports to whoever asked for the page.
    @Test func aPrintCanBeStoppedAtAnyMoment() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let before = Self.scratchFiles(), file = folder.appendingPathComponent("stopped.pdf")
        let text = (1...150).map { "## Part \($0)\n\n" + Array(repeating: "The cardinal sings from the top of the oak in every season.", count: 22).joined(separator: " ") }.joined(separator: "\n\n")
        let page = page(text), clock = ContinuousClock()
        #expect(try await PDFMaker.make(html: page, options: .init(paper: .letter), title: "Whole", to: file).pageCount > 40)
        // A little later each time, until it is done before it is stopped.
        var delay = Duration.zero, stopped = 0, isDone = false
        while !isDone, delay < .seconds(5) {
            try? FileManager.default.removeItem(at: file)
            let task = Task { try await PDFMaker.make(html: page, options: .init(paper: .letter), title: "Stopped", to: file) }
            try await Task.sleep(for: delay)
            let stop = clock.now
            task.cancel()
            switch await task.result {
            case .failure(let error):
                #expect(error is CancellationError)
                stopped += 1
                #expect(!FileManager.default.fileExists(atPath: file.path))
            case .success: isDone = true
            }
            #expect(clock.now - stop < .seconds(1), "stopping after \(delay) took \(clock.now - stop)")
            delay += max(.milliseconds(35), delay / 8)
        }
        #expect(stopped > 5)
        // Nothing is left of any of them, and the next one is not held up. Files that turn up later belong to someone else who is printing.
        var left = Self.scratchFiles().subtracting(before)
        for _ in 0..<400 where !left.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            left.formIntersection(Self.scratchFiles())
        }
        #expect(left.isEmpty)
        #expect(try await PDFMaker.make(html: "<p>Hi</p>", options: .init(), title: "Next", to: file).pageCount == 1)
    }

    /// A small picture of one color.
    private static func square() -> Data? {
        guard let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        for x in 0..<64 { for y in 0..<64 { picture.setColor(NSColor(deviceRed: 0.8, green: 0.1, blue: 0.1, alpha: 1), atX: x, y: y) } }
        return picture.representation(using: .png, properties: [:])
    }
}
