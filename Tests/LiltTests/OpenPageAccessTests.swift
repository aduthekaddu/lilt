import AppKit
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

/// The kinds of open page, each with something of every kind it can show.
enum OpenPage: CaseIterable, Sendable {
    case home, nowPlaying, timer, battery, generic, shelf, clipboard, files, liltlet

    static let id: ActivityID = "page"

    var activity: Activity? {
        let content: ActivityContent? = switch self {
        case .home: nil
        case .nowPlaying: .nowPlaying(Self.track())
        case .timer: .timer(TimerContent(label: "Tea", duration: 300, phase: .paused(remaining: 200)))
        case .battery: .battery(BatteryContent(level: 0.5, isCharging: true, isPluggedIn: true, minutesRemaining: 30, event: .chargingStarted))
        case .generic: .generic(GenericContent(title: "Backup", subtitle: "Copying", symbol: "externaldrive", progress: 0.4,
                                               actions: [ActivityAction(id: "eject", title: "Eject", symbol: "eject")]))
        case .shelf: Self.shelf(1...6)
        case .clipboard: Self.clipboard()
        case .files: .files(FileWork(number: 1, kind: .removeBackground, files: ["/tmp/lilt-no-such.jpg"], phase: .made(["/tmp/lilt-no-such-cutout.png"], summary: "1.2 MB")))
        case .liltlet: .liltlet(LiltletPage.tea)
        }
        return content.map { Activity(id: Self.id, source: "test", priority: .active, content: $0, startedAt: Date()) }
    }

    static func clipboard() -> ActivityContent {
        let now = Date()
        return .clipboard(ClipboardContent(items: [
            ClipboardItem(kind: .text, text: "Deploy checklist ready", preview: "Deploy checklist ready", sourceApp: "Notes", copiedAt: now),
            ClipboardItem(kind: .link(host: "github.com"), text: "https://github.com/aduthekaddu/lilt", preview: "https://github.com/aduthekaddu/lilt", sourceApp: "Safari", copiedAt: now.addingTimeInterval(-10)),
            ClipboardItem(kind: .color(hex: "#5C9EFF", color: ActivityColor(red: 0.36, green: 0.62, blue: 1)), text: "#5C9EFF", preview: "#5C9EFF", sourceApp: "Figma", copiedAt: now.addingTimeInterval(-20)),
        ]))
    }

    static func shelf(_ files: ClosedRange<Int>) -> ActivityContent {
        .shelf(ShelfContent(items: files.map { ShelfItem(path: "/tmp/lilt-no-such-\($0).txt", name: "\($0).txt", isDirectory: false) }))
    }

    static func track(_ title: String = "Spring Constant", playing: Bool = false, duration: TimeInterval? = 200,
                      elapsed: TimeInterval = 65) -> NowPlayingContent {
        NowPlayingContent(title: title, artist: "The Dampers", isPlaying: playing, duration: duration,
                          elapsed: elapsed, elapsedAnchor: Date())
    }
}

/// The real island, open on one page, off screen.
@MainActor
final class OpenIsland {
    let controller: IslandController
    let pointer: OffscreenPointer
    let actions = IslandActions()
    private(set) var media: [MediaCommand] = []

