import Foundation
import Testing
@testable import Lilt
import LiltCore

/// The same preferences across several launches of Lilt. Each launch has its own island and source.
@MainActor
private final class Launches {
    let defaults: UserDefaults = MemoryDefaults()

    func launch() -> (timers: TimerSource, controller: IslandController) {
        let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                          behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        let timers = TimerSource(defaults: defaults)
        timers.playsSound = false
        timers.start(ActivityHost(controller: controller))
        return (timers, controller)
    }
}

extension IslandController {
    fileprivate var timers: [TimerContent] {
        model.activities.ranked.compactMap { if case .timer(let timer) = $0.content { timer } else { nil } }
    }
}

@MainActor
@Suite("Timers across launches")
struct TimerSourceTests {
    @Test func timersComeBackQuietlyAfterAQuit() throws {
        let launches = Launches()
        let first = launches.launch()
        first.timers.startTimer(duration: 1500, label: "Focus")
        let tea = try #require(first.timers.startTimer(duration: 300, label: "Tea"))
        first.timers.toggle(tea)
        let before = first.controller.timers
        first.timers.stop()
        #expect(first.controller.timers.isEmpty)

        let second = launches.launch()
        #expect(second.controller.timers.map(\.label) == ["Tea", "Focus"])
        #expect(second.controller.timers.map(\.phase) == before.map(\.phase))
        #expect(second.controller.model.peek == nil)
    }

    /// The focus soundscape hears when a Focus block runs: not during a pause, and no longer once timers are off.
    @Test func theSoundscapeIsToldWhenAFocusBlockRuns() throws {
        let launches = Launches()
        let first = launches.launch()
        var heard: [Bool] = []
        first.timers.onFocusing = { heard.append($0) }
        first.timers.startTimer(duration: 300, label: "Tea")
        #expect(heard.isEmpty)
        let block = try #require(first.timers.startFocus())
        first.timers.toggle(block)
        first.timers.toggle(block)
        #expect(heard == [true, false, true])
        first.timers.cancel(block)
        #expect(heard == [true, false, true, false])
        first.timers.startFocus()
        first.timers.stop()
        #expect(heard == [true, false, true, false, true, false])
    }

    @Test func aCrashLosesNothing() throws {
        let launches = Launches()
        // No `stop`: a process that is killed never gets to it.
        let first = launches.launch()
        let focus = try #require(first.timers.startTimer(duration: 1500, label: "Focus"))
        first.timers.extend(focus, by: 60)
        let tea = try #require(first.timers.startTimer(duration: 300, label: "Tea"))
        first.timers.cancel(tea)

        let second = launches.launch()
        #expect(second.controller.timers.map(\.label) == ["Focus"])
        #expect(second.controller.timers.first?.duration == 1560)
    }

    @Test func aRestoredTimerNeverTakesTheIDOfANewOne() throws {
        let launches = Launches()
        launches.launch().timers.startTimer(duration: 1500, label: "Focus")

        let second = launches.launch()
        second.timers.startTimer(duration: 300, label: "Tea")
        #expect(second.controller.timers.map(\.label) == ["Tea", "Focus"])
    }

    @Test func aTimerThatEndedWhileLiltWasClosedIsAnnouncedOnce() async throws {
        let launches = Launches()
        let first = launches.launch()
        first.timers.startTimer(duration: 0.2, label: "Tea")
        first.timers.stop()
        try await Task.sleep(for: .seconds(0.4))

        let second = launches.launch()
        #expect(second.controller.timers.map(\.isFinished) == [true])
        #expect(second.controller.model.peek == second.controller.model.activities.primary?.id)

        #expect(launches.launch().controller.timers.isEmpty)
    }

    @Test func aRestoredTimerFinishes() async throws {
        let launches = Launches()
        launches.launch().timers.startTimer(duration: 0.6, label: "Tea")

        let second = launches.launch()
        #expect(second.controller.timers.map(\.isFinished) == [false])
        await until { second.controller.timers.first?.isFinished != false }
        #expect(second.controller.timers.map(\.isFinished) == [true])
        #expect(second.controller.model.peek != nil)
    }

    @Test func damagedEntriesDoNotCostTheGoodOnes() throws {
        let launches = Launches()
        launches.launch().timers.startTimer(duration: 1500, label: "Focus")
        let good = launches.defaults.array(forKey: "timers") ?? []
        launches.defaults.set(["Tea", ["label": "Soup"], 7] + good + [["label": "Eggs", "duration": "long"]], forKey: "timers")
        #expect(launches.launch().controller.timers.map(\.label) == ["Focus"])

        launches.defaults.set("not a list", forKey: "timers")
        #expect(launches.launch().controller.timers.isEmpty)
    }
}
