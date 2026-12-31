import Testing
@testable import LiltCore

@Suite("Shortcut actions")
struct ShortcutActionTests {
    @Test func everyActionHasItsOwnNameAndKey() {
        #expect(Set(ShortcutAction.allCases.map(\.key)).count == ShortcutAction.allCases.count)
        #expect(Set(ShortcutAction.allCases.map(\.title)).count == ShortcutAction.allCases.count)
        #expect(ShortcutAction.allCases.allSatisfy { !$0.symbol.isEmpty })
        // Earlier versions stored the only shortcut there was here.
        #expect(ShortcutAction.island.key == "shortcut")
    }

    @Test func theFirstOfTwoWithTheSameKeysKeepsThem() {
        var shortcuts = Shortcuts()
        let keys = IslandShortcut(keyCode: 37, modifiers: [.control, .option])
        shortcuts[.shelf] = keys
        #expect(shortcuts.owner(insteadOf: .shelf) == nil)
        shortcuts[.island] = keys
        #expect(shortcuts.owner(insteadOf: .shelf) == .island)
        #expect(shortcuts.owner(insteadOf: .island) == nil)
        #expect(shortcuts.owner(insteadOf: .notes) == nil)
    }
}
