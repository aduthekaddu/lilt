import Foundation

/// The keys that open and close the island from any app: one key, held with at least one of
/// Control, Option or Command.
public struct IslandShortcut: Equatable, Sendable {
    public struct Modifiers: OptionSet, Sendable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        public static let control = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)

        /// In the order macOS writes them. The names are also what is stored.
        private static let written: [(modifier: Modifiers, name: String, symbol: String)] = [
            (.control, "control", "⌃"), (.option, "option", "⌥"), (.shift, "shift", "⇧"), (.command, "command", "⌘"),
        ]

        public var names: [String] { Self.written.filter { contains($0.modifier) }.map(\.name) }
        public var symbols: String { Self.written.filter { contains($0.modifier) }.map(\.symbol).joined() }

        init?(name: String) {
            guard let match = Self.written.first(where: { $0.name == name }) else { return nil }
            self = match.modifier
        }
    }

    /// The key's place on the keyboard, the same in every layout.
    public let keyCode: UInt16
    public let modifiers: Modifiers

    /// nil without Control, Option or Command: a key alone or with Shift types.
    public init?(keyCode: UInt16, modifiers: Modifiers) {
        guard !modifiers.isDisjoint(with: [.control, .option, .command]) else { return nil }
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// The text kept in the preferences: "control+option+37".
    public var stored: String { (modifiers.names + [String(keyCode)]).joined(separator: "+") }

    /// Reads `stored`, and the names of the three shortcuts Lilt 1.0.0 offered.
    public init?(stored: String) {
        switch stored {
        case "controlOptionSpace": self.init(keyCode: 49, modifiers: [.control, .option])
        case "controlOptionL": self.init(keyCode: 37, modifiers: [.control, .option])
        case "optionCommandL": self.init(keyCode: 37, modifiers: [.option, .command])
        default:
            var parts = stored.split(separator: "+").map(String.init)
            guard let keyCode = parts.popLast().flatMap(UInt16.init) else { return nil }
            var modifiers = Modifiers()
            for part in parts {
                guard let modifier = Modifiers(name: part) else { return nil }
                modifiers.insert(modifier)
            }
            self.init(keyCode: keyCode, modifiers: modifiers)
        }
    }
}
