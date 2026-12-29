import Foundation

// Add-ons are small files that change how a model draws: a style, a subject, a look. The usual
// name for them is LoRA. Each is made for one family of model and does nothing for any other, so
// the app works out the family of every add-on and offers it only with the models it fits.

extension ImageFamily {
    /// The models on a hub that add-ons for this family say they were made from.
    ///
    /// Add-ons name the original release they were trained on, not the repacked file a Mac runs,
    /// so every model of a family is matched through these.
    public var baseModelIDs: [String] {
        switch self {
        case .sd1: return ["stable-diffusion-v1-5/stable-diffusion-v1-5", "runwayml/stable-diffusion-v1-5", "CompVis/stable-diffusion-v1-4"]
        case .sd2: return ["stabilityai/stable-diffusion-2-1", "stabilityai/stable-diffusion-2-1-base", "stabilityai/stable-diffusion-2"]
        case .sdxl: return ["stabilityai/stable-diffusion-xl-base-1.0"]
        case .zImage: return ["Tongyi-MAI/Z-Image-Turbo"]
        case .flux1: return ["black-forest-labs/FLUX.1-dev", "black-forest-labs/FLUX.1-schnell"]
        case .flux2Klein4B: return ["black-forest-labs/FLUX.2-klein-4B", "black-forest-labs/FLUX.2-klein-base-4B"]
        case .flux2Klein9B: return ["black-forest-labs/FLUX.2-klein-9B", "black-forest-labs/FLUX.2-klein-base-9B"]
        case .flux3Klein: return ["black-forest-labs/flux-3-image-klein", "black-forest-labs/flux-3-image-klein-base"]
        case .flux1Kontext: return ["black-forest-labs/FLUX.1-Kontext-dev"]
        case .qwenImageEdit: return ["Qwen/Qwen-Image-Edit-2511", "Qwen/Qwen-Image-Edit-2509"]
        // Add-ons for the models that make clips have not been tried, so none are offered.
        case .wan22: return []
        // Nor have those for MOSS-Image. The ones published so far are for changing a picture, which the engine does
        // with this family only through such an add-on and a part that looks at the picture.
        case .mossImage: return []
        }
    }

    /// Whether add-ons are offered for models of this family at all.
    public var hasAddOns: Bool { !baseModelIDs.isEmpty }

    /// The family whose layers an add-on for this family has. FLUX.1 Kontext is FLUX.1 trained further,
    /// so a file for it looks like one for FLUX.1; only its page says otherwise.
    var addOnLayout: ImageFamily {
        switch self {
        case .flux1Kontext: return .flux1
        default: return self
        }
    }

    /// Whether models of this family are offered add-ons made for `other`. FLUX.1 Kontext takes FLUX.1's as well as its own.
    public func takesAddOns(madeFor other: ImageFamily) -> Bool {
        other == self || (self == .flux1Kontext && other == .flux1)
    }

    /// The family a hub's tags name as an add-on's base, when it is one the app runs.
    public static func ofAddOn(tags: [String]) -> ImageFamily? {
        let bases = Set(tags.compactMap { tag -> String? in
            let lowered = tag.lowercased()
            for prefix in ["base_model:adapter:", "base_model:finetune:", "base_model:"] where lowered.hasPrefix(prefix) {
                return String(lowered.dropFirst(prefix.count))
            }
            return nil
        })
        return allCases.first { family in family.baseModelIDs.contains { bases.contains($0.lowercased()) } }
    }
}

/// What an add-on file holds, worked out from its header.
public struct AddOnContents: Hashable, Sendable {
    /// The family the add-on was made for, when the file settles it.
    public var family: ImageFamily?
    /// The name of a family the app does not run, when the file was plainly made for one.
    public var otherFamily: String?

    public init(family: ImageFamily? = nil, otherFamily: String? = nil) {
        self.family = family
        self.otherFamily = otherFamily
    }

    /// Whether the add-on can be offered with a family. An add-on whose file does not say what it
    /// was made for is offered when `stated`, what its page says, matches.
    public func fits(_ wanted: ImageFamily, stated: ImageFamily? = nil) -> Bool {
        if let made = madeFor(stated: stated) { return wanted.takesAddOns(madeFor: made) }
        return otherFamily == nil
    }

