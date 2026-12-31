import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)
private let layout = IslandLayout(notch: notch)

@Suite("Two fingers pull the island down and push it up")
struct PullTests {
    private static let music = Activity(id: "music", source: "test", priority: .urgent,
                                        content: .nowPlaying(NowPlayingContent(title: "Notch", artist: "Lilt", isPlaying: true, elapsed: 0, elapsedAnchor: t0)), startedAt: t0)

    private func island(_ events: IslandEvent..., behavior: IslandBehavior = IslandBehavior(haptics: false)) -> IslandModel {
        var model = IslandModel(behavior: behavior)
        for event in events { _ = model.reduce(event, now: t0) }
        return model
    }

    @Test func itGivesWayOnlyWhereGoingOnWouldDoSomething() {
        let peek = IslandEvent.upsert(Self.music, alert: true)
        let cases: [(IslandModel, down: Bool, up: Bool)] = [
            (island(), true, false),
            (island(.upsert(Self.music, alert: false)), true, false),
            (island(peek), true, true),
            (island(.hud(HUDState(kind: .volume, level: 0.5))), true, true),
            (island(.suppress(.fullscreen, true), .hud(HUDState(kind: .volume, level: 0.5))), false, true),
            (island(.command(.expand)), false, true),
            (island(behavior: IslandBehavior(haptics: false, swipeGestures: false)), false, false),
        ]
        for (index, (model, down, up)) in cases.enumerated() {
            for (distance, gives) in [(20.0, down), (-20, up)] {
                var model = model
                let shown = model.presentation
                _ = model.reduce(.pull(distance), now: t0)
                #expect(model.pull == (gives ? distance : 0), "case \(index), \(distance)")
                #expect(model.presentation == shown)
            }
        }
    }

    @Test func itIsOverWhenTheFingersLiftAndWhenTheIslandOpensOrCloses() {
        for end in [IslandEvent.pull(0), .swipe(.down), .clicked, .command(.expand)] {
            var model = island()
            _ = model.reduce(.pull(20), now: t0)
            let effects = model.reduce(end, now: t0)
            #expect(model.pull == 0, "\(end)")
            #expect(effects.contains(.cancel(.pull)))
        }
        var peeking = island(.upsert(Self.music, alert: true), .hud(HUDState(kind: .volume, level: 0.5)))
        _ = peeking.reduce(.pull(-20), now: t0)
        _ = peeking.reduce(.swipe(.up), now: t0)
        // The level went away, and the peek under it stays.
        #expect(peeking.presentation.kind == .peek)
        #expect(peeking.pull == 0)
    }

    /// The pointer lies still under two fingers that hold the island half pulled.
    @Test func restingThePointerDoesNotOpenAnIslandThatIsBeingPulled() {
        var model = island(.pointerEntered, .pull(20))
        _ = model.reduce(.pointerRested, now: t0)
        #expect(!model.isExpanded && model.pull == 20)
        _ = model.reduce(.pull(0), now: t0)
        _ = model.reduce(.pointerRested, now: t0)
        #expect(model.isExpanded)
    }

    /// The push was the page's, and not that of the question waiting behind it.
    @Test func aPushDoesNotGoOnToThePeekThatComesAfterThePage() {
        let question = Activity(id: "ask", source: "test", priority: .urgent, content: .generic(GenericContent(title: "Deploy?", symbol: "questionmark")),
                                startedAt: t0, holdsPeek: true)
        var model = island(.command(.expand), .upsert(question, alert: true), .pull(-30))
        #expect(model.pull == -30)
        _ = model.reduce(.escape, now: t0)
        #expect(model.presentation.kind == .peek)
        #expect(model.pull == 0)
    }

    /// The drop would have nowhere to go, and the menu nothing to belong to.
    @Test func filesOverTheIslandAndAnOpenMenuKeepItOpen() {
        for hold in [IslandEvent.dragEntered, .menuTracking(true)] {
            var model = island(.command(.expand), hold)
            _ = model.reduce(.pull(-20), now: t0)
            #expect(model.pull == 0, "\(hold)")
            _ = model.reduce(.swipe(.up), now: t0)
            #expect(model.isExpanded, "\(hold)")
        }
    }

    /// Without the event that says the fingers lifted, the island would hang there for good.
    @Test func fingersThatFellSilentHaveLetGo() throws {
        var model = island()
        let effects = model.reduce(.pull(20), now: t0)
        let token = try #require(effects.lazy.compactMap { if case .schedule(let token, _) = $0 { token } else { nil } }.first)
        #expect(token.slot == .pull)
        _ = model.reduce(.timerFired(token), now: t0 + 5)
        #expect(model.pull == 0)
    }

    @Test func theShapeFollowsTheFingersAndThePointerIsStillMeasuredAgainstTheRestingOne() {
        var model = island(.upsert(Self.music, alert: false))
        let resting = layout.restingGeometry(for: model)
        _ = model.reduce(.pull(20), now: t0)
        #expect(layout.restingGeometry(for: model) == resting)
        let pulled = layout.geometry(for: model.presentation, pull: model.pull)
        #expect(pulled.height == resting.height + 20)
        #expect(pulled.width > resting.width)

        _ = model.reduce(.command(.expand), now: t0)
        let open = layout.geometry(for: model.presentation)
        let pushed = layout.geometry(for: model.presentation, pull: -20)
        #expect(pushed.height == open.height - 20 && pushed.width < open.width)
        // Opening goes on from the pulled shape, and never back.
        #expect(open.height > pulled.height && open.width > pulled.width)
    }

    @Test func aHUDDrawsInAtTheSidesAndStaysAsTallAsTheNotch() {
        let hud = Presentation.hud(HUDState(kind: .volume, level: 0.5))
        let rest = layout.geometry(for: hud), pushed = layout.geometry(for: hud, pull: -20)
        #expect(pushed.width == rest.width - 10 && pushed.height == rest.height)
    }

    @Test func aPeekIsNeverPushedPastTheNotch() {
        let model = island(.upsert(Self.music, alert: true))
        #expect(layout.geometry(for: model.presentation, pull: -500).height == notch.height)
    }

    /// The bubble keeps its distance from a wing that comes nearer.
    @Test func theBubbleMovesAsideForThePulledWing() throws {
        let tea = Activity(id: "tea", source: "test", priority: .active,
                           content: .timer(TimerContent(label: "Tea", duration: 600, endsAt: t0.addingTimeInterval(600))), startedAt: t0)
        let model = island(.upsert(Self.music, alert: false), .upsert(tea, alert: false))
        let pulled = layout.geometry(for: model.presentation, pull: 30)
        let bubble = try #require(pulled.bubble)
        #expect(bubble.x - bubble.diameter / 2 - pulled.width / 2 == BubbleGeometry.gap)
    }
}
