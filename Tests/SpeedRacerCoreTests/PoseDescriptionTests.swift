import CoreGraphics
import Foundation
import Testing
@testable import SpeedRacerCore

/// A pose put in words: the figure it gives, and what is made of a chat model's answer.
@Suite struct PoseDescriptionTests {
    private typealias Pose = PoseDescription
    private typealias Joint = PoseSketch.Joint

    private func point(_ figure: PoseSketch.Figure, _ joint: Joint) throws -> CGPoint { try #require(figure[joint]) }

    @Test func aStandingFigureFacesTheViewerWithItsRightOnTheLeftOfThePicture() throws {
        let figure = Pose().figure()
        #expect(figure.found == Joint.allCases.count)
        let nose = try point(figure, .nose), neck = try point(figure, .neck)
        let hip = try point(figure, .rightHip), knee = try point(figure, .rightKnee), ankle = try point(figure, .rightAnkle)
        // Down the picture: head, neck, hips, knees, feet.
        #expect(nose.y < neck.y && neck.y < hip.y && hip.y < knee.y && knee.y < ankle.y)
        #expect(try point(figure, .rightShoulder).x < neck.x && neck.x < point(figure, .leftShoulder).x)
        #expect(try point(figure, .rightEye).x < nose.x && nose.x < point(figure, .leftEye).x)
        // It stands in the middle and fills most of the height, with room left over the head and under the feet.
        #expect(abs(neck.x - 0.5) < 0.02 && nose.y > 0.05 && nose.y < 0.2 && ankle.y > 0.8 && ankle.y < 0.95)
        // Arms hang: wrists below elbows below shoulders.
        #expect(try point(figure, .leftShoulder).y < point(figure, .leftElbow).y && point(figure, .leftElbow).y < point(figure, .leftWrist).y)
    }

    @Test func turningThePersonTurnsTheFigure() throws {
        // Seen from behind, their right is on the right, and no face shows.
        let back = Pose(facing: .back).figure()
        #expect(try point(back, .rightShoulder).x > point(back, .leftShoulder).x)
        #expect(back[.nose] == nil && back[.rightEye] == nil && back[.leftEye] == nil && back[.rightEar] != nil && back[.leftEar] != nil)
        // From the side, facing the left edge: the nose leads, and the side toward the viewer is their left.
        let left = Pose(facing: .left).figure()
        #expect(try point(left, .nose).x < point(left, .neck).x)
        #expect(left[.leftEye] != nil && left[.rightEye] == nil && left[.leftEar] != nil && left[.rightEar] == nil)
        #expect(try abs(point(left, .rightShoulder).x - point(left, .leftShoulder).x) < 0.02)
        let right = Pose(facing: .right).figure()
        #expect(try point(right, .nose).x > point(right, .neck).x && right[.rightEye] != nil && right[.leftEye] == nil)
        // Half turned, both eyes show and one ear.
        let half = Pose(facing: .frontLeft).figure()
        #expect(half[.rightEye] != nil && half[.leftEye] != nil && half[.leftEar] != nil && half[.rightEar] == nil)
    }

    @Test func armsAndLegsGoWhereTheyAreSaidTo() throws {
        let waving = Pose(rightArm: .waving, leftArm: .onHip).figure()
        #expect(try point(waving, .rightWrist).y < point(waving, .rightShoulder).y && point(waving, .rightElbow).x < point(waving, .rightShoulder).x)
        // A hand on the hip: the elbow is out, and the hand is back in beside the waist.
        #expect(try point(waving, .leftElbow).x > point(waving, .leftShoulder).x && point(waving, .leftWrist).x < point(waving, .leftElbow).x)
        #expect(try point(waving, .leftWrist).y > point(waving, .leftShoulder).y && point(waving, .leftWrist).y < point(waving, .leftHip).y + 0.05)
        let raised = Pose(rightArm: .raised, leftArm: .raised).figure()
        #expect(try point(raised, .rightWrist).y < point(raised, .nose).y && point(raised, .leftWrist).y < point(raised, .nose).y)
        // Folded arms cross the chest: each hand is past the middle or near it.
        let folded = Pose(rightArm: .crossed, leftArm: .crossed).figure()
        #expect(try point(folded, .rightWrist).x > point(folded, .rightShoulder).x && point(folded, .leftWrist).x < point(folded, .leftShoulder).x)

        // Sitting, seen from the side: the thighs go forward and the shins down.
        let sitting = Pose(body: .sitting, facing: .left).figure()
        let hip = try point(sitting, .leftHip), knee = try point(sitting, .leftKnee), ankle = try point(sitting, .leftAnkle)
        #expect(knee.x < hip.x - 0.1 && abs(knee.y - hip.y) < 0.08 && ankle.y > knee.y + 0.1 && abs(ankle.x - knee.x) < 0.08)
        // Seen from the front, the thighs point at the viewer and come out short.
        let front = Pose(body: .sitting).figure(), standing = Pose().figure()
        #expect(try point(front, .rightKnee).y - point(front, .rightHip).y < (point(standing, .rightKnee).y - point(standing, .rightHip).y) / 2)
        // Walking, one foot is ahead of the other, and it is the other one when the legs are said the other way about.
        let walking = Pose(body: .walking, facing: .left).figure(), other = Pose(body: .walking, facing: .left, leftLeg: .forward).figure()
        #expect(try point(walking, .rightAnkle).x < point(walking, .leftAnkle).x - 0.05)
        #expect(try point(other, .leftAnkle).x < point(other, .rightAnkle).x - 0.05)
        // Only one leg is crossed over the other.
        let crossed = Pose(body: .sitting, rightLeg: .crossed, leftLeg: .crossed).figure(), one = Pose(body: .sitting, rightLeg: .crossed).figure()
        #expect(crossed == one)
        // Someone bent over lets their arms hang straight down.
        let bending = Pose(body: .bending, facing: .right).figure()
        #expect(try abs(point(bending, .rightWrist).x - point(bending, .rightShoulder).x) < 0.03 && point(bending, .rightWrist).y > point(bending, .rightShoulder).y + 0.1)
    }

    @Test func aLyingFigureLiesAcrossThePicture() throws {
        for body in [Pose.Body.lyingBack, .lyingFront, .lyingSide] {
            let figure = Pose(body: body).figure(aspect: 1.5)
            let neck = try point(figure, .neck), ankle = try point(figure, .rightAnkle)
            // Head to the left, and far wider than it is tall.
            #expect(neck.x < ankle.x - 0.4 && abs(neck.y - ankle.y) < 0.2)
        }
        let headRight = Pose(body: .lyingBack, facing: .right).figure(aspect: 1.5)
        #expect(try point(headRight, .neck).x > point(headRight, .rightAnkle).x + 0.4)
    }

    @Test func thePictureShowsAsMuchOfThePersonAsWasSaid() throws {
        let knees = Pose(shot: .knees).figure(), waist = Pose(shot: .waist).figure(), full = Pose().figure()
        #expect(knees[.rightAnkle] == nil && knees[.leftAnkle] == nil && knees[.rightKnee] != nil)
        #expect(waist[.rightKnee] == nil && waist[.leftAnkle] == nil && waist[.rightHip] != nil)
        // What is shown is shown larger, down to the lower edge.
        #expect(try point(waist, .rightHip).y > 0.9 && point(knees, .rightKnee).y > 0.9)
        let width: (PoseSketch.Figure) throws -> Double = { try self.point($0, .leftShoulder).x - self.point($0, .rightShoulder).x }
        #expect(try width(waist) > width(knees) && width(knees) > width(full))
        // Someone lying down is shown whole.
        #expect(Pose(body: .lyingSide, shot: .waist).figure(aspect: 1.5)[.rightAnkle] != nil)
    }

    @Test func everyPoseGivesAFigureThatFitsEveryShape() {
        var count = 0
        func check(_ pose: Pose) {
            for aspect in [0.57, 1, 1.75] {
                let figure = pose.figure(aspect: aspect)
                count += 1
                #expect(figure.found >= 8, "\(pose.summary) at \(aspect)")
                for case let point? in figure.points {
                    #expect(point.x.isFinite && point.y.isFinite && (0...1).contains(point.x) && (0...1).contains(point.y), "\(pose.summary) at \(aspect)")
                }
                // The body itself is always in the picture.
                #expect(figure[.neck] != nil && figure[.rightShoulder] != nil && figure[.leftShoulder] != nil, "\(pose.summary) at \(aspect)")
            }
        }
        for body in Pose.Body.allCases {
            for facing in Pose.Facing.allCases {
                for shot in Pose.Shot.allCases { check(Pose(body: body, facing: facing, shot: shot)) }
            }
            for arm in Pose.Arm.allCases { check(Pose(body: body, rightArm: arm, leftArm: arm)) }
            for leg in Pose.Leg.allCases {
                check(Pose(body: body, rightLeg: leg))
                check(Pose(body: body, facing: .left, rightLeg: leg, leftLeg: leg))
            }
            for head in Pose.Head.allCases { check(Pose(body: body, facing: .frontRight, head: head)) }
        }
        #expect(count > 1500)
        // An aspect that is no aspect is taken for a square.
        #expect(Pose().figure(aspect: 0) == Pose().figure(aspect: 1))
    }

    @Test func theFigureIsDrawnAtThePicturesSize() throws {
        let png = try #require(Pose(body: .sitting, rightArm: .toFace).png(width: 320, height: 448))
        let size = try #require(ImageBasisPicture.size(of: png))
        #expect((size.width, size.height) == (320, 448))
        #expect(png != Pose().png(width: 320, height: 448))
    }

    @Test func theChatModelIsGivenEveryWordToChooseAmong() {
        let system = PoseWriter.system
        for word in Pose.Body.allCases.map(\.rawValue) + Pose.Facing.allCases.map(\.rawValue) + Pose.Shot.allCases.map(\.rawValue)
            + Pose.Head.allCases.map(\.rawValue) + Pose.Arm.allCases.map(\.rawValue) + Pose.Leg.allCases.map(\.rawValue) {
            #expect(system.contains("\"\(word)\""), "\(word) is not offered")
        }
        #expect(system.contains("one JSON object and nothing else") && system.contains("Right and left are the person's own"))
        let turns = PoseWriter.turns(words: "  sitting, legs crossed \n")
        #expect(turns.map(\.role) == ["system", "user"] && turns[1].content == "sitting, legs crossed")
        // The examples it is shown are ones that read back.
        let examples = system.components(separatedBy: "\n").filter { $0.hasPrefix("{") }.map(PoseWriter.description(from:))
        #expect(examples == [Pose(rightArm: .waving, leftArm: .onHip), Pose(body: .sitting, facing: .left, rightArm: .toFace, rightLeg: .crossed)])
    }

    @Test func aPoseIsReadFromWhateverTheChatModelWroteAroundIt() {
        let plain = #"{"body":"sitting","facing":"front_left","shot":"knees","head":"down","right_arm":"in_lap","left_arm":"to_face","right_leg":"crossed","left_leg":"usual"}"#
        let pose = Pose(body: .sitting, facing: .frontLeft, shot: .knees, head: .down, rightArm: .inLap, leftArm: .toFace, rightLeg: .crossed)
        #expect(PoseWriter.description(from: plain) == pose)
        #expect(PoseWriter.description(from: "<think>\nShe sits. {\"body\":\"standing\"}\n</think>\n\nHere is the pose:\n```json\n\(plain)\n```\nLet me know!") == pose)
        // Words it was not offered are taken for their nearest, and ones that mean nothing for the usual.
        let loose = #"{"Body": "Crouching", "facing": "three-quarter left", "shot": "close-up", "head": "propped_head", "rightArm": "folded", "left arm": "usual", "right_leg": "kicked", "left_leg": "wobbly", "mood": "calm"}"#
        #expect(PoseWriter.description(from: loose) == Pose(body: .squatting, facing: .frontLeft, shot: .waist, rightArm: .crossed, rightLeg: .forward))
        // What is not said is as usual.
        #expect(PoseWriter.description(from: #"{"right_arm":"raised"}"#) == Pose(rightArm: .raised))
        // Both legs crossed on the floor is cross-legged; on a chair, one leg is over the other.
        #expect(PoseWriter.description(from: #"{"body":"sitting_floor","right_leg":"crossed","left_leg":"crossed"}"#) == Pose(body: .sittingFloor, rightLeg: .folded, leftLeg: .folded))
        #expect(PoseWriter.description(from: #"{"body":"sitting","right_leg":"crossed","left_leg":"crossed"}"#) == Pose(body: .sitting, rightLeg: .crossed, leftLeg: .crossed))
        // An answer without a pose in it is none.
        #expect(PoseWriter.description(from: "I can't picture that pose, sorry.") == nil)
        #expect(PoseWriter.description(from: #"{"mood":"calm","body":"floating"}"#) == nil)
        #expect(PoseWriter.description(from: #"{"body": "sitting""#) == nil)
    }

    @Test func aDescribedPoseIsKeptWithThePictureAndSaidUnderIt() throws {
        let described = Pose(body: .sitting, rightArm: .onHip, leftArm: .onHip, leftLeg: .crossed)
        #expect(described.summary == "Sitting, facing the viewer; arms: hand on the hip; left leg: crossed over the other")
        #expect(Pose().summary == "Standing, facing the viewer")
        let pose = ImagePose(described: described, words: " sitting, hands on hips \n", strength: 0.6)
        #expect(pose.words == "sitting, hands on hips" && pose.described == described && pose.strength == 0.6)
        #expect(pose.summary == "held to a pose that was described (sitting, facing the viewer; arms: hand on the hip; left leg: crossed over the other), firmness 0.6")
        #expect(ImagePose(described: described, words: "  ").words == nil)
        let back = try JSONDecoder().decode(ImagePose.self, from: JSONEncoder().encode(pose))
        #expect(back == pose)
        // A pose kept before there were described ones is one that was taken from a picture.
        let id = UUID()
        let earlier = try JSONDecoder().decode(ImagePose.self, from: Data(#"{"pictureID":"\#(id.uuidString)","strength":0.8}"#.utf8))
        #expect(earlier == ImagePose(pictureID: id) && earlier.described == nil && earlier.summary == "held to the pose of an earlier picture")
    }
}
