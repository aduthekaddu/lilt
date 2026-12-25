import Darwin
import Dispatch

/// How a process ended.
public enum ProcessEnd: Equatable, Sendable {
    case exited(Int32)
    case signaled(Int32)

    /// Reads the status `wait` reports, which is also what the kernel gives a `ProcessWatch`.
    init(waitStatus: Int) {
        let signal = Int32(waitStatus & 0x7f)
        self = signal == 0 ? .exited(Int32(waitStatus >> 8 & 0xff)) : .signaled(signal)
    }
}

/// Tells once, on the main queue, when a process ends and how. The kernel says so, for any process
/// of this user and not only a child: nothing polls, and nothing runs until then.
public final class ProcessWatch {
    private let source: any DispatchSourceRead

    /// Nil when there is no such process, or it is not this user's.
    public init?(_ pid: Int32, onEnd: @escaping (ProcessEnd) -> Void) {
        guard pid > 0 else { return nil }
        let queue = kqueue()
        guard queue >= 0 else { return nil }
        var change = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                            fflags: UInt32(NOTE_EXIT) | UInt32(NOTE_EXITSTATUS), data: 0, udata: nil)
        guard kevent(queue, &change, 1, nil, 0, nil) == 0 else {
            close(queue)
            return nil
        }
        source = DispatchSource.makeReadSource(fileDescriptor: queue, queue: .main)
        source.setCancelHandler { close(queue) }
        source.setEventHandler { [source] in
            var event = kevent()
            var noWait = timespec()
            guard kevent(queue, nil, 0, &event, 1, &noWait) == 1 else { return }
            source.cancel()
            onEnd(ProcessEnd(waitStatus: event.data))
        }
        source.resume()
    }

    deinit { source.cancel() }
}
