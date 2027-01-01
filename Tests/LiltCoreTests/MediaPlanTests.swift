import Foundation
import Testing
@testable import LiltCore

@Suite("Media plans")
struct MediaPlanTests {
    /// A minute of a Retina display, as macOS records it.
    private let recording = MediaFacts(bytes: 40_000_000, duration: 20, width: 3024, height: 1964, frameRate: 60, videoRate: 15_900_000, audioRate: 128_000, channels: 2)
    private let phone = MediaFacts(bytes: 78_000_000, duration: 60, width: 1080, height: 1920, frameRate: 30, videoRate: 10_200_000, audioRate: 190_000, channels: 2)

    private func bytes(_ plan: MediaPlan, _ facts: MediaFacts) -> Double { (plan.videoRate + plan.audioRate) * facts.duration / 8 }

    @Test func aScreenRecordingGetsMuchSmaller() throws {
        let plan = try #require(MediaPlan.smaller(recording))
        #expect(plan.width == 1920 && plan.height == 1246 && plan.frameRate == 30)
        #expect(bytes(plan, recording) < 16_000_000)
    }

    @Test func anUprightVideoStaysUpright() throws {
        let plan = try #require(MediaPlan.smaller(phone))
        #expect(plan.width == 1080 && plan.height == 1920)
        #expect(bytes(plan, phone) < Double(phone.bytes) / 2)
    }

    @Test func whatIsSmallAlreadyIsLeftAlone() {
        #expect(MediaPlan.smaller(MediaFacts(bytes: 5_800_000, duration: 60, width: 848, height: 480, frameRate: 30, videoRate: 700_000, audioRate: 64_000, channels: 1)) == nil)
        #expect(MediaPlan.smaller(MediaFacts(bytes: 1_000_000, duration: 100, audioRate: 80_000, channels: 2)) == nil)
        #expect(MediaPlan.smaller(MediaFacts(bytes: 0, duration: 0, width: 100, height: 100)) == nil)
        #expect(MediaPlan.smaller(MediaFacts(bytes: 50_000_000, duration: 300, audioRate: 1_411_000, channels: 2))?.audioRate == 128_000)
    }

    /// Every pixel keeps about as much as it had, so a film that was written tightly gets a smaller picture, not a worse one.
    @Test func aTightlyWrittenFilmGetsASmallerPicture() throws {
        var film = phone
        film.videoRate = 2_500_000
        film.bytes = 20_000_000
        let plan = try #require(MediaPlan.smaller(film))
        #expect(plan.height == 1280 && plan.videoRate < 1_400_000)
        #expect(plan.videoRate / Double(plan.width * plan.height * 30) > film.videoRate / Double(film.width * film.height * 30))
    }

    /// Hardly anything moves in it, so few bits are enough, and its words have to stay readable.
    @Test func aRecordingOfAQuietScreenStaysSharp() throws {
        var quiet = recording
        (quiet.duration, quiet.bytes, quiet.videoRate) = (60, 30_000_000, 3_900_000)
        #expect(try #require(MediaPlan.smaller(quiet)).width == 1920)
        #expect(try #require(MediaPlan.fitting(quiet, in: 8_000_000)).width >= 1280)
        #expect(try #require(MediaPlan.fitting(recording, in: 8_000_000)).width >= 1280)
    }

    /// Whatever it is made of, the plan leaves room for the file around it.
    @Test(arguments: [8_000_000, 25_000_000] as [Int64], [3, 20, 90, 400, 1200] as [Double])
    func whatIsToFitFits(limit: Int64, seconds: Double) throws {
        for var facts in [recording, phone] {
            facts.duration = seconds
            guard let plan = MediaPlan.fitting(facts, in: limit) else {
                #expect(MediaPlan.longest(facts, in: limit) < seconds)
                continue
            }
            #expect(bytes(plan, facts) <= Double(limit) * 0.971)
            #expect(plan.width % 2 == 0 && plan.height % 2 == 0)
            #expect(plan.width <= facts.width && plan.height <= facts.height)
            #expect(abs(Double(plan.width) / Double(plan.height) - Double(facts.width) / Double(facts.height)) < 0.02)
        }
    }

    @Test func aShortOneKeepsItsSizeAndALongOneShrinks() throws {
        var facts = phone
        facts.duration = 8
        #expect(try #require(MediaPlan.fitting(facts, in: 8_000_000)).height == 1920)
        facts.duration = 180
        let long = try #require(MediaPlan.fitting(facts, in: 8_000_000))
        #expect(long.height <= 848 && long.audioRate == 64_000)
        facts.duration = 3 * 3600
        #expect(MediaPlan.fitting(facts, in: 8_000_000) == nil)
        #expect(MediaPlan.longest(facts, in: 8_000_000) > 200)
    }

    @Test func oneThatCameOutTooLargeIsMadeTighter() throws {
        let plan = try #require(MediaPlan.fitting(phone, in: 8_000_000)), next = plan.tighter(8_800_000, for: 8_000_000, duration: phone.duration)
        #expect(next.videoRate < plan.videoRate * 0.88 && next.videoRate > plan.videoRate * 0.8)
        #expect(next.audioRate == plan.audioRate && next.width == plan.width)
        // Twice as large is more than a lower rate can help.
        let least = plan.tighter(16_000_000, for: 8_000_000, duration: phone.duration)
        #expect(least.width * least.height < plan.width * plan.height / 2 && least.width % 2 == 0 && least.height % 2 == 0)
        #expect(abs(Double(least.width) / Double(least.height) - Double(plan.width) / Double(plan.height)) < 0.02)
        // It came close, but not because the encoder did as it was told. Asked for even less it would write the same again.
        #expect(next.tighter(8_200_000, for: 8_000_000, duration: phone.duration).width < next.width)
    }

    @Test func aGIFIsShortSmallAndInTime() throws {
        let brief = try #require(GIFPlan(MediaFacts(bytes: 1, duration: 4, width: 1920, height: 1080, frameRate: 60)))
        #expect(brief.width == 640 && brief.step == 0.06 && brief.frames == 66)
        let long = MediaFacts(bytes: 1, duration: 300, width: 400, height: 300, frameRate: 30)
        let plan = try #require(GIFPlan(long))
        #expect(max(plan.width, plan.height) == 400 && plan.duration == 15 && plan.frames == 150 && !plan.isWhole(long))
        // A video with few frames gives no more than it has.
        #expect(try #require(GIFPlan(MediaFacts(bytes: 1, duration: 4, width: 400, height: 300, frameRate: 5))).step == 0.2)
        #expect(GIFPlan(MediaFacts(bytes: 1, duration: 4)) == nil)
    }
}
