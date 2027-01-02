import Foundation

// Batteries of the devices around the Mac. macOS tells about them in three places, and each of them knows something
// the others do not: the accessories of its power management, the sound devices, and the Bluetooth page of System
// Information. Everything here is a value; the app reads (`DeviceReader`) and shows.

/// One battery: a whole device, or a part of one that has its own.
public struct DeviceBattery: Equatable, Hashable, Sendable {
    public enum Part: Int, Comparable, Sendable, CaseIterable {
        case whole, left, right, `case`

        public static func < (one: Self, other: Self) -> Bool { one.rawValue < other.rawValue }
    }

    public var part: Part
    /// From 0 to 1.
    public var level: Double
    public var isCharging: Bool

    public init(_ part: Part, _ level: Double, isCharging: Bool = false) {
        self.part = part
        self.level = min(1, max(0, level))
        self.isCharging = isCharging
    }

    public var percent: Int { Int((level * 100).rounded()) }
    /// Low enough to do something about, unless somebody already does.
    public var isLow: Bool { level <= DeviceLedger.low && !isCharging }
}

/// What kind of thing it is, which decides its picture.
public enum DeviceKind: String, Sendable, CaseIterable {
    case mac, airPods, airPodsPro, airPodsMax, beats, headphones, speaker, mouse, keyboard, trackpad, gamepad, pencil, watch, phone, other

    /// macOS has a category for most accessories, and the name says more about Apple's own. `category` is one of
    /// IOKit's or of System Information's.
    public init(category: String?, name: String, isSound: Bool = false) {
        let name = name.lowercased(), category = category?.lowercased() ?? ""
        func says(_ words: String...) -> Bool { words.contains(where: name.contains) }
        if says("airpods") {
            self = says("max") ? .airPodsMax : says("pro") ? .airPodsPro : .airPods
        } else if says("beats", "powerbeats") {
            self = .beats
        } else {
            self = switch category {
            case "mouse": .mouse
            case "keyboard": .keyboard
            case "trackpad": .trackpad
            case "game controller", "gamepad": .gamepad
            case "pencil": .pencil
            case "watch": .watch
            case "phone", "mobilephone", "smartphone": .phone
            case "speaker", "loudspeaker", "portable audio": .speaker
            case "headphone", "headphones", "headset", "hearingaid", "audio battery case", "handsfree": .headphones
            default:
                says("mouse") ? .mouse : says("keyboard", "keys") ? .keyboard : says("trackpad") ? .trackpad
                    : says("controller", "dualsense", "dualshock", "joy-con") ? .gamepad
                    : says("speaker", "soundlink", "flip", "boom", "charge") ? .speaker : isSound ? .headphones : .other
            }
        }
    }

    public var symbol: String {
        switch self {
        case .mac: "laptopcomputer"
        case .airPods: "airpods"
        case .airPodsPro: "airpodspro"
        case .airPodsMax: "airpodsmax"
        case .beats: "beats.headphones"
        case .headphones: "headphones"
        case .speaker: "hifispeaker.fill"
        case .mouse: "magicmouse.fill"
        case .keyboard: "keyboard.fill"
        case .trackpad: "rectangle.and.hand.point.up.left.fill"
        case .gamepad: "gamecontroller.fill"
        case .pencil: "applepencil"
        case .watch: "applewatch"
        case .phone: "iphone"
        case .other: "wave.3.right"
        }
    }

    /// The picture of one of its parts.
    public func symbol(of part: DeviceBattery.Part) -> String {
        switch (part, self) {
        case (.whole, _): symbol
        case (.left, .airPodsPro): "airpodpro.left"
        case (.right, .airPodsPro): "airpodpro.right"
        case (.case, .airPodsPro): "airpodspro.chargingcase.wireless.fill"
        case (.left, .airPods): "airpod.left"
        case (.right, .airPods): "airpod.right"
        case (.case, .airPods): "airpods.chargingcase.fill"
        case (.left, _): "l.circle"
        case (.right, _): "r.circle"
        case (.case, _): "case.fill"
        }
    }
}

