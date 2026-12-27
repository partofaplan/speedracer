import SpeedRacerCore
import SwiftUI

/// What the browser's sidebar can show.
enum BrowserSource: Hashable {
    case installed
    case repository(UUID)
    /// Image Models only: what goes with one image model.
    case addOns
    /// What is being downloaded, of either kind of model.
    case downloads
}

/// Gives a search pane a fresh start when its repository changes, or when it is sent to a new search.
struct PaneID: Hashable {
    let repository: RepositoryConfig
    let visit: Int
}

/// The sidebar of Models: what is on this Mac, and the repositories to get more from.
struct ModelsSidebar: View {
    @Environment(AppState.self) private var state
    @ViewState private var editing: RepositoryConfig?

    var body: some View {
        @Bindable var state = state
        List(selection: $state.browserSource) {
            Section("On This Mac") {
                Label("Installed", systemImage: "internaldrive")
                    .badge(state.installed.count + state.images.installed.count)
                    .tag(BrowserSource.installed)
                DownloadsLabel()
                    .tag(BrowserSource.downloads)
            }
            Section("Repositories") {
                ForEach(state.settings.repositories) { repository in
                    Label(repository.name, systemImage: icon(repository.kind))
                        .tag(BrowserSource.repository(repository.id))
                        .contextMenu {
                            Button("Edit…") { editing = repository }
                            Button("Remove", role: .destructive) {
                                if state.browserSource == .repository(repository.id) { state.browserSource = .installed }
                                state.removeRepository(repository.id)
                            }
                        }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                editing = RepositoryConfig(name: "", kind: .huggingFace, location: "https://")
            } label: {
                Label("Add Repository…", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .padding(12)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
        .sheet(item: $editing) { repository in
            RepositoryEditor(original: repository) { saved in
                state.save(saved)
                state.browserSource = .repository(saved.id)
            }
        }
    }

    private func icon(_ kind: RepositoryKind) -> String {
        switch kind {
        case .huggingFace: return "globe"
        case .ollamaRegistry: return "shippingbox"
        case .localFolder: return "folder"
        }
    }
}

/// The rest of Models: what this Mac can run, and the installed models or a repository's.
struct ModelsContent: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 0) {
            WorkflowSearchBanner(forPictures: false)
            // What this Mac can run has no bearing on what is already on its way.
            if state.browserSource != .downloads {
                HardwareSummary()
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                Divider()
            }
            switch state.browserSource {
            case .downloads:
                DownloadsPane()
            case .repository(let id):
                if let repository = state.repository(id) {
                    RepositoryPane(config: repository)
                        .id(PaneID(repository: repository, visit: state.browserVisit))
                } else {
                    ContentUnavailableView("Repository removed", systemImage: "questionmark.folder")
                }
            default:
                InstalledPane()
            }
        }
    }
}

// MARK: - Installed

/// Every model on this Mac, of both kinds: what each takes up, which is in memory, and a way to remove it.
struct InstalledPane: View {
    @Environment(AppState.self) private var state
    @ViewState private var pendingDelete: InstalledItem?

    var body: some View {
        let pictureModels = state.images.installed
        let sharedBytes = state.images.sharedParts.reduce(0) { $0 + $1.bytes }
        let addOnBytes = state.images.addOns.reduce(0) { $0 + $1.bytes }
        if state.installed.isEmpty, pictureModels.isEmpty {
            ContentUnavailableView {
                Label("No Models Yet", systemImage: "square.stack.3d.up.slash")
            } description: {
                Text("Choose a repository on the left to find one. Every model is rated for this Mac before you download it.")
            }
        } else {
            List {
                Section {
                    ForEach(state.installed) { model in
                        InstalledRow(model: model, pendingDelete: $pendingDelete)
                            .padding(.vertical, 4)
                    }
                    if state.installed.isEmpty {
                        Text("None yet. Choose a repository on the left to find one.")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(StorageSummary.heading("Chat models", bytes: state.installed.map(\.spec.bytes)))
                }
                if !pictureModels.isEmpty {
                    Section {
                        ForEach(pictureModels) { model in
                            InstalledImageRow(model: model, pendingDelete: $pendingDelete)
                                .padding(.vertical, 4)
                        }
                        SharedPartsRow()
                        AddOnsSummaryRow()
                    } header: {
                        Text(StorageSummary.heading("Image models", bytes: pictureModels.map(\.spec.bytes) + [sharedBytes, addOnBytes]))
                    }
                }
            }
            .listStyle(.inset)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                StorageSummary(bytes: state.installed.map(\.spec.bytes) + pictureModels.map(\.spec.bytes), sharedBytes: sharedBytes, addOnBytes: addOnBytes)
            }
            .confirmsDeleting($pendingDelete)
        }
    }
}

private struct InstalledRow: View {
    @Environment(AppState.self) private var state
    let model: InstalledModel
    @Binding var pendingDelete: InstalledItem?

