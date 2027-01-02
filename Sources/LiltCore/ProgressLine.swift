import Foundation

/// How far something with a known length has come: the line under the closed island. It says where the line is
/// at any moment, so a playing song or a running timer needs no events to move it.
public struct ProgressLine: Equatable, Sendable {
    /// From 0 to 1, at `anchor`.
    private var share: Double
    /// Drawings are counted from here.
    private var anchor: Date
    /// What is added each second; 0 while it stands still.
    private var speed: Double

    init(share: Double, anchor: Date = .distantPast, speed: Double = 0) {
        self.share = share
        self.anchor = anchor
        self.speed = speed
    }

    public func share(at date: Date) -> Double {
        let moved = speed == 0 ? 0 : max(0, date.timeIntervalSince(anchor)) * speed
        return min(1, max(0, share + moved))
    }

    /// When a line this wide has moved by a pixel since it was drawn at `date`. Whole seconds from the anchor, so a
    /// timer's line shares its wake-ups with the ring and the time left. Nil while it stands still and once it has
    /// arrived: nothing is scheduled then.
    public func nextDrawing(after date: Date, width: Double, pixel: Double) -> Date? {
        guard speed > 0, width > 0, share(at: date) < 1 else { return nil }
        let beat = max(1, (pixel / (speed * width)).rounded(.up))
        return anchor + ((date.timeIntervalSince(anchor) / beat).rounded(.down) + 1) * beat
    }
}

extension ActivityContent {
    /// Nil for what has no length, or is over.
    public var progressLine: ProgressLine? {
        switch self {
        case .nowPlaying(let song):
            guard let duration = song.duration, duration > 0 else { return nil }
            return ProgressLine(share: song.elapsed / duration, anchor: song.elapsedAnchor, speed: song.isPlaying ? max(0, song.rate) / duration : 0)
        case .timer(let timer):
            guard timer.duration > 0 else { return nil }
            switch timer.phase {
            case .running(let endsAt):
                let anchor = timer.beat ?? endsAt - timer.duration
                return ProgressLine(share: 1 - endsAt.timeIntervalSince(anchor) / timer.duration, anchor: anchor, speed: 1 / timer.duration)
            case .paused(let remaining): return ProgressLine(share: 1 - remaining / timer.duration)
            case .finished, .stopped: return nil
            }
        case .devices:
            return nil
        case .generic(let generic):
            return generic.progress.map { ProgressLine(share: $0) }
        case .files(let work):
            return work.progress.map { ProgressLine(share: $0) }
        case .battery, .agents, .shelf, .clipboard, .vitals:
            return nil
        }
    }
}
