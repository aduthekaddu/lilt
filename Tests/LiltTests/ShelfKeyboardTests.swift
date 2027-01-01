import AppKit
import LiltCore
import Testing
@testable import Lilt

@MainActor
struct ShelfKeyboardTests {
    @Test func keyboardPicksUpFilesAndEscapeClearsBeforeClosing() {
        _ = NSApplication.shared
        let controller = IslandController(notch: GalleryTests.notch, behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        controller.watchClicks = { _ in nil }
        let actions = IslandActions()
        var opened: [String] = []
        var removed: [String] = []
        actions.openShelfItem = { opened.append($0.name) }
        actions.removeShelfItems = { removed = $0 }
        let window = IslandWindow(controller: controller, actions: actions, artwork: ArtworkProvider())
        controller.onKeyboardFocus = nil
        defer {
            controller.send(.command(.collapse))
            window.panel.contentView = nil
            window.panel.close()
        }
        controller.send(.upsert(Activity(id: IslandModel.shelfID, source: "test", priority: .background,
                                         content: OpenPage.shelf(1...6), startedAt: Date()), alert: false))
        controller.send(.clicked)
        controller.send(.selectPage(.activity(IslandModel.shelfID)))
        let key = window.panel.onKey
        #expect(key?(IslandKeyChord(code: 36)) == false)
        #expect(key?(IslandKeyChord(code: 124)) == true)
        #expect(key?(IslandKeyChord(code: 36)) == true)
        #expect(opened == ["3.txt"])
        #expect(key?(IslandKeyChord(code: 0, command: true)) == true)
        window.panel.onEscape?()
        #expect(controller.model.isExpanded)
        #expect(key?(IslandKeyChord(code: 51)) == false)
        #expect(key?(IslandKeyChord(code: 0, command: true)) == true)
        #expect(key?(IslandKeyChord(code: 51)) == true)
        #expect(removed == (1...6).map { "/tmp/lilt-no-such-\($0).txt" })
        window.panel.onEscape?()
        #expect(!controller.model.isExpanded)
    }
}
