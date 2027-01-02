import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func activity(_ id: String, _ priority: ActivityPriority = .active, startedAt: Date = t0,
                      expiresAt: Date? = nil) -> Activity {
    Activity(id: ActivityID(id), source: "test", priority: priority,
             content: .generic(GenericContent(title: id, symbol: "star")), startedAt: startedAt, expiresAt: expiresAt)
}

/// Drives a model and keeps the latest token per slot, the way the app's controller does.
private struct Harness {
    var model = IslandModel()
    var pending: [TimerSlot: TimerToken] = [:]
    var effects: [IslandEffect] = []
    var now = t0

    mutating func send(_ event: IslandEvent) {
        let produced = model.reduce(event, now: now)
        effects += produced
        for effect in produced {
            switch effect {
            case .schedule(let token, _): pending[token.slot] = token
            case .cancel(let slot): pending[slot] = nil
            default: break
            }
        }
    }

    /// Fires the token currently held for `slot`.
    mutating func fire(_ slot: TimerSlot) {
        guard let token = pending.removeValue(forKey: slot) else {
            Issue.record("no pending timer for \(slot)")
            return
        }
        send(.timerFired(token))
    }
}

@Suite("Hover and click")
struct HoverAndClickTests {
    @Test func enteringOnlyAcknowledgesAndRestingOpens() {
        var h = Harness()
        h.send(.pointerEntered)
        #expect(h.model.presentation == .dormant)
        #expect(h.model.isBreathing)
        #expect(h.effects.isEmpty)
        h.send(.pointerRested)
        #expect(h.model.expansion == .expanded(page: .home, origin: .hover))
        #expect(h.effects.contains(.watchOutsideClicks(true)))
        #expect(h.effects.contains(.feedback(.expand)))
    }

    @Test func aRestReportedAfterLeavingIsIgnored() {
        var h = Harness()
        h.send(.pointerEntered)
        h.send(.pointerExited)
        h.send(.pointerRested)
        #expect(h.model.expansion == .collapsed)
        #expect(!h.model.isBreathing)
    }

    @Test func defaultHoverDelayIsDeliberate() {
        #expect(IslandBehavior().hoverDelay == 0.35)
        #expect(IslandBehavior.hoverDelayRange == 0.15...1.0)
    }

    @Test func briefExitDoesNotCollapse() {
        var h = Harness()
        h.send(.pointerEntered)
        h.send(.clicked)
        h.send(.pointerExited)
        let collapse = h.pending[.collapse]!
        h.send(.pointerEntered)
        h.send(.timerFired(collapse))
        #expect(h.model.isExpanded)
    }

    @Test func leavingCollapsesAfterDelay() {
        var h = Harness()
        h.send(.pointerEntered)
        h.send(.clicked)
        h.send(.pointerExited)
        h.fire(.collapse)
        #expect(h.model.expansion == .collapsed)
        #expect(h.effects.last == .watchOutsideClicks(false))
    }

    @Test func clickTogglesAndRestingCannotReopenUntilThePointerLeaves() {
        var h = Harness()
        h.send(.pointerEntered)
        h.send(.clicked)
        #expect(h.model.expansion == .expanded(page: .home, origin: .click))
        h.send(.clicked)
        #expect(h.model.expansion == .collapsed)
        // The pointer never left, so nothing should reopen it on its own.
        h.send(.pointerRested)
        #expect(h.model.expansion == .collapsed)
        h.send(.pointerExited)
        h.send(.pointerEntered)
        h.send(.pointerRested)
        #expect(h.model.expansion == .expanded(page: .home, origin: .hover))
    }

    @Test func repeatedPointerEventsAreIgnored() {
        var h = Harness()
        h.send(.pointerEntered)
        h.send(.clicked)
        h.send(.clicked)
        #expect(h.model.expansion == .collapsed)
        // A rebuilt tracking area reports "entered" again while the pointer never left.
        h.send(.pointerEntered)
        h.send(.pointerRested)
        #expect(h.model.expansion == .collapsed)
        h.send(.pointerExited)
        let effects = h.model.reduce(.pointerExited, now: h.now)
        #expect(effects.isEmpty)
    }

    @Test func hoverExpansionCanBeTurnedOff() {
        var h = Harness()
        h.send(.setBehavior(IslandBehavior(expandOnHover: false)))
        h.send(.pointerEntered)
        h.send(.pointerRested)
        #expect(!h.model.isExpanded)
        #expect(h.model.isBreathing)
        h.send(.clicked)
        #expect(h.model.isExpanded)
    }

    /// The pointer arrives, hover opens the island, and the click that was already on its way lands.
    @Test func aClickJustAfterAHoverOpenKeepsItOpen() {
        var h = Harness()
        h.send(.pointerEntered)
        h.send(.pointerRested)
        h.now += 0.1
        h.send(.clicked)
        #expect(h.model.expansion == .expanded(page: .home, origin: .click))
        // The second click of a double click means the same thing.
        h.now += 0.2
        h.send(.clicked)
        #expect(h.model.isExpanded)
        // Later, a click on empty space closes it, and resting there does not reopen it.
        h.now += 0.5
        h.send(.clicked)
        #expect(!h.model.isExpanded)
        h.send(.pointerRested)
        #expect(!h.model.isExpanded)
    }

