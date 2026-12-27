import Foundation

/// One column of made-up data: what it is called and what it holds.
public struct DataColumn: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case firstName, lastName, fullName, email, phone, company, jobTitle
        case street, city, state, zip, country
        case uuid, rowNumber, integer, decimal, boolean
        case date, dateTime
        case word, sentence
        /// One of the values the user lists.
        case oneOf
        /// Letters and digits in a shape the user writes, such as "INV-####-??".
        case pattern
        /// Values a text model thinks up from a description, for whatever the other kinds do not cover.
        case written

        public var id: String { rawValue }

        public enum Group: String, CaseIterable, Identifiable, Sendable {
            case person = "People", place = "Places", number = "Numbers and IDs", time = "Dates", words = "Words", own = "Your own"
            public var id: String { rawValue }
            public var kinds: [Kind] { Kind.allCases.filter { $0.group == self } }
        }

        public var group: Group {
            switch self {
            case .firstName, .lastName, .fullName, .email, .phone, .company, .jobTitle: return .person
            case .street, .city, .state, .zip, .country: return .place
            case .uuid, .rowNumber, .integer, .decimal, .boolean: return .number
            case .date, .dateTime: return .time
            case .word, .sentence: return .words
            case .oneOf, .pattern, .written: return .own
            }
        }

        public var label: String {
            switch self {
            case .firstName: return "First name"
            case .lastName: return "Last name"
            case .fullName: return "Full name"
            case .email: return "Email address"
            case .phone: return "Phone number"
            case .company: return "Company"
            case .jobTitle: return "Job title"
            case .street: return "Street address"
            case .city: return "City"
            case .state: return "State"
            case .zip: return "ZIP code"
            case .country: return "Country"
            case .uuid: return "UUID"
            case .rowNumber: return "Row number"
            case .integer: return "Whole number"
            case .decimal: return "Decimal number"
            case .boolean: return "True or false"
            case .date: return "Date"
            case .dateTime: return "Date and time"
            case .word: return "Word"
            case .sentence: return "Sentence"
            case .oneOf: return "One of a list"
            case .pattern: return "Pattern"
            case .written: return "Made up by a text model"
            }
        }

        /// What a column of this kind is called until the user names it.
        public var usualName: String {
            switch self {
            case .firstName: return "first_name"
            case .lastName: return "last_name"
            case .fullName: return "name"
            case .email: return "email"
            case .phone: return "phone"
            case .company: return "company"
            case .jobTitle: return "job_title"
            case .street: return "street_address"
            case .city: return "city"
            case .state: return "state"
            case .zip: return "zip"
            case .country: return "country"
            case .uuid: return "id"
            case .rowNumber: return "row"
            case .integer: return "number"
            case .decimal: return "amount"
            case .boolean: return "active"
            case .date: return "date"
            case .dateTime: return "timestamp"
            case .word: return "word"
            case .sentence: return "note"
            case .oneOf: return "status"
            case .pattern: return "code"
            case .written: return "value"
            }
        }

        /// What the kind's own words are for, where it takes any, and an example of them.
        public var wordsHint: (title: String, example: String)? {
            switch self {
            case .oneOf: return ("Values", "new, open, closed")
            case .pattern: return ("Pattern", "INV-####-??")
            case .written: return ("What it holds", "names of dinosaurs")
            default: return nil
            }
        }
    }

    public var id: UUID
    public var name: String
    public var kind: Kind
    /// For numbers: the least and the most.
    public var low: Double
    public var high: Double
    /// For decimal numbers: how many places follow the point.
    public var places: Int
    /// For dates: the first and the last.
    public var earliest: Date
    public var latest: Date
    /// The values of a list, a pattern, or what a text model should think up.
    public var words: String

    public static let placesRange = 1...6

    public init(id: UUID = UUID(), name: String? = nil, kind: Kind, low: Double = 1, high: Double = 1000, places: Int = 2,
                earliest: Date? = nil, latest: Date? = nil, words: String = "", now: Date = Date()) {
        self.id = id
        self.name = name ?? kind.usualName
        self.kind = kind
        self.low = low
        self.high = high
        self.places = places
        self.latest = latest ?? now
        self.earliest = earliest ?? now.addingTimeInterval(-5 * 365 * 86_400)
        self.words = words
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try container.decode(Kind.self, forKey: .kind)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? kind.usualName
        low = try container.decodeIfPresent(Double.self, forKey: .low) ?? 1
        high = try container.decodeIfPresent(Double.self, forKey: .high) ?? 1000
        places = try container.decodeIfPresent(Int.self, forKey: .places) ?? 2
        latest = try container.decodeIfPresent(Date.self, forKey: .latest) ?? Date()
        earliest = try container.decodeIfPresent(Date.self, forKey: .earliest) ?? latest.addingTimeInterval(-5 * 365 * 86_400)
        words = try container.decodeIfPresent(String.self, forKey: .words) ?? ""
    }

    /// The values of a list, which are written one to a line, or else with commas between them.
    public var listedValues: [String] {
        let parts = words.contains(where: \.isNewline) ? words.split(whereSeparator: \.isNewline) : words.split(separator: ",")
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// What has to be put right before the column can be filled. `nil` when nothing has.
    public var problem: String? {
        let called = name.trimmingCharacters(in: .whitespaces)
        if called.isEmpty { return "Give every column a name." }
        switch kind {
        case .oneOf: return listedValues.isEmpty ? "List the values for “\(called)”." : nil
        case .pattern: return words.trimmingCharacters(in: .whitespaces).isEmpty ? "Write the pattern for “\(called)”." : nil
        case .written: return words.trimmingCharacters(in: .whitespaces).isEmpty ? "Say what “\(called)” should hold." : nil
        default: return nil
        }
    }
}

