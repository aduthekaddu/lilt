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
    /// The app (its display name) a press step must reach. `ownerPid` wins when both are set.
    var owner: String?
    var ownerPid: Int32?
    /// For `dragto`: an accessibility label to aim at, looked up in `labelPid`'s windows when the
    /// step runs, so a target that only exists mid-drag (a tray summoned by a shake) can be hit.
    var label: String?
    var labelPid: Int32?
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
    /// Owner for press steps that do not name one.
    let defaultOwner: Owner?
    /// Set when the guard stopped the scenario before a press.
    private(set) var aborted: String?
    /// Where the current drag pressed the button, to carry it back if the scenario stops early.
    private var dragOrigin: CGPoint?
    private var events: [String] = ["t,action,detail"]

    init(scenario: Scenario, outDir: URL, defaultOwner: Owner? = nil) {
        self.scenario = scenario
        self.outDir = outDir
        self.defaultOwner = defaultOwner
    }

    /// What makes a scenario unsafe to start: an unknown action, a malformed drag path, a press
    /// while the button is already down, or a button still down at the end. Checked before any
    /// input, so a refused press never leaves the button held.
    static func problems(in scenario: Scenario) -> [String] {
        var problems: [String] = []
        var buttonDown = false
        for (i, step) in scenario.steps.sorted(by: { $0.at < $1.at }).enumerated() {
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
            case "up":
                buttonDown = false
            case "dragto":
                if !buttonDown { problems.append("step \(i): dragto needs a drag in progress") }
                if step.label == nil, step.x == nil || step.y == nil { problems.append("step \(i): dragto needs a label or x and y") }
                if step.label != nil, step.labelPid == nil { problems.append("step \(i): dragto with a label needs labelPid") }
            case "key", "swipe":
                // Steps that can be refused, or that make no sense mid-press, stay outside a press.
                if buttonDown { problems.append("step \(i): \(step.action) while the button is down") }
            case "move", "glide", "shell", "notify", "mark", "end":
                break
            default:
                problems.append("step \(i): unknown action \(step.action)")
            }
            if step.action == "end" { break }
        }
        if buttonDown { problems.append("the scenario ends with the button down") }
        return problems
    }

    func run() async throws {
        try FileManager.default.createDirectory(at: outDir.appendingPathComponent("frames"), withIntermediateDirectories: true)
        let start = Clock.now() + 0.3
        var recorder: RegionRecorder?
        if let spec = scenario.capture {
            let r = RegionRecorder(spec: spec, outDir: outDir, startTime: start)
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
                events.append(String(format: "%.5f,abort,%@", fired, refused.reason.replacingOccurrences(of: ",", with: ";")))
                aborted = refused.reason
                break
            }
            events.append(String(format: "%.5f,%@,%@", fired, step.action, detail.replacingOccurrences(of: ",", with: ";")))
            if step.action == "end" { break }
        }
        // Validation keeps refusals outside a press, but never leave the button held on any exit.
        // A drag that stopped early goes back to where it started first, so the file lands back
        // on its source instead of on whatever happens to be under the pointer.
        if Input.buttonHeld {
            if let dragOrigin { Input.glide(to: dragOrigin, duration: 0.4, dragging: true) }
            Input.mouseUp(at: Input.cursor)
        }
        await recorder?.stop()
        let text = events.joined(separator: "\n") + "\n"
        try text.write(to: outDir.appendingPathComponent("events.csv"), atomically: true, encoding: .utf8)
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

    private func point(_ step: Step) -> CGPoint {
        CGPoint(x: step.x ?? Input.cursor.x, y: step.y ?? Input.cursor.y)
    }

    /// Throws unless a press at `point`, made right now, would reach the step's owner.
    private func check(_ point: CGPoint, _ step: Step) throws {
        let owner = step.ownerPid.map { Owner.pid($0) } ?? step.owner.map(Owner.name) ?? defaultOwner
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
            Input.mouseUp(at: point(step))
            return "\(point(step))"
        case "drag":
            // The path was validated before the scenario started: two or more [x, y] points.
            let pts = (step.path ?? []).map { CGPoint(x: $0[0], y: $0[1]) }
            guard let first = pts.first else { return "empty path" }
            Input.move(to: first)
            usleep(30_000)
            try check(first, step)
            Input.mouseDown(at: first)
            dragOrigin = first
            usleep(60_000)
            let segment = (step.duration ?? 0.6) / Double(max(1, pts.count - 1))
            for p in pts.dropFirst() { Input.glide(to: p, duration: segment, dragging: true) }
            return "path of \(pts.count) points (mouse still down)"
        case "dragto":
            let target: CGPoint
            if let label = step.label, let pid = step.labelPid {
                let matches = AXFind.elements(pid: pid, matching: label)
                guard let hit = matches.first(where: { $0.role == "AXButton" }) ?? matches.first else {
                    throw PressRefused(reason: "no element labelled '\(label)' in pid \(pid)")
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
            let map: [String: Input.MediaKey] = [
                "volume_up": .volumeUp, "volume_down": .volumeDown, "mute": .mute,
                "brightness_up": .brightnessUp, "brightness_down": .brightnessDown,
                "play": .play, "next": .next, "previous": .previous,
                "illumination_up": .illuminationUp, "illumination_down": .illuminationDown,
            ]
            guard let name = step.key, let key = map[name] else { return "unknown key \(step.key ?? "")" }
            switch PressGuard.screenState() {
            case .clear: break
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
            DistributedNotificationCenter.default().postNotificationName(Notification.Name(step.command ?? ""), object: step.note, userInfo: nil, deliverImmediately: true)
            return "\(step.command ?? "") \(step.note ?? "")"
        case "mark", "end":
            return step.note ?? ""
        default:
            return "unknown action"
        }
    }
}
