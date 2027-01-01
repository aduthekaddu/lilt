import Foundation

/// A turn as a short piece of music. Each kept call is one note, in the order it happened: a taller bar is a
/// higher note, a long wait is a held breath, a failure leans on the next note until something works again,
/// and a turn that ends well comes home. Under them a soft bed keeps time, so three calls are music too.
/// The same turn always gives the same tune.
public struct AgentTune: Equatable, Sendable {
    public enum Voice: Int, Sendable, CaseIterable {
        /// The piano plays the agent, and the strings play the agents working for it.
        case lead, second
        /// What a call adds under its own note: the chord of a command, the octave of a large change.
        case under
        /// Reading and searching: a broken chord under the tune.
        case harp
        case bell, bed, pad, bass
    }

    public struct Note: Equatable, Sendable {
        public var voice: Voice
        /// Seconds.
        public var start: TimeInterval, length: TimeInterval
        /// A MIDI note number.
        public var pitch: Int
        /// 0...1
        public var velocity: Double
    }

    /// A call in the picture of the tune. It lights up while its note sounds.
    public struct Bar: Equatable, Sendable, Identifiable {
        public var id: Int
        public var work: AgentWork
        public var isFailed: Bool, isHelper: Bool
        /// 0...1: how much it did, as in the score.
        public var weight: Double
        /// 0...1: how high its note is among those of the tune.
        public var height: Double
        public var start: TimeInterval, length: TimeInterval
    }

    public let notes: [Note]
    public let bars: [Bar]
    /// Seconds from one beat to the next.
    public let beat: TimeInterval
    /// When the last chord comes, and when it has faded.
    public let home: TimeInterval, length: TimeInterval
    /// The last two measures can begin in the gap between calls.
    private let lastPhrase: TimeInterval
    public let ending: AgentRun.Ending
    /// The tonic, 0...11 from C.
    public let key: Int

    public init?(_ run: AgentRun, ending: AgentRun.Ending) {
        guard !run.beats.isEmpty else { return nil }
        var writer = TuneWriter(run, ending: ending)
        self = writer.write()
    }

    init(notes: [Note], bars: [Bar], beat: TimeInterval, home: TimeInterval, length: TimeInterval, ending: AgentRun.Ending, key: Int, lastPhrase: TimeInterval = 0) {
        (self.notes, self.bars, self.beat, self.home, self.length, self.ending, self.key) = (notes, bars, beat, home, length, ending, key)
        self.lastPhrase = lastPhrase
    }

    /// Its last two measures and the chord they lead to. The bars before them count as played.
    public var lastBars: AgentTune {
        guard lastPhrase > 0 else { return self }
        // A player can strike the first note a little early.
        return AgentTune(notes: notes.filter { $0.start >= lastPhrase - 0.02 }.map { var note = $0; note.start = max(0, note.start - lastPhrase); return note },
                         bars: bars.map { var bar = $0; bar.start -= lastPhrase; return bar },
                         beat: beat, home: home - lastPhrase, length: length - lastPhrase, ending: ending, key: key)
    }

    /// The bar that sounds at this time, or sounded last.
    public func bar(at time: TimeInterval) -> Int? { bars.lastIndex { $0.start <= time } }
}

/// The same numbers in the same order for the same turn.
struct TuneDice {
    private var state: UInt64

    init(_ run: AgentRun) {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for beat in run.beats {
            let kind = UInt64(AgentWork.allCases.firstIndex(of: beat.work) ?? 0)
            for part in [kind, UInt64(beat.weight * 20), beat.isFailed ? 1 : 0, UInt64(min(20, log2(1 + beat.time)))] { hash = (hash ^ part) &* 0x100_0000_01B3 }
        }
        state = hash
    }

    /// 0..<1
    mutating func roll() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }

    mutating func pick<T>(_ all: [T]) -> T { all[min(all.count - 1, Int(roll() * Double(all.count)))] }
}

/// A chord as steps above the tonic.
private struct TuneChord {
    let bass: Int
    /// The three notes that make the chord, and one that colours it.
    let tones: [Int], colour: Int
    /// The seven notes a melody may use over it.
    var scale = [0, 2, 4, 5, 7, 9, 11]

