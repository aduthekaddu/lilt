import AppKit
import LiltCore
import Testing
@testable import Lilt

extension PointerTests {
    /// Home's "+" with the keyboard: what is typed there starts a timer or says that it cannot.
    @MainActor
    @Suite("Home's timer field")
    struct HomeTimerFieldTests {
        @Test func whatIsNoLengthStaysToBeCorrected() async throws {
            let island = PointedIsland()
            defer { island.close() }
            var started: [String] = []
            island.actions.startTimer = { started.append("\(Int($0)) \($1)") }
            try await openField(on: island)
            await island.pointer.type("tomorrow")
            island.pointer.press("\r", code: 36)
            await island.pointer.settle(0.1)

            #expect(started.isEmpty)
            #expect(island.controller.model.isEditing, "the wrong text went away without a word")
            let field = try #require(island.pointer.panel.firstResponder as? NSText)
            #expect(field.string == "tomorrow")
            // All of it is selected, so the next letter starts over.
            await island.pointer.type("3m tea")
            island.pointer.press("\r", code: 36)
            await island.until { !island.controller.model.isEditing }
            #expect(started == ["180 tea"])
            #expect(!island.controller.model.isEditing)
        }

        @Test func anEmptyFieldClosesOnReturn() async throws {
            let island = PointedIsland()
            defer { island.close() }
            var started = 0
            island.actions.startTimer = { _, _ in started += 1 }
            try await openField(on: island)
            await island.pointer.type("  ")
            island.pointer.press("\r", code: 36)
            await island.until { !island.controller.model.isEditing }
            #expect(!island.controller.model.isEditing)
            #expect(started == 0)
        }

        private func openField(on island: PointedIsland) async throws {
            await island.open()
            island.controller.send(.selectPage(.home))
            await island.pointer.settle(0.4)
            let plus = try #require(await island.pointer.spoken().first { $0.words == "Another timer" })
            let area = island.pointer.area(of: plus)
            await island.pointer.click(CGPoint(x: area.midX, y: area.midY))
            await island.until { island.controller.model.isEditing && island.pointer.panel.firstResponder is NSText }
            try #require(island.controller.model.isEditing)
        }
    }
}
