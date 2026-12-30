import Foundation

/// Wire protocol family spoken by an AI coding agent's hook mechanism.
public enum AgentWireFormat: String, Equatable, Hashable, Sendable, Codable {
    case claude
    case gemini
    case antigravity
    case copilot
    case opencode
    case generic
}

/// Supported AI coding agents that can stream live activity and approvals to Lilt.
public enum AgentKind: Equatable, Hashable, Sendable, Codable {
    case claude
    case codex
    case cursor
    case gemini
    case antigravity
    case opencode
    case copilot
    case custom(String)

    public init(rawIdentifier: String) {
        let trimmed = rawIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "claude", "claude-code", "claudecode", "claude_code": self = .claude
        case "codex", "openai-codex": self = .codex
        case "cursor", "cursor-cli": self = .cursor
        case "gemini", "gemini-cli", "geminicli": self = .gemini
        case "antigravity", "agy": self = .antigravity
        case "opencode", "open-code": self = .opencode
        case "copilot", "copilot-cli", "github-copilot": self = .copilot
        default:
            self = trimmed.isEmpty ? .custom("Agent") : .custom(trimmed)
        }
    }

    public var rawIdentifier: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .cursor: "cursor"
        case .gemini: "gemini"
        case .antigravity: "antigravity"
        case .opencode: "opencode"
        case .copilot: "copilot"
        case .custom(let name): name.lowercased()
        }
    }

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .gemini: "Gemini CLI"
        case .antigravity: "Antigravity"
        case .opencode: "OpenCode"
        case .copilot: "Copilot CLI"
        case .custom(let name): name
        }
    }

    public var symbol: String {
        switch self {
        case .claude: "sparkles"
        case .codex: "terminal.fill"
        case .cursor: "cursorarrow.rays"
        case .gemini: "sparkle"
        case .antigravity: "atom"
        case .opencode: "chevron.left.forwardslash.chevron.right"
        case .copilot: "paperplane.fill"
        case .custom: "cpu"
        }
    }

    public var brandAccent: ActivityColor {
        switch self {
        case .claude: ActivityColor(red: 0.96, green: 0.56, blue: 0.36)
        case .codex: ActivityColor(red: 0.38, green: 0.78, blue: 1.00)
        case .cursor: ActivityColor(red: 0.68, green: 0.52, blue: 1.00)
        case .gemini: ActivityColor(red: 0.32, green: 0.66, blue: 1.00)
        case .antigravity: ActivityColor(red: 0.24, green: 0.88, blue: 0.86)
        case .opencode: ActivityColor(red: 0.28, green: 0.86, blue: 0.56)
        case .copilot: ActivityColor(red: 0.52, green: 0.58, blue: 1.00)
        case .custom: ActivityColor(red: 0.70, green: 0.78, blue: 0.92)
        }
    }

    public var wireFormat: AgentWireFormat {
        switch self {
        case .claude: .claude
        case .gemini: .gemini
        case .antigravity: .antigravity
        case .copilot: .copilot
        case .opencode: .opencode
        case .codex, .cursor, .custom: .generic
        }
    }
}

/// Lifecycle phase of a coding agent session.
public enum AgentPhase: String, Equatable, Sendable, Codable {
    case thinking
    case working
    case waitingApproval
    case waitingQuestion
    case finished
    case error

    public var badgeTitle: String {
        switch self {
        case .thinking: "Thinking"
        case .working: "Working"
        case .waitingApproval: "Approve"
        case .waitingQuestion: "Question"
        case .finished: "Done"
        case .error: "Error"
        }
    }

    public var isBusy: Bool {
        self == .thinking || self == .working
    }

    public var needsAttention: Bool {
        self == .waitingApproval || self == .waitingQuestion
    }
}

/// Running line-diff tally observed from an agent's edit and write tool calls.
public struct AgentDiffStats: Equatable, Sendable, Codable {
    public var added: Int
    public var removed: Int
    public var files: [String]

    public static let maxTrackedFiles = 32