    init(_ page: OpenPage, reduceMotion: Bool = false, openSize: OpenSize = .standard) {
        let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                          behavior: IslandBehavior(haptics: false), motion: MotionSystem(reduceMotion: reduceMotion),
                                          openSize: openSize)
        controller.state.visualizerMode = .still
        // A click anywhere else on the Mac would close the island.
        controller.watchClicks = { _ in nil }
        self.controller = controller
        let canvas = controller.canvasSize
        pointer = OffscreenPointer(IslandEnvironment(state: controller.state, actions: actions, artwork: ArtworkProvider()) {
            controller.send($0)
        }, size: canvas)
        actions.media = { [weak self] in self?.media.append($0) }
        if let activity = page.activity { controller.send(.upsert(activity, alert: false)) }
        controller.send(.command(.expand))
        controller.send(.selectPage(page.activity.map { .activity($0.id) } ?? .home))
    }

    func close() {
        controller.send(.command(.collapse))
        pointer.close()
    }

    /// The page's activity changes to this.
    func show(_ content: ActivityContent) {
        controller.send(.upsert(Activity(id: OpenPage.id, source: "test", priority: .active, content: content, startedAt: Date()), alert: false))
    }

    /// What VoiceOver finds once the page has faded in.
    func spoken() async -> [SpokenElement] {
        await pointer.settle(0.3)
        return await pointer.spoken()
    }

    func position() async throws -> SpokenElement {
        try #require(await spoken().first { $0.words.hasPrefix("Position") }, "VoiceOver finds no position.")
    }

    /// A strip through the shelf's row of files, as wide as the page.
    func tiles() async throws -> CGRect {
        let tile = pointer.area(of: try #require(await spoken().first { $0.words.hasSuffix(".txt, text") }))
        return CGRect(x: tile.minX - 40, y: tile.midY, width: 420, height: 8)
    }

    /// The position's bar, between the two times.
    func bar() async throws -> CGRect {
        let row = pointer.area(of: try await position())
        return CGRect(x: row.minX + 44, y: row.minY, width: row.width - 92, height: row.height)
    }
}

/// The open pages as someone who listens to them gets them.
@MainActor
@Suite("Open pages with VoiceOver")
struct OpenPageVoiceOverTests {
    @Test func thePositionIsReadAndMovedLikeASlider() async throws {
        let island = OpenIsland(.nowPlaying)
        defer { island.close() }
        let position = try await island.position()
        #expect(position.role == .slider)
        #expect(position.can(#selector(NSAccessibilityProtocol.accessibilityPerformIncrement)))
        #expect(position.can(#selector(NSAccessibilityProtocol.accessibilityPerformDecrement)))
        #expect(position.words == "Position: 1 minute, 5 seconds of 3 minutes, 20 seconds")
        #expect(await island.spoken().filter { $0.words.contains("1:05") || $0.words.contains("-2:15") }.isEmpty, "The time is read twice.")

        position.increase()
        #expect(island.media == [.seek(75)])
        // Before the player has answered: what is read, and where the next step starts.
        #expect(position.words.hasPrefix("Position: 1 minute, 15 seconds"))
        position.increase()
        position.decrease()
        position.decrease()
        #expect(island.media == [.seek(75), .seek(85), .seek(75), .seek(65)])
    }

    @Test func aStepStaysInsideTheTrack() async throws {
        let island = OpenIsland(.nowPlaying)
        defer { island.close() }
        island.show(.nowPlaying(OpenPage.track(elapsed: 4)))
        try await island.position().decrease()
        island.show(.nowPlaying(OpenPage.track(elapsed: 197)))
        try await island.position().increase()
        #expect(island.media == [.seek(0), .seek(200)])
    }

    /// The position is read in whole seconds, so a smaller step would sound like none.
    @Test func aStepInAShortClipIsHeard() async throws {
        let island = OpenIsland(.nowPlaying)
        defer { island.close() }
        island.show(.nowPlaying(OpenPage.track(duration: 5, elapsed: 0)))
        let position = try await island.position()
        position.increase()
        #expect(island.media == [.seek(1)])
        #expect(position.words == "Position: 1 second of 5 seconds")
    }

    /// The player's word counts, also when it did not follow the step.
    @Test func thePlayersNextReportReplacesTheStep() async throws {
        let island = OpenIsland(.nowPlaying)
        defer { island.close() }
        try await island.position().increase()
        island.show(.nowPlaying(OpenPage.track(elapsed: 30)))
        #expect(try await island.position().words.hasPrefix("Position: 30 seconds"))
    }

    @Test func aPlayerThatIgnoresTheStepIsNotBelievedForLong() async throws {
        let island = OpenIsland(.nowPlaying)
        defer { island.close() }
        let position = try await island.position()
        position.increase()
        #expect(await until { position.words.hasPrefix("Position: 1 minute, 5 seconds") })
    }

