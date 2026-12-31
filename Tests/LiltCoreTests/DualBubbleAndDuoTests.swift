import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSinceReferenceDate: 820_000_000)

private func music(_ id: ActivityID = "music", startedAt: TimeInterval = 0) -> Activity {
    Activity(id: id, source: "nowplaying", priority: .active,
             content: .nowPlaying(NowPlayingContent(title: "Pulse", artist: "M", isPlaying: true, duration: 180, elapsed: 20, elapsedAnchor: t0)),
             startedAt: t0.addingTimeInterval(startedAt))
}

private func timer(_ id: ActivityID = "timer", startedAt: TimeInterval = 5) -> Activity {
    Activity(id: id, source: "timer", priority: .active,
             content: .timer(TimerContent(label: "Tea", duration: 300, endsAt: t0.addingTimeInterval(300))),
             startedAt: t0.addingTimeInterval(startedAt))
}

private func build(_ id: ActivityID = "build", _ priority: ActivityPriority = .active, startedAt: TimeInterval = 10) -> Activity {
    Activity(id: id, source: "external:cli", priority: priority,
             content: .generic(GenericContent(title: id.rawValue, symbol: "hammer.fill", progress: 0.4)),
             startedAt: t0.addingTimeInterval(startedAt))
}

@Suite("Dual-wing bubbles and Duo split view")
struct DualBubbleAndDuoTests {
    @Test func threeLiveActivitiesFillWingsRightBubbleAndLeftBubble() {
        var model = IslandModel()
        _ = model.reduce(.upsert(music(startedAt: 0), alert: false), now: t0)
        _ = model.reduce(.upsert(timer(startedAt: 5), alert: false), now: t0)
        _ = model.reduce(.upsert(build("build", startedAt: 10), alert: false), now: t0)

        guard case .compact(let primary, let secondary, let tertiary) = model.presentation else {
            Issue.record("expected compact with three activities")
            return
        }
        #expect(primary.id == "build")
        #expect(secondary?.id == "timer")
        #expect(tertiary?.id == "music")
        #expect(model.presentation.bubble?.id == "timer")
        #expect(model.presentation.leftBubble?.id == "music")

        // Ending primary promotes secondary to wings and tertiary to right bubble, clearing left bubble.
        _ = model.reduce(.end("build"), now: t0)
        #expect(model.presentation.bubble?.id == "music")
        #expect(model.presentation.leftBubble == nil)
    }

    @Test func dualBubblesSettingCanDisableLeftBubble() {
        var model = IslandModel(behavior: IslandBehavior(dualBubbles: false))
        _ = model.reduce(.upsert(music(startedAt: 0), alert: false), now: t0)
        _ = model.reduce(.upsert(timer(startedAt: 5), alert: false), now: t0)
        _ = model.reduce(.upsert(build("build", startedAt: 10), alert: false), now: t0)
        #expect(model.presentation.bubble?.id == "timer")
        #expect(model.presentation.leftBubble == nil)
    }

    @Test func leftBubbleHoverClickAndSwipeOpenItsOwnActivity() {
        var model = IslandModel()
        _ = model.reduce(.upsert(music(startedAt: 0), alert: false), now: t0)
        _ = model.reduce(.upsert(timer(startedAt: 5), alert: false), now: t0)
        _ = model.reduce(.upsert(build("build", startedAt: 10), alert: false), now: t0)
        // Remember Home so opening the left bubble must override page memory.
        _ = model.reduce(.command(.expand), now: t0)
        _ = model.reduce(.selectPage(.home), now: t0)
        _ = model.reduce(.command(.collapse), now: t0)

        var clicked = model
        _ = clicked.reduce(.clickedLeftBubble, now: t0)
        #expect(clicked.expansion == .expanded(page: .activity("music"), origin: .click))

        _ = model.reduce(.pointerEnteredLeftBubble, now: t0)
        #expect(model.isBreathing)
        #expect(model.pointer == .onLeftBubble)

        var swiped = model
        _ = swiped.reduce(.swipe(.down), now: t0)
        #expect(swiped.expansion == .expanded(page: .activity("music"), origin: .swipe))

        _ = model.reduce(.pointerRested, now: t0)
        #expect(model.expansion == .expanded(page: .activity("music"), origin: .hover))
    }

    @Test func pointerTrackerMapsLeftBubbleEvents() {
        var tracker = PointerTracker(restDuration: 0.3)
        let id = tracker.newArea()
        #expect(tracker.entered(area: id, on: .onLeftBubble, x: -160, y: 16, at: 1) == .pointerEnteredLeftBubble)
        #expect(tracker.part == .onLeftBubble)
        #expect(tracker.exited(area: id, from: .onLeftBubble, at: 2) == .pointerExited)
        #expect(tracker.reconcile(on: .onLeftBubble, x: -160, y: 16, at: 3, reducer: .outside) == .pointerEnteredLeftBubble)
    }

