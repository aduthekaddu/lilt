import Foundation

/// The `lilt` command's arguments, read in one left-to-right pass. `--name value` pairs keep
/// their positions, so an option's value is never read as an option itself
/// (`--title --pid` is a title). The global `--pid <pid>` may appear anywhere.
public struct CommandLineOptions: Equatable, Sendable {
    public var positional: [String] = []
    public var options: [String: String] = [:]
    public var pid: Int32?

    /// Options that take no value.
    public static let flags: Set<String> = ["quiet", "help"]

    /// `--help` anywhere it is an option, or `help` / `-h` as the command.
    public var wantsHelp: Bool {
        options["help"] != nil || positional.first == "help" || positional.first == "-h"
    }

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case missingValue(String)
        case notAProcessID(String)

        public var description: String {
            switch self {
            case .missingValue(let option): "--\(option) needs a value"
            case .notAProcessID(let text): "--pid needs a process id, not '\(text)'"
            }
        }
    }

    public init(positional: [String] = [], options: [String: String] = [:], pid: Int32? = nil) {
        self.positional = positional
        self.options = options
        self.pid = pid
    }

    public static func parse(_ arguments: [String]) throws(Problem) -> CommandLineOptions {
        var result = CommandLineOptions()
        var i = 0
        while i < arguments.count {
            let argument = arguments[i]
            i += 1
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
                result.options[name] = value
            }
        }
        return result
    }
}
