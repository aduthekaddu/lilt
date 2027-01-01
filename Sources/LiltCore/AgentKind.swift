import Foundation

/// A coding agent that can stream its work to Lilt.
public enum AgentKind: Hashable, Sendable {
    case claude, codex, cursor, gemini, antigravity, opencode, copilot
    case custom(String)

    public init(rawIdentifier: String) {
        let trimmed = rawIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "claude", "claude-code", "claudecode", "claude_code": self = .claude
        case "codex", "openai-codex": self = .codex
        case "cursor", "cursor-cli", "cursor-agent": self = .cursor
        case "gemini", "gemini-cli", "geminicli": self = .gemini
        case "antigravity", "agy": self = .antigravity
        case "opencode", "open-code": self = .opencode
        case "copilot", "copilot-cli", "github-copilot": self = .copilot
        case "": self = .custom("Agent")
        default: self = .custom(String(trimmed.prefix(24)))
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
        case .claude: "Claude"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .gemini: "Gemini"
        case .antigravity: "Antigravity"
        case .opencode: "OpenCode"
        case .copilot: "Copilot"
        case .custom(let name): name
        }
    }

    /// The colour of this agent's Pip.
    public var tint: ActivityColor {
        switch self {
        case .claude: ActivityColor(red: 1.00, green: 0.56, blue: 0.38)
        case .codex: ActivityColor(red: 0.93, green: 0.94, blue: 0.97)
        case .cursor: ActivityColor(red: 0.72, green: 0.60, blue: 1.00)
        case .gemini: ActivityColor(red: 0.45, green: 0.66, blue: 1.00)
        case .antigravity: ActivityColor(red: 0.30, green: 0.86, blue: 0.80)
        case .opencode: ActivityColor(red: 1.00, green: 0.80, blue: 0.36)
        case .copilot: ActivityColor(red: 0.98, green: 0.55, blue: 0.80)
        case .custom: ActivityColor(red: 0.66, green: 0.74, blue: 0.88)
        }
    }
}

/// One session of one agent. Two agents may use the same session id.
public struct AgentSessionKey: Hashable, Sendable {
    public let agent: AgentKind
    public let id: String

    private enum Origin: String, Sendable { case session, process, folder }
    private let origin: Origin

    public init(agent: AgentKind, id: String) {
        self.agent = agent
        self.id = id
        origin = .session
    }

    init(agent: AgentKind, session: String?, process: Int32?, folder: String?) {
        self.agent = agent
        if let session, !session.allSatisfy(\.isWhitespace) {
            (origin, id) = (.session, session)
        } else if let process {
            (origin, id) = (.process, String(process))
        } else {
            (origin, id) = (.folder, folder ?? "default")
        }
    }

    /// A folder can group work on the island, but it cannot tell which agent should hear a note.
    var hearsWords: Bool { origin != .folder && (agent == .claude || agent == .codex) }

    public var rawValue: String {
        let source = origin == .session ? agent.rawIdentifier : "\(agent.rawIdentifier):\(origin.rawValue)"
        return "\(source)/\(id)"
    }
}

/// The kind of work a tool call does, whatever the agent calls the tool.
public enum AgentWork: String, Sendable, CaseIterable {
    case read, search, edit, run, browse, delegate, plan, other

    public init(tool: String) {
        let name = tool.lowercased()
        if name.hasPrefix("mcp__") || name.hasPrefix("mcp_") { self = .other; return }
        let key = name.filter { $0.isLetter }
        switch key {
        case "todowrite", "todoread", "taskcreate", "taskupdate", "tasklist", "updateplan", "exitplanmode", "enterplanmode", "writetodos", "askuserquestion", "question":
            self = .plan
        case "agent", "task", "workflow", "spawnagent", "delegate", "subagent": self = .delegate
        case "webfetch", "websearch", "googlewebsearch", "fetch", "openurl", "searchweb", "readurlcontent": self = .browse
        case "ls", "list", "listdirectory", "listdir", "readfolder": self = .read
        default:
            if ["edit", "write", "patch", "replace", "createfile", "insert"].contains(where: key.contains) { self = .edit }
            else if ["grep", "glob", "search", "find"].contains(where: key.contains) { self = .search }
            else if ["bash", "shell", "command", "exec", "terminal", "monitor"].contains(where: key.contains) { self = .run }
            else if ["read", "view", "cat", "open"].contains(where: key.contains) { self = .read }
            else { self = .other }
        }
    }

    /// "Editing", as in "Editing IslandModel.swift".
    public var verb: String {
        switch self {
        case .read: "Reading"
        case .search: "Searching"
        case .edit: "Editing"
        case .run: "Running"
        case .browse: "Browsing"
        case .delegate: "Delegating"
        case .plan: "Planning"
        case .other: "Using"
        }
    }

    public var symbol: String {
        switch self {
        case .read: "doc.text"
        case .search: "magnifyingglass"
        case .edit: "pencil"
        case .run: "terminal"
        case .browse: "globe"
        case .delegate: "person.2"
        case .plan: "checklist"
        case .other: "puzzlepiece.extension"
        }
    }
}
