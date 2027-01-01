import Foundation

/// One line of a change to a file.
public struct AgentDiffLine: Equatable, Sendable {
    public enum Kind: Sendable { case context, added, removed }
    public var kind: Kind
    /// Its line in the file, when the agent said where the change is.
    public var number: Int?
    public var text: String

    public init(_ kind: Kind, _ text: String, number: Int? = nil) {
        self.kind = kind
        self.number = number
        self.text = text
    }
}

/// A file an agent changed, and how many lines came and went.
public struct AgentChangedFile: Equatable, Sendable {
    public var path: String
    /// Where it was before this change moved it.
    public var oldPath: String?
    public var isDeleted = false
    public var added: Int
    public var removed: Int

    public init(_ path: String, added: Int = 0, removed: Int = 0) {
        self.path = path
        self.added = added
        self.removed = removed
    }

    public var name: String { AgentText.fileName(path) }

    /// The whole path, from the project's folder.
    public func path(in folder: String?) -> String { AgentText.path(path, in: folder) }

    /// The folder it is in, from the project's folder. Empty for a file right in it.
    public func place(in folder: String?) -> String {
        let whole = AgentText.path(path, in: folder)
        return whole.contains("/") ? (whole as NSString).deletingLastPathComponent : ""
    }

    /// Where it is on the disk. Some agents write paths from the folder they work in.
    public static func location(of path: String, in folder: String?) -> String? {
        if path.hasPrefix("/") { return path }
        if path.hasPrefix("~/") { return (path as NSString).expandingTildeInPath }
        return folder.map { ($0 as NSString).appendingPathComponent(path) }
    }
}

/// A change to one file, as far as the island shows it.
public struct AgentDiff: Equatable, Sendable {
    /// More lines than any open size shows of work that goes on. A request keeps them all.
    static let maximumLines = 24

    public var path: String
    public var added: Int
    public var removed: Int
    public var lines: [AgentDiffLine]
    /// All files of a change to several. `path` and `lines` are the first one's.
    public var files: [AgentChangedFile]

    public init(path: String, added: Int, removed: Int, lines: [AgentDiffLine], files: [AgentChangedFile] = []) {
        self.path = path
        self.added = added
        self.removed = removed
        self.lines = lines
        self.files = files.isEmpty ? [AgentChangedFile(path, added: added, removed: removed)] : files
    }

    /// The new lines are what the work is about, so the old ones above them take at most half of the page's six rows.
    var shortened: AgentDiff {
        var short: [AgentDiffLine] = [], rest = lines[...]
        while short.count < Self.maximumLines, let kind = rest.first?.kind {
            let run = rest.prefix { $0.kind == kind }
            rest = rest.dropFirst(run.count)
            short += kind == .removed && rest.first?.kind == .added ? run.prefix(3) : run
        }
        return AgentDiff(path: path, added: added, removed: removed, lines: Array(short.prefix(Self.maximumLines)), files: files)
    }

    /// The lines to show where there is room for so many. They start where the change starts, with a line before it when the rest
    /// still fits, and move on when the user writes about one further down.
    /// The indices are those of `lines`.
    public func window(_ count: Int, with chosen: Int? = nil) -> ArraySlice<AgentDiffLine> {
        let most = max(0, lines.count - count)
        var start = lines.firstIndex { $0.kind != .context }.map { min(max(0, $0 - 1), most) } ?? 0
        if let chosen, count > 0, lines.indices.contains(chosen) { start = min(max(start, chosen - count + 1), chosen) }
        return lines.dropFirst(start).prefix(count)
    }

    /// The file of each line in a request that shows the patch of several files as it came. Nil for a line of the first one.
    public var owners: [String?] {
        guard files.count > 1 else { return Array(repeating: nil, count: lines.count) }
        var owner: String?
        return lines.indices.map { index in
            let line = lines[index].text
            var name = AgentHookProtocol.fileMarks.first(where: line.hasPrefix).map { AgentHookProtocol.rest(of: line, after: $0) }
            if let names = AgentHookProtocol.header(line, lines.dropFirst(index + 1).first?.text) { name = names.new == AgentHookProtocol.noFile ? names.old : names.new }
            if let name {
                // The names in the patch start at the project's folder, so of `two.txt` and `src/two.txt` the shorter one is meant.
                let places = files.indices.flatMap { file in [files[file].path, files[file].oldPath].compactMap { $0 }.map { (file: file, path: $0) } }
                let place = places.filter { $0.path == name || $0.path.hasSuffix("/" + name) }.min { $0.path.count < $1.path.count }
                owner = place?.file == 0 ? nil : place.map { files[$0.file].path } ?? name
            }
            return owner
        }
    }

