import AppKit
import LiltCore
import Testing
@testable import Lilt

extension PointerTests {
    /// The real Notes editor on the open island, clicked, typed in and swiped off screen.
    @MainActor
    @Suite("Notes page")
    struct NotesPageTests {
        /// Reported by a user: with the cursor in a note, two fingers no longer changed the page.
        @Test func aSwipeLeavesANoteThatIsBeingWritten() async throws {
            let island = PointedIsland()
            defer { island.close() }
            var note = ""
            island.actions.updateScratchpad = { note = $0 }
            let notes = Activity(id: IslandModel.clipboardID, source: "clipboard", priority: .background,
                                 content: .clipboard(ClipboardContent(mode: .scratchpad)), startedAt: Date())
            island.controller.send(.upsert(notes, alert: false))
            await island.open()
            // On the page, as the hand that swipes it is.
            island.controller.send(.pointerEntered)
            island.controller.send(.selectPage(.activity(IslandModel.clipboardID)))
            await island.pointer.settle(0.4)

            await island.pointer.click(island.body(fromRight: 200, fromTop: 80))
            await island.until { island.controller.model.isEditing && island.pointer.panel.firstResponder is NSText }
            try #require(island.controller.model.isEditing)
            await island.pointer.type("Buy milk")
            #expect(note == "Buy milk")

            let host = try #require(island.pointer.panel.contentView as? IslandHostView)
            let middle = NSPoint(x: host.bounds.midX, y: host.bounds.maxY - 100)
            var trackpad = Trackpad(naturalScrolling: true)
            for event in try trackpad.gesture(x: -30, y: 0, steps: 10) { host.scrolled(event, at: middle) }
            #expect(island.controller.model.expansion.page == .home)
            #expect(!island.controller.model.isEditing)
            // The note may still be sliding away. It has let go of the keys, so none is lost in it.
            #expect(!(island.pointer.panel.firstResponder is NSText))
            #expect(note == "Buy milk")
        }
    }
}