    @Test func aClickWellAfterAHoverOpenCloses() {
        var h = Harness()
        h.send(.pointerEntered)
        h.send(.pointerRested)
        h.now += 0.71
        h.send(.clicked)
        #expect(!h.model.isExpanded)
    }

    @Test func aClickAfterTheClockWentBackwardsCloses() {
        var h = Harness()
        h.send(.pointerEntered)
        h.send(.pointerRested)
        h.now -= 3_600
        h.send(.clicked)
        #expect(!h.model.isExpanded)
    }

    /// Only a hover open is confirmed by a click. After any other way in, a click closes at once.
    @Test func aClickClosesAnIslandThatHoverDidNotOpen() {
        for open in [IslandEvent.clicked, .command(.expand), .shortcut, .swipe(.down), .accessibilityPress] {
            var h = Harness()
            // An earlier hover open that has closed again leaves nothing behind.
            h.send(.pointerEntered)
            h.send(.pointerRested)
            h.send(.escape)
            h.send(open)
            h.now += 0.1
            h.send(.clicked)
            #expect(!h.model.isExpanded, "\(open)")
        }
    }

    @Test func aClickOutsideClosesJustAfterAHoverOpen() {
        var h = Harness()
        h.send(.pointerEntered)
        h.send(.pointerRested)
        h.now += 0.1
        h.send(.clickedOutside)
        #expect(!h.model.isExpanded)
    }

    @Test func outsideClickAndEscapeCollapse() {
        var h = Harness()
        h.send(.command(.expand))
        h.send(.clickedOutside)
        #expect(!h.model.isExpanded)
        h.send(.command(.toggle))
        h.send(.escape)
        #expect(!h.model.isExpanded)
    }
}

@Suite("Activities, peeks and HUDs")
struct ActivityFlowTests {
    @Test func compactShowsHighestPriorityThenNewest() {
        var h = Harness()
        h.send(.upsert(activity("music", .active, startedAt: t0), alert: false))
        h.send(.upsert(activity("timer", .active, startedAt: t0.addingTimeInterval(5)), alert: false))
        h.send(.upsert(activity("battery", .ambient, startedAt: t0.addingTimeInterval(9)), alert: false))
        guard case .compact(let primary, let secondary, _) = h.model.presentation else {
            Issue.record("expected compact")
            return
        }
        #expect(primary.id == "timer")
        #expect(secondary?.id == "music")
    }

    @Test func updatesKeepTheirPlace() {
        var h = Harness()
        h.send(.upsert(activity("music", .active, startedAt: t0), alert: false))
        h.send(.upsert(activity("timer", .active, startedAt: t0.addingTimeInterval(5)), alert: false))
        // A later update to music carries a newer start time; the store must keep the original.
        h.send(.upsert(activity("music", .active, startedAt: t0.addingTimeInterval(60)), alert: false))
        #expect(h.model.activities.primary?.id == "timer")
    }

    @Test func alertPeeksThenSettlesToCompact() {
        var h = Harness()
        h.send(.upsert(activity("music"), alert: true))
        #expect(h.model.presentation.kind == .peek)
        h.fire(.peek)
        #expect(h.model.presentation.kind == .compact)
    }

    @Test func expandingDuringPeekOpensThatActivity() {
        var h = Harness()
        h.send(.upsert(activity("music", .active, startedAt: t0), alert: false))
        h.send(.upsert(activity("download", .ambient, startedAt: t0.addingTimeInterval(1)), alert: true))
        h.send(.clicked)
        #expect(h.model.expansion == .expanded(page: .activity("download"), origin: .click))
        #expect(h.model.peek == nil)
        #expect(h.pending[.peek] == nil)
    }

    @Test func noPeekWhileExpanded() {
        var h = Harness()
        h.send(.command(.expand))
        h.send(.upsert(activity("music"), alert: true))
        #expect(h.model.peek == nil)
        #expect(h.model.presentation.kind == .expanded)
    }

    /// What a timer pill on the home page sends: the timer, then its page.
    @Test func aTimerStartedFromHomeShowsItsPage() {
        var h = Harness()
        h.send(.clicked)
        #expect(h.model.expansion == .expanded(page: .home, origin: .click))
        let timer = Activity(id: "timer.1", source: "timer", priority: .active,
                             content: .timer(TimerContent(label: "5 min", duration: 300, endsAt: t0.addingTimeInterval(300))),
                             startedAt: t0)
        h.send(.upsert(timer, alert: true))
        h.send(.selectPage(.activity("timer.1")))
        #expect(h.model.expansion == .expanded(page: .activity("timer.1"), origin: .click))
        #expect(h.model.peek == nil)
        guard case .expanded(page: .activity, activity: let shown?, _) = h.model.presentation else {
            Issue.record("expected the timer's page")
            return
        }
        #expect(shown.id == "timer.1")
    }

    @Test(arguments: HUDKind.allCases)
    func aDisabledPartLosesItsIndicatorAndRefusesLateChanges(_ kind: HUDKind) {
        var h = Harness()
        let state = HUDState(kind: kind, level: 1)
        let part: LiltPart = kind == .volume ? .volume : .brightness
        let other: LiltPart = part == .volume ? .brightness : .volume
        h.send(.hud(state))
        h.send(.setBehavior(IslandBehavior(toolbox: Toolbox(off: [other]))))
        #expect(h.model.hud == state && h.pending[.hud] != nil)
        h.send(.setBehavior(IslandBehavior(toolbox: Toolbox(off: [part]))))
        #expect(h.model.hud == nil && h.pending[.hud] == nil)
        h.effects.removeAll()
        h.send(.hud(state))
        #expect(h.model.hud == nil && h.effects.isEmpty)
    }

