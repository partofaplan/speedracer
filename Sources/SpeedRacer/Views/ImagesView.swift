import AVKit
import SpeedRacerCore
import SwiftUI
import UniformTypeIdentifiers

/// The sidebar of Images: the pictures made so far, and the image engine's state beneath them.
struct ImagesSidebar: View {
    var body: some View {
        PictureGallery()
            .safeAreaInset(edge: .bottom, spacing: 0) { ImageEngineStatusView() }
            .takesDroppedPictures()
    }
}

/// The rest of Images: the chosen or current picture, and the prompt at the bottom.
struct ImagesContent: View {
    var body: some View {
        PictureCanvas()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
            .safeAreaInset(edge: .bottom, spacing: 0) { ImageComposer() }
            .takesDroppedPictures()
    }
}

// MARK: - Pictures of the user's own

/// The ways a picture of the user's own gets into the gallery, to be started from.
enum PictureImport {
    static let help = "Start from a photo or picture of your own. You can also drop one on the window."

    /// Asks for a picture file and adds it.
    @MainActor static func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a photo or picture to start from. SpeedRacer keeps a copy of it in the gallery."
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        Task { await AppState.shared.images.addPicture(at: file) }
    }

    /// Takes a picture that was dropped on the window: a file from Finder, or a picture dragged out of Photos or a browser.
    static func take(_ providers: [NSItemProvider]) -> Bool {
        // A file is read from where it is, which gives its name too.
        if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
            _ = provider.loadObject(ofClass: URL.self) { file, _ in
                guard let file else { return }
                Task { @MainActor in await AppState.shared.images.addPicture(at: file) }
            }
            return true
        }
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) else { return false }
        let name = provider.suggestedName ?? ""
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, problem in
            Task { @MainActor in
                do {
                    guard let data else { throw problem ?? EngineError("The picture did not arrive.") }
                    try await AppState.shared.images.addPicture(data, named: name)
                } catch {
                    AppState.shared.presentError("Could not add the picture", error.localizedDescription)
                }
            }
        }
        return true
    }
}

/// Lets a picture be dropped on a part of Images, and shows that it can be while one is held over it.
private struct PictureDrop: ViewModifier {
    @ViewState private var isOver = false

    func body(content: Content) -> some View {
        content
            .onDrop(of: [.fileURL, .image], isTargeted: $isOver, perform: PictureImport.take)
            .overlay {
                if isOver {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                        .padding(3)
                        .allowsHitTesting(false)
                }
            }
    }
}

private extension View {
    func takesDroppedPictures() -> some View { modifier(PictureDrop()) }
}

// MARK: - Gallery

private struct PictureGallery: View {
    @Environment(AppState.self) private var state

    private let columns = [GridItem(.adaptive(minimum: 92, maximum: 180), spacing: 6)]

    var body: some View {
        let center = state.images
        if center.pictures.isEmpty {
            ContentUnavailableView("No Pictures Yet", systemImage: "photo.on.rectangle.angled",
                                   description: Text("Pictures and clips you make are kept here, and photos of your own that you add to change."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(center.pictures) { picture in
                        PictureThumbnail(picture: picture, isSelected: picture.id == center.selectedPictureID && center.shownJob == nil)
                            .onTapGesture { center.selectedPictureID = picture.id }
                            .contextMenu { PictureActions(picture: picture) }
                    }
                }
                .padding(8)
            }
        }
    }
}

private struct PictureThumbnail: View {
    @Environment(AppState.self) private var state
    let picture: GeneratedImage
    let isSelected: Bool

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image = state.images.thumbnail(for: picture) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if picture.isAdded {
                    // Says that this one was not made here.
                    Image(systemName: "square.and.arrow.down.fill")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.6), in: Capsule())
                        .padding(5)
                        .accessibilityHidden(true)
                } else if let seconds = picture.request.clipSeconds {
                    // Says that this one moves, and for how long.
                    Label("\(Int(seconds.rounded())) s", systemImage: "play.fill")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.6), in: Capsule())
                        .padding(5)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 3))
            .contentShape(Rectangle())
            .accessibilityLabel(picture.isClip ? "Clip: \(picture.title)" : picture.isAdded ? "A picture of your own: \(picture.title)" : picture.title)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .help(picture.isAdded ? "A picture of your own: \(picture.title)" : picture.title)
    }
}

/// What can be done with a finished picture, for menus.
private struct PictureActions: View {
    @Environment(AppState.self) private var state
    let picture: GeneratedImage

    var body: some View {
        Button("Use as Starting Point") { state.images.startFrom(picture) }
            .disabled(state.images.startingPoint?.pictureID == picture.id)
        if !picture.isClip {
            Button("Use Its Pose") { state.images.takePose(from: picture) }
                .disabled(state.images.poseGuide?.pictureID == picture.id)
        }
        if !picture.isAdded { Button("Use Its Prompt and Settings") { state.images.reuseSettings(of: picture) } }
        Divider()
        Button("Copy") { PictureExport.copy(picture) }
        Button("Save As…") { PictureExport.save(picture) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([picture.mainFileURL]) }
        Divider()
        Button("Delete", role: .destructive) { state.images.delete(picture) }
    }
}

enum PictureExport {
    @MainActor static func copy(_ picture: GeneratedImage) {
        NSPasteboard.general.clearContents()
        // A clip is copied as its file, which is what Finder, Mail and Messages take for a video.
        if let clip = picture.clipURL {
            NSPasteboard.general.writeObjects([clip as NSURL])
        } else if let image = NSImage(contentsOf: picture.fileURL) {
            NSPasteboard.general.writeObjects([image])
        }
    }

    @MainActor static func save(_ picture: GeneratedImage) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [picture.isClip ? .mpeg4Movie : .png]
        panel.nameFieldStringValue = picture.suggestedFileName
        // Opens on the folder that new pictures are saved to, when one is chosen.
        let folder = AppState.shared.settings.images.saveFolder
        if !folder.isEmpty { panel.directoryURL = URL(fileURLWithPath: folder, isDirectory: true) }
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.copyItem(at: picture.mainFileURL, to: destination)
        } catch {
            AppState.shared.presentError("Could not save the \(picture.isClip ? "clip" : "picture")", error.localizedDescription)
        }
    }
}

// MARK: - Canvas

/// The middle of the window: the picture being made, the chosen one, or how to get started.
private struct PictureCanvas: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let center = state.images
        VStack(spacing: 0) {
            if let job = center.shownJob {
                JobView(job: job)
            } else if let picture = center.selectedPicture {
                FinishedPictureView(picture: picture)
                    .id(picture.id)
            } else {
                ImageWelcomeView()
            }
            if let error = center.lastError, center.shownJob == nil {
                // No fixedSize here: inside a split view it makes the window demand the text's height at
                // its narrowest width, which pushes everything else out of view.
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .lineLimit(4)
                    .help(error)
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
            }
        }
    }
}

private struct JobView: View {
    @Environment(AppState.self) private var state
    let job: ImageCenter.Job

