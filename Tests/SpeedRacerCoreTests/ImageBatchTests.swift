import Foundation
import Testing
@testable import SpeedRacerCore

/// What differs between the pictures of a batch: the values a setting is stepped through, and the lines of a list.
@Suite struct ImageBatchTests {
    private typealias Batch = ImageBatch

    @Test func aSettingIsSteppedEvenlyFromOneEndToTheOther() {
        func values(_ first: Double, _ last: Double, _ count: Int, _ setting: Batch.Setting = .firmness) -> [Double] {
            Batch.values(from: first, to: last, count: count, step: setting.step, in: setting.range!)
        }
        #expect(values(0.4, 1.0, 4) == [0.4, 0.6, 0.8, 1.0])
        // The way they were given: from firm to loose as well.
        #expect(values(1.0, 0.4, 4) == [1.0, 0.8, 0.6, 0.4])
        // Each is one the slider could be set to, and the ends are both among them.
        #expect(values(0.3, 1.0, 4) == [0.3, 0.55, 0.75, 1.0])
        #expect(values(2, 7, 3, .guidance) == [2, 4.5, 7])
        // Ends outside what the setting takes are brought inside it.
        #expect(values(0.1, 1.4, 2) == [0.3, 1.0])
        // Ends that are close together give fewer pictures, not the same one twice.
        #expect(values(0.5, 0.6, 5) == [0.5, 0.55, 0.6])
        #expect(values(0.7, 0.7, 4) == [0.7])
        // Never fewer than two were asked for, nor more than eight.
        #expect(values(0.4, 1.0, 1) == [0.4, 1.0])
        #expect(values(0.3, 1.0, 40).count == 8)
    }

    @Test func settingsSayWhatTheyAreAndHowFarTheyGo() {
        #expect(Batch.Setting.seed.range == nil && !Batch.Setting.seed.isShare)
        #expect(Batch.Setting.firmness.range == ImageBasis.firmnessRange && Batch.Setting.change.range == ImageBasis.changeRange)
        #expect(Batch.Setting.pose.range == ImagePose.strengthRange && Batch.Setting.finish.range == Batch.finishRange)
        #expect(Batch.finishRange.contains(Batch.usualFinish))
        #expect(Batch.Setting.firmness.describe(0.85) == "85%" && Batch.Setting.finish.describe(0.35) == "35%")
        #expect(Batch.Setting.guidance.describe(4.5) == "4.5" && Batch.Setting.guidance.describe(7) == "7")
        #expect(Set(Batch.Setting.allCases.map(\.label)).count == Batch.Setting.allCases.count)
    }

    @Test func aListIsReadLineByLineWithoutItsMarks() {
        let list = """
        standing by the window

        - sitting on the floor
        • leaning on the door frame
        2. reading a book
        3) arms crossed
           * looking over her shoulder
        """
        #expect(Batch.lines(of: list) == [
            "standing by the window", "sitting on the floor", "leaning on the door frame",
            "reading a book", "arms crossed", "looking over her shoulder",
        ])
        // A word that begins with a mark, or with a number, is left as it is.
        #expect(Batch.lines(of: "-shirt\n3 people at a table\n1920s street") == ["-shirt", "3 people at a table", "1920s street"])
        #expect(Batch.lines(of: " \n\n\t").isEmpty)
        // A long list is cut off, so that a pasted page does not become a day of drawing.
        let long = (1...40).map { "pose \($0)" }.joined(separator: "\n")
        #expect(Batch.lines(of: long).count == Batch.mostLines && Batch.lines(of: long).last == "pose 24")
    }

    @Test func eachLineIsAddedToWhatIsTheSameForAll() {
        #expect(Batch.prompt(common: "photo of a woman in a green sweater.", line: "standing by the window") == "photo of a woman in a green sweater, standing by the window")
        #expect(Batch.prompt(common: "score_9, 1girl, ", line: " arms crossed\n") == "score_9, 1girl, arms crossed")
        // Either may be all there is.
        #expect(Batch.prompt(common: "  ", line: "a red barn") == "a red barn")
        #expect(Batch.prompt(common: "a red barn", line: "") == "a red barn")
    }
}
