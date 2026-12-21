import Foundation

/// One picture to make.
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

    public var megapixels: Double { Double(width * height) / 1_000_000 }

    /// A seed for a picture that should not repeat an earlier one.
    public static func randomSeed() -> Int { Int.random(in: ImageSettings.seedRange) }
}

/// Where a picture has got to.
public struct ImageProgress: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        /// Waiting for the engine, or for the model's weights to be read.
        case loading
        case readingPrompt
        case drawing(step: Int, of: Int)
        /// Turning the finished result into pixels.
        case finishing
    }

    public var stage: Stage

    public init(stage: Stage) { self.stage = stage }

    public var label: String {
        switch stage {
        case .loading: return "Loading the model…"
        case .readingPrompt: return "Reading the prompt…"
        case .drawing(let step, let total): return "Step \(step) of \(total)"
        case .finishing: return "Finishing the picture…"
        }
    }

    /// How far along the whole job is, when that can be said.
    public var fraction: Double? {
        if case .drawing(let step, let total) = stage, total > 0 { return min(1, Double(step) / Double(total)) }
        if case .finishing = stage { return 1 }
        return nil
    }
}

/// A finished picture and how long it took.
public struct ImageResult: Equatable, Sendable {
    /// The picture as a PNG file.
    public var png: Data
    /// The whole job, from being accepted to the picture being ready, loading included.
    public var seconds: Double
    /// The drawing steps alone.
    public var drawingSeconds: Double
}

public enum ImageEvent: Equatable, Sendable {
    case progress(ImageProgress)
    /// A rough look at the picture so far, as a PNG.
    case preview(Data)
    case finished(ImageResult)
}

/// Talks to the image engine: hands it a picture to make, follows it, and can call it off.
public enum ImageClient {
    /// Makes one picture. Ending the stream early calls the job off.
    public static func generate(endpoint: EngineEndpoint, request: ImageRequest, previews: Bool = true) -> AsyncThrowingStream<ImageEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var jobID: String?
                do {
                    let accepted = try await send(try submissionBody(request, previews: previews), to: "sdcpp/v1/img_gen", endpoint: endpoint)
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
                        case .completed(let png):
                            continuation.yield(.finished(ImageResult(png: png, seconds: current.seconds, drawingSeconds: drawingSeconds)))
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

    static func submissionBody(_ request: ImageRequest, previews: Bool) throws -> Data {
        var guidance: [String: Any] = ["txt_cfg": request.guidance]
        if let builtIn = request.builtInGuidance { guidance["distilled_guidance"] = builtIn }
        var sampling: [String: Any] = [
            "sample_steps": max(1, request.steps),
            "guidance": guidance,
        ]
        if let sampler = request.sampler { sampling["sample_method"] = sampler }
        if let scheduler = request.scheduler { sampling["scheduler"] = scheduler }
        let body: [String: Any] = [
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
            let images = (object["result"] as? [String: Any])?["images"] as? [[String: Any]]
            guard let encoded = images?.first?["b64_json"] as? String, let png = Data(base64Encoded: encoded), !png.isEmpty else {
                throw EngineError("The image engine finished without a picture.")
            }
            status.outcome = .completed(png)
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

    /// Says an engine failure in terms of what to do about it, where that is known.
    static func friendly(_ message: String) -> String {
        let lowered = message.lowercased()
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
