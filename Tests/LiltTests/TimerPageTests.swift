import AppKit
import Testing
@testable import Lilt
import LiltCore

extension PointerTests {
    /// A timer's page as a person with a pointer uses it. Its buttons are in one row beside the ring,
    /// "Stop" at the right.
    @MainActor
    @Suite("Timer page")
    struct TimerPageTests {
        private static func stop(_ island: PointedIsland) -> CGPoint { island.body(fromRight: 16, fromTop: 28) }
        private static func undo(_ island: PointedIsland) -> CGPoint { island.body(fromRight: 74, fromTop: 28) }

        @Test func aStoppedTimerIsBroughtBackInPlaceAndASecondPressOfStopDoesNothing() async throws {
            let island = PointedIsland()
            defer { island.close() }
            let tea = try #require(island.timers.startTimer(duration: 300, label: "Tea"))
            await island.open()
            let before = try #require(island.timer(tea))
            #expect(island.controller.model.expansion.page == .activity(tea))

            for _ in 1...2 {
                await island.pointer.click(Self.stop(island))
                guard case .stopped? = island.timer(tea)?.phase else {
                    Issue.record("The timer is \(String(describing: island.timer(tea)?.phase)).")
                    return
                }
                #expect(island.controller.model.expansion.page == .activity(tea))
            }
            await island.pointer.settle(0.2)
            await island.pointer.click(Self.undo(island))
            #expect(island.timer(tea) == before)
            #expect(island.controller.model.expansion.page == .activity(tea))
        }

        /// How typing a name can end, and whether what was typed is kept.
        enum Ending: CaseIterable {
            case enter, escape, clickOnThePage, clickElsewhere, anotherPage, anotherAppTakesTheKeyboard

            var keeps: Bool { self != .escape }
            var closes: Bool { self == .clickElsewhere }

            @MainActor func happen(to island: PointedIsland) async {
                switch self {
                case .enter: island.pointer.press("\r", code: 36)
                case .escape: island.pointer.press("\u{1b}", code: 53)
                case .clickOnThePage: await island.pointer.click(island.body(fromRight: 150, fromTop: 65))
                case .clickElsewhere: island.controller.send(.clickedOutside)
                case .anotherPage: island.controller.send(.selectPage(.home))
                case .anotherAppTakesTheKeyboard: island.pointer.panel.resignKey()
                }
            }
        }

        @Test(arguments: Ending.allCases)
        func aTimerIsRenamedInPlace(ending: Ending) async throws {
            let island = PointedIsland()
            defer { island.close() }
            let id = try #require(island.timers.startTimer(duration: 300, label: "5 min"))
            await island.open()
            await island.pointer.settle(0.4)

            await island.pointer.click(island.body(fromRight: 262, fromTop: 47))
            await island.until { island.controller.model.isEditing && island.pointer.panel.firstResponder is NSText }
            #expect(island.controller.model.isEditing)
            // The whole name is selected, so typing replaces it; Command-A selects it again.
            await island.pointer.type("Eggs")
            island.pointer.press("a", code: 0, command: true)
            await island.pointer.type("Tea")
            #expect(island.timer(id)?.label == "5 min")

            await ending.happen(to: island)
            await island.until { !island.controller.model.isEditing && (!ending.keeps || island.timer(id)?.label != "5 min") }
            #expect(island.timer(id)?.label == (ending.keeps ? "Tea" : "5 min"))
            #expect(!island.controller.model.isEditing)
            #expect(island.controller.model.isExpanded == !ending.closes)
        }

        /// The one test that waits for the real time an offer lasts, for the shelf and the timers at once.
        @Test func undoGoesAwayByItself() async throws {
            let island = PointedIsland()
            defer { island.close() }
            island.shelf.add([URL(fileURLWithPath: "/tmp/lilt-no-such-file.txt")])
            let tea = try #require(island.timers.startTimer(duration: 300, label: "Tea"))
            let clock = ContinuousClock()
            let start = clock.now
            island.shelf.clear()
            island.timers.cancel(tea)
            var gone: [ActivityID: Duration] = [:]
            while gone.count < 2, clock.now - start < .seconds(20) {
                for id in [tea, IslandModel.shelfID] where gone[id] == nil && island.controller.model.activities[id] == nil {
                    gone[id] = clock.now - start
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(gone.count == 2)
            #expect(gone.values.allSatisfy { $0 > .seconds(5.9) }, "\(gone)")
            island.shelf.undo()
            island.timers.undo()
            #expect(island.controller.model.activities.isEmpty)
        }
    }
}

extension PointedIsland {
    fileprivate func timer(_ id: ActivityID) -> TimerContent? {
        if case .timer(let timer)? = controller.model.activities[id]?.content { timer } else { nil }
    }
}
