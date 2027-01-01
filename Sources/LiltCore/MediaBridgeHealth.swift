import Foundation

/// How the helper that reads what plays is doing. Settings and `lilt doctor` tell it, so that nobody has to
/// guess whether music is paused, or macOS keeps Lilt from hearing of it.
public enum MediaBridgeHealth: Equatable, Sendable {
    /// It was started and has not said anything yet.
    case starting
    case working
    /// It ended, could not be started or stopped answering, this many times in a row, and starts again by itself.
    case restarting(failures: Int)
    /// It runs, but macOS does not let it read what plays.
    case refused
    /// It is not inside the app, so starting it again is no use.
    case missing

    /// One sentence for the person at the Mac.
    public var explanation: String {
        switch self {
        case .starting: "Starting"
        case .working: "Working"
        case .restarting(let failures):
            failures < 3 ? "It stopped, and Lilt is starting it again."
                : "It stopped \(failures) times in a row. Lilt keeps trying, at most once a minute."
        case .refused: "macOS does not let Lilt read what plays. Lilt tries again from time to time."
        case .missing: "Its file is missing from Lilt.app. Install Lilt again."
        }
    }
}