    @Test func hudExtendsWithEachChange() {
        var h = Harness()
        h.send(.hud(HUDState(kind: .volume, level: 0.4)))
        let first = h.pending[.hud]!
        h.send(.hud(HUDState(kind: .volume, level: 0.5)))
        h.send(.timerFired(first))
        #expect(h.model.presentation == .hud(HUDState(kind: .volume, level: 0.5)))
        h.fire(.hud)
        #expect(h.model.presentation == .dormant)
    }

    /// Sounds have a switch of their own, so the island answers all the same and only the trackpad is still.
    @Test func withoutHapticsTheIslandStillAnswers() {
        var h = Harness()
        h.send(.setBehavior(IslandBehavior(haptics: false)))
        h.send(.command(.expand))
        #expect(h.effects.contains(.feedback(.expand)))
    }

    /// Agents and timers bring a sound, and a second one on top of it is noise.
    @Test func anAlertWithItsOwnSoundGetsNoOther() {
        var h = Harness()
        let done = TimerContent(label: "Tea", duration: 60, phase: .finished)
        h.send(.upsert(Activity(id: "tea", source: "timer", priority: .urgent, content: .timer(done), startedAt: t0), alert: true))
        #expect(h.effects.contains(.feedback(.voicedAlert)) && !h.effects.contains(.feedback(.alert)))
    }

    @Test func hudAtTheEdgePlaysAHaptic() {
        var h = Harness()
        h.send(.hud(HUDState(kind: .volume, level: 1)))
        #expect(h.effects.contains(.feedback(.levelEdge)))
    }

    /// The mixer has a slider for it, and is often what changed it. Every other page shows it in the header.
    @Test func theVolumeIsNotShownTwiceOverTheMixer() {
        var h = Harness()
        h.send(.upsert(activity("music"), alert: false))
        h.send(.upsert(Activity(id: IslandModel.mixerID, source: "mixer", priority: .background, content: .mixer, startedAt: t0), alert: false))
        h.send(.clicked)
        h.send(.selectPage(.activity(IslandModel.mixerID)))
        h.send(.hud(HUDState(kind: .volume, level: 0.5)))
        #expect(h.model.hud == nil)
        h.send(.hud(HUDState(kind: .brightness, level: 0.5)))
        #expect(h.model.hud?.kind == .brightness)
        h.send(.selectPage(.activity("music")))
        h.send(.hud(HUDState(kind: .volume, level: 0.5)))
        #expect(h.model.hud?.kind == .volume)
    }

    /// Its time would otherwise run out behind the HUD, or leave it a moment to come back for.
    @Test(arguments: [true, false])
    func aPeekCoveredByAHUDHasItsFullTimeAfterwards(peekCameFirst: Bool) {
        var h = Harness()
        let alert = IslandEvent.upsert(activity("music"), alert: true), hud = IslandEvent.hud(HUDState(kind: .volume, level: 0.5))
        for event in peekCameFirst ? [alert, hud] : [hud, alert] { h.send(event) }
        #expect(h.model.presentation.kind == .hud)
        #expect(h.pending[.peek] == nil)
        h.effects = []
        h.fire(.hud)
        #expect(h.model.presentation.kind == .peek)
        #expect(h.effects == [.schedule(h.pending[.peek]!, after: h.model.behavior.peekDuration)])
        h.fire(.peek)
        #expect(h.model.presentation.kind == .compact)
    }

    @Test func expiringActivitiesRemoveThemselves() {
        var h = Harness()
        h.send(.upsert(activity("toast", expiresAt: t0.addingTimeInterval(3)), alert: false))
        #expect(h.effects.contains(.schedule(TimerToken(slot: .expiry("toast"), serial: 1), after: 3)))
        h.fire(.expiry("toast"))
        #expect(h.model.activities.isEmpty)
        #expect(h.model.presentation == .dormant)
    }

    @Test func endingTheShownPageFallsBack() {
        var h = Harness()
        h.send(.upsert(activity("a", startedAt: t0), alert: false))
        h.send(.upsert(activity("b", startedAt: t0.addingTimeInterval(1)), alert: false))
        h.send(.command(.expand))
        #expect(h.model.expansion == .expanded(page: .activity("b"), origin: .command))
        h.send(.end("b"))
        #expect(h.model.expansion == .expanded(page: .activity("a"), origin: .command))
        h.send(.end("a"))
        #expect(h.model.expansion == .expanded(page: .home, origin: .command))
    }

