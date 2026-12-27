import AppKit
import Testing
@testable import Lilt
import LiltCore

/// Stands in for the window server and the hardware. A session gets a plain Mach port instead of
/// an event tap, and `send` calls the session's callback through that port, on the session's own
/// run loop, as the window server would. No event tap exists, no event is posted, nobody is asked
/// for a permission and no device is touched.
private final class FakeWindowServer: @unchecked Sendable {
    /// One port, the callback behind it, and the events on their way to it.
    private final class Port: @unchecked Sendable {
        let callback: CGEventTapCallBack
        let context: UnsafeMutableRawPointer
        let lock = NSLock()
        var waiting: [(type: CGEventType, event: CGEvent, answer: (Bool) -> Void)] = []
        var mach: CFMachPort!

        init(_ callback: @escaping CGEventTapCallBack, _ context: UnsafeMutableRawPointer) {
            self.callback = callback
            self.context = context
        }

        func deliver() {
            lock.lock()
            let events = waiting
            waiting.removeAll()
            lock.unlock()
            for (type, event, answer) in events {
                answer(callback(OpaquePointer(bitPattern: 1)!, type, event, context) == nil)
            }
        }
    }

    private let lock = NSLock()
    private var ports: [Port] = []
    private var isTrusted: Bool
    private var asked = 0
    private var overlapped = false
    private var enables: [Bool] = []
    private var switched: (Bool) -> Void = { _ in }
    private weak var latestKeys: FakeKeys?
    private let press: @Sendable () -> Void

    /// `press` runs inside every press a session applies, on the tap's thread.
    init(trusted: Bool = true, press: @escaping @Sendable () -> Void = {}) {
        isTrusted = trusted
        self.press = press
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Times macOS was asked to show its Accessibility prompt.
    var prompts: Int { locked { asked } }
    var sessions: Int { locked { ports.count } }
    /// A session was given a tap while another still had one.
    var hadTwoSessions: Bool { locked { overlapped } }
    /// Each time a session turned its tap on or off.
    var switches: [Bool] { locked { enables } }
    /// Runs each time a session turned its tap on or off, on the thread it did so.
    func onSwitch(_ body: @escaping (Bool) -> Void) { locked { switched = body } }
    /// Whether the newest session still exists: it owns its `FakeKeys`.
    var sessionIsAlive: Bool { locked { latestKeys != nil } }
    var tapIsOpen: Bool { locked { ports.last.map { CFMachPortIsValid($0.mach) } ?? false } }

    var system: KeyTapSystem {
        KeyTapSystem(isTrusted: { self.locked { self.isTrusted } },
                     askForTrust: { self.locked { self.asked += 1 } },
                     makeTap: { self.makeTap($0, $1) },
                     enableTap: { _, on in
                         self.locked {
                             self.enables.append(on)
                             return self.switched
                         }(on)
                     },
                     makeKeys: {
                         let keys = FakeKeys(self.press)
                         self.locked { self.latestKeys = keys }
                         return keys
                     })
    }

    private func makeTap(_ callback: @escaping CGEventTapCallBack, _ context: UnsafeMutableRawPointer) -> CFMachPort? {
        let port = Port(callback, context)
        var info = CFMachPortContext(version: 0, info: Unmanaged.passUnretained(port).toOpaque(), retain: nil, release: nil,
                                     copyDescription: nil)
        port.mach = CFMachPortCreate(nil, { _, _, _, info in
            Unmanaged<Port>.fromOpaque(info!).takeUnretainedValue().deliver()
        }, &info, nil)
        locked {
            if ports.contains(where: { CFMachPortIsValid($0.mach) }) { overlapped = true }
            ports.append(port)
        }
        return port.mach
    }

    /// Delivers an event to the newest session; `answer` hears whether the session consumed it.
    func send(_ type: CGEventType, _ event: CGEvent, answer: @escaping (Bool) -> Void = { _ in }) {
        guard let port = locked({ ports.last }) else { return }
        port.lock.lock()
        port.waiting.append((type, event, answer))
        port.lock.unlock()
        var message = mach_msg_header_t()
        message.msgh_bits = mach_msg_bits_t(MACH_MSG_TYPE_COPY_SEND)
        message.msgh_size = mach_msg_size_t(MemoryLayout<mach_msg_header_t>.size)
        message.msgh_remote_port = CFMachPortGetPort(port.mach)
        mach_msg(&message, MACH_SEND_MSG | MACH_SEND_TIMEOUT, message.msgh_size, 0, mach_port_name_t(MACH_PORT_NULL), 100,
                 mach_port_name_t(MACH_PORT_NULL))
    }

    /// Presses Volume Up.
    func pressVolumeUp(answer: @escaping (Bool) -> Void = { _ in }) {
        let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                       context: nil, subtype: Int16(MediaKeyPress.mediaKeySubtype),
                                       data1: MediaKey.soundUp.rawValue << 16 | 0xA << 8, data2: -1)!.cgEvent!
        send(CGEventType(rawValue: UInt32(NSEvent.EventType.systemDefined.rawValue))!, event, answer: answer)
    }

