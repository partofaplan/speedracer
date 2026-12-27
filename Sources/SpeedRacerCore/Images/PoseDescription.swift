import CoreGraphics
import Foundation
import simd

/// A pose put in a few words that a figure can be set to: how the body is placed, which way it faces, and what the head,
/// each arm and each leg does.
///
/// A chat model is poor at saying where eighteen points of a body lie in a picture, and good at choosing among words. So it
/// chooses the words, and the figure is worked out here: a jointed body in three dimensions, turned the way it faces and
/// seen from a little above. See `PoseWriter` for what the chat model is told, and `figure(aspect:)` for the drawing.
public struct PoseDescription: Codable, Hashable, Sendable {
    /// How the body is placed.
    public enum Body: String, Codable, CaseIterable, Identifiable, Sendable {
        case standing, walking, running, leaning, bending, sitting
        case sittingFloor = "sitting_floor"
        case kneeling, squatting
        case allFours = "all_fours"
        case lyingBack = "lying_back"
        case lyingFront = "lying_front"
        case lyingSide = "lying_side"

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .standing: return "Standing"
            case .walking: return "Walking"
            case .running: return "Running"
            case .leaning: return "Leaning on something"
            case .bending: return "Bending forward"
            case .sitting: return "Sitting"
            case .sittingFloor: return "Sitting on the floor"
            case .kneeling: return "Kneeling"
            case .squatting: return "Squatting"
            case .allFours: return "On all fours"
            case .lyingBack: return "Lying on the back"
            case .lyingFront: return "Lying face down"
            case .lyingSide: return "Lying on the side"
            }
        }

        var isLying: Bool { self == .lyingBack || self == .lyingFront || self == .lyingSide }
    }

    /// Which way the person faces in the picture.
    public enum Facing: String, Codable, CaseIterable, Identifiable, Sendable {
        case front
        case frontLeft = "front_left"
        case left
        case frontRight = "front_right"
        case right, back

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .front: return "The viewer"
            case .frontLeft: return "Half to the left"
            case .left: return "The left edge"
            case .frontRight: return "Half to the right"
            case .right: return "The right edge"
            case .back: return "Away from the viewer"
            }
        }

        /// How far the person is turned from facing the viewer, toward the left edge of the picture.
        var degrees: Double {
            switch self {
            case .front: return 0
            case .frontLeft: return 40
            case .left: return 90
            case .frontRight: return -40
            case .right: return -90
            case .back: return 180
            }
        }
    }

    /// How much of the person the picture shows.
    public enum Shot: String, Codable, CaseIterable, Identifiable, Sendable {
        case full, knees, waist

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .full: return "Head to feet"
            case .knees: return "From the knees up"
            case .waist: return "From the waist up"
            }
        }
    }

    public enum Head: String, Codable, CaseIterable, Identifiable, Sendable {
        case straight, down, up, tilted

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .straight: return "Straight"
            case .down: return "Looking down"
            case .up: return "Looking up"
            case .tilted: return "Tilted"
            }
        }
    }

    /// What an arm does.
    public enum Arm: String, Codable, CaseIterable, Identifiable, Sendable {
        case down
        case onHip = "on_hip"
        case raised, cheering, waving, out, forward, holding, crossed
        case toFace = "to_face"
        case behindHead = "behind_head"
        case behindBack = "behind_back"
        case inLap = "in_lap"
        case onKnee = "on_knee"
        case leaningOn = "leaning_on"
        case proppingHead = "propping_head"

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .down: return "Down at the side"
            case .onHip: return "Hand on the hip"
            case .raised: return "Raised straight up"
            case .cheering: return "Up and out"
            case .waving: return "Waving"
            case .out: return "Out to the side"
            case .forward: return "Reaching ahead"
            case .holding: return "Holding something"
            case .crossed: return "Folded over the chest"
            case .toFace: return "Hand at the face"
            case .behindHead: return "Hand behind the head"
            case .behindBack: return "Behind the back"
            case .inLap: return "In the lap"
            case .onKnee: return "Hand on the knee"
            case .leaningOn: return "Leaning on it"
            case .proppingHead: return "Propping the head"
            }
        }
    }

    /// What a leg does. `usual` is what the body's placing has it do: straight down when standing, knee bent when sitting.
    public enum Leg: String, Codable, CaseIterable, Identifiable, Sendable {
        case usual, straight, bent, forward, back, apart, raised, crossed, folded

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .usual: return "As usual"
            case .straight: return "Stretched out"
            case .bent: return "Bent"
            case .forward: return "A step ahead"
            case .back: return "A step behind"
            case .apart: return "Out to the side"
            case .raised: return "Knee raised"
            case .crossed: return "Crossed over the other"
            case .folded: return "Folded"
            }
        }
    }

    public var body: Body
    public var facing: Facing
    public var shot: Shot
    public var head: Head
    public var rightArm: Arm
    public var leftArm: Arm
    public var rightLeg: Leg
    public var leftLeg: Leg

    public init(body: Body = .standing, facing: Facing = .front, shot: Shot = .full, head: Head = .straight,
                rightArm: Arm = .down, leftArm: Arm = .down, rightLeg: Leg = .usual, leftLeg: Leg = .usual) {
        self.body = body
        self.facing = facing
        self.shot = shot
        self.head = head
        self.rightArm = rightArm
        self.leftArm = leftArm
        self.rightLeg = rightLeg
        self.leftLeg = leftLeg
    }

    enum CodingKeys: String, CodingKey {
        case body, facing, shot, head
        case rightArm = "right_arm"
        case leftArm = "left_arm"
        case rightLeg = "right_leg"
        case leftLeg = "left_leg"
    }

    /// "Sitting, facing the viewer; right arm: hand on the hip; left leg: crossed over the other", for beside the drawing.
    public var summary: String {
        var parts = ["\(body.label), facing \(facing.label.lowercased())"]
        if head != .straight { parts.append(head.label.lowercased()) }
        if rightArm == leftArm {
            if rightArm != .down { parts.append("arms: \(rightArm.label.lowercased())") }
        } else {
            if rightArm != .down { parts.append("right arm: \(rightArm.label.lowercased())") }
            if leftArm != .down { parts.append("left arm: \(leftArm.label.lowercased())") }
        }
        if rightLeg == leftLeg {
            if rightLeg != .usual { parts.append("legs: \(rightLeg.label.lowercased())") }
        } else {
            if rightLeg != .usual { parts.append("right leg: \(rightLeg.label.lowercased())") }
            if leftLeg != .usual { parts.append("left leg: \(leftLeg.label.lowercased())") }
        }
        return parts.joined(separator: "; ")
    }
}

