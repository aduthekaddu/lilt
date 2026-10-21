import Foundation
import Testing
@testable import LiltCore

/// A randomized model of the volume key path: a simulated output whose writes land late (some
/// rounded, some ramping), a listener that samples each change and sometimes posts it late, an
/// external actor (a slider, Control Center) and random keys at random spacing, all driven
/// through `LevelKeyPlanner` as `LevelKeys` drives it. A reference model says what macOS would
/// have done; every key is checked against it.
///
/// External changes are made only when the device has no write still landing, and only to
/// values Lilt can tell apart from its own writes: a level outside every value that channel has
/// had in the run (for two channels, at least one of them), and a mute only when Lilt has not
/// written the mute for 1.5 s. Changes Lilt cannot tell apart are stated limits
/// (docs/architecture.md), not checked here.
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

    enum Property: Hashable { case level(UInt32), mute }

    struct Event {
        enum Kind {
            /// A write landing sets the device; a ramp passes halfway first, then lands `rampTime` later.
            case set(Property, Double, ramp: Bool)
            /// The listener reads the property now, and posts what it read after `delay`.
            case sample(Property, postDelay: Double)
            case post(LevelObservation)
        }
        var time: Double
        var order: Int
        var kind: Kind
    }

    struct Failure: CustomStringConvertible {
        var seed: UInt64
        var channels: Bool
        var index: Int
        var detail: String
        var description: String { "seed \(seed) (\(channels ? "two channels" : "master")), key \(index): \(detail)" }
    }

    static let deviceID: UInt32 = 40
    static let rampTime = 0.03
    static let tolerance = PendingIntent.tolerance

    /// Runs one simulation. Returns the first failure, if any, and how many keys followed an external change.
    static func run(seed: UInt64, channels: Bool, externals: Bool, keys count: Int = 40,
                    trace: ((String) -> Void)? = nil) -> (failure: Failure?, afterExternal: Int) {
        var random = Random(state: seed)
        let elements: [UInt32] = channels ? [1, 2] : [0]
        // The device, the reference model, and what each channel has been.
        var device: [Property: Double] = [:]
        var reference: [Double]
        if channels {
            let low = (random.range(0, 6)).rounded(.down) / 16
            reference = [low, min(1, low + (random.range(1, 7)).rounded(.down) / 16)]
        } else {
            reference = [(random.range(3, 13)).rounded(.down) / 16]
        }
        var referenceMuted = random.chance(0.3)
        for (element, level) in zip(elements, reference) { device[.level(element)] = level }
        device[.mute] = referenceMuted ? 1 : 0
        var seen: [UInt32: (low: Double, high: Double)] = Dictionary(uniqueKeysWithValues: zip(elements, reference).map { ($0, ($1, $1)) })
        func see(_ element: UInt32, _ value: Double) {
            let old = seen[element] ?? (value, value)
            seen[element] = (min(old.low, value), max(old.high, value))
        }

        var events: [Event] = []
        var order = 0
        var landsAt: [Property: Double] = [:]
        var inbox: [LevelObservation] = []
        var planner = LevelKeyPlanner()
        var lastMuteWrite = -Double.infinity
        var time = 10.0
        var externalSinceKey = false
        var afterExternal = 0

        func schedule(_ at: Double, _ kind: Event.Kind) {
            order += 1
            events.append(Event(time: at, order: order, kind: kind))
        }
        /// The listener hears of a change: it reads soon, sometimes late, and sometimes posts late.
        func notify(_ property: Property, at now: Double) {
            let read = random.chance(0.2) ? random.range(0.05, 0.4) : random.range(0, 0.01)
            let post = random.chance(0.15) ? random.range(0.05, 1.2) : 0
            schedule(now + read, .sample(property, postDelay: post))
        }
        func set(_ property: Property, _ value: Double, at now: Double) {
            guard abs((device[property] ?? -1) - value) > 1e-12 else { return }
            device[property] = value
            trace?(String(format: "%.3f device %@ = %.5f", now, "\(property)", value))
            if case .level(let element) = property { see(element, value) }
            notify(property, at: now)
        }
        func advance(to end: Double) {
            while let next = events.indices.filter({ events[$0].time <= end })
                .min(by: { (events[$0].time, events[$0].order) < (events[$1].time, events[$1].order) }) {
                let event = events.remove(at: next)
                switch event.kind {
                case .set(let property, let value, let ramp):
                    if ramp {
                        set(property, ((device[property] ?? value) + value) / 2, at: event.time)
                        schedule(event.time + rampTime, .set(property, value, ramp: false))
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
                    schedule(event.time + delay, .post(LevelObservation(.output, device: deviceID, observed, time: event.time)))
                case .post(let observation):
                    trace?(String(format: "%.3f posted %@ sampled %.3f", event.time, "\(observation.value)", observation.time))
                    inbox.append(observation)
                }
            }
        }
        var landing: Bool { events.contains { if case .set = $0.kind { true } else { false } } }

        for index in 0..<count {
            // Random spacing: mostly bursts, sometimes pauses past the one-second window.
            let gap = random.chance(0.6) ? random.range(0.02, 0.15) : random.chance(0.6) ? random.range(0.2, 0.9) : random.range(1.05, 2.5)
            let keyTime = time + gap

            // Maybe an external change, somewhere before this key, on a device with nothing landing.
            if externals, random.chance(0.15) {
                let at = random.range(time, keyTime - 0.001)
                advance(to: at)
                if !landing {
                    if random.chance(0.3) {
                        if at - lastMuteWrite > 1.5 {
                            referenceMuted.toggle()
                            set(.mute, referenceMuted ? 1 : 0, at: at)
                            externalSinceKey = true
                            trace?(String(format: "%.3f EXTERNAL mute %@", at, "\(referenceMuted)"))
                        }
                    } else {
                        var moved: [Double]?
                        for _ in 0..<8 where moved == nil {
                            let current = elements.map { device[.level($0)] ?? 0 }
                            let candidate: [Double]
                            if channels {
                                // Small moves too: one channel can leave its range while the other stays in a span.
                                let delta = (random.chance(0.5) ? 1 : -1) * (random.chance(0.5) ? random.range(0.02, 0.08) : random.range(0.05, 0.4))
                                candidate = current.map { min(1, max(0, $0 + delta)) }
                            } else {
                                candidate = [random.unit()]
                            }
                            let distinct = zip(elements, candidate).contains { element, value in
                                guard let range = seen[element] else { return true }
                                return value < range.low - 2 * tolerance || value > range.high + 2 * tolerance
                            }
                            if distinct { moved = candidate }
                        }
                        if let moved {
                            for (element, value) in zip(elements, moved) { set(.level(element), value, at: at) }
                            reference = moved
                            externalSinceKey = true
                            trace?(String(format: "%.3f EXTERNAL levels %@", at, "\(moved)"))
                        }
                    }
                }
            }

            advance(to: keyTime)
            time = keyTime
            // The tap drains the inbox, in sample order, before the key.
            for observation in inbox.sorted(by: { $0.time < $1.time }) {
                planner.observe(observation)
                trace?(String(format: "  observe %@ @%.3f -> unresolved %@", "\(observation.value)", observation.time, "\(planner.intent.isUnresolved)"))
            }
            inbox.removeAll()

            let roll = random.unit()
            let key: MediaKey = roll < 0.4 ? .soundUp : roll < 0.8 ? .soundDown : .mute
            let steps = random.chance(0.15) ? LevelStep.fine : LevelStep.coarse
            let levels: [Double?] = elements.map { device[.level($0)] }
            let mute = MuteReading.known((device[.mute] ?? 0) >= 0.5)
            guard let press = planner.volume(key, device: deviceID, elements: elements, levels: levels, mute: mute,
                                             muteSettable: true, steps: steps, now: keyTime) else {
                return (Failure(seed: seed, channels: channels, index: index, detail: "\(key) planned nothing"), afterExternal)
            }
            let plan = press.plan
            trace?(String(format: "%.3f KEY %d %@ read %@ planned %@ writes %@", keyTime, index, "\(key)", "\(levels)", "\(plan.levels)", "\(plan.writes.map(\.to))"))

            // What macOS would have done, from the reference.
            let expected = LevelChange.press(key, levels: reference, isMuted: referenceMuted, steps: steps)
            let what = "\(key) (\(steps) steps) from \(reference)\(referenceMuted ? " muted" : "")"
            if externalSinceKey { afterExternal += 1 }
            if zip(plan.levels, expected.levels).contains(where: { abs($0 - $1) > 1e-9 }) || plan.levels.count != expected.levels.count {
                return (Failure(seed: seed, channels: channels, index: index,
                                detail: "\(what) planned \(plan.levels), macOS: \(expected.levels)"), afterExternal)
            }
            if plan.isMuted != expected.isMuted {
                return (Failure(seed: seed, channels: channels, index: index,
                                detail: "\(what) planned muted \(plan.isMuted), macOS: \(expected.isMuted)"), afterExternal)
            }
            if key != .mute, plan.writes.isEmpty, plan.stretch != expected.stretch {
                return (Failure(seed: seed, channels: channels, index: index,
                                detail: "\(what) stretched \(String(describing: plan.stretch)), macOS: \(String(describing: expected.stretch))"), afterExternal)
            }
            if channels, key != .mute, !expected.levels.contains(where: { $0 <= 0 || $0 >= 1 }),
               abs((plan.levels[1] - plan.levels[0]) - (reference[1] - reference[0])) > 1e-9 {
                return (Failure(seed: seed, channels: channels, index: index, detail: "\(what) lost the balance: \(plan.levels)"), afterExternal)
            }
            reference = expected.levels
            referenceMuted = expected.isMuted
            externalSinceKey = false
            for (element, value) in zip(elements, reference) { see(element, value) }

            // Submit: every setter accepted; each lands later, in order per property.
            let writeStart = keyTime + 0.0005
            planner.applied(press, at: writeStart)
            for write in plan.writes {
                let property: Property
                switch write.control {
                case .volume(let element): property = .level(element)
                case .mute: property = .mute
                case .brightness: continue
                }
                if property == .mute { lastMuteWrite = writeStart }
                // Writes to one property land in the order they were made, each after the last has finished.
                let ramp = property != .mute && random.chance(0.3)
                let land = max((landsAt[property] ?? 0) + 1e-4, writeStart + (random.chance(0.2) ? 0 : random.range(0, 0.35)))
                landsAt[property] = land + (ramp ? rampTime : 0)
                var value = write.to
                if case .level = property, random.chance(0.4) {
                    value = min(1, max(0, value + random.range(-0.9, 0.9) * tolerance))
                }
                schedule(land, .set(property, value, ramp: ramp))
            }
        }

        // Settled, the device holds what macOS would have left (within the rounding).
        advance(to: .infinity)
        for (element, level) in zip(elements, reference) where abs((device[.level(element)] ?? -1) - level) > tolerance {
            return (Failure(seed: seed, channels: channels, index: count, detail: "settled at \(device), macOS: \(reference)"), afterExternal)
        }
        if ((device[.mute] ?? 0) >= 0.5) != referenceMuted {
            return (Failure(seed: seed, channels: channels, index: count, detail: "settled mute \(device[.mute] ?? -1), macOS: \(referenceMuted)"), afterExternal)
        }
        return (nil, afterExternal)
    }

    /// `LILT_SEED=<seed> [LILT_CHANNELS=1] [LILT_EXTERNALS=1] swift test --filter traceOneRun` prints one run.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LILT_SEED"] != nil))
    func traceOneRun() {
        let seed = UInt64(ProcessInfo.processInfo.environment["LILT_SEED"] ?? "1") ?? 1
        let channels = ProcessInfo.processInfo.environment["LILT_CHANNELS"] == "1"
        let externals = ProcessInfo.processInfo.environment["LILT_EXTERNALS"] == "1"
        let result = Self.run(seed: seed, channels: channels, externals: externals) { print($0) }
        print(result.failure.map { "\($0)" } ?? "ok")
    }

    /// 5,000 runs per case by default, which found every failure class so far (the latest first
    /// appeared at run 3,849); `LILT_MODEL_RUNS=20000 swift test` runs deeper.
    static let seeds: [UInt64] = {
        let runs = Int(ProcessInfo.processInfo.environment["LILT_MODEL_RUNS"] ?? "") ?? 5000
        return (1...max(1, runs)).map { UInt64($0) &* 0x2545_F491_4F6C_DD1D }
    }()

    @Test(arguments: [false, true])
    func withoutExternalChangesEveryKeyStepsOnce(channels: Bool) {
        for seed in Self.seeds {
            if let failure = Self.run(seed: seed, channels: channels, externals: false).failure {
                Issue.record("\(failure)")
                return
            }
        }
    }

    @Test(arguments: [false, true])
    func afterAnExternalChangeKeysPlanFromIt(channels: Bool) {
        var checked = 0
        for seed in Self.seeds {
            let run = Self.run(seed: seed, channels: channels, externals: true)
            checked += run.afterExternal
            if let failure = run.failure {
                Issue.record("\(failure)")
                return
            }
        }
        // The model must actually exercise external changes.
        #expect(checked > 500)
    }
}
