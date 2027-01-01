import AppKit
import LiltCore
import SwiftUI
@testable import Lilt

/// One picture of the gallery: what is fed to the island, and how it is looked at.
@MainActor
struct GalleryScene {
    enum Look {
        case compact, peek, open(ActivityID?), duo, line
        /// The agents' page while two fingers hold the card so many points from its place.
        case swiping(Double)
        /// An activity outside the island, with the pointer on it or not.
        case piece(ActivityID, PieceForm, pointer: Bool = false)
    }

    let name: String
    let look: Look
    let feed: (Rig) -> Void

    /// The real island and its real views, off screen.
    @MainActor
    final class Rig {
        let controller: IslandController
        let host: ActivityHost
        let artwork = ArtworkProvider()
        let actions = IslandActions()
        let companion = CompanionModel()
        var ledger = AgentLedger()
        var clock = Date()
        /// The tune that was asked for last.
        var played = 0

        init(openSize: OpenSize) {
            controller = IslandController(notch: GalleryTests.notch, behavior: IslandBehavior(haptics: false), motion: MotionSystem(), openSize: openSize)
            controller.watchClicks = { _ in nil }
            controller.state.showsCompanion = true
            host = ActivityHost(controller: controller)
        }

        /// Sends hook payloads through the parser and the ledger, as `lilt hook` does.
        func hook(_ agent: String, _ payload: [String: Any], folder: String = "/Users/me/code/lilt", after seconds: TimeInterval = 1, listens: Bool = false) {
            clock += seconds
            guard let data = try? JSONSerialization.data(withJSONObject: ["agent": agent, "cwd": folder, "place": ["bundle_id": "com.apple.Terminal"], "listens": listens, "payload": payload]),
                  let event = AgentHookProtocol.parse(data: data, now: clock) else { return }
            send(.hook(event, requestID: UUID().uuidString, isInFront: false))
        }

