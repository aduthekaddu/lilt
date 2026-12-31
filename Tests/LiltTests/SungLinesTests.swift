import AppKit
import LiltCore
import Testing
@testable import Lilt

extension PointerTests {
    /// The words on the open Now Playing page, with a pointer and two fingers.
    @MainActor
    @Suite("Words of the song")
    struct SungLinesTests {
        /// Twelve lines, five seconds each.
        private static let lyrics = SyncedLyrics(lrc: (0..<12).map { "[00:\(String(format: "%02d", $0 * 5))]Line number \($0 + 1)" }.joined(separator: "\n"))!

        /// A paused song, so that nothing moves but what the test moves.
        private func show(_ position: TimeInterval, on island: PointedIsland) {
            var song = NowPlayingContent(title: "Kettle", artist: "Somebody", isPlaying: false, duration: 200, elapsed: position, elapsedAnchor: Date())
            song.lyrics = .showing(.synced(Self.lyrics))
            island.controller.send(.upsert(Activity(id: NowPlayingSource.activityID, source: "nowplaying", priority: .active, content: .nowPlaying(song), startedAt: .distantPast), alert: false))
        }

        private func open(at position: TimeInterval) async -> (PointedIsland, () -> [MediaCommand]) {
            let island = PointedIsland()
            var sent: [MediaCommand] = []
            island.actions.media = { sent.append($0) }
            show(position, on: island)
            await island.open()
            island.controller.send(.pointerEntered)
            island.controller.send(.selectPage(.activity(NowPlayingSource.activityID)))
            await island.pointer.settle(0.8)
            return (island, { sent })
        }

        private func area(of words: String, on island: PointedIsland) async -> CGRect? {
            await island.pointer.spoken().first { $0.words == words }.map { island.pointer.area(of: $0) }
        }

        /// Waits until the middle of the words is at `y`. Under the pointer their box is a little larger.
        private func stands(_ words: String, at y: CGFloat, on island: PointedIsland) async -> Bool {
            for _ in 0..<60 {
                if let area = await area(of: words, on: island), abs(area.midY - y) < 1.5 { return true }
                await island.pointer.settle(0.05)
            }
            return false
        }

        /// The player answers a little later. The line does not wait for it.
        @Test func aClickedLineIsWhereTheSongGoes() async throws {
            let (island, sent) = await open(at: 1)
            defer { island.close() }
            let place = try #require(await area(of: "Line number 1", on: island)).midY
            let next = try #require(await area(of: "Line number 3", on: island))
            #expect(next.midY > place + 40)
            await island.pointer.click(CGPoint(x: next.minX + 30, y: next.midY))
            #expect(sent() == [.seek(10)])
            #expect(await stands("Line number 3", at: place, on: island))
            show(10, on: island)
            await island.pointer.settle(0.3)
            #expect(await stands("Line number 3", at: place, on: island))
        }

        /// Reading ahead, the words stay under the fingers when the next line is sung, and go back to the song later.
        @Test func twoFingersReadAheadOfTheSong() async throws {
            let (island, sent) = await open(at: 1)
            defer { island.close() }
            let host = try #require(island.pointer.panel.contentView as? IslandHostView)
            let place = try #require(await area(of: "Line number 1", on: island)).midY
            let fourth = try #require(await area(of: "Line number 4", on: island)).midY
            var trackpad = Trackpad(naturalScrolling: true)
            let middle = NSPoint(x: host.bounds.midX, y: host.bounds.maxY - place - 40)
            for event in try trackpad.gesture(x: 0, y: -8, steps: 10) { #expect(host.scrolled(event, at: middle)) }
            #expect(island.controller.model.isExpanded, "reading on closed the island")
            #expect(await stands("Line number 4", at: fourth - 80, on: island))
            show(6, on: island)
            await island.pointer.settle(0.4)
            #expect(await stands("Line number 4", at: fourth - 80, on: island))
            await island.pointer.settle(2.6)
            #expect(await stands("Line number 2", at: place, on: island))
            // Sideways they still turn the page.
            for event in try trackpad.gesture(x: -30, y: 0, steps: 10) { #expect(host.scrolled(event, at: middle)) }
            #expect(island.controller.model.expansion.page == .home)
            #expect(sent().isEmpty)
        }

        /// Lines are drawn a little beyond their room, for the way in and out. The buttons above take their own clicks.
        @Test func aLineOutOfSightTakesNoClick() async throws {
            let (island, sent) = await open(at: 41)
            defer { island.close() }
            let play = try #require(await area(of: "Play", on: island))
            await island.pointer.click(CGPoint(x: play.midX, y: play.midY))
            #expect(sent() == [.togglePlayPause])
        }
    }
}

@MainActor
@Suite("How a line is set")
struct SetLineTests {
    private let font = NSFont.systemFont(ofSize: 19, weight: .bold)

