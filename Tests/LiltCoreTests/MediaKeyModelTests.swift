import Foundation
import Testing
@testable import LiltCore

/// How macOS steps a volume or brightness key, written separately from Lilt's code so the model
/// checks behaviour rather than consistency: sixteenths, or sixty-fourths with Shift and Option;
/// a press moves to the next boundary in its direction (an off-boundary level goes to the nearest
/// boundary that way); Up and Down unmute, Mute toggles; a press at the limit changes nothing.
/// Without a master control the loudest channel steps and the others move by the same amount,
/// clamped, which keeps their balance.
enum MacOSKeys {
    static func steps(shift: Bool, option: Bool) -> Int { shift && option ? 64 : 16 }

    /// The first boundary strictly past `level` in the direction, treating a level within 1e-4 of a
    /// step of a boundary as on it.
    static func boundary(from level: Double, up: Bool, count: Int) -> Double {
        let near = 1e-4 / Double(count)
        let boundaries = (0...count).map { Double($0) / Double(count) }
        if up { return boundaries.first { $0 > level + near } ?? 1 }
        return boundaries.last { $0 < level - near } ?? 0
    }

    struct State: Equatable {
        var levels: [Double]
        var muted: Bool
        /// Set when the press changed nothing because it pushed against a limit.
        var atLimit = false
    }

    static func press(_ key: MediaKey, _ state: State, count: Int) -> State {
        guard let direction = key.direction else { return State(levels: state.levels, muted: !state.muted) }
        guard let loudest = state.levels.max() else { return state }
        let delta = boundary(from: loudest, up: direction == .up, count: count) - loudest
        let levels = state.levels.map { min(1, max(0, $0 + delta)) }
        let unchanged = zip(levels, state.levels).allSatisfy { abs($0 - $1) < 1e-9 }
        return State(levels: levels, muted: false, atLimit: unchanged && !state.muted)
    }
}

