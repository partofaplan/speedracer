import Foundation

/// What the estimator needs to know about one downloadable or installed model file.
public struct ModelSpec: Codable, Hashable, Sendable {
    /// Size of the weights on disk (all parts of a split file together).
    public var bytes: Int64
    public var parameterCount: Double?
    /// For mixture-of-experts models: the share of weights each token uses.
    public var activeFraction: Double?
    public var quantization: Quantization?
    /// The longest context the model was trained for.
    public var trainedContext: Int?
    public var blockCount: Int?
    public var kvWidth: Int?

    public init(bytes: Int64, parameterCount: Double? = nil, activeFraction: Double? = nil,
                quantization: Quantization? = nil, trainedContext: Int? = nil,
                blockCount: Int? = nil, kvWidth: Int? = nil) {
        self.bytes = bytes
        self.parameterCount = parameterCount
        self.activeFraction = activeFraction
        self.quantization = quantization
        self.trainedContext = trainedContext
        self.blockCount = blockCount
        self.kvWidth = kvWidth
    }

    /// The stated parameter count if it is consistent with the file size, otherwise one derived from the size.
    public var effectiveParameters: Double {
        let fromSize = Double(bytes) * 8 / (quantization?.bitsPerWeight ?? 4.85)
        guard let stated = parameterCount, stated > 0 else { return fromSize }
        let impliedBits = Double(bytes) * 8 / stated
        return (1.0...40.0).contains(impliedBits) ? stated : fromSize
    }

    public mutating func merge(_ meta: GGUFMetadata) {
        trainedContext = meta.contextLength ?? trainedContext
        blockCount = meta.blockCount ?? blockCount
        kvWidth = meta.kvWidth ?? kvWidth
        parameterCount = parameterCount ?? meta.parameterCount
        quantization = quantization ?? meta.quantization
        if parameterCount == nil, let label = meta.sizeLabel, let parsed = ParameterCount.parse(from: label) {
            parameterCount = parsed.total
            activeFraction = activeFraction ?? parsed.activeFraction
        }
    }
}

public enum Verdict: Int, Codable, Sendable, Comparable {
    case great, good, slow, tight, tooLarge

    public static func < (a: Verdict, b: Verdict) -> Bool { a.rawValue < b.rawValue }

    public var label: String {
        switch self {
        case .great: return "Runs great"
        case .good: return "Runs well"
        case .slow: return "Fits, but slow"
        case .tight: return "Tight fit"
        case .tooLarge: return "Too large"
        }
    }
}

/// How one model is expected to behave on this Mac.
public struct RunEstimate: Sendable, Equatable {
    public var verdict: Verdict
    /// Expected generation speed. Not meaningful when the model does not fit.
    public var tokensPerSecond: Double
    public var weightBytes: Int64
    public var contextBytes: Int64
    public var overheadBytes: Int64
    public var budgetBytes: Int64
    public var contextSize: Int
    /// True when the speed comes from this exact chip's benchmark or from runs on this Mac.
    public var isConfident: Bool

    public var memoryBytes: Int64 { weightBytes + contextBytes + overheadBytes }
    public var memoryRatio: Double { Double(memoryBytes) / Double(max(budgetBytes, 1)) }
    public var fits: Bool { verdict != .tooLarge }

    public var speedLabel: String {
        guard fits else { return "—" }
        return "~\(RunEstimate.format(tokensPerSecond)) tok/s"
    }

    public static func format(_ speed: Double) -> String {
        speed >= 10 ? String(format: "%.0f", speed) : String(format: "%.1f", speed)
    }

    public var speedDescription: String {
        switch tokensPerSecond {
        case 60...: return "Near-instant"
        case 30...: return "Very fast"
        case 15...: return "Fast"
        case 6...: return "Comfortable reading pace"
        case 2...: return "Slow"
        default: return "Very slow"
        }
    }

    /// One line for lists: "Runs great · ~25 tok/s".
    public var headline: String {
        fits ? "\(verdict.label) · \(speedLabel)" : verdict.label
    }