    @Test func nowPlayingPageSurvivesATrackChange() {
        func track(_ title: String) -> Activity {
            Activity(id: "nowplaying", source: "nowplaying", priority: .active,
                     content: .nowPlaying(NowPlayingContent(title: title, artist: "Artist", isPlaying: true, elapsedAnchor: t0)),
                     startedAt: t0)
        }
        var h = Harness()
        h.send(.upsert(activity("timer", startedAt: t0.addingTimeInterval(5)), alert: false))
        h.send(.upsert(track("One"), alert: true))
        h.send(.clicked)
        h.send(.selectPage(.activity("nowplaying")))
        #expect(h.model.expansion == .expanded(page: .activity("nowplaying"), origin: .click))
        // The source upserts the next track for the same id, alerting because it is new.
        h.send(.upsert(track("Two"), alert: true))
        #expect(h.model.expansion == .expanded(page: .activity("nowplaying"), origin: .click))
        #expect(h.model.peek == nil)
        guard case .nowPlaying(let content) = h.model.activities["nowplaying"]?.content else {
            Issue.record("expected now playing content")
            return
        }
        #expect(content.title == "Two")
    }

    /// `lilt state` reports pages this way, and scripts/drive-next-track.sh compares against it.
    @Test func pageDescriptionIsTheDebugFormat() {
        #expect(String(describing: ExpandedPage.activity("nowplaying")) == "activity(nowplaying)")
    }

    @Test func swipeUpDismissesTheVisibleHUDBeforeAHiddenPeek() {
        var h = Harness()
        h.send(.upsert(activity("music"), alert: true))
        h.send(.hud(HUDState(kind: .volume, level: 0.5)))
        #expect(h.model.presentation.kind == .hud)
        h.send(.swipe(.up))
        #expect(h.model.presentation.kind == .peek)
        h.send(.swipe(.up))
        #expect(h.model.presentation.kind == .compact)
    }

    @Test func whatIsRemovedDuringItsPeekLeavesTheClosedIsland() {
        var h = Harness()
        var timer = activity("timer")
        timer.content = .timer(TimerContent(label: "Tea", duration: 300, phase: .running(endsAt: t0.addingTimeInterval(300))))
        h.send(.upsert(timer, alert: true))
        #expect(h.model.presentation.kind == .peek)
        timer.content = .timer(TimerContent(label: "Tea", duration: 300, phase: .stopped(remaining: 299)))
        h.send(.upsert(timer, alert: false))
        #expect(h.model.presentation == .dormant)
        #expect(h.pending[.peek] == nil)
    }

    @Test func whatIsRemovedLeavesTheBubble() {
        var h = Harness()
        var timer = activity("timer")
        timer.content = .timer(TimerContent(label: "Tea", duration: 300, phase: .running(endsAt: t0.addingTimeInterval(300))))
        h.send(.upsert(timer, alert: false))
        h.send(.upsert(activity("music", startedAt: t0.addingTimeInterval(5)), alert: false))
        #expect(h.model.presentation.bubble?.id == "timer")
        timer.content = .timer(TimerContent(label: "Tea", duration: 300, phase: .stopped(remaining: 299)))
        h.send(.upsert(timer, alert: false))
        #expect(h.model.presentation.bubble == nil)
    }

    @Test func dismissingAPeekLeavesTheActivityAndTheNextOneStillPeeks() {
        for dismiss in [IslandEvent.swipe(.up), .dismissPeek] {
            var h = Harness()
            h.send(.upsert(activity("music"), alert: true))
            h.send(.pointerEntered)
            h.send(dismiss)
            #expect(h.model.presentation.kind == .compact)
            #expect(h.model.activities["music"] != nil)
            #expect(h.pending[.peek] == nil)
            // The pointer came to send the peek away, not to open the island.
            h.send(.pointerRested)
            #expect(!h.model.isExpanded)
            h.send(.upsert(activity("music"), alert: true))
            #expect(h.model.presentation.kind == .peek)
        }
    }

    @Test func thePeeksCloseButtonWorksWithSwipesTurnedOff() {
        var h = Harness()
        h.send(.setBehavior(IslandBehavior(swipeGestures: false)))
        h.send(.upsert(activity("music"), alert: true))
        h.send(.swipe(.up))
        #expect(h.model.presentation.kind == .peek)
        h.send(.dismissPeek)
        #expect(h.model.presentation.kind == .compact)
    }

    @Test func activityCountIsBounded() {
        var h = Harness()
        for i in 0..<(IslandModel.maximumActivities + 10) {
            h.send(.upsert(activity("a\(i)"), alert: false))
        }
        #expect(h.model.activities.count == IslandModel.maximumActivities)
        // Updates to existing activities still go through at the ceiling.
        h.send(.upsert(activity("a0", .urgent), alert: false))
        #expect(h.model.activities["a0"]?.priority == .urgent)
    }

    @Test func verticalSwipesOpenAndDismiss() {
        var h = Harness()
        h.send(.upsert(activity("a", startedAt: t0), alert: false))
        h.send(.upsert(activity("b", startedAt: t0.addingTimeInterval(1)), alert: false))
        h.send(.swipe(.down))
        #expect(h.model.expansion == .expanded(page: .activity("b"), origin: .swipe))
        h.send(.swipe(.up))
        #expect(!h.model.isExpanded)
    }

    @Test func horizontalSwipesDoNothing() {
        var h = Harness()
        h.send(.upsert(activity("a", startedAt: t0), alert: false))
        h.send(.upsert(activity("b", startedAt: t0.addingTimeInterval(1)), alert: false))
        h.send(.swipe(.left))
        h.send(.swipe(.right))
        #expect(!h.model.isExpanded)
        h.send(.command(.expand))
        let before = h.model
        let effects = h.model.reduce(.swipe(.left), now: h.now) + h.model.reduce(.swipe(.right), now: h.now)
        #expect(effects.isEmpty)
        #expect(h.model == before)
        #expect(h.model.expansion == .expanded(page: .activity("b"), origin: .command))
    }

