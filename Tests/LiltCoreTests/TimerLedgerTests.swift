import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// Drives a ledger the way `TimerSource` does: keeps what is on the island, the wake-up that is
/// set and the list that is saved, and moves the clock.
private final class Harness {
    var ledger = TimerLedger()
    var now = t0
    var effects: [TimerEffect] = []
    private(set) var island: [ActivityID: Activity] = [:]
    private(set) var wakeUp: Date?
    private(set) var saved: [SavedTimer]
    /// The latest offer to undo, and when its time is up.
    private(set) var offer: (number: Int, until: Date)?

    init(saved: [SavedTimer] = [], at now: Date = t0) {
        self.saved = saved
        self.now = now
        send(.launch(saved: saved))
    }

    @discardableResult
    func send(_ event: TimerEvent) -> [TimerEffect] {
        effects = ledger.reduce(event, now: now)
        for effect in effects {
            switch effect {
            case .publish(let activity, _): island[activity.id] = activity
            case .end(let id): island[id] = nil
            case .wake(let date): wakeUp = date
            case .save(let timers): saved = timers
            case .expireUndo(let number, let delay): offer = (number, now.addingTimeInterval(delay))
            case .chime: break
            }
        }
        return effects
    }

    func start(_ duration: TimeInterval, _ label: String = "Tea") -> ActivityID {
        let id = ledger.nextID!
        send(.start(duration: duration, label: label))
        return id
    }

    /// Lets time pass, running each wake-up and the end of an offer at its moment.
    func wait(_ seconds: TimeInterval) {
        let end = now.addingTimeInterval(seconds)
        while let due = [wakeUp, offer?.until].compactMap({ $0 }).min(), due <= end {
            now = max(now, due)
            if let number = offer?.number, offer?.until == due {
                offer = nil
                send(.undoExpired(number: number))
            } else {
                wakeUp = nil
                send(.checkClock)
            }
        }
        now = end
    }

    /// Lilt is killed now and opened `seconds` later.
    func relaunched(after seconds: TimeInterval = 0) -> Harness {
        Harness(saved: saved, at: now.addingTimeInterval(seconds))
    }

    func timer(_ id: ActivityID) -> TimerContent? {
        if case .timer(let timer)? = island[id]?.content { timer } else { nil }
    }

    var timers: [TimerContent] {
        ActivityStore(Array(island.values)).ranked.compactMap { timer($0.id) }
    }

    /// The names on the island, in the order the timers were made.
    var names: [String] {
        island.values.filter { $0.expiresAt.map { $0 > now } ?? true }
            .sorted { Int($0.id.rawValue.dropFirst(6))! < Int($1.id.rawValue.dropFirst(6))! }
            .compactMap { timer($0.id)?.label }
    }

    /// The labels of the timers the last event made peek.
    var peeked: [String] {
        effects.compactMap {
            if case .publish(let activity, alert: true) = $0, case .timer(let timer) = activity.content { timer.label } else { nil }
        }
    }

    var chimes: Int { effects.filter { $0 == .chime }.count }
}

@Suite("Timer ledger")
struct TimerLedgerTests {
    @Test func aNewTimerPeeksAndWakesOnceAtItsEnd() {
        let lilt = Harness()
        let tea = lilt.start(300)
        #expect(lilt.peeked == ["Tea"])
        #expect(lilt.wakeUp == t0.addingTimeInterval(300))
        #expect(lilt.timer(tea)?.remaining(at: t0) == 300)
        #expect(lilt.island[tea]?.priority == .active)
    }

    @Test func aTimerFinishesOnceWithOneChime() {
        let lilt = Harness()
        let tea = lilt.start(300)
        lilt.wait(300)
        #expect(lilt.peeked == ["Tea"])
        #expect(lilt.chimes == 1)
        #expect(lilt.timer(tea)?.isFinished == true)
        #expect(lilt.island[tea]?.priority == .urgent)
        #expect(lilt.island[tea]?.expiresAt == t0.addingTimeInterval(345))
        #expect(lilt.wakeUp == nil)
        #expect(lilt.saved.isEmpty)

        #expect(lilt.send(.checkClock).isEmpty)
        #expect(lilt.send(.toggle(tea)).isEmpty)
        #expect(lilt.send(.extend(tea, by: 60)).isEmpty)
    }

