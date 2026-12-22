import Foundation

/// Finds the hub's tag for models that were downloaded before the app kept it.
public enum TagLookup {
    /// A downloaded model whose tag has never been asked for.
    public struct Question: Hashable, Sendable {
        public enum Library: Sendable { case chat, images }
        public var library: Library
        /// The model's file within its library, which is how its record is found again.
        public var relativePath: String
        /// The model's name on the hub, as in "owner/model".
        public var modelID: String
        public var hub: RepositoryConfig
    }

    /// The models to ask about, going by the download records.
    ///
    /// A record says which hub a model came from by the name the hub had in the list. The address behind that name may have been
    /// changed since, and a server is not to be told about models it never had. So only Hugging Face itself is asked, about
    /// what was downloaded under its name.
    public static func questions(hubs: [RepositoryConfig]) -> [Question] {
        let hubs = hubs.filter(\.isHuggingFaceItself)
        guard !hubs.isEmpty else { return [] }
        let chat = JSONFile.load([String: DownloadRecord].self, from: AppPaths.modelIndex) ?? [:]
        let images = JSONFile.load([String: ImageDownloadRecord].self, from: AppPaths.imageModelIndex) ?? [:]
        func isHere(_ path: String, in root: URL) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }

        var questions: [Question] = []
        for (path, record) in chat where record.task == nil && record.isTaskKnown != true && isHere(path, in: AppPaths.models) {
            guard let hub = hubs.first(where: { $0.name == record.source }), let id = modelID(inPath: path) else { continue }
            questions.append(Question(library: .chat, relativePath: path, modelID: id, hub: hub))
        }
        for (path, record) in images where record.task == nil && record.isTaskKnown != true && isHere(path, in: AppPaths.imageModels) {
            guard let hub = hubs.first(where: { $0.name == record.source }), let id = modelID(inPath: path) else { continue }
            questions.append(Question(library: .images, relativePath: path, modelID: id, hub: hub))
        }
        return questions.sorted { $0.relativePath < $1.relativePath }
    }

    /// Downloads are kept in "<hub>/<owner>/<model>/<file>", so the folders say which model a file is.
    static func modelID(inPath path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 4, !parts[1].contains(" "), !parts[2].contains(" ") else { return nil }
        return parts[1] + "/" + parts[2]
    }

    /// Notes the hub's answer, including that a model has no tag, so that it is not asked about again.
    public static func record(_ task: ModelTask?, for question: Question) {
        switch question.library {
        case .chat:
            var records = JSONFile.load([String: DownloadRecord].self, from: AppPaths.modelIndex) ?? [:]
            guard records[question.relativePath] != nil else { return }
            records[question.relativePath]?.task = task
            records[question.relativePath]?.isTaskKnown = true
            JSONFile.save(records, to: AppPaths.modelIndex)
        case .images:
            var records = JSONFile.load([String: ImageDownloadRecord].self, from: AppPaths.imageModelIndex) ?? [:]
            guard records[question.relativePath] != nil else { return }
            records[question.relativePath]?.task = task
            records[question.relativePath]?.isTaskKnown = true
            JSONFile.save(records, to: AppPaths.imageModelIndex)
        }
    }
}