/// A device that is connected now.
public struct ConnectedDevice: Equatable, Sendable, Identifiable {
    /// Its Bluetooth address where macOS gives one, otherwise its name.
    public var id: String
    public var name: String
    public var kind: DeviceKind
    /// In the order of the parts. Empty while no level is known, which for some devices is always.
    public var batteries: [DeviceBattery]
    /// Core Audio's number for it, if sound can go there.
    public var output: UInt32?

    public init(id: String, name: String, kind: DeviceKind, batteries: [DeviceBattery] = [], output: UInt32? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.batteries = batteries.sorted { $0.part < $1.part }
        self.output = output
    }

    /// The battery that ends first. Of earbuds that is a bud, as the case can wait.
    public var lowest: DeviceBattery? {
        (batteries.filter { $0.part != .case }.min { $0.level < $1.level }) ?? batteries.first
    }

    /// Its name without whose it is, as macOS puts that in front: "Sam’s Magic Mouse". The others around are the same
    /// person's. Nor does a keyboard say which keys it has, as Apple's do: "Magic Keyboard with Touch ID".
    public var shortName: String {
        var short = name[...]
        for mark in ["’s ", "'s "] {
            if let cut = short.range(of: mark), cut.upperBound != short.endIndex { short = short[cut.upperBound...] }
        }
        if short.hasPrefix("Magic Keyboard with ") { short = "Magic Keyboard" }
        return String(short)
    }

    /// "Left 80 percent, case 40 percent and charging", for VoiceOver.
    public var spokenBatteries: String {
        guard !batteries.isEmpty else { return "battery level not known" }
        return batteries.map { battery in
            let part = switch battery.part {
            case .whole: ""
            case .left: "left "
            case .right: "right "
            case .case: "case "
            }
            return "\(part)\(battery.percent) percent\(battery.isCharging ? " and charging" : "")"
        }.joined(separator: ", ")
    }
}

// MARK: - What macOS says

/// What was read at one moment. Any program of the user can add an accessory, so nothing in here is trusted to be short,
/// clean or in range.
public struct DeviceReadings: Equatable, Sendable {
    /// One entry of IOKit's accessories. Earbuds have three, with the same group.
    public struct Accessory: Equatable, Sendable {
        public var address: String?, group: String, name: String, category: String?
        public var battery: DeviceBattery

        /// Nil for a battery of the Mac's own, and for one without a level.
        public init?(_ description: [String: Any]) {
            func text(_ key: String) -> String? { (description[key] as? String).flatMap(DeviceReadings.clean) }
            func number(_ key: String) -> Double? { (description[key] as? NSNumber)?.doubleValue }
            guard text("Type") == "Accessory Source", description["Is Present"] as? Bool != false, let name = text("Name"),
                  let level = number("Current Capacity"), level.isFinite, level >= 0 else { return nil }
            let most = number("Max Capacity") ?? 100
            guard most.isFinite, most > 0 else { return nil }
            let own = text("Accessory Identifier"), shared = text("Group Identifier")
            address = [shared, own].compactMap { $0.flatMap(DeviceReadings.address) }.first
            group = address ?? shared ?? own ?? name
            self.name = name
            category = text("Accessory Category")
            let part: DeviceBattery.Part = switch text("Part Identifier") {
            case "Left": .left
            case "Right": .right
            case "Case": .case
            default: .whole
            }
            battery = DeviceBattery(part, level / most, isCharging: description["Is Charging"] as? Bool ?? false)
        }
    }

    /// A Bluetooth device that sound can go to.
    public struct Sound: Equatable, Sendable {
        public var output: UInt32, name: String, address: String?

        /// `uid` is Core Audio's, such as "AC-DE-48-00-11-22:output".
        public init?(output: UInt32, name: String, uid: String?) {
            guard let name = DeviceReadings.clean(name) else { return nil }
            (self.output, self.name, address) = (output, name, uid.flatMap(DeviceReadings.address))
        }
    }