    @Test func timersThatFinishTogetherShareOneChime() {
        let lilt = Harness()
        _ = lilt.start(300, "Tea")
        _ = lilt.start(300, "Eggs")
        lilt.wait(300)
        #expect(lilt.peeked == ["Tea", "Eggs"])
        #expect(lilt.chimes == 1)
    }

    @Test func theOneWakeUpIsForTheNextTimerToEnd() {
        let lilt = Harness()
        _ = lilt.start(600, "Long")
        let short = lilt.start(60, "Short")
        #expect(lilt.wakeUp == t0.addingTimeInterval(60))
        lilt.send(.cancel(short))
        #expect(lilt.wakeUp == t0.addingTimeInterval(600))
    }

    @Test func aPausedTimerKeepsWhatIsLeft() {
        let lilt = Harness()
        let tea = lilt.start(300)
        lilt.wait(100)
        lilt.send(.toggle(tea))
        #expect(lilt.peeked.isEmpty)
        #expect(lilt.wakeUp == nil)
        lilt.wait(1000)
        #expect(lilt.timer(tea)?.phase == .paused(remaining: 200))
        lilt.send(.toggle(tea))
        #expect(lilt.timer(tea)?.phase == .running(endsAt: lilt.now.addingTimeInterval(200)))
        #expect(lilt.wakeUp == lilt.now.addingTimeInterval(200))
        #expect(lilt.peeked.isEmpty)
    }

    /// The wake-up is queued but has not run. Pausing then would keep a timer with nothing left.
    @Test func pausingAtTheEndFinishes() {
        let lilt = Harness()
        let tea = lilt.start(300)
        lilt.now = t0.addingTimeInterval(300)
        lilt.send(.toggle(tea))
        #expect(lilt.timer(tea)?.isFinished == true)
        #expect(lilt.chimes == 1)
    }

    @Test func extendingAddsTimeRunningOrPaused() {
        let lilt = Harness()
        let tea = lilt.start(300)
        lilt.send(.extend(tea, by: 60))
        #expect(lilt.timer(tea)?.duration == 360)
        #expect(lilt.wakeUp == t0.addingTimeInterval(360))
        lilt.send(.toggle(tea))
        lilt.send(.extend(tea, by: 60))
        #expect(lilt.timer(tea)?.phase == .paused(remaining: 420))
        #expect(lilt.timer(tea)?.duration == 420)
    }

    /// The user presses +1 at 0:00, a moment before the wake-up runs.
    @Test func extendingAtTheEndKeepsTheTimerGoing() {
        let lilt = Harness()
        let tea = lilt.start(300)
        lilt.now = t0.addingTimeInterval(300)
        lilt.send(.extend(tea, by: 60))
        #expect(lilt.timer(tea)?.isFinished == false)
        #expect(lilt.wakeUp == t0.addingTimeInterval(360))
        #expect(lilt.chimes == 0)
    }

    // MARK: - Stopping and undo

    @Test func aStoppedTimerIsNotSavedAndLeavesWhenItCanNoLongerBeUndone() {
        let lilt = Harness()
        let tea = lilt.start(300)
        lilt.wait(100)
        lilt.send(.cancel(tea))
        #expect(lilt.timer(tea)?.phase == .stopped(remaining: 200))
        #expect(lilt.island[tea]?.showsWhenClosed == false)
        #expect(lilt.wakeUp == nil)
        #expect(lilt.relaunched().island.isEmpty)
        lilt.wait(5.9)
        #expect(lilt.island[tea] != nil)
        lilt.wait(0.2)
        #expect(lilt.island.isEmpty)
        #expect(lilt.send(.undo).isEmpty)
    }

