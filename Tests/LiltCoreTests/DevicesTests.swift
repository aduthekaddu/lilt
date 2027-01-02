import Foundation
import Testing
@testable import LiltCore

/// As macOS 15 and 26 return it for accessories that a test program publishes.
private func accessory(_ name: String, _ part: String? = nil, _ level: Int, group: String = "AA:BB:CC:DD:EE:FF", category: String = "Headphone", charging: Bool = false) -> [String: Any] {
    var entry: [String: Any] = ["Type": "Accessory Source", "Name": name, "Current Capacity": level, "Max Capacity": 100, "Is Present": true, "Is Charging": charging, "Accessory Category": category,
                                "Accessory Identifier": group + (part.map { "-" + $0 } ?? ""), "Group Identifier": group, "Transport Type": "Bluetooth", "Power Source State": "Battery Power"]
    entry["Part Identifier"] = part
    return entry
}

private func readings(_ entries: [[String: Any]], sounds: [DeviceReadings.Sound?] = [], listed: [DeviceReadings.Listed] = []) -> DeviceReadings {
    DeviceReadings(accessories: entries.compactMap(DeviceReadings.Accessory.init), sounds: sounds.compactMap(\.self), listed: listed)
}

@Suite("Reading the devices around the Mac")
struct DeviceReadingsTests {
    private let pods = [accessory("AirPods Pro", "Left", 81), accessory("AirPods Pro", "Right", 78), accessory("AirPods Pro", "Case", 40, category: "Audio Battery Case", charging: true)]

    @Test func twoBudsAndACaseAreOneDevice() {
        let devices = readings(pods, sounds: [.init(output: 88, name: "AirPods Pro", uid: "AA-BB-CC-DD-EE-FF:output")]).devices
        #expect(devices == [ConnectedDevice(id: "aabbccddeeff", name: "AirPods Pro", kind: .airPodsPro, batteries: [DeviceBattery(.left, 0.81), DeviceBattery(.right, 0.78), DeviceBattery(.case, 0.4, isCharging: true)], output: 88)])
        #expect(devices[0].lowest == DeviceBattery(.right, 0.78))
        #expect(devices[0].spokenBatteries == "left 81 percent, right 78 percent, case 40 percent and charging")
    }

    @Test func theWholeBesideItsPartsIsNotShownTwice() {
        let devices = readings([accessory("AirPods", nil, 70)] + [accessory("AirPods", "Left", 72), accessory("AirPods", "Right", 70), accessory("AirPods", "Right", 69)]).devices
        #expect(devices.map(\.batteries) == [[DeviceBattery(.left, 0.72), DeviceBattery(.right, 0.70)]])
    }

    @Test func aHeadsetWithoutALevelIsThereToo() {
        let all = readings([accessory("Magic Mouse", nil, 64, group: "11:22:33:44:55:66", category: "Mouse")], sounds: [.init(output: 5, name: "WH-1000XM5", uid: "00-11-22-33-44-55:output")])
        #expect(all.devices.map(\.name) == ["WH-1000XM5", "Magic Mouse"])
        #expect(all.devices.map(\.kind) == [.headphones, .mouse])
        #expect(all.devices[0].batteries.isEmpty && all.devices[0].lowest == nil)
    }

    private let page = Data("""
        {"SPBluetoothDataType": [{"controller_properties": {"controller_state": "attrib_on"},
          "device_connected": [
            {"WH-1000XM5": {"device_address": "00:11:22:33:44:55", "device_batteryLevelMain": "55%", "device_minorType": "Headset", "device_vendorID": "0x054C"}},
            {"Trackball": {"device_address": "00:11:22:33:44:66", "device_batteryLevelMain": "9%", "device_minorType": "Mouse"}},
            {"AirPods Pro": {"device_address": "AA:BB:CC:DD:EE:FF", "device_batteryLevelCase": "40 %", "device_batteryLevelLeft": "81%", "device_batteryLevelRight": "lots"}},
            {"Somebody's Phone": {"device_address": "00:11:22:33:44:77", "device_minorType": "Phone"}}],
          "device_not_connected": [{"Old Mouse": {"device_address": "00:11:22:33:44:88", "device_batteryLevelMain": "80%"}}]}]}
        """.utf8)

