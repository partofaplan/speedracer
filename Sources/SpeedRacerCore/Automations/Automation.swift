import Foundation

/// A folder an automation may work in.
public struct FolderGrant: Codable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var path: String
    /// False means the automation may look but not touch.
    public var canChange: Bool

    public init(path: String, canChange: Bool) {
        self.path = path
        self.canChange = canChange
    }

    public var url: URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    public var displayPath: String { (url.path as NSString).abbreviatingWithTildeInPath }
}

/// What sets an automation off.
public enum AutomationTrigger: Codable, Hashable, Sendable {
    /// Only when the user runs it.
    case manual
    /// A file is placed directly in a folder.
    case newFile(folderPath: String)
    case every(minutes: Int)
    case daily(hour: Int, minute: Int)

    public var watchedFolder: URL? {
        if case .newFile(let path) = self, !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        return nil
    }

    public var isScheduled: Bool {
        switch self {
        case .every, .daily: return true
        case .manual, .newFile: return false
        }
    }

    /// When a scheduled automation should next run. `nil` for triggers that are not schedules.
    public func nextFire(after date: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .manual, .newFile:
            return nil
        case .every(let minutes):
            return date.addingTimeInterval(Double(max(minutes, 1)) * 60)
        case .daily(let hour, let minute):
            let time = DateComponents(hour: min(max(hour, 0), 23), minute: min(max(minute, 0), 59), second: 0)
            return calendar.nextDate(after: date, matching: time, matchingPolicy: .nextTime)
        }
    }

    public var summary: String {
        switch self {
        case .manual: return "Only when you run it"
        case .newFile(let path):
            return path.isEmpty ? "When a file arrives (no folder chosen)" : "When a file arrives in \(FileManager.default.displayName(atPath: path))"
        case .every(let minutes):
            if minutes % 60 == 0 { return minutes == 60 ? "Every hour" : "Every \(minutes / 60) hours" }
            return minutes == 1 ? "Every minute" : "Every \(minutes) minutes"
        case .daily(let hour, let minute):
            return "Every day at \(String(format: "%d:%02d", hour, minute))"
        }
    }
}