    @Test(arguments: [false, true])
    func undoPutsATimerBackAsItWas(paused: Bool) {
        let lilt = Harness()
        _ = lilt.start(600, "Roast")
        let tea = lilt.start(300, "Tea")
        _ = lilt.start(900, "Bread")
        lilt.wait(100)
        if paused { lilt.send(.toggle(tea)) }
        let before = (island: lilt.island, saved: lilt.saved, wakeUp: lilt.wakeUp)
        lilt.send(.cancel(tea))
        lilt.wait(4)
        lilt.send(.undo)
        #expect(lilt.island == before.island)
        #expect(lilt.saved == before.saved)
        #expect(lilt.wakeUp == before.wakeUp)
        #expect(lilt.peeked.isEmpty)
        // The offer is spent: its time running out ends nothing.
        lilt.wait(10)
        #expect(lilt.island == before.island)
    }

    /// It would have rung by now, so it does, a few seconds late.
    @Test func aTimerThatWouldHaveEndedFinishesOnUndo() {
        let lilt = Harness()
        let tea = lilt.start(300)
        lilt.wait(298)
        lilt.send(.cancel(tea))
        lilt.wait(4)
        #expect(lilt.chimes == 0)
        lilt.send(.undo)
        #expect(lilt.timer(tea)?.isFinished == true)
        #expect(lilt.peeked == ["Tea"])
        #expect(lilt.chimes == 1)
        #expect(lilt.island[tea]?.expiresAt == lilt.now.addingTimeInterval(TimerLedger.finishedLinger))
        #expect(lilt.saved.isEmpty)
    }

    /// The second half of a double-click on Stop.
    @Test func stoppingAStoppedTimerAgainChangesNothing() {
        let lilt = Harness()
        let tea = lilt.start(300)
        lilt.send(.cancel(tea))
        #expect(lilt.send(.cancel(tea)).isEmpty)
        #expect(lilt.send(.toggle(tea)).isEmpty)
        #expect(lilt.send(.extend(tea, by: 60)).isEmpty)
        lilt.send(.undo)
        #expect(lilt.timer(tea)?.phase == .running(endsAt: t0.addingTimeInterval(300)))
    }

    @Test func onlyTheTimerStoppedLastCanBeBroughtBack() {
        let lilt = Harness()
        let tea = lilt.start(300, "Tea")
        let eggs = lilt.start(300, "Eggs")
        lilt.send(.cancel(tea))
        lilt.wait(3)
        lilt.send(.cancel(eggs))
        #expect(lilt.names == ["Eggs"])
        // The first offer's time is up; the second has its own.
        lilt.send(.undoExpired(number: 1))
        lilt.send(.undo)
        #expect(lilt.names == ["Eggs"])
        #expect(lilt.saved.map(\.label) == ["Eggs"])
    }

    @Test func aDismissedFinishedTimerIsNotOfferedBack() {
        let lilt = Harness()
        let tea = lilt.start(300)
        lilt.wait(300)
        #expect(lilt.send(.cancel(tea)) == [.end(tea)])
        #expect(lilt.send(.undo).isEmpty)
    }

    /// Undo never makes a ninth: the new timer takes the place.
    @Test func aNewTimerInTheLastPlaceEndsTheOffer() {
        let lilt = Harness()
        let all = (1...TimerLedger.maximumTimers).map { _ in lilt.start(300) }
        lilt.send(.cancel(all[0]))
        _ = lilt.start(600, "New")
        #expect(lilt.island[all[0]] == nil)
        #expect(lilt.send(.undo).isEmpty)
        #expect(lilt.saved.count == TimerLedger.maximumTimers)
    }

    @Test func aStoppedTimerKeepsItsNameWhileItCanBeBroughtBack() {
        let lilt = Harness()
        lilt.send(.cancel(lilt.start(300, "5 min")))
        _ = lilt.start(300, "5 min")
        lilt.send(.undo)
        #expect(lilt.names == ["5 min", "5 min 2"])
        #expect(lilt.saved.map(\.label) == ["5 min", "5 min 2"])
    }

    @Test func aWakeUpThatComesEarlyIsSetAgain() {
        let lilt = Harness()
        let tea = lilt.start(300)
        lilt.now = t0.addingTimeInterval(299.9)
        #expect(lilt.send(.checkClock) == [.wake(at: t0.addingTimeInterval(300))])
        #expect(lilt.timer(tea)?.isFinished == false)
    }

