import Darwin
import Foundation

/// On-demand snapshot of Lilt's own kernel resource footprint via `proc_pid_rusage`.
/// Called only while General Settings is on screen, adding zero idle wakeups.
struct ProcessHealthSnapshot: Equatable, Sendable {
    let timestamp: TimeInterval
    let physicalFootprintBytes: UInt64
    let cpuNanoseconds: UInt64
    let packageIdleWakeups: UInt64
    let interruptWakeups: UInt64

    var memoryMegabytes: Double {
        Double(physicalFootprintBytes) / (1024 * 1024)
    }

    static func capture() -> ProcessHealthSnapshot? {
        var info = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        guard rc == 0 else { return nil }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let numer = UInt64(max(1, timebase.numer))
        let denom = UInt64(max(1, timebase.denom))
        let totalTicks = info.ri_user_time &+ info.ri_system_time
        let cpuNs = (totalTicks / denom) &* numer + ((totalTicks % denom) &* numer) / denom
        return ProcessHealthSnapshot(
            timestamp: ProcessInfo.processInfo.systemUptime,
            physicalFootprintBytes: info.ri_phys_footprint,
            cpuNanoseconds: cpuNs,
            packageIdleWakeups: info.ri_pkg_idle_wkups,
            interruptWakeups: info.ri_interrupt_wkups
        )
    }
}

struct ProcessHealthRates: Equatable, Sendable {
    let memoryMB: Double
    let cpuPercent: Double
    let wakeupsPerSecond: Double

    static func compute(from previous: ProcessHealthSnapshot?, to current: ProcessHealthSnapshot) -> ProcessHealthRates {
        guard let previous else {
            return ProcessHealthRates(memoryMB: current.memoryMegabytes, cpuPercent: 0, wakeupsPerSecond: 0)
        }
        let dt = current.timestamp - previous.timestamp
        guard dt > 0.05 else {
            return ProcessHealthRates(memoryMB: current.memoryMegabytes, cpuPercent: 0, wakeupsPerSecond: 0)
        }
        let dCPU = current.cpuNanoseconds >= previous.cpuNanoseconds
            ? Double(current.cpuNanoseconds - previous.cpuNanoseconds) / 1_000_000_000
            : 0
        let dWakeups = current.packageIdleWakeups >= previous.packageIdleWakeups
            ? Double(current.packageIdleWakeups - previous.packageIdleWakeups)
            : 0
        return ProcessHealthRates(
            memoryMB: current.memoryMegabytes,
            cpuPercent: max(0, (dCPU / dt) * 100),
            wakeupsPerSecond: max(0, dWakeups / dt)
        )
    }
}
