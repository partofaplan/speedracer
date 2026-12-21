import SpeedRacerCore
import SwiftUI

/// The Image Models window: the image models on this Mac, and the hubs to get more from.
struct ImageModelsView: View {
    @Environment(AppState.self) private var state
    @ViewState private var source: BrowserSource? = .installed

    /// Image models are looked for on hubs only. Folders on this Mac are read for the Installed list.
    private var hubs: [RepositoryConfig] {
        state.settings.repositories.filter { $0.kind == .huggingFace }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $source) {
                Section("On This Mac") {
                    Label("Installed", systemImage: "internaldrive")
                        .badge(state.images.installed.count)
                        .tag(BrowserSource.installed)
                }
                Section("Hubs") {
                    ForEach(hubs) { hub in
                        Label(hub.name, systemImage: "globe")
                            .tag(BrowserSource.repository(hub.id))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 280)
        } detail: {
            VStack(spacing: 0) {
                ImageHardwareSummary()
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                Divider()
                switch source {
                case .repository(let id):
                    if let hub = hubs.first(where: { $0.id == id }) {
                        ImageHubPane(config: hub)
                            .id(hub)
                    } else {
                        ContentUnavailableView("Repository removed", systemImage: "questionmark.folder")
                    }
                default:
                    InstalledImagesPane(firstHub: hubs.first) { source = .repository($0) }
                }
            }
        }
        .navigationTitle("Image Models")
        .onAppear {
            state.refreshLibrary()
            if state.images.installed.isEmpty, let first = hubs.first { source = .repository(first.id) }
        }
    }
}

/// What this Mac can give an image model, and what the app can and cannot run.
private struct ImageHardwareSummary: View {
    @Environment(AppState.self) private var state

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "laptopcomputer")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(state.hardware.summary)
                    .font(.headline)
                Text("About \(ByteFormat.gigabytes(state.hardware.modelBudgetBytes, decimals: 0)) is available to a model. SpeedRacer runs image models that come as one file: Stable Diffusion 1.5, 2 and SDXL, and the many models built on them.")
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Installed

private struct InstalledImagesPane: View {
    @Environment(AppState.self) private var state
    let firstHub: RepositoryConfig?
    let open: (UUID) -> Void
    @ViewState private var pendingDelete: InstalledImageModel?

    var body: some View {
        if state.images.installed.isEmpty {
            ContentUnavailableView {
                Label("No Image Models Yet", systemImage: "paintpalette")
            } description: {
                Text(firstHub == nil
                    ? "Add a Hugging Face–compatible repository in the Models window to find one."
                    : "Choose a hub on the left to find one. Every model is checked against this Mac's memory before you download it.")
            } actions: {
                if let firstHub { Button("Browse \(firstHub.name)") { open(firstHub.id) } }
            }
        } else {
            List {
                ForEach(state.images.installed) { model in
                    InstalledImageRow(model: model, pendingDelete: $pendingDelete)
                        .padding(.vertical, 4)
                }
            }
            .listStyle(.inset)
            .confirmationDialog(
                "Delete \(pendingDelete?.name ?? "this model")?", isPresented: .init(
                    get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                presenting: pendingDelete
            ) { model in
                Button("Delete", role: .destructive) { Task { await state.images.delete(model) } }
            } message: { model in
                Text("This frees \(ByteFormat.gigabytes(model.spec.bytes)). Pictures made with it are kept. You can download it again later.")
            }
        }
    }
}

private struct InstalledImageRow: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    let model: InstalledImageModel
    @Binding var pendingDelete: InstalledImageModel?