    static let one = TuneChord(bass: 0, tones: [0, 4, 7], colour: 2)
    static let oneOverThree = TuneChord(bass: 4, tones: [0, 4, 7], colour: 2)
    static let two = TuneChord(bass: 2, tones: [2, 5, 9], colour: 0)
    static let three = TuneChord(bass: 4, tones: [4, 7, 11], colour: 2)
    static let four = TuneChord(bass: 5, tones: [5, 9, 0], colour: 4)
    static let minorFour = TuneChord(bass: 5, tones: [5, 8, 0], colour: 2, scale: [0, 2, 4, 5, 7, 8, 11])
    static let five = TuneChord(bass: 7, tones: [7, 11, 2], colour: 9)
    static let fiveOverSeven = TuneChord(bass: 11, tones: [7, 11, 2], colour: 9)
    static let open = TuneChord(bass: 7, tones: [7, 0, 2], colour: 9)
    static let six = TuneChord(bass: 9, tones: [9, 0, 4], colour: 7)

    func holds(_ pitch: Int, tonic: Int) -> Bool { tones.contains(step(pitch, tonic)) }
    func isColour(_ pitch: Int, tonic: Int) -> Bool { colour == step(pitch, tonic) }
    func isInScale(_ pitch: Int, tonic: Int) -> Bool { scale.contains(step(pitch, tonic)) }
    private func step(_ pitch: Int, _ tonic: Int) -> Int { ((pitch - tonic) % 12 + 12) % 12 }
}

private struct TuneWriter {
    /// Sixteenths in half a measure, in a measure of four beats, and in a phrase of two measures.
    static let half = 8, measure = 16, phrase = 32
    /// The last chord has time to fade within the twenty seconds of the tune.
    static let fade: TimeInterval = 4.2
    /// The most calls in one phrase. A turn has at most 64 of them, in four.
    static let fullest = 20
    static let leadRange = 64...84, harpRange = 57...79

    /// How a phrase moves as a whole, before its bars pull at it.
    enum Shape: CaseIterable {
        case arch, rise, fall, wave

        /// Steps above or below the middle, at a place 0...1 in the phrase.
        func lean(_ place: Double) -> Double {
            switch self {
            case .arch: 7 * sin(.pi * min(1, place * 0.8 + 0.1)) - 3
            case .rise: 7 * place - 3
            case .fall: 4 - 7 * place
            case .wave: 4 * sin(2 * .pi * place)
            }
        }
    }

    let beats: [AgentRun.Beat]
    let ending: AgentRun.Ending
    let measures: Int
    let tempo: Double
    let tonic: Int
    /// One for each half measure.
    let chords: [TuneChord]
    /// How much of the turn failed.
    let trouble: Double
    var dice: TuneDice

    var slots: [Int] = []
    var isLead: [Bool] = []
    var pitches: [Int] = []
    var notes: [AgentTune.Note] = []

    init(_ run: AgentRun, ending: AgentRun.Ending) {
        beats = run.beats
        self.ending = ending
        dice = TuneDice(run)
        measures = switch beats.count { case ...8: 2; case ...22: 4; case ...40: 6; default: 8 }
        // Quick work is a quicker tune.
        let pace = beats.map(\.time).sorted()[beats.count / 2]
        let natural = min(108, max(80 + 2.2 * Double(measures), 108 - 6 * log2(max(1, pace) / 3))).rounded()
        let end = measures * Self.measure
        let minimum = Self.beatCount(to: end, end: end) * 60 / (20 - Self.fade)
        tempo = max(natural, minimum.rounded(.up))
        // From G below middle C up to F sharp, so every key lies well for the same instruments.
        tonic = 55 + dice.pick([0, 1, 3, 5, 7, 8, 10])
        trouble = Double(beats.count(where: \.isFailed)) / Double(beats.count)
        chords = Self.harmony(measures: measures, trouble: trouble, ending: ending, &dice)
    }

    mutating func write() -> AgentTune {
        place()
        chooseLeads()
        sing()
        playCalls()
        joinUp()
        bringStrings()
        playBed()
        playPad()
        playBass()
        let home = time(measures * Self.measure)
        comeHome(at: home)
        let low = pitches.min() ?? 60, span = Double(max(7, (pitches.max() ?? 72) - low))
        let bars = beats.indices.map { index in
            let start = time(slots[index]), end = index + 1 < beats.count ? time(slots[index + 1]) : home
            return AgentTune.Bar(id: index, work: beats[index].work, isFailed: beats[index].isFailed, isHelper: beats[index].isHelper, weight: beats[index].weight,
                                 height: Double(pitches[index] - low) / span, start: start, length: end - start)
        }
        return AgentTune(notes: notes.sorted { ($0.start, $0.voice.rawValue, $0.pitch) < ($1.start, $1.voice.rawValue, $1.pitch) }, bars: bars,
                         beat: 60 / tempo, home: home, length: home + Self.fade, ending: ending, key: tonic % 12,
                         lastPhrase: time(measures * Self.measure - Self.phrase))
    }

    // MARK: - Time

