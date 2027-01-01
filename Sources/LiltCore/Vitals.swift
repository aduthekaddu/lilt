import Foundation

/// How hot macOS says the Mac is. Its fans go up, then it slows the Mac down.
public enum Heat: Int, Comparable, Sendable, CaseIterable {
    case normal, warm, hot, critical

    public init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .normal
        case .fair: self = .warm
        case .serious: self = .hot
        case .critical: self = .critical
        @unknown default: self = .normal
        }
    }

    public static func < (a: Heat, b: Heat) -> Bool { a.rawValue < b.rawValue }

    public var words: String {
        switch self {
        case .normal: "Normal"
        case .warm: "Warm"
        case .hot: "Hot, slowed down"
        case .critical: "Too hot"
        }
    }
}

/// Whether macOS runs short of memory. The share in use says little: it fills what is free with files.
public enum MemoryPressure: Int, Sendable, CaseIterable {
    case normal, high, critical

    /// `kern.memorystatus_vm_pressure_level`.
    public init(level: Int32) {
        switch level {
        case 2: self = .high
        case 4: self = .critical
        default: self = .normal
        }
    }
}

/// What the battery and the power adapter report.
public struct PowerFacts: Equatable, Sendable {
    /// What the whole Mac draws, in watts.
    public var load: Double?
    /// Into the battery, or out of it when negative, in watts.
    public var battery: Double
    public var isPluggedIn: Bool
    /// How much of its first capacity the battery still holds, from 0 to 1.
    public var health: Double?
    public var cycles: Int?

    public init(load: Double? = nil, battery: Double, isPluggedIn: Bool, health: Double? = nil, cycles: Int? = nil) {
        self.load = load
        self.battery = battery
        self.isPluggedIn = isPluggedIn
        self.health = health
        self.cycles = cycles
    }
}

/// One look at the Mac, as the kernel gives it: levels, and counters that only grow.
public struct VitalsSample: Equatable, Sendable {
    /// A program, and what it has used since it started.
    public struct Process: Equatable, Sendable {
        /// Its executable, which says which app it belongs to.
        public var path: String
        public var cpuSeconds: Double
        public var memory: UInt64

        public init(path: String, cpuSeconds: Double, memory: UInt64) {
            self.path = path
            self.cpuSeconds = cpuSeconds
            self.memory = memory
        }
    }

    /// A process identifier is used again, so the start tells two apart.
    public struct ProcessKey: Hashable, Sendable {
        public var pid: Int32
        public var start: UInt64
        public init(pid: Int32, start: UInt64) { (self.pid, self.start) = (pid, start) }
    }

    /// Seconds on a clock that never goes back.
    public var time: TimeInterval
    /// Time the processor's cores have worked, and all the time they had, in ticks.
    public var busyTicks: UInt64
    public var totalTicks: UInt64
    public var cores: Int
    public var gpu: Double?
    public var memoryUsed: UInt64
    public var memoryTotal: UInt64
    public var swapUsed: UInt64
    public var pressure: MemoryPressure
    /// Nil when macOS did not tell.
    public var bytesIn: UInt64?
    public var bytesOut: UInt64?
    public var power: PowerFacts?
    public var heat: Heat
    public var processes: [ProcessKey: Process]

    public init(time: TimeInterval, busyTicks: UInt64, totalTicks: UInt64, cores: Int, gpu: Double? = nil, memoryUsed: UInt64, memoryTotal: UInt64,
                swapUsed: UInt64 = 0, pressure: MemoryPressure = .normal, bytesIn: UInt64? = 0, bytesOut: UInt64? = 0, power: PowerFacts? = nil,
                heat: Heat = .normal, processes: [ProcessKey: Process] = [:]) {
        self.time = time
        self.busyTicks = busyTicks
        self.totalTicks = totalTicks
        self.cores = cores
        self.gpu = gpu
        self.memoryUsed = memoryUsed
        self.memoryTotal = memoryTotal
        self.swapUsed = swapUsed
        self.pressure = pressure
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.power = power
        self.heat = heat
        self.processes = processes
    }
}

/// An app with all its helpers, or a program without an app.
public struct AppUse: Equatable, Sendable, Identifiable {
    /// The app's bundle, or the program's file.
    public var id: String
    /// The share of the whole Mac's processor, so the apps add up to the processor's own figure.
    public var cpu: Double
    public var memory: UInt64

    public var name: String {
        let file = (id as NSString).lastPathComponent
        return file.hasSuffix(".app") ? String(file.dropLast(4)) : file
    }

    public var isApp: Bool { id.hasSuffix(".app") }

