import AppKit
import SwiftUI
import Testing
@testable import Lilt
import LiltCore

/// The bubble beside the right wing, through the real host view and tracking-area code. The panel
/// stays off screen and the pointer is a stand-in (`PointerRig`).
@MainActor
@Suite("Bubble under the pointer", .serialized)
struct BubblePointerTests {
    @Test func restingOnTheBubbleOpensItsPage() throws {
        let rig = try Self.rig()
        defer { rig.close() }
        rig.jump(to: try Self.centre(of: rig))
        #expect(rig.controller.model.pointer == .onBubble)
        rig.moveSlowly(for: 0.6, speed: 10)
        #expect(rig.controller.model.expansion == .expanded(page: .activity("nowplaying"), origin: .hover))
    }

    @Test func clickingTheBubbleOpensItsPage() throws {
        let rig = try Self.rig()
        defer { rig.close() }
        rig.jump(to: try Self.centre(of: rig))
        rig.press()
        #expect(rig.controller.model.expansion == .expanded(page: .activity("nowplaying"), origin: .click))
    }

    /// Menu bar items can sit in the clear space, so the pointer there is on neither of the two.
    @Test func theSpaceAroundTheBubbleIsNotTheIslands() throws {
        let rig = try Self.rig()
        defer { rig.close() }
        let start = NSPoint(x: rig.host.bounds.midX, y: rig.host.bounds.maxY - 100), centre = try Self.centre(of: rig)
        // Once coming from outside, once from the bubble, which has grown by then.
        for from in [start, centre] {
            for spot in ["next to the wing", "next to the bubble", "right of the bubble", "above its left corner", "below its right corner"] {
                rig.jump(to: start)
                rig.jump(to: from)
                let geometry = rig.controller.state.geometry, bubble = try #require(geometry.bubble)
                let radius = bubble.diameter / 2, corner = radius * 0.9
                let point = switch spot {
                case "next to the wing": NSPoint(x: rig.host.bounds.midX + geometry.width / 2 + 2, y: centre.y)
                case "next to the bubble": NSPoint(x: centre.x - radius - 2, y: centre.y)
                case "right of the bubble": NSPoint(x: centre.x + radius + 2, y: centre.y)
                case "above its left corner": NSPoint(x: centre.x - corner, y: centre.y + corner)
                default: NSPoint(x: centre.x + corner, y: centre.y - corner)
                }
                rig.jump(to: point)
                #expect(rig.controller.model.pointer == .outside, "\(spot)")
            }
        }
    }

    /// The corner of the square around the bubble reports moves too, but time spent there is no rest.
    @Test func comingOntoTheBubbleByItsClearCornerCanStillRest() throws {
        let rig = try Self.rig()
        defer { rig.close() }
        let centre = try Self.centre(of: rig)
        rig.jump(to: NSPoint(x: centre.x - 12.8, y: centre.y + 12.8))
        rig.moveSlowly(for: 0.6, speed: 1)
        #expect(rig.controller.model.pointer == .outside)
        rig.moveSlowly(for: 0.6, speed: 20)
        #expect(rig.controller.model.expansion == .expanded(page: .activity("nowplaying"), origin: .hover))
    }

    /// The pointer is thrown over the bubble onto the notch and lies still there. By the time AppKit reports the
    /// bubble, the pointer has gone on.
    @Test(arguments: [true, false])
    func aPointerThrownOverTheBubbleOpensTheIsland(reportsTheIslandToo: Bool) async throws {
        let rig = try Self.rig()
        defer { rig.close() }
        let island = NSPoint(x: rig.host.bounds.midX, y: rig.host.islandRect.midY)
        try rig.reportEntering(at: try Self.centre(of: rig), now: island)
        #expect(rig.controller.model.pointer == .inside)
        if reportsTheIslandToo { try rig.reportEntering(at: island) }
        #expect(await until { rig.controller.model.isExpanded })
    }

    /// The same throw with the key held is for what is under the island.
    @Test func aPointerThrownOverTheBubbleWithTheKeyHeldLeavesTheIslandAlone() throws {
        let rig = try Self.rig()
        defer { rig.close() }
        rig.controller.send(.setBehavior(IslandBehavior(haptics: false, stepAside: .option)))
        rig.host.behaviorChanged()
        rig.host.heldKeys = { .option }
        try rig.reportEntering(at: try Self.centre(of: rig), now: NSPoint(x: rig.host.bounds.midX, y: rig.host.islandRect.midY))
        #expect(rig.controller.state.presentation == .hidden)
    }

    /// The bubble still grows and holds a peek when resting opens nothing.
    @Test func theBubbleIsFoundByItsClearCornerWithoutHoverToOpen() throws {
        let rig = try Self.rig()
        defer { rig.close() }
        rig.controller.send(.setBehavior(IslandBehavior(expandOnHover: false, haptics: false)))
        rig.host.behaviorChanged()
        let centre = try Self.centre(of: rig)
        rig.jump(to: NSPoint(x: centre.x - 12.8, y: centre.y + 12.8))
        #expect(rig.controller.model.pointer == .outside)
        rig.jump(to: centre)
        #expect(rig.controller.model.pointer == .onBubble)
        rig.moveSlowly(for: 0.6, speed: 10)
        #expect(rig.controller.model.expansion == .collapsed)
    }