/// How a step fills a folder with test data.
public struct TestDataOptions: Codable, Hashable, Sendable {
    public var fileCount: Int
    /// Each file has a number of rows between these two, drawn by chance.
    public var minRows: Int
    public var maxRows: Int
    public var format: DataFormat
    /// What the files are called, before their number.
    public var baseName: String
    public var columns: [DataColumn]

    public static let fileRange = 1...5000
    public static let rowRange = 0...100_000

    public init(fileCount: Int = 10, minRows: Int = 10, maxRows: Int = 100, format: DataFormat = .csv, baseName: String = "data", columns: [DataColumn] = []) {
        self.fileCount = fileCount
        self.minRows = minRows
        self.maxRows = maxRows
        self.format = format
        self.baseName = baseName
        self.columns = columns
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fileCount = try container.decodeIfPresent(Int.self, forKey: .fileCount) ?? 10
        minRows = try container.decodeIfPresent(Int.self, forKey: .minRows) ?? 10
        maxRows = try container.decodeIfPresent(Int.self, forKey: .maxRows) ?? 100
        format = try container.decodeIfPresent(DataFormat.self, forKey: .format) ?? .csv
        baseName = try container.decodeIfPresent(String.self, forKey: .baseName) ?? "data"
        columns = try container.decodeIfPresent([DataColumn].self, forKey: .columns) ?? []
    }

    /// What a new step starts with: a table of people, for the user to change.
    public static var usual: TestDataOptions {
        TestDataOptions(columns: [.uuid, .firstName, .lastName, .email, .street].map { DataColumn(kind: $0) })
    }

    /// Whether a text model has to think up some of the values.
    public var needsModel: Bool { columns.contains { $0.kind == .written } }

    /// The numbers as they are used, whatever was typed.
    public var files: Int { min(max(fileCount, Self.fileRange.lowerBound), Self.fileRange.upperBound) }
    public var rows: ClosedRange<Int> {
        let low = min(max(min(minRows, maxRows), Self.rowRange.lowerBound), Self.rowRange.upperBound)
        return low...min(max(minRows, maxRows, low), Self.rowRange.upperBound)
    }

    /// The first part of the files' names, without anything a file name cannot hold.
    public var stem: String {
        let cleaned = String(baseName.trimmingCharacters(in: .whitespacesAndNewlines).map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 })
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return trimmed.isEmpty ? "data" : trimmed
    }

    /// A name for a new column of a kind, which no other column has.
    public func freeName(for kind: DataColumn.Kind, besides id: UUID? = nil) -> String {
        let taken = Set(columns.filter { $0.id != id }.map(\.name))
        return ([kind.usualName] + (2...999).map { "\(kind.usualName)_\($0)" }).first { !taken.contains($0) } ?? kind.usualName
    }

    /// What has to be put right before files can be made, the first thing first.
    public var problems: [String] {
        if columns.isEmpty { return ["Add a column."] }
        var problems = columns.compactMap(\.problem)
        let names = columns.map { $0.name.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let twice = names.first(where: { name in names.count { $0 == name } > 1 }) { problems.append("Two columns are called “\(twice)”. Give each a name of its own.") }
        var seen = Set<String>()
        return problems.filter { seen.insert($0).inserted }
    }
}

