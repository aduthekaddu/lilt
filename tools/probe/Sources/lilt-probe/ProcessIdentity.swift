import Darwin
import Foundation

/// A process as the kernel identifies it: its pid, start time and executable. A pid can be
/// reused once its process exits; the start time cannot, so the pair names one process.
struct ProcessIdentity: Equatable {
    let pid: pid_t
    /// "<seconds>.<microseconds>" since 1970, from the kernel's `pbi_start_tvsec` and
    /// `pbi_start_tvusec`, so callers can compare it as text.
    let start: String
    let executable: String

    static func read(_ pid: pid_t) -> ProcessIdentity? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let start = "\(info.pbi_start_tvsec).\(String(format: "%06llu", info.pbi_start_tvusec))"
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        let executable = length > 0 ? String(cString: path) : ""
        return ProcessIdentity(pid: pid, start: start, executable: executable)
    }
}