    var body: some View {
        let estimate = state.images.estimator.estimate(model.spec)
        let isSelected = state.settings.images.selectedModelPath == model.id
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(model.name).font(.headline).lineLimit(1)
                    if isSelected {
                        Text("In use")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.18), in: Capsule())
                    }
                }
                Text(ImageModelText.facts(model.spec, extra: [model.source]))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    ImageFitBadge(estimate: estimate)
                    Text("needs \(ByteFormat.gigabytes(estimate.memoryBytes)) · \(ImageModelText.recipe(model.recipe))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button(isSelected ? "Make Pictures" : "Use") {
                state.images.select(model)
                openWindow(id: "images")
            }
            .disabled(!estimate.fits)
            .help(estimate.fits ? "Make pictures with this model" : "This model needs more memory than this Mac can give a model")
            Menu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.url]) }
                if model.isManaged {
                    Button("Delete…", role: .destructive) { pendingDelete = model }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}

/// Wording shared by the lists of image models.
enum ImageModelText {
    static func facts(_ spec: ImageModelSpec, extra: [String] = []) -> String {
        var parts = [spec.family.label]
        if let precision = ImagePrecision.label(spec.precision) { parts.append(precision) }
        if spec.isFewStep { parts.append("few-step") }
        parts.append(ByteFormat.gigabytes(spec.bytes))
        return (parts + extra).joined(separator: " · ")
    }

    /// The file format, which tells two files of the same size apart.
    static func format(_ fileName: String) -> String {
        (fileName as NSString).pathExtension.lowercased() == "gguf" ? "GGUF" : "safetensors"
    }

    static func recipe(_ recipe: ImageRecipe) -> String {
        "\(recipe.steps) steps a picture"
    }
}

// MARK: - Hub

struct ImageHubPane: View {
    @Environment(AppState.self) private var state
    let config: RepositoryConfig