    @Test func aBubbleThatGoesAwayUnderThePointerIsLeft() throws {
        let rig = try Self.rig()
        defer { rig.close() }
        rig.jump(to: try Self.centre(of: rig))
        rig.controller.send(.end("nowplaying"))
        #expect(rig.controller.model.pointer == .outside)
        #expect(!rig.controller.model.isBreathing)
    }

    private static func rig() throws -> PointerRig {
        let rig = try PointerRig()
        rig.controller.send(.upsert(BubbleRenderTests.music, alert: false))
        rig.controller.send(.upsert(PointerRig.activity(actions: []), alert: false))
        return rig
    }

    private static func centre(of rig: PointerRig) throws -> NSPoint {
        let bubble = try #require(rig.controller.state.geometry.bubble)
        return NSPoint(x: rig.host.bounds.midX + bubble.x, y: rig.host.bounds.maxY - bubble.y)
    }
}

/// The bubble as the island's views draw it, in a window that is never ordered front.
@MainActor
@Suite("Bubble on screen", .serialized)
struct BubbleRenderTests {
    static let music = Activity(id: "nowplaying", source: "nowplaying", priority: .active,
                                content: .nowPlaying(NowPlayingContent(title: "Spring", artist: "A", isPlaying: true, elapsedAnchor: Date(),
                                                                       artworkID: "cover")),
                                startedAt: Date(timeIntervalSince1970: 1_000_000_000))
    /// Drawn in blue, so everything green on screen is the cover.
    private static let script = Activity(id: "ext:cli/build", source: "external:cli", priority: .active,
                                         content: .generic(GenericContent(title: "Building", symbol: "hammer.fill",
                                                                          accent: ActivityColor(red: 0, green: 0, blue: 1))),
                                         startedAt: Date(timeIntervalSince1970: 1_000_000_100))

    /// A circle of its own with the cover in it, and clear space between it and the wing.
    @Test(arguments: [false, true])
    func theCoverIsInTheBubble(reduceMotion: Bool) async throws {
        let island = DrawnIsland(MotionSystem(reduceMotion: reduceMotion))
        defer { island.close() }
        island.controller.send(.upsert(Self.music, alert: false))
        island.controller.send(.upsert(Self.script, alert: false))
        try await island.settle()
        let geometry = island.controller.state.geometry, bubble = try #require(geometry.bubble)
        let picture = try island.picture()
        #expect(picture.isGreen(x: bubble.x, y: bubble.y))
        // Black around the cover, up to the bubble's edge.
        #expect(picture.isBlack(x: bubble.x - bubble.diameter / 2 + 1.5, y: bubble.y))
        #expect(picture.alpha(x: bubble.x - bubble.diameter / 2 - BubbleGeometry.gap / 2, y: bubble.y) == 0)
        #expect(picture.alpha(x: bubble.x + bubble.diameter / 2 + 2, y: bubble.y) == 0)
        #expect(picture.isBlack(x: geometry.width / 2 - 2, y: bubble.y))
        #expect(picture.greenOffBlack == 0)
    }

    /// It comes out of the wing and goes back into it in one piece: the cover is never drawn off
    /// the bubble's black.
    @Test func theCoverMovesWithTheBubble() async throws {
        let island = DrawnIsland(MotionSystem())
        defer { island.close() }
        island.controller.send(.upsert(Self.music, alert: false))
        try await island.settle()
        for event in [IslandEvent.upsert(Self.script, alert: false), .hud(HUDState(kind: .volume, level: 0.5)), .swipe(.up),
                      .clickedBubble, .command(.collapse), .end(Self.script.id)] {
            island.controller.send(event)
            // At least 0.4 seconds, in looks: another test can hold the main thread for longer. A next event
            // that comes after one look meets a page still open, whose cover passes the island's own rounded edge.
            for _ in 0..<27 {
                #expect(try island.picture().greenOffBlack == 0, "\(event)")
                try await Task.sleep(for: .milliseconds(15))
            }
        }
    }

    /// A cover and a symbol do not move, so nothing draws them again.
    @Test func aBubbleAtRestDrawsNothing() async throws {
        let island = DrawnIsland(MotionSystem())
        defer { island.close() }
        island.controller.send(.upsert(Self.music, alert: false))
        island.controller.send(.upsert(Self.script, alert: false))
        try await island.settle()
        #expect(island.meter.cover > 0)
        island.meter.zero()
        try await Task.sleep(for: .seconds(1.2))
        #expect(island.meter.cover == 0)
        #expect(island.controller.pendingWork == 0)
    }
}

