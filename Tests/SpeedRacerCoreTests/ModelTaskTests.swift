import Foundation
import Testing
@testable import SpeedRacerCore

@Suite struct ModelTaskTests {
    /// Every tag Hugging Face had in December 2026, with the name its own pages give it.
    private static let hubLabels = [
        "any-to-any": "Any-to-Any", "audio-classification": "Audio Classification", "audio-text-to-text": "Audio-Text-to-Text",
        "audio-to-audio": "Audio-to-Audio", "automatic-speech-recognition": "Automatic Speech Recognition", "depth-estimation": "Depth Estimation",
        "document-question-answering": "Document Question Answering", "feature-extraction": "Feature Extraction", "fill-mask": "Fill-Mask",
        "image-classification": "Image Classification", "image-feature-extraction": "Image Feature Extraction", "image-segmentation": "Image Segmentation",
        "image-text-to-image": "Image-Text-to-Image", "image-text-to-text": "Image-Text-to-Text", "image-text-to-video": "Image-Text-to-Video",
        "image-to-3d": "Image-to-3D", "image-to-image": "Image-to-Image", "image-to-text": "Image-to-Text", "image-to-video": "Image-to-Video",
        "keypoint-detection": "Keypoint Detection", "mask-generation": "Mask Generation", "object-detection": "Object Detection",
        "question-answering": "Question Answering", "reinforcement-learning": "Reinforcement Learning", "sentence-similarity": "Sentence Similarity",
        "summarization": "Summarization", "table-question-answering": "Table Question Answering", "tabular-classification": "Tabular Classification",
        "tabular-regression": "Tabular Regression", "text-classification": "Text Classification", "text-generation": "Text Generation",
        "text-ranking": "Text Ranking", "text-to-3d": "Text-to-3D", "text-to-image": "Text-to-Image", "text-to-speech": "Text-to-Speech",
        "text-to-video": "Text-to-Video", "token-classification": "Token Classification", "translation": "Translation",
        "unconditional-image-generation": "Unconditional Image Generation", "video-classification": "Video Classification",
        "video-text-to-text": "Video-Text-to-Text", "video-to-video": "Video-to-Video", "visual-document-retrieval": "Visual Document Retrieval",
        "visual-question-answering": "Visual Question Answering", "zero-shot-classification": "Zero-Shot Classification",
        "zero-shot-image-classification": "Zero-Shot Image Classification", "zero-shot-object-detection": "Zero-Shot Object Detection",
    ]