    /// Full sentences for the detail view.
    public var explanation: [String] {
        // Decimal gigabytes throughout, so these figures add up with the download sizes shown beside them.
        let need = ByteFormat.gigabytes(memoryBytes)
        let budget = ByteFormat.gigabytes(budgetBytes, decimals: 0)
        let context = contextSize >= 1024 ? "\(contextSize / 1024)K" : "\(contextSize)"
        var lines: [String] = []
        let breakdown = "the \(ByteFormat.gigabytes(weightBytes)) model plus "
            + "\(ByteFormat.gigabytes(contextBytes + overheadBytes)) for \(context) tokens of conversation"
        switch verdict {
        case .tooLarge:
            lines.append("Needs about \(need) of memory (\(breakdown)), but this Mac can give a model about \(budget). "
                + "It would spill out of GPU memory and run many times slower, or fail to load.")
        case .tight:
            lines.append("Needs about \(need) of the \(budget) of memory this Mac can give a model (\(breakdown)). "
                + "It will load, but quit other heavy apps first or it may slow down the whole system.")
        default:
            let room = memoryRatio < 0.5 ? "with plenty of room left for other apps" : "leaving room for other apps"
            lines.append("Needs about \(need) of the \(budget) of memory this Mac can give a model (\(breakdown)), \(room).")
        }
        if fits {
            let words = tokensPerSecond * 0.75
            let pace: String
            switch tokensPerSecond {
            case 15...: pace = "faster than you can read"
            case 6...: pace = "about as fast as you read"
            case 2...: pace = "slower than reading speed, so long answers take a while"
            default: pace = "a long answer can take minutes"
            }
            lines.append("Expect roughly \(RunEstimate.format(tokensPerSecond)) tokens per second "
                + "(about \(RunEstimate.format(words)) words per second): \(pace).")
        }
        return lines
    }
}

/// Turns hardware plus a model's size into a fit verdict and a speed.
public struct Estimator: Sendable {
    public let hardware: HardwareProfile
    /// Measured speed divided by estimated speed, averaged over real runs on this Mac. 1 means uncalibrated.
    public var calibration: Double
    public var isCalibrated: Bool

    private let speedModel: SpeedModel
    private let hasExactBenchmark: Bool
    /// The benchmark the estimate is based on, for display.
    public let basis: String

    public init(hardware: HardwareProfile, calibration: Double = 1, isCalibrated: Bool = false) {
        self.hardware = hardware
        self.calibration = min(max(calibration, 0.3), 3.5)
        self.isCalibrated = isCalibrated
        if hardware.isAppleSilicon,
           let (bench, exact) = ChipBenchmark.lookup(chipName: hardware.chipName, gpuCores: hardware.gpuCores) {
            speedModel = SpeedModel(bench)
            hasExactBenchmark = exact
            let tier = ["", " Pro", " Max", " Ultra"][bench.tier.rawValue]
            let chip = "M\(bench.generation)\(tier) (\(bench.gpuCores)-core GPU)"
            basis = exact ? "llama.cpp benchmarks for the \(chip)"
                          : "llama.cpp benchmarks for the \(chip), the closest measured chip"
        } else {
            speedModel = .genericCPU
            hasExactBenchmark = false
            basis = "a generic CPU model; no benchmark exists for this chip"
        }
    }

    public var basisDescription: String {
        isCalibrated ? "Speeds are calibrated from real runs on this Mac." : "Speeds are estimated from \(basis)."
    }

    /// Memory for the conversation: keys and values cached for every layer and token, in 16-bit floats.
    func contextBytes(_ spec: ModelSpec, contextSize: Int) -> Int64 {
        let perToken: Double
        if let blocks = spec.blockCount, let width = spec.kvWidth, blocks > 0, width > 0 {
            perToken = Double(blocks * width * 2 * 2)
        } else {
            // Typical for grouped-query-attention models: ~131 KB per token at 8 B parameters.
            perToken = 131_072 * pow(spec.effectiveParameters / 8e9, 0.45)
        }
        return Int64(perToken * Double(contextSize))
    }

    public func contextSize(for spec: ModelSpec, requested: Int) -> Int {
        spec.trainedContext.map { min($0, requested) } ?? requested
    }