    /// The last beats before the final chord take a little longer.
    private static func beatCount(to slot: Int, end: Int) -> Double {
        let slow = Double(max(0, slot - (end - 6)))
        return (Double(slot) + slow * (slow + 1) / 2 * 0.05) / 4
    }

    private func time(_ slot: Int) -> TimeInterval {
        Self.beatCount(to: slot, end: measures * Self.measure) * (60 / tempo)
    }

    /// Finds each call its place in the measure. The longer it took, the longer the breath before it.
    private mutating func place() {
        let median = max(1, beats.map(\.time).sorted()[beats.count / 2])
        var units = 0.0
        let room = beats.enumerated().map { index, beat -> Double in
            if index > 0 { units += 1 + min(3, max(0, log2(beat.time / median) - 1)) }
            return units
        }
        let scale = Double(measures * Self.measure) / (units + 1)
        let targets = room.map { $0 * scale }, last = measures / 2 - 1
        // Many quick calls beside a few long ones would fall into one phrase. It takes most of them, and the others go on.
        var phrases: [Int] = []
        for (index, target) in targets.enumerated() {
            let wanted = max(Int(target) / Self.phrase, index < Self.fullest ? 0 : phrases[index - Self.fullest] + 1)
            phrases.append(min(wanted, last - (targets.count - 1 - index) / Self.fullest))
        }
        var earlier: Set<Int> = []
        slots = []
        for phrase in 0...last {
            let start = phrase * Self.phrase, mine = targets.indices.filter { phrases[$0] == phrase }
            guard !mine.isEmpty else { continue }
            let placed = places(mine.map { min(Double(Self.phrase - 1), max(0, targets[$0] - Double(start))) }, of: mine.map { beats[$0] }, like: earlier)
            slots += placed.map { $0 + start }
            earlier = Set(placed)
        }
    }

    /// The cheapest places in one phrase, in order: near where they happened, on the beat for what matters, and
    /// where the phrase before had its notes.
    private func places(_ targets: [Double], of beats: [AgentRun.Beat], like earlier: Set<Int>) -> [Int] {
        let size = Self.phrase
        var cost = [Double](repeating: .infinity, count: size), from: [[Int]] = []
        for index in targets.indices {
            var next = [Double](repeating: .infinity, count: size), back = [Int](repeating: -1, count: size)
            for slot in index..<(size - (targets.count - 1 - index)) {
                let away = Double(slot) - targets[index]
                let own = 0.05 * away * away + metre(slot, beats[index]) - (earlier.contains(slot) ? 0.8 : 0)
                guard index > 0 else { next[slot] = own; continue }
                for last in (index - 1)..<slot where cost[last] < .infinity {
                    let gap = slot - last, isLight = beats[index].isLight && beats[index - 1].isLight
                    var step = gap == 1 ? (isLight ? 0.5 : 1.6) : gap % 2 == 1 ? 0.8 : 0
                    if beats[index - 1].isFailed, gap < 3 { step += 0.8 }
                    if cost[last] + own + step < next[slot] { (next[slot], back[slot]) = (cost[last] + own + step, last) }
                }
            }
            cost = next
            from.append(back)
        }
        var slot = cost.indices.min { cost[$0] < cost[$1] } ?? 0
        var result = [slot]
        for index in targets.indices.dropFirst().reversed() {
            slot = from[index][slot]
            result.append(slot)
        }
        return result.reversed()
    }

    private func metre(_ slot: Int, _ beat: AgentRun.Beat) -> Double {
        let place = slot % Self.measure
        if beat.isFailed { return place % 8 == 0 ? 0 : place % 4 == 0 ? 0.2 : place % 2 == 0 ? 0.9 : 2.6 }
        if beat.isLight { return place % 2 == 0 ? 0.15 : 0.9 }
        return place == 0 ? 0 : place % 8 == 0 ? 0.1 : place % 4 == 0 ? 0.3 : place % 2 == 0 ? 0.6 : 2.4
    }

    // MARK: - Harmony

