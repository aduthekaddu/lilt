import Foundation

/// How the built-in cues sound. A palette keeps each cue's notes and rhythm, so open still rises and deny
/// still falls, and gives them a tone of its own: which partials ring, how fast a note starts and dies away,
/// and how high and how long it is. Every palette is made from the same recipes, so none needs an audio file.
public enum SoundPalette: String, CaseIterable, Sendable {
    /// The tones Lilt has always had.
    case lilt
    case glass
    case woodblock
    case softSynth
    case crispClick

    public var title: String {
        switch self {
        case .lilt: "Lilt"
        case .glass: "Glass"
        case .woodblock: "Woodblock"
        case .softSynth: "Soft Synth"
        case .crispClick: "Crisp Click"
        }
    }

    /// The tone a palette gives every note of a cue.
    struct Voice {
        /// A sine at `ratio` times the note's frequency, at `gain` of its loudness.
        struct Partial {
            var ratio: Double
            var gain: Double
        }

        /// Times the note's frequency.
        var pitch: Double = 1
        /// Times the note's start and length, so a cue keeps its rhythm.
        var time: Double = 1
        /// How much of the note's glide is kept: 1 all of it, 0 none.
        var glide: Double = 1
        /// The longest rise from silence, in seconds. A note takes at most a quarter of its length for it.
        var attack: Double = 0.006
        /// How fast the note dies away over its length.
        var decay: Double = 4.8
        /// What rings. Nil keeps the note's own second and third harmonics.
        var partials: [Partial]?
        /// Times the note's loudness, so that a cue is about as loud to the ear in every palette: a higher note sounds louder,
        /// a shorter one quieter.
        var gain: Double = 1
    }

    var voice: Voice {
        switch self {
        case .lilt:
            Voice()
        case .glass:
            // A struck glass: partials that are not whole multiples of the note, an octave up, ringing a little longer.
            Voice(pitch: 2, time: 1.5, glide: 0.5, attack: 0.002, decay: 6,
                  partials: Self.ring((1, 1), (2.76, 0.32), (5.40, 0.12)), gain: 0.64)
        case .woodblock:
            // Dry and short: the note is gone almost as soon as it starts, and hardly glides.
            Voice(pitch: 1.6, time: 0.7, glide: 0.3, attack: 0.0015, decay: 11,
                  partials: Self.ring((1, 1), (2.57, 0.18), (4.03, 0.05)), gain: 1.25)
        case .softSynth:
            // Round and lower: odd harmonics that fall away fast, a slow start and a long, gentle fade.
            Voice(pitch: 0.75, time: 1.3, attack: 0.018, decay: 2.6,
                  partials: Self.ring((1, 1), (3, 0.11), (5, 0.04)), gain: 0.9)
        case .crispClick:
            // High, square-edged and brief.
            Voice(pitch: 2, time: 0.45, attack: 0.001, decay: 9,
                  partials: Self.ring((1, 1), (3, 0.3), (5, 0.12)), gain: 1.25)
        }
    }

    private static func ring(_ partials: (ratio: Double, gain: Double)...) -> [Voice.Partial] {
        partials.map { Voice.Partial(ratio: $0.ratio, gain: $0.gain) }
    }
}
