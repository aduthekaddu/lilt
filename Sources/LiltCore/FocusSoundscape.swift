import Foundation

/// A sound to work to while a Focus block runs. Lilt computes each one as it plays, so none needs an audio file.
public enum FocusSoundscape: String, CaseIterable, Sendable {
    case off
    case brownNoise
    case pinkNoise
    case rain
    case warmPad

    public var title: String {
        switch self {
        case .off: "Off"
        case .brownNoise: "Brown Noise"
        case .pinkNoise: "Pink Noise"
        case .rain: "Rain"
        case .warmPad: "Warm Pad"
        }
    }

    /// A soundscape plays while a Focus block runs: not during a break, and not while the block is paused or over.
    public static func plays(during timers: [TimerContent]) -> Bool {
        timers.contains { timer in
            guard timer.focus?.kind == .focus, case .running = timer.phase else { return false }
            return true
        }
    }
}

/// Makes a soundscape for one ear, one sample at a time, at about a tenth of full scale, so the volume alone sets how
/// loud it is. All are equally loud to the ear. The same seed gives the same sound, so a test hears what the user hears.
public struct SoundscapeGenerator: Sendable {
    public let soundscape: FocusSoundscape
    public let sampleRate: Double
    private var random: SplitMix64
    private var rumble = RumbleFilter()

    /// Brown noise is a leaky sum of white noise.
    private var brown = 0.0
    // Pink noise: Paul Kellet's sum of filters. In a SIMD value, like the voices below, so that a new
    // generator on the audio thread allocates nothing.
    private var pinkState = SIMD8<Double>()
    // Rain: far drops are one soft hiss from about 350 Hz up, and a close one is a splash between about 700 and 3,000 Hz.
    private var hiss = 0.0
    private var hissBelow = 0.0
    private var drop = 0.0
    private var dropDecay = 0.99
    private var splash = 0.0
    private var splashBelow = 0.0
    // Warm pad: an A major chord, a little detuned, each voice swelling slowly on its own.
    private var voices: Turning
    private var swells: Turning

    /// Hertz, loudness, and how often a voice swells in a second. The last place is not used.
    private static let padPitch = SIMD8(110, 110.4, 164.81, 220, 220.7, 277.18, 329.63, 0)
    private static let padGain = SIMD8(0.5, 0.35, 0.35, 0.28, 0.2, 0.18, 0.12, 0)
    private static let padSwell = SIMD8(0.071, 0.053, 0.089, 0.061, 0.097, 0.043, 0.079, 0)
    /// Close drops in a second of rain, on average.
    static let dropsPerSecond = 40.0

    public init(_ soundscape: FocusSoundscape, sampleRate: Double = 44_100, seed: UInt64 = 0x5EED) {
        self.soundscape = soundscape
        self.sampleRate = sampleRate > 0 ? sampleRate : 44_100
        random = SplitMix64(seed: seed)
        voices = Turning(hertz: Self.padPitch, from: SIMD8(repeating: 0), sampleRate: self.sampleRate)
        // Each seed has its voices swell at other moments, so a voice wanders between the ears.
        swells = Turning(hertz: Self.padSwell, from: SIMD8(0, 1, 2, 3, 4, 5, 6, 7) + 2 * .pi * random.unit(), sampleRate: self.sampleRate)
    }

    public mutating func next() -> Float {
        let sample: Double = switch soundscape {
        case .off: 0
        case .brownNoise: brownSample()
        case .pinkNoise: rumble.passed(pink(random.white())) * 0.5
        case .rain: rainSample()
        case .warmPad: padSample()
        }
        return Float(max(-1, min(1, sample)))
    }

    private mutating func brownSample() -> Double {
        brown = (brown + 0.02 * random.white()) / 1.02
        return rumble.passed(brown) * 2
    }

    private mutating func pink(_ white: Double) -> Double {
        pinkState[0] = 0.99886 * pinkState[0] + white * 0.0555179
        pinkState[1] = 0.99332 * pinkState[1] + white * 0.0750759
        pinkState[2] = 0.96900 * pinkState[2] + white * 0.1538520
        pinkState[3] = 0.86650 * pinkState[3] + white * 0.3104856
        pinkState[4] = 0.55000 * pinkState[4] + white * 0.5329522
        pinkState[5] = -0.7616 * pinkState[5] - white * 0.0168980
        let slow = pinkState[0] + pinkState[1] + pinkState[2]
        let fast = pinkState[3] + pinkState[4] + pinkState[5] + pinkState[6]
        let sum = slow + fast + white * 0.5362
        pinkState[6] = white * 0.115926
        return sum * 0.11
    }