    /// A device on the Bluetooth page of System Information, the only place that tells the level of some headsets. macOS
    /// does not tell when this page changes, so it adds to what the others know and names no device of its own.
    public struct Listed: Equatable, Sendable {
        public var address: String?, name: String, category: String?
        public var batteries: [DeviceBattery]

        public init(address: String?, name: String, category: String?, batteries: [DeviceBattery]) {
            (self.address, self.name, self.category, self.batteries) = (address, name, category, batteries)
        }
    }

    public var accessories: [Accessory]
    public var sounds: [Sound]
    public var listed: [Listed]

    public init(accessories: [Accessory] = [], sounds: [Sound] = [], listed: [Listed] = []) {
        self.accessories = accessories
        self.sounds = sounds
        self.listed = listed
    }

    /// The connected devices in what `system_profiler -json SPBluetoothDataType` prints.
    public static func listed(in data: Data) -> [Listed] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let pages = root["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
        return pages.flatMap { $0["device_connected"] as? [[String: Any]] ?? [] }.flatMap { entry in
            entry.compactMap { name, value -> Listed? in
                guard let name = clean(name), let facts = value as? [String: Any] else { return nil }
                func level(_ key: String) -> Double? {
                    (facts["device_batteryLevel" + key] as? String).flatMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: " %"))) }.flatMap { (0...100).contains($0) ? $0 / 100 : nil }
                }
                let batteries = [("Main", DeviceBattery.Part.whole), ("Left", .left), ("Right", .right), ("Case", .case)].compactMap { key, part in level(key).map { DeviceBattery(part, $0) } }
                return Listed(address: (facts["device_address"] as? String).flatMap(address), name: name, category: facts["device_minorType"] as? String, batteries: batteries)
            }
        }
    }

    /// The twelve digits of a Bluetooth address at the start of `text`: six pairs, with the same mark between all of them
    /// or none. Other numbers that macOS gives a device are longer, or cut elsewhere.
    static func address(_ text: String) -> String? {
        let text = Array(text.lowercased().utf8), isHex = { (byte: UInt8) in (48...57).contains(byte) || (97...102).contains(byte) }
        let mark = text.count > 2 && (text[2] == UInt8(ascii: ":") || text[2] == UInt8(ascii: "-")) ? text[2] : nil
        let step = mark == nil ? 2 : 3, length = 6 * step - (mark == nil ? 0 : 1)
        guard text.count >= length, text.count == length || !isHex(text[length]) else { return nil }
        var digits: [UInt8] = []
        for pair in 0..<6 {
            let start = pair * step
            guard isHex(text[start]), isHex(text[start + 1]), mark == nil || pair == 5 || text[start + 2] == mark else { return nil }
            digits += text[start...start + 1]
        }
        return String(decoding: digits, as: UTF8.self)
    }

    /// A name as the island shows it: on one line, without what cannot be seen, and not endless.
    static func clean(_ text: String) -> String? {
        let name = CommandReply.printable(text, upTo: 64).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// Every device that is connected, each of them once. Those that play sound come first, and then by name, so a device
    /// keeps its place while its level changes.
    public var devices: [ConnectedDevice] {
        var found: [ConnectedDevice] = []
        func place(_ address: String?, _ name: String) -> Int? {
            found.firstIndex { $0.id == address } ?? found.firstIndex { $0.name == name && (address == nil || DeviceReadings.address($0.id) == nil) }
        }
        for accessory in accessories {
            let index = found.firstIndex { $0.id == accessory.group }
            if let index {
                // One that is told twice, such as the whole beside its parts, counts once.
                if !found[index].batteries.contains(where: { $0.part == accessory.battery.part }) { found[index].batteries.append(accessory.battery) }
            } else {
                found.append(ConnectedDevice(id: accessory.group, name: accessory.name, kind: DeviceKind(category: accessory.category, name: accessory.name), batteries: [accessory.battery]))
            }
        }
        for sound in sounds {
            if let index = place(sound.address, sound.name) {
                if found[index].output == nil { found[index].output = sound.output }
            } else {
                found.append(ConnectedDevice(id: sound.address ?? sound.name, name: sound.name, kind: DeviceKind(category: nil, name: sound.name, isSound: true), output: sound.output))
            }
        }
        for entry in listed {
            if let index = place(entry.address, entry.name) {
                if found[index].batteries.isEmpty { found[index].batteries = entry.batteries }
                if found[index].kind == .headphones || found[index].kind == .other { found[index].kind = DeviceKind(category: entry.category, name: entry.name, isSound: found[index].output != nil) }
            }
        }
        return found.map { device in
            // Parts say more than the whole they make up.
            let parts = device.batteries.filter { $0.part != .whole }
            return ConnectedDevice(id: device.id, name: device.name, kind: device.kind, batteries: parts.isEmpty ? device.batteries : parts, output: device.output)
        }
        .sorted { ($0.output == nil ? 1 : 0, $0.name.lowercased(), $0.id) < ($1.output == nil ? 1 : 0, $1.name.lowercased(), $1.id) }
    }
}

