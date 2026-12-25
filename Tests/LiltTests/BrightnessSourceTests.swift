import AppKit
import Testing
@testable import Lilt
import LiltCore

/// Displays that come and go, and DisplayServices' notifications about them. No brightness is
/// read or changed.
private final class FakeDisplays {
    private struct Registration {
        let display: CGDirectDisplayID
        let observer: UnsafeRawPointer
        let callback: CFNotificationCallback
    }

    static let builtInID: CGDirectDisplayID = 1
    static let externalID: CGDirectDisplayID = 2

    /// False with the lid closed.
    var lidIsOpen: Bool
    private var registrations: [Registration] = []
    private var latest: Registration?

    init(lidIsOpen: Bool) { self.lidIsOpen = lidIsOpen }

    /// The displays whose changes are reported now.
    var watched: [CGDirectDisplayID] { registrations.map(\.display) }

    var displays: BrightnessDisplays {
        BrightnessDisplays(builtIn: { self.lidIsOpen ? Self.builtInID : nil },
                           main: { self.lidIsOpen ? Self.builtInID : Self.externalID },
                           register: { display, observer, callback in
                               let registration = Registration(display: display, observer: observer, callback: callback)
                               self.registrations.append(registration)
                               self.latest = registration
                               return true
                           },
                           unregister: { display, observer in
                               self.registrations.removeAll { $0.display == display && $0.observer == observer }
                           })
    }

    /// The display's brightness changes: DisplayServices calls everyone registered for it.
    func change(_ display: CGDirectDisplayID, to value: Float) {
        for registration in registrations where registration.display == display { report(value, to: registration) }
    }

    /// A call DisplayServices had already begun when the last observer unregistered.
    func finishLateCall(value: Float) {
        if let latest { report(value, to: latest) }
    }

    private func report(_ value: Float, to registration: Registration) {
        registration.callback(nil, UnsafeMutableRawPointer(mutating: registration.observer), nil, nil,
                              ["value": value] as CFDictionary)
    }
}

/// The brightness HUD as displays come and go, driven through stand-ins for the displays and DisplayServices.
@MainActor
@Suite("Brightness source")
struct BrightnessSourceTests {
    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                              behavior: IslandBehavior(haptics: false), motion: MotionSystem())

    /// A source on `displays`, just after a brightness key macOS is answering.
    private func started(on displays: FakeDisplays) -> BrightnessSource {
        let passes = BrightnessKeyPasses()
        passes.setRunning(true)
        passes.record(MediaKeyTap.now)
        let source = BrightnessSource(keyPasses: passes, displays: displays.displays)
        source.start(ActivityHost(controller: controller))
        return source
    }

    /// Lets the changes already reported reach the main thread.
    private func settle() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    @Test func openingTheLidBringsTheBuiltInDisplaysHUDBack() async {
        let displays = FakeDisplays(lidIsOpen: false)
        let source = started(on: displays)
        defer { source.stop() }
        #expect(displays.watched == [FakeDisplays.externalID])

        displays.lidIsOpen = true
        source.displaysChanged()
        displays.change(FakeDisplays.builtInID, to: 0.75)
        await settle()
        #expect(controller.model.hud == HUDState(kind: .brightness, level: 0.75))
        #expect(displays.watched == [FakeDisplays.builtInID])
    }

    @Test func closingAndOpeningTheLidWatchesTheBuiltInDisplayAgainOnce() async {
        let displays = FakeDisplays(lidIsOpen: true)
        let source = started(on: displays)
        source.displaysChanged()
        #expect(displays.watched == [FakeDisplays.builtInID])
        displays.lidIsOpen = false
        source.displaysChanged()
        #expect(displays.watched == [FakeDisplays.externalID])
        displays.lidIsOpen = true
        source.displaysChanged()
        #expect(displays.watched == [FakeDisplays.builtInID])
        source.stop()
        #expect(displays.watched.isEmpty)
        source.displaysChanged()
        #expect(displays.watched.isEmpty)
    }

    @Test func aSourceThatGoesAwayStopsWatching() {
        let displays = FakeDisplays(lidIsOpen: true)
        var source: BrightnessSource? = started(on: displays)
        #expect(source != nil && displays.watched == [FakeDisplays.builtInID])
        source = nil
        #expect(displays.watched.isEmpty)
    }

    @Test func aCallThatOutlivesTheSourceDoesNothing() async {
        let displays = FakeDisplays(lidIsOpen: true)
        weak var gone: BrightnessSource?
        do {
            let source = started(on: displays)
            gone = source
            source.stop()
        }
        #expect(gone == nil)
        displays.finishLateCall(value: 0.25)
        await settle()
        #expect(controller.model.hud == nil)
    }
}
