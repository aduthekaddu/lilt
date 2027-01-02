import AppKit
import LiltCore

extension Notification {
    /// False when the sender addressed it to another Lilt process (`lilt --pid`).
    var isForThisProcess: Bool {
        CommandAddress.isFor(ProcessInfo.processInfo.processIdentifier, userInfo: userInfo)
    }

    /// Tells the `lilt` command that sent this what became of it, if it asked.
    func answer(_ outcome: CommandReply.Outcome) {
        if let id = CommandReply.requestID(in: userInfo) { CommandReply.post(outcome, to: id) }
    }
}

extension CommandReply {
    /// Answers the request with this one-time id.
    static func post(_ outcome: Outcome, to request: String) {
        guard let reply = try? CommandReply(outcome).userInfo() else { return }
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(notificationName), object: request,
                                                                     userInfo: reply, deliverImmediately: true)
    }
}

/// User-level commands from the `lilt` CLI: open, close, toggle, and start, list and cancel timers.
/// These are harmless, so they are always on.
@MainActor
final class CommandReceiver: NSObject {
    private let controller: IslandController
    private let timers: TimerSource
    var openSettings: () -> Void = {}
    /// `lilt plugin` changed the folder of Liltlets.
    var showLiltlets: () -> Void = {}
    var openClipboard: () -> Void = {}
    var setCaptureHiding: (CaptureHiding) -> Void = { _ in }
    var keepAwake: (String?) -> CommandReply.Outcome = { _ in .accepted() }
    /// Whether a part is on. A command for one that is off is refused.
    var isOn: (LiltPart) -> Bool = { _ in true }
    /// Looks at each part of Lilt and calls back with the report, within `NowPlayingSession.answerWithin`.
    var checkHealth: (_ answer: @escaping (HealthReport) -> Void) -> Void = { _ in }

    init(controller: IslandController, timers: TimerSource) {
        self.controller = controller
        self.timers = timers
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(received(_:)), name: Notification.Name(LiltCommand.notificationName), object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    @objc private func received(_ notification: Notification) {
        guard notification.isForThisProcess, let command = notification.object as? String else { return }
        if command == "doctor" {
            let request = CommandReply.requestID(in: notification.userInfo)
            return checkHealth { report in request.map { CommandReply.post(.health(report), to: $0) } }
        }
        notification.answer(handle(command))
    }

    /// The part a command needs.
    private static func part(of command: String) -> LiltPart? {
        switch command {
        case "timer", "timers", "cancel-timer": .timers
        case "clipboard": .clipboard
        case "awake": .stayAwake
        default: nil
        }
    }

    func handle(_ command: String) -> CommandReply.Outcome {
        let parts = command.split(separator: ":", maxSplits: 2).map(String.init)
        if let part = Self.part(of: parts.first ?? ""), !isOn(part) {
            return .refused(reason: "\(part.title) is off; turn it on in Lilt's Settings > Toolbox")
        }
        switch parts.first {
        case "expand": controller.send(.command(.expand))
        case "collapse": controller.send(.command(.collapse))
        case "toggle": controller.send(.command(.toggle))
        case "pin":
            switch parts.dropFirst().first {
            case "on": controller.send(.command(.pin))
            case "off": controller.send(.command(.unpin))
            default: controller.send(.command(.togglePin))
            }
        case "clipboard": openClipboard()
        case "capture-hide":
            guard command.hasPrefix("capture-hide:"), let mode = CaptureHiding(argument: String(command.dropFirst("capture-hide:".count))) else {
                return .refused(reason: CaptureHiding.usage)
            }
            setCaptureHiding(mode)
        case "awake": return keepAwake(parts.dropFirst().first)
        case "settings": openSettings()
        case "liltlets": showLiltlets()
        case "timer":
            guard parts.count >= 2, let seconds = TimeInterval(parts[1]), seconds > 0, seconds <= 86_400 else {
                return .refused(reason: "a timer runs from 1 second to 24 hours")
            }
            let label = parts.count > 2 ? String(parts[2].prefix(40)) : "Timer"
            guard timers.startTimer(duration: seconds, label: label.isEmpty ? "Timer" : label) != nil else {
                return .refused(reason: "Lilt already has \(TimerLedger.maximumTimers) timers, the most it keeps at once; "
                    + "cancel one with lilt timer cancel <id>")
            }
        case "timers":
            let now = Date()
            let activities = controller.model.activities.ranked.sorted { $0.startedAt < $1.startedAt }
            return .timers(activities.compactMap { CommandReply.Timer($0, now: now) })
        case "cancel-timer":
            let id = ActivityID(String(command.dropFirst("cancel-timer:".count)))
            guard timers.cancel(id) else {
                return .refused(reason: "there is no timer '\(id.rawValue)'; lilt timer list shows them")
            }
        default:
            return .refused(reason: "this Lilt does not know that command; it may be older than the lilt command")
        }
        return .accepted()
    }
}

/// Diagnostics for development and proof runs, enabled only with the `LiltDebugInterface`
/// default. It answers `lilt state`, dumps the same state to a fixed file, which the drive
/// scripts read, and can inject events.
@MainActor
final class DebugInterface: NSObject {
    nonisolated static var stateURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dev.lilt.Lilt", isDirectory: true)
            .appendingPathComponent("debug-state.json")
    }

