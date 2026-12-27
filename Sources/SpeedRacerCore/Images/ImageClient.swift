import Foundation

/// One picture to make, or one clip.
public struct ImageRequest: Codable, Hashable, Sendable {
    public var prompt: String
    /// Things to keep out of the picture.
    public var negativePrompt: String
    public var width: Int
    public var height: Int
    public var steps: Int
    public var guidance: Double
    public var seed: Int
    /// The engine's names for how each step is taken. `nil` leaves the choice to the engine.
    public var sampler: String?
    public var scheduler: String?
    /// Guidance for models that take it as a number of their own. `guidance` is 1 for those.
    public var builtInGuidance: Double?
    /// A setting of the schedule that some families need to be given. `nil` leaves it to the engine.
    public var flowShift: Double?
    /// Add-ons applied to the picture, each at its own strength.
    public var addOns: [ImageAddOnUse] = []
    /// The earlier picture this one starts from, when it starts from one.
    public var basis: ImageBasis?
    /// For a clip: how many frames it has and how many are shown a second. `nil` for a picture.
    public var frames: Int?
    public var fps: Int?
    /// The noise level each step starts from, for a few-step model that was trained on particular ones. `nil` leaves the schedule to the engine.
    public var sigmas: [Double]?
    /// The picture whose pose this one is held to, when it is held to one.
    public var pose: ImagePose?

    public init(prompt: String, negativePrompt: String = "", width: Int, height: Int, steps: Int, guidance: Double, seed: Int,
                sampler: String? = nil, scheduler: String? = nil) {
        self.prompt = prompt
        self.negativePrompt = negativePrompt
        self.width = width
        self.height = height
        self.steps = steps
        self.guidance = guidance
        self.seed = seed
        self.sampler = sampler
        self.scheduler = scheduler
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        prompt = try container.decode(String.self, forKey: .prompt)
        negativePrompt = try container.decodeIfPresent(String.self, forKey: .negativePrompt) ?? ""
        width = try container.decode(Int.self, forKey: .width)
        height = try container.decode(Int.self, forKey: .height)
        steps = try container.decode(Int.self, forKey: .steps)
        guidance = try container.decode(Double.self, forKey: .guidance)
        seed = try container.decode(Int.self, forKey: .seed)
        sampler = try container.decodeIfPresent(String.self, forKey: .sampler)
        scheduler = try container.decodeIfPresent(String.self, forKey: .scheduler)
        builtInGuidance = try container.decodeIfPresent(Double.self, forKey: .builtInGuidance)
        flowShift = try container.decodeIfPresent(Double.self, forKey: .flowShift)
        // Pictures made before there were add-ons have no list of them.
        addOns = try container.decodeIfPresent([ImageAddOnUse].self, forKey: .addOns) ?? []
        basis = try container.decodeIfPresent(ImageBasis.self, forKey: .basis)
        frames = try container.decodeIfPresent(Int.self, forKey: .frames)
        fps = try container.decodeIfPresent(Int.self, forKey: .fps)
        sigmas = try container.decodeIfPresent([Double].self, forKey: .sigmas)
        pose = try container.decodeIfPresent(ImagePose.self, forKey: .pose)
    }

    /// The size of one picture, or of one frame of a clip.
    public var megapixels: Double { Double(width * height) / 1_000_000 }

    public var isClip: Bool { frames != nil }

    /// How long the clip plays for. `nil` for a picture.
    public var clipSeconds: Double? {
        guard let frames, let fps, fps > 0 else { return nil }
        return Double(frames) / Double(fps)
    }

    /// How much there is to draw, for comparing one request with another of the same model: the pixels of a picture,
    /// or of a clip as the model holds it while drawing, which is one frame in four.
    public var workload: Double { megapixels * Double(frames.map { ClipLength.heldFrames(of: $0) } ?? 1) }

    /// A seed for a picture that should not repeat an earlier one.
    public static func randomSeed() -> Int { Int.random(in: ImageSettings.seedRange) }
}

