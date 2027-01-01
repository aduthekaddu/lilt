import Foundation

/// Color palette themes for Pip, Lilt's minimal vector notch companion.
public enum CompanionSkin: String, CaseIterable, Sendable, Codable, Identifiable {
    case obsidian
    case aurora
    case solar
    case mint
    case sakura
    case mono

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .obsidian: "Obsidian"
        case .aurora: "Aurora"
        case .solar: "Solar"
        case .mint: "Mint"
        case .sakura: "Sakura"
        case .mono: "Mono"
        }
    }

    public var primaryColor: ActivityColor {
        switch self {
        case .obsidian: ActivityColor(red: 0.94, green: 0.97, blue: 1.00)
        case .aurora: ActivityColor(red: 0.36, green: 0.94, blue: 0.92)
        case .solar: ActivityColor(red: 1.00, green: 0.78, blue: 0.28)
        case .mint: ActivityColor(red: 0.32, green: 0.92, blue: 0.62)
        case .sakura: ActivityColor(red: 1.00, green: 0.56, blue: 0.74)
        case .mono: ActivityColor(red: 0.96, green: 0.96, blue: 0.96)
        }
    }

    public var glowColor: ActivityColor {
        switch self {
        case .obsidian: ActivityColor(red: 0.36, green: 0.62, blue: 1.00)
        case .aurora: ActivityColor(red: 0.56, green: 0.42, blue: 1.00)
        case .solar: ActivityColor(red: 1.00, green: 0.52, blue: 0.16)
        case .mint: ActivityColor(red: 0.18, green: 0.78, blue: 0.54)
        case .sakura: ActivityColor(red: 0.98, green: 0.36, blue: 0.58)
        case .mono: ActivityColor(red: 0.70, green: 0.70, blue: 0.70)
        }
    }
}

/// Emotional expression Pip displays in response to island activity and user interaction.
public enum CompanionMood: String, CaseIterable, Sendable, Codable {
    case calm
    case curious
    case dancing
    case working
    case waiting
    case celebrating
    case startled
    case swallowing
    case poked
    case annoyed
    case dizzy
    case sleepy

    /// Short accessible description read by VoiceOver.
    public var spokenState: String {
        switch self {
        case .calm: "Calm"
        case .curious: "Curious"
        case .dancing: "Dancing to music"
        case .working: "Focused on agent work"
        case .waiting: "Waiting for approval"
        case .celebrating: "Celebrating"
        case .startled: "Alerted by an error"
        case .swallowing: "Ready to catch files"
        case .poked: "Poked"
        case .annoyed: "Annoyed"
        case .dizzy: "Dizzy"
        case .sleepy: "Sleepy"
        }
    }
}

/// Normalized eye-gaze offset in `-1...1` along both axes.
public struct CompanionGaze: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public static let center = CompanionGaze(x: 0, y: 0)

    public init(x: Double, y: Double) {
        self.x = min(1, max(-1, x.isFinite ? x : 0))
        self.y = min(1, max(-1, y.isFinite ? y : 0))
    }

    /// Maps a point relative to the companion's center across `radius` into a smooth clamped gaze vector.
    public static func looking(dx: Double, dy: Double, radius: Double = 90) -> CompanionGaze {
        let scale = max(1, radius)
        let nx = dx / scale
        let ny = dy / scale
        let mag = hypot(nx, ny)
        guard mag > 1 else { return CompanionGaze(x: nx, y: ny) }
        return CompanionGaze(x: nx / mag, y: ny / mag)
    }
}

/// Snapshot of island context from which Pip derives its baseline ambient mood.
public struct CompanionContext: Equatable, Sendable {
    public var isDraggingFiles: Bool
    public var hasWaitingAgent: Bool
    public var hasWorkingAgent: Bool
    public var isPlayingMusic: Bool
    public var isHovering: Bool
    public var isLowPowerMode: Bool

    public init(isDraggingFiles: Bool = false, hasWaitingAgent: Bool = false, hasWorkingAgent: Bool = false,
                isPlayingMusic: Bool = false, isHovering: Bool = false, isLowPowerMode: Bool = false) {
        self.isDraggingFiles = isDraggingFiles
        self.hasWaitingAgent = hasWaitingAgent
        self.hasWorkingAgent = hasWorkingAgent
        self.isPlayingMusic = isPlayingMusic
        self.isHovering = isHovering
        self.isLowPowerMode = isLowPowerMode
    }