    /// The family the add-on was made for, from its file and what its page says. The page settles it
    /// between families whose add-ons have the same layers, and when the file says nothing.
    public func madeFor(stated: ImageFamily?) -> ImageFamily? {
        guard let family else { return otherFamily == nil ? stated : nil }
        if let stated, stated.addOnLayout == family { return stated }
        return family
    }

    /// The marks of the tensors an add-on is made of, in the several ways they are named.
    private static let marks = ["lora_down", "lora_up", ".lora_a.", ".lora_b.", "lora.down", "lora.up", "hada_w", "lokr_w"]
    /// The half of each pair whose second dimension is the width of the layer it changes.
    private static let inputMarks = ["lora_down", ".lora_a.", "lora.down"]

    /// `nil` when the tensors are not those of an add-on. `shapes` are as a safetensors file gives
    /// them: the layer's output first. `metadata` is what the program that made the file noted in it.
    public static func classify(tensorNames: some Sequence<String>, shapes: [String: [Int]] = [:], metadata: [String: String] = [:]) -> AddOnContents? {
        var isAddOn = false
        var network = Network()
        for name in tensorNames {
            let lowered = name.lowercased()
            guard marks.contains(where: { lowered.contains($0) }) else { continue }
            isAddOn = true
            network.note(lowered, shape: shapes[name], isInput: inputMarks.contains { lowered.contains($0) })
        }
        guard isAddOn else { return nil }
        // What the training program wrote down is the best evidence. The layers settle it otherwise.
        return fromMetadata(metadata) ?? network.contents
    }

    static func fromMetadata(_ metadata: [String: String]) -> AddOnContents? {
        let stated = ["ss_base_model_version", "modelspec.architecture"].compactMap { metadata[$0]?.lowercased() }.joined(separator: " ")
        guard !stated.isEmpty else {
            return metadata["ss_v2"]?.lowercased() == "true" ? AddOnContents(family: .sd2) : nil
        }
        func has(_ words: String...) -> Bool { words.contains { stated.contains($0) } }
        if has("sdxl", "stable-diffusion-xl") { return AddOnContents(family: .sdxl) }
        if has("flux3", "flux-3", "flux.3", "flux_3") { return AddOnContents(family: .flux3Klein) }
        if has("klein") {
            if has("4b") { return AddOnContents(family: .flux2Klein4B) }
            return has("9b") ? AddOnContents(family: .flux2Klein9B) : AddOnContents(otherFamily: "another FLUX.2 klein model")
        }
        if has("flux2", "flux-2", "flux.2", "flux_2") { return AddOnContents(otherFamily: "FLUX.2") }
        if has("flux") { return AddOnContents(family: .flux1) }
        if has("qwen") { return AddOnContents(family: .qwenImageEdit) }
        if has("zimage", "z-image", "z_image") { return AddOnContents(family: .zImage) }
        if has("sd3", "sd_v3", "stable-diffusion-3") { return AddOnContents(otherFamily: "Stable Diffusion 3") }
        if has("sd_v2", "stable-diffusion-v2") { return AddOnContents(family: .sd2) }
        if has("sd_v1", "stable-diffusion-v1") { return AddOnContents(family: .sd1) }
        return nil
    }

    /// What the layers an add-on changes say about the model it was made for.
    private struct Network {
        /// The layers of the three Stable Diffusion families, whose network is of an older kind.
        var classic = false
        var secondReader = false, classicReader = false
        /// A picture network other than the classic one, under any naming.
        var newer = false
        /// FLUX's two kinds of block. The second naming is shared with other models, so it counts only beside the first.
        var twinBlocks = false, singleBlocks = false, jointBlocks = false
        var zLayers = false
        var crossWidths = Set<Int>(), readerWidths = Set<Int>(), attentionWidths = Set<Int>()
        var promptWidths = Set<Int>(), singleOutputs = Set<Int>()
        var highestTwin = -1, highestJoint = -1, highestSingle = -1