/// A pose the next picture is held to: the people in it stand, sit or lie as the people in an earlier picture do, or as a
/// figure does that was set to a pose put in words. Nothing else of a picture is used. See `PoseSketch` and `PoseDescription`.
public struct ImagePose: Codable, Hashable, Sendable {
    /// The picture in the gallery the pose is taken from. For a pose that was described, an id that no picture has.
    public var pictureID: UUID
    /// How firmly the model is held to it, from 0 to 1.
    public var strength: Double
    /// The pose as it was described, when it is not taken from a picture.
    public var described: PoseDescription?
    /// The words a chat model set that pose from, when one did.
    public var words: String?

    /// Firm enough that the pose is the one asked for, and loose enough that the prompt still has its say about the rest.
    public static let usualStrength = 0.8
    /// Below this the model mostly goes its own way; at 1 it follows the drawing over the prompt.
    public static let strengthRange = 0.4...1.0

    public init(pictureID: UUID, strength: Double = ImagePose.usualStrength) {
        self.pictureID = pictureID
        self.strength = min(max(strength, Self.strengthRange.lowerBound), Self.strengthRange.upperBound)
    }

    /// A pose that was described, in words a chat model read or by hand.
    public init(described: PoseDescription, words: String? = nil, strength: Double = ImagePose.usualStrength) {
        self.init(pictureID: UUID(), strength: strength)
        self.described = described
        let words = words?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.words = words.isEmpty ? nil : words
    }

    /// "held to the pose of an earlier picture", for the facts under a picture.
    public var summary: String {
        let pose = described.map { "held to a pose that was described (\($0.summary.prefix(1).lowercased() + $0.summary.dropFirst()))" }
            ?? "held to the pose of an earlier picture"
        return strength == Self.usualStrength ? pose : "\(pose), firmness \(String(format: "%g", (strength * 100).rounded() / 100))"
    }
}

/// Where a picture has got to.
public struct ImageProgress: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        /// Waiting for the engine, or for the model's weights to be read.
        case loading
        case readingPrompt
        /// Taking in the picture the new one starts from.
        case studyingPicture
        case drawing(step: Int, of: Int)
        /// Turning the finished result into pixels.
        case finishing
    }

    public var stage: Stage

    public init(stage: Stage) { self.stage = stage }

    public var label: String { label(isClip: false) }

    public func label(isClip: Bool) -> String {
        switch stage {
        case .loading: return "Loading the model…"
        case .readingPrompt: return "Reading the prompt…"
        case .studyingPicture: return "Looking at the starting picture…"
        case .drawing(let step, let total): return "Step \(step) of \(total)"
        // A clip's frames are turned into pixels a few at a time, which takes far longer than one picture does.
        case .finishing: return isClip ? "Turning the clip into frames…" : "Finishing the picture…"
        }
    }

    /// How far along the whole job is, when that can be said.
    public var fraction: Double? {
        if case .drawing(let step, let total) = stage, total > 0 { return min(1, Double(step) / Double(total)) }
        if case .finishing = stage { return 1 }
        return nil
    }
}

/// A finished picture or clip and how long it took.
public struct ImageResult: Equatable, Sendable {
    /// The picture as a PNG file. For a clip, its first frame.
    public var png: Data
    /// The whole job, from being accepted to the picture being ready, loading included.
    public var seconds: Double
    /// The drawing steps alone.
    public var drawingSeconds: Double
    /// The clip, when one was asked for.
    public var clip: Clip?

    public init(png: Data, seconds: Double, drawingSeconds: Double, clip: Clip? = nil) {
        self.png = png
        self.seconds = seconds
        self.drawingSeconds = drawingSeconds
        self.clip = clip
    }
}

public enum ImageEvent: Equatable, Sendable {
    case progress(ImageProgress)
    /// A rough look at the picture so far, as a PNG.
    case preview(Data)
    case finished(ImageResult)
}

