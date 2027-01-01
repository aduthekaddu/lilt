import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

private let music = Activity(id: "music", source: "nowplaying", priority: .active,
                             content: .nowPlaying(NowPlayingContent(title: "Spring", artist: "A", isPlaying: true, elapsedAnchor: t0)),
                             startedAt: t0)

private func timer(_ id: ActivityID = "timer", startedAt: TimeInterval = 5) -> Activity {
    Activity(id: id, source: "timer", priority: .active,
             content: .timer(TimerContent(label: "Tea", duration: 60, endsAt: t0)), startedAt: t0.addingTimeInterval(startedAt))
}

private func script(_ id: ActivityID, _ priority: ActivityPriority = .active, startedAt: TimeInterval = 5) -> Activity {
    Activity(id: id, source: "external:cli", priority: priority,
             content: .generic(GenericContent(title: id.rawValue, symbol: "hammer.fill")), startedAt: t0.addingTimeInterval(startedAt))
}

/// The closed island with these activities, none of them peeking.
private func closed(_ activities: Activity...) -> IslandModel {
    var model = IslandModel()
    for activity in activities { _ = model.reduce(.upsert(activity, alert: false), now: t0) }
    return model
}

extension IslandModel {
    fileprivate mutating func send(_ events: IslandEvent..., after seconds: TimeInterval = 0) {
        for event in events { _ = reduce(event, now: t0.addingTimeInterval(seconds)) }
    }

    fileprivate var inTheWings: ActivityID? {
        switch presentation {
        case .compact(let activity, _, _), .peek(let activity, _, _): activity.id
        default: nil
        }
    }
    fileprivate var inTheBubble: ActivityID? { presentation.bubble?.id }
}

@Suite("Two activities in the closed island")
struct SecondActivityTests {
    @Test(arguments: [timer("newer"), script("newer")])
    func musicKeepsAPlaceWhenAnotherActivityTakesTheWings(_ newer: Activity) {
        var model = closed(music)
        #expect(model.inTheWings == "music" && model.inTheBubble == nil)
        // It starts with a pop-up, and the music is there the whole time.
        model.send(.upsert(newer, alert: true))
        #expect(model.presentation.kind == .peek)
        #expect(model.inTheWings == "newer" && model.inTheBubble == "music")
        model.send(.swipe(.up))
        #expect(model.presentation.kind == .compact)
        #expect(model.inTheWings == "newer" && model.inTheBubble == "music")
        model.send(.end("newer"))
        #expect(model.inTheWings == "music" && model.inTheBubble == nil)
    }

    @Test func aTimerKeepsAPlaceWhenATrackPeeks() {
        var model = closed(timer(startedAt: -5), music)
        #expect(model.inTheWings == "music" && model.inTheBubble == "timer")
        model.send(.upsert(timer("later", startedAt: 9), alert: false), .upsert(music, alert: true))
        #expect(model.presentation.kind == .peek)
        // The peek takes the wings, and the highest-ranked of the others the bubble.
        #expect(model.inTheWings == "music" && model.inTheBubble == "later")
    }

    @Test func ofThreeTheTwoHighestRankedShow() {
        let model = closed(script("low", .ambient, startedAt: 9), music, script("alarm", .urgent, startedAt: 1), timer())
        #expect(model.inTheWings == "alarm" && model.inTheBubble == "timer")
    }

    @Test func onlyTheClosedIslandHasABubble() {
        var model = closed(music, timer())
        model.send(.hud(HUDState(kind: .volume, level: 0.5)))
        #expect(model.presentation.kind == .hud && model.inTheBubble == nil)
        model.send(.swipe(.up), .command(.expand))
        #expect(model.presentation.kind == .expanded && model.inTheBubble == nil)
        model.send(.command(.collapse))
        #expect(model.inTheBubble == "music")
        model.send(.suppress(.fullscreen, true))
        #expect(model.presentation == .hidden && model.inTheBubble == nil)
    }

