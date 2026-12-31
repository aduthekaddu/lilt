import AppKit
import LiltCore
import Testing
@testable import Lilt

/// Scroll events as a trackpad makes them, given to the island's own view.
@MainActor
@Suite("Two fingers on the open island")
struct PageSwipeInputTests {
    /// Three pages: music, tea and Home.
    private func open(on page: ExpandedPage = .activity("tea")) throws -> PointerRig {
        let rig = try PointerRig()
        rig.controller.watchClicks = { _ in nil }
        rig.host.pressedButtons = { 0 }
        for activity in SwipedIsland.activities.dropLast() { rig.controller.send(.upsert(activity, alert: false)) }
        rig.controller.send(.command(.expand))
        rig.controller.send(.selectPage(page))
        return rig
    }

    /// macOS turns the distances round for people who scroll the other way, and the page goes where any
    /// other content would.
    @Test(arguments: [true, false])
    func aSwipeWithMomentumTurnsOnePageTheWayContentScrolls(naturalScrolling: Bool) async throws {
        let rig = try open()
        defer { rig.close() }
        var trackpad = Trackpad(naturalScrolling: naturalScrolling)
        for event in try trackpad.gesture(x: -20, y: 0, steps: 12, momentum: 30) { rig.host.scrolled(event) }
        #expect(rig.controller.model.expansion.page == .home)
        // The next gesture turns the next page, although the last one is still gliding.
        for event in try trackpad.gesture(x: 20, y: 0, steps: 12, momentum: 30) { rig.host.scrolled(event) }
        #expect(rig.controller.model.expansion.page == .activity("tea"))
        for event in try trackpad.gesture(x: 20, y: 0, steps: 12, momentum: 30) { rig.host.scrolled(event) }
        #expect(rig.controller.model.expansion.page == .activity("music"))
        // The pointer can already use the page that is arriving.
        let music = rig.controller.layout.geometry(for: rig.controller.model.presentation)
        #expect(rig.host.islandRect.size == CGSize(width: music.width + 2 * music.topRadius, height: music.height))
        // No display draws this window's frames, and still nothing stays half way or keeps running.
        #expect(await until { rig.controller.model.pageSwipe == .idle && rig.controller.pendingWork == 0 })
        #expect(rig.controller.state.slide == nil)
        #expect(rig.controller.state.geometry == music)
    }

    @Test(arguments: [true, false])
    func twoFingersUpStillCloseTheIsland(naturalScrolling: Bool) throws {
        let rig = try open()
        defer { rig.close() }
        var trackpad = Trackpad(naturalScrolling: naturalScrolling)
        for event in try trackpad.gesture(x: 1, y: naturalScrolling ? -10 : 10, steps: 6) { rig.host.scrolled(event) }
        #expect(!rig.controller.model.isExpanded)
        #expect(rig.controller.model.pageSwipe == .idle)
    }

    /// The island goes with the fingers, and back when they lift too soon.
    @Test(arguments: [true, false])
    func aShortPullStretchesTheClosedIslandAndLetsItGo(naturalScrolling: Bool) throws {
        let rig = try open()
        defer { rig.close() }
        rig.controller.send(.command(.collapse))
        let closed = rig.controller.state.geometry
        var trackpad = Trackpad(naturalScrolling: naturalScrolling)
        let down = try trackpad.gesture(x: 0, y: naturalScrolling ? 5 : -5, steps: 6)
        for event in down.dropLast() { rig.host.scrolled(event) }
        #expect(rig.controller.state.geometry.height == closed.height + 20)
        #expect(!rig.controller.model.isExpanded)
        rig.host.scrolled(down.last!)
        #expect(rig.controller.state.geometry == closed)
        #expect(!rig.controller.model.isExpanded)
    }

