import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let lilt = AgentSessionKey(agent: .claude, id: "1"), web = AgentSessionKey(agent: .codex, id: "2"), docs = AgentSessionKey(agent: .opencode, id: "3")

/// The open agents' page with the real ledger behind it, and two fingers on a trackpad.
private struct Agents {
    static let distance = 200.0
    var model = IslandModel(behavior: IslandBehavior(haptics: false))
    var ledger = AgentLedger()
    private var timers: [TimerSlot: (token: TimerToken, due: Date)] = [:]
    private(set) var now = t0
    private(set) var replies: [String: AgentAnswer] = [:]

    /// The sessions stand in this order on the page, and the first is in front.
    init(_ keys: [AgentSessionKey] = [lilt, web, docs], behavior: IslandBehavior = IslandBehavior(haptics: false)) {
        model = IslandModel(behavior: behavior)
        send(.upsert(Activity(id: "music", source: "test", priority: .ambient, content: .generic(GenericContent(title: "Music", symbol: "music.note")), startedAt: t0), alert: false))
        for key in keys { hear(key, .prompt(nil)) }
        send(.pointerEntered)
        open()
    }

    mutating func open() {
        send(.command(.expand))
        send(.selectPage(.activity(AgentLedger.activityID)))
    }

    var board: AgentBoard {
        guard case .expanded(_, let activity?, _) = model.presentation, case .agents(let board) = activity.content else { fatalError("the agents' page is not open") }
        return board
    }
    var agent: AgentSessionKey { board.focus }
    var offset: Double { model.agentSlide?.offset ?? 0 }

    mutating func send(_ event: IslandEvent) {
        for effect in model.reduce(event, now: now) {
            switch effect {
            case .schedule(let token, let delay): timers[token.slot] = (token, now.addingTimeInterval(delay))
            case .cancel(let slot): timers[slot] = nil
            case .performAction(let id, let action): press(action, of: id)
            default: break
            }
        }
    }

    /// As the app hands on a press.
    mutating func press(_ action: String, of id: ActivityID = AgentLedger.activityID) {
        guard let target = ActivityActionRouting.resolve(model.shown(id), action: action) else { return }
        take(ledger.reduce(.action(target.action.id), now: now))
    }

    mutating func hear(_ key: AgentSessionKey, _ kind: AgentHookEvent.Kind, request: String? = nil) {
        wait(0.01)
        take(ledger.reduce(.hook(AgentHookEvent(key: key, folder: "/work/\(key.id)", kind: kind), requestID: request, isInFront: false), now: now))
    }

    mutating func ask(_ key: AgentSessionKey, _ request: String) {
        hear(key, .asked(.permission(AgentToolCall(name: "Bash", subject: "ls", stage: .command(AgentCommand("ls"))), warning: nil), allow: .once), request: request)
    }

    mutating func answeredElsewhere(_ request: String) { take(ledger.reduce(.requestGone(request), now: now)) }

    private mutating func take(_ effects: [AgentLedgerEffect]) {
        for effect in effects {
            switch effect {
            case .publish(let activity, let alert): send(.upsert(activity, alert: alert))
            case .end: send(.end(AgentLedger.activityID))
            case .reply(let request, let answer): replies[request] = answer
            default: break
            }
        }
    }

    mutating func wait(_ seconds: TimeInterval) {
        let end = now.addingTimeInterval(seconds)
        while let next = timers.values.filter({ $0.due <= end }).min(by: { $0.due < $1.due }) {
            now = max(now, next.due)
            timers[next.token.slot] = nil
            send(.timerFired(next.token))
        }
        now = end
    }

    private var time: TimeInterval { now.timeIntervalSince(t0) }

    /// Both gestures begin with the fingers. Which way they go decides whose they are.
    mutating func down(drawn: Double = 0) {
        send(.pageSwipe(.began(drawn: 0, distance: 520, at: time)))
        send(.agentSwipe(.began(drawn: drawn, distance: Self.distance, at: time)))
    }

    mutating func move(_ x: Double = 0, _ y: Double, in seconds: TimeInterval = 0.4) {
        let steps = max(1, Int((seconds / 0.01).rounded()))
        for _ in 0..<steps {
            wait(seconds / Double(steps))
            let touch = SwipeTouch.moved(x: x / Double(steps), y: y / Double(steps), at: time)
            send(.pageSwipe(touch))
            send(.agentSwipe(touch))
        }
    }

    mutating func lift() {
        send(.pageSwipe(.lifted(at: time)))
        send(.agentSwipe(.lifted(at: time)))
    }

    mutating func swipe(_ y: Double) { down(); move(0, y); lift() }
}

