import Foundation

/// What to do with an agent's settings file.
public enum AgentSettingsEdit: Equatable, Sendable {
    case connect(cliPath: String)
    case disconnect
    /// Puts Lilt in front of Claude's status line, or takes it out again.
    case readLimits(Bool, cliPath: String)
    case restore(AgentSettingsCopy)

    public var isRestore: Bool { reason == .restore }

    var reason: AgentSettingsCopy.Reason {
        switch self {
        case .connect: .connect
        case .disconnect: .disconnect
        case .readLimits: .limits
        case .restore: .restore
        }
    }
}

/// A change to an agent's settings file, worked out to the last byte before anything is written. It can be shown, and
/// `AgentHookInstaller.apply` carries out exactly this or nothing.
public struct AgentSettingsChange: Equatable, Sendable, Identifiable {
    public let target: AgentHookTarget
    public let edit: AgentSettingsEdit
    /// The file itself, where a link leads.
    public let file: URL
    public let before: AgentSettingsFile
    public let after: AgentSettingsFile

    public var id: String { "\(target.rawValue) \(edit.reason.rawValue)" }
    public var changesSomething: Bool { before != after }

    /// A line of the preview.
    public enum Row: Equatable, Sendable {
        case changed(AgentDiffLine)
        /// The start of the list or the object that the next change is in.
        case around(String)
        /// So many lines stay as they are. They are not shown, because these files can hold keys and passwords.
        case same(Int)
    }

    /// Every line that changes, and where it is. A line that also holds something else is taken apart first, one value to a line,
    /// so a change beside a key does not show the key.
    public var rows: [Row] { preview.rows }
    /// `rows` has the values one to a line, and the file does not.
    public var isTakenApart: Bool { preview.isTakenApart }

    /// What to know about `rows` when they are not simply the lines of the file.
    public var note: String? {
        guard isTakenApart else { return nil }
        return counts == (0, 0) ? "The same values, spaced or ordered in another way." : "One value to a line here. The file keeps its own lines."
    }

    private var preview: (rows: [Row], isTakenApart: Bool) {
        let rows = Self.rows(from: Self.lines(before), to: Self.lines(after))
        guard target != .opencode, rows.contains(where: Self.holdsMore) else { return (rows, false) }
        func apart(_ file: AgentSettingsFile) -> [String]? {
            guard let data = file.data else { return [] }
            return JSONText.value(of: data).map { Self.apart($0) }
        }
        guard let old = apart(before), let new = apart(after) else { return (rows, false) }
        return (Self.rows(from: old, to: new), true)
    }

    private static func rows(from before: [String], to after: [String]) -> [Row] {
        // The comma that a line gets because another one follows it is no change to that line.
        let all = AgentDiff.lines(from: before, to: after, firstLine: 1, key: withoutComma)
        var around = Set<Int>()
        for index in all.indices where all[index].kind != .context && (index == 0 || all[index - 1].kind == .context) {
            var depth = depth(all[index].text)
            for outer in all[..<index].indices.reversed() where depth > 0 {
                let own = Self.depth(all[outer].text)
                guard all[outer].kind == .context, own < depth, !all[outer].text.isEmpty else { continue }
                depth = own
                if own > 0, all[outer].text.hasSuffix("{") || all[outer].text.hasSuffix("[") { around.insert(outer) }
            }
        }
        var rows: [Row] = []
        for (index, line) in all.enumerated() {
            let text = AgentText.visible(line.text)
            if line.kind != .context {
                rows.append(.changed(AgentDiffLine(line.kind, text, number: line.number)))
            } else if around.contains(index) {
                rows.append(.around(text))
            } else if case .same(let count)? = rows.last {
                rows[rows.count - 1] = .same(count + 1)
            } else {
                rows.append(.same(1))
            }
        }
        return rows
    }

