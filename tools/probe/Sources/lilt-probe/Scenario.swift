import AppKit
import Foundation

struct Step: Codable {
    var at: Double
    var action: String
    var x: Double?
    var y: Double?
    var path: [[Double]]?
    var duration: Double?
    var key: String?
    var dx: Int32?
    var dy: Int32?
    var command: String?
    var note: String?
    /// The app (its display name) a press step must reach. Any process id (this step's `ownerPid`
    /// or `--owner-pid`) wins over a name. An `up` that ends a drag is a drop and accepts only a
    /// pid: `ownerPid`, else `--owner-pid`.
    var owner: String?
    var ownerPid: Int32?
    /// For `dragto`: an accessibility label to aim at, looked up in `labelPid`'s windows when the
    /// step runs, so a target that only exists mid-drag (a tray summoned by a shake) can be hit.
    var label: String?
    var labelPid: Int32?
    /// For notify steps: the one process the notification is for.
    var pid: Int32?
    /// For `swipe`: false stops before the fingers lift, so a later `swipeend` can end it.
    /// Omitted and true post the ended phase, as before.
    var lift: Bool?
    /// For `swipe` or `swipeend`: how many momentum events to post after the fingers lift.
    var momentum: Int?
}

/// A press the guard refused; the scenario stops there.
struct PressRefused: Error {
    let reason: String
}

/// A step that ran and failed (a shell step's non-zero exit); the scenario stops there.
struct StepFailed: Error {
    let reason: String
}

struct Scenario: Codable {
    var name: String
    var capture: CaptureSpec?
    /// Environment variables the scenario's shell steps need, such as `LILT_CLI`. Each must be set
    /// and not empty; one whose name ends in `_CLI`, or that a shell step runs as its command,
    /// must also name an executable file. The probe never guesses this from the shell text.
    var requires: [String]?
    var steps: [Step]
}

/// Runs a timed list of input steps while the recorder logs the island outline, so every
/// visual change can be lined up against the input that caused it.
final class ScenarioRunner {
    let scenario: Scenario
    let outDir: URL
    /// Owner for press steps that do not give a process id: `--owner-pid` first, then (after a
    /// step's own `owner` name) `--owner`. Drops use only `--owner-pid`.
    let defaultOwnerPid: pid_t?
    let defaultOwnerName: String?
    /// Set when the guard stopped the scenario before a press or a drop.
    private(set) var aborted: String?
    private var events: [String] = ["t,action,detail"]
    /// Guards `events` and `start`, which the signal handlers read from their own queue.
    private let lock = NSLock()
    private var start: Double?
    /// The process group of the shell step that is running, if any (guarded by `lock`).
    private var shellGroup: pid_t?

    init(scenario: Scenario, outDir: URL, defaultOwnerPid: pid_t? = nil, defaultOwnerName: String? = nil) {
        self.scenario = scenario
        self.outDir = outDir
        self.defaultOwnerPid = defaultOwnerPid
        self.defaultOwnerName = defaultOwnerName
    }

    /// The longest a glide, drag, dragto or swipe may take.
    static let maxDuration = 30.0

    /// The media keys a `key` step may name.
    static let mediaKeys: [String: Input.MediaKey] = [
        "volume_up": .volumeUp, "volume_down": .volumeDown, "mute": .mute,
        "brightness_up": .brightnessUp, "brightness_down": .brightnessDown,
        "play": .play, "next": .next, "previous": .previous,
        "illumination_up": .illuminationUp, "illumination_down": .illuminationDown,
    ]

