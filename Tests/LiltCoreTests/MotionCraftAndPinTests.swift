import Foundation
import Testing
@testable import LiltCore

@Suite("Magnetic field and live page indicator")
struct MotionCraftTests {
    @Test func magneticFieldReturnsRestForCenterAndDegenerateSizes() {
        let field = MagneticField(maxTiltDegrees: 8, maxShift: 4)
        #expect(field.response(x: 10, y: 10, width: 0, height: 40) == .rest)
        #expect(field.response(x: 10, y: 10, width: 40, height: -5) == .rest)
        #expect(field.response(x: .nan, y: 10, width: 40, height: 40) == .rest)
        #expect(field.response(x: 35, y: 5, width: 40, height: 40, reduceMotion: true) == .rest)

        let center = field.response(x: 50, y: 50, width: 100, height: 100)
        #expect(abs(center.pitchDegrees) < 1e-9)
        #expect(abs(center.yawDegrees) < 1e-9)
        #expect(abs(center.offsetX) < 1e-9)
        #expect(abs(center.offsetY) < 1e-9)
        #expect(center.spotX == 0.5 && center.spotY == 0.5 && center.intensity == 1)
    }

    @Test func magneticFieldTiltsAndPullsTowardPointerWithinBounds() {
        let field = MagneticField(maxTiltDegrees: 7, maxShift: 3)
        let topRight = field.response(x: 100, y: 0, width: 100, height: 100)
        #expect(topRight.pitchDegrees > 0 && topRight.pitchDegrees <= 7)
        #expect(topRight.yawDegrees > 0 && topRight.yawDegrees <= 7)
        #expect(topRight.offsetX > 0 && topRight.offsetX <= 3)
        #expect(topRight.offsetY < 0 && topRight.offsetY >= -3)
        #expect(topRight.spotX == 1 && topRight.spotY == 0)

        let bottomLeft = field.response(x: -50, y: 200, width: 100, height: 100)
        #expect(bottomLeft.pitchDegrees < 0 && bottomLeft.pitchDegrees >= -7)
        #expect(bottomLeft.yawDegrees < 0 && bottomLeft.yawDegrees >= -7)
        #expect(bottomLeft.spotX == 0 && bottomLeft.spotY == 1)
    }

    @Test func dormantHoverBreathingFilletsTopCorners() {
        let layout = IslandLayout(notch: NotchMetrics(width: 185, height: 32, hasNotch: true))
        let rest = layout.geometry(for: .dormant)
        let hover = layout.geometry(for: .dormant, hover: .inside)
        #expect(rest.topRadius == 0)
        #expect(hover.topRadius == 4)
        #expect(hover.bottomRadius > rest.bottomRadius)
    }

    @Test func pageIndicatorTracksSwipeContinuouslyAndClampsAtEnds() {
        let pages: [ExpandedPage] = [.activity("a"), .activity("b"), .activity("c"), .home]
        let halfway = PageSlide(offset: -0.5, beside: [])
        let slot = PageIndicatorTrack.slotPosition(pages: pages, current: .activity("a"), direct: 4, overflow: false, slide: halfway)
        #expect(slot == 0.5)

        let pastStart = PageSlide(offset: 0.6, beside: [])
        let clampedLeft = PageIndicatorTrack.slotPosition(pages: pages, current: .activity("a"), direct: 4, overflow: false, slide: pastStart)
        #expect(clampedLeft == 0)

        let pastEnd = PageSlide(offset: -0.6, beside: [])
        let clampedRight = PageIndicatorTrack.slotPosition(pages: pages, current: .home, direct: 4, overflow: false, slide: pastEnd)
        #expect(clampedRight == 3)

        let reduced = PageIndicatorTrack.slotPosition(pages: pages, current: .activity("a"), direct: 4, overflow: false, slide: halfway, reduceMotion: true)
        #expect(reduced == 0)

        // Swiping from last direct button into overflow interpolates cleanly onto the overflow slot.
        let intoOverflow = PageIndicatorTrack.slotPosition(pages: pages, current: .activity("c"), direct: 3, overflow: true, slide: halfway)
        #expect(intoOverflow == 2.5)
    }
}