/// A job the app does by itself: something sets it off, and a local model carries out the
/// user's instruction with the tools and within the limits the user gave it.
public struct Automation: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    /// What to do, in the user's own words.
    public var instruction: String
    public var trigger: AutomationTrigger = .manual
    /// Whether the trigger is live. Running by hand works either way.
    public var isEnabled = false
    /// The model that does the work. `nil` means whichever model is selected for chat.
    public var modelPath: String?
    /// Lets a model that can reason do so before each step. Slower, and usually more careful.
    public var thinksFirst = true

    // The limits. Everything not granted here is refused.

    /// The only places on this Mac the automation can see, and whether it may change them.
    public var folders: [FolderGrant] = []
    /// Whether it may move things to the Trash. It can never delete outright.
    public var canTrash = false
    /// Sites it may read, as host names such as "api.github.com". Empty means no web access.
    public var websites: [String] = []
    /// Whether it may send data to those sites, not only read from them.
    public var canPostToWeb = false
    /// Saved logins it may use. Each is only ever sent to the site it was saved for.
    public var credentialIDs: [UUID] = []
    /// When true, changes to files are listed for the user to approve instead of being made.
    public var asksBeforeChanging = true

    public init(name: String, instruction: String = "") {
        self.name = name
        self.instruction = instruction
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, instruction, trigger, isEnabled, modelPath, thinksFirst
        case folders, canTrash, websites, canPostToWeb, credentialIDs, asksBeforeChanging
        // From the first version, where the only automation was a folder sorter.
        case folderPath, mode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Automation"
        instruction = try container.decodeIfPresent(String.self, forKey: .instruction) ?? ""
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        modelPath = try container.decodeIfPresent(String.self, forKey: .modelPath)
        canTrash = try container.decodeIfPresent(Bool.self, forKey: .canTrash) ?? false
        websites = try container.decodeIfPresent([String].self, forKey: .websites) ?? []
        canPostToWeb = try container.decodeIfPresent(Bool.self, forKey: .canPostToWeb) ?? false
        credentialIDs = try container.decodeIfPresent([UUID].self, forKey: .credentialIDs) ?? []
        folders = try container.decodeIfPresent([FolderGrant].self, forKey: .folders) ?? []
        asksBeforeChanging = try container.decodeIfPresent(Bool.self, forKey: .asksBeforeChanging) ?? true
        thinksFirst = try container.decodeIfPresent(Bool.self, forKey: .thinksFirst) ?? true

        if let trigger = try container.decodeIfPresent(AutomationTrigger.self, forKey: .trigger) {
            self.trigger = trigger
        } else if let folder = try container.decodeIfPresent(String.self, forKey: .folderPath) {
            // A folder sorter from the first version becomes an ordinary automation on that folder.
            // Its instruction was written for a fixed answer form, so it is restated for a model with tools.
            trigger = .newFile(folderPath: folder)
            folders = [FolderGrant(path: folder, canChange: true)]
            asksBeforeChanging = (try container.decodeIfPresent(String.self, forKey: .mode)) != "automatic"
            thinksFirst = try container.decodeIfPresent(Bool.self, forKey: .thinksFirst) ?? false
            let rule = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            instruction = "Move the new file into the subfolder of this folder that suits it, keeping its name. "
                + "Look at the existing subfolders first." + (rule.isEmpty ? "" : " The rule for choosing: \(rule)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(instruction, forKey: .instruction)
        try container.encode(trigger, forKey: .trigger)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encodeIfPresent(modelPath, forKey: .modelPath)
        try container.encode(thinksFirst, forKey: .thinksFirst)
        try container.encode(folders, forKey: .folders)
        try container.encode(canTrash, forKey: .canTrash)
        try container.encode(websites, forKey: .websites)
        try container.encode(canPostToWeb, forKey: .canPostToWeb)
        try container.encode(credentialIDs, forKey: .credentialIDs)
        try container.encode(asksBeforeChanging, forKey: .asksBeforeChanging)
    }

    /// True when any folder may be changed.
    public var canChangeFiles: Bool { folders.contains(where: \.canChange) }

    /// A one-line account of the limits, for lists.
    public var limitsSummary: String {
        var parts: [String] = []
        let changeable = folders.filter(\.canChange).count
        let readOnly = folders.count - changeable
        if changeable > 0 { parts.append(changeable == 1 ? "changes 1 folder" : "changes \(changeable) folders") }
        if readOnly > 0 { parts.append(readOnly == 1 ? "reads 1 folder" : "reads \(readOnly) folders") }
        if !websites.isEmpty { parts.append(websites.count == 1 ? "1 website" : "\(websites.count) websites") }
        return parts.isEmpty ? "No access to anything yet" : parts.joined(separator: ", ")
    }
}

/// Starting points the user can adapt. They are ordinary automations: nothing in the app treats them specially.
public enum AutomationExample: String, CaseIterable, Sendable {
    case sortNewFiles
    case logNewFiles
    case dailyTidy

    public var title: String {
        switch self {
        case .sortNewFiles: return "Sort New Files in a Folder"
        case .logNewFiles: return "Keep a Log of New Files"
        case .dailyTidy: return "Tidy a Folder Every Day"
        }
    }

    /// Builds the example for a folder the user picked.
    public func make(folder: URL) -> Automation {
        let name = FileManager.default.displayName(atPath: folder.path)
        var automation: Automation
        switch self {
        case .sortNewFiles:
            automation = Automation(name: "Sort \(name)", instruction: """
                Move the new file into the subfolder of \(name) that suits its kind of thing. Look at the existing \
                subfolders first and use one when the file belongs there. Otherwise make a subfolder with a short, \
                general name such as Documents, Images, Installers, Invoices, Spreadsheets or Archives. Keep the file's name.
                """)
            automation.trigger = .newFile(folderPath: folder.path)
            automation.thinksFirst = false
        case .logNewFiles:
            automation = Automation(name: "Log New Files in \(name)", instruction: """
                Read the new file. Then add one line about it to the file "Log.txt" in \(name): today's date, the \
                file's name, and one sentence saying what it is. Read Log.txt first if it exists and keep everything \
                already in it. Do not move or rename anything.
                """)
            automation.trigger = .newFile(folderPath: folder.path)
        case .dailyTidy:
            automation = Automation(name: "Tidy \(name)", instruction: """
                Look at the files directly in \(name). Move each one into the subfolder that suits its kind of thing, \
                using existing subfolders where they fit and making new ones with short, general names where they do \
                not. Leave subfolders and their contents alone.
                """)
            automation.trigger = .daily(hour: 18, minute: 0)
        }
        automation.folders = [FolderGrant(path: folder.path, canChange: true)]
        return automation
    }
}

/// One thing a model did, or tried to do, during a run.
public struct RunStep: Codable, Hashable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        case done
        /// Recorded for the user to approve; not carried out yet.
        case planned
        /// Outside what the automation is allowed to do.
        case refused
        case failed
    }

    public var id = UUID()
    /// The tool's name, such as `move_file`.
    public var tool: String
    /// What was asked for, in plain words: "Move report.pdf to Invoices/report.pdf".
    public var title: String
    /// The outcome, when it is worth showing: an error, or why it was refused.
    public var detail: String?
    public var state: State

    public init(tool: String, title: String, detail: String? = nil, state: State) {
        self.tool = tool
        self.title = title
        self.detail = detail
        self.state = state
    }
}

