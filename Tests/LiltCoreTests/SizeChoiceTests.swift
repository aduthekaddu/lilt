import Foundation
import LiltCore
import Testing

@Suite("Choosing the size of a video")
struct SizeChoiceTests {
    /// A minute of a Retina screen.
    private let recording = MediaFacts(bytes: 72_400_000, duration: 60, width: 3024, height: 1964, frameRate: 60, videoRate: 9_500_000, audioRate: 128_000, channels: 2)

    @Test func theSliderRunsFromTheLeastToTheMostThatMakesSense() throws {
        let sizes = try #require(SizeChoice(recording))
        #expect(sizes.smallest < 2_500_000 && sizes.largest > 30_000_000 && sizes.largest <= 65_160_000)
        #expect(sizes.bytes(at: 0) == sizes.smallest && sizes.bytes(at: 1) == sizes.largest)
        #expect(sizes.bytes(at: -3) == sizes.smallest && sizes.bytes(at: 7) == sizes.largest)
        // Every place on it can be made, and further along is never smaller.
        let steps = (0...200).map { sizes.bytes(at: Double($0) / 200) }
        #expect(steps == steps.sorted())
        for bytes in steps { #expect(MediaPlan.fitting(recording, in: bytes) != nil, "\(bytes)") }
        for bytes in steps where bytes < sizes.largest { #expect(abs(sizes.position(of: sizes.bytes(at: sizes.position(of: bytes))) - sizes.position(of: bytes)) < 0.03) }
    }

    @Test func roundSizesAndThoseThatChatsTakeAreEasyToHit() throws {
        let sizes = try #require(SizeChoice(recording)), ten = sizes.position(of: 10_000_000)
        for off in [-0.02, 0, 0.02] { #expect(sizes.bytes(at: ten + off) == 10_000_000) }
        #expect(sizes.isLandmark(10_000_000) && !sizes.isLandmark(11_000_000))
        #expect(sizes.bytes(at: sizes.position(of: 3_437_000)) == 3_400_000)
    }

    /// Also where the sizes are so close together that a small step along the slider rounds back to the same one.
    @Test func everyStepGivesAnotherSizeUntilTheEnd() throws {
        let choices = [1.0, 1.3, 1.7, 2.2, 3, 4.5, 7].flatMap { first in [1e6, 1e7, 1e8, 1e9].map { first * $0 } }.flatMap { bytes in
            [2.0, 10, 30, 60, 300, 1800, 7200].compactMap { duration in
                SizeChoice(MediaFacts(bytes: Int64(bytes), duration: duration, width: 1920, height: 1080, frameRate: 30, videoRate: bytes * 8 / duration, audioRate: 0, channels: 0))
            }
        }
        #expect(choices.contains { Double($0.largest) < Double($0.smallest) * 2 } && choices.contains { $0.largest > $0.smallest * 20 })
        for sizes in choices {
            for (start, end, larger) in [(sizes.smallest, sizes.largest, true), (sizes.largest, sizes.smallest, false)] {
                var size = start, steps = 0
                while size != end, steps < 100 {
                    let next = sizes.step(from: size, larger: larger)
                    guard larger ? next > size : next < size else {
                        Issue.record("stuck at \(size) of \(sizes.smallest) to \(sizes.largest)")
                        break
                    }
                    (size, steps) = (next, steps + 1)
                }
                #expect(steps <= 40)
                #expect(sizes.step(from: end, larger: larger) == end)
            }
            // A copy can come out smaller than the least that is offered.
            #expect(sizes.step(from: sizes.smallest - 1, larger: false) == sizes.smallest - 1)
            #expect(sizes.step(from: sizes.smallest - 1, larger: true) > sizes.smallest - 1)
        }
    }

    @Test func eachSizeSaysWhatIsLeftOfThePicture() throws {
        let sizes = try #require(SizeChoice(recording))
        #expect(sizes.words(for: 25_000_000) == "Up to 1920 × 1246" && sizes.words(for: 10_000_000) == "Up to 960 × 624")
        #expect(sizes.words(for: sizes.smallest) == "Up to 640 × 416, 15 frames a second")
    }

    @Test func aVideoThatIsSmallAlreadyHasNothingToChoose() {
        #expect(SizeChoice(MediaFacts(bytes: 40_000, duration: 5, width: 640, height: 360, frameRate: 30, videoRate: 60_000)) == nil)
        #expect(SizeChoice(MediaFacts(bytes: 5_000_000, duration: 60, audioRate: 320_000, channels: 2)) == nil)
    }
}
