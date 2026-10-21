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
    /// The app whose window must be under the pointer for a press step to go ahead.
    var owner: String?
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
    let defaultOwner: String?
    /// Set when a guard stopped the scenario before a press.
    private(set) var aborted: String?
    private var events: [String] = ["t,action,detail"]
    private static let presses: Set<String> = ["click", "rightclick", "down", "drag"]

    init(scenario: Scenario, outDir: URL, defaultOwner: String? = nil) {
        self.scenario = scenario
        self.outDir = outDir
        self.defaultOwner = defaultOwner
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
            if Self.presses.contains(step.action),
               let refusal = PressGuard.refusal(at: pressPoint(step), owner: step.owner ?? defaultOwner) {
                events.append(String(format: "%.5f,abort,%@", fired, refusal.replacingOccurrences(of: ",", with: ";")))
                aborted = refusal
                break
            }
            let detail = perform(step)
            events.append(String(format: "%.5f,%@,%@", fired, step.action, detail.replacingOccurrences(of: ",", with: ";")))
            if step.action == "end" { break }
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

    /// Where a press step puts the button down.
    private func pressPoint(_ step: Step) -> CGPoint {
        if step.action == "drag", let first = step.path?.first, first.count == 2 { return CGPoint(x: first[0], y: first[1]) }
        return point(step)
    }

    private func perform(_ step: Step) -> String {
        switch step.action {
        case "move":
            Input.move(to: point(step))
            return "\(point(step))"
        case "glide":
            Input.glide(to: point(step), duration: step.duration ?? 0.25)
            return "\(point(step)) over \(step.duration ?? 0.25)s"
        case "click":
            Input.click(at: point(step))
            return "\(point(step))"
        case "rightclick":
            Input.click(at: point(step), right: true)
            return "\(point(step))"
        case "down":
            Input.mouseDown(at: point(step))
            return "\(point(step))"
        case "up":
            Input.mouseUp(at: point(step))
            return "\(point(step))"
        case "drag":
            let pts = (step.path ?? []).map { CGPoint(x: $0[0], y: $0[1]) }
            guard let first = pts.first else { return "empty path" }
            Input.move(to: first)
            usleep(30_000)
            Input.mouseDown(at: first)
            usleep(60_000)
            let segment = (step.duration ?? 0.6) / Double(max(1, pts.count - 1))
            for p in pts.dropFirst() { Input.glide(to: p, duration: segment, dragging: true) }
            return "path of \(pts.count) points (mouse still down)"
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
