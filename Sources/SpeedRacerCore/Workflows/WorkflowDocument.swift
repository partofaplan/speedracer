import Foundation

/// Builds the web pages that PDFs are printed from.
///
/// Everything a page shows is inside it: text a model wrote is turned into plain HTML with nothing of its own let
/// through, and pictures are written into the page. `PDFMaker` then prints it with no way out to the network.
public enum WorkflowDocument {
    public struct Picture: Equatable, Sendable {
        /// What a page calls it, such as "picture1".
        public var name: String
        public var png: Data
        /// Words for someone who cannot see it.
        public var description: String

        public init(name: String, png: Data, description: String = "") {
            self.name = name
            self.png = png
            self.description = description
        }

        fileprivate var source: String { "data:image/png;base64," + png.base64EncodedString() }
        fileprivate var element: String { "<img src=\"\(source)\" alt=\"\(MarkdownHTML.escaped(description))\">" }
        fileprivate var figure: String { "<figure>\(element)</figure>" }
    }

    /// The names pictures are given, in order, for a page or a text to place them by.
    public static func pictureName(_ index: Int) -> String { "picture\(index + 1)" }

    // MARK: The app's own layout

    /// A page in one of the app's looks: the texts one after another, the first picture under the title and the others at the end.
    /// A text that names a picture, as in `![](picture1)`, gets it there instead.
    public static func page(texts: [String], pictures: [Picture], options: WorkflowDocumentOptions, title: String) -> String {
        var placed = Set<String>()
        var parts = texts.map { text in
            MarkdownHTML.render(text) { name in
                guard let picture = pictures.first(where: { isName($0.name, name) }) else { return nil }
                placed.insert(picture.name)
                return picture.element
            }
        }
        var rest = pictures.filter { !placed.contains($0.name) }
        if !rest.isEmpty, let first = parts.first {
            let picture = rest.removeFirst()
            // Under the title when the text starts with one, and above the text otherwise.
            let title = first.hasPrefix("<h1>") ? first.range(of: "</h1>") : nil
            let place = title?.upperBound ?? first.startIndex
            parts[0] = first[..<place] + "\n" + picture.figure + first[place...]
        }
        return page(body: (parts + rest.map(\.figure)).joined(separator: "\n"), style: style(options.look), title: title, isRightToLeft: WorkflowText.isRightToLeft(texts))
    }

    private static func page(body: String, style: String, title: String, isRightToLeft: Bool) -> String {
        """
        <!DOCTYPE html>
        <html lang="und"><head>
        \(lockedHead)
        <title>\(MarkdownHTML.escaped(title))</title>
        <style>\(style)</style>
        </head><body dir="\(isRightToLeft ? "rtl" : "ltr")">
        \(body)
        </body></html>
        """
    }

    // MARK: A page a model designed