    /// Pushed up a little, the page draws up and comes back. Fingers that go down far enough open the island
    /// at once, and close it again if they turn round before they lift.
    @Test func fingersThatTurnRoundTakeItBack() throws {
        let rig = try open()
        defer { rig.close() }
        let page = rig.controller.state.geometry
        var trackpad = Trackpad(naturalScrolling: true)
        let up = try trackpad.gesture(x: 0, y: -5, steps: 6)
        for event in up.dropLast() { rig.host.scrolled(event) }
        #expect(rig.controller.state.geometry.height == page.height - 20)
        #expect(rig.controller.state.pull == -20)
        rig.host.scrolled(up.last!)
        #expect(rig.controller.model.isExpanded && rig.controller.state.geometry == page)

        rig.controller.send(.command(.collapse))
        let closed = rig.controller.state.geometry
        for event in try trackpad.gesture(x: 0, y: 10, steps: 12).dropLast() { rig.host.scrolled(event) }
        #expect(rig.controller.model.isExpanded && rig.controller.state.geometry == page)
        for event in try trackpad.gesture(x: 0, y: -10, steps: 5).dropFirst(2).dropLast() { rig.host.scrolled(event) }
        #expect(!rig.controller.model.isExpanded && rig.controller.state.geometry == closed)
    }

    /// Fingers that opened the island and go on sideways do not close it, however far they drift up.
    @Test func goingOnSidewaysDoesNotTakeItBack() throws {
        let rig = try open()
        defer { rig.close() }
        rig.controller.send(.command(.collapse))
        var trackpad = Trackpad(naturalScrolling: true)
        for event in try trackpad.gesture(x: 0, y: 10, steps: 5).dropLast() { rig.host.scrolled(event) }
        #expect(rig.controller.model.isExpanded)
        for event in try trackpad.gesture(x: 16, y: -5, steps: 12).dropFirst(2) { rig.host.scrolled(event) }
        #expect(rig.controller.model.isExpanded && rig.controller.model.pull == 0)
    }

    /// The island let go of fingers that lay still for long. They pull again from there.
    @Test func fingersThatWereLetGoStartAgain() throws {
        let rig = try open()
        defer { rig.close() }
        rig.controller.send(.command(.collapse))
        var trackpad = Trackpad(naturalScrolling: true)
        for event in try trackpad.gesture(x: 0, y: 5, steps: 7).dropLast() { rig.host.scrolled(event) }
        #expect(rig.controller.model.pull == 25)
        // What the timer does after 3 seconds.
        rig.controller.send(.pull(0))
        for event in try trackpad.gesture(x: 0, y: 5, steps: 4).dropFirst(2).dropLast() { rig.host.scrolled(event) }
        #expect(!rig.controller.model.isExpanded)
        #expect(rig.controller.model.pull == 10)
    }

    /// A HUD is all there is to push over a fullscreen app.
    @Test func aPushSendsTheHUDAwayOverAFullscreenApp() throws {
        let rig = try open()
        defer { rig.close() }
        rig.controller.send(.suppress(.fullscreen, true))
        rig.controller.send(.hud(HUDState(kind: .volume, level: 0.5)))
        var trackpad = Trackpad(naturalScrolling: true)
        let up = try trackpad.gesture(x: 0, y: -8, steps: 7)
        for event in up.prefix(5) { rig.host.scrolled(event) }
        #expect(rig.controller.state.presentation.kind == .hud && rig.controller.state.pull == -14)
        for event in up.dropFirst(5) { rig.host.scrolled(event) }
        #expect(rig.controller.state.presentation.kind == .hidden)
    }

    /// The pointer rested while the fingers pulled, which opens nothing. It does so again once they have let go.
    @Test func aPointerThatGoesOnAfterAPullCanRestAgain() throws {
        let rig = try open()
        defer { rig.close() }
        rig.controller.send(.command(.collapse))
        rig.jump(to: NSPoint(x: rig.host.islandRect.midX, y: rig.host.islandRect.midY))
        var trackpad = Trackpad(naturalScrolling: true)
        let down = try trackpad.gesture(x: 0, y: 5, steps: 6)
        for event in down.dropLast() { rig.host.scrolled(event) }
        rig.moveSlowly(for: 0.6, speed: 20)
        #expect(!rig.controller.model.isExpanded && rig.controller.model.pull == 20)
        rig.host.scrolled(down.last!)
        #expect(!rig.controller.model.isExpanded && rig.controller.model.pull == 0)
        rig.moveSlowly(for: 0.6, speed: 20)
        #expect(rig.controller.model.isExpanded)
    }

