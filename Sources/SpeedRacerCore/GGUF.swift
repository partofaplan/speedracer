import Foundation

/// The facts in a GGUF file's header that the estimator needs.
///
/// Only the start of the file is read. Parsing stops quietly when the data runs out,
/// so a truncated prefix (a ranged HTTP read) still yields the keys that came before the cut.
public struct GGUFMetadata: Sendable, Equatable {
    public var version: UInt32 = 0
    public var tensorCount: UInt64 = 0
    public var strings: [String: String] = [:]
    public var numbers: [String: Double] = [:]
    /// False when the data ended before every key was read.
    public var isComplete = false
    /// The names of the file's tensors, when they were asked for.
    public var tensorNames: [String] = []
    /// How many numbers are stored in each of the format's numeric types, when the names were asked for. Numbers and not
    /// tensors are counted: a quantized file keeps its many small tensors whole, and they would outvote the few large ones.
    public var tensorTypes: [UInt32: Int] = [:]
    /// The dimensions of the tensors `keepsShape` picks out, when the names were asked for.
    public var tensorShapes: [String: [Int]] = [:]
    /// False when the data ended before every tensor was listed.
    public var hasAllTensorNames = false

    /// Tensors whose dimensions are kept: the table of word vectors, whose width tells model families apart.
    static let shapeSuffix = "token_embedding.weight"
    /// The layers where a picture network takes in the prompt and the picture. Their widths tell the newer families apart.
    static let inputLayers = ["txt_in.weight", "img_in.weight", "cap_embedder.1.weight",
                              "text_embedder.proj.weight", "video_embedder.weight",
                              // The same for a video network, with the layer the result leaves by.
                              "text_embedding.0.weight", "patch_embedding.weight", "head.head.weight"]

    /// True for the few tensors whose dimensions say which family a model belongs to.
    static func keepsShape(of name: String) -> Bool {
        name.hasSuffix(shapeSuffix) || inputLayers.contains { name.hasSuffix($0) }
    }

    public var architecture: String? { strings["general.architecture"] }
    public var name: String? { strings["general.name"] ?? strings["general.basename"] }
    public var sizeLabel: String? { strings["general.size_label"] }
    public var hasChatTemplate: Bool { strings["tokenizer.chat_template"] != nil }

    private func arch(_ key: String) -> Double? {
        architecture.flatMap { numbers["\($0).\(key)"] }
    }

    public var contextLength: Int? { arch("context_length").map(Int.init) }
    public var blockCount: Int? { arch("block_count").map(Int.init) }
    public var embeddingLength: Int? { arch("embedding_length").map(Int.init) }
    public var headCount: Int? { arch("attention.head_count").map(Int.init) }
    public var headCountKV: Int? { arch("attention.head_count_kv").map(Int.init) }
    public var parameterCount: Double? { numbers["general.parameter_count"] }
    public var quantization: Quantization? { numbers["general.file_type"].flatMap { Quantization.fileType(Int($0)) } }

    /// Width of the keys and values cached per layer for each token of context.
    public var kvWidth: Int? {
        guard let embedding = embeddingLength else { return nil }
        guard let heads = headCount, let kvHeads = headCountKV, heads > 0, kvHeads > 0 else { return embedding }
        return embedding / heads * kvHeads
    }

    /// `readsTensors` also lists the tensors, which follow the keys. Image models are told apart by them.
    public static func parse(_ data: Data, readsTensors: Bool = false) -> GGUFMetadata? {
        var reader = Reader(data: data)
        guard let magic = reader.u32(), magic == 0x4655_4747 else { return nil }  // "GGUF"
        var meta = GGUFMetadata()
        guard let version = reader.u32(), version >= 2, let tensors = reader.u64(), let count = reader.u64() else {
            return nil
        }
        meta.version = version
        meta.tensorCount = tensors
        var read: UInt64 = 0
        while read < count {
            guard let key = reader.string(), let type = reader.u32() else { return meta }
            guard reader.value(type: type, key: key, into: &meta) else { return meta }
            read += 1
        }
        meta.isComplete = true
        guard readsTensors else { return meta }
        var listed: UInt64 = 0
        while listed < tensors {
            // Each entry: name, number of dimensions, the dimensions, the storage type, where its data starts.
            guard let name = reader.string(limit: 4096), let dimensions = reader.u32(), dimensions <= 16 else { return meta }
            var shape: [Int] = []
            for _ in 0..<dimensions {
                guard let size = reader.u64() else { return meta }
                shape.append(Int(clamping: size))
            }
            guard let type = reader.u32(), reader.skip(8) else { return meta }
            if keepsShape(of: name) { meta.tensorShapes[name] = shape }
            meta.tensorNames.append(name)
            let numbers = shape.reduce(1.0) { $0 * Double($1) }
            meta.tensorTypes[type, default: 0] += Int(min(max(numbers, 1), 1e15))
            listed += 1
        }
        meta.hasAllTensorNames = true
        return meta
    }