// MARK: - What is news

/// What the island shows of the devices.
public struct DeviceBoard: Equatable, Sendable {
    /// What the pop-up is about, for as long as it is up.
    public enum News: Equatable, Sendable {
        /// Several that came together are one piece of news.
        case connected([ConnectedDevice.ID])
        case low(ConnectedDevice.ID, DeviceBattery.Part)
    }

    /// A ring of the pop-up. It has no level while macOS knows none.
    public struct Ring: Equatable, Sendable {
        public var symbol: String, battery: DeviceBattery?

        public init(symbol: String, battery: DeviceBattery? = nil) {
            self.symbol = symbol
            self.battery = battery
        }
    }

    public var devices: [ConnectedDevice]
    public var news: News?
    /// The Mac's own battery, while the page shows. Nil on a Mac without one.
    public var mac: DeviceBattery?
    /// Where sound goes now, by Core Audio's number.
    public var output: UInt32?
    /// How much of the outside the headphones let in, where macOS lets Lilt see and set it.
    public var listening: ListeningControl?

    public init(devices: [ConnectedDevice] = [], news: News? = nil, mac: DeviceBattery? = nil, output: UInt32? = nil, listening: ListeningControl? = nil) {
        self.devices = devices
        self.news = news
        self.mac = mac
        self.output = output
        self.listening = listening
    }

    // MARK: - The pop-up

    /// The devices the pop-up is about, in the page's order. Those that have gone since are left out.
    public var fronts: [ConnectedDevice] {
        switch news {
        case .connected(let ids): devices.filter { ids.contains($0.id) }
        case .low(let id, _): devices.filter { $0.id == id }
        case nil: []
        }
    }

    /// Every battery of one device, or the one that ends first of each of several.
    public var rings: [Ring] {
        let fronts = fronts
        guard fronts.count == 1 else { return fronts.prefix(Self.mostRings).map { Ring(symbol: $0.kind.symbol, battery: $0.lowest) } }
        let device = fronts[0]
        return device.batteries.isEmpty ? [Ring(symbol: device.kind.symbol)] : device.batteries.map { Ring(symbol: device.kind.symbol(of: $0.part), battery: $0) }
    }

    public static let mostRings = 4

    /// What the closed island shows beside the notch: the battery that is low, or the one that ends first.
    public var frontBattery: DeviceBattery? {
        if case .low(_, let part)? = news, let battery = fronts.first?.batteries.first(where: { $0.part == part }) { return battery }
        return fronts.compactMap(\.lowest).min { $0.level < $1.level }
    }

    /// The words of the pop-up.
    public var words: (title: String, detail: String) {
        let fronts = fronts
        guard let first = fronts.first else { return ("Batteries", "") }
        if case .low(_, let part)? = news {
            return (first.shortName + (part == .case ? " case" : ""), frontBattery.map { "\($0.percent)% left" } ?? "Almost empty")
        }
        guard fronts.count == 1 else { return ("\(fronts.count) devices connected", fronts.map(\.shortName).joined(separator: ", ")) }
        return (first.shortName, first.output != nil && first.output == output ? "Connected, sound plays here" : "Connected")
    }