    @Test func withReduceMotionTheIslandWaitsForTheWholeSwipe() throws {
        let rig = try open()
        defer { rig.close() }
        rig.controller.updateMotion(MotionSystem(reduceMotion: true))
        rig.controller.send(.command(.collapse))
        let closed = rig.controller.state.geometry
        var trackpad = Trackpad(naturalScrolling: true)
        for event in try trackpad.gesture(x: 0, y: 5, steps: 6).dropLast() { rig.host.scrolled(event) }
        #expect(rig.controller.state.geometry == closed && rig.controller.state.pull == 0)
        for event in try trackpad.gesture(x: 0, y: 10, steps: 6) { rig.host.scrolled(event) }
        #expect(rig.controller.model.isExpanded)
    }

    @Test func aDiagonalAMouseWheelAndADragLeaveThePage() throws {
        let rig = try open()
        defer { rig.close() }
        var trackpad = Trackpad(naturalScrolling: true)
        for event in try trackpad.gesture(x: -10, y: -9, steps: 20) { rig.host.scrolled(event) }
        // A wheel turned with Shift down scrolls sideways, in steps and without phases.
        for _ in 0..<10 { rig.host.scrolled(try trackpad.wheel(x: -10)) }
        // The slider's knob or a file from the shelf is under the button.
        rig.host.pressedButtons = { 1 }
        for event in try trackpad.gesture(x: -20, y: 0, steps: 12) { rig.host.scrolled(event) }
        #expect(rig.controller.model.expansion.page == .activity("tea"))
        #expect(rig.controller.model.pageSwipe == .idle && rig.controller.state.slide == nil)
    }

    @Test func theClosedIslandIgnoresIt() throws {
        let rig = try open()
        defer { rig.close() }
        rig.controller.send(.command(.collapse))
        let closed = rig.controller.state.presentation
        var trackpad = Trackpad(naturalScrolling: true)
        for event in try trackpad.gesture(x: -20, y: 0, steps: 12, momentum: 10) { rig.host.scrolled(event) }
        #expect(rig.controller.state.presentation == closed)
        #expect(rig.controller.model.pageSwipe == .idle)
    }

    @Test func theSettingIsOnUntilItIsTurnedOffAndThenStaysOff() {
        let defaults = MemoryDefaults()
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.behavior.swipeBetweenPages)
        preferences.swipeBetweenPages = false
        #expect(!preferences.behavior.swipeBetweenPages && preferences.behavior.swipeGestures)
        #expect(!Preferences(defaults: defaults).behavior.swipeBetweenPages)
    }
}

/// Makes the scroll events of two fingers, 60 a second. Distances are as macOS reports them.
@MainActor
struct Trackpad {
    let naturalScrolling: Bool
    private var time = ProcessInfo.processInfo.systemUptime

    init(naturalScrolling: Bool) { self.naturalScrolling = naturalScrolling }

    /// Fingers that come down, move by `x` and `y` that many times and lift, and the momentum afterwards.
    /// A trackpad says first that they rest on it.
    mutating func gesture(x: Int32, y: Int32, steps: Int, momentum: Int = 0) throws -> [NSEvent] {
        var events = [try scroll(phase: 128), try scroll(phase: 1)]
        for _ in 0..<steps { events.append(try scroll(x, y, phase: 2)) }
        events.append(try scroll(phase: 4))
        for index in 0..<momentum { events.append(try scroll(x, y, momentum: index == 0 ? 1 : index == momentum - 1 ? 3 : 2)) }
        return events
    }

    mutating func wheel(x: Int32) throws -> NSEvent { try scroll(x, 0, continuous: false) }

    private mutating func scroll(_ x: Int32 = 0, _ y: Int32 = 0, phase: Int64 = 0, momentum: Int64 = 0, continuous: Bool = true) throws -> NSEvent {
        time += 1.0 / 60
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: continuous ? .pixel : .line, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0))
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        // The field behind `isDirectionInvertedFromDevice`, which has no public name.
        event.setIntegerValueField(CGEventField(rawValue: 137)!, value: naturalScrolling ? 1 : 0)
        event.timestamp = CGEventTimestamp(time * 1_000_000_000)
        let scroll = try #require(NSEvent(cgEvent: event))
        try #require(abs(scroll.timestamp - time) < 0.001 && scroll.hasPreciseScrollingDeltas == continuous)
        try #require(scroll.isDirectionInvertedFromDevice == naturalScrolling)
        return scroll
    }
}
