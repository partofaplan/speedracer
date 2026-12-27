import AppKit
import SpeedRacerCore
import SwiftUI
import UniformTypeIdentifiers

/// Asks for the folder or file that a step of a workflow works with.
enum WorkflowPlaceChooser {
    /// The path that was chosen, or `nil` when none was. Test data is not let into a folder where it would do harm.
    @MainActor
    static func choose(for kind: WorkflowStep.Kind, startingAt path: String = "") -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        switch kind {
        case .makeTestData:
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.message = "Choose the folder the test data goes in. A new, empty one is best."
        case .summarizePDF:
            panel.canChooseFiles = true
            panel.allowedContentTypes = [.pdf]
            panel.message = "Choose a PDF, or a folder to have every PDF in it summarized."
        default:
            panel.canChooseFiles = false
            panel.message = "Choose the folder whose data files are put together."
        }
        panel.prompt = "Choose"
        if !path.isBlank { panel.directoryURL = WorkflowCenter.url(path).deletingLastPathComponent() }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        if kind == .makeTestData, let problem = TestDataFiles.problem(with: url) {
            let alert = NSAlert()
            alert.messageText = "Test data cannot go in that folder"
            alert.informativeText = problem
            alert.runModal()
            return nil
        }
        return url.path
    }
}

/// A folder or file that was chosen, with the button that chooses another.
struct PlaceRow: View {
    let kind: WorkflowStep.Kind
    let path: String
    let choose: (String) -> Void

    var body: some View {
        HStack(spacing: 10) {
            if path.isBlank {
                Text("None chosen yet")
                    .foregroundStyle(.secondary)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: WorkflowCenter.url(path).path))
                    .resizable()
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
                Text(WorkflowCenter.short(WorkflowCenter.url(path).path))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(WorkflowCenter.url(path).path)
            }
            Spacer(minLength: 8)
            Button(path.isBlank ? "Choose…" : "Choose Another…") {
                if let chosen = WorkflowPlaceChooser.choose(for: kind, startingAt: path) { choose(chosen) }
            }
        }
    }
}

// MARK: - Setup

/// Where a step's folder or file comes from: an earlier step, the setup, or whoever runs the workflow.
struct StepFilesSection: View {
    private enum Choice: Hashable {
        case chosen, asked
        case step(UUID)
    }

    @Environment(AppState.self) private var state
    let workflow: Workflow
    let index: Int

    private var step: WorkflowStep { workflow.steps[index] }

    var body: some View {
        let step = step
        let earlier = workflow.fileSources(for: step.kind, before: index).reversed()
        Section {
            Picker(pickerTitle, selection: Binding(get: { choice(of: step) }, set: set)) {
                ForEach(Array(earlier), id: \.self) { id in
                    if let place = workflow.index(of: id) {
                        Text("\(step.kind == .summarizePDF ? "The PDF" : "The files") from step \(place + 1), \(workflow.steps[place].title)").tag(Choice.step(id))
                    }
                }
                Text(step.kind == .summarizePDF ? "One chosen here" : "A folder chosen here").tag(Choice.chosen)
                Text(step.kind == .summarizePDF ? "One chosen each time it is run" : "A folder chosen each time it is run").tag(Choice.asked)
            }
            if step.files.origin == .chosen {
                PlaceRow(kind: step.kind, path: step.files.path) { path in
                    state.workflows.updateStep(step.id) { $0.files.path = path }
                }
            }
        } header: {
            Text(title)
        } footer: {
            Text(note)
                .foregroundStyle(.secondary)
        }
    }

    private func choice(of step: WorkflowStep) -> Choice {
        switch step.files.origin {
        case .chosen: return .chosen
        case .asked: return .asked
        case .step: return step.files.stepID.map(Choice.step) ?? .chosen
        }
    }

    private func set(_ choice: Choice) {
        state.workflows.updateStep(step.id) { step in
            switch choice {
            case .chosen: (step.files.origin, step.files.stepID) = (.chosen, nil)
            case .asked: (step.files.origin, step.files.stepID) = (.asked, nil)
            case .step(let id): (step.files.origin, step.files.stepID) = (.step, id)
            }
        }
    }

    private var title: String {
        switch step.kind {
        case .makeTestData: return "Where the files go"
        case .summarizePDF: return "Which PDF"
        default: return "Which files"
        }
    }

    private var pickerTitle: String {
        switch step.kind {
        case .makeTestData: return "Into"
        case .summarizePDF: return "It reads"
        default: return "It reads"
        }
    }

