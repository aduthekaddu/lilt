import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func question(_ id: ActivityID, at seconds: TimeInterval = 0) -> Activity {
    let answers = ["Yes", "No"].enumerated().map { ActivityAction(id: "\($0.offset)", title: $0.element, symbol: nil) }
    return Activity(id: id, source: "question", priority: .urgent,
                    content: .generic(GenericContent(title: id.rawValue, symbol: "questionmark", actions: answers)),
                    startedAt: t0 + seconds, holdsPeek: true)
}

private func track(_ id: ActivityID) -> Activity {
    Activity(id: id, source: "test", priority: .active, content: .generic(GenericContent(title: id.rawValue, symbol: "star")), startedAt: t0)
}

/// The island, with its timers fired by hand.
private struct Island {
    var model = IslandModel()
    var pending: [TimerSlot: TimerToken] = [:]
    var performed: [IslandEffect] = []

    mutating func send(_ events: IslandEvent...) {
        for event in events {
            for effect in model.reduce(event, now: t0) {
                switch effect {
                case .schedule(let token, _): pending[token.slot] = token
                case .cancel(let slot): pending[slot] = nil
                case .performAction: performed.append(effect)
                default: break
                }
            }
        }
    }

    /// Everything scheduled so far comes due.
    mutating func wait() {
        for token in pending.values { send(.timerFired(token)) }
    }

    var peeking: ActivityID? {
        if case .peek(let activity, _) = model.presentation { activity.id } else { nil }
    }

    var page: ActivityID? {
        if case .expanded(.activity(let id), _) = model.expansion { id } else { nil }
    }
}

@Suite("A peek that stays")
struct HeldPeekTests {
    @Test func itOutlastsTheUsualPeek() {
        var island = Island()
        island.send(.upsert(track("music"), alert: true))
        island.wait()
        #expect(island.peeking == nil)
        island.send(.upsert(question("deploy"), alert: true))
        // Nothing is left to wake the app while it waits.
        #expect(island.pending.isEmpty)
        // A pointer that passes over it starts no dismiss timer as it leaves.
        island.send(.pointerEntered, .pointerExited)
        island.wait()
        #expect(island.peeking == "deploy")
    }

    /// An agent keeps its activity after an answer. What it waited for is over, so the peek goes, and
    /// other peeks have room again.
    @Test func itLeavesOnceItsActivityNoLongerWaits() {
        var island = Island()
        var agent = question("agent")
        island.send(.upsert(agent, alert: true))
        agent.holdsPeek = false
        island.send(.upsert(agent, alert: false))
        #expect(island.peeking == nil)
        island.send(.upsert(track("music"), alert: true))
        #expect(island.peeking == "music")
        island.wait()
        #expect(island.peeking == nil)
    }

    @Test func itLeavesWithItsActivity() {
        var island = Island()
        island.send(.upsert(question("deploy"), alert: true), .end("deploy"))
        #expect(island.model.presentation == .dormant)
    }

    @Test func dismissingItKeepsTheActivity() {
        var island = Island()
        island.send(.upsert(question("deploy"), alert: true), .swipe(.up))
        #expect(island.model.presentation == .compact(primary: question("deploy"), secondary: nil))
        // It does not come back by itself, whatever happens next.
        island.send(.upsert(track("music"), alert: true))
        island.wait()
        #expect(island.model.presentation.kind == .compact)
        island.send(.clicked)
        #expect(island.model.isExpanded)
    }

    /// The peek's close button is for the peek. The question itself is closed on its page.
    @Test func itsCloseButtonLeavesTheQuestion() {
        var island = Island()
        island.send(.upsert(track("music"), alert: false), .upsert(question("deploy"), alert: true), .pointerEntered, .dismissPeek)
        #expect(island.model.presentation == .compact(primary: question("deploy"), secondary: track("music")))
        #expect(island.pending.isEmpty)
    }

    /// The music in the bubble beside it is another matter.
    @Test func openingAnotherActivityDoesNotPutItAway() {
        var island = Island()
        island.send(.upsert(track("music"), alert: false), .upsert(question("deploy"), alert: true), .clickedBubble)
        #expect(island.page == "music")
        island.send(.clickedOutside)
        #expect(island.peeking == "deploy")
    }

