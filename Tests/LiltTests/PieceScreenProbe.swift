import AppKit
@testable import LiltCore
import SwiftUI
import Testing
@testable import Lilt

/// The real windows on the runner's real screen, with a hand that the test moves, photographed.
@MainActor
@Suite("Piece screen probe", .serialized, .enabled(if: ProcessInfo.processInfo.environment["LILT_SCREEN"] != nil))
struct PieceScreenProbe {
    @Test func pull() async throws {
        let folder = ProcessInfo.processInfo.environment["LILT_SCREEN"]!
        let screen = NSScreen.screens[0]
        print("SCREEN", screen.frame, screen.visibleFrame, screen.backingScaleFactor)
        let wall = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        wall.contentView = NSHostingView(rootView: HStack(spacing: 0) {
            LinearGradient(colors: [Color(red: 0.30, green: 0.36, blue: 0.52), Color(red: 0.56, green: 0.44, blue: 0.52)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Color(white: 0.95)
        })
        wall.level = .normal
        wall.orderFrontRegardless()
        let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)
        let island = IslandController(notch: notch, behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        island.watchClicks = { _ in nil }
        let artwork = ArtworkProvider(), actions = IslandActions()
        let window = IslandWindow(controller: island, actions: actions, artwork: artwork)
        window.host.mouseLocation = { NSPoint(x: 5, y: 5) }
        window.place(IslandPlacement(screenID: 0, screenFrame: screen.frame, notch: notch, notchCenterX: screen.frame.midX), canvas: island.canvasSize)
        window.show()
        let host = ActivityHost(controller: island)
        let pieces = PieceController(controller: island, actions: actions, artwork: artwork, defaults: MemoryDefaults())
        pieces.islandFrame = { window.panel.frame }
        var hand = NSPoint.zero, down = false
        pieces.mouse = { hand }
        pieces.buttons = { down ? 1 : 0 }
        var draws: [ObjectIdentifier: (TimeInterval) -> Void] = [:]
        pieces.everyFrame = { view, draw in
            let id = ObjectIdentifier(view)
            draws[id] = draw
            return { draws[id] = nil }
        }
        island.onModelChange = { pieces.sync($0) }
        island.onPieceAlert = { pieces.alert($0, $1) }
        let cover = NSImage(size: NSSize(width: 480, height: 480), flipped: false) { rect in
            NSGradient(colors: [NSColor(hue: 0.03, saturation: 0.75, brightness: 0.45, alpha: 1), NSColor(hue: 0.12, saturation: 0.55, brightness: 0.98, alpha: 1)])?.draw(in: rect, angle: 270)
            NSColor.white.setFill(); NSBezierPath(ovalIn: NSRect(x: 260, y: 200, width: 140, height: 140)).fill()
            return true
        }
        artwork.store(cover, for: "a"); artwork.want("a", holdPrevious: false)
        host.upsert(Activity(id: "nowplaying", source: "nowplaying", priority: .ambient, content: .nowPlaying(NowPlayingContent(
            title: "Golden Hour", artist: "The Paper Lanterns", album: "Low Sun", sourceBundleID: nil, isPlaying: true, duration: 214, elapsed: 83, elapsedAnchor: Date(), artworkID: "a")), startedAt: Date()))
        host.upsert(Activity(id: "tea", source: "timer", priority: .active, content: .timer(TimerContent(label: "Tea", duration: 240, endsAt: Date() + 170)), startedAt: Date()))
        try await Task.sleep(for: .seconds(1.5))

        var number = 0
        func shot(_ name: String, wait: Int = 60) async throws {
            try await Task.sleep(for: .milliseconds(wait))
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            let area = CGRect(x: screen.frame.midX - 330, y: 0, width: 660, height: 560)
            task.arguments = ["-x", "-R\(Int(area.minX)),0,\(Int(area.width)),\(Int(area.height))", "\(folder)/\(String(format: "%02d", number))-\(name).png"]
            try task.run()
            while task.isRunning { try await Task.sleep(for: .milliseconds(10)) }
            number += 1
        }
        func frames(_ n: Int) { for _ in 0..<n { for draw in Array(draws.values) { draw(1 / 120) } } }
        func at(_ x: Double, _ y: Double) -> NSPoint { NSPoint(x: screen.frame.midX + x, y: screen.frame.maxY - y) }
        func drag(to x: Double, _ y: Double, over n: Int) {
            let from = hand, to = at(x, y)
            for i in 1...n {
                hand = NSPoint(x: from.x + (to.x - from.x) * Double(i) / Double(n), y: from.y + (to.y - from.y) * Double(i) / Double(n))
                pieces.pressMoved(); frames(1)
            }
        }
        try await shot("closed")
        hand = at(-40, 16); down = true
        island.send(.clicked)
        pieces.pressed("tea", click: .clicked)
        try await shot("pressed", wait: 40)
        for (i, y) in [30.0, 45, 60, 80, 100, 120, 135, 148].enumerated() {
            drag(to: -40 + Double(i) * 6, y, over: 6)
            try await shot("pull-\(Int(y))", wait: i < 3 ? 40 : 200)
        }
        drag(to: 12, 160, over: 4)
        try await shot("part-a", wait: 1)
        frames(3); try await shot("part-b", wait: 30)
        frames(3); try await shot("part-c", wait: 60)
        frames(8); try await shot("part-d", wait: 400)
        drag(to: 60, 330, over: 20); frames(60)
        try await shot("held", wait: 400)
        drag(to: 20, 140, over: 20); frames(30)
        try await shot("near", wait: 300)
        drag(to: 0, 80, over: 10); frames(30)
        try await shot("joined", wait: 400)
        down = false
        for i in 0..<5 { frames(5); try await shot("home-\(i)", wait: 30) }
        frames(200)
        try await shot("home-done", wait: 700)
        // The bubble's activity, and an open page's.
        hand = at(120, 16); down = true
        pieces.pressed("nowplaying", click: nil)
        drag(to: 140, 100, over: 20); frames(20)
        try await shot("music-pull", wait: 300)
        drag(to: 150, 300, over: 20); frames(60)
        down = false; frames(1)
        try await shot("music-let-go", wait: 300)
        frames(200)
        hand = at(150, 300); down = true
        for piece in pieces.pieces { piece.host.mouseDown(with: .init()); hand.x += 5; piece.host.dragged(); pieces.setForm(piece, .full) }
        drag(to: 90, 330, over: 10); drag(to: 300, 520, over: 5)
        down = false; frames(400)
        host.upsert(Activity(id: "rice", source: "timer", priority: .active, content: .timer(TimerContent(label: "Rice", duration: 720, endsAt: Date() + 431)), startedAt: Date()))
        var ledger = AgentLedger()
        func hook(_ payload: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: ["agent": "claude", "cwd": "/Users/me/code/lilt", "payload": payload]), let event = AgentHookProtocol.parse(data: data, now: Date()) else { return }
            for effect in ledger.reduce(.hook(event, requestID: "one", isInFront: false), now: Date()) { if case .publish(let activity, let alert) = effect { host.upsert(activity, alert: alert) } }
        }
        hook(["hook_event_name": "UserPromptSubmit", "session_id": "s", "prompt": "Tidy up the build folder"])
        hook(["hook_event_name": "PreToolUse", "session_id": "s", "tool_name": "Bash", "tool_input": ["command": "swift build"]])
        func put(_ id: ActivityID, _ form: PieceForm, _ x: Double, _ y: Double) {
            pieces.float(id); frames(300)
            guard let piece = pieces.pieces.last else { return }
            pieces.setForm(piece, form)
            hand = NSPoint(x: piece.motion.center.x, y: screen.frame.maxY - piece.motion.center.y); down = true
            piece.host.mouseDown(with: .init()); hand.x -= 5; piece.host.dragged()
            drag(to: x, y, over: 30); frames(60); down = false; frames(300)
        }
        put("tea", .full, -400, 200)
        put("rice", .drop, 480, 80)
        put(AgentLedger.activityID, .card, -200, 640)
        try await shot("all", wait: 700)
        print("PIECES", pieces.pieces.map { "\($0.id) \($0.motion.center) \($0.panel.frame) \($0.panel.level.rawValue) \($0.panel.isVisible)" })
        try await Task.sleep(for: .milliseconds(700))
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "\(folder)/99-screen.png"]
        try task.run(); while task.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        for piece in pieces.pieces { piece.panel.orderOut(nil) }
        window.panel.orderOut(nil); wall.orderOut(nil)
    }
}
