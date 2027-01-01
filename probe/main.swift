import AppKit
import LiltCore
// Drives the app's own mixer and listener with real taps. Only on a throwaway Mac.
setvbuf(stdout, nil, _IOLBF, 0)
func say(_ s: String) { print(String(format: "%8.3f ", CFAbsoluteTimeGetCurrent().truncatingRemainder(dividingBy: 10000)) + s) }
let args = Array(CommandLine.arguments.dropFirst())
@MainActor final class Follower: SoundFollower { var calls = 0; func soundChanged() { calls += 1; say("bars: the sound is back") } }
@MainActor func wait(_ seconds: Double) {
    let end = Date() + seconds
    while let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
}

@MainActor func drive() {
    NSApplication.shared.setActivationPolicy(.accessory)
    let leave = SoundLeave()
    switch args[0] {
    case "mixer":   // mixer <name> <step,step…>: each step is a volume, "mute", "wait:<s>", "close", "open", "off", "on", "output:<name>"
        let desk = MixerDesk.make(leave)
        desk.start(); desk.setWatching(true)
        var last = MixerLedger(), lastOut: MixerOutput?
        @MainActor func look() {
            if desk.ledger != last { last = desk.ledger; say("mixer: \(last.access) " + last.apps.map { "\($0.name) \($0.volume)\($0.isMuted ? " muted" : "") plays \($0.isPlaying)" }.joined(separator: "; ")) }
            if desk.output != lastOut { lastOut = desk.output; say("mixer: output \(lastOut.map { "\($0.name) \($0.level ?? -1) \($0.isMuted)" } ?? "none")") }
        }
        @MainActor func run(_ seconds: Double) { let end = Date() + seconds; while Date() < end { RunLoop.main.run(until: min(end, Date() + 0.02)); look() } }
        run(0.5)
        for step in args[2].split(separator: ",").map(String.init) {
            let app = desk.ledger.apps.first { $0.name == args[1] }?.id ?? "?"
            say("mixer: do \(step)")
            if step == "mute" { desk.toggleMute(of: app) } else if step == "close" { desk.setWatching(false) } else if step == "open" { desk.setWatching(true) }
            else if step == "off" { desk.stop() } else if step == "on" { desk.start() }
            else if step.hasPrefix("wait:") { run(Double(step.dropFirst(5))!) }
            else if step.hasPrefix("output:") { AudioDevices.outputs().filter { $0.device.name.contains(step.dropFirst(7)) }.forEach { AudioDevices.setDefaultOutput($0.device.id) } }
            else if step == "outputs" { say("mixer: outputs " + AudioDevices.outputs().map { "\($0.device.name)\($0.checked ? "*" : "")" }.joined(separator: ", ")) }
            else if step.hasPrefix("drag:") { for i in 0...40 { desk.setVolume(Double(i) / 40, of: app); run(0.016) } }
            else if let volume = Double(step) { desk.setVolume(volume, of: app) }
            run(0.9)
            say(String(format: "mixer: peak %.3f", desk.peak(of: app)))
        }
    case "bars":    // bars <player> <seconds>
        let listener = SoundListener.make(leave)!, follower = Follower()
        say("bars: join"); listener.join(follower, player: args[1])
        let end = Date() + Double(args[2])!
        var last = "", n = 0, quiet = 0
        while Date() < end {
            RunLoop.main.run(until: Date() + 1 / 30)
            if listener.isQuiet { quiet += 1; if quiet == 1 { say("bars: quiet, nobody draws") }; continue }
            quiet = 0
            let heights = listener.heights(at: CACurrentMediaTime()); n += 1
            let text = heights.map { h in (0..<4).map { String(format: "%.2f", h[$0]) }.joined(separator: " ") } ?? "made up"
            if text != last { last = text; print(String(format: "%8.3f BARS ", CFAbsoluteTimeGetCurrent().truncatingRemainder(dividingBy: 10000)) + text) }
        }
        say("bars: leave"); listener.leave(ObjectIdentifier(follower))
        while listener.isListening { RunLoop.main.run(until: Date() + 0.005) }
        say("bars: closed, leave \(leave.state)"); wait(0.5)
    case "cost":    // cost <ticked|live|still> <seconds>: one set of bars in a window of its own
        let listener = SoundListener.make(leave)!
        NSApp.finishLaunching()
        let window = NSWindow(contentRect: NSRect(x: 300, y: 500, width: 60, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
        window.backgroundColor = .black; window.level = .floating
        let bars = VisualizerView(frame: NSRect(x: 21, y: 13, width: 18, height: 14))
        window.contentView!.wantsLayer = true; window.contentView!.addSubview(bars); window.orderFrontRegardless()
        bars.update(isPlaying: true, color: .systemPink, mode: VisualizerMode(rawValue: args[1])!, tintEase: nil, player: "dev.lilt.probe.play", listener: args[1] == "live" ? listener : nil)
        func spent() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
        wait(3); say("cost \(args[1]): begins ticking \(bars.isTicking) listening \(listener.isListening)"); let a = spent(); wait(Double(args[2])!)
        say(String(format: "cost %@: app %.2f %% of a core, ticking %@", args[1], (spent() - a) / Double(args[2])! * 100, "\(bars.isTicking)"))
        bars.update(isPlaying: false, color: .systemPink, mode: VisualizerMode(rawValue: args[1])!, tintEase: nil, player: "dev.lilt.probe.play", listener: listener)
        let end = Date(); while listener.isListening || bars.isTicking { RunLoop.main.run(until: Date() + 0.005) }
        say(String(format: "cost %@: paused, link and tap gone after %.3f s", args[1], Date().timeIntervalSince(end)))
    case "blink":   // blink <player> <times>: bars that come and go, as on pause and play
        let listener = SoundListener.make(leave)!, follower = Follower()
        for _ in 0..<Int(args[2])! { say("blink: join"); listener.join(follower, player: args[1]); wait(1); _ = listener.heights(at: CACurrentMediaTime()); listener.leave(ObjectIdentifier(follower)); wait(0.7) }
    case "ask":
        let listener = SoundListener.make(leave)!
        say("ask"); listener.ask(); wait(3); say("ask: \(leave.state) listening \(listener.isListening)")
    default: break
    }
    say("quits")
}
MainActor.assumeIsolated { drive() }