    /// What makes a scenario unsafe to start: an unknown action, a malformed capture region, a
    /// malformed drag path, a duration that is not above 0 and at most 30 s, an unknown key name,
    /// a notify pid that is not positive, a press while the button is already down, an `up` with
    /// no button down, a drop without an owner pid, or a button still down at the end. Checked
    /// before any input, so a refused step never leaves the button held. A swipe may still be
    /// open at the end (`lift` false); a `swipeend` needs one, and momentum is only legal once
    /// the fingers have lifted.
    static func problems(in scenario: Scenario, defaultOwnerPid: pid_t? = nil,
                         environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        var problems: [String] = []
        if let capture = scenario.capture { problems += Self.problems(in: capture) }
        problems += requirementProblems(in: scenario, environment: environment)
        var buttonDown = false
        var dragging = false
        var swipeOpen = false
        for (i, step) in scenario.steps.sorted(by: { $0.at < $1.at }).enumerated() {
            if !step.at.isFinite || step.at < 0 || step.at > maxStepTime {
                problems.append("step \(i): at must be from 0 to \(Int(maxStepTime)) s, not \(step.at)")
            }
            if let duration = step.duration, !(duration > 0 && duration <= maxDuration) {
                problems.append("step \(i): duration must be above 0 and at most \(Int(maxDuration)) s, not \(duration)")
            }
            switch step.action {
            case "click", "rightclick", "down", "drag":
                if buttonDown { problems.append("step \(i): \(step.action) while the button is down") }
                if step.action == "drag" {
                    let path = step.path ?? []
                    if path.count < 2 || path.contains(where: { $0.count != 2 || !$0.allSatisfy(\.isFinite) }) {
                        problems.append("step \(i): a drag path needs two or more [x, y] points")
                    }
                }
                if step.action == "down" || step.action == "drag" { buttonDown = true }
                if step.action == "drag" { dragging = true }
            case "up":
                // A release with nothing held would end whatever press the user is making.
                if !buttonDown { problems.append("step \(i): up with no button down (only down or drag holds it)") }
                if dragging, step.ownerPid == nil, defaultOwnerPid == nil {
                    problems.append("step \(i): an up that ends a drag is a drop and needs ownerPid or --owner-pid")
                }
                buttonDown = false
                dragging = false
            case "dragto":
                // Only a `drag` step starts one, so the up that ends it is checked as a drop.
                if !dragging { problems.append("step \(i): dragto needs a drag in progress") }
                if step.label == nil, step.x == nil || step.y == nil { problems.append("step \(i): dragto needs a label or x and y") }
                if step.label != nil, step.labelPid == nil { problems.append("step \(i): dragto with a label needs labelPid") }
            case "key", "swipe":
                // Steps that can be refused, or that make no sense mid-press, stay outside a press.
                if buttonDown { problems.append("step \(i): \(step.action) while the button is down") }
                if step.action == "key", mediaKeys[step.key ?? ""] == nil {
                    problems.append("step \(i): unknown key \"\(step.key ?? "")\"; known: \(mediaKeys.keys.sorted().joined(separator: ", "))")
                }
                if step.action == "swipe" {
                    if swipeOpen { problems.append("step \(i): swipe while a swipe is still open; end it with swipeend") }
                    problems += momentumProblems(step.momentum, index: i)
                    if step.lift == false {
                        if let momentum = step.momentum, momentum > 0 {
                            problems.append("step \(i): momentum follows the ended phase; lift false leaves the fingers down")
                        }
                        swipeOpen = true
                    }
                }
            case "swipeend":
                if buttonDown { problems.append("step \(i): swipeend while the button is down") }
                if !swipeOpen { problems.append("step \(i): swipeend with no open swipe") }
                problems += momentumProblems(step.momentum, index: i)
                swipeOpen = false
            case "notify":
                if let pid = step.pid, pid <= 0 { problems.append("step \(i): notify pid must be positive, not \(pid)") }
            case "shell":
                if (step.command ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                    problems.append("step \(i): shell needs a command")
                }
            case "move", "glide", "mark", "end":
                break
            default:
                problems.append("step \(i): unknown action \(step.action)")
            }
            if step.action == "end" { break }
        }
        if buttonDown { problems.append("the scenario ends with the button down") }
        return problems
    }

    /// `momentum` is optional. When present it has to be a small count: it is events posted
    /// after the fingers lift, and a scenario that asks for hundreds would sit posting them.
    static func momentumProblems(_ momentum: Int?, index: Int) -> [String] {
        guard let momentum, !(0...60).contains(momentum) else { return [] }
        return ["step \(index): momentum must be from 0 to 60, not \(momentum)"]
    }

