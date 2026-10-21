import Darwin
import Foundation

/// Per-process resource counters from proc_pid_rusage, sampled as deltas.
/// Energy comes from the Apple silicon energy model (ri_energy_nj) and is the same
/// source Activity Monitor's Energy Impact builds on.
struct RusageSnapshot {
    let time: Double
    let cpuNanos: UInt64
    let idleWakeups: UInt64
    let interruptWakeups: UInt64
    let energyNanojoules: UInt64
    let footprintBytes: UInt64

    static func read(pid: pid_t) -> RusageSnapshot? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { pointer -> Int32 in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        guard result == 0 else { return nil }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let cpuTicks = info.ri_user_time + info.ri_system_time
        let cpuNanos = cpuTicks * UInt64(timebase.numer) / UInt64(timebase.denom)
        return RusageSnapshot(time: Clock.now(), cpuNanos: cpuNanos, idleWakeups: info.ri_pkg_idle_wkups,
                              interruptWakeups: info.ri_interrupt_wkups, energyNanojoules: info.ri_energy_nj,
                              footprintBytes: info.ri_phys_footprint)
    }
}

enum RusageSampler {
    /// Prints one CSV row per interval and a summary line per pid. Returns false, after saying why
    /// on stderr, when a pid could not be read for the whole window or the CSV could not be
    /// written, so the caller can fail instead of reporting a measurement it does not have.
    static func run(pids: [pid_t], seconds: Double, interval: Double, label: String, csvPath: String?) -> Bool {
        var ok = true
        var previous: [pid_t: RusageSnapshot] = [:]
        for pid in pids { previous[pid] = RusageSnapshot.read(pid: pid) }
        let first = previous
        var rows = ["label,pid,t,cpu_percent,idle_wakeups_per_s,interrupt_wakeups_per_s,power_mw,footprint_mb"]
        let start = Clock.now()
        var tick = 1
        while Clock.now() - start < seconds {
            Clock.sleep(until: start + Double(tick) * interval)
            tick += 1
            for pid in pids {
                guard let now = RusageSnapshot.read(pid: pid), let before = previous[pid] else { continue }
                let dt = now.time - before.time
                let cpu = Double(now.cpuNanos &- before.cpuNanos) / (dt * 1e9) * 100
                let idle = Double(now.idleWakeups &- before.idleWakeups) / dt
                let intr = Double(now.interruptWakeups &- before.interruptWakeups) / dt
                let power = Double(now.energyNanojoules &- before.energyNanojoules) / dt / 1e6
                rows.append(String(format: "%@,%d,%.2f,%.4f,%.2f,%.2f,%.3f,%.1f", label, pid, now.time - start, cpu, idle, intr, power, Double(now.footprintBytes) / 1048576))
                previous[pid] = now
            }
        }
        for pid in pids {
            guard let a = first[pid], let b = previous[pid], b.time > a.time else {
                print("\(label) pid=\(pid): unreadable")
                FileHandle.standardError.write("rusage: pid \(pid) could not be sampled\n".data(using: .utf8)!)
                ok = false
                continue
            }
            let dt = b.time - a.time
            print(String(format: "%@ pid=%d over %.0fs: cpu %.3f%%, idle wakeups %.2f/s, interrupt wakeups %.2f/s, power %.3f mW, footprint %.1f MB",
                         label, pid, dt, Double(b.cpuNanos &- a.cpuNanos) / (dt * 1e9) * 100,
                         Double(b.idleWakeups &- a.idleWakeups) / dt, Double(b.interruptWakeups &- a.interruptWakeups) / dt,
                         Double(b.energyNanojoules &- a.energyNanojoules) / dt / 1e6, Double(b.footprintBytes) / 1048576))
        }
        if let csvPath {
            do {
                try (rows.joined(separator: "\n") + "\n").write(toFile: csvPath, atomically: true, encoding: .utf8)
            } catch {
                FileHandle.standardError.write("rusage: cannot write \(csvPath): \(error.localizedDescription)\n".data(using: .utf8)!)
                ok = false
            }
        }
        return ok
    }
}
