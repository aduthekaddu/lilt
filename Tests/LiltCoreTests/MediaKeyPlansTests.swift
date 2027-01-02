import Foundation
import Testing
@testable import LiltCore

/// For these tests: every read of a press, and every setter, happens at one moment. The model
/// tests (`MediaKeyModelTests`) and the timing tests below give each its own time.
extension PendingIntent {
    /// The setters a press calls are the values it changes.
    mutating func wrote(device: UInt32, elements: [UInt32], from basis: [Double], to targets: [Double],
                        mutedFrom: Bool?, mutedTo: Bool?, now: TimeInterval) {
        var writes = zip(elements, zip(basis, targets)).compactMap { element, pair in
            abs(pair.0 - pair.1) > 1e-9 ? LevelWrite(.volume(element: element), to: pair.1) : nil
        }
        if let mutedTo, mutedTo != mutedFrom { writes.append(LevelWrite(.mute, to: mutedTo ? 1 : 0)) }
        wrote(device: device, elements: elements, basis: basis, mutedBasis: mutedFrom, writes: writes, now: now)
    }

    mutating func wrote(device: UInt32, elements: [UInt32], basis: [Double], mutedBasis: Bool?, writes: [LevelWrite],
                        now: TimeInterval) {
        wrote(device: device, elements: elements, basis: basis, readTimes: basis.map { _ in now }, mutedBasis: mutedBasis,
              writes: writes, setterTimes: writes.map { _ in now })
    }

    mutating func basis(device: UInt32, elements: [UInt32], levels: [Double], mute: MuteReading,
                        now: TimeInterval) -> (levels: [Double], mute: MuteReading) {
        let basis = basis(device: device, elements: elements, levels: levels, readTimes: levels.map { _ in now }, mute: mute, muteReadTime: now)
        return (basis.levels.compactMap(\.self), basis.mute)
    }
}

extension LevelKeyPlanner {
    mutating func volume(_ key: MediaKey, device: UInt32, elements: [UInt32], levels: [Double?], mute: MuteReading,
                         muteSettable: Bool, steps: Int, now: TimeInterval) -> Press? {
        volume(key, device: device, elements: elements, levels: levels, readTimes: elements.map { _ in now }, mute: mute,
               muteReadTime: now, muteSettable: muteSettable, steps: steps)
    }

    mutating func applied(_ press: Press, at time: TimeInterval) {
        applied(press, setterTimes: press.plan.writes.map { _ in time })
    }
}

@Suite("Media key plans")
struct MediaKeyPlansTests {
    // MARK: Write outcomes

    @Test func everyWriteAcceptedIsApplied() {
        var written: [LevelWrite.Control: Double] = [:]
        let writes = [LevelWrite(.volume(element: 1), to: 0.3125), LevelWrite(.volume(element: 2), to: 0.8125)]
        #expect(WriteOutcome.perform(writes) { control, value in written[control] = value; return true } == .applied)
        #expect(written == [.volume(element: 1): 0.3125, .volume(element: 2): 0.8125])
        // A stretch at the limit writes nothing and is applied.
        #expect(WriteOutcome.perform([]) { _, _ in Issue.record("no write expected"); return false } == .applied)
    }

    @Test func aSetterErrorOnTheFirstWriteIsUncertain() {
        // A setter that reports an error may still have changed the device: never unchanged.
        var calls = 0
        let writes = [LevelWrite(.brightness, to: 0.5), LevelWrite(.brightness, to: 0.6)]
        #expect(WriteOutcome.perform(writes) { _, _ in calls += 1; return false } == .uncertain)
        #expect(calls == 1)
    }

    @Test func aRefusalAfterAnAcceptedWriteIsUncertain() {
        var log: [String] = []
        let writes = [LevelWrite(.volume(element: 1), to: 0.3125), LevelWrite(.volume(element: 2), to: 0.8125),
                      LevelWrite(.volume(element: 3), to: 0.5)]
        let outcome = WriteOutcome.perform(writes) { control, value in
            log.append("\(control) \(value)")
            return control != .volume(element: 2)
        }
        #expect(outcome == .uncertain)
        // Nothing is written back: no undo, and nothing after the refusal.
        #expect(log == ["volume(element: 1) 0.3125", "volume(element: 2) 0.8125"])
    }

    @Test func aMutedStepRefusedAfterTheUnmuteIsUncertain() {
        let master = [ChannelReading(element: 0, level: 0.5)]
        let plan = KeyPlan.volume(.soundUp, readings: master, mute: .known(true), muteSettable: true, steps: 16)
        #expect(plan?.writes == [LevelWrite(.mute, to: 0), LevelWrite(.volume(element: 0), to: 0.5625)])
        let outcome = WriteOutcome.perform(plan?.writes ?? []) { control, _ in control == .mute }
        #expect(outcome == .uncertain)
        // The unmute itself reported an error: still uncertain, since it may have landed.
        #expect(WriteOutcome.perform(plan?.writes ?? []) { _, _ in false } == .uncertain)
    }

    // MARK: Plans

    @Test func muteNeedsOnlyAMute() {
        let plan = KeyPlan.volume(.mute, readings: [], mute: .known(false), muteSettable: true, steps: 16)
        #expect(plan == KeyPlan(writes: [LevelWrite(.mute, to: 1)], levels: [], isMuted: true))
        #expect(KeyPlan.volume(.mute, readings: [], mute: .unreadable, muteSettable: true, steps: 16) == nil)
        #expect(KeyPlan.volume(.mute, readings: [], mute: .known(true), muteSettable: false, steps: 16) == nil)
    }