    public func estimate(_ spec: ModelSpec, requestedContext: Int = 8192) -> RunEstimate {
        let context = contextSize(for: spec, requested: requestedContext)
        let kv = contextBytes(spec, contextSize: context)
        // Compute buffers and runtime overhead.
        let overhead = Int64(400 << 20) + Int64(Double(spec.bytes) * 0.03)
        let budget = hardware.modelBudgetBytes
        let speed = speedModel.tokensPerSecond(
            weightBytes: Double(spec.bytes),
            parameters: spec.effectiveParameters,
            activeFraction: spec.activeFraction.map { min(1, max($0, 0.05) * 1.3) } ?? 1
        ) * calibration

        var estimate = RunEstimate(
            verdict: .good, tokensPerSecond: speed, weightBytes: spec.bytes, contextBytes: kv,
            overheadBytes: overhead, budgetBytes: budget, contextSize: context,
            isConfident: (hasExactBenchmark || isCalibrated) && spec.activeFraction == nil
        )
        switch estimate.memoryRatio {
        case 1...: estimate.verdict = .tooLarge
        case 0.88...: estimate.verdict = .tight
        default:
            if speed < 6 { estimate.verdict = .slow }
            else if speed >= 20, estimate.memoryRatio <= 0.7 { estimate.verdict = .great }
            else { estimate.verdict = .good }
        }
        return estimate
    }

    /// Estimate from a parameter count alone, assuming the common 4-bit quantization.
    /// Used in search results, before file sizes are known.
    public func quickEstimate(parameters: Double, activeFraction: Double? = nil, trainedContext: Int? = nil) -> RunEstimate {
        let quant = Quantization.named("Q4_K_M")!
        let spec = ModelSpec(
            bytes: Int64(parameters * quant.bitsPerWeight / 8), parameterCount: parameters,
            activeFraction: activeFraction, quantization: quant, trainedContext: trainedContext)
        return estimate(spec)
    }

    /// The largest 4-bit model, in parameters, that still runs comfortably.
    public var comfortableParameterLimit: Double {
        var low = 0.1e9, high = 2000e9
        for _ in 0..<40 {
            let mid = (low + high) / 2
            let estimate = quickEstimate(parameters: mid)
            if estimate.memoryRatio <= 0.8 { low = mid } else { high = mid }
        }
        return low
    }

    public var capacitySummary: String {
        let limit = comfortableParameterLimit
        let example = min(limit, 8e9)
        let size = ParameterCount.label(example)
        // "An 8B model", "a 4B model".
        let article = ["8", "11", "18"].contains { size.hasPrefix($0) } ? "An" : "A"
        return "Models of up to about \(ParameterCount.label(limit)) parameters run comfortably. "
            + "\(article) \(size) model answers at about \(RunEstimate.format(quickEstimate(parameters: example).tokensPerSecond)) tokens a second."
    }

    /// Picks the variant to suggest: the best quality that stays comfortable in memory and quick.
    ///
    /// Past roughly 5.5 bits per weight the quality gain is hard to notice, so larger files are
    /// only preferred when the model is small enough to stay very fast. Returns nil when nothing
    /// worth running fits.
    public func recommend<ID>(_ candidates: [(id: ID, spec: ModelSpec)], requestedContext: Int = 8192) -> ID? {
        typealias Scored = (id: ID, bits: Double, depth: Int, bytes: Int64, estimate: RunEstimate)
        let scored = candidates.compactMap { candidate -> Scored? in
            let estimate = self.estimate(candidate.spec, requestedContext: requestedContext)
            guard estimate.fits else { return nil }
            let bits = candidate.spec.quantization?.bitsPerWeight
                ?? Double(candidate.spec.bytes) * 8 / candidate.spec.effectiveParameters
            return (candidate.id, bits, candidate.spec.quantization?.nominalBits ?? Int(bits), candidate.spec.bytes, estimate)
        }
        guard !scored.isEmpty else { return nil }
        /// Highest useful quality first; between equals, the smaller file.
        func best(_ pool: [Scored], cap: (Scored) -> Double) -> ID? {
            pool.max { a, b in
                let (qa, qb) = (min(a.bits, cap(a)), min(b.bits, cap(b)))
                return qa != qb ? qa < qb : a.bytes > b.bytes
            }?.id
        }
        // First choice: at least 4-bit, comfortable in memory, and fast.
        let quick = scored.filter { $0.depth >= 4 && $0.estimate.memoryRatio <= 0.75 && $0.estimate.tokensPerSecond >= 20 }
        if let pick = best(quick, cap: { $0.estimate.tokensPerSecond >= 40 ? 6.6 : 5.6 }) { return pick }
        // Nothing is fast: take the 4-bit file, the usual balance, as long as it is not a tight fit.
        let fourBit = scored.filter { $0.depth == 4 && $0.estimate.verdict != .tight }
        if let pick = best(fourBit, cap: { _ in 4.85 }) { return pick }
        // Otherwise the best 3-bit-or-better file that fits, avoiding tight fits when possible.
        // At 1 and 2 bits a model loses so much that a smaller model at 4-bit answers better,
        // so nothing is recommended when only those fit.
        let usable = scored.filter { $0.depth >= 3 }
        let roomy = usable.filter { $0.estimate.verdict != .tight }
        return best(roomy.isEmpty ? usable : roomy, cap: { _ in 4.85 })
    }
}