    @Test func aLongLineBreaksBetweenWordsAndKeepsThemAll() {
        let text = "The window glows and nobody is home to see it glow tonight"
        let line = SetLine(text, font: font, width: 260)
        #expect(line.words.map(\.text) == text.split(separator: " ").map(String.init))
        #expect(line.words.last!.row >= 1)
        #expect(line.height == CGFloat(line.words.last!.row + 1) * line.rowHeight)
        #expect(line.words.allSatisfy { $0.x >= 0 && $0.x + $0.width <= 260.5 })
        // The second row starts at the left again.
        #expect(line.words.first { $0.row == 1 }!.x == 0)
    }

    /// The light never jumps back, and is at the end when every character is lit.
    @Test(arguments: ["The window glows and nobody is home to see it glow tonight", "النافذة تضيء ولا أحد في البيت ليراها الليلة", "窓が光っているのに誰も家にいないからそれを見る人はいない夜"])
    func theLightGoesFromEndToEnd(text: String) {
        let line = SetLine(text, font: font, width: 220)
        let steps = (0...text.count * 4).map { line.distance(lit: Double($0) / 4) }
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0 <= $1 + 0.01 })
        #expect(steps.first == 0)
        #expect(abs(steps.last! - line.length) < 1)
        #expect(line.words.last!.row >= 1)
    }

    @Test func anArabicLineStandsAtTheRightAndIsLitFromThere() throws {
        let line = SetLine("النافذة تضيء الليلة", font: font, width: 400)
        #expect(line.isRightToLeft)
        let first = try #require(line.words.first), last = try #require(line.words.last)
        #expect(first.x > last.x)
        #expect(abs(first.x + first.width - 400) < 1)
        #expect(first.start == 0 && last.start > 0)
    }

    @Test func withoutWordsThereIsNoLine() {
        #expect(SetLine("", font: font, width: 300).height == 0)
    }
}

@Suite("How a line looks")
struct LineLookTests {
    @Test func theFurtherAwayTheLessInFocus() {
        let now = LineLook(.now, .init()), next = LineLook(.next(1), .init()), later = LineLook(.next(3), .init())
        #expect(now.blur == 0 && now.scale == 1)
        #expect(next.blur > 0 && later.blur > next.blur && LineLook(.next(9), .init()).blur < 3)
        #expect(LineLook(.past(1), .init()).dim < next.dim)
    }

    /// Who scrolls, points at a line or needs more contrast can read every line.
    @Test(arguments: [LineLook.Circumstances(isHovered: true), .init(isRead: true), .init(hasMoreContrast: true)])
    func whatIsReadIsLegible(circumstances: LineLook.Circumstances) {
        let look = LineLook(.next(4), circumstances)
        #expect(look.blur == 0 && look.dim >= 0.6)
    }

    @Test func nothingShrinksOrBlursWithReducedMotion() {
        for turn in [LineLook.Turn.past(3), .now, .next(2)] {
            let look = LineLook(turn, .init(isPressed: true, reducesMotion: true))
            #expect(look.blur == 0 && look.scale == 1)
        }
    }
}

