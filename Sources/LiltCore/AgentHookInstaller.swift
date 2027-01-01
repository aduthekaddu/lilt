import Darwin
import Foundation

/// The agents Lilt can connect with one click, or with `lilt agent install`.
public enum AgentHookTarget: String, CaseIterable, Sendable, Identifiable {
    case claude, codex, opencode, copilot, gemini, antigravity, cursor

    public var id: String { rawValue }
    public var agent: AgentKind { AgentKind(rawIdentifier: rawValue) }

    public var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        case .copilot: "Copilot CLI"
        case .gemini: "Gemini CLI"
        case .antigravity: "Antigravity"
        case .cursor: "Cursor"
        }
    }

    /// The name on the command line.
    public var argument: String { self == .antigravity ? "agy" : rawValue }

    public init?(argument: String) {
        let agent = AgentKind(rawIdentifier: argument)
        guard let match = Self.allCases.first(where: { $0.agent == agent }) else { return nil }
        self = match
    }

    /// Whether the island can answer for the user. The other agents only show their work, because their
    /// hooks cannot tell a request the user has to see from one their own rules already settle.
    public var canAnswer: Bool { [.claude, .codex, .opencode].contains(self) }

    /// Where its hooks live, below the home folder.
    public var configPath: String {
        switch self {
        case .claude: ".claude/settings.json"
        case .codex: ".codex/hooks.json"
        case .opencode: ".config/opencode/plugins/lilt.js"
        case .copilot: ".copilot/hooks/lilt.json"
        case .gemini: ".gemini/settings.json"
        case .antigravity: ".gemini/config/hooks.json"
        case .cursor: ".cursor/hooks.json"
        }
    }

    /// A folder that exists once the agent was used on this Mac.
    var homePath: String {
        switch self {
        case .claude: ".claude"
        case .codex: ".codex"
        case .opencode: ".config/opencode"
        case .copilot: ".copilot"
        case .gemini: ".gemini"
        case .antigravity: ".gemini/config"
        case .cursor: ".cursor"
        }
    }

    public func isPresent(home: URL) -> Bool { FileManager.default.fileExists(atPath: home.appendingPathComponent(homePath).path) }
}

/// Connects agents to Lilt by adding `lilt hook` to their own settings. Everything else in those files stays as it is
/// written. A change is worked out first (`change`), and `apply` keeps a copy of the file before it carries it out.
public enum AgentHookInstaller {
    public enum Status: Equatable, Sendable {
        case absent
        /// Lilt is in the agent's settings, but not the way this version writes it.
        case outdated
        case current
    }