    @Test func aSourceThatCannotSeekOnlySaysWhereItIs() async throws {
        let island = OpenIsland(.nowPlaying)
        defer { island.close() }
        island.show(.nowPlaying(OpenPage.track(duration: nil)))
        let position = try await island.position()
        #expect(position.role == .staticText)
        #expect(position.words == "Position: 1 minute, 5 seconds")
        #expect(!position.can(#selector(NSAccessibilityProtocol.accessibilityPerformIncrement)))
        #expect(!position.can(#selector(NSAccessibilityProtocol.accessibilityPerformDecrement)))
        position.increase()
        #expect(island.media.isEmpty)
    }

    /// VoiceOver stays where it is only while the element it is on stays.
    @Test func thePositionIsTheSameElementWhilePlayingAndPaused() async throws {
        let island = OpenIsland(.nowPlaying)
        defer { island.close() }
        let paused = try await island.position()
        island.show(.nowPlaying(OpenPage.track(playing: true, elapsed: 122)))
        let playing = try await island.position()
        #expect(playing.node === paused.node)
        #expect(playing.words.hasPrefix("Position: 2 minutes, "))
    }

    /// Covers, rings and symbols repeat what the words beside them say, so none is read out. With
    /// Reduce Motion the page draws them itself instead of the layer above it.
    @Test(arguments: OpenPage.allCases, [false, true])
    func everyButtonSaysWhatItDoesAndNoDrawingIsRead(page: OpenPage, reduceMotion: Bool) async {
        let island = OpenIsland(page, reduceMotion: reduceMotion)
        defer { island.close() }
        let spoken = await island.spoken()
        let expected = switch page {
        case .home: ["Keep island open", "Quick line", "5 minute timer", "10 minute timer", "25 minute timer", "Start focus session", "Stay awake", "Another timer"]
        case .nowPlaying: ["Keep island open", "Now Playing", "Home", "Previous track", "Play", "Next track", "Audio output", "Lyrics"]
        case .timer: ["Keep island open", "Tea", "Home", "Rename Tea", "Add a minute to Tea", "Resume Tea", "Stop Tea"]
        case .battery: ["Keep island open", "Battery", "Home"]
        case .generic: ["Keep island open", "Backup", "Home", "Dismiss Backup", "Eject"]
        case .shelf: ["Keep island open", "Shelf", "Home", "Select all files", "Clear", "2 older", "3.txt, text", "4.txt, text", "5.txt, text", "6.txt, text"]
        case .clipboard: ["Keep island open", "Clipboard", "Home", "History", "Notes", "Search clipboard", "Clear",
                          "Text, Deploy checklist ready", "github.com, https://github.com/aduthekaddu/lilt", "Colour #5C9EFF"]
        case .files: ["Keep island open", "Cut Out", "Home", "Dismiss Background removed", "Copy", "Show", "Undo"]
        case .liltlet: ["Keep island open", "Tea Time", "Home", "Green tea, morning, 1", "Earl Grey, 2", "Remove, Earl Grey", "Add another tea", "Add a cup", "Copy", "Start over"]
        }
        #expect(spoken.filter { $0.role == .button }.map(\.words).sorted() == expected.sorted())
        #expect(spoken.filter { $0.role == .image }.map(\.words) == [])
    }

    @Test func theTracksButtonsWorkFromVoiceOver() async {
        let island = OpenIsland(.nowPlaying)
        defer { island.close() }
        let buttons = await island.spoken().filter { $0.role == .button }
        for name in ["Previous track", "Play", "Next track"] { buttons.first { $0.words == name }?.press() }
        #expect(island.media == [.previous, .togglePlayPause, .next])
    }

    @Test func playAndPauseSayWhatAPressDoesNow() async {
        let island = OpenIsland(.nowPlaying)
        defer { island.close() }
        island.show(.nowPlaying(OpenPage.track(playing: true)))
        let words = await island.spoken().map(\.words)
        #expect(words.contains("Pause"))
        #expect(!words.contains("Play"))
    }

    @Test(arguments: [false, true]) func theTimeLeftIsReadOnce(reduceMotion: Bool) async {
        let island = OpenIsland(.timer, reduceMotion: reduceMotion)
        defer { island.close() }
        #expect(await island.spoken().filter { $0.words == "3 minutes, 20 seconds" }.count == 1)
    }