    /// Four measures that turn round, and a last one that wants to go home.
    private static func harmony(measures: Int, trouble: Double, ending: AgentRun.Ending, _ dice: inout TuneDice) -> [TuneChord] {
        let smooth: [[TuneChord]] = [
            [.one, .six, .four, .five], [.one, .three, .four, .five], [.one, .fiveOverSeven, .six, .four],
            [.four, .oneOverThree, .two, .five], [.one, .four, .six, .five],
        ]
        let rough: [[TuneChord]] = [[.six, .four, .one, .five], [.six, .two, .four, .five], [.six, .three, .four, .one], [.two, .six, .four, .five]]
        let hard: [[TuneChord]] = [[.six, .three, .four, .minorFour], [.six, .four, .two, .open], [.two, .six, .four, .minorFour]]
        let bank = trouble >= 0.25 ? hard : trouble > 0.04 ? rough : smooth
        let round = dice.pick(bank)
        // What leads home: a dominant after an easy turn, and the sadder way round after a hard one.
        let last: [TuneChord] = ending != .done ? [.open, .open] : trouble >= 0.12 ? [.four, .minorFour] : [.open, .five]
        let before: [TuneChord] = switch measures {
        case 2: [round[0]]
        case 4: Array(round.prefix(3))
        case 6: round + [trouble > 0.04 ? .two : .four]
        // The second time round starts elsewhere, so the tune goes somewhere before it comes back.
        default: round + [trouble > 0.04 ? .four : .six, round[1].bass == 5 ? .one : .four, .two]
        }
        return before.flatMap { [$0, $0] } + last
    }

    private func chord(at slot: Int) -> TuneChord { chords[min(chords.count - 1, slot / Self.half)] }

    // MARK: - Melody

    /// Which calls sing. The others are the broken chord under them.
    private mutating func chooseLeads() {
        isLead = beats.indices.map { !beats[$0].isLight || beats[$0].isFailed || ($0 > 0 && beats[$0 - 1].isFailed) }
        // A phrase of nothing but reading sings the notes on its beats.
        for phrase in 0..<measures / 2 {
            let mine = slots.indices.filter { slots[$0] / Self.phrase == phrase }
            for strength in [8, 4, 2] {
                for index in mine where mine.count(where: { isLead[$0] }) < min(4, mine.count) && slots[index] % strength == 0 { isLead[index] = true }
            }
        }
    }

    private mutating func sing() {
        pitches = [Int](repeating: tonic + 12, count: beats.count)
        var earlier: [Int] = [], last: [Int] = []
        // The first phrase says it, the second says it again, the third goes elsewhere and the last comes back.
        let first = dice.pick(Shape.allCases), other = dice.pick(Shape.allCases.filter { $0 != first })
        for phrase in 0..<measures / 2 {
            let mine = slots.indices.filter { isLead[$0] && slots[$0] / Self.phrase == phrase }
            guard !mine.isEmpty else { continue }
            let isTurn = phrase == 2 && measures == 8
            let line = melody(mine, shape: isTurn ? other : first, after: last, like: isTurn ? [] : earlier, isLast: phrase == measures / 2 - 1)
            for (index, pitch) in zip(mine, line) { pitches[index] = pitch }
            earlier = line
            last = Array((last + line).suffix(2))
        }
        lookAround()
    }

    /// Reading and searching lead up to what comes of them: broken chords that climb to the next note that sings.
    private mutating func lookAround() {
        var index = 0
        while index < beats.count {
            guard !isLead[index] else { index += 1; continue }
            let end = isLead[index...].firstIndex(of: true) ?? beats.count
            // After the last note that sings they come down from it.
            var pitch = end < beats.count ? pitches[end] : index > 0 ? pitches[index - 1] : tonic + 12
            let steps = end - index
            for back in 0..<steps {
                let call = end < beats.count ? end - 1 - back : index + back
                // Down three, up two, and so on, so a long search is a wave and not a ladder.
                pitch = neighbour(of: pitch, over: chord(at: slots[call]), isAbove: back % 5 > 2)
                pitches[call] = pitch
            }
            index = end
        }
    }

    /// The next note of the chord above or below.
    private func neighbour(of pitch: Int, over chord: TuneChord, isAbove: Bool) -> Int {
        let all = Self.harpRange.filter { $0 != pitch && (chord.holds($0, tonic: tonic) || chord.isColour($0, tonic: tonic)) }
        let below = all.last { $0 < pitch - 1 }, above = all.first { $0 > pitch + 1 }
        return (isAbove ? above ?? below : below ?? above) ?? pitch
    }

