import Foundation

/// Measured llama.cpp text-generation speeds on Apple Silicon, and a per-chip cost model fitted to them.
///
/// Source: the llama.cpp "Performance on Apple Silicon M-series" table
/// (github.com/ggml-org/llama.cpp/discussions/4167): Llama 2 7B, Metal, `llama-bench -ngl 99`,
/// tokens per second generating with batch size 1. M1 to M4 rows were measured on a late-2023
/// build, so current builds tend to beat them; calibration from real runs corrects for that.
struct ChipBenchmark: Sendable {
    enum Tier: Int, Sendable { case base, pro, max, ultra }

    let generation: Int
    let tier: Tier
    let gpuCores: Int
    let q4: Double
    let q8: Double
    let f16: Double?

    static let table: [ChipBenchmark] = [
        .init(generation: 1, tier: .base, gpuCores: 7, q4: 14.19, q8: 7.92, f16: nil),
        .init(generation: 1, tier: .base, gpuCores: 8, q4: 14.15, q8: 7.91, f16: nil),
        .init(generation: 1, tier: .pro, gpuCores: 14, q4: 35.52, q8: 21.95, f16: 12.75),
        .init(generation: 1, tier: .pro, gpuCores: 16, q4: 36.41, q8: 22.34, f16: 12.75),
        .init(generation: 1, tier: .max, gpuCores: 24, q4: 54.61, q8: 37.81, f16: 22.55),
        .init(generation: 1, tier: .max, gpuCores: 32, q4: 61.19, q8: 40.20, f16: 23.03),
        .init(generation: 1, tier: .ultra, gpuCores: 48, q4: 74.93, q8: 55.69, f16: 33.92),
        .init(generation: 1, tier: .ultra, gpuCores: 64, q4: 83.73, q8: 59.87, f16: 37.01),
        .init(generation: 2, tier: .base, gpuCores: 8, q4: 21.70, q8: 12.18, f16: nil),
        .init(generation: 2, tier: .base, gpuCores: 10, q4: 21.91, q8: 12.21, f16: 6.72),
        .init(generation: 2, tier: .pro, gpuCores: 16, q4: 37.87, q8: 22.70, f16: 12.47),
        .init(generation: 2, tier: .pro, gpuCores: 19, q4: 38.86, q8: 23.01, f16: 13.06),
        .init(generation: 2, tier: .max, gpuCores: 30, q4: 60.99, q8: 39.97, f16: 24.16),
        .init(generation: 2, tier: .max, gpuCores: 38, q4: 65.95, q8: 41.83, f16: 24.65),
        .init(generation: 2, tier: .ultra, gpuCores: 60, q4: 88.64, q8: 62.14, f16: 39.86),
        .init(generation: 2, tier: .ultra, gpuCores: 76, q4: 94.27, q8: 66.64, f16: 41.02),
        .init(generation: 3, tier: .base, gpuCores: 10, q4: 21.34, q8: 12.27, f16: nil),
        .init(generation: 3, tier: .pro, gpuCores: 14, q4: 30.65, q8: 17.44, f16: nil),
        .init(generation: 3, tier: .pro, gpuCores: 18, q4: 30.74, q8: 17.53, f16: 9.89),
        .init(generation: 3, tier: .max, gpuCores: 30, q4: 56.58, q8: 34.30, f16: 19.54),
        .init(generation: 3, tier: .max, gpuCores: 40, q4: 66.31, q8: 42.75, f16: 25.09),
        .init(generation: 3, tier: .ultra, gpuCores: 60, q4: 88.40, q8: 63.55, f16: 42.24),
        .init(generation: 3, tier: .ultra, gpuCores: 80, q4: 92.14, q8: 63.93, f16: 39.78),
        .init(generation: 4, tier: .base, gpuCores: 10, q4: 24.11, q8: 13.54, f16: 7.43),
        .init(generation: 4, tier: .pro, gpuCores: 16, q4: 49.64, q8: 30.54, f16: 17.19),
        .init(generation: 4, tier: .pro, gpuCores: 20, q4: 50.74, q8: 30.69, f16: 17.18),
        .init(generation: 4, tier: .max, gpuCores: 32, q4: 69.95, q8: 43.87, f16: 24.29),
        .init(generation: 4, tier: .max, gpuCores: 40, q4: 83.06, q8: 54.05, f16: 31.64),
        .init(generation: 5, tier: .base, gpuCores: 10, q4: 31.88, q8: 18.42, f16: nil),
        .init(generation: 5, tier: .pro, gpuCores: 16, q4: 67.59, q8: 38.94, f16: 21.39),
        .init(generation: 5, tier: .pro, gpuCores: 20, q4: 66.33, q8: 38.92, f16: 21.55),
        .init(generation: 5, tier: .max, gpuCores: 40, q4: 119.92, q8: 72.42, f16: 37.11),
        .init(generation: 5, tier: .ultra, gpuCores: 80, q4: 179.10, q8: 119.01, f16: 73.60),
        .init(generation: 6, tier: .base, gpuCores: 12, q4: 35.74, q8: 21.01, f16: 11.59),
    ]

