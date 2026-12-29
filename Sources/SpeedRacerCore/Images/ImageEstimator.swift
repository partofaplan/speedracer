import Foundation

/// How an image model is expected to fit on this Mac.
public struct ImageEstimate: Equatable, Sendable {
    public enum Fit: Int, Sendable, Comparable {
        case comfortable, tight, tooLarge

        public static func < (a: Fit, b: Fit) -> Bool { a.rawValue < b.rawValue }

        public var label: String {
            switch self {
            case .comfortable: return "Fits"
            case .tight: return "Tight fit"
            case .tooLarge: return "Too large"
            }
        }
    }

    public var fit: Fit
    public var weightBytes: Int64
    public var workingBytes: Int64
    public var budgetBytes: Int64

    public var memoryBytes: Int64 { weightBytes + workingBytes }
    public var memoryRatio: Double { Double(memoryBytes) / Double(max(budgetBytes, 1)) }
    public var fits: Bool { fit != .tooLarge }

    public var explanation: String {
        // Decimal gigabytes throughout, so these figures add up with the download sizes shown beside them.
        let need = ByteFormat.gigabytes(memoryBytes)
        let budget = ByteFormat.gigabytes(budgetBytes, decimals: 0)
        switch fit {
        case .tooLarge:
            return "Needs about \(need) of memory, but this Mac can give a model about \(budget). It would fail to load, or run many times slower."
        case .tight:
            return "Needs about \(need) of the \(budget) of memory this Mac can give a model. It will run, but quit other heavy apps first."
        case .comfortable:
            let room = memoryRatio < 0.5 ? "with plenty of room left for other apps" : "leaving room for other apps"
            return "Needs about \(need) of the \(budget) of memory this Mac can give a model, \(room)."
        }
    }
}

/// Rates image models against this Mac's memory, and picks which version of one to suggest.
///
/// There is no published benchmark of image models across Macs, so nothing is said about speed
/// until a picture has been made here. See `ImageTimings`.
public struct ImageEstimator: Sendable {
    public let hardware: HardwareProfile

    public init(hardware: HardwareProfile) {
        self.hardware = hardware
    }

    /// Memory beyond the weights: the engine itself and its buffers, which grow a little with the picture.
    ///
    /// Measured with stable-diffusion.cpp on an M3 Pro, as the engine's peak footprint less the file's size:
    /// 0.34 GB for Stable Diffusion 1.5 (the same at 512 and 1024 pixels square), 0.31 GB for version 2
    /// at 768, and 1.46 GB for SDXL at 1024. The engine works on a picture in pieces, so the picture's
    /// size matters far less than the family. The figures here sit a little above what was measured.
    ///
    /// For the families that come in parts, the size counted is the file's and its parts' together. At
    /// 1024 pixels square the peak was 3.0 GB over that for FLUX.1 Kontext (19.6 GB against 16.7 GB of
    /// files), and FLUX.1 has the same layers and parts. It was no more than 0.2 GB over the files for
    /// Z-Image, FLUX.2 klein 4B and 9B and FLUX.3 Klein, which are given the smallest allowance all the same.
    /// Qwen Image Edit peaked 0.6 GB over its files and add-on (20.1 GB against 19.5 GB), and MOSS-Image 0.7 GB over
    /// its files (10.0 GB against 9.4 GB).
    ///
    /// A model that makes clips holds every frame of one at once, so for those `megapixels` is the pixels of all
    /// the frames it holds (`ImageRequest.workload`). FastWan 2.2 5B with its parts (9.6 GB of files) peaked at
    /// about 11 GiB for clips of two and three seconds at 832 by 480, and about 12 GiB for one of five seconds.
    static func workingBytes(megapixels: Double, family: ImageFamily) -> Int64 {
        let base: Double
        switch family {
        case .sdxl: base = 1_300_000_000
        case .flux1, .flux1Kontext: base = 3_000_000_000
        case .sd1, .sd2, .zImage, .flux2Klein4B, .flux2Klein9B, .flux3Klein: base = 300_000_000
        case .qwenImageEdit, .mossImage: base = 500_000_000
        case .wan22: base = 2_000_000_000
        }
        return Int64(base + 250_000_000 * max(megapixels, 0.1))
    }

    /// `megapixels` nil rates the model at its own picture size, or for a clip of the usual length. `addOnBytes` is the size of the add-ons
    /// applied with it, which the engine holds beside the model: measured at 0.1 to 0.2 GB for add-ons of that size.
    public func estimate(_ spec: ImageModelSpec, megapixels: Double? = nil, addOnBytes: Int64 = 0) -> ImageEstimate {
        let native = Double(spec.nativeEdge * spec.nativeEdge) / 1_000_000
        var estimate = ImageEstimate(fit: .comfortable, weightBytes: spec.loadedBytes + addOnBytes,
                                     workingBytes: Self.workingBytes(megapixels: megapixels ?? spec.family.usualClipWorkload ?? native, family: spec.family),
                                     budgetBytes: hardware.modelBudgetBytes)
        switch estimate.memoryRatio {
        case 1...: estimate.fit = .tooLarge
        case 0.88...: estimate.fit = .tight
        default: estimate.fit = .comfortable
        }
        return estimate
    }