    public var file: String { AgentText.fileName(path) }

    /// What happened to the files when the change has no line to show: one went, moved or came empty.
    public var fate: String? {
        guard lines.isEmpty, let first = files.first else { return nil }
        func moved(from old: String) -> String {
            let from = old.split(separator: "/"), to = first.path.split(separator: "/")
            // Renamed where it is, or moved to a folder whose name says where.
            return "Moved \(AgentText.fileName(old)) to \(to.suffix(from.dropLast() == to.dropLast() ? 1 : 2).joined(separator: "/"))"
        }
        let words = first.isDeleted ? "Deleted \(first.name)" : first.oldPath.map(moved) ?? "Changed \(first.name)"
        return files.count == 1 ? words : files.allSatisfy(\.isDeleted) ? "Deleted \(files.count) files" : "\(words) and \(files.count - 1) more"
    }

    /// The line of the file where the change starts, when the agent said where it is.
    public var firstLine: Int? { lines.first { $0.kind != .context && $0.number != nil }?.number }
    /// The first file there is to open, and where its change starts. Only the first file's lines are here, so another one has no line.
    /// While the change is only asked for, a file that will move or go is still where it was.
    public func toOpen(isAsked: Bool) -> (path: String, line: Int?)? {
        guard let index = files.firstIndex(where: { isAsked || !$0.isDeleted }) else { return nil }
        return (isAsked ? files[index].oldPath ?? files[index].path : files[index].path, index == 0 ? firstLine : nil)
    }
    /// Whether a request has the path in a line of its own. A short name in the project's own folder is in the title already.
    public var showsPath: Bool { path != file || path.count > 30 }

    /// A request keeps every line with nil context. Other changes show a few lines around the edit.
    public init(path: String, old: String, new: String, firstLine: Int? = nil, context: Int? = 2) {
        func parts(_ text: String) -> [String] {
            context == nil && !text.isEmpty ? text.components(separatedBy: "\n") : Self.split(text)
        }
        let all = Self.lines(from: parts(old), to: parts(new), firstLine: firstLine)
        let shown = context.map { Self.near(all, context: $0) } ?? all
        self.init(path: path, added: all.count { $0.kind == .added }, removed: all.count { $0.kind == .removed }, lines: shown)
    }

    /// Every line of both texts in order. Lines with the same `key` count as one that stays.
    static func lines(from before: [String], to after: [String], firstLine: Int?, key: (String) -> Substring = { $0[...] }) -> [AgentDiffLine] {
        func line(_ kind: AgentDiffLine.Kind, _ texts: [String], _ index: Int) -> AgentDiffLine { AgentDiffLine(kind, texts[index], number: firstLine.map { $0 + index }) }
        var all: [AgentDiffLine] = [], (left, right) = (0, 0)
        for pair in LineMatch.pairs(before.map(key), after.map(key)) + [(before.count, after.count)] {
            all += (left..<pair.old).map { line(.removed, before, $0) } + (right..<pair.new).map { line(.added, after, $0) }
            if pair.new < after.count { all.append(line(.context, after, pair.new)) }
            (left, right) = (pair.old + 1, pair.new + 1)
        }
        return all
    }

    /// The changed lines with a few around them.
    static func near(_ lines: [AgentDiffLine], context: Int) -> [AgentDiffLine] {
        let changed = lines.indices.filter { lines[$0].kind != .context }
        guard let first = changed.first, let last = changed.last else { return Array(lines.prefix(2 * context)) }
        return Array(lines[max(0, first - context)...min(lines.count - 1, last + context)])
    }

    static func split(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }
}

