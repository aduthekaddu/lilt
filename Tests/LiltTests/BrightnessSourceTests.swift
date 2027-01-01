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

    init(lidIsOpen: Bool) { self.lidIsOpen = lidIsOpen }

    /// The displays whose changes are reported now.
    var watched: [CGDirectDisplayID] { registrations.map(\.display) }

    var displays: BrightnessDisplays {
        BrightnessDisplays(builtIn: { self.lidIsOpen ? Self.builtInID : nil },
                           main: { self.lidIsOpen ? Self.builtInID : Self.externalID },
                           name: { _ in nil },
                           register: { display, observer, callback in
                               self.registrations.append(Registration(display: display, observer: observer, callback: callback))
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

    /// A call DisplayServices has begun for the display it reports now. It ends when the caller
    /// runs it, which can be after the observer has unregistered.
    func callInProgress(value: Float) -> () -> Void {
        guard let registration = registrations.last else { return {} }
        return { self.report(value, to: registration) }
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

    /// Whether `hud` shows within 10 seconds. A HUD ends on its own timer, so one look after the
    /// main thread was busy can come too late.
    private func shows(_ hud: HUDState) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while controller.model.hud != hud, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return controller.model.hud == hud
    }

    @Test func openingTheLidBringsTheBuiltInDisplaysHUDBack() async {
        let displays = FakeDisplays(lidIsOpen: false)
        let source = started(on: displays)
        defer { source.stop() }
        #expect(displays.watched == [FakeDisplays.externalID])

        displays.lidIsOpen = true
        source.displaysChanged()
        displays.change(FakeDisplays.builtInID, to: 0.75)
        #expect(await shows(HUDState(kind: .brightness, level: 0.75)))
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

    @Test func aLateCallForTheDisplayThatWentIsNotTheNewOnes() async {
        let displays = FakeDisplays(lidIsOpen: true)
        let source = started(on: displays)
        defer { source.stop() }
        let lateCall = displays.callInProgress(value: 0.25)
        displays.lidIsOpen = false
        source.displaysChanged()
        lateCall()
        await settle()
        #expect(controller.model.hud == nil)

        // The late level must not count as the new display's last one either. Only a change within
        // a second of a key shows, and the wait above can take longer, so the key is pressed again.
        source.keyPasses.record(MediaKeyTap.now)
        displays.change(FakeDisplays.externalID, to: 0.25)
        #expect(await shows(HUDState(kind: .brightness, level: 0.25)))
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
        let lateCall: () -> Void
        do {
            let source = started(on: displays)
            gone = source
            lateCall = displays.callInProgress(value: 0.25)
            source.stop()
        }
        #expect(gone == nil)
        lateCall()
        await settle()
        #expect(controller.model.hud == nil)
    }

    @Test func externalDisplayNameReachesTheHUD() async {
        let displays = FakeDisplays(lidIsOpen: false)
        var named = displays.displays
        named.name = { $0 == FakeDisplays.externalID ? "Studio Display" : "Built-in Retina Display" }
        let passes = BrightnessKeyPasses()
        passes.setRunning(true)
        passes.record(MediaKeyTap.now)
        let source = BrightnessSource(keyPasses: passes, displays: named)
        source.start(ActivityHost(controller: controller))
        defer { source.stop() }

        displays.change(FakeDisplays.externalID, to: 0.5)
        #expect(await shows(HUDState(kind: .brightness, level: 0.5, target: "Studio Display")))
    }
}