// MARK: The figure

extension PoseDescription {
    private typealias Vector = SIMD3<Double>
    /// A direction as it is written in the tables below: out to the limb's own side, up along the body, and to the front.
    private typealias Way = (Double, Double, Double)
    /// The two parts of a limb: the upper arm and the forearm, or the thigh and the shin.
    private typealias Limb = (Way, Way)

    /// Which way a part of the body is turned: up along it, and where it faces. The person's own left follows from the two.
    /// Across the picture is x, up is y, and toward the viewer is z.
    private struct Frame {
        var up: Vector
        var front: Vector
        var left: Vector { cross(up, front) }

        /// Bowed forward by so many degrees, or backward for fewer than none.
        func pitched(_ degrees: Double) -> Frame {
            let angle = degrees * .pi / 180
            return Frame(up: up * cos(angle) + front * sin(angle), front: front * cos(angle) - up * sin(angle))
        }

        /// Tipped toward the person's left.
        func rolled(_ degrees: Double) -> Frame {
            let angle = degrees * .pi / 180
            return Frame(up: up * cos(angle) + left * sin(angle), front: front)
        }

        /// Turned about the upright, toward the left edge of the picture.
        func turned(_ degrees: Double) -> Frame {
            let angle = degrees * .pi / 180
            func turn(_ v: Vector) -> Vector { Vector(v.x * cos(angle) - v.z * sin(angle), v.y, v.x * sin(angle) + v.z * cos(angle)) }
            return Frame(up: turn(up), front: turn(front))
        }

        /// `side` is 1 for the person's left and -1 for their right.
        func direction(_ way: Way, side: Double) -> Vector {
            normalize(left * (way.0 * side) + up * way.1 + front * way.2)
        }
    }

    /// The lengths of the body, as shares of a standing person's height.
    private enum Length {
        static let torso = 0.30, shoulder = 0.105, hip = 0.06
        static let upperArm = 0.17, forearm = 0.15, thigh = 0.245, shin = 0.235
        static let head = 0.105
    }

