import SpeedRacerCore
import SwiftUI

extension AppState {
    /// Image models are looked for on hubs only. Folders on this Mac are read for the Installed list.
    var imageHubs: [RepositoryConfig] {
        settings.repositories.filter { $0.kind == .huggingFace }
    }
}

/// The sidebar of Image Models: what is on this Mac, and the hubs to get more from.
struct ImageModelsSidebar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        List(selection: $state.imageBrowserSource) {
            Section("On This Mac") {
                Label("Installed", systemImage: "internaldrive")
                    .badge(state.images.installed.count)
                    .tag(BrowserSource.installed)
                Label("Add-ons & Helpers", systemImage: "puzzlepiece.extension")
                    .badge(state.images.addOns.count)
                    .tag(BrowserSource.addOns)
                DownloadsLabel()
                    .tag(BrowserSource.downloads)
            }
            Section("Hubs") {
                ForEach(state.imageHubs) { hub in
                    Label(hub.name, systemImage: "globe")
                        .tag(BrowserSource.repository(hub.id))
                }
            }
        }
    }
}

/// The rest of Image Models: the installed image models, what goes with one of them, or a hub's.
struct ImageModelsContent: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let source = state.imageBrowserSource, hubs = state.imageHubs
        VStack(spacing: 0) {
            WorkflowSearchBanner(forPictures: true)
            // The add-ons page is about one model, and says what that model needs in its own heading.
            if source != .addOns, source != .downloads {
                ImageHardwareSummary()
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                Divider()
            }
            switch source {
            case .downloads:
                DownloadsPane()
            case .addOns:
                ImageAddOnsPane(hubs: hubs)
            case .repository(let id):
                if let hub = hubs.first(where: { $0.id == id }) {
                    ImageHubPane(config: hub)
                        .id(PaneID(repository: hub, visit: state.imageBrowserVisit))
                } else {
                    ContentUnavailableView("Repository removed", systemImage: "questionmark.folder")
                }
            default:
                InstalledImagesPane(firstHub: hubs.first) { state.imageBrowserSource = .repository($0) }
            }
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
                    .explained(.memory)
                Text("An image model can use about \(ByteFormat.gigabytes(state.hardware.modelBudgetBytes, decimals: 0)) of this Mac's memory. SpeedRacer lists the kinds it can run and fetches the shared parts some of them need.")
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
    @ViewState private var pendingDelete: InstalledItem?

    var body: some View {
        if state.images.installed.isEmpty {
            ContentUnavailableView {
                Label("No Image Models Yet", systemImage: "paintpalette")
            } description: {
                Text(firstHub == nil
                    ? "Add a Hugging Face–compatible repository in Models to find one."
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
                SharedPartsRow()
                AddOnsSummaryRow()
            }
            .listStyle(.inset)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                StorageSummary(bytes: state.images.installed.map(\.spec.bytes), sharedBytes: state.images.sharedParts.reduce(0) { $0 + $1.bytes },
                               addOnBytes: state.images.addOns.reduce(0) { $0 + $1.bytes })
            }
            .confirmsDeleting($pendingDelete)
        }
    }
}

struct InstalledImageRow: View {
    @Environment(AppState.self) private var state
    let model: InstalledImageModel
    @Binding var pendingDelete: InstalledItem?