    /// The longest a shell step may run before it is stopped and the scenario fails.
    static let shellTimeout = 15.0

    /// How long a shell step gets to stop after SIGTERM before its process group is killed.
    static let shellGracePeriod = 2.0

    /// The latest a step may be scheduled.
    static let maxStepTime = 600.0

    /// The most pixels a capture may be in either dimension, after scale.
    static let maxCapturePixels = 8192.0

    /// The scenario's `requires` list, checked against the environment the shell steps inherit.
    static func requirementProblems(in scenario: Scenario, environment: [String: String]) -> [String] {
        var problems: [String] = []
        let commands = scenario.steps.filter { $0.action == "shell" }.compactMap(\.command)
        for name in scenario.requires ?? [] {
            guard isVariableName(name) else {
                problems.append("requires: \"\(name)\" is not an environment variable name")
                continue
            }
            guard let value = environment[name], !value.isEmpty else {
                problems.append("requires: \(name) is not set")
                continue
            }
            let runAsCommand = commands.contains { leadingVariable(of: $0) == name }
            if name.hasSuffix("_CLI") || runAsCommand {
                var isDirectory: ObjCBool = false
                if !FileManager.default.fileExists(atPath: value, isDirectory: &isDirectory) || isDirectory.boolValue
                    || !FileManager.default.isExecutableFile(atPath: value) {
                    problems.append("requires: \(name) is not an executable file: \(value)")
                }
            }
        }
        return problems
    }