    /// How far above the person the picture is taken from, in degrees. A little, so that a limb pointing at the viewer
    /// still shows as a short stroke, as the thighs of someone sitting do in a photo.
    private static let cameraPitch = 15.0

    /// The frames of the chest and of the hips.
    private var frames: (torso: Frame, hips: Frame) {
        if body.isLying {
            // Across the picture, head to the left unless the person is said to face right.
            let headRight = facing == .right || facing == .frontRight
            let front: Vector
            switch body {
            case .lyingBack: front = Vector(0, 1, 0)
            case .lyingFront: front = Vector(0, -1, 0)
            default: front = Vector(0, 0, facing == .back ? -1 : 1)
            }
            let lying = Frame(up: Vector(headRight ? 1 : -1, 0, 0), front: front)
            return (lying, lying)
        }
        let upright = Frame(up: Vector(0, 1, 0), front: Vector(0, 0, 1)).turned(facing.degrees)
        switch body {
        case .running: return (upright.pitched(12), upright)
        case .leaning: return (upright.pitched(-8), upright)
        case .bending: return (upright.pitched(65), upright)
        case .squatting: return (upright.pitched(20), upright)
        case .sittingFloor: return (upright.pitched(-5), upright)
        case .allFours: return (upright.pitched(85), upright)
        default: return (upright, upright)
        }
    }

    /// Whether the chest faces the floor, so that an arm let go hangs away from the body and not along it.
    private var facesFloor: Bool { body == .bending || body == .allFours }

    private func arm(_ arm: Arm, isRight: Bool) -> Limb {
        switch arm {
        case .down:
            // Arms swing against the legs.
            let leads = isRight ? leadingLeg == .left : leadingLeg == .right
            if body == .walking { return leads ? ((0.05, -0.95, 0.3), (0, -0.85, 0.5)) : ((0.05, -0.95, -0.3), (0, -0.98, -0.1)) }
            if body == .running { return leads ? ((0.05, -0.8, 0.6), (0, 0.35, 0.95)) : ((0.05, -0.75, -0.65), (0, -0.55, 0.85)) }
            return ((0.08, -1, 0), (0.05, -1, 0.1))
        case .onHip: return ((0.55, -0.8, -0.15), (-0.75, -0.45, 0.3))
        case .raised: return ((0.15, 1, 0), (0, 1, 0))
        case .cheering: return ((0.6, 0.8, 0), (0.35, 0.95, 0))
        case .waving: return ((0.9, 0.15, 0), (0.15, 1, 0.1))
        case .out: return ((1, 0, 0), (1, 0, 0))
        case .forward: return ((0.1, -0.1, 1), (0, 0.05, 1))
        case .holding: return ((0.1, -1, 0.1), (-0.25, 0.15, 1))
        case .crossed: return ((0.15, -0.95, 0.25), (-1, 0.12, 0.35))
        case .toFace: return ((0.2, -0.7, 0.65), (-0.75, 0.9, 0.1))
        case .behindHead: return ((0.6, 0.8, 0), (-1, 0, -0.2))
        case .behindBack: return ((0.15, -0.95, -0.25), (-0.8, -0.45, -0.4))
        case .inLap: return ((0.1, -0.95, 0.3), (-0.55, -0.6, 0.6))
        case .onKnee: return ((0.1, -0.8, 0.6), (0, -0.6, 0.8))
        case .leaningOn: return ((0.35, -0.9, -0.3), (0.25, -0.9, -0.35))
        case .proppingHead:
            // Lying down, the elbow is on the floor beside the head. Otherwise it is on a table in front.
            return body.isLying ? ((0.8, 0.6, 0), (-0.7, 0.7, 0.1)) : ((0.2, -0.7, 0.65), (-0.75, 0.9, 0.1))
        }
    }

    private enum Side { case right, left }

    /// The leg that is ahead when walking or running: the right, unless the legs were said to be the other way about.
    private var leadingLeg: Side {
        leftLeg == .forward || rightLeg == .back ? .left : .right
    }