/// A source of chance that gives the same numbers again from the same seed, so that tests can say what comes out.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// Makes up the rows of test data.
///
/// The values of a row go together: the email address is made of the names beside it, and the city, state and ZIP code are one place.
/// Phone numbers and email addresses are of the kinds set aside for examples, so that none of them is anybody's.
public struct TestDataMaker {
    private let options: TestDataOptions
    /// The values a text model thought up, by the id of the column they are for.
    private let lists: [UUID: [String]]
    private var generator: SeededGenerator
    private let calendar: Calendar

    public init(options: TestDataOptions, lists: [UUID: [String]] = [:], seed: UInt64? = nil) {
        self.options = options
        self.lists = lists
        generator = SeededGenerator(seed: seed ?? UInt64.random(in: 0...UInt64.max))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        self.calendar = calendar
    }

    /// The name of one of the files: "data-007.csv". The numbers are as long as the largest one, and at least three digits.
    public static func fileName(_ number: Int, of last: Int, options: TestDataOptions) -> String {
        let digits = max(3, String(last).count)
        return "\(options.stem)-" + String(repeating: "0", count: max(0, digits - String(number).count)) + "\(number).\(options.format.fileExtension)"
    }

    /// How many rows the next file has.
    public mutating func rowCount() -> Int { Int.random(in: options.rows, using: &generator) }

    /// A table of so many rows.
    public mutating func table(rows count: Int) -> DataTable {
        let names = options.columns.map { $0.name.trimmingCharacters(in: .whitespaces) }
        var rows: [[String]] = []
        rows.reserveCapacity(count)
        let hasPlace = options.columns.contains { [.city, .state, .zip].contains($0.kind) }
        for index in 0..<count {
            var row = Row(number: index + 1, hasPlace: hasPlace)
            rows.append(options.columns.map { value(of: $0, in: &row) })
        }
        return DataTable(header: names, rows: rows)
    }

    /// The first rows of a file as it will look, for showing before any file is made. Values that a text model has yet to think up stand as dots.
    public static func sample(_ options: TestDataOptions, rows: Int = 3) -> String {
        var maker = TestDataMaker(options: options, lists: Dictionary(uniqueKeysWithValues: options.columns.filter { $0.kind == .written }.map { ($0.id, ["…"]) }), seed: 7)
        return DataWriter.text(maker.table(rows: rows), as: options.format)
    }

    // MARK: One row

    /// What the values of one row have in common.
    private struct Row {
        var number: Int
        var hasPlace: Bool
        var first: String?
        var last: String?
        var place: (city: String, state: String, zip: String)?
    }

    private mutating func pick(_ list: [String]) -> String {
        list.isEmpty ? "" : list[Int.random(in: 0..<list.count, using: &generator)]
    }

    private mutating func digits(_ count: Int) -> String {
        (0..<count).map { _ in String(Int.random(in: 0...9, using: &generator)) }.joined()
    }

    private mutating func first(_ row: inout Row) -> String {
        if let first = row.first { return first }
        let first = pick(TestDataWords.firstNames)
        row.first = first
        return first
    }

    private mutating func last(_ row: inout Row) -> String {
        if let last = row.last { return last }
        let last = pick(TestDataWords.lastNames)
        row.last = last
        return last
    }

    private mutating func place(_ row: inout Row) -> (city: String, state: String, zip: String) {
        if let place = row.place { return place }
        let chosen = TestDataWords.places[Int.random(in: 0..<TestDataWords.places.count, using: &generator)]
        let place = (chosen.city, chosen.state, chosen.zip + digits(2))
        row.place = place
        return place
    }