    @Test func eightTimersRunAtOnceAndAFinishedOneMakesRoom() {
        let lilt = Harness()
        _ = lilt.start(60)
        for _ in 2...TimerLedger.maximumTimers { _ = lilt.start(600) }
        #expect(lilt.ledger.nextID == nil)
        #expect(lilt.send(.start(duration: 5, label: "One too many")).isEmpty)
        lilt.wait(60)
        #expect(lilt.ledger.nextID != nil)
    }

    // MARK: - Names

    @Test func timersWithTheSameNameAreNumbered() {
        let lilt = Harness()
        _ = lilt.start(300, "5 min")
        let second = lilt.start(300, "5 min")
        _ = lilt.start(300, "5 min")
        #expect(lilt.names == ["5 min", "5 min 2", "5 min 3"])
        // A name stays with its timer, and the next timer takes the first free one.
        lilt.send(.toggle(second))
        lilt.wait(300)
        #expect(lilt.peeked == ["5 min", "5 min 3"])
        #expect(lilt.names == ["5 min", "5 min 2", "5 min 3"])
        lilt.wait(TimerLedger.finishedLinger)
        _ = lilt.start(300, "5 min")
        #expect(lilt.names == ["5 min 2", "5 min"])
    }

    /// It stays on the island for a while after it finished, so its name is taken until then.
    @Test func aFinishedTimerKeepsItsNameUntilItLeavesTheIsland() {
        let lilt = Harness()
        let first = lilt.start(300, "5 min")
        lilt.wait(300)
        _ = lilt.start(300, "5 min")
        #expect(lilt.names == ["5 min", "5 min 2"])
        lilt.send(.cancel(first))
        #expect(lilt.names == ["5 min 2"])
        _ = lilt.start(300, "5 min")
        #expect(lilt.names == ["5 min 2", "5 min"])
    }

    @Test func savedTimersWithTheSameNameAreNumberedAtLaunch() {
        let saved = (1...2).map { SavedTimer(label: "Tea", duration: 300, startedAt: t0, clock: .paused(remaining: Double($0))) }
        let lilt = Harness(saved: saved)
        #expect(lilt.names == ["Tea", "Tea 2"])
        #expect(lilt.saved.map(\.label) == ["Tea", "Tea 2"])
        #expect(lilt.relaunched().names == ["Tea", "Tea 2"])
    }

    @Test func aTimerCanBeRenamed() {
        let lilt = Harness()
        let id = lilt.start(300, "5 min")
        _ = lilt.start(300, "Tea")
        lilt.send(.rename(id, "  Soft\nboiled   eggs "))
        #expect(lilt.names == ["Soft boiled eggs", "Tea"])
        #expect(lilt.relaunched().names == ["Soft boiled eggs", "Tea"])
        #expect(lilt.wakeUp == t0.addingTimeInterval(300))
        // The number it already has is its own.
        for _ in 1...2 {
            lilt.send(.rename(id, "Tea"))
            #expect(lilt.names == ["Tea 2", "Tea"])
        }
        lilt.send(.rename(id, String(repeating: "a", count: 200)))
        #expect(lilt.names == [String(repeating: "a", count: TimerLedger.maximumNameLength), "Tea"])
    }

    /// It can end while its name is being typed.
    @Test func aFinishedTimerCanBeRenamed() {
        let lilt = Harness()
        let id = lilt.start(300, "5 min")
        lilt.wait(300)
        let leaves = lilt.island[id]?.expiresAt
        lilt.wait(5)
        #expect(!lilt.send(.rename(id, "Eggs")).contains(.chime))
        #expect(lilt.names == ["Eggs"])
        #expect(lilt.timer(id)?.isFinished == true)
        #expect(lilt.island[id]?.expiresAt == leaves)
        #expect(lilt.saved.isEmpty)
        _ = lilt.start(300, "Eggs")
        #expect(lilt.names == ["Eggs", "Eggs 2"])
    }

