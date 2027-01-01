import AppKit
import Foundation

enum Notify {
    /// Posts a distributed notification; with `pid`, its userInfo names the one process it is for.
    static func post(_ name: String, object: String?, pid: pid_t?) {
        let userInfo: [String: Any]? = pid.map { ["pid": Int($0)] }
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(name), object: object,
                                                                     userInfo: userInfo, deliverImmediately: true)
    }
}

/// Opens a new instance of an app through Launch Services, as `open` would, and reports the
/// process it started, so callers address that instance rather than guess it from a process list.
/// Opens a new instance of an app through Launch Services, as `open` would, and reports the
/// process it started, so callers address that instance rather than guess it from a process list.
enum Launcher {
    struct Failure: LocalizedError {
        let message: String
        /// The probe's exit status: 1, or 128 + the signal that interrupted the launch.
        var status: Int32 = 1
        var errorDescription: String? { message }
    }

    /// Thread-safe slot for a value set off the main thread.
    private final class Locked<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value?
        var value: Value? {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
    }

    /// How long to keep listening for Launch Services after the timeout or an interrupt, so an
    /// instance it reports late can still be terminated rather than left running untracked.
    /// The guarantee is bounded: a completion that arrives after this grace runs after the probe
    /// has exited, so that instance is not terminated and may keep running untracked.
    static let lateGrace: TimeInterval = 10

    /// Launches a new instance and returns its pid once it has finished launching. `announce`
    /// gets the pid as soon as the instance exists, before any wait for readiness. On any
    /// failure after an instance exists, including SIGINT, SIGTERM or SIGHUP, that instance is
    /// terminated, and the call returns only after it has exited; the message names its pid.
    static func launch(_ url: URL, background: Bool, arguments: [String], timeout: TimeInterval = 15,
                       announce: (pid_t) -> Void) -> Result<pid_t, Failure> {
        guard FileManager.default.fileExists(atPath: url.path) else { return .failure(Failure(message: "no app at \(url.path)")) }
        let interrupt = Locked<Int32>()
        let sources = watchSignals(into: interrupt)
        defer { sources.forEach { $0.cancel() } }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = !background
        configuration.arguments = arguments
        let outcome = Locked<Result<NSRunningApplication, Error>>()
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
            if let app {
                outcome.value = .success(app)
            } else {
                outcome.value = .failure(error ?? Failure(message: "Launch Services returned no application"))
            }
        }
        let deadline = Date().addingTimeInterval(timeout)
        spin(until: deadline) { outcome.value != nil || interrupt.value != nil }
        if outcome.value == nil {
            // Timed out or interrupted before any instance was reported. Keep listening, so one
            // reported late is terminated here instead of running on unknown to the caller. Only
            // for `lateGrace`: an instance reported after that is not handled.
            spin(until: Date().addingTimeInterval(lateGrace)) { outcome.value != nil }
            let why = interrupt.value.map { "interrupted by signal \($0)" } ?? "no answer from Launch Services within \(Int(timeout)) s"
            let status = interrupt.value.map { 128 + $0 } ?? 1
            if case .success(let app)? = outcome.value {
                if app.processIdentifier > 0 { announce(app.processIdentifier) }
                return .failure(Failure(message: "\(why); " + cleanUp(app, reason: "it was reported late"), status: status))
            }
            return .failure(Failure(message: "\(why); no instance was reported", status: status))
        }
        switch outcome.value {
        case .failure(let error)?:
            return .failure(Failure(message: error.localizedDescription))
        case .success(let app)?:
            let pid = app.processIdentifier
            if pid <= 0 { return .failure(Failure(message: "the launched app has no process id; " + cleanUp(app, reason: "it has no pid"))) }
            // The caller owns the instance from here on, before any wait for readiness.
            announce(pid)
            spin(until: deadline) { app.isFinishedLaunching || exited(app) || interrupt.value != nil }
            if let signal = interrupt.value {
                return .failure(Failure(message: "interrupted by signal \(signal); " + cleanUp(app, reason: "the launch was interrupted"),
                                        status: 128 + signal))
            }
            if exited(app) { return .failure(Failure(message: "the app exited during launch (pid \(pid))")) }
            if !app.isFinishedLaunching {
                return .failure(Failure(message: "pid \(pid) did not finish launching within \(Int(timeout)) s; "
                                        + cleanUp(app, reason: "it was not ready")))
            }
            return .success(pid)
        case nil:
            return .failure(Failure(message: "no answer from Launch Services"))
        }
    }

    /// Turns SIGINT, SIGTERM and SIGHUP into a recorded signal number instead of an exit, so the
    /// launch can terminate what it created first. Later signals are ignored while it does.
    private static func watchSignals(into interrupt: Locked<Int32>) -> [DispatchSourceSignal] {
        [SIGINT, SIGTERM, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { if interrupt.value == nil { interrupt.value = number } }
            source.resume()
            return source
        }
    }

    /// Terminates an instance this launch created: `terminate()`, then `forceTerminate()` after
    /// 2 s, waiting until it has exited. Returns a sentence for the failure message.
    private static func cleanUp(_ app: NSRunningApplication, reason: String) -> String {
        let pid = app.processIdentifier
        if exited(app) { return "pid \(pid) has already exited" }
        app.terminate()
        spin(until: Date().addingTimeInterval(2)) { exited(app) }
        if exited(app) { return "terminated pid \(pid) (\(reason))" }
        app.forceTerminate()
        // Wait as long as it takes: returning while it runs would leave it untracked.
        var polls = 0
        while !exited(app) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            polls += 1
            if polls % 100 == 0 {
                FileHandle.standardError.write("launch: still waiting for pid \(pid) to exit\n".data(using: .utf8)!)
            }
        }
        return "force-terminated pid \(pid) (\(reason))"
    }

    /// Exited for good: AppKit says so, or the process is gone.
    private static func exited(_ app: NSRunningApplication) -> Bool {
        if app.isTerminated { return true }
        let pid = app.processIdentifier
        return pid > 0 && kill(pid, 0) != 0 && errno == ESRCH
    }

    private static func spin(until deadline: Date, _ done: () -> Bool) {
        while !done(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }
}
