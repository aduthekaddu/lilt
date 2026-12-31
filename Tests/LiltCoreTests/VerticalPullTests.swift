import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSinceReferenceDate: 810_000_000)

private func track(_ id: ActivityID = "music", duration: TimeInterval = 200) -> Activity {
    Activity(id: id, source: "nowplaying", priority: .active,
             content: .nowPlaying(NowPlayingContent(title: "Drift", artist: "B", duration: duration, elapsed: 40, isPlaying: true, elapsedAnchor: t0)),
             startedAt: t0)
}

@Suite("Interactive vertical pull")
struct VerticalPullTests {
    @Test func pullDownPastThresholdOpensAndSettles() {
        var model = IslandModel()
        _ = model.reduce(.upsert(track(), alert: false), now: t0)
        _ = model.reduce(.verticalPull(.began(progress: 0, distance: 120, at: 0)), now: t0)
        #expect(model.verticalPull.isHeld)
        #expect(!model.verticalPull.isSliding)
        #expect(model.verticalPullView() == nil)

        // Move past slack (10 pt) downward, then pull 65 pt (~54% of 120 pt).
        _ = model.reduce(.verticalPull(.moved(x: 0, y: 12, at: 0.02)), now: t0)
        #expect(model.verticalPull.isSliding)
        _ = model.reduce(.verticalPull(.moved(x: 0, y: 55, at: 0.15)), now: t0)
        let mid = model.verticalPullView()
        #expect(mid != nil)
        #expect((mid?.progress ?? 0) > VerticalPull.openThreshold)
        #expect(!model.isExpanded, "stays collapsed until fingers lift")

        let effects = model.reduce(.verticalPull(.lifted(at: 0.25)), now: t0)
        #expect(model.isExpanded)
        #expect(effects.contains(.feedback(.expand)))
        if case .settling(let settle) = model.verticalPull {
            #expect(settle.goal == 1.0)
        } else {
            Issue.record("expected settling glide toward open")
        }
    }

    @Test func shallowSlowPullSnapsBackClosed() {
        var model = IslandModel()
        _ = model.reduce(.upsert(track(), alert: false), now: t0)
        _ = model.reduce(.verticalPull(.began(progress: 0, distance: 150, at: 0)), now: t0)
        _ = model.reduce(.verticalPull(.moved(x: 0, y: 12, at: 0.05)), now: t0)
        _ = model.reduce(.verticalPull(.moved(x: 0, y: 15, at: 0.20)), now: t0)
        // Pause briefly so release velocity is 0.
        _ = model.reduce(.verticalPull(.lifted(at: 0.40)), now: t0)
        #expect(!model.isExpanded)
        if case .settling(let settle) = model.verticalPull {
            #expect(settle.goal == 0.0)
        } else {
            Issue.record("expected settling glide back to closed")
        }
    }

    @Test func fastDownFlickOpensBelowDistanceThreshold() {
        var model = IslandModel()
        _ = model.reduce(.upsert(track(), alert: false), now: t0)
        _ = model.reduce(.verticalPull(.began(progress: 0, distance: 200, at: 0)), now: t0)
        _ = model.reduce(.verticalPull(.moved(x: 0, y: 15, at: 0.02)), now: t0)
        _ = model.reduce(.verticalPull(.moved(x: 0, y: 20, at: 0.04)), now: t0)
        // Total travel 35 pt in 0.04s -> > 800 pt/s, progress only ~0.125 (< 0.35), still opens on flick.
        _ = model.reduce(.verticalPull(.lifted(at: 0.05)), now: t0)
        #expect(model.isExpanded)
    }

