import AppKit
import Darwin

final class LaunchBox: @unchecked Sendable {
    private let lock = NSLock()
    private var app: NSRunningApplication?
    private var error: Error?

    func store(app: NSRunningApplication?, error: Error?) {
        lock.lock()
        self.app = app
        self.error = error
        lock.unlock()
    }

    func read() -> (NSRunningApplication?, Error?) {
        lock.lock()
        defer { lock.unlock() }
        return (app, error)
    }
}

let bundle = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let executable = bundle.appendingPathComponent("Contents/MacOS/Lilt")
let configuration = NSWorkspace.OpenConfiguration()
configuration.createsNewApplicationInstance = true
configuration.activates = false

let box = LaunchBox()
let opened = DispatchSemaphore(value: 0)

NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { app, error in
    box.store(app: app, error: error)
    opened.signal()
}

let launchDeadline = Date().addingTimeInterval(15)
while opened.wait(timeout: .now()) != .success {
    if Date() >= launchDeadline {
        fputs("Timed out launching \(bundle.path)\n", stderr)
        exit(1)
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}

let (launchedApp, launchError) = box.read()
if let launchError {
    fputs("Failed to launch \(bundle.path): \(launchError)\n", stderr)
    exit(1)
}
guard let app = launchedApp else {
    fputs("Launch Services returned no application for \(bundle.path)\n", stderr)
    exit(1)
}
guard app.executableURL?.resolvingSymlinksInPath().path == executable.path else {
    fputs("Launch Services returned a different executable than \(executable.path)\n", stderr)
    app.terminate()
    exit(1)
}

let pid = app.processIdentifier
print("Launched \(executable.path) as PID \(pid)")

let holdUntil = Date().addingTimeInterval(5)
while Date() < holdUntil {
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    if app.isTerminated || kill(pid, 0) != 0 {
        fputs("Lilt exited early (PID \(pid))\n", stderr)
        exit(1)
    }
}

let alive = app.isFinishedLaunching && !app.isTerminated && kill(pid, 0) == 0
app.terminate()
guard alive else {
    fputs("Lilt did not stay alive for five seconds (PID \(pid))\n", stderr)
    exit(1)
}
