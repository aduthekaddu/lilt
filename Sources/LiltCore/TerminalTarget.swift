import Foundation

/// Identifies the macOS terminal or editor hosting a coding agent so Lilt can jump directly to it.
public struct TerminalTarget: Equatable, Sendable {
    public let bundleID: String
    public let name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }

    private static let knownBundleNames: [String: String] = [
        "com.mitchellh.ghostty": "Ghostty",
        "com.googlecode.iterm2": "iTerm2",
        "net.kovidgoyal.kitty": "Kitty",
        "com.apple.Terminal": "Terminal",
        "dev.warp.Warp-Stable": "Warp",
        "dev.warp.Warp": "Warp",
        "com.github.wez.wezterm": "WezTerm",
        "org.alacritty": "Alacritty",
        "com.todesktop.230313mzl4w4u92": "Cursor",
        "com.microsoft.VSCode": "VS Code",
        "com.microsoft.VSCodeInsiders": "VS Code",
        "com.exafunction.windsurf": "Windsurf",
        "dev.zed.Zed": "Zed",
        "com.anthropic.claudefordesktop": "Claude",
        "com.google.antigravity": "Antigravity",
        "com.jetbrains.intellij": "IntelliJ",
        "com.apple.dt.Xcode": "Xcode",
    ]

    private static let termProgramToTarget: [String: TerminalTarget] = [
        "ghostty": TerminalTarget(bundleID: "com.mitchellh.ghostty", name: "Ghostty"),
        "iterm.app": TerminalTarget(bundleID: "com.googlecode.iterm2", name: "iTerm2"),
        "apple_terminal": TerminalTarget(bundleID: "com.apple.Terminal", name: "Terminal"),
        "warpterminal": TerminalTarget(bundleID: "dev.warp.Warp-Stable", name: "Warp"),
        "wezterm": TerminalTarget(bundleID: "com.github.wez.wezterm", name: "WezTerm"),
        "vscode": TerminalTarget(bundleID: "com.microsoft.VSCode", name: "VS Code"),
        "zed": TerminalTarget(bundleID: "dev.zed.Zed", name: "Zed"),
        "kitty": TerminalTarget(bundleID: "net.kovidgoyal.kitty", name: "Kitty"),
        "alacritty": TerminalTarget(bundleID: "org.alacritty", name: "Alacritty"),
    ]

    /// Resolves a terminal or editor target from environment hints captured by `lilt hook`.
    public static func resolve(bundleID: String?, termProgram: String?) -> TerminalTarget? {
        if let raw = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            if let name = knownBundleNames[raw] {
                return TerminalTarget(bundleID: raw, name: name)
            }
            if let match = knownBundleNames.first(where: { $0.key.caseInsensitiveCompare(raw) == .orderedSame }) {
                return TerminalTarget(bundleID: match.key, name: match.value)
            }
            if raw.contains(".") {
                let tail = raw.split(separator: ".").last.map(String.init) ?? "Terminal"
                return TerminalTarget(bundleID: raw, name: tail)
            }
        }
        if let term = termProgram?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let match = termProgramToTarget[term] {
            return match
        }
        return nil
    }
}
