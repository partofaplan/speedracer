import Foundation

/// The kinds of data file a workflow writes and reads.
public enum DataFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case csv, txt, yaml, xml

    public var id: String { rawValue }

    /// The ending of a file of this kind that is written here.
    public var fileExtension: String { rawValue }

    public var label: String {
        switch self {
        case .csv: return "CSV (.csv)"
        case .txt: return "Text, tab-separated (.txt)"
        case .yaml: return "YAML (.yaml)"
        case .xml: return "XML (.xml)"
        }
    }

    /// For a row of switches, where there is little room.
    public var shortLabel: String { ".\(rawValue)" }

    /// The endings of files that are read as this kind.
    public var endings: [String] {
        switch self {
        case .csv: return ["csv"]
        case .txt: return ["txt", "tsv", "tab"]
        case .yaml: return ["yaml", "yml"]
        case .xml: return ["xml"]
        }
    }

    /// The kind a file is read as, going by its name. `nil` for a file that is not data as far as its name says.
    public static func of(_ url: URL) -> DataFormat? {
        let ending = url.pathExtension.lowercased()
        return allCases.first { $0.endings.contains(ending) }
    }
}

/// Why a data file could not be read or written.
public struct DataFileError: LocalizedError, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Rows of values under named columns, which is what every kind of data file comes down to here.
///
/// Rows are added as records, each naming the columns it has. A column that turns up late is empty in the rows before it,
/// which is how files that do not have the same columns are put together.
public struct DataTable: Equatable, Sendable {
    public private(set) var columns: [String] = []
    private var stored: [[String]] = []
    private var places: [String: Int] = [:]

    /// The name of the one column of a text file that is not a table: each of its lines is a row.
    public static let lineColumn = "text"

    public init() {}

    /// A table from the first line of a file and the lines after it. A name that is empty, or is there twice, is given one of its own.
    public init(header: [String], rows: [[String]]) {
        let width = max(header.count, rows.map(\.count).max() ?? 0)
        for index in 0..<width {
            let given = index < header.count ? header[index].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            var name = given.isEmpty ? "column \(index + 1)" : given, number = 2
            while places[name] != nil {
                name = "\(given.isEmpty ? "column \(index + 1)" : given) \(number)"
                number += 1
            }
            places[name] = columns.count
            columns.append(name)
        }
        stored = rows
    }

    public var rowCount: Int { stored.count }
    public var isEmpty: Bool { stored.isEmpty }

    /// Every row, as long as there are columns.
    public var rows: [[String]] {
        let width = columns.count
        return stored.map { $0.count == width ? $0 : Array($0.prefix(width)) + Array(repeating: "", count: max(0, width - $0.count)) }
    }

    private mutating func place(of column: String) -> Int {
        if let place = places[column] { return place }
        places[column] = columns.count
        columns.append(column)
        return columns.count - 1
    }

    /// Adds a row. A name that it has twice keeps both values.
    public mutating func add(_ record: [(name: String, value: String)]) {
        var row = [String](repeating: "", count: columns.count)
        for (name, value) in record {
            let place = place(of: name)
            if place >= row.count { row.append(contentsOf: repeatElement("", count: place - row.count + 1)) }
            row[place] = row[place].isEmpty ? value : row[place] + "; " + value
        }
        stored.append(row)
    }

    /// Adds the rows of another table under the columns of the same names. `extra` is added to each of them, for saying where they are from.
    public mutating func add(_ other: DataTable, extra: [(name: String, value: String)] = []) {
        let extraPlaces = extra.map { place(of: $0.name) }
        let targets = other.columns.map { place(of: $0) }
        let width = columns.count
        stored.reserveCapacity(stored.count + other.stored.count)
        for source in other.stored {
            var row = [String](repeating: "", count: width)
            for (index, place) in extraPlaces.enumerated() { row[place] = extra[index].value }
            for (index, value) in source.enumerated() where index < targets.count { row[targets[index]] = value }
            stored.append(row)
        }
    }
}