    @Test func swipesCanBeTurnedOff() {
        var h = Harness()
        h.send(.setBehavior(IslandBehavior(swipeGestures: false)))
        h.send(.swipe(.down))
        #expect(!h.model.isExpanded)
        h.send(.hud(HUDState(kind: .volume, level: 0.5)))
        h.send(.swipe(.up))
        #expect(h.model.presentation.kind == .hud)
        h.send(.clicked)
        h.send(.swipe(.up))
        #expect(h.model.isExpanded)
    }
}

/// A name is being typed on the open page.
@Suite("Editing")
struct EditingTests {
    private func editing() -> Harness {
        var h = Harness()
        h.send(.upsert(activity("a", startedAt: t0), alert: false))
        h.send(.pointerEntered)
        h.send(.clicked)
        h.send(.editing(true))
        return h
    }

    @Test func theIslandStaysOpenWhileANameIsTyped() {
        var h = editing()
        h.send(.pointerExited)
        #expect(h.pending[.collapse] == nil)
        // Done, with the pointer still away: the result shows for a moment.
        h.send(.editing(false))
        #expect(h.model.isExpanded)
        h.fire(.collapse)
        #expect(!h.model.isExpanded)
    }

    @Test func aNameFinishedUnderThePointerLeavesTheIslandOpen() {
        var h = editing()
        h.send(.editing(false))
        #expect(h.pending[.collapse] == nil)
        h.send(.pointerExited)
        h.fire(.collapse)
        #expect(!h.model.isExpanded)
    }

    /// The field goes with its page, and may say so late.
    @Test(arguments: [IslandEvent.selectPage(.home), .clickedOutside, .end("a"), .dragEntered])
    func anotherPageOrACloseEndsIt(event: IslandEvent) {
        var h = editing()
        h.send(event)
        #expect(!h.model.isEditing)
        h.send(.dragEnded)
        h.send(.command(.expand))
        h.send(.selectPage(.activity("a")))
        #expect(!h.model.isEditing)
    }
}

@Suite("Suppression")
struct SuppressionTests {
    @Test func fullscreenHidesButKeepsHUDs() {
        var h = Harness()
        h.send(.upsert(activity("music"), alert: false))
        h.send(.command(.expand))
        h.send(.suppress(.fullscreen, true))
        #expect(!h.model.isExpanded)
        #expect(h.model.presentation == .hidden)
        h.send(.hud(HUDState(kind: .brightness, level: 0.3)))
        #expect(h.model.presentation.kind == .hud)
        h.send(.suppress(.userHidden, true))
        #expect(h.model.presentation == .hidden)
    }

    /// A volume key pressed while the island is hidden is answered by macOS alone.
    @Test func aHiddenIslandTakesNoHUD() {
        var h = Harness()
        h.send(.suppress(.userHidden, true))
        h.effects = []
        h.send(.hud(HUDState(kind: .volume, level: 1)))
        #expect(h.effects.isEmpty)
        h.send(.suppress(.userHidden, false))
        #expect(h.model.presentation == .dormant)
    }

    @Test func nothingExpandsWhileSuppressed() {
        var h = Harness()
        h.send(.suppress(.userHidden, true))
        h.send(.pointerEntered)
        h.send(.clicked)
        h.send(.command(.expand))
        h.send(.swipe(.down))
        #expect(!h.model.isExpanded)
        h.send(.suppress(.userHidden, false))
        h.send(.clicked)
        #expect(h.model.isExpanded)
    }
}

