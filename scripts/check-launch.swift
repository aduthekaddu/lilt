import AppKit

let bundle = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let executable = bundle.appendingPathComponent("Contents/MacOS/Lilt")
let configuration = NSWorkspace.OpenConfiguration()
configuration.createsNewApplicationInstance = true
let app = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
guard app.executableURL?.resolvingSymlinksInPath().path == executable.path else {
    print("Launch Services returned a different executable than \(executable.path)")
    exit(1)
}

print("Launched \(executable.path) as PID \(app.processIdentifier)")
try await Task.sleep(for: .seconds(5))
let ready = app.isFinishedLaunching && !app.isTerminated
app.terminate()
guard ready else {
    print("Lilt did not finish launching or exited within five seconds")
    exit(1)
}