/// A randomized model of the volume and brightness key path. A simulated output (a master, or
/// two channels with balance, plus mute) or built-in display applies writes after a random delay,
/// some rounded within the tolerance and some ramping; a listener samples each change, sometimes
/// late, and sometimes posts what it read late; an external actor (a slider, Control Center, the
/// ambient light sensor) moves the level or mute; random Up, Down and Mute keys arrive at random
/// spacing. Every read and every setter of a press is its own step on the simulated clock, so
/// samples, postings, landings and external changes can fall between any two of them. The keys go
/// through the real `LevelKeyPlanner`, and each key's plan is checked against `MacOSKeys`.
///
/// The external actor skips only the changes docs/architecture.md lists as accepted limits
/// ("Assumptions and limits"); each skip below names its limit.
@Suite("Media key model")
struct MediaKeyModelTests {
    /// SplitMix64: small, fast and the same on every machine.
    struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
        mutating func range(_ low: Double, _ high: Double) -> Double { low + (high - low) * unit() }
        mutating func chance(_ p: Double) -> Bool { unit() < p }
    }

    enum Output: String, CaseIterable {
        case master, channels, brightness
    }

    /// Deliberate mistakes, to show the model sees the class of bug they stand for.
    enum Flaw {
        case none
        /// Stamp every read with the transaction's start, as round 10 did.
        case readsAtStart
    }

    enum Property: Hashable { case level(UInt32), mute }

    struct Event {
        enum Kind {
            /// A write landing; a ramp passes halfway first and lands `rampTime` later.
            case land(Property, Double, ramp: Bool)
            /// The listener reads the property now, and posts what it read after `postDelay`.
            case sample(Property, postDelay: Double)
            case post(LevelObservation)
            /// The external actor tries to make a change now.
            case external
        }
        var time: Double
        var order: Int
        var kind: Kind
    }

    struct Failure: CustomStringConvertible {
        var seed: UInt64
        var output: Output
        var index: Int
        var detail: String
        var description: String { "seed \(seed) (\(output.rawValue)), key \(index): \(detail)" }
    }

    struct Result {
        var failure: Failure?
        var keysAfterExternal = 0
        var externalsMade = 0
        var externalsSkipped: [String: Int] = [:]
    }

    static let deviceID: UInt32 = 40
    static let rampTime = 0.03
    static let tolerance = PendingIntent.tolerance
    /// Lilt's trust window, which the in-doubt limits are measured against.
    static let window = PendingIntent.window

    // The accepted limits an external change may fall under, as docs/architecture.md states them.
    /// "An external change made while a press is between its first read and the landing of its
    /// last write races that press on the device, as macOS's own writes would: whichever reaches
    /// the device last wins."
    static let raceLimit = "races a press in flight"
    /// "Observations are read when Core Audio or DisplayServices report a change ..." and "Within a
    /// burst that reverses ... an external change inside the span is not told apart from a write
    /// still landing until the property's trust window ends": a change inside the span of writes
    /// still in doubt (within a second of the last write) is not told apart.
    static let spanLimit = "inside a span still in doubt"
    /// The same two limits for the mute, whose pending span is both states: a change within a
    /// second of Lilt's last mute write.
    static let muteLimit = "mute still in doubt"
    /// "A change within the tolerance (1/128) is not seen."
    static let toleranceLimit = "within the tolerance"

    static func run(seed: UInt64, output kind: Output, externals: Bool, flaw: Flaw = .none, keys count: Int = 40,
                    trace: ((String) -> Void)? = nil) -> Result {
        var random = Random(state: seed)
        var result = Result()
        let control: KeyControl = kind == .brightness ? .brightness : .output
        let elements: [UInt32] = kind == .channels ? [1, 2] : [0]
        let hasMute = kind != .brightness

        // The device, and what macOS would hold (`truth`).
        var device: [Property: Double] = [:]
        var truth: MacOSKeys.State
        if kind == .channels {
            let low = random.chance(0.3) ? 0 : random.range(0, 6).rounded(.down) / 16
            truth = MacOSKeys.State(levels: [low, min(1, low + random.range(1, 7).rounded(.down) / 16)], muted: random.chance(0.3))
        } else {
            truth = MacOSKeys.State(levels: [random.range(3, 13).rounded(.down) / 16], muted: hasMute && random.chance(0.3))
        }
        for (element, level) in zip(elements, truth.levels) { device[.level(element)] = level }
        if hasMute { device[.mute] = truth.muted ? 1 : 0 }

        // What the model knows of Lilt's writes, for the limits: per channel, the span of writes
        // still in doubt and the latest write's time; the mute's latest write; the press in flight.
        var doubt: [UInt32: (low: Double, high: Double, last: Double)] = [:]
        var lastMuteWrite = -Double.infinity
        /// A press is reading or writing (from its first read), and the latest landing of any write.
        var pressing = false
        var landingUntil = -Double.infinity

        var events: [Event] = []
        var order = 0
        var landsAt: [Property: Double] = [:]
        var inbox: [LevelObservation] = []
        var planner = LevelKeyPlanner()
        var clock = 10.0
        var externalSinceKey = false

        func schedule(_ at: Double, _ kind: Event.Kind) {
            order += 1
            events.append(Event(time: at, order: order, kind: kind))
        }
        /// The listener hears of a change: it reads soon, sometimes late, and sometimes posts late.
        func notify(_ property: Property, at now: Double) {
            let read = random.chance(0.25) ? random.range(0.0005, 0.4) : random.range(0, 0.004)
            let post = random.chance(0.2) ? random.range(0.01, 1.2) : 0
            schedule(now + read, .sample(property, postDelay: post))
        }
        func set(_ property: Property, _ value: Double, at now: Double) {
            guard abs((device[property] ?? -1) - value) > 1e-12 else { return }
            device[property] = value
            trace?(String(format: "%.4f device %@ = %.5f", now, "\(property)", value))
            notify(property, at: now)
        }

        func external(at now: Double) {
            func skip(_ limit: String) { result.externalsSkipped[limit, default: 0] += 1 }
            if pressing || now <= landingUntil { return skip(raceLimit) }
            if hasMute, random.chance(0.3) {
                guard now - lastMuteWrite > window else { return skip(muteLimit) }
                truth.muted.toggle()
                set(.mute, truth.muted ? 1 : 0, at: now)
                trace?(String(format: "%.4f EXTERNAL mute %@", now, "\(truth.muted)"))
            } else {
                let current = elements.map { device[.level($0)] ?? 0 }
                var moved: [Double]
                switch random.unit() {
                case ..<0.25:
                    // To an end: a channel at 0 or 1 is one Lilt reads but does not write.
                    let end: Double = random.chance(0.5) ? 0 : 1
                    let delta = end - (end == 0 ? current.min() ?? 0 : current.max() ?? 1)
                    moved = current.map { min(1, max(0, $0 + delta)) }
                case ..<0.6:
                    let delta = (random.chance(0.5) ? 1 : -1) * random.range(0.01, 0.08)
                    moved = current.map { min(1, max(0, $0 + delta)) }
                default:
                    moved = kind == .channels ? current.map { min(1, max(0, $0 + random.range(-0.4, 0.4))) } : [random.unit()]
                }
                // Lilt sees a change if some channel moved by more than the tolerance and was not in
                // doubt, or left its span of writes in doubt.
                let seen = zip(elements, zip(current, moved)).contains { element, pair in
                    guard abs(pair.1 - pair.0) > 2 * tolerance else { return false }
                    guard let span = doubt[element], now - span.last <= window + 0.01 else { return true }
                    return pair.1 < span.low - 2 * tolerance || pair.1 > span.high + 2 * tolerance
                }
                guard seen else {
                    let tiny = zip(current, moved).allSatisfy { abs($0 - $1) <= 2 * tolerance }
                    return skip(tiny ? toleranceLimit : spanLimit)
                }
                for (element, value) in zip(elements, moved) { set(.level(element), value, at: now) }
                truth.levels = moved
                trace?(String(format: "%.4f EXTERNAL levels %@", now, "\(moved)"))
            }
            result.externalsMade += 1
            externalSinceKey = true
        }

        /// Runs every event due by `end`, in time order.
        func advance(to end: Double) {
            while let next = events.indices.filter({ events[$0].time <= end })
                .min(by: { (events[$0].time, events[$0].order) < (events[$1].time, events[$1].order) }) {
                let event = events.remove(at: next)
                switch event.kind {
                case .land(let property, let value, let ramp):
                    if ramp {
                        set(property, ((device[property] ?? value) + value) / 2, at: event.time)
                        schedule(event.time + rampTime, .land(property, value, ramp: false))
                    } else {
                        set(property, value, at: event.time)
                    }
                case .sample(let property, let delay):
                    let value = device[property] ?? 0
                    let observed: LevelObservation.Value
                    switch property {
                    case .level(let element): observed = .level(element: element, value)
                    case .mute: observed = .mute(value >= 0.5)
                    }
                    // Stamped just before its read, like the listeners.
                    schedule(event.time + delay, .post(LevelObservation(control, device: deviceID, observed, time: event.time)))
                case .post(let observation):
                    trace?(String(format: "%.4f posted %@ sampled %.4f", event.time, "\(observation.value)", observation.time))
                    inbox.append(observation)
                case .external:
                    external(at: event.time)
                }
            }
            clock = max(clock, end)
        }
        /// How long one step of the current press may take: usually a few milliseconds, sometimes
        /// a slow driver's tens of milliseconds.
        var stepLimit = 0.004
        /// One step of a press: a short random wait, during which anything due happens.
        func step() -> Double {
            advance(to: clock + random.range(0.0002, stepLimit))
            return clock
        }

        for index in 0..<count {
            // Random spacing: mostly bursts, sometimes pauses past the one-second window.
            let gap = random.chance(0.6) ? random.range(0.003, 0.1) : random.chance(0.6) ? random.range(0.2, 0.9) : random.range(1.05, 2.5)
            let keyTime = clock + gap
            stepLimit = random.chance(0.25) ? 0.04 : 0.004
            if externals, random.chance(0.25) {
                // Anywhere before the key, and often just after it starts, before its first read.
                let at = random.chance(0.4) ? keyTime + random.range(0, 0.002) : random.range(clock, keyTime)
                schedule(at, .external)
            }

            // The callback: drain the inbox, in sample order, then read each property in turn.
            advance(to: keyTime)
            for observation in inbox.sorted(by: { $0.time < $1.time }) {
                planner.observe(observation)
                trace?(String(format: "  observe %@ @%.4f -> unresolved %@", "\(observation.value)", observation.time,
                              "\(planner.intent.isUnresolved)"))
            }
            inbox.removeAll()
            if externalSinceKey { result.keysAfterExternal += 1 }

            let roll = random.unit()
            let key: MediaKey
            if control == .brightness {
                key = roll < 0.5 ? .brightnessUp : .brightnessDown
            } else {
                key = roll < 0.4 ? .soundUp : roll < 0.8 ? .soundDown : .mute
            }
            let shift = random.chance(0.25), option = random.chance(shift ? 0.6 : 0.1)
            let modifiers: MediaKeyModifiers = MediaKeyModifiers().union(shift ? .shift : []).union(option ? .option : [])
            // Option alone is a system shortcut, which the tap never gives the planner.
            let steps = modifiers.isSystemShortcut ? LevelStep.coarse : modifiers.steps
            let count = modifiers.isSystemShortcut ? 16 : MacOSKeys.steps(shift: shift, option: option)

            var readTimes: [Double] = []
            var levels: [Double?] = []
            var firstRead: Double?
            for element in elements {
                // From its first read, the press is in flight (see `raceLimit`).
                if firstRead == nil {
                    advance(to: clock + random.range(0.0002, stepLimit))
                    pressing = true
                    firstRead = clock
                }
                let time = firstRead == clock && readTimes.isEmpty ? clock : step()
                readTimes.append(time)
                levels.append(device[.level(element)])
            }
            let press: LevelKeyPlanner.Press?
            let actualReads = readTimes
            switch flaw {
            case .readsAtStart: readTimes = readTimes.map { _ in keyTime }
            case .none: break
            }
            if control == .brightness {
                press = planner.brightness(key, display: deviceID, level: levels[0], readTime: readTimes[0], steps: steps)
            } else {
                let muteTime = step()
                let mute = MuteReading.known((device[.mute] ?? 0) >= 0.5)
                press = planner.volume(key, device: deviceID, elements: elements, levels: levels, readTimes: readTimes, mute: mute,
                                       muteReadTime: flaw == .readsAtStart ? keyTime : muteTime, muteSettable: true, steps: steps)
            }
            guard let press else {
                result.failure = Failure(seed: seed, output: kind, index: index, detail: "\(key) planned nothing")
                return result
            }
            let plan = press.plan
            trace?(String(format: "%.4f KEY %d %@ read %@ planned %@ writes %@", keyTime, index, "\(key)", "\(levels)",
                          "\(plan.levels)", "\(plan.writes.map(\.to))"))

            // What macOS would have done.
            let expected = MacOSKeys.press(key, truth, count: count)
            let what = "\(key) (\(count) steps) from \(truth.levels)\(truth.muted ? " muted" : "")"
            func fail(_ detail: String) -> Result {
                result.failure = Failure(seed: seed, output: kind, index: index, detail: "\(what) \(detail)")
                return result
            }
            if plan.levels.count != expected.levels.count || zip(plan.levels, expected.levels).contains(where: { abs($0 - $1) > 1e-9 }) {
                return fail("planned \(plan.levels), macOS: \(expected.levels)")
            }
            if plan.isMuted != expected.muted { return fail("planned muted \(plan.isMuted), macOS: \(expected.muted)") }
            if key != .mute, (plan.stretch != nil) != expected.atLimit {
                return fail("stretched \(String(describing: plan.stretch)), macOS at the limit: \(expected.atLimit)")
            }
            if kind == .channels, key != .mute, !expected.levels.contains(where: { $0 <= 0 || $0 >= 1 }),
               abs((plan.levels[1] - plan.levels[0]) - (truth.levels[1] - truth.levels[0])) > 1e-9 {
                return fail("lost the balance: \(plan.levels)")
            }
            let before = truth
            truth = MacOSKeys.State(levels: expected.levels, muted: expected.muted)
            externalSinceKey = false

            // Each setter is its own step; every one is accepted, and lands later, in order.
            var setterTimes: [Double] = []
            var until = clock
            for write in plan.writes {
                let time = step()
                setterTimes.append(time)
                let property: Property
                switch write.control {
                case .volume(let element): property = .level(element)
                case .brightness, .keyboardBrightness: property = .level(0)
                case .mute: property = .mute
                }
                if case .level(let element) = property {
                    let index = elements.firstIndex(of: element) ?? 0
                    // The span of writes in doubt: from the level before them through every target
                    // since, the level this press stepped from included (an external change may have
                    // moved it outside the previous span).
                    // Lilt continues a chain of writes if this press read the channel within its
                    // window of the last write (it judges the window at the read, not the setter).
                    let from = before.levels[index]
                    if let span = doubt[element], actualReads[index] - span.last <= window {
                        doubt[element] = (min(span.low, from, write.to), max(span.high, from, write.to), time)
                    } else {
                        doubt[element] = (min(from, write.to), max(from, write.to), time)
                    }
                } else {
                    lastMuteWrite = time
                }
                let ramp = property != .mute && random.chance(0.3)
                let land = max((landsAt[property] ?? 0) + 1e-4, time + (random.chance(0.2) ? 0 : random.range(0, 0.35)))
                landsAt[property] = land + (ramp ? rampTime : 0)
                until = max(until, land + (ramp ? rampTime : 0))
                var value = write.to
                if case .level = property, random.chance(0.4) {
                    value = min(1, max(0, value + random.range(-0.9, 0.9) * tolerance))
                }
                schedule(land, .land(property, value, ramp: ramp))
            }
            landingUntil = max(landingUntil, until)
            pressing = false
            planner.applied(press, setterTimes: setterTimes)
        }

        // Settled, the device holds what macOS would have left (within the rounding).
        advance(to: .infinity)
        for (element, level) in zip(elements, truth.levels) where abs((device[.level(element)] ?? -1) - level) > tolerance {
            result.failure = Failure(seed: seed, output: kind, index: count, detail: "settled at \(device), macOS: \(truth.levels)")
            return result
        }
        if hasMute, ((device[.mute] ?? 0) >= 0.5) != truth.muted {
            result.failure = Failure(seed: seed, output: kind, index: count, detail: "settled mute \(device[.mute] ?? -1), macOS: \(truth.muted)")
        }
        return result
    }

    /// 5,000 runs per case by default; `LILT_MODEL_RUNS=20000 swift test` runs deeper.
    static let seeds: [UInt64] = {
        let runs = Int(ProcessInfo.processInfo.environment["LILT_MODEL_RUNS"] ?? "") ?? 5000
        return (1...max(1, runs)).map { UInt64($0) &* 0x2545_F491_4F6C_DD1D }
    }()

    @Test(arguments: Output.allCases)
    func withoutExternalChangesEveryKeyStepsOnce(output: Output) {
        for seed in Self.seeds {
            if let failure = Self.run(seed: seed, output: output, externals: false).failure {
                Issue.record("\(failure)")
                return
            }
        }
    }

    @Test(arguments: Output.allCases)
    func afterAnExternalChangeKeysPlanFromIt(output: Output) {
        var keys = 0, made = 0
        var skipped: [String: Int] = [:]
        for seed in Self.seeds {
            let run = Self.run(seed: seed, output: output, externals: true)
            keys += run.keysAfterExternal
            made += run.externalsMade
            skipped.merge(run.externalsSkipped, uniquingKeysWith: +)
            if let failure = run.failure {
                Issue.record("\(failure)")
                return
            }
        }
        // The model must actually exercise external changes.
        #expect(keys > Self.seeds.count / 2)
        #expect(made > Self.seeds.count)
    }

    /// The model sees the timing class it was built for: with reads stamped at the transaction's
    /// start (round 10's bug), a sample taken between the start and a read passes as newer than
    /// the read, and a burst loses a step.
    @Test func theModelCatchesReadsStampedAtTheStart() {
        let flaw = Flaw.readsAtStart
        var first: Failure?
        for seed in Self.seeds.prefix(5000) where first == nil {
            for output in Output.allCases where first == nil {
                first = Self.run(seed: seed, output: output, externals: true, flaw: flaw).failure
            }
        }
        #expect(first != nil)
    }

    /// `LILT_SEED=<seed> LILT_OUTPUT=master|channels|brightness [LILT_EXTERNALS=1] swift test --filter traceOneRun`
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LILT_SEED"] != nil))
    func traceOneRun() {
        let environment = ProcessInfo.processInfo.environment
        let seed = UInt64(environment["LILT_SEED"] ?? "1") ?? 1
        let output = Output(rawValue: environment["LILT_OUTPUT"] ?? "master") ?? .master
        let flaw: Flaw = environment["LILT_FLAW"] == "reads" ? .readsAtStart : .none
        let result = Self.run(seed: seed, output: output, externals: environment["LILT_EXTERNALS"] == "1", flaw: flaw) { print($0) }
        print(result.failure.map { "\($0)" } ?? "ok")
    }
}
