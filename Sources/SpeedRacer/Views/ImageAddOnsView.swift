import SpeedRacerCore
import SwiftUI

/// What the add-ons page has selected: an add-on on this Mac, or a repository of them on a hub.
private enum AddOnSelection: Hashable {
    case installed(String)
    case hub(String)
}

/// The page for one image model: the helper files it needs to run, the add-ons on this Mac that
/// fit it, and a hub search that lists only add-ons made for its family.
struct ImageAddOnsPane: View {
    @Environment(AppState.self) private var state
    let hubs: [RepositoryConfig]

    @ViewState private var hubID: UUID?
    @ViewState private var query = ""
    @ViewState private var results: [RepoModel] = []
    @ViewState private var selection: AddOnSelection?
    @ViewState private var isSearching = false
    @ViewState private var error: String?
    @ViewState private var searchTask: Task<Void, Never>?
    @ViewState private var pendingDelete: ImageAddOn?

    private var hub: RepositoryConfig? { hubs.first { $0.id == hubID } ?? hubs.first }

    var body: some View {
        if let model = state.addOnModel {
            VStack(spacing: 0) {
                header(model)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                Divider()
                HSplitView {
                    VStack(spacing: 0) {
                        searchBar(model)
                        Divider()
                        list(model)
                    }
                    .frame(minWidth: 300, idealWidth: 360, maxWidth: 480, maxHeight: .infinity, alignment: .top)

                    detail(model)
                        .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            // A different family has different add-ons, so the search starts over.
            .task(id: "\(model.spec.family.rawValue)|\(hub?.id.uuidString ?? "")") {
                results = []
                // An add-on on this Mac stays selected, so that showing the model it fits leads to its switch.
                if case .hub = selection { selection = nil }
                search(model, immediately: true)
            }
            .confirmationDialog("Delete \(pendingDelete?.name ?? "this add-on")?",
                                isPresented: .init(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                                presenting: pendingDelete) { addOn in
                Button("Delete", role: .destructive) {
                    if selection == .installed(addOn.path) { selection = nil }
                    state.images.delete(addOn)
                }
            } message: { addOn in
                Text("This frees \(ByteFormat.fileSize(addOn.bytes)) and turns the add-on off for every model that used it. Pictures made with it are kept.")
            }
        } else {
            ContentUnavailableView {
                Label("Choose an Image Model First", systemImage: "puzzlepiece.extension")
            } description: {
                Text("Add-ons and helper files are made for one kind of model. Once a model is installed, this page shows what goes with it.")
            } actions: {
                if let first = hubs.first { Button("Browse \(first.name)") { state.imageBrowserSource = .repository(first.id) } }
            }
        }
    }

    // MARK: Header

    private func header(_ model: InstalledImageModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Goes with")
                    .font(.headline)
                Picker("Model", selection: Binding(get: { model.id }, set: { state.addOnModelPath = $0 })) {
                    ForEach(state.images.installed) { other in
                        Text("\(other.name) — \(other.spec.family.label)").tag(other.id)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .help("The model whose helpers and add-ons are shown")
                Spacer(minLength: 8)
                Button(state.settings.images.selectedModelPath == model.id ? (model.spec.family.makesVideo ? "Make Clips" : "Make Pictures") : "Use This Model") {
                    state.images.select(model)
                    state.show(.images)
                }
                .disabled(!model.isReady)
                .help(model.isReady ? "Make pictures with this model and the add-ons turned on for it" : "This model needs its helper files first")
            }
            ImageHelpersView(model: model)
        }
    }

    // MARK: List

    private func searchBar(_ model: InstalledImageModel) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search add-ons for \(model.spec.family.label)", text: $query)
                .textFieldStyle(.plain)
                .onSubmit { search(model, immediately: true) }
                .onChange(of: query) { search(model, immediately: false) }
            if isSearching { ProgressView().controlSize(.small) }
            if hubs.count > 1 {
                Picker("Hub", selection: Binding(get: { hub?.id }, set: { hubID = $0 })) {
                    ForEach(hubs) { Text($0.name).tag(Optional($0.id)) }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        .padding(7)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        .padding(10)
    }

    private func list(_ model: InstalledImageModel) -> some View {
        let mine = state.images.addOns(for: model)
        let others = state.images.addOns.filter { !$0.fits(model.spec.family) }
        return List(selection: $selection) {
            Section("On This Mac") {
                if mine.isEmpty {
                    Text(model.spec.family.hasAddOns ? "No add-ons for \(model.spec.family.label) yet."
                                                     : "SpeedRacer does not use add-ons with the models that make clips.")
                        .foregroundStyle(.secondary)
                }
                ForEach(mine) { addOn in
                    InstalledAddOnRow(addOn: addOn, isOn: state.images.isOn(addOn, for: model))
                        .tag(AddOnSelection.installed(addOn.path))
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([addOn.url]) }
                            Button("Delete…", role: .destructive) { pendingDelete = addOn }
                        }
                }
            }
            if !others.isEmpty {
                Section("On This Mac, for Other Models") {
                    ForEach(others) { addOn in
                        InstalledAddOnRow(addOn: addOn, isOn: false, note: addOn.familyLabel)
                            .tag(AddOnSelection.installed(addOn.path))
                            .contextMenu {
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([addOn.url]) }
                                Button("Delete…", role: .destructive) { pendingDelete = addOn }
                            }
                    }
                }
            }
            Section(hub.map { "On \($0.name), for \(model.spec.family.label)" } ?? "On a Hub") {
                if let error {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(error, systemImage: "wifi.exclamationmark")
                            .foregroundStyle(.orange)
                            .lineLimit(4)
                        Button("Try Again") { search(model, immediately: true) }
                    }
                } else if hub == nil {
                    Text("Add a Hugging Face–compatible repository in Models to find add-ons.")
                        .foregroundStyle(.secondary)
                } else if results.isEmpty, !isSearching {
                    Text(!model.spec.family.hasAddOns ? "There are none to look for."
                        : query.trimmingCharacters(in: .whitespaces).isEmpty
                        ? "This hub lists no add-ons for \(model.spec.family.label)."
                        : "No add-ons for \(model.spec.family.label) match “\(query.trimmingCharacters(in: .whitespaces))”.")
                        .foregroundStyle(.secondary)
                }
                ForEach(results) { repo in
                    AddOnRepoRow(model: repo)
                        .tag(AddOnSelection.hub(repo.id))
                }
            }
        }
        .listStyle(.inset)
    }