    var body: some View {
        let estimate = state.estimate(model.spec)
        let isSelected = state.settings.selectedModelPath == model.id
        let isLoaded = state.engine.loadedModelPath == model.id || state.automations.engine.loadedModelPath == model.id
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(model.name).font(.headline).lineLimit(1)
                    ModelStatusPill(isLoaded: isLoaded, isSelected: isSelected)
                    if let task = model.task { TaskPill(task: task) }
                }
                Text(facts)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if model.isHelperFile {
                    Label("A helper file, not a chat model. It is far too small to be the model it is named after, and the engine cannot run it by itself. Safe to delete.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 8) {
                        VerdictBadge(estimate: estimate)
                        Text(speed(estimate))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 8)
            if let step = state.workflows.searchingStep(wanting: model) {
                UseInWorkflowButton { state.workflows.choose(model, for: step.id) }
                    .disabled(!state.workflows.fits(model))
            } else if !model.isHelperFile {
                Button(isSelected ? "Chat" : "Use") {
                    state.select(model)
                    state.show(.chat)
                }
                .disabled(state.engineBinary == nil)
                .help(state.engineBinary == nil ? "Install the engine first" : "Load this model and chat with it")
            }
            InstalledFileButtons(url: model.url, isManaged: model.isManaged) { pendingDelete = .chat(model) }
        }
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.url]) }
            if model.isManaged {
                Button("Delete…", role: .destructive) { pendingDelete = .chat(model) }
            }
        }
    }

    private var facts: String {
        var parts: [String] = []
        parts.append(ParameterCount.label(model.spec.effectiveParameters) + " parameters")
        if let quant = model.spec.quantization { parts.append("\(quant.name) (\(quant.qualityLabel.lowercased()))") }
        parts.append(ByteFormat.gigabytes(model.spec.bytes))
        parts.append(model.source)
        return parts.joined(separator: " · ")
    }

    private func speed(_ estimate: RunEstimate) -> String {
        if let measured = state.measuredSpeed(model) {
            return "\(RunEstimate.format(measured)) tok/s measured on this Mac · needs \(ByteFormat.gigabytes(estimate.memoryBytes))"
        }
        return estimate.fits
            ? "\(estimate.speedLabel) expected · needs \(ByteFormat.gigabytes(estimate.memoryBytes))"
            : "Needs \(ByteFormat.gigabytes(estimate.memoryBytes)), more than this Mac can give a model"
    }
}

// MARK: - Repository

struct RepositoryPane: View {
    @Environment(AppState.self) private var state
    let config: RepositoryConfig

    @ViewState private var query = ""
    @ViewState private var models: [RepoModel] = []
    @ViewState private var selection: RepoModel.ID?
    @ViewState private var isSearching = false
    @ViewState private var error: String?
    @ViewState private var hasSearched = false
    /// On to begin with: a model that cannot load here is of no use to someone looking for one to run.
    @ViewState private var fitsOnly = true
    @ViewState private var searchTask: Task<Void, Never>?

    private var repository: any ModelRepository { config.makeRepository() }

