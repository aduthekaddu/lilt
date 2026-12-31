import Foundation

/// The instrument that plays an agent's part.
public enum TuneInstrument: String, Sendable, CaseIterable {
    case felt, vibes, harp, celesta, kalimba

    public init(_ agent: AgentKind) {
        self = switch agent {
        case .claude, .custom: .felt
        case .codex, .copilot: .vibes
        case .gemini: .harp
        case .cursor: .celesta
        case .antigravity, .opencode: .kalimba
        }
    }

    /// Who answers it when agents work for the agent.
    var partner: TuneInstrument { self == .vibes ? .felt : .vibes }
}

/// Plays a tune into a sound file in memory. Every sound is a sum of tones that ring and fade, as in a struck
/// string or bar, in one small room. Nothing is sampled and nothing is stored with the app.
public enum TuneSynthesizer {
    /// A 16-bit stereo WAV.
    public static func wavData(for tune: AgentTune, instrument: TuneInstrument) -> Data {
        let (left, right) = render(tune, instrument: instrument)
        var pcm = Data(count: left.count * 4)
        pcm.withUnsafeMutableBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for index in left.indices {
                samples[2 * index] = Int16(left[index] * 32_767).littleEndian
                samples[2 * index + 1] = Int16(right[index] * 32_767).littleEndian
            }
        }
        return SoundSynthesizer.wrapWAV(pcm: pcm, sampleRate: UInt32(SoundSynthesizer.sampleRate), channels: 2, bitsPerSample: 16)
    }

    /// Both channels, -1...1.
    static func render(_ tune: AgentTune, instrument: TuneInstrument) -> (left: [Float], right: [Float]) {
        let count = Int(tune.length * rate)
        var dry = Stereo(count), wet = [Float](repeating: 0, count: count)
        for note in tune.notes where labMelody == 0 || labMelody == 2 || note.voice != .lead { play(note, instrument: instrument, into: &dry, room: &wet) }
        if labMelody == 1 || labMelody == 3 { sing(tune.notes.filter { $0.voice == .lead }, isStrings: labMelody == 3, into: &dry, room: &wet) }
        addRoom(wet, to: &dry)
        finish(&dry)
        return (dry.left, dry.right)
    }
    // LAB
    nonisolated(unsafe) public static var labMelody = 0

    /// One voice that holds its notes and slides from each to the next, as a flute or a bow does.
    private static func sing(_ notes: [AgentTune.Note], isStrings: Bool, into dry: inout Stereo, room: inout [Float]) {
        let line = notes.sorted { $0.start < $1.start }, count = dry.left.count
        guard let first = line.first else { return }
        let block = 32, blocks = count / block + 2
        var pitch = [Float](repeating: 0, count: blocks), level = pitch, breath = pitch
        var at = 0, now = log2(440) + Double(first.pitch - 69) / 12, loud = 0.0
        let rise = isStrings ? 0.075 : 0.032, fall = isStrings ? 0.22 : 0.13, dt = Double(block) / rate
        for index in 0..<blocks {
            let time = Double(index) * dt
            while at + 1 < line.count, line[at + 1].start <= time { at += 1 }
            let note = line[at], age = time - note.start, isOn = age >= 0 && age < note.length + (isStrings ? 0.06 : 0.02)
            let wanted = log2(440) + Double(note.pitch - 69) / 12
            // From silence it starts on the note; from a note it slides there.
            if loud < 0.004 { now = wanted } else { now += (wanted - now) * (1 - exp(-dt / (isStrings ? 0.030 : 0.020))) }
            let share = age / max(0.2, note.length), swell = age < 0 ? 0 : 0.80 + 0.20 * sin(.pi * min(1, share * 1.15)) - 0.12 * max(0, share - 0.6)
            // Each new note is a new breath, or a new stroke, inside the same line.
            let tongue = age < 0 ? 1 : 1 - (isStrings ? 0.30 : 0.42) * exp(-age / 0.035)
            let target = isOn ? pow(note.velocity, 1.1) * swell * tongue : 0
            loud += (target - loud) * (1 - exp(-dt / (target > loud ? rise : fall)))
            let shake = max(0, min(1, (age - 0.20) / 0.35)) * (isStrings ? 11 : 13) / 1200
            pitch[index] = Float(now + shake * sin(2 * .pi * 5.1 * time))
            level[index] = Float(loud)
            breath[index] = Float(age >= 0 ? exp(-age / 0.05) : 0)
        }
        var left = [Float](repeating: 0, count: count), right = left
        if isStrings {
            // Six bows, none of them quite in tune with the others.
            let cents: [Double] = [-9, -5, -1.5, 2, 5.5, 8.5], places: [Float] = [0.15, 0.85, 0.35, 0.65, 0.95, 0.05]
            for bow in 0..<6 {
                var phase = Double(bow) * 0.161, low = Float(0), lower = Float(0)
                for index in 0..<count {
                    let spot = index / block, part = Float(index % block) / Float(block)
                    let loud = level[spot] + (level[spot + 1] - level[spot]) * part
                    guard loud > 0.0005 else { continue }
                    let drift = cents[bow] + 2 * sin(2 * .pi * (0.23 + 0.05 * Double(bow)) * Double(index) / rate)
                    let step = pow(2, Double(pitch[spot] + (pitch[spot + 1] - pitch[spot]) * part) + drift / 1200) / rate
                    phase += step
                    if phase >= 1 { phase -= 1 }
                    // A saw with its corner rounded off, so it has no tones that fold back.
                    var saw = 2 * phase - 1
                    if phase < step { let t = phase / step; saw -= t + t - t * t - 1 } else if phase > 1 - step { let t = (phase - 1) / step; saw -= t * t + t + t + 1 }
                    let open = min(0.42, 0.075 + 0.20 * loud)
                    low += (Float(saw) - low) * open
                    lower += (low - lower) * open
                    let sample = lower * loud * 0.12
                    left[index] += sample * (1 - places[bow])
                    right[index] += sample * places[bow]
                }
            }
        } else {
            var phase = 0.0, seed: UInt32 = 77, air = Float(0), thin = Float(0)
            for index in 0..<count {
                let spot = index / block, part = Float(index % block) / Float(block)
                let loud = level[spot] + (level[spot + 1] - level[spot]) * part
                guard loud > 0.0003 else { continue }
                phase += pow(2, Double(pitch[spot] + (pitch[spot + 1] - pitch[spot]) * part)) / rate
                if phase >= 1 { phase -= 1 }
                let turn = 2 * Double.pi * phase
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Float(Int32(bitPattern: seed)) / Float(Int32.max)
                air += (noise - air) * 0.25
                thin += (air - thin) * 0.06
                let tone = Float(sin(turn) + (0.10 + 0.22 * Double(loud)) * sin(2 * turn + 0.4) + 0.12 * Double(loud) * sin(3 * turn) + 0.03 * sin(4 * turn))
                let sample = (tone * 0.165 + (air - thin) * (0.009 + 0.042 * breath[spot])) * loud
                left[index] += sample * 0.74
                right[index] += sample * 0.68
            }
        }
        for index in 0..<count {
            dry.left[index] += left[index]
            dry.right[index] += right[index]
            room[index] += (left[index] + right[index]) * 0.42
        }
    }
    struct LabStereo { var left: [Float], right: [Float] }
    static func mixdown(_ tune: AgentTune, instrument: TuneInstrument, only: AgentTune.Voice? = nil) -> (LabStereo, [Float]) {
        let count = Int(tune.length * rate)
        var dry = Stereo(count), wet = [Float](repeating: 0, count: count)
        if labMelody % 2 == 1, only == .lead { sing(tune.notes.filter { $0.voice == .lead }, isStrings: labMelody == 3, into: &dry, room: &wet) } else {
        for note in tune.notes where only == nil || note.voice == only { play(note, instrument: instrument, into: &dry, room: &wet) } }
        var room = Stereo(count)
        addRoom(wet, to: &room)
        return (LabStereo(left: dry.left, right: dry.right), room.left)
    }
    nonisolated(unsafe) static var labKnock = 0
    static func labStem(_ tune: AgentTune, instrument: TuneInstrument, voices: [AgentTune.Voice], knock: Int = 0) -> Data {
        labKnock = knock
        defer { labKnock = 0 }
        let count = Int(tune.length * rate)
        var dry = Stereo(count), wet = [Float](repeating: 0, count: count)
        for note in tune.notes where voices.contains(note.voice) { play(note, instrument: instrument, into: &dry, room: &wet) }
        addRoom(wet, to: &dry)
        finish(&dry)
        var pcm = Data(count: count * 4)
        pcm.withUnsafeMutableBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for index in 0..<count { samples[2 * index] = Int16(dry.left[index] * 32_767); samples[2 * index + 1] = Int16(dry.right[index] * 32_767) }
        }
        return SoundSynthesizer.wrapWAV(pcm: pcm, sampleRate: 44_100, channels: 2, bitsPerSample: 16)
    }
    // END LAB

    private static let rate = Double(SoundSynthesizer.sampleRate)

    private struct Stereo {
        var left: [Float], right: [Float]
        init(_ count: Int) { (left, right) = ([Float](repeating: 0, count: count), [Float](repeating: 0, count: count)) }
    }

    // MARK: - Instruments

    /// One tone of a sound: how many times higher than the note, how loud, and how long it takes to fade to a third.
    private struct Tone {
        var ratio: Double, gain: Double, fade: Double
        init(_ ratio: Double, _ gain: Double, _ fade: Double) { (self.ratio, self.gain, self.fade) = (ratio, gain, fade) }
    }

    private struct Timbre {
        var tones: [Tone]
        /// Seconds until it is at its loudest, and to fade once it is let go.
        var attack: Double, release: Double
        /// How much a soft touch takes from the higher tones.
        var touch = 0.5
        /// Loudness, place between left (-1) and right (1), and how much of it the room hears.
        var gain: Double, pan: Double, room: Double
        /// Two strings a little apart, in cents.
        var spread = 0.0
        /// The slow beat of a vibraphone.
        var tremolo = 0.0
        /// The soft knock of a hammer.
        var knock = 0.0
    }

    private static func timbre(_ instrument: TuneInstrument) -> Timbre {
        switch instrument {
        case .felt:
            // A piano with felt between hammer and string: few high tones, and strings a little stiff.
            let tones = (1...8).map { n in
                let order = Double(n)
                return Tone(order * (1 + 0.00035 * order * order), [1, 0.62, 0.36, 0.22, 0.12, 0.07, 0.04, 0.022][n - 1], 1.5 / pow(order, 0.75))
            }
            return Timbre(tones: tones, attack: 0.005, release: 0.22, touch: 0.6, gain: 0.29, pan: -0.06, room: 0.30, spread: 1.6, knock: 0.05)
        case .vibes:
            return Timbre(tones: [Tone(1, 1, 1.9), Tone(2, 0.10, 0.9), Tone(4, 0.30, 0.6), Tone(10.1, 0.06, 0.09)], attack: 0.003, release: 0.35, touch: 0.6,
                          gain: 0.32, pan: 0.10, room: 0.32, tremolo: 0.16)
        case .harp:
            let tones = (1...9).map { n in
                let order = Double(n)
                return Tone(order, abs(sin(.pi * order * 0.29)) / pow(order, 1.25), 0.95 / pow(order, 0.9))
            }
            return Timbre(tones: tones, attack: 0.002, release: 0.4, touch: 0.6, gain: 0.34, pan: 0.16, room: 0.34, spread: 0.8)
        case .celesta:
            return Timbre(tones: [Tone(1, 1, 1.1), Tone(2, 0.22, 0.8), Tone(3.01, 0.07, 0.4), Tone(4.02, 0.14, 0.35), Tone(6.3, 0.03, 0.12)], attack: 0.002, release: 0.4,
                          touch: 0.6, gain: 0.28, pan: -0.12, room: 0.36)
        case .kalimba:
            return Timbre(tones: [Tone(1, 1, 0.85), Tone(2.01, 0.10, 0.4), Tone(5.4, 0.10, 0.10), Tone(8.9, 0.03, 0.05)], attack: 0.003, release: 0.35, touch: 0.5,
                          gain: 0.36, pan: 0.05, room: 0.30, knock: 0.04)
        }
    }

    private static let bell = Timbre(tones: [Tone(1, 1, 1.0), Tone(2.0, 0.28, 0.8), Tone(3.0, 0.10, 0.5), Tone(4.17, 0.09, 0.3)], attack: 0.004, release: 0.6, touch: 0.6,
                                     gain: 0.30, pan: 0.34, room: 0.5)
    private static let bass = Timbre(tones: [Tone(1, 1, 1.5), Tone(2, 0.55, 1.1), Tone(3, 0.24, 0.7), Tone(4, 0.09, 0.45)], attack: 0.012, release: 0.18, touch: 0.5,
                                     gain: 0.21, pan: 0, room: 0.08)

    private static func timbre(for voice: AgentTune.Voice, _ instrument: TuneInstrument) -> Timbre {
        switch voice {
        case .lead: return timbre(instrument)
        case .second:
            var other = timbre(instrument.partner)
            other.pan = 0.42
            return other
        case .harp:
            var harp = timbre(.harp)
            (harp.gain, harp.pan, harp.room) = (0.40, -0.18, 0.5)
            return harp
        case .bed, .under:
            var bed = timbre(.felt)
            (bed.gain, bed.pan, bed.touch, bed.room) = (voice == .under ? 0.26 : 0.19, voice == .under ? -0.1 : -0.22, 0.9, 0.34)
            return bed
        case .bell: return bell
        case .bass, .pad: return bass
        }
    }

    // MARK: - Playing

    private static func play(_ note: AgentTune.Note, instrument: TuneInstrument, into dry: inout Stereo, room: inout [Float]) {
        guard note.voice != .pad else { return pad(note, into: &dry, room: &room) }
        let sound = timbre(for: note.voice, instrument)
        let first = Int(note.start * rate), pitch = 440 * pow(2, Double(note.pitch - 69) / 12)
        // High strings are shorter, and fade sooner.
        let higher = pow(440 / pitch, 0.45), loud = sound.gain * pow(note.velocity, 1.3)
        let angle = (sound.pan + 1) * .pi / 4, held = note.length, end = min(dry.left.count, first + Int((held + sound.release * 4) * rate))
        guard first < end else { return }
        var mono = [Float](repeating: 0, count: end - first)
        for tone in sound.tones where labKnock != 1 {
            let frequency = pitch * tone.ratio
            guard frequency < 9_000 else { continue }
            let dim = pow(note.velocity, sound.touch * (tone.ratio - 1) * 0.5), fade = tone.fade * higher
            for side in sound.spread > 0 ? [-1.0, 1.0] : [0] {
                ring(frequency * pow(2, side * sound.spread / 1200), gain: loud * tone.gain * dim * (side == 0 ? 1 : 0.5), fade: fade, into: &mono)
            }
        }
        if sound.knock > 0, labKnock != 2 {
            // The wood behind it: a tone too short to have a pitch.
            ring(190, gain: loud * sound.knock * 4, fade: 0.018, into: &mono)
        }
        let attack = Int(sound.attack * rate), letGo = Int(held * rate), soft = exp(-1 / (sound.release * rate))
        for index in 0..<min(attack, mono.count) { mono[index] *= Float(0.5 - 0.5 * cos(.pi * Double(index) / Double(attack))) }
        if sound.tremolo > 0 {
            for index in mono.indices { mono[index] *= Float(1 - sound.tremolo * (0.5 - 0.5 * cos(2 * .pi * 4.6 * Double(index) / rate))) }
        }
        var open = 1.0
        for index in min(letGo, mono.count)..<mono.count {
            open *= soft
            mono[index] *= Float(open)
        }
        // What is cut off fades within 10 ms.
        let tail = min(441, mono.count)
        for index in 0..<tail { mono[mono.count - 1 - index] *= Float(index) / Float(tail) }
        mix(mono, at: first, left: cos(angle), right: sin(angle), send: sound.room, into: &dry, room: &room)
    }

    /// Adds one fading sine. It turns points on a circle that shrinks, eight at a time, so no sample needs a sine of its own.
    private static func ring(_ frequency: Double, gain: Double, fade: Double, into mono: inout [Float]) {
        let turn = 2 * .pi * frequency / rate, shrink = -1 / (fade * rate)
        var x = SIMD8<Float>(), y = SIMD8<Float>()
        for lane in 0..<8 {
            let size = gain * exp(shrink * Double(lane))
            (x[lane], y[lane]) = (Float(size * cos(turn * Double(lane))), Float(size * sin(turn * Double(lane))))
        }
        let cosine = Float(cos(8 * turn) * exp(8 * shrink)), sine = Float(sin(8 * turn) * exp(8 * shrink))
        // It is over once it is 70 dB down.
        let count = min(mono.count, Int(fade * 8 * rate)) / 8
        mono.withUnsafeMutableBytes { out in
            for block in 0..<count {
                let place = block * 32
                out.storeBytes(of: out.loadUnaligned(fromByteOffset: place, as: SIMD8<Float>.self) + y, toByteOffset: place, as: SIMD8<Float>.self)
                (x, y) = (x * cosine - y * sine, x * sine + y * cosine)
            }
        }
    }

    /// A chord that breathes in and out behind the rest.
    private static func pad(_ note: AgentTune.Note, into dry: inout Stereo, room: inout [Float]) {
        let first = Int(note.start * rate), rise = 0.5, fall = 0.9
        let count = min(dry.left.count - first, Int((note.length + fall) * rate))
        guard count > 0 else { return }
        let pitch = 440 * pow(2, Double(note.pitch - 69) / 12)
        for (cents, pan) in [(-5.0, -0.7), (4.0, 0.7)] {
            var mono = [Float](repeating: 0, count: count)
            for order in 1...5 {
                let frequency = pitch * Double(order) * pow(2, cents / 1200)
                ring(frequency, gain: 0.034 * note.velocity / pow(Double(order), 1.9), fade: 1e6, into: &mono)
            }
            let up = min(count, Int(rise * rate)), down = min(count, Int(fall * rate))
            for index in 0..<up { mono[index] *= Float(0.5 - 0.5 * cos(.pi * Double(index) / Double(up))) }
            for index in 0..<down { mono[count - 1 - index] *= Float(0.5 - 0.5 * cos(.pi * Double(index) / Double(down))) }
            let angle = (pan + 1) * .pi / 4
            mix(mono, at: first, left: cos(angle), right: sin(angle), send: 0.4, into: &dry, room: &room)
        }
    }

    private static func mix(_ mono: [Float], at first: Int, left: Double, right: Double, send: Double, into dry: inout Stereo, room: inout [Float]) {
        let (left, right, send) = (Float(left), Float(right), Float(send)), count = mono.count
        mono.withUnsafeBufferPointer { mono in
            dry.left.withUnsafeMutableBufferPointer { out in for index in 0..<count { out[first + index] += mono[index] * left } }
            dry.right.withUnsafeMutableBufferPointer { out in for index in 0..<count { out[first + index] += mono[index] * right } }
            room.withUnsafeMutableBufferPointer { out in for index in 0..<count { out[first + index] += mono[index] * send } }
        }
    }

    // MARK: - The room

    /// Eight echoes that feed each other, each a little darker every time it comes back.
    private static func addRoom(_ input: [Float], to dry: inout Stereo) {
        let lengths = [1557, 1789, 2053, 2311, 2617, 2903, 3203, 3541], smears = [142, 107, 379, 277], seconds = 2.1
        // All lines lie one after the other in one piece of memory.
        let starts = lengths.indices.map { lengths[..<$0].reduce(0, +) }, smearStarts = smears.indices.map { smears[..<$0].reduce(0, +) }
        let gains = lengths.map { Float(pow(10, -3 * Double($0) / rate / seconds)) }
        // The walls answer after 18 ms, so the notes stay clear.
        let before = Int(0.018 * rate)
        var lines = [Float](repeating: 0, count: lengths.reduce(0, +)), smeared = [Float](repeating: 0, count: smears.reduce(0, +))
        var places = [Int](repeating: 0, count: 8), smearPlaces = [Int](repeating: 0, count: 4)
        var dark = [Float](repeating: 0, count: 8), heard = dark, low = Float(0)
        input.withUnsafeBufferPointer { input in
        lines.withUnsafeMutableBufferPointer { lines in
        smeared.withUnsafeMutableBufferPointer { smeared in
        dark.withUnsafeMutableBufferPointer { dark in
        heard.withUnsafeMutableBufferPointer { heard in
        dry.left.withUnsafeMutableBufferPointer { left in
        dry.right.withUnsafeMutableBufferPointer { right in
            for index in before..<input.count {
                var source = input[index - before]
                // Low notes would fill the room with mud.
                low += (source - low) * 0.022
                source -= low * 0.8
                // A struck note comes off the walls as a soft cloud and not as a row of knocks.
                for smear in 0..<4 {
                    let at = smearStarts[smear] + smearPlaces[smear], old = smeared[at], new = source - 0.68 * old
                    smeared[at] = new
                    source = old + 0.68 * new
                    smearPlaces[smear] = smearPlaces[smear] + 1 == smears[smear] ? 0 : smearPlaces[smear] + 1
                }
                var sum = Float(0)
                for line in 0..<8 {
                    dark[line] += (lines[starts[line] + places[line]] - dark[line]) * 0.42
                    heard[line] = dark[line] * gains[line]
                    sum += heard[line]
                }
                sum *= 0.25
                for line in 0..<8 {
                    lines[starts[line] + places[line]] = source * 0.42 + heard[line] - sum
                    places[line] = places[line] + 1 == lengths[line] ? 0 : places[line] + 1
                }
                left[index] += heard[0] + heard[2] - heard[4] + heard[6]
                right[index] += heard[1] + heard[3] - heard[5] + heard[7]
            }
        }}}}}}}
    }

    /// The same loudness for every tune, no louder than a sound file can hold, and silence at its end.
    private static func finish(_ sound: inout Stereo) {
        // Loudness goes by the louder half of the moments, so a tune with a long breath in it is not turned up.
        let block = Int(rate * 0.4), count = sound.left.count
        var energies: [Double] = [], low = Float(0)
        for start in stride(from: 0, to: max(1, count - block), by: block) {
            var energy = Float(0)
            for index in start..<min(count, start + block) {
                // The ear, and a small speaker, hear little of the bass.
                let both = sound.left[index] + sound.right[index]
                low += (both - low) * 0.03
                energy += (both - low) * (both - low)
            }
            energies.append(Double(energy) / Double(4 * block))
        }
        let loud = energies.sorted().suffix(max(1, energies.count / 2))
        let level = (loud.reduce(0, +) / Double(loud.count)).squareRoot()
        let gain = Float((labKnock == 1 ? 0.015 : 0.10) / max(level, 1e-6)), fade = Int(rate * 1.2)
        for index in 0..<count {
            let end = min(1, Float(count - 1 - index) / Float(fade)), shut = end * end * (3 - 2 * end)
            sound.left[index] = limited(sound.left[index] * gain) * shut
            sound.right[index] = limited(sound.right[index] * gain) * shut
        }
    }

    /// Leaves everything below two thirds as it is, and bends what is above so that it never reaches one.
    private static func limited(_ sample: Float) -> Float {
        let size = abs(sample), knee: Float = 0.66
        guard size > knee else { return sample }
        return (sample < 0 ? -1 : 1) * (knee + (0.97 - knee) * tanh((size - knee) / (0.97 - knee)))
    }
}
