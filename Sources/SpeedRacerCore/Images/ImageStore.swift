import Foundation

/// A picture the app made, with what it takes to make it again.
public struct GeneratedImage: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var date = Date()
    public var request: ImageRequest
    public var modelName: String
    /// The model file, so the picture's settings can be used again with the same model.
    public var modelPath: String
    /// How long it took to make.
    public var seconds: Double?

    public init(request: ImageRequest, modelName: String, modelPath: String, seconds: Double? = nil) {
        self.request = request
        self.modelName = modelName
        self.modelPath = modelPath
        self.seconds = seconds
    }

    public var fileURL: URL { ImageStore.pictureFile(id) }

    /// A name for the picture when it is saved somewhere else: the start of its prompt.
    public var suggestedFileName: String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let words = String(request.prompt.unicodeScalars.filter { allowed.contains($0) })
            .split(separator: " ").prefix(8).joined(separator: " ")
        let name = String(words.prefix(60)).trimmingCharacters(in: .whitespaces)
        return (name.isEmpty ? "Picture" : name) + ".png"
    }
}

/// Keeps the app's pictures: one PNG per picture, with a JSON file of the same name describing it.
public enum ImageStore {
    static func pictureFile(_ id: UUID) -> URL { AppPaths.images.appendingPathComponent("\(id.uuidString).png") }
    private static func detailFile(_ id: UUID) -> URL { AppPaths.images.appendingPathComponent("\(id.uuidString).json") }

    /// Every saved picture whose file is still there, newest first.
    public static func loadAll() -> [GeneratedImage] {
        AppPaths.ensure(AppPaths.images)
        let files = (try? FileManager.default.contentsOfDirectory(at: AppPaths.images, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { JSONFile.load(GeneratedImage.self, from: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.fileURL.path) }
            .sorted { $0.date > $1.date }
    }

    /// Writes the picture, then its details. Throws when the picture itself could not be written.
    public static func save(_ image: GeneratedImage, png: Data) throws {
        AppPaths.ensure(AppPaths.images)
        try png.write(to: pictureFile(image.id), options: .atomic)
        JSONFile.save(image, to: detailFile(image.id))
    }

    /// Saves a copy of a picture in a folder of the user's, under a name they can read: the start of its prompt.
    /// The folder is made when it is not there. A file that is already there is never replaced: the copy gets a number.
    @discardableResult
    public static func export(_ image: GeneratedImage, png: Data, to folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = (image.suggestedFileName as NSString).deletingPathExtension
        var number = 1
        while true {
            let file = folder.appendingPathComponent(number == 1 ? "\(name).png" : "\(name) \(number).png")
            do {
                try png.write(to: file, options: .withoutOverwriting)
                return file
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                number += 1
            }
        }
    }

    public static func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: pictureFile(id))
        try? FileManager.default.removeItem(at: detailFile(id))
    }
}
