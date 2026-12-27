import Foundation

/// What was typed for a step that asks each time, in place of the words in its setup.
public struct WorkflowAnswer: Codable, Hashable, Sendable {
    public var words: String
    /// The setup at the time. An answer to other words, or for another kind of step, says nothing about what is wanted now.
    private var kind: WorkflowStep.Kind
    private var instruction: String

    public init(_ words: String, to step: WorkflowStep) {
        self.words = words
        (kind, instruction) = (step.kind, step.instruction)
    }

    public func isCurrent(for step: WorkflowStep) -> Bool { step.kind == kind && step.instruction == instruction }
}

/// One time a workflow was run: what it was given, and what each step made of it.
public struct WorkflowRun: Codable, Identifiable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable { case running, finished, failed, stopped }

    public var id: UUID
    public var workflowID: UUID
    public var date: Date
    /// What was typed at the start.
    public var text: String
    /// The picture from the gallery it was started with.
    public var pictureID: UUID?
    /// What was typed for the steps that ask each time, by the step's id. A step that was left with the words of its setup has none.
    public var answers: [String: WorkflowAnswer]
    /// The folders and files that were chosen for the steps that ask for one each time, by the step's id.
    public var places: [String: String]
    public var steps: [WorkflowStepResult]
    public var status: Status

    public init(id: UUID = UUID(), workflowID: UUID, date: Date = Date(), text: String = "", pictureID: UUID? = nil, answers: [String: WorkflowAnswer] = [:],
                places: [String: String] = [:], steps: [WorkflowStepResult] = [], status: Status = .running) {
        self.places = places
        self.id = id
        self.workflowID = workflowID
        self.date = date
        self.text = text
        self.pictureID = pictureID
        self.answers = answers
        self.steps = steps
        self.status = status
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        workflowID = try container.decode(UUID.self, forKey: .workflowID)
        date = try container.decode(Date.self, forKey: .date)
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        pictureID = try container.decodeIfPresent(UUID.self, forKey: .pictureID)
        answers = try container.decodeIfPresent([String: WorkflowAnswer].self, forKey: .answers) ?? [:]
        places = try container.decodeIfPresent([String: String].self, forKey: .places) ?? [:]
        steps = try container.decodeIfPresent([WorkflowStepResult].self, forKey: .steps) ?? []
        status = try container.decodeIfPresent(Status.self, forKey: .status) ?? .stopped
    }

    public func result(of stepID: UUID) -> WorkflowStepResult? { steps.first { $0.id == stepID } }

    /// The time the steps took, when all of them have been done.
    public var seconds: Double? {
        let known = steps.compactMap(\.seconds)
        return known.count == steps.count && !known.isEmpty ? known.reduce(0, +) : nil
    }

    /// The files it made that are kept with it: PDFs, and data files that were put together.
    public var documentNames: [String] { steps.compactMap(\.documentName) }

    /// A line for telling runs apart in a list: what was typed, or the first words a step was given, or else the file or folder
    /// it was run on, or what its first step came to.
    public var caption: String {
        let chosen = steps.lazy.compactMap { places[$0.id.uuidString] }.map { ($0 as NSString).lastPathComponent }
        let words = ([text] + steps.map(\.instruction) + Array(chosen) + steps.compactMap(\.detail)).lazy
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .first { !$0.isEmpty } ?? "Run"
        return words.count > 60 ? String(words.prefix(60)).trimmingCharacters(in: .whitespaces) + "…" : words
    }

    /// Marks a run that was cut off by the app quitting, which can never finish.
    public mutating func markInterrupted() {
        guard status == .running else { return }
        status = .stopped
        for index in steps.indices where steps[index].status == .running {
            steps[index].status = .stopped
            steps[index].problem = "SpeedRacer quit while this was running."
        }
    }
}

/// What one step of a run did.
public struct WorkflowStepResult: Codable, Identifiable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable { case waiting, running, done, failed, stopped }

    /// The id of the step in the workflow.
    public var id: UUID
    public var kind: WorkflowStep.Kind
    /// What the step was called and told when it ran. The workflow may have been changed since.
    public var title: String
    public var instruction: String
    /// Whether the workflow asked for its words when it was run, instead of going by its setup.
    public var wasAsked: Bool
    public var modelName: String?
    public var status: Status
    /// What it wrote, for a step that writes.
    public var text: String?
    /// The picture it made, in the gallery.
    public var pictureID: UUID?
    /// The prompt it gave the image model.
    public var prompt: String?
    /// The file it made, in the run's folder: a PDF, or data files put together.
    public var documentName: String?
    public var pageCount: Int?
    /// The folder it filled with files, wherever that is on this Mac.
    public var folderPath: String?
    /// What it made, in a few words: how many files and rows.
    public var detail: String?
    /// Why it failed or stopped.
    public var problem: String?
    /// Something worth knowing about a result that is there all the same.
    public var note: String?
    public var seconds: Double?

    public init(step: WorkflowStep, status: Status = .waiting) {
        id = step.id
        kind = step.kind
        title = step.title
        instruction = step.instruction
        wasAsked = step.asksEachTime && step.takesWords
        // A model that was chosen for the step and has no part in it any more is not named.
        modelName = step.usesModel ? step.modelName : nil
        self.status = status
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(WorkflowStep.Kind.self, forKey: .kind)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? kind.label
        instruction = try container.decodeIfPresent(String.self, forKey: .instruction) ?? ""
        wasAsked = try container.decodeIfPresent(Bool.self, forKey: .wasAsked) ?? false
        modelName = try container.decodeIfPresent(String.self, forKey: .modelName)
        status = try container.decodeIfPresent(Status.self, forKey: .status) ?? .stopped
        text = try container.decodeIfPresent(String.self, forKey: .text)
        pictureID = try container.decodeIfPresent(UUID.self, forKey: .pictureID)
        prompt = try container.decodeIfPresent(String.self, forKey: .prompt)
        documentName = try container.decodeIfPresent(String.self, forKey: .documentName)
        pageCount = try container.decodeIfPresent(Int.self, forKey: .pageCount)
        folderPath = try container.decodeIfPresent(String.self, forKey: .folderPath)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        problem = try container.decodeIfPresent(String.self, forKey: .problem)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        seconds = try container.decodeIfPresent(Double.self, forKey: .seconds)
    }
}