    static func isVariableName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, first == "_" || (first.isASCII && CharacterSet.letters.contains(first)) else { return false }
        return name.unicodeScalars.allSatisfy { $0 == "_" || ($0.isASCII && CharacterSet.alphanumerics.contains($0)) }
    }

    /// The variable a command starts with when it runs one as the program (`$X ...`, `"$X" ...`,
    /// `${X} ...`, `"${X:-...}" ...`), or nil. Only the first word is looked at; this decides
    /// whether a listed variable must be executable, never whether a variable is needed.
    static func leadingVariable(of command: String) -> String? {
        var rest = Substring(command.drop(while: { $0 == " " || $0 == "\t" }))
        if rest.first == "\"" { rest = rest.dropFirst() }
        guard rest.first == "$" else { return nil }
        rest = rest.dropFirst()
        if rest.first == "{" { rest = rest.dropFirst() }
        let name = String(rest.prefix(while: { $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }))
        return isVariableName(name) ? name : nil
    }

    /// A capture region needs four finite values with a positive size, and settings the stream
    /// accepts; otherwise the recorder would trap or fail after input started.
    static func problems(in capture: CaptureSpec) -> [String] {
        var problems: [String] = []
        let limit = 100_000.0
        if capture.rect.count != 4 || !capture.rect.allSatisfy({ $0.isFinite && abs($0) <= limit }) {
            problems.append("capture: rect needs four finite values [x, y, width, height]")
        } else if capture.rect[2] <= 0 || capture.rect[3] <= 0 {
            problems.append("capture: rect width and height must be above 0")
        } else if case let scale = capture.scale ?? 1, scale > 0, scale <= 4,
                  capture.rect[2] * scale > maxCapturePixels || capture.rect[3] * scale > maxCapturePixels {
            problems.append(String(format: "capture: rect is %.0f x %.0f pixels at scale %g; at most %.0f in either dimension",
                                   capture.rect[2] * scale, capture.rect[3] * scale, scale, maxCapturePixels))
        }
        if let fps = capture.fps, !(1...240).contains(fps) { problems.append("capture: fps must be 1 to 240, not \(fps)") }
        if let scale = capture.scale, !(scale > 0 && scale <= 4) { problems.append("capture: scale must be above 0 and at most 4, not \(scale)") }
        if let every = capture.saveEvery, every < 0 { problems.append("capture: saveEvery must be 0 or more, not \(every)") }
        if let threshold = capture.threshold, !(0...255).contains(threshold) {
            problems.append("capture: threshold must be 0 to 255, not \(threshold)")
        }
        return problems
    }

    func run() async throws {
        try FileManager.default.createDirectory(at: outDir.appendingPathComponent("frames"), withIntermediateDirectories: true)
        let start = Clock.now() + 0.3
        lock.withLock { self.start = start }
        var recorder: RegionRecorder?
        if let spec = scenario.capture {
            let r = try RegionRecorder(spec: spec, outDir: outDir, startTime: start)
            try await r.start()
            recorder = r
        }
        // Indexed as `problems(in:)` numbers the steps, so a failure names the same step.
        for (index, step) in scenario.steps.sorted(by: { $0.at < $1.at }).enumerated() {
            Clock.sleep(until: start + step.at)
            let fired = Clock.now() - start
            let detail: String
            do {
                detail = try perform(step, index: index)
            } catch let refused as PressRefused {
                record(fired, "abort", refused.reason)
                aborted = refused.reason
                break
            } catch let failed as StepFailed {
                record(fired, "fail", failed.reason)
                aborted = failed.reason
                break
            }
            record(fired, step.action, detail)
            if step.action == "end" { break }
        }
        releaseInput()
        await recorder?.stop()
        try writeEvents()
        let meta: [String: Any] = [
            "scenario": scenario.name,
            "start_mach_seconds": start,
            "cursor_end": [Input.cursor.x, Input.cursor.y],
            "post_event_access": CGPreflightPostEventAccess(),
            "screen_capture_access": CGPreflightScreenCaptureAccess(),
            "aborted": aborted ?? "",
        ]
        let data = try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: outDir.appendingPathComponent("meta.json"))
    }

    /// Never leaves the button held, on any exit: a drag that stops early, or whose drop was
    /// refused, is cancelled rather than dropped wherever the pointer happens to be. No input
    /// is posted after this.
    private func releaseInput() {
        let cursor = Input.cursor
        let elapsed = lock.withLock { start.map { Clock.now() - $0 } } ?? 0
        switch Input.halt() {
        case .nothing: break
        case .released: record(elapsed, "release", "button released at \(cursor)")
        case .cancelledDrag: record(elapsed, "cancel", "escape then release at \(cursor)")
        case .stillHeld: record(elapsed, "release-failed", "could not post the release at \(cursor); the button may still be down")
        }
    }

    /// Stops the scenario from a signal handler: the same release as a normal end, then the
    /// events so far are written. The caller exits.
    func interrupt(_ name: String) {
        releaseInput()
        // A shell step still running would outlive the probe; its whole group goes with it.
        if let group = lock.withLock({ shellGroup }) {
            killpg(group, SIGTERM)
            usleep(200_000)
            killpg(group, SIGKILL)
        }
        let elapsed = lock.withLock { start.map { Clock.now() - $0 } } ?? 0
        record(elapsed, "interrupt", name)
        try? writeEvents()
    }

    private func record(_ time: Double, _ action: String, _ detail: String) {
        let line = String(format: "%.5f,%@,%@", time, action, detail.replacingOccurrences(of: ",", with: ";"))
        lock.withLock { events.append(line) }
    }

    private func writeEvents() throws {
        let text = lock.withLock { events.joined(separator: "\n") } + "\n"
        try text.write(to: outDir.appendingPathComponent("events.csv"), atomically: true, encoding: .utf8)
    }

    private func point(_ step: Step) -> CGPoint {
        CGPoint(x: step.x ?? Input.cursor.x, y: step.y ?? Input.cursor.y)
    }

    /// Throws unless a press at `point`, made right now, would reach the step's owner.
    private func check(_ point: CGPoint, _ step: Step) throws {
        // A process id always beats a name: step ownerPid, --owner-pid, step owner, --owner.
        let owner = (step.ownerPid ?? defaultOwnerPid).map { Owner.pid($0) }
            ?? (step.owner ?? defaultOwnerName).map(Owner.name)
        if let reason = PressGuard.refusal(at: point, owner: owner) {
            throw PressRefused(reason: reason)
        }
    }

    /// Presses are checked at the point they use, immediately before the button goes down.
    private func perform(_ step: Step, index: Int) throws -> String {
        switch step.action {
        case "move":
            Input.move(to: point(step))
            return "\(point(step))"
        case "glide":
            Input.glide(to: point(step), duration: step.duration ?? 0.25)
            return "\(point(step)) over \(step.duration ?? 0.25)s"
        case "click", "rightclick":
            let target = point(step)
            try check(target, step)
            Input.click(at: target, right: step.action == "rightclick")
            return "\(target)"
        case "down":
            let target = point(step)
            try check(target, step)
            Input.mouseDown(at: target)
            return "\(target)"
        case "up":
            let target = point(step)
            // Validation pairs every up with a down or drag; if that press was never posted,
            // posting a release now would only end a press the user is making.
            guard Input.buttonHeld else { return "\(target): no button held, nothing released" }
            guard Input.dragHeld else {
                Input.mouseUp(at: target)
                return "\(target)"
            }
            // Releasing a drag drops it, so the release point gets the same check as a press,
            // and only a pid will do as its owner.
            guard let pid = step.ownerPid ?? defaultOwnerPid else {
                throw PressRefused(reason: "a drop needs ownerPid or --owner-pid")
            }
            if let reason = PressGuard.refusal(at: target, owner: .pid(pid)) {
                throw PressRefused(reason: "drop refused: \(reason)")
            }
            Input.mouseUp(at: target)
            return "drop at \(target) on pid \(pid)"
        case "drag":
            // The path was validated before the scenario started: two or more [x, y] points.
            let pts = (step.path ?? []).map { CGPoint(x: $0[0], y: $0[1]) }
            guard let first = pts.first else { return "empty path" }
            Input.move(to: first)
            usleep(30_000)
            try check(first, step)
            Input.mouseDown(at: first, drag: true)
            usleep(60_000)
            let segment = (step.duration ?? 0.6) / Double(max(1, pts.count - 1))
            for p in pts.dropFirst() { Input.glide(to: p, duration: segment, dragging: true) }
            return "path of \(pts.count) points (mouse still down)"
        case "dragto":
            let target: CGPoint
            if let label = step.label, let pid = step.labelPid {
                let hit: AXFind.Element
                switch AXFind.single(pid: pid, matching: label) {
                case .success(let element): hit = element
                case .failure(let problem): throw PressRefused(reason: problem.reason)
                }
                target = CGPoint(x: hit.frame.midX, y: hit.frame.midY)
            } else {
                target = point(step)
            }
            Input.glide(to: target, duration: step.duration ?? 0.4, dragging: true)
            return "\(target) (mouse still down)"
        case "swipe":
            Input.swipe(dx: step.dx ?? 0, dy: step.dy ?? 0, steps: 12, duration: step.duration ?? 0.2,
                        lift: step.lift ?? true, momentum: step.momentum ?? 0)
            return "dx=\(step.dx ?? 0) dy=\(step.dy ?? 0) lift=\(step.lift ?? true) momentum=\(step.momentum ?? 0)"
        case "swipeend":
            Input.swipeEnd(momentum: step.momentum ?? 0)
            return "momentum=\(step.momentum ?? 0)"
        case "key":
            // Key names were validated before the scenario started.
            guard let name = step.key, let key = Self.mediaKeys[name] else { return "unknown key \(step.key ?? "")" }
            switch PressGuard.screenState() {
            case .clear: break
            case .locked: throw PressRefused(reason: "the screen is locked")
            case .missionControlOpen: throw PressRefused(reason: "Mission Control is open")
            case .unknown(let reason): throw PressRefused(reason: reason)
            }
            Input.press(key)
            return name
        case "shell":
            // The command was validated before the scenario started. It runs to completion here,
            // so later steps follow its effect, and any failure stops the scenario.
            guard let command = step.command else { return "no command" }
            let name = String(format: "step %d (shell at %.2f s)", index, step.at)
            let outcome = ShellStep.run(command, timeout: Self.shellTimeout, grace: Self.shellGracePeriod) { group in
                self.lock.withLock { self.shellGroup = group }
            }
            lock.withLock { shellGroup = nil }
            switch outcome {
            case .exited(0):
                return command
            case .exited(let status):
                throw StepFailed(reason: "\(name) exited with status \(status): \(command)")
            case .signalled(let signal):
                throw StepFailed(reason: "\(name) was killed by signal \(signal): \(command)")
            case .couldNotStart(let error):
                throw StepFailed(reason: "\(name) could not start: \(String(cString: strerror(error))): \(command)")
            case .timedOut(let stopped):
                throw StepFailed(reason: "\(name) did not finish within \(Int(Self.shellTimeout)) s and "
                    + (stopped ? "its process group was stopped" : "its process group could not be stopped") + ": \(command)")
            }
        case "notify":
            Notify.post(step.command ?? "", object: step.note, pid: step.pid)
            return "\(step.command ?? "") \(step.note ?? "")" + (step.pid.map { " pid=\($0)" } ?? "")
        case "mark", "end":
            return step.note ?? ""
        default:
            return "unknown action"
        }
    }
}