    @Test func undoBringsBackAStoppedTimerWithTheNameItWasGivenMeanwhile() {
        let lilt = Harness()
        let id = lilt.start(300, "5 min")
        lilt.send(.cancel(id))
        lilt.send(.rename(id, "Eggs"))
        #expect(lilt.names == ["Eggs"])
        #expect(lilt.timer(id)?.isStopped == true)
        lilt.send(.undo)
        #expect(lilt.names == ["Eggs"])
        #expect(lilt.saved.map(\.label) == ["Eggs"])
    }

    @Test func anEmptyNameOrTheSameOneChangesNothing() {
        let lilt = Harness()
        let id = lilt.start(300, "Tea")
        #expect(lilt.send(.rename(id, " \n ")).isEmpty)
        #expect(lilt.send(.rename(id, "Tea")).isEmpty)
        #expect(lilt.names == ["Tea"])
    }

    // MARK: - Across launches

    @Test func runningAndPausedTimersComeBackWithoutAPeek() {
        let lilt = Harness()
        _ = lilt.start(1500, "Focus")
        lilt.wait(100)
        let tea = lilt.start(300, "Tea")
        lilt.wait(100)
        lilt.send(.toggle(tea))

        let next = lilt.relaunched(after: 500)
        #expect(next.peeked.isEmpty)
        #expect(next.chimes == 0)
        #expect(next.timers.map(\.label) == ["Tea", "Focus"])
        #expect(next.timers.map { $0.remaining(at: next.now) } == [200, 800])
        #expect(next.wakeUp == t0.addingTimeInterval(1500))
        next.wait(800)
        #expect(next.peeked == ["Focus"])
    }

    @Test func timersThatEndedWhileClosedAreAnnouncedOnce() {
        let lilt = Harness()
        _ = lilt.start(300, "Tea")
        _ = lilt.start(360, "Eggs")
        _ = lilt.start(7200, "Roast")

        let next = lilt.relaunched(after: 3600)
        #expect(next.peeked == ["Tea", "Eggs"])
        #expect(next.chimes == 1)
        #expect(next.timers.map(\.isFinished) == [true, true, false])
        #expect(next.saved.map(\.label) == ["Roast"])
        #expect(next.relaunched().timers.map(\.label) == ["Roast"])
    }

    @Test(arguments: [(TimeInterval(86_400), true), (86_401, false)])
    func aTimerThatEndedMoreThanADayAgoIsDropped(ago: TimeInterval, announced: Bool) {
        let lilt = Harness()
        _ = lilt.start(300)
        let next = lilt.relaunched(after: 300 + ago)
        #expect(next.peeked == (announced ? ["Tea"] : []))
        #expect(next.chimes == (announced ? 1 : 0))
        #expect(next.saved.isEmpty)
    }

    @Test func aRestoredTimerAndANewOneHaveTheirOwnIDs() {
        let lilt = Harness()
        _ = lilt.start(300, "Tea")
        _ = lilt.start(400, "Eggs")
        let next = lilt.relaunched()
        _ = next.start(500, "Roast")
        #expect(next.timers.map(\.label).sorted() == ["Eggs", "Roast", "Tea"])
    }

    // MARK: - The clock set back

    @Test func aClockSetBackNeverMakesATimerLongerThanItsDuration() {
        let lilt = Harness()
        let tea = lilt.start(300)
        lilt.wait(100)
        lilt.now = lilt.now.addingTimeInterval(-3600)
        lilt.send(.checkClock)
        #expect(lilt.timer(tea)?.remaining(at: lilt.now) == 300)
        #expect(lilt.peeked.isEmpty)
        lilt.wait(300)
        #expect(lilt.peeked == ["Tea"])
    }

    @Test func aClockSetBackBetweenLaunchesNeverMakesATimerLongerThanItsDuration() {
        let lilt = Harness()
        _ = lilt.start(300)
        let next = lilt.relaunched(after: -86_400)
        #expect(next.timers.map { $0.remaining(at: next.now) } == [300])
        #expect(next.wakeUp == next.now.addingTimeInterval(300))
    }

    // MARK: - Every change is saved

