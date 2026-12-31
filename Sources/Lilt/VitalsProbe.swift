import Darwin
import Foundation
import IOKit
import LiltCore

/// Reads the kernel's figures about the Mac. It does nothing by itself: `VitalsMonitor` asks once a second
/// while the page is open.
actor VitalsProbe {
    /// Each call to `mach_host_self` takes another reference to the port.
    private let host = mach_host_self()
    private let secondsPerTick: Double
    private var paths: [VitalsSample.ProcessKey: String] = [:]
    /// Asking takes a moment and the figure moves by a percent in months, so once a day is enough.
    private var health: (value: Double, read: Date)?
    private var isReadingHealth = false

    init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        secondsPerTick = Double(max(1, timebase.numer)) / Double(max(1, timebase.denom)) / 1e9
    }

    func look() -> VitalsSample {
        let ticks = processorTicks(), memory = memoryInUse(), network = Self.networkBytes()
        return VitalsSample(time: Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9,
                            busyTicks: ticks.busy, totalTicks: ticks.total, cores: ProcessInfo.processInfo.activeProcessorCount,
                            gpu: Self.graphics(), memoryUsed: memory, memoryTotal: ProcessInfo.processInfo.physicalMemory, swapUsed: Self.swap(),
                            pressure: MemoryPressure(level: Self.value(of: "kern.memorystatus_vm_pressure_level", as: Int32.self) ?? 1),
                            bytesIn: network.in, bytesOut: network.out, power: power(), heat: Heat(ProcessInfo.processInfo.thermalState),
                            processes: processes())
    }

    private func processorTicks() -> (busy: UInt64, total: UInt64) {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        let (user, system, idle, nice) = info.cpu_ticks
        let busy = UInt64(user) + UInt64(system) + UInt64(nice)
        return (busy, busy + UInt64(idle))
    }

    /// What Activity Monitor calls Memory Used: the apps' own, what the system holds, and what is compressed.
    private func memoryInUse() -> UInt64 {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let apps = UInt64(info.internal_page_count) - min(UInt64(info.internal_page_count), UInt64(info.purgeable_count))
        return (apps + UInt64(info.wire_count) + UInt64(info.compressor_page_count)) * UInt64(getpagesize())
    }

    private static func swap() -> UInt64 { value(of: "vm.swapusage", as: xsw_usage.self)?.xsu_used ?? 0 }

    private static func value<Value: BitwiseCopyable>(of name: String, as type: Value.Type) -> Value? {
        withUnsafeTemporaryAllocation(of: Value.self, capacity: 1) { buffer in
            var size = MemoryLayout<Value>.size
            guard sysctlbyname(name, buffer.baseAddress, &size, nil, 0) == 0, size == MemoryLayout<Value>.size else { return nil }
            return buffer[0]
        }
    }

    /// Everything through Wi-Fi, Ethernet and tethering. What goes through a VPN goes through one of these too,
    /// so its own interface is not counted.
    private static func networkBytes() -> (in: UInt64, out: UInt64) {
        var name = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&name, 6, nil, &size, nil, 0) == 0, size > 0 else { return (0, 0) }
        // An interface may join between the two calls.
        size += 1024
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 6, &bytes, &size, nil, 0) == 0 else { return (0, 0) }
        var total: (in: UInt64, out: UInt64) = (0, 0)
        bytes.withUnsafeBytes { buffer in
            var place = 0
            while place + MemoryLayout<if_msghdr>.size <= size {
                let header = buffer.loadUnaligned(fromByteOffset: place, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { return }
                if header.ifm_type == RTM_IFINFO2, place + MemoryLayout<if_msghdr2>.size <= size {
                    let message = buffer.loadUnaligned(fromByteOffset: place, as: if_msghdr2.self)
                    var letters = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                    if if_indextoname(UInt32(message.ifm_index), &letters) != nil {
                        let interface = String(decoding: letters.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                        if interface.hasPrefix("en") || interface.hasPrefix("pdp_ip") {
                            total.in += message.ifm_data.ifi_ibytes
                            total.out += message.ifm_data.ifi_obytes
                        }
                    }
                }
                place += Int(header.ifm_msglen)
            }
        }
        return total
    }

    /// The busiest graphics processor, or nil where none says how busy it is, as in a virtual machine.
    private static func graphics() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var busiest: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let facts = property("PerformanceStatistics", of: service) as? [String: Any],
                  let percent = (facts["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            busiest = max(busiest ?? 0, min(1, max(0, percent / 100)))
        }
        return busiest
    }

    private static func property(_ name: String, of service: io_service_t) -> Any? {
        IORegistryEntryCreateCFProperty(service, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// Nil on a Mac without a battery.
    private func power() -> PowerFacts? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        func number(_ name: String) -> NSNumber? { Self.property(name, of: service) as? NSNumber }
        guard let voltage = number("Voltage")?.doubleValue, let current = (number("InstantAmperage") ?? number("Amperage"))?.int64Value else { return nil }
        let battery = voltage * Double(current) / 1e6
        let isPluggedIn = number("ExternalConnected")?.boolValue ?? false
        let load = ((Self.property("PowerTelemetryData", of: service) as? [String: Any])?["SystemLoad"] as? NSNumber)?.doubleValue ?? 0
        readHealth()
        var share = health?.value
        if share == nil, let holds = number("NominalChargeCapacity")?.doubleValue, let first = number("DesignCapacity")?.doubleValue, first > 0 {
            share = min(1, holds / first)
        }
        return PowerFacts(load: load > 0 ? load / 1000 : (battery < 0 ? -battery : nil), battery: battery, isPluggedIn: isPluggedIn,
                          health: share, cycles: number("CycleCount")?.intValue)
    }

    /// The figure that System Settings shows. macOS works it out over weeks, so it differs from what the battery
    /// says at the moment, and only its own report has it.
    private func readHealth() {
        guard !isReadingHealth, health.map({ Date().timeIntervalSince($0.read) > 86_400 }) ?? true else { return }
        isReadingHealth = true
        Task.detached(priority: .utility) { [weak self] in
            let report = AppJump.run("/usr/sbin/system_profiler", ["SPPowerDataType", "-json"]) ?? ""
            await self?.took(health: BatteryReport.health(in: Data(report.utf8)))
        }
    }

    private func took(health value: Double?) {
        // Without an answer nobody asks again, and the battery's own figure stands.
        isReadingHealth = value == nil
        if let value { health = (value, Date()) }
    }

    /// Every program of the user. macOS gives no figures about the programs of others to an app without rights.
    private func processes() -> [VitalsSample.ProcessKey: VitalsSample.Process] {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var found: [VitalsSample.ProcessKey: VitalsSample.Process] = [:]
        var known: [VitalsSample.ProcessKey: String] = [:]
        for pid in pids.prefix(max(0, count)) where pid > 0 {
            var usage = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard result == 0 else { continue }
            let key = VitalsSample.ProcessKey(pid: pid, start: usage.ri_proc_start_abstime)
            guard let path = paths[key] ?? Self.path(of: pid) else { continue }
            known[key] = path
            found[key] = VitalsSample.Process(path: path, cpuSeconds: Double(usage.ri_user_time &+ usage.ri_system_time) * secondsPerTick,
                                              memory: usage.ri_phys_footprint)
        }
        paths = known
        return found
    }

    private static func path(of pid: pid_t) -> String? {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Int(4 * MAXPATHLEN)) { buffer in
            let length = proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count))
            return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
        }
    }
}