    @ViewState private var query = ""
    @ViewState private var models: [RepoModel] = []
    @ViewState private var selection: RepoModel.ID?
    @ViewState private var isSearching = false
    @ViewState private var error: String?
    @ViewState private var hasSearched = false
    @ViewState private var searchTask: Task<Void, Never>?

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                searchBar
                Divider()
                results
            }
            .frame(minWidth: 300, idealWidth: 360, maxWidth: 480, maxHeight: .infinity, alignment: .top)

            Group {
                if let model = models.first(where: { $0.id == selection }) {
                    ImageModelDetailView(model: model, config: config)
                        .id(model.id)
                } else {
                    ContentUnavailableView("Select a model", systemImage: "cursorarrow.click",
                                           description: Text("See which of its files this Mac can run before downloading."))
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { search(immediately: true) }
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search image models", text: $query)
                .textFieldStyle(.plain)
                .onSubmit { search(immediately: true) }
                .onChange(of: query) { search(immediately: false) }
            if isSearching { ProgressView().controlSize(.small) }
        }
        .padding(7)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        .padding(10)
    }

    @ViewBuilder private var results: some View {
        if let error {
            ContentUnavailableView {
                Label("Could not reach \(config.name)", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { search(immediately: true) }
            }
        } else if models.isEmpty, isSearching || !hasSearched {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if models.isEmpty {
            ContentUnavailableView("No models found", systemImage: "magnifyingglass", description: Text(emptyMessage))
        } else {
            List(models, selection: $selection) { model in
                ImageRepoModelRow(model: model)
                    .tag(model.id)
            }
            .listStyle(.inset)
        }
    }

    private var emptyMessage: String {
        let text = query.trimmingCharacters(in: .whitespaces)
        return text.isEmpty
            ? "This hub lists no image models that come as one file."
            : "No one-file image models match “\(text)”. Newer families that come in several parts, such as Flux, are not run yet."
    }

    private func search(immediately: Bool) {
        searchTask?.cancel()
        let text = query
        searchTask = Task {
            if !immediately { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            isSearching = true
            defer { if !Task.isCancelled { isSearching = false } }
            do {
                let found = try await HuggingFaceRepository(config: config).searchImageModels(text)
                guard !Task.isCancelled else { return }
                models = found
                error = nil
                hasSearched = true
                if selection == nil || !found.contains(where: { $0.id == selection }) {
                    selection = found.count == 1 ? found[0].id : nil
                }
            } catch {
                guard !Task.isCancelled else { return }
                models = []
                self.error = error.localizedDescription
            }
        }
    }
}

private struct ImageRepoModelRow: View {
    let model: RepoModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.name)
                .font(.body.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
            Text(facts)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 3)
    }

    private var facts: String {
        var parts: [String] = []
        if let author = model.author { parts.append(author) }
        if let family = model.architecture { parts.append(family) }
        if let downloads = model.downloads { parts.append("\(Format.count(downloads)) downloads") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Detail

struct ImageModelDetailView: View {
    @Environment(AppState.self) private var state
    let model: RepoModel
    let config: RepositoryConfig

    @ViewState private var detail: ImageModelDetail?
    @ViewState private var error: String?
    @ViewState private var selectedVariant: ImageVariant.ID?

    private var recommendedID: String? {
        guard let detail else { return nil }
        return state.images.estimator.recommend(detail.variants.map { (id: $0.id, spec: $0.spec) })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Button("Try Again") { Task { await load() } }
                } else if let detail {
                    if detail.variants.isEmpty {
                        Text(detail.note ?? "Nothing here can make pictures by itself.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        if let variant = detail.variants.first(where: { $0.id == selectedVariant }) {
                            explanation(variant, in: detail)
                        }
                        if detail.variants.count > 1 { variantList(detail) }
                        notes(detail)
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading what each file holds…").foregroundStyle(.secondary)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await load() }
    }

    private func load() async {
        error = nil
        do {
            let loaded = try await HuggingFaceRepository(config: config).imageDetail(of: model)
            detail = loaded
            selectedVariant = state.images.estimator.recommend(loaded.variants.map { (id: $0.id, spec: $0.spec) })
                ?? loaded.variants.first?.id
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.name)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                Spacer()
                if let url = model.webURL {
                    Link(destination: url) { Label("Model page", systemImage: "arrow.up.right.square") }
                        .font(.callout)
                }
            }
            Text(headerFacts)
                .foregroundStyle(.secondary)
        }
    }

    private var headerFacts: String {
        var parts: [String] = []
        if let author = model.author { parts.append("by \(author)") }
        if let family = detail?.variants.first?.spec.family.label ?? model.architecture { parts.append(family) }
        if let downloads = model.downloads { parts.append("\(Format.count(downloads)) downloads") }
        return parts.isEmpty ? config.name : parts.joined(separator: " · ")
    }

    private func explanation(_ variant: ImageVariant, in detail: ImageModelDetail) -> some View {
        let estimate = state.images.estimator.estimate(variant.spec)
        let size = ImageShape.square.size(for: variant.spec)
        return VStack(alignment: .leading, spacing: 8) {
            if recommendedID == nil {
                Label("No file of this model fits this Mac's memory. Look for a smaller model.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
            }
            HStack(spacing: 8) {
                Text(variant.label).font(.headline).lineLimit(1).truncationMode(.middle)
                if variant.id == recommendedID, detail.variants.count > 1 {
                    Label("Recommended for this Mac", systemImage: "star.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.yellow)
                }
                Spacer()
                ImageFitBadge(estimate: estimate)
            }
            ImageMemoryBar(estimate: estimate)
            Text(estimate.explanation).fixedSize(horizontal: false, vertical: true)
            Text("\(variant.spec.family.label) makes pictures of about \(size.width) × \(size.height). \(recipeNote(variant))")
                .fixedSize(horizontal: false, vertical: true)
            if variant.id == recommendedID, detail.variants.count > 1 {
                Text("Recommended because it keeps the most of the model's detail while sitting comfortably in memory.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            HStack(alignment: .center) {
                Text("How long a picture takes is shown once one has been made on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                ImageVariantAction(variant: variant, model: detail.model, estimate: estimate)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private func recipeNote(_ variant: ImageVariant) -> String {
        let recipe = variant.recipe
        return variant.spec.isFewStep
            ? "This is a few-step model: it draws in \(recipe.steps) steps instead of the usual 20 or more, so pictures come several times sooner."
            : "It draws in about \(recipe.steps) steps."
    }

    private func variantList(_ detail: ImageModelDetail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Files that are whole models")
                .font(.headline)
            Text("Each is a complete model. Different files are different precisions or editions of it. Select one to see how it fits.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(detail.variants) { variant in
                    ImageVariantRow(variant: variant, model: detail.model,
                                    isRecommended: variant.id == recommendedID, isSelected: variant.id == selectedVariant)
                        .contentShape(Rectangle())
                        .onTapGesture { selectedVariant = variant.id }
                    if variant.id != detail.variants.last?.id { Divider() }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        }
    }

    @ViewBuilder private func notes(_ detail: ImageModelDetail) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if detail.unusableFiles > 0 {
                Text("\(detail.unusableFiles) other model file\(detail.unusableFiles == 1 ? "" : "s") not shown: parts of a model, add-ons, or kinds SpeedRacer does not run.")
            }
            Text("Check the model page for its license and what it may be used for.")
            if let free = state.freeDiskBytes {
                Text("\(ByteFormat.gigabytes(free)) free on disk.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct ImageVariantRow: View {
    @Environment(AppState.self) private var state
    let variant: ImageVariant
    let model: RepoModel
    let isRecommended: Bool
    let isSelected: Bool

    var body: some View {
        let estimate = state.images.estimator.estimate(variant.spec)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(variant.label)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if isRecommended {
                        Label("Recommended", systemImage: "star.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.yellow)
                            .labelStyle(.titleAndIcon)
                            .fixedSize()
                    }
                }
                Text(ImageModelText.facts(variant.spec, extra: [ImageModelText.format(variant.file.fileName)]))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 130, alignment: .leading)
            Spacer(minLength: 4)
            Text("needs \(ByteFormat.gigabytes(estimate.memoryBytes))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
            ImageFitBadge(estimate: estimate)
                .frame(width: 92, alignment: .leading)
            ImageVariantAction(variant: variant, model: model, estimate: estimate)
                .frame(width: 150, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isSelected ? Color.accentColor.opacity(0.12) : .clear)
    }
}

/// Download, progress, retry or use: whatever applies to a file right now.
private struct ImageVariantAction: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    let variant: ImageVariant
    let model: RepoModel
    let estimate: ImageEstimate

    var body: some View {
        if let installed = state.installedImageModel(for: variant, of: model) {
            Button(state.settings.images.selectedModelPath == installed.id ? "Make Pictures" : "Use") {
                state.images.select(installed)
                openWindow(id: "images")
            }
            .help("Make pictures with this model")
        } else if let download = state.downloads[variant.id] {
            switch download.status {
            case .downloading:
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 6) {
                        ProgressView(value: download.fraction)
                            .frame(width: 90)
                        Button {
                            state.cancelDownload(variant.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .help("Cancel download")
                    }
                    Text(progressText(download))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            case .failed(let message):
                VStack(alignment: .trailing, spacing: 2) {
                    Button("Retry") { state.download(variant, of: model) }
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .help(message)
                }
            }
        } else {
            Button("Download") { state.download(variant, of: model) }
                .disabled(!estimate.fits)
                .help(estimate.fits ? "Download \(ByteFormat.gigabytes(variant.bytes))" : "This file needs more memory than this Mac can give a model")
        }
    }

    private func progressText(_ download: DownloadState) -> String {
        let percent = "\(Int(download.fraction * 100))%"
        guard download.bytesPerSecond > 0 else { return percent }
        let left = Format.remaining(bytes: download.total - download.written, rate: download.bytesPerSecond)
        return [percent, Format.rate(download.bytesPerSecond), left].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A bar showing how much of the Mac's model memory an image model would take.
private struct ImageMemoryBar: View {
    let estimate: ImageEstimate

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(estimate.fit == .tooLarge ? Color.red : (estimate.fit == .tight ? .orange : .accentColor))
                    .frame(width: proxy.size.width * min(1, estimate.memoryRatio))
            }
        }
        .frame(height: 5)
        .accessibilityLabel("Memory use")
        .accessibilityValue("\(Int(min(1, estimate.memoryRatio) * 100)) percent")
    }
}
