import Foundation

/// Where the app keeps its files.
public enum AppPaths {
    /// `~/Library/Application Support/SpeedRacer`, or `$SPEEDRACER_HOME` when set (used by tests).
    public static let root: URL = {
        if let override = ProcessInfo.processInfo.environment["SPEEDRACER_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("SpeedRacer", isDirectory: true)
    }()

    public static var models: URL { root.appendingPathComponent("Models", isDirectory: true) }
    public static var engines: URL { root.appendingPathComponent("Engine", isDirectory: true) }
    public static var conversations: URL { root.appendingPathComponent("Conversations", isDirectory: true) }
    /// Image models, kept apart from chat models so neither list has to tell them apart.
    public static var imageModels: URL { root.appendingPathComponent("Image Models", isDirectory: true) }
    /// Files that several image models share, such as the model that reads their prompts.
    public static var imageParts: URL { imageModels.appendingPathComponent("Parts", isDirectory: true) }
    /// Files that change how an image model draws. The image engine is pointed at this folder.
    public static var imageAddOns: URL { imageModels.appendingPathComponent("Add-ons", isDirectory: true) }
    public static var imageAddOnIndex: URL { root.appendingPathComponent("image-addons.json") }
    public static var imageEngines: URL { root.appendingPathComponent("Image Engine", isDirectory: true) }
    /// The pictures the app made, each with a file describing how.
    public static var images: URL { root.appendingPathComponent("Images", isDirectory: true) }
    public static var imageModelIndex: URL { root.appendingPathComponent("image-models.json") }
    public static var imageTimings: URL { root.appendingPathComponent("image-timings.json") }
    public static var settings: URL { root.appendingPathComponent("settings.json") }
    public static var calibration: URL { root.appendingPathComponent("calibration.json") }
    public static var modelIndex: URL { root.appendingPathComponent("models.json") }
    public static var enginePID: URL { root.appendingPathComponent("engine.pid") }
    public static var engineLog: URL { root.appendingPathComponent("engine.log") }

    public static func ensure(_ directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public static func freeDiskBytes() -> Int64? {
        ensure(root)
        let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

public enum JSONFile {
    public static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    /// `ownerOnly` restricts the file to the current user, for files that may hold access tokens.
    @discardableResult
    public static func save<T: Encodable>(_ value: T, to url: URL, ownerOnly: Bool = false) -> Bool {
        AppPaths.ensure(url.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return false }
        do {
            try data.write(to: url, options: .atomic)
            if ownerOnly { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
            return true
        } catch {
            return false
        }
    }
}

/// Running in the background: with no window open, the app leaves the Dock and stays in the menu bar, where it goes on
/// answering phones, running automations and downloading.
public struct BackgroundSettings: Codable, Equatable, Sendable {
    public var isOn = false
    /// The app starts without opening its window. Counts only while `isOn`.
    public var startsHidden = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isOn = try container.decodeIfPresent(Bool.self, forKey: .isOn) ?? false
        startsHidden = try container.decodeIfPresent(Bool.self, forKey: .startsHidden) ?? false
    }

    /// Whether the app has a place in the Dock, given whether one of its windows is open.
    public func showsInDock(hasWindow: Bool) -> Bool { !isOn || hasWindow }

    /// Whether the app starts without a window and out of the Dock.
    public var startsWithoutWindow: Bool { isOn && startsHidden }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var systemPrompt: String = ""
    /// How the model writes its replies: word choice, length, thinking.
    public var generation = GenerationOptions()
    /// Tokens of conversation the engine keeps in memory. Larger costs more memory.
    public var contextSize: Int = 8192
    /// How the engine holds a model: GPU, threads, memory.
    public var loading = LoadOptions()
    /// A `llama-server` to use instead of the one the app installs.
    public var customEnginePath: String = ""
    public var selectedModelPath: String?
    public var repositories: [RepositoryConfig] = RepositoryConfig.defaults
    /// Minutes an automation's model stays loaded after its last file. 0 keeps it loaded.
    public var automationIdleMinutes: Int = 5
    /// The image model in use and how pictures are made.
    public var images = ImageSettings()
    /// The web page a phone can use the app through.
    public var phone = PhoneSettings()
    /// Whether the app goes on without its window, out of the Dock.
    public var background = BackgroundSettings()

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = AppSettings()
        systemPrompt = try container.decodeIfPresent(String.self, forKey: .systemPrompt) ?? fallback.systemPrompt
        if let saved = try container.decodeIfPresent(GenerationOptions.self, forKey: .generation) {
            generation = saved
        } else if let temperature = try decoder.container(keyedBy: LegacyKeys.self).decodeIfPresent(Double.self, forKey: .temperature) {
            generation.temperature = temperature
        }
        contextSize = try container.decodeIfPresent(Int.self, forKey: .contextSize) ?? fallback.contextSize
        loading = try container.decodeIfPresent(LoadOptions.self, forKey: .loading) ?? fallback.loading
        customEnginePath = try container.decodeIfPresent(String.self, forKey: .customEnginePath) ?? ""
        selectedModelPath = try container.decodeIfPresent(String.self, forKey: .selectedModelPath)
        repositories = try container.decodeIfPresent([RepositoryConfig].self, forKey: .repositories) ?? fallback.repositories
        automationIdleMinutes = try container.decodeIfPresent(Int.self, forKey: .automationIdleMinutes) ?? fallback.automationIdleMinutes
        images = try container.decodeIfPresent(ImageSettings.self, forKey: .images) ?? fallback.images
        phone = try container.decodeIfPresent(PhoneSettings.self, forKey: .phone) ?? fallback.phone
        background = (try? container.decodeIfPresent(BackgroundSettings.self, forKey: .background)) ?? fallback.background
    }

    /// Settings files written before there were other word-choice settings kept the temperature at the top level.
    private enum LegacyKeys: String, CodingKey { case temperature }

    public static let idleChoices = [1, 5, 15, 60, 0]

    public static let contextChoices = [2048, 4096, 8192, 16384, 32768, 65536]
}

/// A model file on this Mac that the engine can load.
public struct InstalledModel: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public var url: URL
    public var name: String
    /// Where it came from: a repository's name, or the folder it sits in.
    public var source: String
    public var architecture: String?
    public var spec: ModelSpec
    /// True for files in the app's own Models folder, which the app may delete.
    public var isManaged: Bool
    /// True when the file is a helper (a draft head or encoder), not a model that can chat by itself.
    public var isHelperFile = false
    /// What the model is for, by its tag on the hub it was downloaded from.
    public var task: ModelTask?
}

/// What the app recorded about a download, so the library can show a readable name and origin.
public struct DownloadRecord: Codable, Sendable {
    public var name: String
    public var source: String
    public var parameterCount: Double?
    public var activeFraction: Double?
    public var quantization: Quantization?
    /// What the model is for, by its tag on the hub.
    public var task: ModelTask?
    /// True once the hub has been asked for the tag, so a model that has none is not asked about again.
    public var isTaskKnown: Bool?

    public init(name: String, source: String, parameterCount: Double?, activeFraction: Double?, quantization: Quantization?,
                task: ModelTask? = nil, isTaskKnown: Bool = false) {
        self.name = name
        self.source = source
        self.parameterCount = parameterCount
        self.activeFraction = activeFraction
        self.quantization = quantization
        self.task = task
        self.isTaskKnown = isTaskKnown ? true : nil
    }
}

public enum ModelLibrary {
    /// Lists every loadable model: the app's downloads plus the user's local-folder repositories.
    public static func scan(localFolders: [RepositoryConfig]) -> [InstalledModel] {
        AppPaths.ensure(AppPaths.models)
        let records = JSONFile.load([String: DownloadRecord].self, from: AppPaths.modelIndex) ?? [:]
        var seen = Set<String>()
        var result: [InstalledModel] = []

        for found in LocalScan.models(in: AppPaths.models) {
            let record = records[found.relativePath]
            var spec = found.spec
            spec.parameterCount = spec.parameterCount ?? record?.parameterCount
            spec.activeFraction = spec.activeFraction ?? record?.activeFraction
            spec.quantization = spec.quantization ?? record?.quantization
            guard seen.insert(found.url.standardizedFileURL.path).inserted else { continue }
            var model = InstalledModel(
                url: found.url, name: record?.name ?? found.label, source: record?.source ?? "Added by hand",
                architecture: found.architecture, spec: spec, isManaged: true)
            model.task = record?.task
            markIfHelper(&model, label: found.label)
            result.append(model)
        }
        for config in localFolders where config.kind == .localFolder {
            let folder = URL(fileURLWithPath: (config.location as NSString).expandingTildeInPath, isDirectory: true)
            for found in LocalScan.models(in: folder) where seen.insert(found.url.standardizedFileURL.path).inserted {
                var model = InstalledModel(
                    url: found.url, name: found.label, source: config.name,
                    architecture: found.architecture, spec: found.spec, isManaged: false)
                markIfHelper(&model, label: found.label)
                result.append(model)
            }
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Flags a file that is far too small for the model its name claims, and stops the claimed
    /// size from being used for its estimates.
    private static func markIfHelper(_ model: inout InstalledModel, label: String) {
        let stated = model.spec.parameterCount ?? ParameterCount.parse(from: label)?.total
        guard HelperFiles.isHelper(bytes: model.spec.bytes, quantization: model.spec.quantization, statedParameters: stated) else { return }
        model.isHelperFile = true
        model.name = label
        model.spec.parameterCount = nil
        model.spec.activeFraction = nil
    }

    public static func record(_ record: DownloadRecord, forRelativePath path: String) {
        var records = JSONFile.load([String: DownloadRecord].self, from: AppPaths.modelIndex) ?? [:]
        records[path] = record
        JSONFile.save(records, to: AppPaths.modelIndex)
    }

    /// Deletes a model the app downloaded, including the other parts of a split file.
    public static func delete(_ model: InstalledModel) throws {
        guard model.isManaged else { return }
        let folder = model.url.deletingLastPathComponent()
        let name = model.url.lastPathComponent
        var targets = [model.url]
        if let range = name.range(of: "-00001-of-", options: .caseInsensitive) {
            let prefix = String(name[..<range.lowerBound])
            let siblings = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            targets = siblings.filter { $0.lastPathComponent.hasPrefix(prefix + "-0") && $0.pathExtension.lowercased() == "gguf" }
        }
        for target in targets { try FileManager.default.removeItem(at: target) }
        // Tidy up folders the download created, but never the Models folder itself.
        var directory = folder
        let root = AppPaths.models.standardizedFileURL.path
        while directory.standardizedFileURL.path != root, directory.standardizedFileURL.path.hasPrefix(root),
              (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: directory)
            directory = directory.deletingLastPathComponent()
        }
    }
}

public struct ChatMessage: Codable, Identifiable, Hashable, Sendable {
    public enum Role: String, Codable, Sendable { case system, user, assistant }

    public var id = UUID()
    public var role: Role
    public var content: String
    /// The model's reasoning, when it produces it separately from the answer.
    public var reasoning: String?
    public var date = Date()
    public var modelName: String?
    public var tokensPerSecond: Double?
    public var tokenCount: Int?
    /// Set when generation stopped with an error; shown instead of an answer.
    public var error: String?
    /// True when the engine ended the reply at a length limit, before the model was done.
    public var wasCutOff: Bool?

    public init(role: Role, content: String) {
        self.role = role
        self.content = content
    }
}

public struct Conversation: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var title = "New Chat"
    public var messages: [ChatMessage] = []
    public var createdAt = Date()
    public var updatedAt = Date()

    public init() {}
}

public enum ConversationStore {
    public static func loadAll() -> [Conversation] {
        AppPaths.ensure(AppPaths.conversations)
        let files = (try? FileManager.default.contentsOfDirectory(at: AppPaths.conversations, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { JSONFile.load(Conversation.self, from: $0) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private static func file(_ id: UUID) -> URL {
        AppPaths.conversations.appendingPathComponent("\(id.uuidString).json")
    }

    public static func save(_ conversation: Conversation) {
        JSONFile.save(conversation, to: file(conversation.id))
    }

    public static func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: file(id))
    }
}