/// Lilt says once how a line goes, and the window server does it. What is checked here is what it is told.
@MainActor
@Suite("Drawing the words")
struct LinesViewTests {
    private static let lyrics = SyncedLyrics(lrc: "[00:01.00]The window glows\n[00:05.00]And nobody is home\n[00:09.00]To see it")!
    private let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 400, height: 180), styleMask: [.borderless], backing: .buffered, defer: false)
    private let view = LinesView(frame: NSRect(x: 0, y: 0, width: 400, height: 180))

    init() {
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
    }

    private func show(at position: TimeInterval, playing: Bool = true, anchor: Date = Date(), reduces: Bool = false) {
        let song = NowPlayingContent(title: "Kettle", artist: "Somebody", isPlaying: playing, duration: 200, elapsed: position, elapsedAnchor: anchor)
        let set = LineSetter.set(Self.lyrics, width: 360, openSize: .standard), moment = Self.lyrics.moment(of: song, at: Date())
        view.show(.init(content: song, lyrics: Self.lyrics, set: set, moment: moment, shift: set.stage.focus(at: moment) - 38, isRead: false, hovered: nil, pressed: nil,
                        reducesMotion: reduces, hasMoreContrast: false, point: 1))
    }

    /// The light on the first row of a line.
    private func light(_ index: Int) throws -> CALayer {
        func find(_ layer: CALayer) -> CALayer? { layer.mask ?? layer.sublayers?.lazy.compactMap(find).first }
        return try #require(view.lines[index].flatMap { find($0.root) })
    }

    @Test func theLightRunsOnceForALine() throws {
        defer { window.close() }
        show(at: 1.1)
        let run = try #require(try light(0).animation(forKey: "position.x") as? CAKeyframeAnimation)
        let places = try #require(run.values as? [CGFloat])
        #expect(places.count > 5 && zip(places, places.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(try light(1).animation(forKey: "position.x") == nil)
        // The player says again where the song is, and nothing starts over.
        show(at: 1.1, anchor: Date())
        #expect(try light(0).animation(forKey: "position.x")?.beginTime == run.beginTime)
        // But it follows when the song jumps.
        show(at: 5.1)
        #expect(try light(1).animation(forKey: "position.x") != nil)
    }

    @Test func aPausedSongKeepsTheLightWhereItIs() throws {
        defer { window.close() }
        show(at: 1.4)
        show(at: 1.4, playing: false)
        let light = try light(0), end = light.bounds.width / 2
        #expect(light.animation(forKey: "position.x") == nil)
        #expect(light.position.x > 20 && light.position.x < end)
    }

    @Test func withReducedMotionALineIsLitAtOnceAndNothingMoves() throws {
        defer { window.close() }
        show(at: 1.1, reduces: true)
        show(at: 5.1, reduces: true)
        #expect(try light(1).animation(forKey: "position.x") == nil)
        #expect(view.lines.values.allSatisfy { $0.root.animation(forKey: "position.y") == nil })
        let words = LineSetter.set(Self.lyrics, width: 360, openSize: .standard).lines[1].rows[0]
        #expect(try light(1).position.x > words.width)
    }

    /// The lines go up by as much as one takes, one after the other.
    @Test func theLinesFollowOneAfterTheOther() throws {
        defer { window.close() }
        show(at: 1.1)
        let before = view.lines.mapValues { $0.root.position.y }
        show(at: 5.1)
        let moves = try (0...2).map { try #require(view.lines[$0]?.root.animation(forKey: "position.y") as? CASpringAnimation) }
        #expect(moves[0].beginTime < moves[1].beginTime && moves[1].beginTime < moves[2].beginTime)
        let step = LineSetter.set(Self.lyrics, width: 360, openSize: .standard).stage.focus(at: .init(line: 1, isResting: false))
        for index in 0...2 { #expect(abs(view.lines[index]!.root.position.y - before[index]! - step) < 0.01) }
    }
}

@MainActor
@Suite("Behind the words")
struct BehindTheWordsTests {
    /// macOS counts no window of a test program as seen.
    private final class SeenWindow: NSWindow {
        var isCovered = false { didSet { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) } }
        override var occlusionState: NSWindow.OcclusionState { isCovered ? [] : [.visible] }
    }

    private func cover(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 40, height: 40), flipped: false) { area in
            color.setFill()
            area.fill()
            return true
        }
    }

    /// Reading what the user scrolls, and not what the song moves.
    @Test func theReaderTellsOnlyOfTheUser() {
        let view = ScrollReaderView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        var told: [CGFloat] = []
        view.scrolled = { told.append($0) }
        view.show(place: 30, end: 200)
        view.show(place: 80, end: 200)
        view.setFrameSize(NSSize(width: 300, height: 140))
        view.layoutSubtreeIfNeeded()
        #expect(told.isEmpty)
        #expect(view.contentView.bounds.minY == 80)
        view.contentView.scroll(to: NSPoint(x: 0, y: 95))
        #expect(told == [95])
        // Clicks are for the lines under it.
        #expect(view.hitTest(NSPoint(x: 20, y: 20)) == nil)
    }

    /// White words have to stand out from it, and a grey cover has no light to give.
    @Test func aBrightCoverShinesLess() throws {
        let deep = try #require(CoverLightView.light(of: cover(NSColor(srgbRed: 0.5, green: 0.1, blue: 0.3, alpha: 1)))).strength
        let bright = try #require(CoverLightView.light(of: cover(NSColor(srgbRed: 1, green: 0.85, blue: 0.6, alpha: 1)))).strength
        let white = try #require(CoverLightView.light(of: cover(.white))).strength
        #expect(deep > bright && bright > white && white > 0)
        #expect(deep <= 0.55)
    }

    @Test func theLightMovesOnlyWhileTheSongPlaysAndSomebodySeesIt() throws {
        let window = SeenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = CoverLightView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = view
        let copies = try #require(view.layer?.sublayers)
        func moves() -> Bool { copies.allSatisfy { $0.animation(forKey: "drift") != nil } }
        func rests() -> Bool { copies.allSatisfy { $0.animation(forKey: "drift") == nil } }
        // A Mac in Low Power Mode shows it standing still.
        let mayMove = !ProcessInfo.processInfo.isLowPowerModeEnabled
        view.show(cover(.systemPink), id: "a", drifts: false)
        #expect(rests())
        view.show(cover(.systemPink), id: "a", drifts: true)
        #expect(moves() == mayMove)
        window.isCovered = true
        #expect(rests())
        window.isCovered = false
        #expect(moves() == mayMove)
        view.show(cover(.systemPink), id: "a", drifts: false)
        #expect(rests())
    }
}
