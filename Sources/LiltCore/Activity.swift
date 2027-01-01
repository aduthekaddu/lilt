import Foundation

public struct ActivityID: Hashable, Codable, Sendable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }
}

/// How strongly an activity claims the island. Ties are broken by start time so an
/// update never steals the spot from an activity that started later.
public enum ActivityPriority: Int, Codable, Comparable, Sendable, CaseIterable {
    case background = 0
    case ambient = 1
    case active = 2
    case urgent = 3

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Something that wants presence in the island, described as data. The app renders
/// each content template at a fixed size, so updates never resize the shell unless
/// the template itself changes.
public struct Activity: Equatable, Sendable, Identifiable {
    public var id: ActivityID
    public var source: String
    public var priority: ActivityPriority
    public var content: ActivityContent
    public var startedAt: Date
    public var expiresAt: Date?
    /// It waits for the user: its peek stays until they dismiss it or open its page, and offers
    /// every action, not only the first.
    public var holdsPeek: Bool

    public init(id: ActivityID, source: String, priority: ActivityPriority, content: ActivityContent,
                startedAt: Date, expiresAt: Date? = nil, holdsPeek: Bool = false) {
        self.id = id
        self.source = source
        self.priority = priority
        self.content = content
        self.startedAt = startedAt
        self.expiresAt = expiresAt
        self.holdsPeek = holdsPeek
    }

    /// Whether the closed island may show it. What the user just removed is live only so that its
    /// page can offer Undo.
    public var showsWhenClosed: Bool {
        switch content {
        case .shelf(let shelf): !shelf.items.isEmpty
        case .devices(let board): board.news != nil
        case .timer(let timer): !timer.isStopped
        case .agents(let board): board.showsWhenClosed
        case .clipboard, .vitals: false
        case .nowPlaying, .battery, .generic, .files: true
        }
    }
}

public enum ActivityContent: Equatable, Sendable {
    case nowPlaying(NowPlayingContent)
    case shelf(ShelfContent)
    case timer(TimerContent)
    case battery(BatteryContent)
    case generic(GenericContent)
    /// The devices around the Mac with their batteries.
    case devices(DeviceBoard)
    case agents(AgentBoard)
    case clipboard(ClipboardContent)
    case files(FileWork)
    /// How the Mac is doing. The figures change every second and are no news to the island, so they are not here.
    case vitals

    public var template: Template {
        switch self {
        case .nowPlaying: .nowPlaying
        case .shelf: .shelf
        case .timer: .timer
        case .battery: .battery
        case .generic: .generic
        case .devices: .devices
        case .agents: .agents
        case .clipboard: .clipboard
        case .files: .files
        case .vitals: .vitals
        }
    }

    /// Its source plays a sound with its alerts, so the island does not play another.
    var hasOwnSound: Bool {
        switch self {
        case .devices: false
        case .agents, .timer: true
        case .nowPlaying, .shelf, .battery, .generic, .clipboard, .files, .vitals: false
        }
    }

    /// What the buttons answer, for content that asks one thing after another in the same place.
    public var asks: String? {
        if case .agents(let board) = self { board.front.request?.asks } else { nil }
    }

    /// How many answers it waits for.
    public var waiting: Int { if case .agents(let board) = self { board.waiting } else { 0 } }

    public enum Template: String, Sendable, CaseIterable {
        case devices
        case nowPlaying, shelf, timer, battery, generic, agents, clipboard, files, vitals
    }
}

public struct NowPlayingContent: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var sourceBundleID: String?
    public var isPlaying: Bool
    public var duration: TimeInterval?
    /// Elapsed time at `elapsedAnchor`; with `rate` this gives the position at any moment without ticking.
    public var elapsed: TimeInterval
    public var elapsedAnchor: Date
    public var rate: Double
    /// Identifies the current artwork; the image itself lives outside the model.
    public var artworkID: String?
    /// The words below the buttons of the open page.
    public var lyrics = LyricsDrawer.closed