    /// The pop-up in one line, for the header of the open island.
    public var headline: String {
        guard let first = fronts.first else { return "Batteries" }
        if case .low? = news { return "\(words.title) has \(words.detail)" }
        return fronts.count == 1 ? "\(first.shortName) connected" : words.title
    }

    public var spoken: String {
        let words = words
        guard !fronts.isEmpty else { return words.title }
        let levels = fronts.map { (fronts.count > 1 ? "\($0.shortName) " : "") + $0.spokenBatteries }
        return ([words.title, words.detail] + levels).joined(separator: ", ")
    }

    // MARK: - The page

    /// How many rings stand beside each other, and in how many rows.
    public static let ringsInRow = 6, mostRows = 2

    /// The devices in rows, the Mac first. The batteries of one stay together. `left` is how many have no place.
    public var rows: (devices: [[ConnectedDevice]], left: Int) {
        let all = (mac.map { [ConnectedDevice(id: "mac", name: "This Mac", kind: .mac, batteries: [$0])] } ?? []) + devices
        func width(_ device: ConnectedDevice) -> Int { max(1, device.batteries.count) }
        var rows: [[ConnectedDevice]] = [[]], used = 0
        for (index, device) in all.enumerated() {
            if used + width(device) > Self.ringsInRow, used > 0 {
                guard rows.count < Self.mostRows else {
                    // Their number takes the place of a ring.
                    var left = all.count - index
                    while used >= Self.ringsInRow, let last = rows[rows.count - 1].popLast() { (used, left) = (used - width(last), left + 1) }
                    return (rows, left)
                }
                rows.append([])
                used = 0
            }
            rows[rows.count - 1].append(device)
            used += width(device)
        }
        return (rows, 0)
    }
}

/// How much of the outside headphones let in.
public enum ListeningMode: String, Sendable, CaseIterable {
    case off, transparency, adaptive, noiseCancellation

    /// macOS's own name for it, such as "AVOutputDeviceBluetoothListeningModeActiveNoiseCancellation".
    public init?(system: String) {
        guard let mark = system.range(of: "ListeningMode") else { return nil }
        switch system[mark.upperBound...] {
        case "Normal": self = .off
        case "AudioTransparency": self = .transparency
        case "ActiveNoiseCancellation": self = .noiseCancellation
        case "Automatic": self = .adaptive
        default: return nil
        }
    }

    public var title: String {
        switch self {
        case .off: "Off"
        case .transparency: "Transparency"
        case .adaptive: "Adaptive"
        case .noiseCancellation: "Noise Cancellation"
        }
    }
}

public struct ListeningControl: Equatable, Sendable {
    public var device: ConnectedDevice.ID
    /// Those the headphones have, in the order of `ListeningMode`.
    public var modes: [ListeningMode]
    public var current: ListeningMode

    /// Nil unless there is something to choose.
    public init?(device: ConnectedDevice.ID, modes: [ListeningMode], current: ListeningMode?) {
        let modes = ListeningMode.allCases.filter(modes.contains)
        guard modes.count > 1, let current, modes.contains(current) else { return nil }
        (self.device, self.modes, self.current) = (device, modes, current)
    }
}

/// Decides what about the devices is worth a pop-up. macOS tells of every change, and most are none: levels move,
/// a case closes, and after a wake everything connects again.
public struct DeviceLedger: Sendable {
    /// At or below this a battery is low, and news once. It is news again after it has been `recovery` above.
    public static let low = 0.20, recovery = 0.05
    /// A device that was away for less than this much of the time the Mac was awake was not really gone.
    public static let absence: TimeInterval = 15
    /// The levels of a device come a moment after it. Its pop-up waits for them, but not longer than this.
    public static let patience: TimeInterval = 1.5
    /// Those of two buds and a case come one by one, so the first does not go without the others.
    public static let settling: TimeInterval = 0.4

    private struct Battery: Hashable, Sendable { var device: ConnectedDevice.ID, part: DeviceBattery.Part }
    private struct Arrival: Equatable, Sendable { var since: TimeInterval, changed: TimeInterval, batteries: Int }