@Suite("Pin Open and closed-wing track swipe")
struct PinAndMediaSwipeTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func nowPlaying() -> Activity {
        Activity(id: "nowplaying", source: "nowplaying", priority: .active,
                 content: .nowPlaying(NowPlayingContent(title: "Spring Constant", artist: "The Dampers", isPlaying: true,
                                                        duration: 214, elapsed: 12, elapsedAnchor: t0)),
                 startedAt: t0)
    }

    @Test func pinningKeepsIslandOpenAcrossPointerExitAndOutsideClicks() {
        var model = IslandModel()
        _ = model.reduce(.command(.expand), now: t0)
        #expect(model.isExpanded && !model.isPinned)

        let pinEffects = model.reduce(.togglePin, now: t0)
        #expect(model.isPinned)
        #expect(pinEffects.contains(.feedback(.pin)))
        #expect(pinEffects.contains(.watchOutsideClicks(false)))

        // Pointer exit schedules no collapse timer while pinned.
        _ = model.reduce(.pointerEntered, now: t0)
        let exitEffects = model.reduce(.pointerExited, now: t0)
        #expect(exitEffects.isEmpty)
        #expect(model.timers[.collapse] == nil)

        // Clicking outside or clicking the island surface keeps a pinned island open.
        _ = model.reduce(.clickedOutside, now: t0)
        #expect(model.isExpanded && model.isPinned)
        _ = model.reduce(.clicked, now: t0)
        #expect(model.isExpanded && model.isPinned)

        // Escape still unpins and closes unconditionally.
        let escapeEffects = model.reduce(.escape, now: t0)
        #expect(!model.isExpanded && !model.isPinned)
        #expect(escapeEffects.contains(.feedback(.collapse)))
    }

    @Test func pinCommandExpandsClosedIslandAndUnpinResumesCollapse() {
        var model = IslandModel()
        let effects = model.reduce(.command(.pin), now: t0)
        #expect(model.isExpanded && model.isPinned)
        #expect(effects.contains(.feedback(.pin)))
        #expect(!effects.contains(.watchOutsideClicks(true)))

        let unpinEffects = model.reduce(.command(.unpin), now: t0)
        #expect(model.isExpanded && !model.isPinned)
        #expect(unpinEffects.contains(.watchOutsideClicks(true)))
        #expect(model.timers[.collapse] != nil)
    }

    @Test func horizontalSwipeOnClosedNowPlayingSkipsTrack() {
        var model = IslandModel()
        _ = model.reduce(.upsert(nowPlaying(), alert: false), now: t0)
        let nextEffects = model.reduce(.swipe(.left), now: t0)
        #expect(nextEffects.contains(.mediaSkip(next: true)))
        #expect(nextEffects.contains(.feedback(.pageTurn)))

        let prevEffects = model.reduce(.swipe(.right), now: t0)
        #expect(prevEffects.contains(.mediaSkip(next: false)))

        // While expanded, horizontal swipes belong to PageSwipe and never trigger mediaSkip.
        _ = model.reduce(.command(.expand), now: t0)
        #expect(model.reduce(.swipe(.left), now: t0).isEmpty)
    }

    @Test func cliPinCommandBuildsExpectedDeliveries() throws {
        let lookup: () -> LiltLookup = { .known([101]) }
        var sent: [LiltCommand.Delivery] = []
        for (args, expectedObject) in [(["pin"], "pin"), (["pin", "on"], "pin:on"), (["pin", "off"], "pin:off")] {
            sent.removeAll()
            _ = try LiltCommand.run(positional: args, options: [:], target: nil, lookup: lookup, now: t0, usage: "u") { d, _ in
                sent.append(d)
                return .accepted()
            }
            #expect(sent.first?.object == expectedObject)
        }
        #expect(throws: LiltCommand.Refusal.self) {
            _ = try LiltCommand.run(positional: ["pin", "maybe"], options: [:], target: nil, lookup: lookup, now: t0, usage: "u") { _, _ in .accepted() }
        }
    }

    @Test func commandPChordRecognizesPinToggle() {
        #expect(IslandKeyChord(code: 35, command: true).isPinToggle)
        #expect(!IslandKeyChord(code: 35, shift: true, command: true).isPinToggle)
        #expect(!IslandKeyChord(code: 35).isPinToggle)
    }
}