    public enum InstallError: Error, LocalizedError, Equatable {
        case unreadable(String)
        case invalidJSON(String)
        /// Lilt cannot be sure that the rest of the file would stay the same.
        case uncertain(String)
        case readOnly(String)
        /// A link to a folder that is not there now, such as one on a disk that is not connected.
        case lostLink(String)
        case changedMeanwhile(String)
        case noCopy(String, reason: String)
        case writeFailed(String)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let path): "Could not read \(short(path))."
            case .invalidJSON(let path): "\(short(path)) is not plain JSON, so Lilt left it alone. Comments and commas after a last item are not JSON either."
            case .uncertain(let path): "Something in \(short(path)) is not where Lilt expects it, or is there twice, so Lilt left it alone."
            case .readOnly(let path): "\(short(path)) is read-only, so Lilt left it alone."
            case .lostLink(let path): "\(short(path)) is a link to a place that is not there now, so Lilt left it alone."
            case .changedMeanwhile(let path): "\(short(path)) has changed since you looked, so Lilt left it alone. Look at the change again."
            case .noCopy(let path, let reason): "Lilt could not keep a copy of \(short(path)), so it changed nothing: \(reason)"
            case .writeFailed(let reason): reason
            }
        }

        private func short(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
    }

    // MARK: - Work out a change, and carry it out

    /// What `edit` would do to the agent's settings file now. Nothing is written.
    public static func change(_ target: AgentHookTarget, _ edit: AgentSettingsEdit, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> AgentSettingsChange {
        let file = try place(target, home: home), before = try look(at: file)
        let after = switch edit {
        case .restore(let copy): try restored(copy, over: before)
        case .connect where target == .opencode: AgentSettingsFile.present(Data(openCodePlugin(home: home).utf8), mode: before.mode)
        case .disconnect where target == .opencode: AgentSettingsFile.missing
        case .connect(let path): try rewritten(before, file) { old in
            let new = installed(target, in: old, command: command(target, cliPath: path))
            // Taking Lilt out again must give what was there. It does not when something else is where Lilt's entries go.
            guard JSONText.isSame(withoutLilt(target, in: new), withoutLilt(target, in: old)) else { throw InstallError.uncertain(file.path) }
            return new
        }
        case .readLimits(let reads, let path): try rewritten(before, file) { old in
            let new = withStatusLine(reads, in: old, cliPath: path)
            guard JSONText.isSame(withoutStatusLine(new), withoutStatusLine(old)) else { throw InstallError.uncertain(file.path) }
            return new
        }
        case .disconnect: try before == .missing ? before : rewritten(before, file) { root in
            let rest = removed(target, from: root)
            return target == .claude ? withoutStatusLine(rest) : rest
        }
        }
        // Copilot's file is Lilt's own, unless someone added to it.
        let isEmpty = target == .copilot && edit == .disconnect && after.data.flatMap(JSONText.value)?.isEmpty == true
        let change = AgentSettingsChange(target: target, edit: edit, file: file, isLinked: file != home.appendingPathComponent(target.configPath), before: before, after: isEmpty ? .missing : after)
        if change.changesSomething, before != .missing, access(file.path, W_OK) != 0 { throw InstallError.readOnly(file.path) }
        return change
    }

    /// Makes exactly the change shown and returns the copy that undoes it. No change needs no copy.
    @discardableResult
    public static func apply(_ change: AgentSettingsChange, home: URL = FileManager.default.homeDirectoryForCurrentUser, now: Date = Date()) throws -> AgentSettingsCopy? {
        try apply(change, home: home, now: now, meanwhile: { _ in })
    }

    /// The two moments in which someone else can save the file unseen: before it changes, and before it goes back.
    enum Moment { case change, back }

    /// - Parameter meanwhile: Runs in each of these moments, for tests.
    @discardableResult
    static func apply(_ change: AgentSettingsChange, home: URL, now: Date, meanwhile: (Moment) throws -> Void) throws -> AgentSettingsCopy? {
        guard change.changesSomething else { return nil }
        let copies = AgentSettingsCopies(change.target, home: home), copy: AgentSettingsCopy
        do { copy = try copies.save(change, at: now) }
        catch { throw InstallError.noCopy(change.file.path, reason: error.localizedDescription) }
        do { try write(change, home: home, at: now, meanwhile) }
        catch {
            // The file is as it was, so this copy would only take the place of another one.
            copies.remove(copy)
            throw error
        }
        copies.prune(at: now)
        return copy
    }

    /// The copies of the agent's settings, the newest first.
    public static func copies(_ target: AgentHookTarget, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [AgentSettingsCopy] {
        AgentSettingsCopies(target, home: home).all
    }

    /// The copy that undoes the last change Lilt made for another reason than to put a copy back. Asking twice gives the same one.
    public static func lastCopy(_ target: AgentHookTarget, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> AgentSettingsCopy? {
        copies(target, home: home).first { $0.reason != .restore }
    }

    /// A copy can go back without a warning only at the same path, over what Lilt wrote there most recently.
    /// A save after the preview is for `apply` to find.
    public static func isUntouched(_ change: AgentSettingsChange, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        guard let last = copies(change.target, home: home).first, last.about.path == change.file.path else { return false }
        if case .restore(let copy) = change.edit, copy != last { return false }
        return last.about.wrote == change.before.mark
    }

    public static func status(_ target: AgentHookTarget, cliPath: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Status {
        guard let file = try? place(target, home: home), let data = try? look(at: file).data else { return .absent }
        if target == .opencode { return data == Data(openCodePlugin(home: home).utf8) ? .current : .outdated }
        guard let root = JSONText.value(of: data) else { return .absent }
        // Also when nothing is left to add, because the user's own commands run Lilt for every event.
        if JSONText.isSame(root, installed(target, in: root, command: command(target, cliPath: cliPath))) { return .current }
        return JSONText.isSame(root, removed(target, from: root)) ? .absent : .outdated
    }

    /// The events in this file that run Lilt.
    static func hooks(_ target: AgentHookTarget, in data: Data) -> [String] {
        guard let root = JSONText.value(of: data) else { return [] }
        let lists = (target == .antigravity ? root["lilt"] : root["hooks"]) as? [String: Any] ?? [:]
        return lists.filter { callsLilt($0.value, for: target) }.keys.sorted()
    }

    /// The `lilt` a hook should run: the one inside this app, or else an installed one.
    public static func cliPath(bundle: URL? = nil, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        ([bundle?.appendingPathComponent("Contents/Helpers/lilt").path, "/Applications/Lilt.app/Contents/Helpers/lilt",
          home.appendingPathComponent(".local/bin/lilt").path, "/opt/homebrew/bin/lilt", "/usr/local/bin/lilt"] as [String?])
            .compactMap { $0 }.first(where: FileManager.default.isExecutableFile) ?? "lilt"
    }

    // MARK: - Where Lilt listens

    /// The socket Lilt.app and `lilt hook` meet at. Both ends also check that the other belongs to the same user.
    public static func socketPath(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                  environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let path = environment["LILT_SOCKET"], !path.isEmpty { return path }
        let preferred = home.appendingPathComponent("Library/Application Support/Lilt/lilt.sock").path
        // macOS allows 104 bytes for the path of a socket. The user's temporary folder is short, and closed to others.
        return preferred.utf8.count < 104 ? preferred : URL(fileURLWithPath: userTemporaryFolder()).appendingPathComponent("lilt.sock").path
    }

    private static func userTemporaryFolder() -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else { return NSTemporaryDirectory() }
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    // MARK: - What goes into the settings

    /// Seconds an agent waits for the user before it asks in its own window.
    static let patience = 3600

    static func events(_ target: AgentHookTarget) -> [String] {
        switch target {
        case .claude: ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest", "Notification",
                       "SubagentStart", "SubagentStop", "Stop", "StopFailure", "Interrupt", "SessionEnd"]
        case .codex: ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "SubagentStart", "SubagentStop", "Stop", "Interrupt"]
        case .copilot: ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "Stop", "SessionEnd"]
        case .gemini: ["SessionStart", "BeforeAgent", "BeforeTool", "AfterTool", "AfterAgent", "Notification", "SessionEnd"]
        case .antigravity: ["PreInvocation", "PreToolUse", "PostToolUse", "Stop"]
        case .cursor: ["sessionStart", "beforeSubmitPrompt", "preToolUse", "postToolUse", "postToolUseFailure", "subagentStart", "subagentStop", "stop", "sessionEnd"]
        case .opencode: []
        }
    }

    private static func seconds(_ event: String) -> Int {
        switch event {
        case "PermissionRequest": patience
        // Codex allows no more than three.
        case "Interrupt": 3
        default: 5
        }
    }

    static func installed(_ target: AgentHookTarget, in old: [String: Any], command: String) -> [String: Any] {
        var root = removed(target, from: old)
        func handler(_ event: String, scale: Int = 1) -> [String: Any] { ["type": "command", "command": command, "timeout": seconds(event) * scale] }
        let key = target == .antigravity ? "lilt" : "hooks"
        var hooks = root[key] as? [String: Any] ?? [:]
        for event in events(target) {
            // A command that also does something else belongs to the user. It already reports this event, unless it is for some tools only.
            if reportsAll(hooks[event], for: target) || (target == .antigravity && reportsAll(root[event], for: target)) { continue }
            let entry: [String: Any]
            switch target {
            case .claude, .codex, .gemini:
                // Gemini counts in milliseconds.
                var handlers = [handler(event, scale: target == .gemini ? 1000 : 1)]
                // The second one stays behind when Claude's turn is over, and wakes it with what the user types on the island.
                if target == .claude, event == "Stop" { handlers.append(["type": "command", "command": command + " --listen", "timeout": patience, "asyncRewake": true]) }
                entry = ["matcher": "*", "hooks": handlers]
            case .cursor:
                entry = ["command": command, "timeout": seconds(event)]
            case .antigravity:
                entry = event.hasSuffix("ToolUse") ? ["matcher": "*", "hooks": [handler(event)]] : handler(event)
            case .copilot:
                entry = ["type": "command", "bash": command, "timeoutSec": seconds(event)]
            case .opencode: continue
            }
            hooks[event] = (hooks[event] as? [Any] ?? []) + [entry]
        }
        if !hooks.isEmpty { root[key] = hooks }
        if target == .cursor || target == .copilot, root["version"] == nil { root["version"] = 1 }
        return root
    }

    static func removed(_ target: AgentHookTarget, from old: [String: Any]) -> [String: Any] {
        var root = old
        let key = target == .antigravity ? "lilt" : "hooks"
        if let hooks = root[key] as? [String: Any] {
            let rest = hooks.compactMapValues { withoutLilt($0, for: target) }
            // An empty object the user wrote stays; one that only held Lilt goes.
            root[key] = rest.isEmpty && !hooks.isEmpty ? nil : rest
            if target == .cursor || target == .copilot, rest.isEmpty, Set(root.keys) == ["version"] { root = [:] }
        }
        if target == .antigravity {
            // An earlier version wrote the events where Antigravity expects the names of hooks.
            for (event, value) in root where value is [Any] { root[event] = withoutLilt(value, for: target) }
        }
        return root
    }

    /// What is left without Lilt, where a list of hooks with nothing in it is as good as none.
    private static func withoutLilt(_ target: AgentHookTarget, in all: [String: Any]) -> [String: Any] {
        func isEmpty(_ value: Any) -> Bool { (value as? [Any])?.isEmpty == true || (value as? [String: Any])?.isEmpty == true }
        var root = removed(target, from: all)
        if let hooks = root["hooks"] as? [String: Any] { root["hooks"] = hooks.filter { !isEmpty($0.value) } }
        if root["hooks"].map(isEmpty) == true { root["hooks"] = nil }
        if target == .antigravity { root = root.filter { !isEmpty($0.value) } }
        // Lilt adds it when there is none.
        if target == .cursor || target == .copilot, root["version"] as? Int == 1 { root["version"] = nil }
        return root
    }

    /// A list of hooks, or of groups of hooks, without Lilt's. Nil when nothing else was in it.
    private static func withoutLilt(_ value: Any, for target: AgentHookTarget) -> Any? {
        guard let entries = value as? [[String: Any]] else { return value }
        let rest = entries.compactMap { entry -> [String: Any]? in
            if hookTarget(entry) == target { return nil }
            guard let inner = entry["hooks"] as? [[String: Any]] else { return entry }
            let kept = inner.filter { hookTarget($0) != target }
            if kept.isEmpty, !inner.isEmpty { return nil }
            var entry = entry
            entry["hooks"] = kept
            return entry
        }
        return rest.isEmpty && !entries.isEmpty ? nil : rest
    }

    /// A hook can run Lilt on its own or as one part of a longer command.
    private static func callsLilt(_ value: Any?, for target: AgentHookTarget) -> Bool {
        guard let entries = value as? [[String: Any]] else { return false }
        return entries.contains { isLilt($0, for: target) || callsLilt($0["hooks"], for: target) }
    }

    private static func reportsAll(_ value: Any?, for target: AgentHookTarget) -> Bool {
        guard let entries = value as? [[String: Any]] else { return false }
        return entries.contains { ["", "*", ".*"].contains($0["matcher"] as? String ?? "") && (isLilt($0, for: target) || callsLilt($0["hooks"], for: target)) }
    }

    /// What it reports counts for the agent it names, and for Claude when it names none, as `lilt hook` takes it.
    static func isLilt(_ entry: [String: Any], for target: AgentHookTarget) -> Bool {
        guard let command = entry["command"] as? String ?? entry["bash"] as? String else { return false }
        // The rest of each call, up to the next command. A single quote in a path is written as '\''.
        let calls = command.matches(of: /(?:^|[;&|\n])\s*(?:'(?:[^']|'\\'')*\/lilt'|"[^"]*\/lilt"|(?:[^\s'"]*\/)?lilt)\s+hook(?=[\s;&|<>]|$)((?:>&|&>|[^;&|\n])*)/)
        return calls.contains { call in
            let name = call.1.firstMatch(of: /\s--agent\s+['"]?([^\s'"<>]+)/)?.1 ?? "claude"
            return AgentHookTarget(argument: String(name)) == target
        }
    }

    private static func hookTarget(_ entry: [String: Any]) -> AgentHookTarget? {
        guard let command = entry["command"] as? String ?? entry["bash"] as? String else { return nil }
        return hookTarget(command)
    }

    /// Only a complete command that runs Lilt and nothing else can go. A single quote in a path is written as '\''.
    static func hookTarget(_ command: String) -> AgentHookTarget? {
        guard let match = command.wholeMatch(of: /(?:'(?:[^']|'\\'')*\/lilt'|"[^"$`\\]*\/lilt"|(?:[A-Za-z0-9_.\/+-]*\/)?lilt) hook --agent ([a-z]+)(?: --listen)?/) else { return nil }
        return AgentHookTarget.allCases.first { $0.argument == match.1 }
    }

    /// Whether a list of hooks, or one entry of it, has nothing in it but Lilt.
    static func isOnlyLilt(_ value: Any) -> Bool {
        if let list = value as? [Any] { return !list.isEmpty && list.allSatisfy(isOnlyLilt) }
        guard let entry = value as? [String: Any] else { return false }
        return hookTarget(entry) != nil || entry["hooks"].map(isOnlyLilt) == true
    }

    static func command(_ target: AgentHookTarget, cliPath: String) -> String { "\(quoted(cliPath)) hook --agent \(target.argument)" }

    private static func quoted(_ path: String) -> String {
        path.range(of: "^[A-Za-z0-9_./+-]+$", options: .regularExpression) != nil ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - Claude's status line

    /// Whether Claude tells Lilt its plan's limits. It tells them only to a status line.
    public static func readsLimits(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        guard let file = try? place(.claude, home: home), let root = try? look(at: file).data.flatMap(JSONText.value) else { return false }
        return ((root["statusLine"] as? [String: Any])?["command"] as? String).map(isStatusLine) ?? false
    }

    /// Puts Lilt in front of the status line the user has, which goes on as before, or takes Lilt out again.
    static func withStatusLine(_ reads: Bool, in old: [String: Any], cliPath: String) -> [String: Any] {
        var root = withoutStatusLine(old)
        if reads {
            var line = root["statusLine"] as? [String: Any] ?? ["type": "command"]
            line["command"] = "\(quoted(cliPath)) statusline" + ((line["command"] as? String).map { " --then \(quoted($0))" } ?? "")
            root["statusLine"] = line
        }
        return root
    }

    private static func isStatusLine(_ command: String) -> Bool {
        command.range(of: #"^\s*('.*/lilt'|([^\s'"]*/)?lilt)\s+statusline(\s|$)"#, options: .regularExpression) != nil
    }

    static func withoutStatusLine(_ old: [String: Any]) -> [String: Any] {
        var root = old
        guard var line = root["statusLine"] as? [String: Any], let command = line["command"] as? String, isStatusLine(command) else { return root }
        guard let mark = command.range(of: " statusline --then ") else {
            root["statusLine"] = nil
            return root
        }
        var own = String(command[mark.upperBound...])
        if own.hasPrefix("'"), own.hasSuffix("'"), own.count >= 2 { own = own.dropFirst().dropLast().replacingOccurrences(of: "'\\''", with: "'") }
        line["command"] = own
        root["statusLine"] = line
        return root
    }

    // MARK: - Files

    /// Settings are often links into a folder of dotfiles. The file a link leads to is the one to change, or the link would become a file.
    private static func place(_ target: AgentHookTarget, home: URL) throws -> URL {
        let file = home.appendingPathComponent(target.configPath), files = FileManager.default
        let real = URL(fileURLWithPath: AgentText.real(file.path))
        // A link can also be a folder on the way to the file. The home folder itself can have two names on macOS.
        let direct = URL(fileURLWithPath: AgentText.real(home.path)).appendingPathComponent(target.configPath)
        if real.path == direct.path, (try? files.destinationOfSymbolicLink(atPath: file.path)) == nil { return file }
        func isLink(_ path: String) -> Bool { (try? files.destinationOfSymbolicLink(atPath: path)) != nil }
        // Folders that are missing are made, but not where a link says there is one already. That disk is only not connected.
        var folder = home
        for name in target.configPath.split(separator: "/").dropLast() {
            folder.appendPathComponent(String(name))
            guard !isLink(folder.path) || files.fileExists(atPath: folder.path) else { throw InstallError.lostLink(file.path) }
        }
        guard !isLink(real.path), !isLink(file.path) || files.fileExists(atPath: real.deletingLastPathComponent().path) else { throw InstallError.lostLink(file.path) }
        return real
    }

    private static func look(at file: URL) throws -> AgentSettingsFile {
        guard FileManager.default.fileExists(atPath: file.path) else { return .missing }
        guard let data = try? Data(contentsOf: file), let mode = try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int else {
            throw InstallError.unreadable(file.path)
        }
        return .present(data, mode: mode)
    }

    private static func rewritten(_ before: AgentSettingsFile, _ file: URL, _ change: ([String: Any]) throws -> [String: Any]) throws -> AgentSettingsFile {
        let data = before.data ?? Data()
        do { return .present(try JSONText.rewritten(data, to: change(JSONText.value(of: data) ?? [:]), isOurs: isOnlyLilt), mode: before.mode) }
        catch JSONText.Problem.notJSON { throw InstallError.invalidJSON(file.path) }
        catch { throw InstallError.uncertain(file.path) }
    }

    private static func restored(_ copy: AgentSettingsCopy, over now: AgentSettingsFile) throws -> AgentSettingsFile {
        guard let old = try? copy.read() else { throw InstallError.unreadable(copy.folder.path) }
        // A file that was closed to others since then does not open again.
        if case .present(let data, _) = old, case .present(_, let mode) = now { return .present(data, mode: mode) }
        return old
    }

    private static func write(_ change: AgentSettingsChange, home: URL, at now: Date, _ meanwhile: (Moment) throws -> Void) throws {
        let files = FileManager.default, file = change.file, folder = file.deletingLastPathComponent()
        let prefix = ".\(file.lastPathComponent).lilt-"
        // First the new file, and after the two change places, the old one.
        let other = folder.appendingPathComponent(prefix + UUID().uuidString)
        var keepsOther = false
        defer { if !keepsOther { unlink(other.path) } }
        func failed() -> Error { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // Some disks can neither let two files change places nor promise to replace nothing. A last look comes close to it.
        func putInPlace() throws {
            guard errno == ENOTSUP else { throw failed() }
            guard try look(at: file) == change.before else { throw InstallError.changedMeanwhile(file.path) }
            guard rename(other.path, file.path) == 0 else { throw failed() }
        }
        do {
            guard try place(change.target, home: home) == file else { throw InstallError.changedMeanwhile(file.path) }
            if case .present(let data, let mode) = change.after {
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                try PrivateFile.create(data, at: other, mode: mode)
            }
            guard try look(at: file) == change.before else { throw InstallError.changedMeanwhile(file.path) }
            try meanwhile(.change)
            guard try place(change.target, home: home) == file else { throw InstallError.changedMeanwhile(file.path) }
            // The agent and editors write to this file too, so what the change takes away is looked at once more, and goes back
            // when someone saved the file just now.
            switch (change.before, change.after) {
            case (.missing, _):
                if renamex_np(other.path, file.path, UInt32(RENAME_EXCL)) == 0 { break }
                if errno == EEXIST { throw InstallError.changedMeanwhile(file.path) }
                try putInPlace()
            case (_, .missing):
                guard rename(file.path, other.path) == 0 else { throw errno == ENOENT ? InstallError.changedMeanwhile(file.path) : failed() }
                if (try? look(at: other)) == change.before { break }
                keepsOther = renamex_np(other.path, file.path, UInt32(RENAME_EXCL)) != 0
                // On such a disk it goes back when there is no file again.
                if keepsOther, errno == ENOTSUP, !files.fileExists(atPath: file.path) { keepsOther = rename(other.path, file.path) != 0 }
                throw InstallError.changedMeanwhile(file.path)
            default:
                if renamex_np(other.path, file.path, UInt32(RENAME_SWAP)) == 0 {
                    if (try? look(at: other)) == change.before { break }
                    // Their file goes back. When another one came out for it, that one is newer and goes back in turn.
                    // It stays beside the file if that never comes to an end.
                    var last: AgentSettingsFile? = change.after
                    keepsOther = true
                    for _ in 0..<99 {
                        try meanwhile(.back)
                        let next = try? look(at: other)
                        guard renamex_np(other.path, file.path, UInt32(RENAME_SWAP)) == 0 else {
                            // Someone took the file away. If there is a new one by now, it is the newest.
                            keepsOther = renamex_np(other.path, file.path, UInt32(RENAME_EXCL)) != 0 && errno != EEXIST
                            break
                        }
                        keepsOther = (try? look(at: other)) != last
                        if !keepsOther { break }
                        last = next
                    }
                    throw InstallError.changedMeanwhile(file.path)
                }
                if errno == ENOENT { throw InstallError.changedMeanwhile(file.path) }
                try putInPlace()
            }
        } catch let error as InstallError {
            throw error
        } catch {
            throw InstallError.writeFailed("Could not write \((file.path as NSString).abbreviatingWithTildeInPath): \(error.localizedDescription)")
        }
        PrivateFile.sweep(folder, prefix: prefix, type: .typeRegular, at: now)
    }

    // MARK: - OpenCode

    /// OpenCode 2 runs plugins instead of commands. This one talks to Lilt's socket itself and never makes OpenCode wait.
    static func openCodePlugin(home: URL) -> String {
        let path = String(decoding: (try? JSONSerialization.data(withJSONObject: [socketPath(home: home, environment: [:])], options: .withoutEscapingSlashes)) ?? Data(), as: UTF8.self)
        return """
        // Written by Lilt. Turn OpenCode off in Lilt's settings to remove it.
        import { statSync } from "node:fs";
        import { createConnection } from "node:net";

        const socket = process.env.LILT_SOCKET || \(path)[0];

        // Sends one message. With `onAnswer` the connection stays open until Lilt answers or it is closed here.
        function send(folder, payload, onAnswer) {
          const link = createConnection(socket);
          const message = { agent: "opencode", cwd: folder, pid: process.pid, payload };
          let answer = "";
          link.on("error", () => {});
          // Only a Lilt of the same user may listen and answer.
          if (statSync(socket, { throwIfNoEntry: false })?.uid !== process.getuid()) link.destroy();
          link.on("connect", () => {
            const line = JSON.stringify(message) + "\\n";
            if (onAnswer) link.write(line);
            else link.end(line);
          });
          if (onAnswer) {
            link.setEncoding("utf8");
            link.on("data", (part) => (answer += part));
            link.on("end", () => {
              try {
                onAnswer(JSON.parse(answer).answer);
              } catch {}
            });
          } else {
            link.setTimeout(2000, () => link.destroy());
          }
          return link;
        }

        const clip = (value) =>
          typeof value === "string" ? value.slice(0, 60000)
          : Array.isArray(value) ? value.map(clip)
          : value && typeof value === "object" ? Object.fromEntries(Object.entries(value).map(([key, inner]) => [key, clip(inner)]))
          : value;

        // Lilt never asks for what it was not sent whole.
        const isLong = (value) =>
          typeof value === "string" ? value.length > 60000 : value !== null && typeof value === "object" && Object.values(value).some(isLong);

        export default {
          id: "lilt",
          async setup(ctx) {
            const calls = new Map();
            const words = new Map();
            const waiting = new Map();
            const folder = ctx.location.directory;
            const tell = (event, data, more, onAnswer) =>
              send(folder, { hook_event_name: event, session_id: data.sessionID, ...more }, onAnswer);

            await ctx.tool.hook("execute.before", (event) => {
              const call = { tool_name: event.tool, tool_input: clip(event.input), tool_use_id: event.id, shortened: isLong(event.input) };
              calls.set(event.id, call);
              tell("PreToolUse", event, call);
            });

            const handlers = {
              "session.inbox.enqueued": (data) => {
                if (data.item?.type === "user") tell("UserPromptSubmit", data, { prompt: clip(data.item.payload?.text) });
              },
              "session.step.started": (data) => tell("SessionStart", data, { model: data.model?.id }),
              "session.tool.success": (data) => {
                const patch = data.metadata?.files?.map((file) => file.patch).join("\\n");
                tell("PostToolUse", data, { ...calls.get(data.id), tool_response: clip({ content: data.content, patch }) });
                calls.delete(data.id);
              },
              "session.tool.failed": (data) => {
                tell("PostToolUseFailure", data, { ...calls.get(data.id), error: data.error?.message ?? "Failed" });
                calls.delete(data.id);
              },
              "session.text.ended": (data) => words.set(data.sessionID, data.text),
              "session.execution.succeeded": (data) => {
                tell("Stop", data, { last_assistant_message: clip(words.get(data.sessionID)) });
                words.delete(data.sessionID);
              },
              "session.execution.failed": (data) => tell("StopFailure", data, { message: data.error?.message }),
              "session.execution.interrupted": (data) => tell("Interrupt", data),
              "session.deleted": (data) => tell("SessionEnd", data),
              "form.created": (data) => tell("Notification", data, { notification_type: "agent_needs_input", message: data.title ?? "Has a question for you" }),
              "permission.asked": (data) => {
                const call = calls.get(data.source?.id) ?? { tool_name: data.action, tool_input: { command: data.resources?.join(" ") } };
                const link = tell("PermissionRequest", data, { ...call, permission_suggestions: data.save ?? [] }, (answer) => {
                  const decision = { allow: "once", always: "always", deny: "reject" }[answer];
                  if (decision) ctx.permission.reply({ sessionID: data.sessionID, requestID: data.id, decision }).catch(() => {});
                });
                waiting.set(data.id, link);
              },
              // Answered in OpenCode itself, so Lilt stops asking.
              "permission.replied": (data) => {
                waiting.get(data.requestID)?.destroy();
                waiting.delete(data.requestID);
              },
            };

            const stop = new AbortController();
            void (async () => {
              for await (const event of ctx.event.subscribe({ signal: stop.signal })) {
                try {
                  if (!event.location || event.location.directory === folder) handlers[event.type]?.(event.data);
                } catch {}
              }
            })().catch(() => {});
            return () => {
              stop.abort();
              for (const link of waiting.values()) link.destroy();
            };
          },
        };

        """
    }
}