    private mutating func date(in column: DataColumn) -> DateComponents {
        let from = min(column.earliest, column.latest).timeIntervalSinceReferenceDate, to = max(column.earliest, column.latest).timeIntervalSinceReferenceDate
        let moment = Date(timeIntervalSinceReferenceDate: from == to ? from : Double.random(in: from...to, using: &generator))
        return calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: moment)
    }

    private static func two(_ number: Int?) -> String {
        let number = number ?? 0
        return number < 10 ? "0\(number)" : "\(number)"
    }

    private mutating func value(of column: DataColumn, in row: inout Row) -> String {
        switch column.kind {
        case .firstName: return first(&row)
        case .lastName: return last(&row)
        case .fullName: return first(&row) + " " + last(&row)
        case .email:
            let name = (first(&row) + "." + last(&row)).lowercased().filter { $0.isLetter || $0 == "." }
            // A number now and then, as real addresses have, and to keep two people of one name apart.
            let number = Int.random(in: 0...2, using: &generator) == 0 ? String(Int.random(in: 1...99, using: &generator)) : ""
            return name + number + "@" + pick(TestDataWords.mailDomains)
        case .phone: return "(\(Int.random(in: 201...989, using: &generator))) 555-01" + digits(2)
        case .company: return pick(TestDataWords.companyNames) + " " + pick(TestDataWords.companyKinds)
        case .jobTitle: return pick(TestDataWords.jobTitles)
        case .street: return "\(Int.random(in: 1...9999, using: &generator)) " + pick(TestDataWords.streets) + " " + pick(TestDataWords.streetKinds)
        case .city: return place(&row).city
        case .state: return place(&row).state
        case .zip: return place(&row).zip
        // A row with an American city in it is in that country.
        case .country: return row.hasPlace ? "United States" : pick(TestDataWords.countries)
        case .uuid:
            var bytes = (0..<16).map { _ in UInt8.random(in: 0...255, using: &generator) }
            (bytes[6], bytes[8]) = (bytes[6] & 0x0F | 0x40, bytes[8] & 0x3F | 0x80)
            let hex = bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }
            return [hex[0..<4], hex[4..<6], hex[6..<8], hex[8..<10], hex[10..<16]].map { $0.joined() }.joined(separator: "-")
        case .rowNumber: return String(row.number)
        case .integer:
            let low = Int(min(column.low, column.high).rounded()), high = Int(max(column.low, column.high).rounded())
            return String(Int.random(in: low...max(low, high), using: &generator))
        case .decimal:
            let low = min(column.low, column.high), high = max(column.low, column.high)
            let places = min(max(column.places, DataColumn.placesRange.lowerBound), DataColumn.placesRange.upperBound)
            return String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), low == high ? low : Double.random(in: low...high, using: &generator))
        case .boolean: return Bool.random(using: &generator) ? "true" : "false"
        case .date:
            let parts = date(in: column)
            return "\(parts.year ?? 2000)-\(Self.two(parts.month))-\(Self.two(parts.day))"
        case .dateTime:
            let parts = date(in: column)
            return "\(parts.year ?? 2000)-\(Self.two(parts.month))-\(Self.two(parts.day))T\(Self.two(parts.hour)):\(Self.two(parts.minute)):\(Self.two(parts.second))Z"
        case .word: return pick(TestDataWords.words)
        case .sentence:
            let words = (0..<Int.random(in: 5...12, using: &generator)).map { _ in pick(TestDataWords.words) }.joined(separator: " ")
            return words.prefix(1).uppercased() + words.dropFirst() + "."
        case .oneOf: return pick(column.listedValues)
        case .pattern:
            var result = "", isLiteral = false
            for character in column.words.trimmingCharacters(in: .whitespaces) {
                if isLiteral {
                    result.append(character)
                    isLiteral = false
                    continue
                }
                switch character {
                case "\\": isLiteral = true
                case "#": result += digits(1)
                case "?": result.append(TestDataWords.letters[Int.random(in: 0..<26, using: &generator)])
                case "*": result.append(TestDataWords.lettersAndDigits[Int.random(in: 0..<36, using: &generator)])
                default: result.append(character)
                }
            }
            return result
        case .written: return pick(lists[column.id] ?? [])
        }
    }
}