    var body: some View {
        VStack(spacing: 14) {
            PicturePreview(data: job.preview, look: state.settings.images.previewLook)
                .aspectRatio(CGFloat(job.request.width) / CGFloat(job.request.height), contentMode: .fit)
                .frame(maxWidth: CGFloat(job.request.width), maxHeight: CGFloat(job.request.height))
                .overlay(alignment: .topTrailing) { PreviewLookMenu().padding(8) }

            VStack(spacing: 6) {
                if let fraction = job.progress.fraction {
                    ProgressView(value: fraction).frame(maxWidth: 320)
                } else {
                    ProgressView().progressViewStyle(.linear).frame(maxWidth: 320)
                }
                Text(state.waiting[.picture]?.waiting ?? job.progress.label(isClip: job.request.isClip))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                if let part = job.part {
                    Text(part.label)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let workflow = job.workflowName {
                    Label("For the workflow “\(workflow)”", systemImage: workflowSymbol)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(job.request.prompt)
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The rough look at a picture that is being made, as Settings has it shown: as it comes, blurred, or not at all.
struct PicturePreview: View {
    /// The look so far, as a PNG. `nil` before there is one.
    let data: Data?
    let look: ImagePreviewLook
    var corner: CGFloat = 8

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: corner).fill(.quaternary.opacity(0.6))
            if look == .hidden {
                VStack(spacing: 8) {
                    Image(systemName: "eye.slash")
                        .font(.title2)
                    Text("Hidden while it is made")
                        .font(.callout)
                }
                .foregroundStyle(.secondary)
                .padding(8)
            } else if look == .blurred, let data, let image = Self.smudge(data) {
                // A handful of pixels stretched over the frame and blurred: the colors are left, and nothing of what is in it.
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .blur(radius: 24, opaque: true)
                    .clipShape(RoundedRectangle(cornerRadius: corner))
                    .accessibilityHidden(true)
            } else if let data, let image = NSImage(data: data) {
                // The preview is a small, rough reading of the unfinished picture, so it is shown soft.
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .clipShape(RoundedRectangle(cornerRadius: corner))
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: corner))
    }

    /// The picture at a handful of pixels: enough for its colors, too few for what is in it.
    static func smudge(_ data: Data) -> NSImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 12]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height))
    }
}

/// The small menu on the picture that is being made, for how it is shown meanwhile.
struct PreviewLookMenu: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Menu {
            Picker("While a picture is made", selection: $state.settings.images.previewLook) {
                ForEach(ImagePreviewLook.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: state.settings.images.previewLook == .shown ? "eye" : "eye.slash")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .help("Show the picture while it is made, blur it, or hide it until it is finished")
        .accessibilityLabel("How the picture is shown while it is made")
    }
}

private struct FinishedPictureView: View {
    @Environment(AppState.self) private var state
    let picture: GeneratedImage
    @ViewState private var image: NSImage?