    private func leg(_ asked: Leg, isRight: Bool) -> Limb {
        let standing: Limb = ((0.04, -1, 0), (0, -1, 0))
        let stepAhead: Limb = ((0, -0.9, 0.45), (0, -0.98, 0.15))
        let stepBehind: Limb = ((0, -0.93, -0.36), (0, -0.8, -0.6))
        let kneeBent: Limb = ((0.1, -0.92, 0.38), (0, -0.9, -0.45))

        let usual: Limb
        switch body {
        case .standing, .leaning, .bending: usual = standing
        case .walking:
            usual = (leadingLeg == .right) == isRight ? ((0, -0.94, 0.34), (0, -1, -0.05)) : ((0, -0.95, -0.3), (0, -0.85, -0.5))
        case .running:
            usual = (leadingLeg == .right) == isRight ? ((0, -0.65, 0.75), (0, -0.9, -0.4)) : ((0, -0.9, -0.45), (0, -0.25, -0.95))
        case .sitting: usual = ((0.12, -0.08, 1), (0, -1, -0.05))
        case .sittingFloor: usual = ((0.15, -0.05, 1), (0.05, -0.05, 1))
        case .kneeling: usual = ((0.05, -1, 0.05), (0, -0.05, -1))
        case .squatting: usual = ((0.4, -0.2, 0.9), (-0.1, -0.9, -0.45))
        case .allFours: usual = ((0.04, -1, 0.1), (0, -0.05, -1))
        case .lyingBack, .lyingFront, .lyingSide: usual = ((0.05, -1, 0), (0, -1, 0))
        }

        let isUpright = [.standing, .leaning, .bending, .walking, .running].contains(body)
        // Lying face down, a knee bends the other way: the foot comes up behind.
        let lyingBent: Limb = body == .lyingFront ? ((0.05, -1, 0), (0, 0.3, -0.95)) : ((0.1, -0.6, 0.8), (0, -0.75, -0.65))
        let floorKneeUp: Limb = ((0.15, 0.55, 0.8), (0, -0.95, 0.3))
        let crossLegged: Limb = ((0.82, -0.05, 0.58), (-0.95, -0.1, 0.2))
        let oneKneeUp: Limb = ((0.1, -0.05, 1), (0, -1, 0))

        switch asked {
        case .usual:
            return usual
        case .straight:
            if body == .sitting { return ((0.1, -0.4, 0.92), (0.05, -0.55, 0.83)) }
            return body == .sittingFloor || body.isLying ? usual : standing
        case .bent:
            if isUpright { return kneeBent }
            switch body {
            case .sitting: return (usual.0, (0, -0.8, -0.6))
            case .sittingFloor: return floorKneeUp
            case .kneeling: return oneKneeUp
            case .lyingBack, .lyingFront, .lyingSide: return lyingBent
            default: return usual
            }
        case .forward:
            if isUpright { return body == .walking || body == .running ? usual : stepAhead }
            if body == .sitting { return ((0.1, -0.4, 0.92), (0.05, -0.55, 0.83)) }
            return body == .kneeling ? oneKneeUp : usual
        case .back:
            if isUpright { return body == .walking || body == .running ? usual : stepBehind }
            return usual
        case .apart:
            if isUpright { return ((0.42, -0.9, 0), (0.12, -1, 0)) }
            switch body {
            case .sitting: return ((0.6, -0.08, 0.8), (0.1, -1, 0))
            case .sittingFloor: return ((0.7, -0.05, 0.7), (0.6, -0.05, 0.8))
            case .kneeling: return ((0.4, -0.9, 0.05), (0, -0.05, -1))
            case .lyingBack, .lyingFront, .lyingSide: return ((0.4, -0.9, 0), (0.3, -0.95, 0))
            default: return usual
            }
        case .raised:
            if isUpright { return ((0.1, -0.05, 1), (0, -1, -0.15)) }
            switch body {
            case .sitting: return ((0.1, 0.5, 0.85), (0, -1, 0.1))
            case .sittingFloor: return floorKneeUp
            case .lyingBack, .lyingSide: return ((0.05, -0.2, 1), (0, 0.1, 1))
            case .lyingFront: return lyingBent
            default: return usual
            }
        case .crossed:
            // Only one leg can be the one on top.
            if !isRight, rightLeg == .crossed { return body == .sittingFloor ? crossLegged : usual }
            if isUpright { return ((-0.22, -0.97, 0.12), (-0.2, -0.97, -0.05)) }
            switch body {
            case .sitting: return ((-0.2, -0.02, 1), (-0.5, -0.82, 0.25))
            case .sittingFloor: return crossLegged
            case .lyingBack, .lyingFront, .lyingSide: return ((-0.2, -0.97, 0.15), (-0.25, -0.96, 0))
            default: return usual
            }
        case .folded:
            if isUpright { return kneeBent }
            switch body {
            case .sitting: return ((0.5, -0.08, 0.85), (-0.85, -0.2, -0.3))
            case .sittingFloor: return crossLegged
            case .lyingBack, .lyingFront, .lyingSide: return lyingBent
            default: return usual
            }
        }
    }

