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

            _ = try await write(on: island)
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

        /// It took the edit before, and cut the end of the note to make room for it.
        @Test func aFullNoteTakesNoMoreAndLosesNothing() async throws {
            let island = PointedIsland()
            defer { island.close() }
            var saved: [String] = []
            func show(_ note: String) {
                island.controller.send(.upsert(Activity(id: IslandModel.clipboardID, source: "clipboard", priority: .background,
                                                        content: .clipboard(ClipboardContent(scratchpad: note, mode: .scratchpad)),
                                                        startedAt: Date()), alert: false))
            }
            island.actions.updateScratchpad = {
                saved.append($0)
                show($0)
            }
            let full = String(repeating: "All of it. ", count: ClipboardContent.maximumNoteLength / 11 + 1).prefix(ClipboardContent.maximumNoteLength)
            show(String(full))
            await island.open()
            island.controller.send(.pointerEntered)
            island.controller.send(.selectPage(.activity(IslandModel.clipboardID)))
            await island.pointer.settle(0.4)
            let text = try await write(on: island)
            text.setSelectedRange(NSRange(location: 0, length: 0))
            await island.pointer.type("x")
            #expect(text.string == full)
            #expect(saved.isEmpty)
            #expect(await island.pointer.spoken().contains { $0.words == "This note is full" })
            // A word goes, and there is room for a letter.
            text.setSelectedRange(NSRange(location: 0, length: 4))
            await island.pointer.type("x")
            #expect(text.string == "x" + full.dropFirst(4))
            #expect(saved.last == text.string)
            #expect(await !island.pointer.spoken().contains { $0.words == "This note is full" })
            // Clear does not go through the editor.
            text.setSelectedRange(NSRange(location: 0, length: 0))
            await island.pointer.type("four")
            #expect(await island.pointer.spoken().contains { $0.words == "This note is full" })
            show("")
            await island.until { text.string.isEmpty }
            #expect(await !island.pointer.spoken().contains { $0.words == "This note is full" })
        }

        /// Text that was too long to paste leaves a short note short, and the words are not about it for ever.
        @Test func aNoteThatRefusedALongPasteIsNotFullAgainWhenItsWordsComeBack() async throws {
            let island = PointedIsland()
            defer { island.close() }
            func show(_ note: String) {
                island.controller.send(.upsert(Activity(id: IslandModel.clipboardID, source: "clipboard", priority: .background,
                                                        content: .clipboard(ClipboardContent(scratchpad: note, mode: .scratchpad)),
                                                        startedAt: Date()), alert: false))
            }
            island.actions.updateScratchpad = { show($0) }
            show("milk")
            await island.open()
            island.controller.send(.pointerEntered)
            island.controller.send(.selectPage(.activity(IslandModel.clipboardID)))
            await island.pointer.settle(0.4)
            let text = try await write(on: island)
            text.setSelectedRange(NSRange(location: 4, length: 0))
            text.insertText(String(repeating: "x", count: ClipboardContent.maximumNoteLength), replacementRange: text.selectedRange())
            await island.pointer.settle(0.2)
            #expect(text.string == "milk")
            #expect(await island.pointer.spoken().contains { $0.words == "This note is full" })
            await island.pointer.type("s")
            #expect(await !island.pointer.spoken().contains { $0.words == "This note is full" })
            text.deleteBackward(nil)
            await island.pointer.settle(0.2)
            #expect(text.string == "milk")
            #expect(await !island.pointer.spoken().contains { $0.words == "This note is full" })
        }

        /// AppKit's scroll view, once it hears of a gesture, takes it and the next one for itself: in the running app
        /// the page stopped under the fingers. So it hears of none, and a long note is still read with them.
        @Test func aLongNoteIsReadAndStillSwipedAway() async throws {
            let island = PointedIsland()
            defer { island.close() }
            let note = (1...20).map { "Line \($0)" }.joined(separator: "\n")
            island.controller.send(.upsert(Activity(id: IslandModel.clipboardID, source: "clipboard", priority: .background,
                                                    content: .clipboard(ClipboardContent(scratchpad: note, mode: .scratchpad)), startedAt: Date()), alert: false))
            await island.open()
            island.controller.send(.pointerEntered)
            island.controller.send(.selectPage(.activity(IslandModel.clipboardID)))
            await island.pointer.settle(0.4)

            let host = try #require(island.pointer.panel.contentView as? IslandHostView)
            let text = try #require(host.descendant(NSScrollView.self))
            let middle = NSPoint(x: host.bounds.midX, y: host.bounds.maxY - 100)
            var trackpad = Trackpad(naturalScrolling: true)
            for event in try trackpad.gesture(x: 0, y: -10, steps: 10) { #expect(host.scrolled(event, at: middle)) }
            #expect(island.controller.model.isExpanded, "reading on closed the island")
            #expect(text.contentView.bounds.minY > 40)
            for event in try trackpad.gesture(x: 0, y: 30, steps: 10) { #expect(host.scrolled(event, at: middle)) }
            #expect(text.contentView.bounds.minY == 0)
            // The text goes as far as the fingers, also when that is less than it takes to see their direction.
            for event in try trackpad.gesture(x: 0, y: -2, steps: 3) { #expect(host.scrolled(event, at: middle)) }
            #expect(text.contentView.bounds.minY == 6)
            for event in try trackpad.gesture(x: 1, y: -7, steps: 4) { #expect(host.scrolled(event, at: middle)) }
            #expect(text.contentView.bounds.minY == 34)
            for event in try trackpad.gesture(x: -30, y: 0, steps: 10) { #expect(host.scrolled(event, at: middle)) }
            #expect(island.controller.model.expansion.page == .home)
        }

        /// The cursor goes into the note without a click. On macOS 26 a text view waits inside a press until the button
        /// comes up, and these tests hold the main thread. A release posted for it can stop the main run loop, which
        /// ends the test run with exit code 0 and the rest of the tests not run.
        private func write(on island: PointedIsland) async throws -> NSTextView {
            let text = try #require(island.pointer.panel.contentView?.descendant(NSTextView.self))
            island.pointer.panel.makeFirstResponder(text)
            await island.until { island.controller.model.isEditing }
            try #require(island.controller.model.isEditing && island.pointer.panel.firstResponder === text)
            return text
        }
    }
}

private extension NSView {
    func descendant<V: NSView>(_ type: V.Type) -> V? {
        (self as? V) ?? subviews.lazy.compactMap { $0.descendant(type) }.first
    }
}
