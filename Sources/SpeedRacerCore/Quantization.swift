import Foundation

/// How a model's weights were compressed. Decides its size, speed and how much quality it kept.
public struct Quantization: Codable, Hashable, Sendable {
    /// Canonical upper-case name, for example "Q4_K_M".
    public let name: String
    /// Average bits stored per weight, approximately.
    public let bitsPerWeight: Double

    public init(name: String, bitsPerWeight: Double) {
        self.name = name
        self.bitsPerWeight = bitsPerWeight
    }

    /// The bit depth the scheme is named for: 4 for Q4_K_M and IQ4_XS, 2 for Q2_K_XL, 16 for F16.
    ///
    /// Variants of one depth differ in average bits per weight (larger ones keep a few tensors at
    /// higher precision), but the depth is what sets how much of the model's ability survives.
    public var nominalBits: Int {
        if name.hasPrefix("F") || name.hasPrefix("BF") { return Int(bitsPerWeight) }
        return name.first(where: \.isNumber).flatMap { Int(String($0)) } ?? Int(bitsPerWeight)
    }

    public var qualityLabel: String {
        if nominalBits <= 2 { return bitsPerWeight < 2.6 ? "Very lossy" : "Lossy" }
        switch bitsPerWeight {
        case ..<2.6: return "Very lossy"
        case ..<3.4: return "Lossy"
        case ..<4.2: return "Reduced quality"
        case ..<5.2: return "Balanced"
        case ..<6.2: return "High quality"
        case ..<9: return "Near-lossless"
        default: return "Full precision"
        }
    }

    public var qualityNote: String {
        if nominalBits <= 2, bitsPerWeight >= 2.6 { return "Noticeably worse than the original model. Use when nothing larger fits." }
        switch bitsPerWeight {
        case ..<2.6: return "Heavily compressed. Expect clearly worse answers; only worth it to squeeze a big model in."
        case ..<3.4: return "Noticeably worse than the original model. Use when nothing larger fits."
        case ..<4.2: return "Some quality lost compared with 4-bit. A fair trade when memory is short."
        case ..<5.2: return "The usual sweet spot: close to full quality at about a third of the size."
        case ..<6.2: return "Slightly better than 4-bit, for a bigger and slower file."
        case ..<9: return "Practically indistinguishable from the original, at about twice the size of 4-bit."
        default: return "Uncompressed weights. Largest and slowest, with no practical quality gain for chat."
        }
    }

    /// Approximate bits per weight by scheme, from llama.cpp's quantize tool.
    private static let table: [String: Double] = [
        "IQ1_S": 1.56, "IQ1_M": 1.75,
        "IQ2_XXS": 2.06, "IQ2_XS": 2.31, "IQ2_S": 2.5, "IQ2_M": 2.7,
        "Q2_K_S": 2.9, "Q2_K": 3.0, "Q2_K_L": 3.4, "Q2_K_XL": 3.5,
        "IQ3_XXS": 3.06, "IQ3_XS": 3.3, "IQ3_S": 3.44, "IQ3_M": 3.66,
        "Q3_K_S": 3.5, "Q3_K_M": 3.91, "Q3_K_L": 4.27, "Q3_K_XL": 4.5, "Q3_K": 3.91,
        "IQ4_XS": 4.25, "IQ4_NL": 4.5,
        "Q4_0": 4.55, "Q4_1": 5.0, "Q4_K_S": 4.58, "Q4_K_M": 4.85, "Q4_K_L": 5.0, "Q4_K_XL": 5.2, "Q4_K": 4.85,
        "Q5_0": 5.5, "Q5_1": 6.0, "Q5_K_S": 5.54, "Q5_K_M": 5.69, "Q5_K_L": 5.9, "Q5_K_XL": 6.0, "Q5_K": 5.69,
        "Q6_K": 6.59, "Q6_K_L": 6.8, "Q6_K_XL": 7.0,
        "Q8_0": 8.5, "Q8_K": 8.5, "Q8_K_XL": 9.5,
        "F16": 16, "BF16": 16, "F32": 32,
    ]

