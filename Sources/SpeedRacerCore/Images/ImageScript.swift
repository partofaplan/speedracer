import Foundation

/// A picture asked of the image engine as a program in its own language (DGL), for what its ordinary request cannot say:
/// showing an SDXL model a picture to keep the look of, and holding it to a pose.
///
/// The engine turns an ordinary request into such a program itself. This one follows that program step for step, with the
/// same way of loading the model, so that the engine uses the model it already holds and draws as it otherwise would.
/// Two things are added: the picture's look goes in beside the prompt (IP-Adapter Plus), and the pose steers every step
/// (a Control Net).
public struct ImageScript: Equatable, Sendable {
    /// The helper files a script names, and where add-ons are kept.
    public struct Files: Equatable, Sendable {
        public var model: URL
        public var pictureEncoder: URL
        public var likenessAdapter: URL
        public var poseGuide: URL
        public var addOnFolder: URL

        public init(model: URL, pictureEncoder: URL = ImageCompanion.clipVisionH.localURL, likenessAdapter: URL = ImageCompanion.likenessSDXL.localURL,
                    poseGuide: URL = ImageCompanion.poseSDXL.localURL, addOnFolder: URL = AppPaths.imageAddOns) {
            self.model = model
            self.pictureEncoder = pictureEncoder
            self.likenessAdapter = likenessAdapter
            self.poseGuide = poseGuide
            self.addOnFolder = addOnFolder
        }
    }

    /// Something handed to the program beside its text.
    public enum Input: Equatable, Sendable {
        case text(String)
        case picture(Data)
    }

    public var source: String
    public var inputs: [String: Input]

    /// What a request needs beyond the model, by what it asks for.
    public static func helpers(for request: ImageRequest, family: ImageFamily) -> [ImageHelper] {
        guard !request.isClip else { return [] }
        var helpers: [ImageHelper] = []
        if request.basis?.use == .keep, ImageHelper.likeness.isOffered(for: family) { helpers.append(.likeness) }
        if request.pose != nil, ImageHelper.pose.isOffered(for: family) { helpers.append(.pose) }
        return helpers
    }

    /// Whether a request has to go to the engine as a program: it does when it uses a helper.
    public static func isNeeded(for request: ImageRequest, family: ImageFamily) -> Bool {
        !helpers(for: request, family: family).isEmpty
    }

    /// How strongly the picture's look is pressed on the model, and the share of the noise below which it is let go of
    /// (0 would hold on to the end), for a firmness from `ImageBasis.firmnessRange`.
    ///
    /// Tried with a photographic Pony SDXL model on an M3 Pro, at 25 steps and guidance 7, asking for the same woman in the
    /// same room in another pose. Held to the end, at 0.7 and at 0.5 alike, the room and the clothes came back but the picture
    /// turned harsh and the face into a rendering of one. Let go of for the last third of the noise, the model finishes the
    /// picture in its own manner: the same room and clothes, and a face that is a photograph's again. That is the usual
    /// firmness. A firmer hold presses harder and lets go later, and a looser one presses less.
    static func likeness(at firmness: Double) -> (strength: Double, until: Double) {
        let firmness = min(max(firmness, ImageBasis.firmnessRange.lowerBound), ImageBasis.firmnessRange.upperBound)
        let above = max(0, firmness - ImageBasis.usualFirmness) / (ImageBasis.firmnessRange.upperBound - ImageBasis.usualFirmness)
        return (firmness, likenessUntil - above * (likenessUntil - likenessUntilFirmest))
    }

    static let likenessUntil = 0.3
    static let likenessUntilFirmest = 0.1