    /// What the apps leave: macOS itself and the programs of other users, about which it tells nothing more.
    public static let system = "macOS"
    public var isSystem: Bool { id == Self.system }

    /// The outermost app in a path: a browser's many helpers are the browser.
    public static func owner(of path: String) -> String {
        guard let end = path.range(of: ".app/") else { return path }
        return String(path[..<end.lowerBound]) + ".app"
    }
}

/// What happened between two looks.
public struct VitalsReading: Equatable, Sendable {
    public var cpu: Double
    public var gpu: Double?
    public var memoryUsed: UInt64
    public var memoryTotal: UInt64
    public var swapUsed: UInt64
    public var pressure: MemoryPressure
    /// Bytes a second.
    public var download: Double
    public var upload: Double
    public var power: PowerFacts?
    public var heat: Heat
    public var apps: [AppUse]

    /// Nil when the two are too close together to say anything, or the counters went back.
    public init?(from before: VitalsSample, to now: VitalsSample) {
        let seconds = now.time - before.time
        guard seconds >= 0.05, now.totalTicks > before.totalTicks, now.busyTicks >= before.busyTicks else { return nil }
        cpu = min(1, Double(now.busyTicks - before.busyTicks) / Double(now.totalTicks - before.totalTicks))
        gpu = now.gpu
        memoryUsed = now.memoryUsed
        memoryTotal = now.memoryTotal
        swapUsed = now.swapUsed
        pressure = now.pressure
        // A network interface that went away takes its count with it.
        func rate(_ before: UInt64?, _ now: UInt64?) -> Double {
            guard let before, let now, now >= before else { return 0 }
            return Double(now - before) / seconds
        }
        download = rate(before.bytesIn, now.bytesIn)
        upload = rate(before.bytesOut, now.bytesOut)
        power = now.power
        heat = now.heat
        var apps: [String: AppUse] = [:]
        for (key, process) in now.processes {
            let id = AppUse.owner(of: process.path)
            let used = max(0, process.cpuSeconds - (before.processes[key]?.cpuSeconds ?? 0))
            apps[id, default: AppUse(id: id, cpu: 0, memory: 0)].cpu += min(1, used / seconds / Double(max(1, now.cores)))
            apps[id]?.memory += process.memory
        }
        self.apps = Array(apps.values) + [AppUse(id: AppUse.system, cpu: max(0, cpu - apps.values.reduce(0) { $0 + $1.cpu }), memory: 0)]
    }

    public var memoryShare: Double { memoryTotal == 0 ? 0 : min(1, Double(memoryUsed) / Double(memoryTotal)) }

    /// The apps that use the most of it, the greediest first.
    public func top(_ count: Int, by meter: VitalsMeter) -> [AppUse] {
        // Two equal ones keep their places from one second to the next.
        Array(apps.sorted { a, b in
            switch meter {
            case .memory where a.memory != b.memory: a.memory > b.memory
            case .cpu where a.cpu != b.cpu: a.cpu > b.cpu
            default: a.id < b.id
            }
        }.prefix(count))
    }
}

/// What the apps are ranked by.
public enum VitalsMeter: String, Sendable, CaseIterable {
    case cpu, memory
}

/// The last minute of one meter, oldest first.
public struct VitalsTrace: Equatable, Sendable {
    public static let capacity = 60
    public private(set) var values: [Double] = []

    public init(_ values: [Double] = []) { self.values = Array(values.suffix(Self.capacity)) }

    public mutating func add(_ value: Double) {
        if values.count == Self.capacity { values.removeFirst() }
        values.append(value)
    }

    /// The same values against the largest of them, for something without a limit, such as the network. Nothing
    /// is drawn taller than it is against `floor`, so a few bytes do not look like a download.
    public func scaled(floor: Double) -> [Double] {
        let top = max(floor, values.max() ?? 0)
        return values.map { $0 / top }
    }
}

/// What the open page shows. It starts empty each time: what happened while nobody looked is not known.
public struct VitalsLedger: Equatable, Sendable {
    public private(set) var reading: VitalsReading?
    public private(set) var cpu = VitalsTrace()
    public private(set) var gpu = VitalsTrace()
    public private(set) var memory = VitalsTrace()
    public private(set) var download = VitalsTrace()
    public private(set) var upload = VitalsTrace()
    /// How many readings there have been, so a line knows that it has a new point even at the same height.
    public private(set) var count = 0
    /// What this Mac has to show. The first look tells, and it is kept when the figures start again, so that
    /// nothing on the page moves when they come.
    public private(set) var hasGraphics = true
    public private(set) var hasBattery = true
    /// The newest looks, oldest first. A reading covers all of them, about three seconds: an app's share jumps
    /// about from one second to the next, and the ranking with it. All figures cover the same time, so the apps
    /// add up to the processor's meter.
    private var looks: [VitalsSample] = []

