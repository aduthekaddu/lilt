import Foundation

/// The welcome of the first launch: a few things to do, one at a time, each done by doing it.
/// There is no step once the welcome is over, so nil stands for that.
public enum WelcomeStep: Equatable, Sendable {
    case open
    case dropFile
    /// Carries the keys as they are written ("⌃⌥L"), so without a shortcut there is no such step.
    case pressShortcut(String)
    case farewell
    /// Said once, in place of the farewell or alone at a later launch, when Lilt runs from a folder
    /// it should not stay in (`InstallPlace`). Lilt never moves itself.
    case moveToApplications

    public enum Event: Equatable, Sendable {
        case opened(ExpansionOrigin)
        /// A file is on the shelf, dropped on the island or kept from the tray.
        case fileLanded
        case shortcutPressed
        case shortcutChanged
        case skipped
        case timeRanOut
    }

    /// The step after `event`, or nil when the welcome is over. `shortcut` is the one set now, if any.
    public func next(after event: Event, shortcut: String?) -> WelcomeStep? {
        switch (self, event) {
        case (_, .skipped), (_, .timeRanOut):
            nil
        case (.open, .opened(.hover)), (.open, .opened(.click)), (.open, .opened(.swipe)),
             // VoiceOver's press is its way to point.
             (.open, .opened(.accessibility)):
            .dropFile
        // Whoever dropped a file has brought the pointer here and seen the island open.
        case (.open, .fileLanded), (.dropFile, .fileLanded):
            shortcut.map(Self.pressShortcut) ?? .farewell
        case (.pressShortcut, .shortcutPressed):
            .farewell
        case (.pressShortcut, .shortcutChanged):
            shortcut.map(Self.pressShortcut) ?? .farewell
        default:
            self
        }
    }

    /// How long the step waits on the closed island before the welcome leaves by itself.
    public var timeLimit: TimeInterval { self == .farewell ? 5 : 60 }
}

extension WelcomeStep {
    public static let activityID: ActivityID = "welcome"
    /// The `source` of the welcome's activity, which its presses are routed by.
    public static let source = "welcome"
    public static let skip = ActivityAction(id: "skip", title: "Skip", symbol: nil)
    /// Skip, on a step that asks for something to do later.
    public static let ok = ActivityAction(id: skip.id, title: "OK", symbol: nil)

    /// The step as an activity whose peek waits for the user, as a question's does.
    public func activity(opensOnHover: Bool, now: Date) -> Activity {
        let content = switch self {
        case .open:
            GenericContent(title: opensOnHover ? "Rest the pointer here to open Lilt" : "Click here to open Lilt",
                           subtitle: "It shows music, timers and files at the notch.",
                           symbol: opensOnHover ? "cursorarrow" : "cursorarrow.click", actions: [Self.skip])
        case .dropFile:
            GenericContent(title: "Now drop a file here", subtitle: "It stays on the shelf until you need it.",
                           symbol: "tray.and.arrow.down.fill", actions: [Self.skip])
        case .pressShortcut(let keys):
            GenericContent(title: "Press \(keys)", subtitle: "It opens and closes Lilt from any app.",
                           symbol: "keyboard", actions: [Self.skip])
        case .farewell:
            GenericContent(title: "You’re all set", subtitle: "Right-click here for Settings.", symbol: "checkmark")
        case .moveToApplications:
            GenericContent(title: "Move Lilt to Applications", subtitle: "Quit Lilt, drag it there, then open it again.",
                           symbol: "folder.fill", actions: [Self.ok])
        }
        return Activity(id: Self.activityID, source: Self.source, priority: .active, content: .generic(content),
                        startedAt: now, holdsPeek: true)
    }
}
