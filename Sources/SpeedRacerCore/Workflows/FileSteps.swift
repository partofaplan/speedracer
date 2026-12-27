import Foundation
import PDFKit

/// How a step puts the data files of a folder together.
public struct CombineOptions: Codable, Hashable, Sendable {
    /// The kinds of file that are read. Empty for all of them.
    public var formats: [DataFormat]
    public var includesSubfolders: Bool
    /// The kind of file that is written.
    public var output: DataFormat
    /// What the file is called, without its ending.
    public var name: String
    /// Adds a column that says which file each row is from.
    public var namesSource: Bool
    /// A folder that a copy of the file is put in. Empty for none: the file is then kept with the run alone.
    public var copyFolder: String

    public static let sourceColumn = "source_file"

    public init(formats: [DataFormat] = [], includesSubfolders: Bool = false, output: DataFormat = .csv, name: String = "combined",
                namesSource: Bool = false, copyFolder: String = "") {
        self.formats = formats
        self.includesSubfolders = includesSubfolders
        self.output = output
        self.name = name
        self.namesSource = namesSource
        self.copyFolder = copyFolder
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        formats = try container.decodeIfPresent([DataFormat].self, forKey: .formats) ?? []
        includesSubfolders = try container.decodeIfPresent(Bool.self, forKey: .includesSubfolders) ?? false
        output = try container.decodeIfPresent(DataFormat.self, forKey: .output) ?? .csv
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "combined"
        namesSource = try container.decodeIfPresent(Bool.self, forKey: .namesSource) ?? false
        copyFolder = try container.decodeIfPresent(String.self, forKey: .copyFolder) ?? ""
    }

    /// The kinds that are read, in their usual order.
    public var reads: [DataFormat] { formats.isEmpty ? DataFormat.allCases : DataFormat.allCases.filter(formats.contains) }

    /// The file's name with its ending.
    public var fileName: String {
        let cleaned = String(name.trimmingCharacters(in: .whitespacesAndNewlines).map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 })
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return (trimmed.isEmpty ? "combined" : trimmed) + "." + output.fileExtension
    }
}

/// Reads the data files of a folder and writes their rows as one file.
public enum DataCombiner {
    public struct Made: Equatable, Sendable {
        /// The files whose rows are in the result.
        public var fileCount = 0
        public var rowCount = 0
        public var columnCount = 0
        public var bytes: Int64 = 0
        /// The files that could not be read, each with the reason.
        public var skipped: [String] = []
    }

    /// The data files in a folder, in the order of their names as the Finder has it. `besides` is a name to leave out: the result of an earlier time.
    public static func files(in folder: URL, options: CombineOptions, besides: String? = nil) throws -> [URL] {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder) else { throw DataFileError("The folder \(folder.path) is not there.") }
        // One file can be named in place of a folder.
        guard isFolder.boolValue else { return [folder] }
        let reads = Set(options.reads)
        var found: [URL] = []
        if options.includesSubfolders {
            let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let url = walker?.nextObject() as? URL { found.append(url) }
        } else {
            found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
        }
        let stem = besides.map { ($0 as NSString).deletingPathExtension }
        return found
            .filter { url in
                guard let format = DataFormat.of(url), reads.contains(format), (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return false }
                guard let stem, let besides, url.pathExtension == (besides as NSString).pathExtension else { return true }
                // What this step wrote here before, and the numbered ones beside it.
                let name = url.deletingPathExtension().lastPathComponent
                return !(name == stem || (name.hasPrefix(stem + " ") && Int(name.dropFirst(stem.count + 1)) != nil))
            }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Puts the rows of `files` together and writes them to `url`. A file that cannot be read is left out and named in the result.
    public static func combine(_ files: [URL], options: CombineOptions, to url: URL, progress: @Sendable (Int) async -> Void = { _ in }) async throws -> Made {
        guard !files.isEmpty else {
            let kinds = options.reads.map(\.shortLabel)
            throw DataFileError("There are no \(kinds.count > 1 ? kinds.dropLast().joined(separator: ", ") + " or " + kinds[kinds.count - 1] : kinds[0]) files in the folder.")
        }
        var table = DataTable(), made = Made(), lastTold = Date()
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            do {
                let one = try DataReader.table(at: file)
                table.add(one, extra: options.namesSource ? [(CombineOptions.sourceColumn, file.lastPathComponent)] : [])
                made.fileCount += 1
            } catch {
                made.skipped.append("\(file.lastPathComponent): \(error.localizedDescription)")
            }
            if Date().timeIntervalSince(lastTold) > 0.2 {
                await progress(index + 1)
                lastTold = Date()
            }
        }
        guard made.fileCount > 0 else { throw DataFileError("None of the files could be read. \(made.skipped.prefix(3).joined(separator: " "))") }
        let data = Data(DataWriter.text(table, as: options.output).utf8)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            throw DataFileError("The combined file could not be written: \(error.localizedDescription)")
        }
        (made.rowCount, made.columnCount, made.bytes) = (table.rowCount, table.columns.count, Int64(data.count))
        return made
    }

    /// A place in `folder` for a file of this name that takes nothing's place: numbered when the name is taken.
    public static func freeURL(for name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension, ending = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name), number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(number).\(ending)")
            number += 1
        }
        return candidate
    }
}

