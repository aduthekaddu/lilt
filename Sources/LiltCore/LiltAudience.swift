import Darwin
import Foundation

/// Whether a command has a Lilt to send to, and which process that is.
///
/// The command passes the process ids it can see. Tests pass those ids themselves,
/// so they can decide "running" or "not" without a Lilt on the machine.
public enum LiltAudience: Equatable, Sendable {
    /// These processes are running Lilts and will hear the command. Never empty.
    /// A named pid is the only member; with no name, every running Lilt is.
    case running(Set<Int32>)
    /// No Lilt will hear the command. `pid` is the process that was named, or nil when none was.
    case absent(pid: Int32?)

    /// The line to print when nothing will hear the command, without the `lilt:` prefix.
    public var refusal: String? {
        switch self {
        case .running:
            return nil
        case .absent(nil):
            return "Lilt is not running. Open Lilt, then try again."
        case .absent(let pid?):
            return "Lilt is not running at pid \(pid). Open Lilt, then try again."
        }
    }

    /// `running` is the set from `LiltProcesses.running(matching:)`. A named pid is present
    /// only when that process is a Lilt. With no name, the set is every running Lilt.
    public static func resolve(target: Int32?, running: Set<Int32>) -> LiltAudience {
        if let target {
            return running.contains(target) ? .running([target]) : .absent(pid: target)
        }
        return running.isEmpty ? .absent(pid: nil) : .running(running)
    }
}

/// Which live processes are Lilt. A Lilt is a process whose executable is named `Lilt`:
/// that is the name inside `Lilt.app` and the name of the `swift build` binary. The command
/// is `lilt` or `LiltCLI`, so it is not one.
public enum LiltProcesses {
    public static let executableName = "Lilt"

    /// True when `path` is the executable of a Lilt. The last path component decides, so
    /// `Lilt.app/Contents/Helpers/lilt` and `LiltMediaBridge` do not count.
    public static func isLilt(executablePath path: String) -> Bool {
        URL(fileURLWithPath: path).lastPathComponent == executableName
    }

    /// True when `pid` is alive and its executable is named `Lilt`.
    public static func isLilt(_ pid: Int32) -> Bool {
        guard let path = executablePath(pid) else { return false }
        return isLilt(executablePath: path)
    }

    /// The Lilts a command can reach. With a named pid, that process alone when it is a Lilt,
    /// otherwise nothing. With no name, every running Lilt.
    public static func running(matching target: Int32?) -> Set<Int32> {
        if let target { return isLilt(target) ? [target] : [] }
        return Set(allIDs().filter(isLilt))
    }

    /// Every process id the kernel will list. A full buffer that comes back full is read again
    /// larger, because a short buffer reports only what fit.
    static func allIDs() -> [Int32] {
        let stride = MemoryLayout<Int32>.stride
        var capacity = 256
        while capacity <= 1 << 20 {
            var pids = [Int32](repeating: 0, count: capacity)
            let written = pids.withUnsafeMutableBufferPointer { buffer -> Int32 in
                guard let base = buffer.baseAddress else { return -1 }
                return proc_listallpids(base, Int32(buffer.count * stride))
            }
            if written < 0 { return [] }
            let count = Int(written)
            if count < capacity {
                return Array(pids.prefix(count)).filter { $0 > 0 }
            }
            capacity *= 2
        }
        return []
    }

    static func executablePath(_ pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        let limit = Int(MAXPATHLEN) * 4
        var buffer = [CChar](repeating: 0, count: limit)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        // `length` is the path in bytes, without the trailing NUL the call also writes.
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