        mutating func note(_ name: String, shape: [Int]?, isInput: Bool) {
            // A linear layer's input is its second dimension, and so is a convolution's.
            let input = isInput && (shape?.count ?? 0) >= 2 ? shape?[1] : nil
            let output = !isInput ? shape?.first : nil

            if name.hasPrefix("lora_te2_") || name.contains("text_encoder_2") { secondReader = true }
            if name.hasPrefix("lora_te") || name.hasPrefix("text_encoder") {
                classicReader = true
                if name.contains("mlp_fc1") || name.contains("mlp.fc1"), let input { readerWidths.insert(input) }
                return
            }
            if ["input_blocks", "down_blocks", "output_blocks", "up_blocks", "middle_block", "mid_block"].contains(where: { name.contains($0) }) {
                classic = true
                // The layers that look at the prompt are as wide as the family's prompt reader.
                if name.contains("attn2"), name.contains("to_k") || name.contains("to_v"), let input { crossWidths.insert(input) }
                return
            }
            newer = true
            if let index = Self.index(after: "double_blocks", in: name) {
                twinBlocks = true
                highestTwin = max(highestTwin, index)
            } else if let index = Self.index(after: "single_transformer_blocks", in: name) ?? Self.index(after: "single_blocks", in: name) {
                singleBlocks = true
                highestSingle = max(highestSingle, index)
                if name.contains("linear1") || name.contains("to_qkv_mlp_proj"), let output { singleOutputs.insert(output) }
            } else if let index = Self.index(after: "transformer_blocks", in: name) {
                jointBlocks = true
                highestJoint = max(highestJoint, index)
            }
            if name.contains("attn"), let input { attentionWidths.insert(input) }
            if name.contains("txt_in") || name.contains("context_embedder"), let input { promptWidths.insert(input) }
            if name.contains("layers"), name.contains("attention") {
                zLayers = true
                if let input { attentionWidths.insert(input) }
            }
            if name.contains("noise_refiner") || name.contains("context_refiner") { zLayers = true }
        }

        /// The number that follows a block's name, as in "double_blocks.7." or "double_blocks_7_".
        static func index(after word: String, in name: String) -> Int? {
            guard let range = name.range(of: word) else { return nil }
            let digits = name[range.upperBound...].dropFirst().prefix { $0.isNumber }
            return digits.isEmpty ? nil : Int(digits)
        }

        var contents: AddOnContents {
            if classic || (classicReader && !newer) {
                if secondReader || crossWidths.contains(2048) { return AddOnContents(family: .sdxl) }
                if crossWidths.contains(1024) || readerWidths.contains(1024) { return AddOnContents(family: .sd2) }
                if crossWidths.contains(768) || readerWidths.contains(768) { return AddOnContents(family: .sd1) }
                return AddOnContents()
            }
            if twinBlocks || singleBlocks {
                // FLUX.1 and FLUX.2 klein 4B are equally wide inside. FLUX.2 klein 9B is wider, and the full FLUX.2 wider still.
                if !attentionWidths.isEmpty, !attentionWidths.contains(3072) {
                    return attentionWidths.contains(4096) ? AddOnContents(family: .flux2Klein9B) : AddOnContents(otherFamily: "another FLUX model")
                }
                // LongCat Image is laid out like FLUX.1, and reads prompts with a model of another width.
                if promptWidths.contains(3584) { return AddOnContents(otherFamily: "LongCat Image") }
                // The two differ in how many blocks they have, how wide the prompt comes in, and one layer of each single block.
                let twins = max(highestTwin, highestJoint)
                if twins >= 5 || highestSingle >= 20 || classicReader { return AddOnContents(family: .flux1) }
                if promptWidths.contains(4096) || singleOutputs.contains(21504) { return AddOnContents(family: .flux1) }
                if promptWidths.contains(7680) || singleOutputs.contains(27648) { return AddOnContents(family: .flux2Klein4B) }
                // An add-on that changes every block of the smaller model, and none beyond.
                if twins == 4, highestSingle == 19 { return AddOnContents(family: .flux2Klein4B) }
                return AddOnContents()
            }
            if zLayers, !jointBlocks {
                return attentionWidths.isEmpty || attentionWidths.contains(3840) ? AddOnContents(family: .zImage) : AddOnContents()
            }
            // Blocks under this name alone belong to several models. None the app runs is this narrow or this wide.
            if jointBlocks, !attentionWidths.isEmpty, !attentionWidths.contains(3072) { return AddOnContents(otherFamily: "another kind of model") }
            // Qwen Image has sixty such blocks, far more than the others that use the name.
            if jointBlocks, !twinBlocks, !singleBlocks, highestJoint >= 40 { return AddOnContents(family: .qwenImageEdit) }
            return AddOnContents()
        }
    }