    public init(title: String, artist: String, album: String = "", sourceBundleID: String? = nil, isPlaying: Bool,
                duration: TimeInterval? = nil, elapsed: TimeInterval = 0, elapsedAnchor: Date, rate: Double = 1,
                artworkID: String? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.sourceBundleID = sourceBundleID
        self.isPlaying = isPlaying
        self.duration = duration
        self.elapsed = elapsed
        self.elapsedAnchor = elapsedAnchor
        self.rate = rate
        self.artworkID = artworkID
    }

    public func position(at date: Date) -> TimeInterval {
        let running = isPlaying ? max(0, date.timeIntervalSince(elapsedAnchor)) * rate : 0
        let value = elapsed + running
        if let duration { return min(max(0, value), duration) }
        return max(0, value)
    }

    /// What VoiceOver reads at `date`: "1 minute, 5 seconds of 3 minutes, 20 seconds", or only the
    /// position when the length is not known. Whole seconds, as the time beside the bar.
    public func spokenPosition(at date: Date) -> String {
        func words(_ seconds: TimeInterval) -> String {
            Duration.seconds(seconds.rounded(.down)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
        }
        let position = words(position(at: date))
        guard let duration, duration > 0 else { return position }
        return "\(position) of \(words(duration))"
    }

    /// A visible scrubber schedules a one-second tick only while this is playing.
    /// Paused, the caller draws `position(at:)` at the moment the view is shown.
    public var showsMovingPlayhead: Bool { isPlaying }

    /// True when a new item started, as opposed to a progress or play-state update.
    public func isDifferentTrack(from other: NowPlayingContent) -> Bool {
        title != other.title || artist != other.artist || album != other.album
    }
}

/// Files dropped on the island and kept until the user drags them out or clears them.
public struct ShelfContent: Equatable, Sendable {
    /// Oldest first.
    public var items: [ShelfItem]
    /// How many files Undo would put back now.
    public var removed: Int
    public static let maximumItems = 50

    public init(items: [ShelfItem], removed: Int = 0) {
        self.items = items
        self.removed = removed
    }

    /// No files, and none to put back.
    public var isEmpty: Bool { items.isEmpty && removed == 0 }

    /// Puts items at the newest end, those already on the shelf included, and keeps the newest
    /// `limit`. Only the last `limit` distinct items are ever looked at, so a huge drop costs no
    /// more than a small one. Those at the paths `kept` do not make room for them.
    public func adding<Incoming: BidirectionalCollection>(_ incoming: Incoming, keeping kept: Set<String> = [],
                                                          limit: Int = maximumItems) -> ShelfContent
    where Incoming.Element == ShelfItem {
        let limit = max(0, limit - items.count { kept.contains($0.path) })
        var seen = Set<String>()
        var fresh: [ShelfItem] = []
        for item in incoming.reversed() {
            if fresh.count >= limit { break }
            if seen.insert(item.path).inserted { fresh.append(item) }
        }
        let others = items.filter { !seen.contains($0.path) }
        var leaving = others.count { !kept.contains($0.path) } + fresh.count - limit
        let staying = others.filter { item in
            guard leaving > 0, !kept.contains(item.path) else { return true }
            leaving -= 1
            return false
        }
        return ShelfContent(items: staying + fresh.reversed())
    }

    /// Saved paths worth checking on launch: the newest `limit` distinct ones, oldest first.
    public static func restorablePaths(_ saved: [String], limit: Int = maximumItems) -> [String] {
        var seen = Set<String>()
        var kept: [String] = []
        for path in saved.reversed() {
            if kept.count >= limit { break }
            if seen.insert(path).inserted { kept.append(path) }
        }
        return kept.reversed()
    }
}

public struct ShelfItem: Equatable, Hashable, Sendable, Identifiable {
    /// Where the file is, or was last seen while it is not available.
    public var path: String
    public var name: String
    public var isDirectory: Bool
    /// False while the file cannot be found: it was deleted, is in the Trash, or its volume is
    /// gone. It keeps its place on the shelf, cannot be dragged out, and may come back.
    public var isAvailable: Bool
    public var link: URL?
    public var id: String { path }