    /// Presses Volume Up and holds this thread until the session answers: whether it consumed the key.
    func answerToVolumeUp() -> Bool? {
        let answer = Box<Bool?>(nil)
        let answered = DispatchSemaphore(value: 0)
        pressVolumeUp {
            answer.value = $0
            answered.signal()
        }
        _ = answered.wait(timeout: .now() + MediaKeyTap.reenableDelay / 2)
        return answer.value
    }
}

/// Applies nothing: a press runs the test's own work and reports the level as changed.
private final class FakeKeys: MediaKeyApplying {
    private let work: @Sendable () -> Void

    init(_ work: @escaping @Sendable () -> Void) { self.work = work }

    func observe(_ observation: LevelObservation) {}

    func press(_ key: MediaKey, steps: Int, snapshot: MediaKeySnapshot) -> KeyTransaction<HUDState>.Result {
        work()
        return .applied(HUDState(kind: .volume, level: 0.5))
    }
}

/// A driver that keeps a write waiting until the test lets it finish.
private final class StalledDriver: Sendable {
    private let entered = Box(false)
    private let gate = DispatchSemaphore(value: 0)

    var isHoldingAKey: Bool { entered.value }

    func write() {
        entered.value = true
        // Longer than any test waits, and it ends even if the test fails.
        _ = gate.wait(timeout: .now() + 6)
    }

    func finish() { gate.signal() }
}

