import Foundation
import Testing
@testable import LiltCore

@Suite("Where pieces rest")
struct PieceTests {
    private static let main = PieceRoom(display: "main", bounds: CGRect(x: 0, y: 0, width: 1470, height: 956), frame: CGRect(x: 0, y: 34, width: 1470, height: 850))
    private static let side = PieceRoom(display: "side", bounds: CGRect(x: 1470, y: 0, width: 1920, height: 1080), frame: CGRect(x: 1470, y: 24, width: 1920, height: 1056))
    private static let edge = NotchEdge(left: 660, right: 810, y: 32, display: main.bounds)

    private func land(_ x: Double, _ y: Double, _ vx: Double = 0, _ vy: Double = 0, shape: PieceShape = .card, isTied: Bool = false, edge: NotchEdge? = edge) -> PieceLanding? {
        PieceLanding(center: CGPoint(x: x, y: y), shape: shape, velocity: CGPoint(x: vx, y: vy), isTied: isTied, edge: edge, rooms: [Self.main, Self.side])
    }

    @Test func aPieceNearACornerGoesIntoIt() {
        #expect(land(1280, 800) == .place(PiecePlace(display: "main", x: 1, y: 1)))
        #expect(land(170, 120) == .place(PiecePlace(display: "main", x: 0, y: 0)))
    }

    @Test func aPieceLetGoInTheMiddleStaysThere() throws {
        guard case .place(let place)? = land(700, 500) else { throw Missing() }
        let shape = PieceShape.card, center = Self.main.center(of: place) + place.offset(of: shape)
        #expect(abs(center.x - 700) < 0.01 && abs(center.y - 500) < 0.01)
    }

    @Test func aThrowDecidesTheCorner() {
        #expect(land(700, 500, 4000, 3000) == .place(PiecePlace(display: "main", x: 1, y: 1)))
        #expect(land(700, 500, -5000, 0) .map { if case .place(let place) = $0 { place.x == 0 && place.y > 0.3 } else { false } } == true)
    }

    @Test func aThrowReachesTheNextDisplay() {
        #expect(land(1300, 500, 4000, 0).map { if case .place(let place) = $0 { place.display == "side" } else { false } } == true)
        // Past the last display it stays on it.
        #expect(land(3300, 500, 9000, 0).map { if case .place(let place) = $0 { place.display == "side" && place.x == 1 } else { false } } == true)
    }

    @Test func aThrowAtTheNotchGoesIn() {
        #expect(land(1200, 700, -1800, -2600) == .notch)
        #expect(land(735, 400, 0, -1500) == .notch)
        // Slowly, or past it, or with the island hidden, it does not.
        #expect(land(735, 400, 0, -200) != .notch)
        #expect(land(200, 700, 5000, -2600) != .notch)
        #expect(land(735, 400, 0, -1500, edge: nil) != .notch)
        // Along the top to a corner.
        #expect(land(300, 110, 6000, -100) != .notch)
    }

    @Test func aThrowOnTheDisplayAboveTheNotchStaysThere() {
        let above = PieceRoom(display: "above", bounds: Self.main.bounds.offsetBy(dx: 0, dy: -956), frame: Self.main.frame.offsetBy(dx: 0, dy: -956))
        let landing = PieceLanding(center: CGPoint(x: 735, y: -400), shape: .card, velocity: CGPoint(x: 0, y: -1500),
                                   isTied: false, edge: Self.edge, rooms: [Self.main, above])
        guard case .place(let place)? = landing else { Issue.record("The notch caught a piece on another display"); return }
        #expect(place.display == "above")
    }

    @Test func aTiedPieceGoesIn() {
        #expect(land(735, 90, 0, 0, isTied: true) == .notch)
        // A large one that is held at its lower edge reaches past the top of the display.
        #expect(PieceLanding(center: CGPoint(x: 735, y: -40), hand: CGPoint(x: 735, y: 30), shape: .card, velocity: .zero, isTied: true, edge: Self.edge, rooms: [Self.main]) == .notch)
    }