@Suite("Two fingers from agent to agent")
struct AgentSwipeTests {
    @Test func eachSwipeUpOrDownGoesToTheNextAgent() {
        var agents = Agents()
        #expect(agents.agent == lilt)
        for expected in [web, docs] {
            agents.swipe(-120)
            #expect(agents.agent == expected)
            #expect(agents.ledger.board?.focus == expected, "the closed island shows it too")
        }
        agents.swipe(120)
        #expect(agents.agent == web)
        agents.wait(1)
        #expect(agents.model.agentSlide == nil && agents.model.agentSwipe == .idle)
        #expect(agents.model.expansion.page == .activity(AgentLedger.activityID))
    }

    @Test func theAgentsFollowTheFingersOneToOne() throws {
        var agents = Agents()
        agents.swipe(-120)
        agents.wait(1)
        agents.down()
        agents.move(0, -60)
        // From where the direction was clear, 10 points in.
        #expect(abs(agents.offset + 50 / Agents.distance) < 0.02)
        #expect(agents.model.agentSlide?.beside == [1: docs])
        agents.move(0, 100)
        #expect(agents.offset > 0 && agents.model.agentSlide?.beside == [-1: lilt])
        #expect(try #require(agents.model.agentSlide).share(of: lilt, front: web) > 0)
        agents.move(0, -30)
        agents.lift()
        #expect(agents.agent == web, "too short to go anywhere")
    }

    /// The light behind the faces goes along with the cards, also when one pull brings in the agent after the next.
    @Test func eachAgentHasTheShareOfThePageThatItsCardHas() throws {
        var agents = Agents()
        func shares(of front: AgentSessionKey) throws -> [Double] {
            let slide = try #require(agents.model.agentSlide)
            return [lilt, web, docs].map { slide.share(of: $0, front: front) }
        }
        agents.down()
        agents.move(0, -110)
        var share = try shares(of: lilt)
        #expect(abs(share[0] - 0.5) < 0.02 && abs(share[1] - 0.5) < 0.02 && share[2] == 0)
        agents.move(0, -200)
        let reach = -agents.offset
        #expect(reach > 1.1)
        share = try shares(of: lilt)
        #expect(share[0] == 0 && abs(share[1] - (2 - reach)) < 0.001 && abs(share[2] - (reach - 1)) < 0.001)
        agents.lift()
        #expect(agents.agent == web)
        let after = try shares(of: web)
        #expect(zip(share, after).allSatisfy { abs($0 - $1) < 0.001 }, "nothing jumps when they let go")
        // Past the last agent there is nobody to give a share to.
        agents.wait(1)
        agents.swipe(-120)
        agents.wait(1)
        agents.down()
        agents.move(0, -200)
        #expect(try shares(of: docs) == [0, 0, 1])
    }

    @Test(arguments: [(0, 300.0), (2, -300)])
    func pastTheLastAgentItGivesALittleAndComesBack(swipes: Int, y: Double) {
        var agents = Agents()
        for _ in 0..<swipes { agents.swipe(-120); agents.wait(1) }
        let last = agents.agent
        agents.down()
        agents.move(0, y)
        // The island hears a swipe up from its other gesture as well.
        agents.send(.swipe(y < 0 ? .up : .down))
        #expect((0.2..<0.7).contains(abs(agents.offset)))
        agents.lift()
        agents.wait(1)
        #expect(agents.agent == last && agents.model.isExpanded && agents.model.agentSlide == nil)
    }

    @Test func sidewaysTurnsThePageAndADiagonalNeither() {
        var agents = Agents()
        agents.down()
        agents.move(-60, -50)
        #expect(agents.model.agentSlide == nil && agents.model.pageSlide == nil)
        agents.lift()
        agents.down()
        agents.move(-300, -20)
        agents.lift()
        #expect(agents.model.agentSwipe == .idle)
        #expect(agents.model.expansion.page != .activity(AgentLedger.activityID))
        #expect(agents.ledger.board?.focus == lilt)
    }

    @Test func aSwipeUpClosesThePageOfOneAgent() {
        var agents = Agents([lilt])
        agents.down()
        #expect(agents.model.agentSwipe == .idle)
        agents.move(0, -60)
        agents.send(.swipe(.up))
        #expect(!agents.model.isExpanded)
    }

    @Test func theSettingForPagesIsAlsoTheirs() {
        var agents = Agents(behavior: IslandBehavior(haptics: false, swipeBetweenPages: false))
        agents.swipe(-120)
        #expect(agents.agent == lilt)
        agents.send(.swipe(.up))
        #expect(!agents.model.isExpanded)
    }

    @Test func theIslandStaysOpenWhileTheFingersAreDown() {
        var agents = Agents()
        agents.down()
        agents.move(0, -60)
        agents.send(.pointerExited)
        agents.wait(2)
        #expect(agents.model.isExpanded)
        agents.lift()
        agents.wait(3)
        #expect(!agents.model.isExpanded)
    }

    /// An agent that is done makes room for one that works, but not under the fingers.
    @Test func theAgentUnderTheFingersStaysWhenItIsDone() {
        var agents = Agents()
        agents.down()
        agents.move(0, -40)
        let offset = agents.offset
        #expect(offset < 0)
        agents.hear(lilt, .finished("Done"))
        #expect(agents.agent == lilt && agents.offset == offset)
        agents.move(0, 30)
        agents.lift()
        agents.wait(1)
        #expect(agents.agent == lilt)
    }