    /// A page that a model wrote, ready to be printed: its pictures filled in, whatever would load or run taken out, and
    /// sizes that only make sense on a screen put in those of the paper. `note` says what was put right, when that shows in the result.
    public static func page(designed html: String, pictures: [Picture], options: WorkflowDocumentOptions, title: String) -> (html: String, note: String?) {
        var page = html
        let usesLibrary = matches(#"(?i)<(script|link)\b[^>]*(tailwind|bootstrap|bulma|materialize|semantic-ui|pico)|@tailwind\b"#, page)
        for pattern in [#"(?is)<script\b.*?</script\s*>"#, #"(?i)<script\b[^>]*>"#, #"(?i)</?(link|base|iframe|object|embed|noscript|form|meta|video|audio|source|track)\b[^>]*>"#] {
            page = replacing(pattern, in: page, with: "")
        }
        // What opens at a click has to be open on paper.
        page = replacing(#"(?i)<details\b(?![^>]*\sopen\b)"#, in: page, with: "<details open")

        // A little less than a sheet, so that what is as tall as a screen does not end on the next one.
        let sheet = Double(PDFMaker.sheet(of: options.paper.size).height) - 4
        // Pictures that were placed get their contents. Others are made up, and would print as an empty frame.
        var placed = Set<String>()
        // Styles are put right where they are styles, and not where the page only talks about them.
        page = replacing(#"(?is)<style\b[^>]*>.*?</style\s*>|<[a-z][^<>]*\sstyle\s*=[^<>]*>"#, in: page) { styles in
            var styles = styles
            for pattern in [
                // The margins are the printer's.
                #"(?i)@page\b[^{]*\{[^{}]*(\{[^{}]*\}[^{}]*)*\}"#,
                // An address may have semicolons in it. What was left of one would take the next rule with it.
                #"(?i)@import\s*(url\([^)]*\)|"[^"]*"|'[^']*')[^;{}<]*;?"#, #"(?i)@import\b[^;<]*;"#] {
                styles = replacing(pattern, in: styles, with: "")
            }
            // A screen's worth of height is a sheet's worth on paper, and what is pinned to a screen would land on top of the text.
            styles = replacing(#"(?i)(?<![\w.]|\w-)[\d.]+[dsl]?vh\b"#, in: styles) { height in
                "\(Int((firstMatch(#"[\d.]+"#, in: height, groups: [0]).flatMap(Double.init) ?? 0) / 100 * sheet))px"
            }
            styles = replacing(#"(?i)\bposition\s*:\s*(fixed|sticky)"#, in: styles, with: "position: static")
            // Paper is about as narrow as what counts as a phone. What a page has for a phone is not meant for it, and what it has for a tablet is.
            styles = replacing(#"(?i)@media\b[^{};]*\{"#, in: styles) { rule in
                replacing(#"(?i)\b(min|max)-width\s*:\s*[\d.]+(px|r?em)\b"#, in: rule) { width in
                    let size = (firstMatch(#"[\d.]+"#, in: width, groups: [0]).flatMap(Double.init) ?? 0) * (width.lowercased().hasSuffix("px") ? 1 : 16)
                    let isLeast = width.lowercased().hasPrefix("min")
                    return size < 900 ? (isLeast ? "min-width: 0" : "max-width: 0") : width
                }
            }
            return replacing(#"(?i)url\(\s*["']?([^"')]*)["']?\s*\)"#, in: styles) { use in
                let name = firstMatch(#"(?i)url\(\s*["']?([^"')]*)["']?\s*\)"#, in: use, groups: [1]) ?? ""
                // A part of a drawing on the same page.
                if name.hasPrefix("#") { return use }
                guard let picture = pictures.first(where: { isName($0.name, name) }) else { return "none" }
                placed.insert(picture.name)
                // Without quotation marks, which would end the attribute that a style can be in.
                return "url(\(picture.source))"
            }
        }

        var madeUp = 0
        page = replacing(#"(?is)<img\b[^>]*>"#, in: page) { tag in
            let source = firstMatch(#"(?is)\ssrc\s*=\s*("([^"]*)"|'([^']*)'|([^\s>]+))"#, in: tag, groups: [2, 3, 4]) ?? ""
            guard let picture = pictures.first(where: { isName($0.name, source) }) else {
                madeUp += 1
                return ""
            }
            placed.insert(picture.name)
            // One that is loaded when it is scrolled to never is, and other sizes of it are not here.
            let bare = replacing(#"(?is)\s(loading|srcset|sizes)\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#, in: tag, with: "")
            return replacing(#"(?is)\ssrc\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#, in: bare) { _ in " src=\"\(picture.source)\"" }
        }

        // A page with little styling of its own gets the app's look under it. A few rules beside a library are not a design.
        let ruleCount = allMatches(#"(?is)<style\b[^>]*>(.*?)</style\s*>"#, in: page, group: 1).joined().filter { $0 == "{" }.count
            + allMatches(#"(?i)<[a-z][^>]*\bstyle\s*="#, in: page, group: 0).count
        let isPlain = ruleCount < (usesLibrary ? 12 : 3)
        let head = "\(lockedHead)\n<style>\(isPlain ? style(options.look) : basics)</style>"
        if let place = page.range(of: #"(?i)<head\b[^>]*>"#, options: .regularExpression) {
            page.insert(contentsOf: "\n" + head, at: place.upperBound)
        } else if let place = page.range(of: #"(?i)<html\b[^>]*>"#, options: .regularExpression) {
            page.insert(contentsOf: "\n<head>\(head)<title>\(MarkdownHTML.escaped(title))</title></head>", at: place.upperBound)
        } else {
            page = "<!DOCTYPE html>\n<html lang=\"und\"><head>\(head)<title>\(MarkdownHTML.escaped(title))</title></head><body>\n\(page)\n</body></html>"
        }
        let missing = pictures.filter { !placed.contains($0.name) }
        if !missing.isEmpty {
            let figures = "\n" + missing.map(\.figure).joined(separator: "\n") + "\n"
            let end = page.range(of: "</body", options: [.caseInsensitive, .backwards])?.lowerBound ?? page.range(of: "</html", options: [.caseInsensitive, .backwards])?.lowerBound
            page.insert(contentsOf: figures, at: end ?? page.endIndex)
        }

        var notes: [String] = []
        if isPlain {
            notes.append(usesLibrary ? "The model styled the page with a library from the web, which is not loaded, so SpeedRacer's own look fills in."
                                     : "The model gave the page next to no styling, so it has SpeedRacer's look.")
        }
        if !missing.isEmpty { notes.append("The model left out \(missing.count == 1 ? "a picture, which was" : "\(missing.count) pictures, which were") added at the end.") }
        if madeUp > 0 { notes.append("\(madeUp == 1 ? "A picture" : "\(madeUp) pictures") the model made up \(madeUp == 1 ? "was" : "were") taken out.") }
        return (page, notes.isEmpty ? nil : notes.joined(separator: " "))
    }

    /// Whether a page or a text means this picture: "picture1", "picture1.png", "./images/Picture 1.jpg".
    private static func isName(_ name: String, _ reference: String) -> Bool {
        let last = (reference.removingPercentEncoding ?? reference).split(separator: "/").last.map(String.init) ?? ""
        let bare = last.split(separator: ".").first.map(String.init) ?? ""
        return bare.lowercased().filter { $0.isLetter || $0.isNumber } == name
    }

    // MARK: Looks

    /// The start of every page's head. The policy is a second lock on a door that `PDFMaker` keeps shut anyway.
    private static let lockedHead = """
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
        """

    /// What every page needs to break well over sheets of paper. The hair of padding keeps borders at the edge from being cut off.
    private static let basics = """
        html { padding: 0 2px; background: none; }
        body { margin: 0; overflow-wrap: break-word; }
        p, li { orphans: 3; widows: 3; }
        tr, img, figure, pre { break-inside: avoid; }
        img { max-width: 100%; }
        pre { white-space: pre-wrap; }
        """

    private static func style(_ look: WorkflowDocumentOptions.Look) -> String {
        basics + "\n" + """
            :root { color-scheme: light; }
            body { margin: 0; color: #1d1d1f; font-size: 11pt; line-height: 1.5; }
            h1, h2, h3, h4 { line-height: 1.2; }
            h1 { font-size: 24pt; margin: 0 0 14pt; }
            h2 { font-size: 15pt; margin: 20pt 0 6pt; }
            h3 { font-size: 12.5pt; margin: 15pt 0 4pt; }
            h4, h5, h6 { font-size: 11pt; margin: 12pt 0 3pt; }
            p { margin: 0 0 8pt; }
            ul, ol { margin: 0 0 9pt; padding-inline-start: 20pt; }
            li { margin: 0 0 3pt; }
            li > p { margin: 0 0 3pt; }
            li > ul, li > ol { margin: 3pt 0 0; }
            figure { margin: 0 0 16pt; text-align: center; }
            img { display: inline-block; max-height: 5in; }
            blockquote { margin: 0 0 10pt; padding: 0; padding-inline-start: 12pt; border-inline-start: 3px solid #c7c7cc; color: #48484a; }
            pre { margin: 0 0 10pt; padding: 8pt 10pt; background: #f5f5f7; border-radius: 5px; font-size: 9pt; line-height: 1.4; }
            code { font-family: Menlo, monospace; font-size: 0.88em; }
            pre code { font-size: 1em; }
            table { width: 100%; border-collapse: collapse; margin: 4pt 0 14pt; font-size: 10pt; line-height: 1.4; }
            th { text-align: start; border-bottom: 1.5px solid #6e6e73; padding: 4pt 8pt; }
            td { vertical-align: top; border-bottom: 1px solid #d2d2d7; padding: 4pt 8pt; }
            th:first-child, td:first-child { padding-inline-start: 0; }
            th:last-child, td:last-child { padding-inline-end: 0; }
            hr { border: 0; border-top: 1px solid #c7c7cc; margin: 14pt 0; }
            a { color: #0b57d0; text-decoration: none; }
            """ + "\n" + own(look)
    }

    private static func own(_ look: WorkflowDocumentOptions.Look) -> String {
        switch look {
        case .modern:
            return """
                body { font-family: -apple-system, "Helvetica Neue", Helvetica, Arial, sans-serif; }
                h1 { font-weight: 700; letter-spacing: -0.015em; }
                h2, h3 { font-weight: 600; }
                img { border-radius: 6px; }
                """
        case .classic:
            return """
                body { font-family: "New York", Georgia, "Times New Roman", serif; font-size: 11.5pt; line-height: 1.55; }
                h1 { font-weight: 600; text-align: center; padding-bottom: 12pt; border-bottom: 1px solid #1d1d1f; }
                h2 { font-weight: 600; }
                h3 { font-weight: 600; font-style: italic; }
                """
        }
    }

    // MARK: Regular expressions

    private static func expression(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func replacing(_ pattern: String, in text: String, with replacement: String) -> String {
        replacing(pattern, in: text) { _ in replacement }
    }

    /// Replaces each match with what `change` makes of it. The replacement is taken as it is, whatever is in it.
    private static func replacing(_ pattern: String, in text: String, change: (String) -> String) -> String {
        let source = text as NSString
        var result = "", position = 0
        for match in expression(pattern).matches(in: text, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: position, length: match.range.location - position))
            result += change(source.substring(with: match.range))
            position = match.range.location + match.range.length
        }
        return result + source.substring(from: position)
    }

    private static func firstMatch(_ pattern: String, in text: String, groups: [Int]) -> String? {
        let source = text as NSString
        guard let match = expression(pattern).firstMatch(in: text, range: NSRange(location: 0, length: source.length)) else { return nil }
        return groups.lazy.map { match.range(at: $0) }.first { $0.location != NSNotFound }.map { source.substring(with: $0) }
    }

    private static func allMatches(_ pattern: String, in text: String, group: Int) -> [String] {
        let source = text as NSString
        return expression(pattern).matches(in: text, range: NSRange(location: 0, length: source.length)).map { source.substring(with: $0.range(at: group)) }
    }
}

/// Turns the Markdown a model writes into HTML. Only what Markdown itself makes becomes HTML: tags in the text come out as text.
enum MarkdownHTML {
    /// `picture` gives the element for a picture the text refers to, or `nil` for one it made up, whose description is shown instead.
    static func render(_ markdown: String, picture: (String) -> String? = { _ in nil }) -> String {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .full
        options.failurePolicy = .returnPartiallyParsedIfPossible
        guard let text = try? AttributedString(markdown: prepared(markdown), options: options) else { return "<p>\(escaped(markdown))</p>" }

        var writer = Writer()
        for run in text.runs {
            // The parts a run sits in are given from the inside out.
            writer.move(into: run.presentationIntent?.components.reversed() ?? [])
            writer.html += inline(run, String(text[run.range].characters), startsItem: writer.isAtStartOfItem, picture: picture)
            writer.isAtStartOfItem = false
        }
        writer.move(into: [])
        return writer.html
    }

    /// The text with what macOS's reader of Markdown would lose or misread put so that it does not.
    private static func prepared(_ markdown: String) -> String {
        guard markdown.contains("|") || markdown.contains("~") else { return markdown }
        let lines = markdown.components(separatedBy: "\n")
        var isInFence = false
        return lines.enumerated().map { index, line in
            let bare = line.trimmingCharacters(in: .whitespaces)
            if bare.hasPrefix("```") || bare.hasPrefix("~~~") {
                isInFence.toggle()
                return line
            }
            if isInFence || line.hasPrefix("    ") || line.hasPrefix("\t") { return line }
            // A table's empty rows are there to be written in, but are dropped unless something stands in them. One above the
            // dashes is a header that was left out on purpose.
            if bare.count > 1, bare.hasPrefix("|"), bare.allSatisfy({ "| \t".contains($0) }) {
                let isHeader = index + 1 < lines.count && lines[index + 1].contains("-") && lines[index + 1].allSatisfy { "|:- \t".contains($0) }
                return isHeader ? line : "|&nbsp;" + bare.dropFirst().drop { $0 != "|" }
            }
            // Two tildes strike a text out. A single one is a range or "about", as in "10~20", and must not pair up with the next.
            guard line.contains("~") else { return line }
            return line.components(separatedBy: "`").enumerated().map { place, piece in
                place.isMultiple(of: 2) ? piece.replacingOccurrences(of: #"(?<![~\\/])~(?!~)"#, with: #"\\~"#, options: .regularExpression) : piece
            }.joined(separator: "`")
        }.joined(separator: "\n")
    }

    /// Opens and closes elements as the text moves from one block to the next.
    private struct Writer {
        var html = ""
        var isAtStartOfItem = false
        private var open: [PresentationIntent.IntentType] = []
        /// For each open table: how many columns it has, and how many cells its current row has so far.
        private var tables: [(columns: [PresentationIntent.TableColumn], cells: Int)] = []

        mutating func move(into blocks: [PresentationIntent.IntentType]) {
            var shared = 0
            while shared < open.count, shared < blocks.count, open[shared].identity == blocks[shared].identity { shared += 1 }
            while open.count > shared { close(open.removeLast()) }
            for (index, block) in blocks.enumerated().dropFirst(shared) {
                start(block, next: blocks.dropFirst(index + 1).first)
                open.append(block)
            }
        }

        private mutating func start(_ block: PresentationIntent.IntentType, next: PresentationIntent.IntentType?) {
            switch block.kind {
            case .paragraph: html += "<p>"
            case .header(let level): html += "<h\(min(max(level, 1), 6))>"
            case .orderedList:
                var first = 1
                if case .listItem(let ordinal) = next?.kind { first = ordinal }
                html += first == 1 ? "<ol>" : "<ol start=\"\(first)\">"
            case .unorderedList: html += "<ul>"
            case .listItem:
                html += "<li>"
                isAtStartOfItem = true
            case .codeBlock: html += "<pre><code>"
            case .blockQuote: html += "<blockquote>"
            case .thematicBreak: html += "<hr>"
            case .table(let columns):
                html += "<table>"
                tables.append((columns, 0))
            case .tableHeaderRow:
                html += "<thead><tr>"
                resetCells()
            case .tableRow:
                html += "<tr>"
                resetCells()
            case .tableCell(let column):
                // A cell with nothing in it is not in the text at all, so its place is told by the ones around it.
                fillCells(upTo: column)
                html += cell(column, isOpen: true)
                if !tables.isEmpty { tables[tables.count - 1].cells = column + 1 }
            @unknown default: break
            }
        }

        private mutating func close(_ block: PresentationIntent.IntentType) {
            switch block.kind {
            case .paragraph: html += "</p>\n"
            case .header(let level): html += "</h\(min(max(level, 1), 6))>\n"
            case .orderedList: html += "</ol>\n"
            case .unorderedList: html += "</ul>\n"
            case .listItem: html += "</li>\n"
            case .codeBlock:
                while html.hasSuffix("\n") { html.removeLast() }
                html += "</code></pre>\n"
            case .blockQuote: html += "</blockquote>\n"
            case .thematicBreak: html += "\n"
            case .table:
                html += "</table>\n"
                _ = tables.popLast()
            case .tableHeaderRow:
                fillCells(upTo: tables.last?.columns.count ?? 0)
                html += "</tr></thead>\n"
            case .tableRow:
                fillCells(upTo: tables.last?.columns.count ?? 0)
                html += "</tr>\n"
            case .tableCell: html += isInHeader ? "</th>" : "</td>"
            @unknown default: break
            }
        }

        private var isInHeader: Bool { open.contains { if case .tableHeaderRow = $0.kind { return true } else { return false } } }

        private func cell(_ column: Int, isOpen: Bool) -> String {
            let name = isInHeader ? "th" : "td"
            guard isOpen else { return "</\(name)>" }
            guard let columns = tables.last?.columns, columns.indices.contains(column) else { return "<\(name)>" }
            switch columns[column].alignment {
            case .center: return "<\(name) style=\"text-align:center\">"
            case .right: return "<\(name) style=\"text-align:right\">"
            default: return "<\(name)>"
            }
        }

        private mutating func resetCells() { if !tables.isEmpty { tables[tables.count - 1].cells = 0 } }

        private mutating func fillCells(upTo column: Int) {
            guard let table = tables.last, table.cells < column else { return }
            for index in table.cells..<column { html += cell(index, isOpen: true) + cell(index, isOpen: false) }
            tables[tables.count - 1].cells = column
        }
    }

    private static func inline(_ run: AttributedString.Runs.Run, _ text: String, startsItem: Bool, picture: (String) -> String?) -> String {
        if let block = run.presentationIntent?.components.first?.kind, case .thematicBreak = block { return "" }
        if let url = run.imageURL {
            let words = text.replacingOccurrences(of: "\u{FFFC}", with: "")
            return picture(url.absoluteString) ?? (words.isEmpty ? "" : "<em>\(escaped(words))</em>")
        }
        let style = run.inlinePresentationIntent ?? []
        if style.contains(.softBreak) { return "\n" }
        if style.contains(.lineBreak) { return "<br>\n" }
        if style.contains(.inlineHTML) || style.contains(.blockHTML) {
            let html = plain(text)
            guard style.contains(.blockHTML) else { return html }
            return html.allSatisfy(\.isWhitespace) ? "" : "<p>\(html)</p>"
        }
        var words = text
        if startsItem {
            // A list of things to do.
            if words.hasPrefix("[ ] ") { words = "☐ " + words.dropFirst(4) }
            if words.lowercased().hasPrefix("[x] ") { words = "☑ " + words.dropFirst(4) }
        }
        var html = escaped(words)
        if style.contains(.code) { html = "<code>\(html)</code>" }
        if style.contains(.emphasized) { html = "<em>\(html)</em>" }
        if style.contains(.stronglyEmphasized) { html = "<strong>\(html)</strong>" }
        if style.contains(.strikethrough) { html = "<del>\(html)</del>" }
        if let link = run.link, ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") {
            html = "<a href=\"\(escaped(link.absoluteString))\">\(html)</a>"
        }
        return html
    }

    /// HTML in a text, as text. Tags that stand side by side come in one piece, so they are taken apart first.
    private static func plain(_ html: String) -> String {
        var result = "", rest = Substring(html)
        while let range = rest.range(of: #"^(<!--[\s\S]*?(-->|$)|<[^<>]*>|[^<]+|<)"#, options: .regularExpression) {
            let piece = rest[range], tag = piece.lowercased().filter { !$0.isWhitespace }
            rest = rest[range.upperBound...]
            switch tag {
            // The few that writers use for what Markdown has no sign for.
            case "<br>", "<br/>": result += "<br>"
            case "<sub>", "</sub>", "<sup>", "</sup>": result += tag
            // Comments are not meant to be read.
            default: if !tag.hasPrefix("<!--") { result += escaped(String(piece)) }
            }
        }
        return result
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