/// Writes the files of test data into a folder.
public enum TestDataFiles {
    public struct Made: Equatable, Sendable {
        public var fileCount = 0
        public var rowCount = 0
        public var bytes: Int64 = 0
        public var firstName = ""
        public var lastName = ""
    }

    /// Why a folder should not be filled with test data, or `nil` if it may be. A few hundred files are no good in the home folder
    /// itself, and do harm among an app's own files.
    public static func problem(with folder: URL) -> String? {
        let path = PathPolicy.canonical(folder.path), home = PathPolicy.canonical(NSHomeDirectory())
        func isInside(_ root: String) -> Bool { path == root || path.hasPrefix(root + "/") }
        if path == "/" || path == "/Users" || path == "/Volumes" || path == home { return "Choose a folder of its own for the files, inside your home folder." }
        if isInside(PathPolicy.canonical(AppPaths.root.path)) { return "That folder is part of SpeedRacer's own data. Choose another." }
        if isInside(home + "/Library") || ["/System", "/Library", "/usr", "/bin", "/sbin", "/private/etc", "/dev", "/Applications"].contains(where: isInside) {
            return "That folder belongs to macOS or to an app. Choose a folder among your own files."
        }
        return nil
    }

    /// The number the files go on from: one more than the highest that a file of this name in the folder has. Nothing that is there is written over.
    static func firstNumber(in folder: URL, options: TestDataOptions) -> Int {
        let start = options.stem + "-", ending = "." + options.format.fileExtension
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let numbers = names.compactMap { name -> Int? in
            guard name.hasPrefix(start), name.hasSuffix(ending) else { return nil }
            return Int(name.dropFirst(start.count).dropLast(ending.count))
        }
        return (numbers.max() ?? 0) + 1
    }

    /// Fills `folder`, which is made when it is not there. `progress` is told how many files are written, now and then.
    /// When it is stopped half way, the files written so far stay.
    public static func write(_ options: TestDataOptions, lists: [UUID: [String]] = [:], seed: UInt64? = nil, to folder: URL,
                             progress: @Sendable (Int) async -> Void = { _ in }) async throws -> Made {
        if let problem = options.problems.first { throw DataFileError(problem) }
        if let problem = problem(with: folder) { throw DataFileError(problem) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw DataFileError("The folder \(folder.path) could not be made: \(error.localizedDescription)")
        }
        var maker = TestDataMaker(options: options, lists: lists, seed: seed)
        let first = firstNumber(in: folder, options: options), last = first + options.files - 1
        var made = Made(), lastTold = Date()
        for number in first...last {
            try Task.checkCancellation()
            let table = maker.table(rows: maker.rowCount())
            let name = TestDataMaker.fileName(number, of: last, options: options)
            let data = Data(DataWriter.text(table, as: options.format).utf8)
            do {
                try data.write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
            } catch {
                throw DataFileError("\(name) could not be written: \(error.localizedDescription)")
            }
            if made.fileCount == 0 { made.firstName = name }
            made.lastName = name
            made.fileCount += 1
            made.rowCount += table.rowCount
            made.bytes += Int64(data.count)
            if Date().timeIntervalSince(lastTold) > 0.2 {
                await progress(made.fileCount)
                lastTold = Date()
            }
        }
        return made
    }
}

/// The words test data is made of.
enum TestDataWords {
    static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    static let lettersAndDigits = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

    static let firstNames = """
        Aaliyah Aaron Abigail Adam Adrian Aisha Alan Alejandro Alice Amara Amelia Amir Andre Andrea Angela Anna Anthony Arjun Ava Beatrice \
        Benjamin Bianca Brandon Camila Carlos Carmen Caroline Charles Charlotte Chen Chloe Daniel David Diana Diego Dmitri Elena Eli Elijah \
        Emily Emma Ethan Eva Fatima Felix Fiona Gabriel Grace Hana Hannah Harper Hassan Henry Ines Isaac Isabella Ivan Jack Jamal James Jasmine \
        Javier Jin Jonas Jorge Joseph Julia Kai Karen Kenji Kevin Layla Leah Leo Liam Lily Linh Lucas Lucia Luna Malik Marcus Maria Mateo Maya \
        Mei Mia Michael Miguel Mohammed Naomi Natalie Nathan Nia Noah Nora Oliver Olivia Omar Oscar Patricia Paul Priya Quinn Rachel Rafael \
        Ravi Rebecca Robert Rosa Ruby Samuel Sara Sofia Sophie Stella Tariq Theo Thomas Uma Victor Victoria Wei William Yara Yusuf Zoe
        """.split(separator: " ").map(String.init)