    @Test func systemInformationFillsInWhatIsMissing() {
        let listed = DeviceReadings.listed(in: page)
        #expect(Set(listed.map(\.name)) == ["WH-1000XM5", "Trackball", "AirPods Pro", "Somebody's Phone"])
        let devices = readings(pods, sounds: [.init(output: 5, name: "WH-1000XM5", uid: "00-11-22-33-44-55:output")], listed: listed).devices
        // Nobody would say when one that only this page knows is gone.
        #expect(devices.map(\.name) == ["WH-1000XM5", "AirPods Pro"])
        #expect(devices.map(\.kind) == [.headphones, .airPodsPro])
        #expect(devices[0].batteries == [DeviceBattery(.whole, 0.55)])
        // What macOS's power management says is newer, and stays.
        #expect(devices[1].batteries.count == 3)
    }

    @Test(arguments: ["", "{}", "[]", "{\"SPBluetoothDataType\": [{\"device_connected\": [{\"X\": 3}]}]}", "{\"SPBluetoothDataType\": 7}", "no json"])
    func aPageThatCannotBeReadHasNoDevices(_ text: String) {
        #expect(DeviceReadings.listed(in: Data(text.utf8)).isEmpty)
    }

    /// Any program can publish an accessory.
    @Test func whatOthersWriteIsCutToSize() throws {
        let long = accessory(String(repeating: "A", count: 5000) + "\n\u{1B}[2J", nil, 400)
        let device = try #require(readings([long]).devices.first)
        #expect(device.name.count == 64 && device.batteries == [DeviceBattery(.whole, 1)])
        for (key, value): (String, Any) in [("Type", "InternalBattery"), ("Name", " \n"), ("Name", 7), ("Current Capacity", "full"), ("Current Capacity", -3), ("Max Capacity", 0), ("Is Present", false)] {
            var entry = accessory("Mouse", nil, 50)
            entry[key] = value
            #expect(DeviceReadings.Accessory(entry) == nil, "\(key): \(value)")
        }
    }

