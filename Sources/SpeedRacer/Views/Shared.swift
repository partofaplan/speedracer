import SpeedRacerCore
import SwiftUI

extension Verdict {
    var color: Color {
        switch self {
        case .great: return .green
        case .good: return .teal
        case .slow: return .yellow
        case .tight: return .orange
        case .tooLarge: return .red
        }
    }

    var symbol: String {
        switch self {
        case .great: return "bolt.fill"
        case .good: return "checkmark.circle.fill"
        case .slow: return "tortoise.fill"
        case .tight: return "exclamationmark.triangle.fill"
        case .tooLarge: return "xmark.octagon.fill"
        }
    }
}

/// The colored verdict pill shown next to every model: "Runs great", "Too large" and so on.
struct VerdictBadge: View {
    let estimate: RunEstimate
    var showsSpeed = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: estimate.verdict.symbol)
                .imageScale(.small)
            Text(showsSpeed ? estimate.headline : estimate.verdict.label)
                .lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .foregroundStyle(estimate.verdict.color)
        .background(estimate.verdict.color.opacity(0.14), in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A bar showing how much of the Mac's model memory a model would take.
struct MemoryBar: View {
    let estimate: RunEstimate

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(estimate.verdict == .tooLarge ? Color.red : (estimate.verdict == .tight ? .orange : .accentColor))
                    .frame(width: proxy.size.width * min(1, estimate.memoryRatio))
            }
        }
        .frame(height: 5)
        .accessibilityLabel("Memory use")
        .accessibilityValue("\(Int(min(1, estimate.memoryRatio) * 100)) percent")
    }
}

/// "This Mac: Apple M3 Pro · 36 GB memory · 18-core GPU" with what it can handle.
struct HardwareSummary: View {
    @Environment(AppState.self) private var state
    var showsBasis = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "laptopcomputer")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(state.hardware.summary)
                    .font(.headline)
                // No fixedSize here: inside a split view it makes the whole window demand the text's
                // height at its narrowest width, which pushes the content out of view.
                Text("About \(ByteFormat.gigabytes(state.hardware.modelBudgetBytes, decimals: 0)) is available to a model. \(state.estimator.capacitySummary)")
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                if showsBasis {
                    Text(state.estimator.basisDescription)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum Format {
    static func count(_ value: Int) -> String {
        switch value {
        case 1_000_000...: return String(format: "%.1fM", Double(value) / 1_000_000)
        case 1_000...: return String(format: "%.0fK", Double(value) / 1_000)
        default: return "\(value)"
        }
    }

    static func context(_ tokens: Int) -> String {
        tokens >= 1024 ? "\(tokens / 1024)K" : "\(tokens)"
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        bytesPerSecond >= 1_000_000
            ? String(format: "%.1f MB/s", bytesPerSecond / 1_000_000)
            : String(format: "%.0f KB/s", bytesPerSecond / 1_000)
    }

    static func remaining(bytes: Int64, rate: Double) -> String? {
        guard rate > 1_000, bytes > 0 else { return nil }
        let seconds = Double(bytes) / rate
        if seconds < 90 { return "\(Int(seconds.rounded(.up))) sec left" }
        if seconds < 5400 { return "\(Int((seconds / 60).rounded(.up))) min left" }
        return String(format: "%.1f hr left", seconds / 3600)
    }
}

/// SwiftUI's `State` property wrapper under another name.
///
/// In the macOS 27 SDK, writing `@State` invokes a macro whose compiler plugin ships only with
/// Xcode. Naming the wrapper type through an alias gives the same behavior and also builds
/// with just the Command Line Tools.
typealias ViewState = SwiftUI.State