    /// The line that costs least of all that these calls could sing: near the heights of their bars, on notes of the
    /// chord where it counts, in steps more than in leaps, and shaped like the phrase before it.
    private mutating func melody(_ calls: [Int], shape: Shape, after last: [Int], like earlier: [Int], isLast: Bool) -> [Int] {
        let choices = calls.map { call in Self.leadRange.filter { chord(at: slots[call]).isInScale($0, tonic: tonic) } }
        // What each note costs by itself, with a little chance, so that two like turns do not sing the same.
        var own = zip(calls, choices).enumerated().map { order, pair in
            pair.1.map { pitch in
                let isEnd = order == calls.count - 1
                return fit(pitch, pair.0, lean: shape.lean(Double(slots[pair.0] % Self.phrase) / Double(Self.phrase)), isEnd: isEnd, isLast: isLast && isEnd) + dice.roll() * 0.5
            }
        }
        if let before = last.last { for (index, pitch) in choices[0].enumerated() { own[0][index] += 0.6 * leap(from: before, to: pitch) } }
        func lightest(_ all: [Double]) -> Int { all.indices.min { all[$0] < all[$1] } ?? 0 }
        guard calls.count > 1 else { return [choices[0][lightest(own[0])]] }

        /// What it costs to go from one note to the next.
        func step(_ order: Int, from: Int, to: Int) -> Double {
            var cost = leap(from: from, to: to)
            if beats[calls[order - 1]].isFailed, calls[order - 1] == calls[order] - 1 {
                // What went wrong leans on the next note: down by a step once it works, and further up if it does not.
                let fall = from - to
                cost = beats[calls[order]].isFailed ? (fall < 0 && fall >= -5 ? 0.3 * Double(-fall - 1) : 2.5) : fall == 1 || fall == 2 ? 0 : 5
            }
            if order < earlier.count { cost += 0.12 * Double(min(6, abs((to - from) - (earlier[order] - earlier[order - 1])))) }
            return cost
        }

        // Every pair of a note and the one before it, so a leap can be followed by a step back. A pair is at `to * width + middle`.
        var cost = choices[1].enumerated().flatMap { to, pitch in choices[0].enumerated().map { from, old in own[0][from] + own[1][to] + step(1, from: old, to: pitch) } }
        var from: [[Int]] = []
        for order in calls.indices.dropFirst(2) {
            let old = choices[order - 2], middles = choices[order - 1]
            var next: [Double] = [], back: [Int] = []
            for (to, pitch) in choices[order].enumerated() {
                for (middle, between) in middles.enumerated() {
                    let now = pitch - between, base = own[order][to] + step(order, from: between, to: pitch)
                    var best = Double.infinity, first = 0
                    for (index, start) in old.enumerated() {
                        let before = between - start
                        var total = cost[middle * old.count + index]
                        if abs(before) > 4, before * now >= 0 { total += 0.9 }
                        if before == 0, now == 0 { total += 2.5 }
                        // Back and forth between two notes says nothing new.
                        if start == pitch, before != 0 { total += abs(before) < 3 ? 0.9 : 0.4 }
                        if total < best { (best, first) = (total, index) }
                    }
                    next.append(base + best)
                    back.append(first)
                }
            }
            cost = next
            from.append(back)
        }
        let end = lightest(cost), width = choices[calls.count - 2].count
        var (to, middle) = (end / width, end % width), line: [Int] = []
        for order in calls.indices.dropFirst(2).reversed() {
            line.append(choices[order][to])
            (to, middle) = (middle, from[order - 2][to * choices[order - 1].count + middle])
        }
        return Array((line + [choices[1][to], choices[0][middle]]).reversed())
    }

    /// What a note costs by itself, whatever comes before it.
    private func fit(_ pitch: Int, _ call: Int, lean: Double, isEnd: Bool, isLast: Bool) -> Double {
        let chord = chord(at: slots[call]), place = slots[call] % Self.measure, beat = beats[call]
        let low = Double(Self.leadRange.lowerBound), high = Double(Self.leadRange.upperBound)
        let target = low + (high - low) * (0.3 + 0.4 * min(1, max(0, (beat.weight - 0.24) / 0.76))) + lean
        var cost = 0.016 * (Double(pitch) - target) * (Double(pitch) - target)
        let isTone = chord.holds(pitch, tonic: tonic), isColour = chord.isColour(pitch, tonic: tonic)
        // A half step above a note of the chord is the one that hurts.
        let hurts = !isTone && chord.holds(pitch - 1, tonic: tonic)
        if beat.isFailed {
            // The half step leans hardest.
            cost += isTone ? 5 : hurts ? 0 : chord.holds(pitch - 2, tonic: tonic) ? 1.2 : 4
            return cost
        }
        if !isTone { cost += (isColour ? 0.35 : place % 8 == 0 ? 3 : place % 4 == 0 ? 1.8 : 0.8) + (hurts ? 1.4 : 0) }
        // The pad holds the colour of the chord, and rubs against its neighbours.
        if chord.isColour(pitch - 1, tonic: tonic) || chord.isColour(pitch + 1, tonic: tonic) { cost += 0.7 }
        if isEnd, !isTone { cost += 1.6 }
        // The note before home is one that has only a step to go.
        if isLast { cost += 0.4 * Double(home(near: pitch).distance) }
        return cost
    }

