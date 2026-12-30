import AppKit
import LiltCore
import SwiftUI
@testable import Lilt

/// One picture of the gallery: what is fed to the island, and how it is looked at.
@MainActor
struct GalleryScene {
    enum Look { case compact, peek, open(ActivityID?) }

    let name: String
    let look: Look
    let feed: (Rig) -> Void

    /// The real island and its real views, off screen.
    @MainActor
    final class Rig {
        let controller: IslandController
        let host: ActivityHost
        let artwork = ArtworkProvider()
        let companion = CompanionModel()
        var ledger = AgentLedger()
        var clock = Date()

        init(openSize: OpenSize) {
            controller = IslandController(notch: GalleryTests.notch, behavior: IslandBehavior(haptics: false), motion: MotionSystem(), openSize: openSize)
            controller.watchClicks = { _ in nil }
            host = ActivityHost(controller: controller)
        }

        /// Sends hook payloads through the parser and the ledger, as `lilt hook` does.
        func hook(_ agent: String, _ payload: [String: Any], after seconds: TimeInterval = 1) {
            clock += seconds
            let envelope: [String: Any] = ["agent": agent, "cwd": payload["cwd"] ?? "/Users/me/code/lilt", "term_program": "ghostty", "payload": payload]
            guard let data = try? JSONSerialization.data(withJSONObject: envelope), let event = AgentHookProtocol.parse(data: data) else { return }
            for effect in ledger.handle(event, approvalRequestID: event.isBlocking ? UUID().uuidString : nil, now: clock) {
                switch effect {
                case .publish(let activity, let alert): host.upsert(activity, alert: alert)
                case .end(let id): host.end(id)
                default: break
                }
            }
        }
    }

    func draw(to folder: URL, openSize: OpenSize = .standard) async throws {
        let rig = Rig(openSize: openSize)
        feed(rig)
        switch look {
        case .compact:
            rig.controller.send(.dismissPeek)
        case .peek:
            break
        case .open(let id):
            rig.controller.send(.dismissPeek)
            rig.controller.send(.command(.expand))
            if let id { rig.controller.send(.selectPage(.activity(id))) } else { rig.controller.send(.selectPage(.home)) }
        }
        let canvas = rig.controller.canvasSize
        let view = IslandEnvironment(state: rig.controller.state, actions: IslandActions(), artwork: rig.artwork, companion: rig.companion) { _ in }
            .frame(width: canvas.width, height: canvas.height)
            .background(Self.wallpaper)
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: canvas.width, height: canvas.height), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = hosting
        window.alphaValue = 0
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(900))
        hosting.layoutSubtreeIfNeeded()
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.width * scale), pixelsHigh: Int(canvas.height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32) else { return }
        rep.size = canvas
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
        window.orderOut(nil)
        window.contentView = nil
    }

    private static var wallpaper: some View {
        LinearGradient(colors: [Color(red: 0.30, green: 0.36, blue: 0.52), Color(red: 0.56, green: 0.44, blue: 0.52)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

extension GalleryScene {
    static let session = "0f3c-gallery"

    private static func working(_ rig: Rig) {
        rig.hook("claude", ["hook_event_name": "SessionStart", "session_id": session])
        rig.hook("claude", ["hook_event_name": "UserPromptSubmit", "session_id": session, "prompt": "Make the island remember its page when a call ends"])
        rig.hook("claude", ["hook_event_name": "PreToolUse", "session_id": session, "tool_name": "Read", "tool_use_id": "a", "tool_input": ["file_path": "/Users/me/code/lilt/Sources/LiltCore/IslandModel.swift"]])
        rig.hook("claude", ["hook_event_name": "PostToolUse", "session_id": session, "tool_name": "Read", "tool_use_id": "a", "tool_input": ["file_path": "/Users/me/code/lilt/Sources/LiltCore/IslandModel.swift"]])
        rig.hook("claude", ["hook_event_name": "PreToolUse", "session_id": session, "tool_name": "Edit", "tool_use_id": "b", "tool_input": [
            "file_path": "/Users/me/code/lilt/Sources/LiltCore/IslandModel.swift",
            "old_string": "    case .callEnded:\n        page = .home\n        send(.collapse)",
            "new_string": "    case .callEnded:\n        page = lastPage ?? .home\n        lastPage = nil\n        send(.collapse)",
        ]])
    }

    static let all: [GalleryScene] = [
        GalleryScene(name: "agent-compact", look: .compact, feed: working),
        GalleryScene(name: "agent-open-working", look: .open(ActivityID("agent:\(session)")), feed: working),
        GalleryScene(name: "agent-peek-approval", look: .peek) { rig in
            working(rig)
            rig.hook("claude", ["hook_event_name": "PermissionRequest", "session_id": session, "tool_name": "Bash", "tool_input": ["command": "npx prisma migrate deploy"]])
        },
        GalleryScene(name: "agent-open-approval", look: .open(ActivityID("agent:\(session)"))) { rig in
            working(rig)
            rig.hook("claude", ["hook_event_name": "PermissionRequest", "session_id": session, "tool_name": "Bash", "tool_input": ["command": "npx prisma migrate deploy"]])
        },
        GalleryScene(name: "agent-open-done", look: .open(ActivityID("agent:\(session)"))) { rig in
            working(rig)
            rig.hook("claude", ["hook_event_name": "Stop", "session_id": session, "last_assistant_message": "The island now returns to the page it showed before the call."])
        },
        GalleryScene(name: "home", look: .open(nil)) { _ in },
    ]
}