    /// Where the elbow and the wrist come to lie when a hand reaches from the shoulder for a place. A place out of reach
    /// is reached toward with a straight arm.
    private static func reach(from shoulder: Vector, to target: Vector, bendingToward pole: Vector) -> (elbow: Vector, wrist: Vector) {
        let upper = Length.upperArm, fore = Length.forearm
        let span = target - shoulder
        let far = min(max(simd_length(span), 0.05), (upper + fore) * 0.999)
        let along = simd_length(span) > 0.0001 ? normalize(span) : Vector(0, -1, 0)
        let toElbow = (upper * upper - fore * fore + far * far) / (2 * far)
        let out = (upper * upper - toElbow * toElbow).squareRoot()
        let aside = pole - along * dot(pole, along)
        let bend = simd_length(aside) > 0.0001 ? normalize(aside) : Vector(0, 0, 0)
        return (shoulder + along * toElbow + bend * (out.isNaN ? 0 : out), shoulder + along * far)
    }

    /// The figure set to this pose, for a picture whose width is `aspect` times its height: the eighteen points a pose is
    /// drawn from, each from 0 to 1 across and down the picture. Points that the picture does not show are left out: those
    /// of a face that is turned away, and the legs of a person shown from the waist up.
    public func figure(aspect: Double = 1) -> PoseSketch.Figure {
        typealias Joint = PoseSketch.Joint
        let (torso, hips) = frames
        var joints: [Joint: Vector] = [:]

        let middle = Vector(0, 0, 0)
        let neck = middle + torso.up * Length.torso
        joints[.neck] = neck

        for isRight in [true, false] {
            let side: Double = isRight ? -1 : 1
            let legs = leg(isRight ? rightLeg : leftLeg, isRight: isRight)
            let hip = middle + hips.left * (Length.hip * side)
            let knee = hip + hips.direction(legs.0, side: side) * Length.thigh
            let ankle = knee + hips.direction(legs.1, side: side) * Length.shin
            joints[isRight ? .rightHip : .leftHip] = hip
            joints[isRight ? .rightKnee : .leftKnee] = knee
            joints[isRight ? .rightAnkle : .leftAnkle] = ankle

            let ways = arm(isRight ? rightArm : leftArm, isRight: isRight)
            let shoulder = neck + torso.left * (Length.shoulder * side)
            var elbow = shoulder + torso.direction(ways.0, side: side) * Length.upperArm
            var wrist = elbow + torso.direction(ways.1, side: side) * Length.forearm
            let asked = isRight ? rightArm : leftArm
            if facesFloor, asked == .down || asked == .leaningOn {
                // An arm that is let go, or that carries weight, goes straight down from a chest that faces the floor.
                elbow = shoulder + Vector(0, -1, 0) * Length.upperArm
                wrist = elbow + normalize(Vector(0, -1, 0) + torso.up * 0.08) * Length.forearm
            } else if asked == .onKnee, !body.isLying {
                // A hand on the knee goes where the knee is, which the legs decide. The elbow bends outward and back.
                let pole = torso.left * (0.6 * side) - torso.front * 0.5 - torso.up * 0.6
                (elbow, wrist) = Self.reach(from: shoulder, to: knee + hips.up * 0.02, bendingToward: pole)
            }
            joints[isRight ? .rightShoulder : .leftShoulder] = shoulder
            joints[isRight ? .rightElbow : .leftElbow] = elbow
            joints[isRight ? .rightWrist : .leftWrist] = wrist
        }

        // The head. Someone who is face down or bent over lifts it to look ahead.
        var skull = torso
        if body == .allFours || body == .lyingFront { skull = skull.pitched(-60) }
        if body == .bending { skull = skull.pitched(-40) }
        switch head {
        case .straight: break
        case .down: skull = skull.pitched(30)
        case .up: skull = skull.pitched(-25)
        case .tilted: skull = skull.rolled(18)
        }
        let center = neck + skull.up * Length.head
        let top = center + skull.up * 0.09
        // Of a face, the picture shows what is turned toward the viewer.
        if skull.front.z > -0.3 { joints[.nose] = center + skull.front * 0.05 - skull.up * 0.005 }
        for isRight in [true, false] {
            let side = skull.left * (isRight ? -1 : 1)
            if (skull.front * 0.9 + side * 0.45).z > -0.05 { joints[isRight ? .rightEye : .leftEye] = center + skull.front * 0.042 + skull.up * 0.022 + side * 0.02 }
            if side.z > -0.3 { joints[isRight ? .rightEar : .leftEar] = center + skull.up * 0.012 + side * 0.045 - skull.front * 0.005 }
        }

        // Seen from a little above: what is nearer the viewer comes out lower in the picture.
        let pitch = Self.cameraPitch * Double.pi / 180
        func seen(_ point: Vector) -> SIMD2<Double> { SIMD2<Double>(point.x, -(point.y * cos(pitch) - point.z * sin(pitch))) }
        let places: [Joint: SIMD2<Double>] = joints.mapValues(seen)

        // What the picture has to show, with room around it.
        var shown = Set<Joint>(Joint.allCases)
        if shot != .full, !body.isLying {
            shown.remove(Joint.rightAnkle)
            shown.remove(Joint.leftAnkle)
        }
        if shot == .waist, !body.isLying {
            shown.remove(Joint.rightKnee)
            shown.remove(Joint.leftKnee)
        }
        var framed: [SIMD2<Double>] = [seen(top)]
        for (joint, place) in places where shown.contains(joint) { framed.append(place) }
        let xs: [Double] = framed.map { $0.x }, ys: [Double] = framed.map { $0.y }
        let left: Double = xs.min() ?? 0, right: Double = xs.max() ?? 0
        let high: Double = ys.min() ?? 0, low: Double = ys.max() ?? 0
        let aspect: Double = aspect > 0 ? aspect : 1
        // A picture that cuts the person off does so at its lower edge.
        let cuts = shown.count < Joint.allCases.count
        let sideMargin = 0.08, topMargin = 0.06, bottomMargin: Double = cuts ? 0.02 : 0.08
        let roomAcross: Double = aspect * (1 - 2 * sideMargin)
        let roomDown: Double = 1 - topMargin - bottomMargin
        let scale: Double = min(roomAcross / max(right - left, 0.05), roomDown / max(low - high, 0.05))
        let across: Double = aspect / 2 - (left + right) / 2 * scale
        let spare: Double = roomDown - (low - high) * scale
        let down: Double = cuts ? 1 - bottomMargin - low * scale : topMargin + spare / 2 - high * scale

        var points = [CGPoint?](repeating: nil, count: Joint.allCases.count)
        for (joint, place) in places {
            let x: Double = (place.x * scale + across) / aspect
            let y: Double = place.y * scale + down
            if x >= 0, x <= 1, y >= 0, y <= 1 { points[joint.rawValue] = CGPoint(x: x, y: y) }
        }
        return PoseSketch.Figure(points: points)
    }

