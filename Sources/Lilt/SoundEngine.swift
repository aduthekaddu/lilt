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
    var volume: Float = 0.25 {
        didSet {
            let clamped = max(0, min(1, volume))
            for pool in pools.values {
                for player in pool { player.volume = clamped }
            }
        }
    }

    private var pools: [SoundCue: [AVAudioPlayer]] = [:]
    private static let customExtensions = ["wav", "caf", "aiff", "aif", "m4a", "mp3"]

    /// Folder where dropping `<cue>.wav` (for example `agentDone.wav` or `approval.mp3`) overrides the built-in sound.
    static var customFolder: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Lilt/Sounds", isDirectory: true)
    }

    static func customURL(for cue: SoundCue) -> URL? {
        guard let dir = customFolder else { return nil }
        for ext in customExtensions {
            let candidate = dir.appendingPathComponent(cue.rawValue).appendingPathExtension(ext)
            if FileManager.default.isReadableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    func play(_ cue: SoundCue) {
        guard enabled else { return }
        if cue.isChrome, !uiSoundsEnabled { return }
        let pool = poolFor(cue)
        guard !pool.isEmpty else { return }
        let player = pool.first(where: { !$0.isPlaying }) ?? pool[0]
        player.currentTime = 0
        player.volume = max(0, min(1, volume))
        player.play()
    }

    /// Clears cached players so newly added files in the custom sounds folder take effect immediately.
    func reload() {
        pools.removeAll()
    }

    /// Creates the custom sounds folder if absent and opens it in Finder.
    func revealCustomFolder() {
        guard let dir = Self.customFolder else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    private func poolFor(_ cue: SoundCue) -> [AVAudioPlayer] {
        if let cached = pools[cue] { return cached }
        var created: [AVAudioPlayer] = []
        if let url = Self.customURL(for: cue) {
            for _ in 0..<2 {
                if let player = try? AVAudioPlayer(contentsOf: url) {
                    player.volume = volume
                    player.prepareToPlay()
                    created.append(player)
                }
            }
        }
        if created.isEmpty {
            let data = SoundSynthesizer.wavData(for: cue)
            for _ in 0..<2 {
                if let player = try? AVAudioPlayer(data: data) {
                    player.volume = volume
                    player.prepareToPlay()
                    created.append(player)
                }
            }
        }
        pools[cue] = created
        return created
    }
}
