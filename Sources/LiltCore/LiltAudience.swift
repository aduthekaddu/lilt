import Darwin
import Foundation

/// What a lookup of running Lilts could establish.
///
/// `.known` means the lookup worked. Its set is every running Lilt that was found, and it
/// may be empty. `.unknown` means the lookup could not tell, because listing processes failed
/// or an executable path could not be read. A running Lilt may still be there.
public enum LiltLookup: Equatable, Sendable {
    case known(Set<Int32>)
    case unknown
}

/// Whether a command found a running Lilt to send to.
///
/// The command passes what its lookup established. Tests pass that result themselves,
/// so they can decide "running", "not", or "cannot tell" without a Lilt on the machine.
public enum LiltAudience: Equatable, Sendable {
    /// A running Lilt was found, so the request is sent. Never empty.
    /// A named pid is the only member. With no name, every Lilt the lookup found is.
    case running(Set<Int32>)
    /// The lookup worked and found no Lilt. `pid` is the process that was named, or nil when none was.
    case absent(pid: Int32?)
    /// The lookup could not tell whether a Lilt is running, so the request is sent.
    case unknown

    /// The line to print when the lookup worked and found no Lilt, without the `lilt:` prefix.
    /// A found Lilt, and a lookup that could not tell, send and print nothing.
    public var refusal: String? {
        switch self {
        case .running, .unknown:
            return nil
        case .absent(nil):
            return "Lilt is not running. Open Lilt, then try again."
        case .absent(let pid?):
            return "Lilt is not running at pid \(pid). Open Lilt, then try again."
        }
    }

    /// `.unknown` sends. A `.known` set holds the running Lilts the lookup found. A named pid
    /// is present only when that process is one of them. With no name, the set is every one found.
    public static func resolve(target: Int32?, lookup: LiltLookup) -> LiltAudience {
        switch lookup {
        case .unknown:
            return .unknown
        case .known(let running):
            if let target {
                return running.contains(target) ? .running([target]) : .absent(pid: target)
            }
            return running.isEmpty ? .absent(pid: nil) : .running(running)
        }
    }
}

/// Which live processes are Lilt. A Lilt is a process whose executable is named `Lilt`:
/// that is the name inside `Lilt.app` and the name of the `swift build` binary. The command
/// is `lilt` or `LiltCLI`, so it is not one.
public enum LiltProcesses {
    public static let executableName = "Lilt"

    /// The process list, or the fact that it could not be read.
    enum ListedProcesses: Equatable {
        case ids([Int32])
        case unavailable
    }

    /// One process's executable path, or why the lookup does not have it.
    enum ExecutableRead: Equatable {
        case path(String)
        /// `proc_pidpath` failed with `ESRCH`: no such process.
        case gone
        /// The path could not be read. Any failure other than `ESRCH`, including a restriction
        /// that hides the executable.
        case unread
    }

    /// True when `path` is the executable of a Lilt. The last path component decides, so
    /// `Lilt.app/Contents/Helpers/lilt` and `LiltMediaBridge` do not count.
    public static func isLilt(executablePath path: String) -> Bool {
        URL(fileURLWithPath: path).lastPathComponent == executableName
    }

    /// True when `pid` is alive and its executable is named `Lilt`. A path that could not be
    /// read is not confirmed, so this is false then. `lookup(matching:)` is what keeps that
    /// failure distinct from "not a Lilt".
    public static func isLilt(_ pid: Int32) -> Bool {
        guard let path = executablePath(pid) else { return false }
        return isLilt(executablePath: path)
    }

    /// The Lilts a command can reach, or `.unknown` when the lookup could not tell.
    /// With a named pid, only that process is read. With no name, every running Lilt
    /// whose path could be read. An empty `.known` set means the lookup worked and found none.
    public static func lookup(matching target: Int32?) -> LiltLookup {
        lookup(matching: target, list: { listedProcesses() }, executable: readExecutable)
    }

    /// `list` runs only when no pid was named. A named pid is one path read.
    static func lookup(matching target: Int32?, list: () -> ListedProcesses, executable: (Int32) -> ExecutableRead) -> LiltLookup {
        if let target {
            // A named pid never needs the process list, so `list` is not called.
            return lookup(target: target, list: .unavailable, executable: executable)
        }
        return lookup(target: nil, list: list(), executable: executable)
    }

    /// The decision behind `lookup(matching:)`. `list` and `executable` are the kernel results,
    /// so a test can show a failed list or an unreadable path without a restricted process.
    static func lookup(target: Int32?, list: ListedProcesses, executable: (Int32) -> ExecutableRead) -> LiltLookup {
        if let target {
            switch executable(target) {
            case .path(let path) where isLilt(executablePath: path):
                return .known([target])
            case .path, .gone:
                return .known([])
            case .unread:
                return .unknown
            }
        }
        guard case .ids(let ids) = list else { return .unknown }
        var found = Set<Int32>()
        var unread = false
        for id in ids {
            switch executable(id) {
            case .path(let path) where isLilt(executablePath: path):
                found.insert(id)
            case .path, .gone:
                break
            case .unread:
                unread = true
            }
        }
        // A path that could not be read may belong to a Lilt. An empty find is then not proof.
        if found.isEmpty, unread { return .unknown }
        return .known(found)
    }

    /// `ESRCH` is a process that is not there. Every other failure leaves the path unread.
    static func readFailure(_ errorNumber: Int32) -> ExecutableRead {
        errorNumber == ESRCH ? .gone : .unread
    }

    static func listedProcesses() -> ListedProcesses {
        guard let ids = allIDs() else { return .unavailable }
        return .ids(ids)
    }

    /// Every process id the kernel listed. Nil when the list itself failed, or when the buffer
    /// could not be grown enough to hold it. An empty array means the kernel listed no processes.
    /// A full buffer is read again larger, because a short buffer reports only what fit.
    static func allIDs() -> [Int32]? {
        let stride = MemoryLayout<Int32>.stride
        var capacity = 256
        while capacity <= 1 << 20 {
            var pids = [Int32](repeating: 0, count: capacity)
            let written = pids.withUnsafeMutableBufferPointer { buffer -> Int32 in
                guard let base = buffer.baseAddress else { return -1 }
                return proc_listallpids(base, Int32(buffer.count * stride))
            }
            if written < 0 { return nil }
            let count = Int(written)
            if count < capacity {
                return Array(pids.prefix(count)).filter { $0 > 0 }
            }
            capacity *= 2
        }
        return nil
    }

    static func readExecutable(_ pid: Int32) -> ExecutableRead {
        guard pid > 0 else { return .gone }
        let limit = Int(MAXPATHLEN) * 4
        var buffer = [CChar](repeating: 0, count: limit)
        // Clear it first. A failed call that leaves `errno` alone must not inherit an older `ESRCH`.
        errno = 0
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return readFailure(errno) }
        // `length` is the path in bytes, without the trailing NUL the call also writes.
        let path = String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return .path(path)
    }

    public static func executablePath(_ pid: Int32) -> String? {
        if case .path(let path) = readExecutable(pid) { return path }
        return nil
    }
}
