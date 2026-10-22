import AppKit
import CoreGraphics
import Foundation

func usage() -> Never {
    print("""
    lilt-probe: measure and drive notch apps.

      lilt-probe perms
      lilt-probe windows [--owner <substring>] [--json <file>]
      lilt-probe scenario <scenario.json> --out <dir> [--owner <app name> | --owner-pid <pid>]
      lilt-probe guard
      lilt-probe ax --pid <pid> [--match <text>]
      lilt-probe geometry
      lilt-probe notify <name> [object] [--pid <pid>]
      lilt-probe launch <app> [--background] [-- <arguments...>]
      lilt-probe identity <pid>
      lilt-probe rusage --pid <pid> [--pid <pid>] [--seconds 60] [--interval 1] [--label x] [--csv file]
        (--seconds above 0 and at most 3600, --interval 0.05 to 60, else exit 2; exits 1 when a
        pid's readings do not cover the window, the pid exited, or the CSV could not be written)

    Scenario steps: move, glide, click, rightclick, down, up, drag, dragto, swipe, swipeend, key, shell, mark, end.
    A swipe posts a continuous scroll (began, changed, ended). "lift": false stops before the
    ended phase, and a later swipeend posts it. "momentum" posts that many decaying momentum
    events after the lift. Omitted, a swipe lifts and posts none.
    `dragto` continues a held drag to x, y or to the one element with `label` in `labelPid`'s
    windows (an AXButton if any match; two or more equal matches stop the scenario).
    A press (click, rightclick, down, drag) goes ahead only when, at that moment, the
    accessibility hit test puts it in its owner's window and Mission Control is closed. The owner
    is, in order: the step's "ownerPid", --owner-pid, the step's "owner" name, --owner (a process
    id always beats a name). An `up` that ends a drag is a drop and gets the same check at the
    release point, against a pid only: the step's "ownerPid", else --owner-pid; a scenario with
    a drop that names neither is malformed.
    When a check fails, the scenario stops there: a held drag is cancelled (Escape, then the
    button is released where the cursor is), so nothing is dropped, and the command exits with
    status 3. SIGINT, SIGTERM and SIGHUP get the same cleanup and exit 130, 143 or 129.
    A malformed scenario exits with status 2 before any input: among others, a notify "pid" of
    zero or below, a duration not above 0 or over 30 s, a step time outside 0 to 600 s, an
    unknown key name, an `up` with no button held by an earlier down or drag, or a capture rect
    without four values or over 8192 pixels in either dimension after scale.
    A scenario lists the environment variables its shell steps need in "requires" (for example
    ["LILT_CLI"]); each must be set and not empty, and one whose name ends in _CLI or that a
    shell step runs as its command must be an executable file, all checked before any input.
    Each shell step runs in its own process group. One that runs past 15 s gets SIGTERM to the
    group, then SIGKILL after 2 s, and the scenario stops once the group is gone. A shell step
    that exits non-zero, is killed or times out stops the scenario with status 3, naming the
    step. Shell steps must not post input.
    A notify step with "pid" addresses that process only, as `notify --pid` does: the userInfo
    carries "pid", and Lilt and the test player ignore notifications naming another process.
    `launch` opens a new instance through Launch Services and, as soon as the instance exists and
    before waiting for it to finish launching, prints "<pid> <start>" as the first line of stdout
    (start as `identity` prints it). It exits 0 once the instance has finished launching. If the
    instance is not ready in time (15 s), it is terminated first and the command exits 1; on
    SIGINT, SIGTERM or SIGHUP it is terminated and the command exits 130, 143 or 129. The error
    names the pid. The guarantee is bounded: when Launch Services has not reported the instance
    by the timeout (or the signal), the launcher listens 10 s more and terminates one reported in
    that window; an instance reported later than that is not handled and may keep running.
    `guard` exits 0 when the screen is clear, 3 when Mission Control is open, 4 when it cannot
    tell, and 5 (printing "screen locked") when the session's screen is locked.
    `identity <pid>` prints "<start> <executable>" for a running process: its kernel start time
    as <seconds>.<microseconds> (the same text `launch` announces) and its executable path; it
    exits 1 when no such process exists.
    """)
    exit(2)
}

