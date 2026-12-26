import Foundation

/// A key the island saw while its panel was key.
public struct IslandKeyChord: Equatable, Sendable {
    public var code: UInt16
    public var shift: Bool
    public var control: Bool
    public var option: Bool
    public var command: Bool

    public init(code: UInt16, shift: Bool = false, control: Bool = false, option: Bool = false, command: Bool = false) {
        self.code = code
        self.shift = shift
        self.control = control
        self.option = option
        self.command = command
    }

    /// Hardware code for Escape. Plain Escape closes the island. Any modifier keeps it.
    public static let escapeCode: UInt16 = 53

    /// Plain Escape is the close event. Every other chord is not.
    public var event: IslandEvent? {
        guard code == Self.escapeCode, !shift, !control, !option, !command else { return nil }
        return .escape
    }

    /// Tab, Return, Space and the arrow keys still reach the island's controls.
    /// Shift-Tab counts. Command, option and control do not, so those chords do nothing.
    public var forwardsToControls: Bool {
        guard !control, !option, !command else { return false }
        switch code {
        case 48, 36, 49, 123, 124, 125, 126: return true
        default: return false
        }
    }

    /// What the key does on a page with action buttons: Tab and the arrow keys walk them, Return
    /// and Space press the one reached. The island does this itself, because SwiftUI moves its
    /// focus only in the active app and Lilt never is.
    public var actionEvent: IslandEvent? {
        guard forwardsToControls else { return nil }
        switch code {
        case 36, 49: return .pressSelectedAction
        case 123, 126: return .selectAction(forward: false)
        default: return .selectAction(forward: !shift)
        }
    }
}