    private func leap(from: Int, to: Int) -> Double {
        switch abs(to - from) {
        case 0: 0.9
        case 1, 2: 0
        case 3, 4: 0.3
        case 5: 0.55
        case 7: 0.9
        case 8, 9: 1.6
        case 12: 1.5
        default: abs(to - from) == 6 || abs(to - from) < 12 ? 3.5 : 5
        }
    }

    // MARK: - Playing it

    /// Softer at the start, fullest after two thirds, and calm again at home.
    private func swell(_ slot: Int) -> Double {
        let share = Double(slot) / Double(measures * Self.measure)
        return 0.78 + 0.22 * sin(.pi * min(1, pow(share, 1.3) * 0.78 + 0.1))
    }

    private mutating func add(_ voice: AgentTune.Voice, at start: TimeInterval, for length: TimeInterval, _ pitch: Int, _ velocity: Double) {
        let isSteady = voice == .bass || voice == .pad
        let late = isSteady ? 0 : (dice.roll() - 0.5) * 0.012, touch = isSteady ? 1 : 0.93 + 0.14 * dice.roll()
        notes.append(AgentTune.Note(voice: voice, start: max(0, start + late), length: length, pitch: pitch, velocity: min(1, max(0.02, velocity * touch))))
    }

    private mutating func playCalls() {
        let end = measures * Self.measure
        for index in beats.indices {
            let beat = beats[index], slot = slots[index], start = time(slot), chord = chord(at: slot), swell = swell(slot)
            let voice: AgentTune.Voice = beat.isHelper ? .second : .lead, pitch = pitches[index]
            guard isLead[index] else {
                let ring = time(min(end, slot + 8)) - start
                add(.harp, at: start, for: ring, pitch, 0.44 * swell)
                // One look by itself is a small chord rolled up to its note. A single string would stand out as a wrong key.
                if !isInRun(index) {
                    var tone = pitch
                    for order in 1...2 {
                        tone = neighbour(of: tone, over: chord, isAbove: false)
                        if tone < pitch { add(.harp, at: max(0, start - 0.075 * Double(order)), for: ring, tone, 0.34 * swell) }
                    }
                }
                if beat.work == .search { add(.bell, at: start, for: 0.7, pitch + 12, 0.2 * swell) }
                continue
            }
            // A note sings until the same player's next one, but no longer than a breath, which a bow has more of.
            let next = slots.indices.first { $0 > index && isLead[$0] && beats[$0].isHelper == beat.isHelper }.map { slots[$0] } ?? end
            let length = time(min(next, slot + (beat.isHelper ? 20 : 12))) - start + 0.05
            let loud = (beat.isLight ? 0.6 : 0.62 + 0.3 * beat.weight) * swell
            if beat.isFailed {
                add(voice, at: start, for: length, pitch, 0.78 * swell)
                // The other half of the clash, low and short.
                add(.bed, at: start, for: 0.9, pitch - 13 + (chord.holds(pitch - 1, tonic: tonic) ? 0 : -1), 0.42 * swell)
                continue
            }
            add(voice, at: start, for: length, pitch, loud)
            let below = Array((pitch - 10...pitch - 3).filter { chord.holds($0, tonic: tonic) }.suffix(2).reversed())
            switch beat.work {
            case .run:
                // A command is a small chord, strummed up to its note.
                for (order, tone) in below.enumerated() { add(.under, at: max(0, start - 0.022 * Double(order + 1)), for: length, tone, loud * 0.55) }
            case .delegate:
                // It calls the strings in.
                if let tone = below.first { add(.second, at: start, for: length + 0.6, tone, loud * 0.6) }
            case .browse:
                for (order, share) in [0.42, 0.24].enumerated() { add(.bell, at: start + 60 / tempo * 0.75 * Double(order), for: 0.8, pitch + 12, share * swell) }
            case .plan:
                for (order, tone) in below.reversed().enumerated() { add(.harp, at: start - 0.07 * Double(2 - order), for: length, tone, 0.4 * swell) }
            case .edit where beat.weight > 0.75:
                add(.under, at: start, for: length, pitch - 12, loud * 0.5)
            default: break
            }
        }
    }