/// Why a version of a model is among the few offered first.
public enum VersionRole: Sendable, Equatable {
    case smaller, recommended, larger

    public var label: String {
        switch self {
        case .smaller: return "Smaller and faster"
        case .recommended: return "Recommended"
        case .larger: return "Highest quality that runs well"
        }
    }
}

extension Estimator {
    /// The versions worth offering before the whole list: the recommended one, a smaller one a step down in quality,
    /// and the best one that still runs well. A model is often published in twenty versions, and these are the three
    /// that answer "which one?". In the order given. Empty when nothing is recommended.
    public func shortlist<ID: Equatable>(_ candidates: [(id: ID, spec: ModelSpec)], requestedContext: Int = 8192) -> [(id: ID, role: VersionRole)] {
        guard let pick = recommend(candidates, requestedContext: requestedContext),
              let chosen = candidates.first(where: { $0.id == pick }) else { return [] }
        func bits(_ spec: ModelSpec) -> Double {
            spec.quantization?.bitsPerWeight ?? Double(spec.bytes) * 8 / spec.effectiveParameters
        }
        func depth(_ spec: ModelSpec) -> Int { spec.quantization?.nominalBits ?? Int(bits(spec)) }
        let fitting = candidates.filter { $0.id != pick && estimate($0.spec, requestedContext: requestedContext).fits }

        // One step down: the usual file of the next lower depth, and never below 3-bit, where a model loses too much.
        let below = fitting.filter { depth($0.spec) == depth(chosen.spec) - 1 && depth($0.spec) >= 3 && $0.spec.bytes < chosen.spec.bytes }
        let cap = depth(chosen.spec) - 1 == 4 ? 4.85 : 3.91
        let smaller = below.max { a, b in
            let (qa, qb) = (min(bits(a.spec), cap), min(bits(b.spec), cap))
            return qa != qb ? qa < qb : a.spec.bytes > b.spec.bytes
        }
        // The top: the most faithful file that still runs well. Past 8-bit nothing is gained, so the originals are left out.
        let above = fitting.filter {
            depth($0.spec) > depth(chosen.spec) && depth($0.spec) <= 8 && $0.spec.bytes > chosen.spec.bytes
                && estimate($0.spec, requestedContext: requestedContext).verdict <= .good
        }
        let larger = above.max { a, b in bits(a.spec) != bits(b.spec) ? bits(a.spec) < bits(b.spec) : a.spec.bytes > b.spec.bytes }

        let roles: [(id: ID, role: VersionRole)] = [smaller.map { ($0.id, .smaller) }, (pick, .recommended), larger.map { ($0.id, .larger) }].compactMap { $0 }
        return candidates.compactMap { candidate in roles.first { $0.id == candidate.id } }
    }
}

/// Speeds seen in real conversations on this Mac, used to correct the benchmark-based estimates.
public struct Calibration: Codable, Sendable, Equatable {
    /// Running average of measured ÷ estimated speed.
    public var factor: Double = 1
    public var samples: Int = 0
    /// Last measured tokens per second by model file path.
    public var measured: [String: Double] = [:]

    public init() {}

    /// `rawEstimate` is the estimate with no calibration applied.
    public mutating func record(modelPath: String, measured speed: Double, rawEstimate: Double, isReliable: Bool) {
        guard speed > 0, speed.isFinite else { return }
        self.measured[modelPath] = speed
        guard isReliable, rawEstimate > 0 else { return }
        let ratio = min(max(speed / rawEstimate, 0.3), 3.5)
        // Average in log space so that 2x and 0.5x cancel out; weigh recent runs more once there are several.
        let weight = 1 / Double(min(samples + 1, 8))
        factor = exp(log(factor) * (1 - weight) + log(ratio) * weight)
        samples += 1
    }
}
