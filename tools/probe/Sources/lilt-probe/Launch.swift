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
enum Launcher {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Thread-safe slot for the completion handler's result.
    private final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Result<NSRunningApplication, Error>?
        var value: Result<NSRunningApplication, Error>? {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
    }

    /// How long to keep listening for Launch Services after the timeout, so an instance it
    /// reports late can still be terminated rather than left running untracked.
    static let lateGrace: TimeInterval = 10

    /// Launches a new instance and returns its pid once it has finished launching. On any
    /// failure after an instance exists, that instance is terminated, and the call returns only
    /// after it has exited; the failure message names its pid.
    static func launch(_ url: URL, background: Bool, arguments: [String], timeout: TimeInterval = 15) -> Result<pid_t, Error> {
        guard FileManager.default.fileExists(atPath: url.path) else { return .failure(Failure(message: "no app at \(url.path)")) }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = !background
        configuration.arguments = arguments
        let outcome = Outcome()
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
            if let app {
                outcome.value = .success(app)
            } else {
                outcome.value = .failure(error ?? Failure(message: "Launch Services returned no application"))
            }
        }
        let deadline = Date().addingTimeInterval(timeout)
        spin(until: deadline) { outcome.value != nil }
        if outcome.value == nil {
            spin(until: deadline.addingTimeInterval(lateGrace)) { outcome.value != nil }
            if case .success(let app) = outcome.value {
                return .failure(Failure(message: "no answer from Launch Services within \(Int(timeout)) s; "
                                        + cleanUp(app, reason: "it reported the instance late")))
            }
            return .failure(Failure(message: "no answer from Launch Services within \(Int(timeout + lateGrace)) s; no instance was reported"))
        }
        switch outcome.value {
        case .failure(let error)?:
            return .failure(error)
        case .success(let app)?:
            // Wait for the launch itself to complete, not just for the process to exist.
            spin(until: deadline) { app.isFinishedLaunching || exited(app) }
            let pid = app.processIdentifier
            if exited(app) { return .failure(Failure(message: "the app exited during launch (pid \(pid))")) }
            if pid <= 0 { return .failure(Failure(message: "the launched app has no process id; " + cleanUp(app, reason: "it has no pid"))) }
            if !app.isFinishedLaunching {
                return .failure(Failure(message: "pid \(pid) did not finish launching within \(Int(timeout)) s; "
                                        + cleanUp(app, reason: "it was not ready")))
            }
            return .success(pid)
        case nil:
            return .failure(Failure(message: "no answer from Launch Services"))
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