    /// Whether a line has more on it than one value, or hooks of Lilt alone.
    private static func holdsMore(_ row: Row) -> Bool {
        let line: String
        switch row {
        case .same: return false
        case .around(let text): line = text
        case .changed(let changed): line = changed.text
        }
        let own = String(withoutComma(line)).trimmingCharacters(in: .whitespaces)
        if let entry = try? JSONSerialization.jsonObject(with: Data(own.utf8), options: .fragmentsAllowed) { return countOfValues(entry) > 1 && !AgentHookInstaller.isOnlyLilt(entry) }
        if let object = JSONText.value(of: Data("{\(own)}".utf8)), object.count == 1, let (name, value) = object.first {
            return name != "statusLine" && countOfValues(value) > 1 && !AgentHookInstaller.isOnlyLilt(value)
        }
        // A list or an object that goes on below, or more than one member. The name of the only one is no value.
        return own.matches(of: /"(?:[^"\\]|\\.)*"|[-+.\w]+/).count > 1
    }

    private static func countOfValues(_ value: Any) -> Int {
        switch value {
        case let object as [String: Any]: object.values.reduce(0) { $0 + countOfValues($1) }
        case let list as [Any]: list.reduce(0) { $0 + countOfValues($1) }
        default: 1
        }
    }

    /// The file with every value on a line of its own, and a hook of Lilt in one piece.
    private static func apart(_ value: Any, name: String = "", indent: String = "") -> [String] {
        func all(_ parts: [[String]], _ open: String, _ close: String) -> [String] {
            [indent + name + open] + parts.enumerated().flatMap { index, part in index == parts.count - 1 ? part : part.dropLast() + [part[part.count - 1] + ","] } + [indent + close]
        }
        switch value {
        case let object as [String: Any] where !object.isEmpty && !AgentHookInstaller.isOnlyLilt(object):
            return all(object.keys.sorted().map { apart(object[$0]!, name: JSONText.quoted($0) + ": ", indent: indent + "  ") }, "{", "}")
        case let list as [Any] where !list.isEmpty && !AgentHookInstaller.isOnlyLilt(list):
            return all(list.map { apart($0, indent: indent + "  ") }, "[", "]")
        default:
            return [indent + name + JSONText.written(value, indent: "", unit: "", newline: nil)]
        }
    }

    /// How many lines come and go.
    public var counts: (added: Int, removed: Int) {
        rows.reduce(into: (0, 0)) { counts, row in
            guard case .changed(let line) = row else { return }
            if line.kind == .added { counts.0 += 1 } else { counts.1 += 1 }
        }
    }

    private static func lines(_ file: AgentSettingsFile) -> [String] {
        file.data.map { AgentDiff.split(String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")) } ?? []
    }
    private static func withoutComma(_ line: String) -> Substring { line.hasSuffix(",") ? line.dropLast() : line[...] }
    private static func depth(_ line: String) -> Int { line.prefix { $0 == " " || $0 == "\t" }.count }

    // MARK: - In words

    /// Lilt is in the file already, in another way.
    private var isUpdate: Bool { before.data.map { target == .opencode || !AgentHookInstaller.hooks(target, in: $0).isEmpty } ?? false }

    /// The question to the user.
    public var title: String {
        switch edit {
        case .connect: isUpdate ? "Update Lilt in \(target.title)?" : "Connect \(target.title)?"
        case .disconnect: "Disconnect \(target.title)?"
        case .readLimits(let reads, _): reads ? "Show Claude's plan limits?" : "Stop showing Claude's plan limits?"
        case .restore: "Put back \(target.title)'s settings?"
        }
    }

    /// The button that does it.
    public var verb: String {
        switch edit {
        case .connect: isUpdate ? "Update" : "Connect"
        case .disconnect: "Disconnect"
        case .readLimits(let reads, _): reads ? "Turn On" : "Turn Off"
        case .restore: "Put Back"
        }
    }

    /// What it does, in one or two sentences.
    public var summary: String {
        switch edit {
        case .connect where target == .opencode: return "Lilt writes a plugin, which is a file of its own."
        case .connect:
            let events = after.data.map { AgentHookInstaller.hooks(target, in: $0) } ?? []
            return "Lilt adds a hook to \(events.count) events, so the island shows what \(target.title) does\(target.canAnswer ? " and takes your answers" : "")."
        case .disconnect: return after == .missing ? "Only Lilt is in this file, so the file goes." : "Lilt takes its own lines out again."
        case .readLimits(true, _): return "Claude Code tells its limits only to its status line, so Lilt goes in front of it. A status line you have looks the same as before."
        case .readLimits(false, _): return "Lilt takes itself out of the status line."
        case .restore(let copy):
            let date = copy.savedAt.formatted(date: .abbreviated, time: .shortened)
            return after == .missing ? "There was no such file on \(date), so the file goes." : "The file becomes what it was on \(date)."
        }
    }

    /// The file as a person writes it, and where it is when that is a link.
    public var path: String {
        let own = "~/" + target.configPath
        return file.path.hasSuffix("/" + target.configPath) ? own : own + ", a link to " + (file.path as NSString).abbreviatingWithTildeInPath
    }

    /// The change as text, for `--dry-run`.
    public var text: String {
        let (added, removed) = counts
        let lines = rows.map { row in
            switch row {
            case .changed(let line): (line.kind == .added ? "+ " : "- ") + line.text
            case .around(let text): "  " + text
            case .same(let count): "  … \(count) \(count == 1 ? "line stays as it is" : "lines stay as they are")"
            }
        }
        return ([path] + (note.map { ["(\($0))"] } ?? []) + lines + ["\(added) added, \(removed) removed"]).joined(separator: "\n")
    }
}
