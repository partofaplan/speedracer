import Foundation

/// The words the app cannot do without, each explained in a few plain sentences.
///
/// An info button beside a word shows its explanation, and Help → Glossary lists them all. They are written for
/// someone who has heard of running a model on their own computer and no more than that.
public enum Term: String, CaseIterable, Identifiable, Sendable {
    case model, engine, hub, tag
    case parameters, version, memory, speed, context
    case systemPrompt, thinking, wordChoice, seed
    case steps, guidance, addOn
    case workflow, automation

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .model: return "Model"
        case .engine: return "Engine"
        case .hub: return "Hub"
        case .tag: return "Tag"
        case .parameters: return "Parameters (8B, 35B)"
        case .version: return "Version (Q4_K_M, Q8_0)"
        case .memory: return "Memory a model needs"
        case .speed: return "Speed (tokens a second)"
        case .context: return "Context size"
        case .systemPrompt: return "System prompt"
        case .thinking: return "Thinking"
        case .wordChoice: return "Word choice (temperature)"
        case .seed: return "Seed"
        case .steps: return "Steps"
        case .guidance: return "Guidance"
        case .addOn: return "Add-on (LoRA)"
        case .workflow: return "Workflow"
        case .automation: return "Automation"
        }
    }

    public var explanation: String {
        switch self {
        case .model:
            return "A model is one large file that does the work: a chat model writes text, and an image model draws pictures. You download it once. After that it runs on this Mac and needs no internet."
        case .engine:
            return "The engine is the program that loads a model and runs it. SpeedRacer uses llama.cpp for chat and stable-diffusion.cpp for pictures. Both are open source, and SpeedRacer downloads them for you."
        case .hub:
            return "Models are published on sites such as Hugging Face and the Ollama library. SpeedRacer searches them, shows how each model would run on this Mac, and downloads the one you choose."
        case .tag:
            return "A tag says what a publisher made a model for. Text Generation models chat. Image-Text-to-Text models chat and can also look at pictures. Text-to-Image models draw a picture, and Image-to-Image models change one."
        case .parameters:
            return "A model's size is counted in parameters, the numbers it learned. 8B means 8 billion. More parameters usually mean better answers. They always mean more memory and slower replies."
        case .version:
            return "One model is published at several levels of compression, called quantization. The number after the Q is about how many bits are kept for each parameter. Q4 is the usual balance, Q8 is close to the original, and Q2 loses a lot. Smaller versions are faster and need less memory."
        case .memory:
            return "A model runs well only when all of it fits in this Mac's memory. SpeedRacer leaves part of the memory to macOS and your other apps, and rates each model against the rest. A model needs room for its file and for the conversation."
        case .speed:
            return "Models write in tokens, which are pieces of words. A token is about three quarters of a word, so 20 tokens a second is about 15 words a second: faster than most people read. A few tokens a second feels slow."
        case .context:
            return "The context is how much of a conversation a model keeps in mind at once, counted in tokens. 8K tokens is about 6,000 words. A larger context uses more memory."
        case .systemPrompt:
            return "Instructions the model gets before every conversation, such as “Answer briefly” or “You are a patient tutor”. Leave it empty for the model's usual behavior."
        case .thinking:
            return "Some models reason step by step before they answer. Their answers are more careful and take several times longer. A model that cannot do this ignores the setting."
        case .wordChoice:
            return "A model picks each next word from a list of likely ones. Temperature sets how readily it takes a less likely word: low is steady and predictable, high is more varied. Top-p, top-k and min-p shorten the list. A style sets all of them for you."
        case .seed:
            return "The number that decides the chance in an answer or a picture. The same seed with the same prompt and settings gives the same result, so you can change one thing and see what it does."
        case .steps:
            return "An image model draws a picture in passes, starting from noise. More steps take longer and add detail up to a point. Each model has a number it was made for: about 20 to 30 for most, and 4 to 8 for the quick ones."
        case .guidance:
            return "How strictly an image model follows the prompt. A low value leaves it freer. A high value follows the words closely and can look harsh. Some models do not use it."
        case .addOn:
            return "A small file that teaches an image model a style, a subject or a skill, such as drawing in fewer steps. It is also called a LoRA. It works only with the family of models it was made for."
        case .workflow:
            return "Steps done one after another, each by the model you choose: one model writes a prompt and the next draws it. You set a workflow up once and run it as often as you like."
        case .automation:
            return "A job a chat model does by itself, using only the folders and websites you allow. It can start when a file arrives, at a set time, or when you ask."
        }
    }
}
