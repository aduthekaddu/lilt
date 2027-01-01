import Foundation

/// Short tactile cues the island can play. Each cue has an acoustic synthesis recipe so Lilt ships
/// crisp micro-sounds with zero external assets and allows user overrides by filename.
public enum SoundCue: String, CaseIterable, Sendable, Codable {
    case open
    case close
    case pageTurn
    case approval
    case approve
    case deny
    case agentDone
    case agentError
    case poke
    case dizzy
    case drop
    case timerDone
    case levelEdge
    case pin

    /// Whether this cue is subtle UI chrome feedback (versus an alert or completion chime).
    public var isChrome: Bool {
        switch self {
        case .open, .close, .pageTurn, .poke, .dizzy, .drop, .levelEdge, .pin: true
        case .approval, .approve, .deny, .agentDone, .agentError, .timerDone: false
        }
    }
}

/// Deterministic 16-bit mono PCM WAV synthesizer for Lilt's built-in tactile cues.
/// Every tone uses smooth attack/release envelopes so waveforms start and end at zero with no clicks.
public enum SoundSynthesizer {
    public static let sampleRate: Int = 44_100

    private struct Note {
        var start: Double
        var duration: Double
        var startFreq: Double
        var endFreq: Double
        var gain: Double
        var harmonic2: Double = 0.22
        var harmonic3: Double = 0.06
        var vibratoRate: Double = 0
        var vibratoDepth: Double = 0

        /// The note as `voice` plays it. The Lilt voice changes nothing.
        func voiced(_ voice: SoundPalette.Voice) -> Note {
            var note = self
            note.start *= voice.time
            note.duration *= voice.time
            note.startFreq *= voice.pitch
            note.endFreq = voice.glide == 1 ? endFreq * voice.pitch : note.startFreq * pow(endFreq / startFreq, voice.glide)
            note.gain *= voice.gain
            return note
        }

        /// What rings in this note: the voice's partials, or the note's own harmonics. A partial that would
        /// go past what the sample rate can hold is left out, so nothing folds back as a false tone.
        func partials(in voice: SoundPalette.Voice) -> [SoundPalette.Voice.Partial] {
            let own: [SoundPalette.Voice.Partial] = [.init(ratio: 1, gain: 1), .init(ratio: 2, gain: harmonic2), .init(ratio: 3, gain: harmonic3)]
            let highest = max(startFreq, endFreq) * (1 + vibratoDepth)
            return (voice.partials ?? own).filter { $0.ratio * highest < 0.45 * Double(SoundSynthesizer.sampleRate) }
        }
    }

    /// Synthesizes a valid 16-bit mono PCM RIFF WAVE file in memory for `cue`, in the tone of `palette`.
    public static func wavData(for cue: SoundCue, palette: SoundPalette = .lilt) -> Data {
        let voice = palette.voice
        let notes = recipe(for: cue).map { $0.voiced(voice) }
        let totalDuration = notes.map { $0.start + $0.duration }.max() ?? 0.05
        let frameCount = max(1, Int((totalDuration * Double(sampleRate)).rounded(.up)))
        var mix = [Double](repeating: 0, count: frameCount)

        for note in notes {
            let startIdx = max(0, Int((note.start * Double(sampleRate)).rounded()))
            let length = max(1, Int((note.duration * Double(sampleRate)).rounded()))
            let endIdx = min(frameCount, startIdx + length)
            var phase = 0.0
            let attack = min(voice.attack, note.duration * 0.25)
            let partials = note.partials(in: voice)

            for i in startIdx..<endIdx {
                let t = Double(i - startIdx) / Double(sampleRate)
                let progress = min(1, max(0, t / note.duration))
                // Exponential pitch glide reads naturally to the ear.
                let baseFreq = note.startFreq * pow(note.endFreq / note.startFreq, progress)
                let vib = note.vibratoRate > 0 ? (1 + note.vibratoDepth * sin(2 * .pi * note.vibratoRate * t)) : 1
                phase += 2 * .pi * baseFreq * vib / Double(sampleRate)

                var raw = 0.0
                for partial in partials { raw += partial.gain * sin(partial.ratio * phase) }

                // Raised-cosine attack + exponential decay with forced zero fade-out tail.
                let envIn = t < attack ? 0.5 * (1 - cos(.pi * t / attack)) : 1.0
                let decay = exp(-voice.decay * progress)
                let tailFade = progress > 0.85 ? max(0, (1 - progress) / 0.15) : 1.0
                mix[i] += raw * note.gain * envIn * decay * tailFade
            }
        }

        // Soft-clip to prevent distortion when harmonics overlap.
        var pcm = Data(capacity: frameCount * 2)
        for sample in mix {
            let limited = tanh(sample)
            let clamped = max(-1.0, min(1.0, limited))
            var int16 = Int16((clamped * 32_767.0).rounded()).littleEndian
            withUnsafeBytes(of: &int16) { pcm.append(contentsOf: $0) }
        }
        return wrapWAV(pcm: pcm, sampleRate: UInt32(sampleRate), channels: 1, bitsPerSample: 16)
    }

