import Foundation

/// The editors Lilt opens a file in. An agent writes the file and its name, so it never goes to whatever app the system
/// has for it: a `.command` file would run.
public struct CodeEditor: Equatable, Sendable {
    enum Way: Equatable, Sendable {
        /// Takes `scheme://file/path:line`.
        case address(String)
        /// Xcode's own tool, which knows lines.
        case xed
        /// Opens the file at its beginning.
        case file
    }

    public let bundleID: String
    let way: Way

    private init(_ bundleID: String, _ way: Way = .file) {
        self.bundleID = bundleID
        self.way = way
    }

    /// The one that is always there.
    public static let textEdit = CodeEditor("com.apple.TextEdit")

    /// In the order they are tried when several are open.
    public static let known: [CodeEditor] = [
        CodeEditor("dev.zed.Zed", .address("zed")), CodeEditor("dev.zed.Zed-Preview", .address("zed")),
        CodeEditor("com.todesktop.230313mzl4w4u92", .address("cursor")), CodeEditor("com.exafunction.windsurf", .address("windsurf")),
        CodeEditor("com.microsoft.VSCode", .address("vscode")), CodeEditor("com.microsoft.VSCodeInsiders", .address("vscode-insiders")),
        CodeEditor("com.vscodium", .address("vscodium")), CodeEditor("com.google.antigravity", .address("antigravity")),
        CodeEditor("com.apple.dt.Xcode", .xed), CodeEditor("com.sublimetext.4"), CodeEditor("com.sublimetext.3"), CodeEditor("com.panic.Nova"),
        CodeEditor("com.jetbrains.intellij"), CodeEditor("com.jetbrains.intellij.ce"), CodeEditor("com.jetbrains.WebStorm"), CodeEditor("com.jetbrains.pycharm"), CodeEditor("com.jetbrains.goland"),
        CodeEditor("com.jetbrains.rustrover"), CodeEditor("com.google.android.studio"), CodeEditor("com.barebones.bbedit"), CodeEditor("com.macromates.TextMate"),
        CodeEditor("org.vim.MacVim"), CodeEditor("com.coteditor.CotEditor"), textEdit,
    ]

    /// The editor the agent runs in; else the one the user chose for such files, if it is an editor and open; else one that is
    /// open; else the chosen one.
    /// - Parameters:
    ///   - place: The app the agent runs in.
    ///   - chosen: The app the system opens such a file with.
    ///   - open: All apps that run now.
    public static func pick(place: String?, chosen: String?, open: Set<String>) -> CodeEditor {
        func editor(_ bundleID: String?) -> CodeEditor? { known.first { $0.bundleID == bundleID } }
        let chosen = editor(chosen)
        if let own = editor(place) { return own }
        if let chosen, open.contains(chosen.bundleID) { return chosen }
        return known.first { open.contains($0.bundleID) && $0 != textEdit } ?? chosen ?? textEdit
    }

    public enum Opening: Equatable, Sendable {
        case address(URL)
        case command(String, [String])
        case file(URL)
    }

    public func opening(_ path: String, line: Int?) -> Opening {
        let file = URL(fileURLWithPath: path)
        switch way {
        case .address(let scheme):
            var parts = URLComponents()
            (parts.scheme, parts.host, parts.path) = (scheme, "file", file.path + (line.map { ":\($0)" } ?? ""))
            return parts.url.map(Opening.address) ?? .file(file)
        case .xed: return .command("/usr/bin/xed", (line.map { ["--line", String($0)] } ?? []) + [file.path])
        case .file: return .file(file)
        }
    }
}