        func send(_ event: AgentLedgerEvent) {
            for effect in ledger.reduce(event, now: clock) {
                switch effect {
                case .publish(let activity, let alert): host.upsert(activity, alert: alert)
                case .end: host.end(AgentLedger.activityID)
                case .play(let playback): played = playback.id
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
        case .duo:
            for event: IslandEvent in [.dismissPeek, .command(.expand), .toggleDuo] { rig.controller.send(event) }
        case .line:
            rig.controller.send(.openLine)
        case .swiping(let points):
            // Fingers that say nothing for a while let go. These hold on.
            rig.controller.after = { _, _ in }
            for event: IslandEvent in [.dismissPeek, .command(.expand), .selectPage(.activity(AgentLedger.activityID))] { rig.controller.send(event) }
            rig.controller.agentSwipeBegan(at: 0)
            for y in [points < 0 ? -10 : 10, points] { rig.controller.send(.agentSwipe(.moved(x: 0, y: y, at: 0.1))) }
        case .piece:
            break
        }
        if case .piece(let id, let form, let isUnderPointer) = look {
            guard let activity = rig.controller.model.activities[id] else { return }
            let piece = PieceState(activity: activity)
            (piece.form, piece.next, piece.isUnderPointer) = (form, form == .full ? .drop : .full, isUnderPointer)
            let canvas = CGSize(width: piece.shape.width + 70, height: piece.shape.height + 70)
            let view = PieceView(piece: piece, island: rig.controller.state, actions: IslandActions(), artwork: rig.artwork, commands: PieceCommands())
                .frame(width: canvas.width, height: canvas.height).background(Self.wallpaper)
            return try await Self.draw(view, canvas: canvas, to: folder.appendingPathComponent(name + ".png"))
        }
        let canvas = rig.controller.canvasSize
        let view = IslandEnvironment(state: rig.controller.state, actions: rig.actions, artwork: rig.artwork, companion: rig.companion) { _ in }
            .frame(width: canvas.width, height: canvas.height)
            .background(Self.wallpaper)
        try await Self.draw(view, canvas: canvas, to: folder.appendingPathComponent(name + (openSize == .standard ? "" : "-\(openSize)") + ".png"))
    }

    static func draw(_ view: some View, canvas: CGSize, to file: URL, appearance: NSAppearance? = nil) async throws {
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: canvas.width, height: canvas.height), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = hosting
        window.appearance = appearance
        window.alphaValue = 0
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(2000))
        hosting.layoutSubtreeIfNeeded()
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.width * scale), pixelsHigh: Int(canvas.height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32) else { return }
        rep.size = canvas
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: file)
        window.orderOut(nil)
        window.contentView = nil
    }

    private static var wallpaper: some View {
        LinearGradient(colors: [Color(red: 0.30, green: 0.36, blue: 0.52), Color(red: 0.56, green: 0.44, blue: 0.52)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

extension GalleryScene {
    private static let session = "0f3c-gallery"
    private static let model = "/Users/me/code/lilt/Sources/LiltCore/IslandModel.swift"

    private static func tool(_ rig: Rig, _ name: String, _ input: [String: Any], of agent: String = "claude", in session: String = "0f3c-gallery", response: Any? = nil, isDone: Bool = true, folder: String = "/Users/me/code/lilt") {
        let call: [String: Any] = ["session_id": session, "tool_name": name, "tool_use_id": UUID().uuidString, "tool_input": input]
        rig.hook(agent, call.merging(["hook_event_name": "PreToolUse"]) { $1 }, folder: folder)
        if isDone { rig.hook(agent, call.merging(["hook_event_name": "PostToolUse", "tool_response": response ?? [String: Any]()]) { $1 }, folder: folder, after: 3) }
    }

    private static let long = """
        set -euo pipefail
        version=$(git describe --tags --abbrev=0)
        swift build -c release --arch arm64 --arch x86_64
        codesign --force --options runtime --sign "$IDENTITY" build/Lilt.app
        ditto -c -k --keepParent build/Lilt.app "Lilt-$version.zip"
        xcrun notarytool submit "Lilt-$version.zip" --wait
        xcrun stapler staple build/Lilt.app
        shasum -a 256 "Lilt-$version.zip" > checksums.txt
        gh release create "$version" "Lilt-$version.zip" checksums.txt
        """

    private static func ask(_ rig: Rig, _ name: String, _ input: [String: Any], suggestions: Bool = true) {
        var rule = ["toolName": name]
        if let command = input["command"] as? String { rule["ruleContent"] = command.split(separator: " ").prefix(2).joined(separator: " ") + ":*" }
        rig.hook("claude", ["hook_event_name": "PermissionRequest", "session_id": session, "tool_name": name, "tool_input": input,
                            "permission_suggestions": suggestions ? [["type": "addRules", "behavior": "allow", "rules": [rule]]] : []])
    }

    /// A turn of Claude, in the middle of an edit or after it.
    private static func working(_ rig: Rig, isDone: Bool = false) {
        rig.hook("claude", ["hook_event_name": "SessionStart", "session_id": session, "model": "claude-sonnet-5-6"])
        rig.hook("claude", ["hook_event_name": "UserPromptSubmit", "session_id": session, "prompt": "Make the island remember its page when a call ends"])
        for file in ["IslandModel", "IslandState", "Activity"] { tool(rig, "Read", ["file_path": "/Users/me/code/lilt/Sources/LiltCore/\(file).swift"]) }
        tool(rig, "Grep", ["pattern": "callEnded"])
        tool(rig, "Bash", ["command": "swift build", "description": "Build"], response: ["stdout": "Build complete! (4.21 secs)"])
        tool(rig, "Read", ["file_path": "/Users/me/code/lilt/docs/architecture.md"])
        tool(rig, "Edit", ["file_path": model, "old_string": "    var page: Page", "new_string": "    var page: Page\n    var lastPage: Page?"])
        tool(rig, "Write", ["file_path": "/Users/me/code/lilt/Tests/RememberedPageTests.swift", "content": Array(repeating: "    #expect(page == lastPage)", count: 34).joined(separator: "\n")])
        let test: [String: Any] = ["session_id": session, "tool_name": "Bash", "tool_use_id": "red", "tool_input": ["command": "swift test --filter IslandModel"]]
        rig.hook("claude", test.merging(["hook_event_name": "PreToolUse"]) { $1 })
        rig.hook("claude", test.merging(["hook_event_name": "PostToolUseFailure", "error": "Exit code 1\n1 test failed"]) { $1 }, after: 8)
        rig.send(.branch(AgentSessionKey(agent: .claude, id: session), "feat/remember-page"))
        rig.send(.context(AgentSessionKey(agent: .claude, id: session), 0.42))
        tool(rig, "Edit", [
            "file_path": model,
            "old_string": "    case .callEnded:\n        page = .home\n        send(.collapse)",
            "new_string": "    case .callEnded:\n        page = lastPage ?? .home\n        lastPage = nil\n        send(.collapse)",
        ], isDone: isDone)
    }

    /// Later in the same turn, with a list of what is left to do and more files changed.
    private static func planned(_ rig: Rig) {
        working(rig, isDone: true)
        for (path, lines) in [("docs/architecture.md", 6), ("Sources/Lilt/Settings/GeneralSettings.swift", 18), ("Tests/LiltCoreTests/Fixtures/RememberedPages/a-very-long-name-of-a-recorded-session.json", 212), ("Package.swift", 1)] {
            tool(rig, "Write", ["file_path": "/Users/me/code/lilt/" + path, "content": Array(repeating: "let page = 1", count: lines).joined(separator: "\n")])
        }
        let tasks = [("Store the page when a call starts", "completed"), ("Go back to it when the call ends", "completed"), ("Forget it if the page has closed since", "completed"),
                     ("Add a switch to the settings, off for everyone who upgrades and on for a new installation", "in_progress"), ("Write the tests", "pending"), ("Say in the documents how long a page is kept", "pending"), ("Run everything again", "pending")]
        tool(rig, "TodoWrite", ["todos": tasks.map { ["content": $0.0, "status": $0.1] }])
        tool(rig, "Edit", ["file_path": "/Users/me/code/lilt/Sources/Lilt/Settings/GeneralSettings.swift", "old_string": "        Toggle(\"Open on hover\", isOn: $preferences.opensOnHover)",
                           "new_string": "        Toggle(\"Open on hover\", isOn: $preferences.opensOnHover)\n        // Off for everyone who had Lilt before.\n        Toggle(\"Go back to the page after a call\", isOn: $preferences.remembersPage)"], isDone: false)
    }

    private static func write(_ rig: Rig, _ words: String, line: AgentRemark.Line? = nil) {
        guard let session = rig.ledger.sessions.first(where: { $0.key.id == session }) else { return }
        rig.controller.state.agentDesk.write(to: session, about: line)
        rig.controller.state.agentDesk.type(words, to: session)
    }

    private static func others(_ rig: Rig) {
        rig.hook("codex", ["hook_event_name": "UserPromptSubmit", "session_id": "codex-1", "prompt": "Find the slow query"], folder: "/Users/me/code/shop")
        tool(rig, "Bash", ["command": "psql -c 'explain analyze select …'"], of: "codex", in: "codex-1", isDone: false, folder: "/Users/me/code/shop")
        rig.hook("gemini", ["hook_event_name": "BeforeAgent", "session_id": "gemini-1", "prompt": "Write the release notes"], folder: "/Users/me/code/site")
        rig.hook("gemini", ["hook_event_name": "AfterAgent", "session_id": "gemini-1", "prompt_response": "The notes are in CHANGELOG.md."], folder: "/Users/me/code/site")
        rig.send(.action(AgentAction.focus(AgentSessionKey(agent: .claude, id: session)).id))
    }

    private static let question: [String: Any] = ["questions": [[
        "question": "Where should the island go when a call ends and the page is gone?", "header": "Fallback", "multiSelect": false,
        "options": [["label": "Home", "description": "Always there, never surprising"], ["label": "Now playing", "description": "Only when music plays"], ["label": "Close it", "description": "Get out of the way"]],
    ]]]

    private static let longQuestion: [String: Any] = ["questions": [[
        "question": "The old settings file has 14 keys that the new one does not know, and three of them hold paths to folders that are gone. Should the update keep them in a copy beside the new file, or drop them and write what it dropped into the log?",
        "header": "Settings", "multiSelect": true,
        "options": [["label": "Keep a copy beside it", "description": "settings.old.json"], ["label": "Drop them", "description": "Only a line in the log"], ["label": "Ask for each key", "description": "Slower, and nothing is lost"], ["label": "Stop the update", "description": "Nothing changes"]],
    ]]]

    /// The buttons that come with the pointer, over a change and over a command.
    static var cardTools: some View {
        func card(_ stage: AgentStage, _ tools: [AgentCardTools.Tool]) -> some View {
            AgentStageCard(stage: stage, scrolls: true, scale: { $0 }, lines: 6, wordLines: 5)
                .overlay(alignment: .topTrailing) { AgentCardTools(tools: tools, shows: true, scale: { $0 }) }.frame(width: 476, height: 106)
        }
        let long = "        let everything = try store.pages.filter { $0.isOpen && $0.name != current }.map(\\.name).joined(separator: \", \")"
        return VStack(spacing: 20) {
            card(.diff(AgentDiff(path: model, old: "    a()", new: "    a()\n" + long)), [.open(model, line: 2, nil)])
            card(.command(AgentCommand("swift test --filter IslandModel", output: ["41 tests passed"], outcome: .succeeded)), [.copy("", name: "Command")])
        }
        .padding(20).background(Color.black)
    }

    private static func agents(_ name: String, _ look: Look = .open(AgentLedger.activityID), _ feed: @escaping (Rig) -> Void) -> GalleryScene {
        GalleryScene(name: "agent-" + name, look: look, feed: feed)
    }

    /// A whole turn: it looks around, changes, runs into trouble with a helper at its side, and gets there.
    private static func turn(_ rig: Rig, isShort: Bool = false, rounds: Int = 1) {
        rig.hook("claude", ["hook_event_name": "UserPromptSubmit", "session_id": session, "prompt": "Make the island remember its page when a call ends"])
        func call(_ name: String, lines: Int = 1, failed: Bool = false, isHelper: Bool = false, after seconds: Double = 5) {
            let input: [String: Any] = name == "Write" ? ["file_path": model, "content": Array(repeating: "x", count: lines).joined(separator: "\n")] : ["command": "swift test"]
            var hook: [String: Any] = ["session_id": session, "tool_name": name, "tool_use_id": UUID().uuidString, "tool_input": input]
            if isHelper { hook["agent_id"] = "helper" }
            rig.hook("claude", hook.merging(["hook_event_name": "PreToolUse"]) { $1 })
            rig.hook("claude", hook.merging(failed ? ["hook_event_name": "PostToolUseFailure", "error": "Exit code 1"] : ["hook_event_name": "PostToolUse", "tool_response": [String: Any]()]) { $1 }, after: seconds)
        }
        for name in ["Read", "Read", "Grep", "Read"] { call(name) }
        call("Write", lines: 40, after: 30)
        call("Bash", failed: !isShort, after: 20)
        if !isShort {
            for _ in 0..<rounds {
                call("Task", after: 8)
                for (name, lines) in [("Read", 1), ("Write", 6), ("Bash", 1)] { call(name, lines: lines, isHelper: true) }
                call("Write", lines: 90, after: 40)
                call("Bash", failed: true, after: 20)
                call("Read")
                call("Write", lines: 4, isHelper: true)
                call("Write", lines: 12, after: 90)
                call("Bash", isHelper: true)
                call("WebFetch")
            }
        }
        call("Write", lines: 3)
        call("Bash", after: 25)
        rig.hook("claude", ["hook_event_name": "Stop", "session_id": session, "last_assistant_message": "The island now returns to the page it showed before the call."], after: 9)
        rig.send(.branch(AgentSessionKey(agent: .claude, id: session), "feat/remember-page"))
        rig.send(.context(AgentSessionKey(agent: .claude, id: session), 0.42))
    }

    /// The turn plays, and is this far along when the picture is taken.
    private static func playing(_ rig: Rig, at time: TimeInterval) {
        turn(rig)
        rig.send(.action(AgentAction.play(AgentSessionKey(agent: .claude, id: session)).id))
        rig.send(.tuneStarted(rig.played, at: Date() + 2.1 - time))
    }

    /// The picture of a tune at one moment after another, each exactly at its time.
    static var tuneStrip: some View {
        let tunes = [(true, 1), (false, 1), (false, 6)].compactMap { isShort, rounds -> AgentTune? in
            let rig = Rig(openSize: .standard)
            turn(rig, isShort: isShort, rounds: rounds)
            return rig.ledger.sessions.first.flatMap { AgentTune($0.run, ending: rounds > 1 ? .failed : .done) }
        }
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(tunes.enumerated()), id: \.offset) { _, tune in
                let moments = [-0.2, 0.05, 1.3, tune.home * 0.4, tune.home * 0.4 + 0.16, tune.home * 0.7, tune.home + 0.1, tune.home + 0.7]
                LazyVGrid(columns: [GridItem(.fixed(476)), GridItem(.fixed(476))], spacing: 10) {
                    ForEach(moments, id: \.self) { moment in
                        Canvas { canvas, size in TunePicture(tune: tune, tint: AgentKind.claude.tint, time: moment, unit: 1).draw(in: canvas, size: size) }
                            .frame(width: 476, height: 106)
                            .background(RoundedRectangle(cornerRadius: 11).fill(Color.white.opacity(0.055)))
                    }
                }
            }
        }
        .padding(12)
        .background(.black)
    }

    private static func ring(_ names: [String], in rig: Rig) {
        for name in names {
            let timer = TimerContent(label: name, duration: 60, phase: .finished)
            rig.host.upsert(Activity(id: ActivityID(name), source: "timer", priority: .urgent,
                                     content: .timer(timer), startedAt: rig.clock - 60), alert: true)
        }
    }

    private static func shelf(_ name: String, selection: [ShelfSelection.Action]) -> GalleryScene {
        GalleryScene(name: name, look: .open(IslandModel.shelfID)) { rig in
            let items = ["Brief.rtf", "Reference.webloc", "Artwork", "Schedule.txt", "Slides.key"].map { name in
                ShelfItem(path: "/tmp/gallery/\(name)", name: name, isDirectory: name == "Artwork",
                          link: name.hasSuffix("webloc") ? URL(string: "https://example.org/help") : nil)
            }
            rig.host.upsert(Activity(id: IslandModel.shelfID, source: "shelf", priority: .background,
                                     content: .shelf(ShelfContent(items: items)), startedAt: rig.clock), alert: false)
            rig.controller.send(.command(.expand))
            rig.controller.send(.selectPage(.activity(IslandModel.shelfID)))
            for action in selection { rig.controller.send(.shelfSelection(action)) }
        }
    }

    /// A picture to stand for a cover or a copied photo: a low sun over hills, or over water.
    private static func picture(_ hue: CGFloat, size: NSSize = NSSize(width: 480, height: 480)) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            NSGradient(colors: [NSColor(hue: hue, saturation: 0.75, brightness: 0.45, alpha: 1), NSColor(hue: hue + 0.09, saturation: 0.55, brightness: 0.98, alpha: 1)])?
                .draw(in: rect, angle: 270)
            NSColor(hue: hue + 0.12, saturation: 0.25, brightness: 1, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.width * 0.55, y: rect.height * 0.42, width: rect.height * 0.3, height: rect.height * 0.3)).fill()
            for (step, depth) in [0.45, 0.28].enumerated() {
                let hill = NSBezierPath()
                hill.move(to: .zero)
                hill.line(to: NSPoint(x: 0, y: rect.height * depth))
                hill.curve(to: NSPoint(x: rect.width, y: rect.height * (depth - 0.08)),
                           controlPoint1: NSPoint(x: rect.width * 0.3, y: rect.height * (depth + 0.2)), controlPoint2: NSPoint(x: rect.width * 0.6, y: rect.height * (depth - 0.22)))
                hill.line(to: NSPoint(x: rect.width, y: 0))
                NSColor(hue: hue, saturation: 0.7, brightness: 0.34 - 0.14 * Double(step), alpha: 1).setFill()
                hill.fill()
            }
            return true
        }
    }

    private static func pictureFile(_ name: String, _ hue: CGFloat, size: NSSize) -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiltGallery", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        if let tiff = picture(hue, size: size).tiffRepresentation {
            try? NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])?.write(to: file)
        }
        return file.path
    }

    private static func music(_ rig: Rig, isPlaying: Bool = true, title: String = "Golden Hour", hue: CGFloat = 0.03) {
        rig.artwork.store(picture(hue), for: title)
        rig.artwork.want(title, holdPrevious: false)
        rig.host.upsert(Activity(id: "nowplaying", source: "nowplaying", priority: .ambient, content: .nowPlaying(NowPlayingContent(
            title: title, artist: "The Paper Lanterns", album: "Low Sun", sourceBundleID: "com.apple.Music", isPlaying: isPlaying,
            duration: 214, elapsed: 83, elapsedAnchor: rig.clock, artworkID: title)), startedAt: rig.clock), alert: false)
    }

    static func timer(_ rig: Rig, _ timer: TimerContent) {
        rig.host.upsert(Activity(id: "tea", source: "timer", priority: .active, content: .timer(timer), startedAt: rig.clock), alert: false)
    }

    private static func build(_ rig: Rig) {
        rig.host.upsert(Activity(id: "build", source: "external", priority: .active, content: .generic(GenericContent(
            title: "Build", subtitle: "Compiling 214 of 356", symbol: "hammer.fill", progress: 0.6, accent: ActivityColor(red: 0.35, green: 0.66, blue: 1))), startedAt: rig.clock), alert: false)
    }

    private static func clipboard(_ rig: Rig, mode: ClipboardViewMode = .history, isEmpty: Bool = false, note: String = "", first: Int = 0, isUnsaved: Bool = false) {
        let clips: [(ClipboardItemKind, String, String)] = isEmpty ? [] : [
            (.link(host: "developer.apple.com"), "https://developer.apple.com/design/human-interface-guidelines", "Safari"),
            (.color(hex: "#FF7A45", color: ActivityColor(red: 1, green: 0.48, blue: 0.27)), "#FF7A45", "Figma"),
            (.image(pixelWidth: 1280, pixelHeight: 800), pictureFile("sunset.png", 0.55, size: NSSize(width: 1280, height: 800)), "Preview"),
            (.code(languageHint: "Swift"), "func greet(_ name: String) -> String {\n    \"Hello, \\(name)\"\n}", "Xcode"),
            (.text, "Dinner with Sam on Friday at eight, the place by the river. Bring the photos from the trip.", "Notes"),
            (.file(name: "Quarterly report.pdf", isDirectory: false), "/tmp/gallery/Quarterly report.pdf", "Finder"),
            (.image(pixelWidth: 600, pixelHeight: 1200), pictureFile("tall.png", 0.9, size: NSSize(width: 600, height: 1200)), "Photos"),
        ]
        let apps = ["Safari": "com.apple.Safari", "Preview": "com.apple.Preview", "Notes": "com.apple.Notes", "Finder": "com.apple.finder", "Photos": "com.apple.Photos", "Xcode": "com.apple.dt.Xcode"]
        let items = clips.dropFirst(first).enumerated().map { index, clip in
            ClipboardItem(kind: clip.0, text: clip.1, preview: ClipboardClassifier.makePreview(clip.1), sourceApp: clip.2, sourceBundleID: apps[clip.2], copiedAt: rig.clock - Double(index) * 340,
                          isPinned: index == 0)
        }
        rig.host.upsert(Activity(id: IslandModel.clipboardID, source: "clipboard", priority: .background, content: .clipboard(ClipboardContent(
            items: items, copyStack: items.count > 1 ? [items[1].id] : [], scratchpad: note, mode: mode, isUnsaved: isUnsaved)), startedAt: rig.clock), alert: false)
    }

    /// Every form of a piece, with short words and long ones.
    private static let pieces: [GalleryScene] = {
        let long = "Everything We Said We Would Do Before the Summer Was Over"
        let command = ["command": "git fetch --all --prune && git log --oneline -20 && swift build -c release && swift test --parallel && rm -rf ~/Documents"]
        func each(_ name: String, _ id: ActivityID, _ forms: [PieceForm] = PieceForm.allCases, pointer: Bool = false, _ feed: @escaping @MainActor (Rig) -> Void) -> [GalleryScene] {
            forms.map { GalleryScene(name: "piece-\(name)-\($0.rawValue)", look: .piece(id, $0, pointer: pointer), feed: feed) }
        }
        func tea(_ phase: TimerContent.Phase) -> @MainActor (Rig) -> Void { { timer($0, TimerContent(label: "Tea", duration: 240, phase: phase)) } }
        @MainActor func write(_ rig: Rig) { timer(rig, TimerContent(label: "Write the chapter about the harbour", duration: 7200, endsAt: rig.clock + 4210)) }
        return each("music", "nowplaying") { music($0) }
            + each("music-pointer", "nowplaying", [.card, .full], pointer: true) { music($0, isPlaying: false, title: long, hue: 0.6) }
            + each("music-bare", "nowplaying") { rig in
                rig.host.upsert(Activity(id: "nowplaying", source: "nowplaying", priority: .ambient, content: .nowPlaying(NowPlayingContent(
                    title: "Live radio", artist: "", album: "", sourceBundleID: nil, isPlaying: true, duration: nil, elapsed: 0, elapsedAnchor: rig.clock, artworkID: nil)), startedAt: rig.clock))
            }
            + each("timer", "tea") { timer($0, TimerContent(label: "Tea", duration: 240, endsAt: $0.clock + 97)) }
            + each("timer-pointer", "tea", [.card, .full], pointer: true) { write($0) }
            + each("timer-long", "tea", [.drop]) { write($0) }
            + each("timer-paused", "tea", PieceForm.allCases, tea(.paused(remaining: 130)))
            + each("timer-done", "tea", PieceForm.allCases, tea(.finished))
            + each("timer-stopped", "tea", [.card, .full], tea(.stopped(remaining: 80)))
            + each("focus-done", "tea", [.card, .full]) { timer($0, TimerContent(label: "Focus", duration: 1500, phase: .finished, focus: FocusSession())) }
            + each("agent", AgentLedger.activityID) { working($0) }
            + each("agent-pointer", AgentLedger.activityID, [.card, .full], pointer: true) { working($0); others($0) }
            + each("agent-done", AgentLedger.activityID, [.drop, .card]) { working($0, isDone: true) }
            + each("agent-asking", AgentLedger.activityID) { working($0, isDone: true); ask($0, "Bash", command) }
            + each("build", "build", [.drop, .card]) { build($0) }
            + each("build-pointer", "build", [.card], pointer: true) { rig in
                rig.host.upsert(Activity(id: "build", source: "external", priority: .active, content: .generic(GenericContent(
                    title: "Uploading the photos from the trip", subtitle: "3 of 214, about an hour left on this connection", symbol: "arrow.up.circle.fill",
                    accent: ActivityColor(red: 0.3, green: 0.8, blue: 0.5))), startedAt: rig.clock))
            }
            + each("awake", "awake", [.drop, .card]) { rig in
                rig.host.upsert(Activity(id: "awake", source: "awake", priority: .active, content: .generic(GenericContent(
                    title: "Staying awake", subtitle: "Until you stop it", symbol: "cup.and.saucer.fill", accent: ActivityColor(red: 1, green: 0.7, blue: 0.3),
                    actions: [ActivityAction(id: "stop", title: "Stop", symbol: "xmark", role: .normal), ActivityAction(id: "hour", title: "One more hour", symbol: nil, role: .normal)])), startedAt: rig.clock))
            }
    }()

    private static let pages: [GalleryScene] = [
        GalleryScene(name: "music", look: .open("nowplaying")) { music($0); timer($0, TimerContent(label: "Tea", duration: 240, endsAt: $0.clock + 97)); clipboard($0) },
        GalleryScene(name: "music-paused", look: .open("nowplaying")) { music($0, isPlaying: false, title: "Everything We Said We Would Do Before the Summer Was Over", hue: 0.6) },
        GalleryScene(name: "music-compact", look: .compact) { music($0) },
        GalleryScene(name: "timer", look: .open("tea")) { timer($0, TimerContent(label: "Tea", duration: 240, endsAt: $0.clock + 97)) },
        GalleryScene(name: "timer-compact", look: .compact) { timer($0, TimerContent(label: "Tea", duration: 240, endsAt: $0.clock + 97)) },
        GalleryScene(name: "three-compact", look: .compact) { music($0); timer($0, TimerContent(label: "Tea", duration: 240, endsAt: $0.clock + 97)); build($0) },
        GalleryScene(name: "duo", look: .duo) { music($0); timer($0, TimerContent(label: "Tea", duration: 240, endsAt: $0.clock + 97)) },
        GalleryScene(name: "duo-build", look: .duo) { timer($0, TimerContent(label: "Tea", duration: 240, endsAt: $0.clock + 97)); build($0) },
        GalleryScene(name: "duo-asking", look: .duo) { rig in
            music(rig)
            working(rig, isDone: true)
            ask(rig, "Bash", ["command": "git fetch --all --prune && git log --oneline -20 && swift build -c release && swift test --parallel && rm -rf ~/Documents"])
        },
        GalleryScene(name: "line-music", look: .compact) { rig in
            rig.controller.updateProgressLine(true)
            music(rig)
        },
        GalleryScene(name: "line-timer", look: .compact) { rig in
            rig.controller.updateProgressLine(true)
            timer(rig, TimerContent(label: "Tea", duration: 240, endsAt: rig.clock + 97))
        },
        GalleryScene(name: "line-paused", look: .compact) { rig in
            rig.controller.updateProgressLine(true)
            timer(rig, TimerContent(label: "Tea", duration: 240, phase: .paused(remaining: 236)))
        },
        GalleryScene(name: "line-battery", look: .compact) { rig in
            rig.controller.updateProgressLine(true)
            rig.host.upsert(Activity(id: "battery", source: "battery", priority: .active, content: .battery(BatteryContent(
                level: 0.68, isCharging: true, isPluggedIn: true, minutesRemaining: 47, event: .chargingStarted)), startedAt: rig.clock), alert: false)
        },
        GalleryScene(name: "focus", look: .open("tea")) {
            timer($0, TimerContent(label: "Focus", duration: 1500, endsAt: $0.clock + 862, focus: FocusSession(completedFocusBlocks: 2)))
        },
        GalleryScene(name: "focus-paused", look: .open("tea")) {
            timer($0, TimerContent(label: "Focus", duration: 1500, phase: .paused(remaining: 862), focus: FocusSession(completedFocusBlocks: 2)))
        },
        GalleryScene(name: "focus-done", look: .open("tea")) {
            timer($0, TimerContent(label: "Focus", duration: 1500, phase: .finished, focus: FocusSession(completedFocusBlocks: 3)))
        },
        GalleryScene(name: "break", look: .open("tea")) {
            timer($0, TimerContent(label: "Short Break", duration: 300, endsAt: $0.clock + 190, focus: FocusSession(kind: .shortBreak, completedFocusBlocks: 1)))
        },
        GalleryScene(name: "timer-long", look: .open("tea")) {
            timer($0, TimerContent(label: "Bread in the oven, second loaf", duration: 7200, phase: .paused(remaining: 5025)))
        },
        GalleryScene(name: "timer-long-compact", look: .compact) { timer($0, TimerContent(label: "Bread", duration: 7200, endsAt: $0.clock + 5025)) },
        GalleryScene(name: "focus-compact", look: .compact) {
            timer($0, TimerContent(label: "Focus", duration: 1500, endsAt: $0.clock + 862, focus: FocusSession(completedFocusBlocks: 2)))
        },
        GalleryScene(name: "clipboard", look: .open(IslandModel.clipboardID)) { clipboard($0) },
        GalleryScene(name: "clipboard-more", look: .open(IslandModel.clipboardID)) { clipboard($0, first: 3) },
        GalleryScene(name: "clipboard-pinned", look: .open(IslandModel.clipboardID)) { rig in
            clipboard(rig, first: 2)
            rig.controller.send(.setPinned(true))
        },
        GalleryScene(name: "clipboard-empty", look: .open(IslandModel.clipboardID)) { clipboard($0, isEmpty: true) },
        GalleryScene(name: "notes", look: .open(IslandModel.clipboardID)) { clipboard($0, mode: .scratchpad, note: "Call the framer about the poster\nPaint: warm white, two litres\nAsk Sam for the river photos") },
        GalleryScene(name: "notes-long", look: .open(IslandModel.clipboardID)) { clipboard($0, mode: .scratchpad, note: (1...30).map { "Line \($0) of a long note" }.joined(separator: "\n")) },
        GalleryScene(name: "notes-unsaved", look: .open(IslandModel.clipboardID)) { clipboard($0, mode: .scratchpad, note: "Call the framer about the poster", isUnsaved: true) },
        GalleryScene(name: "clipboard-unsaved", look: .open(IslandModel.clipboardID)) { clipboard($0, isUnsaved: true) },
        GalleryScene(name: "notes-empty", look: .open(IslandModel.clipboardID)) { clipboard($0, mode: .scratchpad) },
        GalleryScene(name: "awake", look: .open(KeepAwakeLedger.activityID)) { rig in
            var ledger = KeepAwakeLedger()
            for effect in ledger.reduce(.start(duration: 3600), now: rig.clock) { if case .publish(let activity, _) = effect { rig.host.upsert(activity, alert: false) } }
        },
        GalleryScene(name: "awake-refused", look: .peek) { rig in
            var ledger = KeepAwakeLedger()
            _ = ledger.reduce(.start(duration: 3600), now: rig.clock)
            for effect in ledger.reduce(.holdFailed, now: rig.clock) { if case .publish(let activity, let alert) = effect { rig.host.upsert(activity, alert: alert) } }
        },
        GalleryScene(name: "awake-compact", look: .compact) { rig in
            var ledger = KeepAwakeLedger()
            for effect in ledger.reduce(.start(duration: 3600), now: rig.clock) { if case .publish(let activity, _) = effect { rig.host.upsert(activity, alert: false) } }
        },
        GalleryScene(name: "battery", look: .open("battery")) { rig in
            rig.host.upsert(Activity(id: "battery", source: "battery", priority: .active, content: .battery(BatteryContent(
                level: 0.68, isCharging: true, isPluggedIn: true, minutesRemaining: 47, event: .chargingStarted)), startedAt: rig.clock), alert: false)
        },
        GalleryScene(name: "transform-refused", look: .peek) { rig in
            rig.host.upsert(Activity(id: IslandModel.shelfID, source: "shelf", priority: .background, content: .shelf(ShelfContent(items: [
                ShelfItem(path: pictureFile("wide.png", 0.35, size: NSSize(width: 900, height: 600)), name: "wide.png", isDirectory: false),
                ShelfItem(path: pictureFile("ball.gif", 0.9, size: NSSize(width: 600, height: 1200)), name: "ball.gif", isDirectory: false),
            ])), startedAt: rig.clock), alert: false)
            rig.controller.send(.command(.expand))
            rig.controller.send(.selectPage(.activity(IslandModel.shelfID)))
            let words = FileTransformPlan.refusal(.optimizeImage, of: ["ball.gif"], because: [.animated])
            rig.host.upsert(Activity(id: "transform.1", source: FileWork.source, priority: .active,
                                     content: .files(FileWork(number: 1, kind: .optimizeImage, files: ["/tmp/ball.gif"], phase: .failed(title: words.title, reason: words.reason))),
                                     startedAt: rig.clock), alert: true)
        },
    ]

    // The devices of somebody who does not exist.
    private static let pods = ConnectedDevice(id: "pods", name: "Alex’s AirPods Pro", kind: .airPodsPro,
                                              batteries: [DeviceBattery(.left, 0.81), DeviceBattery(.right, 0.78), DeviceBattery(.case, 0.4, isCharging: true)], output: 5)
    private static let mouse = ConnectedDevice(id: "mouse", name: "Alex’s Magic Mouse", kind: .mouse, batteries: [DeviceBattery(.whole, 0.17)])
    private static let keyboard = ConnectedDevice(id: "keyboard", name: "Alex’s Magic Keyboard with Touch ID", kind: .keyboard, batteries: [DeviceBattery(.whole, 0.93, isCharging: true)])
    private static func headset(_ level: Double?) -> ConnectedDevice {
        ConnectedDevice(id: "headset", name: "WH-1000XM5", kind: .headphones, batteries: level.map { [DeviceBattery(.whole, $0)] } ?? [], output: 6)
    }
    private static let more = [("trackpad", "Magic Trackpad", DeviceKind.trackpad, 0.55), ("pad", "DualSense Wireless Controller", .gamepad, 0.3), ("speaker", "Kitchen Speaker", .speaker, 0.71), ("other", "Thing", .other, 1)]
        .map { ConnectedDevice(id: $0.0, name: $0.1, kind: $0.2, batteries: [DeviceBattery(.whole, $0.3)]) }

    private static func devices(_ name: String, _ look: Look, _ board: DeviceBoard) -> GalleryScene {
        GalleryScene(name: name, look: look) { rig in
            rig.host.upsert(Activity(id: IslandModel.devicesID, source: DeviceSource.source, priority: board.news == nil ? .background : .ambient, content: .devices(board), startedAt: rig.clock), alert: board.news != nil)
        }
    }

    static let all: [GalleryScene] = pages + lines + pieces + [
        shelf("shelf-group", selection: [.toggle("/tmp/gallery/Brief.rtf"), .extend("/tmp/gallery/Artwork")]),
        shelf("shelf-focus", selection: [.move(forward: true, row: ShelfRow(width: 386, tile: 64, gap: 8))]),
        shelf("shelf-all", selection: []),
        devices("devices-connected", .peek, DeviceBoard(devices: [pods], news: .connected(["pods"]), output: 5)),
        devices("devices-connected-low", .peek, DeviceBoard(devices: [headset(0.12)], news: .connected(["headset"]))),
        devices("devices-connected-unknown", .peek, DeviceBoard(devices: [headset(nil)], news: .connected(["headset"]))),
        devices("devices-connected-several", .peek, DeviceBoard(devices: [pods, keyboard, mouse], news: .connected(["pods", "keyboard", "mouse"]))),
        devices("devices-low", .peek, DeviceBoard(devices: [mouse], news: .low("mouse", .whole))),
        devices("devices-low-case", .peek, DeviceBoard(devices: [ConnectedDevice(id: "pods", name: "Alexandria’s Longest AirPods Pro Name", kind: .airPodsPro, batteries: [DeviceBattery(.left, 0.72), DeviceBattery(.right, 0.7), DeviceBattery(.case, 0.18)])], news: .low("pods", .case))),
        devices("devices-compact", .compact, DeviceBoard(devices: [pods], news: .connected(["pods"]))),
        devices("devices-page", .open(IslandModel.devicesID), DeviceBoard(devices: [pods, keyboard, mouse], mac: DeviceBattery(.whole, 0.64), output: 5)),
        devices("devices-page-modes", .open(IslandModel.devicesID), DeviceBoard(devices: [pods, mouse], mac: DeviceBattery(.whole, 0.64, isCharging: true), output: 5,
                                                                                listening: ListeningControl(device: "pods", modes: ListeningMode.allCases, current: .transparency))),
        devices("devices-page-one", .open(IslandModel.devicesID), DeviceBoard(devices: [mouse])),
        devices("devices-page-unknown", .open(IslandModel.devicesID), DeviceBoard(devices: [headset(nil), keyboard], mac: DeviceBattery(.whole, 1, isCharging: true), output: 73)),
        devices("devices-page-many", .open(IslandModel.devicesID), DeviceBoard(devices: [pods, headset(0.4), keyboard, mouse] + more, mac: DeviceBattery(.whole, 0.2))),
        devices("devices-page-too-many", .open(IslandModel.devicesID), DeviceBoard(devices: [pods, headset(0.4), keyboard, mouse] + more + more.map { ConnectedDevice(id: $0.id + "2", name: $0.name, kind: $0.kind, batteries: $0.batteries) },
                                                                                   mac: DeviceBattery(.whole, 0.8), listening: ListeningControl(device: "pods", modes: ListeningMode.allCases, current: .off))),
        GalleryScene(name: "devices-header", look: .peek) { rig in
            rig.controller.send(.command(.expand))
            rig.host.upsert(Activity(id: IslandModel.devicesID, source: DeviceSource.source, priority: .ambient, content: .devices(DeviceBoard(devices: [pods], news: .connected(["pods"]))), startedAt: rig.clock), alert: true)
        },
        GalleryScene(name: "timers-pair", look: .peek) { ring(["Rice", "Pasta"], in: $0) },
        GalleryScene(name: "timers-three", look: .peek) { ring(["Rice", "Pasta", "Tea"], in: $0) },
        GalleryScene(name: "timers-header", look: .peek) { rig in
            rig.controller.send(.command(.expand))
            ring(["Rice", "Pasta"], in: rig)
        },
        GalleryScene(name: "question-header", look: .peek) { rig in
            rig.controller.send(.command(.expand))
            rig.host.upsert(Activity(id: "ask", source: "question", priority: .urgent,
                                     content: .generic(GenericContent(title: "Deploy to production?", symbol: "questionmark")),
                                     startedAt: rig.clock, holdsPeek: true), alert: true)
        },
        agents("compact-working", .compact) { working($0) },
        agents("compact-waiting", .compact) { working($0); ask($0, "Bash", ["command": "npx prisma migrate deploy"]) },
        agents("compact-done", .compact) { working($0, isDone: true); $0.hook("claude", ["hook_event_name": "Stop", "session_id": session]) },
        agents("open-working") { working($0) },
        agents("open-several") { working($0); others($0) },
        agents("open-swiping-a-little", .swiping(-30)) { working($0); others($0) },
        agents("open-swiping", .swiping(-105)) { working($0); others($0) },
        agents("open-swiping-past-the-end", .swiping(120)) { working($0); others($0) },
        agents("open-tasks") { rig in
            planned(rig)
            rig.controller.state.agentDesk.toggle(.tasks, of: AgentSessionKey(agent: .claude, id: session))
        },
        agents("open-files") { rig in
            planned(rig)
            others(rig)
            rig.controller.state.agentDesk.toggle(.files, of: AgentSessionKey(agent: .claude, id: session))
        },
        agents("open-planned") { planned($0) },
        agents("open-write") { rig in working(rig); write(rig, "") },
        agents("open-write-line") { rig in
            planned(rig)
            others(rig)
            write(rig, "Say \"Return to the last page\" here, and use the same words in the documents", line: .init(file: "Sources/Lilt/Settings/GeneralSettings.swift", number: nil, text: "        // Off for everyone who had Lilt before.", row: 1))
        },
        agents("open-write-long") { rig in
            working(rig, isDone: true)
            ask(rig, "Bash", ["command": "npm install left-pad --save && npm run build && npm test -- --watch=false"])
            write(rig, "Use pnpm, the lock file is pnpm-lock.yaml. And do not add left-pad, String(padStart) does the same and is already in the runtime. If a test needs it, change the test, and tell me which one it was so that I can look at it myself.")
        },
        agents("open-write-line-long") { rig in
            working(rig)
            write(rig, "Keep it. The page before the call can be gone by then, and going home is what someone expects who has closed it. If it is still there, go back to it, and say so in the documents too.", line: .init(file: "Sources/LiltCore/IslandModel.swift", number: nil, text: "        send(.collapse)", row: 4))
        },
        agents("open-write-too-long") { rig in working(rig); write(rig, String(repeating: "Say what to do instead, please. ", count: 190) + "And then stop.") },
        agents("open-write-answer") { working($0, isDone: true); ask($0, "AskUserQuestion", question); write($0, "Home, but only when") },
        agents("open-waiting") { rig in
            planned(rig)
            others(rig)
            rig.send(.say(AgentSessionKey(agent: .claude, id: session), AgentRemark("Use the async version"), answering: nil))
        },
        agents("open-wake") { rig in
            working(rig, isDone: true)
            rig.hook("claude", ["hook_event_name": "Stop", "session_id": session, "last_assistant_message": "The island now returns to the page it showed before the call. 41 tests pass, three of them new."], after: 134)
            rig.hook("claude", ["hook_event_name": "Stop", "session_id": session], listens: true)
            write(rig, "")
        },
        agents("open-code") { rig in
            planned(rig)
            others(rig)
            tool(rig, "Edit", ["file_path": "/Users/me/code/lilt/Sources/PageMemory.swift", "old_string": "    func remember(_ page: Page) {\n        stored = page\n    }",
                               "new_string": "    /// Keeps the page for 30 seconds.\n    func remember(_ page: Page, name: String = \"last\") async {\n        guard page.isOpen else { return }\n        stored[name] = Entry(page, until: .now + 30)\n    }"])
        },
        agents("open-command") { rig in
            working(rig, isDone: true)
            tool(rig, "Bash", ["command": "swift test --filter IslandModel", "description": "Test"],
                 response: ["stdout": "◇ Test run started.\n✔ Test callEndsOnTheSamePage() passed\n✔ Test closedPageIsForgotten() passed\n✔ Test homeIsTheFallback() passed\n✔ Test run with 41 tests in 3 suites passed after 0.6 seconds."])
        },
        agents("open-approval") { working($0, isDone: true); others($0); ask($0, "Bash", ["command": "rm -rf .build && swift build -c release"]) },
        agents("open-question") { working($0, isDone: true); ask($0, "AskUserQuestion", question) },
        agents("open-question-long") { working($0, isDone: true); ask($0, "AskUserQuestion", longQuestion) },
        agents("open-done") { rig in
            working(rig, isDone: true)
            others(rig)
            rig.hook("claude", ["hook_event_name": "Stop", "session_id": session, "last_assistant_message": "The island now returns to the page it showed before the call. If that page has closed since, it goes home.\n\n41 tests pass, three of them new."], after: 134)
        },
        agents("open-tune-ready") { turn($0) },
        agents("open-tune") { playing($0, at: 6) },
        agents("open-tune-home") { playing($0, at: 13.2) },
        agents("open-tune-still") { rig in
            rig.controller.updateMotion(MotionSystem(reduceMotion: true))
            playing(rig, at: 6)
        },
        agents("compact-tune", .compact) { playing($0, at: 6) },
        agents("peek-command", .peek) { working($0); ask($0, "Bash", ["command": "npx prisma migrate deploy"]) },
        agents("peek-edit", .peek) { rig in
            working(rig)
            ask(rig, "Edit", ["file_path": model, "old_string": "    case .callEnded:\n        page = .home", "new_string": "    case .callEnded:\n        page = lastPage ?? .home\n        lastPage = nil"])
        },
        agents("peek-risky", .peek) { working($0); ask($0, "Bash", ["command": "git push --force origin main"]) },
        agents("open-long") { rig in
            working(rig, isDone: true)
            ask(rig, "Bash", ["command": long, "dangerouslyDisableSandbox": true])
        },
        agents("open-tool") { working($0); ask($0, "mcp__github__create_issue", ["title": "Remember the page", "body": "When a call ends, go back to the page from before.", "labels": ["island"]]) },
        agents("peek-long", .peek) { working($0); ask($0, "Bash", ["command": long]) },
        agents("peek-outside", .peek) { working($0); ask($0, "Edit", ["file_path": "/Users/me/.zshrc", "old_string": "", "new_string": "export EDITOR=vim"]) },
        agents("peek-tool", .peek) { working($0); ask($0, "mcp__github__create_issue", ["title": "Remember the page", "body": "When a call ends, go back.", "labels": ["island"]]) },
        agents("peek-question", .peek) { working($0); ask($0, "AskUserQuestion", question) },
        agents("peek-question-long", .peek) { working($0); ask($0, "AskUserQuestion", longQuestion) },
        agents("peek-plan", .peek) { rig in
            working(rig)
            ask(rig, "ExitPlanMode", ["plan": "Remember the page\n1. Store the page when a call starts\n2. Go back to it when the call ends\n3. Forget it if the page closes"])
        },
        agents("peek-done", .peek) { rig in
            working(rig, isDone: true)
            rig.hook("claude", ["hook_event_name": "Stop", "session_id": session, "last_assistant_message": "The island now returns to the page it showed before the call. 41 tests pass, three of them new."], after: 134)
        },
        GalleryScene(name: "home", look: .open(nil)) { _ in },
        GalleryScene(name: "home-event", look: .open(nil)) { rig in
            rig.controller.state.agenda = [CalendarEventFacts(id: "a", title: "Design review", start: Date() + 1200, color: ActivityColor(red: 0.98, green: 0.42, blue: 0.36))]
        },
        GalleryScene(name: "home-dancing", look: .open(nil)) { rig in
            rig.companion.updateContext(CompanionContext(isPlayingMusic: true))
        },
    ]

    /// Every face of Pip at the size of a page, and in the closed island.
    static var faces: some View {
        VStack(spacing: 22) {
            ForEach([CompanionMood.allCases.prefix(6), CompanionMood.allCases.suffix(6)], id: \.first) { moods in
                HStack(spacing: 22) {
                    ForEach(Array(moods), id: \.self) { mood in
                        VStack(spacing: 8) {
                            PipView(mood: mood, tint: CompanionSkin.aurora.primaryColor, size: 88)
                            HStack(spacing: 10) {
                                PipView(mood: mood, tint: AgentKind.claude.tint, size: 38)
                                PipView(mood: mood, tint: AgentKind.codex.tint, size: 22)
                            }
                            Text(mood.rawValue).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.5))
                        }
                        .frame(width: 100)
                    }
                }
            }
        }
        .padding(24)
        .background(.black)
    }
}