    /// Whatever else would open first (here a page viewed a moment ago), the bubble opens its own page.
    @Test func theBubbleOpensTheActivityInIt() {
        var model = closed(music, timer())
        model.send(.command(.expand), .selectPage(.home), .command(.collapse))

        var clicked = model
        clicked.send(.clickedBubble)
        #expect(clicked.expansion == .expanded(page: .activity("music"), origin: .click))

        model.send(.pointerEnteredBubble)
        #expect(model.isBreathing)
        var swiped = model
        swiped.send(.swipe(.down))
        #expect(swiped.expansion == .expanded(page: .activity("music"), origin: .swipe))
        model.send(.pointerRested)
        #expect(model.expansion == .expanded(page: .activity("music"), origin: .hover))
    }

    @Test func theIslandBesideABubbleOpensAsItAlwaysDid() {
        var model = closed(music, timer())
        model.send(.command(.expand), .selectPage(.home), .command(.collapse), .pointerEntered, .pointerRested)
        #expect(model.expansion == .expanded(page: .home, origin: .hover))
    }

    @Test func aPeekIsHeldWhileThePointerIsOnTheBubble() {
        var model = closed(music)
        model.send(.upsert(timer(), alert: true))
        #expect(model.timers[.peek] != nil)
        model.send(.pointerEnteredBubble)
        #expect(model.timers[.peek] == nil)
        model.send(.pointerExited)
        #expect(model.timers[.peek] != nil)
    }

    /// Clicking an empty part of the open page can leave the pointer right where the bubble comes out.
    @Test func aBubbleThatComesOutUnderThePointerDoesNotReopenTheIsland() {
        var model = closed(music, timer())
        model.send(.pointerEntered, .clicked)
        model.send(.clicked, after: 5)
        #expect(!model.isExpanded)
        model.send(.pointerEnteredBubble, .pointerRested, after: 5)
        #expect(!model.isExpanded)
        model.send(.pointerExited, .pointerEnteredBubble, .pointerRested, after: 6)
        #expect(model.isExpanded)
    }

    /// The page that opens from the bubble can be too narrow to reach the pointer on it.
    @Test func aPageThatDoesNotReachThePointerStaysLongEnoughToGetToIt() throws {
        func collapseDelay(_ effects: [IslandEffect]) -> TimeInterval? {
            effects.compactMap { if case .schedule(let token, let delay) = $0, token.slot == .collapse { delay } else { nil } }.first
        }
        var model = closed(music, timer())
        model.send(.pointerEnteredBubble, .clickedBubble)
        #expect(collapseDelay(model.reduce(.pointerExited, now: t0)) == model.behavior.peekDuration)
        // Once it has been on the page, leaving is leaving.
        model.send(.pointerEntered)
        #expect(collapseDelay(model.reduce(.pointerExited, now: t0)) == model.behavior.collapseDelay)
    }
}

@Suite("The bubble's place")
struct BubbleGeometryTests {
    static let notches = [NotchMetrics(width: 185, height: 32, hasNotch: true), NotchMetrics(width: 200, height: 38, hasNotch: true),
                          .simulated(menuBarHeight: 24)]

    @Test(arguments: notches)
    func itHangsBesideTheRightWingInsideTheMenuBar(_ notch: NotchMetrics) throws {
        let layout = IslandLayout(notch: notch)
        for presentation in [Presentation.compact(primary: music, secondary: timer()), .compact(primary: timer(), secondary: music),
                             .compact(primary: script("a"), secondary: music), .peek(music, secondary: timer())] {
            for hover in [Pointer.outside, .inside, .onBubble] {
                let island = layout.geometry(for: presentation, hover: hover)
                let bubble = try #require(island.bubble)
                // Clear of the wing's flare at the top edge too, where the wing is widest.
                #expect(bubble.x - bubble.diameter / 2 > island.width / 2 + 4)
                #expect(bubble.y - bubble.diameter / 2 >= 0 && bubble.y + bubble.diameter / 2 <= notch.height)
                let overshoot = 1 + MotionSystem(preset: .lively).spring(.open).overshoot
                #expect(bubble.x * overshoot + bubble.diameter / 2 < layout.canvasSize.width / 2)
            }
        }
        #expect(layout.geometry(for: .compact(primary: music, secondary: nil)).bubble == nil)
    }

