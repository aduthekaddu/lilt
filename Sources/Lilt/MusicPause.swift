import Foundation
import LiltCore

/// Two pieces of music at once are none. What the user plays waits while a tune does, and goes on after it.
@MainActor
final class MusicPause {
    /// What the player said last, and what it is told.
    var player: () -> NowPlayingContent? = { nil }
    var send: (MediaCommand) -> Void = { _ in }
    /// The breath between the tune and the music.
    private let breath: TimeInterval
    private var isListening = false
    /// What was paused.
    private var held: NowPlayingContent?

    init(breath: TimeInterval = 0.4) { self.breath = breath }

    func listen(_ isListening: Bool) {
        self.isListening = isListening
        if isListening {
            guard held == nil, let player = player(), player.isPlaying else { return }
            held = player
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

    /// The music goes on now. Another player that took its place meanwhile is left alone, and so is an empty one.
    func goOn() {
        guard let held else { return }
        self.held = nil
        if let player = player(), player.sourceBundleID == held.sourceBundleID { send(.play) }
    }
}