    private mutating func rainSample() -> Double {
        hiss += (pink(random.white()) - hiss) * 0.5
        hissBelow += (hiss - hissBelow) * 0.05
        if random.unit() < Self.dropsPerSecond / sampleRate {
            drop = max(drop, 0.15 + 0.35 * random.unit())
            dropDecay = exp(-1 / (sampleRate * (0.004 + 0.012 * random.unit())))
        }
        drop *= dropDecay
        splash += (drop * random.white() - splash) * 0.35
        splashBelow += (splash - splashBelow) * 0.1
        return (hiss - hissBelow) * 0.53 + (splash - splashBelow) * 1.55
    }

    private mutating func padSample() -> Double {
        voices.turn()
        swells.turn()
        // A little of the octave above each voice makes it warmer than a bare tone: sin 2x is 2 sin x cos x.
        let tones = voices.sine * (1 + 0.36 * voices.cosine)
        return (Self.padGain * (0.6 + 0.4 * swells.sine) * tones).sum() * 0.26
    }
}

/// Eight waves that turn on by one sample at a time. Turning them takes a few products, where working out each sine anew
/// takes more time than all the rest of the sound.
private struct Turning: Sendable {
    private(set) var sine: SIMD8<Double>
    private(set) var cosine: SIMD8<Double>
    private let stepSine: SIMD8<Double>
    private let stepCosine: SIMD8<Double>

    init(hertz: SIMD8<Double>, from phase: SIMD8<Double>, sampleRate: Double) {
        func each(_ angles: SIMD8<Double>, _ wave: (Double) -> Double) -> SIMD8<Double> {
            var result = SIMD8<Double>()
            for index in result.indices { result[index] = wave(angles[index]) }
            return result
        }
        let step = hertz * (2 * .pi / sampleRate)
        (sine, cosine) = (each(phase, sin), each(phase, cos))
        (stepSine, stepCosine) = (each(step, sin), each(step, cos))
    }

    mutating func turn() {
        (sine, cosine) = (sine * stepCosine + cosine * stepSine, cosine * stepCosine - sine * stepSine)
    }
}

/// Takes out what is slower than about 35 Hz. Nobody hears it, and it only moves the speaker.
private struct RumbleFilter: Sendable {
    private var last = 0.0
    private var out = 0.0

    mutating func passed(_ sample: Double) -> Double {
        out = sample - last + 0.995 * out
        last = sample
        return out
    }
}

/// What the player plays: the soundscape that is wanted, faded in and out so that it never starts, stops or
/// changes with a click. A change of soundscape fades the old one out before the new one fades in.
public struct SoundscapeMixer: Sendable {
    /// How long a fade from silence to full takes.
    public static let fadeSeconds = 2.0

    /// What should play. Off fades to silence.
    public var wanted: FocusSoundscape = .off
    /// From 0 to 1. A change is followed over about 50 ms, so moving the slider does not crackle.
    public var volume: Float = 0.5
    /// What the generators make now. It follows `wanted` once the old sound has faded out.
    public private(set) var playing: FocusSoundscape = .off
    public let sampleRate: Double
    /// One for each ear, so that noise and rain are around the listener and not in the middle of the head.
    private var left: SoundscapeGenerator
    private var right: SoundscapeGenerator
    private var appliedVolume: Float = 0.5
    /// Samples in a whole fade, and how far along it the sound is. Counted, so that a fade takes its length exactly.
    private let fadeLength: Int
    private var fadePosition = 0
    private let volumeStep: Float
    private var seed: UInt64

    public init(sampleRate: Double = 44_100, seed: UInt64 = 0x5EED) {
        self.sampleRate = sampleRate > 0 ? sampleRate : 44_100
        self.seed = seed
        left = SoundscapeGenerator(.off, sampleRate: self.sampleRate)
        right = left
        fadeLength = max(1, Int((Self.fadeSeconds * self.sampleRate).rounded()))
        volumeStep = Float(1 / (0.05 * self.sampleRate))
    }

