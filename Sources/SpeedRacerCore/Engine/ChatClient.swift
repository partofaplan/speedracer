import Foundation

public struct GenerationStats: Sendable, Equatable {
    public var tokens: Int?
    public var tokensPerSecond: Double?
    /// True when the speed was reported by the engine rather than timed from outside.
    public var isMeasuredByEngine = false
}

public enum ChatEvent: Sendable, Equatable {
    case content(String)
    case reasoning(String)
    case finished(GenerationStats)
}

/// Talks to the engine's OpenAI-compatible chat endpoint and streams the answer.
public enum ChatClient {
    public struct Turn: Sendable {
        public var role: String
        public var content: String
        public init(role: String, content: String) {
            self.role = role
            self.content = content
        }
    }

    public static func stream(endpoint: EngineEndpoint, turns: [Turn], temperature: Double) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: endpoint.baseURL.appendingPathComponent("v1/chat/completions"))
                    request.httpMethod = "POST"
                    request.timeoutInterval = 60 * 30
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
                    let body: [String: Any] = [
                        "messages": turns.map { ["role": $0.role, "content": $0.content] },
                        "stream": true,
                        "temperature": temperature,
                        "stream_options": ["include_usage": true],
                    ]
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else { throw EngineError("The engine gave no response.") }
                    guard http.statusCode == 200 else {
                        var data = Data()
                        for try await byte in bytes { data.append(byte) }
                        throw EngineError(ServerSentEvents.errorMessage(in: data) ?? "The engine answered with HTTP \(http.statusCode).")
                    }

                    var stats = GenerationStats()
                    var pieces = 0
                    var firstPiece: Date?
                    var lastPiece = Date()
                    for try await line in bytes.lines {
                        for event in try ServerSentEvents.events(fromLine: line) {
                            switch event {
                            case .finished(let reported):
                                if reported.tokens != nil { stats.tokens = reported.tokens }
                                if reported.tokensPerSecond != nil {
                                    stats.tokensPerSecond = reported.tokensPerSecond
                                    stats.isMeasuredByEngine = true
                                }
                            default:
                                pieces += 1
                                lastPiece = Date()
                                if firstPiece == nil { firstPiece = lastPiece }
                                continuation.yield(event)
                            }
                        }
                    }
                    // Engines that report no timings: time the stream, counting one token per piece.
                    if stats.tokensPerSecond == nil, let firstPiece, pieces > 1 {
                        let elapsed = lastPiece.timeIntervalSince(firstPiece)
                        if elapsed > 0.2 { stats.tokensPerSecond = Double(pieces - 1) / elapsed }
                    }
                    if stats.tokens == nil, pieces > 0 { stats.tokens = pieces }
                    continuation.yield(.finished(stats))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Decodes the lines of a streamed chat completion.
public enum ServerSentEvents {
    public static func events(fromLine line: String) throws -> [ChatEvent] {
        guard line.hasPrefix("data:") else {
            // An error can arrive as a bare JSON body or as an `error:` line.
            if line.hasPrefix("error:"), let message = errorMessage(in: Data(line.dropFirst(6).utf8)) { throw EngineError(message) }
            return []
        }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard payload != "[DONE]", let data = payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        if let message = errorMessage(in: object) { throw EngineError(message) }

        var events: [ChatEvent] = []
        if let choices = object["choices"] as? [[String: Any]], let delta = choices.first?["delta"] as? [String: Any] {
            if let reasoning = delta["reasoning_content"] as? String, !reasoning.isEmpty { events.append(.reasoning(reasoning)) }
            if let content = delta["content"] as? String, !content.isEmpty { events.append(.content(content)) }
        }
        var stats = GenerationStats()
        if let timings = object["timings"] as? [String: Any] {
            stats.tokensPerSecond = (timings["predicted_per_second"] as? NSNumber)?.doubleValue
            stats.tokens = (timings["predicted_n"] as? NSNumber)?.intValue
        }
        if stats.tokens == nil, let usage = object["usage"] as? [String: Any] {
            stats.tokens = (usage["completion_tokens"] as? NSNumber)?.intValue
        }
        if stats.tokens != nil || stats.tokensPerSecond != nil { events.append(.finished(stats)) }
        return events
    }

    static func errorMessage(in object: [String: Any]) -> String? {
        if let error = object["error"] as? [String: Any], let message = error["message"] as? String { return message }
        if let error = object["error"] as? String { return error }
        return nil
    }

    static func errorMessage(in data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]).flatMap { errorMessage(in: $0) }
    }
}
