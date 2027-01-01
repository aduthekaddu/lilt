import AppKit
import Testing
@testable import Lilt
import LiltCore

/// Stand-in for CoreBrightness keyboard backlight hardware and notifications.
private final class FakeKeyboardBacklights: @unchecked Sendable {
    static let builtInID: UInt64 = 1

    private let lock = NSLock()
    private var available: Bool
    private var level: Float?
    private var callbacks: [(id: UInt64, serial: Int, callback: @Sendable (Float?) -> Void)] = []
    private var nextSerial = 0
    private var cancelCount = 0

    init(available: Bool = true, level: Float? = 0.5) {
        self.available = available
        self.level = level
    }

    var registrations: Int { lock.withLock { callbacks.count } }
    var cancellations: Int { lock.withLock { cancelCount } }

    func setAvailable(_ on: Bool) { lock.withLock { available = on } }
    func setLevel(_ value: Float?) { lock.withLock { level = value } }

    var backlights: KeyboardBacklights {
        KeyboardBacklights(
            builtIn: { self.lock.withLock { self.available ? Self.builtInID : nil } },
            read: { _ in self.lock.withLock { self.level } },
            register: { id, callback in
                let serial: Int = self.lock.withLock {
                    self.nextSerial += 1
                    let serial = self.nextSerial
                    self.callbacks.append((id, serial, callback))
                    return serial
                }
                return {
                    self.lock.withLock {
                        self.cancelCount += 1
                        self.callbacks.removeAll { $0.serial == serial }
                    }
                }
            }
        )
    }

    func change(to value: Float) {
        let targets: [@Sendable (Float?) -> Void] = lock.withLock {
            level = value
            return callbacks.map(\.callback)
        }
        for callback in targets { callback(value) }
    }

    func callInProgress(value: Float) -> () -> Void {
        let callback = lock.withLock { callbacks.last?.callback }
        return { callback?(value) }
    }
}

@MainActor
@Suite("Keyboard brightness source")
struct KeyboardBrightnessSourceTests {
    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                              behavior: IslandBehavior(haptics: false), motion: MotionSystem())

    private func started(on fake: FakeKeyboardBacklights, observations: ObservationInbox = ObservationInbox()) -> KeyboardBrightnessSource {
        let passes = BrightnessKeyPasses()
        passes.setRunning(true)
        passes.record(MediaKeyTap.now)
        let source = KeyboardBrightnessSource(keyPasses: passes, observations: observations, backlights: fake.backlights)
        source.start(ActivityHost(controller: controller))
        return source
    }

    private func settle() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    private func shows(_ hud: HUDState) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while controller.model.hud != hud, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return controller.model.hud == hud
    }

    @Test func aPassedKeyChangeShowsTheKeyboardBrightnessHUD() async {
        let fake = FakeKeyboardBacklights(available: true, level: 0.25)
        let source = started(on: fake)
        defer { source.stop() }
        #expect(fake.registrations == 1)
        #expect(source.keyKeyboard == FakeKeyboardBacklights.builtInID)

        fake.change(to: 0.75)
        #expect(await shows(HUDState(kind: .keyboardBrightness, level: 0.75)))
    }

    @Test func ambientChangeWithoutAPassedKeyShowsNothingWhileTapRuns() async {
        let fake = FakeKeyboardBacklights(available: true, level: 0.5)
        let passes = BrightnessKeyPasses()
        passes.setRunning(true)
        let source = KeyboardBrightnessSource(keyPasses: passes, backlights: fake.backlights)
        source.start(ActivityHost(controller: controller))
        defer { source.stop() }

        fake.change(to: 0.8)
        await settle()
        #expect(controller.model.hud == nil)
    }

    @Test func stoppingClearsKeyboardAndDropsLateCallbacks() async {
        let fake = FakeKeyboardBacklights(available: true, level: 0.5)
        var published: [UInt64?] = []
        let passes = BrightnessKeyPasses()
        passes.setRunning(true)
        passes.record(MediaKeyTap.now)
        let source = KeyboardBrightnessSource(keyPasses: passes, backlights: fake.backlights)
        source.onKeyKeyboardChange = { published.append($0) }
        source.start(ActivityHost(controller: controller))
        let late = fake.callInProgress(value: 0.9)

        source.stop()
        #expect(fake.registrations == 0)
        #expect(fake.cancellations == 1)
        #expect(source.keyKeyboard == nil)
        #expect(published == [FakeKeyboardBacklights.builtInID, nil])

        late()
        await settle()
        #expect(controller.model.hud == nil)
    }

    @Test func deallocatingUnregistersAndIgnoresLateCallbacks() async {
        let fake = FakeKeyboardBacklights(available: true, level: 0.5)
        weak var gone: KeyboardBrightnessSource?
        let late: () -> Void
        do {
            let source = started(on: fake)
            gone = source
            late = fake.callInProgress(value: 0.6)
            source.stop()
        }
        #expect(gone == nil)
        #expect(fake.registrations == 0)
        late()
        await settle()
        #expect(controller.model.hud == nil)
    }

    @Test func desktopMacWithoutBacklightRegistersNothing() {
        let fake = FakeKeyboardBacklights(available: false, level: nil)
        let source = started(on: fake)
        defer { source.stop() }
        #expect(fake.registrations == 0)
        #expect(source.keyKeyboard == nil)
    }

    @Test func collectingInboxReceivesKeyboardObservations() async {
        let fake = FakeKeyboardBacklights(available: true, level: 0.25)
        let inbox = ObservationInbox()
        inbox.setCollecting(true)
        let source = started(on: fake, observations: inbox)
        defer { source.stop() }

        fake.change(to: 0.625)
        let drained = inbox.drain()
        #expect(drained.count == 1)
        #expect(drained.first?.control == .keyboardBrightness)
        #expect(drained.first?.device == UInt32(FakeKeyboardBacklights.builtInID))
        #expect(drained.first?.value == .level(element: 0, 0.625))
    }
}
