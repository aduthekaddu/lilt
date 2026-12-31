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
        var small = phone
        small.videoRate = 1_500_000
        small.bytes = 12_000_000
        #expect(MediaPlan.smaller(small) == nil)
        #expect(MediaPlan.smaller(MediaFacts(bytes: 1_000_000, duration: 100, audioRate: 80_000, channels: 2)) == nil)
        #expect(MediaPlan.smaller(MediaFacts(bytes: 0, duration: 0, width: 100, height: 100)) == nil)
        #expect(MediaPlan.smaller(MediaFacts(bytes: 50_000_000, duration: 300, audioRate: 1_411_000, channels: 2))?.audioRate == 128_000)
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
        let plan = try #require(MediaPlan.fitting(phone, in: 8_000_000)), next = plan.tighter(8_800_000, for: 8_000_000)
        #expect(next.videoRate < plan.videoRate * 0.88 && next.videoRate > plan.videoRate * 0.8)
        #expect(next.audioRate == plan.audioRate && next.width == plan.width)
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
