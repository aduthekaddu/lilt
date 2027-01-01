import Foundation

/// Where an agent runs, as exactly as its surroundings tell.
public struct AgentPlace: Equatable, Sendable {
    /// A pane of tmux, which has its own idea of what is in front.
    public struct Tmux: Equatable, Sendable {
        public var pane: String
        public var socket: String?

        public init(pane: String, socket: String?) {
            self.pane = pane
            self.socket = socket
        }
    }

    public var bundleID: String
    public var name: String
    /// "/dev/ttys004": one tab of a terminal.
    public var tty: String?
    public var tmux: Tmux?

    public init(bundleID: String, name: String? = nil, tty: String? = nil, tmux: Tmux? = nil) {
        self.bundleID = bundleID
        self.name = name ?? Self.name(of: bundleID)
        self.tty = tty
        self.tmux = tmux
    }

    /// Terminals whose tabs can be found by their tty.
    public static let scriptableTerminals: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2"]

    /// Whether Lilt can bring exactly this tab in front, and not only its app.
    public var isExact: Bool { Self.scriptableTerminals.contains(bundleID) && tty != nil }

    static func name(of bundleID: String) -> String {
        names[bundleID] ?? bundleID.split(separator: ".").last.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? bundleID
    }

    private static let names: [String: String] = [
        "com.apple.Terminal": "Terminal",
        "com.googlecode.iterm2": "iTerm",
        "com.mitchellh.ghostty": "Ghostty",
        "net.kovidgoyal.kitty": "kitty",
        "dev.warp.Warp-Stable": "Warp",
        "dev.warp.Warp-Preview": "Warp",
        "com.github.wez.wezterm": "WezTerm",
        "org.alacritty": "Alacritty",
        "co.zeit.hyper": "Hyper",
        "com.todesktop.230313mzl4w4u92": "Cursor",
        "com.microsoft.VSCode": "VS Code",
        "com.microsoft.VSCodeInsiders": "VS Code",
        "com.vscodium": "VSCodium",
        "com.exafunction.windsurf": "Windsurf",
        "dev.zed.Zed": "Zed",
        "dev.zed.Zed-Preview": "Zed",
        "com.anthropic.claudefordesktop": "Claude",
        "com.openai.codex": "Codex",
        "com.google.antigravity": "Antigravity",
        "com.apple.dt.Xcode": "Xcode",
    ]

    /// `TERM_PROGRAM` names, for when no app is among the agent's parents, as inside tmux.
    private static let programs: [String: String] = [
        "apple_terminal": "com.apple.Terminal",
        "iterm.app": "com.googlecode.iterm2",
        "ghostty": "com.mitchellh.ghostty",
        "warpterminal": "dev.warp.Warp-Stable",
        "wezterm": "com.github.wez.wezterm",
        "vscode": "com.microsoft.VSCode",
        "zed": "dev.zed.Zed",
        "kitty": "net.kovidgoyal.kitty",
        "alacritty": "org.alacritty",
    ]

    /// What `lilt hook` sends about its surroundings.
    init?(_ fields: AgentFields) {
        let program = fields.string("term_program").flatMap { Self.programs[$0.lowercased()] }
        guard let bundle = fields.string("bundle_id") ?? program else { return nil }
        self.init(bundleID: bundle, tty: fields.string("tty").flatMap(Self.device),
                  tmux: fields.string("tmux_pane").map { Tmux(pane: $0, socket: fields.string("tmux_socket")) })
        // tmux pane ids look like "%12". Anything else would be an argument of our own making.
        if let pane = tmux?.pane, pane.range(of: "^%[0-9]+$", options: .regularExpression) == nil { tmux = nil }
    }

    /// Only a real terminal device passes, because the name ends up in a script.
    public static func device(_ raw: String) -> String? {
        let name = raw.hasPrefix("/dev/") ? String(raw.dropFirst(5)) : raw
        return name.range(of: "^ttys[0-9]+$", options: .regularExpression) == nil ? nil : "/dev/" + name
    }

    /// The script that brings the tab with this tty in front. It answers "true" when it found one.
    public static func script(bundleID: String, tty: String) -> String? {
        guard let tty = device(tty) else { return nil }
        switch bundleID {
        case "com.apple.Terminal":
            return """
            tell application id "com.apple.Terminal"
              repeat with w in windows
                repeat with t in tabs of w
                  if tty of t is "\(tty)" then
                    set selected of t to true
                    set miniaturized of w to false
                    set index of w to 1
                    activate
                    return true
                  end if
                end repeat
              end repeat
              return false
            end tell
            """
        case "com.googlecode.iterm2":
            return """
            tell application id "com.googlecode.iterm2"
              repeat with w in windows
                repeat with t in tabs of w
                  repeat with s in sessions of t
                    if tty of s is "\(tty)" then
                      select w
                      select t
                      select s
                      activate
                      return true
                    end if
                  end repeat
                end repeat
              end repeat
              return false
            end tell
            """
        default:
            return nil
        }
    }
}
