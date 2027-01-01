import Foundation

/// What the island shows for `lilt run`.
public enum CommandRun {
    /// How long the result stays on the island.
    public static let resultDuration: TimeInterval = 8
    /// How long `lilt run` waits to hear that Lilt has the request before it starts the command
    /// all the same. Lilt answers within milliseconds. A busy one still gets the request later.
    public static let replyTimeout: TimeInterval = 0.25
    static let symbol = "terminal"

    private static let success = ActivityColor(red: 0.24, green: 0.86, blue: 0.36)
    private static let failure = ActivityColor(red: 1.0, green: 0.29, blue: 0.26)

    /// `running` is what the activity showed until the command ended.
    public static func result(of running: Activity, end: ProcessEnd, after duration: TimeInterval, now: Date) -> Activity {
        guard case .generic(let content) = running.content else { return running }
        let time = text(duration)
        let (subtitle, worked) = switch end {
        case .exited(0): ("Done in \(time)", true)
        case .exited(let status): ("Failed after \(time) (status \(status))", false)
        case .signaled(let signal): ("Stopped after \(time) (signal \(signal))", false)
        }
        var activity = running
        activity.content = .generic(GenericContent(title: content.title, subtitle: subtitle,
                                                   symbol: worked ? "checkmark.circle.fill" : "xmark.circle.fill",
                                                   accent: worked ? success : failure))
        activity.expiresAt = now.addingTimeInterval(resultDuration)
        return activity
    }

    /// "0.4 s", "12 s", "3 min 5 s", "2 h 10 min".
    static func text(_ duration: TimeInterval) -> String {
        if duration < 9.95 { return String(format: "%.1f s", max(0, duration)) }
        let seconds = Int(duration.rounded())
        if seconds < 60 { return "\(seconds) s" }
        if seconds < 3600 { return "\(seconds / 60) min \(seconds % 60) s" }
        return "\(seconds / 3600) h \(seconds / 60 % 60) min"
    }
}