    /// `basisPNG` is the picture that `request.basis` starts from: as it is for one whose look is kept, and already the
    /// size of the new picture for one that is drawn over. `posePNG` is the drawing of the pose, the size of the new picture.
    public init(request: ImageRequest, family: ImageFamily, files: Files, basisPNG: Data? = nil, posePNG: Data? = nil) throws {
        guard family == .sdxl, !request.isClip else { throw EngineError("This model cannot keep a picture's look or follow a pose.") }
        var variables: [(String, String)] = [
            ("width", String(request.width)), ("height", String(request.height)),
            ("steps", String(max(1, request.steps))), ("cfg_scale", Self.number(request.guidance)), ("seed", String(request.seed)),
            // The engine's own choices for the family, when the model asks for none.
            ("method", Self.literal(request.sampler ?? "euler_a")), ("scheduler", Self.literal(request.scheduler ?? "discrete")),
            ("model_path", Self.literal(files.model.path)),
        ]
        var inputs: [String: Input] = ["prompt": .text(request.prompt), "negative_prompt": .text(request.negativePrompt)]
        var parameters = ["prompt", "negative_prompt"]
        var lines: [String] = [
            "base_model = load_unet(model_path, family = \"sdxl\")",
            "base_text = load_text_encoder(model_path, family = \"sdxl\")",
            "vae = load_vae(model_path, conv_scale = 0.03125, family = \"sdxl\")",
        ]

        if request.addOns.isEmpty {
            lines += ["model = base_model", "text = base_text"]
        } else {
            variables.append(("addon_paths", "[" + request.addOns.map { Self.literal(files.addOnFolder.appendingPathComponent($0.path).path) }.joined(separator: ", ") + "]"))
            variables.append(("addon_strengths", "[" + request.addOns.map { Self.number($0.strength) }.joined(separator: ", ") + "]"))
            // Applied as the model draws, as for an ordinary picture. See `EngineServer.imageArguments`.
            lines += [
                "addons = load_loras(addon_paths)",
                "model = apply_loras(base_model, addons, weights = addon_strengths, mode = \"forward\")",
                // Many add-ons leave the part that reads the prompt alone.
                "text = apply_loras(base_text, addons, weights = addon_strengths, mode = \"forward\", require_match = false)",
            ]
        }
        lines += [
            "positive_text = encode_prompt(text, prompt, width = width, height = height, clip_skip = -1)",
            "negative_text = encode_prompt(text, negative_prompt, width = width, height = height, clip_skip = -1)",
        ]
        var positive = "positive_text", negative = "negative_text"

        let basis = request.basis
        if basis?.use == .keep {
            guard let basisPNG, !basisPNG.isEmpty else { throw EngineError("The picture to start from could not be read.") }
            variables += [("picture_encoder_path", Self.literal(files.pictureEncoder.path)), ("likeness_path", Self.literal(files.likenessAdapter.path))]
            inputs["shown"] = .picture(basisPNG)
            parameters.append("shown")
            let likeness = Self.likeness(at: basis?.firmness ?? ImageBasis.usualFirmness)
            lines += [
                "picture_encoder = load_vision_encoder(picture_encoder_path)",
                "likeness = ip_adapter::load(likeness_path, family = \"sdxl\")",
                "shown_pixels = image::decode(shown, channels = 3)",
                // This adapter reads the layer before the encoder's last, and is told of nothing by a blank picture.
                "seen = ip_adapter::project(likeness, encode_vision(picture_encoder, shown_pixels, pooled = false, clip_skip = 2))",
                "unseen = ip_adapter::project(likeness, encode_vision(picture_encoder, shown_pixels, pooled = false, clip_skip = 2, zero_input = true))",
                "likeness_end = t_to_sigma(predictor(model, positive_text, prediction = \"auto\"), t = \(Self.number(likeness.until)))",
                "positive_seen = ip_adapter::apply(\(positive), likeness, seen, strength = \(Self.number(likeness.strength)), end_sigma = likeness_end)",
                "negative_seen = ip_adapter::apply(\(negative), likeness, unseen, strength = \(Self.number(likeness.strength)), end_sigma = likeness_end)",
            ]
            (positive, negative) = ("positive_seen", "negative_seen")
        }

        if let pose = request.pose {
            guard let posePNG, !posePNG.isEmpty else { throw EngineError("The pose could not be drawn.") }
            variables.append(("pose_guide_path", Self.literal(files.poseGuide.path)))
            inputs["pose"] = .picture(posePNG)
            parameters.append("pose")
            lines += [
                "pose_guide = controlnet::load(pose_guide_path, family = \"sdxl\")",
                "pose_pixels = image::to_f32(fit_canvas(image::decode(pose, channels = 3), width, height, mode = \"nearest\"), channels = 3)",
                // The guide is one file for several kinds of drawing, and has to be told which kind this is.
                "positive_posed = controlnet::apply(\(positive), pose_guide, pose_pixels, strength = \(Self.number(pose.strength)), type = \"openpose\")",
                "negative_posed = controlnet::apply(\(negative), pose_guide, pose_pixels, strength = \(Self.number(pose.strength)), type = \"openpose\")",
            ]
            (positive, negative) = ("positive_posed", "negative_posed")
        }

        lines += [
            "pos = predictor(model, \(positive), circular_x = false, circular_y = false, guidance = 3.5, prediction = \"auto\")",
            "neg = predictor(model, \(negative), circular_x = false, circular_y = false, guidance = 3.5, prediction = \"auto\")",
            "guided = cfg(pos, neg, scale = cfg_scale)",
        ]

        var helpers = Self.fitCanvas
        if let basis, basis.use == .redraw {
            guard let basisPNG, !basisPNG.isEmpty else { throw EngineError("The picture to start from could not be read.") }
            inputs["drawn_over"] = .picture(basisPNG)
            parameters.append("drawn_over")
            helpers += "\n" + Self.sliceSigmas
            lines += [
                "encode_rng = make_rng(\"cuda\", seed = seed)",
                "source = fit_canvas(image::decode(drawn_over, channels = 3), width, height, mode = \"nearest\")",
                "base = vae_to_unet_latents(vae, vae_encode(vae, image::to_f32(source, channels = 3), rng = encode_rng))",
                "full_sigmas = make_sigmas(guided, latent = base, steps = steps, scheduler = scheduler)",
                "sigmas = slice_sigmas_by_strength(full_sigmas, \(Self.number(basis.change)))",
            ]
        } else {
            lines += [
                "base = tensor::zeros(latent_shape(vae, width = width, height = height))",
                "sigmas = make_sigmas(guided, latent = base, steps = steps, scheduler = scheduler)",
            ]
        }
        lines += [
            "rng = make_rng(\"cuda\", seed = seed)",
            "start = add_noise(guided, base, tensor::randn_like(base, rng = rng), sigma = sigmas[0])",
            "latent = sample(start, sigmas, predict = guided, method = method, rng = rng, eta = 1.0, observer = preview(decoder = vae, circular_x = false, circular_y = false))",
            "image = vae_decode(vae, unet_to_vae_latents(vae, latent))",
            "return image::encode(image, format = \"png\")",
        ]

        source = "# version: 0.0.0\n\nvar {\n" + variables.map { "    \($0.0) = \($0.1)\n" }.joined() + "}\n\n" + helpers
            + "\nfn main(\(parameters.joined(separator: ", "))) {\n" + lines.map { "    \($0)\n" }.joined() + "}\n"
        self.inputs = inputs
    }