    public init(path: String, name: String, isDirectory: Bool, isAvailable: Bool = true, link: URL? = nil) {
        self.link = link
        self.path = path
        self.name = name
        self.isDirectory = isDirectory
        self.isAvailable = isAvailable
    }
}

/// Pomodoro focus/break cycle metadata carried by a focus timer.
public struct FocusSession: Equatable, Hashable, Sendable, Codable {
    public enum Kind: String, Equatable, Hashable, Sendable, Codable {
        case focus
        case shortBreak
        case longBreak
    }

    public var kind: Kind
    /// Number of completed focus blocks so far in this streak.
    public var completedFocusBlocks: Int
    public var focusDuration: TimeInterval
    public var shortBreakDuration: TimeInterval
    public var longBreakDuration: TimeInterval
    public var blocksBeforeLongBreak: Int

    public static let defaultFocusDuration: TimeInterval = 25 * 60
    public static let defaultShortBreakDuration: TimeInterval = 5 * 60
    public static let defaultLongBreakDuration: TimeInterval = 15 * 60
    public static let defaultBlocksBeforeLongBreak = 4

    public init(kind: Kind = .focus,
                completedFocusBlocks: Int = 0,
                focusDuration: TimeInterval = defaultFocusDuration,
                shortBreakDuration: TimeInterval = defaultShortBreakDuration,
                longBreakDuration: TimeInterval = defaultLongBreakDuration,
                blocksBeforeLongBreak: Int = defaultBlocksBeforeLongBreak) {
        self.kind = kind
        self.completedFocusBlocks = max(0, completedFocusBlocks)
        self.focusDuration = max(60, focusDuration)
        self.shortBreakDuration = max(60, shortBreakDuration)
        self.longBreakDuration = max(60, longBreakDuration)
        self.blocksBeforeLongBreak = max(1, blocksBeforeLongBreak)
    }

    public var label: String {
        switch kind {
        case .focus: "Focus"
        case .shortBreak: "Short Break"
        case .longBreak: "Long Break"
        }
    }

    public var duration: TimeInterval {
        switch kind {
        case .focus: focusDuration
        case .shortBreak: shortBreakDuration
        case .longBreak: longBreakDuration
        }
    }

    /// Short cycle status shown beside the timer name (e.g. "Block 1/4" or "2 done").
    public var cycleBadge: String {
        switch kind {
        case .focus:
            let blockInCycle = (completedFocusBlocks % blocksBeforeLongBreak) + 1
            return "Block \(blockInCycle)/\(blocksBeforeLongBreak)"
        case .shortBreak, .longBreak:
            return completedFocusBlocks == 1 ? "1 block done" : "\(completedFocusBlocks) blocks done"
        }
    }

    /// The blocks of this round: how many are done, and which one runs now. A long break ends a full round.
    public var round: (done: Int, running: Int?) {
        let done = completedFocusBlocks % blocksBeforeLongBreak
        switch kind {
        case .focus: return (done, done)
        case .shortBreak: return (done, nil)
        case .longBreak: return (blocksBeforeLongBreak, nil)
        }
    }

    /// Advances to the next Pomodoro phase when this timer finishes.
    public func next() -> FocusSession {
        switch kind {
        case .focus:
            let done = completedFocusBlocks + 1
            let nextKind: Kind = done.isMultiple(of: blocksBeforeLongBreak) ? .longBreak : .shortBreak
            return FocusSession(kind: nextKind, completedFocusBlocks: done, focusDuration: focusDuration,
                                shortBreakDuration: shortBreakDuration, longBreakDuration: longBreakDuration,
                                blocksBeforeLongBreak: blocksBeforeLongBreak)
        case .shortBreak, .longBreak:
            return FocusSession(kind: .focus, completedFocusBlocks: completedFocusBlocks, focusDuration: focusDuration,
                                shortBreakDuration: shortBreakDuration, longBreakDuration: longBreakDuration,
                                blocksBeforeLongBreak: blocksBeforeLongBreak)
        }
    }

