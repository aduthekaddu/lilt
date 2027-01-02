import Foundation
import os
import Testing
@testable import Lilt
import LiltCore

/// Devices a test connects and takes away.
private final class FakeDevices: DeviceReading, @unchecked Sendable {
    struct State {
        var readings = DeviceReadings(), output: UInt32?, listed: [DeviceReadings.Listed] = []
        var looks = 0, lists = 0, listens = 0
        var listening: SystemListening.Reading?
        var onMain = false
    }

    let state = OSAllocatedUnfairLock(initialState: State())
    private var onChange: (@MainActor () -> Void)?
    var isRunning: Bool { onChange != nil }

    subscript<Value: Sendable>(_ part: KeyPath<State, Value> & Sendable) -> Value { state.withLock { $0[keyPath: part] } }

    @MainActor func start(_ onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }
    @MainActor func stop() { onChange = nil }

    private func asked<Value: Sendable>(_ work: @Sendable (inout State) -> Value) -> Value {
        let onMain = Thread.isMainThread
        return state.withLock { $0.onMain = $0.onMain || onMain; return work(&$0) }
    }

    func look() -> (readings: DeviceReadings, output: UInt32?) { asked { $0.looks += 1; return ($0.readings, $0.output) } }
    func listed() -> [DeviceReadings.Listed] { asked { $0.lists += 1; return $0.listed } }
    func listening() -> SystemListening.Reading? { asked { $0.listens += 1; return $0.listening } }
    func listen(_ mode: ListeningMode) { asked { $0.listening?.current = mode } }

    /// Something changes, and macOS says so.
    @MainActor func change(_ work: @Sendable (inout State) -> Void) {
        state.withLock { work(&$0) }
        onChange?()
    }

    static func accessory(_ name: String, _ level: Int, part: String? = nil, category: String, address: String) -> DeviceReadings.Accessory {
        var entry: [String: Any] = ["Type": "Accessory Source", "Name": name, "Current Capacity": level, "Max Capacity": 100, "Is Present": true, "Accessory Category": category, "Group Identifier": address]
        entry["Part Identifier"] = part
        return DeviceReadings.Accessory(entry)!
    }

    static func mouse(_ level: Int) -> DeviceReadings.Accessory { accessory("Magic Mouse", level, category: "Mouse", address: "11:11:11:11:11:11") }
    static func keyboard(_ level: Int) -> DeviceReadings.Accessory { accessory("Magic Keyboard", level, category: "Keyboard", address: "22:22:22:22:22:22") }
    static let pods = [("Left", 81), ("Right", 78), ("Case", 40)].map { accessory("AirPods Pro", $0.1, part: $0.0, category: "Headphone", address: "33:33:33:33:33:33") }
}