/// A value the tap's thread writes and the test reads.
private final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Starting and stopping the key tap, driven through a stand-in for the window server.
@MainActor
@Suite("Key tap lifecycle")
struct KeyTapLifecycleTests {
    /// Waits for `condition`, for at most `seconds`.
    private func wait(_ seconds: TimeInterval = 4, for condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    /// Volume keys are Lilt's once the session's quiet second has passed.
    private func ready(_ tap: MediaKeyTap) async {
        tap.updateSnapshot {
            $0.hudVisible = true
            $0.setOutput(.init(device: 7, elements: [0], hasMute: true, muteSettable: true), now: MediaKeyTap.now)
        }
        #expect(await wait { tap.keyOwners()?[.output] == .lilt })
    }

    // MARK: Accessibility

    @Test func launchingWithTheSettingOnDoesNotAskForAccessibility() {
        let server = FakeWindowServer(trusted: false)
        let replacement = SystemHUDReplacement(system: server.system)
        replacement.setWanted(true, mayAsk: false)
        #expect(server.prompts == 0)
        #expect(replacement.status == .needsAccessibility)
        replacement.refresh()
        #expect(server.prompts == 0)
    }

    @Test func turningTheSettingOnAsksOnce() {
        let server = FakeWindowServer(trusted: false)
        let replacement = SystemHUDReplacement(system: server.system)
        replacement.setWanted(false, mayAsk: false)
        replacement.setWanted(true, mayAsk: true)
        replacement.refresh()
        #expect(server.prompts == 1)
        #expect(server.sessions == 0)
    }

    // MARK: Stopping and restarting

    @Test func restartingWhileADriverStallsNeitherBlocksNorOverlapsAndThenResumes() async {
        let driver = StalledDriver()
        let server = FakeWindowServer { driver.write() }
        let replacement = SystemHUDReplacement(system: server.system)
        defer { replacement.setWanted(false, mayAsk: false) }
        var shown: [HUDState] = []
        replacement.tap.showHUD = { shown.append($0) }
        replacement.setWanted(true, mayAsk: false)
        #expect(replacement.status == .active)
        await ready(replacement.tap)
        let answer = Box<Bool?>(nil)
        server.pressVolumeUp { answer.value = $0 }
        #expect(await wait { driver.isHoldingAKey })

        let toggling = ContinuousClock().measure {
            replacement.setWanted(false, mayAsk: true)
            replacement.setWanted(true, mayAsk: true)
        }
        #expect(toggling < .milliseconds(500), "The main thread waited \(toggling) for the driver.")
        #expect(replacement.status == .unavailable)
        #expect(server.sessions == 1)

        driver.finish()
        #expect(await wait { replacement.status == .active }, "The tap never came back.")
        #expect(server.sessions == 2)
        #expect(!server.hadTwoSessions)
        // The key in progress was Lilt's: it is consumed and shown, not handed to macOS a second time.
        #expect(answer.value == true)
        #expect(shown.count == 1)
    }

    @Test func aKeyThatEndsAfterAStopLeavesNoOwners() async {
        let driver = StalledDriver()
        let server = FakeWindowServer { driver.write() }
        let tap = MediaKeyTap(system: server.system)
        #expect(tap.start())
        await ready(tap)
        let answer = Box<Bool?>(nil)
        server.pressVolumeUp { answer.value = $0 }
        #expect(await wait { driver.isHoldingAKey })
        tap.stop()
        #expect(tap.keyOwners() == nil)
        driver.finish()
        #expect(await wait { answer.value != nil })
        #expect(tap.keyOwners() == nil, "A stopped session published who owns the keys.")
    }

    @Test func aTapTheWindowServerDisabledComesBackAsMacOSs() async {
        let server = FakeWindowServer()
        let tap = MediaKeyTap(system: server.system)
        #expect(tap.start())
        defer { tap.stop() }
        await ready(tap)
        #expect(server.switches == [true])
        let owner = Box<KeyOwner?>(nil)
        server.onSwitch { _ in owner.value = tap.keyOwners()?[.output] }
        server.send(.tapDisabledByTimeout, CGEvent(source: nil)!)
        #expect(await wait { owner.value != nil })
        #expect(owner.value == .macOS(.quiet))
        #expect(server.switches == [true, true])
    }

    @Test func aReenableThatComesAfterAStopFreesTheSession() async {
        let server = FakeWindowServer()
        let tap = MediaKeyTap(system: server.system)
        #expect(tap.start())
        server.send(.tapDisabledByTimeout, CGEvent(source: nil)!)
        // The answer comes after the session has the timeout. No other test gets the main thread
        // before the stop: it could keep it past the re-enable.
        #expect(server.answerToVolumeUp() == false)
        tap.stop()
        #expect(await wait { !server.tapIsOpen })
        try? await Task.sleep(for: .seconds(MediaKeyTap.reenableDelay + 0.2))
        #expect(server.switches == [true, false])
        #expect(await wait(1) { !server.sessionIsAlive }, "The stopped session is still in memory.")
    }

    @Test func aTapThatIsLetGoStopsItsSession() async {
        let server = FakeWindowServer()
        var tap: MediaKeyTap? = MediaKeyTap(system: server.system)
        #expect(tap?.start() == true)
        tap = nil
        let answer = Box<Bool?>(nil)
        server.pressVolumeUp { answer.value = $0 }
        #expect(await wait { !server.tapIsOpen && !server.sessionIsAlive })
        #expect(answer.value != true)
    }
}