    private var note: String {
        switch step.kind {
        case .makeTestData:
            return "The folder is made when it is not there. Files that are in it already stay as they are: the new ones are numbered on from the last."
        case .summarizePDF:
            return "With a folder, every PDF in it is summarized, one after another. Pages that are pictures of text, as from a scanner, cannot be read."
        default:
            return "The folder's data files are read in the order of their names. One that cannot be read is left out, and the run says which."
        }
    }
}

/// How many files of test data are made, and what is in them.
struct TestDataSection: View {
    @Environment(AppState.self) private var state
    let step: WorkflowStep

    private func change(_ edit: @escaping (inout TestDataOptions) -> Void) {
        state.workflows.updateStep(step.id) { edit(&$0.data) }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<TestDataOptions, Value>) -> Binding<Value> {
        Binding(get: { step.data[keyPath: keyPath] }, set: { value in change { $0[keyPath: keyPath] = value } })
    }

    var body: some View {
        let data = step.data
        Section {
            TextField("How many files", value: binding(\.fileCount), format: .number)
            LabeledContent("Rows in each") {
                HStack(spacing: 8) {
                    TextField("Fewest rows", value: binding(\.minRows), format: .number)
                        .labelsHidden()
                        .frame(width: 90)
                    Text("to")
                        .foregroundStyle(.secondary)
                    TextField("Most rows", value: binding(\.maxRows), format: .number)
                        .labelsHidden()
                        .frame(width: 90)
                }
                .multilineTextAlignment(.trailing)
            }
            Picker("Kind of file", selection: binding(\.format)) {
                ForEach(DataFormat.allCases) { Text($0.label).tag($0) }
            }
            TextField("Named", text: binding(\.baseName), prompt: Text("data"))
        } header: {
            Text("The files")
        } footer: {
            Text(summary(data))
                .foregroundStyle(.secondary)
        }
        Section {
            ForEach(Array(data.columns.enumerated()), id: \.element.id) { index, column in
                ColumnRow(column: column, index: index, count: data.columns.count, options: data, change: change)
            }
            Menu {
                ForEach(DataColumn.Kind.Group.allCases) { group in
                    Section(group.rawValue) {
                        ForEach(group.kinds) { kind in
                            Button(kind.label) { change { $0.columns.append(DataColumn(name: $0.freeName(for: kind), kind: kind)) } }
                        }
                    }
                }
            } label: {
                Label("Add a Column", systemImage: "plus")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        } header: {
            Text("Columns")
        } footer: {
            Text("The values of a row go together: an email address is made of the names beside it, and a city, its state and its ZIP code are one place. "
                + "Email addresses and phone numbers are of the kinds set aside for examples, so none of them is anybody's.")
                .foregroundStyle(.secondary)
        }
        if !data.columns.isEmpty {
            Section("How a file will begin") {
                ScrollView(.horizontal) {
                    Text(TestDataMaker.sample(data).trimmingCharacters(in: .newlines))
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .fixedSize()
                        .padding(.vertical, 2)
                }
            }
        }
    }

    private func summary(_ data: TestDataOptions) -> String {
        let files = data.files, rows = data.rows
        let names = files == 1 ? TestDataMaker.fileName(1, of: 1, options: data)
            : "\(TestDataMaker.fileName(1, of: files, options: data)) to \(TestDataMaker.fileName(files, of: files, options: data))"
        let each = rows.lowerBound == rows.upperBound ? "\(rows.lowerBound.formatted()) rows" : "between \(rows.lowerBound.formatted()) and \(rows.upperBound.formatted()) rows, drawn by chance"
        var text = "\(names), \(files == 1 ? "with" : "each with") \(each)."
        if data.fileCount != files { text += " \(TestDataOptions.fileRange.upperBound.formatted()) files is the most at a time." }
        if data.minRows > data.maxRows { text += " The two numbers of rows are taken the other way round." }
        return text
    }
}

/// One column of test data: its name, what it holds, and what that kind of value needs to be told.
private struct ColumnRow: View {
    let column: DataColumn
    let index: Int
    let count: Int
    let options: TestDataOptions
    let change: (@escaping (inout TestDataOptions) -> Void) -> Void

