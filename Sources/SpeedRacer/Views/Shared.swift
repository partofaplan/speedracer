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

extension ModelTask {
    var symbol: String {
        switch tag {
        case "text-generation": return "text.alignleft"
        case "image-text-to-text", "image-to-text", "visual-question-answering", "document-question-answering": return "text.below.photo"
        case "any-to-any": return "square.on.circle"
        case "translation": return "character.bubble"
        case "text-to-image": return "paintbrush"
        case "image-to-image", "image-text-to-image": return "photo.on.rectangle"
        case "text-to-speech", "text-to-audio", "automatic-speech-recognition", "audio-text-to-text": return "waveform"
        case "text-to-video", "image-to-video", "image-text-to-video", "video-text-to-text": return "film"
        default: return "tag"
        }
    }

    /// Everything the app can say about the tag, for a tooltip.
    var help: String {
        ["Tagged “\(label)” on its hub.", explanation, useNote].compactMap { $0 }.joined(separator: " ")
    }
}

/// The tag a model's repository has on its hub, as the hub shows it: "Image-to-Image".
struct TaskPill: View {
    let task: ModelTask

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: task.symbol)
                .imageScale(.small)
            Text(task.label)
                .lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(.quaternary.opacity(0.6), in: Capsule())
        .fixedSize()
        .help(task.help)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Kind: \(task.label)")
    }
}

/// A model's tag with what it means, for the top of the model's page.
struct TaskLine: View {
    let task: ModelTask?
    /// What the app knows the model can do from the file itself, which goes before what its tag says.
    var about: String?
    /// False once it is known that nothing in the repository runs here, whatever the app does with other models like it.
    var canRun = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let task { TaskPill(task: task) }
                Text(meaning)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if about == nil, canRun, let task, task.use == .poorFit, let note = task.useNote {
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 2)
    }

    private var meaning: String {
        if let about { return about }
        guard let task else { return "Its uploader gave it no tag saying what it is for. The model page may say." }
        let known = [task.explanation, task.use == .poorFit || !canRun ? nil : task.useNote].compactMap { $0 }
        return known.isEmpty ? "SpeedRacer does not know this tag. The model page may say more." : known.joined(separator: " ")
    }
}

/// Narrows a search for chat models to those with one of the hub's tags, and says what the chosen tag means.
struct TaskFilter: View {
    @Binding var task: ModelTask?
    /// Models for pictures are found in a view of their own. This is told which kind to look for there.
    let openImageModels: (ImageModelPurpose) -> Void

    var body: some View {
        FilterMenu(title: task?.label ?? "Every Kind", symbol: task?.symbol ?? "tag",
                   help: "Show only models with one of the hub's tags, which say what a model is for",
                   note: task.map { [$0.explanation, $0.use == .poorFit ? $0.useNote : nil, "Models without a tag are not listed."].compactMap { $0 }.joined(separator: " ") }) {
            Picker("Kind", selection: $task) {
                Text("Every Kind").tag(ModelTask?.none)
                ForEach(ModelTask.textFilters, id: \.self) { choice in
                    Label(choice.label, systemImage: choice.symbol).tag(ModelTask?.some(choice))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Section("In Image Models") {
                ForEach(ImageModelPurpose.allCases) { purpose in
                    Button { openImageModels(purpose) } label: { Label("\(purpose.task.label)…", systemImage: purpose.task.symbol) }
                }
            }
        }
    }
}

/// Narrows a search for image models to those that can do one thing.
struct PurposeFilter: View {
    @Binding var purpose: ImageModelPurpose?

    var body: some View {
        FilterMenu(title: purpose?.label ?? "Every Kind", symbol: purpose?.task.symbol ?? "tag",
                   help: "Show only models that can do one thing", note: purpose?.explanation) {
            Picker("Kind", selection: $purpose) {
                Text("Every Kind").tag(ImageModelPurpose?.none)
                ForEach(ImageModelPurpose.allCases) { choice in
                    Label("\(choice.label) (\(choice.task.label))", systemImage: choice.task.symbol).tag(ImageModelPurpose?.some(choice))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }
}

/// A small menu under a search field, with a line about what is chosen.
private struct FilterMenu<Choices: View>: View {
    let title: String
    let symbol: String
    let help: String
    let note: String?
    @ViewBuilder let choices: Choices

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Menu {
                choices
            } label: {
                Label(title, systemImage: symbol)
                    .labelStyle(.titleAndIcon)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(help)
            .accessibilityLabel("Kind of model")
            .accessibilityValue(title)
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
        }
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
                    .explained(.memory)
                // No fixedSize here: inside a split view it makes the whole window demand the text's
                // height at its narrowest width, which pushes the content out of view.
                Text("A model can use about \(ByteFormat.gigabytes(state.hardware.modelBudgetBytes, decimals: 0)) of this Mac's memory. \(state.estimator.capacitySummary)")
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

/// A box for a text of several lines, which grows with the text. Return starts a new line in it. In a text field it does not: there
/// it presses the window's highlighted button, or selects everything that was typed.
struct TextBox: View {
    /// What it is for, for VoiceOver.
    let title: String
    @Binding var text: String
    var prompt = ""
    let lines: ClosedRange<Int>

    var body: some View {
        // The same text once more, out of sight. An editor takes whatever height it is given, and this one knows how much that should be.
        Text(text.isEmpty || text.hasSuffix("\n") ? text + " " : text)
            .lineLimit(lines)
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .hidden()
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(prompt)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel(title)
            }
            .font(.body)
            .padding(.horizontal, 5)
            .padding(.vertical, 8)
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }
}
