import Foundation

/// The kinds of image model the app can run from a single file.
public enum ImageFamily: String, Codable, CaseIterable, Sendable {
    case sd1, sd2, sdxl

    public var label: String {
        switch self {
        case .sd1: return "Stable Diffusion 1.5"
        case .sd2: return "Stable Diffusion 2"
        case .sdxl: return "SDXL"
        }
    }

    /// The edge of the square pictures the family was trained on. Other sizes keep about this many pixels.
    public var nativeEdge: Int {
        switch self {
        case .sd1, .sd2: return 512
        case .sdxl: return 1024
        }
    }
}

/// What a model file holds, worked out from the names of its tensors.
///
/// An image model has three parts: one that reads the prompt, one that forms the picture, and one
/// that turns the result into pixels. The app runs files that hold all three. Many repositories
/// ship the parts separately, and those files look the same from outside.
public struct CheckpointContents: Equatable, Sendable {
    public var hasPictureModel = false
    public var hasPromptReader = false
    public var hasPixelDecoder = false
    public var family: ImageFamily?
    /// How the weights are stored, for example "Q8_0" or "F16", when the file says.
    public var precision: String?

    public init() {}

    /// True when the file can make pictures by itself, with a kind of model the app knows.
    public var isComplete: Bool { family != nil && hasPictureModel && hasPromptReader && hasPixelDecoder }

    /// True when the file is some part of an image model, even one the app cannot use.
    public var isImageModel: Bool { hasPictureModel || hasPixelDecoder || hasPromptReader }

    /// Why the file cannot be used, in a sentence. `nil` when it can.
    public var problem: String? {
        if isComplete { return nil }
        if hasPictureModel, hasPromptReader, hasPixelDecoder {
            return "A kind of image model SpeedRacer does not run yet."
        }
        if hasPictureModel {
            var missing: [String] = []
            if !hasPromptReader { missing.append("the part that reads the prompt") }
            if !hasPixelDecoder { missing.append("the part that turns the result into pixels") }
            return "Only part of a model: it lacks \(missing.joined(separator: " and ")). SpeedRacer runs single-file models for now."
        }
        if hasPixelDecoder || hasPromptReader { return "A part of an image model, not one that makes pictures by itself." }
        return "Not an image model SpeedRacer recognizes."
    }

    /// `shapes` gives the dimensions of the tensors that have any bearing, by name. Without them a file
    /// in the image engine's own layout is taken for Stable Diffusion 1.5, the commoner of the two it could be.
    public static func classify(tensorNames: some Sequence<String>, shapes: [String: [Int]] = [:]) -> CheckpointContents {
        var contents = CheckpointContents()
        var classicNetwork = false, firstReader = false, secondReader = false, plainReader = false, openReader = false
        var readerWidth: Int?, loneReaderWidth: Int?
        for name in tensorNames {
            if name.hasPrefix("model.diffusion_model.") {
                contents.hasPictureModel = true
                if name.hasPrefix("model.diffusion_model.input_blocks.") { classicNetwork = true }
            } else if name.hasPrefix("first_stage_model.") {
                contents.hasPixelDecoder = true
            } else if name.hasPrefix("cond_stage_model.") {
                contents.hasPromptReader = true
                // Files converted by the image engine keep a second prompt reader under "1".
                if name.hasPrefix("cond_stage_model.1.") {
                    secondReader = true
                } else if name.hasPrefix("cond_stage_model.transformer.") {
                    plainReader = true
                    firstReader = true
                    if name.hasSuffix(GGUFMetadata.shapeSuffix), let shape = shapes[name] {
                        // The table has one row per word and one column per number in a word's vector.
                        readerWidth = shape.filter { $0 < 4096 }.max()
                    }
                } else if name.hasPrefix("cond_stage_model.model.") {
                    openReader = true
                }
            } else if name.hasPrefix("conditioner.embedders.") {
                contents.hasPromptReader = true
                if name.hasPrefix("conditioner.embedders.0.") {
                    firstReader = true
                    if name.hasSuffix(GGUFMetadata.shapeSuffix), let shape = shapes[name] { loneReaderWidth = shape.filter { $0 < 4096 }.max() }
                }
                if name.hasPrefix("conditioner.embedders.1.") { secondReader = true }
            }
        }
        // Newer families reuse the first prefix for a different kind of network, so the classic layout is checked too.
        if classicNetwork {
            if firstReader, secondReader { contents.family = .sdxl }
            else if openReader { contents.family = .sd2 }
            // Converted files name both older families' readers alike; version 2's is the wider one.
            else if plainReader { contents.family = (readerWidth ?? 768) >= 1024 ? .sd2 : .sd1 }
            // A few version 2 models are saved in the newer layout, with their one reader in the first place.
            // SDXL's refiner looks the same but for the reader's width, and cannot make pictures from a prompt alone.
            else if firstReader, loneReaderWidth == 1024 { contents.family = .sd2 }
        }
        return contents
    }

    // MARK: Reading files

    /// The most of a file's start that is read to find its tensor names.
    static let headerLimit = 8 << 20

