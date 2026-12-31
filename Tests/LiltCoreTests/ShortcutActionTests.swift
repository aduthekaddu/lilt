import Foundation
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

    private let now = Date(timeIntervalSinceReferenceDate: 0)

    private func island() -> IslandModel {
        var model = IslandModel()
        for name in ["build", "music"] {
            _ = model.reduce(.upsert(Activity(id: ActivityID(name), source: name, priority: .active, content: .generic(GenericContent(title: name, symbol: "star")),
                                              startedAt: now), alert: false), now: now)
        }
        return model
    }

    @Test func aPagesKeysLeadThereAndCloseTheIslandAgain() {
        var model = island()
        #expect(model.reduce(.pageShortcut(.activity("music")), now: now).contains(.claimKeyboardFocus))
        #expect(model.expansion.page == .activity("music"))
        // The panel may have lost the keyboard to another app, which the model does not hear of, so it asks again.
        #expect(model.reduce(.pageShortcut(.activity("build")), now: now).contains(.claimKeyboardFocus))
        #expect(model.expansion.page == .activity("build"))
        _ = model.reduce(.pageShortcut(.activity("build")), now: now)
        #expect(!model.isExpanded)
        _ = model.reduce(.pageShortcut(.activity("gone")), now: now)
        #expect(!model.isExpanded)
    }

    /// A resting pointer opens the island without the keyboard, which stays with the app in front until keys ask for a page.
    @Test func aPagesKeysBringTheKeyboardToAnIslandThePointerOpened() {
        var model = island()
        _ = model.reduce(.pointerEntered, now: now)
        #expect(!model.reduce(.pointerRested, now: now).contains(.claimKeyboardFocus))
        #expect(model.isExpanded)
        let other: ExpandedPage = model.expansion.page == .activity("music") ? .activity("build") : .activity("music")
        #expect(model.reduce(.pageShortcut(other), now: now).contains(.claimKeyboardFocus))
        #expect(model.expansion.page == other)
    }

    /// The history and the notes are one page, so the keys of the one lead from the other without closing it.
    @Test func keysThatChangedWhatThePageShowsKeepItOpen() {
        var model = island()
        _ = model.reduce(.pointerEntered, now: now)
        _ = model.reduce(.pointerRested, now: now)
        let page = model.expansion.page!
        #expect(model.reduce(.pageShortcut(page, closes: false), now: now).contains(.claimKeyboardFocus))
        #expect(model.expansion.page == page)
        _ = model.reduce(.pageShortcut(page), now: now)
        #expect(!model.isExpanded)
    }

    /// The note is taken off the page, and says so. That is not the user being done with the island.
    @Test func leavingANoteByKeysDoesNotCloseTheIsland() {
        var model = island()
        _ = model.reduce(.pointerEntered, now: now)
        _ = model.reduce(.clicked, now: now)
        let page = model.expansion.page!
        _ = model.reduce(.editing(true), now: now)
        _ = model.reduce(.pointerExited, now: now)
        _ = model.reduce(.pageShortcut(page, closes: false), now: now)
        let effects = model.reduce(.editing(false), now: now)
        #expect(!effects.contains { if case .schedule = $0 { true } else { false } }, "\(effects)")
        #expect(model.isExpanded && !model.isEditing)
    }
}
