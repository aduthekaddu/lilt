import Testing
@testable import LiltCore

@Suite("Island shortcut")
struct IslandShortcutTests {
    @Test func itNeedsControlOptionOrCommand() {
        #expect(IslandShortcut(keyCode: 37, modifiers: []) == nil)
        #expect(IslandShortcut(keyCode: 37, modifiers: .shift) == nil)
        for modifier: IslandShortcut.Modifiers in [.control, .option, .command, [.shift, .command]] {
            #expect(IslandShortcut(keyCode: 37, modifiers: modifier) != nil)
        }
    }

    /// The values Lilt 1.0.0 stored: Space is key 49 and L is key 37.
    @Test func theShortcutsOfVersionOneStillLoad() {
        #expect(IslandShortcut(stored: "controlOptionSpace") == IslandShortcut(keyCode: 49, modifiers: [.control, .option]))
        #expect(IslandShortcut(stored: "controlOptionL") == IslandShortcut(keyCode: 37, modifiers: [.control, .option]))
        #expect(IslandShortcut(stored: "optionCommandL") == IslandShortcut(keyCode: 37, modifiers: [.option, .command]))
        #expect(IslandShortcut(stored: "none") == nil)
    }

    @Test func aStoredShortcutReadsBackTheSame() throws {
        let shortcut = try #require(IslandShortcut(keyCode: 122, modifiers: [.shift, .command, .control, .option]))
        #expect(shortcut.stored == "control+option+shift+command+122")
        #expect(IslandShortcut(stored: shortcut.stored) == shortcut)
        #expect(shortcut.modifiers.symbols == "⌃⌥⇧⌘")
    }

    @Test(arguments: ["", "+", "37", "shift+37", "control+", "control+L", "hyper+37", "control+-1", "control+70000"])
    func anythingElseIsNoShortcut(stored: String) {
        #expect(IslandShortcut(stored: stored) == nil)
    }
}