    private var visible: [RepoModel] {
        guard fitsOnly else { return models }
        return models.filter { model in
            guard let parameters = model.parameterCount else { return true }
            return state.estimator.quickEstimate(parameters: parameters, activeFraction: model.activeFraction).fits
        }
    }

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
                    ModelDetailView(model: model, config: config)
                        .id(model.id)
                } else {
                    ChoosingGuide()
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { if config.kind != .ollamaRegistry { search(immediately: true) } }
    }

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(repository.searchPrompt, text: $query)
                    .textFieldStyle(.plain)
                    .onSubmit { search(immediately: true) }
                    .onChange(of: query) {
                        // Registries need an exact name, so only look when asked. Elsewhere, search as you type.
                        if config.kind != .ollamaRegistry { search(immediately: false) }
                    }
                if isSearching { ProgressView().controlSize(.small) }
            }
            .padding(7)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
            if config.kind == .huggingFace {
                @Bindable var state = state
                TaskFilter(task: $state.browserTask) { purpose in
                    state.showImageModelSearch(for: purpose, onHub: config.id)
                    state.show(.imageModels)
                }
                .font(.callout)
            }
            if config.kind != .localFolder {
                Toggle("Only models that fit this Mac", isOn: $fitsOnly)
                    .toggleStyle(.checkbox)
                    .font(.callout)
            }
        }
        .padding(10)
        .onChange(of: state.browserTask) { if config.kind == .huggingFace { search(immediately: true) } }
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
        } else if models.isEmpty, isSearching || (!hasSearched && config.kind != .ollamaRegistry) {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if models.isEmpty {
            if config.kind == .ollamaRegistry, !hasSearched {
                ContentUnavailableView("Look up a model by name", systemImage: "shippingbox",
                                       description: Text("Registries have no search. Type the name as Ollama writes it, such as llama3.2:3b, and press Return."))
            } else {
                ContentUnavailableView("No models found", systemImage: "magnifyingglass", description: Text(emptyMessage))
            }
        } else {
            List(visible, selection: $selection) { model in
                RepoModelRow(model: model)
                    .tag(model.id)
            }
            .listStyle(.inset)
            .overlay {
                if visible.isEmpty {
                    ContentUnavailableView("Nothing here fits this Mac", systemImage: "memorychip",
                                           description: Text("Turn off the filter to see every result."))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // What the filter leaves out is said, so that a model someone is looking for is not simply missing.
                let hidden = models.count - visible.count
                if hidden > 0, !visible.isEmpty {
                    HStack(spacing: 6) {
                        Text("\(hidden) too large for this Mac \(hidden == 1 ? "is" : "are") not shown.")
                            .foregroundStyle(.secondary)
                        Button("Show") { fitsOnly = false }
                            .buttonStyle(.link)
                        Spacer(minLength: 0)
                    }
                    .font(.callout)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.bar)
                    .overlay(alignment: .top) { Divider() }
                }
            }
        }
    }

    private var emptyMessage: String {
        let text = query.trimmingCharacters(in: .whitespaces)
        switch config.kind {
        case .localFolder: return text.isEmpty ? "This folder has no GGUF model files." : "No GGUF files in this folder match “\(text)”."
        case .ollamaRegistry: return "The registry has no model named “\(text)”. Check the spelling and the tag after the colon."
        case .huggingFace:
            let kind = state.browserTask.map { " tagged \($0.label)" } ?? ""
            return text.isEmpty ? "This hub lists no GGUF models\(kind)." : "No GGUF models\(kind) match “\(text)”."
        }
    }

    private func search(immediately: Bool) {
        searchTask?.cancel()
        let text = query
        let task = config.kind == .huggingFace ? state.browserTask : nil
        searchTask = Task {
            if !immediately { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            isSearching = true
            defer { if !Task.isCancelled { isSearching = false } }
            do {
                let found = try await repository.search(text, task: task)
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

private struct RepoModelRow: View {
    @Environment(AppState.self) private var state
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
            // Side by side where the column is wide enough for both.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { pills }
                VStack(alignment: .leading, spacing: 4) { pills }
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder private var pills: some View {
        if let task = model.task { TaskPill(task: task) }
        if let parameters = model.parameterCount {
            // Before the files are listed, rate the model at 4-bit, the most common download.
            VerdictBadge(
                estimate: state.estimator.quickEstimate(
                    parameters: parameters, activeFraction: model.activeFraction, trainedContext: model.trainedContext),
                showsSpeed: true)
                .help("A first guess from the model's stated size, at 4-bit. Select the model for exact figures per version.")
        } else {
            Text("Select to see how it runs")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    private var facts: String {
        var parts: [String] = []
        if let author = model.author { parts.append(author) }
        if let parameters = model.parameterCount { parts.append(ParameterCount.label(parameters) + " parameters") }
        if let downloads = model.downloads { parts.append("\(Format.count(downloads)) downloads") }
        return parts.joined(separator: " · ")
    }
}

/// Beside a list of models while none is chosen: how to choose one, for someone who has not done it before.
private struct ChoosingGuide: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Choosing a model")
                        .font(.title3.weight(.semibold))
                    Text("Select one in the list to see how it would run on this Mac before you download anything.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                point("checkmark.seal", "Go by the colored label",
                      "Runs great and Runs well mean quick answers on this Mac. Tight fit and Fits, but slow work with patience. Too large will not load.", .speed)
                point("ruler", "Size is the number before the B",
                      "8B is 8 billion parameters. Bigger models answer better and slower. \(sizeAdvice)", .parameters)
                point("star", "Then take the starred version",
                      "Each model comes in several versions. SpeedRacer stars the one that suits this Mac, and you can download it with one click.", .version)
            }
            .padding(24)
            .frame(maxWidth: 460, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    /// What size to start with here: a model in the middle of what this Mac runs comfortably, and no more than 8B.
    private var sizeAdvice: String {
        let limit = state.estimator.comfortableParameterLimit
        let first = min(limit, 8e9)
        return limit > first * 1.5
            ? "A model of about \(ParameterCount.label(first)) is a good first one here, and this Mac is comfortable up to about \(ParameterCount.label(limit))."
            : "This Mac is comfortable up to about \(ParameterCount.label(limit))."
    }

    private func point(_ symbol: String, _ title: String, _ text: String, _ term: Term) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                    .explained(term)
                Text(text)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Detail

struct ModelDetailView: View {
    @Environment(AppState.self) private var state
    let model: RepoModel
    let config: RepositoryConfig

    @ViewState private var detail: ModelDetail?
    @ViewState private var error: String?
    @ViewState private var selectedVariant: ModelVariant.ID?
    /// Whether every version is listed, and not only the few worth choosing between.
    @ViewState private var showsAllVersions = false

    private var recommendedID: String? {
        guard let detail else { return nil }
        return state.estimator.recommend(detail.variants.map { (id: $0.id, spec: $0.spec) }, requestedContext: state.settings.contextSize)
    }

    /// The versions offered first. Empty when the list is short enough to show whole, or when there is nothing to recommend.
    private func shortlist(_ detail: ModelDetail) -> [(id: String, role: VersionRole)] {
        guard detail.variants.count > 4 else { return [] }
        return state.estimator.shortlist(detail.variants.map { (id: $0.id, spec: $0.spec) }, requestedContext: state.settings.contextSize)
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
                        Text(detail.note ?? "This repository has no GGUF files, the format the engine loads.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        // The verdict for the chosen version comes first, so it is seen without scrolling.
                        if let variant = detail.variants.first(where: { $0.id == selectedVariant }) {
                            explanation(variant, in: detail)
                        }
                        if detail.variants.count > 1 { variantList(detail) }
                        notes(detail)
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading file sizes and model details…").foregroundStyle(.secondary)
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
            let loaded = try await config.makeRepository().detail(of: model)
            detail = loaded
            // With nothing to recommend, start on the largest version that fits without being tight:
            // the least compressed one that is still practical. Versions are sorted by size.
            let estimates = loaded.variants.map { (id: $0.id, estimate: state.estimate($0.spec)) }
            selectedVariant = state.estimator.recommend(
                loaded.variants.map { (id: $0.id, spec: $0.spec) }, requestedContext: state.settings.contextSize)
                ?? estimates.last { $0.estimate.fits && $0.estimate.verdict != .tight }?.id
                ?? estimates.last { $0.estimate.fits }?.id
                ?? loaded.variants.first?.id
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var header: some View {
        let shown = detail?.model ?? model
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(shown.name)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                Spacer()
                if let url = shown.webURL {
                    Link(destination: url) { Label("Model page", systemImage: "arrow.up.right.square") }
                        .font(.callout)
                }
            }
            if shown.parameterCount != nil {
                Text(facts(shown))
                    .foregroundStyle(.secondary)
                    .explained(.parameters)
            } else {
                Text(facts(shown))
                    .foregroundStyle(.secondary)
            }
            if config.kind == .huggingFace { TaskLine(task: shown.task, canRun: detail?.variants.isEmpty != true) }
        }
    }

    private func facts(_ shown: RepoModel) -> String {
        var parts: [String] = []
        if let author = shown.author { parts.append("by \(author)") }
        if let parameters = shown.parameterCount {
            let label = ParameterCount.label(parameters) + " parameters"
            parts.append(shown.activeFraction.map { "\(label), \(ParameterCount.label(parameters * $0)) active per token" } ?? label)
        }
        if let architecture = shown.architecture { parts.append(architecture) }
        if let context = shown.trainedContext { parts.append("up to \(Format.context(context)) context") }
        return parts.isEmpty ? config.name : parts.joined(separator: " · ")
    }

    private func variantList(_ detail: ModelDetail) -> some View {
        let offered = shortlist(detail)
        let isShort = !offered.isEmpty && !showsAllVersions
        // A version chosen from the whole list stays in sight when the list is shortened again.
        let shown = isShort ? detail.variants.filter { variant in variant.id == selectedVariant || offered.contains { $0.id == variant.id } } : detail.variants
        return VStack(alignment: .leading, spacing: 6) {
            Text(isShort ? "Good choices for this Mac" : "All versions, rated for this Mac")
                .font(.headline)
                .explained(.version)
            Text(isShort
                 ? "The same model at different levels of compression. Smaller versions are faster and use less memory, at some cost in answer quality."
                 : "Smaller versions are faster and use less memory, at some cost in answer quality. Select one to see how it will run.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(shown) { variant in
                    VariantRow(
                        variant: variant, model: detail.model, title: title(variant, in: detail),
                        role: offered.first { $0.id == variant.id }?.role ?? (variant.id == recommendedID ? .recommended : nil),
                        isSelected: variant.id == selectedVariant
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { selectedVariant = variant.id }
                    if variant.id != shown.last?.id { Divider() }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            if !offered.isEmpty {
                Button(showsAllVersions ? "Show Only the Good Choices" : "Show All \(detail.variants.count) Versions") {
                    showsAllVersions.toggle()
                }
                .buttonStyle(.link)
                .padding(.top, 2)
            }
        }
    }

    /// What to call a version in the list: its quantization, or the part of its file name that differs.
    private func title(_ variant: ModelVariant, in detail: ModelDetail) -> String {
        if let quant = variant.spec.quantization { return quant.name }
        guard detail.variants.count > 1 else { return variant.label }
        let prefix = detail.variants.map(\.label).reduce(variant.label) { $0.commonPrefix(with: $1) }
        let rest = String(variant.label.dropFirst(prefix.count))
        return rest.count >= 2 ? rest : variant.label
    }

    /// The warning shown when the app has no version to recommend.
    private func noRecommendation(_ detail: ModelDetail) -> String {
        let anyFits = detail.variants.contains { state.estimate($0.spec).fits }
        return anyFits
            ? "This model is too big to run well on this Mac. Only heavily compressed versions fit, and a smaller model at 4-bit will usually answer better."
            : "No version of this model fits this Mac's memory. Look for a smaller model."
    }

    private func explanation(_ variant: ModelVariant, in detail: ModelDetail) -> some View {
        let estimate = state.estimate(variant.spec)
        return VStack(alignment: .leading, spacing: 8) {
            if recommendedID == nil {
                Label(noRecommendation(detail), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
            }
            HStack(spacing: 8) {
                Text(title(variant, in: detail)).font(.headline)
                if variant.id == recommendedID {
                    Label("Recommended for this Mac", systemImage: "star.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.yellow)
                }
                Spacer()
                VerdictBadge(estimate: estimate, showsSpeed: true)
            }
            MemoryBar(estimate: estimate)
            ForEach(estimate.explanation, id: \.self) { line in
                Text(line).fixedSize(horizontal: false, vertical: true)
            }
            if let quant = variant.spec.quantization {
                Text("\(quant.qualityLabel) (\(quant.name), about \(String(format: "%.1f", quant.bitsPerWeight)) bits per weight). \(quant.qualityNote)")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if variant.id == recommendedID, detail.variants.count > 1 {
                Text("Recommended because it is the best quality here that stays quick and comfortable in memory.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            HStack(alignment: .center) {
                Text(basis(variant, estimate))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                VariantAction(variant: variant, model: detail.model, estimate: estimate)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private func basis(_ variant: ModelVariant, _ estimate: RunEstimate) -> String {
        var text = state.estimator.basisDescription
        if variant.spec.activeFraction != nil {
            text += " This is a mixture-of-experts model, which uses only part of its weights per token; its speed is harder to predict."
        } else if !estimate.isConfident {
            text += " Treat the speed as a rough guide."
        }
        text += " Memory assumes a \(Format.context(estimate.contextSize))-token context (change it in Settings → Model)."
        return text
    }

    @ViewBuilder private func notes(_ detail: ModelDetail) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if detail.skippedFiles > 0 {
                Text("\(detail.skippedFiles) helper file\(detail.skippedFiles == 1 ? "" : "s") not shown (image projectors, draft heads and the like). They are not versions of the model and cannot chat by themselves.")
            }
            if config.kind == .ollamaRegistry {
                Text("Ollama keeps a model's chat formatting outside the model file. If replies look malformed, get the same model from a Hugging Face–compatible hub instead.")
            }
            if let free = state.freeDiskBytes {
                Text("\(ByteFormat.gigabytes(free)) free on disk.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct VariantRow: View {
    @Environment(AppState.self) private var state
    let variant: ModelVariant
    let model: RepoModel
    let title: String
    /// Why it is among the versions offered first, when it is.
    let role: VersionRole?
    let isSelected: Bool

    var body: some View {
        let estimate = state.estimate(variant.spec)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if role == .recommended {
                        Label("Recommended", systemImage: "star.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.yellow)
                            .labelStyle(.titleAndIcon)
                    } else if let role {
                        Text(role.label)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 130, alignment: .leading)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text(estimate.fits ? estimate.speedLabel : "Won't fit")
                    .font(.callout.monospacedDigit())
                Text("needs \(ByteFormat.gigabytes(estimate.memoryBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            VerdictBadge(estimate: estimate)
                .frame(width: 118, alignment: .leading)
            VariantAction(variant: variant, model: model, estimate: estimate)
                .frame(width: 150, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isSelected ? Color.accentColor.opacity(0.12) : .clear)
    }

    private var subtitle: String {
        var parts = [ByteFormat.gigabytes(variant.bytes)]
        if let quant = variant.spec.quantization { parts.append(quant.qualityLabel) }
        if variant.files.count > 1 { parts.append("\(variant.files.count) parts") }
        return parts.joined(separator: " · ")
    }
}

/// Download, progress, retry or use: whatever applies to a version right now.
private struct VariantAction: View {
    @Environment(AppState.self) private var state
    let variant: ModelVariant
    let model: RepoModel
    let estimate: RunEstimate

    var body: some View {
        if let installed = state.installedModel(for: variant, of: model), let step = state.workflows.searchingStep(wanting: installed) {
            UseInWorkflowButton { state.workflows.choose(installed, for: step.id) }
        } else if let installed = state.installedModel(for: variant, of: model) {
            Button(state.settings.selectedModelPath == installed.id ? "Chat" : "Use") {
                state.select(installed)
                state.show(.chat)
            }
            .disabled(state.engineBinary == nil)
            .help(state.engineBinary == nil ? "Install the engine first" : "Load this model and chat with it")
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
                .help(estimate.fits ? "Download \(ByteFormat.gigabytes(variant.bytes))" : "This version needs more memory than this Mac can give a model")
        }
    }

    private func progressText(_ download: DownloadState) -> String {
        let percent = "\(Int(download.fraction * 100))%"
        guard download.bytesPerSecond > 0 else { return percent }
        let left = Format.remaining(bytes: download.total - download.written, rate: download.bytesPerSecond)
        return [percent, Format.rate(download.bytesPerSecond), left].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Repository editor

struct RepositoryEditor: View {
    @Environment(\.dismiss) private var dismiss
    let original: RepositoryConfig
    let onSave: (RepositoryConfig) -> Void

    @ViewState private var draft: RepositoryConfig
    @ViewState private var token: String

    init(original: RepositoryConfig, onSave: @escaping (RepositoryConfig) -> Void) {
        self.original = original
        self.onSave = onSave
        _draft = State(initialValue: original)
        _token = State(initialValue: original.token ?? "")
    }

    private var problem: String? {
        if draft.name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the repository a name." }
        switch draft.kind {
        case .localFolder:
            var isDirectory: ObjCBool = false
            let path = (draft.location as NSString).expandingTildeInPath
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue ? nil : "Choose a folder that exists."
        default:
            guard let url = URL(string: draft.location.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(),
                  url.host?.isEmpty == false else { return "Enter the server's address, starting with https://." }
            if scheme == "http", !["localhost", "127.0.0.1"].contains(url.host ?? "") {
                return "Use https:// so downloads cannot be tampered with. Plain http is accepted only for localhost."
            }
            return ["http", "https"].contains(scheme) ? nil : "The address must start with https://."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(original.name.isEmpty ? "Add Repository" : "Edit Repository")
                .font(.headline)
            Form {
                Picker("Kind", selection: $draft.kind) {
                    ForEach(RepositoryKind.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                TextField("Name", text: $draft.name, prompt: Text("My Hub"))
                if draft.kind == .localFolder {
                    LabeledContent("Folder") {
                        HStack {
                            Text(draft.location.isEmpty ? "None chosen" : draft.location)
                                .lineLimit(1)
                                .truncationMode(.head)
                                .foregroundStyle(.secondary)
                            Button("Choose…", action: chooseFolder)
                        }
                    }
                } else {
                    TextField("Address", text: $draft.location, prompt: Text(draft.kind == .huggingFace ? "https://huggingface.co" : "https://registry.ollama.ai"))
                    if draft.kind == .huggingFace {
                        SecureField("Access token", text: $token, prompt: Text("Optional, for private or gated models"))
                    }
                }
            }
            .formStyle(.columns)
            Text(hint)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    var saved = draft
                    saved.name = saved.name.trimmingCharacters(in: .whitespaces)
                    saved.location = saved.location.trimmingCharacters(in: .whitespaces)
                    saved.token = draft.kind == .huggingFace && !token.isEmpty ? token : nil
                    onSave(saved)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onChange(of: draft.kind) { old, new in
            // Addresses and folders are not interchangeable: clear what no longer applies.
            if (old == .localFolder) != (new == .localFolder) { draft.location = new == .localFolder ? "" : "https://" }
        }
    }

    private var hint: String {
        switch draft.kind {
        case .huggingFace:
            return "Any server with the Hugging Face hub API: huggingface.co, a mirror, or a hub your organization hosts. Models must be in GGUF format."
        case .ollamaRegistry:
            return "Any registry that serves Ollama model manifests. Models are looked up by exact name."
        case .localFolder:
            return "A folder of GGUF files already on this Mac, such as another app's model folder. Files are used in place, not copied."
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            draft.location = url.path
            if draft.name.isEmpty { draft.name = url.lastPathComponent }
        }
    }
}