/// A command an agent runs, and how it ended.
public struct AgentCommand: Equatable, Sendable {
    public enum Outcome: Sendable { case running, succeeded, failed }
    public static let maximumOutputLines = 8

    public var text: String
    public var output: [String]
    public var outcome: Outcome

    public init(_ text: String, output: [String] = [], outcome: Outcome = .running) {
        self.text = text
        self.output = Array(output.suffix(Self.maximumOutputLines))
        self.outcome = outcome
    }
}

/// What the open page shows of a session's work: always the last thing that happened.
public enum AgentStage: Equatable, Sendable {
    case idle
    /// What the user asked for, until the agent does something about it.
    case prompt(String)
    case tool(work: AgentWork, name: String, subject: String)
    case diff(AgentDiff)
    case command(AgentCommand)
    /// The agent's own words.
    case message(String)
    case failure(String)

    /// Tells work that goes on from what takes its place. A command that gets its output and a change that gets its line
    /// numbers stay where they are. Other words, or a tool that turns to something else, are new.
    public var identity: String {
        switch self {
        case .idle: "idle"
        case .prompt(let text): "prompt \(text)"
        case .tool(_, let name, let subject): "tool \(name) \(subject)"
        case .diff(let diff): "diff \(diff.path) \(diff.lines.first?.text ?? "")"
        case .command(let command): "command \(command.text)"
        case .message(let text): "message \(text)"
        case .failure(let text): "failure \(text)"
        }
    }

    /// As much as the page shows once nothing is asked.
    var shortened: AgentStage { if case .diff(let diff) = self { .diff(diff.shortened) } else { self } }
}

/// A tool call as its hook describes it.
public struct AgentToolCall: Equatable, Sendable {
    public var id: String?
    public var name: String
    public var work: AgentWork
    /// What it works on in a few words: a file's name, a command, a pattern.
    public var subject: String
    public var stage: AgentStage
    /// In a request: all it was given that `stage` does not show, one line each.
    public var details: [String] = []

    public init(id: String? = nil, name: String, work: AgentWork? = nil, subject: String = "", stage: AgentStage? = nil) {
        self.id = id
        self.name = name
        self.work = work ?? AgentWork(tool: name)
        self.subject = subject
        self.stage = stage ?? .tool(work: self.work, name: name, subject: subject)
    }

    /// "Editing IslandModel.swift"
    public var sentence: String {
        if isQuestion || name == "question" { return "Waiting for your answer" }
        return subject.isEmpty ? (work == .other ? "Using \(name)" : "\(work.verb)…") : "\(work.verb) \(subject)"
    }

    var diff: AgentDiff? { if case .diff(let diff) = stage { diff } else { nil } }

    /// Claude's own tools for asking the user something, and for showing a plan before it starts.
    var isQuestion: Bool { name == "AskUserQuestion" }
    var isPlan: Bool { name == "ExitPlanMode" }

    /// The agents do not name the call a request is for, so this goes by what it does.
    func isSame(as other: AgentToolCall) -> Bool { name == other.name && subject == other.subject }
}

/// One tool call in the score: one bar.
public struct AgentStep: Equatable, Sendable, Identifiable {
    public enum Outcome: Sendable { case running, done, failed }
    public var id: Int
    public var work: AgentWork
    public var outcome: Outcome
    /// 0...1: how much it did. The bar's height.
    public var weight: Double
    var callID: String?
    /// An agent working for the session does it.
    var isHelper: Bool

    public init(id: Int, work: AgentWork, outcome: Outcome, weight: Double, callID: String? = nil, isHelper: Bool = false) {
        self.id = id
        self.work = work
        self.outcome = outcome
        self.weight = min(1, max(0, weight))
        self.callID = callID
        self.isHelper = isHelper
    }

    static func weight(of call: AgentToolCall) -> Double {
        switch call.work {
        case .edit:
            // 1 line is short, 100 lines are full height; every tenfold adds the same.
            guard let diff = call.diff else { return 0.5 }
            return 0.4 + 0.6 * min(1, log10(Double(max(1, diff.added + diff.removed))) / 2)
        case .run: return 0.62
        case .delegate: return 0.8
        case .browse: return 0.45
        case .plan, .other: return 0.34
        case .read, .search: return 0.24
        }
    }
}