    @ViewBuilder private func detail(_ model: InstalledImageModel) -> some View {
        switch selection {
        case .installed(let path):
            if let addOn = state.images.addOns.first(where: { $0.path == path }) {
                InstalledAddOnDetail(addOn: addOn, model: model) { pendingDelete = addOn }
                    .id(addOn.path + model.id)
            } else {
                placeholder(model)
            }
        case .hub(let id):
            if let repo = results.first(where: { $0.id == id }), let hub {
                AddOnRepoDetailView(repo: repo, config: hub, model: model)
                    .id(repo.id + model.id)
            } else {
                placeholder(model)
            }
        case nil:
            placeholder(model)
        }
    }

    @ViewBuilder
    private func placeholder(_ model: InstalledImageModel) -> some View {
        if !model.spec.family.hasAddOns {
            ContentUnavailableView("No add-ons for this model", systemImage: "puzzlepiece.extension",
                                   description: Text("An add-on changes how a model draws: a style, a subject, a look. SpeedRacer uses them with models that make pictures, and not with \(model.spec.family.label), which makes clips."))
        } else {
            addOnPlaceholder(model)
        }
    }

    private func addOnPlaceholder(_ model: InstalledImageModel) -> some View {
        ContentUnavailableView("Select an add-on", systemImage: "puzzlepiece.extension",
                               description: Text("An add-on changes how a model draws: a style, a subject, a look. Each is made for one kind of model, so only those for \(model.spec.family.label) are listed."))
    }