    private static let namePattern = try! NSRegularExpression(pattern: "\\bM(\\d+)(?:\\s+(Pro|Max|Ultra))?\\b")

    static func parse(chipName: String) -> (generation: Int, tier: Tier)? {
        let range = NSRange(chipName.startIndex..., in: chipName)
        guard let match = namePattern.firstMatch(in: chipName, range: range),
              let genRange = Range(match.range(at: 1), in: chipName), let generation = Int(chipName[genRange]) else {
            return nil
        }
        var tier = Tier.base
        if let tierRange = Range(match.range(at: 2), in: chipName) {
            switch chipName[tierRange] {
            case "Pro": tier = .pro
            case "Max": tier = .max
            default: tier = .ultra
            }
        }
        return (generation, tier)
    }

    /// The closest measured chip, and whether it is the same chip or a stand-in.
    static func lookup(chipName: String, gpuCores: Int?) -> (benchmark: ChipBenchmark, exact: Bool)? {
        guard let (generation, tier) = parse(chipName: chipName) else { return nil }
        let sameTier = table.filter { $0.tier == tier }
        var candidates = sameTier.filter { $0.generation == generation }
        let exact = !candidates.isEmpty
        if candidates.isEmpty {
            // Unmeasured chip: stand in with the nearest generation of the same tier, preferring older (slower).
            let generations = Set(sameTier.map(\.generation))
            guard let nearest = generations.min(by: {
                (abs($0 - generation), $0) < (abs($1 - generation), $1)
            }) else { return nil }
            candidates = sameTier.filter { $0.generation == nearest }
        }
        let cores = gpuCores ?? candidates.map(\.gpuCores).min() ?? 0
        guard let best = candidates.min(by: { abs($0.gpuCores - cores) < abs($1.gpuCores - cores) }) else { return nil }
        return (best, exact && (gpuCores == nil || best.gpuCores == cores))
    }
}

/// Time to generate one token, as a function of how many weights a token touches.
///
/// Generation on Apple Silicon is mostly limited by how fast weights stream through memory,
/// so time grows with the bytes read per token. A smaller part does not depend on the
/// quantization: arithmetic that grows with the parameter count, and fixed per-token overhead.
struct SpeedModel: Sendable {
    /// Milliseconds per token regardless of model.
    var fixedMs: Double
    /// Milliseconds per token for each billion parameters.
    var perBillionParamsMs: Double
    /// Milliseconds per token for each GiB of weights.
    var perGiBMs: Double

    // The benchmark model: Llama 2 7B, 6.74 B parameters.
    private static let referenceParams = 6.74
    private static let q4GiB = 3.56
    private static let q8GiB = 6.67
    private static let f16GiB = 12.55

    init(fixedMs: Double, perBillionParamsMs: Double, perGiBMs: Double) {
        self.fixedMs = fixedMs
        self.perBillionParamsMs = perBillionParamsMs
        self.perGiBMs = perGiBMs
    }

    /// Fits a line through the smallest and the largest measured quantization.
    init(_ bench: ChipBenchmark) {
        let small = 1000 / bench.q4
        let (largeGiB, large) = bench.f16.map { (Self.f16GiB, 1000 / $0) } ?? (Self.q8GiB, 1000 / bench.q8)
        let slope = (large - small) / (largeGiB - Self.q4GiB)
        let intercept = max(1, small - slope * Self.q4GiB)
        // The benchmark has one model size, so it cannot tell fixed overhead from work that grows
        // with parameters. Splitting the intercept evenly keeps both small and large models plausible.
        self.init(fixedMs: intercept / 2, perBillionParamsMs: intercept / 2 / Self.referenceParams, perGiBMs: slope)
    }

    /// A guess for Macs with no benchmark: CPU-only generation limited by ordinary DDR memory.
    static let genericCPU = SpeedModel(fixedMs: 10, perBillionParamsMs: 3, perGiBMs: 55)

    func tokensPerSecond(weightBytes: Double, parameters: Double, activeFraction: Double) -> Double {
        let gib = weightBytes / ByteFormat.gib * activeFraction
        let billions = parameters / 1e9 * activeFraction
        return 1000 / (fixedMs + perBillionParamsMs * billions + perGiBMs * gib)
    }
}