    // MARK: Reading files

    /// Reads an add-on file on this Mac. `nil` when it is not one.
    public static func read(fileAt url: URL) -> AddOnContents? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let start = try? handle.read(upToCount: 1 << 20), start.count >= 16,
              let wanted = SafetensorsHeader.byteCount(start), wanted <= CheckpointContents.headerLimit else { return nil }
        if wanted <= start.count { return parse(start) }
        try? handle.seek(toOffset: 0)
        return (try? handle.read(upToCount: wanted)).flatMap(parse)
    }

    /// Reads an add-on file on a hub with one ranged request, or two when its header is long.
    public static func fetch(from url: URL, headers: [String: String] = [:], session: URLSession = .shared) async -> AddOnContents? {
        guard let start = await RangedRead.start(of: url, headers: headers, maxBytes: 512 << 10, session: session), start.count >= 16,
              let wanted = SafetensorsHeader.byteCount(start), wanted <= CheckpointContents.headerLimit else { return nil }
        if wanted <= start.count { return parse(start) }
        return await RangedRead.start(of: url, headers: headers, maxBytes: wanted, session: session).flatMap(parse)
    }

    static func parse(_ data: Data) -> AddOnContents? {
        guard let header = SafetensorsHeader.parseWhole(data) else { return nil }
        return classify(tensorNames: header.shapes.keys, shapes: header.shapes, metadata: header.metadata)
    }
}