    private func edit(_ edit: @escaping (inout DataColumn) -> Void) {
        let id = column.id
        change { data in
            if let place = data.columns.firstIndex(where: { $0.id == id }) { edit(&data.columns[place]) }
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<DataColumn, Value>) -> Binding<Value> {
        Binding(get: { column[keyPath: keyPath] }, set: { value in edit { $0[keyPath: keyPath] = value } })
    }

    /// Changes what the column holds. A name that was only the last kind's own follows.
    private func setKind(_ kind: DataColumn.Kind) {
        let old = column.kind.usualName, name = column.name
        let wasUsual = name.isBlank || name == old || (name.hasPrefix(old + "_") && Int(name.dropFirst(old.count + 1)) != nil)
        let fresh = options.freeName(for: kind, besides: column.id)
        edit { column in
            column.kind = kind
            if wasUsual { column.name = fresh }
            // Words that were a list are no pattern.
            column.words = ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Name of column \(index + 1)", text: binding(\.name), prompt: Text(column.kind.usualName))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 110, maxWidth: 200)
                Picker("What column \(index + 1) holds", selection: Binding(get: { column.kind }, set: setKind)) {
                    ForEach(DataColumn.Kind.Group.allCases) { group in
                        Section(group.rawValue) {
                            ForEach(group.kinds) { Text($0.label).tag($0) }
                        }
                    }
                }
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 4)
                Button {
                    change { $0.columns.swapAt(index, index - 1) }
                } label: {
                    Image(systemName: "arrow.up")
                }
                .disabled(index == 0)
                .help("Move this column earlier")
                .accessibilityLabel("Move \(column.name) earlier")
                Button {
                    change { $0.columns.swapAt(index, index + 1) }
                } label: {
                    Image(systemName: "arrow.down")
                }
                .disabled(index == count - 1)
                .help("Move this column later")
                .accessibilityLabel("Move \(column.name) later")
                Button {
                    let id = column.id
                    change { $0.columns.removeAll { $0.id == id } }
                } label: {
                    Image(systemName: "trash")
                }
                .help("Remove this column")
                .accessibilityLabel("Remove \(column.name)")
            }
            .buttonStyle(.borderless)
            details
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var details: some View {
        switch column.kind {
        case .integer, .decimal:
            HStack(spacing: 8) {
                Text("From")
                TextField("Least", value: binding(\.low), format: .number.grouping(.never))
                    .labelsHidden()
                    .frame(width: 90)
                Text("to")
                TextField("Most", value: binding(\.high), format: .number.grouping(.never))
                    .labelsHidden()
                    .frame(width: 90)
                if column.kind == .decimal {
                    Text("\(column.places) after the point")
                        .padding(.leading, 8)
                    Stepper("Digits after the point", value: binding(\.places), in: DataColumn.placesRange)
                        .labelsHidden()
                }
            }
            .textFieldStyle(.roundedBorder)
            .foregroundStyle(.secondary)
        case .date, .dateTime:
            HStack(spacing: 8) {
                Text("From")
                DatePicker("Earliest", selection: binding(\.earliest), displayedComponents: .date)
                Text("to")
                DatePicker("Latest", selection: binding(\.latest), displayedComponents: .date)
            }
            .labelsHidden()
            .foregroundStyle(.secondary)
        case .oneOf, .pattern, .written:
            if let hint = column.kind.wordsHint {
                TextField(hint.title, text: binding(\.words), prompt: Text("For example: \(hint.example)"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        default:
            EmptyView()
        }
    }

    private var explanation: String {
        switch column.kind {
        case .oneOf: return "The values, with commas between them. Each row gets one of them by chance."
        case .pattern: return "# becomes a digit, ? a capital letter, and * either one. Everything else stands as it is."
        default: return "The step's text model thinks up \(WorkflowCenter.madeUpValues) values of this kind each time the workflow is run, and each row gets one of them by chance."
        }
    }
}

/// Which files are read, and what is made of them.
struct CombineSection: View {
    @Environment(AppState.self) private var state
    let step: WorkflowStep

    private func binding<Value>(_ keyPath: WritableKeyPath<CombineOptions, Value>) -> Binding<Value> {
        let id = step.id
        return Binding(get: { step.combine[keyPath: keyPath] }, set: { value in state.workflows.updateStep(id) { $0.combine[keyPath: keyPath] = value } })
    }

    /// Whether a kind of file is read. The last one cannot be turned off, since then nothing would be.
    private func reads(_ format: DataFormat) -> Binding<Bool> {
        let id = step.id
        return Binding(get: { step.combine.reads.contains(format) }, set: { isOn in
            state.workflows.updateStep(id) { step in
                var chosen = Set(step.combine.reads)
                if isOn { chosen.insert(format) } else if chosen.count > 1 { chosen.remove(format) }
                step.combine.formats = chosen.count == DataFormat.allCases.count ? [] : DataFormat.allCases.filter(chosen.contains)
            }
        })
    }

    var body: some View {
        let options = step.combine
        Section {
            LabeledContent("Kinds of file") {
                HStack(spacing: 14) {
                    ForEach(DataFormat.allCases) { format in
                        Toggle(format.shortLabel, isOn: reads(format))
                            .toggleStyle(.checkbox)
                    }
                }
            }
            Toggle("Read the folders inside it too", isOn: binding(\.includesSubfolders))
        } header: {
            Text("What is read")
        } footer: {
            Text("A .csv file may separate its values with commas, semicolons or tabs. A .txt file with tabs in its first line is read as a table, and any other line by line. "
                + ".yml files count as YAML, and .tsv files as text.")
                .foregroundStyle(.secondary)
        }
        Section {
            Picker("Kind of file", selection: binding(\.output)) {
                ForEach(DataFormat.allCases) { Text($0.label).tag($0) }
            }
            TextField("Named", text: binding(\.name), prompt: Text("combined"))
            Toggle("Add a column that says which file each row is from", isOn: binding(\.namesSource))
            LabeledContent("Also put a copy in") {
                HStack(spacing: 10) {
                    if options.copyFolder.isBlank {
                        Text("Nowhere")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(WorkflowCenter.short(WorkflowCenter.url(options.copyFolder).path))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("None") { binding(\.copyFolder).wrappedValue = "" }
                    }
                    Button("Choose…") {
                        if let path = WorkflowPlaceChooser.choose(for: .combineFiles, startingAt: options.copyFolder) { binding(\.copyFolder).wrappedValue = path }
                    }
                }
            }
        } header: {
            Text("The file that is made")
        } footer: {
            Text("\(options.fileName) is kept with the run, where you can open it, save it elsewhere or show it in the Finder. "
                + "Files that do not have the same columns are put together all the same: a row has nothing under a column that its file did not have. "
                + "A copy never takes another file's place: when the name is taken, it is numbered.")
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Running

/// The folder or file for a step that asks for one each time the workflow is run.
struct RunPlaceField: View {
    let step: WorkflowStep
    @Binding var path: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(step.kind == .summarizePDF ? "PDF" : "Folder") for “\(step.title)”")
                .font(.headline)
            PlaceRow(kind: step.kind, path: path) { path = $0 }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
        }
    }
}

// MARK: - What was made

/// The folder a step filled with files.
struct MadeFolder: View {
    let path: String
    let detail: String?
    @ViewState private var isGone = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "folder")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
                .frame(width: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(WorkflowCenter.short(path))
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(isGone ? "The folder is no longer there. Redo from Here fills it again." : detail ?? "")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                    .controlSize(.small)
                    .disabled(isGone)
            }
        }
        .task(id: path) { isGone = !FileManager.default.fileExists(atPath: path) }
    }
}

/// A data file a step made, with how it begins.
struct MadeFile: View {
    @Environment(AppState.self) private var state
    let url: URL
    let detail: String?
    @ViewState private var beginning: String?
    @ViewState private var isGone = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "tablecells")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
                    .frame(width: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(url.lastPathComponent)
                        .font(.body.weight(.medium))
                        .lineLimit(2)
                    Text(isGone ? "The file is no longer there. Redo from Here makes it again." : [detail, size].compactMap { $0 }.joined(separator: " · "))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("Open") { NSWorkspace.shared.open(url) }
                        Button("Save As…", action: save)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    .controlSize(.small)
                    .disabled(isGone)
                }
            }
            if let beginning {
                ScrollView(.horizontal) {
                    Text(beginning)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .fixedSize()
                        .padding(10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .task(id: url) {
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                (isGone, beginning) = (true, nil)
                return
            }
            defer { try? handle.close() }
            isGone = false
            // The first few lines are enough to see that it is what was wanted.
            let text = String(decoding: (try? handle.read(upToCount: 4000)) ?? Data(), as: UTF8.self)
            let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(9)
            beginning = lines.isEmpty ? nil : lines.map { $0.count > 200 ? $0.prefix(200) + "…" : String($0) }.joined(separator: "\n").trimmingCharacters(in: .newlines)
        }
    }

    private var size: String? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber).map { ByteFormat.fileSize($0.int64Value) }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            state.presentError("Could not save the file", error.localizedDescription)
        }
    }
}
