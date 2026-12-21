import Foundation

/// A `llama-server` binary the app can launch.
public struct EngineBinary: Equatable, Sendable {
    public enum Origin: String, Sendable { case custom, managed, homebrew }

    public var url: URL
    public var origin: Origin
    /// The llama.cpp build, when known (managed installs only).
    public var version: String?

    public init(url: URL, origin: Origin, version: String?) {
        self.url = url
        self.origin = origin
        self.version = version
    }

    public var originLabel: String {
        switch origin {
        case .custom: return "Custom path"
        case .managed: return "Installed by SpeedRacer"
        case .homebrew: return "System install"
        }
    }
}

public struct EngineError: LocalizedError, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// One of the open-source programs the app runs models with, and where its builds are published.
public struct EngineProject: Sendable, Equatable {
    /// What to call it in messages.
    public var name: String
    /// The GitHub repository whose releases carry the builds.
    public var repository: String
    /// The server program inside a build.
    public var serverName: String
    /// What a release file's name contains when it is the build for this Mac.
    var assetMarkers: [String]
    /// Where the app keeps its own install.
    var folder: URL

    /// llama.cpp, which runs the chat models.
    public static let chat = EngineProject(
        name: "llama.cpp", repository: "ggml-org/llama.cpp", serverName: "llama-server",
        assetMarkers: ["bin-" + chatArchitecture], folder: AppPaths.engines)

    /// stable-diffusion.cpp, which runs the image models.
    public static let image = EngineProject(
        name: "stable-diffusion.cpp", repository: "leejet/stable-diffusion.cpp", serverName: "sd-server",
        assetMarkers: ["bin-Darwin-macOS", "-" + imageArchitecture + "."], folder: AppPaths.imageEngines)

    private static var chatArchitecture: String {
        #if arch(arm64)
        return "macos-arm64"
        #else
        return "macos-x64"
        #endif
    }

    private static var imageArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    var architectureLabel: String { assetMarkers.joined(separator: " ") }
}

/// Finds, downloads and updates the servers the app uses as its engines: llama.cpp for chat,
/// stable-diffusion.cpp for images.
public enum EngineInstaller {
    public static let repository = EngineProject.chat.repository

    struct InstallRecord: Codable {
        var version: String
        var relativePath: String
    }

    private static func recordFile(_ project: EngineProject) -> URL { project.folder.appendingPathComponent("current.json") }