    @Test func layoutMirrorsLeftBubbleAndScalesDuoAcrossOpenSizes() {
        let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)
        let layout = IslandLayout(notch: notch)
        let m = music(startedAt: 0), t = timer(startedAt: 5), b = build("build", startedAt: 10)
        let compact = Presentation.compact(primary: b, secondary: t, tertiary: m)

        let resting = layout.geometry(for: compact)
        #expect(resting.bubble != nil && resting.leftBubble != nil)
        #expect(resting.leftBubble?.x == -(resting.bubble?.x ?? 0))
        #expect(resting.leftBubble?.diameter == resting.bubble?.diameter)

        let hoveredLeft = layout.geometry(for: compact, hover: .onLeftBubble)
        #expect((hoveredLeft.leftBubble?.diameter ?? 0) > (resting.leftBubble?.diameter ?? 0))
        #expect(hoveredLeft.bubble?.diameter == resting.bubble?.diameter)

        let tuckedRight = BubbleGeometry.tucked(behind: resting, notch: notch)
        let tuckedLeft = BubbleGeometry.tuckedLeft(behind: resting, notch: notch)
        #expect(tuckedLeft.x == -tuckedRight.x)

        for size in OpenSize.allCases {
            let sizedLayout = IslandLayout(notch: notch, openSize: size)
            let duo = IslandLayout.expandedSize(for: .duo(b.id, t.id), activity: b, notch: notch, openSize: size)
            #expect(duo.width <= sizedLayout.canvasSize.width)
            #expect(duo.height <= sizedLayout.canvasSize.height)
            #expect(duo.width >= IslandLayout.minimumExpandedWidth(notch: notch, openSize: size))
        }
    }

    @Test func toggleDuoEntersExitsRemembersAndFallsBackWhenOneEnds() {
        var model = IslandModel()
        _ = model.reduce(.upsert(music(startedAt: 0), alert: false), now: t0)
        #expect(!model.canShowDuo)
        _ = model.reduce(.command(.expand), now: t0)
        _ = model.reduce(.toggleDuo, now: t0)
        #expect(!model.isDuo)

        _ = model.reduce(.upsert(timer(startedAt: 5), alert: false), now: t0)
        #expect(model.canShowDuo)

        let enterEffects = model.reduce(.toggleDuo, now: t0)
        #expect(model.isDuo)
        #expect(enterEffects.contains(.feedback(.pageTurn)))
        guard case .expanded(.duo(let first, let second), let primary?, let secondary?) = model.presentation else {
            Issue.record("expected duo presentation")
            return
        }
        #expect(first == "timer" && second == "music")
        #expect(primary.id == "timer" && secondary.id == "music")
        #expect(PageLabel(page: .duo(first, second), activity: primary) == PageLabel(page: .duo(first, second), activity: nil))
        #expect(PageLabel(page: .duo(first, second), activity: primary).title == "Duo")

        // Closing and reopening within pageMemoryDuration restores Duo.
        _ = model.reduce(.command(.collapse), now: t0.addingTimeInterval(2))
        _ = model.reduce(.command(.expand), now: t0.addingTimeInterval(10))
        #expect(model.isDuo)

        // Ending one of the Duo pair falls back to the surviving activity.
        _ = model.reduce(.end("timer"), now: t0.addingTimeInterval(15))
        #expect(model.expansion.page == .activity("music"))
        #expect(!model.canShowDuo)

        // Toggle exits Duo back to primary when both are still alive.
        _ = model.reduce(.upsert(timer(startedAt: 20), alert: false), now: t0.addingTimeInterval(20))
        _ = model.reduce(.toggleDuo, now: t0.addingTimeInterval(21))
        #expect(model.isDuo)
        _ = model.reduce(.toggleDuo, now: t0.addingTimeInterval(22))
        #expect(model.expansion.page == .activity("timer"))
    }

    @Test func theClipboardIsNeverOneOfTheTwo() {
        var model = IslandModel()
        _ = model.reduce(.upsert(music(), alert: false), now: t0)
        _ = model.reduce(.upsert(Activity(id: "clipboard", source: "clipboard", priority: .ambient, content: .clipboard(ClipboardContent()), startedAt: t0), alert: false), now: t0)
        #expect(!model.canShowDuo)
    }

    private static func autoDuo(_ activities: Activity...) -> IslandModel {
        var model = IslandModel(behavior: IslandBehavior(autoDuo: true))
        for activity in activities { _ = model.reduce(.upsert(activity, alert: false), now: t0) }
        return model
    }

    @Test func autoDuoShowsTheTwoEveryTimeTheIslandOpens() {
        var model = Self.autoDuo(music(), timer())
        for opening in 0..<3 {
            _ = model.reduce(.command(.expand), now: t0.addingTimeInterval(TimeInterval(opening)))
            #expect(model.isDuo, "opening \(opening)")
            // Also after a look at the page of one of them.
            _ = model.reduce(.selectPage(.activity("music")), now: t0.addingTimeInterval(TimeInterval(opening)))
            _ = model.reduce(.command(.collapse), now: t0.addingTimeInterval(TimeInterval(opening)))
        }
    }

    @Test func autoDuoKeepsAPageThatIsNeitherOfTheTwo() {
        var model = Self.autoDuo(music(), timer(), build("build", startedAt: 10))
        for page in [ExpandedPage.home, .activity("music")] {
            _ = model.reduce(.command(.expand), now: t0)
            _ = model.reduce(.selectPage(page), now: t0)
            _ = model.reduce(.command(.collapse), now: t0)
            _ = model.reduce(.command(.expand), now: t0.addingTimeInterval(5))
            #expect(model.expansion.page == page)
            _ = model.reduce(.command(.collapse), now: t0.addingTimeInterval(5))
        }
    }

    private static func question() throws -> Activity {
        try QuestionRequest(title: "Deploy to production?", buttons: ["Now", "Tonight", "Never"], process: 1).activity(for: "q", now: t0)
    }

    private static func agent(asks: Bool) -> Activity {
        let key = AgentSessionKey(agent: .claude, id: "s")
        var session = AgentSession(key: key, project: "site", startedAt: t0)
        session.state = .working
        if asks { session.requests = [AgentRequest(id: "r", subject: .plan("Go"))] }
        return Activity(id: AgentLedger.activityID, source: AgentLedger.source, priority: .urgent,
                        content: .agents(AgentBoard(sessions: [session], focus: key)), startedAt: t0, holdsPeek: asks)
    }

    @Test func halfAPageAnswersNothing() throws {
        let question = try Self.question()
        #expect(question.actions.count == 3 && question.halfPageActions.isEmpty)

        let asking = Self.agent(asks: true)
        #expect(!asking.actions.isEmpty && asking.halfPageActions.isEmpty)
    }

    @Test func whatAsksOpensOnItsOwnPageAndStaysUnseenBesideAnother() throws {
        let question = try Self.question()
        var model = Self.autoDuo(music())
        _ = model.reduce(.upsert(question, alert: true), now: t0)
        _ = model.reduce(.command(.expand), now: t0)
        #expect(model.expansion.page == .activity(question.id))

        // Beside another it is cut, so its pop-up comes back when the island closes.
        model = IslandModel()
        _ = model.reduce(.upsert(music(), alert: false), now: t0)
        _ = model.reduce(.upsert(question, alert: true), now: t0)
        _ = model.reduce(.toggleDuo, now: t0)
        #expect(model.isDuo)
        _ = model.reduce(.command(.collapse), now: t0)
        guard case .peek(let shown, _, _) = model.presentation else { Issue.record("no pop-up"); return }
        #expect(shown.id == question.id)
    }

    @Test func anAgentThatStartsToAskBesideAnotherStillPopsUp() {
        var model = IslandModel()
        _ = model.reduce(.upsert(music(), alert: false), now: t0)
        _ = model.reduce(.upsert(Self.agent(asks: false), alert: false), now: t0)
        _ = model.reduce(.toggleDuo, now: t0)
        _ = model.reduce(.upsert(Self.agent(asks: true), alert: true), now: t0)
        #expect(model.isDuo)
        _ = model.reduce(.command(.collapse), now: t0)
        guard case .peek(let shown, _, _) = model.presentation else { Issue.record("no pop-up"); return }
        #expect(shown.id == AgentLedger.activityID)
    }

    @Test func aStoppedTimerLeavesTheWayOutOfDuo() {
        var model = IslandModel()
        _ = model.reduce(.upsert(music(), alert: false), now: t0)
        _ = model.reduce(.upsert(timer(), alert: false), now: t0)
        _ = model.reduce(.toggleDuo, now: t0)
        var stopped = timer()
        stopped.content = .timer(TimerContent(label: "Tea", duration: 300, phase: .stopped(remaining: 200)))
        _ = model.reduce(.upsert(stopped, alert: false), now: t0)
        #expect(model.isDuo && model.canShowDuo)
        _ = model.reduce(.toggleDuo, now: t0)
        #expect(model.isExpanded && !model.isDuo && !model.canShowDuo)
    }

    @Test func keyboardShortcutRecognizesCommandDOnly() {
        #expect(IslandKeyChord(code: 2, command: true).isToggleDuo)
        #expect(!IslandKeyChord(code: 2).isToggleDuo)
        #expect(!IslandKeyChord(code: 2, shift: true, command: true).isToggleDuo)
        #expect(!IslandKeyChord(code: 9, command: true).isToggleDuo)
    }
}