    /// Displays and docks leave rooms that are no whole number of points.
    @Test func roundingAtTheEdgeDoesNotPutPiecesOnEachOther() {
        let room = PieceRoom(display: "main", bounds: Self.main.bounds, frame: CGRect(x: 0.1, y: 24.3, width: 1469.7, height: 675.9))
        for (x, y) in [(0.0, 0.0), (1, 0), (0, 1), (1, 1)] {
            let place = PiecePlace(display: "main", x: x, y: y)
            let centers = PieceStack.centers([(place, .card), (place, .card)], in: [room], home: "main")
            #expect(abs(centers[0].y - centers[1].y) > PieceShape.card.height)
        }
    }

    @Test func everyFormStaysOnItsDisplay() {
        let agents = Activity(id: AgentLedger.activityID, source: "agent", priority: .active, content: .nowPlaying(NowPlayingContent(title: "", artist: "", isPlaying: true, elapsedAnchor: .now)), startedAt: .now)
        for x in [0, 0.2, 0.5, 0.9, 1] {
            for y in [0, 0.4, 1] {
                for form in PieceForm.allCases {
                    let place = PiecePlace(display: "main", x: x, y: y), shape = agents.pieceShape(form)
                    let middle = Self.main.center(of: place) + place.offset(of: shape)
                    let frame = CGRect(x: middle.x - shape.width / 2, y: middle.y - shape.height / 2, width: shape.width, height: shape.height)
                    #expect(Self.main.frame.contains(frame))
                }
            }
        }
    }

    @Test func piecesInOnePlaceDoNotCoverEachOther() {
        let corner = PiecePlace(display: "main", x: 1, y: 1)
        let centers = PieceStack.centers([(corner, .card), (corner, .card), (corner, .drop)], in: [Self.main], home: "main")
        #expect(centers[0].y > centers[1].y && centers[1].y > centers[2].y)
        #expect(abs(centers[0].y - centers[1].y - PieceShape.card.height - PieceStack.gap) < 0.001)
    }

    @Test func aFullColumnLeavesRoomBesideItForARequest() {
        let room = PieceRoom(display: "main", bounds: Self.main.bounds, frame: CGRect(x: 0, y: 24, width: 1470, height: 676))
        let corner = PiecePlace(display: "main", x: 1, y: 1)
        let request = PieceShape(width: 480, height: 220, radius: 32)
        let shapes = Array(repeating: PieceShape.card, count: 6) + [request]
        let centers = PieceStack.centers(shapes.map { (corner, $0) }, in: [room], home: "main")
        var frames: [CGRect] = []
        for (center, shape) in zip(centers, shapes) {
            let middle = center + corner.offset(of: shape)
            let frame = CGRect(x: middle.x - shape.width / 2, y: middle.y - shape.height / 2, width: shape.width, height: shape.height)
            #expect(room.frame.contains(frame))
            #expect(!frames.contains { $0.intersects(frame) })
            frames.append(frame)
        }
    }

    @Test func aPieceComesBackWithItsDisplay() {
        let place = PiecePlace(display: "side", x: 1, y: 0)
        let without = PieceStack.centers([(place, .drop)], in: [Self.main], home: "main")[0]
        #expect(Self.main.frame.contains(without))
        let with = PieceStack.centers([(place, .drop)], in: [Self.main, Self.side], home: "main")[0]
        #expect(Self.side.frame.contains(with))
    }

    @Test func aBookOutlivesARestartAndADamagedEntry() throws {
        var book = PieceBook()
        book["nowplaying"] = PieceBook.Entry(key: "nowplaying", place: PiecePlace(display: "main", x: 1, y: 0.25), form: .full)
        #expect(PieceBook(data: book.data) == book)
        let damaged = Data(#"[{"key":"a"},{"key":"b","form":"card","place":{"display":"main","x":7,"y":-2}},{"key":"c","form":"huge","place":{"display":"m","x":0,"y":0}}]"#.utf8)
        #expect(PieceBook(data: damaged).entries == [PieceBook.Entry(key: "b", place: PiecePlace(display: "main", x: 1, y: 0), form: .card)])
        #expect(PieceBook(data: Data("no".utf8)).entries.isEmpty)
    }

    private struct Missing: Error {}
}

@Suite("An activity is in the island or outside")
struct LooseActivityTests {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    private func timer(_ id: ActivityID, phase: TimerContent.Phase? = nil, startedAt: TimeInterval = 0) -> Activity {
        Activity(id: id, source: "timer", priority: .active,
                 content: .timer(TimerContent(label: id.rawValue, duration: 60, phase: phase ?? .running(endsAt: start + 60))), startedAt: start + startedAt)
    }

