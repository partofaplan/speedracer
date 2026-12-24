import Foundation

/// How the model writes a reply. Sent with every request, so a change applies to the next message.
public struct GenerationOptions: Codable, Equatable, Sendable {
    /// How adventurous the wording is. 0 always takes the likeliest next word.
    public var temperature: Double = 0.7
    /// Keeps the likeliest words that together make up this share of the probability. 1 switches it off.
    public var topP: Double = 0.95
    /// Keeps only this many of the likeliest words. 0 switches it off.
    public var topK: Int = 40
    /// Drops words less than this fraction as likely as the likeliest one. 0 switches it off.
    public var minP: Double = 0.05
    /// How strongly words already used are discouraged. 1 switches it off.
    public var repeatPenalty: Double = 1.0
    /// A fixed starting point for the model's random choices, so the same conversation gives the
    /// same answer. `nil` picks a new one for every reply.
    public var seed: Int?
    /// The most tokens one reply may run to, thinking included. 0 leaves the length to the model.
    public var maxTokens: Int = 0
    /// Whether a model that reasons before answering may do so.
    public var allowsThinking: Bool = true

    public init(temperature: Double = 0.7) {
        self.temperature = temperature
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = GenerationOptions()
        temperature = try container.decodeIfPresent(Double.self, forKey: .temperature) ?? fallback.temperature
        topP = try container.decodeIfPresent(Double.self, forKey: .topP) ?? fallback.topP
        topK = try container.decodeIfPresent(Int.self, forKey: .topK) ?? fallback.topK
        minP = try container.decodeIfPresent(Double.self, forKey: .minP) ?? fallback.minP
        repeatPenalty = try container.decodeIfPresent(Double.self, forKey: .repeatPenalty) ?? fallback.repeatPenalty
        seed = try container.decodeIfPresent(Int.self, forKey: .seed)
        maxTokens = try container.decodeIfPresent(Int.self, forKey: .maxTokens) ?? fallback.maxTokens
        allowsThinking = try container.decodeIfPresent(Bool.self, forKey: .allowsThinking) ?? fallback.allowsThinking
    }

    public static let maxTokenChoices = [0, 256, 512, 1024, 2048, 4096, 8192]

    /// The engine keeps its seed in 32 bits, and reads the top value as "pick one at random".
    public static let seedRange = 0...Int(UInt32.max) - 1

    /// These options as the fields of a chat request.
    var requestFields: [String: Any] {
        var fields: [String: Any] = [
            "temperature": max(0, temperature),
            "top_p": min(max(topP, 0), 1),
            "top_k": max(0, topK),
            "min_p": min(max(minP, 0), 1),
            "repeat_penalty": max(0, repeatPenalty),
        ]
        if let seed { fields["seed"] = min(max(seed, Self.seedRange.lowerBound), Self.seedRange.upperBound) }
        if maxTokens > 0 { fields["max_tokens"] = maxTokens }
        if !allowsThinking {
            // Two spellings: the first is read by the engine, the second by the model's own chat template.
            fields["reasoning_effort"] = "none"
            fields["chat_template_kwargs"] = ["enable_thinking": false]
        }
        return fields
    }
}

/// Named starting points for the word-choice settings, from steady to varied.
public enum AnswerStyle: String, CaseIterable, Identifiable, Sendable {
    case precise, balanced, creative

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .precise: return "Precise"
        case .balanced: return "Balanced"
        case .creative: return "Creative"
        }
    }

    /// What answers in this style are like, and what it suits.
    public var summary: String {
        switch self {
        case .precise: return "Steady and predictable. For facts, code and instructions."
        case .balanced: return "A little variety without wandering. For everyday questions."
        case .creative: return "Varied and less expected. For stories, names and ideas."
        }
    }

    private var values: (temperature: Double, topP: Double, topK: Int, minP: Double) {
        switch self {
        case .precise: return (0.2, 0.9, 40, 0.05)
        case .balanced: return (0.7, 0.95, 40, 0.05)
        case .creative: return (1.1, 1.0, 100, 0.02)
        }
    }

    /// Sets the word-choice settings to this style's. Everything else is left as it is.
    public func apply(to options: inout GenerationOptions) {
        (options.temperature, options.topP, options.topK, options.minP) = values
    }

    /// The style these options amount to, or `nil` when they were adjusted by hand.
    public static func matching(_ options: GenerationOptions) -> AnswerStyle? {
        // Sliders land a hair off their steps, so compare with a little slack.
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }
        return allCases.first { style in
            let values = style.values
            return close(options.temperature, values.temperature) && close(options.topP, values.topP)
                && options.topK == values.topK && close(options.minP, values.minP)
        }
    }
}

/// How the engine holds a model. Fixed when the model loads, so a change means loading it again.
public struct LoadOptions: Codable, Equatable, Sendable {
    /// Whether the model runs on the GPU. Off runs it on the CPU alone, which is several times slower.
    public var usesGPU: Bool = true
    /// CPU threads the engine works with. 0 lets it choose.
    public var threads: Int = 0
    /// Asks macOS to keep the model in memory instead of compressing or swapping it out.
    public var keepsInMemory: Bool = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        usesGPU = try container.decodeIfPresent(Bool.self, forKey: .usesGPU) ?? true
        threads = try container.decodeIfPresent(Int.self, forKey: .threads) ?? 0
        keepsInMemory = try container.decodeIfPresent(Bool.self, forKey: .keepsInMemory) ?? false
    }

    /// What to add to the engine's command line.
    var arguments: [String] {
        var arguments: [String] = []
        if !usesGPU { arguments += ["--n-gpu-layers", "0"] }
        if threads > 0 { arguments += ["--threads", String(threads)] }
        return arguments
    }

    /// What to add to the engine's environment.
    ///
    /// llama.cpp renamed its keep-in-memory switch (`--mlock` became `--load-mode`), and an engine
    /// refuses to start when given the spelling it does not know. It ignores environment variables
    /// it does not know, so both spellings go there and each build reads its own.
    var environment: [String: String] {
        keepsInMemory ? ["LLAMA_ARG_MLOCK": "1", "LLAMA_ARG_LOAD_MODE": "mmap+mlock"] : [:]
    }

    /// Thread counts worth offering on a Mac with these cores, with 0 for "let the engine choose".
    public static func threadChoices(performanceCores: Int, efficiencyCores: Int, current: Int = 0) -> [Int] {
        let total = max(1, performanceCores + efficiencyCores)
        var choices = Set([1, 2, 4, 6, 8, 10, 12, 16, 20, 24, 32].filter { $0 <= total })
        choices.formUnion([0, total])
        if performanceCores > 0 { choices.insert(performanceCores) }
        if current > 0 { choices.insert(current) }
        return choices.sorted()
    }
}