    /// Its buttons must not change under the pointer.
    @Test func anotherPeekDoesNotTakeItsPlace() {
        var island = Island()
        island.send(.upsert(question("deploy"), alert: true), .upsert(track("music"), alert: true))
        #expect(island.peeking == "deploy")
        #expect(island.pending.isEmpty)
    }

    @Test func aSecondOneWaitsForTheFirst() {
        var island = Island()
        island.send(.upsert(question("deploy"), alert: true), .upsert(question("delete", at: 1), alert: true))
        #expect(island.peeking == "deploy")
        island.send(.end("deploy"))
        #expect(island.peeking == "delete")
        #expect(island.pending.isEmpty)
    }

    /// The welcome waits as well, but nobody is stuck without it. An agent that asks is.
    @Test func aMoreUrgentOneGoesFirstAndTheOtherComesBack() {
        var island = Island()
        var welcome = track("welcome")
        welcome.holdsPeek = true
        island.send(.upsert(welcome, alert: true), .upsert(question("deploy"), alert: true))
        #expect(island.peeking == "deploy")
        #expect(island.pending.isEmpty)
        island.send(.end("deploy"))
        #expect(island.peeking == "welcome")
    }

    @Test func aMoreUrgentOneWaitsForThePointerToLeave() {
        var island = Island()
        var welcome = track("welcome")
        welcome.holdsPeek = true
        island.send(.upsert(welcome, alert: true), .pointerEntered, .upsert(question("deploy"), alert: true))
        #expect(island.peeking == "welcome")
        island.send(.pointerExited)
        #expect(island.peeking == "deploy")
    }

    /// All agents share one activity. What another one says must not bring back a question that was put away.
    @Test func newsFromAnotherAgentDoesNotBringAQuestionBack() {
        var island = Island(), ledger = AgentLedger()
        func hook(_ session: String, _ kind: AgentHookEvent.Kind, request: String? = nil) {
            let event = AgentHookEvent(key: AgentSessionKey(agent: .claude, id: session), kind: kind)
            for effect in ledger.reduce(.hook(event, requestID: request, isInFront: false), now: t0) {
                if case .publish(let activity, let alert) = effect { island.send(.upsert(activity, alert: alert)) }
            }
        }
        let asks = AgentHookEvent.Kind.asked(.permission(AgentToolCall(name: "Bash", subject: "ls"), warning: nil), allowsAlways: false)
        hook("b", .prompt("Go"))
        hook("a", asks, request: "1")
        #expect(island.peeking == AgentLedger.activityID)
        island.send(.dismissPeek)
        hook("b", .finished("Done."))
        #expect(island.peeking == nil)
        // One more question is news.
        hook("b", asks, request: "2")
        #expect(island.peeking == AgentLedger.activityID)
    }

    /// A timer's alert is short, but it is not lost.
    @Test func anUrgentAlertUnderThePointerPeeksWhenThePointerLeaves() {
        var island = Island()
        var welcome = track("welcome"), rice = question("rice")
        welcome.holdsPeek = true
        rice.holdsPeek = false
        island.send(.upsert(welcome, alert: true), .pointerEntered, .upsert(rice, alert: true))
        #expect(island.peeking == "welcome")
        island.send(.pointerExited)
        #expect(island.peeking == "rice")
        island.wait()
        #expect(island.peeking == "welcome")
    }

    @Test func openingItsPageIsEnough() {
        var island = Island()
        island.send(.upsert(question("deploy"), alert: true), .clicked)
        #expect(island.page == "deploy")
        island.send(.escape)
        #expect(island.model.presentation == .compact(primary: question("deploy"), secondary: nil))
    }

    @Test func oneThatArrivesWhileTheIslandIsOpenPeeksOnceItCloses() {
        var island = Island()
        island.send(.upsert(track("music"), alert: false), .clicked, .upsert(question("deploy"), alert: true))
        #expect(island.page == "music")
        island.send(.clickedOutside)
        #expect(island.peeking == "deploy")
    }

    @Test func pickingItsPageIsEnoughToo() {
        var island = Island()
        island.send(.upsert(track("music"), alert: false), .clicked, .upsert(question("deploy"), alert: true),
                    .selectPage(.activity("deploy")), .clickedOutside)
        #expect(island.model.presentation.kind == .compact)
    }