    /// Joins the piano's notes into a line, as a player's hand does: small steps walk into the next note, a second
    /// note sounds under each, and the pedal lets one ring into the next. Struck one by one they were only keys.
    private mutating func joinUp() {
        let line = notes.filter { $0.voice == .lead }.sorted { $0.start < $1.start }, eighth = 30 / tempo
        let taken = Set(slots), leans = Set(beats.indices.filter { beats[$0].isFailed }.map { slots[$0] })
        func slot(_ time: TimeInterval) -> Int { min(measures * Self.measure - 1, max(0, Int((time / (eighth / 2)).rounded()))) }
        for (note, next) in zip(line, line.dropFirst()) where !leans.contains(slot(note.start)) {
            let gap = next.start - note.start, end = slot(next.start), chord = chord(at: end - 2), isUp = next.pitch >= note.pitch
            guard gap > eighth * 1.7 else { continue }
            let near = (next.pitch - 7...next.pitch + 7).filter { chord.isInScale($0, tonic: tonic) && (isUp ? $0 < next.pitch : $0 > next.pitch) }
            let count = gap > eighth * 3.2 ? 2 : 1, steps = isUp ? Array(near.suffix(count)) : near.prefix(count).reversed()
            for (order, pitch) in steps.enumerated() where pitch != note.pitch && !taken.contains(end - 2 * (count - order)) {
                add(.lead, at: next.start - eighth * Double(count - order), for: eighth * 1.6 * 1.25 + 0.35, pitch, note.velocity * 0.62)
            }
        }
        for index in notes.indices where notes[index].voice == .lead && line.contains(notes[index]) { notes[index].length = notes[index].length * 1.25 + 0.35 }
        for note in line where !notes.contains(where: { $0.voice == .under && abs($0.start - note.start) < 0.06 }) {
            let chord = chord(at: slot(note.start))
            if let tone = (note.pitch - 9...note.pitch - 3).last(where: { chord.holds($0, tonic: tonic) }) { add(.under, at: note.start, for: note.length, tone, note.velocity * 0.6) }
        }
    }

    /// The strings carry the last phrase of a turn that went well, an octave under the piano. With helpers they already play.
    private mutating func bringStrings() {
        guard ending == .done, !beats.contains(where: \.isHelper) else { return }
        let mine = beats.indices.filter { isLead[$0] && slots[$0] >= (measures - 2) * Self.measure }, end = measures * Self.measure
        for (order, index) in mine.enumerated() {
            let start = time(slots[index]), next = order + 1 < mine.count ? time(slots[mine[order + 1]]) : time(end)
            add(.second, at: start, for: next - start, pitches[index] - 12, 0.34 + 0.26 * Double(slots[index] - (measures - 2) * Self.measure) / Double(Self.phrase))
        }
    }

    /// Whether another look comes within a beat of this one, so that together they are a figure.
    private func isInRun(_ index: Int) -> Bool {
        [index - 1, index + 1].contains { beats.indices.contains($0) && !isLead[$0] && abs(slots[$0] - slots[index]) <= 4 }
    }

    /// A broken chord in eighths that never stops, so the time goes on while the agent thinks. It steps back where a call plays.
    private mutating func playBed() {
        let struck = Dictionary(grouping: beats.indices, by: { slots[$0] }), figure = [0, 2, 1, 3, 2, 1, 3, 2]
        for slot in stride(from: 0, to: measures * Self.measure, by: 2) {
            let chord = chord(at: slot), tones = (tonic - 8...tonic + 8).filter { chord.holds($0, tonic: tonic) }
            let pitch = tones[min(tones.count - 1, figure[slot / 2 % 8])], calls = struck[slot] ?? []
            guard !calls.contains(where: { pitches[$0] == pitch }) else { continue }
            let loud = (slot % 8 == 0 ? 0.36 : slot % 4 == 0 ? 0.29 : 0.26) * (calls.isEmpty ? 1 : 0.8)
            add(.bed, at: time(slot), for: 60 / tempo * 1.75, pitch, loud * swell(slot))
        }
    }

    private mutating func playPad() {
        var voicing = [tonic - 5, tonic, tonic + 4, tonic + 7], start = 0
        for half in chords.indices {
            let isNew = half == 0 || chords[half].bass != chords[half - 1].bass || chords[half].tones != chords[half - 1].tones
            if isNew { (voicing, start) = (spread(chords[half], near: voicing), half) }
            // One breath for as long as the chord stays, and for no longer than a measure.
            guard half + 1 == chords.count || half + 1 - start == 2 || chords[half + 1].tones != chords[half].tones || chords[half + 1].bass != chords[half].bass else { continue }
            let from = time(start * Self.half), to = time((half + 1) * Self.half)
            for pitch in voicing { add(.pad, at: from, for: to - from, pitch, 0.5 * swell(start * Self.half)) }
            start = half + 1
        }
    }