    public private(set) var devices: [ConnectedDevice] = []
    /// What was there when Lilt started is no news.
    private var hasLooked = false
    /// The devices that are gone, and when they were last there.
    private var gone: [(device: ConnectedDevice, at: TimeInterval)] = []
    /// When each device was announced.
    private var announced: [ConnectedDevice.ID: TimeInterval] = [:]
    private var arriving: [ConnectedDevice.ID: Arrival] = [:]
    /// Batteries that were said to be low and have not recovered.
    private var warned: Set<Battery> = []

    public init() {}

    /// Takes what is connected now and returns what is new about it. Times are seconds the Mac was awake, and only go
    /// forward. Call it again at `wakeUp`.
    public mutating func take(_ now: [ConnectedDevice], at time: TimeInterval) -> [DeviceBoard.News] {
        let before = Set(devices.map(\.id)), after = Set(now.map(\.id))
        for device in devices where !after.contains(device.id) {
            gone.append((device, time))
            arriving[device.id] = nil
        }
        devices = now
        gone.removeAll { time - $0.at >= Self.absence }
        announced = announced.filter { time - $0.value < Self.absence }
        defer { hasLooked = true }
        var came: [ConnectedDevice.ID] = [], news: [DeviceBoard.News] = []
        for device in now {
            if !before.contains(device.id), hasLooked, !gone.contains(where: { $0.device.id == device.id }) {
                arriving[device.id] = Arrival(since: time, changed: time, batteries: device.batteries.count)
            }
            gone.removeAll { $0.device.id == device.id }
            // Its first pop-up shows the levels anyway.
            let isNew = !hasLooked || arriving[device.id] != nil
            if var arrival = arriving[device.id] {
                if arrival.batteries != device.batteries.count { (arrival.batteries, arrival.changed) = (device.batteries.count, time) }
                let isReady = time - arrival.since >= Self.patience || (arrival.batteries > 0 && time - arrival.changed >= Self.settling)
                arriving[device.id] = isReady ? nil : arrival
                if isReady {
                    came.append(device.id)
                    announced[device.id] = time
                }
            }
            let low = lowBatteries(of: device)
            if !isNew { news += low.map { .low(device.id, $0) } }
        }
        return came.isEmpty ? news : [.connected(came)] + news
    }

    /// The batteries of a device that have become low since the last look: a bud, its case, or both.
    private mutating func lowBatteries(of device: ConnectedDevice) -> [DeviceBattery.Part] {
        var found: [DeviceBattery.Part] = []
        for battery in device.batteries {
            let key = Battery(device: device.id, part: battery.part)
            if battery.level > Self.low + Self.recovery { warned.remove(key) }
            guard battery.isLow, warned.insert(key).inserted else { continue }
            // Two buds run down together, so the second says nothing new.
            let other: DeviceBattery.Part? = battery.part == .left ? .right : battery.part == .right ? .left : nil
            if let other, warned.contains(Battery(device: device.id, part: other)) { continue }
            found.append(battery.part)
        }
        return found
    }

    /// When `take` has to be called again though nothing changed.
    public var wakeUp: TimeInterval? {
        arriving.values.map { min($0.since + Self.patience, $0.batteries > 0 ? $0.changed + Self.settling : .infinity) }.min()
    }

    /// Whether the pop-up of its connection is up, or will be: then nobody else needs to say that sound goes there.
    /// Core Audio can tell of a device before this has looked.
    public func announces(_ sound: DeviceReadings.Sound, at time: TimeInterval) -> Bool {
        func isIt(_ device: ConnectedDevice) -> Bool {
            if device.output == sound.output || device.id == sound.address { return true }
            // Two headsets of one make have the same name, so it counts only where an address is missing.
            return device.name == sound.name && (sound.address == nil || DeviceReadings.address(device.id) == nil)
        }
        if let device = devices.first(where: isIt) { return arriving[device.id] != nil || announced[device.id] != nil }
        return hasLooked && !gone.contains { isIt($0.device) && time - $0.at < Self.absence }
    }
}
