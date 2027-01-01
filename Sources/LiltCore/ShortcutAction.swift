/// What a keyboard shortcut of the user's can do from any app.
///
/// To add one, add a case here and what a press does in `AppDelegate.press(_:)`.
public enum ShortcutAction: String, CaseIterable, Sendable {
    case island, line, nowPlaying, agents, shelf, clipboard, notes, vitals, devTools, stayAwake

    public var title: String {
        switch self {
        case .island: "Open and close the island"
        case .line: "Open the quick line"
        case .nowPlaying: "Now Playing"
        case .agents: "Coding agents"
        case .shelf: "Shelf"
        case .clipboard: "Clipboard"
        case .notes: "Notes"
        case .vitals: "Vitals"
        case .devTools: "Dev Tools"
        case .stayAwake: "Stay Awake"
        }
    }

    public var symbol: String {
        switch self {
        case .island: "capsule.fill"
        case .line: "character.cursor.ibeam"
        case .notes: "note.text"
        case .nowPlaying, .agents, .shelf, .clipboard, .vitals, .devTools, .stayAwake: part?.symbol ?? ""
        }
    }

    /// It does nothing while this part is off.
    public var part: LiltPart? {
        switch self {
        case .island, .line: nil
        case .nowPlaying: .nowPlaying
        case .agents: .agents
        case .shelf: .shelf
        case .clipboard, .notes: .clipboard
        case .vitals: .vitals
        case .devTools: .devTools
        case .stayAwake: .stayAwake
        }
    }

    /// Where it is stored. The island's shortcut is older than the others and keeps its key.
    public var key: String { self == .island ? "shortcut" : "shortcut." + rawValue }
}

/// Every shortcut the user recorded.
public struct Shortcuts: Equatable, Sendable {
    private var keys: [ShortcutAction: IslandShortcut] = [:]

    public init() {}

    public subscript(action: ShortcutAction) -> IslandShortcut? {
        get { keys[action] }
        set { keys[action] = newValue }
    }

    /// The action that already has the same keys. The first in the list keeps them.
    public func owner(insteadOf action: ShortcutAction) -> ShortcutAction? {
        guard let shortcut = keys[action] else { return nil }
        return ShortcutAction.allCases.prefix { $0 != action }.first { keys[$0] == shortcut }
    }
}