    private let stateURL: URL
    private let controller: IslandController
    private weak var window: IslandWindow?
    private(set) var eventCounts: [String: Int] = [:]
    var simulatePower: ((PowerSnapshot) -> Void)?
    var sendMedia: ((MediaCommand) -> Void)?
    var trim: (() -> Void)?
    /// The pid of the media helper whose report the Now Playing activity shows.
    var mediaHelper: (() -> pid_t?)?
    /// The HUD replacement's status and, while its tap runs, who owns each control.
    var hudReplacement: (() -> (status: String, owners: [KeyControl: KeyOwner]?))?
    private let launched = Date()

    init(controller: IslandController, window: IslandWindow, stateURL: URL = stateURL) {
        self.controller = controller
        self.window = window
        self.stateURL = stateURL
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(received(_:)), name: Notification.Name(LiltCommand.debugNotificationName), object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    func record(_ event: IslandEvent) {
        let name: String
        switch event {
        case .pointerEntered: name = "pointerEntered"
        case .pointerEnteredBubble: name = "pointerEnteredBubble"
        case .pointerEnteredLeftBubble: name = "pointerEnteredLeftBubble"
        case .pointerOnFoothold: name = "pointerOnFoothold"
        case .pointerExited: name = "pointerExited"
        case .pointerLeftBehind: name = "pointerLeftBehind"
        case .pointerRested: name = "pointerRested"
        case .menuTracking(let open): name = open ? "menuOpened" : "menuClosed"
        case .editing(let editing): name = editing ? "editingStarted" : "editingEnded"
        case .clicked: name = "clicked"
        case .clickedBubble: name = "clickedBubble"
        case .clickedLeftBubble: name = "clickedLeftBubble"
        case .dismissPeek: name = "dismissPeek"
        case .clickedOutside: name = "clickedOutside"
        case .swipe(let d): name = "swipe.\(d.rawValue)"
        case .pull: name = "pull"
        case .pageSwipe(.began): name = "pageSwipe.began"
        case .pageSwipe(.moved): name = "pageSwipe.moved"
        case .pageSwipe(.lifted): name = "pageSwipe.lifted"
        case .pageSwipe(.cancelled): name = "pageSwipe.cancelled"
        case .agentSwipe(.began): name = "agentSwipe.began"
        case .agentSwipe(.moved): name = "agentSwipe.moved"
        case .agentSwipe(.lifted): name = "agentSwipe.lifted"
        case .agentSwipe(.cancelled): name = "agentSwipe.cancelled"
        case .toggleDuo: name = "toggleDuo"
        case .showAgent: name = "showAgent"
        case .escape: name = "escape"
        case .upsert: name = "upsert"
        case .end: name = "end"
        case .float: name = "float"
        case .dock: name = "dock"
        case .hud: name = "hud"
        case .timerFired: name = "timerFired"
        case .suppress: name = "suppress"
        case .command: name = "command"
        case .shortcut: name = "shortcut"
        case .pageShortcut: name = "pageShortcut"
        case .accessibilityPress: name = "accessibilityPress"
        case .openLine: name = "openLine"
        case .lineShortcut: name = "lineShortcut"
        case .selectPage: name = "selectPage"
        case .stepPage: name = "stepPage"
        case .shelfSelection: name = "shelfSelection"
        case .selectAction: name = "selectAction"
        case .stepSize: name = "stepSize"
        case .moveSize: name = "moveSize"
        case .pressSelectedAction: name = "pressSelectedAction"
        case .pressAction: name = "pressAction"
        case .togglePin: name = "togglePin"
        case .setPinned: name = "setPinned"
        case .agenda: name = "agenda"
        case .setBehavior: name = "setBehavior"
        case .dragEntered: name = "dragEntered"
        case .dragExited: name = "dragExited"
        case .dropped: name = "dropped"
        case .dragEnded: name = "dragEnded"
        }
        eventCounts[name, default: 0] += 1
    }

    @objc private func received(_ notification: Notification) {
        guard notification.isForThisProcess, let command = notification.object as? String else { return }
        let parts = command.split(separator: ":").map(String.init)
        switch parts.first {
        case "event":
            switch parts.dropFirst().first {
            case "enter": controller.send(.pointerEntered)
            case "enterBubble": controller.send(.pointerEnteredBubble)
            case "enterLeftBubble": controller.send(.pointerEnteredLeftBubble)
            case "exit": controller.send(.pointerExited)
            case "rest": controller.send(.pointerRested)
            case "click": controller.send(.clicked)
            case "clickBubble": controller.send(.clickedBubble)
            case "clickLeftBubble": controller.send(.clickedLeftBubble)
            case "toggleDuo": controller.send(.toggleDuo)
            case "dismissPeek": controller.send(.dismissPeek)
            case "outside": controller.send(.clickedOutside)
            case "swipe": if parts.count > 2, let d = SwipeDirection(rawValue: parts[2]) { controller.send(.swipe(d)) }
            default: break
            }
        case "hud":
            if parts.count >= 3, let kind = HUDKind(rawValue: parts[1]), let level = Double(parts[2]) {
                controller.send(.hud(HUDState(kind: kind, level: level)))
            }
        case "media":
            switch parts.dropFirst().first {
            case "toggle": sendMedia?(.togglePlayPause)
            case "next": sendMedia?(.next)
            case "previous": sendMedia?(.previous)
            default: break
            }
        case "battery":
            // battery:<level>:<plugged 0|1>:<charging 0|1>[:<low power 0|1>]
            if parts.count >= 4, let level = Double(parts[1]) {
                simulatePower?(PowerSnapshot(level: level, isCharging: parts[3] == "1", isPluggedIn: parts[2] == "1",
                                             isLowPowerMode: parts.count > 4 && parts[4] == "1", minutesToFull: 42))
            }
        case "trim": trim?()
        case "suppress":
            if parts.count >= 3, let reason = Suppression(rawValue: parts[1]) { controller.send(.suppress(reason, parts[2] == "1")) }
        default:
            break
        }
        notification.answer(writeState().map { .state($0) } ?? .refused(reason: "Lilt could not describe its state"))
    }

    /// Writes the state to the file and returns it.
    @discardableResult
    func writeState() -> String? {
        let model = controller.model
        let state = controller.state
        let g = state.geometry
        var json: [String: Any] = [
            "presentation": state.presentation.kind.rawValue,
            "breathing": state.hover != .outside,
            "pointer": model.pointer.name,
            "expanded": model.isExpanded,
            "pinned": model.isPinned,
            "activities": model.activities.ranked.map { activity -> [String: Any] in
                var entry: [String: Any] = ["id": activity.id.rawValue, "template": activity.content.template.rawValue, "priority": activity.priority.rawValue]
                if case .shelf(let shelf) = activity.content { entry["items"] = shelf.items.map(\.name) }
                return entry
            },
            // Absent values are an explicit NSNull, never a Swift Optional boxed in Any.
            "hud": model.hud.map { ["kind": $0.kind.rawValue, "level": $0.level, "muted": $0.isMuted] as [String: Any] } ?? NSNull(),
            "peek": model.peek.map { $0.rawValue as Any } ?? NSNull(),
            "suppressions": model.suppressions.map(\.rawValue).sorted(),
            "liveTimers": model.timers.count,
            // Reducer timers, render-settling callbacks and the host view's rest check: everything scheduled to run later.
            "pendingWorkItems": controller.pendingWork + (window?.host.pendingWorkCount ?? 0),
            "expansions": controller.expansionCount,
            "menuOpen": model.isMenuOpen,
            "heldAfterMenu": model.isHeldAfterMenu,
            // How far right of its place the open page is drawn, in pages, and whether fingers hold it.
            "pageSwipe": ["held": model.pageSwipe.isHeld, "offset": state.slide?.offset ?? 0],
            // The agent on the open page, and how far below its place its card is drawn, in cards.
            "agentSwipe": ["agent": state.presentation.agentInView?.rawValue ?? "", "held": model.agentSwipe.isHeld, "offset": state.agentSlide?.offset ?? 0],
            "geometry": ["width": g.width, "height": g.height, "topRadius": g.topRadius, "bottomRadius": g.bottomRadius, "shadow": g.shadow, "opacity": g.opacity],
            // The second activity and where its bubble is heading, its centre in the panel's points
            // with a top-left origin, like `morph`.
            "bubble": state.presentation.bubble.flatMap { activity in
                g.bubble.map { ["activity": activity.id.rawValue, "x": controller.canvasSize.width / 2 + $0.x, "y": $0.y, "diameter": $0.diameter] as [String: Any] }
            } ?? NSNull(),
            "leftBubble": state.presentation.leftBubble.flatMap { activity in
                g.leftBubble.map { ["activity": activity.id.rawValue, "x": controller.canvasSize.width / 2 + $0.x, "y": $0.y, "diameter": $0.diameter] as [String: Any] }
            } ?? NSNull(),
            // The glass backdrop is in the hierarchy. It stays through a close until that close settles.
            "glassMounted": state.glassMounted,
            "notch": ["width": state.notch.width, "height": state.notch.height, "hasNotch": state.notch.hasNotch],
            "motion": ["preset": state.motion.preset.name, "reduceMotion": state.motion.reduceMotion],
            // Where each shared element is drawn, in the panel's points with a top-left origin.
            "morph": state.morphFrames.map(\.json),
            "eventCounts": eventCounts,
            "uptime": Date().timeIntervalSince(launched),
            "pid": ProcessInfo.processInfo.processIdentifier,
        ]
        if let panel = window?.panel {
            json["panel"] = ["x": panel.frame.minX, "y": panel.frame.minY, "width": panel.frame.width, "height": panel.frame.height,
                             "level": panel.level.rawValue, "visible": panel.isVisible]
        }
        if case .expanded(let page, let origin) = model.expansion {
            json["page"] = String(describing: page)
            json["origin"] = origin.rawValue
        }
        if case .nowPlaying(let playing) = model.activities[NowPlayingSource.activityID]?.content {
            json["nowPlaying"] = ["title": playing.title, "isPlaying": playing.isPlaying,
                                  "reportedByHelper": mediaHelper?().map { Int($0) as Any } ?? NSNull()]
        }
        if let replacement = hudReplacement?() {
            json["hudReplacement"] = replacement.status
            if let owners = replacement.owners {
                json["keyOwners"] = Dictionary(uniqueKeysWithValues: owners.map { control, owner -> (String, [String: Any]) in
                    switch owner {
                    case .lilt: (control.rawValue, ["owner": "lilt"])
                    case .macOS(let reason): (control.rawValue, ["owner": "macOS", "reason": reason.rawValue])
                    }
                })
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) else { return nil }
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: stateURL, options: .atomic)
        return String(decoding: data, as: UTF8.self)
    }
}

private extension Pointer {
    var name: String {
        switch self {
        case .outside: "outside"
        case .inside: "inside"
        case .onBubble: "onBubble"
        case .onLeftBubble: "onLeftBubble"
        case .onFoothold: "onFoothold"
        }
    }
}