/// The text of PDFs, for a model to read.
public enum PDFText {
    /// The PDFs a step reads: the file itself, or those in the folder, in the order of their names.
    public static func files(at url: URL) throws -> [URL] {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { throw DataFileError("\(url.path) is not there.") }
        guard isFolder.boolValue else {
            guard url.pathExtension.lowercased() == "pdf" else { throw DataFileError("\(url.lastPathComponent) is not a PDF.") }
            return [url]
        }
        let found = ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !found.isEmpty else { throw DataFileError("There are no PDFs in the folder \(url.lastPathComponent).") }
        return found
    }

    /// The text of each page of a PDF, as it was written into the file. Pages that are pictures of text, as from a scanner, have none.
    public static func pages(of url: URL) throws -> [String] {
        guard let document = PDFDocument(url: url) else { throw DataFileError("\(url.lastPathComponent) could not be opened as a PDF.") }
        guard !document.isLocked else { throw DataFileError("\(url.lastPathComponent) is locked with a password.") }
        let pages = (0..<document.pageCount).map { index -> String in
            var text = document.page(at: index)?.string ?? ""
            text.unicodeScalars.removeAll { $0 == "\u{FFFD}" || ($0.properties.generalCategory == .control && $0 != "\n" && $0 != "\t") }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard pages.contains(where: { !$0.isEmpty }) else {
            throw DataFileError("\(url.lastPathComponent) has no text in it. Its pages may be pictures, as from a scanner, which SpeedRacer cannot read.")
        }
        return pages
    }

    /// The pages as parts of at most about `limit` characters each, for a model that cannot read them all at once. A part ends where a page
    /// does when it can, and a page that is too long by itself is divided where a paragraph or a sentence ends.
    public static func parts(of pages: [String], limit: Int) -> [String] {
        let limit = max(limit, 200)
        var parts: [String] = [], current = ""
        func close() {
            let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { parts.append(text) }
            current = ""
        }
        for page in pages where !page.isEmpty {
            if !current.isEmpty, current.count + page.count + 2 > limit { close() }
            var rest = Substring(page)
            while rest.count > limit {
                // As late as it can be divided, and never so early that a part is next to nothing.
                let window = rest.prefix(limit), earliest = window.index(window.startIndex, offsetBy: limit / 2)
                let end = ["\n\n", "\n", ". ", " "].lazy.compactMap { window.range(of: $0, options: .backwards, range: earliest..<window.endIndex)?.upperBound }.first ?? window.endIndex
                current += rest[..<end]
                close()
                rest = rest[end...]
            }
            current += (current.isEmpty ? "" : "\n\n") + rest
        }
        close()
        return parts
    }
}
