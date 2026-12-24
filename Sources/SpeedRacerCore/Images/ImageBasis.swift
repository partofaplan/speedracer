import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An earlier picture that the next one starts from, and how it is used.
public struct ImageBasis: Codable, Hashable, Sendable {
    public enum Use: String, Codable, CaseIterable, Identifiable, Sendable {
        /// The model looks at the picture and draws a new one with the same person and place, changed as
        /// the prompt says. Only models made for editing can do this.
        case keep
        /// The new picture is drawn over the old one: its layout and colors carry over, more or less.
        /// Any model that makes pictures can do this.
        case redraw
        /// The picture is the first frame of a clip, which moves on from it as the prompt says.
        /// This is the one use a model that makes clips has for a picture, and it is never chosen: see `resolved(for:)`.
        case begin

        public var id: String { rawValue }

        /// The uses there are to choose between, for a model that makes pictures.
        public static let forPictures: [Use] = [.keep, .redraw]

        public var label: String {
            switch self {
            case .keep: return "Keep the Person and Scene"
            case .redraw: return "Draw Over It"
            case .begin: return "Begin the Clip With It"
            }
        }
    }

    /// The picture in the gallery it starts from.
    public var pictureID: UUID
    public var use: Use
    /// For `redraw`: how far the new picture may move from the old one, from 0 (not at all) to 1 (entirely).
    public var change: Double

    public static let usualChange = 0.6
    /// Below this the picture barely changes; above it little of the old one is left.
    public static let changeRange = 0.2...0.9

    public init(pictureID: UUID, use: Use, change: Double = ImageBasis.usualChange) {
        self.pictureID = pictureID
        self.use = use
        self.change = min(max(change, Self.changeRange.lowerBound), Self.changeRange.upperBound)
    }

    /// The use a model of this family can make of the picture: keeping its person and scene where
    /// that was asked for and the family can, drawing over it otherwise. A model made only for
    /// changing pictures always keeps them.
    ///
    /// A model that makes clips begins the clip with the picture, whatever was asked for.
    public func resolved(for family: ImageFamily) -> ImageBasis {
        var basis = self
        if family.makesVideo { basis.use = .begin }
        else if !family.keepsPersonAndScene { basis.use = .redraw }
        // A clip's settings put back for a model that makes pictures: the nearest thing it can do.
        else if family.needsStartingPicture || use == .begin { basis.use = .keep }
        return basis
    }

    /// "kept the person and scene of an earlier picture", for the facts under a picture.
    public var summary: String {
        switch use {
        case .keep: return "kept the person and scene of an earlier picture"
        case .redraw: return "drawn over an earlier picture, change \(String(format: "%g", (change * 100).rounded() / 100))"
        case .begin: return "begins with an earlier picture"
        }
    }

    /// The drawing steps the engine takes when it draws over a picture: it skips the early ones, which
    /// the old picture stands in for. Measured: 9 of 20 at 0.4, 13 of 20 at 0.65, 3 of 4 at 0.5.
    public func stepsDrawn(of steps: Int) -> Int {
        guard use == .redraw else { return steps }
        return min(steps, max(1, Int((Double(steps) * change).rounded()) + 1))
    }
}

/// What an image model is looked for to do.
///
/// A search goes by what a model's family can do. The hub's tag names one job only, and the most downloaded
/// models for changing a picture carry the tag of models that draw one.
public enum ImageModelPurpose: String, CaseIterable, Identifiable, Sendable {
    case drawing, changing, filming

    public var id: String { rawValue }

    /// The hub's tag for it.
    public var task: ModelTask {
        switch self {
        case .drawing: return .textToImage
        case .changing: return .imageToImage
        case .filming: return .textToVideo
        }
    }

    /// Whether a model with this tag is meant for it, which is all there is to go by when its family is not known.
    public func suits(_ task: ModelTask) -> Bool {
        switch self {
        case .drawing: return task == .textToImage
        case .changing: return task == .imageToImage || task == .imageTextToImage
        case .filming: return task.use == .video
        }
    }