/// Lines and files changed in a session.
public struct AgentDiffStats: Equatable, Sendable {
    static let maximumFiles = 200

    public var added = 0
    public var removed = 0
    /// In the order of their first change, so nothing moves under the pointer.
    public var files: [AgentChangedFile] = []

    public init(added: Int = 0, removed: Int = 0, files: [AgentChangedFile] = []) {
        self.added = added
        self.removed = removed
        self.files = files
    }

    public var hasChanges: Bool { added > 0 || removed > 0 || !files.isEmpty }

    mutating func record(_ diff: AgentDiff) {
        added += diff.added
        removed += diff.removed
        for file in diff.files where !file.path.isEmpty && (file.added > 0 || file.removed > 0 || file.isDeleted || file.oldPath != nil) {
            if let old = file.oldPath, let known = files.firstIndex(where: { $0.path == old }) { files[known].path = file.path }
            if let known = files.firstIndex(where: { $0.path == file.path }) {
                files[known].added += file.added
                files[known].removed += file.removed
                files[known].isDeleted = file.isDeleted
            } else if files.count < Self.maximumFiles {
                files.append(AgentChangedFile(file.path, added: file.added, removed: file.removed))
                files[files.count - 1].isDeleted = file.isDeleted
            }
        }
    }
}

/// The agent's own to-do list.
public struct AgentTasks: Equatable, Sendable {
    public enum State: Sendable { case open, current, done }

    public struct Item: Equatable, Sendable {
        public var id: String
        public var title: String
        public var state: State

        public init(id: String, title: String, state: State) {
            self.id = id
            self.title = title
            self.state = state
        }
    }

    public var items: [Item]

    public init(_ items: [Item]) { self.items = items }

    public var done: Int { items.count { $0.state == .done } }
    public var total: Int { items.count }
    public var current: String? { items.first { $0.state == .current }?.title }
    public var isDone: Bool { done == total }
}

/// How a hook changes the list: some agents send it whole, others one task at a time.
public enum AgentTaskChange: Equatable, Sendable {
    case list(AgentTasks)
    case add(id: String, title: String)
    case set(id: String, AgentTasks.State)
    case remove(id: String)

    func applied(to tasks: AgentTasks?) -> AgentTasks? {
        var items = tasks?.items ?? []
        switch self {
        case .list(let list): items = list.items
        case .add(let id, let title): if !items.contains(where: { $0.id == id }) { items.append(.init(id: id, title: title, state: .open)) }
        case .set(let id, let state): if let index = items.firstIndex(where: { $0.id == id }) { items[index].state = state }
        case .remove(let id): items.removeAll { $0.id == id }
        }
        return items.isEmpty ? nil : AgentTasks(items)
    }
}

enum AgentText {
    static func fileName(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }

