import Foundation

/// The time left as the closed island shows it. The seconds count only in the last ten minutes: before that
/// they would tick beside the notch for an hour, and "1:00:00" is wider than a wing.
public enum ShortCountdown {
    public static func words(left: TimeInterval) -> String {
        let seconds = Int(max(0, left).rounded(.up))
        guard seconds > 600 else { return String(format: "%d:%02d", seconds / 60, seconds % 60) }
        let minutes = (seconds + 59) / 60
        guard minutes >= 60 else { return "\(minutes)m" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 || hours >= 10 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    /// The moments at which the words change, from `start` until nothing is left.
    public static func changes(from start: Date, to end: Date) -> UnfoldSequence<Date, (Date?, Bool)> {
        sequence(first: start) { date in
            let left = end.timeIntervalSince(date)
            guard left > 0 else { return nil }
            let step = left > 600 ? 60.0 : 1.0
            // The next whole step below what is left.
            let next = (left / step - 1e-6).rounded(.up) * step - step
            return end.addingTimeInterval(-next)
        }
    }
}