// MARK: - Writing

/// Writes a table as a file of one of the kinds.
public enum DataWriter {
    public static func text(_ table: DataTable, as format: DataFormat) -> String {
        switch format {
        case .csv: return csv(table)
        case .txt: return tabbed(table)
        case .yaml: return yaml(table)
        case .xml: return xml(table)
        }
    }

    // A value is quoted when a reader would otherwise take it apart, or take its spaces off.
    private static func csvField(_ value: String) -> String {
        let needsQuotes = value.contains { $0 == "," || $0 == "\"" || $0.isNewline } || value.first == " " || value.last == " "
        return needsQuotes ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
    }

    static func csv(_ table: DataTable) -> String {
        guard !table.columns.isEmpty else { return "" }
        var text = table.columns.map(csvField).joined(separator: ",") + "\n"
        for row in table.rows { text += row.map(csvField).joined(separator: ",") + "\n" }
        return text
    }

    /// Tab-separated, with the names of the columns in the first line. Lines that were never a table are written as they were.
    static func tabbed(_ table: DataTable) -> String {
        guard !table.columns.isEmpty else { return "" }
        func plain(_ value: String) -> String {
            String(value.map { $0 == "\t" || $0.isNewline ? " " : $0 })
        }
        var text = table.columns == [DataTable.lineColumn] ? "" : table.columns.map(plain).joined(separator: "\t") + "\n"
        for row in table.rows { text += row.map(plain).joined(separator: "\t") + "\n" }
        return text
    }

