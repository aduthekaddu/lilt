import Foundation

/// A key the island saw while its panel was key.
public struct IslandKeyChord: Equatable, Sendable {
    public var code: UInt16
    public var shift: Bool
    public var control: Bool
    public var option: Bool
    public var command: Bool
    /// The key is held down, and this is not its first press.
    public var isRepeat: Bool

    public init(code: UInt16, shift: Bool = false, control: Bool = false, option: Bool = false, command: Bool = false, isRepeat: Bool = false) {
        self.code = code
        self.shift = shift
        self.control = control
        self.option = option
        self.command = command
        self.isRepeat = isRepeat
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
    /// and Space press the one reached, and plain 1, 2, or 3 presses that button directly.
    /// The island does this itself, because SwiftUI moves its focus only in the active app and Lilt never is.
    public var actionEvent: IslandEvent? {
        if let index = quickActionIndex { return .pressAction(index: index) }
        guard forwardsToControls else { return nil }
        switch code {
        case 36, 49: return .pressSelectedAction
        case 123, 126: return .selectAction(forward: false)
        default: return .selectAction(forward: !shift)
        }
    }

    /// The same where the keys are on `control`: left and right move a slider, and up and down go on from it.
    public func actionEvent(on control: PageControl?) -> IslandEvent? {
        guard case .size = control, forwardsToControls, code == 123 || code == 124 else { return actionEvent }
        return .stepSize(larger: code == 124)
    }

    /// A held key walks on, but it presses a button only once: the next question may be there by then.
    public var isHeldPress: Bool {
        switch actionEvent {
        case .pressAction, .pressSelectedAction: isRepeat
        default: false
        }
    }

    /// Plain 1, 2, or 3 presses the matching action button on a question or approval page.
    public var quickActionIndex: Int? {
        guard !shift, !control, !option, !command else { return nil }
        switch code {
        case 18: return 0
        case 19: return 1
        case 20: return 2
        default: return nil
        }
    }

    /// Plain `[` and `]` step through open island pages while the island holds keyboard focus.
    public var pageStepEvent: IslandEvent? {
        guard !shift, !control, !option, !command else { return nil }
        switch code {
        case 33: return .stepPage(forward: false)
        case 30: return .stepPage(forward: true)
        default: return nil
        }
    }

    /// Command-V pastes clipboard items onto the shelf while the island is open and not editing text.
    public var isPaste: Bool {
        code == 9 && command && !shift && !control && !option
    }

    /// Command-D toggles Duo split view when two live activities are running.
    public var isToggleDuo: Bool {
        code == 2 && command && !shift && !control && !option
    }

    /// Command-K opens the quick line on the open island.
    public var isOpenLine: Bool {
        code == 40 && command && !shift && !control && !option
    }

    /// Command-T tears the open page's activity off the island, so that it floats.
    public var isFloat: Bool {
        code == 17 && command && !shift && !control && !option
    }

    /// Shift-Command-T puts everything that floats back.
    public var isDockAll: Bool {
        code == 17 && command && shift && !control && !option
    }

    /// Command-P pins or unpins the open island so it stays visible while working in other apps.
    public var isPinToggle: Bool {
        code == 35 && command && !shift && !control && !option
    }
}

public enum ShelfCommand: Equatable, Sendable {
    case select(ShelfSelection.Action)
    case open(ShelfItem), preview(ShelfItem)
    case copy([ShelfItem]), remove([ShelfItem])
}

extension IslandKeyChord {
    public func shelfCommand(_ shelf: ShelfContent, selection: ShelfSelection, row: ShelfRow) -> ShelfCommand? {
        guard !control, !option, !shift, !shelf.items.isEmpty else { return nil }
        if command {
            switch code {
            case 0: return .select(.all)
            case 8:
                let files = selection.pickup(shelf.items)
                return files.isEmpty ? nil : .copy(files)
            default: return nil
            }
        }
        switch code {
        case 123, 124, 125, 126: return .select(.move(forward: code == 124 || code == 125, row: row))
        case 36, 76, 49:
            guard let file = shelf.items.first(where: { $0.path == selection.focus && $0.isAvailable }) else { return nil }
            return code == 49 ? .preview(file) : .open(file)
        case 51, 117:
            let selected = shelf.items.filter { selection.paths.contains($0.path) }
            return selected.isEmpty ? nil : .remove(selected)
        default: return nil
        }
    }
}
