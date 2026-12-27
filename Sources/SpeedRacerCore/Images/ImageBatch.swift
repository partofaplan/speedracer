import Foundation

/// Several pictures asked for at once, to be made one after another: what differs from one to the next.
public enum ImageBatch {
    /// How the pictures of a batch differ.
    public enum Kind: String, CaseIterable, Identifiable, Sendable {
        /// Just the one picture.
        case one
        /// A picture for each line of a list, each line added to the prompt: five poses, or five outfits.
        case lines
        /// The same picture several times with one setting moved a step each time, to see what it does.
        case stepped

        public var id: String { rawValue }
    }

    /// A setting that can be moved in steps.
    public enum Setting: String, CaseIterable, Identifiable, Sendable {
        /// Nothing but the random noise the picture starts from: several tries at the same picture.
        case seed
        /// How firmly the starting picture's look is kept. See `ImageBasis.firmness`.
        case firmness
        /// How firmly the picture is held to a pose. See `ImagePose.strength`.
        case pose
        /// How far a picture drawn over another may move from it. See `ImageBasis.change`.
        case change
        /// How far the second model may move from what the first one made, for a picture that is edited first.
        case finish
        /// How strictly the prompt is followed.
        case guidance

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .seed: return "Nothing: several tries"
            case .firmness: return "Keep"
            case .pose: return "Hold"
            case .change: return "Change"
            case .finish: return "Finish"
            case .guidance: return "Guidance"
            }
        }

        /// The values it can take. `nil` for the seed, which is any number.
        public var range: ClosedRange<Double>? {
            switch self {
            case .seed: return nil
            case .firmness: return ImageBasis.firmnessRange
            case .pose: return ImagePose.strengthRange
            case .change: return ImageBasis.changeRange
            case .finish: return ImageBatch.finishRange
            case .guidance: return 1...12
            }
        }

        /// The smallest step between two values.
        public var step: Double { self == .guidance ? 0.5 : 0.05 }

        /// Whether it is shown as a share of the whole, like the sliders that set it.
        public var isShare: Bool { self != .guidance && self != .seed }

        public func describe(_ value: Double) -> String {
            isShare ? "\(Int((value * 100).rounded()))%" : String(format: "%g", (value * 10).rounded() / 10)
        }
    }

    /// How far the second model usually moves from what the first one made, and how far it can be let.
    public static let usualFinish = 0.35
    public static let finishRange = 0.2...0.6

    /// The fewest and the most pictures of a batch. Each takes as long as a single one.
    public static let countRange = 2...8
    /// The most lines that are taken from a list.
    public static let mostLines = 24

    /// `count` values from one end to the other in even steps, each a multiple of `step`, within `range`. The ends are
    /// both among them, and they run the way they were given: from firm to loose as well as from loose to firm.
    public static func values(from first: Double, to last: Double, count: Int, step: Double, in range: ClosedRange<Double>) -> [Double] {
        let count = min(max(count, countRange.lowerBound), countRange.upperBound)
        func tidy(_ value: Double) -> Double {
            let clamped = min(max(value, range.lowerBound), range.upperBound)
            return ((clamped / step).rounded() * step * 10_000).rounded() / 10_000
        }
        var values: [Double] = []
        for index in 0..<count {
            let value = tidy(first + (last - first) * Double(index) / Double(count - 1))
            // Ends that are close together give fewer pictures, not the same one twice.
            if values.last != value { values.append(value) }
        }
        return values
    }

    /// The lines of a list that have something on them, without the marks a list is often written with.
    public static func lines(of list: String) -> [String] {
        let marks = CharacterSet(charactersIn: "-*•·–—").union(.whitespaces)
        let lines = list.components(separatedBy: .newlines).map { line -> String in
            var line = line.trimmingCharacters(in: .whitespaces)
            // "1." and "2)" in front, as a list copied from elsewhere may have.
            if let end = line.range(of: "^\\d{1,2}[.)]\\s+", options: .regularExpression)?.upperBound { line = String(line[end...]) }
            // A dash or a dot in front, but not a word that happens to begin with one.
            if let first = line.unicodeScalars.first, marks.contains(first), line.dropFirst().first == " " { line = String(line.dropFirst(2)) }
            return line.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        return Array(lines.prefix(mostLines))
    }

    /// One picture's prompt: what is the same for all of them, and then its own line. Either may be all there is.
    public static func prompt(common: String, line: String) -> String {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        var common = common.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = common.last, ".,;:".contains(last) { common = String(common.dropLast()).trimmingCharacters(in: .whitespaces) }
        if common.isEmpty { return line }
        return line.isEmpty ? common : common + ", " + line
    }
}
