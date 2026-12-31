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