    // MARK: - One that waits

    @Test func anotherAgentCanBeSeenWhileOneWaits() {
        var agents = Agents()
        agents.ask(web, "r")
        #expect(agents.agent == web)
        agents.swipe(120)
        #expect(agents.agent == lilt)
        // News is not a reason to go back.
        agents.hear(docs, .toolStarted(AgentToolCall(name: "Read")))
        #expect(agents.agent == lilt)
        // The closed island still shows the one that waits.
        agents.send(.command(.collapse))
        #expect(agents.ledger.board?.focus == web)
        agents.open()
        #expect(agents.agent == web)
    }

    @Test func aNewRequestComesToTheFront() {
        var agents = Agents()
        agents.ask(web, "r")
        agents.swipe(120)
        agents.press(AgentAction.deny("r").id)
        #expect(agents.replies["r"] == nil, "its buttons are not on screen")
        agents.answeredElsewhere("r")
        #expect(agents.agent == lilt)
        agents.ask(docs, "s")
        #expect(agents.agent == docs)
    }

    /// One that has waited all along does not come back in its place.
    @Test func aNewRequestComesToTheFrontWhileAnotherWaits() {
        var agents = Agents()
        agents.ask(web, "r")
        agents.swipe(120)
        #expect(agents.agent == lilt)
        agents.ask(docs, "s")
        #expect(agents.agent == docs)
        agents.send(.pressAction(index: 0))
        #expect(agents.replies == ["s": .allow])
        #expect(agents.agent == web, "the one that still waits is next")
    }

    /// The page that slides in shows the agent it stands on when it is there.
    @Test func thePageSlidesInWithTheAgentThatWasInView() throws {
        var agents = Agents()
        agents.ask(web, "r")
        agents.swipe(120)
        agents.wait(1)
        agents.down()
        agents.move(-300, 0)
        agents.lift()
        agents.wait(1)
        #expect(agents.model.expansion.page != .activity(AgentLedger.activityID))
        agents.down()
        agents.move(100, 0)
        let page = try #require(agents.model.pageSlide?.beside.first { $0.page == .activity(AgentLedger.activityID) })
        guard case .agents(let board)? = page.activity?.content else { Issue.record("no agents"); return }
        #expect(board.focus == lilt)
        agents.move(200, 0)
        agents.lift()
        #expect(agents.agent == lilt)
    }

    /// Nothing slides under a press that is on its way, and each press reaches the agent it was meant for.
    @Test func aRequestInViewStaysUntilItIsAnswered() {
        var agents = Agents()
        agents.ask(web, "r")
        agents.ask(docs, "s")
        #expect(agents.agent == web)
        agents.swipe(-120)
        #expect(agents.agent == docs)
        agents.ask(lilt, "t")
        #expect(agents.agent == docs)
        agents.send(.pressAction(index: 0))
        #expect(agents.replies == ["s": .allow])
        #expect(agents.agent == web, "the one that has waited longest is next")
    }

    // MARK: - Its face

    @Test(arguments: [(docs, -1, 1.0), (web, -1, 1)])
    func aFaceThatIsClickedBringsItsCardIn(key: AgentSessionKey, place: Int, offset: Double) {
        var agents = Agents()
        agents.send(.showAgent(key, drawn: 0))
        #expect(agents.agent == key)
        // The old card is where it was, and moves on from there.
        #expect(agents.model.agentSlide == AgentSlide(offset: offset, beside: [place: lilt]))
        // Clicked again before the first glide is over: nothing jumps.
        agents.send(.showAgent(lilt, drawn: 0.4))
        #expect(agents.agent == lilt && abs(agents.offset + 0.6) < 0.001)
        #expect(agents.model.agentSlide?.beside[1] == key)
        agents.wait(1)
        #expect(agents.model.agentSlide == nil)
    }

    @Test func aFaceIsAnsweredWhileAnotherWaits() {
        var agents = Agents()
        agents.ask(web, "r")
        agents.send(.showAgent(docs, drawn: 0))
        #expect(agents.agent == docs)
    }

    // MARK: - When things change under the fingers

    @Test func aSessionThatEndsLetsGoOfTheFingers() {
        var agents = Agents()
        agents.down()
        agents.move(0, -60)
        agents.hear(web, .ended)
        #expect(!agents.model.agentSwipe.isHeld && agents.agent == lilt)
        agents.down()
        agents.move(0, -60)
        agents.hear(lilt, .ended)
        #expect(agents.model.agentSwipe == .idle && agents.agent == docs)
    }

    @Test func fingersThatFallSilentLoseTheirHold() {
        var agents = Agents()
        agents.down()
        agents.move(0, -60)
        agents.wait(4)
        #expect(agents.model.agentSwipe == .idle && agents.agent == lilt)
    }
}