    /// Killed after any event, the next launch shows what the last one showed.
    @Test(arguments: 1...20 as ClosedRange<UInt64>)
    func aCrashAfterAnyEventLosesNothing(seed: UInt64) {
        var random = SplitMix64(seed: seed)
        let lilt = Harness()
        var started: [ActivityID] = []
        for _ in 0..<200 {
            lilt.wait(TimeInterval(Int.random(in: Bool.random(using: &random) ? 0...5 : 0...90, using: &random)))
            let id = started.randomElement(using: &random) ?? "timer.none"
            switch Int.random(in: 0..<9, using: &random) {
            case 0, 1: if lilt.ledger.nextID != nil { started.append(lilt.start(TimeInterval(Int.random(in: 1...600, using: &random)))) }
            case 2: lilt.send(.toggle(id))
            case 3: lilt.send(.extend(id, by: 60))
            case 4, 5: lilt.send(.cancel(id))
            case 6: lilt.send(.undo)
            case 7: lilt.send(.rename(id, ["Tea", "Eggs"].randomElement(using: &random)!))
            default: lilt.send(.checkClock)
            }
            let unfinished = lilt.timers.filter { !$0.isStopped && !$0.isFinished }
            let next = lilt.relaunched()
            #expect(Self.shown(next.timers, at: lilt.now) == Self.shown(unfinished, at: lilt.now))
            #expect(next.wakeUp == lilt.wakeUp)
        }
    }

    /// What a person can tell apart. Timers started in the same moment have no order between them.
    private static func shown(_ timers: [TimerContent], at now: Date) -> [String] {
        timers.map { "\($0.label) \($0.remaining(at: now)) of \($0.duration) \($0.beat == nil ? "paused" : "running")" }.sorted()
    }
}

@Suite("Saved timers")
struct SavedTimerTests {
    @Test(arguments: [SavedTimer.Clock.running(endsAt: t0.addingTimeInterval(250.125)), .paused(remaining: 12.5)])
    func aTimerSurvivesUserDefaults(clock: SavedTimer.Clock) throws {
        let timer = SavedTimer(label: "Tea ☕️", duration: 300, startedAt: t0, clock: clock)
        let data = try PropertyListSerialization.data(fromPropertyList: timer.propertyList, format: .binary, options: 0)
        #expect(SavedTimer(propertyList: try PropertyListSerialization.propertyList(from: data, format: nil)) == timer)
    }

    private let good: [String: Any] = ["label": "Tea", "duration": 300.0, "startedAt": t0, "endsAt": t0]

    @Test func anEntryIsReadWithExtraKeysFromALaterVersion() {
        #expect(SavedTimer(propertyList: good.merging(["repeats": true]) { $1 }) != nil)
    }

    @Test func damagedEntriesAreRefused() {
        let damage: [(String, [String: Any?])] = [
            ("no label", ["label": nil]),
            ("no duration", ["duration": nil]),
            ("text for a duration", ["duration": "300"]),
            ("no time at all", ["duration": 0.0]),
            ("a negative duration", ["duration": -5.0]),
            ("not a number", ["duration": Double.nan]),
            ("an endless duration", ["duration": Double.infinity]),
            ("a duration no text can show", ["duration": 1e300]),
            ("no start", ["startedAt": nil]),
            ("neither running nor paused", ["endsAt": nil]),
            ("both running and paused", ["remaining": 10.0]),
            ("an end that is no date", ["endsAt": Date(timeIntervalSinceReferenceDate: .nan)]),
            ("paused with nothing left", ["endsAt": nil, "remaining": 0.0]),
            ("paused with no number left", ["endsAt": nil, "remaining": Double.nan]),
        ]
        for (name, changes) in damage {
            var entry = good
            for (key, value) in changes { entry[key] = value }
            #expect(SavedTimer(propertyList: entry) == nil, Comment(rawValue: name))
        }
        #expect(SavedTimer(propertyList: "Tea") == nil)
        #expect(SavedTimer(propertyList: good) != nil)
    }

    @Test func aPausedTimerNeverHasMoreLeftThanItsDuration() {
        let entry: [String: Any] = ["label": "Tea", "duration": 300.0, "startedAt": t0, "remaining": 1e300]
        #expect(SavedTimer(propertyList: entry)?.clock == .paused(remaining: 300))
    }
}