extension WorkflowRun {
    /// A run that does `stepID` and what follows it over again, keeping what the steps before it made.
    ///
    /// The steps are taken as the workflow has them now, so a change made in its setup takes effect. A step
    /// before that one which has nothing to show is done as well, and so is everything after it: one that is new, that
    /// never finished, or whose picture or PDF has since been deleted, which is what `isStillThere` is asked. So is one
    /// that has changed places, as it was made from something else then.
    /// Returns `nil` when the workflow no longer has the step.
    public func redone(from stepID: UUID, in workflow: Workflow, isStillThere: (WorkflowStepResult) -> Bool = { _ in true }) -> WorkflowRun? {
        guard let chosen = workflow.index(of: stepID) else { return nil }
        var next = WorkflowRun(workflowID: workflow.id, text: text, pictureID: pictureID, answers: answers, places: places)
        var isRedoing = false
        for (index, step) in workflow.steps.enumerated() {
            if index >= chosen { isRedoing = true }
            if !isRedoing, steps.indices.contains(index), steps[index].id == step.id, steps[index].kind == step.kind, steps[index].status == .done, isStillThere(steps[index]) {
                next.steps.append(steps[index])
            } else {
                isRedoing = true
                next.steps.append(WorkflowStepResult(step: step))
            }
        }
        return next
    }
}

/// Keeps the user's workflows, one file each, and their runs, one folder each.
///
/// Each is read by itself. One that cannot be read, because it is damaged or was written by a later
/// version, is left where it is and does not take the others with it.
public enum WorkflowStore {
    public static var folder: URL { AppPaths.root.appendingPathComponent("Workflows", isDirectory: true) }
    public static var runsFolder: URL { folder.appendingPathComponent("Runs", isDirectory: true) }

    private static func file(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }
    public static func folder(ofRun id: UUID) -> URL { runsFolder.appendingPathComponent(id.uuidString, isDirectory: true) }
    private static func file(ofRun id: UUID) -> URL { folder(ofRun: id).appendingPathComponent("run.json") }

    /// Oldest first, which is the order they were made in, and how many more there are that could not be read.
    public static func loadWorkflows() -> (workflows: [Workflow], unreadable: Int) {
        let files = contents(of: folder).filter { $0.pathExtension == "json" }
        let workflows = files.compactMap { JSONFile.load(Workflow.self, from: $0) }.sorted { $0.createdAt < $1.createdAt }
        return (workflows, files.count - workflows.count)
    }

    @discardableResult
    public static func save(_ workflow: Workflow) -> Bool { JSONFile.save(workflow, to: file(workflow.id), ownerOnly: true) }

    public static func delete(_ id: UUID) { try? FileManager.default.removeItem(at: file(id)) }

    /// Newest first. Dates are kept to the second, so of two runs from the same one the later is told by its folder.
    public static func loadRuns() -> [WorkflowRun] {
        contents(of: runsFolder)
            .compactMap { folder in
                guard let run = JSONFile.load(WorkflowRun.self, from: folder.appendingPathComponent("run.json")) else { return nil }
                return (run, (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? run.date)
            }
            .sorted { (one: (run: WorkflowRun, made: Date), other: (run: WorkflowRun, made: Date)) in (one.run.date, one.made) > (other.run.date, other.made) }
            .map(\.run)
    }

    /// Readable only by the user, as runs hold whatever was typed and written.
    @discardableResult
    public static func save(_ run: WorkflowRun) -> Bool { JSONFile.save(run, to: file(ofRun: run.id), ownerOnly: true) }

    public static func documentURL(_ name: String, ofRun id: UUID) -> URL { folder(ofRun: id).appendingPathComponent(name) }

    /// A name for a new PDF of a run, numbered when the run has one of that name already.
    public static func freeDocumentName(_ name: String, ofRun id: UUID) -> String {
        let base = (name as NSString).deletingPathExtension, ending = (name as NSString).pathExtension
        var candidate = name, number = 2
        while FileManager.default.fileExists(atPath: documentURL(candidate, ofRun: id).path) {
            candidate = "\(base) \(number).\(ending)"
            number += 1
        }
        return candidate
    }

    /// Forgets a run. Its PDFs go to `trasher`, since they may be wanted after all, and so does whatever else is in its folder: a PDF
    /// that was given another name in the Finder, or a copy with notes in it. When one cannot be moved, the run is kept.
    public static func delete(_ run: WorkflowRun, trasher: (URL) throws -> URL) throws {
        let folder = folder(ofRun: run.id)
        for item in contents(of: folder) where item.lastPathComponent != file(ofRun: run.id).lastPathComponent { _ = try trasher(item) }
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    private static func contents(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    }
}