    /// Reads a model file on this Mac. `nil` when it is neither GGUF nor safetensors.
    public static func read(fileAt url: URL) -> CheckpointContents? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let start = try? handle.read(upToCount: 1 << 20), start.count >= 16 else { return nil }
        if let wanted = SafetensorsHeader.byteCount(start), wanted > start.count, wanted <= headerLimit {
            try? handle.seek(toOffset: 0)
            guard let whole = try? handle.read(upToCount: wanted) else { return nil }
            return parse(whole)
        }
        if let contents = parse(start) { return contents }
        // A GGUF header does not say how long it is; a short read is the sign to read more.
        try? handle.seek(toOffset: 0)
        guard let more = try? handle.read(upToCount: headerLimit) else { return nil }
        return parse(more, acceptsPartial: true)
    }

    /// Reads a remote model file with one ranged request, or two when its header is long.
    public static func fetch(from url: URL, headers: [String: String] = [:], session: URLSession = .shared) async -> CheckpointContents? {
        guard let start = await RangedRead.start(of: url, headers: headers, maxBytes: 512 << 10, session: session), start.count >= 16 else { return nil }
        if let wanted = SafetensorsHeader.byteCount(start), wanted > start.count {
            guard wanted <= headerLimit, let whole = await RangedRead.start(of: url, headers: headers, maxBytes: wanted, session: session) else { return nil }
            return parse(whole)
        }
        if let contents = parse(start) { return contents }
        guard let more = await RangedRead.start(of: url, headers: headers, maxBytes: 3 << 20, session: session) else { return nil }
        return parse(more, acceptsPartial: true)
    }

    /// `acceptsPartial` classifies a GGUF file from the tensors that were read when the list was cut short.
    static func parse(_ data: Data, acceptsPartial: Bool = false) -> CheckpointContents? {
        if let header = SafetensorsHeader.parse(data) {
            var contents = classify(tensorNames: header.names, shapes: header.shapes)
            contents.precision = header.precision
            return contents
        }
        guard let meta = GGUFMetadata.parse(data, readsTensors: true) else { return nil }
        guard meta.hasAllTensorNames || (acceptsPartial && !meta.tensorNames.isEmpty) else { return nil }
        var contents = classify(tensorNames: meta.tensorNames, shapes: meta.tensorShapes)
        contents.precision = GGUFTensorType.dominant(in: meta.tensorTypes)
        return contents
    }
}

/// The start of a safetensors file: a length, then that many bytes of JSON describing every tensor.
enum SafetensorsHeader {
    /// How many bytes the length and the JSON take together, if this looks like a safetensors file.
    static func byteCount(_ data: Data) -> Int? {
        guard data.count >= 9 else { return nil }
        var length: UInt64 = 0
        for (index, byte) in data.prefix(8).enumerated() { length |= UInt64(byte) << (8 * UInt64(index)) }
        // The JSON starts straight after the length. A real header is never this large.
        guard length >= 2, length < 1 << 30, data[data.startIndex + 8] == UInt8(ascii: "{") else { return nil }
        return Int(length) + 8
    }

    /// The tensor names and the number type most of them use. `nil` when the header is not all there.
    static func parse(_ data: Data) -> (names: [String], precision: String?, shapes: [String: [Int]])? {
        guard let count = byteCount(data), data.count >= count,
              let object = try? JSONSerialization.jsonObject(with: data.subdata(in: (data.startIndex + 8)..<(data.startIndex + count))) as? [String: Any] else { return nil }
        var types: [String: Int] = [:]
        var names: [String] = []
        var shapes: [String: [Int]] = [:]
        names.reserveCapacity(object.count)
        for (name, value) in object where name != "__metadata__" {
            names.append(name)
            let entry = value as? [String: Any]
            if let type = entry?["dtype"] as? String { types[type, default: 0] += 1 }
            if name.hasSuffix(GGUFMetadata.shapeSuffix), let shape = entry?["shape"] as? [NSNumber] { shapes[name] = shape.map(\.intValue) }
        }
        return (names, types.max { $0.value < $1.value }?.key, shapes)
    }
}

/// The numeric types GGUF stores tensors in, by the format's own numbering.
enum GGUFTensorType {
    private static let names: [UInt32: String] = [
        0: "F32", 1: "F16", 2: "Q4_0", 3: "Q4_1", 6: "Q5_0", 7: "Q5_1", 8: "Q8_0", 9: "Q8_1",
        10: "Q2_K", 11: "Q3_K", 12: "Q4_K", 13: "Q5_K", 14: "Q6_K", 15: "Q8_K", 30: "BF16",
    ]

    /// The type most of the tensors use, which is what a quantized file is named after.
    static func dominant(in counts: [UInt32: Int]) -> String? {
        counts.max { $0.value < $1.value }.flatMap { names[$0.key] }
    }
}

/// Describes how precisely a file stores its weights, for showing beside its size.
public enum ImagePrecision {
    public static func label(_ precision: String?) -> String? {
        guard let precision = precision?.uppercased() else { return nil }
        switch precision {
        case "F32": return "Full quality, 32-bit"
        case "F16", "BF16": return "Full quality, 16-bit"
        default: return Quantization.named(precision)?.qualityLabel ?? precision
        }
    }

    /// Bits per weight, for ordering versions of one model from smallest to best.
    public static func bits(_ precision: String?) -> Double? {
        guard let precision = precision?.uppercased() else { return nil }
        switch precision {
        case "F32": return 32
        case "F16", "BF16": return 16
        default: return Quantization.named(precision)?.bitsPerWeight
        }
    }
}