    @Test func addressesAreReadAndOtherNumbersAreNot() {
        for text in ["AA-BB-CC-DD-EE-FF:output", "aa:bb:cc:dd:ee:ff", "AABBCCDDEEFF", "AA:BB:CC:DD:EE:FF-Left"] { #expect(DeviceReadings.address(text) == "aabbccddeeff", "\(text)") }
        for text in ["", "AABBCCDD-EEFF-4711-AABB-CCDDEEFF0011", "AABBCCDDEEFF0011", "AA-BB:CC-DD:EE-FF", "AA:BB:CC:DD:EE", "BuiltInSpeakerDevice", "AA:BB:CC:DD:EE:FFF"] { #expect(DeviceReadings.address(text) == nil, "\(text)") }
    }

    /// Power management may number a device in its own way. Then the name has to do.
    @Test func aDeviceWithTwoNumbersIsStillOne() {
        let devices = readings([accessory("Alex’s AirPods", "Left", 50, group: "0E4A5B1C-9D2F-4711-8A3B-1234567890AB")], sounds: [.init(output: 9, name: "Alex’s AirPods", uid: "AA-BB-CC-DD-EE-FF:output")]).devices
        #expect(devices.count == 1 && devices[0].output == 9 && devices[0].batteries.count == 1)
        // Two mice of the same make are two.
        let mice = readings([accessory("Magic Mouse", nil, 50, group: "11:11:11:11:11:11", category: "Mouse"), accessory("Magic Mouse", nil, 60, group: "22:22:22:22:22:22", category: "Mouse")]).devices
        #expect(mice.count == 2)
    }

    @Test func theNameSaysMoreThanTheCategory() {
        #expect(DeviceKind(category: "Headphone", name: "Alex's AirPods Max") == .airPodsMax)
        #expect(DeviceKind(category: "Headset", name: "Beats Studio Pro") == .beats)
        #expect(DeviceKind(category: "Unknown", name: "DualSense Wireless Controller") == .gamepad)
        #expect(DeviceKind(category: nil, name: "Soundcore Motion", isSound: true) == .headphones)
        #expect(DeviceKind(category: nil, name: "Thing") == .other)
    }
}

@Suite("What about the devices is news")
struct DeviceLedgerTests {
    private func pods(_ batteries: [DeviceBattery]) -> ConnectedDevice { ConnectedDevice(id: "pods", name: "AirPods Pro", kind: .airPodsPro, batteries: batteries, output: 5) }
    private func mouse(_ level: Double, charging: Bool = false) -> ConnectedDevice { ConnectedDevice(id: "mouse", name: "Magic Mouse", kind: .mouse, batteries: [DeviceBattery(.whole, level, isCharging: charging)]) }

    private func started(with devices: [ConnectedDevice] = []) -> DeviceLedger {
        var ledger = DeviceLedger()
        #expect(ledger.take(devices, at: 0) == [])
        return ledger
    }

    @Test func whatWasThereAtTheStartIsNoNews() {
        var ledger = started(with: [mouse(0.1)])
        #expect(ledger.take([mouse(0.09)], at: 60) == [] && ledger.wakeUp == nil)
    }

    /// Core Audio tells of the device first, and its three levels come one after the other.
    @Test func thePopUpWaitsForAllLevels() {
        var ledger = started()
        #expect(ledger.take([pods([])], at: 10) == [])
        #expect(ledger.wakeUp == 11.5)
        #expect(ledger.take([pods([DeviceBattery(.left, 0.8)])], at: 10.3) == [])
        #expect(ledger.take([pods([DeviceBattery(.left, 0.8), DeviceBattery(.right, 0.7)])], at: 10.5) == [])
        #expect(abs(ledger.wakeUp! - 10.9) < 0.001)
        #expect(ledger.take([pods([DeviceBattery(.left, 0.8), DeviceBattery(.right, 0.7)])], at: 10.95) == [.connected(["pods"])])
        #expect(ledger.wakeUp == nil)
        // A level that changes, or the case that comes later, is no news.
        #expect(ledger.take([pods([DeviceBattery(.left, 0.79), DeviceBattery(.right, 0.7), DeviceBattery(.case, 0.5)])], at: 12) == [])
    }

    @Test func aDeviceWithoutALevelIsAnnouncedAllTheSame() {
        var ledger = started()
        #expect(ledger.take([pods([])], at: 10) == [])
        #expect(ledger.take([pods([])], at: 11.4) == [])
        #expect(ledger.take([pods([])], at: 11.5) == [.connected(["pods"])])
        #expect(ledger.take([pods([])], at: 20) == [])
    }

    @Test func aDeviceThatGoesBeforeItsPopUpHasNone() {
        var ledger = started()
        _ = ledger.take([pods([])], at: 10)
        #expect(ledger.take([], at: 10.5) == [] && ledger.wakeUp == nil)
    }

    /// The mouse and the headphones connect again after every sleep, and macOS's clock for this stands still meanwhile.
    @Test func aShortAbsenceIsNoNews() {
        var ledger = started(with: [mouse(0.5)])
        _ = ledger.take([], at: 100)
        #expect(ledger.take([mouse(0.5)], at: 110) == [] && ledger.wakeUp == nil)
        _ = ledger.take([], at: 200)
        _ = ledger.take([mouse(0.5)], at: 215)
        #expect(ledger.take([mouse(0.5)], at: 215.4) == [.connected(["mouse"])])
    }

    @Test func aLowBatteryIsSaidOnce() {
        var ledger = started(with: [mouse(0.3)])
        #expect(ledger.take([mouse(0.21)], at: 1) == [])
        #expect(ledger.take([mouse(0.20)], at: 2) == [.low("mouse", .whole)])
        for (index, level) in [0.19, 0.21, 0.20, 0.25, 0.18, 0.05, 0].enumerated() { #expect(ledger.take([mouse(level)], at: 3 + Double(index)) == []) }
        // Gone and back with the same battery.
        _ = ledger.take([], at: 50)
        #expect(ledger.take([mouse(0.05)], at: 55) == [])
        // Charged and used up again.
        #expect(ledger.take([mouse(0.1, charging: true)], at: 60) == [] && ledger.take([mouse(0.9)], at: 61) == [])
        #expect(ledger.take([mouse(0.2)], at: 62) == [.low("mouse", .whole)])
    }

    @Test func aChargingBatteryIsNotLow() {
        var ledger = started(with: [mouse(0.5)])
        #expect(ledger.take([mouse(0.1, charging: true)], at: 1) == [])
        #expect(ledger.take([mouse(0.1)], at: 2) == [.low("mouse", .whole)])
    }

    @Test func twoBudsWarnOnceAndTheCaseForItself() {
        var ledger = started(with: [pods([DeviceBattery(.left, 0.3), DeviceBattery(.right, 0.3), DeviceBattery(.case, 0.3)])])
        #expect(ledger.take([pods([DeviceBattery(.left, 0.2), DeviceBattery(.right, 0.21), DeviceBattery(.case, 0.3)])], at: 1) == [.low("pods", .left)])
        #expect(ledger.take([pods([DeviceBattery(.left, 0.19), DeviceBattery(.right, 0.2), DeviceBattery(.case, 0.3)])], at: 2) == [])
        #expect(ledger.take([pods([DeviceBattery(.left, 0.19), DeviceBattery(.right, 0.2), DeviceBattery(.case, 0.2)])], at: 3) == [.low("pods", .case)])
    }

    @Test func aBudAndItsCaseThatRunLowTogetherAreBothSaid() {
        var ledger = started(with: [pods([DeviceBattery(.left, 0.3), DeviceBattery(.right, 0.3), DeviceBattery(.case, 0.3)])])
        #expect(ledger.take([pods([DeviceBattery(.left, 0.2), DeviceBattery(.right, 0.2), DeviceBattery(.case, 0.2)])], at: 1) == [.low("pods", .left), .low("pods", .case)])
        #expect(ledger.take([pods([DeviceBattery(.left, 0.1), DeviceBattery(.right, 0.1), DeviceBattery(.case, 0.1)])], at: 2) == [])
    }

    /// Its first pop-up shows the red ring.
    @Test(arguments: [0.5, 2.0]) func aDeviceThatComesLowIsOnlyAnnounced(_ wait: TimeInterval) {
        var ledger = started()
        _ = ledger.take([pods([])], at: 10)
        var news = ledger.take([pods([DeviceBattery(.left, 0.1)])], at: 10 + wait)
        news += ledger.take([pods([DeviceBattery(.left, 0.1)])], at: 13)
        news += ledger.take([pods([DeviceBattery(.left, 0.09)])], at: 14)
        #expect(news == [.connected(["pods"])])
    }

    @Test func whatComesTogetherIsOnePieceOfNews() {
        var ledger = started()
        _ = ledger.take([pods([DeviceBattery(.left, 0.8)]), mouse(0.1)], at: 10)
        #expect(ledger.take([pods([DeviceBattery(.left, 0.8)]), mouse(0.1)], at: 10.5) == [.connected(["pods", "mouse"])])
    }

    /// Otherwise "Playing through AirPods Pro" comes up over the pop-up with the rings, or before it.
    @Test func whereSoundGoesIsSaidOnce() throws {
        let sound = try #require(DeviceReadings.Sound(output: 5, name: "AirPods Pro", uid: nil)), other = try #require(DeviceReadings.Sound(output: 6, name: "Speaker", uid: nil))
        #expect(!DeviceLedger().announces(sound, at: 0), "Nothing is known yet, so nothing will be announced.")
        var ledger = started()
        #expect(ledger.announces(sound, at: 9), "Core Audio was first, and the pop-up is on its way.")
        _ = ledger.take([pods([])], at: 10)
        #expect(ledger.announces(sound, at: 10))
        _ = ledger.take([pods([])], at: 12)
        #expect(ledger.announces(sound, at: 13))
        _ = ledger.take([pods([])], at: 40)
        #expect(!ledger.announces(sound, at: 41), "The user chose it, long after it came.")
        _ = ledger.take([], at: 50)
        #expect(!ledger.announces(sound, at: 52), "It comes back after a moment, without a pop-up.")
        #expect(ledger.announces(other, at: 52) && ledger.announces(sound, at: 70))
    }

    @Test func aSecondHeadsetOfTheSameNameIsAnother() throws {
        let second = try #require(DeviceReadings.Sound(output: 6, name: "Headset", uid: "22-22-22-22-22-22:output"))
        let first = ConnectedDevice(id: "111111111111", name: "Headset", kind: .headphones, output: 5)
        #expect(started(with: [first]).announces(second, at: 60))
        // Without an address the name has to do.
        #expect(!started(with: [ConnectedDevice(id: "Headset", name: "Headset", kind: .headphones, output: 5)]).announces(second, at: 60))
    }

    @Test func aListeningControlNeedsAChoice() {
        #expect(ListeningControl(device: "pods", modes: [.noiseCancellation, .off], current: .off)?.modes == [.off, .noiseCancellation])
        #expect(ListeningControl(device: "pods", modes: [.off], current: .off) == nil)
        #expect(ListeningControl(device: "pods", modes: [.off, .adaptive], current: nil) == nil)
        #expect(ListeningControl(device: "pods", modes: [.off, .adaptive], current: .transparency) == nil)
    }
}

@Suite("The board of the devices")
struct DeviceBoardTests {
    private let pods = ConnectedDevice(id: "pods", name: "Alex’s AirPods Pro", kind: .airPodsPro, batteries: [DeviceBattery(.case, 0.1), DeviceBattery(.left, 0.8), DeviceBattery(.right, 0.15)], output: 5)
    private let mouse = ConnectedDevice(id: "mouse", name: "Magic Mouse", kind: .mouse, batteries: [DeviceBattery(.whole, 0.64)])
    private let headset = ConnectedDevice(id: "headset", name: "Headset", kind: .headphones, output: 6)

    @Test func theWordsOfThePopUp() {
        func board(_ news: DeviceBoard.News, output: UInt32? = nil) -> DeviceBoard { DeviceBoard(devices: [pods, headset, mouse], news: news, output: output) }
        #expect(board(.connected(["pods"])).words == ("AirPods Pro", "Connected"))
        #expect(board(.connected(["pods"]), output: 5).words == ("AirPods Pro", "Connected, sound plays here"))
        #expect(board(.low("pods", .case)).words == ("AirPods Pro case", "10% left"))
        #expect(board(.connected(["mouse", "pods"])).words == ("2 devices connected", "AirPods Pro, Magic Mouse"))
        #expect(board(.low("mouse", .whole)).headline == "Magic Mouse has 64% left" && board(.connected(["mouse"])).headline == "Magic Mouse connected")
        #expect(board(.connected(["pods"])).spoken == "AirPods Pro, Connected, left 80 percent, right 15 percent, case 10 percent")
        #expect(board(.connected(["headset"])).spoken == "Headset, Connected, battery level not known")
        #expect(board(.connected(["gone"])).fronts.isEmpty && board(.connected(["gone"])).words.title == "Batteries")
    }

    @Test func theRingsOfThePopUp() {
        let one = DeviceBoard(devices: [pods, headset, mouse], news: .connected(["pods"]))
        #expect(one.rings.map(\.battery?.part) == [.left, .right, .case] && Set(one.rings.map(\.symbol)).count == 3)
        #expect(one.frontBattery == DeviceBattery(.right, 0.15), "The case can wait.")
        let all = DeviceBoard(devices: [pods, headset, mouse], news: .connected(["pods", "headset", "mouse"]))
        #expect(all.rings == [.init(symbol: "airpodspro", battery: DeviceBattery(.right, 0.15)), .init(symbol: "headphones"), .init(symbol: "magicmouse.fill", battery: DeviceBattery(.whole, 0.64))])
        #expect(DeviceBoard(devices: [headset], news: .connected(["headset"])).rings == [.init(symbol: "headphones")])
        #expect(DeviceBoard(devices: [pods], news: .low("pods", .case)).frontBattery == DeviceBattery(.case, 0.1))
    }

    @Test func thePageKeepsTheBatteriesOfADeviceTogether() {
        func names(_ board: DeviceBoard) -> [[String]] { board.rows.devices.map { $0.map(\.id) } }
        #expect(names(DeviceBoard(devices: [pods, mouse], mac: DeviceBattery(.whole, 0.9))) == [["mac", "pods", "mouse"]])
        let mice = (1...12).map { ConnectedDevice(id: "\($0)", name: "\($0)", kind: .mouse, batteries: [DeviceBattery(.whole, 0.5)]) }
        #expect(names(DeviceBoard(devices: Array(mice[..<4]) + [pods, mouse])) == [["1", "2", "3", "4"], ["pods", "mouse"]])
        #expect(names(DeviceBoard(devices: mice)).map(\.count) == [6, 6] && DeviceBoard(devices: mice).rows.left == 0)
        let many = DeviceBoard(devices: mice, mac: DeviceBattery(.whole, 0.9)).rows
        #expect(many.devices.map(\.count) == [6, 5] && many.left == 2)
        let wide = DeviceBoard(devices: [pods, pods, pods, pods, pods]).rows
        #expect(wide.devices.map(\.count) == [2, 1] && wide.left == 2)
        #expect(DeviceBoard().rows.devices == [[]])
    }

    @Test func aNameIsShownWithoutWhoseItIs() {
        for (name, short) in [("Alex’s AirPods", "AirPods"), ("Sam's Magic Mouse", "Magic Mouse"), ("Mouse's ", "Mouse's "), ("Alex’s Magic Keyboard with Touch ID", "Magic Keyboard"), ("WH-1000XM5", "WH-1000XM5"), ("AirPods de Ana", "AirPods de Ana")] {
            #expect(ConnectedDevice(id: "", name: name, kind: .other).shortName == short)
        }
    }

    @Test func listeningModesByTheNamesOfMacOS() {
        let start = "AVOutputDeviceBluetoothListeningMode"
        #expect(["Normal", "AudioTransparency", "ActiveNoiseCancellation", "Automatic"].map { ListeningMode(system: start + $0) } == [.off, .transparency, .noiseCancellation, .adaptive])
        #expect(ListeningMode(system: start + "Loud") == nil && ListeningMode(system: "Normal") == nil)
    }
}

@Suite("Batteries on the island")
struct DeviceIslandTests {
    private let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)
    private let pods = ConnectedDevice(id: "pods", name: "AirPods Pro", kind: .airPodsPro, batteries: [DeviceBattery(.left, 0.8)])

    private func activity(_ board: DeviceBoard) -> Activity {
        Activity(id: IslandModel.devicesID, source: "devices", priority: board.news == nil ? .background : .ambient, content: .devices(board), startedAt: .distantPast)
    }

    @Test func thePopUpGoesAndLeavesNothingInTheClosedIsland() {
        var model = IslandModel(), now = Date(timeIntervalSince1970: 1000)
        func send(_ event: IslandEvent) { _ = model.reduce(event, now: now); now += 0.1 }
        send(.upsert(activity(DeviceBoard(devices: [pods])), alert: false))
        #expect(model.presentation == .dormant)
        send(.upsert(activity(DeviceBoard(devices: [pods], news: .connected(["pods"]))), alert: true))
        #expect(model.peek == IslandModel.devicesID)
        #expect(IslandLayout(notch: notch).geometry(for: model.presentation).height == notch.height + IslandLayout.devicePeekHeight)
        send(.upsert(activity(DeviceBoard(devices: [pods])), alert: false))
        #expect(model.peek == nil && model.presentation == .dormant)
        // It was no activity that came, so the island opens where it would have.
        send(.command(.expand))
        #expect(model.expansion.page == .home)
    }

    @Test func aClickOnThePopUpOpensThePage() {
        var model = IslandModel()
        _ = model.reduce(.upsert(activity(DeviceBoard(devices: [pods], news: .connected(["pods"]))), alert: true), now: Date())
        _ = model.reduce(.command(.expand), now: Date())
        #expect(model.expansion.page == .activity(IslandModel.devicesID))
    }

    @Test func thePageGrowsWithWhatItHas() {
        let mice = (1...7).map { ConnectedDevice(id: "\($0)", name: "Mouse", kind: .mouse, batteries: [DeviceBattery(.whole, 0.5)]) }
        func height(_ board: DeviceBoard) -> Double { IslandLayout.bodyHeight(for: .activity(IslandModel.devicesID), activity: activity(board)) }
        let one = height(DeviceBoard(devices: [pods]))
        #expect(one == IslandLayout.deviceRowHeight && height(DeviceBoard(devices: mice)) == 2 * one + IslandLayout.deviceRowGap)
        #expect(height(DeviceBoard(devices: [pods], listening: ListeningControl(device: "pods", modes: [.off, .adaptive], current: .off))) == one + IslandLayout.listeningRowHeight)
    }

    /// It is there for as long as something is connected, and would make a pair with anything.
    @Test func itMakesNoPairAndNoPiece() {
        let board = activity(DeviceBoard(devices: [pods], news: .connected(["pods"])))
        #expect(!board.canFloat && board.showsWhenClosed && !activity(DeviceBoard(devices: [pods])).showsWhenClosed)
        var store = ActivityStore()
        _ = store.upsert(board)
        _ = store.upsert(Activity(id: "tea", source: "timer", priority: .active, content: .timer(TimerContent(label: "Tea", duration: 60, endsAt: Date())), startedAt: Date()))
        #expect(store.duoPair == nil)
        #expect(board.part == .devices && PageLabel(page: .activity(board.id), activity: board).title == "Batteries")
    }
}