extension SafetensorsHeader {
    /// Every tensor's shape and the notes the file carries. For add-ons, whose headers are short.
    static func parseWhole(_ data: Data) -> (shapes: [String: [Int]], metadata: [String: String])? {
        guard let count = byteCount(data), data.count >= count,
              let object = try? JSONSerialization.jsonObject(with: data.subdata(in: (data.startIndex + 8)..<(data.startIndex + count))) as? [String: Any] else { return nil }
        var shapes: [String: [Int]] = [:]
        shapes.reserveCapacity(object.count)
        for (name, value) in object where name != "__metadata__" {
            shapes[name] = ((value as? [String: Any])?["shape"] as? [NSNumber])?.map(\.intValue) ?? []
        }
        let metadata = (object["__metadata__"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
        return (shapes, metadata)
    }
}

// MARK: - Add-ons on this Mac

/// An add-on file on this Mac.
public struct ImageAddOn: Identifiable, Hashable, Sendable {
    /// Where the file is within the add-ons folder, which is also how the image engine is told of it.
    public var path: String
    public var url: URL
    public var name: String
    /// The repository it came from, or how else it got here.
    public var source: String
    /// The family it was made for. `nil` when neither the file nor its page says.
    public var family: ImageFamily?
    /// The name of a family the app does not run, when the file was made for one.
    public var otherFamily: String?
    public var bytes: Int64
    /// Words its maker says to put in the prompt to bring out what it does.
    public var triggerWords: [String] = []
    public var page: URL?

    public var id: String { path }

    /// Whether to offer the add-on with a model of this family.
    public func fits(_ family: ImageFamily) -> Bool {
        if let made = self.family { return family.takesAddOns(madeFor: made) }
        return otherFamily == nil
    }

    /// What the add-on goes with, for showing beside its name.
    public var familyLabel: String {
        family.map { "For \($0.label)" } ?? otherFamily.map { "For \($0), which SpeedRacer does not run" } ?? "Does not say which models it fits"
    }
}

/// One add-on applied to a picture, and how strongly.
public struct ImageAddOnUse: Codable, Hashable, Sendable, Identifiable {
    public var path: String
    public var name: String
    public var strength: Double

    public var id: String { path }

    public init(path: String, name: String, strength: Double = ImageAddOnUse.usualStrength) {
        self.path = path
        self.name = name
        self.strength = strength
    }

    public static let usualStrength = 1.0
    public static let strengthRange = 0.1...1.5

    /// "pixel-art-xl" at full strength, "pixel-art-xl at 0.6" otherwise.
    public var label: String {
        abs(strength - 1) < 0.005 ? name : "\(name) at \(String(format: "%g", (strength * 100).rounded() / 100))"
    }
}

/// What the app recorded about an add-on it downloaded.
public struct ImageAddOnRecord: Codable, Sendable {
    public var name: String
    public var source: String
    public var family: ImageFamily?
    public var triggerWords: [String]
    public var page: URL?

    public init(name: String, source: String, family: ImageFamily?, triggerWords: [String] = [], page: URL? = nil) {
        self.name = name
        self.source = source
        self.family = family
        self.triggerWords = triggerWords
        self.page = page
    }
}

public enum ImageAddOnLibrary {
    /// Lists the add-ons in the app's folder: the ones it downloaded, and any put there by hand.
    public static func scan() -> [ImageAddOn] {
        AppPaths.ensure(AppPaths.imageAddOns)
        let records = JSONFile.load([String: ImageAddOnRecord].self, from: AppPaths.imageAddOnIndex) ?? [:]
        var result: [ImageAddOn] = []
        for found in ImageLibrary.files(in: AppPaths.imageAddOns) where found.url.pathExtension.lowercased() == "safetensors" {
            let record = records[found.relativePath]
            let key = "\(found.url.path)|\(found.bytes)|\(found.modified?.timeIntervalSince1970 ?? 0)"
            let contents = cache.contents(for: key) { AddOnContents.read(fileAt: found.url) }
            // A file that is not an add-on at all is left out, unless the app put it there itself.
            guard record != nil || contents != nil else { continue }
            result.append(ImageAddOn(path: found.relativePath, url: found.url, name: record?.name ?? found.label,
                                     source: record?.source ?? "Added by hand",
                                     family: contents?.madeFor(stated: record?.family) ?? record?.family, otherFamily: contents?.otherFamily,
                                     bytes: found.bytes, triggerWords: record?.triggerWords ?? [], page: record?.page))
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static let cache = ContentsCache()

    private final class ContentsCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: AddOnContents?] = [:]

        func contents(for key: String, read: () -> AddOnContents?) -> AddOnContents? {
            lock.lock()
            if let known = entries[key] {
                lock.unlock()
                return known
            }
            lock.unlock()
            let value = read()
            lock.lock()
            entries[key] = .some(value)
            lock.unlock()
            return value
        }
    }

    /// Where a repository's add-on is kept: one folder per repository, so equal names never collide.
    public static func relativePath(repository: String, fileName: String) -> String {
        "\(folderName(repository))/\(fileName)"
    }

    static func folderName(_ repository: String) -> String {
        repository.replacingOccurrences(of: "/", with: " - ")
    }

    public static func record(_ record: ImageAddOnRecord, forRelativePath path: String) {
        var records = JSONFile.load([String: ImageAddOnRecord].self, from: AppPaths.imageAddOnIndex) ?? [:]
        records[path] = record
        JSONFile.save(records, to: AppPaths.imageAddOnIndex)
    }

    /// Deletes an add-on, what was noted about it, and its folder when that is left empty.
    public static func delete(_ addOn: ImageAddOn) throws {
        try FileManager.default.removeItem(at: addOn.url)
        var records = JSONFile.load([String: ImageAddOnRecord].self, from: AppPaths.imageAddOnIndex) ?? [:]
        if records.removeValue(forKey: addOn.path) != nil { JSONFile.save(records, to: AppPaths.imageAddOnIndex) }
        let folder = addOn.url.deletingLastPathComponent()
        if folder.standardizedFileURL.path != AppPaths.imageAddOns.standardizedFileURL.path,
           (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

// MARK: - Finding add-ons on a hub

/// One downloadable add-on file.
public struct AddOnVariant: Identifiable, Hashable, Sendable {
    public var id: String
    /// The file's name without its extension.
    public var label: String
    public var file: VariantFile
    /// What the file's own header says it was made for.
    public var contents: AddOnContents
    /// Where the file is kept once downloaded, within the add-ons folder.
    public var relativePath: String
    /// HTTP headers the download needs, such as an access token.
    public var headers: [String: String] = [:]

    public var bytes: Int64 { file.bytes }
}

public struct AddOnDetail: Sendable {
    public var model: RepoModel
    public var variants: [AddOnVariant]
    /// The family the repository's page names as its base, when it is one the app runs.
    public var statedFamily: ImageFamily?
    public var triggerWords: [String]
    /// Files left out because they were made for another kind of model, or are not add-ons.
    public var otherFiles: Int
    /// Files that were not looked at, in a repository with more than the app reads in one go.
    public var uncheckedFiles: Int
    /// Why there is nothing to download, when there is nothing.
    public var note: String?
}

extension HuggingFaceRepository {
    private struct AddOnListing: Decodable {
        struct Sibling: Decodable { var rfilename: String }
        var id: String
        var downloads: Int?
        var likes: Int?
        var lastModified: String?
        var tags: [String]?
        var siblings: [Sibling]?
    }

    private struct AddOnInfo: Decodable {
        struct Card: Decodable {
            var instance_prompt: String?

            init(from decoder: Decoder) throws {
                // The field is free-form on the hub: usually text, sometimes missing or something else.
                let container = try decoder.container(keyedBy: CodingKeys.self)
                instance_prompt = try? container.decodeIfPresent(String.self, forKey: .instance_prompt)
            }

            enum CodingKeys: String, CodingKey { case instance_prompt }
        }
        var tags: [String]?
        var cardData: Card?
    }

    /// The hub's tag for repositories whose pictures are not for every audience.
    private static let adultTag = "not-for-all-audiences"
    /// Add-ons are far smaller than models. Anything larger is a whole model filed under the wrong heading.
    static let largestAddOn: Int64 = 2_500_000_000
    static let smallestAddOn: Int64 = 100_000

    /// Splits what a maker wrote as the words to use into separate ones, leaving out lists too long to be that.
    static func triggerWords(from text: String?) -> [String] {
        guard let text else { return [] }
        var seen = Set<String>()
        let words = text.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.count <= 60 && seen.insert($0.lowercased()).inserted }
        return words.count <= 6 ? words : []
    }

    /// Searches the hub for add-ons made for one family of model.
    ///
    /// An empty query lists the most downloaded ones, less those the hub marks as not for every audience.
    public func searchAddOns(_ query: String, for family: ImageFamily) async throws -> [RepoModel] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var listings: [AddOnListing] = []
        var firstError: Error?
        for base in family.baseModelIDs {
            do {
                listings += try await addOnListings(search: trimmed, base: base)
            } catch {
                firstError = firstError ?? error
            }
        }
        if listings.isEmpty, let firstError { throw firstError }
        var seen = Set<String>()
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return listings
            .sorted { ($0.downloads ?? 0) > ($1.downloads ?? 0) }
            .compactMap { listing in
                guard seen.insert(listing.id).inserted else { return nil }
                let tags = listing.tags ?? []
                if trimmed.isEmpty, tags.contains(Self.adultTag) { return nil }
                guard let files = listing.siblings, files.contains(where: { $0.rfilename.lowercased().hasSuffix(".safetensors") }) else { return nil }
                let parts = listing.id.split(separator: "/", maxSplits: 1).map(String.init)
                var model = RepoModel(id: listing.id, repositoryID: config.id, name: parts.last ?? listing.id, author: parts.count > 1 ? parts[0] : nil)
                model.downloads = listing.downloads
                model.likes = listing.likes
                model.lastModified = listing.lastModified.flatMap(dates.date(from:))
                model.architecture = family.label
                model.webURL = URL(string: base + "/" + listing.id)
                return model
            }
    }

    private func addOnListings(search: String, base baseModel: String) async throws -> [AddOnListing] {
        guard var components = URLComponents(string: base + "/api/models") else {
            throw RepositoryError("“\(config.location)” is not a valid hub address.")
        }
        var items = [
            URLQueryItem(name: "filter", value: "lora"),
            URLQueryItem(name: "filter", value: "base_model:adapter:\(baseModel)"),
            URLQueryItem(name: "sort", value: "downloads"),
            URLQueryItem(name: "direction", value: "-1"),
            URLQueryItem(name: "limit", value: "40"),
        ]
        for field in ["downloads", "likes", "lastModified", "tags", "siblings"] {
            items.append(URLQueryItem(name: "expand[]", value: field))
        }
        if !search.isEmpty { items.append(URLQueryItem(name: "search", value: search)) }
        components.queryItems = items
        guard let url = components.url else { throw RepositoryError("“\(config.location)” is not a valid hub address.") }
        let (data, response) = try await HTTP.get(url, headers: headers)
        guard response.statusCode == 200 else {
            throw RepositoryError(HTTP.describe(status: response.statusCode, host: url.host))
        }
        do {
            return try JSONDecoder().decode([AddOnListing].self, from: data)
        } catch {
            throw RepositoryError("\(url.host ?? "The server") did not answer like a Hugging Face–compatible hub.")
        }
    }

    private struct AddOnTreeEntry: Decodable {
        var type: String
        var path: String
        var size: Int64?
    }

    /// The most files whose headers are read for one repository.
    private static let addOnInspectionLimit = 24

    /// Lists the files of a repository that are add-ons for a family, by reading the start of each candidate.
    public func addOnDetail(of model: RepoModel, for family: ImageFamily) async throws -> AddOnDetail {
        let encodedID = model.id.split(separator: "/").map { part in
            part.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(part)
        }.joined(separator: "/")
        guard let treeURL = URL(string: base + "/api/models/" + encodedID + "/tree/main?recursive=true"),
              let infoURL = URL(string: base + "/api/models/" + encodedID) else {
            throw RepositoryError("Could not build the address for \(model.id).")
        }
        let (data, response) = try await HTTP.get(treeURL, headers: headers)
        guard response.statusCode == 200 else {
            throw RepositoryError(HTTP.describe(status: response.statusCode, host: treeURL.host))
        }
        guard let entries = try? JSONDecoder().decode([AddOnTreeEntry].self, from: data) else {
            throw RepositoryError("Could not read the file list of \(model.id).")
        }
        // What the page says is a help, not a need: the files are read either way.
        var info: AddOnInfo?
        if let (infoData, infoResponse) = try? await HTTP.get(infoURL, headers: headers), infoResponse.statusCode == 200 {
            info = try? JSONDecoder().decode(AddOnInfo.self, from: infoData)
        }
        let stated = ImageFamily.ofAddOn(tags: info?.tags ?? [])

        let files = entries.filter { $0.type == "file" && $0.path.lowercased().hasSuffix(".safetensors") }
        let sized = files
            .filter { (Self.smallestAddOn...Self.largestAddOn).contains($0.size ?? 0) }
            .sorted { ($0.path.filter { $0 == "/" }.count, $0.path) < ($1.path.filter { $0 == "/" }.count, $1.path) }
        let candidates = sized.prefix(Self.addOnInspectionLimit)

        let requestHeaders = headers
        let base = base
        let inspected: [AddOnVariant?] = await withTaskGroup(of: (Int, AddOnVariant?).self) { group in
            for (index, entry) in candidates.enumerated() {
                group.addTask {
                    let encoded = entry.path.split(separator: "/").map {
                        $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
                    }.joined(separator: "/")
                    guard let fileURL = URL(string: "\(base)/\(encodedID)/resolve/main/\(encoded)?download=true"),
                          let contents = await AddOnContents.fetch(from: fileURL, headers: requestHeaders),
                          contents.fits(family, stated: stated) else { return (index, nil) }
                    let fileName = (entry.path as NSString).lastPathComponent
                    let file = VariantFile(url: fileURL, fileName: fileName, bytes: entry.size ?? 0)
                    return (index, AddOnVariant(id: "addon:\(model.id)/\(entry.path)", label: (fileName as NSString).deletingPathExtension,
                                                file: file, contents: contents,
                                                relativePath: ImageAddOnLibrary.relativePath(repository: model.id, fileName: fileName),
                                                headers: requestHeaders))
                }
            }
            var results = [AddOnVariant?](repeating: nil, count: candidates.count)
            for await (index, variant) in group { results[index] = variant }
            return results
        }
        // Two files of one name would land in the same place, so only the first is offered.
        var names = Set<String>()
        let variants = inspected.compactMap { $0 }.filter { names.insert($0.file.fileName.lowercased()).inserted }
        var note: String?
        if variants.isEmpty {
            note = files.isEmpty
                ? "This repository has no add-on files in the format the image engine loads (safetensors)."
                : "Nothing here is an add-on for \(family.label) models. Its files were made for another kind of model, or are not add-ons."
        }
        return AddOnDetail(model: model, variants: variants, statedFamily: stated,
                           triggerWords: Self.triggerWords(from: info?.cardData?.instance_prompt),
                           otherFiles: files.count - variants.count - (sized.count - candidates.count),
                           uncheckedFiles: sized.count - candidates.count, note: note)
    }
}