    @Test(arguments: Suppression.allCases)
    func oneThatArrivesWhileTheIslandIsHiddenPeeksOnceItShows(reason: Suppression) {
        var island = Island()
        island.send(.suppress(reason, true), .upsert(question("deploy"), alert: true))
        #expect(island.model.presentation == .hidden)
        island.send(.suppress(reason, false))
        #expect(island.peeking == "deploy")
        // The same when it was peeking as the island hid.
        island.send(.suppress(reason, true), .suppress(reason, false))
        #expect(island.peeking == "deploy")
    }

    @Test func aDragOverTheIslandDoesNotAnswerForTheUser() {
        var island = Island()
        island.send(.upsert(question("deploy"), alert: true), .dragEntered)
        #expect(island.model.expansion.page == .dropZone)
        // The drag shows the question's page as it ends, which counts as seen only if it is chosen.
        island.send(.dragEnded, .clickedOutside)
        #expect(island.peeking == "deploy")
    }
}

@Suite("Action buttons from the keyboard")
struct ActionSelectionTests {
    private func opened() -> Island {
        var island = Island()
        island.send(.upsert(question("deploy"), alert: true), .shortcut)
        return island
    }

    @Test func tabWalksTheButtonsAndReturnPressesTheSelectedOne() {
        var island = opened()
        #expect(island.model.selectedAction == nil)
        island.send(.selectAction(forward: true))
        #expect(island.model.selectedAction == "0")
        island.send(.selectAction(forward: true))
        #expect(island.model.selectedAction == "1")
        island.send(.pressSelectedAction)
        #expect(island.performed == [.performAction("deploy", "1")])
        // Round to the first again, and back.
        island.send(.selectAction(forward: true))
        #expect(island.model.selectedAction == "0")
        island.send(.selectAction(forward: false))
        #expect(island.model.selectedAction == "1")
    }

    /// Return typed out of habit must not answer.
    @Test func returnWithNothingSelectedPressesNothing() {
        var island = opened()
        island.send(.pressSelectedAction)
        #expect(island.performed.isEmpty)
    }

    @Test func aSelectionStaysWithItsQuestion() {
        var island = opened()
        island.send(.upsert(question("delete", at: 1), alert: true), .selectAction(forward: true), .end("deploy"))
        #expect(island.page == "delete")
        #expect(island.model.selectedAction == nil)
        island.send(.pressSelectedAction)
        #expect(island.performed.isEmpty)
    }

    @Test func closingTheIslandDropsTheSelection() {
        var island = opened()
        island.send(.selectAction(forward: true), .escape, .pressSelectedAction, .shortcut)
        #expect(island.page == "deploy")
        #expect(island.model.selectedAction == nil)
        #expect(island.performed.isEmpty)
    }

    @Test func aPageWithoutActionsSelectsNothing() {
        var island = Island()
        island.send(.upsert(track("music"), alert: true), .shortcut, .selectAction(forward: true))
        #expect(island.model.selectedAction == nil)
    }

    @Test func theKeysThatMoveAndPress() {
        #expect(IslandKeyChord(code: 48).actionEvent == .selectAction(forward: true))
        #expect(IslandKeyChord(code: 48, shift: true).actionEvent == .selectAction(forward: false))
        #expect(IslandKeyChord(code: 124).actionEvent == .selectAction(forward: true))
        #expect(IslandKeyChord(code: 123).actionEvent == .selectAction(forward: false))
        #expect(IslandKeyChord(code: 36).actionEvent == .pressSelectedAction)
        #expect(IslandKeyChord(code: 49).actionEvent == .pressSelectedAction)
        // Held down, a key walks on, but presses only once.
        #expect(IslandKeyChord(code: 18, isRepeat: true).isHeldPress)
        #expect(IslandKeyChord(code: 36, isRepeat: true).isHeldPress)
        #expect(!IslandKeyChord(code: 48, isRepeat: true).isHeldPress)
        #expect(!IslandKeyChord(code: 18).isHeldPress)
        // Command-Return and letters are not for the buttons.
        #expect(IslandKeyChord(code: 36, command: true).actionEvent == nil)
        #expect(IslandKeyChord(code: 0).actionEvent == nil)
        #expect(IslandKeyChord(code: IslandKeyChord.escapeCode).actionEvent == nil)
    }
}