func value(after flag: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func listWindows(owner: String?, jsonPath: String?) {
    let options: CGWindowListOption = [.optionOnScreenOnly]
    let list = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []
    var out: [[String: Any]] = []
    for w in list {
        let ownerName = w[kCGWindowOwnerName as String] as? String ?? ""
        if let owner, !ownerName.localizedCaseInsensitiveContains(owner) { continue }
        let bounds = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
        let entry: [String: Any] = [
            "owner": ownerName,
            "pid": w[kCGWindowOwnerPID as String] as? Int ?? 0,
            "id": w[kCGWindowNumber as String] as? Int ?? 0,
            "name": w[kCGWindowName as String] as? String ?? "",
            "layer": w[kCGWindowLayer as String] as? Int ?? 0,
            "alpha": w[kCGWindowAlpha as String] as? Double ?? 0,
            "sharing": w[kCGWindowSharingState as String] as? Int ?? -1,
            "memory": w[kCGWindowMemoryUsage as String] as? Int ?? 0,
            "bounds": [bounds["X"] ?? 0, bounds["Y"] ?? 0, bounds["Width"] ?? 0, bounds["Height"] ?? 0],
        ]
        out.append(entry)
        print("\(ownerName) pid=\(entry["pid"]!) id=\(entry["id"]!) layer=\(entry["layer"]!) alpha=\(entry["alpha"]!) sharing=\(entry["sharing"]!) bounds=\(entry["bounds"]!) name=\(entry["name"]!)")
    }
    if let jsonPath, let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
        try? data.write(to: URL(fileURLWithPath: jsonPath))
    }
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { usage() }

switch command {
case "perms":
    print("post_event=\(CGPreflightPostEventAccess()) screen_capture=\(CGPreflightScreenCaptureAccess()) ax=\(AXIsProcessTrusted())")
case "geometry":
    for screen in NSScreen.screens {
        print("screen \(screen.localizedName) frame=\(screen.frame) safeTop=\(screen.safeAreaInsets.top) notchCenterX=\(NSScreenGeometry.notchCenterX ?? -1) cursor=\(Input.cursor)")
    }
case "rusage":
    let pids = args.enumerated().filter { $0.offset > 0 && args[$0.offset - 1] == "--pid" }.compactMap { pid_t($0.element) }
    // Every value is checked before sampling: `inf` would loop forever or trap in the sleep.
    func bounded(_ flag: String, default fallback: Double, _ range: ClosedRange<Double>, _ rule: String) -> Double {
        guard let text = value(after: flag, in: args) else { return fallback }
        guard let number = Double(text), number.isFinite, range.contains(number) else {
            FileHandle.standardError.write("rusage: \(flag) must be \(rule), not '\(text)'\n".data(using: .utf8)!)
            exit(2)
        }
        return number
    }
    let seconds = bounded("--seconds", default: 60, Double.leastNonzeroMagnitude...3600, "above 0 and at most 3600")
    let interval = bounded("--interval", default: 1, 0.05...60, "from 0.05 to 60")
    guard !pids.isEmpty else { usage() }
    let sampled = RusageSampler.run(pids: pids, seconds: seconds, interval: interval, label: value(after: "--label", in: args) ?? "run", csvPath: value(after: "--csv", in: args))
    if !sampled { exit(1) }
case "notify":
    var rest = Array(args.dropFirst())
    var pid: pid_t?
    if let i = rest.firstIndex(of: "--pid") {
        guard i + 1 < rest.count, let value = pid_t(rest[i + 1]), value > 0 else { usage() }
        pid = value
        rest.removeSubrange(i...(i + 1))
    }
    guard let name = rest.first else { usage() }
    Notify.post(name, object: rest.count > 1 ? rest[1] : nil, pid: pid)
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
case "launch":
    guard args.count >= 2, args[1] != "--" else { usage() }
    let separator = args.firstIndex(of: "--")
    let own = Array(args[..<(separator ?? args.endIndex)])
    let passed = separator.map { Array(args[($0 + 1)...]) } ?? []
    // Written straight to the descriptor, unbuffered, so a caller interrupted mid-launch has the pid.
    // The start time comes from the kernel now, so a pid reused before the caller looks is caught.
    let result = Launcher.launch(URL(fileURLWithPath: args[1]), background: own.contains("--background"), arguments: passed) { pid in
        let start = ProcessIdentity.read(pid)?.start ?? "unknown"
        FileHandle.standardOutput.write("\(pid) \(start)\n".data(using: .utf8)!)
    }
    if case .failure(let failure) = result {
        FileHandle.standardError.write("launch failed: \(failure.message)\n".data(using: .utf8)!)
        exit(failure.status)
    }
case "identity":
    guard args.count == 2, let pid = pid_t(args[1]), pid > 0 else { usage() }
    guard let identity = ProcessIdentity.read(pid) else {
        FileHandle.standardError.write("no process \(pid)\n".data(using: .utf8)!)
        exit(1)
    }
    print("\(identity.start) \(identity.executable)")
case "windows":
    listWindows(owner: value(after: "--owner", in: args), jsonPath: value(after: "--json", in: args))
case "scenario":
    guard args.count >= 2, let out = value(after: "--out", in: args) else { usage() }
    let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
    let scenario = try JSONDecoder().decode(Scenario.self, from: data)
    var ownerPid: pid_t?
    if let text = value(after: "--owner-pid", in: args) {
        guard let pid = pid_t(text) else { usage() }
        ownerPid = pid
    }
    let problems = ScenarioRunner.problems(in: scenario, defaultOwnerPid: ownerPid)
    guard problems.isEmpty else {
        FileHandle.standardError.write("scenario \(scenario.name) not started:\n\(problems.joined(separator: "\n"))\n".data(using: .utf8)!)
        exit(2)
    }
    let runner = ScenarioRunner(scenario: scenario, outDir: URL(fileURLWithPath: out),
                                defaultOwnerPid: ownerPid, defaultOwnerName: value(after: "--owner", in: args))
    // SIGINT, SIGTERM and SIGHUP go through the runner's own cleanup (a held drag is cancelled
    // with Escape, a held button released) before the probe exits with 128 + the signal number.
    // The handlers run on their own queue, because the scenario blocks its thread while it waits.
    let signalQueue = DispatchQueue(label: "lilt-probe.signals")
    let signalSources = [(SIGINT, "SIGINT"), (SIGTERM, "SIGTERM"), (SIGHUP, "SIGHUP")].map { number, name -> DispatchSourceSignal in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: signalQueue)
        source.setEventHandler {
            runner.interrupt(name)
            FileHandle.standardError.write("scenario \(scenario.name) interrupted by \(name)\n".data(using: .utf8)!)
            exit(128 + number)
        }
        source.resume()
        return source
    }
    let done = DispatchSemaphore(value: 0)
    var failure: Error?
    Task {
        do { try await runner.run() } catch { failure = error }
        done.signal()
    }
    while done.wait(timeout: .now() + 0.01) == .timedOut {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    signalSources.forEach { $0.cancel() }
    if let failure { FileHandle.standardError.write("scenario failed: \(failure)\n".data(using: .utf8)!); exit(1) }
    if let aborted = runner.aborted {
        // A refused press or drop, or a failed shell step.
        FileHandle.standardError.write("scenario \(scenario.name) stopped: \(aborted)\n".data(using: .utf8)!)
        exit(3)
    }
    print("scenario \(scenario.name) written to \(out)")
case "ax":
    // Needs Accessibility. Prints role, label and frame (x y w h, top-left screen origin).
    guard let text = value(after: "--pid", in: args), let pid = pid_t(text) else { usage() }
    for element in AXFind.elements(pid: pid, matching: value(after: "--match", in: args)) {
        let f = element.frame
        print("\(element.role)\t\(element.label)\t\(Int(f.minX)) \(Int(f.minY)) \(Int(f.width)) \(Int(f.height))")
    }
case "guard":
    switch PressGuard.screenState() {
    case .clear:
        print("ok")
    case .locked:
        print("screen locked")
        exit(5)
    case .missionControlOpen:
        print("Mission Control is open")
        exit(3)
    case .unknown(let reason):
        print(reason)
        exit(4)
    }
default:
    usage()
}