    static let lastNames = """
        Abbott Adams Ahmed Allen Alvarez Anderson Bailey Baker Banerjee Barnes Bell Bennett Brooks Brown Campbell Carter Castillo Chavez Chen \
        Clark Collins Cook Cooper Cruz Davis Diaz Edwards Evans Fernandez Fischer Flores Foster Garcia Gomez Gonzalez Gray Green Gupta Hall \
        Harris Hernandez Hill Howard Hughes Ibrahim Jackson James Jenkins Johnson Jones Kelly Khan Kim King Kowalski Lee Lewis Li Lopez Martin \
        Martinez Mendoza Miller Mitchell Moore Morales Morgan Morris Murphy Nakamura Nelson Nguyen Novak Okafor Ortiz Park Parker Patel Perez \
        Peterson Phillips Price Ramirez Reed Reyes Richardson Rivera Roberts Robinson Rodriguez Rogers Ross Russo Sanchez Sanders Sato Schmidt \
        Scott Silva Singh Smith Stewart Sullivan Tanaka Taylor Thomas Thompson Torres Tran Turner Walker Wang Ward Watson White Williams Wilson \
        Wood Wright Yang Young Zhang
        """.split(separator: " ").map(String.init)

    /// Names kept for examples, where no mail goes to anyone.
    static let mailDomains = ["example.com", "example.org", "example.net", "mail.example.com", "work.example.org"]

    static let companyNames = """
        Alder Amber Anchor Apex Arbor Aster Atlas Beacon Birch Blue Bright Canyon Cedar Cobalt Copper Coral Crest Delta Ember Evergreen Falcon \
        Fern Flint Foundry Garnet Granite Harbor Hawthorn Heron Horizon Indigo Iron Juniper Kestrel Lantern Larch Linden Lumen Maple Meridian \
        Mesa Nimbus Northwind Oakfield Onyx Orchard Osprey Pebble Pine Prairie Quarry Redwood Ridge River Saffron Sage Silver Slate Summit \
        Thistle Tidewater Timber Vale Verdant Willow Zenith
        """.split(separator: " ").map(String.init)

    static let companyKinds = ["Analytics", "Bakery", "Capital", "Consulting", "Design", "Foods", "Freight", "Group", "Health", "Holdings", "Industries", "Labs",
                               "Logistics", "Media", "Networks", "Outfitters", "Partners", "Robotics", "Software", "Studio", "Supply", "Systems", "Works"]

    static let jobTitles = ["Account Manager", "Accountant", "Administrative Assistant", "Analyst", "Architect", "Buyer", "Carpenter", "Chef", "Civil Engineer",
                            "Copywriter", "Customer Support Specialist", "Data Engineer", "Dentist", "Designer", "Dispatcher", "Editor", "Electrician", "Estimator",
                            "Field Technician", "Financial Planner", "Graphic Designer", "HR Coordinator", "Inspector", "IT Administrator", "Lab Technician",
                            "Librarian", "Machinist", "Marketing Manager", "Mechanic", "Nurse", "Office Manager", "Operations Lead", "Paralegal", "Pharmacist",
                            "Photographer", "Product Manager", "Project Coordinator", "Recruiter", "Sales Associate", "Software Engineer", "Surveyor", "Teacher",
                            "Translator", "Warehouse Supervisor", "Web Developer", "Welder"]

    static let streets = """
        Adams Alder Ash Aspen Birch Bridge Broad Cedar Center Cherry Chestnut Church Clark College Cypress Dogwood Elm Forest Franklin Front \
        Garden Grant Green Grove Harbor Hickory High Highland Hill Jackson Jefferson Juniper King Lake Laurel Lincoln Linden Locust Madison \
        Magnolia Main Maple Market Meadow Mill Mulberry North Oak Orchard Park Pearl Pine Pleasant Poplar Prospect Ridge River Spring Spruce \
        Sunset Sycamore Union Valley Walnut Washington Water Willow
        """.split(separator: " ").map(String.init)