/// Runs one shell step as the leader of its own process group, so a timeout can stop everything
/// it started: SIGTERM to the group, up to `grace` seconds to exit, then SIGKILL to the group,
/// and only then a verdict. Signals the probe ignores (it ignores SIGINT, SIGTERM and SIGHUP while
/// a scenario runs) are reset to their defaults in the child, so the group can be stopped.
enum ShellStep {
    enum Outcome: Equatable {
        case exited(Int32)
        case signalled(Int32)
        case couldNotStart(Int32)
        /// Whether the shell was reaped and no process was left in its group.
        case timedOut(stopped: Bool)
    }

    static func run(_ command: String, timeout: Double, grace: Double, started: (pid_t) -> Void) -> Outcome {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var everySignal = ~sigset_t(0)
        var noSignal = sigset_t(0)
        posix_spawnattr_setsigdefault(&attributes, &everySignal)
        posix_spawnattr_setsigmask(&attributes, &noSignal)
        let arguments = ["/bin/sh", "-c", command].map { strdup($0) }
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, "/bin/sh", nil, &attributes, arguments + [nil], environ)
        guard spawned == 0 else { return .couldNotStart(spawned) }
        started(pid)

        if let status = reap(pid, until: Clock.now() + timeout) { return outcome(status) }
        killpg(pid, SIGTERM)
        if reap(pid, until: Clock.now() + grace) == nil {
            killpg(pid, SIGKILL)
            _ = reap(pid, until: Clock.now() + 1)
        }
        // The group is the shell's pid; it is gone once the shell is reaped and kill finds no member.
        killpg(pid, SIGKILL)
        let deadline = Clock.now() + 1
        while killpg(pid, 0) == 0 || errno != ESRCH {
            if Clock.now() > deadline { return .timedOut(stopped: false) }
            usleep(10_000)
        }
        return .timedOut(stopped: reaped(pid))
    }

    /// Waits for `pid` until `deadline`, returning its wait status, or nil if it is still running.
    private static func reap(_ pid: pid_t, until deadline: Double) -> Int32? {
        while true {
            var status: Int32 = 0
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid { return status }
            if result == -1, errno != EINTR { return nil }
            if Clock.now() > deadline { return nil }
            usleep(10_000)
        }
    }

    /// True once `pid` is no longer this process's child (it was reaped).
    private static func reaped(_ pid: pid_t) -> Bool {
        var status: Int32 = 0
        return waitpid(pid, &status, WNOHANG) == -1 && errno == ECHILD
    }

    private static func outcome(_ status: Int32) -> Outcome {
        // WIFEXITED / WEXITSTATUS / WTERMSIG, which Swift does not import.
        let signal = status & 0x7f
        return signal == 0 ? .exited((status >> 8) & 0xff) : .signalled(signal)
    }
}