    /// Reads the header of a file on disk.
    public static func read(fileAt url: URL, maxBytes: Int = 4 << 20, readsTensors: Bool = false) -> GGUFMetadata? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes) else { return nil }
        return parse(data, readsTensors: readsTensors)
    }

    /// Reads the header of a remote file with one ranged request.
    public static func fetch(from url: URL, headers: [String: String] = [:], maxBytes: Int = 384 << 10,
                             readsTensors: Bool = false, session: URLSession = .shared) async -> GGUFMetadata? {
        guard let data = await RangedRead.start(of: url, headers: headers, maxBytes: maxBytes, session: session) else { return nil }
        return parse(data, readsTensors: readsTensors)
    }
}

/// Reads the beginning of a remote file with one ranged request.
enum RangedRead {
    static func start(of url: URL, headers: [String: String] = [:], maxBytes: Int, session: URLSession = .shared) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        request.setValue("bytes=0-\(maxBytes - 1)", forHTTPHeaderField: "Range")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            // A server that ignores Range would send the whole file, so stop reading at the limit.
            var data = Data()
            data.reserveCapacity(maxBytes)
            var buffer = [UInt8]()
            buffer.reserveCapacity(1 << 16)
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count == 1 << 16 {
                    data.append(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
                if data.count + buffer.count >= maxBytes { break }
            }
            data.append(contentsOf: buffer)
            return data
        } catch {
            return nil
        }
    }

    /// Whether a server says that it does not give a file to just anyone. Nothing of the file is read.
    static func isRefused(_ url: URL, headers: [String: String] = [:]) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 20
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        guard let (_, response) = try? await URLSession.shared.data(for: request), let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return status == 401 || status == 403
    }
}

private struct Reader {
    let data: Data
    var offset = 0

    init(data: Data) {
        // Rebase so indices start at zero whatever slice was passed in.
        self.data = Data(data)
    }

    mutating func fixed<T: FixedWidthInteger>(_: T.Type) -> T? {
        let size = MemoryLayout<T>.size
        guard offset + size <= data.count else { return nil }
        var value: T = 0
        withUnsafeMutableBytes(of: &value) { target in
            data.copyBytes(to: target.bindMemory(to: UInt8.self), from: offset..<(offset + size))
        }
        offset += size
        return T(littleEndian: value)
    }

    mutating func u32() -> UInt32? { fixed(UInt32.self) }
    mutating func u64() -> UInt64? { fixed(UInt64.self) }

    mutating func skip(_ count: UInt64) -> Bool {
        guard count <= UInt64(data.count - offset) else { return false }
        offset += Int(count)
        return true
    }

    /// `keep` false skips the bytes without building a String.
    mutating func string(keep: Bool = true, limit: Int = 1 << 20) -> String? {
        guard let length = u64(), length <= UInt64(data.count - offset) else { return nil }
        let start = offset
        offset += Int(length)
        guard keep, length <= UInt64(limit) else { return "" }
        return String(decoding: data[start..<offset], as: UTF8.self)
    }

    private static func width(of type: UInt32) -> UInt64? {
        switch type {
        case 0, 1, 7: return 1
        case 2, 3: return 2
        case 4, 5, 6: return 4
        case 10, 11, 12: return 8
        default: return nil
        }
    }

    mutating func number(type: UInt32) -> Double? {
        switch type {
        case 0: return fixed(UInt8.self).map(Double.init)
        case 1: return fixed(Int8.self).map(Double.init)
        case 2: return fixed(UInt16.self).map(Double.init)
        case 3: return fixed(Int16.self).map(Double.init)
        case 4: return fixed(UInt32.self).map(Double.init)
        case 5: return fixed(Int32.self).map(Double.init)
        case 6: return fixed(UInt32.self).map { Double(Float(bitPattern: $0)) }
        case 7: return fixed(UInt8.self).map { $0 == 0 ? 0 : 1 }
        case 10: return fixed(UInt64.self).map(Double.init)
        case 11: return fixed(Int64.self).map(Double.init)
        case 12: return fixed(UInt64.self).map { Double(bitPattern: $0) }
        default: return nil
        }
    }

    /// Reads one value. Returns false when the data ran out or the type is unknown.
    mutating func value(type: UInt32, key: String, into meta: inout GGUFMetadata) -> Bool {
        switch type {
        case 8:
            // Chat templates can be long; everything else worth keeping is short.
            guard let text = string(keep: true) else { return false }
            if key == "tokenizer.chat_template" { meta.strings[key] = text.isEmpty ? "" : "present" }
            else if text.utf8.count <= 512 { meta.strings[key] = text }
            return true
        case 9:
            guard let elementType = u32(), let count = u64() else { return false }
            if let width = Reader.width(of: elementType) {
                let (bytes, overflow) = count.multipliedReportingOverflow(by: width)
                return !overflow && skip(bytes)
            }
            guard elementType == 8 else { return false }  // nested arrays do not occur in practice
            for _ in 0..<count where string(keep: false) == nil { return false }
            return true
        default:
            guard let number = number(type: type) else { return false }
            meta.numbers[key] = number
            return true
        }
    }
}
