import Foundation

/// A picture or a clip the app made, with what it takes to make it again. Or a picture of the user's own that was
/// added to the gallery to make others from: see `addedName`.
public struct GeneratedImage: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var date = Date()
    public var request: ImageRequest
    public var modelName: String
    /// The model file, so the picture's settings can be used again with the same model.
    public var modelPath: String
    /// How long it took to make.
    public var seconds: Double?
    /// For a picture of the user's own that was added to the gallery: the name its file had, without the ending.
    /// `nil` for one that was made here. An added picture has no prompt, settings or model.
    public var addedName: String?

    public init(request: ImageRequest, modelName: String, modelPath: String, seconds: Double? = nil) {
        self.request = request
        self.modelName = modelName
        self.modelPath = modelPath
        self.seconds = seconds
    }

    /// A picture of the user's own, of this size, to keep in the gallery.
    public init(added name: String, width: Int, height: Int) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(request: ImageRequest(prompt: "", width: width, height: height, steps: 0, guidance: 0, seed: 0), modelName: "", modelPath: "")
        addedName = name.isEmpty ? Self.plainName : String(name.prefix(120))
    }

    /// What an added picture is called when its file had no name to go by.
    public static let plainName = "Photo"

    public var isAdded: Bool { addedName != nil }

    /// What stands for it in words: the prompt it was made from, or the name of a picture that was added.
    public var title: String { addedName ?? request.prompt }

    /// The picture. For a clip, its first frame, which stands for it wherever a picture is shown.
    public var fileURL: URL { ImageStore.pictureFile(id) }

    public var isClip: Bool { request.isClip }

    /// The clip's video file. `nil` for a picture.
    public var clipURL: URL? { isClip ? ImageStore.clipFile(id) : nil }

    /// The clip's last frame, which is where a clip that carries on from this one begins. `nil` for a picture.
    public var lastFrameURL: URL? { isClip ? ImageStore.lastFrameFile(id) : nil }

    /// The file someone means by "this one": the video of a clip, or the picture.
    public var mainFileURL: URL { clipURL ?? fileURL }

    /// The picture that something made from this one starts with: the picture itself, or a clip's last frame.
    public var startingFileURL: URL { lastFrameURL ?? fileURL }

    /// A name for the picture when it is saved somewhere else: the start of its prompt, or of the name it was added under.
    public var suggestedFileName: String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let words = String(title.unicodeScalars.filter { allowed.contains($0) })
            .split(separator: " ").prefix(8).joined(separator: " ")
        let name = String(words.prefix(60)).trimmingCharacters(in: .whitespaces)
        return (name.isEmpty ? (isClip ? "Clip" : "Picture") : name) + (isClip ? ".mp4" : ".png")
    }
}

/// Keeps the app's pictures: one PNG per picture, with a JSON file of the same name describing it.
/// A clip is kept the same way, with its video and its last frame beside its first.
public enum ImageStore {
    static func pictureFile(_ id: UUID) -> URL { AppPaths.images.appendingPathComponent("\(id.uuidString).png") }
    static func clipFile(_ id: UUID) -> URL { AppPaths.images.appendingPathComponent("\(id.uuidString).mp4") }
    static func lastFrameFile(_ id: UUID) -> URL { AppPaths.images.appendingPathComponent("\(id.uuidString)-end.png") }
    private static func detailFile(_ id: UUID) -> URL { AppPaths.images.appendingPathComponent("\(id.uuidString).json") }

    /// Every saved picture whose file is still there, newest first.
    public static func loadAll() -> [GeneratedImage] {
        AppPaths.ensure(AppPaths.images)
        let files = (try? FileManager.default.contentsOfDirectory(at: AppPaths.images, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { JSONFile.load(GeneratedImage.self, from: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.mainFileURL.path) && FileManager.default.fileExists(atPath: $0.fileURL.path) }
            .sorted { $0.date > $1.date }
    }

    /// Writes the picture, then its details. Throws when the picture itself could not be written.
    public static func save(_ image: GeneratedImage, png: Data) throws {
        AppPaths.ensure(AppPaths.images)
        try png.write(to: pictureFile(image.id), options: .atomic)
        JSONFile.save(image, to: detailFile(image.id))
    }

    /// Writes a clip: its video, its first and last frames, then its details. Throws when one of the files could not be written.
    public static func save(_ image: GeneratedImage, clip: Clip) throws {
        AppPaths.ensure(AppPaths.images)
        try clip.mp4.write(to: clipFile(image.id), options: .atomic)
        try clip.lastFrame.write(to: lastFrameFile(image.id), options: .atomic)
        try clip.poster.write(to: pictureFile(image.id), options: .atomic)
        JSONFile.save(image, to: detailFile(image.id))
    }

    /// Saves a copy of a picture in a folder of the user's, under a name they can read: the start of its prompt.
    /// The folder is made when it is not there. A file that is already there is never replaced: the copy gets a number.
    /// `data` is the picture as a PNG file, or a clip's video as an MP4 file.
    @discardableResult
    public static func export(_ image: GeneratedImage, data: Data, to folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suggested = image.suggestedFileName as NSString
        let name = suggested.deletingPathExtension, ending = suggested.pathExtension
        var number = 1
        while true {
            let file = folder.appendingPathComponent(number == 1 ? "\(name).\(ending)" : "\(name) \(number).\(ending)")
            do {
                try data.write(to: file, options: .withoutOverwriting)
                return file
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                number += 1
            }
        }
    }

    public static func delete(_ id: UUID) {
        for file in [pictureFile(id), clipFile(id), lastFrameFile(id), detailFile(id)] { try? FileManager.default.removeItem(at: file) }
    }
}