    private func search(_ model: InstalledImageModel, immediately: Bool) {
        searchTask?.cancel()
        guard let hub else { return }
        let text = query
        let family = model.spec.family
        searchTask = Task {
            if !immediately { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            isSearching = true
            defer { if !Task.isCancelled { isSearching = false } }
            do {
                let found = try await HuggingFaceRepository(config: hub).searchAddOns(text, for: family)
                guard !Task.isCancelled else { return }
                results = found
                error = nil
                if case .hub(let id) = selection, !found.contains(where: { $0.id == id }) { selection = nil }
            } catch {
                guard !Task.isCancelled else { return }
                results = []
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - Helpers

/// The files a model needs beside its own, and whether each is here.
struct ImageHelpersView: View {
    @Environment(AppState.self) private var state
    let model: InstalledImageModel

    var body: some View {
        let parts = model.spec.family.companions
        VStack(alignment: .leading, spacing: 6) {
            Text("Helpers")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            if parts.isEmpty {
                Label("None needed. A \(model.spec.family.label) model is one file with its prompt reader and pixel decoder inside.",
                      systemImage: "checkmark.circle.fill")
                    .symbolRenderingMode(.multicolor)
                    .lineLimit(2)
            } else {
                ForEach(parts) { part in
                    let missing = model.missingParts.contains { $0.id == part.id }
                    HStack(spacing: 8) {
                        Image(systemName: missing ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(missing ? Color.orange : Color.green)
                            .frame(width: 18)
                        Text(Self.title(part.role))
                            .frame(width: 104, alignment: .leading)
                        Text("\(part.fileName) · \(ByteFormat.gigabytes(part.bytes))")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(missing ? "Not on this Mac" : "On this Mac")
                            .font(.callout)
                            .foregroundStyle(missing ? Color.orange : Color.secondary)
                    }
                }
                HStack(alignment: .center, spacing: 8) {
                    Text(model.isReady
                        ? "Every \(model.spec.family.label) model uses these same files, so they are kept once and removed with the last model that needs them."
                        : "\(model.name) cannot make pictures until these are here. Other \(model.spec.family.label) models reuse them.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    if !model.isReady { ImagePartsAction(model: model) }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    static func title(_ role: ImagePartRole) -> String {
        role.label.prefix(1).uppercased() + role.label.dropFirst()
    }
}

// MARK: - Rows

private struct InstalledAddOnRow: View {
    let addOn: ImageAddOn
    let isOn: Bool
    /// Shown in place of where the add-on came from, for one that does not fit the chosen model.
    var note: String?

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(addOn.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(ByteFormat.fileSize(addOn.bytes)) · \(note ?? addOn.source)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if isOn {
                Text("On")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.18), in: Capsule())
                    .fixedSize()
                    .help("Applied to the pictures this model makes")
            }
        }
        .padding(.vertical, 3)
    }
}

private struct AddOnRepoRow: View {
    let model: RepoModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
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
        if let downloads = model.downloads { parts.append("\(Format.count(downloads)) downloads") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - An add-on on this Mac

/// Turning an add-on on for a model, setting how strongly it is applied, and removing it.
struct InstalledAddOnDetail: View {
    @Environment(AppState.self) private var state
    let addOn: ImageAddOn
    let model: InstalledImageModel
    let delete: () -> Void

    var body: some View {
        let isOn = state.images.isOn(addOn, for: model)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(addOn.name)
                            .font(.title2.weight(.semibold))
                            .textSelection(.enabled)
                        Spacer()
                        if let page = addOn.page {
                            Link(destination: page) { Label("Its page", systemImage: "arrow.up.right.square") }
                                .font(.callout)
                        }
                    }
                    Text("\(addOn.familyLabel) · \(ByteFormat.fileSize(addOn.bytes)) · \(addOn.source)")
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 10) {
                    if addOn.fits(model.spec.family) {
                        AddOnSwitch(addOn: addOn, model: model, title: "Use with \(model.name)")
                        Text(isOn
                            ? "Every picture \(model.name) makes is drawn with this add-on until you turn it off."
                            : "Turn it on to have \(model.name) draw with it. Other models are not affected.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        AddOnAdvice(addOn: addOn)
                    } else {
                        elsewhere
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))

                HStack(spacing: 8) {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([addOn.url]) }
                    Button("Delete…", role: .destructive, action: delete)
                    Spacer()
                }
                Text("An add-on costs about its own size in memory while it is on, and makes each picture a little slower.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension InstalledAddOnDetail {
    /// For an add-on that was made for a different kind of model than the one the page is showing.
    @ViewBuilder fileprivate var elsewhere: some View {
        let homes = state.images.installed.filter { addOn.fits($0.spec.family) }
        Label("This add-on does not work with \(model.name), which is a \(model.spec.family.label) model.", systemImage: "puzzlepiece.extension")
            .fixedSize(horizontal: false, vertical: true)
        if let family = addOn.family {
            if homes.isEmpty {
                Text("It was made for \(family.label) models, and none is on this Mac. It can stay for when one is, or be deleted to free \(ByteFormat.fileSize(addOn.bytes)).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("It was made for \(family.label) models. Show one of those to turn it on:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(homes.prefix(3)) { home in
                        Button(home.name) { state.addOnModelPath = home.id }
                            .lineLimit(1)
                            .help("Show the helpers and add-ons for \(home.name)")
                    }
                }
            }
        } else {
            Text("It was made for \(addOn.otherFamily ?? "another kind of model"), which SpeedRacer does not run. Deleting it frees \(ByteFormat.fileSize(addOn.bytes)).")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The switch and strength slider for one add-on with one model.
struct AddOnSwitch: View {
    @Environment(AppState.self) private var state
    let addOn: ImageAddOn
    let model: InstalledImageModel
    let title: String

    var body: some View {
        let center = state.images
        let isOn = center.isOn(addOn, for: model)
        VStack(alignment: .leading, spacing: 4) {
            Toggle(title, isOn: Binding(get: { isOn }, set: { center.setOn($0, addOn, for: model) }))
                .lineLimit(1)
                .truncationMode(.middle)
            if isOn {
                HStack(spacing: 8) {
                    Text("Strength")
                        .foregroundStyle(.secondary)
                    Slider(value: Binding(get: { center.strength(of: addOn, for: model) }, set: { center.setStrength($0, of: addOn, for: model) }),
                           in: ImageAddOnUse.strengthRange, step: 0.05)
                    Text(String(format: "%.2f", center.strength(of: addOn, for: model)))
                        .monospacedDigit()
                        .frame(width: 36, alignment: .trailing)
                }
                .font(.callout)
                .help("How strongly the add-on is applied. 1 is as its maker intended; lower blends it with the model's own look.")
            }
        }
    }
}

/// What an add-on's maker says about using it: the words that bring it out, and a caution for the kind that changes how a model runs.
struct AddOnAdvice: View {
    @Environment(AppState.self) private var state
    let addOn: ImageAddOn

    var body: some View {
        if !addOn.triggerWords.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Its maker says to put \(addOn.triggerWords.count == 1 ? "this" : "these") in the prompt:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(addOn.triggerWords.prefix(4), id: \.self) { word in
                        Button {
                            state.images.addToDraft(word)
                        } label: {
                            Label(word, systemImage: state.images.draftContains(word) ? "checkmark" : "plus")
                                .lineLimit(1)
                        }
                        .controlSize(.small)
                        .disabled(state.images.draftContains(word))
                        .help(state.images.draftContains(word) ? "Already in the prompt" : "Add “\(word)” to the prompt in Images")
                    }
                }
            }
        }
        if ImageAddOnText.changesSteps(addOn) {
            Label("This add-on is made to cut the number of steps a model needs. With it on, set Steps and Guidance under Options to what its page says, or pictures will come out wrong.",
                  systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

enum ImageAddOnText {
    /// Add-ons that make a model finish in fewer steps say so in their names, and need settings to match.
    static func changesSteps(_ addOn: ImageAddOn) -> Bool {
        changesSteps(name: addOn.name + " " + addOn.source)
    }

    static func changesSteps(name: String) -> Bool {
        let lowered = name.lowercased()
        return ["lcm", "hyper-sd", "hyper-flux", "hyper_sd", "lightning", "tcd", "dmd", "turbo-alpha", "turbo_alpha", "steps-lora", "step-lora", "steps_lora", "step_lora"]
            .contains { lowered.contains($0) }
    }

    /// "pixel-art-xl, and Ghibsky at 0.6", for the list of what a picture was drawn with.
    static func list(_ uses: [ImageAddOnUse]) -> String {
        ListFormatter.localizedString(byJoining: uses.map(\.label))
    }
}

// MARK: - A repository of add-ons on a hub

struct AddOnRepoDetailView: View {
    @Environment(AppState.self) private var state
    let repo: RepoModel
    let config: RepositoryConfig
    let model: InstalledImageModel

    @ViewState private var detail: AddOnDetail?
    @ViewState private var error: String?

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
                        Text(detail.note ?? "Nothing here is an add-on SpeedRacer can use with \(model.spec.family.label) models. The files are for another kind of model, are not add-ons, or are laid out in a way the image engine does not read.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        advice(detail)
                        files(detail)
                    }
                    notes(detail)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading what each file was made for…").foregroundStyle(.secondary)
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
            detail = try await HuggingFaceRepository(config: config).addOnDetail(of: repo, for: model.spec.family)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(repo.name)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                Spacer()
                if let url = repo.webURL {
                    Link(destination: url) { Label("Its page", systemImage: "arrow.up.right.square") }
                        .font(.callout)
                }
            }
            Text(headerFacts)
                .foregroundStyle(.secondary)
        }
    }

    private var headerFacts: String {
        var parts: [String] = []
        if let author = repo.author { parts.append("by \(author)") }
        parts.append("add-on for \(model.spec.family.label)")
        if let downloads = repo.downloads { parts.append("\(Format.count(downloads)) downloads") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func advice(_ detail: AddOnDetail) -> some View {
        let speedy = detail.variants.contains { ImageAddOnText.changesSteps(name: $0.label + " " + repo.id) }
        if !detail.triggerWords.isEmpty || speedy {
            VStack(alignment: .leading, spacing: 6) {
                if !detail.triggerWords.isEmpty {
                    Text("Its maker says to put \(ListFormatter.localizedString(byJoining: detail.triggerWords.prefix(4).map { "“\($0)”" })) in the prompt to bring it out. SpeedRacer keeps a note of that with the download.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                if speedy {
                    Text("This kind of add-on cuts the number of steps a model needs, and wants Steps and Guidance set to match under Options. Its page says to what.")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func files(_ detail: AddOnDetail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(detail.variants.count == 1 ? "The add-on" : "Add-ons for \(model.spec.family.label) in this repository")
                .font(.headline)
            VStack(spacing: 0) {
                ForEach(detail.variants) { variant in
                    AddOnVariantRow(variant: variant, repo: repo, detail: detail, model: model)
                    if variant.id != detail.variants.last?.id { Divider() }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            Text("A download is turned on for \(model.name) straight away. You can turn it off, or set how strongly it is applied, here or in Images.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func notes(_ detail: AddOnDetail) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if detail.otherFiles > 0 {
                Text("\(detail.otherFiles) other file\(detail.otherFiles == 1 ? "" : "s") not shown: made for another kind of model, or not add-ons.")
            }
            if detail.uncheckedFiles > 0 {
                Text("This repository has \(detail.uncheckedFiles) more file\(detail.uncheckedFiles == 1 ? "" : "s") than SpeedRacer reads in one go. See its page for the rest.")
            }
            Text("Check the page for the add-on's license and what it may be used for.")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct AddOnVariantRow: View {
    @Environment(AppState.self) private var state
    let variant: AddOnVariant
    let repo: RepoModel
    let detail: AddOnDetail
    let model: InstalledImageModel

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(variant.label)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(facts)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            action
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var facts: String {
        let family = variant.contents.family != nil
            ? "made for \(model.spec.family.label)"
            : "its page says \(model.spec.family.label); the file does not say"
        return "\(ByteFormat.fileSize(variant.bytes)) · \(family)"
    }

    @ViewBuilder private var action: some View {
        if let installed = state.installedAddOn(for: variant) {
            let isOn = state.images.isOn(installed, for: model)
            HStack(spacing: 8) {
                Label("On this Mac", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .labelStyle(.titleAndIcon)
                Button(isOn ? "Turn Off" : "Turn On") { state.images.setOn(!isOn, installed, for: model) }
                    .help(isOn ? "Stop using it with \(model.name)" : "Use it with \(model.name)")
            }
        } else if let download = state.downloads[variant.id] {
            switch download.status {
            case .downloading:
                HStack(spacing: 6) {
                    ProgressView(value: download.fraction)
                        .frame(width: 90)
                    Text("\(Int(download.fraction * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button {
                        state.cancelDownload(variant.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Cancel download")
                }
            case .failed(let message):
                VStack(alignment: .trailing, spacing: 2) {
                    Button("Retry") { start() }
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .frame(maxWidth: 220, alignment: .trailing)
                        .help(message)
                }
            }
        } else {
            Button("Download") { start() }
                .help("Download \(ByteFormat.fileSize(variant.bytes)) and turn it on for \(model.name)")
        }
    }

    private func start() {
        state.download(variant, of: repo, detail: detail, for: model)
    }
}

// MARK: - In Images

/// The add-ons behind the Add-ons button under the prompt: the ones that fit the chosen model, each with its switch.
struct ImageAddOnsPopover: View {
    @Environment(AppState.self) private var state
    let model: InstalledImageModel

    var body: some View {
        let fitting = state.images.addOns(for: model)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Add-ons for \(model.name)")
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("An add-on changes how the model draws: a style, a subject, a look.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if fitting.isEmpty {
                Text("None on this Mac yet. Add-ons are made for one kind of model, and this one takes those made for \(model.spec.family.label).")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(fitting) { addOn in
                            VStack(alignment: .leading, spacing: 6) {
                                AddOnSwitch(addOn: addOn, model: model, title: addOn.name)
                                if state.images.isOn(addOn, for: model) { AddOnAdvice(addOn: addOn) }
                            }
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
            Divider()
            HStack {
                Button(fitting.isEmpty ? "Find Add-ons for This Model…" : "Find More…") {
                    state.showAddOns(for: model)
                    state.show(.imageModels)
                }
                .help("See the add-ons on a hub that were made for \(model.spec.family.label) models")
                Spacer()
            }
        }
        .padding(16)
        .frame(width: 380)
    }
}

/// The add-ons on this Mac, as one line of an Installed list.
struct AddOnsSummaryRow: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let addOns = state.images.addOns
        if !addOns.isEmpty {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Add-ons").font(.headline)
                    Text("\(addOns.count) \(addOns.count == 1 ? "file" : "files") · \(ByteFormat.fileSize(addOns.reduce(0) { $0 + $1.bytes }))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("Styles and looks for particular kinds of model. See and remove them under Add-ons & Helpers.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Button("Manage…") {
                    state.showAddOns(for: nil)
                    state.show(.imageModels)
                }
                .help("See the add-ons for each model, turn them on and off, and delete them")
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([AppPaths.imageAddOns])
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Show the add-ons folder in Finder")
            }
            .padding(.vertical, 4)
        }
    }
}
