import Foundation
import Testing
@testable import LiltCore

@Suite("A pointer thrown against the top of the screen")
struct TopEdgeTests {
    /// The island is 32 points high and its top is the screen's.
    private static let top = 1000.0, bottom = 968.0

    /// Throws the pointer up from below the island at this speed, and says when it would open.
    private func delay(speed: Double, guarded: Bool = true, then rest: (inout HoverIntent, TimeInterval) -> Void = { _, _ in }) -> TimeInterval? {
        var intent = HoverIntent(restDuration: 0.35)
        if guarded { intent.topEdge = Self.top }
        var y = Self.bottom - 20, time = 0.0, entered = false
        while y < Self.top {
            y = min(Self.top, y + speed / 120)
            time += 1.0 / 120
            guard y >= Self.bottom else { continue }
            if entered { _ = intent.move(x: 0, y: y, at: time) } else { intent.enter(x: 0, y: y, at: time, moved: true) }
            entered = true
        }
        // The hand comes to rest: the pointer still trembles along the edge.
        for step in 1...3 { _ = intent.move(x: Double(step), y: Self.top, at: time + Double(step) / 120) }
        rest(&intent, time)
        return intent.deadline.map { $0 - time }
    }

    @Test(arguments: [800.0, 1500, 4000, 20000])
    func itHasToRestLongerThere(speed: Double) throws {
        let plain = try #require(delay(speed: speed, guarded: false)), guarded = try #require(delay(speed: speed))
        #expect(plain < 0.4)
        #expect(abs(guarded - plain - HoverIntent.overshootRest) < 1e-6)
    }

    @Test func aHandThatGoesUpSlowlyIsNotMadeToWait() throws {
        #expect(try #require(delay(speed: 200)) < 0.4)
    }

    @Test func comingDownFromTheEdgeIsMeant() throws {
        let deadline = try #require(delay(speed: 3000) { intent, time in
            for step in 1...6 { _ = intent.move(x: 0, y: Self.top - Double(step), at: time + 0.05 + Double(step) / 120) }
        })
        #expect(deadline < 0.45)
    }

    /// The island came to the pointer, which was at the edge already and has been thrown nowhere.
    @Test func anIslandThatGrowsUnderThePointerDoesNotMakeItWait() throws {
        var intent = HoverIntent(restDuration: 0.35)
        intent.topEdge = Self.top
        intent.enter(x: 0, y: Self.top, at: 0)
        #expect(intent.deadline == nil)
        for step in 1...3 { _ = intent.move(x: Double(step) / 2, y: Self.top, at: 5 + Double(step) / 120) }
        #expect(try #require(intent.deadline) < 5.4)
    }

    @Test func turningTheGuardOffCountsForAPointerThatIsThere() throws {
        let deadline = try #require(delay(speed: 3000) { intent, _ in intent.topEdge = nil })
        #expect(deadline < 0.4)
    }

    @Test func itStillOpensForSomeoneWhoStays() throws {
        var fired = false
        _ = delay(speed: 3000) { intent, time in fired = intent.check(at: time + 1) }
        #expect(fired)
    }
}

@Suite("What a drag carries")
struct DragPayloadTests {
    @Test(arguments: [
        ("a file from the Finder", ["public.file-url", "NSFilenamesPboardType", "com.apple.finder.node"], nil, true),
        ("a file that also names itself as an address", ["public.file-url", "public.url"], "file:///Users/me/a.txt", true),
        ("files from an old app", ["NSFilenamesPboardType"], nil, true),
        ("a link in Safari", ["public.url", "public.utf8-plain-text", "WebURLsWithTitlesPboardType"], "https://example.com", false),
        ("a link that brings a file for the Finder", ["public.url", "public.file-url"], "https://example.com/a", false),
        ("a tab in Chrome", ["org.chromium.web-custom-data", "public.url"], "https://example.com", false),
        ("a picture in a web page", ["com.apple.pasteboard.promised-file-url", "public.tiff", "public.url"], "https://example.com/a.png", false),
        ("chosen words", ["public.utf8-plain-text", "public.rtf"], nil, false),
        ("nothing", [], nil, false),
    ] as [(String, [String], String?, Bool)])
    func onlyFilesOpenTheShelf(name: String, types: [String], address: String?, isFiles: Bool) {
        #expect(DragPayload.isFiles(types: types, webAddress: address) == isFiles, "\(name)")
    }
}
