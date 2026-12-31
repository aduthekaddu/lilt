import Foundation

/// Minimal ambient progress shown as a hairline along the bottom contour of the closed island.
/// Ticks at most once per second only while media is actively playing or a timer is running,
/// and stays strictly at 0 Hz when paused, finished, dormant, or displaying static progress.
public struct AmbientProgress: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case nowPlaying(NowPlayingContent)
        case timer(TimerContent)
        case determinate(Double, color: ActivityColor?)
    }

    public let activityID: ActivityID
    public let kind: Kind

    public init(activityID: ActivityID, kind: Kind) {
        self.activityID = activityID
        self.kind = kind
    }

    /// Derives closed-notch ambient progress from `presentation`, or nil when none applies.
    public static func from(_ presentation: Presentation) -> AmbientProgress? {
        let primary: Activity
        switch presentation {
        case .compact(let activity, _, _), .peek(let activity, _, _):
            primary = activity
        case .hidden, .dormant, .hud, .expanded:
            return nil
        }
        switch primary.content {
        case .nowPlaying(let content):
            guard let duration = content.duration, duration > 0 else { return nil }
            return AmbientProgress(activityID: primary.id, kind: .nowPlaying(content))
        case .timer(let timer):
            guard !timer.isStopped, !timer.isFinished, timer.duration > 0 else { return nil }
            return AmbientProgress(activityID: primary.id, kind: .timer(timer))
        case .generic(let generic):
            guard let progress = generic.progress, progress.isFinite else { return nil }
            return AmbientProgress(activityID: primary.id, kind: .determinate(min(1, max(0, progress)), color: generic.accent))
        case .battery, .shelf, .agents:
            return nil
        }
    }

    /// Normalized progress in `0...1` at `date`.
    public func fraction(at date: Date) -> Double {
        switch kind {
        case .nowPlaying(let content):
            guard let duration = content.duration, duration > 0 else { return 0 }
            let raw = content.position(at: date) / duration
            return raw.isFinite ? min(1, max(0, raw)) : 0
        case .timer(let timer):
            let raw = timer.progress(at: date)
            return raw.isFinite ? min(1, max(0, raw)) : 0
        case .determinate(let value, _):
            return value.isFinite ? min(1, max(0, value)) : 0
        }
    }

    /// True only when progress advances continuously in time and needs a 1 Hz timeline wakeup.
    public var ticks: Bool {
        switch kind {
        case .nowPlaying(let content): content.isPlaying && (content.duration ?? 0) > 0
        case .timer(let timer): timer.beat != nil
        case .determinate: false
        }
    }

    /// Shared 1 Hz wakeup beat for timers so hairline and ring wake together.
    public var beat: Date? {
        if case .timer(let timer) = kind { return timer.beat }
        return nil
    }
}