    /// The figure drawn for a picture of `width` by `height`, as a model can be made to follow it.
    public func png(width: Int, height: Int) -> Data? {
        PoseSketch.png(of: [figure(aspect: Double(width) / Double(max(height, 1)))], pictureSize: CGSize(width: width, height: height), width: width, height: height)
    }
}

// MARK: What a chat model is told, and what is made of its answer

/// Has a chat model put a pose that a person described into the words a figure can be set to.
public enum PoseWriter {
    private static func list<Value: CaseIterable & RawRepresentable>(_ type: Value.Type, _ notes: [String: String] = [:]) -> String where Value.RawValue == String {
        type.allCases.map { value in notes[value.rawValue].map { "\"\(value.rawValue)\" (\($0))" } ?? "\"\(value.rawValue)\"" }.joined(separator: ", ")
    }

    public static let system: String = {
        typealias Pose = PoseDescription
        return """
        You set a jointed figure to the pose a person describes, for an image model to follow. Answer with one JSON object and nothing else. \
        Choose each value from the words listed. Right and left are the person's own. When there are several people, set the pose of the one \
        the description is mostly about. An arm the description says nothing about is "down", and a leg it says nothing about is "usual". \
        When it says what one hand or one leg does without saying which, give that to the right one and leave the left one as it would be. \
        Someone who walks, runs or looks "to the left" or "to the right" is seen from the side.

        "body": how the body is placed.
          \(list(Pose.Body.self, ["leaning": "standing, leaned against a wall or a counter", "bending": "bent forward at the hips",
                                  "sitting": "on a chair, sofa, bed or step", "sitting_floor": "on the floor or the ground",
                                  "lying_back": "face up", "lying_front": "face down"]))
        "facing": which way the person faces in the picture.
          \(list(Pose.Facing.self, ["front": "toward the viewer", "left": "seen from the side, facing the left edge",
                                    "right": "seen from the side, facing the right edge", "back": "seen from behind"]))
        "shot": how much of the person the picture shows.
          \(list(Pose.Shot.self, ["full": "head to feet", "knees": "from the knees up", "waist": "from the waist up, as in a portrait"]))
        "head": \(list(Pose.Head.self)).
        "right_arm" and "left_arm": what each arm does.
          \(list(Pose.Arm.self, ["down": "hanging at the side", "on_hip": "hand on the hip", "raised": "straight up", "cheering": "up and out",
                                 "waving": "elbow out, hand up beside the head", "out": "straight out to the side",
                                 "forward": "reaching or pointing ahead",
                                 "holding": "elbow bent, hand in front at waist height, as with a cup, a book, a phone or a keyboard",
                                 "crossed": "folded over the chest", "to_face": "hand at the chin, cheek, mouth or ear",
                                 "behind_head": "hand behind the head, elbow out", "in_lap": "hand resting in the lap or on the thigh",
                                 "leaning_on": "straight arm that carries weight, hand on the floor, the seat or a table",
                                 "propping_head": "elbow down, head resting on the hand"]))
        "right_leg" and "left_leg": what each leg does.
          \(list(Pose.Leg.self, ["usual": "as the body's placing has it: straight down when standing, knee bent with the foot on the floor when sitting, and so on",
                                 "straight": "stretched out", "bent": "knee bent more than usual, or knee up when lying or on the floor",
                                 "forward": "a step ahead", "back": "a step behind", "apart": "out to the side",
                                 "raised": "knee lifted high, foot off the floor or against a wall", "crossed": "over the other leg",
                                 "folded": "cross-legged, or tucked under the body"]))

        Example, for "standing, waving with the right hand, left hand on hip":
        {"body":"standing","facing":"front","shot":"full","head":"straight","right_arm":"waving","left_arm":"on_hip","right_leg":"usual","left_leg":"usual"}
        Example, for "on a bench, seen from the side and facing left, chin in one hand, one leg over the other":
        {"body":"sitting","facing":"left","shot":"full","head":"straight","right_arm":"to_face","left_arm":"down","right_leg":"crossed","left_leg":"usual"}
        """
    }()

