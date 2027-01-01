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
    /// What one pid's sampling achieved: its first and last good reading, and the reads that failed.
    struct Coverage {
        var first: RusageSnapshot?
        var last: RusageSnapshot?
        var failedReads = 0
        /// Seconds into the window of the first failed read.
        var firstFailure: Double?
        /// Set when the counters went backwards: the pid now names another process.
        var replacedAt: Double?
        /// Whether the window's last scheduled read failed and so did a retry after the window:
        /// the process exited (or stopped answering) before the window ended.
        var unreadableAtEnd = false
        /// Whether the most recent read failed (bookkeeping for `unreadableAtEnd`).
        var lastReadFailed = false
    }

    /// Why `coverage` is not a measurement of the whole `seconds` window, or nil when it is. One
    /// missed interval is allowed (a single slow or failed read); anything more, a pid that was
    /// replaced, or good readings spanning less than the window minus one interval, fails.
    ///
    /// A process that exits mid-window fails however good its earlier readings were: every read
    /// after the exit fails, so an exit before the last interval costs two or more reads (and
    /// coverage), and an exit during the last interval leaves the final read and its retry failing
    /// (`unreadableAtEnd`). Exercised by `RusageCoverageTests` in tools/probe/Tests.
    static func problem(with coverage: Coverage, seconds: Double, interval: Double) -> String? {
        let failure = coverage.firstFailure.map { String(format: ", first failed read at t=%.1f s", $0) } ?? ""
        if let replacedAt = coverage.replacedAt {
            return String(format: "counters went backwards at t=%.1f s: the process exited and its pid was reused", replacedAt)
        }
        guard let first = coverage.first, let last = coverage.last, last.time > first.time else {
            return "no two readings (\(coverage.failedReads) failed reads\(failure))"
        }
        if coverage.unreadableAtEnd {
            return String(format: "the process stopped answering before the window ended (last good reading at t=%.1f s)%@: it exited",
                          last.time - first.time, failure)
        }
        let covered = last.time - first.time
        // Sleeps only ever overshoot, so a little slack covers rounding, never a missing interval.
        let required = max(0, seconds - interval) - 0.05 * interval
        if coverage.failedReads > 1 {
            return String(format: "%d reads failed%@, but at most one interval (%.1f s) may be missed; readings cover %.1f s of the %.1f s window",
                          coverage.failedReads, failure, interval, covered, seconds)
        }
        if covered < required {
            return String(format: "readings cover only %.1f s of the %.1f s window%@", covered, seconds, failure)
        }
        return nil
    }

    /// Prints one CSV row per interval and a summary line per pid. Returns false, after saying why
    /// on stderr, when a pid's readings do not cover the window (see `problem(with:)`) or the CSV
    /// could not be written, so the caller can fail instead of reporting a measurement it does not have.
    static func run(pids: [pid_t], seconds: Double, interval: Double, label: String, csvPath: String?) -> Bool {
        var ok = true
        var coverage: [pid_t: Coverage] = [:]
        let start = Clock.now()
        for pid in pids {
            var track = Coverage()
            if let snapshot = RusageSnapshot.read(pid: pid) {
                track.first = snapshot
                track.last = snapshot
            } else {
                track.failedReads = 1
                track.firstFailure = 0
            }
            coverage[pid] = track
        }
        var rows = ["label,pid,t,cpu_percent,idle_wakeups_per_s,interrupt_wakeups_per_s,power_mw,footprint_mb"]
        var tick = 1
        while Clock.now() - start < seconds {
            Clock.sleep(until: start + Double(tick) * interval)
            tick += 1
            for pid in pids {
                guard var track = coverage[pid], track.replacedAt == nil else { continue }
                defer { coverage[pid] = track }
                guard let now = RusageSnapshot.read(pid: pid) else {
                    track.lastReadFailed = true
                    track.failedReads += 1
                    if track.firstFailure == nil { track.firstFailure = Clock.now() - start }
                    continue
                }
                track.lastReadFailed = false
                guard let before = track.last else {
                    // The first reading failed; the window starts here, one interval late.
                    track.first = now
                    track.last = now
                    continue
                }
                if now.cpuNanos < before.cpuNanos || now.energyNanojoules < before.energyNanojoules
                    || now.idleWakeups < before.idleWakeups || now.interruptWakeups < before.interruptWakeups {
                    track.replacedAt = now.time - start
                    continue
                }
                let dt = now.time - before.time
                let cpu = Double(now.cpuNanos - before.cpuNanos) / (dt * 1e9) * 100
                let idle = Double(now.idleWakeups - before.idleWakeups) / dt
                let intr = Double(now.interruptWakeups - before.interruptWakeups) / dt
                let power = Double(now.energyNanojoules - before.energyNanojoules) / dt / 1e6
                rows.append(String(format: "%@,%d,%.2f,%.4f,%.2f,%.2f,%.3f,%.1f", label, pid, now.time - start, cpu, idle, intr, power, Double(now.footprintBytes) / 1048576))
                track.last = now
            }
        }
        // A last read that failed gets one retry: a process that exited stays unreadable.
        for pid in pids where coverage[pid]?.lastReadFailed == true && coverage[pid]?.replacedAt == nil {
            usleep(UInt32(min(interval, 1) * 500_000))
            if RusageSnapshot.read(pid: pid) == nil { coverage[pid]?.unreadableAtEnd = true }
        }
        for pid in pids {
            let track = coverage[pid] ?? Coverage()
            if let problem = problem(with: track, seconds: seconds, interval: interval) {
                print("\(label) pid=\(pid): incomplete: \(problem)")
                FileHandle.standardError.write("rusage: pid \(pid): \(problem)\n".data(using: .utf8)!)
                ok = false
                continue
            }
            guard let a = track.first, let b = track.last else { continue }
            let dt = b.time - a.time
            print(String(format: "%@ pid=%d over %.0fs: cpu %.3f%%, idle wakeups %.2f/s, interrupt wakeups %.2f/s, power %.3f mW, footprint %.1f MB",
                         label, pid, dt, Double(b.cpuNanos - a.cpuNanos) / (dt * 1e9) * 100,
                         Double(b.idleWakeups - a.idleWakeups) / dt, Double(b.interruptWakeups - a.interruptWakeups) / dt,
                         Double(b.energyNanojoules - a.energyNanojoules) / dt / 1e6, Double(b.footprintBytes) / 1048576))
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