    var body: some View {
        let estimate = state.images.estimator.estimate(model.spec)
        let isSelected = state.settings.images.selectedModelPath == model.id
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(model.name).font(.headline).lineLimit(1)
                    ModelStatusPill(isLoaded: state.images.engine.loadedModelPath == model.id, isSelected: isSelected)
                    if let task = model.task { TaskPill(task: task) }
                }
                Text(ImageModelText.facts(model.spec, extra: [model.source] + (addOnsOn > 0 ? ["\(addOnsOn) add-on\(addOnsOn == 1 ? "" : "s") on"] : [])))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if model.isReady {
                    HStack(spacing: 8) {
                        ImageFitBadge(estimate: estimate)
                        Text("needs \(ByteFormat.gigabytes(estimate.memoryBytes)) · \(ImageModelText.recipe(model.recipe, makesVideo: model.spec.family.makesVideo))")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Label(missingNote, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if model.isReady, let step = state.workflows.searchingStep(wanting: model) {
                UseInWorkflowButton { state.workflows.choose(model, for: step.id) }
                    .disabled(!estimate.fits)
            } else if model.isReady {
                Button(isSelected ? (model.spec.family.makesVideo ? "Make Clips" : "Make Pictures") : "Use") {
                    state.images.select(model)
                    state.show(.images)
                }
                .disabled(!estimate.fits)
                .help(estimate.fits ? "Make pictures with this model" : "This model needs more memory than this Mac can give a model")
            } else {
                ImagePartsAction(model: model)
            }
            Button(action: showAddOns) {
                Label("Add-ons & Helpers", systemImage: "puzzlepiece.extension")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Find the add-ons and helper files that go with this model")
            InstalledFileButtons(url: model.url, isManaged: model.isManaged) { pendingDelete = .image(model) }
        }
        .contextMenu {
            Button("Add-ons & Helpers…", action: showAddOns)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.url]) }
            if model.isManaged {
                Button("Delete…", role: .destructive) { pendingDelete = .image(model) }
            }
        }
    }
}

/// The files several image models use between them, which take room but are not models to pick.
struct SharedPartsRow: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let parts = state.images.sharedParts
        if !parts.isEmpty {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Shared parts").font(.headline)
                    Text("\(ByteFormat.gigabytes(parts.reduce(0) { $0 + $1.bytes })) · \(ImageModelText.roles(of: parts)) used by \(families)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("Kept once however many models use them, and removed with the last model that does.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([AppPaths.imageParts])
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Show the shared parts in Finder")
            }
            .padding(.vertical, 4)
        }
    }

    private var families: String {
        var seen: [String] = []
        for model in state.images.installed where usesSharedParts(model.spec.family) && !seen.contains(model.spec.family.label) {
            seen.append(model.spec.family.label)
        }
        return ListFormatter.localizedString(byJoining: seen) + " models"
    }

    /// A family in parts, or one whose helper files (for a picture's look, or a pose) are here.
    private func usesSharedParts(_ family: ImageFamily) -> Bool {
        let here = Set(state.images.sharedParts.map(\.id))
        return !family.isSingleFile || ImageHelper.allCases.contains { $0.parts(for: family).contains { here.contains($0.id) } }
    }
}

extension InstalledImageRow {
    fileprivate var addOnsOn: Int { state.images.uses(for: model).count }

    fileprivate func showAddOns() {
        state.showAddOns(for: model)
        state.show(.imageModels)
    }

    fileprivate var missingNote: String {
        let missing = model.missingParts
        let size = ByteFormat.gigabytes(missing.reduce(0) { $0 + $1.bytes })
        return "Cannot make \(model.spec.family.product)s yet: \(model.spec.family.label) models need \(ImageModelText.roles(of: missing)) that \(missing.count == 1 ? "is" : "are") not on this Mac (\(size))."
    }
}

/// Fetches the shared parts an installed model lacks, and shows how that is going.
struct ImagePartsAction: View {
    @Environment(AppState.self) private var state
    let model: InstalledImageModel

