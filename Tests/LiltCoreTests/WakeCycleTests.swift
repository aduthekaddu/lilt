import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Suite("Sleep and wake")
struct WakeCycleTests {
    /// Runs the events a tenth of a second apart and returns everything they asked for.
    private func effects(_ cycle: inout WakeCycle, _ events: [WakeCycle.Event], from start: Date = t0) -> [WakeCycle.Effect] {
        events.enumerated().flatMap { cycle.handle($1, at: start + Double($0) * 0.1) }
    }

    @Test func aNightWithTheLidClosedRestsOnceAndRecoversOnce() {
        let slept: [WakeCycle.Event] = [.slept(.displays), .slept(.system)]
        // macOS reports these in either order.
        for woke in [[WakeCycle.Event.woke(.system), .woke(.displays)], [.woke(.displays), .woke(.system)]] {
            var cycle = WakeCycle()
            #expect(effects(&cycle, slept) == [.rest])
            #expect(cycle.isResting)
            #expect(effects(&cycle, woke, from: t0 + 8 * 3600) == [.settle(after: WakeCycle.quiet)])
            #expect(cycle.isResting, "the island waits for the displays")
            #expect(cycle.handle(.settled, at: t0 + 8 * 3600 + 1) == [.recover])
            #expect(!cycle.isResting)
        }
    }

    @Test func aPartThatWakesAloneBringsNothingBack() {
        var cycle = WakeCycle()
        _ = effects(&cycle, [.slept(.system), .slept(.displays), .slept(.session)])
        #expect(effects(&cycle, [.woke(.system), .woke(.displays), .screensChanged]) == [])
        #expect(cycle.isResting)
        #expect(cycle.handle(.woke(.session), at: t0 + 60) == [.settle(after: WakeCycle.quiet)])
    }

    @Test func displaysThatAreRearrangedAfterTheWakeAreWaitedFor() {
        var cycle = WakeCycle()
        _ = effects(&cycle, [.slept(.displays), .woke(.displays)])
        #expect(cycle.handle(.screensChanged, at: t0 + 0.4) == [.settle(after: WakeCycle.quiet)])
        #expect(cycle.handle(.screensChanged, at: t0 + 0.8) == [.settle(after: WakeCycle.quiet)])
        #expect(cycle.handle(.settled, at: t0 + 1.3) == [.recover])
    }

    @Test func displaysThatNeverSettleDoNotKeepTheIslandAway() {
        var cycle = WakeCycle()
        _ = effects(&cycle, [.slept(.displays), .woke(.displays)])
        var due = t0 + 0.1 + WakeCycle.quiet
        for step in 1...200 {
            let now = t0 + 0.1 + Double(step) * 0.05
            guard now < due else { break }
            if case .settle(let wait)? = cycle.handle(.screensChanged, at: now).first { due = now + wait }
        }
        #expect(due <= t0 + 0.1 + WakeCycle.patience)
        #expect(cycle.handle(.settled, at: due) == [.recover])
    }

    @Test func goingBackToSleepWhileWakingNeedsNoSecondRest() {
        var cycle = WakeCycle()
        _ = effects(&cycle, [.slept(.displays), .woke(.displays)])
        #expect(cycle.handle(.slept(.displays), at: t0 + 0.3) == [])
        #expect(cycle.handle(.settled, at: t0 + 0.6) == [], "a wait from before that sleep")
        #expect(cycle.isResting)
        #expect(cycle.handle(.woke(.displays), at: t0 + 9) == [.settle(after: WakeCycle.quiet)])
    }