    public static func turns(words: String) -> [ChatClient.Turn] {
        [ChatClient.Turn(role: "system", content: system), ChatClient.Turn(role: "user", content: words.trimmingCharacters(in: .whitespacesAndNewlines))]
    }

    /// Other words a chat model is apt to use for one of those it was given.
    private static let otherWords: [String: [String: String]] = [
        "body": [
            "stand": "standing", "upright": "standing", "jumping": "standing", "dancing": "standing", "walk": "walking", "run": "running",
            "lean": "leaning", "bent": "bending", "bending_forward": "bending", "bend": "bending",
            "sit": "sitting", "seated": "sitting", "sitting_chair": "sitting", "sitting_on_chair": "sitting",
            "sitting_on_floor": "sitting_floor", "floor": "sitting_floor", "cross_legged": "sitting_floor",
            "kneel": "kneeling", "squat": "squatting", "crouching": "squatting", "crouch": "squatting",
            "crawling": "all_fours", "on_all_fours": "all_fours",
            "lying": "lying_back", "lying_down": "lying_back", "reclining": "lying_back", "supine": "lying_back",
            "prone": "lying_front", "lying_face_down": "lying_front", "lying_on_side": "lying_side", "side_lying": "lying_side",
        ],
        "facing": [
            "forward": "front", "viewer": "front", "camera": "front", "frontleft": "front_left", "frontright": "front_right",
            "three_quarter_left": "front_left", "three_quarter_right": "front_right", "left_front": "front_left", "right_front": "front_right",
            "side": "left", "profile": "left", "behind": "back", "away": "back", "rear": "back",
        ],
        "shot": [
            "full_body": "full", "whole": "full", "knee": "knees", "half": "knees", "medium": "knees", "three_quarter": "knees",
            "close": "waist", "closeup": "waist", "close_up": "waist", "portrait": "waist", "bust": "waist", "upper_body": "waist", "head": "waist",
        ],
        "head": [
            "tilt": "tilted", "looking_down": "down", "looking_up": "up", "turned": "straight", "forward": "straight",
        ],
        "arm": [
            "usual": "down", "relaxed": "down", "hanging": "down", "side": "down", "at_side": "down", "straight": "down", "pocket": "down",
            "in_pocket": "down", "hip": "on_hip", "hand_on_hip": "on_hip", "up": "raised", "raise": "raised", "above_head": "raised",
            "overhead": "raised", "cheer": "cheering", "up_and_out": "cheering", "in_the_air": "cheering", "wave": "waving",
            "outstretched": "out", "extended": "out", "out_to_side": "out", "reaching": "forward", "pointing": "forward", "ahead": "forward",
            "hold": "holding", "typing": "holding", "phone": "holding", "bent": "holding", "folded": "crossed", "cross": "crossed",
            "arms_crossed": "crossed", "face": "to_face", "chin": "to_face", "on_chin": "to_face", "cheek": "to_face", "ear": "to_face",
            "mouth": "to_face", "head": "behind_head", "behind_the_head": "behind_head", "back": "behind_back", "behind": "behind_back",
            "lap": "in_lap", "on_lap": "in_lap", "on_thigh": "in_lap", "knee": "on_knee", "on_knees": "on_knee",
            "leaning": "leaning_on", "supporting": "leaning_on", "support": "leaning_on", "on_floor": "leaning_on", "on_table": "leaning_on",
            "propping": "propping_head", "propped": "propping_head", "prop": "propping_head", "propped_head": "propping_head",
        ],
        "leg": [
            "down": "usual", "normal": "usual", "default": "usual", "relaxed": "usual", "standing": "usual",
            "stretched": "straight", "extended": "straight", "out": "straight", "bend": "bent", "knee_up": "bent",
            "front": "forward", "step": "forward", "kicked": "forward", "kick": "forward", "ahead": "forward", "behind": "back",
            "wide": "apart", "spread": "apart", "side": "apart", "up": "raised", "lifted": "raised", "raise": "raised",
            "cross": "crossed", "crossed_over": "crossed", "tucked": "folded", "cross_legged": "folded", "fold": "folded",
        ],
    ]