    /// Action label offered on a finished focus/break timer.
    public var nextActionTitle: String {
        let upcoming = next()
        let mins = Int((upcoming.duration / 60).rounded())
        switch upcoming.kind {
        case .focus: return "Next Focus"
        case .shortBreak, .longBreak: return "Start \(mins)m Break"
        }
    }
}

public struct TimerContent: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case running(endsAt: Date)
        case paused(remaining: TimeInterval)
        case finished
        /// Cancelled with this much left, and offered back for a moment.
        case stopped(remaining: TimeInterval)
    }

    public var label: String
    public var duration: TimeInterval
    public var phase: Phase
    /// Non-nil when this timer is part of a Focus Studio Pomodoro cycle.
    public var focus: FocusSession?
    /// Only the alert names the other timers. Each page keeps its own label.
    public internal(set) var groupTitle: String?

    public init(label: String, duration: TimeInterval, phase: Phase, focus: FocusSession? = nil) {
        self.label = label
        self.duration = duration
        self.phase = phase
        self.focus = focus
    }

    /// A running timer.
    public init(label: String, duration: TimeInterval, endsAt: Date, focus: FocusSession? = nil) {
        self.init(label: label, duration: duration, phase: .running(endsAt: endsAt), focus: focus)
    }

    /// Its page's symbol, and the one in its ring: a focus block, its break and any other timer are told apart.
    public var symbol: String {
        switch focus?.kind {
        case .focus: "flame.fill"
        case .shortBreak, .longBreak: "leaf.fill"
        case nil: "timer"
        }
    }

    public var isFinished: Bool { phase == .finished }
    public var isStopped: Bool { if case .stopped = phase { true } else { false } }

    public func remaining(at date: Date) -> TimeInterval {
        switch phase {
        case .running(let endsAt): max(0, endsAt.timeIntervalSince(date))
        case .paused(let remaining), .stopped(let remaining): remaining
        case .finished: 0
        }
    }

    public func progress(at date: Date) -> Double {
        guard duration > 0 else { return 1 }
        return min(1, max(0, 1 - remaining(at: date) / duration))
    }

    /// A moment at which a running timer has whole seconds left. Everything that ticks with it
    /// ticks every second from here, so the ring and the time share one wake-up. Nil unless it
    /// runs: the caller then draws the ring and the time once and schedules nothing.
    public var beat: Date? {
        guard case .running(let endsAt) = phase else { return nil }
        return endsAt.addingTimeInterval(-duration.rounded(.up))
    }
}

extension ClosedRange where Bound == Date {
    /// What the text of a countdown to `end` counts through; empty once `end` has passed. The
    /// clock is read once: it may step back between two reads, and a backward range traps.
    public static func countdown(to end: Date, from now: Date = Date()) -> Self {
        now...Swift.max(now, end)
    }
}

/// One Now Playing sample, enough to decide whether a later one repeats it.
public struct PlayheadSample: Equatable, Sendable {
    public var playing: Bool
    public var elapsed: TimeInterval
    public var timestamp: TimeInterval
    public var rate: Double

    public init(playing: Bool, elapsed: TimeInterval, timestamp: TimeInterval, rate: Double) {
        self.playing = playing
        self.elapsed = elapsed
        self.timestamp = timestamp
        self.rate = rate
    }
}

/// Decides which Now Playing samples repeat a playhead the island already shows.
/// Paused elapsed that stays put is quiet. A forward jump that matches the wall clock
/// is published once, because that is what a seek looks like, and quiet after that,
/// once a second sample has walked the same way. A seek this process sent is never quiet.
public struct PlayheadWatch: Equatable, Sendable {
    public private(set) var baseline: PlayheadSample?
    /// Paused samples in a row, ending at `baseline`, that walked forward with the wall clock.
    public private(set) var clockWalks = 0
    /// Elapsed time of a seek this process sent, until a sample lands on it.
    public private(set) var awaitingSeek: TimeInterval?

    public init() {}

    /// Remember a seek this process is about to send. A later sample within `tolerance`
    /// of `position` is published even when it looks like the clock walking on.
    public mutating func sentSeek(to position: TimeInterval) {
        guard position.isFinite, position >= 0 else { return }
        awaitingSeek = position
    }