    /// Every order of up to six reports: it never recovers while a part sleeps, and once all parts are awake
    /// and the wait it asked for is over, the island is back.
    @Test func noOrderOfReportsLeavesTheIslandAway() {
        let events: [WakeCycle.Event] = WakeCycle.Part.allCases.flatMap { [.slept($0), .woke($0)] } + [.screensChanged, .settled]
        func walk(_ cycle: WakeCycle, asleep: Set<WakeCycle.Part>, waits: Bool, depth: Int) {
            #expect(asleep.isEmpty || cycle.isResting)
            #expect(!cycle.isResting || !asleep.isEmpty || waits, "nothing would bring the island back")
            guard depth > 0 else { return }
            for event in events {
                var cycle = cycle, asleep = asleep
                switch event {
                case .slept(let part): asleep.insert(part)
                case .woke(let part): asleep.remove(part)
                case .screensChanged, .settled: break
                }
                let effects = cycle.handle(event, at: t0 + Double(6 - depth) * 0.1)
                #expect(!effects.contains(.recover) || asleep.isEmpty)
                let asked = effects.contains { if case .settle = $0 { true } else { false } }
                walk(cycle, asleep: asleep, waits: asked || (waits && event != .settled), depth: depth - 1)
            }
        }
        walk(WakeCycle(), asleep: [], waits: false, depth: 6)
    }
}

@Suite("The island through a sleep")
struct SleepingIslandTests {
    private static let music = Activity(id: "music", source: "test", priority: .active,
                                        content: .nowPlaying(NowPlayingContent(title: "Notch", artist: "Lilt", isPlaying: true, elapsed: 0, elapsedAnchor: t0)), startedAt: t0)

    private func island(_ events: IslandEvent...) -> IslandModel {
        var model = IslandModel(behavior: IslandBehavior(haptics: false))
        _ = model.reduce(.upsert(Self.music, alert: false), now: t0)
        for event in events { _ = model.reduce(event, now: t0) }
        return model
    }

    @Test func itIsAwayDuringTheSleepAndBackAsItWas() {
        var model = island(.suppress(.asleep, true))
        #expect(model.presentation == .hidden)
        #expect(!model.showsHUD)
        _ = model.reduce(.suppress(.asleep, false), now: t0 + 3600)
        #expect(model.presentation.kind == .compact)
    }

    @Test func aPointerThatWasOnItIsForgotten() {
        var model = island(.pointerEntered, .pull(20), .suppress(.asleep, true), .suppress(.asleep, false))
        #expect(model.pointer == .outside)
        #expect(model.pull == 0)
        #expect(!model.isBreathing)
        // The next arrival is a new one.
        _ = model.reduce(.pointerEntered, now: t0 + 1)
        _ = model.reduce(.pointerRested, now: t0 + 2)
        #expect(model.isExpanded)
    }

    @Test func anOpenIslandClosesAndAPinnedOneStays() {
        var open = island(.clicked, .suppress(.asleep, true), .suppress(.asleep, false))
        #expect(!open.isExpanded)
        #expect(open.timers[.collapse] == nil)
        var pinned = island(.clicked, .command(.pin), .suppress(.asleep, true))
        #expect(pinned.presentation == .hidden)
        _ = pinned.reduce(.suppress(.asleep, false), now: t0 + 60)
        #expect(pinned.isPinned)
        #expect(pinned.presentation.kind == .expanded)
        _ = open.reduce(.clicked, now: t0 + 61)
        #expect(open.isExpanded)
    }

    @Test func fingersThatHeldThePageHaveLetGo() {
        var model = island(.clicked, .command(.pin), .pageSwipe(.began(drawn: 0, distance: 400, at: 0)), .pageSwipe(.moved(x: -80, y: 0, at: 0.05)))
        #expect(model.pageSwipe.isHeld)
        let effects = model.reduce(.suppress(.asleep, true), now: t0)
        #expect(model.pageSwipe == .idle)
        #expect(effects.contains(.cancel(.pageSwipe)))
        #expect(model.timers[.pageSwipe] == nil)
    }

    @Test func aFullscreenAppStillHidesItAfterTheWake() {
        let model = island(.suppress(.fullscreen, true), .suppress(.asleep, true), .suppress(.asleep, false))
        #expect(model.presentation == .hidden)
        #expect(model.showsHUD)
    }
}
