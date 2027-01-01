import Foundation

/// The answer to `lilt doctor`: one line for each part of Lilt that can be at fault.
public struct HealthReport: Codable, Equatable, Sendable {
    public struct Check: Codable, Equatable, Sendable {
        public enum Status: String, Codable, Sendable, CaseIterable {
            case ok
            /// Turned off in Settings, so there is nothing to check.
            case off
            /// Lilt runs, but a part of it does less than it could.
            case warning
            /// A part that is turned on does not work.
            case failed
        }

        public var name: String
        public var status: Status
        public var detail: String

        public init(_ name: String, _ status: Status, _ detail: String) {
            self.name = name
            self.status = status
            self.detail = detail
        }
    }

    public var version: String
    public var process: Int32
    public var checks: [Check]

    public init(version: String, process: Int32, checks: [Check]) {
        self.version = version
        self.process = process
        self.checks = checks
    }

    public var hasFailed: Bool { checks.contains { $0.status == .failed } }

    /// The report as the terminal shows it. Any process of the user can make one up, so nothing in it spoils the table.
    var text: String {
        let rows = checks.map { (name: CommandReply.printable($0.name, upTo: 24), status: $0.status.rawValue, detail: CommandReply.printable($0.detail)) }
        let names = rows.map(\.name.count).max() ?? 0
        let statuses = Check.Status.allCases.map(\.rawValue.count).max() ?? 0
        return (["Lilt \(CommandReply.printable(version, upTo: 40)), process \(process)"] + rows.map { row in
            row.status.padding(toLength: statuses, withPad: " ", startingAt: 0) + "  "
                + row.name + String(repeating: " ", count: names - row.name.count) + "  " + row.detail
        }).joined(separator: "\n")
    }

    var json: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) }
    }
}

/// What each part says of itself, turned into a check. The app supplies the facts.
extension HealthReport.Check {
    public static func island(on screen: String?, hasNotch: Bool, hidden: [Suppression]) -> Self {
        guard let screen else { return Self("island", .failed, "There is no display to show it on.") }
        let place = hasNotch ? "at the notch of \(screen)" : "at the top of \(screen), which has no notch"
        guard hidden.isEmpty else {
            return Self("island", .ok, "Hidden now (\(hidden.map(\.rawValue).sorted().joined(separator: ", "))), otherwise \(place).")
        }
        return Self("island", .ok, "Shown \(place).")
    }

    public static func nowPlaying(isOn: Bool, _ health: MediaBridgeHealth) -> Self {
        guard isOn else { return Self("now playing", .off, "Now Playing is turned off.") }
        let status: Status = switch health {
        case .working: .ok
        case .starting: .warning
        case .restarting(let failures): failures < 3 ? .warning : .failed
        case .refused, .missing: .failed
        }
        return Self("now playing", status, health == .working ? "The media helper answers." : "Media helper: \(health.explanation)")
    }

    public static func accessibility(isWanted: Bool, isGranted: Bool, on system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Self {
        guard isWanted else { return Self("accessibility", .off, "Only needed to replace the system's volume and brightness display.") }
        return isGranted ? Self("accessibility", .ok, "Granted.")
            : Self("accessibility", .failed, "Not granted, so macOS shows its own volume and brightness display. "
                + "Allow Lilt in System Settings > Privacy & Security > \(PrivacyPane.answeringKeys(on: system)).")
    }

    public static func calendar(isOn: Bool, isGranted: Bool) -> Self {
        guard isOn else { return Self("calendar", .off, "Upcoming events are turned off.") }
        return isGranted ? Self("calendar", .ok, "Granted.")
            : Self("calendar", .failed, "Not granted. Allow Lilt in System Settings > Privacy & Security > Calendars.")
    }

    /// `tookToStop` is how long the camera needed to go off the last time.
    public static func mirror(isOn: Bool, fault: MirrorFault?, hasCameraOn: Bool, tookToStop: TimeInterval?) -> Self {
        guard isOn else { return Self("mirror", .off, "The camera mirror is turned off.") }
        switch fault {
        case .refused: return Self("mirror", .failed, "Not granted. Allow Lilt in System Settings > Privacy & Security > Camera.")
        case .restricted: return Self("mirror", .failed, "Cameras are turned off on this Mac. Whoever manages it can turn them on.")
        case .unavailable: return Self("mirror", .failed, "This build can't use the camera. Use the app bundle.")
        case .noCamera, .silent, nil: break
        }
        guard !hasCameraOn else { return Self("mirror", .ok, "Lilt has a camera on now, for its mirror.") }
        guard let tookToStop else { return Self("mirror", .ok, "Lilt has no camera on.") }
        return Self("mirror", tookToStop > MirrorLease.mostToStop ? .warning : .ok, "Lilt has no camera on. The last one was off \(Int((tookToStop * 1000).rounded(.up))) ms after its page closed.")
    }

    /// `connected` and `outdated` name the agents whose settings send reports to Lilt.
    public static func agents(isOn: Bool, isListening: Bool, socket: String, connected: [String], outdated: [String]) -> Self {
        guard isOn else { return Self("agents", .off, "Coding agents are turned off.") }
        guard isListening else { return Self("agents", .failed, "Lilt could not listen at \(socket).") }
        guard outdated.isEmpty else {
            return Self("agents", .warning, "Connected by another version: \(outdated.joined(separator: ", ")). Run lilt agent install all.")
        }
        return Self("agents", .ok, "Listening. " + (connected.isEmpty ? "No agent is connected yet." : "Connected: \(connected.joined(separator: ", "))."))
    }
}
