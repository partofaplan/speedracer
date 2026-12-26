import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// How the people in a picture are standing, sitting or lying, and the drawing of it that a model can be made to follow.
///
/// The models that follow a pose (a Control Net for poses) were trained on stick figures in one fixed style: eighteen
/// points of the body, joined by limbs that each have a colour of their own, on black. macOS finds the points; the
/// figure is drawn here. Nothing about the person but the pose is in it.
public enum PoseSketch {
    /// One person's pose: the eighteen points in the order the stick figures use, each from 0 to 1 across and down the
    /// picture. A point that could not be made out is `nil`.
    public struct Figure: Equatable, Sendable {
        public var points: [CGPoint?]

        public init(points: [CGPoint?]) {
            self.points = points + [CGPoint?](repeating: nil, count: max(0, Joint.allCases.count - points.count))
        }

        public subscript(joint: Joint) -> CGPoint? { points[joint.rawValue] }

        /// How many points were made out. A figure with only a few is a guess at best.
        public var found: Int { points.reduce(0) { $0 + ($1 == nil ? 0 : 1) } }
    }

    /// The points of a figure, in the stick figures' own order. Left and right are the person's own.
    public enum Joint: Int, CaseIterable, Sendable {
        case nose, neck
        case rightShoulder, rightElbow, rightWrist, leftShoulder, leftElbow, leftWrist
        case rightHip, rightKnee, rightAnkle, leftHip, leftKnee, leftAnkle
        case rightEye, leftEye, rightEar, leftEar
    }

    /// The limbs, in the order their colours go.
    static let limbs: [(Joint, Joint)] = [
        (.neck, .rightShoulder), (.neck, .leftShoulder), (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
        (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist), (.neck, .rightHip), (.rightHip, .rightKnee),
        (.rightKnee, .rightAnkle), (.neck, .leftHip), (.leftHip, .leftKnee), (.leftKnee, .leftAnkle),
        (.neck, .nose), (.nose, .rightEye), (.rightEye, .rightEar), (.nose, .leftEye), (.leftEye, .leftEar),
    ]

    /// The colours of the limbs and of the points, as red, green and blue from 0 to 255.
    static let colors: [(Double, Double, Double)] = [
        (255, 0, 0), (255, 85, 0), (255, 170, 0), (255, 255, 0), (170, 255, 0), (85, 255, 0), (0, 255, 0), (0, 255, 85),
        (0, 255, 170), (0, 255, 255), (0, 170, 255), (0, 85, 255), (0, 0, 255), (85, 0, 255), (170, 0, 255), (255, 0, 255),
        (255, 0, 170), (255, 0, 85),
    ]

    /// A point is taken as found from this much confidence on.
    static let leastConfidence: Float = 0.1
    /// A figure needs this many points to be drawn: fewer is usually something that is not a person.
    static let leastPoints = 4

    /// The people found in a picture, the most completely seen first. Empty when nobody was found.
    public static func figures(in picture: Data) throws -> [Figure] {
        guard let source = CGImageSourceCreateWithData(picture as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw EngineError("The picture to take the pose from could not be read.")
        }
        return try figures(in: image)
    }

    public static func figures(in image: CGImage) throws -> [Figure] {
        let request = VNDetectHumanBodyPoseRequest()
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            throw EngineError("The pose could not be read from the picture: \(error.localizedDescription)")
        }
        let figures = (request.results ?? []).compactMap { observation -> Figure? in
            guard let seen = try? observation.recognizedPoints(.all) else { return nil }
            func point(_ name: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
                guard let point = seen[name], point.confidence >= leastConfidence else { return nil }
                // Vision measures up from the bottom of the picture.
                return CGPoint(x: point.location.x, y: 1 - point.location.y)
            }
            var points: [CGPoint?] = [
                point(.nose), point(.neck),
                point(.rightShoulder), point(.rightElbow), point(.rightWrist), point(.leftShoulder), point(.leftElbow), point(.leftWrist),
                point(.rightHip), point(.rightKnee), point(.rightAnkle), point(.leftHip), point(.leftKnee), point(.leftAnkle),
                point(.rightEye), point(.leftEye), point(.rightEar), point(.leftEar),
            ]
            // The neck is midway between the shoulders when it was not made out itself.
            if points[Joint.neck.rawValue] == nil, let right = points[Joint.rightShoulder.rawValue], let left = points[Joint.leftShoulder.rawValue] {
                points[Joint.neck.rawValue] = CGPoint(x: (right.x + left.x) / 2, y: (right.y + left.y) / 2)
            }
            let figure = Figure(points: points)
            return figure.found >= leastPoints ? figure : nil
        }
        return figures.sorted { $0.found > $1.found }
    }

