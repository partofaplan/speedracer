import Foundation

extension ImageFamily {
    /// Whether models of this family make short clips instead of pictures.
    ///
    /// The image engine runs more video models than this one. See `ImageModelSpec.init(contents:name:bytes:)`
    /// for which were tried and what came of it.
    public var makesVideo: Bool {
        switch self {
        case .wan22: return true
        case .sd1, .sd2, .sdxl, .zImage, .flux1, .flux2Klein4B, .flux2Klein9B, .flux3Klein, .flux1Kontext, .qwenImageEdit, .mossImage: return false
        }
    }

    /// The frames a second that the family's clips are made to be played at. `nil` for a family that makes pictures.
    public var clipRate: Int? {
        switch self {
        case .wan22: return 24
        case .sd1, .sd2, .sdxl, .zImage, .flux1, .flux2Klein4B, .flux2Klein9B, .flux3Klein, .flux1Kontext, .qwenImageEdit, .mossImage: return nil
        }
    }

    /// How much a model of this family holds for a clip of the usual length and size, as `ImageRequest.workload` counts it.
    /// `nil` for a family that makes pictures.
    public var usualClipWorkload: Double? {
        guard let rate = clipRate else { return nil }
        let size = ImageShape.wide.clipSize
        return Double(size.width * size.height) / 1_000_000 * Double(ClipLength.heldFrames(of: ClipLength.frames(seconds: ClipLength.usual, fps: rate)))
    }

    /// "picture" or "clip": what a model of this family makes, for sentences about it.
    public var product: String { makesVideo ? "clip" : "picture" }
}

/// How long a clip can be.
public enum ClipLength {
    /// The lengths offered, in seconds. The models were trained on clips of five seconds, and each second takes as long to make as the last.
    public static let choices = [2, 3, 5]
    public static let usual = 3

    /// The frames in a clip of so many seconds. These models make frames four at a time after the first, so a
    /// clip has one more than a multiple of four.
    public static func frames(seconds: Int, fps: Int) -> Int {
        max(1, seconds) * max(1, fps) / 4 * 4 + 1
    }

    /// The frames a model holds while it draws a clip: one for every four, and the first.
    public static func heldFrames(of frames: Int) -> Int { (max(1, frames) - 1) / 4 + 1 }

    /// "2 seconds", for a menu.
    public static func label(seconds: Int) -> String { seconds == 1 ? "1 second" : "\(seconds) seconds" }
}

extension ImageRequest {
    /// Makes the request one for a clip of a length, at the rate the model's family is made for. Does nothing for a family that makes pictures.
    public mutating func setClip(seconds: Int, family: ImageFamily) {
        guard let rate = family.clipRate else { return }
        fps = rate
        frames = ClipLength.frames(seconds: seconds, fps: rate)
    }
}
