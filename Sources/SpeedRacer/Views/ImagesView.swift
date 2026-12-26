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
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6))
                if let data = job.preview, let image = NSImage(data: data) {
                    // The preview is a small, rough reading of the unfinished picture, so it is shown soft.
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.medium)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    ProgressView().controlSize(.large)
                }
            }
            .aspectRatio(CGFloat(job.request.width) / CGFloat(job.request.height), contentMode: .fit)
            .frame(maxWidth: CGFloat(job.request.width), maxHeight: CGFloat(job.request.height))

            VStack(spacing: 6) {
                if let fraction = job.progress.fraction {
                    ProgressView(value: fraction).frame(maxWidth: 320)
                } else {
                    ProgressView().progressViewStyle(.linear).frame(maxWidth: 320)
                }
                Text(state.waiting[.picture]?.waiting ?? job.progress.label(isClip: job.request.isClip))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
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
                Text(facts)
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

    private var facts: String {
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

    var body: some View {
        @Bindable var state = state
        @Bindable var center = state.images
        VStack(spacing: 6) {
            if let model = state.selectedImageModel, let picture = center.startingPicture, let basis = center.basis(for: model) {
                StartingPointStrip(picture: picture, basis: basis, model: model)
            }
            if let guide = center.poseGuide, let picture = center.posePicture {
                PoseStrip(picture: picture, pose: guide, model: state.selectedImageModel)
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
                    Button(action: center.rewriteDraft) {
                        Image(systemName: "wand.and.stars").font(.system(size: 19))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(canRewrite ? AnyShapeStyle(.secondary) : AnyShapeStyle(.quaternary))
                    .disabled(!canRewrite)
                    .padding(.bottom, 6)
                    .keyboardShortcut("r", modifiers: .command)
                    .help(rewriteHelp)
                    .accessibilityLabel("Rewrite the Prompt for This Model")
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
                    .help("Make the \(product) (Return). Option-Return adds a line.")
                }
            }
            HStack(spacing: 10) {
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
                    Label(optionsLabel, systemImage: "slider.horizontal.3")
                }
                .popover(isPresented: $showsOptions, arrowEdge: .top) { ImageOptions() }
                .help("Steps, guidance, seed, and what to leave out")

                Button {
                    showsAddOns.toggle()
                } label: {
                    Label(addOnsLabel, systemImage: "puzzlepiece.extension")
                }
                .popover(isPresented: $showsAddOns, arrowEdge: .top) {
                    if let model = state.selectedImageModel { ImageAddOnsPopover(model: model) }
                }
                .disabled(state.selectedImageModel?.spec.family.hasAddOns != true)
                .help(makesClips ? "There are no add-ons for the models that make clips" : "Styles and looks to draw with, from the add-ons that fit this model")

                Text(footer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .trailing)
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

    private var placeholder: String {
        if state.images.engineBinary == nil { return "Install the image engine to start" }
        guard let model = state.selectedImageModel else { return "Choose an image model to start" }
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
        // A prompt that is being rewritten is about to be another.
        state.images.canGenerate && state.images.rewrite == nil && !state.images.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
        return "Have \(writer.name) rewrite what you typed into a prompt that suits \(model.name) (⌘R)"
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
        let settings = state.settings.images
        // Settings the chosen model has no use for are not sent to it, so they are not counted either.
        let kind = state.selectedImageModel?.recipe.guidanceKind ?? .prompt
        var changed = 0
        if settings.steps != nil { changed += 1 }
        if settings.guidance != nil, kind != .fixed { changed += 1 }
        if settings.seed != nil { changed += 1 }
        if kind == .prompt, !settings.negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { changed += 1 }
        return changed == 0 ? "Options" : "Options (\(changed) set)"
    }

    /// Says when add-ons are on, so a style left on is not forgotten.
    private var addOnsLabel: String {
        let on = state.selectedImageModel.map { state.images.uses(for: $0).count } ?? 0
        return on == 0 ? "Add-ons" : "Add-ons (\(on) on)"
    }

    private var footer: String {
        guard let model = state.selectedImageModel else { return "" }
        if let rewrite = state.images.rewrite {
            // Short, so that what is going on is not cut out of the middle of it. Loading names the chat model.
            return "Rewriting the prompt · \(rewrite.stage)"
        }
        if !model.isReady {
            return "This model needs parts that are not on this Mac. Get them in Image Models."
        }
        if let helper = state.images.missingHelpers(for: model).first {
            return "Get the \(helper.label.lowercased()) files above first"
        }
        if state.images.lacksStartingPicture(model) {
            return state.images.pictures.isEmpty
                ? "Needs a picture: add a photo with the button by the prompt"
                : "Needs a picture: add a photo, or Use as Starting Point"
        }
        if state.images.job?.workflowName != nil {
            return "A workflow is making a picture. Yours \(state.images.nextJob == nil ? "comes after it" : "is next")."
        }
        let request = state.images.request(prompt: "", for: model)
        let steps = "\(request.basis?.stepsDrawn(of: request.steps) ?? request.steps) steps"
        let expected = state.images.expectedSeconds(request, with: model).map { ImageTimings.describe(seconds: $0) }
        // A clip has one more thing to choose beside this line, which leaves it less room. The model's name is in its menu.
        if let frames = request.frames { return ([steps, "\(frames) frames"] + (expected.map { [$0] } ?? [])).joined(separator: " · ") }
        return ([model.name, steps] + (expected.map { [$0] } ?? []) + ["runs entirely on this Mac"]).joined(separator: " · ")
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
                        if basis.use == .redraw { changeSlider }
                        if basis.use == .keep, hasOtherKeepers { keeperMenu("With \(model.name)") }
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        usePicker(canKeep: canKeep)
                        if basis.use == .redraw { changeSlider }
                        if basis.use == .keep, hasOtherKeepers { keeperMenu("With \(model.name)") }
                    }
                }
                Text(explanation(canKeep: canKeep))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    // In a narrow window there is room for less of it.
                    .help(explanation(canKeep: canKeep))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !canKeep, basis.use != .begin, ImageHelper.likeness.isOffered(for: model.spec.family) {
                    ImageHelperAction(helper: .likeness, family: model.spec.family)
                }
                if !canKeep, basis.use != .begin, let other = center.modelsThatKeep.first {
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

    @ViewBuilder private func usePicker(canKeep: Bool) -> some View {
        if basis.use == .begin {
            EmptyView()
        } else if model.spec.family.needsStartingPicture {
            Text("Keeps the person and scene")
                .font(.callout.weight(.medium))
                .fixedSize()
        } else if canKeep {
            Picker("How it is used", selection: use) {
                ForEach(ImageBasis.Use.forPictures) { Text($0.label).tag($0) }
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

    private var use: Binding<ImageBasis.Use> {
        Binding(get: { basis.use }, set: { state.images.startingPoint?.use = $0 })
    }

    private var change: Binding<Double> {
        Binding(get: { basis.change }, set: { state.images.startingPoint?.change = $0 })
    }

    private func explanation(canKeep: Bool) -> String {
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

/// Shown above the prompt while the next picture is held to a pose: whose pose, and how firmly.
struct PoseStrip: View {
    @Environment(AppState.self) private var state
    let picture: GeneratedImage
    let pose: ImagePose
    /// The chosen model, when there is one.
    let model: InstalledImageModel?

    var body: some View {
        let center = state.images
        let offered = model.map { ImageHelper.pose.isOffered(for: $0.spec.family) } ?? false
        let ready = model.map { center.isReady(.pose, for: $0) } ?? false
        HStack(alignment: .top, spacing: 10) {
            Button {
                center.selectedPictureID = picture.id
            } label: {
                Color.black
                    .frame(width: 54, height: 54)
                    .overlay {
                        if let sketch = center.poseSketch {
                            Image(nsImage: sketch).resizable().scaledToFit()
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("The pose as it was read from the picture. Click to show the picture.")
            .accessibilityLabel("The pose to follow")

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text("The next picture follows the pose in “\(picture.title)”")
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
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

    private var strength: Binding<Double> {
        Binding(get: { pose.strength }, set: { state.images.poseGuide?.strength = $0 })
    }

    private func explanation(offered: Bool, ready: Bool) -> String {
        guard let model else { return "Choose an SDXL model to follow a pose." }
        if !offered { return "\(model.name) cannot follow a pose, so this is left out. SDXL models can." }
        if !ready { return "\(model.name) needs one more file to follow a pose. It is shared by every SDXL model." }
        return "Only the pose is taken: where the head, arms and legs are. Who is in the new picture and where comes from the prompt"
            + (center.basis(for: model)?.use == .keep ? " and the starting picture." : ". Start from a picture too, to keep a person and place.")
    }

    private var center: ImageCenter { state.images }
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
                    Text(modelNote(recipe))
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

    private func modelNote(_ recipe: ImageRecipe) -> String {
        let fewStep = state.selectedImageModel?.spec.isFewStep == true
        if recipe.guidanceKind == .fixed { return "A few-step model, made for \(recipe.steps) steps. More steps rarely help it." }
        let own = "\(recipe.steps) steps, guidance \(String(format: "%g", recipe.guidance))"
        return fewStep ? "A few-step model, made for \(own). More steps rarely help it."
                       : "More steps take longer and add detail up to a point. Guidance is how strictly the prompt is followed. This model suits \(own)."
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