    /// The stick figures as a PNG of `width` by `height`, on black.
    ///
    /// `pictureSize` is the size of the picture the figures were found in. It is fitted whole inside the drawing, so that
    /// nobody's head or feet are cut off when the new picture has other proportions.
    public static func png(of figures: [Figure], pictureSize: CGSize, width: Int, height: Int) -> Data? {
        guard width > 0, height > 0, pictureSize.width > 0, pictureSize.height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let scale = min(Double(width) / pictureSize.width, Double(height) / pictureSize.height)
        let fitted = CGSize(width: pictureSize.width * scale, height: pictureSize.height * scale)
        let origin = CGPoint(x: (Double(width) - fitted.width) / 2, y: (Double(height) - fitted.height) / 2)
        // Core Graphics measures up from the bottom as well.
        func place(_ point: CGPoint) -> CGPoint {
            CGPoint(x: origin.x + point.x * fitted.width, y: Double(height) - (origin.y + point.y * fitted.height))
        }
        // The figures the models learned from were drawn four pixels thick on pictures of 512.
        let stick = max(2, Double(min(width, height)) / 128)

        for figure in figures {
            for (index, limb) in limbs.enumerated() {
                guard let from = figure[limb.0].map(place), let to = figure[limb.1].map(place) else { continue }
                let color = colors[index]
                // Limbs are dimmer than the points at their ends, which is how one that passes in front of another is told.
                context.setFillColor(red: color.0 / 255 * 0.6, green: color.1 / 255 * 0.6, blue: color.2 / 255 * 0.6, alpha: 1)
                let length = hypot(to.x - from.x, to.y - from.y)
                context.saveGState()
                context.translateBy(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
                context.rotate(by: atan2(to.y - from.y, to.x - from.x))
                context.fillEllipse(in: CGRect(x: -length / 2, y: -stick, width: length, height: stick * 2))
                context.restoreGState()
            }
            for joint in Joint.allCases {
                guard let center = figure[joint].map(place) else { continue }
                let color = colors[joint.rawValue]
                context.setFillColor(red: color.0 / 255, green: color.1 / 255, blue: color.2 / 255, alpha: 1)
                context.fillEllipse(in: CGRect(x: center.x - stick, y: center.y - stick, width: stick * 2, height: stick * 2))
            }
        }
        guard let image = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// The pose of the people in a picture, drawn for a new picture of `width` by `height`.
    /// Throws when the picture cannot be read or nobody can be made out in it.
    public static func sketch(of picture: Data, width: Int, height: Int) throws -> Data {
        guard let source = CGImageSourceCreateWithData(picture as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw EngineError("The picture to take the pose from could not be read.")
        }
        let figures = try figures(in: image)
        guard !figures.isEmpty else {
            throw EngineError("No person could be made out in the picture to take the pose from. Choose one that shows a person's body clearly.")
        }
        guard let png = png(of: figures, pictureSize: CGSize(width: image.width, height: image.height), width: width, height: height) else {
            throw EngineError("The pose could not be drawn.")
        }
        return png
    }
}
