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
}

/// A press the guard refused; the scenario stops there.
struct PressRefused: Error {
    let reason: String
}

struct Scenario: Codable {
    var name: String
    var capture: CaptureSpec?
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
    /// before any input, so a refused step never leaves the button held.
    static func problems(in scenario: Scenario, defaultOwnerPid: pid_t? = nil) -> [String] {
        var problems: [String] = []
        if let capture = scenario.capture { problems += Self.problems(in: capture) }
        var buttonDown = false
        var dragging = false
        for (i, step) in scenario.steps.sorted(by: { $0.at < $1.at }).enumerated() {
            if !step.at.isFinite || step.at < 0 { problems.append("step \(i): at must be a time of 0 or more") }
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
            case "notify":
                if let pid = step.pid, pid <= 0 { problems.append("step \(i): notify pid must be positive, not \(pid)") }
            case "move", "glide", "shell", "mark", "end":
                break
            default:
                problems.append("step \(i): unknown action \(step.action)")
            }
            if step.action == "end" { break }
        }
        if buttonDown { problems.append("the scenario ends with the button down") }
        return problems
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
        for step in scenario.steps.sorted(by: { $0.at < $1.at }) {
            Clock.sleep(until: start + step.at)
            let fired = Clock.now() - start
            let detail: String
            do {
                detail = try perform(step)
            } catch let refused as PressRefused {
                record(fired, "abort", refused.reason)
                aborted = refused.reason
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
    private func perform(_ step: Step) throws -> String {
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
            Input.swipe(dx: step.dx ?? 0, dy: step.dy ?? 0, steps: 12, duration: step.duration ?? 0.2)
            return "dx=\(step.dx ?? 0) dy=\(step.dy ?? 0)"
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
            guard let command = step.command else { return "no command" }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            try? process.run()
            return command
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