    /// One line, with runs of white space made one space.
    static func line(_ text: String, limit: Int = 160) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.count <= limit ? words : words.prefix(limit - 1) + "…"
    }

    /// The path from the project's folder, and from the home folder or the disk for a file that is somewhere else.
    static func path(_ path: String, in folder: String?) -> String {
        let (file, start) = places(path, folder)
        if let start, file.hasPrefix(start) { return String(file.dropFirst(start.count)) }
        return (file as NSString).abbreviatingWithTildeInPath
    }

    /// Where a file of a request really is when that is not in the project's folder. It follows links on the disk, and both
    /// ways to read `link/..`: from where the link is, and from where it leads.
    static func outside(_ path: String, _ folder: String) -> String? {
        let start = real(folder)
        let written = path.hasPrefix("/") ? path : folder + "/" + path
        return [places(path, folder).file, written].map(real).first { !$0.hasPrefix(start == "/" ? start : start + "/") }
    }

    /// The path without links, also for a file that is not there yet.
    static func real(_ path: String) -> String {
        var head = path, tail: [String] = [], links = 0
        while head != "/", !head.isEmpty {
            if let found = realpath(head, nil) {
                defer { free(found) }
                head = String(cString: found)
                break
            }
            let parent = (head as NSString).deletingLastPathComponent
            // `realpath` refuses a link to a file that is not there. Writing to it makes the file.
            if links < 40, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: head) {
                links += 1
                head = target.hasPrefix("/") ? target : parent + "/" + target
            } else {
                tail.append((head as NSString).lastPathComponent)
                head = parent
            }
        }
        // `standardizedFileURL` would write `/private/tmp` in two ways, with and without a file there.
        var parts = head.split(separator: "/").map(String.init)
        for part in tail.reversed() where part != "." { if part == ".." { _ = parts.popLast() } else { parts.append(part) } }
        return "/" + parts.joined(separator: "/")
    }

    /// Both written the same way: `/tmp`, `/var` and `/etc` are also in `/private`.
    private static func places(_ path: String, _ folder: String?) -> (file: String, start: String?) {
        func written(_ url: URL) -> String {
            let path = url.standardizedFileURL.path
            return ["/private/tmp", "/private/var", "/private/etc"].contains(where: path.hasPrefix) ? String(path.dropFirst(8)) : path
        }
        let project = folder.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let start = project.map(written)
        return (written(URL(fileURLWithPath: path, relativeTo: project)), start.map { $0 == "/" ? $0 : $0 + "/" })
    }

    /// Text with nothing in it that a reader cannot see: signs that turn the direction of writing, take no
    /// room, move the cursor or pile up on one letter are written out.
    static func visible(_ text: String) -> String {
        let signs = Array(text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars)
        var shown = String.UnicodeScalarView(), marks = 0
        func isPicture(_ index: Int) -> Bool { signs.indices.contains(index) && signs[index].value > 0xFF && (signs[index].properties.isEmoji || signs[index].value == 0xFE0F) }
        for (index, sign) in signs.enumerated() {
            let kind = sign.properties.generalCategory
            marks = kind == .nonspacingMark || kind == .enclosingMark ? marks + 1 : 0
            let isSeen = switch sign.value {
            case 0x09, 0x0A: true
            // They join one emoji out of several.
            case 0x200D: isPicture(index - 1) && isPicture(index + 1)
            case 0xFE0F: isPicture(index - 1)
            // A blank that is no blank.
            case 0x2800: false
            default:
                !sign.properties.isDefaultIgnorableCodePoint && marks <= 2
                    && ![.control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned].contains(kind)
            }
            shown.append(contentsOf: (!isSeen ? "\\u{\(String(sign.value, radix: 16, uppercase: true))}" : sign == "\t" ? "    " : String(sign)).unicodeScalars)
        }
        return String(shown)
    }

    /// The agent's words as the island shows them: no Markdown marks, no empty lines, not endless.
    /// - Parameter limit: Nil keeps all of it, with its code.
    static func prose(_ text: String, limit: Int? = 600) -> String {
        var fenced = false
        let lines = text.components(separatedBy: .newlines).compactMap { raw -> String? in
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                fenced.toggle()
                // The name of a language can go, and words cannot.
                return limit == nil && line.contains(where: \.isWhitespace) ? raw : nil
            }
            guard !line.isEmpty, !fenced || limit == nil else { return nil }
            if fenced { return raw }
            if line.allSatisfy({ "-=*_|: ".contains($0) }) { return nil }
            while line.hasPrefix("#") { line.removeFirst() }
            if line.hasPrefix("- ") || line.hasPrefix("* ") { line = "• " + line.dropFirst(2) }
            return line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespaces)
        }
        let whole = lines.joined(separator: "\n")
        guard let limit, whole.count > limit else { return whole }
        return whole.prefix(limit - 1) + "…"
    }

    /// The last lines of a command's output, without terminal colours or progress that was overwritten.
    static func output(_ text: String) -> [String] {
        // Output can be megabytes; only its end is shown.
        let tail = String(text.suffix(4000))
        let plain = tail.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
        return plain.components(separatedBy: "\n").compactMap { raw in
            let shown = raw.components(separatedBy: "\r").last { !$0.isEmpty } ?? ""
            let line = shown.replacingOccurrences(of: "\t", with: "  ")
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return String(line.prefix(200))
        }.suffix(AgentCommand.maximumOutputLines)
    }
}