/// One run of an automation, start to finish.
public struct AutomationRun: Codable, Identifiable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable {
        case running
        case finished
        /// Finished, with changes waiting for the user's OK.
        case needsApproval
        /// The user turned the waiting changes down.
        case dismissed
        case failed
        case stopped
    }

    public var id = UUID()
    public var automationID: UUID
    public var date = Date()
    /// What set it off: "New file: report.pdf", "Scheduled", "Run by hand".
    public var cause: String
    /// What the model was told had happened. Kept so a failed run can be tried again.
    public var eventText: String
    public var status: Status = .running
    /// The model's own account of what it did.
    public var summary: String?
    /// Why it failed or stopped.
    public var detail: String?
    public var steps: [RunStep] = []
    /// Changes made to files, in order, with what is needed to reverse them.
    public var changes: [FileChange] = []
    /// Changes waiting for approval.
    public var planned: [FileOperation] = []
    public var isUndone = false
    public var modelName: String?
    public var seconds: Double?

    public init(automationID: UUID, cause: String, eventText: String) {
        self.automationID = automationID
        self.cause = cause
        self.eventText = eventText
    }

    public var canUndo: Bool { !changes.isEmpty && !isUndone }
}

public enum AutomationStore {
    public static var folder: URL { AppPaths.root.appendingPathComponent("Automations", isDirectory: true) }
    static var automationsFile: URL { folder.appendingPathComponent("automations.json") }
    static var runsFile: URL { folder.appendingPathComponent("runs.json") }
    /// Where replaced files are kept so a write can be undone.
    public static var backups: URL { folder.appendingPathComponent("Backups", isDirectory: true) }

    /// How many finished runs are kept. Runs still waiting for an answer are never dropped.
    public static let runLimit = 300

    public static func loadAutomations() -> [Automation] {
        JSONFile.load([Automation].self, from: automationsFile) ?? []
    }

    public static func save(_ automations: [Automation]) {
        JSONFile.save(automations, to: automationsFile)
    }

    /// Newest first.
    public static func loadRuns() -> [AutomationRun] {
        JSONFile.load([AutomationRun].self, from: runsFile) ?? []
    }

    public static func save(_ runs: [AutomationRun]) {
        // Readable only by the user: runs quote file names and contents.
        JSONFile.save(trimmed(runs), to: runsFile, ownerOnly: true)
    }

    /// Drops the oldest finished runs beyond the limit. Expects newest first.
    public static func trimmed(_ runs: [AutomationRun]) -> [AutomationRun] {
        guard runs.count > runLimit else { return runs }
        var kept = 0
        return runs.filter { run in
            if run.status == .needsApproval || run.status == .running { return true }
            kept += 1
            return kept <= runLimit
        }
    }
}