    public var label: String {
        switch self {
        case .drawing: return "Makes Pictures"
        case .changing: return "Changes Pictures"
        case .filming: return "Makes Clips"
        }
    }

    public var explanation: String {
        switch self {
        case .drawing: return "Models that draw a picture from a prompt."
        case .changing: return "Models that change a picture and keep the person and scene in it. Many are tagged \(ModelTask.textToImage.label), so this goes by what each model can do."
        case .filming: return "Models that make a clip of a few seconds from a prompt, or from a picture to begin with. SpeedRacer runs FastWan 2.2 (5B); the larger video models are too much for a laptop."
        }
    }

    public func suits(_ family: ImageFamily) -> Bool {
        switch self {
        case .drawing: return !family.needsStartingPicture && !family.makesVideo
        case .changing: return family.keepsPersonAndScene
        case .filming: return family.makesVideo
        }
    }
}

extension ImageFamily {
    /// Whether models of this family can be shown a picture and asked for a new one with the same
    /// person and place. These are the families made for editing; the others only draw.
    public var keepsPersonAndScene: Bool {
        switch self {
        case .flux2Klein4B, .flux2Klein9B, .flux3Klein, .flux1Kontext, .qwenImageEdit: return true
        case .sd1, .sd2, .sdxl, .zImage, .flux1, .wan22: return false
        }
    }

    /// Whether models of this family were made only for changing a picture, and are not offered a
    /// prompt without one. The FLUX editing models draw from a prompt alone as well.
    public var needsStartingPicture: Bool {
        switch self {
        case .qwenImageEdit: return true
        case .sd1, .sd2, .sdxl, .zImage, .flux1, .flux2Klein4B, .flux2Klein9B, .flux3Klein, .flux1Kontext, .wan22: return false
        }
    }

    /// What models of this family can be asked for, in a sentence. The hub's tag names one job only, and
    /// several of these do more than the one they are tagged with.
    public var abilities: String {
        if makesVideo { return "Makes a clip of a few seconds from a prompt, or from a picture that the clip begins with." }
        if needsStartingPicture { return "Changes a picture and keeps the person and scene in it. It does not draw from a prompt alone." }
        return keepsPersonAndScene
            ? "Draws from a prompt, and can change a picture while keeping the person and scene in it."
            : "Draws from a prompt. It can draw over an earlier picture, but does not keep the person in it."
    }
}

extension ImageShape {
    /// The shape nearest to a picture's proportions.
    public static func nearest(toWidth width: Int, height: Int) -> ImageShape {
        guard width > 0, height > 0 else { return .square }
        let wanted = log(Double(width) / Double(height))
        return allCases.min { a, b in
            let sizeA = a.size(edge: 1024), sizeB = b.size(edge: 1024)
            return abs(log(Double(sizeA.width) / Double(sizeA.height)) - wanted) < abs(log(Double(sizeB.width) / Double(sizeB.height)) - wanted)
        } ?? .square
    }
}

/// Getting a picture ready to hand to the image engine.
public enum ImageBasisPicture {
    /// The picture scaled to fill `width` by `height` exactly, with whatever hangs over the edges cut
    /// off evenly. The engine would otherwise stretch a picture of other proportions to fit.
    /// Returns the data untouched when it is already that size, and nil when it is not a picture.
    public static func fitted(_ data: Data, width: Int, height: Int) -> Data? {
        guard width > 0, height > 0,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        if image.width == width, image.height == height { return data }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let scale = max(Double(width) / Double(image.width), Double(height) / Double(image.height))
        let scaled = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (Double(width) - scaled.width) / 2, y: (Double(height) - scaled.height) / 2,
                                       width: scaled.width, height: scaled.height))
        guard let fitted = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, fitted, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// The picture's size in pixels.
    public static func size(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        return (width, height)
    }
}