    @Test func anUnreadableMuteIsNeverGuessed() {
        let master = [ChannelReading(element: 0, level: 0.5)]
        for key in [MediaKey.soundUp, .soundDown, .mute] {
            #expect(KeyPlan.volume(key, readings: master, mute: .unreadable, muteSettable: true, steps: 16) == nil)
        }
        // An output with no mute at all steps as unmuted.
        #expect(KeyPlan.volume(.soundUp, readings: master, mute: .unsupported, muteSettable: false, steps: 16)
            == KeyPlan(writes: [LevelWrite(.volume(element: 0), to: 0.5625)], levels: [0.5625]))
        #expect(KeyPlan.volume(.mute, readings: master, mute: .unsupported, muteSettable: false, steps: 16) == nil)
    }

    @Test func steppingMutedUnmutesInTheSamePlan() {
        let master = [ChannelReading(element: 0, level: 0.5)]
        let plan = KeyPlan.volume(.soundUp, readings: master, mute: .known(true), muteSettable: true, steps: 16)
        #expect(plan == KeyPlan(writes: [LevelWrite(.mute, to: 0), LevelWrite(.volume(element: 0), to: 0.5625)],
                                levels: [0.5625], isMuted: false))
    }

    @Test func channelPlansKeepBalance() {
        let stereo = [ChannelReading(element: 1, level: 0.25), ChannelReading(element: 2, level: 0.75)]
        let plan = KeyPlan.volume(.soundUp, readings: stereo, mute: .known(false), muteSettable: true, steps: 16)
        #expect(plan?.writes == [LevelWrite(.volume(element: 1), to: 0.3125), LevelWrite(.volume(element: 2), to: 0.8125)])
        #expect(plan?.levels == [0.3125, 0.8125])
        #expect(plan?.level == 0.8125)
    }

    @Test func unusablePlansGoToTheSystem() {
        #expect(KeyPlan.volume(.soundUp, readings: [], mute: .known(false), muteSettable: true, steps: 16) == nil)
        // Muted at the limit with a mute Lilt cannot clear: nothing to do, no stretch.
        let full = [ChannelReading(element: 0, level: 1)]
        #expect(KeyPlan.volume(.soundUp, readings: full, mute: .known(true), muteSettable: false, steps: 16) == nil)
        #expect(KeyPlan.brightness(.brightnessUp, level: nil, steps: 16) == nil)
        #expect(KeyPlan.brightness(.soundUp, level: 0.5, steps: 16) == nil)
        #expect(KeyPlan.brightness(.keyboardBrightnessUp, level: 0.5, steps: 16) == nil)
        #expect(KeyPlan.keyboardBrightness(.keyboardBrightnessUp, level: nil, steps: 16) == nil)
        #expect(KeyPlan.keyboardBrightness(.brightnessUp, level: 0.5, steps: 16) == nil)
    }

    @Test func limitPlansStretchWithoutWrites() {
        let full = [ChannelReading(element: 0, level: 1)]
        #expect(KeyPlan.volume(.soundUp, readings: full, mute: .known(false), muteSettable: true, steps: 16)
            == KeyPlan(writes: [], levels: [1], stretch: .up))
        #expect(KeyPlan.brightness(.brightnessDown, level: 0, steps: 16) == KeyPlan(writes: [], levels: [0], stretch: .down))
        #expect(KeyPlan.brightness(.brightnessUp, level: 0.5, steps: 16)
            == KeyPlan(writes: [LevelWrite(.brightness, to: 0.5625)], levels: [0.5625]))
        #expect(KeyPlan.keyboardBrightness(.keyboardBrightnessDown, level: 0, steps: 16)
            == KeyPlan(writes: [], levels: [0], stretch: .down))
        #expect(KeyPlan.keyboardBrightness(.keyboardBrightnessUp, level: 0.5, steps: 16)
            == KeyPlan(writes: [LevelWrite(.keyboardBrightness, to: 0.5625)], levels: [0.5625]))
    }

    @Test func keyboardBrightnessPlannerReconcilesFastBurst() {
        var planner = LevelKeyPlanner()
        let first = planner.keyboardBrightness(.keyboardBrightnessUp, keyboard: 1, level: 0.25, readTime: 10.0, steps: 16)
        #expect(first?.plan == KeyPlan(writes: [LevelWrite(.keyboardBrightness, to: 0.3125)], levels: [0.3125]))
        planner.applied(first!, at: 10.01)
        // Before hardware catches up, a second press plans from the intended level.
        let second = planner.keyboardBrightness(.keyboardBrightnessUp, keyboard: 1, level: 0.25, readTime: 10.05, steps: 16)
        #expect(second?.plan == KeyPlan(writes: [LevelWrite(.keyboardBrightness, to: 0.375)], levels: [0.375]))
        // Unreadable backlight hands the key back and clears pending intent.
        #expect(planner.keyboardBrightness(.keyboardBrightnessUp, keyboard: 1, level: nil, readTime: 10.1, steps: 16) == nil)
        #expect(planner.intent == PendingIntent())
    }

    // MARK: Pending intent

    private let device: UInt32 = 40
    private func level(_ value: Double, element: UInt32 = 0, device: UInt32 = 40, at time: Double = 0) -> LevelObservation {
        LevelObservation(.output, device: device, .level(element: element, value), time: time)
    }
    private func muted(_ value: Bool, at time: Double = 0) -> LevelObservation {
        LevelObservation(.output, device: 40, .mute(value), time: time)
    }

    /// How a device reports a level after writes: the latest, a write or two behind, or halfway
    /// between the last two (a brightness ramp).
    private enum Lag { case none, writes(Int), ramping }

    /// Presses `keys` 50 ms apart on a device that starts at `start` and reports as `lag` says.
    /// Before each key the listener's observations of what landed since the last key are drained,
    /// then the reading is planned from, as `LevelKeys` does. Returns the level after each press.
    private func burst(_ keys: [MediaKey], from start: [Double], lag: Lag, steps: Int = 16, observing: Bool = true) -> [[Double]] {
        var intent = PendingIntent()
        let elements = start.count == 1 ? [UInt32(0)] : (1...UInt32(start.count)).map { $0 }
        var applied = [start]
        var seen = 0
        var levels: [[Double]] = []
        for (index, key) in keys.enumerated() {
            let now = 10 + Double(index) * 0.05
            let reading: [Double]
            switch lag {
            case .none, .writes:
                var behind = 0
                if case .writes(let count) = lag { behind = count }
                let landed = max(0, applied.count - 1 - behind)
                if observing, landed > seen {
                    for state in applied[(seen + 1)...landed] {
                        for (element, value) in zip(elements, state) { intent.observe(level(value, element: element, at: now)) }
                    }
                    seen = landed
                }
                reading = applied[landed]
            case .ramping:
                let last = applied[applied.count - 1], before = applied[max(0, applied.count - 2)]
                reading = zip(last, before).map { ($0 + $1) / 2 }
                if observing { for (element, value) in zip(elements, reading) { intent.observe(level(value, element: element, at: now)) } }
            }
            let basis = intent.basis(device: device, elements: elements, levels: reading, mute: .unsupported, now: now).levels
            let next = LevelStep.next(channels: basis, key.direction!, steps: steps)
            intent.wrote(device: device, elements: elements, from: basis, to: next, mutedFrom: nil, mutedTo: nil, now: now)
            applied.append(next)
            levels.append(next)
        }
        return levels
    }

    @Test func aBurstOfUpsNeverLosesAStep() {
        let ups = [MediaKey](repeating: .soundUp, count: 5)
        let expected = [9.0, 10, 11, 12, 13].map { [$0 / 16] }
        for lag in [Lag.none, .writes(1), .writes(2), .ramping] {
            #expect(burst(ups, from: [0.5], lag: lag) == expected)
            #expect(burst(ups, from: [0.5], lag: lag, observing: false) == expected)
        }
        let three = burst([.brightnessUp, .brightnessUp, .brightnessUp], from: [0.25], lag: .writes(2))
        let stepped: [[Double]] = [[5.0 / 16], [6.0 / 16], [7.0 / 16]]
        #expect(three == stepped)
    }

    @Test func mixedUpsAndDownsNeverMoveBackward() {
        let keys: [MediaKey] = [.soundUp, .soundUp, .soundDown, .soundUp, .soundDown, .soundDown, .soundUp]
        let expected = [9.0, 10, 9, 10, 9, 8, 9].map { [$0 / 16] }
        for lag in [Lag.none, .writes(1), .writes(2), .ramping] {
            #expect(burst(keys, from: [0.5], lag: lag) == expected)
        }
    }

    @Test func fineStepsSurviveLagToo() {
        let keys = [MediaKey](repeating: .soundDown, count: 4)
        #expect(burst(keys, from: [0.5], lag: .writes(2), steps: 64) == [31.0, 30, 29, 28].map { [$0 / 64] })
    }

    @Test func channelsKeepTheirBalanceThroughLag() {
        for lag in [Lag.none, .writes(1), .ramping] {
            let levels = burst([.soundUp, .soundUp, .soundUp], from: [0.25, 0.75], lag: lag)
            #expect(levels == [[0.3125, 0.8125], [0.375, 0.875], [0.4375, 0.9375]])
        }
    }

    /// The reviewer's case: Up from 50 % lands at 56.25 %, the user drags the slider back to 50 %,
    /// then presses Down within a second. Down steps from 50 %.
    @Test func aSliderAfterALandedWriteWins() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: false, mutedTo: false, now: 10)
        intent.observe(level(0.5625, at: 10.05))
        intent.observe(level(0.5, at: 10.3))
        let basis = intent.basis(device: device, elements: [0], levels: [0.5], mute: .known(false), now: 10.4)
        #expect(basis.levels == [0.5])
        #expect(LevelStep.next(channels: basis.levels, .down, steps: 16) == [0.4375])
        // The landing alone is enough: a resolved channel read at another level is external.
        var unseen = PendingIntent()
        unseen.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: false, mutedTo: false, now: 10)
        unseen.observe(level(0.5625, at: 10.05))
        #expect(unseen.basis(device: device, elements: [0], levels: [0.5], mute: .known(false), now: 10.4).levels == [0.5])
    }

    @Test func anExternalMuteAfterAnUpMakesTheNextKeyUnmute() {
        for observed in [true, false] {
            var intent = PendingIntent()
            intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: false, mutedTo: false, now: 10)
            intent.observe(level(0.5625, at: 10.05))
            if observed { intent.observe(muted(true, at: 10.2)) }
            let basis = intent.basis(device: device, elements: [0], levels: [0.5625], mute: .known(true), now: 10.3)
            #expect(basis.mute == .known(true))
            let plan = KeyPlan.volume(.soundUp, readings: [ChannelReading(element: 0, level: basis.levels[0])],
                                      mute: basis.mute, muteSettable: true, steps: 16)
            #expect(plan?.writes == [LevelWrite(.mute, to: 0), LevelWrite(.volume(element: 0), to: 0.625)])
            #expect(plan?.isMuted == false)
        }
    }

    @Test func anObservationEqualToTheLatestTargetResolves() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10)
        intent.wrote(device: device, elements: [0], from: [0.5625], to: [0.625], mutedFrom: nil, mutedTo: nil, now: 10.05)
        // The first write landing is still within the span: pending.
        intent.observe(level(0.5625, at: 10.06))
        #expect(intent.isUnresolved)
        intent.observe(level(0.625, at: 10.1))
        #expect(!intent.isUnresolved)
        // Resolved, the reading is the basis.
        #expect(intent.basis(device: device, elements: [0], levels: [0.625], mute: .unsupported, now: 10.2).levels == [0.625])
    }

    @Test func aValueOutsideTheSpanIsExternal() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10)
        intent.wrote(device: device, elements: [0], from: [0.5625], to: [0.625], mutedFrom: nil, mutedTo: nil, now: 10.05)
        // Observed at 0.2: a slider. The intent clears.
        intent.observe(level(0.2, at: 10.1))
        #expect(intent.isEmpty)
        // Read at 0.7 (above the span), with nothing observed: external too.
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 20)
        #expect(intent.basis(device: device, elements: [0], levels: [0.7], mute: .unsupported, now: 20.1).levels == [0.7])
        // Inside the span (within the tolerance) is a write still landing.
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 30)
        let older = 0.5 - PendingIntent.tolerance / 2
        #expect(intent.basis(device: device, elements: [0], levels: [older], mute: .unsupported, now: 30.1).levels == [0.5625])
    }

    @Test func anAmbiguousValueDoesNotResolve() {
        var intent = PendingIntent()
        // Up, Up, Down: the latest target (9/16) was also the first.
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10)
        intent.wrote(device: device, elements: [0], from: [0.5625], to: [0.625], mutedFrom: nil, mutedTo: nil, now: 10.05)
        intent.wrote(device: device, elements: [0], from: [0.625], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10.1)
        intent.observe(level(0.5625, at: 10.12))
        #expect(intent.isUnresolved)
        // A lagging 10/16 is still landing, so the next key plans from 9/16.
        #expect(intent.basis(device: device, elements: [0], levels: [0.625], mute: .unsupported, now: 10.15).levels == [0.5625])
    }

    @Test func observationsOfAnotherDeviceAreIgnored() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10)
        intent.observe(level(0.1, device: 77, at: 10.05))
        #expect(intent.isUnresolved)
        // A key for another device starts over from its reading.
        #expect(intent.basis(device: 77, elements: [0], levels: [0.3], mute: .unsupported, now: 10.1).levels == [0.3])
        #expect(intent.isEmpty)
    }

    @Test func theIntentExpiresAfterASecond() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10)
        #expect(intent.basis(device: device, elements: [0], levels: [0.5], mute: .unsupported, now: 10.9).levels == [0.5625])
        #expect(intent.basis(device: device, elements: [0], levels: [0.5], mute: .unsupported, now: 11.1).levels == [0.5])
        #expect(intent.isEmpty)
    }

    @Test func aChannelCountChangeIsExternal() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10)
        #expect(intent.basis(device: device, elements: [1, 2], levels: [0.5, 0.5], mute: .unsupported, now: 10.1).levels == [0.5, 0.5])
    }

    @Test func muteTogglesWithinTheWindowAlternate() {
        for observing in [true, false] {
            var intent = PendingIntent()
            var device = [false]
            var states: [Bool] = []
            for index in 0..<5 {
                let now = 10 + Double(index) * 0.05
                // The device reports a toggle two presses late, and the listener says so.
                let reading = device[max(0, device.count - 3)]
                if observing { intent.observe(muted(reading, at: now)) }
                let basis = intent.basis(device: self.device, elements: [0], levels: [0.5], mute: .known(reading), now: now)
                guard case .known(let from) = basis.mute,
                      let plan = KeyPlan.volume(.mute, readings: [ChannelReading(element: 0, level: basis.levels[0])],
                                                mute: basis.mute, muteSettable: true, steps: 16) else {
                    Issue.record("mute must plan")
                    return
                }
                intent.wrote(device: self.device, elements: [0], from: basis.levels, to: plan.levels, mutedFrom: from,
                             mutedTo: plan.isMuted, now: now)
                device.append(plan.isMuted)
                states.append(plan.isMuted)
            }
            #expect(states == [true, false, true, false, true])
        }
    }

    @Test func anUnreadableMuteStaysUnreadWithinTheWindow() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5], mutedFrom: false, mutedTo: true, now: 10)
        #expect(intent.basis(device: device, elements: [0], levels: [0.5], mute: .unreadable, now: 10.1).mute == .unreadable)
        #expect(intent.basis(device: device, elements: [0], levels: [0.5], mute: .known(false), now: 10.2).mute == .known(true))
    }

    /// One Up from 0.5 asks for 9/16; the device reports `reported` and the next Up must ask for 10/16.
    private func nextUpAfterUp(reporting reported: [Double]) -> Double? {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10)
        for (index, value) in reported.enumerated() { intent.observe(level(value, at: 10.01 + Double(index) * 0.01)) }
        let basis = intent.basis(device: device, elements: [0], levels: [reported.last ?? 0.5], mute: .unsupported, now: 10.2)
        return LevelStep.next(channels: basis.levels, .up, steps: 16).first
    }

    @Test func aReadingRoundedBelowTheTargetKeepsItsStep() {
        #expect(nextUpAfterUp(reporting: [0.56]) == 0.625)
        // Read, never observed: within the tolerance of the target is the target.
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10)
        #expect(intent.basis(device: device, elements: [0], levels: [0.56], mute: .unsupported, now: 10.2).levels == [0.5625])
    }

    @Test func aReadingRoundedAboveTheTargetKeepsItsStep() {
        #expect(nextUpAfterUp(reporting: [0.564]) == 0.625)
        // The same for a Down: the canonical 9/16 steps to 8/16, not 9/16 again.
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10)
        intent.observe(level(0.564, at: 10.05))
        let basis = intent.basis(device: device, elements: [0], levels: [0.564], mute: .unsupported, now: 10.1)
        #expect(LevelStep.next(channels: basis.levels, .down, steps: 16) == [0.5])
    }

    @Test func aRampThatStopsJustShortKeepsItsStep() {
        #expect(nextUpAfterUp(reporting: [0.52, 0.54, 0.555, 0.561]) == 0.625)
    }

    @Test func aDeviceThatRoundsDownAdvancesEveryKey() {
        // Stores hundredths, rounding down: 9/16 reads 0.56, 10/16 reads 0.62, 11/16 reads 0.68.
        func stored(_ value: Double) -> Double { (value * 100 + 1e-9).rounded(.down) / 100 }
        for spacing in [0.05, 0.4, 2.0] {
            for control in [KeyControl.output, .brightness] {
                var intent = PendingIntent()
                var reading = 0.5
                var levels: [Double] = []
                for index in 0..<6 {
                    let now = 10 + Double(index) * spacing
                    let basis = intent.basis(device: device, elements: [0], levels: [reading], mute: .unsupported, now: now).levels
                    let next = LevelStep.next(channels: basis, .up, steps: 16)
                    intent.wrote(device: device, elements: [0], from: basis, to: next, mutedFrom: nil, mutedTo: nil, now: now)
                    reading = stored(next[0])
                    intent.observe(LevelObservation(control, device: device, .level(element: 0, reading), time: now + 0.01))
                    levels.append(next[0])
                }
                #expect(levels == [9.0, 10, 11, 12, 13, 14].map { $0 / 16 }, "every \(spacing) s, \(control)")
            }
        }
    }

    @Test func roundingPastTheToleranceIsExternal() {
        // A device that rounds by more than the tolerance never reads as the target: the intent clears at once.
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10)
        intent.observe(level(0.58, at: 10.05))
        #expect(intent.isEmpty)
    }

    @Test func aSampleFromBeforeTheWriteIsIgnored() {
        // Sampled at 0.25, posted late; the slider moved to 0.5, and Up wrote 9/16 at 10.
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10)
        intent.observe(level(0.25, at: 9.9))
        #expect(!intent.isEmpty && intent.isUnresolved)
        let basis = intent.basis(device: device, elements: [0], levels: [0.5625], mute: .unsupported, now: 10.1)
        #expect(LevelStep.next(channels: basis.levels, .up, steps: 16) == [0.625])
        // A mute sampled before its own write is ignored too: resolved at 10.05, a sample from
        // 9.95 saying unmuted is not an external unmute.
        var muting = PendingIntent()
        muting.wrote(device: device, elements: [0], from: [0.5], to: [0.5], mutedFrom: false, mutedTo: true, now: 10)
        muting.observe(muted(true, at: 10.05))
        muting.observe(muted(false, at: 9.95))
        #expect(muting.basis(device: device, elements: [0], levels: [0.5], mute: .known(true), now: 10.1).mute == .known(true))
        #expect(!muting.isEmpty)
    }

    @Test func aSampleOlderThanOneAlreadySeenIsIgnored() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10)
        intent.observe(level(0.5625, at: 10.05))
        #expect(!intent.isUnresolved)
        // Sampled at 10.02 (before the landing was), delivered after it: not an external change.
        intent.observe(level(0.5, at: 10.02))
        #expect(!intent.isEmpty)
        #expect(intent.basis(device: device, elements: [0], levels: [0.5625], mute: .unsupported, now: 10.1).levels == [0.5625])
    }

    @Test func pastTheWindowOnlyTheIntendedValueSurvives() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10)
        // Never observed, read two seconds later as the target (rounded): it landed.
        #expect(intent.basis(device: device, elements: [0], levels: [0.561], mute: .unsupported, now: 12).levels == [0.5625])
        #expect(!intent.isUnresolved)
        // Still in the old span but not the target: an external change.
        #expect(intent.basis(device: device, elements: [0], levels: [0.53], mute: .unsupported, now: 12.5).levels == [0.53])
        #expect(intent.isEmpty)
    }

    // MARK: Per-property writes

    /// The reviewer's interleaving: Up asks for 9/16; a Mute press reads while the volume listener
    /// samples the landed 9/16, then calls only the mute's setter; the slider moves volume back to
    /// 1/2; Down must lower the real 1/2 to 7/16 (and unmute), not write 1/2 again.
    @Test func aMuteOnlyWriteLeavesAVolumeSampleFresh() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], basis: [0.5], mutedBasis: false,
                     writes: [LevelWrite(.volume(element: 0), to: 0.5625)], now: 10)
        // The Mute press: its reads see 9/16 and unmuted; the listener samples 9/16 at 10.05,
        // posted after the drain; the mute setter is called at 10.06.
        let muteBasis = intent.basis(device: device, elements: [0], levels: [0.5625], mute: .known(false), now: 10.04)
        #expect(muteBasis.levels == [0.5625])
        intent.wrote(device: device, elements: [0], basis: muteBasis.levels, mutedBasis: false,
                     writes: [LevelWrite(.mute, to: 1)], now: 10.06)
        // The next drain: the volume sample predates the mute write but not the volume's own.
        intent.observe(level(0.5625, at: 10.05))
        intent.observe(level(0.5, at: 10.3))
        let basis = intent.basis(device: device, elements: [0], levels: [0.5], mute: .known(true), now: 10.4)
        #expect(basis.levels == [0.5])
        let plan = KeyPlan.volume(.soundDown, readings: [ChannelReading(element: 0, level: basis.levels[0])],
                                  mute: basis.mute, muteSettable: true, steps: 16)
        #expect(plan?.writes == [LevelWrite(.mute, to: 0), LevelWrite(.volume(element: 0), to: 0.4375)])
    }

    /// An Up, then Mute while channel 2 cannot be read, then an Up 0.1 s later with every read
    /// back but nothing landed yet. The failed read costs neither the pending mute nor the step.
    @Test func aChannelThatCannotBeReadCostsNoPendingWrite() throws {
        var planner = LevelKeyPlanner()
        func press(_ key: MediaKey, _ levels: [Double?], at now: Double) -> LevelKeyPlanner.Press? {
            planner.volume(key, device: device, elements: [1, 2], levels: levels, mute: .known(false), muteSettable: true, steps: 16, now: now)
        }
        let first = press(.soundUp, [0.25, 0.5], at: 10)
        planner.applied(try #require(first), at: 10)
        let silenced = press(.mute, [0.25, nil], at: 10.1)
        let mute = try #require(silenced)
        #expect(mute.plan.writes == [LevelWrite(.mute, to: 1)])
        planner.applied(mute, at: 10.1)
        let next = press(.soundUp, [0.25, 0.5], at: 10.2)
        let up = try #require(next)
        #expect(up.plan.writes.first == LevelWrite(.mute, to: 0))
        #expect(!up.plan.isMuted)
        #expect(up.plan.level == 0.625)
    }

    /// Up and Down need every channel, so with one unread the press goes to macOS, which moves the
    /// level and the mute itself. What Lilt asked for before no longer says anything.
    @Test func aStepHandedToTheSystemForgetsTheIntent() throws {
        var planner = LevelKeyPlanner()
        let mute = planner.volume(.mute, device: device, elements: [1, 2], levels: [0.25, 0.5], mute: .known(false),
                                  muteSettable: true, steps: 16, now: 10)
        planner.applied(try #require(mute), at: 10)
        #expect(!planner.intent.isEmpty)
        let up = planner.volume(.soundUp, device: device, elements: [1, 2], levels: [0.25, nil], mute: .known(true),
                                muteSettable: true, steps: 16, now: 10.1)
        #expect(up == nil)
        #expect(planner.intent.isEmpty)
    }

    /// The mirror: Mute unmutes a muted output at 10; an Up reads at 10.15 (the unmute not landed
    /// yet, so planned from the intended unmuted) and calls only the volume's setter at 10.3; the
    /// listener's sample of the unmute landing, taken at 10.2, is drained after. It is fresh, so it
    /// resolves the mute, and a mute from Control Center read at 10.5 is seen as external: the next
    /// Up unmutes instead of stepping silently.
    @Test func aVolumeOnlyWriteLeavesAMuteSampleFresh() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], basis: [0.5], mutedBasis: true,
                     writes: [LevelWrite(.mute, to: 0)], now: 10)
        let upBasis = intent.basis(device: device, elements: [0], levels: [0.5], mute: .known(true), now: 10.15)
        #expect(upBasis.mute == .known(false))
        intent.wrote(device: device, elements: [0], basis: [0.5], mutedBasis: false,
                     writes: [LevelWrite(.volume(element: 0), to: 0.5625)], now: 10.3)
        intent.observe(muted(false, at: 10.2))
        intent.observe(level(0.5625, at: 10.35))
        let basis = intent.basis(device: device, elements: [0], levels: [0.5625], mute: .known(true), now: 10.5)
        #expect(basis.mute == .known(true))
        let plan = KeyPlan.volume(.soundUp, readings: [ChannelReading(element: 0, level: basis.levels[0])],
                                  mute: basis.mute, muteSettable: true, steps: 16)
        #expect(plan?.writes == [LevelWrite(.mute, to: 0), LevelWrite(.volume(element: 0), to: 0.625)])
    }

    @Test func aMuteWriteDoesNotExtendTheVolumeWindow() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], basis: [0.5], mutedBasis: false,
                     writes: [LevelWrite(.volume(element: 0), to: 0.5625)], now: 10)
        intent.wrote(device: device, elements: [0], basis: [0.5625], mutedBasis: false,
                     writes: [LevelWrite(.mute, to: 1)], now: 10.9)
        // 1.5 s after the volume's write: its unresolved write is no longer trusted, though the
        // mute's is. A reading in the old span but not the target is external.
        let basis = intent.basis(device: device, elements: [0], levels: [0.53], mute: .known(false), now: 11.5)
        #expect(basis.levels == [0.53])
        #expect(basis.mute == .known(true))
    }

    @Test func aMuteOnlyWriteStartsNoChannelIntent() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], basis: [0.5], mutedBasis: false,
                     writes: [LevelWrite(.mute, to: 1)], now: 10)
        // A channel Lilt never wrote follows the reading, whatever was observed.
        intent.observe(level(0.2, at: 10.1))
        let basis = intent.basis(device: device, elements: [0], levels: [0.2], mute: .known(false), now: 10.2)
        #expect(basis.levels == [0.2])
        #expect(basis.mute == .known(true))
    }

    @Test func anExternalMuteStopsOnlyTheMute() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], basis: [0.5], mutedBasis: false,
                     writes: [LevelWrite(.volume(element: 0), to: 0.5625), LevelWrite(.mute, to: 1)], now: 10)
        intent.observe(muted(true, at: 10.05))
        intent.observe(muted(false, at: 10.1))
        // The volume write is still landing; the mute follows the reading.
        let basis = intent.basis(device: device, elements: [0], levels: [0.5], mute: .known(false), now: 10.2)
        #expect(basis.levels == [0.5625])
        #expect(basis.mute == .known(false))
    }

    /// The reviewer's case: from [0, 1/2], Down asks for [0, 7/16] and only channel 2 gets a
    /// setter. It lands unseen; another app raises both channels to [1/32, 15/32], and the listener
    /// samples both. Channel 1 left its reading, so the change is external for the whole group: the
    /// next Down plans from [1/32, 15/32] and asks for [0, 7/16], not [0, 3/8].
    @Test func anUnwrittenChannelThatMovesIsExternal() {
        var planner = LevelKeyPlanner()
        let down = planner.volume(.soundDown, device: device, elements: [1, 2], levels: [0, 0.5], mute: .known(false),
                                  muteSettable: true, steps: 16, now: 10)
        #expect(down?.plan.writes == [LevelWrite(.volume(element: 2), to: 0.4375)])
        if let down { planner.applied(down, at: 10.001) }
        planner.observe(level(0.03125, element: 1, at: 10.3))
        planner.observe(level(0.46875, element: 2, at: 10.3))
        let next = planner.volume(.soundDown, device: device, elements: [1, 2], levels: [0.03125, 0.46875], mute: .known(false),
                                  muteSettable: true, steps: 16, now: 10.4)
        #expect(next?.plan.levels == [0, 0.4375])
        // Read but not observed: the reading alone shows it.
        var unseen = LevelKeyPlanner()
        if let first = unseen.volume(.soundDown, device: device, elements: [1, 2], levels: [0, 0.5], mute: .known(false),
                                     muteSettable: true, steps: 16, now: 10) {
            unseen.applied(first, at: 10.001)
        }
        let read = unseen.volume(.soundDown, device: device, elements: [1, 2], levels: [0.03125, 0.46875], mute: .known(false),
                                 muteSettable: true, steps: 16, now: 10.4)
        #expect(read?.plan.levels == [0, 0.4375])
    }

    /// macOS handles a press while the brightness cannot be read, so what Lilt asked for before is old.
    @Test func aBrightnessPressLeftToMacOSForgetsWhatLiltAskedFor() {
        var planner = LevelKeyPlanner()
        let up = planner.brightness(.brightnessUp, display: 1, level: 0.5, readTime: 10, steps: 16)
        #expect(up?.plan.levels == [0.5625])
        if let up { planner.applied(up, setterTimes: [10.001]) }
        // macOS takes this one down again, to where Lilt began.
        #expect(planner.brightness(.brightnessDown, display: 1, level: nil, readTime: 10.05, steps: 16) == nil)
        let next = planner.brightness(.brightnessUp, display: 1, level: 0.5, readTime: 10.1, steps: 16)
        #expect(next?.plan.levels == [0.5625])
    }

    @Test func unwrittenChannelThatStaysKeepsBurst() {
        var planner = LevelKeyPlanner()
        var reading = [0.0, 0.5]
        var levels: [[Double]] = []
        for index in 0..<3 {
            let now = 10 + Double(index) * 0.05
            guard let press = planner.volume(.soundDown, device: device, elements: [1, 2], levels: reading, mute: .known(false),
                                             muteSettable: true, steps: 16, now: now) else { return }
            planner.applied(press, at: now + 0.001)
            levels.append(press.plan.levels)
            // Channel 1 stays at 0 (and is sampled so); channel 2 lags one write behind.
            planner.observe(level(0, element: 1, at: now + 0.01))
            reading = [0, levels.count > 1 ? levels[levels.count - 2][1] : 0.5]
        }
        #expect(levels == [[0, 0.4375], [0, 0.375], [0, 0.3125]])
    }

    @Test func aStaleSampleOfAnUnwrittenChannelIsIgnored() {
        var planner = LevelKeyPlanner()
        if let down = planner.volume(.soundDown, device: device, elements: [1, 2], levels: [0, 0.5], mute: .known(false),
                                     muteSettable: true, steps: 16, now: 10) {
            planner.applied(down, at: 10.001)
        }
        // Sampled before that press read channel 1 at 0, delivered after.
        planner.observe(level(0.2, element: 1, at: 9.9))
        let next = planner.volume(.soundDown, device: device, elements: [1, 2], levels: [0, 0.5], mute: .known(false),
                                  muteSettable: true, steps: 16, now: 10.1)
        #expect(next?.plan.levels == [0, 0.375])
    }

    /// The reviewer's ordering: a Down's transaction starts at 10.000; at 10.001 the listener
    /// samples channel 1 at 1/32 and posts it late; another app finishes moving the channels to
    /// [0, 1/2]; the press reads them at 10.003 and 10.004 and calls only channel 2's setter (7/16)
    /// at 10.005. The old sample arrives before the next Down: it predates channel 1's read, so it
    /// is stale, and the next Down asks for 3/8, not 7/16 again.
    @Test func aSampleTakenBeforeTheReadIsStale() {
        var planner = LevelKeyPlanner()
        let down = planner.volume(.soundDown, device: device, elements: [1, 2], levels: [0, 0.5], readTimes: [10.003, 10.004],
                                  mute: .known(false), muteReadTime: 10.0045, muteSettable: true, steps: 16)
        #expect(down?.plan.writes == [LevelWrite(.volume(element: 2), to: 0.4375)])
        if let down { planner.applied(down, setterTimes: [10.005]) }
        planner.observe(level(0.03125, element: 1, at: 10.001))
        // Channel 2's write has not landed yet: the next Down reads [0, 1/2].
        let next = planner.volume(.soundDown, device: device, elements: [1, 2], levels: [0, 0.5], readTimes: [10.1, 10.101],
                                  mute: .known(false), muteReadTime: 10.102, muteSettable: true, steps: 16)
        #expect(next?.plan.writes == [LevelWrite(.volume(element: 2), to: 0.375)])
    }

    /// A written channel's cutoff is its own setter's time: a sample taken after the press read it
    /// but before its setter (the pre-write value) is stale, and one taken after the setter counts.
    @Test func eachSetterIsItsOwnCutoff() {
        var planner = LevelKeyPlanner()
        let up = planner.volume(.soundUp, device: device, elements: [0], levels: [0.5], readTimes: [10.001],
                                mute: .known(true), muteReadTime: 10.002, muteSettable: true, steps: 16)
        #expect(up?.plan.writes == [LevelWrite(.mute, to: 0), LevelWrite(.volume(element: 0), to: 0.5625)])
        if let up { planner.applied(up, setterTimes: [10.003, 10.006]) }
        // Between the reads and the level's setter: still 1/2 and muted, both stale or confirming.
        planner.observe(level(0.5, at: 10.004))
        planner.observe(muted(false, at: 10.004))
        let next = planner.volume(.soundUp, device: device, elements: [0], levels: [0.5], readTimes: [10.1],
                                  mute: .known(false), muteReadTime: 10.101, muteSettable: true, steps: 16)
        #expect(next?.plan.writes == [LevelWrite(.volume(element: 0), to: 0.625)])
        // After the level's setter, a value outside the span is external.
        var other = LevelKeyPlanner()
        if let again = other.volume(.soundUp, device: device, elements: [0], levels: [0.5], readTimes: [10.001],
                                    mute: .known(false), muteReadTime: 10.002, muteSettable: true, steps: 16) {
            other.applied(again, setterTimes: [10.003])
        }
        other.observe(level(0.2, at: 10.004))
        let moved = other.volume(.soundUp, device: device, elements: [0], levels: [0.2], readTimes: [10.1],
                                 mute: .known(false), muteReadTime: 10.101, muteSettable: true, steps: 16)
        #expect(moved?.plan.levels == [0.25])
    }

    @Test func eachReadIsJudgedAtItsOwnTime() {
        // The trust window ends between the two reads of one press: channel 1 read inside it,
        // channel 2 after it. Channel 2's stale value (in the span, not the target) is external.
        var planner = LevelKeyPlanner()
        if let up = planner.volume(.soundUp, device: device, elements: [1, 2], levels: [0.25, 0.5], readTimes: [10, 10],
                                   mute: .unsupported, muteReadTime: 10, muteSettable: false, steps: 16) {
            planner.applied(up, setterTimes: [10.001, 10.002])
        }
        let next = planner.volume(.soundUp, device: device, elements: [1, 2], levels: [0.3125, 0.53125], readTimes: [10.99, 11.01],
                                  mute: .unsupported, muteReadTime: 11.02, muteSettable: false, steps: 16)
        #expect(next?.plan.levels == [0.34375, 0.5625])
    }

    @Test func clearingForgetsTheIntent() {
        var intent = PendingIntent()
        intent.wrote(device: device, elements: [0], from: [0.5], to: [0.5625], mutedFrom: nil, mutedTo: nil, now: 10)
        intent.clear()
        #expect(intent.basis(device: device, elements: [0], levels: [0.5], mute: .unsupported, now: 10.1).levels == [0.5])
    }
}
