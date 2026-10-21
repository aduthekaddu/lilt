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
        while outcome.value == nil, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        switch outcome.value {
        case nil:
            return .failure(Failure(message: "no answer from Launch Services within \(Int(timeout)) s"))
        case .failure(let error):
            return .failure(error)
        case .success(let app):
            // Wait for the launch itself to complete, not just for the process to exist.
            while !app.isFinishedLaunching, !app.isTerminated, Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            let pid = app.processIdentifier
            if app.isTerminated { return .failure(Failure(message: "the app exited during launch (pid \(pid))")) }
            if pid <= 0 { return .failure(Failure(message: "the launched app has no process id")) }
            if !app.isFinishedLaunching { return .failure(Failure(message: "pid \(pid) did not finish launching within \(Int(timeout)) s")) }
            return .success(pid)
        }
    }
}
