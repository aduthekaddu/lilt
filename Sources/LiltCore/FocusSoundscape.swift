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

/// Makes a soundscape one sample at a time, at about a tenth of full scale, so the volume alone sets how loud it is.
/// The same seed gives the same sound, so a test hears what the user hears.
public struct SoundscapeGenerator: Sendable {
    public let soundscape: FocusSoundscape
    public let sampleRate: Double
    private var random: SplitMix64

    // Brown noise: a leaky sum of white noise, with the slowest drift taken out.
    private var brown = 0.0
    private var dcIn = 0.0
    private var dcOut = 0.0
    // Pink noise: Paul Kellet's sum of filters. In a SIMD value, like the phases below, so that a new
    // generator on the audio thread allocates nothing.
    private var pinkState = SIMD8<Double>()
    // Rain: a soft hiss, and drops that start at random and die away in a few milliseconds.
    private var hiss = 0.0
    private var drop = 0.0
    private var dropDecay = 0.99
    private var splashIn = 0.0
    private var splashOut = 0.0
    // Warm pad: an A major chord, a little detuned, each voice swelling slowly on its own.
    private var phases = SIMD8<Double>()
    private var frame = 0

    /// Frequency, loudness and how fast the voice swells, in hertz. Eight voices at most, for `phases`.
    private static let padVoices: [(frequency: Double, gain: Double, swell: Double)] = [
        (110, 0.5, 0.071), (110.4, 0.35, 0.053), (164.81, 0.35, 0.089), (220, 0.28, 0.061),
        (220.7, 0.2, 0.097), (277.18, 0.18, 0.043), (329.63, 0.12, 0.079),
    ]
    /// Drops in a second of rain, on average.
    static let dropsPerSecond = 40.0

    public init(_ soundscape: FocusSoundscape, sampleRate: Double = 44_100, seed: UInt64 = 0x5EED) {
        self.soundscape = soundscape
        self.sampleRate = sampleRate > 0 ? sampleRate : 44_100
        random = SplitMix64(seed: seed)
    }

    public mutating func next() -> Float {
        let sample: Double = switch soundscape {
        case .off: 0
        case .brownNoise: brownSample()
        case .pinkNoise: pink(random.white()) * 0.56
        case .rain: rainSample()
        case .warmPad: padSample()
        }
        return Float(max(-1, min(1, sample)))
    }

    private mutating func brownSample() -> Double {
        brown = (brown + 0.02 * random.white()) / 1.02
        let input = brown * 3.5
        dcOut = input - dcIn + 0.995 * dcOut
        dcIn = input
        return dcOut * 0.6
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
        hiss += (pink(random.white()) - hiss) * 0.35
        if random.unit() < Self.dropsPerSecond / sampleRate {
            drop += 0.15 + 0.45 * random.unit()
            dropDecay = exp(-1 / (sampleRate * (0.004 + 0.012 * random.unit())))
        }
        drop = min(1, drop * dropDecay)
        let white = random.white()
        splashOut = white - splashIn + 0.6 * splashOut
        splashIn = white
        return hiss * 0.4 + drop * splashOut * 0.6
    }

    private mutating func padSample() -> Double {
        let time = Double(frame) / sampleRate
        frame += 1
        var sum = 0.0
        for (index, voice) in Self.padVoices.enumerated() {
            phases[index] += 2 * .pi * voice.frequency / sampleRate
            if phases[index] > 2 * .pi { phases[index] -= 2 * .pi }
            let swell = 0.6 + 0.4 * sin(2 * .pi * voice.swell * time + Double(index))
            sum += voice.gain * swell * (sin(phases[index]) + 0.18 * sin(2 * phases[index]))
        }
        return sum * 0.22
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
    /// What the generator makes now. It follows `wanted` once the old sound has faded out.
    public private(set) var playing: FocusSoundscape = .off
    public let sampleRate: Double
    private var generator: SoundscapeGenerator
    private var appliedVolume: Float = 0.5
    /// Samples in a whole fade, and how far along it the sound is. Counted, so that a fade takes its length exactly.
    private let fadeLength: Int
    private var fadePosition = 0
    private let volumeStep: Float
    private var seed: UInt64

    public init(sampleRate: Double = 44_100, seed: UInt64 = 0x5EED) {
        self.sampleRate = sampleRate > 0 ? sampleRate : 44_100
        self.seed = seed
        generator = SoundscapeGenerator(.off, sampleRate: self.sampleRate, seed: seed)
        fadeLength = max(1, Int((Self.fadeSeconds * self.sampleRate).rounded()))
        volumeStep = Float(1 / (0.05 * self.sampleRate))
    }

    /// From 0 to 1.
    public var gain: Float { Float(fadePosition) / Float(fadeLength) }

    /// Nothing plays and nothing is about to, so the audio device can be let go.
    public var isSilent: Bool { wanted == .off && fadePosition == 0 }

    public mutating func next() -> Float {
        if wanted != playing {
            fadePosition = max(0, fadePosition - 1)
            if fadePosition == 0 {
                playing = wanted
                seed &+= 1
                generator = SoundscapeGenerator(wanted, sampleRate: sampleRate, seed: seed)
            }
        } else if playing != .off {
            fadePosition = min(fadeLength, fadePosition + 1)
        }
        let target = max(0, min(1, volume))
        appliedVolume += max(-volumeStep, min(volumeStep, target - appliedVolume))
        guard playing != .off else { return 0 }
        let level = gain
        return generator.next() * level * level * appliedVolume
    }

    public mutating func fill(_ samples: UnsafeMutableBufferPointer<Float>) {
        for index in samples.indices { samples[index] = next() }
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
