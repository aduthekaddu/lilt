import AppKit
import AVFoundation
import LiltCore

/// Plays subtle synthesized micro-sounds with zero idle cost and optional user overrides.
/// Players are created lazily on first play, so muted sessions allocate nothing.
@MainActor
final class SoundEngine {
    static let shared = SoundEngine()

    var enabled = true
    var uiSoundsEnabled = true
    var volume: Float = 0.25
    /// How the built-in cues sound. A file in the custom sounds folder plays whatever the palette.
    var palette: SoundPalette = .lilt {
        didSet { if palette != oldValue { players.use(palette) } }
    }
    private let players = Players()

    private nonisolated static let customExtensions = ["wav", "caf", "aiff", "aif", "m4a", "mp3"]

    /// Folder where dropping `<cue>.wav` (for example `agentDone.wav` or `approval.mp3`) overrides the built-in sound.
    nonisolated static var customFolder: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Lilt/Sounds", isDirectory: true)
    }

    nonisolated static func customURL(for cue: SoundCue) -> URL? {
        guard let dir = customFolder else { return nil }
        for ext in customExtensions {
            let candidate = dir.appendingPathComponent(cue.rawValue).appendingPathExtension(ext)
            if FileManager.default.isReadableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    func play(_ cue: SoundCue) {
        guard enabled, uiSoundsEnabled || !cue.isChrome else { return }
        players.play(cue, volume: max(0, min(1, volume)))
    }

    /// Clears cached players so newly added files in the custom sounds folder take effect immediately.
    func reload() { players.reload() }

    /// Creates the custom sounds folder if absent and opens it in Finder.
    func revealCustomFolder() {
        guard let dir = Self.customFolder else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    /// Waking the audio device takes 10 to 20 ms, and a sound starts just as the island begins to move.
    /// So the players live on a queue of their own, and the island never waits for them.
    private final class Players: @unchecked Sendable {
        private let queue = DispatchQueue(label: "dev.lilt.sounds", qos: .userInteractive)
        private var pools: [SoundCue: [AVAudioPlayer]] = [:]
        private var palette = SoundPalette.lilt

        func play(_ cue: SoundCue, volume: Float) {
            queue.async { [self] in
                let pool = pool(for: cue)
                guard let player = pool.first(where: { !$0.isPlaying }) ?? pool.first else { return }
                player.currentTime = 0
                player.volume = volume
                player.play()
            }
        }

        func reload() { queue.async { [self] in pools = [:] } }

        /// The next sound of each cue is made in the new tone.
        func use(_ palette: SoundPalette) {
            queue.async { [self] in
                self.palette = palette
                pools = [:]
            }
        }

        /// Two of each, so that a sound can start again before its last one has faded.
        private func pool(for cue: SoundCue) -> [AVAudioPlayer] {
            if let cached = pools[cue] { return cached }
            let custom = SoundEngine.customURL(for: cue).map { url in (0..<2).compactMap { _ in try? AVAudioPlayer(contentsOf: url) } } ?? []
            let data = custom.isEmpty ? SoundSynthesizer.wavData(for: cue, palette: palette) : Data()
            let pool = custom.isEmpty ? (0..<2).compactMap { _ in try? AVAudioPlayer(data: data) } : custom
            for player in pool { player.prepareToPlay() }
            pools[cue] = pool
            return pool
        }
    }
}