    private func music() -> Activity {
        Activity(id: "nowplaying", source: "nowplaying", priority: .active,
                 content: .nowPlaying(NowPlayingContent(title: "Song", artist: "Band", isPlaying: true, elapsedAnchor: start)), startedAt: start)
    }

    private func model(_ activities: Activity...) -> IslandModel {
        var model = IslandModel()
        for activity in activities { _ = model.reduce(.upsert(activity, alert: false), now: start) }
        return model
    }

    @Test func aFloatingActivityIsNowhereInTheIsland() {
        var model = model(music(), timer("tea", startedAt: 5))
        _ = model.reduce(.float("tea"), now: start)
        #expect(model.presentation == .compact(primary: music(), secondary: nil))
        #expect(model.pages == [.activity("nowplaying"), .home])
        #expect(!model.canShowDuo)
        _ = model.reduce(.float("nowplaying"), now: start)
        #expect(model.presentation == .dormant)
        #expect(model.activities.count == 2)
    }

    @Test func itsNewsGoesToThePieceAndNotToThePeek() {
        var model = model(music())
        _ = model.reduce(.float("nowplaying"), now: start)
        let effects = model.reduce(.upsert(music(), alert: true), now: start)
        #expect(effects.contains(.alertPiece("nowplaying", nil)))
        #expect(model.peek == nil && model.presentation == .dormant)
    }

    @Test func aPagePulledOutClosesTheIsland() {
        var model = model(music(), timer("tea"))
        _ = model.reduce(.clicked, now: start)
        _ = model.reduce(.selectPage(.activity("tea")), now: start)
        let effects = model.reduce(.float("tea"), now: start)
        #expect(!model.isExpanded)
        #expect(effects.contains(.releaseKeyboardFocus))
    }

    @Test func backInTheIslandItIsWhatOpensNext() {
        var model = model(music(), timer("tea"))
        _ = model.reduce(.float("nowplaying"), now: start)
        _ = model.reduce(.dock("nowplaying"), now: start)
        _ = model.reduce(.clicked, now: start)
        #expect(model.expansion.page == .activity("nowplaying"))
    }

    @Test func musicKeepsItsPlaceOutsideAndATimerDoesNot() {
        var model = model(music(), timer("tea"))
        for id: ActivityID in ["nowplaying", "tea"] {
            _ = model.reduce(.float(id), now: start)
            _ = model.reduce(.end(id), now: start)
        }
        #expect(model.activities.loose == ["nowplaying"])
        _ = model.reduce(.upsert(music(), alert: true), now: start)
        #expect(model.presentation == .dormant)
    }

    @Test func whatPassesOrAsksStaysInTheIsland() {
        var question = Activity(id: "ask", source: "question", priority: .urgent, content: .generic(GenericContent(title: "Deploy?", symbol: "questionmark")), startedAt: start)
        #expect(question.canFloat)
        question.holdsPeek = true
        #expect(!question.canFloat)
        var model = model(question)
        _ = model.reduce(.float("ask"), now: start)
        #expect(model.activities.loose.isEmpty)
        #expect(!timer("tea", phase: .stopped(remaining: 4)).canFloat)
        #expect(timer("tea", phase: .finished).canFloat)
    }