    /// A bubble that moved off as the pointer reached it could never be hovered.
    @Test func hoveringTheBubbleGrowsItInPlace() throws {
        let layout = IslandLayout(notch: Self.notches[0])
        let presentation = Presentation.compact(primary: timer(), secondary: music)
        let rest = layout.geometry(for: presentation), hovered = layout.geometry(for: presentation, hover: .onBubble)
        let before = try #require(rest.bubble), after = try #require(hovered.bubble)
        #expect(after.x == before.x && after.y == before.y && after.diameter > before.diameter)
        #expect(hovered.width == rest.width && hovered.height == rest.height)
    }

    /// Without a second activity the bubble waits behind the island, which must cover it entirely.
    @Test(arguments: notches)
    func whenNotNeededItIsOutOfSight(_ notch: NotchMetrics) {
        let layout = IslandLayout(notch: notch)
        for presentation in [Presentation.dormant, .hidden, .compact(primary: music, secondary: nil), .peek(timer()),
                             .hud(HUDState(kind: .volume, level: 1)), .expanded(page: .home, activity: nil)] {
            let island = layout.geometry(for: presentation)
            let tucked = BubbleGeometry.tucked(behind: island, notch: notch)
            #expect(tucked.x + tucked.diameter / 2 <= island.width / 2, "\(presentation.kind)")
            #expect(tucked.y - tucked.diameter / 2 >= 0 && tucked.y + tucked.diameter / 2 <= island.height, "\(presentation.kind)")
        }
    }
}

@Suite("Pointer between the island and its bubble")
struct BubblePointerTests {
    /// AppKit may report the area the pointer came to before the one it left.
    @Test func enteringTheBubbleBeforeLeavingTheIslandEndsOnTheBubble() {
        var tracker = PointerTracker(restDuration: 0.35)
        let area = tracker.newArea()
        #expect(tracker.entered(area: area, x: 0, y: 0, at: 1) == .pointerEntered)
        #expect(tracker.entered(area: area, on: .onBubble, x: 40, y: 0, at: 1.1) == .pointerEnteredBubble)
        #expect(tracker.exited(area: area, from: .inside, at: 1.1) == nil)
        #expect(tracker.part == .onBubble)
        #expect(tracker.exited(area: area, from: .onBubble, at: 1.2) == .pointerExited)
    }

    @Test func aRestBegunOnTheIslandDoesNotCountOnTheBubble() {
        var tracker = PointerTracker(restDuration: 0.35)
        let area = tracker.newArea()
        _ = tracker.entered(area: area, x: 0, y: 0, at: 0)
        _ = tracker.moved(x: 1, y: 0, at: 0.1)
        #expect(tracker.deadline != nil)
        _ = tracker.entered(area: area, on: .onBubble, x: 2, y: 0, at: 0.2)
        #expect(tracker.deadline == 0.2 + 0.35)
        #expect(tracker.moved(x: 3, y: 0, at: 0.3) == nil)
        #expect(tracker.check(at: 0.5) == nil)
        #expect(tracker.check(at: 0.65) == .pointerRested)
    }

    @Test func measuringThePointerCorrectsWhicheverPartTheIslandBelieves() {
        var tracker = PointerTracker(restDuration: 0.35)
        #expect(tracker.reconcile(on: .onBubble, x: 0, y: 0, at: 1, reducer: .inside) == .pointerEnteredBubble)
        #expect(tracker.reconcile(on: .onBubble, x: 0, y: 0, at: 2, reducer: .onBubble) == nil)
        #expect(tracker.reconcile(on: .inside, x: 0, y: 0, at: 3, reducer: .onBubble) == .pointerEntered)
        #expect(tracker.reconcile(on: .outside, x: 0, y: 0, at: 4, reducer: .inside) == .pointerExited)
    }
}