    @Test func theDropZoneReadsItsWordsOnly() async {
        let island = OpenIsland(.home)
        defer { island.close() }
        island.controller.send(.dragEntered)
        #expect(await island.spoken().map(\.words) == ["Shelf", "Drop to keep it here"])
    }

    @Test func progressIsReadOut() async throws {
        let island = OpenIsland(.generic)
        defer { island.close() }
        let progress = try #require(await island.spoken().first { $0.role == .progressIndicator })
        #expect((progress.node as AnyObject).value(forKey: "accessibilityValue") as? Double == 0.4)
    }
}

/// The open pages as they are drawn, frame by frame. Each movement is also looked for without Reduce
/// Motion, to know that it would be seen. SwiftUI animates on the wall clock and another test can
/// hold the main thread through a whole movement, so there it is repeated until one is seen.
@MainActor
@Suite("Open pages with Reduce Motion", .serialized)
struct OpenPageReduceMotionTests {
    @Test func theProgressBarJumps() async throws {
        try await expectJump(.generic) { island in
            let bar = try #require(await island.spoken().first { $0.role == .progressIndicator })
            return island.pointer.area(of: bar)
        } from: { island, _ in
            island.show(.generic(GenericContent(title: "Backup", symbol: "externaldrive", progress: 0.2)))
        } to: { island, _ in
            island.show(.generic(GenericContent(title: "Backup", symbol: "externaldrive", progress: 0.8)))
        }
    }

    @Test func thePositionOfTheNextTrackIsThereAtOnce() async throws {
        try await expectJump(.nowPlaying) { island in
            try await island.bar()
        } from: { island, _ in
            island.show(.nowPlaying(OpenPage.track("Night Bus", elapsed: 180)))
        } to: { island, _ in
            island.show(.nowPlaying(OpenPage.track("Slow Return", elapsed: 20)))
        }
    }

    /// Between the older files and the oldest one, the arrow back has three tiles to cross.
    @Test func aTurnedShelfPageIsThereAtOnce() async throws {
        try await expectJump(.shelf, above: 10) { island in
            island.show(OpenPage.shelf(1...9))
            return try await island.tiles()
        } from: { island, _ in
            let spoken = await island.spoken()
            (spoken.first { $0.words == "5 older" } ?? spoken.first { $0.words == "Newer" })?.press()
        } to: { island, _ in
            await island.spoken().first { $0.words == "1 older" }?.press()
        }
    }

    @Test func theFilesBesideARemovedOneJump() async throws {
        try await expectJump(.shelf, above: 10) { island in
            island.show(OpenPage.shelf(1...4))
            return try await island.tiles()
        } from: { island, _ in
            island.show(OpenPage.shelf(1...4))
        } to: { island, _ in
            island.show(OpenPage.shelf(2...4))
        }
    }

    @Test func theMarkOfTheCurrentPageJumps() async throws {
        try await expectJump(.battery, above: 12) { island in
            let buttons = await island.spoken().filter { $0.role == .button && $0.words != "Keep island open" }.map(island.pointer.area)
            let row = try #require(buttons.first).union(try #require(buttons.last))
            // Above the symbols, where only the mark is drawn.
            return CGRect(x: row.minX, y: row.minY + 1, width: row.width, height: 2)
        } from: { island, _ in
            island.controller.send(.selectPage(.activity(OpenPage.id)))
        } to: { island, _ in
            island.controller.send(.selectPage(.home))
        }
    }

