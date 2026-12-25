import Foundation

/// The words a track is shown with. A player may leave any of them out, so the title line takes
/// the first there is of the title, the artist, the album and the app's name. A line that moved up
/// is not repeated under it.
public struct TrackNames: Equatable, Sendable {
    public let title: String
    public let artist: String
    public let album: String

    /// Nil when nothing names the track. `app` is asked only when the player gave no words at all.
    public init?(title: String, artist: String, album: String, app: () -> String?) {
        func words(_ text: String) -> String? {
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        }
        let artist = words(artist), album = words(album)
        if let title = words(title) {
            (self.title, self.artist, self.album) = (title, artist ?? "", album ?? "")
        } else if let artist {
            (self.title, self.artist, self.album) = (artist, "", album ?? "")
        } else if let name = album ?? app().flatMap(words) {
            (self.title, self.artist, self.album) = (name, "", "")
        } else {
            return nil
        }
    }
}

/// Decides whether a player that gives no words has an item to show under its app's name.
///
/// Players clear the words for a moment between tracks, so such an item counts only once it has
/// played for `hold`. Until then it is nothing, as when a player clears everything. Once it counts
/// it still does while paused, so it can be resumed.
public struct UnnamedItem: Equatable, Sendable {
    /// Shorter than `NowPlayingPresence.emptyGrace`, so a track that loses its words does not
    /// leave the island before its app's name is there.
    public static let hold: TimeInterval = 1

    public enum Finding: Equatable, Sendable {
        case item
        /// Nothing to show. With a time, look again after it: there may be by then.
        case nothing(lookAgainIn: TimeInterval?)
    }

    private enum State: Equatable, Sendable {
        case none
        case waiting(app: String, since: TimeInterval)
        case shown(app: String)
    }

    private var state = State.none

    public init() {}

    /// What a player reports at `time`, in system uptime. `isNamed`: it gave a title, an artist or
    /// an album. `app` is its bundle identifier, nil when it has no item at all.
    public mutating func reported(isNamed: Bool, app: String?, playing: Bool, at time: TimeInterval) -> Finding {
        guard !isNamed else {
            state = .none
            return .item
        }
        if let app, !app.isEmpty {
            if state == .shown(app: app) { return .item }
            if playing {
                var start = time
                if case .waiting(app, let since) = state { start = since }
                let left = start + Self.hold - time
                state = left > 0 ? .waiting(app: app, since: start) : .shown(app: app)
                return left > 0 ? .nothing(lookAgainIn: left) : .item
            }
        }
        state = .none
        return .nothing(lookAgainIn: nil)
    }
}