    /// The four notes of a chord that are nearest to where the fingers already are.
    private func spread(_ chord: TuneChord, near old: [Int]) -> [Int] {
        var free = Array(tonic - 8...tonic + 11).filter { chord.holds($0, tonic: tonic) || chord.isColour($0, tonic: tonic) }
        var result: [Int] = []
        for wanted in (chord.tones + [chord.colour]) {
            let near = free.filter { (($0 - tonic) % 12 + 12) % 12 == wanted }
            guard let best = near.min(by: { a, b in distance(a, old) < distance(b, old) }) else { continue }
            result.append(best)
            free.removeAll { $0 == best || abs($0 - best) == 1 }
        }
        return result.sorted()
    }

    private func distance(_ pitch: Int, _ all: [Int]) -> Int { all.map { abs($0 - pitch) }.min() ?? 0 }

    private func bass(_ chord: TuneChord) -> Int {
        let pitch = tonic - 24 + chord.bass
        return pitch < 34 ? pitch + 12 : pitch > 47 ? pitch - 12 : pitch
    }

    private mutating func playBass() {
        for measure in 0..<measures {
            let slot = measure * Self.measure, start = time(slot), low = bass(chords[2 * measure]), next = bass(chords[2 * measure + 1])
            let isFull = measure >= 2 && measure < measures - 1, turns = next != low
            add(.bass, at: start, for: time(slot + (turns ? 8 : isFull ? 10 : 16)) - start, low, 0.75 * swell(slot))
            if turns {
                add(.bass, at: time(slot + 8), for: time(slot + 16) - time(slot + 8), next, 0.65 * swell(slot))
            } else if isFull {
                add(.bass, at: time(slot + 10), for: time(slot + 16) - time(slot + 10), low + (low + 7 <= 50 ? 7 : -5), 0.5 * swell(slot))
            }
        }
    }

    /// The nearest note of the home chord, and how far it is. Rather up than down.
    private func home(near pitch: Int) -> (pitch: Int, distance: Int) {
        func way(_ note: Int) -> Double { note < pitch ? Double(pitch - note) * 1.3 + (note < 67 ? 2 : 0) : Double(note - pitch) }
        let best = Self.leadRange.filter { TuneChord.one.holds($0, tonic: tonic) && $0 != pitch }.min { way($0) < way($1) } ?? pitch
        return (best, max(0, abs(best - pitch) - 2))
    }

    private mutating func comeHome(at start: TimeInterval) {
        let last = beats.indices.last { isLead[$0] }.map { pitches[$0] } ?? tonic + 12
        switch ending {
        case .done:
            add(.bass, at: start, for: 3.4, bass(.one), 0.8)
            for pitch in [tonic - 5, tonic, tonic + 4, tonic + 7, tonic + 14 > 74 ? tonic + 2 : tonic + 14] { add(.pad, at: start, for: 2.6, pitch, 0.5) }
            for (order, step) in [-12, -5, 0, 4, 7].enumerated() { add(.bed, at: start + 0.045 * Double(order), for: 3, tonic + step, 0.44) }
            let top = home(near: last).pitch
            add(.lead, at: start + 0.2, for: 3.2, top, 0.74)
            // Everyone comes home together.
            add(.second, at: start, for: 3, notes.contains { $0.voice == .second } ? top - 12 : top, 0.55)
            // The easier the turn was, the more it shines.
            let shine = trouble > 0.2 ? [12] : trouble > 0.04 ? [7, 12] : [7, 12, 14, 19]
            for (order, step) in shine.enumerated() { add(.bell, at: start + 60 / tempo * (0.75 + 0.5 * Double(order)), for: 1.6, tonic + 12 + step, 0.36 - 0.05 * Double(order)) }
        case .failed:
            // It ends on a question: nothing is wrong with the chord, and it is not home.
            add(.bass, at: start, for: 3.4, bass(.six), 0.7)
            for pitch in spread(.six, near: [tonic - 5, tonic, tonic + 4, tonic + 9]) { add(.pad, at: start, for: 2.6, pitch, 0.5) }
            for (order, step) in [-3, 4, 9, 12].enumerated() { add(.bed, at: start + 0.06 * Double(order), for: 3, tonic + step, 0.4) }
            let hanging = Self.leadRange.filter { [2, 11].contains((($0 - tonic) % 12 + 12) % 12) }.min { abs($0 - last) < abs($1 - last) } ?? last
            add(.lead, at: start + 0.24, for: 3.2, hanging, 0.6)
        case .stopped:
            for pitch in spread(.open, near: [tonic - 5, tonic, tonic + 2, tonic + 7]) { add(.pad, at: start, for: 1.6, pitch, 0.42) }
            add(.bass, at: start, for: 2, bass(.open), 0.6)
        }
    }
}

private extension AgentRun.Beat {
    var isLight: Bool { work == .read || work == .search }
}
