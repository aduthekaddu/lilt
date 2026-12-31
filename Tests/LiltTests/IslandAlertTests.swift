import Foundation
import Testing
import LiltCore
@testable import Lilt

@MainActor
struct IslandAlertTests {
    @Test(arguments: [(["Rice", "Pasta"], "Rice and Pasta are done"),
                      (["Rice", "Pasta", "Tea"], "Rice and 2 more timers are done")])
    func onePeekNamesTheTimersThatRang(names: [String], title: String) throws {
        let now = Date()
        var model = IslandModel()
        var ledger = TimerLedger()
        for name in names {
            _ = ledger.reduce(.start(duration: 10, label: name), now: now)
        }
        var haptics = 0
        for effect in ledger.reduce(.checkClock, now: now + 10) {
            if case .publish(let activity, let alert) = effect {
                let effects = model.reduce(.upsert(activity, alert: alert), now: now + 10)
                if effects.contains(.feedback(.voicedAlert)) { haptics += 1 }
            }
        }
        guard case .peek(let activity, _, _) = model.presentation else {
            Issue.record("No timer peek")
            return
        }
        #expect(PeekDetail.lines(for: activity).0 == title)
        #expect(model.activities.count == names.count)
        #expect(haptics == 1)
    }

    @Test func theHeaderGroupsNearbyFinishesAndReturnsToThePage() throws {
        var model = IslandModel()
        let now = Date()
        _ = model.reduce(.command(.expand), now: now)
        func ring(_ name: String, after seconds: TimeInterval) throws -> TimerToken {
            let timer = TimerContent(label: name, duration: 60, phase: .finished)
            let activity = Activity(id: ActivityID(name), source: "timer", priority: .urgent,
                                    content: .timer(timer), startedAt: now - 60)
            let effects = model.reduce(.upsert(activity, alert: true), now: now + seconds)
            return try #require(effects.compactMap { effect -> TimerToken? in
                if case .schedule(let token, _) = effect, token.slot == .header { return token }
                return nil
            }.first)
        }
        let first = try ring("Rice", after: 0)
        _ = try ring("Pasta", after: 0.1)
        #expect(try PeekDetail.lines(for: #require(model.headerAlert)).0 == "Rice and Pasta are done")
        let last = try ring("Tea", after: 2)
        _ = model.reduce(.timerFired(first), now: now + 3)
        #expect(try PeekDetail.lines(for: #require(model.headerAlert)).0 == "Tea is done")
        _ = model.reduce(.timerFired(last), now: now + 5)
        #expect(model.headerAlert == nil)
        #expect(model.expansion.page == .home)
    }

    @Test func aQuestionLeavesTheButtonsInPlaceAndShowsInTheHeader() async throws {
        let island = PointedIsland()
        defer { island.close() }
        _ = island.timers.startTimer(duration: 120, label: "Rice")
        await island.open()
        island.controller.send(.selectPage(.home))
        await island.pointer.settle(0.5)
        let before = island.controller.model.pages
        let frame = try #require(await island.pointer.spoken().first { $0.words == "Rice" }?.frame)
        let middle = island.pointer.panel.frame.midX
        let question = Activity(id: "ask", source: "question", priority: .urgent,
                                content: .generic(GenericContent(title: "Deploy?", symbol: "questionmark")), startedAt: Date(), holdsPeek: true)
        island.controller.send(.upsert(question, alert: true))
        await island.pointer.settle(0.5)
        let spoken = await island.pointer.spoken()
        #expect(island.controller.model.pages == before + [.activity("ask")])
        #expect(spoken.first { $0.words == "Rice" }?.frame == frame)
        #expect(spoken.contains { $0.words == "Deploy?" && $0.frame.midX < middle })
        #expect(island.controller.model.expansion.page == .home)
        island.controller.send(.command(.collapse))
        #expect(island.controller.model.peek == question.id)
        #expect(island.controller.model.pages.first == .activity(question.id))
    }
}