@MainActor
@Suite("Device source", .timeLimit(.minutes(1)))
struct DeviceSourceTests {
    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true), behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    private let devices = FakeDevices()
    private let clock = OSAllocatedUnfairLock(initialState: TimeInterval(1000))
    private let source: DeviceSource
    private let host: ActivityHost

    init() {
        source = DeviceSource(devices, peekDuration: 1, clock: { [clock] in clock.withLock { $0 } })
        host = ActivityHost(controller: controller)
    }

    private var board: DeviceBoard? { if case .devices(let board)? = controller.model.activities[IslandModel.devicesID]?.content { board } else { nil } }
    private var peek: DeviceBoard? { if case .peek(let activity, _, _) = controller.model.presentation, case .devices(let board) = activity.content { board } else { nil } }

    /// Starts with what is there, and waits for the first look.
    private func start(with accessories: [DeviceReadings.Accessory] = []) async {
        devices.state.withLock { $0.readings.accessories = accessories }
        source.start(host)
        #expect(await until { devices[\.looks] == 1 && (accessories.isEmpty || board != nil) })
        // Its answer is on its way to the main thread.
        _ = await until(looks: 3) { false }
    }

    private func wait(_ seconds: TimeInterval) { clock.withLock { $0 += seconds } }

    @Test func aDeviceThatConnectsPopsUpWithItsBatteries() async {
        await start()
        #expect(board == nil, "There is a page though nothing is connected.")
        devices.change { $0.readings.accessories = FakeDevices.pods }
        #expect(await until { board?.devices.count == 1 })
        #expect(peek == nil, "It did not wait for the other levels.")
        wait(0.5)
        #expect(await until { peek != nil })
        #expect(peek?.rings.compactMap(\.battery?.percent) == [81, 78, 40])
        #expect(peek?.words.title == "AirPods Pro")
        // The pop-up goes, and its page stays. The island is as it was, and opens as if nothing had been.
        #expect(await until { controller.model.presentation == .dormant })
        #expect(board?.news == nil && board?.devices.count == 1)
        controller.send(.command(.expand))
        #expect(controller.model.expansion.page == .home)
        #expect(!devices[\.onMain], "A device was asked on the main thread.")
    }

    @Test func whatIsThereAtTheStartOnlyHasItsPage() async {
        await start(with: [FakeDevices.mouse(64)])
        wait(5)
        devices.change { $0.readings.accessories = [FakeDevices.mouse(63)] }
        #expect(await until { board?.devices.first?.batteries.first?.percent == 63 })
        #expect(controller.model.presentation == .dormant && board?.news == nil)
        devices.change { $0.readings.accessories = [] }
        #expect(await until { board == nil })
    }

    @Test func aLowBatteryIsSaidOnce() async {
        await start(with: [FakeDevices.mouse(21)])
        devices.change { $0.readings.accessories = [FakeDevices.mouse(20)] }
        #expect(await until { peek?.news == .low("111111111111", .whole) })
        #expect(controller.model.activities[IslandModel.devicesID]?.priority == .urgent)
        #expect(await until { controller.model.presentation == .dormant })
        for level in [21, 20, 15, 5] {
            devices.change { $0.readings.accessories = [FakeDevices.mouse(level)] }
            #expect(await until { board?.devices.first?.batteries.first?.percent == level })
            #expect(peek == nil, "It was said again at \(level).")
        }
    }

    /// Two that run low together, as after a night.
    @Test func twoLowBatteriesAreSaidOneAfterTheOther() async {
        await start(with: [FakeDevices.keyboard(30), FakeDevices.mouse(30)])
        devices.change { $0.readings.accessories = [FakeDevices.keyboard(10), FakeDevices.mouse(10)] }
        #expect(await until { peek?.fronts.first?.name == "Magic Keyboard" })
        #expect(await until { peek?.fronts.first?.name == "Magic Mouse" })
        #expect(await until { controller.model.presentation == .dormant })
    }

    @Test func aLowBatteryWaitsForTheIslandToBeThere() async {
        await start(with: [FakeDevices.keyboard(30), FakeDevices.mouse(30)])
        source.isHidden = true
        devices.change { $0.readings.accessories = [FakeDevices.keyboard(10), FakeDevices.mouse(10)] }
        #expect(await until { board?.devices.first?.batteries.first?.percent == 10 })
        #expect(board?.news == nil)
        // The keyboard was charged during the film.
        devices.change { $0.readings.accessories = [FakeDevices.keyboard(90), FakeDevices.mouse(10)] }
        #expect(await until { board?.devices.first?.batteries.first?.percent == 90 })
        source.isHidden = false
        #expect(peek?.fronts.first?.name == "Magic Mouse")
        #expect(await until { controller.model.presentation == .dormant })
        #expect(board?.news == nil)
    }

    @Test func oneThatComesWhileAnotherPopsUpJoinsIt() async {
        await start()
        devices.change { $0.readings.accessories = [FakeDevices.mouse(64)] }
        #expect(await until { board != nil })
        wait(0.5)
        #expect(await until { peek?.fronts.count == 1 })
        devices.change { $0.readings.accessories = [FakeDevices.mouse(64), FakeDevices.keyboard(80)] }
        #expect(await until { board?.devices.count == 2 })
        wait(0.5)
        #expect(await until { peek?.words.title == "2 devices connected" })
    }

    @Test func aDeviceThatGoesTakesItsPopUpAlong() async {
        await start(with: [FakeDevices.mouse(64)])
        devices.change { $0.readings.accessories = [FakeDevices.mouse(64)] + FakeDevices.pods }
        #expect(await until { board?.devices.count == 2 })
        wait(0.5)
        #expect(await until { peek != nil })
        devices.change { $0.readings.accessories = [FakeDevices.mouse(64)] }
        #expect(await until { board?.devices.count == 1 })
        #expect(board?.news == nil && controller.model.presentation == .dormant)
    }

    /// A warning is said only once, so it keeps its time.
    @Test func aConnectionWaitsBehindAWarning() async {
        await start(with: [FakeDevices.mouse(21)])
        devices.change { $0.readings.accessories = [FakeDevices.mouse(20), FakeDevices.keyboard(80)] }
        #expect(await until { peek?.news == .low("111111111111", .whole) })
        wait(0.5)
        #expect(await until { peek?.words.title == "Magic Keyboard" })
    }

    @Test func thoseThatWaitBehindAWarningPopUpTogether() async {
        await start(with: [FakeDevices.mouse(21)])
        devices.change { $0.readings.accessories = [FakeDevices.mouse(20), FakeDevices.keyboard(80)] }
        #expect(await until { peek?.news == .low("111111111111", .whole) })
        wait(0.5)
        devices.change { $0.readings.accessories = [FakeDevices.mouse(20), FakeDevices.keyboard(80)] + FakeDevices.pods }
        #expect(await until { board?.devices.count == 3 })
        wait(0.5)
        #expect(await until { peek?.fronts.count == 2 })
    }

    @Test func aConnectionIsNotToldLater() async {
        await start(with: [FakeDevices.mouse(21)])
        devices.change { $0.readings.accessories = [FakeDevices.mouse(20), FakeDevices.keyboard(80)] }
        #expect(await until { peek != nil })
        wait(0.5)
        // Behind the warning, or not yet announced: a film begins in between.
        _ = await until(looks: 50) { false }
        source.isHidden = true
        #expect(await until { board?.news == nil })
        source.isHidden = false
        #expect(board?.news == nil && controller.model.presentation == .dormant)
    }

    /// System Information is a process of its own, so it is asked only for what nobody else tells, and once.
    @Test func systemInformationIsAskedOnlyForWhatIsMissing() async throws {
        await start(with: [FakeDevices.mouse(64)])
        let headset = try #require(DeviceReadings.Sound(output: 6, name: "Headset", uid: "44-44-44-44-44-44:output"))
        let listed = DeviceReadings.Listed(address: "444444444444", name: "Headset", category: "Headset", batteries: [DeviceBattery(.whole, 0.55)])
        #expect(devices[\.lists] == 0)
        devices.change { $0.readings.sounds = [headset]; $0.listed = [listed] }
        #expect(await until { board?.devices.first?.batteries == listed.batteries })
        for level in [63, 62] {
            devices.change { $0.readings.accessories = [FakeDevices.mouse(level)] }
            #expect(await until { board?.devices.last?.batteries.first?.percent == level })
        }
        #expect(devices[\.lists] == 1)
        // It changes without a word from macOS, so the page looks again.
        devices.state.withLock { $0.listed = [DeviceReadings.Listed(address: "444444444444", name: "Headset", category: nil, batteries: [DeviceBattery(.whole, 0.5)])] }
        source.setWatched(true)
        #expect(await until { board?.devices.first?.batteries.first?.percent == 50 })
        #expect(devices[\.lists] <= 2)
    }

    @Test func theMacsOwnBatteryIsOnThePageOnly() async {
        await start(with: [FakeDevices.mouse(64)])
        source.macChanged(PowerSnapshot(level: 0.7, isCharging: true, isPluggedIn: true))
        #expect(board?.mac == nil)
        source.setWatched(true)
        #expect(await until { board?.mac == DeviceBattery(.whole, 0.7, isCharging: true) })
        source.setWatched(false)
        source.macChanged(PowerSnapshot(level: 0.71, isCharging: true, isPluggedIn: true))
        #expect(board?.mac == nil)
    }

    @Test func listeningModesShowWhereMacOSTellsOfThem() async throws {
        let pods = try #require(DeviceReadings.Sound(output: 5, name: "AirPods Pro", uid: "33-33-33-33-33-33:output"))
        devices.state.withLock { $0.readings.sounds = [pods]; $0.output = 5; $0.listening = .init(modes: [.off, .noiseCancellation], current: .off) }
        await start(with: FakeDevices.pods)
        #expect(board?.listening == nil && devices[\.listens] == 0, "It was asked though nobody looks.")
        source.setWatched(true)
        #expect(await until { board?.listening?.current == .off })
        source.listen(.transparency)
        #expect(board?.listening?.current == .off, "The headphones have no such mode.")
        source.listen(.noiseCancellation)
        #expect(board?.listening?.current == .noiseCancellation)
        #expect(await until { devices[\.listening]?.current == .noiseCancellation })
        // Sound goes elsewhere, and the control with it.
        devices.change { $0.output = 1 }
        #expect(await until { board?.listening == nil })
    }

    @Test func nothingRunsOnceThePartIsOff() async {
        let parts = PartSources { $0 == .devices ? [source] : [] }
        var toolbox = Toolbox()
        devices.state.withLock { $0.readings.accessories = [FakeDevices.mouse(64)] }
        parts.follow(toolbox, host: host)
        #expect(await until { board != nil })
        toolbox.set(.devices, on: false)
        parts.follow(toolbox, host: host)
        #expect(!devices.isRunning && board == nil)
        // Nothing that was under way puts it back.
        _ = await until(looks: 15) { false }
        #expect(board == nil)
    }
}