    /// Picks the version to suggest: the most faithful one that sits comfortably in memory.
    ///
    /// A 32-bit file holds the same model as the 16-bit one at twice the size, so it is never the
    /// pick when anything else fits. Returns nil when nothing fits.
    public func recommend<ID>(_ candidates: [(id: ID, spec: ImageModelSpec)]) -> ID? {
        typealias Scored = (id: ID, bits: Double, bytes: Int64, estimate: ImageEstimate)
        let scored = candidates.compactMap { candidate -> Scored? in
            let estimate = self.estimate(candidate.spec)
            guard estimate.fits else { return nil }
            return (candidate.id, min(ImagePrecision.bits(candidate.spec.precision) ?? 16, 16), candidate.spec.bytes, estimate)
        }
        let roomy = scored.filter { $0.estimate.memoryRatio <= 0.6 }
        let pool = roomy.isEmpty ? scored.filter { $0.estimate.fit == .comfortable } : roomy
        return (pool.isEmpty ? scored : pool).max { a, b in a.bits != b.bits ? a.bits < b.bits : a.bytes > b.bytes }?.id
    }
}

/// How long pictures really took on this Mac, used to say how long the next one will take.
public struct ImageTimings: Codable, Equatable, Sendable {
    public struct Sample: Codable, Equatable, Sendable {
        /// Seconds per drawing step, at `megapixels`.
        public var secondsPerStep: Double
        /// Everything that is not a drawing step: reading the prompt and turning the result into pixels.
        public var otherSeconds: Double
        /// How much was drawn: the picture's pixels in millions, or for a clip those of all the frames the model held. See `ImageRequest.workload`.
        public var megapixels: Double
        public var family: ImageFamily
    }

    /// The latest measurement for each model, by file path. A model that was shown a picture to keep the
    /// person and scene of does more work per step, so those runs are kept apart, under `key(_:keeping:)`.
    public var samples: [String: Sample] = [:]

    public init() {}

    private static let keepingMark = "#keeping"

    static func key(_ modelPath: String, keeping: Bool) -> String {
        keeping ? modelPath + keepingMark : modelPath
    }

    /// Records a finished picture. `wasAlreadyLoaded` false means the time includes reading the model from disk, which the next picture will not pay.
    public mutating func record(modelPath: String, family: ImageFamily, request: ImageRequest, result: ImageResult, wasAlreadyLoaded: Bool) {
        // A picture drawn over another takes fewer steps than it asks for, and each takes as long as any other.
        let steps = request.basis?.stepsDrawn(of: request.steps) ?? request.steps
        guard steps > 0, result.drawingSeconds > 0, request.workload > 0 else { return }
        let key = Self.key(modelPath, keeping: request.basis?.use == .keep)
        var other = max(0, result.seconds - result.drawingSeconds)
        // Keep the faster of the two when the earlier figure was taken with the model already in memory.
        if !wasAlreadyLoaded, let known = samples[key] {
            other = min(other, known.otherSeconds * request.workload / known.megapixels)
        }
        samples[key] = Sample(secondsPerStep: result.drawingSeconds / Double(steps), otherSeconds: other,
                              megapixels: request.workload, family: family)
    }

    /// Seconds a picture should take, from this model's last run, or failing that another model of its family.
    public func expectedSeconds(modelPath: String, spec: ImageModelSpec, request: ImageRequest) -> Double? {
        let keeping = request.basis?.use == .keep
        var sample = samples[Self.key(modelPath, keeping: keeping)]
        var scale = 1.0
        if sample == nil {
            // Models of one family do the same work per step; a smaller file only stores it more compactly.
            sample = samples.filter { $0.value.family == spec.family && $0.key.hasSuffix(Self.keepingMark) == keeping }.max { $0.key < $1.key }?.value
            scale = 1.1
        }
        guard let sample, sample.megapixels > 0 else { return nil }
        let ratio = request.workload / sample.megapixels
        let steps = request.basis?.stepsDrawn(of: request.steps) ?? request.steps
        // Measured: four times the pixels takes about five and a half times as long per step. A clip grows faster with its length,
        // as every frame is drawn with an eye on every other: 13, 23 and 54 seconds a step for clips of two, three and five seconds.
        return (Double(steps) * sample.secondsPerStep * pow(ratio, request.isClip ? 1.5 : 1.2) + sample.otherSeconds * ratio) * scale
    }

    /// "about 15 seconds", "about 2 minutes".
    public static func describe(seconds: Double) -> String {
        switch seconds {
        case ..<1.5: return "about a second"
        case ..<55: return "about \(Int(seconds.rounded())) seconds"
        case ..<90: return "about a minute"
        default: return "about \(Int((seconds / 60).rounded())) minutes"
        }
    }
}
