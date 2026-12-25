import Foundation

/// The version the About section and `lilt version` show, from the app's Info.plist (which
/// `scripts/build-app.sh` writes): "1.0.0 (1)".
public enum AppVersion {
    /// `short` is `CFBundleShortVersionString`, `build` is `CFBundleVersion`. A build run straight
    /// from SwiftPM has no Info.plist, so it reads "dev".
    public static func display(short: String?, build: String?) -> String {
        guard let short = short?.trimmingCharacters(in: .whitespaces), !short.isEmpty else { return "dev" }
        guard let build = build?.trimmingCharacters(in: .whitespaces), !build.isEmpty, build != short else { return short }
        return "\(short) (\(build))"
    }

    /// The version of the `lilt` command whose executable is at `path`: that of the app it ships
    /// in, as `Lilt.app/Contents/Helpers/lilt`. Outside an app it reads "dev".
    public static func display(commandAt path: String) -> String {
        let contents = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent()
        let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist"))
        return display(short: info?["CFBundleShortVersionString"] as? String, build: info?["CFBundleVersion"] as? String)
    }

    public static let license = "Apache License 2.0"
    public static let projectURL = URL(string: "https://github.com/aduthekaddu/lilt")!
    public static let helpURL = URL(string: "#readme", relativeTo: projectURL)!.absoluteURL
    public static let reportBugURL = projectURL.appending(path: "issues/new")
    public static let whatsNewURL = projectURL.appending(path: "releases")
}

/// A shell command as the Automation settings show it: parts that are only ever broken between,
/// never inside. A command's first part is the command and what it acts on; each later part is one
/// option with its value, so a narrow window wraps at the spaces between options. Copying copies
/// `text`, the parts joined by single spaces, which is exactly what is shown.
public struct ShellLine: Equatable, Sendable {
    public let parts: [String]

    public init(_ parts: [String]) {
        self.parts = parts
    }

    public var text: String { parts.joined(separator: " ") }

    public static let examples: [ShellLine] = [
        ShellLine(["lilt activity start build", "--title \"Building\"", "--symbol hammer.fill", "--progress 0.4"]),
        ShellLine(["lilt activity end build"]),
        ShellLine(["lilt timer 25m Focus"]),
    ]

    /// Links the bundled command into /usr/local/bin, creating the folder first: a fresh Mac
    /// (Apple silicon ones especially) has none, and `ln` cannot make it. The folder is on every
    /// Mac's default PATH (/etc/paths). `-f` replaces a link left by an earlier install.
    public static func install(cliPath: String) -> ShellLine {
        ShellLine(["sudo mkdir -p /usr/local/bin &&", "sudo ln -sf", quoted(cliPath), "/usr/local/bin/lilt"])
    }

    /// `word` as one word for a POSIX shell (zsh and bash included): in single quotes, inside
    /// which nothing is special, with each single quote spelt '\''.
    public static func quoted(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