    /// Pause's bars are lower than Play's triangle. On the way the symbol is smaller than either.
    @Test func thePlaySymbolChangesWithoutShrinking() async throws {
        for reduceMotion in [false, true] {
            let island = OpenIsland(.nowPlaying, reduceMotion: reduceMotion)
            defer { island.close() }
            let button = try #require(await island.spoken().first { $0.words == "Play" })
            // Without the circle around the symbol.
            let area = island.pointer.area(of: button).insetBy(dx: 6, dy: 6)
            var smallest = CGFloat.infinity
            for round in 1...(reduceMotion ? 2 : 10) where reduceMotion || smallest > 12 {
                let start = await island.pointer.rest(of: area, above: 90)
                island.show(.nowPlaying(OpenPage.track(playing: !round.isMultiple(of: 2))))
                let frames = await island.pointer.frames(of: area, above: 90, after: start)
                #expect(frames.last != start, "The symbol did not change.")
                smallest = min(smallest, frames.map(\.box.height).min() ?? smallest)
            }
            #expect((smallest > 12) == reduceMotion, "The symbol was \(smallest) pt high on the way.")
        }
    }
}

extension PointerTests {
    @MainActor
    @Suite("Presses with Reduce Motion")
    struct PressReduceMotionTests {
        /// One button of each style: a page button, a round one, a pill and an action. The page button is
        /// the current page's, and only its symbol is looked at: the mark behind it stays as it is.
        @Test(arguments: [(OpenPage.battery, "Home", 60), (.timer, "Stop Tea", 6), (.shelf, "Clear", 6), (.generic, "Eject", 6)] as [(OpenPage, String, UInt8)])
        func aPressedButtonKeepsItsSizeAndStillAnswers(page: OpenPage, name: String, least: UInt8) async throws {
            for reduceMotion in [false, true] {
                let island = OpenIsland(page, reduceMotion: reduceMotion)
                defer { island.close() }
                if page == .battery { island.controller.send(.selectPage(.home)) }
                let button = try #require(await island.spoken().first { $0.role == .button && $0.words == name })
                let area = island.pointer.area(of: button)
                let middle = CGPoint(x: area.midX, y: area.midY)
                await island.pointer.move(to: middle)
                let resting = await island.pointer.rest(of: area, above: least)
                await island.pointer.press(middle)
                let pressed = await island.pointer.rest(of: area, above: least, after: resting)
                await island.pointer.release(middle)
                if reduceMotion {
                    // A dimmed edge can fall below the level.
                    #expect(resting.box.contains(pressed.box) && pressed.box.contains(resting.box.insetBy(dx: 0.5, dy: 0.5)), "\(name) moved.")
                    #expect(abs(pressed.light - resting.light) > resting.light / 10, "\(name) does not show the press.")
                } else {
                    #expect(pressed.box.width < resting.box.width - 1, "\(name) no longer dips.")
                }
            }
        }

        @Test func theScrubberJumpsToTheFinger() async throws {
            try await expectJump(.nowPlaying) { island in
                try await island.bar()
            } from: { island, bar in
                await island.pointer.release(CGPoint(x: bar.maxX - 20, y: bar.midY))
            } to: { island, bar in
                await island.pointer.press(CGPoint(x: bar.maxX - 20, y: bar.midY))
            }
        }
    }
}

/// The drawing in the area goes from one place to the other with nothing in between, but only with Reduce Motion.
@MainActor
private func expectJump(_ page: OpenPage, above least: UInt8 = 60, area: (OpenIsland) async throws -> CGRect,
                        from: (OpenIsland, CGRect) async -> Void, to: (OpenIsland, CGRect) async -> Void) async throws {
    for reduceMotion in [false, true] {
        let island = OpenIsland(page, reduceMotion: reduceMotion)
        defer { island.close() }
        let area = try await area(island)
        var between: [CGRect] = []
        for _ in 1...(reduceMotion ? 2 : 10) where between.isEmpty {
            await from(island, area)
            let start = await island.pointer.rest(of: area, above: least)
            await to(island, area)
            let frames = await island.pointer.frames(of: area, above: least, after: start).map(\.box)
            let end = try #require(frames.last)
            #expect(abs(end.maxX - start.box.maxX) > 10, "Nothing changed: \(start.box) and \(end).")
            between = frames.filter { box in ![start.box, end].contains { abs($0.maxX - box.maxX) < 0.6 && abs($0.height - box.height) < 0.6 } }
        }
        #expect(between.isEmpty == reduceMotion, "Seen on the way: \(between.prefix(4)).")
    }
}