/// What macOS itself does with an accessory. Any program can publish one, so this needs no device: the one here is as
/// macOS describes real AirPods, and goes when the test is over. On a Mac somebody uses it would pop up for a moment, so this
/// runs where the pull requests are built, or with `CI=1`.
@MainActor
@Suite("Accessories of macOS", .enabled(if: ProcessInfo.processInfo.environment["CI"] != nil), .serialized, .timeLimit(.minutes(1)))
struct AccessoryTests {
    /// IOKit's own, without a header.
    private struct Publisher {
        typealias Create = @convention(c) (UnsafeMutablePointer<UnsafeRawPointer?>) -> Int32
        typealias Describe = @convention(c) (UnsafeRawPointer, CFDictionary) -> Int32
        typealias Release = @convention(c) (UnsafeRawPointer) -> Int32
        let create: Create, describe: Describe, release: Release

        init?() {
            func find<Function>(_ name: String) -> Function? { dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: Function.self) } }
            guard let create: Create = find("IOPSCreatePowerSource"), let describe: Describe = find("IOPSSetPowerSourceDetails"), let release: Release = find("IOPSReleasePowerSource") else { return nil }
            (self.create, self.describe, self.release) = (create, describe, release)
        }

        func publish(_ name: String, part: String, level: Int, group: String) -> UnsafeRawPointer? {
            var id: UnsafeRawPointer?
            guard create(&id) == 0, let id else { return nil }
            let words: [String: Any] = ["Type": "Accessory Source", "Transport Type": "Bluetooth", "Name": name, "Accessory Category": "Headphone", "Accessory Identifier": "\(group)-\(part)",
                                        "Group Identifier": group, "Part Identifier": part, "Current Capacity": level, "Max Capacity": 100, "Is Present": true, "Is Charging": false, "Power Source State": "Battery Power"]
            guard describe(id, words as CFDictionary) == 0 else { _ = release(id); return nil }
            return id
        }
    }

    @Test func oneThatComesAndGoesIsSeen() async throws {
        let publisher = try #require(Publisher())
        let devices = MacDevices(), name = "Lilt test \(ProcessInfo.processInfo.processIdentifier)", group = "02:00:00:00:00:\(String(format: "%02X", Int.random(in: 0...255)))"
        var news = 0
        devices.start { news += 1 }
        defer { devices.stop() }
        func found() -> ConnectedDevice? { devices.look().readings.devices.first { $0.name == name } }
        #expect(found() == nil)
        let sources = [("Left", 81), ("Right", 18), ("Case", 40)].compactMap { publisher.publish(name, part: $0.0, level: $0.1, group: group) }
        #expect(sources.count == 3)
        #expect(await until { news > 0 }, "macOS did not say that it came.")
        #expect(await until { found()?.batteries == [DeviceBattery(.left, 0.81), DeviceBattery(.right, 0.18), DeviceBattery(.case, 0.4)] })
        news = 0
        for source in sources { #expect(publisher.release(source) == 0) }
        #expect(await until { news > 0 }, "macOS did not say that it went.")
        #expect(await until { found() == nil })
    }

    /// Nothing here has listening modes, and asking must not end Lilt.
    @Test func askingForListeningModesIsSafe() {
        let listening = SystemListening()
        listening.set(.noiseCancellation)
        #expect(listening.read().map { !$0.modes.isEmpty } ?? true)
        #expect(MacDevices().listed().allSatisfy { !$0.name.isEmpty })
    }
}
