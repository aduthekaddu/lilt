import AppKit
import Testing
@testable import Lilt
import LiltCore

@MainActor
@Suite("Giving memory back in the app")
struct MemoryTrimmerTests {
    private func cover(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 8, height: 8), flipped: false) { color.setFill(); $0.fill(); return true }
    }

    @Test func aClosedIslandGivesBackWhatItDoesNotShow() {
        let artwork = ArtworkProvider()
        artwork.store(cover(.red), for: "old")
        artwork.store(cover(.blue), for: "now")
        artwork.want("now", holdPrevious: true)
        var clock = Date(timeIntervalSince1970: 1_000)
        let trimmer = MemoryTrimmer(caches: [artwork.trim])
        trimmer.now = { clock }
        let model = IslandModel()
        trimmer.look(at: model)
        trimmer.timerFired()
        #expect(artwork.image("old") != nil, "it was closed a moment ago")
        trimmer.look(at: model)
        clock += IdleTrim.delay
        trimmer.timerFired()
        #expect(artwork.image("old") == nil)
        #expect(artwork.image("now") != nil)
        #expect(artwork.face == .artwork("now"))
    }

    /// The clock was set back a little, so the timer goes off before its time.
    @Test func aTimerThatIsEarlyIsSetAgain() async {
        var clock = Date(timeIntervalSince1970: 1_000), trims = 0
        let trimmer = MemoryTrimmer(caches: [{ trims += 1 }])
        trimmer.now = { clock }
        trimmer.look(at: IslandModel())
        clock += IdleTrim.delay - 0.02
        trimmer.timerFired()
        #expect(trims == 0)
        clock += 1
        #expect(await until { trims == 1 })
        trimmer.timerFired()
        #expect(trims == 1)
    }

    @Test func aGlideAsksForEveryFrameTheDisplayHasUnlessPowerIsShort() {
        #expect(FramePace.glide.range(isLowPower: false).preferred == 120)
        #expect(FramePace.glide.range(isLowPower: true).preferred == CAFrameRateRange.default.preferred)
        #expect(FramePace.bars.range(isLowPower: false).maximum <= 30)
        #expect(FramePace.breath.range(isLowPower: false).maximum <= 8)
    }
}