    /// What the engine is sent to run the program.
    public func body(previews: Bool) throws -> Data {
        var encoded: [String: Any] = [:]
        for (name, input) in inputs {
            switch input {
            case .text(let text): encoded[name] = ["type": "string", "value": text]
            case .picture(let data): encoded[name] = ["type": "bytes", "value": data.base64EncodedString()]
            }
        }
        let body: [String: Any] = ["source": source, "inputs": encoded, "preview": previews ? "proj" : "none", "preview_interval": 1]
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    // MARK: Writing the program

    /// A text as the language writes one, which is the way JSON does.
    static func literal(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes]) else { return "\"\"" }
        return String(decoding: data, as: UTF8.self)
    }

    /// A number with a point in it, never in the form with an exponent, which the language may not read.
    static func number(_ value: Double) -> String {
        let text = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), value.isFinite ? value : 0)
        var trimmed = Substring(text)
        while trimmed.hasSuffix("0"), !trimmed.hasSuffix(".0") { trimmed = trimmed.dropLast() }
        return String(trimmed)
    }

    /// The engine's own two helpers, as it writes them into the program of an ordinary picture.
    static let fitCanvas = """
        fn fit_canvas(input, width, height, mode) {
            shape = tensor::shape(input)
            crop_width = math::min(shape[1], math::floor(shape[2] * width / height))
            crop_height = math::min(shape[2], math::floor(shape[1] * height / width))
            start = [math::floor((shape[1] - crop_width) / 2), math::floor((shape[2] - crop_height) / 2)]
            cropped = tensor::crop(input, axes = [1, 2], start = start, size = [crop_width, crop_height])
            return tensor::interpolate(cropped, size = [width, height], axes = [1, 2], mode = mode)
        }

        """

    static let sliceSigmas = """
        fn slice_sigmas_by_strength(sigmas, strength) {
            steps = tensor::numel(sigmas) - 1
            retained = math::min(math::floor(steps * strength) + 1, steps)
            return sigmas[steps - retained:]
        }

        """
}