    private static let yamlWords: Set<String> = ["null", "~", "yes", "no", "on", "off", "y", "n", "true", "false"]
    private static let yamlPlain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " _-./@+()',&%!?*=;"))

    /// A value as YAML reads it back unchanged: bare where nothing can be mistaken, in quotes otherwise. A number is bare, and so
    /// stays a number, while a postal code that begins with a zero is quoted, and so stays what it is.
    static func yamlScalar(_ value: String) -> String {
        if value.isEmpty { return "\"\"" }
        if value == "true" || value == "false" { return value }
        if value.range(of: #"^-?(0|[1-9][0-9]*)(\.[0-9]+)?$"#, options: .regularExpression) != nil { return value }
        let first = value.unicodeScalars.first!
        let isSafe = CharacterSet.alphanumerics.contains(first)
            && value.unicodeScalars.allSatisfy(yamlPlain.contains)
            && !yamlWords.contains(value.lowercased())
            && !value.hasSuffix(" ")
            // What begins like a number or a date would be read as one.
            && value.range(of: #"^[0-9][0-9_,.:eExXoObB+\- ]*$"#, options: .regularExpression) == nil
        if isSafe { return value }
        var quoted = "\""
        for character in value {
            switch character {
            case "\\": quoted += "\\\\"
            case "\"": quoted += "\\\""
            case "\n", "\r\n": quoted += "\\n"
            case "\r": quoted += "\\r"
            case "\t": quoted += "\\t"
            default: quoted.append(character)
            }
        }
        return quoted + "\""
    }

    static func yaml(_ table: DataTable) -> String {
        guard !table.isEmpty else { return "[]\n" }
        let keys = table.columns.map(yamlScalar)
        var text = ""
        for row in table.rows {
            for (index, value) in row.enumerated() {
                text += (index == 0 ? "- " : "  ") + keys[index] + ": " + yamlScalar(value) + "\n"
            }
        }
        return text
    }

    /// A column's name as the name of an element, which may hold letters, digits and a few signs, and not begin with a digit.
    static func xmlName(_ name: String) -> String {
        var result = ""
        for scalar in name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            let isAllowed = CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-" || scalar == "."
            result.unicodeScalars.append(isAllowed ? scalar : "_")
        }
        if result.isEmpty { return "field" }
        if let first = result.unicodeScalars.first, !CharacterSet.letters.contains(first), first != "_" { result = "_" + result }
        return result.lowercased().hasPrefix("xml") ? "_" + result : result
    }

    static func xmlText(_ value: String) -> String {
        var result = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\t", "\n", "\r": result.unicodeScalars.append(scalar)
            // The other control characters cannot be in an XML file at all.
            case _ where scalar.value < 0x20: break
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    static func xml(_ table: DataTable) -> String {
        let names = table.columns.map(xmlName)
        var text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<records>\n"
        for row in table.rows {
            text += "  <record>\n"
            for (index, value) in row.enumerated() { text += "    <\(names[index])>\(xmlText(value))</\(names[index])>\n" }
            text += "  </record>\n"
        }
        return text + "</records>\n"
    }
}

// MARK: - Reading

/// Reads a data file of one of the kinds as a table.
public enum DataReader {
    /// A file's table. The kind is told by the file's name.
    public static func table(at url: URL) throws -> DataTable {
        guard let format = DataFormat.of(url) else { throw DataFileError("It is not a kind of data file that can be read here.") }
        guard let data = try? Data(contentsOf: url) else { throw DataFileError("It could not be opened.") }
        return try table(from: text(of: data), as: format)
    }

    /// The text of a file: UTF-8 as nearly all are, or UTF-16 when it says so, or else one byte to a letter.
    public static func text(of data: Data) throws -> String {
        guard !data.contains(0) || data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) else { throw DataFileError("It is not a text file.") }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) { return text }
        var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
        if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
        return text
    }

    public static func table(from text: String, as format: DataFormat) throws -> DataTable {
        switch format {
        case .csv: return separated(text, by: delimiter(of: text))
        case .txt: return lines(text)
        case .yaml: return try YAMLRecords.table(from: text)
        case .xml: return try XMLRecords.table(from: text)
        }
    }

    /// What separates the values of a file: the one of the usual signs that its first line has most of.
    static func delimiter(of text: String) -> Character {
        var counts: [Character: Int] = [:], isQuoted = false
        for character in text {
            if character == "\"" { isQuoted.toggle() }
            if character.isNewline, !isQuoted { break }
            if !isQuoted, ",;\t|".contains(character) { counts[character, default: 0] += 1 }
        }
        return [",", ";", "\t", "|"].max { counts[$0, default: 0] < counts[$1, default: 0] } ?? ","
    }

    /// The rows of a file whose values are separated by a sign. A value in quotes may hold the sign, line breaks, and quotes written twice.
    static func rows(_ text: String, by delimiter: Character) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var isQuoted = false, wasQuoted = false
        var index = text.startIndex
        func endField() {
            row.append(wasQuoted ? field : field.trimmingCharacters(in: .whitespaces))
            (field, wasQuoted) = ("", false)
        }
        func endRow() {
            endField()
            // A line with nothing on it is not a row.
            if row.count > 1 || row[0] != "" { rows.append(row) }
            row = []
        }
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if isQuoted {
                if character == "\"" {
                    if next < text.endIndex, text[next] == "\"" {
                        field.append("\"")
                        index = text.index(after: next)
                        continue
                    }
                    isQuoted = false
                } else {
                    field.append(character)
                }
            } else if character == "\"", field.allSatisfy({ $0 == " " }) {
                (isQuoted, wasQuoted, field) = (true, true, "")
            } else if character == delimiter {
                endField()
            } else if character.isNewline {
                endRow()
            } else {
                field.append(character)
            }
            index = next
        }
        if !field.isEmpty || wasQuoted || !row.isEmpty { endRow() }
        return rows
    }

    static func separated(_ text: String, by delimiter: Character) -> DataTable {
        let rows = rows(text, by: delimiter)
        guard let header = rows.first else { return DataTable() }
        return DataTable(header: header, rows: Array(rows.dropFirst()))
    }

    /// A text file: a table when its first line has tabs in it, and otherwise its lines, one to a row.
    static func lines(_ text: String) -> DataTable {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.allSatisfy(\.isWhitespace) }
        guard let first = lines.first else { return DataTable() }
        guard first.contains("\t") else { return DataTable(header: [DataTable.lineColumn], rows: lines.map { [$0] }) }
        let rows = lines.map { $0.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) } }
        return DataTable(header: rows[0], rows: Array(rows.dropFirst()))
    }
}

