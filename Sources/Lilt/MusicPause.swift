import Foundation
import LiltCore

/// Two pieces of music at once are none. What the user plays waits while a tune does, and goes on after it,
/// unless the user took the player in hand meanwhile.
@MainActor
final class MusicPause {
    /// What the player said last.
    var report = NowPlayingSession.Report.unknown { didSet { if report != oldValue { hear() } } }
    var send: (MediaCommand) -> Void = { _ in }
    /// The breath between the tune and the music.
    private let breath: TimeInterval
    private var isListening = false
    private var held: Held?

    private struct Held {
        let track: NowPlayingContent
        /// The player's word that it paused can come late. Once it did, playing again is the user's doing.
        var hasPaused = false
        /// The tune is over, and the player could not be told.
        var isDue = false
    }

    init(breath: TimeInterval = 0.4) { self.breath = breath }

    func listen(_ isListening: Bool) {
        self.isListening = isListening
        if isListening {
            held?.isDue = false
            guard held == nil, case .track(let track) = report, track.isPlaying else { return }
            held = Held(track: track)
            send(.pause)
        } else if held != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + breath) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.isListening else { return }
                    self.goOn()
                }
            }
        }
    }

    /// The music goes on now. While the helper restarts it cannot be told, so it goes on as soon as the same track is back.
    func goOn() {
        guard held != nil else { return }
        if report == .restarting {
            held?.isDue = true
            return
        }
        held = nil
        if case .track = report { send(.play) }
    }

    /// Another track, another player, or the same one playing again is what the user chose. It stays as it is.
    private func hear() {
        guard let held else { return }
        switch report {
        case .restarting: break
        case .unknown: self.held = nil
        case .empty: if held.isDue { self.held = nil }
        case .track(let track):
            if track.sourceBundleID != held.track.sourceBundleID || track.isDifferentTrack(from: held.track) || (track.isPlaying && (held.hasPaused || held.isDue)) {
                self.held = nil
            } else if !track.isPlaying {
                self.held?.hasPaused = true
                if held.isDue { goOn() }
            }
        }
    }
}