    /// The engine to use, in order of preference: the user's custom path, the app's own install, a system install.
    public static func locate(customPath: String, project: EngineProject = .chat) -> EngineBinary? {
        let manager = FileManager.default
        let custom = (customPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        if !custom.isEmpty, manager.isExecutableFile(atPath: custom) {
            return EngineBinary(url: URL(fileURLWithPath: custom), origin: .custom, version: nil)
        }
        if let record = JSONFile.load(InstallRecord.self, from: recordFile(project)) {
            let url = project.folder.appendingPathComponent(record.relativePath)
            if manager.isExecutableFile(atPath: url.path) {
                return EngineBinary(url: url, origin: .managed, version: record.version)
            }
        }
        for folder in ["/opt/homebrew/bin", "/usr/local/bin"] {
            let path = folder + "/" + project.serverName
            if manager.isExecutableFile(atPath: path) { return EngineBinary(url: URL(fileURLWithPath: path), origin: .homebrew, version: nil) }
        }
        return nil
    }

    public struct Release: Sendable, Equatable {
        public var version: String
        public var assetName: String
        public var downloadURL: URL
        public var bytes: Int64
        public var sha256: String?
    }

    private struct ReleaseJSON: Decodable {
        struct Asset: Decodable {
            var name: String
            var size: Int64
            var browser_download_url: String
            var digest: String?
        }
        var tag_name: String
        var assets: [Asset]
    }

    /// Picks this Mac's build out of a release's assets.
    static func release(from json: Data, project: EngineProject = .chat) -> Release? {
        guard let parsed = try? JSONDecoder().decode(ReleaseJSON.self, from: json) else { return nil }
        guard let asset = parsed.assets.first(where: { asset in
            project.assetMarkers.allSatisfy { asset.name.contains($0) } && (asset.name.hasSuffix(".tar.gz") || asset.name.hasSuffix(".zip"))
        }), let url = URL(string: asset.browser_download_url) else { return nil }
        let digest = asset.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
        return Release(version: parsed.tag_name, assetName: asset.name, downloadURL: url, bytes: asset.size, sha256: digest)
    }

    private static func fetch(_ path: String, project: EngineProject) async throws -> (Data, Int) {
        guard let url = URL(string: "https://api.github.com/repos/\(project.repository)/\(path)") else {
            throw EngineError("Could not build the release address.")
        }
        let (data, response) = try await HTTP.get(url, headers: ["Accept": "application/vnd.github+json"])
        return (data, response.statusCode)
    }

    /// Finds the build to install.
    ///
    /// llama.cpp's "latest" release is a pointer: a small `nightly-tag.txt` naming the build that
    /// passed its checks. If that is missing, the newest release with a macOS build is used.
    public static func latestRelease(of project: EngineProject = .chat) async throws -> Release {
        let (latest, status) = try await fetch("releases/latest", project: project)
        if status == 403 || status == 429 {
            throw EngineError("GitHub is rate-limiting requests from this network. Try again in a few minutes.")
        }
        if status == 200 {
            if let release = release(from: latest, project: project) { return release }
            if let pointer = try? JSONDecoder().decode(ReleaseJSON.self, from: latest),
               let asset = pointer.assets.first(where: { $0.name == "nightly-tag.txt" }),
               let url = URL(string: asset.browser_download_url),
               let (body, response) = try? await HTTP.get(url), response.statusCode == 200 {
                let tag = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let isPlainTag = !tag.isEmpty && tag.count < 40 && tag.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
                if isPlainTag, let (data, code) = try? await fetch("releases/tags/\(tag)", project: project), code == 200,
                   let release = release(from: data, project: project) {
                    return release
                }
            }
        }
        let (list, listStatus) = try await fetch("releases?per_page=15", project: project)
        if listStatus == 200, let entries = try? JSONSerialization.jsonObject(with: list) as? [[String: Any]] {
            for entry in entries {
                if let data = try? JSONSerialization.data(withJSONObject: entry), let release = release(from: data, project: project) {
                    return release
                }
            }
        }
        throw EngineError("No \(project.name) build for this Mac was found on GitHub (\(project.architectureLabel)).")
    }

    /// Downloads and unpacks a release, then makes it the current engine.
    public static func install(_ release: Release, project: EngineProject = .chat,
                               progress: @escaping @Sendable (Double) -> Void) async throws -> EngineBinary {
        let engines = project.folder
        AppPaths.ensure(engines)
        let safeVersion = release.version.filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        guard !safeVersion.isEmpty else { throw EngineError("The release has an unusable version name.") }
        let archive = engines.appendingPathComponent(".download-" + release.assetName.replacingOccurrences(of: "/", with: "_"))
        let staging = engines.appendingPathComponent(".staging-\(safeVersion)", isDirectory: true)
        let target = engines.appendingPathComponent(safeVersion, isDirectory: true)
        let manager = FileManager.default
        defer {
            try? manager.removeItem(at: archive)
            try? manager.removeItem(at: staging)
        }

        let downloader = FileDownloader()
        try await downloader.download(release.downloadURL, to: archive) { written, expected in
            let total = expected > 0 ? expected : release.bytes
            if total > 0 { progress(min(1, Double(written) / Double(total))) }
        }
        if let expected = release.sha256 {
            let actual = try Checksum.sha256(of: archive)
            guard actual == expected.lowercased() else {
                throw EngineError("The engine download did not match its published checksum, so it was discarded.")
            }
        }

        try? manager.removeItem(at: staging)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        // bsdtar unpacks both .tar.gz and .zip.
        let (status, output) = try await Subprocess.run("/usr/bin/tar", ["-xf", archive.path, "-C", staging.path])
        guard status == 0 else { throw EngineError("Could not unpack the engine: \(output.suffix(300))") }

        guard let server = findServer(named: project.serverName, in: staging) else {
            throw EngineError("The download did not contain \(project.serverName).")
        }
        let relativeToStaging = String(server.standardizedFileURL.path.dropFirst(staging.standardizedFileURL.path.count + 1))
        try? manager.removeItem(at: target)
        try manager.moveItem(at: staging, to: target)

        let record = InstallRecord(version: release.version, relativePath: "\(safeVersion)/\(relativeToStaging)")
        guard JSONFile.save(record, to: recordFile(project)) else { throw EngineError("Could not record the installed engine.") }
        removeOldVersions(keeping: safeVersion, in: engines)
        return EngineBinary(url: engines.appendingPathComponent(record.relativePath), origin: .managed, version: release.version)
    }

    private static func findServer(named name: String, in directory: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return nil }
        for case let url as URL in enumerator where url.lastPathComponent == name {
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    private static func removeOldVersions(keeping version: String, in engines: URL) {
        let entries = (try? FileManager.default.contentsOfDirectory(at: engines, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for entry in entries where entry.lastPathComponent != version {
            if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                try? FileManager.default.removeItem(at: entry)
            }
        }
    }
}

enum Subprocess {
    /// Runs a tool to completion and returns its exit status and combined output.
    static func run(_ executable: String, _ arguments: [String]) async throws -> (Int32, String) {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.terminationHandler = { finished in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: (finished.terminationStatus, String(decoding: data, as: UTF8.self)))
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }
}
