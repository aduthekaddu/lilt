import Foundation

/// The `lilt` command's arguments, read in one left-to-right pass. `--name value` pairs keep
/// their positions, so an option's value is never read as an option itself
/// (`--title --pid` is a title). The global `--pid <pid>` may appear anywhere.
public struct CommandLineOptions: Equatable, Sendable {
    public var positional: [String] = []
    public var options: [String: String] = [:]
    /// Every `--button`, in order. `options` holds the last one, so that it is checked like the rest.
    public var buttons: [String] = []
    /// What follows `--` in `lilt run -- <command>`, untouched. Nil without `--`.
    public var command: [String]?
    public var pid: Int32?
    /// `version` or `--version`, on its own. With anything else it is a wrong command, so it never
    /// hides that something was not carried out.
    public private(set) var wantsVersion = false

    /// Options that take no value.
    public static let flags: Set<String> = ["quiet", "help", "version", "json", "dry-run", "force", "listen", "allow"]

    /// `--help` anywhere it is an option, or `help` / `-h` as the command.
    public var wantsHelp: Bool {
        options["help"] != nil || positional.first == "help" || positional.first == "-h"
    }

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case missingValue(String)
        case notAProcessID(String)
        /// An option the command does not take, such as a misspelt `--progres`.
        case unknownOption(String)

        public var description: String {
            switch self {
            case .missingValue(let option): "--\(option) needs a value"
            case .notAProcessID(let text): "--pid needs a process id, not '\(text)'"
            case .unknownOption(let option): "unknown option --\(option)"
            }
        }
    }

    /// The options `activity start` and `activity update` take.
    public static let activityOptions: Set<String> = [
        "title", "subtitle", "symbol", "progress", "countdown", "accent", "priority", "expires", "client", "quiet",
    ]

    /// The options the command in `positional` takes, besides `--pid` and `--help`.
    public static func allowedOptions(for positional: [String]) -> Set<String> {
        switch (positional.first, positional.dropFirst().first) {
        case ("activity", "start"), ("activity", "update"): return activityOptions
        case ("activity", "end"): return ["client"]
        case ("timer", "list"), ("doctor", _): return ["json"]
        case ("ask", _): return ["button", "subtitle", "symbol", "accent", "timeout"]
        case ("run", _): return ["title", "symbol"]
        case ("hook", _): return ["agent", "socket", "listen"]
        case ("statusline", _): return ["then", "socket"]
        case ("agent", "install"), ("agent", "uninstall"): return ["cli", "home", "dry-run"]
        case ("agent", "restore"): return ["home", "dry-run", "force"]
        case ("agent", _): return ["cli", "home"]
        case ("plugin", "new"): return ["language"]
        case ("plugin", "check"): return ["allow"]
        case ("plugin", _): return ["support"]
        default: return []
        }
    }

    /// Throws for the first option (alphabetically) that the command does not take, so a typo
    /// fails instead of being dropped silently.
    public func checkOptions() throws(Problem) {
        let allowed = Self.allowedOptions(for: positional).union(["help"])
        if let unknown = options.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw .unknownOption(unknown)
        }
    }

    public init(positional: [String] = [], options: [String: String] = [:], pid: Int32? = nil) {
        self.positional = positional
        self.options = options
        self.pid = pid
    }

    public static func parse(_ arguments: [String]) throws(Problem) -> CommandLineOptions {
        var result = CommandLineOptions()
        result.wantsVersion = arguments == ["version"] || arguments == ["--version"]
        var i = 0
        while i < arguments.count {
            let argument = arguments[i]
            i += 1
            // Only `run` ends its options with `--`. Elsewhere it has always been a word like any other.
            if argument == "--", result.positional.first == "run" {
                result.command = Array(arguments[i...])
                break
            }
            guard argument.hasPrefix("--"), argument.count > 2 else {
                result.positional.append(argument)
                continue
            }
            let name = String(argument.dropFirst(2))
            if flags.contains(name) {
                result.options[name] = "1"
                continue
            }
            guard i < arguments.count else { throw .missingValue(name) }
            let value = arguments[i]
            i += 1
            if name == CommandAddress.key {
                guard let pid = CommandAddress.parse(value) else { throw .notAProcessID(value) }
                result.pid = pid
            } else {
                if name == "button" { result.buttons.append(value) }
                result.options[name] = value
            }
        }
        return result
    }
}
