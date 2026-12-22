import Foundation

public struct GenerationStats: Sendable, Equatable {
    public var tokens: Int?
    public var tokensPerSecond: Double?
    /// True when the speed was reported by the engine rather than timed from outside.
    public var isMeasuredByEngine = false
    /// True when the engine ended the reply at a length limit, before the model was done.
    public var wasCutOff = false

    public init(tokens: Int? = nil, tokensPerSecond: Double? = nil, isMeasuredByEngine: Bool = false, wasCutOff: Bool = false) {
        self.tokens = tokens
        self.tokensPerSecond = tokensPerSecond
        self.isMeasuredByEngine = isMeasuredByEngine
        self.wasCutOff = wasCutOff
    }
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

    /// How long a request may go without a word from the engine, in seconds. The engine answers one request at a time, so this
    /// takes in what it still has to write for others: a long text by a slow model takes many minutes.
    static let patience: TimeInterval = 60 * 30

    public static func stream(endpoint: EngineEndpoint, turns: [Turn], options: GenerationOptions) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: endpoint.baseURL.appendingPathComponent("v1/chat/completions"))
                    request.httpMethod = "POST"
                    request.timeoutInterval = patience
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
                    request.httpBody = try streamBody(turns: turns, options: options)

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else { throw EngineError("The engine gave no response.") }
                    guard http.statusCode == 200 else {
                        var data = Data()
                        for try await byte in bytes { data.append(byte) }
                        if let overflow = contextOverflow(in: data) { throw overflow }
                        throw EngineError(ServerSentEvents.errorMessage(in: data) ?? "The engine answered with HTTP \(http.statusCode).")
                    }

                    var stats = GenerationStats()
                    var pieces = 0
                    var firstPiece: Date?
                    var lastPiece = Date()
                    var hasEnded = false
                    for try await line in bytes.lines {
                        if ServerSentEvents.isEnd(line) { hasEnded = true }
                        for event in try ServerSentEvents.events(fromLine: line) {
                            switch event {
                            case .finished(let reported):
                                if reported.tokens != nil { stats.tokens = reported.tokens }
                                if reported.wasCutOff { stats.wasCutOff = true }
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
                    // When an engine goes down in the middle of an answer, the lines can simply stop. Half an answer is not to be taken for a whole one.
                    guard hasEnded else { throw Task.isCancelled ? CancellationError() : URLError(.networkConnectionLost) }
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

    static func streamBody(turns: [Turn], options: GenerationOptions) throws -> Data {
        var body: [String: Any] = [
            "messages": turns.map { ["role": $0.role, "content": $0.content] },
            "stream": true,
            "stream_options": ["include_usage": true],
        ]
        body.merge(options.requestFields) { _, ours in ours }
        return try JSONSerialization.data(withJSONObject: body)
    }

    /// A whole answer, for requests the app makes on its own behalf.
    public struct Completion: Sendable, Equatable {
        public var content: String
        public var reasoning: String
        public var stats: GenerationStats
    }

    /// Asks for one complete answer, without streaming.
    ///
    /// With `jsonSchema`, the engine can only produce text that matches the schema. Reasoning is
    /// switched off by default for these requests: it adds seconds and the answer is a short form.
    public static func complete(endpoint: EngineEndpoint, turns: [Turn], temperature: Double, jsonSchema: [String: Any]? = nil,
                                maxTokens: Int? = nil, allowsThinking: Bool = true, timeout: TimeInterval = 300) async throws -> Completion {
        let body = try completionBody(turns: turns, temperature: temperature, jsonSchema: jsonSchema, maxTokens: maxTokens, allowsThinking: allowsThinking)
        let data = try await post(body, to: endpoint, timeout: timeout)
        return try completion(from: data)
    }

    /// A request by the model to use one of the tools it was offered.
    public struct ToolCall: Sendable, Equatable {
        public var id: String
        public var name: String
        /// The arguments as JSON text, as the model wrote them.
        public var arguments: String

        public init(id: String, name: String, arguments: String) {
            self.id = id
            self.name = name
            self.arguments = arguments
        }

        /// The arguments as an object, or `nil` when the model did not produce complete JSON.
        public var parsedArguments: [String: Any]? {
            (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any]
        }

        /// Arguments as the model wrote them, completed when all they lack is the closing brace.
        /// Nothing else is guessed: a value that stops mid-word must not be taken for a whole one.
        static func repaired(_ text: String) -> String {
            func isObject(_ candidate: String) -> Bool {
                ((try? JSONSerialization.jsonObject(with: Data(candidate.utf8))) as? [String: Any]) != nil
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return "{}" }
            if isObject(trimmed) { return trimmed }
            if trimmed.hasSuffix("\""), isObject(trimmed + "}") { return trimmed + "}" }
            return text
        }
    }

    /// One reply in a conversation where the model may call tools.
    public struct ToolTurn {
        public var content: String
        public var reasoning: String
        public var calls: [ToolCall]
        public var stats: GenerationStats
        /// How many tokens the conversation that was sent came to, when the engine says.
        public var promptTokens: Int?
        /// True when the engine stopped the reply because it ran out of room, not because the model was done.
        public var wasCutOff: Bool

        public init(content: String, reasoning: String = "", calls: [ToolCall] = [], stats: GenerationStats = GenerationStats(),
                    promptTokens: Int? = nil, wasCutOff: Bool = false) {
            self.content = content
            self.reasoning = reasoning
            self.calls = calls
            self.stats = stats
            self.promptTokens = promptTokens
            self.wasCutOff = wasCutOff
        }

        /// This reply in the form the engine expects to see it in the conversation that follows.
        public var message: [String: Any] {
            var message: [String: Any] = ["role": "assistant", "content": content]
            if !calls.isEmpty {
                // The engine reads these arguments back as JSON and rejects the whole conversation if
                // they are not, so a call the model garbled is sent back with none.
                message["tool_calls"] = calls.map {
                    ["id": $0.id, "type": "function",
                     "function": ["name": $0.name, "arguments": $0.parsedArguments == nil ? "{}" : $0.arguments]] as [String: Any]
                }
            }
            return message
        }
    }

    /// The engine refused a conversation because it is larger than the model's context.
    public struct ContextOverflow: LocalizedError, Sendable {
        public var promptTokens: Int?
        public var contextTokens: Int?

        public init(promptTokens: Int? = nil, contextTokens: Int? = nil) {
            self.promptTokens = promptTokens
            self.contextTokens = contextTokens
        }

        public var errorDescription: String? {
            "The conversation is larger than the model's context" + (contextTokens.map { " (\($0) tokens)" } ?? "") + "."
        }
    }

    /// The engine's refusal of an over-long conversation, if that is what this error answer is.
    static func contextOverflow(in data: Data) -> ContextOverflow? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let error = object["error"] as? [String: Any],
              error["type"] as? String == "exceed_context_size_error" else { return nil }
        return ContextOverflow(promptTokens: (error["n_prompt_tokens"] as? NSNumber)?.intValue, contextTokens: (error["n_ctx"] as? NSNumber)?.intValue)
    }

    /// The message that reports a tool's result back to the model.
    public static func toolResult(_ text: String, for call: ToolCall) -> [String: Any] {
        ["role": "tool", "tool_call_id": call.id, "name": call.name, "content": text]
    }

    /// Asks for the model's next reply, offering it tools in the OpenAI function-calling form.
    public static func completeTools(endpoint: EngineEndpoint, messages: [[String: Any]], tools: [[String: Any]], temperature: Double,
                                     maxTokens: Int? = nil, allowsThinking: Bool = true) async throws -> ToolTurn {
        var body: [String: Any] = ["messages": messages, "stream": false, "temperature": temperature]
        if !tools.isEmpty { body["tools"] = tools }
        if let maxTokens { body["max_tokens"] = maxTokens }
        if !allowsThinking {
            body["reasoning_effort"] = "none"
            body["chat_template_kwargs"] = ["enable_thinking": false]
        }
        let data = try await post(try JSONSerialization.data(withJSONObject: body), to: endpoint, timeout: patience)
        return try toolTurn(from: data)
    }

    static func toolTurn(from data: Data) throws -> ToolTurn {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EngineError("The engine's answer could not be read.")
        }
        if let message = ServerSentEvents.errorMessage(in: object) { throw EngineError(message) }
        guard let choices = object["choices"] as? [[String: Any]], let message = choices.first?["message"] as? [String: Any] else {
            throw EngineError("The engine's answer held no message.")
        }
        var calls: [ToolCall] = []
        for (index, entry) in ((message["tool_calls"] as? [[String: Any]]) ?? []).enumerated() {
            guard let function = entry["function"] as? [String: Any], let name = function["name"] as? String else { continue }
            var arguments = "{}"
            if let text = function["arguments"] as? String {
                arguments = ToolCall.repaired(text)
            } else if let value = function["arguments"], JSONSerialization.isValidJSONObject(value),
                      let encoded = try? JSONSerialization.data(withJSONObject: value) {
                arguments = String(decoding: encoded, as: UTF8.self)
            }
            let id = (entry["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "call_\(index)_\(UUID().uuidString.prefix(8))"
            calls.append(ToolCall(id: id, name: name, arguments: arguments))
        }
        var stats = GenerationStats()
        if let timings = object["timings"] as? [String: Any] {
            stats.tokensPerSecond = (timings["predicted_per_second"] as? NSNumber)?.doubleValue
            stats.tokens = (timings["predicted_n"] as? NSNumber)?.intValue
            stats.isMeasuredByEngine = stats.tokensPerSecond != nil
        }
        let usage = object["usage"] as? [String: Any]
        if stats.tokens == nil { stats.tokens = (usage?["completion_tokens"] as? NSNumber)?.intValue }
        return ToolTurn(content: message["content"] as? String ?? "", reasoning: message["reasoning_content"] as? String ?? "", calls: calls, stats: stats,
                        promptTokens: (usage?["prompt_tokens"] as? NSNumber)?.intValue,
                        wasCutOff: choices.first?["finish_reason"] as? String == "length")
    }

    private static func post(_ body: Data, to endpoint: EngineEndpoint, timeout: TimeInterval) async throws -> Data {
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent("v1/chat/completions"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw EngineError("The engine gave no response.") }
        guard http.statusCode == 200 else {
            if let overflow = contextOverflow(in: data) { throw overflow }
            throw EngineError(ServerSentEvents.errorMessage(in: data) ?? "The engine answered with HTTP \(http.statusCode).")
        }
        return data
    }

    static func completionBody(turns: [Turn], temperature: Double, jsonSchema: [String: Any]?, maxTokens: Int?, allowsThinking: Bool) throws -> Data {
        var body: [String: Any] = [
            "messages": turns.map { ["role": $0.role, "content": $0.content] },
            "stream": false,
            "temperature": temperature,
        ]
        if let jsonSchema {
            body["response_format"] = ["type": "json_schema", "json_schema": ["name": "answer", "strict": true, "schema": jsonSchema]]
        }
        if let maxTokens { body["max_tokens"] = maxTokens }
        if !allowsThinking {
            // Two spellings: the first is read by the engine, the second by the model's own chat template.
            body["reasoning_effort"] = "none"
            body["chat_template_kwargs"] = ["enable_thinking": false]
        }
        // Sorted keys keep a schema's properties in a stable order, which is the order the model writes them in.
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    static func completion(from data: Data) throws -> Completion {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EngineError("The engine's answer could not be read.")
        }
        if let message = ServerSentEvents.errorMessage(in: object) { throw EngineError(message) }
        guard let choices = object["choices"] as? [[String: Any]], let message = choices.first?["message"] as? [String: Any] else {
            throw EngineError("The engine's answer held no message.")
        }
        var stats = GenerationStats()
        if let timings = object["timings"] as? [String: Any] {
            stats.tokensPerSecond = (timings["predicted_per_second"] as? NSNumber)?.doubleValue
            stats.tokens = (timings["predicted_n"] as? NSNumber)?.intValue
            stats.isMeasuredByEngine = stats.tokensPerSecond != nil
        }
        if stats.tokens == nil, let usage = object["usage"] as? [String: Any] {
            stats.tokens = (usage["completion_tokens"] as? NSNumber)?.intValue
        }
        return Completion(content: message["content"] as? String ?? "", reasoning: message["reasoning_content"] as? String ?? "", stats: stats)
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
        var stats = GenerationStats()
        if let choice = (object["choices"] as? [[String: Any]])?.first {
            if let delta = choice["delta"] as? [String: Any] {
                if let reasoning = delta["reasoning_content"] as? String, !reasoning.isEmpty { events.append(.reasoning(reasoning)) }
                if let content = delta["content"] as? String, !content.isEmpty { events.append(.content(content)) }
            }
            stats.wasCutOff = choice["finish_reason"] as? String == "length"
        }
        if let timings = object["timings"] as? [String: Any] {
            stats.tokensPerSecond = (timings["predicted_per_second"] as? NSNumber)?.doubleValue
            stats.tokens = (timings["predicted_n"] as? NSNumber)?.intValue
        }
        if stats.tokens == nil, let usage = object["usage"] as? [String: Any] {
            stats.tokens = (usage["completion_tokens"] as? NSNumber)?.intValue
        }
        if stats.tokens != nil || stats.tokensPerSecond != nil || stats.wasCutOff { events.append(.finished(stats)) }
        return events
    }

    /// Whether a line says that the answer is over.
    static func isEnd(_ line: String) -> Bool {
        guard line.hasPrefix("data:") else { return false }
        return line.dropFirst(5).trimmingCharacters(in: .whitespaces) == "[DONE]" || line.range(of: #""finish_reason"\s*:\s*""#, options: .regularExpression) != nil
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