    @Test func tagsAreNamedTheWayTheHubNamesThem() {
        #expect(Self.hubLabels.count == 47)
        for (tag, label) in Self.hubLabels { #expect(ModelTask(tag)?.label == label) }
        // One that comes along later still reads well.
        #expect(ModelTask("text-to-hologram")?.label == "Text-to-Hologram" && ModelTask("poem-ranking")?.label == "Poem Ranking")
    }

    @Test func aTagIsReadWhateverItsCaseAndAnEmptyOneIsNone() {
        #expect(ModelTask(" Image-To-Image\n") == .imageToImage)
        #expect(ModelTask(nil) == nil && ModelTask("") == nil && ModelTask(" \n") == nil)
    }

    @Test func aTagIsKeptAsABareWord() throws {
        let tags: [ModelTask] = [.textGeneration, .imageToImage]
        let data = try JSONEncoder().encode(tags)
        #expect(String(decoding: data, as: UTF8.self) == #"["text-generation","image-to-image"]"#)
        #expect(try JSONDecoder().decode([ModelTask].self, from: data) == tags)
    }

    @Test func aTagSaysWhatAModelIsGoodForHere() throws {
        for task in [ModelTask.textGeneration, .imageTextToText, .anyToAny, .translation, .summarization, .questionAnswering] { #expect(task.canWrite, "\(task.tag)") }
        for tag in ["text-to-image", "image-to-image", "image-to-text", "text-to-speech", "feature-extraction", "automatic-speech-recognition"] {
            #expect(try !#require(ModelTask(tag)).canWrite, "\(tag)")
        }
        // A tag this version has not heard of does not rule a model out.
        let later = try #require(ModelTask("text-to-hologram"))
        #expect(later.canWrite && later.use == .none && later.explanation == nil && later.useNote == nil)
        #expect(ModelTask.imageTextToText.use == .textOnly && ModelTask.imageToText.use == .poorFit && ModelTask.imageTextToImage.use == .pictures)
        // Whatever a list can be narrowed to is explained, and can be chatted with after a fashion.
        for task in ModelTask.textFilters { #expect(task.explanation != nil && task.use != .none && task.use != .pictures, "\(task.tag)") }
        // The models looked for on behalf of a step can do the step.
        for kind in WorkflowStep.Kind.allCases {
            let isPicture = kind.output == .picture
            #expect(!kind.tasks.isEmpty && kind.tasks.allSatisfy { isPicture ? $0.use == .pictures : $0.canWrite }, "\(kind)")
        }
    }

    @Test func recordsFromBeforeTagsWereKeptStillLoad() throws {
        let old = Data(#"{"name": "Old Model", "source": "Hugging Face", "parameterCount": 8000000000}"#.utf8)
        let record = try JSONDecoder().decode(DownloadRecord.self, from: old)
        #expect(record.name == "Old Model" && record.task == nil && record.isTaskKnown == nil)

        // A record without a tag says nothing about tags, which is what an older version of the app wrote and reads.
        let image = ImageDownloadRecord(name: "Old Picture Model", source: "Hugging Face", spec: ImageModelSpec(bytes: 4, family: .zImage))
        let data = try JSONEncoder().encode(image)
        #expect(!String(decoding: data, as: UTF8.self).contains("ask"))
        #expect(try JSONDecoder().decode(ImageDownloadRecord.self, from: data).task == nil)
        let tagged = ImageDownloadRecord(name: "New", source: "Hugging Face", spec: image.spec, task: .imageToImage, isTaskKnown: true)
        let again = try JSONDecoder().decode(ImageDownloadRecord.self, from: JSONEncoder().encode(tagged))
        #expect(again.task == .imageToImage && again.isTaskKnown == true)
    }

    @Test func aDownloadPathSaysWhichModelAFileIs() {
        #expect(TagLookup.modelID(inPath: "Hugging Face/owner/model-GGUF/model-Q4.gguf") == "owner/model-GGUF")
        // Files put there by hand are in folders of any depth, and names on a hub have no spaces.
        for path in ["model.gguf", "owner/model/model.gguf", "Hub/owner/model/quant/model.gguf", "Hub/My Models/model/model.gguf", "Hub/owner/A Model/model.gguf"] {
            #expect(TagLookup.modelID(inPath: path) == nil, "\(path)")
        }
    }
}

/// What is asked of a hub, and what is made of its answers. A web server on this Mac stands in for the hub.
@Suite struct TagSearchTests {
    private func hub(_ server: LocalServer) -> HuggingFaceRepository {
        HuggingFaceRepository(config: RepositoryConfig(name: "Test Hub", kind: .huggingFace, location: "http://127.0.0.1:\(server.port)/"))
    }

    /// The fields of a request's address, with those given more than once in one list.
    private func query(_ request: LocalServer.Request) -> [String: [String]] {
        let items = URLComponents(string: "http://127.0.0.1" + request.path)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, [$0.value ?? ""]) }, uniquingKeysWith: +)
    }

    @Test func chatModelsComeWithTheirTagsAndCanBeNarrowedToOne() async throws {
        // The answer of a mirror that takes no notice of what the list should be narrowed to.
        let server = try await LocalServer { _ in
            (200, ["Content-Type": "application/json"], """
                [{"id": "one/reader-8B-GGUF", "pipeline_tag": "image-text-to-text", "gguf": {"architecture": "qwen3vl"}},
                 {"id": "two/writer-8B-GGUF", "pipeline_tag": "text-generation", "gguf": {"architecture": "llama"}},
                 {"id": "three/untagged-8B-GGUF", "gguf": {"architecture": "llama"}},
                 {"id": "four/painter-GGUF", "pipeline_tag": "text-to-image"},
                 {"id": "five/mistagged-painter-GGUF", "pipeline_tag": "image-text-to-text", "gguf": {"architecture": "flux"}},
                 {"id": "six/untagged-listener-GGUF", "gguf": {"architecture": "whisper"}}]
                """)
        }
        let everything = try await hub(server).search("8b")
        #expect(everything.map(\.id) == ["one/reader-8B-GGUF", "two/writer-8B-GGUF", "three/untagged-8B-GGUF"])
        #expect(everything.map(\.task) == [.imageTextToText, .textGeneration, nil])
        let readers = try await hub(server).search("8b", task: .imageTextToText)
        #expect(readers.map(\.id) == ["one/reader-8B-GGUF"])

        let asked = server.requests.map(query)
        #expect(asked.count == 2)
        #expect(asked.allSatisfy { $0["expand[]"]?.contains("pipeline_tag") == true && $0["filter"] == ["gguf"] && $0["search"] == ["8b"] })
        #expect(asked.first?["pipeline_tag"] == nil && asked.last?["pipeline_tag"] == ["image-text-to-text"])
    }

    @Test func aModelThatCannotChatIsLeftOutHoweverItIsTagged() async throws {
        let server = try await LocalServer { _ in
            (200, [:], """
                [{"id": "a/chat-8B-GGUF", "pipeline_tag": "text-generation"},
                 {"id": "b/translator-for-another-program", "pipeline_tag": "translation"},
                 {"id": "c/translator-that-chats-7B-GGUF", "pipeline_tag": "translation", "gguf": {"architecture": "hunyuan-dense"}},
                 {"id": "d/translator-of-words-GGUF", "pipeline_tag": "text-generation", "gguf": {"architecture": "m2m100"}},
                 {"id": "e/films-GGUF", "pipeline_tag": "image-text-to-video"},
                 {"id": "f/chats-about-films-GGUF", "pipeline_tag": "image-text-to-video", "gguf": {"architecture": "qwen3vl"}},
                 {"id": "g/several-models", "gguf": {"architecture": "bert"}},
                 {"id": "h/embedding-models-GGUF", "pipeline_tag": "text-generation", "gguf": {"architecture": "bert"}},
                 {"id": "i/sorting-models-GGUF", "pipeline_tag": "text-classification", "gguf": {"architecture": "modern-bert"}}]
                """)
        }
        // The hub does not name the network of every chat model, some of the most downloaded among them. Translators and film models
        // are often packed for other programs, so of those it has to.
        let browsed = try await hub(server).search("")
        #expect(browsed.map(\.name) == ["chat-8B-GGUF", "translator-that-chats-7B-GGUF", "chats-about-films-GGUF"])
        // The hub names the network of one file. In a repository of several models that may be a small one for searching, so a search by name lists it,
        // unless its own name or tag says that this is what it is for.
        #expect(try await hub(server).search("models").map(\.name) == browsed.map(\.name) + ["several-models"])
    }

    @Test func filesThatDoNotNameTheirNetworkAreNotOffered() async throws {
        /// The start of a GGUF file whose only fact is the name of its network, or which has none at all.
        func header(naming network: String?) -> String {
            func number(_ value: Int, bytes: Int) -> String { String(UnicodeScalar(UInt8(value))) + String(repeating: "\0", count: bytes - 1) }
            let start = "GGUF" + number(3, bytes: 4) + number(0, bytes: 8) + number(network == nil ? 0 : 1, bytes: 8)
            guard let network else { return start }
            return start + number(20, bytes: 8) + "general.architecture" + number(8, bytes: 4) + number(network.utf8.count, bytes: 8) + network
        }
        let (named, bare) = (header(naming: "llama"), header(naming: nil))
        let server = try await LocalServer { request in
            let isMixed = request.path.contains("mixed")
            if request.path.contains("/tree/main") {
                let files = ["model-q4k.gguf", "model-q6k.gguf"] + (isMixed ? ["model-Q8_0.gguf"] : [])
                return (200, [:], "[" + files.enumerated().map { #"{"type": "file", "path": "\#($1)", "size": \#(2_000_000_000 + $0)}"# }.joined(separator: ",") + "]")
            }
            return (206, [:], request.path.contains("Q8_0") ? named : bare)
        }
        let hub = hub(server)
        func detail(_ name: String) async throws -> ModelDetail { try await hub.detail(of: RepoModel(id: "owner/\(name)", repositoryID: hub.config.id, name: name, author: "owner")) }
        let mixed = try await detail("mixed")
        #expect(mixed.variants.map(\.label) == ["model-Q8_0"] && mixed.skippedFiles == 2 && mixed.note == nil && mixed.model.architecture == "llama")
        // When none is left, it says why.
        let foreign = try await detail("foreign")
        #expect(foreign.variants.isEmpty && foreign.skippedFiles == 2 && foreign.note?.contains("another program") == true)
    }

    @Test func oneModelsTagIsAskedForAndEveryAnswerUnderstood() async throws {
        let server = try await LocalServer { request in
            let path = request.path.components(separatedBy: "?")[0]
            switch path {
            case "/api/models/owner/tagged": return (200, [:], #"{"id": "owner/tagged", "pipeline_tag": "text-generation"}"#)
            case "/api/models/owner/plain": return (200, [:], #"{"id": "owner/plain"}"#)
            case "/api/models/owner/renamed": return (307, ["Location": "/api/models/owner/tagged"], "")
            case "/api/models/owner/private": return (401, [:], #"{"error": "Invalid username or password."}"#)
            case "/api/models/owner/gone": return (404, [:], "")
            default: return (503, [:], "")
            }
        }
        let hub = hub(server)
        #expect(try await hub.tag(ofModel: "owner/tagged") == .tag(.textGeneration))
        #expect(try await hub.tag(ofModel: "owner/renamed") == .tag(.textGeneration))
        #expect(try await hub.tag(ofModel: "owner/plain") == .untagged)
        #expect(try await hub.tag(ofModel: "owner/gone") == .untagged)
        #expect(try await hub.tag(ofModel: "owner/private") == .refused)
        // A hub that is having trouble has not answered, so the question stays open.
        await #expect(throws: RepositoryError.self) { try await hub.tag(ofModel: "owner/busy") }
        // Nothing is asked but the tag, and nothing is said about who asks.
        #expect(server.requests.first?.path == "/api/models/owner/tagged?expand%5B%5D=pipeline_tag")
        #expect(server.requests.allSatisfy { $0.method == "GET" && $0.body.isEmpty && $0.headers["authorization"] == nil && $0.headers["cookie"] == nil })
    }

    @Test func imageModelsAreNarrowedByWhatTheyCanDoAndNotByTheirTag() async throws {
        let klein = #"{"id": "maker/FLUX.2-klein-4B-GGUF", "pipeline_tag": "text-to-image", "tags": ["gguf", "base_model:quantized:black-forest-labs/FLUX.2-klein-4B"], "siblings": [{"rfilename": "flux-2-klein-4b-Q4_0.gguf"}]}"#
        let edit = #"{"id": "maker/Qwen-Image-Edit-2511-GGUF", "tags": ["gguf", "base_model:quantized:Qwen/Qwen-Image-Edit-2511"], "siblings": [{"rfilename": "qwen-image-edit-2511-Q4_0.gguf"}]}"#
        let turbo = #"{"id": "maker/Z-Image-Turbo-GGUF", "pipeline_tag": "text-to-image", "tags": ["gguf", "base_model:quantized:Tongyi-MAI/Z-Image-Turbo"], "siblings": [{"rfilename": "z_image_turbo-Q4_0.gguf"}]}"#
        let other = #"{"id": "maker/FLUX.2-klein-4B-mflux-4bit", "pipeline_tag": "image-to-image", "tags": ["base_model:quantized:black-forest-labs/FLUX.2-klein-4B"], "siblings": [{"rfilename": "flux-2-klein-4b.safetensors"}]}"#
        let chat = #"{"id": "maker/Painting-Critic-8B-GGUF", "pipeline_tag": "text-generation", "tags": ["gguf"], "siblings": [{"rfilename": "critic-Q4_0.gguf"}]}"#
        // These have nothing but files for another program, or the part of a model that reads the prompt.
        let packed = #"{"id": "maker/klein-svdq", "pipeline_tag": "image-to-image", "tags": ["base_model:quantized:black-forest-labs/FLUX.2-klein-4B"], "siblings": [{"rfilename": "svdq-int4_r32-flux.2-klein-4b.safetensors"}]}"#
        let reader = #"{"id": "maker/klein_text_encoder", "pipeline_tag": "text-to-image", "tags": ["base_model:quantized:black-forest-labs/FLUX.2-klein-4B"], "siblings": [{"rfilename": "qwen3-4b.safetensors"}]}"#
        let server = try await LocalServer { _ in (200, [:], "[\([klein, edit, turbo, other, chat, packed, reader].joined(separator: ","))]") }

        func names(_ models: [RepoModel]) -> [String] { models.map(\.name).sorted() }
        // Most models for changing pictures carry the tag of models that draw, or none, so the tag alone would miss them.
        let changing = try await hub(server).searchImageModels("", for: .changing)
        #expect(names(changing) == ["FLUX.2-klein-4B-GGUF", "Qwen-Image-Edit-2511-GGUF"])
        #expect(changing.first { $0.name.hasPrefix("FLUX") }?.task == .textToImage && changing.first { $0.name.hasPrefix("Qwen") }?.task == nil)
        let bases = server.requests.compactMap { query($0)["filter"]?.first }.filter { $0.hasPrefix("base_model:quantized:") }
        #expect(bases.contains("base_model:quantized:black-forest-labs/FLUX.2-klein-4B") && bases.contains("base_model:quantized:Qwen/Qwen-Image-Edit-2511"))

        #expect(names(try await hub(server).searchImageModels("", for: .drawing)) == ["FLUX.2-klein-4B-GGUF", "Z-Image-Turbo-GGUF"])
        #expect(names(try await hub(server).searchImageModels("", for: nil)) == ["FLUX.2-klein-4B-GGUF", "Qwen-Image-Edit-2511-GGUF", "Z-Image-Turbo-GGUF"])
        // Not every changing model on the hub is a repacked one. The originals are listed under their pipeline, and whole new files as made from them.
        let headings = server.requests.compactMap { query($0)["filter"]?.first }
        #expect(headings.contains("diffusers:Flux2KleinPipeline") && headings.contains("base_model:finetune:black-forest-labs/FLUX.2-klein-4B"))
        // A search goes through models that are not filed as image models too, but does not list them. One whose name says that it is packed for
        // another program is listed for someone who types a name, since such a repository may have a file for this one as well.
        #expect(names(try await hub(server).searchImageModels("maker")) == ["FLUX.2-klein-4B-GGUF", "FLUX.2-klein-4B-mflux-4bit", "Qwen-Image-Edit-2511-GGUF", "Z-Image-Turbo-GGUF"])
    }

    /// The hub lists the files of a gated repository for everyone, and gives them only to those who have agreed to its terms.
    @Test func aGatedRepositorySaysWhyThereIsNothingToDownload() async throws {
        let server = try await LocalServer { request in
            if request.path.contains("/tree/main") { return (200, [:], #"[{"type": "file", "path": "painter-9b.safetensors", "size": 18000000000}]"#) }
            return request.path.contains("gated") ? (401, [:], "") : (200, [:], "not a model")
        }
        let hub = hub(server)
        func note(_ name: String) async throws -> String? { try await hub.imageDetail(of: RepoModel(id: "owner/\(name)", repositoryID: hub.config.id, name: name)).note }
        #expect(try await note("gated")?.contains("access token to Test Hub") == true)
        #expect(try await note("other")?.hasPrefix("Nothing here is a model SpeedRacer can run.") == true)
    }

    @Test func bothSizesOfOneFamilyAreToldApart() async throws {
        let original = { (size: String) in
            #"{"id": "maker/FLUX.2-klein-\#(size)", "pipeline_tag": "image-to-image", "tags": ["diffusers:Flux2KleinPipeline"], "siblings": [{"rfilename": "flux-2-klein-\#(size.lowercased()).safetensors"}]}"#
        }
        let server = try await LocalServer { _ in (200, [:], "[\(original("4B")),\(original("9B"))]") }
        let found = try await hub(server).searchImageModels("", for: .changing)
        #expect(found.map(\.architecture) == ["FLUX.2 klein", ImageFamily.flux2Klein9B.label])
    }

    @Test func whatHelpsAnImageModelIsNotTakenForOne() async throws {
        // Both write prompts for Z-Image Turbo, and the hub lists them as made from it.
        let base = #""tags": ["gguf", "base_model:finetune:Tongyi-MAI/Z-Image-Turbo"], "siblings": [{"rfilename": "model-Q4_0.gguf"}]"#
        let writers = [#"{"id": "maker/Prompt-Engineer-4B", "gguf": {"architecture": "qwen3"}, \#(base)}"#,
                       #"{"id": "maker/Prompt-Critic-4B", "pipeline_tag": "text-generation", \#(base)}"#]
        let painters = [#"{"id": "maker/Turbo-Repacked", "gguf": {"architecture": "lumina2"}, \#(base)}"#, #"{"id": "maker/Turbo-Unread", \#(base)}"#]
        let server = try await LocalServer { _ in (200, [:], "[\((writers + painters).joined(separator: ","))]") }
        for search in ["", "maker"] {
            let found = try await hub(server).searchImageModels(search)
            #expect(found.map(\.name).sorted() == ["Turbo-Repacked", "Turbo-Unread"], "“\(search)”")
        }
    }

    @Test func aModelOfAnUnknownFamilyIsFoundByNameAndGoesByItsTag() async throws {
        let server = try await LocalServer { _ in
            (200, [:], """
                [{"id": "maker/own-mix", "pipeline_tag": "text-to-image", "siblings": [{"rfilename": "own-mix.safetensors"}]},
                 {"id": "maker/own-editor", "pipeline_tag": "image-to-image", "siblings": [{"rfilename": "own-editor.safetensors"}]},
                 {"id": "maker/own-secret", "siblings": [{"rfilename": "own-secret.safetensors"}]},
                 {"id": "maker/own-collection", "gguf": {"architecture": "lumina2"}, "siblings": [{"rfilename": "own-Q4_0.gguf"}]},
                 {"id": "maker/own-writer", "gguf": {"architecture": "qwen3"}, "siblings": [{"rfilename": "own-writer-Q4_0.gguf"}]}]
                """)
        }
        func names(_ search: String, _ purpose: ImageModelPurpose?) async throws -> [String] { try await hub(server).searchImageModels(search, for: purpose).map(\.name).sorted() }
        // One without a tag is listed when the hub knows its network as one that draws.
        #expect(try await names("own", nil) == ["own-collection", "own-editor", "own-mix"])
        #expect(try await names("own", .drawing) == ["own-mix"])
        #expect(try await names("own", .changing) == ["own-editor"])
        // The starting list keeps to families that are known to run here.
        #expect(try await names("", nil).isEmpty)
    }

    @Test func aHeadingThatCannotBeHadDoesNotSpoilTheList() async throws {
        let model = #"[{"id": "maker/Z-Image-Turbo-GGUF", "pipeline_tag": "text-to-image", "tags": ["gguf", "base_model:quantized:Tongyi-MAI/Z-Image-Turbo"], "siblings": [{"rfilename": "z_image_turbo-Q4_0.gguf"}]}]"#
        let server = try await LocalServer { request in request.path.contains("pipeline_tag=text-to-image") ? (200, [:], model) : (500, [:], "") }
        #expect(try await hub(server).searchImageModels("turbo").map(\.name) == ["Z-Image-Turbo-GGUF"])
        let down = try await LocalServer { request in request.path.contains("pipeline_tag=text-to-image") ? (500, [:], "") : (200, [:], model) }
        await #expect(throws: RepositoryError.self) { try await hub(down).searchImageModels("turbo") }
    }

    @Test func whatAFamilyCanDoDecidesWhatItIsLookedForFor() {
        let changing = ImageFamily.allCases.filter(ImageModelPurpose.changing.suits), drawing = ImageFamily.allCases.filter(ImageModelPurpose.drawing.suits)
        #expect(Set(changing) == [.flux2Klein4B, .flux2Klein9B, .flux3Klein, .flux1Kontext, .qwenImageEdit])
        let filming = ImageFamily.allCases.filter(ImageModelPurpose.filming.suits)
        #expect(filming == [.wan22])
        #expect(Set(drawing) == Set(ImageFamily.allCases).subtracting([.qwenImageEdit]).subtracting(filming))
        #expect(ImageModelPurpose.drawing.task == .textToImage && ImageModelPurpose.changing.task == .imageToImage)
        // Every family is good for something, and says so.
        #expect(ImageFamily.allCases.allSatisfy { changing.contains($0) || drawing.contains($0) || filming.contains($0) })
        #expect(Set(ImageFamily.allCases.map(\.abilities)).count == 4)
    }

    @Test func modelsPackedForOtherProgramsAreLeftOut() {
        for id in ["mlx-community/FLUX.2-klein-4bit", "x/FLUX.1-Kontext-nunchaku", "x/Qwen_Image_Edit_2511_NVFP4", "x/flux2-klein-text-encoder", "x/klein-bnb-4bit"] {
            #expect(HuggingFaceRepository.isForOtherPrograms(id), "\(id)")
        }
        for id in ["unsloth/FLUX.2-klein-4B-GGUF", "QuantStack/Qwen-Image-Edit-2511-GGUF", "city96/FLUX.1-dev-gguf", "x/Realistic-Vision-V6"] {
            #expect(!HuggingFaceRepository.isForOtherPrograms(id), "\(id)")
        }
    }
}

// In the same suite as the other tests that change the libraries' records, so that they take turns.
extension ImageLibraryPartsTests {
    @Test func modelsFromBeforeTagsWereKeptAreAskedAboutOnce() throws {
        let manager = FileManager.default
        let hub = RepositoryConfig(name: "Tag Hub", kind: .huggingFace, location: "https://huggingface.co/")
        let folders = [AppPaths.models.appendingPathComponent("Tag Hub"), AppPaths.imageModels.appendingPathComponent("Tag Hub")]
        defer { folders.forEach { try? manager.removeItem(at: $0) } }

        func addChat(_ path: String, source: String = "Tag Hub", task: ModelTask? = nil, isTaskKnown: Bool = false, isHere: Bool = true) throws {
            ModelLibrary.record(DownloadRecord(name: "Old", source: source, parameterCount: nil, activeFraction: nil, quantization: nil, task: task, isTaskKnown: isTaskKnown),
                                forRelativePath: path)
            guard isHere else { return }
            let file = AppPaths.models.appendingPathComponent(path)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
        try addChat("Tag Hub/owner/old/old.gguf")
        try addChat("Tag Hub/owner/none/none.gguf", isTaskKnown: true)
        try addChat("Tag Hub/owner/new/new.gguf", task: .textGeneration, isTaskKnown: true)
        try addChat("Tag Hub/owner/deleted/deleted.gguf", isHere: false)
        try addChat("Tag Hub/owner/elsewhere/elsewhere.gguf", source: "A Hub That Was Removed")
        let picture = "Tag Hub/owner/painter/z_image_turbo-Q4_0.gguf"
        ImageLibrary.record(ImageDownloadRecord(name: "Painter", source: "Tag Hub", spec: ImageModelSpec(bytes: 1, family: .zImage)), forRelativePath: picture)
        let file = AppPaths.imageModels.appendingPathComponent(picture)
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)

        // Only what is here, came from a hub that is still in the list, and has never been asked about.
        #expect(TagLookup.questions(hubs: []).isEmpty)
        #expect(TagLookup.questions(hubs: [RepositoryConfig(name: "Tag Hub", kind: .localFolder, location: "/")]).isEmpty)
        // A hub of the same name at another address may never have had these models, and is not told about them.
        for address in ["https://hub.example.org", "http://127.0.0.1:9", "https://huggingface.co.example.org", ""] {
            #expect(TagLookup.questions(hubs: [RepositoryConfig(name: "Tag Hub", kind: .huggingFace, location: address)]).isEmpty, "\(address)")
        }
        let questions = TagLookup.questions(hubs: [hub])
        #expect(questions.map(\.modelID) == ["owner/old", "owner/painter"] && questions.map(\.library) == [.chat, .images] && questions.allSatisfy { $0.hub == hub })

        TagLookup.record(nil, for: questions[0])
        TagLookup.record(.textToImage, for: questions[1])
        #expect(TagLookup.questions(hubs: [hub]).isEmpty)
        #expect(ImageLibrary.scan(localFolders: []).first { $0.name == "Painter" }?.task == .textToImage)
        // An answer that comes after the model was deleted does not bring its record back.
        var gone = questions[0]
        gone.relativePath = "Tag Hub/owner/never/never.gguf"
        TagLookup.record(.textGeneration, for: gone)
        #expect(JSONFile.load([String: DownloadRecord].self, from: AppPaths.modelIndex)?[gone.relativePath] == nil)
    }
}
