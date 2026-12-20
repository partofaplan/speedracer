import AppKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// What the app can tell a model about a file without the model seeing the file itself.
public struct FileFacts: Sendable, Equatable {
    public var name: String
    /// The system's description of the file type, such as "PDF document".
    public var kind: String?
    public var bytes: Int64
    /// Addresses the file was downloaded from, as macOS recorded them.
    public var downloadedFrom: [String] = []
    /// Short facts such as a page count or pixel size.
    public var details: [String] = []
    /// The start of the file's text, when it has readable text.
    public var excerpt: String?

    public init(name: String, kind: String? = nil, bytes: Int64) {
        self.name = name
        self.kind = kind
        self.bytes = bytes
    }

    /// Files larger than this are described by name and type only.
    static let contentReadLimit: Int64 = 60 << 20

    /// Collects the facts. This reads from disk and can take a moment for large documents.
    public static func gather(_ url: URL, readsContents: Bool = true, excerptLimit: Int = 1200) -> FileFacts {
        let bytes = FileSnapshot.of(url)?.bytes ?? 0
        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        var facts = FileFacts(name: url.lastPathComponent, kind: type?.localizedDescription, bytes: bytes)
        facts.downloadedFrom = whereFroms(url)

        if let type, type.conforms(to: .image), let size = imageSize(url) {
            facts.details.append("\(size.width) × \(size.height) pixels")
        }
        if type?.conforms(to: .pdf) == true, let document = PDFDocument(url: url) {
            facts.details.append(document.pageCount == 1 ? "1 page" : "\(document.pageCount) pages")
        }
        guard readsContents, let found = text(of: url, limit: excerptLimit * 2) else { return facts }
        facts.excerpt = tidy(found.text, limit: excerptLimit)
        return facts
    }

    /// Text formats the system does not always classify as text.
    static let plainTextExtensions: Set<String> = ["md", "markdown", "log", "csv", "tsv", "yaml", "yml", "toml", "ini", "conf", "env", "srt", "ics", "vcf"]

    /// The start of a file's text with its line breaks kept, or `nil` when it has no readable text.
    ///
    /// Covers plain text, PDFs and word-processor documents. `truncated` says whether more followed.
    public static func text(of url: URL, limit: Int) -> (text: String, truncated: Bool)? {
        let bytes = FileSnapshot.of(url)?.bytes ?? 0
        guard bytes > 0, bytes <= contentReadLimit, limit > 0 else { return nil }
        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        var text: String?
        var more = false

        if type?.conforms(to: .pdf) == true {
            guard let document = PDFDocument(url: url), !document.isLocked else { return nil }
            var pages = ""
            var index = 0
            while index < document.pageCount, pages.count <= limit {
                pages += (document.page(at: index)?.string ?? "") + "\n"
                index += 1
            }
            more = index < document.pageCount
            text = pages
        } else if ["rtf", "doc", "docx", "odt"].contains(ext) {
            text = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
        } else if type?.conforms(to: .text) == true || plainTextExtensions.contains(ext) || (type == nil && ext.isEmpty) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            let wanted = max(limit * 4, 4096)
            guard let data = try? handle.read(upToCount: wanted), !data.isEmpty else { return nil }
            // A zero byte means this is not text after all, whatever the name says.
            guard !data.contains(0) else { return nil }
            more = Int64(data.count) < bytes
            text = String(decoding: data, as: UTF8.self)
        }
        guard var found = text else { return nil }
        found.unicodeScalars.removeAll { scalar in
            scalar == "\u{FFFD}" || (scalar.properties.generalCategory == .control && scalar != "\n" && scalar != "\t")
        }
        found = found.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !found.isEmpty else { return nil }
        if found.count > limit {
            found = String(found.prefix(limit))
            more = true
        }
        return (found, more)
    }

    /// Collapses runs of whitespace, drops control characters, and cuts to a length.
    static func tidy(_ text: String, limit: Int) -> String? {
        var result = ""
        var lastWasSpace = true
        for scalar in text.unicodeScalars {
            if scalar == "\u{FFFD}" || (scalar.properties.generalCategory == .control && !CharacterSet.whitespacesAndNewlines.contains(scalar)) {
                continue
            }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !lastWasSpace { result.unicodeScalars.append(" ") }
                lastWasSpace = true
            } else {
                result.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
            if result.unicodeScalars.count >= limit { break }
        }
        let trimmed = result.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func imageSize(_ url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        return (width, height)
    }

    /// Reads where macOS says a file was downloaded from.
    static func whereFroms(_ url: URL) -> [String] {
        let name = "com.apple.metadata:kMDItemWhereFroms"
        let length = getxattr(url.path, name, nil, 0, 0, 0)
        guard length > 0, length < 1 << 16 else { return [] }
        var data = Data(count: length)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, length, 0, 0) }
        guard read == length, let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else { return [] }
        return shortened(list)
    }

    /// Keeps the site and path of each address. Queries are dropped: they are long and often hold access tokens.
    static func shortened(_ addresses: [String]) -> [String] {
        var seen = Set<String>()
        return addresses.compactMap { address -> String? in
            guard var parts = URLComponents(string: address), let host = parts.host, !host.isEmpty else { return nil }
            parts.query = nil
            parts.fragment = nil
            parts.user = nil
            parts.password = nil
            let text = String((host + parts.path).prefix(160))
            return seen.insert(text).inserted ? text : nil
        }
        .prefix(3).map { $0 }
    }
}