    @Test func fastUpFlickClosesFromOpen() {
        var model = IslandModel()
        _ = model.reduce(.upsert(track(), alert: false), now: t0)
        _ = model.reduce(.command(.expand), now: t0)
        #expect(model.isExpanded)

        _ = model.reduce(.verticalPull(.began(progress: 1, distance: 180, at: 0)), now: t0)
        _ = model.reduce(.verticalPull(.moved(x: 0, y: -16, at: 0.02)), now: t0)
        _ = model.reduce(.verticalPull(.moved(x: 0, y: -22, at: 0.04)), now: t0)
        _ = model.reduce(.verticalPull(.lifted(at: 0.05)), now: t0)
        #expect(!model.isExpanded)
    }

    @Test func sidewaysAndDiagonalMovementsYieldCleanly() {
        for (dx, dy) in [(16.0, 0.0), (-14.0, 2.0), (10.0, 9.0), (-9.0, -10.0)] {
            var model = IslandModel()
            _ = model.reduce(.upsert(track(), alert: false), now: t0)
            _ = model.reduce(.verticalPull(.began(progress: 0, distance: 120, at: 0)), now: t0)
            _ = model.reduce(.verticalPull(.moved(x: dx, y: dy, at: 0.02)), now: t0)
            #expect(model.verticalPull == .idle, "expected (\(dx), \(dy)) to yield")
            #expect(!model.isExpanded)
        }
    }

    @Test func rubberBandOverscrollIsBoundedInBothDirections() {
        var pull = VerticalPull.idle
        _ = pull.take(.began(progress: 0, distance: 100, at: 0), isExpanded: false, page: .home, hasTransient: false, now: t0)
        _ = pull.take(.moved(x: 0, y: 12, at: 0.02), isExpanded: false, page: .home, hasTransient: false, now: t0)
        _ = pull.take(.moved(x: 0, y: 500, at: 0.10), isExpanded: false, page: .home, hasTransient: false, now: t0)
        let over = pull.view()?.progress ?? 0
        #expect(over > 1.0 && over < 1.0 + VerticalPull.maxOverscroll)

        var underPull = VerticalPull.idle
        _ = underPull.take(.began(progress: 0, distance: 100, at: 0), isExpanded: false, page: .home, hasTransient: false, now: t0)
        _ = underPull.take(.moved(x: 0, y: -12, at: 0.02), isExpanded: false, page: .home, hasTransient: false, now: t0)
        _ = underPull.take(.moved(x: 0, y: -400, at: 0.10), isExpanded: false, page: .home, hasTransient: false, now: t0)
        let under = underPull.view()?.progress ?? 0
        #expect(under < 0.0 && under > -VerticalPull.maxOverscroll)
    }

    @Test func catchingMidGlidePreservesDrawnProgressWithoutJumping() {
        var model = IslandModel()
        _ = model.reduce(.upsert(track(), alert: false), now: t0)
        _ = model.reduce(.verticalPull(.began(progress: 0, distance: 120, at: 0)), now: t0)
        _ = model.reduce(.verticalPull(.moved(x: 0, y: 12, at: 0.02)), now: t0)
        _ = model.reduce(.verticalPull(.moved(x: 0, y: 60, at: 0.08)), now: t0)
        _ = model.reduce(.verticalPull(.lifted(at: 0.10)), now: t0)
        #expect(model.isExpanded)

        // Catch mid-glide at drawn progress 0.72 and push back closed.
        _ = model.reduce(.verticalPull(.began(progress: 0.72, distance: 120, at: 0.14)), now: t0)
        let caught = model.verticalPullView()
        #expect(abs((caught?.progress ?? 0) - 0.72) < 0.01)
        _ = model.reduce(.verticalPull(.moved(x: 0, y: -12, at: 0.16)), now: t0)
        _ = model.reduce(.verticalPull(.moved(x: 0, y: -70, at: 0.22)), now: t0)
        _ = model.reduce(.verticalPull(.lifted(at: 0.24)), now: t0)
        #expect(!model.isExpanded)
    }