    private static func recipe(for cue: SoundCue) -> [Note] {
        switch cue {
        case .open:
            return [Note(start: 0, duration: 0.065, startFreq: 480, endFreq: 740, gain: 0.32, harmonic2: 0.18, harmonic3: 0.04)]
        case .close:
            return [Note(start: 0, duration: 0.055, startFreq: 560, endFreq: 370, gain: 0.26, harmonic2: 0.14, harmonic3: 0.02)]
        case .pageTurn:
            return [Note(start: 0, duration: 0.032, startFreq: 960, endFreq: 1120, gain: 0.20, harmonic2: 0.12, harmonic3: 0.02)]
        case .approval:
            return [
                Note(start: 0.00, duration: 0.14, startFreq: 880, endFreq: 880, gain: 0.36, harmonic2: 0.24, harmonic3: 0.08),
                Note(start: 0.09, duration: 0.20, startFreq: 1174.66, endFreq: 1174.66, gain: 0.40, harmonic2: 0.22, harmonic3: 0.07),
            ]
        case .approve:
            return [
                Note(start: 0.00, duration: 0.09, startFreq: 659.25, endFreq: 659.25, gain: 0.30),
                Note(start: 0.055, duration: 0.14, startFreq: 987.77, endFreq: 987.77, gain: 0.34),
            ]
        case .deny:
            return [
                Note(start: 0.00, duration: 0.07, startFreq: 330, endFreq: 280, gain: 0.30, harmonic2: 0.15, harmonic3: 0.03),
                Note(start: 0.06, duration: 0.09, startFreq: 250, endFreq: 210, gain: 0.28, harmonic2: 0.12, harmonic3: 0.02),
            ]
        case .agentDone:
            return [
                Note(start: 0.00, duration: 0.14, startFreq: 783.99, endFreq: 783.99, gain: 0.32),
                Note(start: 0.07, duration: 0.16, startFreq: 987.77, endFreq: 987.77, gain: 0.34),
                Note(start: 0.14, duration: 0.26, startFreq: 1318.51, endFreq: 1318.51, gain: 0.38),
            ]
        case .agentError:
            return [
                Note(start: 0.00, duration: 0.12, startFreq: 280, endFreq: 240, gain: 0.34, harmonic2: 0.28, harmonic3: 0.10),
                Note(start: 0.09, duration: 0.16, startFreq: 210, endFreq: 175, gain: 0.32, harmonic2: 0.24, harmonic3: 0.08),
            ]
        case .poke:
            return [Note(start: 0, duration: 0.08, startFreq: 420, endFreq: 690, gain: 0.32, harmonic2: 0.25, harmonic3: 0.05)]
        case .dizzy:
            return [Note(start: 0, duration: 0.25, startFreq: 560, endFreq: 420, gain: 0.30, harmonic2: 0.18, harmonic3: 0.04, vibratoRate: 18, vibratoDepth: 0.08)]
        case .drop:
            return [Note(start: 0, duration: 0.07, startFreq: 290, endFreq: 460, gain: 0.34, harmonic2: 0.18, harmonic3: 0.04)]
        case .timerDone:
            return [
                Note(start: 0.00, duration: 0.24, startFreq: 880, endFreq: 880, gain: 0.38, harmonic2: 0.25, harmonic3: 0.10),
                Note(start: 0.12, duration: 0.28, startFreq: 1318.51, endFreq: 1318.51, gain: 0.40, harmonic2: 0.22, harmonic3: 0.09),
                Note(start: 0.24, duration: 0.36, startFreq: 1760, endFreq: 1760, gain: 0.36, harmonic2: 0.18, harmonic3: 0.07),
            ]
        case .levelEdge:
            return [Note(start: 0, duration: 0.030, startFreq: 350, endFreq: 260, gain: 0.26, harmonic2: 0.10, harmonic3: 0.02)]
        case .pin:
            return [
                Note(start: 0.00, duration: 0.038, startFreq: 680, endFreq: 860, gain: 0.24, harmonic2: 0.14, harmonic3: 0.03),
                Note(start: 0.032, duration: 0.050, startFreq: 1020, endFreq: 1180, gain: 0.26, harmonic2: 0.12, harmonic3: 0.02),
            ]
        }
    }

    static func wrapWAV(pcm: Data, sampleRate: UInt32, channels: UInt16, bitsPerSample: UInt16) -> Data {
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(pcm.count)
        let chunkSize = 36 + dataSize

        var data = Data(capacity: 44 + pcm.count)
        func append<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(channels)
        append(sampleRate)
        append(byteRate)
        append(blockAlign)
        append(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        append(dataSize)
        data.append(pcm)
        return data
    }
}