    /// From 0 to 1.
    public var gain: Float { Float(fadePosition) / Float(fadeLength) }

    /// The next sample for the left ear (x) and the right one (y).
    public mutating func next() -> SIMD2<Float> {
        if wanted != playing {
            fadePosition = max(0, fadePosition - 1)
            if fadePosition == 0 {
                playing = wanted
                left = SoundscapeGenerator(wanted, sampleRate: sampleRate, seed: seed &+ 1)
                right = SoundscapeGenerator(wanted, sampleRate: sampleRate, seed: seed &+ 2)
                seed &+= 2
            }
        } else if playing != .off {
            fadePosition = min(fadeLength, fadePosition + 1)
        }
        let target = max(0, min(1, volume))
        appliedVolume += max(-volumeStep, min(volumeStep, target - appliedVolume))
        guard playing != .off else { return .zero }
        let level = gain
        return SIMD2(left.next(), right.next()) * (level * level * appliedVolume)
    }

    /// As many samples as `left` has room for. `right` has as much.
    public mutating func fill(left: UnsafeMutableBufferPointer<Float>, right: UnsafeMutableBufferPointer<Float>) {
        for index in left.indices {
            let sample = next()
            (left[index], right[index]) = (sample.x, sample.y)
        }
    }
}

/// When the audio engine behind a soundscape starts, stops and is tried again. It runs while a soundscape is wanted
/// and for the fade after it, and for no longer: an engine that runs keeps the Mac from going to sleep.
public struct SoundscapeOutput: Sendable {
    public enum Phase: Equatable, Sendable {
        case silent
        case playing
        /// Nothing is wanted any more, and the last sound fades out.
        case fading
        /// The engine did not start, say because the headphones are gone. It is tried again after this many seconds.
        case waiting(TimeInterval)
    }

    public enum Event: Sendable {
        /// Whether anything should play now.
        case wanted(Bool)
        /// What became of `Effect.start`.
        case started(Bool)
        /// The engine stopped by itself: another output device, or none, or a sleep.
        case broke
        /// The time that an `Effect.after` asked for is over.
        case due(Int)
    }

    public enum Effect: Equatable, Sendable {
        case start
        case stop
        /// Say `.due` with this number after so many seconds.
        case after(TimeInterval, Int)
    }

    public static let firstRetry = 0.5, longestRetry = 30.0
    /// The fade, and a little more for the audio thread to get there.
    public static let fadeOut = SoundscapeMixer.fadeSeconds + 0.5

    public private(set) var phase = Phase.silent
    /// Counts what was planned, so that a stop or a try planned earlier does nothing once things have changed.
    private var plan = 0

    public init() {}

    public mutating func reduce(_ event: Event) -> [Effect] {
        switch (event, phase) {
        case (.wanted(true), .silent):
            return [.start]
        case (.wanted(true), .fading):
            phase = .playing
            plan += 1
            return []
        case (.wanted(false), .playing):
            return [wait(in: .fading, for: Self.fadeOut)]
        case (.wanted(false), .waiting):
            phase = .silent
            plan += 1
            return []
        case (.started(true), _):
            phase = .playing
            return []
        case (.started(false), .waiting(let last)):
            let next = min(last * 2, Self.longestRetry)
            return [wait(in: .waiting(next), for: next)]
        case (.started(false), _):
            return [wait(in: .waiting(Self.firstRetry), for: Self.firstRetry)]
        case (.broke, .playing):
            phase = .silent
            return [.stop, .start]
        case (.due(plan), .waiting):
            return [.start]
        case (.broke, .fading), (.due(plan), .fading):
            phase = .silent
            plan += 1
            return [.stop]
        case (.wanted, _), (.broke, _), (.due, _):
            return []
        }
    }

    private mutating func wait(in phase: Phase, for seconds: TimeInterval) -> Effect {
        self.phase = phase
        plan += 1
        return .after(seconds, plan)
    }
}

/// A small, fast generator of random numbers that gives the same numbers for the same seed.
struct SplitMix64: Sendable {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// From 0 up to 1.
    mutating func unit() -> Double { Double(next() >> 11) / 9_007_199_254_740_992 }

    /// From -1 up to 1.
    mutating func white() -> Double { unit() * 2 - 1 }
}
