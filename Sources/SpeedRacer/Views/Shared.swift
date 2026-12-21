import AppKit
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

// MARK: - Models on this Mac

/// A model on this Mac of either kind, for what the lists do with both.
enum InstalledItem: Identifiable {
    case chat(InstalledModel)
    case image(InstalledImageModel)

    var id: String {
        switch self {
        case .chat(let model): return "chat:" + model.id
        case .image(let model): return "image:" + model.id
        }
    }

    var name: String {
        switch self {
        case .chat(let model): return model.name
        case .image(let model): return model.name
        }
    }

    var bytes: Int64 {
        switch self {
        case .chat(let model): return model.spec.bytes
        case .image(let model): return model.spec.bytes
        }
    }
}

/// Says where a model stands: held in memory right now, or the one that will be used next.
struct ModelStatusPill: View {
    let isLoaded: Bool
    let isSelected: Bool

    var body: some View {
        if isLoaded {
            pill("In memory", color: .green)
                .help("Loaded and holding memory now. Deleting it unloads it first.")
        } else if isSelected {
            pill("Selected", color: .accentColor)
                .help("The model that is used next. It is not holding memory at the moment.")
        }
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .fixedSize()
    }
}

/// The buttons at the end of an installed model's row: where its file is, and removing it.
struct InstalledFileButtons: View {
    let url: URL
    let isManaged: Bool
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Label("Show in Finder", systemImage: "folder")
            }
            .help("Show the file in Finder")
            Button(role: .destructive, action: delete) {
                Label("Delete", systemImage: "trash")
            }
            .disabled(!isManaged)
            .help(isManaged
                ? "Delete this model from this Mac"
                : "This file is in one of your own folders, which SpeedRacer never deletes from. Show it in Finder to remove it yourself.")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .fixedSize()
    }
}

/// How much room the listed models take, at the foot of an Installed list.
struct StorageSummary: View {
    @Environment(AppState.self) private var state
    let bytes: [Int64]
    /// Files the models share, which are counted in the total but are not models themselves.
    var sharedBytes: Int64 = 0
    /// Add-ons for image models, counted the same way.
    var addOnBytes: Int64 = 0

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "internaldrive")
                .foregroundStyle(.secondary)
            Text(Self.total(bytes, sharedBytes: sharedBytes, addOnBytes: addOnBytes))
            if let free = state.freeDiskBytes {
                Text("· \(ByteFormat.gigabytes(free, decimals: 0)) free on this disk")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    static func total(_ bytes: [Int64], sharedBytes: Int64 = 0, addOnBytes: Int64 = 0) -> String {
        let extras = [sharedBytes > 0 ? "shared parts" : nil, addOnBytes > 0 ? "add-ons" : nil].compactMap { $0 }
        return "\(bytes.count) \(bytes.count == 1 ? "model takes" : "models take") \(ByteFormat.gigabytes(bytes.reduce(0, +) + sharedBytes + addOnBytes))"
            + (extras.isEmpty ? "" : ", \(extras.joined(separator: " and ")) included")
    }

    /// "Chat models · 28.4 GB", for a section of a list.
    static func heading(_ title: String, bytes: [Int64]) -> String {
        bytes.isEmpty ? title : "\(title) · \(ByteFormat.gigabytes(bytes.reduce(0, +)))"
    }
}

/// Asks before a model is deleted, and says what deleting frees.
private struct DeleteConfirmation: ViewModifier {
    @Environment(AppState.self) private var state
    @Binding var pending: InstalledItem?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Delete \(pending?.name ?? "this model")?",
            isPresented: .init(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { item in
            Button("Delete", role: .destructive) {
                Task {
                    switch item {
                    case .chat(let model): await state.delete(model)
                    case .image(let model): await state.images.delete(model)
                    }
                }
            }
        } message: { item in
            switch item {
            case .chat: Text("This frees \(ByteFormat.gigabytes(item.bytes)). You can download it again later.")
            case .image(let model):
                let parts = ImageLibrary.partsFreed(byDeleting: model, among: state.images.installed).reduce(0) { $0 + $1.bytes }
                Text("This frees \(ByteFormat.gigabytes(item.bytes + parts))"
                    + (parts > 0 ? ", including \(ByteFormat.gigabytes(parts)) of parts no other model here uses" : "")
                    + ". Pictures made with it are kept. You can download it again later.")
            }
        }
    }
}

extension View {
    func confirmsDeleting(_ pending: Binding<InstalledItem?>) -> some View {
        modifier(DeleteConfirmation(pending: pending))
    }
}

/// SwiftUI's `State` property wrapper under another name.
///
/// In the macOS 27 SDK, writing `@State` invokes a macro whose compiler plugin ships only with
/// Xcode. Naming the wrapper type through an alias gives the same behavior and also builds
/// with just the Command Line Tools.
typealias ViewState = SwiftUI.State