    public init(added: Int = 0, removed: Int = 0, files: [String] = []) {
        self.added = max(0, added)
        self.removed = max(0, removed)
        self.files = files
    }

    public var hasChanges: Bool {
        added > 0 || removed > 0 || !files.isEmpty
    }

    public var summary: String {
        if added > 0, removed > 0 { return "+\(added) −\(removed)" }
        if added > 0 { return "+\(added)" }
        if removed > 0 { return "−\(removed)" }
        if !files.isEmpty { return "\(files.count) \(files.count == 1 ? "file" : "files")" }
        return ""
    }

    public mutating func record(added: Int, removed: Int, file: String?) {
        self.added += max(0, added)
        self.removed += max(0, removed)
        guard let file, !file.isEmpty else { return }
        let base = URL(fileURLWithPath: file).lastPathComponent
        guard !base.isEmpty, !files.contains(base) else { return }
        if files.count < Self.maxTrackedFiles {
            files.append(base)
        }
    }
}

/// A single recent tool call or milestone shown inside the expanded agent card.
public struct AgentStep: Equatable, Sendable, Codable, Identifiable {
    public var id: String
    public var tool: String
    public var detail: String
    public var failed: Bool

    public init(id: String, tool: String, detail: String, failed: Bool = false) {
        self.id = id
        self.tool = tool
        self.detail = detail
        self.failed = failed
    }
}

/// Blocking tool permission prompt waiting on the user inside the notch.
public struct AgentApproval: Equatable, Sendable, Codable {
    public var requestID: String
    public var tool: String
    public var detail: String
    public var supportsAlways: Bool
    public var queuePosition: Int
    public var queueCount: Int

    public init(requestID: String, tool: String, detail: String, supportsAlways: Bool = true,
                queuePosition: Int = 1, queueCount: Int = 1) {
        self.requestID = requestID
        self.tool = tool
        self.detail = detail
        self.supportsAlways = supportsAlways
        self.queuePosition = max(1, queuePosition)
        self.queueCount = max(1, queueCount)
    }
}

/// Live content rendered for an AI coding agent activity in the compact wings, peek, and open page.
public struct AgentActivityContent: Equatable, Sendable {
    public var sessionID: String
    public var kind: AgentKind
    public var project: String
    public var cwd: String?
    public var phase: AgentPhase
    public var statusLine: String
    public var detailLine: String?
    public var diff: AgentDiffStats
    public var recentSteps: [AgentStep]
    public var pendingApproval: AgentApproval?
    public var terminalBundleID: String?
    public var terminalName: String?
    public var actions: [ActivityAction]

    public init(sessionID: String, kind: AgentKind, project: String, cwd: String? = nil, phase: AgentPhase,
                statusLine: String, detailLine: String? = nil, diff: AgentDiffStats = AgentDiffStats(),
                recentSteps: [AgentStep] = [], pendingApproval: AgentApproval? = nil,
                terminalBundleID: String? = nil, terminalName: String? = nil, actions: [ActivityAction] = []) {
        self.sessionID = sessionID
        self.kind = kind
        self.project = project
        self.cwd = cwd
        self.phase = phase
        self.statusLine = statusLine
        self.detailLine = detailLine
        self.diff = diff
        self.recentSteps = recentSteps
        self.pendingApproval = pendingApproval
        self.terminalBundleID = terminalBundleID
        self.terminalName = terminalName
        self.actions = actions
    }

    public var accent: ActivityColor {
        switch phase {
        case .waitingApproval, .waitingQuestion:
            ActivityColor(red: 1.00, green: 0.76, blue: 0.22)
        case .finished:
            ActivityColor(red: 0.30, green: 0.88, blue: 0.54)
        case .error:
            ActivityColor(red: 1.00, green: 0.38, blue: 0.34)
        case .thinking, .working:
            kind.brandAccent
        }
    }

    public var shownActions: [ActivityAction] {
        Array(actions.prefix(GenericContent.maximumShownActions))
    }

    public var peekAction: ActivityAction? {
        actions.first
    }
}