    @Test func upwardPullOnClosedIslandDismissesHudOrPeek() {
        var hudModel = IslandModel()
        _ = hudModel.reduce(.hud(HUDState(kind: .volume, level: 0.5)), now: t0)
        #expect(hudModel.presentation.kind == .hud)
        _ = hudModel.reduce(.verticalPull(.began(progress: 0, distance: 100, at: 0)), now: t0)
        _ = hudModel.reduce(.verticalPull(.moved(x: 0, y: -12, at: 0.02)), now: t0)
        _ = hudModel.reduce(.verticalPull(.moved(x: 0, y: -20, at: 0.04)), now: t0)
        #expect(hudModel.hud == nil)
        #expect(hudModel.verticalPull == .idle)

        var peekModel = IslandModel()
        _ = peekModel.reduce(.upsert(track(), alert: true), now: t0)
        #expect(peekModel.presentation.kind == .peek)
        _ = peekModel.reduce(.verticalPull(.began(progress: 0, distance: 100, at: 0)), now: t0)
        _ = peekModel.reduce(.verticalPull(.moved(x: 0, y: -12, at: 0.02)), now: t0)
        _ = peekModel.reduce(.verticalPull(.moved(x: 0, y: -20, at: 0.04)), now: t0)
        #expect(peekModel.peek == nil)
        #expect(peekModel.presentation.kind == .compact)
    }

    @Test func silenceTimeoutAndDisruptionsCleanUpTimers() {
        var model = IslandModel()
        _ = model.reduce(.upsert(track(), alert: false), now: t0)
        let beganEffects = model.reduce(.verticalPull(.began(progress: 0, distance: 120, at: 0)), now: t0)
        let token = beganEffects.compactMap { if case .schedule(let t, _) = $0, t.slot == .verticalPull { t } else { nil } }.first
        #expect(token != nil)

        // Firing after patience clears a held gesture that lost its lift event.
        if let token {
            _ = model.reduce(.timerFired(token), now: t0.addingTimeInterval(VerticalPull.patience + 0.1))
        }
        #expect(model.verticalPull == .idle)
        #expect(model.timers[.verticalPull] == nil)

        // Dragging or suppressing cancels an active pull immediately.
        _ = model.reduce(.verticalPull(.began(progress: 0, distance: 120, at: 5)), now: t0.addingTimeInterval(5))
        _ = model.reduce(.verticalPull(.moved(x: 0, y: 40, at: 5.05)), now: t0.addingTimeInterval(5.05))
        #expect(model.verticalPull.isSliding)
        _ = model.reduce(.dragEntered, now: t0.addingTimeInterval(5.1))
        #expect(model.verticalPull == .idle)
        #expect(model.timers[.verticalPull] == nil)
    }

    @Test func layoutInterpolationAndOpacitySplitAreContinuousAndClean() {
        let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)
        let layout = IslandLayout(notch: notch)
        let music = track()
        let closed = layout.geometry(for: .compact(primary: music, secondary: nil))
        let open = layout.geometry(for: .expanded(page: .activity(music.id), activity: music))

        let half = layout.geometry(pulling: VerticalPullView(progress: 0.5, targetPage: .activity(music.id), targetActivity: music),
                                   closed: closed, open: open)
        #expect(abs(half.width - (closed.width + open.width) / 2) < 0.01)
        #expect(abs(half.height - (closed.height + open.height) / 2) < 0.01)
        #expect(half.bubble == nil && half.leftBubble == nil)

        let over = layout.geometry(pulling: VerticalPullView(progress: 1.15, targetPage: .activity(music.id), targetActivity: music),
                                   closed: closed, open: open)
        #expect(over.height > open.height && over.width > open.width)

        // Closed wings fade out completely by 0.28 before expanded content begins fading in.
        for step in 0...100 {
            let p = Double(step) / 100.0
            let view = VerticalPullView(progress: p, targetPage: .home)
            #expect(!(view.closedOpacity > 0.001 && view.expandedOpacity > 0.001), "overlap at progress \(p)")
        }
    }
}