@Suite("Event storms")
struct EventStormTests {
    /// Random interleavings of input, activity changes and timer firings (including stale
    /// tokens) must never break the model's invariants.
    @Test(arguments: [1, 7, 42, 1234, 99_991])
    func invariantsHoldUnderRandomEvents(seed: UInt64) {
        var rng = SplitMix64(seed: seed)
        var model = IslandModel()
        var issued: [TimerToken] = []
        var hasKeyboard = false
        var now = t0
        let ids: [ActivityID] = ["a", "b", "c"]
        let agents = ["1", "2", "3", "4"].map { AgentSessionKey(agent: .claude, id: $0) }
        var slides = 0
        for _ in 0..<20_000 {
            now = now.addingTimeInterval(Double(rng.next() % 300) / 1000)
            let event: IslandEvent
            switch rng.next() % 45 {
            case 0: event = .pointerEntered
            case 1: event = .pointerExited
            case 2: event = .clicked
            case 3: event = .clickedOutside
            case 4: event = .swipe([.up, .down, .left, .right][Int(rng.next() % 4)])
            case 5:
                let id = ids[Int(rng.next() % 3)]
                let expires: Date? = rng.next() % 3 == 0 ? now.addingTimeInterval(2) : nil
                event = .upsert(activity(id.rawValue, ActivityPriority(rawValue: Int(rng.next() % 4))!, startedAt: now,
                                         expiresAt: expires), alert: rng.next() % 2 == 0)
            case 6: event = .end(ids[Int(rng.next() % 3)])
            case 7: event = .hud(HUDState(kind: .volume, level: Double(rng.next() % 11) / 10))
            case 8: event = .suppress(.fullscreen, rng.next() % 2 == 0)
            case 9: event = .command([.expand, .collapse, .toggle][Int(rng.next() % 3)])
            case 10: event = .dragEntered
            case 11: event = .dragExited
            case 12: event = .dropped
            case 13: event = .dragEnded
            case 14: event = .selectPage(.home)
            case 15: event = .pointerRested
            case 16: event = .selectPage(.activity(ids[Int(rng.next() % 3)]))
            case 17: event = .setBehavior(IslandBehavior(expandOnHover: rng.next() % 4 != 0, swipeGestures: rng.next() % 4 != 0,
                                                              swipeBetweenPages: rng.next() % 4 != 0, voiceOver: rng.next() % 2 == 0))
            case 18: event = .menuTracking(rng.next() % 2 == 0)
            case 19: event = .editing(rng.next() % 2 == 0)
            case 20: event = .pointerEnteredBubble
            case 21: event = .clickedBubble
            case 22: event = .dismissPeek
            case 23, 24: event = .pageSwipe(.began(drawn: Double(rng.next() % 200) / 100 - 1, distance: 430, at: now.timeIntervalSince(t0)))
            case 25, 26, 27:
                event = .pageSwipe(.moved(x: Double(rng.next() % 600) - 300, y: Double(rng.next() % 40) - 20, at: now.timeIntervalSince(t0)))
            case 28: event = .pageSwipe(.lifted(at: now.timeIntervalSince(t0)))
            // Only fingers that hold a page can lose it, and the host finds a foothold only after they let go.
            case 29: event = model.pageSwipe.isHeld ? .pageSwipe(.cancelled) : .pointerOnFoothold(Foothold(x: 0, y: 160))
            case 30, 31:
                let sessions = agents.filter { _ in rng.next() % 4 != 0 }.map { key in
                    var session = AgentSession(key: key, project: key.id, startedAt: t0)
                    if rng.next() % 3 == 0 { session.requests = [AgentRequest(id: "\(key.id)\(rng.next() % 3)", subject: .plan("Go"))] }
                    return session
                }
                guard let front = sessions.randomElement(using: &rng) else { continue }
                event = .upsert(Activity(id: "agents", source: "agents", priority: .active, content: .agents(AgentBoard(sessions: sessions, focus: front.key)), startedAt: t0), alert: false)
            case 32: event = .agentSwipe(.began(drawn: Double(rng.next() % 200) / 100 - 1, distance: 200, at: now.timeIntervalSince(t0)))
            case 33, 34, 35:
                event = .agentSwipe(.moved(x: Double(rng.next() % 40) - 20, y: Double(rng.next() % 400) - 200, at: now.timeIntervalSince(t0)))
            case 36: event = .agentSwipe(.lifted(at: now.timeIntervalSince(t0)))
            case 37: event = .showAgent(agents[Int(rng.next() % 4)], drawn: model.agentSlide?.offset ?? 0)
            case 38, 39: event = .selectPage(.activity("agents"))
            default:
                guard !issued.isEmpty else { continue }
                event = .timerFired(issued[Int(rng.next() % UInt64(issued.count))])
            }
            for effect in model.reduce(event, now: now) {
                switch effect {
                case .schedule(let token, let delay):
                    issued.append(token)
                    #expect(delay >= 0)
                case .claimKeyboardFocus: hasKeyboard = true
                case .releaseKeyboardFocus: hasKeyboard = false
                default: break
                }
            }

            #expect(!(model.isExpanded && model.isSuppressed))
            // The keyboard never stays behind in a closed island, and VoiceOver gets into any open
            // one that a drag did not open.
            if case .expanded(_, let origin) = model.expansion {
                if model.behavior.voiceOver, origin != .drag { #expect(hasKeyboard) }
            } else {
                #expect(!hasKeyboard)
            }
            if let peek = model.peek {
                #expect(model.activities[peek] != nil)
                #expect(!model.isExpanded)
            }
            if case .expanded(.activity(let id), _) = model.expansion {
                #expect(model.activities[id] != nil)
            }
            if model.activities.isEmpty, !model.isExpanded, model.hud == nil, !model.isSuppressed {
                #expect(model.presentation == .dormant)
            }
            // Bubbles and wings never repeat an activity, and only the closed island has bubbles.
            switch model.presentation {
            case .compact(let shown, let second, let third), .peek(let shown, let second, let third):
                #expect(second?.id != shown.id)
                #expect(third?.id != shown.id && (third == nil || third?.id != second?.id))
                #expect((second == nil) == (model.activities.count == 1))
            default:
                #expect(model.presentation.bubble == nil && model.presentation.leftBubble == nil)
            }
            for (slot, _) in model.timers {
                if case .expiry(let id) = slot { #expect(model.activities[id] != nil) }
            }
            // A peek or HUD is held exactly while the pointer is on the closed island, and a peek behind a HUD too.
            if model.peek != nil { #expect((model.timers[.peek] == nil) == (model.isBreathing || model.hud != nil)) }
            if model.hud != nil { #expect((model.timers[.hud] == nil) == model.isBreathing) }
            if let memory = model.lastPage { #expect(memory.page != .dropZone) }
            // However it got here, opening shows a page that exists, and a peek opens on its own page.
            if !model.isExpanded, !model.isSuppressed {
                var opened = model
                _ = opened.reduce(.command(.expand), now: now)
                #expect(opened.expansion.page.map(opened.pages.contains) == true)
                if let peek = model.peek { #expect(opened.expansion.page == .activity(peek)) }
            }
            if model.isMenuOpen || model.isEditing || model.pageSwipe.isHeld || model.agentSwipe.isHeld { #expect(model.timers[.collapse] == nil) }
            // Agents slide only on their page, and the one the gesture has is the one in view.
            if model.agentSwipe == .idle {
                #expect(model.agentSlide == nil && model.timers[.agentSwipe] == nil)
            } else {
                guard case .expanded(_, let page?, _) = model.presentation, case .agents(let board) = page.content else { Issue.record("no agents are open"); return }
                slides += 1
                #expect(model.agentSwipe.page == board.focus && model.timers[.agentSwipe] != nil)
                let shown = (model.agentSlide.map { Array($0.beside.values) } ?? []) + [board.focus]
                #expect(Set(shown).count == shown.count && shown.allSatisfy(board.sessions.map(\.key).contains))
            }
            // Pages slide only on the open page the fingers have, and something always ends it.
            if model.pageSwipe == .idle {
                #expect(model.pageSlide == nil && model.timers[.pageSwipe] == nil)
            } else {
                #expect(model.pageSwipe.page == model.expansion.page && !model.isDragging)
                #expect(model.timers[.pageSwipe] != nil)
                let shown = (model.pageSlide?.beside.map(\.page) ?? []) + [model.pageSwipe.page!]
                #expect(Set(shown).count == shown.count && shown.allSatisfy(model.pages.contains))
            }
            if case .onFoothold = model.pointer { #expect(model.isExpanded && !model.isDragging && model.timers[.collapse] == nil) }
            // Held open after a menu: only while open, with the pointer away and nothing closing it.
            if model.isHeldAfterMenu {
                #expect(model.isExpanded && model.pointer == .outside && !model.isMenuOpen && !model.isDragging)
                #expect(model.timers[.collapse] == nil)
            }
            if model.isDragging {
                #expect(model.expansion.page == .dropZone)
                #expect(model.timers[.collapse] == nil)
                #expect(!model.isSuppressed)
            }
        }
        #expect(slides > 20, "the agents slid \(slides) times")
    }
}

struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite("Drag and drop")
struct DragTests {
    private func shelf(_ names: [String]) -> Activity {
        Activity(id: IslandModel.shelfID, source: "shelf", priority: .background,
                 content: .shelf(ShelfContent(items: names.map { ShelfItem(path: "/tmp/\($0)", name: $0, isDirectory: false) })),
                 startedAt: t0)
    }

    @Test func dragOpensTheDropZoneAtOnce() {
        var h = Harness()
        h.send(.dragEntered)
        #expect(h.model.expansion == .expanded(page: .dropZone, origin: .drag))
        #expect(h.model.presentation == .expanded(page: .dropZone, activity: nil))
        #expect(h.effects.contains(.watchOutsideClicks(true)))
    }

    @Test func leavingWithoutDroppingCloses() {
        var h = Harness()
        h.send(.dragEntered)
        h.send(.dragExited)
        h.fire(.collapse)
        #expect(!h.model.isExpanded)
        #expect(!h.model.isDragging)
    }

    @Test func dropShowsTheShelfThenCloses() {
        var h = Harness()
        h.send(.dragEntered)
        h.send(.upsert(shelf(["a.pdf"]), alert: false))
        h.send(.dropped)
        #expect(h.model.expansion == .expanded(page: .activity(IslandModel.shelfID), origin: .drop))
        h.fire(.collapse)
        #expect(!h.model.isExpanded)
    }

    @Test func pointerReturningAfterADropKeepsItOpen() {
        var h = Harness()
        h.send(.dragEntered)
        h.send(.upsert(shelf(["a.pdf"]), alert: false))
        h.send(.dropped)
        let collapse = h.pending[.collapse]!
        h.send(.pointerEntered)
        h.send(.timerFired(collapse))
        #expect(h.model.isExpanded)
    }

    /// Until its time to undo is up, a cleared shelf has a page and nothing else.
    @Test func aClearedShelfOffersUndoOnItsPageAndLeavesTheClosedIsland() {
        var h = Harness()
        let page = ExpandedPage.activity(IslandModel.shelfID)
        h.send(.upsert(shelf(["a.pdf"]), alert: false))
        h.send(.command(.expand))
        var cleared = shelf([])
        cleared.content = .shelf(ShelfContent(items: [], removed: 1))
        h.send(.upsert(cleared, alert: false))
        #expect(h.model.expansion.page == page)
        h.send(.command(.collapse))
        #expect(h.model.presentation == .dormant)
        // Opened again in that time, it is still there to undo.
        h.send(.command(.expand))
        #expect(h.model.expansion.page == page)
        h.send(.end(IslandModel.shelfID))
        #expect(h.model.expansion.page == .home)
    }

    @Test func suppressedIslandIgnoresDrags() {
        var h = Harness()
        h.send(.suppress(.fullscreen, true))
        h.send(.dragEntered)
        #expect(!h.model.isExpanded)
        #expect(!h.model.isDragging)
    }

    @Test func dragKeepsTheOpenOrigin() {
        var h = Harness()
        h.send(.command(.expand))
        h.send(.dragEntered)
        #expect(h.model.expansion == .expanded(page: .dropZone, origin: .command))
    }

    @Test func dropZoneUsesTheShelfSize() {
        let layout = IslandLayout(notch: NotchMetrics(width: 179, height: 32, hasNotch: true))
        let zone = layout.geometry(for: .expanded(page: .dropZone, activity: nil))
        let size = IslandLayout.expandedSize(for: .shelf, notch: layout.notch)
        #expect(zone.width == size.width && zone.height == size.height)
        let content = IslandLayout.expandedSize(for: .dropZone, activity: nil, notch: layout.notch)
        #expect(content.width == size.width && content.height == size.height)
    }

    @Test func cancelledDragCloses() {
        var h = Harness()
        h.send(.dragEntered)
        h.send(.dragEnded)
        #expect(!h.model.isDragging)
        h.fire(.collapse)
        #expect(!h.model.isExpanded)
    }

    @Test func dragEndAfterADropChangesNothing() {
        var h = Harness()
        h.send(.dragEntered)
        h.send(.upsert(shelf(["a.pdf"]), alert: false))
        h.send(.dropped)
        let collapse = h.pending[.collapse]
        h.send(.dragEnded)
        #expect(h.pending[.collapse] == collapse)
        #expect(h.model.expansion == .expanded(page: .activity(IslandModel.shelfID), origin: .drop))
    }

    @Test func dismissingDuringADragEndsIt() {
        var h = Harness()
        h.send(.dragEntered)
        h.send(.escape)
        #expect(!h.model.isExpanded)
        #expect(!h.model.isDragging)
    }

    @Test func pointerLeavingDuringADragKeepsTheDropZone() {
        var h = Harness()
        h.send(.dragEntered)
        h.send(.pointerEntered)
        h.send(.pointerExited)
        #expect(h.pending[.collapse] == nil)
        #expect(h.model.expansion == .expanded(page: .dropZone, origin: .drag))
    }

    @Test func staleCollapseCannotCloseADropZone() {
        var h = Harness()
        h.send(.command(.expand))
        h.send(.pointerEntered)
        h.send(.pointerExited)
        let collapse = h.pending[.collapse]!
        h.send(.dragEntered)
        h.send(.timerFired(collapse))
        #expect(h.model.expansion == .expanded(page: .dropZone, origin: .command))
    }

    @Test func pagesStayPutDuringADrag() {
        var h = Harness()
        h.send(.dragEntered)
        h.send(.selectPage(.home))
        #expect(h.model.expansion == .expanded(page: .dropZone, origin: .drag))
    }
}

@Suite("Shelf contents")
struct ShelfContentTests {
    private func items(_ names: [String]) -> [ShelfItem] {
        names.map { ShelfItem(path: "/tmp/\($0)", name: $0, isDirectory: false) }
    }

    @Test func addingAFileAlreadyThereMovesItToTheNewestEnd() {
        let shelf = ShelfContent(items: items(["a", "b"])).adding(items(["a", "c", "c"]))
        #expect(shelf.items.map(\.name) == ["b", "a", "c"])
    }

    @Test func addingKeepsTheNewest() {
        let shelf = ShelfContent(items: items(["a", "b", "c"])).adding(items(["d", "e"]), limit: 3)
        #expect(shelf.items.map(\.name) == ["c", "d", "e"])
    }

    @Test func aFileDroppedAgainIsNotPushedOutByTheRestOfItsDrop() {
        let shelf = ShelfContent(items: items(["a", "b", "c"])).adding(items(["a", "d"]), limit: 3)
        #expect(shelf.items.map(\.name) == ["c", "a", "d"])
        // Among more files than fit, only the newest of the drop stay.
        let overfull = ShelfContent(items: items(["a", "b", "c"])).adding(items(["a", "d", "b", "e", "f"]), limit: 3)
        #expect(overfull.items.map(\.name) == ["b", "e", "f"])
    }

    @Test func noRoomKeepsNothing() {
        #expect(ShelfContent(items: items(["a"])).adding(items(["b"]), limit: 0).items.isEmpty)
        // Those that are kept take their places from the new ones too.
        #expect(ShelfContent(items: items(["a", "b", "c"])).adding(items(["d", "e", "f"]), keeping: ["/tmp/a", "/tmp/b"], limit: 3).items.map(\.name)
                == ["a", "b", "f"])
        #expect(ShelfContent(items: items(["a"])).adding(items(["b"]), limit: -1).items.isEmpty)
    }

    @Test func aHugeDropStaysWithinTheLimit() {
        let names = (0..<10_000).map { "f\($0)" }
        let shelf = ShelfContent(items: []).adding(items(names))
        #expect(shelf.items.count == ShelfContent.maximumItems)
        #expect(shelf.items.last?.name == "f9999")
        #expect(shelf.items.first?.name == "f9950")
    }

    @Test func restoringDropsDuplicatesAndOverflow() {
        let saved = (0..<80).map { "/tmp/f\($0 % 60)" }
        let paths = ShelfContent.restorablePaths(saved)
        #expect(paths.count == ShelfContent.maximumItems)
        #expect(Set(paths).count == paths.count)
        #expect(paths.last == "/tmp/f19")
    }
}
