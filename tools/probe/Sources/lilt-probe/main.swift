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
      lilt-probe rusage --pid <pid> [--pid <pid>] [--seconds 60] [--interval 1] [--label x] [--csv file]

    Scenario steps: move, glide, click, rightclick, down, up, drag, dragto, swipe, key, shell, mark, end.
    `dragto` continues a held drag to x, y or to the one element with `label` in `labelPid`'s
    windows (an AXButton if any match; two or more equal matches stop the scenario).
    A press (click, rightclick, down, drag) goes ahead only when, at that moment, the
    accessibility hit test puts it in its owner's window (the step's "owner", else --owner or
    --owner-pid) and Mission Control is closed. An `up` that ends a drag is a drop and gets the
    same check at the release point, against a pid only: the step's "ownerPid", else
    --owner-pid; a scenario with a drop that names neither is malformed.
    When a check fails, or the scenario stops while a drag is held, the drag is cancelled
    (Escape, then the button is released where the cursor is), so nothing is dropped; the
    command exits with status 3. SIGINT, SIGTERM and SIGHUP get the same cleanup, then exit 130, 143 or 129. A malformed scenario exits with status 2 before any input.
    Shell steps are not checked and must not post input.
    A notify step with "pid" addresses that process only, as `notify --pid` does: the userInfo
    carries "pid", and Lilt and the test player ignore notifications naming another process.
    `launch` opens a new instance through Launch Services, waits for it to finish launching,
    and prints its process id; it exits 1 with the error if the launch fails.
    `guard` exits 0 when the screen is clear, 3 when Mission Control is open, 4 when it cannot tell.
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
    let seconds = Double(value(after: "--seconds", in: args) ?? "60") ?? 60
    let interval = Double(value(after: "--interval", in: args) ?? "1") ?? 1
    RusageSampler.run(pids: pids, seconds: seconds, interval: interval, label: value(after: "--label", in: args) ?? "run", csvPath: value(after: "--csv", in: args))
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
    switch Launcher.launch(URL(fileURLWithPath: args[1]), background: own.contains("--background"), arguments: passed) {
    case .success(let pid):
        print(pid)
    case .failure(let error):
        FileHandle.standardError.write("launch failed: \(error.localizedDescription)\n".data(using: .utf8)!)
        exit(1)
    }
case "windows":
    listWindows(owner: value(after: "--owner", in: args), jsonPath: value(after: "--json", in: args))
case "scenario":
    guard args.count >= 2, let out = value(after: "--out", in: args) else { usage() }
    let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
    let scenario = try JSONDecoder().decode(Scenario.self, from: data)
    var owner: Owner?
    var ownerPid: pid_t?
    if let name = value(after: "--owner", in: args) { owner = .name(name) }
    if let text = value(after: "--owner-pid", in: args) {
        guard let pid = pid_t(text) else { usage() }
        owner = .pid(pid)
        ownerPid = pid
    }
    let problems = ScenarioRunner.problems(in: scenario, defaultOwnerPid: ownerPid)
    guard problems.isEmpty else {
        FileHandle.standardError.write("scenario \(scenario.name) not started:\n\(problems.joined(separator: "\n"))\n".data(using: .utf8)!)
        exit(2)
    }
    let runner = ScenarioRunner(scenario: scenario, outDir: URL(fileURLWithPath: out), defaultOwner: owner)
    // SIGINT, SIGTERM and SIGHUP go through the runner's own cleanup (a held drag is cancelled with
    // Escape, a held button released) before the probe exits with 128 + the signal number.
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
        FileHandle.standardError.write("scenario \(scenario.name) stopped before a press or drop: \(aborted)\n".data(using: .utf8)!)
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