    var body: some View {
        VStack(spacing: 12) {
            Group {
                if let clip = picture.clipURL {
                    ClipPlayer(file: clip)
                        .aspectRatio(CGFloat(picture.request.width) / CGFloat(picture.request.height), contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        // A clip's frames are small, so it is shown at up to twice their size.
                        .frame(maxWidth: CGFloat(picture.request.width) * 2, maxHeight: CGFloat(picture.request.height) * 2)
                        .contextMenu { PictureActions(picture: picture) }
                        .accessibilityLabel("Clip: \(picture.request.prompt)")
                } else if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .frame(maxWidth: CGFloat(picture.request.width), maxHeight: CGFloat(picture.request.height))
                        .contextMenu { PictureActions(picture: picture) }
                        .accessibilityLabel(picture.title)
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6))
                        .aspectRatio(CGFloat(picture.request.width) / CGFloat(picture.request.height), contentMode: .fit)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 6) {
                Text(picture.title)
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(PictureText.facts(picture))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let origin {
                    Button(origin.isClip ? "Show the clip it carries on from" : "Show the picture it started from") { state.images.selectedPictureID = origin.id }
                        .buttonStyle(.link)
                        .font(.caption)
                }
                HStack(spacing: 8) {
                    if state.images.startingPoint?.pictureID == picture.id {
                        Button {
                            state.images.clearStartingPoint()
                        } label: {
                            Label("Starting Point", systemImage: "checkmark")
                        }
                        .help("The next one starts from this\(picture.isClip ? " clip's last frame" : " picture"). Click to make the next from a description alone.")
                    } else {
                        Button {
                            state.images.startFrom(picture)
                        } label: {
                            Label("Use as Starting Point", systemImage: "arrow.turn.down.right")
                        }
                        .help(picture.isClip ? "Make the next one from this clip's last frame: a clip that carries on from it, or a picture"
                                             : "Make the next picture from this one: keep its person and scene and change what you describe, or draw over it")
                    }
                    if !picture.isClip {
                        if state.images.poseGuide?.pictureID == picture.id {
                            Button {
                                state.images.clearPose()
                            } label: {
                                Label("Pose", systemImage: "checkmark")
                            }
                            .help("The next picture is held to the pose of the person in this one. Click to let it choose its own.")
                        } else {
                            Button {
                                state.images.takePose(from: picture)
                            } label: {
                                Label("Use Its Pose", systemImage: "figure.stand")
                            }
                            .help("Hold the next picture to the pose of the person in this one: how they stand or sit, and where their arms and legs are. For SDXL models.")
                        }
                    }
                    if !picture.isAdded {
                        Button("Use Its Prompt and Settings") { state.images.reuseSettings(of: picture) }
                            .help("Put this picture's prompt, seed and settings back, to make it again or change it a little")
                    }
                    Button("Copy") { PictureExport.copy(picture) }
                    Button("Save As…") { PictureExport.save(picture) }
                    Spacer()
                    Button(role: .destructive) {
                        state.images.delete(picture)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .help(picture.isClip ? "Delete this clip" : "Delete this picture")
                }
                .controlSize(.small)
            }
            .frame(maxWidth: 760)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .task(id: picture.id) { if !picture.isClip { image = NSImage(contentsOf: picture.fileURL) } }
    }

    /// The earlier picture this one was made from, while it is still in the gallery.
    private var origin: GeneratedImage? {
        guard let basis = picture.request.basis else { return nil }
        return state.images.pictures.first { $0.id == basis.pictureID }
    }
}

/// Wording about pictures that the window and the page for a phone share.
enum PictureText {
    /// What a picture was made with, for the line under it.
    static func facts(_ picture: GeneratedImage) -> String {
        let request = picture.request
        if picture.isAdded {
            return "A picture of your own · \(request.width) × \(request.height) · added \(picture.date.formatted(date: .abbreviated, time: .omitted))"
        }
        var parts = [picture.modelName, "\(request.width) × \(request.height)"]
        if let seconds = request.clipSeconds, let fps = request.fps { parts.append("\(String(format: "%g", (seconds * 10).rounded() / 10)) s at \(fps) frames a second") }
        parts += ["\(request.steps) steps",
                     "guidance \(String(format: "%g", request.shownGuidance))", "seed \(request.seed)"]
        if let seconds = picture.seconds { parts.append(seconds < 90 ? "\(Int(seconds.rounded())) s" : String(format: "%.1f min", seconds / 60)) }
        if !request.addOns.isEmpty { parts.append("with \(ImageAddOnText.list(request.addOns))") }
        if let basis = request.basis { parts.append(basis.summary) }
        if let pose = request.pose { parts.append(pose.summary) }
        if !request.negativePrompt.isEmpty { parts.append("without: \(request.negativePrompt)") }
        return parts.joined(separator: " · ")
    }

    /// Which pose the next picture is held to. `picture` is the one it was read from, when it was read from one.
    static func poseTitle(_ pose: ImagePose, from picture: GeneratedImage?) -> String {
        if let picture { return "The next picture follows the pose in “\(picture.title)”" }
        if let words = pose.words { return "The next picture follows the pose “\(words)”" }
        return "The next picture follows a pose set by hand"
    }

    /// What holding the next picture to a pose does with the chosen model, or why it is left out.
    @MainActor static func poseExplanation(_ pose: ImagePose, with model: InstalledImageModel?, in center: ImageCenter) -> String {
        guard let model else { return "Choose an SDXL model to follow a pose." }
        if !ImageHelper.pose.isOffered(for: model.spec.family) { return "\(model.name) cannot follow a pose, so this is left out. SDXL models can." }
        if center.editor(for: model) != nil { return "Left out while the picture is edited first: a model made for editing cannot be held to a pose. Say the pose in the prompt." }
        if !center.isReady(.pose, for: model) { return "\(model.name) needs one more file to follow a pose. It is shared by every SDXL model." }
        let what = pose.described.map { $0.summary + "." } ?? "Only the pose is taken: where the head, arms and legs are."
        return what + " Who is in the new picture and where comes from the prompt"
            + (center.basis(for: model)?.use == .keep ? " and the starting picture." : ". Start from a picture too, to keep a person and place.")
    }

    /// What moving a setting a step with each picture does, for where several are asked for at once.
    static func batchExplanation(of setting: ImageBatch.Setting, product: String, modelName: String) -> String {
        switch setting {
        case .seed: return "The same prompt and settings, from different random noise each time, to pick the best."
        case .firmness: return "How firmly the starting picture’s look is kept, moved a step with each \(product). The rest is the same for all, the random noise included, so this is all that differs."
        case .pose: return "How firmly the \(product) is held to the pose, moved a step with each one. The rest is the same for all, the random noise included."
        case .change: return "How far the \(product) may move from the one it is drawn over, moved a step with each one. The rest is the same for all, the random noise included."
        case .finish: return "How far \(modelName) may move from the edited picture, moved a step with each one. The picture is edited once, and all of them start from that edit."
        case .guidance: return "How strictly the prompt is followed, moved a step with each \(product). The rest is the same for all, the random noise included."
        }
    }

    /// What asking for several pictures will make, as things stand, with `prompt` as the prompt. `ask` is what sets them
    /// going where this is shown: “Return” in the window.
    @MainActor static func batchSummary(_ center: ImageCenter, prompt: String, for model: InstalledImageModel, ask: String = "Return") -> String {
        let product = model.spec.family.product
        if center.batchKind == .lines, ImageBatch.lines(of: center.batchLines).isEmpty { return "Write a line for each \(product)." }
        let count = center.variations(of: prompt, for: model).count
        let pictures = center.pictureCount(for: prompt, with: model), edits = pictures - count
        var made = "\(count) \(product)\(count == 1 ? "" : "s")"
        if edits > 0, let editor = center.editor(for: model) {
            made += ", and the \(edits == 1 ? "one" : "\(edits)") that \(editor.name) edits first: \(pictures) in all"
        }
        return "\(ask) makes \(made), one after another. The stop button stops them all."
    }

    /// What the steps and guidance of a model are, for under the sliders that set them.
    static func recipeNote(_ recipe: ImageRecipe, isFewStep: Bool) -> String {
        if recipe.guidanceKind == .fixed { return "A few-step model, made for \(recipe.steps) steps. More steps rarely help it." }
        let own = "\(recipe.steps) steps, guidance \(String(format: "%g", recipe.guidance))"
        return isFewStep ? "A few-step model, made for \(own). More steps rarely help it."
                         : "More steps take longer and add detail up to a point. Guidance is how strictly the prompt is followed. This model suits \(own)."
    }

    /// How many of the settings behind Options are set away from what the model would choose.
    static func optionsSet(_ settings: ImageSettings, for model: InstalledImageModel?) -> Int {
        // Settings the chosen model has no use for are not sent to it, so they are not counted either.
        let kind = model?.recipe.guidanceKind ?? .prompt
        var changed = 0
        if settings.steps != nil { changed += 1 }
        if settings.guidance != nil, kind != .fixed { changed += 1 }
        if settings.seed != nil { changed += 1 }
        if kind == .prompt, !settings.negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { changed += 1 }
        return changed
    }

    /// What the line under the prompt says about the next picture, from the longest way of saying it to the shortest.
    @MainActor static func footers(_ state: AppState, prompt: String) -> [String] {
        guard let model = state.selectedImageModel else { return [""] }
        let product = model.spec.family.product
        if let rewrite = state.images.rewrite {
            // Short, so that what is going on is not cut out of the middle of it. Loading names the chat model.
            return ["Rewriting the prompt · \(rewrite.stage)"]
        }
        if !model.isReady {
            return ["This model needs parts that are not on this Mac. Get them in Image Models."]
        }
        if let helper = state.images.missingHelpers(for: model).first {
            return ["Get the \(helper.label.lowercased()) files above first"]
        }
        if state.images.lacksStartingPicture(model) {
            return [state.images.pictures.isEmpty
                ? "Needs a picture: add a photo with the button by the prompt"
                : "Needs a picture: add a photo, or Use as Starting Point"]
        }
        if state.images.job?.workflowName != nil {
            return ["A workflow is making a picture. Yours \(state.images.nextJob == nil ? "comes after it" : "is next")."]
        }
        let local = "runs entirely on this Mac"
        // The ones asked for: a picture that is edited first counts once.
        let asked = state.images.variations(of: prompt, for: model).count
        let several = asked > 1 ? ["\(asked) \(product)s"] : []
        func line(_ parts: [String]) -> String { parts.joined(separator: " · ") }
        if let editor = state.images.editor(for: model) {
            let models = "\(editor.name), then \(model.name)"
            return [line([models] + several + [local]), line([models] + several), line(["Two models"] + several)]
        }
        let request = state.images.request(prompt: "", for: model)
        let steps = "\(request.basis?.stepsDrawn(of: request.steps) ?? request.steps) steps"
        let expected = state.images.expectedSeconds(request, with: model).map { [ImageTimings.describe(seconds: $0)] } ?? []
        // A clip has one more thing to choose beside this line, which leaves it less room. The model's name is in its menu.
        if let frames = request.frames { return [line([steps, "\(frames) frames"] + expected + several), line([steps] + expected + several)] }
        return [line([model.name, steps] + expected + several + [local]), line([steps] + expected + several + [local]), line([steps] + expected + several)]
    }
}

/// Shown before there is a picture: the two things needed first.
struct ImageWelcomeView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let center = state.images
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    let clips = state.selectedImageModel?.spec.family.makesVideo == true
                    Text(clips ? "Make clips on this Mac" : "Make pictures on this Mac")
                        .font(.title.weight(.semibold))
                    Text(clips ? "Describe a few seconds and the model films them. Nothing you type leaves your computer."
                               : "Describe a picture and an image model draws it. Nothing you type leaves your computer.")
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 14) {
                    step(done: center.engineBinary != nil, title: "Image engine") { engineStep }
                    step(done: state.selectedImageModel != nil, title: "Image model") { modelStep }
                }
                if center.canGenerate {
                    Text("Ready. Describe a \(state.selectedImageModel?.spec.family.product ?? "picture") below.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(32)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func step(done: Bool, title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(done ? Color.green : Color.secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                content()
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var engineStep: some View {
        if let binary = state.images.engineBinary {
            Text("stable-diffusion.cpp\(binary.version.map { " \($0)" } ?? "") · \(binary.originLabel)")
                .foregroundStyle(.secondary)
        } else {
            Text("Pictures are drawn by stable-diffusion.cpp, an open-source engine separate from the one used for chat. It is a one-time download of about 50 MB from the project's GitHub releases.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            EngineInstallButton(title: "Install Image Engine", kind: .image)
        }
    }

    @ViewBuilder private var modelStep: some View {
        if let model = state.selectedImageModel {
            HStack(spacing: 8) {
                Text(model.name).foregroundStyle(.secondary)
                ImageFitBadge(estimate: state.images.estimator.estimate(model.spec))
            }
        } else if state.images.installed.isEmpty {
            Text("Pick an image model from Hugging Face. Each one is checked against this Mac's memory before you download it.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Browse Image Models…") { state.show(.imageModels) }
        } else {
            Text("\(state.images.installed.count) image models are installed. Choose one under the prompt.")
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Composer

private struct ImageComposer: View {
    @Environment(AppState.self) private var state
    @Environment(\.isShown) private var isShown
    @FocusState private var promptFocused: Bool
    @ViewState private var showsOptions = false
    @ViewState private var showsAddOns = false
    @ViewState private var showsBatch = false
    @ViewState private var showsPose = false

    var body: some View {
        @Bindable var state = state
        @Bindable var center = state.images
        VStack(spacing: 6) {
            if let model = state.selectedImageModel, let picture = center.startingPicture, let basis = center.basis(for: model) {
                StartingPointStrip(picture: picture, basis: basis, model: model)
            }
            if let guide = center.poseGuide, guide.described != nil || center.posePicture != nil {
                PoseStrip(picture: center.posePicture, pose: guide, model: state.selectedImageModel) { showsPose = true }
            }
            if center.offersVersions, let rewritten = center.rewritten {
                PromptVersions(rewritten: rewritten)
            }
            if center.showsRewritten, let rewritten = center.rewritten {
                HStack(spacing: 6) {
                    Image(systemName: "wand.and.stars")
                    Text("Rewritten for \(rewritten.modelName) by \(rewritten.writerName)")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Put Back What I Typed", action: center.putBackDraft)
                        .buttonStyle(.link)
                        .help("“\(rewritten.typed.trimmingCharacters(in: .whitespacesAndNewlines))”")
                    Button("Other Versions") {
                        if rewritten.versions.count > 1 { center.showVersions() } else { center.rewriteDraft(versions: ImageCenter.versionCount) }
                    }
                    .buttonStyle(.link)
                    .disabled(rewritten.versions.count < 2 && !center.canRewrite)
                    .help(rewritten.versions.count > 1 ? "Choose among the versions that \(rewritten.writerName) wrote"
                          : "Have \(rewritten.writerName) write \(ImageCenter.versionCount) versions of what you typed, to choose among (⇧⌘R)")
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button(action: PictureImport.choose) {
                    Image(systemName: "photo.badge.plus").font(.system(size: 19))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
                .help(PictureImport.help)
                .accessibilityLabel("Add a Photo")

                TextField(placeholder, text: $center.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .font(.body)
                    .focused($promptFocused)
                    .onSubmit(generate)
                    .disabled(state.selectedImageModel == nil || center.engineBinary == nil || center.rewrite != nil)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(.background, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))

                if center.rewrite != nil {
                    Button(action: center.cancelRewrite) {
                        Image(systemName: "stop.circle").font(.system(size: 19))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 6)
                    .help("Stop rewriting the prompt")
                    .accessibilityLabel("Stop Rewriting the Prompt")
                } else {
                    // A click rewrites the prompt. The arrow beside the wand has the other way: several versions to choose among.
                    Menu {
                        Button("Rewrite the Prompt") { center.rewriteDraft() }
                        Button("Offer \(ImageCenter.versionCount) Versions to Choose Among") { center.rewriteDraft(versions: ImageCenter.versionCount) }
                    } label: {
                        Image(systemName: "wand.and.stars")
                    } primaryAction: {
                        center.rewriteDraft()
                    }
                    .menuStyle(.borderlessButton)
                    .controlSize(.large)
                    .imageScale(.large)
                    .fixedSize()
                    .disabled(!canRewrite)
                    .padding(.bottom, 6)
                    .help(rewriteHelp)
                    .accessibilityLabel("Rewrite the Prompt for This Model")
                    // The keys work whether or not the menu has been opened.
                    .background {
                        Group {
                            Button("Rewrite the Prompt") { center.rewriteDraft() }
                                .keyboardShortcut("r", modifiers: .command)
                            Button("Offer Versions of the Prompt") { center.rewriteDraft(versions: ImageCenter.versionCount) }
                                .keyboardShortcut("r", modifiers: [.command, .shift])
                        }
                        .disabled(!canRewrite)
                        .opacity(0)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                    }
                }

                if center.shownJob != nil {
                    Button(action: center.cancel) {
                        Image(systemName: "stop.circle.fill").font(.system(size: 26))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Stop making this \(center.shownJob?.request.isClip == true ? "clip" : "picture")")
                    .keyboardShortcut(".", modifiers: .command)
                }
                if center.shownJob == nil || center.takesPrompt {
                    Button(action: generate) {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 26))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(canGenerate ? Color.accentColor : Color.secondary.opacity(0.5))
                    .disabled(!canGenerate)
                    .help(pictureCount > 1 ? "Make the \(pictureCount) \(product)s, one after another (Return). Option-Return adds a line."
                          : "Make the \(product) (Return). Option-Return adds a line.")
                }
            }
            // Side by side while there is room. Then the line of text goes under the buttons, and in a narrow window
            // the buttons keep only their pictures, so that none of them is cut to "…".
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    tools(named: true)
                    footer(cut: false)
                }
                VStack(alignment: .leading, spacing: 6) {
                    tools(named: true).frame(maxWidth: .infinity, alignment: .leading)
                    if footers.last?.isEmpty == false { footer(cut: false) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    tools(named: false).frame(maxWidth: .infinity, alignment: .leading)
                    if footers.last?.isEmpty == false { footer(cut: true) }
                }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(maxWidth: 860)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .onAppear { promptFocused = true }
        .onChange(of: isShown) { if isShown { promptFocused = true } }
        // The prompt cannot be typed in while it is rewritten, which takes the cursor out of it.
        .onChange(of: center.rewrite == nil) { if center.rewrite == nil { promptFocused = true } }
    }

    /// The model, the shape and the buttons under the prompt, at the width they need. Without names, a button shows
    /// its picture and the count it carries, if any.
    private func tools(named: Bool) -> some View {
        @Bindable var state = state
        return HStack(spacing: 10) {
            ImageModelPicker()

            Picker("Shape", selection: lockedShape.map { Binding.constant($0) } ?? $state.settings.images.shape) {
                ForEach(ImageShape.allCases) { shape in
                    Text(shapeLabel(shape)).tag(shape)
                }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(lockedShape != nil)
            .help(lockedShape == nil ? "The \(product)'s proportions" : "A \(product) that starts from a picture keeps that picture's proportions")

            if makesClips {
                Picker("Length", selection: $state.settings.images.clipSeconds) {
                    ForEach(ClipLength.choices, id: \.self) { seconds in
                        Text(ClipLength.label(seconds: seconds)).tag(seconds)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .help("How long the clip is. Each second takes about as long to make as the last, and a little more.")
            }

            Button {
                showsOptions.toggle()
            } label: {
                toolLabel(optionsLabel, "slider.horizontal.3", named: named)
            }
            .popover(isPresented: $showsOptions, arrowEdge: .top) { ImageOptions() }
            .help("Steps, guidance, seed, and what to leave out")

            Button {
                showsBatch.toggle()
            } label: {
                toolLabel(batchLabel, "square.stack", named: named)
            }
            .popover(isPresented: $showsBatch, arrowEdge: .top) {
                if let model = state.selectedImageModel { ImageBatchOptions(model: model) }
            }
            .disabled(state.selectedImageModel == nil)
            .help("Make several \(product)s at once: one for each line of a list, or the same one with a setting moved a step each time")

            // Only for the models that can be held to a pose.
            if let model = state.selectedImageModel, ImageHelper.pose.isOffered(for: model.spec.family) {
                Button {
                    showsPose.toggle()
                } label: {
                    toolLabel("Pose", "figure.stand", named: named)
                }
                .popover(isPresented: $showsPose, arrowEdge: .top) { PoseEditor(model: model) }
                .help("Describe a pose in words and have the chat model set a figure to it, or set the figure by hand")
            }

            Button {
                showsAddOns.toggle()
            } label: {
                toolLabel(addOnsLabel, "puzzlepiece.extension", named: named)
            }
            .popover(isPresented: $showsAddOns, arrowEdge: .top) {
                if let model = state.selectedImageModel { ImageAddOnsPopover(model: model) }
            }
            .disabled(state.selectedImageModel?.spec.family.hasAddOns != true)
            .help(state.selectedImageModel?.spec.family.hasAddOns == false ? "SpeedRacer does not use add-ons with this model"
                  : "Styles and looks to draw with, from the add-ons that fit this model")
        }
        .fixedSize()
    }

    @ViewBuilder private func toolLabel(_ title: String, _ image: String, named: Bool) -> some View {
        if named {
            Label(title, systemImage: image)
        } else if let count = title.firstIndex(of: "(").map({ String(title[$0...]) }) {
            Label(count, systemImage: image).accessibilityLabel(title)
        } else {
            Label(title, systemImage: image).labelStyle(.iconOnly)
        }
    }

    /// The line of text beside or under the buttons: the longest way of saying it that fits. It asks for no more room
    /// than the shortest takes; with `cut`, for none, and the shortest is cut in the middle when even it does not fit.
    @ViewBuilder private func footer(cut: Bool) -> some View {
        let longest = ViewThatFits(in: .horizontal) {
            ForEach(Array(footers.dropLast().enumerated()), id: \.offset) { _, text in
                Text(text).lineLimit(1).fixedSize()
            }
            Text(footers.last ?? "").lineLimit(1).truncationMode(.middle)
        }
        Group {
            if cut {
                longest.frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                Text(footers.last ?? "").lineLimit(1).fixedSize().hidden()
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .trailing) { longest }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var placeholder: String {
        if state.images.engineBinary == nil { return "Install the image engine to start" }
        guard let model = state.selectedImageModel else { return "Choose an image model to start" }
        if state.images.editor(for: model) != nil { return "Describe what should be different: “now standing by the window, evening light”" }
        switch state.images.basis(for: model)?.use {
        case .keep where !model.spec.family.keepsPersonAndScene: return "Describe the new picture: who it shows, where, and what they are doing now"
        case .keep: return "Describe what should be different: “now standing by the window, evening light”"
        case .redraw: return "Describe the picture as it should be now"
        case .begin: return "Describe what happens next: “she turns and walks toward the door”"
        case nil:
            if makesClips { return "Describe a few seconds: who or what, what moves, and how the camera sees it" }
            return state.images.lacksStartingPicture(model) ? "Add a photo to change, or choose a picture and Use as Starting Point" : "Describe a picture"
        }
    }

    /// Whether the chosen model makes clips, which have a length and no add-ons.
    private var makesClips: Bool { state.selectedImageModel?.spec.family.makesVideo == true }

    private var product: String { state.selectedImageModel?.spec.family.product ?? "picture" }

    private var lockedShape: ImageShape? {
        state.selectedImageModel.flatMap { state.images.lockedShape(for: $0) }
    }

    private var canGenerate: Bool {
        // A prompt that is being rewritten is about to be another. A list of lines can do without one: each line is a prompt then.
        let center = state.images
        let hasPrompt = !center.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || center.batchKind == .lines && !ImageBatch.lines(of: center.batchLines).isEmpty
        return center.canGenerate && center.rewrite == nil && hasPrompt
    }

    /// How many pictures Return makes now.
    private var pictureCount: Int {
        state.selectedImageModel.map { state.images.pictureCount(for: state.images.draft, with: $0) } ?? 1
    }

    /// Says when Return makes more than one picture, so that a batch left on is not forgotten.
    private var batchLabel: String {
        guard let model = state.selectedImageModel else { return "Several" }
        let count = state.images.variations(of: state.images.draft, for: model).count
        return count > 1 ? "Several (\(count))" : "Several"
    }

    private var canRewrite: Bool {
        state.images.canRewrite && !state.images.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var rewriteHelp: String {
        guard let model = state.selectedImageModel else { return "Has the chat model rewrite what you typed into a prompt that suits the image model" }
        guard let writer = state.selectedModel else {
            return "Choose a model in Chat first. It can then rewrite what you typed into a prompt that suits \(model.name)"
        }
        if state.engineBinary == nil { return "Install the engine in Chat first. \(writer.name) can then rewrite what you typed into a prompt that suits \(model.name)" }
        return "Have \(writer.name) rewrite what you typed into a prompt that suits \(model.name) (⌘R). The arrow offers \(ImageCenter.versionCount) versions to choose among (⇧⌘R)."
    }

    private func generate() {
        guard canGenerate else { return }
        state.images.generate(state.images.draft)
    }

    private func shapeLabel(_ shape: ImageShape) -> String {
        guard let model = state.selectedImageModel else { return shape.label }
        let size = shape.size(for: model.spec)
        return "\(shape.label) · \(size.width) × \(size.height)"
    }

    /// Says when something is set away from what the model would choose, so it is not forgotten.
    private var optionsLabel: String {
        let changed = PictureText.optionsSet(state.settings.images, for: state.selectedImageModel)
        return changed == 0 ? "Options" : "Options (\(changed) set)"
    }

    /// Says when add-ons are on, so a style left on is not forgotten.
    private var addOnsLabel: String {
        let on = state.selectedImageModel.map { state.images.uses(for: $0).count } ?? 0
        return on == 0 ? "Add-ons" : "Add-ons (\(on) on)"
    }

    /// What the line under the prompt says, from the longest way of saying it to the shortest.
    private var footers: [String] { PictureText.footers(state, prompt: state.images.draft) }
}

/// Shown above the prompt while the chat model's versions of it are waiting to be chosen among.
struct PromptVersions: View {
    @Environment(AppState.self) private var state
    let rewritten: ImageCenter.Rewritten

    var body: some View {
        let center = state.images
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "wand.and.stars")
                Text("\(rewritten.versions.count) versions for \(rewritten.modelName) by \(rewritten.writerName). Click one to use it.")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Button {
                    center.putBackDraft()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .help("Keep what you typed, and put the versions away")
                .accessibilityLabel("Put the versions away")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            ForEach(Array(rewritten.versions.enumerated()), id: \.offset) { index, version in
                Button {
                    center.choose(version: index)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(index + 1)")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(version)
                            .font(.callout)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.background, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // In full, for one that is longer than its three lines.
                .help(version)
                .accessibilityLabel("Version \(index + 1): \(version)")
            }
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
    }
}

/// Shown above the prompt while the next picture starts from an earlier one: which picture, and how it is used.
struct StartingPointStrip: View {
    @Environment(AppState.self) private var state
    let picture: GeneratedImage
    /// The starting point as the chosen model can use it.
    let basis: ImageBasis
    let model: InstalledImageModel

    var body: some View {
        @Bindable var center = state.images
        let canKeep = center.canKeep(model)
        HStack(alignment: .top, spacing: 10) {
            Button {
                center.selectedPictureID = picture.id
            } label: {
                Color.clear
                    .frame(width: 54, height: 54)
                    .overlay {
                        if let image = center.thumbnail(for: picture) {
                            Image(nsImage: image).resizable().scaledToFill()
                        } else {
                            Rectangle().fill(.quaternary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("Show this picture")
            .accessibilityLabel("The starting picture")

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Toggle(basis.use == .begin ? "Carry on from each new clip" : "Continue from each new picture", isOn: $center.continuesFromNewest)
                        .toggleStyle(.checkbox)
                        .help(basis.use == .begin
                            ? "When a clip is finished, begin the next with its last frame, to make a run of clips that follow one another"
                            : "When a picture is finished, start the next from it instead, to make a run of pictures that follow one another")
                    Button {
                        center.clearStartingPoint()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Make the next picture from a description alone")
                    .accessibilityLabel("Clear the starting point")
                }
                // Side by side where there is room, one above the other in a narrow window.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        usePicker(canKeep: canKeep)
                        settings
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        usePicker(canKeep: canKeep)
                        settings
                    }
                }
                Text(explanation(canKeep: canKeep))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    // In a narrow window there is room for less of it.
                    .help(explanation(canKeep: canKeep))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !canKeep, editor == nil, basis.use != .begin, ImageHelper.likeness.isOffered(for: model.spec.family) {
                    ImageHelperAction(helper: .likeness, family: model.spec.family)
                }
                if !canKeep, editor == nil, basis.use != .begin, let other = center.modelsThatKeep.first {
                    if center.modelsThatKeep.count == 1 {
                        Button("Use \(other.name) to Keep the Person and Scene") { center.keep(with: other) }
                            .help("\(other.name) can be shown a picture and asked for a new one with the same person and place")
                    } else {
                        keeperMenu("Keep the Person and Scene With")
                    }
                }
            }
        }
        .controlSize(.small)
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
    }

    /// Says what the picture is the start of. A clip is used from where it ends.
    private var title: String {
        switch (basis.use == .begin, picture.isClip) {
        case (true, true): return "The next clip carries on from the end of this one"
        case (true, false): return "The next clip begins with this picture"
        case (false, true): return "The next picture starts from this clip's last frame"
        case (false, false): return "The next picture starts from this one"
        }
    }

    /// Whether another model here could keep this picture's person and scene in place of the chosen one.
    private var hasOtherKeepers: Bool {
        state.images.modelsThatKeep.contains { $0.id != model.id }
    }

    /// Every model here that can keep a picture's person and scene, to choose which one changes this picture.
    private func keeperMenu(_ title: String) -> some View {
        Menu(title) {
            ForEach(state.images.modelsThatKeep) { other in
                let name = "\(other.name) — \(other.spec.family.label)"
                Button {
                    state.images.keep(with: other)
                } label: {
                    if other.id == model.id {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
            Divider()
            Button("Get More Models That Keep a Person and Scene…") {
                state.showImageModelSearch(for: .changing)
                state.show(.imageModels)
            }
        }
        .fixedSize()
        .help("The models on this Mac that can be shown a picture and asked for a new one with the same person and place")
    }

    /// The ways a starting picture can be used, the last of them with a second model's help.
    private enum Way: Hashable {
        case keep, redraw, editFirst

        var label: String {
            switch self {
            case .keep: return ImageBasis.Use.keep.label
            case .redraw: return ImageBasis.Use.redraw.label
            case .editFirst: return "Edit It First"
            }
        }
    }

    /// The model that edits the picture first, when that is how it is used.
    private var editor: InstalledImageModel? { state.images.editor(for: model) }

    private var way: Binding<Way> {
        Binding(get: { editor != nil ? .editFirst : basis.use == .keep ? .keep : .redraw }, set: { way in
            state.images.editsFirst = way == .editFirst
            if way == .keep { state.images.startingPoint?.use = .keep }
            if way == .redraw { state.images.startingPoint?.use = .redraw }
        })
    }

    @ViewBuilder private func usePicker(canKeep: Bool) -> some View {
        let ways: [Way] = (canKeep ? [.keep, .redraw] : [.redraw]) + (state.images.canEditFirst(model) ? [.editFirst] : [])
        if basis.use == .begin {
            EmptyView()
        } else if model.spec.family.needsStartingPicture {
            Text("Keeps the person and scene")
                .font(.callout.weight(.medium))
                .fixedSize()
        } else if ways.count > 1 {
            Picker("How it is used", selection: way) {
                ForEach(ways, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        } else {
            Text("Drawn over")
                .font(.callout.weight(.medium))
                .fixedSize()
        }
    }

    /// What can be set for the way the picture is used.
    @ViewBuilder private var settings: some View {
        if editor != nil {
            finishSlider
            if state.images.editors.count > 1 { editorMenu }
        } else {
            if basis.use == .redraw { changeSlider }
            if holdsLook { keepSlider }
            if basis.use == .keep, hasOtherKeepers { keeperMenu("With \(model.name)") }
        }
    }

    private var finishSlider: some View {
        HStack(spacing: 8) {
            Text("Finish")
                .foregroundStyle(.secondary)
                .fixedSize()
            Slider(value: Binding(get: { state.images.finishChange }, set: { state.images.finishChange = $0 }), in: ImageBatch.finishRange, step: 0.05)
                .frame(width: 150)
            Text("\(Int((state.images.finishChange * 100).rounded()))%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
        .help("How far \(model.name) may move from the edited picture. A little leaves the edit nearly as it is; more gives more of \(model.name)’s own look, and lets the face drift.")
    }

    /// The models here that can edit the picture first, to choose which one does.
    private var editorMenu: some View {
        Menu("Edited by \(editor?.name ?? "")") {
            ForEach(state.images.editors) { other in
                let name = "\(other.name) — \(other.spec.family.label)"
                Button {
                    state.images.editorPath = other.id
                } label: {
                    if other.id == editor?.id {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
        }
        .fixedSize()
        .help("The models on this Mac that can change a picture and keep the person and place in it")
    }

    private var changeSlider: some View {
        HStack(spacing: 8) {
            Text("Change")
                .foregroundStyle(.secondary)
                .fixedSize()
            Slider(value: change, in: ImageBasis.changeRange, step: 0.05)
                .frame(width: 150)
            Text("\(Int((basis.change * 100).rounded()))%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
        .help("How far the new picture may move from this one. A little keeps it nearly as it is; a lot keeps only the rough layout.")
    }

    /// True for a model that is shown the picture through the likeness files, which can be held to its look more or less firmly.
    private var holdsLook: Bool {
        basis.use == .keep && !model.spec.family.keepsPersonAndScene
    }

    private var keepSlider: some View {
        HStack(spacing: 8) {
            Text("Keep")
                .foregroundStyle(.secondary)
                .fixedSize()
            Slider(value: firmness, in: ImageBasis.firmnessRange, step: 0.05)
                .frame(width: 150)
            Text("\(Int((basis.firmness * 100).rounded()))%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
        .help("How firmly the new picture is held to this one's look. Higher keeps more of the room, the clothes and the person, and leaves less room for what the prompt changes. \(Int(ImageBasis.usualFirmness * 100))% is the usual.")
    }

    private var use: Binding<ImageBasis.Use> {
        Binding(get: { basis.use }, set: { state.images.startingPoint?.use = $0 })
    }

    private var firmness: Binding<Double> {
        Binding(get: { basis.firmness }, set: { state.images.startingPoint?.firmness = $0 })
    }

    private var change: Binding<Double> {
        Binding(get: { basis.change }, set: { state.images.startingPoint?.change = $0 })
    }

    private func explanation(canKeep: Bool) -> String {
        if let editor {
            return "\(editor.name) changes this picture as you describe and keeps the person and place. Then \(model.name) draws lightly over the result, "
                + "to give it its own look. Say what should be different. Two models take turns, so this takes longer."
        }
        switch basis.use {
        case .begin:
            return picture.isClip
                ? "\(model.name) begins the new clip with this clip's last frame, so the two can be played one after the other. Say what happens next."
                : "\(model.name) makes this picture the first frame of a clip, cut to the clip's shape. Say what moves and how."
        case .keep where model.spec.family.needsStartingPicture:
            // Qwen Image Edit as released draws each of its 20 steps twice: half an hour a picture on an M3 Pro.
            let slow = state.images.request(prompt: "", for: model).steps > 8
                ? " At this many steps it is very slow: the Lightning add-on, with Steps at 4 and Guidance at 1, is several times quicker."
                : ""
            return "\(model.name) looks at this picture and draws a new one with the same person and place. Say what should be different.\(slow)"
        case .keep where !model.spec.family.keepsPersonAndScene:
            // An SDXL model with the likeness files: it is shown the picture, and what comes out is alike, not the same.
            return "\(model.name) looks at this picture and draws a new one with its look: the person, what they wear and the place come out alike, not identical. Describe the whole new picture."
        case .keep:
            return "\(model.name) looks at this picture and draws a new one with the same person and place. Say what should be different. It takes two to three times as long as a picture from a description alone."
        case .redraw where canKeep:
            return "The new picture is drawn over this one, in the same shape. Its layout and colors carry over; the person's face is not held, and changes more the further the slider goes."
        case .redraw where ImageHelper.likeness.isOffered(for: model.spec.family):
            return "\(model.name) can only draw over a picture as it is: the layout and colors carry over, but the person's face is not held. With the likeness files it can look at the picture and keep the look of the person and place."
        case .redraw:
            let other = state.images.modelsThatKeep.isEmpty ? " A model made for editing keeps both: look for FLUX.2 klein, FLUX.3 Klein or Qwen Image Edit in Image Models." : ""
            return "\(model.name) can only draw over a picture: the layout and colors carry over, but the person's face is not held.\(other)"
        }
    }
}

/// Shown above the prompt while the next picture is held to a pose: whose pose or which, and how firmly.
struct PoseStrip: View {
    @Environment(AppState.self) private var state
    /// The picture the pose was read from. `nil` for a pose that was described.
    let picture: GeneratedImage?
    let pose: ImagePose
    /// The chosen model, when there is one.
    let model: InstalledImageModel?
    /// Opens the editor of a described pose.
    var edit: () -> Void = {}

    var body: some View {
        let center = state.images
        let offered = model.map { ImageHelper.pose.isOffered(for: $0.spec.family) } ?? false
        let ready = model.map { center.isReady(.pose, for: $0) } ?? false
        HStack(alignment: .top, spacing: 10) {
            Button {
                if let picture { center.selectedPictureID = picture.id } else { edit() }
            } label: {
                Color.black
                    .frame(width: 54, height: 54)
                    .overlay {
                        if let sketch = center.poseSketch(for: model) {
                            Image(nsImage: sketch).resizable().scaledToFit()
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help(picture == nil ? "The figure, set to the pose that was described. Click to change it." : "The pose as it was read from the picture. Click to show the picture.")
            .accessibilityLabel("The pose to follow")

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(pose.described?.summary ?? title)
                    Spacer(minLength: 8)
                    if picture == nil, offered {
                        Button("Change…", action: edit)
                            .buttonStyle(.link)
                            .help("Describe the pose again, or set the figure by hand")
                    }
                    Button {
                        center.clearPose()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Let the next picture choose its own pose")
                    .accessibilityLabel("Clear the pose")
                }
                if offered, ready {
                    HStack(spacing: 8) {
                        Text("Hold")
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Slider(value: strength, in: ImagePose.strengthRange, step: 0.05)
                            .frame(width: 150)
                        Text("\(Int((pose.strength * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)
                    }
                    .help("How firmly the new picture is held to the pose. Lower lets the model move a little from it, which can look more natural.")
                }
                Text(explanation(offered: offered, ready: ready))
                    .font(.caption)
                    .foregroundStyle(offered ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                    .lineLimit(2)
                    .help(explanation(offered: offered, ready: ready))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let model, offered, !ready {
                    ImageHelperAction(helper: .pose, family: model.spec.family)
                }
            }
        }
        .controlSize(.small)
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
    }

    private var title: String { PictureText.poseTitle(pose, from: picture) }

    private var strength: Binding<Double> {
        Binding(get: { pose.strength }, set: { state.images.poseGuide?.strength = $0 })
    }

    private func explanation(offered: Bool, ready: Bool) -> String {
        PictureText.poseExplanation(pose, with: model, in: center)
    }

    private var center: ImageCenter { state.images }
}

/// Behind the Pose button: a pose put in words for the chat model to set a figure to, and the figure's parts to set by hand.
struct PoseEditor: View {
    @Environment(AppState.self) private var state
    let model: InstalledImageModel
    @ViewState private var words = ""
    @FocusState private var wordsFocused: Bool

    var body: some View {
        let center = state.images
        let described = center.poseGuide?.described
        let shown = described ?? PoseDescription()
        VStack(alignment: .leading, spacing: 10) {
            Text("Describe a pose")
                .font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                TextField("sitting on a chair, legs crossed, one hand at her chin", text: $words, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...3)
                    .focused($wordsFocused)
                    .onSubmit(describe)
                if center.poseWriting != nil {
                    Button("Stop") { center.cancelPoseWriting() }
                } else {
                    Button("Set the Pose", action: describe)
                        .disabled(!center.canDescribePose || words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help(state.selectedModel.map { "\($0.name) reads the words and sets the figure" } ?? "Choose a chat model to have it set the figure")
                }
            }
            Group {
                if let writing = center.poseWriting {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("\(writing.writerName): \(writing.stage)…")
                    }
                } else if let error = center.poseError {
                    Text(error).foregroundStyle(.orange)
                } else if state.selectedModel == nil {
                    Text("Choose a chat model in Chat to have it set the figure from your words. Without one, set the figure by hand below.")
                } else {
                    Text("\(state.selectedModel?.name ?? "The chat model") sets the figure below to what you describe. Change anything it got wrong by hand.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack(alignment: .top, spacing: 14) {
                Color.black
                    .frame(width: 150, height: 150)
                    .overlay {
                        if let sketch = center.sketch(of: shown, for: model) {
                            Image(nsImage: sketch).resizable().scaledToFit()
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .opacity(described == nil ? 0.45 : 1)
                    .accessibilityLabel("The figure: \(shown.summary)")
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
                    row("Body", \.body)
                    row("Facing", \.facing)
                    row("Shows", \.shot)
                    row("Head", \.head)
                    row("Right arm", \.rightArm)
                    row("Left arm", \.leftArm)
                    row("Right leg", \.rightLeg)
                    row("Left leg", \.leftLeg)
                }
            }
            HStack {
                Text("Right and left are the person's own. Say the pose in the prompt as well.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                if described == nil {
                    Button("Use This Pose") { center.setPose(shown) }
                        .help("Hold the next picture to the figure as it is set here")
                } else {
                    Button("Clear the Pose") { center.clearPose() }
                }
            }
        }
        .controlSize(.small)
        .padding(14)
        .frame(width: 470)
        .onAppear {
            words = center.poseGuide?.words ?? ""
            wordsFocused = true
        }
    }

    private func describe() {
        state.images.describePose(words)
    }

    /// One part of the pose, to choose by hand. Choosing sets the pose.
    private func row<Value: Hashable & CaseIterable & Identifiable & PoseLabeled>(_ title: String, _ path: WritableKeyPath<PoseDescription, Value>) -> some View
    where Value.AllCases: RandomAccessCollection {
        let center = state.images
        return GridRow {
            Text(title)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Picker(title, selection: Binding(get: { (center.poseGuide?.described ?? PoseDescription())[keyPath: path] }, set: { value in
                var pose = center.poseGuide?.described ?? PoseDescription()
                pose[keyPath: path] = value
                center.setPose(pose)
            })) {
                ForEach(Value.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 190, alignment: .leading)
        }
    }
}

/// The parts of a pose, each of which has a name to show.
protocol PoseLabeled { var label: String { get } }
extension PoseDescription.Body: PoseLabeled {}
extension PoseDescription.Facing: PoseLabeled {}
extension PoseDescription.Shot: PoseLabeled {}
extension PoseDescription.Head: PoseLabeled {}
extension PoseDescription.Arm: PoseLabeled {}
extension PoseDescription.Leg: PoseLabeled {}

/// Behind the Several button: whether Return makes one picture or several, and how those differ.
struct ImageBatchOptions: View {
    @Environment(AppState.self) private var state
    let model: InstalledImageModel

    var body: some View {
        @Bindable var center = state.images
        let product = model.spec.family.product
        let settings = center.batchSettings(for: model)
        let setting = settings.contains(center.batchSetting) ? center.batchSetting : .seed
        VStack(alignment: .leading, spacing: 12) {
            Picker("Return makes", selection: $center.batchKind) {
                Text("One \(product)").tag(ImageBatch.Kind.one)
                Text("A \(product) for each line of a list").tag(ImageBatch.Kind.lines)
                Text("The same \(product) several times, one thing changed").tag(ImageBatch.Kind.stepped)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            switch center.batchKind {
            case .one:
                EmptyView()
            case .lines:
                TextEditor(text: $center.batchLines)
                    .font(.body)
                    .frame(height: 120)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                    .accessibilityLabel("What differs from \(product) to \(product), one to a line")
                Text("Each line is added to the prompt and makes one \(product): “standing by the window”, “sitting on the floor”. "
                     + "With a starting picture, every one of them starts from it. With no prompt, each line is the whole prompt.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .stepped:
                Picker("What changes", selection: Binding(get: { setting }, set: { center.batchSetting = $0 })) {
                    ForEach(settings) { Text($0.label).tag($0) }
                }
                .fixedSize()
                Stepper("\(center.batchCount) \(product)s", value: $center.batchCount, in: ImageBatch.countRange)
                    .fixedSize()
                if let range = setting.range {
                    let ends = center.batchEnds(of: setting)
                    end("From", value: ends.first, in: range, of: setting) { center.setBatchEnds(first: $0, last: ends.last, of: setting) }
                    end("To", value: ends.last, in: range, of: setting) { center.setBatchEnds(first: ends.first, last: $0, of: setting) }
                }
                Text(PictureText.batchExplanation(of: setting, product: product, modelName: model.name))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if center.batchKind != .one {
                Text(PictureText.batchSummary(center, prompt: center.draft, for: model))
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    private func end(_ title: String, value: Double, in range: ClosedRange<Double>, of setting: ImageBatch.Setting, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
            Slider(value: Binding(get: { value }, set: set), in: range, step: setting.step)
            Text(setting.describe(value))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
    }
}

/// The settings behind the Options button.
struct ImageOptions: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        let recipe = state.selectedImageModel?.recipe ?? ImageRecipe(steps: 20, guidance: 7)
        let settings = state.settings.images
        let product = state.selectedImageModel?.spec.family.product ?? "picture"
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Steps") {
                    HStack {
                        Slider(value: steps(default: recipe.steps), in: Double(ImageRecipe.stepRange.lowerBound)...Double(ImageRecipe.stepRange.upperBound), step: 1)
                        Text("\(settings.steps ?? recipe.steps)").monospacedDigit().frame(width: 34, alignment: .trailing)
                    }
                }
                LabeledContent("Guidance") {
                    if recipe.guidanceKind == .fixed {
                        Text("Not used by this model")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        HStack {
                            Slider(value: guidance(default: recipe.guidance), in: ImageRecipe.guidanceRange, step: 0.5)
                            Text(String(format: "%.1f", settings.guidance ?? recipe.guidance)).monospacedDigit().frame(width: 34, alignment: .trailing)
                        }
                    }
                }
                HStack {
                    Text(PictureText.recipeNote(recipe, isFewStep: state.selectedImageModel?.spec.isFewStep == true))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Use the Model's") {
                        state.settings.images.steps = nil
                        state.settings.images.guidance = nil
                    }
                    .disabled(settings.steps == nil && (settings.guidance == nil || recipe.guidanceKind == .fixed))
                    .help("Go back to the steps and guidance that suit this model")
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Make the same \(product) again", isOn: hasSeed)
                if settings.seed != nil {
                    LabeledContent("Seed") {
                        TextField("Seed", value: seed, format: .number.grouping(.never))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 140)
                    }
                }
                Text("Each \(product) starts from random noise, chosen by a number called the seed. The same seed, prompt and settings give the same \(product), so you can change one thing and see what it does.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("Leave out")
                TextField("For example: blurry, text, extra fingers", text: $state.settings.images.negativePrompt, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...3)
                    .disabled(recipe.guidanceKind != .prompt)
                if recipe.guidanceKind != .prompt {
                    Text("This model draws from the prompt alone, so it has no use for a list of things to avoid. Say what you do want in the prompt instead.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if recipe.guidance < 2, settings.guidance == nil {
                    Text("This model pays little attention to what is listed here: it runs with almost no guidance.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private func steps(default fallback: Int) -> Binding<Double> {
        Binding(get: { Double(state.settings.images.steps ?? fallback) },
                set: { state.settings.images.steps = Int($0.rounded()) })
    }

    private func guidance(default fallback: Double) -> Binding<Double> {
        Binding(get: { state.settings.images.guidance ?? fallback },
                set: { state.settings.images.guidance = $0 })
    }

    private var hasSeed: Binding<Bool> {
        Binding(get: { state.settings.images.seed != nil },
                set: { state.settings.images.seed = $0 ? (state.images.selectedPicture?.request.seed ?? ImageRequest.randomSeed()) : nil })
    }

    private var seed: Binding<Int> {
        Binding(get: { state.settings.images.seed ?? 0 },
                set: { state.settings.images.seed = min(max($0, ImageSettings.seedRange.lowerBound), ImageSettings.seedRange.upperBound) })
    }
}

// MARK: - Model menu and status

/// The menu under the prompt for choosing which installed image model draws.
struct ImageModelPicker: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Menu {
            if state.images.installed.isEmpty {
                Text("No image models installed yet")
            }
            ForEach(state.images.installed) { model in
                Button {
                    state.images.select(model)
                } label: {
                    if model.id == state.settings.images.selectedModelPath {
                        Label(title(model), systemImage: "checkmark")
                    } else {
                        Text(title(model))
                    }
                }
            }
            Divider()
            Button("Manage Installed Image Models…") {
                state.imageBrowserSource = .installed
                state.show(.imageModels)
            }
            Button("Get More Image Models…") {
                if state.imageBrowserSource == .installed,
                   let first = state.settings.repositories.first(where: { $0.kind == .huggingFace }) {
                    state.imageBrowserSource = .repository(first.id)
                }
                state.show(.imageModels)
            }
        } label: {
            Label(state.selectedImageModel?.name ?? "Choose an Image Model", systemImage: "paintpalette")
                .labelStyle(.titleAndIcon)
        }
        .fixedSize()
        .help("Choose which model draws")
    }

    private func title(_ model: InstalledImageModel) -> String {
        "\(model.name) — \(model.spec.family.label)" + (model.isReady ? "" : " (needs parts)")
    }
}

/// The image engine's state at the foot of the gallery.
struct ImageEngineStatusView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let center = state.images
        HStack(spacing: 8) {
            indicator
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            if case .ready = center.engine.state, !center.isWorking {
                Button {
                    center.unloadModel()
                } label: {
                    Image(systemName: "eject.fill")
                }
                .buttonStyle(.borderless)
                .help("Unload the image model and free its memory")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder private var indicator: some View {
        switch state.images.engine.state {
        case .loading:
            ProgressView().controlSize(.small)
        case .ready:
            Image(systemName: "circle.fill").foregroundStyle(.green).imageScale(.small)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .stopped:
            Image(systemName: "circle").foregroundStyle(.secondary).imageScale(.small)
        }
    }

    private func name(_ path: String) -> String {
        state.images.installed.first { $0.id == path }?.name ?? (path as NSString).lastPathComponent
    }

    private var title: String {
        switch state.images.engine.state {
        case .loading: return "Starting image engine…"
        case .ready: return "Image engine ready"
        case .failed: return "Image engine problem"
        case .stopped: return state.images.engineBinary == nil ? "Image engine not installed" : "Image engine idle"
        }
    }

    private var subtitle: String {
        switch state.images.engine.state {
        case .loading(let path), .ready(let path): return name(path)
        case .failed(let message): return message
        case .stopped:
            return state.images.engineBinary == nil ? "Install it to make pictures"
                : "The model loads when you ask for a \(state.selectedImageModel?.spec.family.product ?? "picture")"
        }
    }
}

/// The colored pill saying how an image model fits this Mac's memory.
struct ImageFitBadge: View {
    let estimate: ImageEstimate

    private var color: Color {
        switch estimate.fit {
        case .comfortable: return .green
        case .tight: return .orange
        case .tooLarge: return .red
        }
    }

    private var symbol: String {
        switch estimate.fit {
        case .comfortable: return "checkmark.circle.fill"
        case .tight: return "exclamationmark.triangle.fill"
        case .tooLarge: return "xmark.octagon.fill"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).imageScale(.small)
            Text(estimate.fit.label).lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .foregroundStyle(color)
        .background(color.opacity(0.14), in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Clips

/// Plays a clip over and over, as soon as it is shown. The clips have no sound.
struct ClipPlayer: NSViewRepresentable {
    let file: URL

    final class Coordinator {
        var player: AVQueuePlayer?
        var looper: AVPlayerLooper?
        var file: URL?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.showsFullScreenToggleButton = true
        load(into: view, context.coordinator)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if context.coordinator.file != file { load(into: view, context.coordinator) }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        coordinator.player?.pause()
        coordinator.looper = nil
        view.player = nil
    }

    private func load(into view: AVPlayerView, _ coordinator: Coordinator) {
        coordinator.player?.pause()
        let player = AVQueuePlayer()
        player.isMuted = true
        coordinator.looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: file))
        coordinator.player = player
        coordinator.file = file
        view.player = player
        player.play()
    }
}
