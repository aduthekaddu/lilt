import AppKit
import LiltCore
import Testing
@testable import Lilt

@MainActor
@Suite("Cover and shelf clicks", .serialized)
struct OpenPlayerTests {
    @Test func aClickOnTheCoverOpensThePlayerAndKeepsTheIslandOpen() async throws {
        let island = PointedIsland()
        defer { island.close() }
        var opened: [String] = []
        island.actions.openApp = { opened.append($0) }
        island.controller.send(.upsert(Activity(
            id: "nowplaying", source: "nowplaying", priority: .active,
            content: .nowPlaying(NowPlayingContent(title: "Spring", artist: "A", sourceBundleID: "com.example.player",
                                                   isPlaying: false, duration: 200, elapsedAnchor: Date())),
            startedAt: Date()), alert: false))
        island.controller.send(.selectPage(.activity("nowplaying")))
        await island.open()
        await island.pointer.settle(0.4)
        let cover = try #require(await island.pointer.spoken().first { $0.words.contains("Open player") })
        let area = island.pointer.area(of: cover)
        await island.pointer.click(CGPoint(x: area.midX, y: area.midY))
        #expect(opened == ["com.example.player"])
        #expect(island.controller.model.isExpanded)
        // The whole cover answers, not just its middle.
        await island.pointer.click(CGPoint(x: area.minX + 6, y: area.maxY - 6))
        #expect(opened.count == 2)
    }

    /// Trackpads without a secondary click use Control for the menu.
    @Test func aControlClickOnAShelfFileAsksForItsMenu() throws {
        final class Below: NSView {
            var asked = 0
            override func rightMouseDown(with event: NSEvent) { asked += 1 }
        }
        let below = Below(), handle = ShelfPickup.Handle()
        below.addSubview(handle)
        var clicks = 0
        handle.click = { _ in clicks += 1 }
        let press = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: .control, timestamp: 0,
                                                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        handle.mouseDown(with: press)
        handle.mouseUp(with: press)
        #expect(below.asked == 1)
        #expect(clicks == 0)
    }
}