    /// GGUF `general.file_type` values.
    private static let fileTypes: [Int: String] = [
        0: "F32", 1: "F16", 2: "Q4_0", 3: "Q4_1", 7: "Q8_0", 8: "Q5_0", 9: "Q5_1",
        10: "Q2_K", 11: "Q3_K_S", 12: "Q3_K_M", 13: "Q3_K_L", 14: "Q4_K_S", 15: "Q4_K_M",
        16: "Q5_K_S", 17: "Q5_K_M", 18: "Q6_K", 19: "IQ2_XXS", 20: "IQ2_XS", 21: "Q2_K_S",
        22: "IQ3_XS", 23: "IQ3_XXS", 24: "IQ1_S", 25: "IQ4_NL", 26: "IQ3_S", 27: "IQ3_M",
        28: "IQ2_S", 29: "IQ2_M", 30: "IQ4_XS", 31: "IQ1_M", 32: "BF16",
    ]

    public static func named(_ raw: String) -> Quantization? {
        var name = raw.uppercased()
        if name == "FP16" { name = "F16" }
        if name == "FP32" { name = "F32" }
        guard let bits = table[name] else { return nil }
        return Quantization(name: name, bitsPerWeight: bits)
    }

    public static func fileType(_ value: Int) -> Quantization? {
        fileTypes[value].flatMap(named)
    }

    private static let pattern = try! NSRegularExpression(
        pattern: "(?<![A-Z0-9])(IQ[1-4]_(?:XXS|XS|NL|S|M)|Q[2-8]_K_(?:XL|S|M|L)|Q[2-8]_K|Q[2-8]_[01]|BF16|FP16|F16|FP32|F32)(?![A-Z0-9]|_\\d)"
    )

    /// Finds the quantization in a file name or tag such as `Llama-3.1-8B-Q4_K_M.gguf` or `3b-instruct-q8_0`.
    public static func parse(from text: String) -> Quantization? {
        let upper = text.uppercased()
        let range = NSRange(upper.startIndex..., in: upper)
        // The last match wins: model names can contain things like "F16" earlier on.
        guard let match = pattern.matches(in: upper, range: range).last,
              let found = Range(match.range(at: 1), in: upper) else { return nil }
        return named(String(upper[found]))
    }
}

/// Reads the model size that hubs put in names: "8B", "3.8b", "270M", and "35B-A3B" for mixture-of-experts.
public enum ParameterCount {
    private static let moe = try! NSRegularExpression(
        pattern: "(?<![A-Za-z0-9.])(\\d+(?:\\.\\d+)?)B-A(\\d+(?:\\.\\d+)?)B(?![A-Za-z0-9])", options: .caseInsensitive)
    private static let plain = try! NSRegularExpression(
        pattern: "(?<![A-Za-z0-9.])(\\d+(?:\\.\\d+)?)\\s?([BM])(?![A-Za-z0-9])", options: .caseInsensitive)

    public struct Parsed: Equatable, Sendable {
        public var total: Double
        /// For mixture-of-experts models, the share of weights used for each token.
        public var activeFraction: Double?
    }

    public static func parse(from text: String) -> Parsed? {
        let range = NSRange(text.startIndex..., in: text)
        if let match = moe.firstMatch(in: text, range: range),
           let total = number(match, 1, text), let active = number(match, 2, text), total > 0, active <= total {
            return Parsed(total: total * 1e9, activeFraction: active / total)
        }
        for match in plain.matches(in: text, range: range) {
            guard let value = number(match, 1, text), let unitRange = Range(match.range(at: 2), in: text) else { continue }
            let count = value * (text[unitRange].uppercased() == "B" ? 1e9 : 1e6)
            // Skip things that are clearly not a parameter count, such as "4M" context notes or "1000B".
            if count >= 20e6, count <= 2e12 { return Parsed(total: count, activeFraction: nil) }
        }
        return nil
    }

    private static func number(_ match: NSTextCheckingResult, _ group: Int, _ text: String) -> Double? {
        Range(match.range(at: group), in: text).flatMap { Double(text[$0]) }
    }

    /// "8B", "3.2B", "270M".
    public static func label(_ count: Double) -> String {
        if count >= 1e9 {
            let billions = count / 1e9
            return billions >= 10 || abs(billions - billions.rounded()) < 0.05
                ? String(format: "%.0fB", billions) : String(format: "%.1fB", billions)
        }
        return String(format: "%.0fM", count / 1e6)
    }
}