    @Test func theHandPullsWhatItIsOn() {
        var model = model(music(), timer("tea"), timer("rice", startedAt: 5))
        #expect(model.presentation.bubble?.id != nil && model.presentation.leftBubble?.id != nil)
        #expect(model.pullable(from: .onBubble) == model.presentation.bubble?.id)
        #expect(model.pullable(from: .onLeftBubble) == model.presentation.leftBubble?.id)
        #expect(model.pullable(from: .outside) == nil)
        _ = model.reduce(.command(.expand), now: start)
        _ = model.reduce(.toggleDuo, now: start)
        guard case .duo(let first, let second)? = model.expansion.page else { Issue.record("no two pages"); return }
        #expect(model.pullable(from: .inside, isLeadingHalf: true) == first)
        #expect(model.pullable(from: .inside, isLeadingHalf: false) == second)
        _ = model.reduce(.selectPage(.home), now: start)
        #expect(model.pullable(from: .inside) == nil)
    }

    @Test func aPairThatLostOneToTheDeskIsNotRemembered() {
        var model = model(music(), timer("tea"))
        for event: IslandEvent in [.command(.expand), .toggleDuo] { _ = model.reduce(event, now: start) }
        guard case .duo? = model.expansion.page else { Issue.record("no pair"); return }
        _ = model.reduce(.float("tea"), now: start)
        _ = model.reduce(.command(.expand), now: start)
        #expect(model.expansion.page == .activity("nowplaying"))
    }

    @Test func theKeysForIt() {
        #expect(IslandKeyChord(code: 17, command: true).isFloat && !IslandKeyChord(code: 17).isFloat)
        #expect(IslandKeyChord(code: 17, shift: true, command: true).isDockAll && !IslandKeyChord(code: 17, shift: true, command: true).isFloat)
    }

    /// The page of a floating piece keeps the agent picked on it, though another waits, until something new is asked.
    @Test func theAgentPickedOnAPieceStaysInView() {
        let asker = AgentSessionKey(agent: .claude, id: "a"), worker = AgentSessionKey(agent: .codex, id: "b"), third = AgentSessionKey(agent: .claude, id: "c")
        func board(asking: [AgentSessionKey: String], steps: String = "") -> AgentBoard {
            AgentBoard(sessions: [asker, worker, third].map { key in
                var session = AgentSession(key: key, project: key.id + steps, startedAt: Date(timeIntervalSince1970: 0))
                if let ask = asking[key] { session.requests = [AgentRequest(id: key.id + ask, subject: .plan(ask))] }
                return session
            }, focus: asker)
        }
        let one = board(asking: [asker: "Go"])
        #expect(board(asking: [asker: "Go"], steps: "!").stillViewed(worker, since: one) == worker)
        #expect(board(asking: [asker: "Go", third: "Stop"]).stillViewed(worker, since: one) == third)
        #expect(board(asking: [asker: "Wait"]).stillViewed(worker, since: one) == nil)
        #expect(AgentBoard(sessions: [one.sessions[0]], focus: asker).stillViewed(worker, since: one) == nil)
    }

    /// Two wait, and the piece shows the one that is not in front: its buttons answer that one.
    @Test func thePieceAnswersTheAgentItShows() {
        let sessions = ["a", "b"].map { name in
            var session = AgentSession(key: AgentSessionKey(agent: .claude, id: name), project: name, startedAt: Date(timeIntervalSince1970: 0))
            session.requests = [AgentRequest(id: name, subject: .plan("Go"))]
            return session
        }
        var model = IslandModel()
        _ = model.reduce(.upsert(Activity(id: AgentLedger.activityID, source: AgentLedger.source, priority: .urgent,
                                          content: .agents(AgentBoard(sessions: sessions, focus: sessions[0].key)), startedAt: .now), alert: false), now: .now)
        func answer(_ name: String) -> ActionTarget? {
            let action = AgentAction.deny(name).id
            return ActivityActionRouting.resolve(model.shown(AgentLedger.activityID, offering: action), action: action)
        }
        #expect(answer("a") != nil && answer("b") == nil)
        _ = model.reduce(.float(AgentLedger.activityID), now: .now)
        #expect(answer("a") != nil && answer("b") != nil && answer("c") == nil)
    }
}