/// What a YAML or XML file holds, before it is laid out as rows.
indirect enum DataNode: Equatable {
    case value(String)
    case map([(key: String, node: DataNode)])
    case list([DataNode])

    static func == (one: DataNode, other: DataNode) -> Bool {
        switch (one, other) {
        case (.value(let a), .value(let b)): return a == b
        case (.list(let a), .list(let b)): return a == b
        case (.map(let a), .map(let b)): return a.count == b.count && zip(a, b).allSatisfy { $0.key == $1.key && $0.node == $1.node }
        default: return false
        }
    }

    var isValue: Bool {
        if case .value = self { return true }
        return false
    }

    /// The node as the fields of one row. What is nested is named by the way to it: "address.city", "phones.2".
    func fields(under prefix: String = "") -> [(name: String, value: String)] {
        switch self {
        case .value(let value): return [(prefix.isEmpty ? "value" : prefix, value)]
        case .map(let pairs): return pairs.flatMap { $0.node.fields(under: prefix.isEmpty ? $0.key : "\(prefix).\($0.key)") }
        case .list(let items):
            // A list of plain values is one field.
            if items.allSatisfy(\.isValue) {
                let values = items.compactMap { item -> String? in
                    if case .value(let value) = item { return value }
                    return nil
                }
                return [(prefix.isEmpty ? "value" : prefix, values.joined(separator: "; "))]
            }
            return items.enumerated().flatMap { $1.fields(under: prefix.isEmpty ? "\($0 + 1)" : "\(prefix).\($0 + 1)") }
        }
    }

    /// The rows in it: the items of a list, wherever the list is, or else the whole as one row.
    func table() -> DataTable {
        var table = DataTable()
        switch self {
        case .list(let items):
            for item in items { table.add(item.fields()) }
        case .map(let pairs):
            // A file may give its list a name: "people:" and then the list.
            if pairs.count == 1, case .list(let items) = pairs[0].node, !items.allSatisfy(\.isValue) {
                for item in items { table.add(item.fields()) }
            } else if pairs.count > 1, pairs.allSatisfy({ if case .map = $0.node { return true } else { return false } }) {
                // Or name each of its records.
                for pair in pairs { table.add([("key", pair.key)] + pair.node.fields()) }
            } else {
                table.add(fields())
            }
        case .value(let value):
            if !value.isEmpty { table.add([("value", value)]) }
        }
        return table
    }
}

/// Reads the YAML that data files are written in: lists and mappings set out by indentation, with plain or quoted values.
///
/// It is not the whole of YAML. Anchors, tags and mappings written in braces are beyond it; a value written in brackets is kept as it is written.
enum YAMLRecords {
    private struct Line {
        var indent: Int
        var content: String
        var raw: String
    }

    static func table(from text: String) throws -> DataTable {
        try node(from: text).table()
    }