    /// True when `sample` is the same item's playhead and nothing new happened.
    /// `sameItem` is false when the player, title, artist, album, duration or artwork changed.
    /// The baseline moves to a sample that is kept, including a quiet walk, so the next
    /// sample is one step on. A quiet sample while playing leaves the baseline where it
    /// was: the prediction stays anchored on the last published position.
    public mutating func isQuiet(_ sample: PlayheadSample, sameItem: Bool, tolerance: TimeInterval = 1) -> Bool {
        guard sameItem, let previous = baseline else {
            baseline = sample
            clockWalks = 0
            if let awaitingSeek, abs(sample.elapsed - awaitingSeek) < tolerance { self.awaitingSeek = nil }
            return false
        }
        if let awaitingSeek, abs(sample.elapsed - awaitingSeek) < tolerance {
            baseline = sample
            clockWalks = 0
            self.awaitingSeek = nil
            return false
        }
        guard sample.playing == previous.playing, sample.rate == previous.rate else {
            baseline = sample
            clockWalks = 0
            return false
        }
        let elapsedDelta = sample.elapsed - previous.elapsed
        let wall = sample.timestamp - previous.timestamp
        if sample.playing {
            let predicted = previous.elapsed + wall * previous.rate
            let quiet = abs(predicted - sample.elapsed) < tolerance
            if !quiet { baseline = sample }
            return quiet
        }
        if abs(elapsedDelta) < tolerance {
            // Over a short time, a playhead that walks looks the same as one that stands still. It
            // stands once it has fallen well behind the clock.
            if wall >= tolerance, elapsedDelta < wall / 2 { clockWalks = 0 }
            return true
        }
        if elapsedDelta > 0, abs(elapsedDelta - wall) < tolerance {
            clockWalks += 1
            baseline = sample
            return clockWalks >= 2
        }
        baseline = sample
        clockWalks = 0
        return false
    }
}

public struct BatteryContent: Equatable, Sendable {
    public enum Event: String, Sendable {
        case chargingStarted, chargingStopped, low, critical, full, lowPowerOn
    }

    public var level: Double
    public var isCharging: Bool
    public var isPluggedIn: Bool
    public var isLowPowerMode: Bool
    public var minutesRemaining: Int?
    public var event: Event

    public init(level: Double, isCharging: Bool, isPluggedIn: Bool, isLowPowerMode: Bool = false,
                minutesRemaining: Int? = nil, event: Event) {
        self.level = level
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.isLowPowerMode = isLowPowerMode
        self.minutesRemaining = minutesRemaining
        self.event = event
    }
}

public struct ActivityColor: Equatable, Hashable, Sendable, Codable {
    public var red: Double
    public var green: Double
    public var blue: Double

    /// Whether words on it are black rather than white, by the luminance of WCAG 2.
    public var isLight: Bool {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue) > 0.3
    }

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Parses `#RRGGBB` or `RRGGBB`.
    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        red = Double((value >> 16) & 0xFF) / 255
        green = Double((value >> 8) & 0xFF) / 255
        blue = Double(value & 0xFF) / 255
    }
}

/// The template external clients use: a symbol, two lines of text, and optionally a
/// progress value or a countdown. Built-in sources may add actions; external ones never do.
public struct GenericContent: Equatable, Sendable {
    public var title: String
    public var subtitle: String?
    public var symbol: String
    public var progress: Double?
    public var countdownTo: Date?
    public var accent: ActivityColor?
    /// Buttons the activity offers. A press goes to the source that published the activity.
    public var actions: [ActivityAction]

    public init(title: String, subtitle: String? = nil, symbol: String, progress: Double? = nil,
                countdownTo: Date? = nil, accent: ActivityColor? = nil, actions: [ActivityAction] = []) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.progress = progress
        self.countdownTo = countdownTo
        self.accent = accent
        self.actions = actions
    }
}

/// A button on a generic activity: "Eject", "Join". The source that publishes the activity
/// decides what a press does; the island only reports which one was pressed.
public struct ActivityAction: Equatable, Hashable, Sendable, Identifiable {
    public enum Role: String, Sendable {
        case normal, destructive
    }

    public var id: String
    public var title: String
    /// Nil for a button that is words alone, such as an answer to a question.
    public var symbol: String?
    public var role: Role

    public init(id: String, title: String, symbol: String?, role: Role = .normal) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.role = role
    }
}