/// Talks to the image engine: hands it a picture to make, follows it, and can call it off.
public enum ImageClient {
    /// Makes one picture, or one clip when the request has a number of frames. Ending the stream early calls the job off.
    ///
    /// `basisPNG` is the picture `request.basis` starts from. A request with a basis and no picture is refused.
    ///
    /// `files` says which model the engine holds. With it, a picture that keeps another's look with an SDXL model, or is
    /// held to a pose (`posePNG` is the drawing of it), is asked for as a program. See `ImageScript`.
    public static func generate(endpoint: EngineEndpoint, request: ImageRequest, basisPNG: Data? = nil, posePNG: Data? = nil,
                                files: ImageModelFiles? = nil, previews: Bool = true) -> AsyncThrowingStream<ImageEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var jobID: String?
                do {
                    let body: Data, path: String
                    if let files, ImageScript.isNeeded(for: request, family: files.family) {
                        let script = try ImageScript(request: request, family: files.family, files: ImageScript.Files(model: files.model),
                                                     basisPNG: basisPNG, posePNG: posePNG)
                        (body, path) = (try script.body(previews: previews), "sdcpp/v1/dgl/jobs")
                    } else {
                        guard request.pose == nil else { throw EngineError("This model cannot follow a pose. Clear the pose, or choose an SDXL model.") }
                        (body, path) = (try submissionBody(request, basisPNG: basisPNG, previews: previews), request.isClip ? "sdcpp/v1/vid_gen" : "sdcpp/v1/img_gen")
                    }
                    let accepted = try await send(body, to: path, endpoint: endpoint)
                    let job = try status(from: accepted)
                    jobID = job.id

                    var lastProgress: ImageProgress?
                    var lastPreview: String?
                    var drawingSeconds = 0.0
                    while true {
                        try Task.checkCancellation()
                        let current = try status(from: try await send(nil, to: "sdcpp/v1/jobs/\(job.id)", endpoint: endpoint))
                        if let progress = current.progress, progress != lastProgress {
                            lastProgress = progress
                            continuation.yield(.progress(progress))
                        }
                        if let seconds = current.drawingSeconds { drawingSeconds = max(drawingSeconds, seconds) }
                        if let preview = current.previewKey, preview != lastPreview, let data = current.preview {
                            lastPreview = preview
                            continuation.yield(.preview(data))
                        }
                        switch current.outcome {
                        case .running:
                            try await Task.sleep(for: .milliseconds(250))
                        case .completed(let made):
                            if request.isClip {
                                // The engine hands a clip over as a run of JPEG frames. The MP4 is made here.
                                let began = Date()
                                let clip = try await Clip.make(fromAVI: made)
                                continuation.yield(.finished(ImageResult(png: clip.poster, seconds: current.seconds + Date().timeIntervalSince(began),
                                                                         drawingSeconds: drawingSeconds, clip: clip)))
                            } else {
                                continuation.yield(.finished(ImageResult(png: withoutNotes(made), seconds: current.seconds, drawingSeconds: drawingSeconds)))
                            }
                            continuation.finish()
                            return
                        case .failed(let message):
                            throw EngineError(message)
                        case .cancelled:
                            throw CancellationError()
                        }
                    }
                } catch {
                    // The engine keeps working on a job nobody is waiting for unless it is told to stop.
                    if let jobID, error is CancellationError || Task.isCancelled {
                        Task.detached { _ = try? await send(Data(), to: "sdcpp/v1/jobs/\(jobID)/cancel", endpoint: endpoint) }
                    }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func submissionBody(_ request: ImageRequest, basisPNG: Data? = nil, previews: Bool) throws -> Data {
        var guidance: [String: Any] = ["txt_cfg": request.guidance]
        if let builtIn = request.builtInGuidance { guidance["distilled_guidance"] = builtIn }
        var sampling: [String: Any] = [
            "sample_steps": max(1, request.steps),
            "guidance": guidance,
        ]
        if let sampler = request.sampler { sampling["sample_method"] = sampler }
        if let scheduler = request.scheduler { sampling["scheduler"] = scheduler }
        if let shift = request.flowShift { sampling["flow_shift"] = shift }
        if let sigmas = request.sigmas, !sigmas.isEmpty { sampling["custom_sigmas"] = sigmas }
        if let frames = request.frames { return try clipBody(request, frames: frames, sampling: sampling, basisPNG: basisPNG, previews: previews) }
        var body: [String: Any] = [
            "prompt": request.prompt,
            "negative_prompt": request.negativePrompt,
            "width": request.width,
            "height": request.height,
            "seed": request.seed,
            "batch_count": 1,
            "sample_params": sampling,
            // A rough picture read straight from the unfinished result: nearly free, unlike decoding it properly.
            "preview": previews ? "proj" : "none",
            "preview_interval": 1,
            "output_format": "png",
            // The engine would otherwise write the prompt and the model's path on this Mac into every
            // picture, where they travel with it when it is shared. The app keeps them beside the file.
            "embed_image_metadata": false,
        ]
        // The engine takes add-ons as a list of its own, and does not read them out of the prompt.
        if !request.addOns.isEmpty {
            body["lora"] = request.addOns.map { ["path": $0.path, "multiplier": $0.strength] as [String: Any] }
        }
        if let basis = request.basis {
            guard let basisPNG, !basisPNG.isEmpty else { throw EngineError("The picture to start from could not be read.") }
            let picture = basisPNG.base64EncodedString()
            switch basis.use {
            case .keep:
                // Shown to the model beside the prompt. It draws a whole new picture, of any shape.
                body["ref_images"] = [picture]
            case .redraw:
                // The engine starts from this picture with noise added, and skips the steps that noise replaces.
                body["init_image"] = picture
                body["strength"] = basis.change
            case .begin:
                // Only a clip begins with a picture.
                throw EngineError("A picture cannot be made this way from another. Choose how the starting picture is used.")
            }
        }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    /// What the engine is asked for a clip. It takes most of what it does for a picture, under a request of its own.
    private static func clipBody(_ request: ImageRequest, frames: Int, sampling: [String: Any], basisPNG: Data?, previews: Bool) throws -> Data {
        var body: [String: Any] = [
            "prompt": request.prompt,
            "negative_prompt": request.negativePrompt,
            "width": request.width,
            "height": request.height,
            "seed": request.seed,
            "video_frames": max(1, frames),
            "fps": max(1, request.fps ?? 16),
            "sample_params": sampling,
            "preview": previews ? "proj" : "none",
            "preview_interval": 1,
            // A run of JPEG frames, at the engine's best quality. `Clip` makes the video file from them.
            "output_format": "avi",
            "output_compression": 100,
        ]
        if let basis = request.basis {
            guard basis.use == .begin else { throw EngineError("A clip can only begin with a picture, not be drawn over one.") }
            guard let basisPNG, !basisPNG.isEmpty else { throw EngineError("The picture to start from could not be read.") }
            // The clip's first frame.
            body["init_image"] = basisPNG.base64EncodedString()
        }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    /// What one answer about a job says.
    struct JobStatus {
        enum Outcome: Equatable {
            case running
            case completed(Data)
            case failed(String)
            case cancelled
        }

        var id: String
        var outcome: Outcome
        var progress: ImageProgress?
        /// How long the drawing steps have taken, while they are the current stage.
        var drawingSeconds: Double?
        /// Changes whenever there is a newer preview.
        var previewKey: String?
        var preview: Data?
        var seconds: Double
    }

    static func status(from data: Data) throws -> JobStatus {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = object["id"] as? String else {
            throw EngineError("The image engine's answer could not be read.")
        }
        var status = JobStatus(id: id, outcome: .running, seconds: 0)
        let progress = object["progress"] as? [String: Any]
        let stage = progress?["stage"] as? String ?? ""
        let completed = (progress?["completed"] as? NSNumber)?.intValue
        let total = (progress?["total"] as? NSNumber)?.intValue
        status.seconds = ((progress?["elapsed_ms"] as? NSNumber)?.doubleValue ?? 0) / 1000
        switch stage {
        case "sampling":
            // Before the first step is done, the engine is still reading the weights it is about to use.
            if let completed, let total, total > 0 {
                status.progress = ImageProgress(stage: .drawing(step: min(completed + 1, total), of: total))
                status.drawingSeconds = ((progress?["stage_elapsed_ms"] as? NSNumber)?.doubleValue ?? 0) / 1000
            } else {
                status.progress = ImageProgress(stage: .loading)
            }
        // The engine reports the newer families' prompt reading, and their first step, as getting ready.
        case "conditioning", "preparing": status.progress = ImageProgress(stage: .readingPrompt)
        // Reported only when a picture was handed over to start from.
        case "vae_encode": status.progress = ImageProgress(stage: .studyingPicture)
        case "vae_decode", "encoding", "upscaling": status.progress = ImageProgress(stage: .finishing)
        case "": break
        default: status.progress = ImageProgress(stage: .loading)
        }
        if let preview = object["preview"] as? [String: Any], let encoded = preview["b64_json"] as? String, !encoded.isEmpty {
            status.previewKey = "\((preview["pass"] as? NSNumber)?.intValue ?? 0)/\((preview["step"] as? NSNumber)?.intValue ?? 0)/\(encoded.count)"
            status.preview = Data(base64Encoded: encoded)
        }

        switch object["status"] as? String {
        case "completed":
            // A picture comes as the first of a list, under one name from an ordinary request and under another from a
            // program. A clip comes as one file, straight in the result.
            let result = object["result"] as? [String: Any]
            let images = result?["images"] as? [[String: Any]] ?? result?["media"] as? [[String: Any]]
            guard let encoded = images?.first?["b64_json"] as? String ?? result?["b64_json"] as? String,
                  let made = Data(base64Encoded: encoded), !made.isEmpty else {
                throw EngineError("The image engine finished without a picture.")
            }
            status.outcome = .completed(made)
        case "failed":
            let message = (object["error"] as? [String: Any])?["message"] as? String
            status.outcome = .failed(friendly(message ?? "The image engine could not make the picture."))
        case "cancelled":
            status.outcome = .cancelled
        default:
            break
        }
        return status
    }

    /// A PNG without the notes written into it, pixel for pixel the same.
    ///
    /// The engine writes the program a picture was made by into the picture, and in it where the model and the helper
    /// files are on this Mac, with the name of the user's home folder. Its switch against that (`--disable-image-metadata`)
    /// made no difference to a program's picture when tried with build 1281. An ordinary picture has none to take out.
    static func withoutNotes(_ png: Data) -> Data {
        let bytes = [UInt8](png)
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard bytes.count > 8, Array(bytes[0..<8]) == signature else { return png }
        var kept = signature
        var index = 8, dropped = false
        while index + 12 <= bytes.count {
            let length = Int(bytes[index]) << 24 | Int(bytes[index + 1]) << 16 | Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            let end = index + 12 + length
            // A file that does not add up is left as it came.
            guard end <= bytes.count else { return png }
            let kind = String(decoding: bytes[(index + 4)..<(index + 8)], as: UTF8.self)
            if ["tEXt", "zTXt", "iTXt"].contains(kind) { dropped = true } else { kept += bytes[index..<end] }
            index = end
        }
        return dropped && index == bytes.count ? Data(kept) : png
    }

    /// Says an engine failure in terms of what to do about it, where that is known.
    static func friendly(_ message: String) -> String {
        let lowered = message.lowercased()
        if lowered.contains("has no matching model weights") {
            // The engine names the file in quotes: "LoRA '/path/to/file.safetensors' has no matching model weights".
            let quoted = message.split(separator: "'").dropFirst().first.map(String.init) ?? ""
            let name = ((quoted as NSString).lastPathComponent as NSString).deletingPathExtension
            return "\(name.isEmpty ? "An add-on" : "The add-on “\(name)”") was made for a different kind of model, so this one cannot use it. Turn it off under Add-ons and try again."
        }
        if lowered.contains("lora has no") {
            return "One of the add-ons that are turned on is laid out in a way the image engine does not read. Turn add-ons off one at a time under Add-ons to find it."
        }
        if lowered.contains("out of memory") || lowered.contains("failed to allocate") || lowered.contains("alloc") && lowered.contains("fail") {
            return "The image engine ran out of memory. Try a smaller picture, or a smaller version of the model. (\(message))"
        }
        return "The image engine could not make the picture: \(message)"
    }

    /// `body` nil asks with GET; anything else is posted.
    private static func send(_ body: Data?, to path: String, endpoint: EngineEndpoint) async throws -> Data {
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent(path))
        request.timeoutInterval = 60
        request.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw EngineError("The image engine gave no response.") }
        guard (200..<300).contains(http.statusCode) else {
            throw EngineError(ServerSentEvents.errorMessage(in: data).map(friendly) ?? "The image engine answered with HTTP \(http.statusCode).")
        }
        return data
    }
}