    static let streetKinds = ["Avenue", "Boulevard", "Court", "Drive", "Lane", "Place", "Road", "Street", "Street", "Street", "Way"]

    /// A city, its state, and the first three digits of ZIP codes there.
    static let places: [(city: String, state: String, zip: String)] = [
        ("Albuquerque", "NM", "871"), ("Anchorage", "AK", "995"), ("Atlanta", "GA", "303"), ("Austin", "TX", "787"), ("Baltimore", "MD", "212"),
        ("Birmingham", "AL", "352"), ("Boise", "ID", "837"), ("Boston", "MA", "021"), ("Buffalo", "NY", "142"), ("Burlington", "VT", "054"),
        ("Charleston", "SC", "294"), ("Charlotte", "NC", "282"), ("Chicago", "IL", "606"), ("Cincinnati", "OH", "452"), ("Cleveland", "OH", "441"),
        ("Columbus", "OH", "432"), ("Dallas", "TX", "752"), ("Denver", "CO", "802"), ("Des Moines", "IA", "503"), ("Detroit", "MI", "482"),
        ("El Paso", "TX", "799"), ("Fargo", "ND", "581"), ("Hartford", "CT", "061"), ("Honolulu", "HI", "968"), ("Houston", "TX", "770"),
        ("Indianapolis", "IN", "462"), ("Jacksonville", "FL", "322"), ("Kansas City", "MO", "641"), ("Las Vegas", "NV", "891"), ("Little Rock", "AR", "722"),
        ("Los Angeles", "CA", "900"), ("Louisville", "KY", "402"), ("Memphis", "TN", "381"), ("Miami", "FL", "331"), ("Milwaukee", "WI", "532"),
        ("Minneapolis", "MN", "554"), ("Nashville", "TN", "372"), ("New Orleans", "LA", "701"), ("New York", "NY", "100"), ("Newark", "NJ", "071"),
        ("Oklahoma City", "OK", "731"), ("Omaha", "NE", "681"), ("Orlando", "FL", "328"), ("Philadelphia", "PA", "191"), ("Phoenix", "AZ", "850"),
        ("Pittsburgh", "PA", "152"), ("Portland", "ME", "041"), ("Portland", "OR", "972"), ("Providence", "RI", "029"), ("Raleigh", "NC", "276"),
        ("Richmond", "VA", "232"), ("Sacramento", "CA", "958"), ("Salt Lake City", "UT", "841"), ("San Antonio", "TX", "782"), ("San Diego", "CA", "921"),
        ("San Francisco", "CA", "941"), ("Seattle", "WA", "981"), ("Sioux Falls", "SD", "571"), ("St. Louis", "MO", "631"), ("Tampa", "FL", "336"),
        ("Tucson", "AZ", "857"), ("Tulsa", "OK", "741"), ("Wichita", "KS", "672"), ("Wilmington", "DE", "198"),
    ]

    static let countries = ["Argentina", "Australia", "Austria", "Belgium", "Brazil", "Canada", "Chile", "Colombia", "Czechia", "Denmark", "Egypt", "Finland",
                            "France", "Germany", "Ghana", "Greece", "India", "Indonesia", "Ireland", "Italy", "Japan", "Kenya", "Malaysia", "Mexico", "Morocco",
                            "Netherlands", "New Zealand", "Nigeria", "Norway", "Peru", "Philippines", "Poland", "Portugal", "Singapore", "South Africa",
                            "South Korea", "Spain", "Sweden", "Switzerland", "Thailand", "Turkey", "United Kingdom", "United States", "Vietnam"]

    static let words = """
        about above across after again along always among answer around because become before begin below between bring build carry change \
        clear close color common cover course decide early enough every example family field figure follow friend garden gather general given \
        ground group happen heard heavy house idea include inside island kept known large later learn letter light listen little longer \
        matter measure middle minute morning mountain music nearly never north notice number often order paper pattern people perhaps picture \
        piece place plain point present problem product quick quiet question reach ready record remember river round second several short \
        simple since small sound south space special spring stand start still story street strong summer surface table through together toward \
        travel under until usual valley voice water weather whole window winter without wonder world written yellow young
        """.split(separator: " ").map(String.init)
}