    /// Baseline mood when no short-lived reaction override is active.
    public var ambientMood: CompanionMood {
        if isDraggingFiles { return .swallowing }
        if hasWaitingAgent { return .waiting }
        if hasWorkingAgent { return .working }
        if isPlayingMusic { return .dancing }
        if isLowPowerMode { return .sleepy }
        if isHovering { return .curious }
        return .calm
    }
}

/// Inputs that drive Pip's pure state machine.
public enum CompanionEvent: Equatable, Sendable {
    case poked
    case agentFinished
    case agentFailed
    case fileDropped
    case gazeChanged(CompanionGaze)
    case pointerLeft
    case contextChanged(CompanionContext)
    case tick
}

/// Effects returned by `CompanionEngine.reduce`.
public enum CompanionEffect: Equatable, Sendable {
    case sound(SoundCue)
    case haptic(HapticKind)
    case scheduleReset(after: TimeInterval)
}

/// Deterministic, zero-polling state machine for Pip. Only timed overrides request a single
/// wakeup (`scheduleReset`), so at rest Pip schedules zero timers.
public struct CompanionEngine: Equatable, Sendable {
    public private(set) var context = CompanionContext()
    public private(set) var gaze = CompanionGaze.center
    public private(set) var overrideMood: CompanionMood?
    public private(set) var overrideUntil: Date?
    public private(set) var recentPokes: [Date] = []

    /// Sliding window during which consecutive pokes escalate from poked -> annoyed -> dizzy.
    public static let pokeWindow: TimeInterval = 2.5
    public static let pokedDuration: TimeInterval = 0.75
    public static let annoyedDuration: TimeInterval = 1.6
    public static let dizzyDuration: TimeInterval = 2.6
    public static let celebrateDuration: TimeInterval = 2.8
    public static let startledDuration: TimeInterval = 2.2

    public init() {}

    /// The expression currently displayed on screen at `now`.
    public func mood(at now: Date) -> CompanionMood {
        if let overrideMood, let overrideUntil, now < overrideUntil {
            return overrideMood
        }
        return context.ambientMood
    }

    /// Current mood using the stored override without comparing against wall clock.
    public var currentMood: CompanionMood {
        overrideMood ?? context.ambientMood
    }

    @discardableResult
    public mutating func reduce(_ event: CompanionEvent, now: Date) -> [CompanionEffect] {
        prune(at: now)
        var effects: [CompanionEffect] = []

        switch event {
        case .poked:
            recentPokes.append(now)
            let count = recentPokes.count
            if count >= 5 {
                setOverride(.dizzy, duration: Self.dizzyDuration, now: now, effects: &effects)
                effects.append(.haptic(.deny))
                effects.append(.sound(.dizzy))
                recentPokes.removeAll()
            } else if count >= 3 {
                setOverride(.annoyed, duration: Self.annoyedDuration, now: now, effects: &effects)
                effects.append(.haptic(.poke))
                effects.append(.sound(.poke))
            } else {
                setOverride(.poked, duration: Self.pokedDuration, now: now, effects: &effects)
                effects.append(.haptic(.poke))
                effects.append(.sound(.poke))
            }

        case .agentFinished:
            setOverride(.celebrating, duration: Self.celebrateDuration, now: now, effects: &effects)

        case .agentFailed:
            setOverride(.startled, duration: Self.startledDuration, now: now, effects: &effects)

        case .fileDropped:
            setOverride(.celebrating, duration: 1.2, now: now, effects: &effects)

        case .gazeChanged(let newGaze):
            gaze = newGaze

        case .pointerLeft:
            gaze = .center

        case .contextChanged(let newContext):
            context = newContext

        case .tick:
            break
        }

        return effects
    }

    private mutating func setOverride(_ mood: CompanionMood, duration: TimeInterval, now: Date, effects: inout [CompanionEffect]) {
        overrideMood = mood
        overrideUntil = now.addingTimeInterval(duration)
        effects.append(.scheduleReset(after: duration))
    }

    private mutating func prune(at now: Date) {
        recentPokes.removeAll {
            let age = now.timeIntervalSince($0)
            return age < 0 || age > Self.pokeWindow
        }
        if let until = overrideUntil, now >= until {
            overrideMood = nil
            overrideUntil = nil
        }
    }
}