/// The island's views in a window that is never ordered front, and what they draw.
@MainActor
final class DrawnIsland {
    let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                      behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    let meter = RenderMeter()
    private let window: NSWindow
    private let hosting: NSView

    /// How far down pictures go. The shadow makes them slow, on the thread every suite shares.
    private let height: CGFloat

    init(_ motion: MotionSystem, height: CGFloat = 10_000) {
        self.height = height
        _ = NSApplication.shared
        controller.updateMotion(motion)
        controller.state.visualizerMode = .still
        let artwork = ArtworkProvider()
        artwork.want("cover", holdPrevious: false)
        artwork.store(NSImage(size: NSSize(width: 40, height: 40), flipped: false) { rect in
            NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1).setFill()
            rect.fill()
            return true
        }, for: "cover")
        let hosting = NSHostingView(rootView: IslandEnvironment(state: controller.state, actions: IslandActions(), artwork: artwork) {
            [weak controller] in controller?.send($0)
        }.environment(\.renderMeter, meter))
        let size = controller.canvasSize
        window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        self.hosting = hosting
    }

    /// Waits until the drawing has stopped changing and the controller has nothing left to do. Counts looks, not seconds:
    /// on a busy Mac an island can take longer than any limit to open, and a picture taken before is not one at rest.
    func settle(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        var last = Data(), unchanged = 0
        for _ in 0..<250 {
            try await Task.sleep(for: .milliseconds(60))
            let now = try picture().pixels
            unchanged = now == last ? unchanged + 1 : 0
            last = now
            if unchanged >= 5, controller.pendingWork == 0 { return }
        }
        Issue.record("The island still moves. \(controller.pendingWork) pieces of work are left.", sourceLocation: sourceLocation)
    }

    func close() {
        controller.send(.command(.collapse))
        window.contentView = nil
        window.close()
    }

    func picture() throws -> Picture {
        let shown = hosting.bounds.intersection(CGRect(x: 0, y: 0, width: .infinity, height: height))
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: shown))
        hosting.cacheDisplay(in: shown, to: rep)
        return Picture(rep: rep, scale: CGFloat(rep.pixelsWide) / hosting.bounds.width)
    }

    /// What is drawn, in points from the island's horizontal centre and top edge.
    struct Picture {
        let rep: NSBitmapImageRep
        let scale: CGFloat

        var pixels: Data { Data(bytes: rep.bitmapData!, count: rep.bytesPerRow * rep.pixelsHigh) }

        private func pixel(_ x: Int, _ y: Int) -> (red: Int, green: Int, blue: Int, alpha: Int) {
            let at = rep.bitmapData! + y * rep.bytesPerRow + x * 4
            return (Int(at[0]), Int(at[1]), Int(at[2]), Int(at[3]))
        }

        private func pixel(x: Double, y: Double) -> (red: Int, green: Int, blue: Int, alpha: Int) {
            pixel(rep.pixelsWide / 2 + Int(x * scale), Int(y * scale))
        }

        func alpha(x: Double, y: Double) -> Int { pixel(x: x, y: y).alpha }
        /// One row of it, to compare with another at once.
        func row(_ y: Double, _ columns: Range<Double>) -> Data {
            let start = rep.pixelsWide / 2 + Int(columns.lowerBound * scale)
            return Data(bytes: rep.bitmapData! + Int(y * scale) * rep.bytesPerRow + start * 4, count: Int((columns.upperBound - columns.lowerBound) * scale) * 4)
        }
        /// How bright it is there, from 0 to 255.
        func light(x: Double, y: Double) -> Int { let at = pixel(x: x, y: y); return (at.red + at.green + at.blue) / 3 }
        func isGreen(x: Double, y: Double) -> Bool { green(x: x, y: y) > 100 }
        /// How much greener than any other colour it is there.
        func green(x: Double, y: Double) -> Int { let at = pixel(x: x, y: y); return at.green - max(at.red, at.blue) }
        func isBlack(x: Double, y: Double) -> Bool { let at = pixel(x: x, y: y); return at.alpha == 255 && max(at.red, at.green, at.blue) < 10 }

        /// Pixels in the menu bar's height that show the cover over something other than black.
        var greenOffBlack: Int {
            var count = 0
            for y in 0..<Int(32 * scale) {
                for x in 0..<rep.pixelsWide {
                    let at = pixel(x, y)
                    if at.alpha < 250, at.green > at.red + 20, at.green > at.blue + 20 { count += 1 }
                }
            }
            return count
        }

        /// Whether anything light is drawn in the rectangle.
        func hasLight(x: Double, y: Double, width: Double, height: Double) -> Bool {
            for row in Int(y * scale)..<Int((y + height) * scale) {
                for column in Int(x * scale)..<Int((x + width) * scale) {
                    let at = pixel(rep.pixelsWide / 2 + column, row)
                    if min(at.red, at.green, at.blue) > 150 { return true }
                }
            }
            return false
        }
    }
}
