import AVFoundation
import LiltCore

/// Plays the tune of a turn. The sound is made when the tune is asked for, and nothing of it stays once it is over.
@MainActor
final class TunePlayer {
    /// The volume of Lilt's sounds. Music that someone asked for is louder than a chime that nobody did.
    var volume: Float = 0.25 { didSet { sound.set(volume: level) } }
    private var level: Float { min(1, volume * (isAsked ? 2 : 1)) }
    private var isAsked = false
    /// The first note of the tune with this id is heard then.
    var onStart: (Int, Date) -> Void = { _, _ in }
    /// Its last note has faded, or this Mac cannot play it.
    var onEnd: (Int) -> Void = { _ in }
    private let sound = Sound()
    private var current: Int?
    private var end: DispatchWorkItem?

    /// Pip needs this long to jump to the first note.
    private nonisolated static let run = 0.45

    func play(_ playback: AgentPlayback) {
        stop()
        (current, isAsked) = (playback.id, playback.isAsked)
        sound.play(playback, volume: level) { start in
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.began(playback, at: start) } }
        }
    }

    func stop() {
        current = nil
        end?.cancel()
        end = nil
        sound.stop()
    }

    private func began(_ playback: AgentPlayback, at start: Date?) {
        guard current == playback.id else { return }
        guard let start else { return finish(playback.id) }
        onStart(playback.id, start)
        let end = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.finish(playback.id) } }
        self.end = end
        DispatchQueue.main.asyncAfter(deadline: .now() + start.timeIntervalSinceNow + playback.tune.length, execute: end)
    }

    private func finish(_ id: Int) {
        guard current == id else { return }
        stop()
        onEnd(id)
    }

    /// Making the sound takes about a tenth of a second and waking the speakers 10 to 20 ms, so both happen on a queue of their own.
    private final class Sound: @unchecked Sendable {
        private let queue = DispatchQueue(label: "dev.lilt.tunes", qos: .userInitiated)
        private var player: AVAudioPlayer?
        private let lock = NSLock()
        private var wanted: Int?

        func play(_ playback: AgentPlayback, volume: Float, began: @escaping @Sendable (Date?) -> Void) {
            want(playback.id)
            queue.async { [self] in
                guard isWanted(playback.id) else { return }
                let data = TuneSynthesizer.wavData(for: playback.tune)
                guard isWanted(playback.id) else { return }
                guard let player = try? AVAudioPlayer(data: data), player.prepareToPlay() else { return began(nil) }
                player.volume = volume
                let delay = AudioDevices.outputDelay(), start = Date() + TunePlayer.run + delay
                guard player.play(atTime: player.deviceCurrentTime + TunePlayer.run) else { return began(nil) }
                self.player = player
                began(start)
            }
        }

        func set(volume: Float) { queue.async { [self] in player?.volume = volume } }

        func stop() {
            want(nil)
            queue.async { [self] in
                guard let old = player else { return }
                player = nil
                // A sound cut off in the middle clicks.
                old.setVolume(0, fadeDuration: 0.06)
                queue.asyncAfter(deadline: .now() + 0.09) { old.stop() }
            }
        }

        private func want(_ id: Int?) { lock.withLock { wanted = id } }
        private func isWanted(_ id: Int) -> Bool { lock.withLock { wanted == id } }
    }
}