    static func node(from text: String) throws -> DataNode {
        var lines: [Line] = []
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init) {
            let content = withoutComment(raw).trimmingCharacters(in: .whitespaces)
            if content.isEmpty || content == "---" || content == "..." || content.hasPrefix("%") { continue }
            lines.append(Line(indent: raw.prefix { $0 == " " }.count, content: content, raw: raw))
        }
        // Nothing, or a list written out as empty.
        guard !lines.isEmpty, !(lines.count == 1 && (lines[0].content == "[]" || lines[0].content == "{}")) else { return .list([]) }
        var index = 0
        let node = try block(&lines, &index, indent: lines[0].indent)
        guard index == lines.count else { throw DataFileError("Line “\(lines[index].content.prefix(40))” is not indented like the lines around it.") }
        return node
    }

    /// A line without the comment at its end. A number sign inside quotes, or without a space before it, is part of the value.
    private static func withoutComment(_ line: String) -> String {
        var quote: Character?, previous: Character = " ", isEscaped = false
        for index in line.indices {
            let character = line[index]
            if let open = quote {
                // In double quotes, a backslash takes the next sign at its word.
                if isEscaped { isEscaped = false } else if character == "\\", open == "\"" { isEscaped = true } else if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                if previous == " " || previous == ":" || previous == "-" { quote = character }
            } else if character == "#", previous == " " {
                return String(line[..<index])
            }
            previous = character
        }
        return line
    }

    private static func isItem(_ content: String) -> Bool { content == "-" || content.hasPrefix("- ") }

    /// Where a key ends: at the first colon that has a space or the end of the line after it, outside quotes.
    private static func split(_ content: String) -> (key: String, value: String)? {
        var quote: Character?
        for index in content.indices {
            let character = content[index]
            if let open = quote {
                if character == open { quote = nil }
            } else if (character == "\"" || character == "'"), index == content.startIndex {
                quote = character
            } else if character == ":" {
                let next = content.index(after: index)
                guard next == content.endIndex || content[next] == " " else { continue }
                let key = scalar(String(content[..<index]))
                return key.isEmpty ? nil : (key, String(content[next...]).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    /// A value as it is meant: without its quotes, and with what stands for nothing as nothing.
    static func scalar(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") {
            var result = "", isEscaped = false
            for character in text.dropFirst().dropLast() {
                if isEscaped {
                    switch character {
                    case "n": result += "\n"
                    case "t": result += "\t"
                    case "r": result += "\r"
                    case "0": break
                    default: result.append(character)
                    }
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else {
                    result.append(character)
                }
            }
            return result
        }
        if text.count >= 2, text.hasPrefix("'"), text.hasSuffix("'") { return text.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'") }
        return text == "~" || text == "null" || text == "Null" || text == "NULL" ? "" : text
    }

    private static func block(_ lines: inout [Line], _ index: inout Int, indent: Int) throws -> DataNode {
        isItem(lines[index].content) ? try list(&lines, &index, indent: indent) : try map(&lines, &index, indent: indent)
    }

    private static func list(_ lines: inout [Line], _ index: inout Int, indent: Int) throws -> DataNode {
        var items: [DataNode] = []
        while index < lines.count, lines[index].indent == indent, isItem(lines[index].content) {
            let rest = String(lines[index].content.dropFirst()).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty {
                index += 1
                items.append(index < lines.count && lines[index].indent > indent ? try block(&lines, &index, indent: lines[index].indent) : .value(""))
            } else if isItem(rest) || (split(rest) != nil && !rest.hasPrefix("[") && !rest.hasPrefix("{")) {
                // The item begins on the dash's own line. It is read as if it stood on a line of its own, as far in as it is.
                let deeper = indent + (lines[index].content.count - rest.count)
                lines[index] = Line(indent: deeper, content: rest, raw: lines[index].raw)
                items.append(try block(&lines, &index, indent: deeper))
            } else {
                items.append(.value(scalar(rest)))
                index += 1
            }
        }
        return .list(items)
    }

    private static func map(_ lines: inout [Line], _ index: inout Int, indent: Int) throws -> DataNode {
        var pairs: [(key: String, node: DataNode)] = []
        while index < lines.count, lines[index].indent == indent, !isItem(lines[index].content) {
            guard let (key, value) = split(lines[index].content) else {
                // A file that is one plain value has nothing to split.
                if pairs.isEmpty, lines.count == 1 { index += 1; return .value(scalar(lines[0].content)) }
                throw DataFileError("Line “\(lines[index].content.prefix(40))” has no name and value in it.")
            }
            index += 1
            if value.isEmpty {
                if index < lines.count, lines[index].indent > indent {
                    pairs.append((key, try block(&lines, &index, indent: lines[index].indent)))
                } else if index < lines.count, lines[index].indent == indent, isItem(lines[index].content) {
                    // A list may stand right under its name, no further in.
                    pairs.append((key, try list(&lines, &index, indent: indent)))
                } else {
                    pairs.append((key, .value("")))
                }
            } else if value.first == "|" || value.first == ">", value.dropFirst().allSatisfy({ "+-0123456789".contains($0) }) {
                // A text of several lines: kept line by line, or run together.
                var parts: [String] = []
                let depth = index < lines.count ? lines[index].indent : 0
                while index < lines.count, lines[index].indent > indent {
                    parts.append(String(lines[index].raw.dropFirst(min(depth, lines[index].indent))))
                    index += 1
                }
                pairs.append((key, .value(parts.joined(separator: value.first == "|" ? "\n" : " "))))
            } else {
                pairs.append((key, .value(scalar(value))))
            }
        }
        return .map(pairs)
    }
}

/// Reads an XML file as rows: each element under the outermost one is a row, and what is in it are its fields.
enum XMLRecords {
    private final class Element {
        let name: String
        var attributes: [(key: String, node: DataNode)]
        var children: [Element] = []
        var text = ""

        init(name: String, attributes: [String: String]) {
            self.name = name
            self.attributes = attributes.sorted { $0.key < $1.key }.map { ($0.key, .value($0.value)) }
        }

        var isLeaf: Bool { children.isEmpty && attributes.isEmpty }
        var value: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

        var node: DataNode {
            if isLeaf { return .value(value) }
            var pairs = attributes
            // Elements of the same name that follow one another are a list.
            var groups: [(name: String, members: [Element])] = []
            for child in children {
                if let index = groups.firstIndex(where: { $0.name == child.name }) { groups[index].members.append(child) } else { groups.append((child.name, [child])) }
            }
            for group in groups {
                pairs.append((group.name, group.members.count == 1 ? group.members[0].node : .list(group.members.map(\.node))))
            }
            if children.isEmpty, !value.isEmpty { pairs.append(("value", .value(value))) }
            return .map(pairs)
        }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var root: Element?
        private var open: [Element] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            let element = Element(name: name, attributes: attributes)
            if let parent = open.last { parent.children.append(element) } else { root = element }
            open.append(element)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            open.removeLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { open.last?.text += string }

        func parser(_ parser: XMLParser, foundCDATA block: Data) { open.last?.text += String(decoding: block, as: UTF8.self) }
    }

    static func table(from text: String) throws -> DataTable {
        let parser = XMLParser(data: Data(text.utf8))
        let reader = Reader()
        parser.delegate = reader
        // Nothing is fetched on a file's say-so.
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), var root = reader.root else {
            let line = parser.lineNumber
            throw DataFileError("It is not well-formed XML" + (line > 0 ? " (line \(line))." : "."))
        }
        // Some files wrap their rows once more: <export><rows><row>…
        while root.children.count == 1, root.children[0].children.contains(where: { !$0.isLeaf }) { root = root.children[0] }
        var table = DataTable()
        if root.children.isEmpty {
            if !root.value.isEmpty || !root.attributes.isEmpty { table.add(root.node.fields(under: root.isLeaf ? root.name : "")) }
        } else if root.children.allSatisfy(\.isLeaf), Set(root.children.map(\.name)).count > 1 {
            // Nothing but plain fields of different names: the file is one row.
            table.add(root.node.fields())
        } else {
            for child in root.children { table.add(child.node.fields(under: child.isLeaf ? child.name : "")) }
        }
        return table
    }
}