    /// The pose in a chat model's answer. `nil` when the answer has none: no object in it, or nothing in the object that
    /// says how the body is placed or what a limb does. A word that is not among those offered is taken for its nearest,
    /// or else for the usual.
    public static func description(from answer: String) -> PoseDescription? {
        let text = WorkflowText.withoutThinking(answer)
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let object = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any] else { return nil }
        func tidy(_ word: String) -> String {
            word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                .replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_")
        }
        var said: [String: String] = [:]
        for (key, value) in object {
            if let value = value as? String { said[tidy(key)] = tidy(value) }
        }
        var found = 0
        func value<Value: RawRepresentable>(_ key: String, _ kind: String, _ usual: Value) -> Value where Value.RawValue == String {
            guard let word = said[key] ?? said[key.replacingOccurrences(of: "_", with: "")] else { return usual }
            if let value = Value(rawValue: word) ?? otherWords[kind]?[word].flatMap(Value.init(rawValue:)) {
                found += 1
                return value
            }
            return usual
        }
        var pose = PoseDescription(body: value("body", "body", .standing), facing: value("facing", "facing", .front), shot: value("shot", "shot", .full),
                                   head: value("head", "head", .straight), rightArm: value("right_arm", "arm", .down), leftArm: value("left_arm", "arm", .down),
                                   rightLeg: value("right_leg", "leg", .usual), leftLeg: value("left_leg", "leg", .usual))
        // On the floor, both legs "crossed" is how a model says cross-legged, which the figure has as folded.
        if pose.body == .sittingFloor, pose.rightLeg == .crossed, pose.leftLeg == .crossed {
            (pose.rightLeg, pose.leftLeg) = (.folded, .folded)
        }
        return found > 0 ? pose : nil
    }
}