    /// Two looks this far apart leave a hole in the traces, so they start again.
    static let longestGap: TimeInterval = 5
    static let looksPerReading = 4

    public init() {}

    public mutating func startAgain() {
        let old = self
        self = VitalsLedger()
        (hasGraphics, hasBattery) = (old.hasGraphics, old.hasBattery)
    }

    public mutating func take(_ sample: VitalsSample) {
        if let last = looks.last, sample.time - last.time > Self.longestGap { startAgain() }
        (hasGraphics, hasBattery) = (sample.gpu != nil, sample.power != nil)
        // The first look, or a counter that went past its largest number and starts from 0.
        guard let first = looks.first, let last = looks.last, sample.totalTicks >= last.totalTicks, sample.busyTicks >= last.busyTicks else {
            looks = [sample]
            return
        }
        guard let next = VitalsReading(from: first, to: sample) else { return }
        looks = (looks + [sample]).suffix(Self.looksPerReading - 1)
        reading = next
        count += 1
        cpu.add(next.cpu)
        if let share = next.gpu { gpu.add(share) }
        memory.add(next.memoryShare)
        download.add(next.download)
        upload.add(next.upload)
    }
}

/// When a hot Mac is worth a peek: once as it gets hot and once more as it gets too hot, then not again until
/// it is back to normal.
public struct HeatWatch: Equatable, Sendable {
    private var said: Heat = .warm

    public init() {}

    public mutating func changed(to heat: Heat) -> Bool {
        if heat == .normal { said = .warm }
        guard heat > said else { return false }
        said = heat
        return true
    }
}

/// A number and its unit, which is set smaller.
public struct Quantity: Equatable, Sendable {
    public var number: String
    public var unit: String

    public var text: String { unit == "%" ? number + unit : "\(number) \(unit)" }

    public static func percent(_ share: Double) -> Quantity {
        Quantity(number: "\(Int((min(1, max(0, share)) * 100).rounded()))", unit: "%")
    }

    /// Memory, counted as Activity Monitor does: 1 GB is 1,024 MB.
    public static func memory(_ bytes: UInt64, locale: Locale = .current) -> Quantity {
        scaled(Double(bytes) / 1024, step: 1024, units: ["KB", "MB", "GB", "TB"], locale: locale, oneDecimalFrom: 2)
    }

    /// A network's speed, counted as Finder and providers do: 1 MB is 1,000 KB.
    public static func speed(_ bytesPerSecond: Double, locale: Locale = .current) -> Quantity {
        scaled(bytesPerSecond / 1000, step: 1000, units: ["KB/s", "MB/s", "GB/s"], locale: locale)
    }

    public static func watts(_ watts: Double, locale: Locale = .current) -> Quantity {
        Quantity(number: digits(abs(watts), locale), unit: "W")
    }

    /// `oneDecimalFrom`: units from this one on always have a decimal. A gigabyte of memory is a lot to round away.
    private static func scaled(_ value: Double, step: Double, units: [String], locale: Locale, oneDecimalFrom: Int = .max) -> Quantity {
        var value = value, unit = 0
        // 999.6 would be written as 1000.
        while value.rounded() >= step, unit < units.count - 1 { (value, unit) = (value / step, unit + 1) }
        return Quantity(number: unit == 0 ? "\(Int(value.rounded()))" : digits(value, locale, always: unit >= oneDecimalFrom), unit: units[unit])
    }

    /// One decimal below ten, none from there on, so a number is never wider than it is worth.
    private static func digits(_ value: Double, _ locale: Locale, always: Bool = false) -> String {
        let decimals = always || (value * 10).rounded() / 10 < 10 ? 1 : 0
        return value.formatted(.number.precision(.fractionLength(decimals)).grouping(.never).locale(locale))
    }
}

/// The one figure Lilt takes from the report of `system_profiler SPPowerDataType -json`.
public enum BatteryReport {
    public static func health(in report: Data) -> Double? {
        let parts = (try? JSONSerialization.jsonObject(with: report) as? [String: Any])?["SPPowerDataType"] as? [[String: Any]] ?? []
        for part in parts {
            guard let health = part["sppower_battery_health_info"] as? [String: Any],
                  let words = health["sppower_battery_health_maximum_capacity"] as? String,
                  let percent = Double(words.filter { $0.isNumber }), percent > 0 else { continue }
            return min(1, percent / 100)
        }
        return nil
    }
}