    var body: some View {
        let id = AppState.partsDownloadID(model)
        if let download = state.downloads[id] {
            switch download.status {
            case .downloading:
                HStack(spacing: 6) {
                    ProgressView(value: download.fraction)
                        .frame(width: 90)
                    Text("\(Int(download.fraction * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button {
                        state.cancelDownload(id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Cancel download")
                }
            case .failed(let message):
                VStack(alignment: .trailing, spacing: 2) {
                    Button("Retry") { state.downloadParts(for: model) }
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .frame(maxWidth: 220, alignment: .trailing)
                        .help(message)
                }
            }
        } else {
            Button("Get Parts") { state.downloadParts(for: model) }
                .help("Download \(ByteFormat.gigabytes(model.missingParts.reduce(0) { $0 + $1.bytes })) of parts this model needs")
        }
    }
}

/// Gets the files that let a model keep a picture's look or follow a pose, and shows how far that has got.
struct ImageHelperAction: View {
    @Environment(AppState.self) private var state
    let helper: ImageHelper
    let family: ImageFamily

    var body: some View {
        let id = AppState.helperDownloadID(helper, family: family)
        if let download = state.downloads[id] {
            switch download.status {
            case .downloading:
                HStack(spacing: 6) {
                    ProgressView(value: download.fraction)
                        .frame(width: 90)
                    Text("\(Int(download.fraction * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button {
                        state.cancelDownload(id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Cancel download")
                }
            case .failed(let message):
                HStack(spacing: 6) {
                    Button("Retry") { state.downloadHelper(helper, for: family) }
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .help(message)
                }
            }
        } else {
            let bytes = helper.missingParts(for: family).reduce(0) { $0 + $1.bytes }
            Button("Get the \(helper.label) Files · \(ByteFormat.gigabytes(bytes))") { state.downloadHelper(helper, for: family) }
                .help("Download the \(ByteFormat.gigabytes(bytes)) that let \(family.label) models \(helper.ability). They are shared by every \(family.label) model.")
        }
    }
}

/// Wording shared by the lists of image models.
enum ImageModelText {
    static func facts(_ spec: ImageModelSpec, extra: [String] = []) -> String {
        var parts = [spec.family.label]
        if let precision = ImagePrecision.label(spec.precision) { parts.append(precision) }
        if spec.isFewStep { parts.append("few-step") }
        parts.append(spec.family.isSingleFile
            ? ByteFormat.gigabytes(spec.bytes)
            : "\(ByteFormat.gigabytes(spec.bytes)) + \(ByteFormat.gigabytes(spec.family.companionBytes)) shared")
        return (parts + extra).joined(separator: " · ")
    }

    /// "a prompt reader and a pixel decoder", for the parts a family shares.
    static func roles(of parts: [ImageCompanion]) -> String {
        var names: [String] = []
        for part in parts {
            let alike = parts.filter { $0.role.label == part.role.label }.count
            let name = alike > 1 ? "\(Self.count(alike)) \(part.role.label)s" : "a \(part.role.label)"
            if !names.contains(name) { names.append(name) }
        }
        return ListFormatter.localizedString(byJoining: names)
    }

    private static func count(_ number: Int) -> String {
        ["zero", "one", "two", "three", "four"].indices.contains(number) ? ["zero", "one", "two", "three", "four"][number] : "\(number)"
    }

    /// What else a file needs before it can make pictures, and what that adds to the download. `nil` for a file that needs nothing.
    static func partsNote(for variant: ImageVariant) -> String? {
        let family = variant.spec.family
        guard !family.isSingleFile else { return nil }
        let all = family.companions
        let missing = variant.missingParts
        let start = "This file is the part that forms the \(family.product). \(family.label) models share \(all.count == 1 ? "one other file" : "\(count(all.count)) other files") "
            + "(\(ByteFormat.gigabytes(family.companionBytes))): \(roles(of: all))."
        if missing.isEmpty { return start + " Those are already on this Mac, so only this file is downloaded." }
        let total = ByteFormat.gigabytes(variant.bytes + missing.reduce(0) { $0 + $1.bytes })
        return start + (missing.count == all.count
            ? " SpeedRacer downloads them with it, \(total) in all, and other models of the family reuse them."
            : " Some are already on this Mac; with the rest the download is \(total).")
    }

    /// The file format, which tells two files of the same size apart.
    static func format(_ fileName: String) -> String {
        (fileName as NSString).pathExtension.lowercased() == "gguf" ? "GGUF" : "safetensors"
    }

    static func recipe(_ recipe: ImageRecipe, makesVideo: Bool = false) -> String {
        "\(recipe.steps) steps a \(makesVideo ? "clip" : "picture")"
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
                    ImageChoosingGuide()
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { search(immediately: true) }
    }

    private var searchBar: some View {
        @Bindable var state = state
        return VStack(alignment: .leading, spacing: 6) {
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
            PurposeFilter(purpose: $state.imageBrowserPurpose)
                .font(.callout)
        }
        .padding(10)
        .onChange(of: state.imageBrowserPurpose) { search(immediately: true) }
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
            ContentUnavailableView {
                Label("No models found", systemImage: "magnifyingglass")
            } description: {
                Text(emptyMessage)
            } actions: {
                if state.imageBrowserPurpose != nil { Button("Look at Every Kind") { state.imageBrowserPurpose = nil } }
            }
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
        let kind: String
        switch state.imageBrowserPurpose {
        case .drawing: kind = " for making pictures"
        case .changing: kind = " for changing pictures"
        case .filming: kind = " for making clips"
        case nil: kind = ""
        }
        return text.isEmpty
            ? "This hub lists no image models\(kind) that SpeedRacer can run."
            : "No image models\(kind) that SpeedRacer may be able to run match “\(text)”."
    }

    private func search(immediately: Bool) {
        searchTask?.cancel()
        let text = query
        let purpose = state.imageBrowserPurpose
        searchTask = Task {
            if !immediately { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            isSearching = true
            defer { if !Task.isCancelled { isSearching = false } }
            do {
                let found = try await HuggingFaceRepository(config: config).searchImageModels(text, for: purpose)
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
            if let task = model.task { TaskPill(task: task) }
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

/// Beside a list of image models while none is chosen: how to choose one, for someone who has not done it before.
private struct ImageChoosingGuide: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Choosing an image model")
                        .font(.title3.weight(.semibold))
                    Text("Select one in the list to see whether this Mac can run it before you download anything.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                point("paintbrush", "Makes pictures, or changes them",
                      "Most models draw from a prompt. To change a picture and keep the person and scene in it, choose Changes Pictures under the search box.")
                point("bolt", "Quick or detailed",
                      "A model named Turbo, Lightning or Schnell draws in a few steps and is several times quicker. The others take 20 steps or more.")
                point("star", "Then take the starred file",
                      "SpeedRacer stars the file that suits this Mac. If the model needs shared parts, it fetches those too.")
            }
            .padding(24)
            .frame(maxWidth: 460, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct ImageModelDetailView: View {
    @Environment(AppState.self) private var state
    let model: RepoModel
    let config: RepositoryConfig

    @ViewState private var detail: ImageModelDetail?
    @ViewState private var error: String?
    @ViewState private var selectedVariant: ImageVariant.ID?
    /// Whether every file is listed, and not only the one to get.
    @ViewState private var showsAllFiles = false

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
            TaskLine(task: model.task, about: detail?.variants.first.map { $0.spec.family.abilities }, canRun: detail?.variants.isEmpty != true)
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
        let size = (variant.spec.family.makesVideo ? ImageShape.wide : .square).size(for: variant.spec)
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
            if let parts = ImageModelText.partsNote(for: variant) {
                Text(parts).fixedSize(horizontal: false, vertical: true)
            }
            Text(variant.spec.family.makesVideo
                ? "\(variant.spec.family.label) makes clips of \(ClipLength.choices.first ?? 2) to \(ClipLength.choices.last ?? 5) seconds, about \(size.width) × \(size.height) in size. \(recipeNote(variant))"
                : "\(variant.spec.family.label) makes pictures of about \(size.width) × \(size.height). \(recipeNote(variant))")
                .fixedSize(horizontal: false, vertical: true)
            if variant.id == recommendedID, detail.variants.count > 1 {
                Text("Recommended because it keeps the most of the model's detail while sitting comfortably in memory.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            HStack(alignment: .center) {
                Text("How long a \(variant.spec.family.product) takes is shown once one has been made on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                ImageVariantAction(variant: variant, model: detail.model, estimate: estimate)
            }
            if let installed = state.installedImageModel(for: variant, of: detail.model) {
                Divider()
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "puzzlepiece.extension")
                        .foregroundStyle(.secondary)
                    Text("On this Mac. Next, see the add-ons made for \(variant.spec.family.label) models\(variant.spec.family.isSingleFile ? "" : ", and the helper files this one runs with").")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    Button("Add-ons & Helpers…") { state.showAddOns(for: installed) }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private func recipeNote(_ variant: ImageVariant) -> String {
        let recipe = variant.recipe
        if variant.spec.family.makesVideo {
            return variant.spec.isFewStep
                ? "This is a few-step model: it draws a clip in \(recipe.steps) steps instead of the usual 20 or more, which is the difference between a minute or two and a quarter of an hour."
                : "It draws a clip in about \(recipe.steps) steps, each of them twice, so a clip takes many minutes. A few-step version such as FastWan is far quicker."
        }
        return variant.spec.isFewStep
            ? "This is a few-step model: it draws in \(recipe.steps) steps instead of the usual 20 or more, so pictures come several times sooner."
            : "It draws in about \(recipe.steps) steps."
    }

    @ViewBuilder private func variantList(_ detail: ImageModelDetail) -> some View {
        // A model often comes as eight files or more. The one to get is already shown above, so the rest wait to be asked for.
        let canShorten = detail.variants.count > 4 && recommendedID != nil
        if canShorten, !showsAllFiles, selectedVariant == recommendedID {
            VStack(alignment: .leading, spacing: 4) {
                Text("This model is published as \(detail.variants.count) files, more or less compressed. The one above suits this Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Show All \(detail.variants.count) Files") { showsAllFiles = true }
                    .buttonStyle(.link)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Files SpeedRacer can run")
                    .font(.headline)
                Text("Different files are different precisions or editions of the model. Select one to see how it fits.")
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
                if canShorten, selectedVariant == recommendedID {
                    Button("Show Only the Recommended File") { showsAllFiles = false }
                        .buttonStyle(.link)
                        .padding(.top, 2)
                }
            }
        }
    }

    @ViewBuilder private func notes(_ detail: ImageModelDetail) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if detail.unusableFiles > 0 {
                Text("\(detail.unusableFiles) other model file\(detail.unusableFiles == 1 ? "" : "s") not shown: add-ons, parts that go with another file, or kinds SpeedRacer does not run.")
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
    let variant: ImageVariant
    let model: RepoModel
    let estimate: ImageEstimate

    var body: some View {
        if let installed = state.installedImageModel(for: variant, of: model), let step = state.workflows.searchingStep(wanting: installed) {
            UseInWorkflowButton { state.workflows.choose(installed, for: step.id) }
        } else if let installed = state.installedImageModel(for: variant, of: model) {
            Button(state.settings.images.selectedModelPath == installed.id ? (installed.spec.family.makesVideo ? "Make Clips" : "Make Pictures") : "Use") {
                state.images.select(installed)
                state.show(.images)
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
            let extra = variant.missingParts.reduce(0) { $0 + $1.bytes }
            Button("Download") { state.download(variant, of: model) }
                .disabled(!estimate.fits)
                .help(!estimate.fits ? "This file needs more memory than this Mac can give a model"
                      : extra > 0 ? "Download \(ByteFormat.gigabytes(variant.bytes + extra)): the model and the shared parts it needs"
                      : "Download \(ByteFormat.gigabytes(variant.bytes))")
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
