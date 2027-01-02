import Foundation

/// The kind of local developer service listening on a port, inferred from its process name and port number.
public enum LocalServiceKind: String, Equatable, Hashable, Sendable, CaseIterable {
    case web
    case node
    case python
    case ruby
    case go
    case rust
    case swift
    case database
    case container
    case other

    public var label: String {
        switch self {
        case .web: "Web"
        case .node: "Node"
        case .python: "Python"
        case .ruby: "Ruby"
        case .go: "Go"
        case .rust: "Rust"
        case .swift: "Swift"
        case .database: "Database"
        case .container: "Container"
        case .other: "Local"
        }
    }

    public var symbol: String {
        switch self {
        case .web: "globe"
        case .node: "cube.fill"
        case .python: "chevron.left.forwardslash.chevron.right"
        case .ruby: "diamond.fill"
        case .go: "bolt.horizontal.fill"
        case .rust: "gearshape.2.fill"
        case .swift: "swift"
        case .database: "cylinder.split.1x2.fill"
        case .container: "shippingbox.fill"
        case .other: "network"
        }
    }

    public static func classify(processName: String, port: Int) -> LocalServiceKind {
        let lower = processName.lowercased()
        if lower.contains("postgres") || lower.contains("postmaster") || lower.contains("mysql")
            || lower.contains("mariadb") || lower.contains("redis") || lower.contains("valkey")
            || lower.contains("mongo") || lower.contains("clickhouse") || lower.contains("memcached")
            || [5432, 3306, 6379, 27017, 11211].contains(port) {
            return .database
        }
        if lower.contains("docker") || lower.contains("orbstack") || lower.contains("colima")
            || lower.contains("podman") || lower.contains("lima") {
            return .container
        }
        if lower == "node" || lower.hasPrefix("node ") || lower == "bun" || lower == "deno"
            || lower == "npm" || lower == "pnpm" || lower == "yarn" || lower == "tsx"
            || lower == "esbuild" || lower.contains("next-server") {
            return .node
        }
        if lower.hasPrefix("python") || lower.contains("uvicorn") || lower.contains("gunicorn")
            || lower.contains("flask") || lower.contains("jupyter") || lower.contains("streamlit") {
            return .python
        }
        if lower == "ruby" || lower.hasPrefix("ruby") || lower.contains("puma") || lower.contains("rails") {
            return .ruby
        }
        if lower == "go" || lower == "air" || lower.hasPrefix("gopls") {
            return .go
        }
        if lower.contains("cargo") || lower.contains("rustc") {
            return .rust
        }
        if lower.hasPrefix("swift") || lower.contains("vapor") {
            return .swift
        }
        if lower.contains("caddy") || lower.contains("nginx") || lower.contains("httpd")
            || lower.contains("vite") || lower.contains("hugo") || lower.contains("astro")
            || [80, 443, 3000, 4000, 4200, 4321, 5173, 8000, 8080, 8443].contains(port) {
            return .web
        }
        return .other
    }
}

/// One listening TCP server owned by the current user on this Mac.
public struct LocalPortEntry: Equatable, Hashable, Sendable, Identifiable {
    public let pid: Int32
    public let port: Int
    public let processName: String
    public let address: String
    public let serviceKind: LocalServiceKind

    public var id: String { "\(pid):\(port)" }

    public init(pid: Int32, port: Int, processName: String, address: String = "127.0.0.1", serviceKind: LocalServiceKind? = nil) {
        self.pid = pid
        self.port = port
        self.processName = processName
        self.address = address
        self.serviceKind = serviceKind ?? LocalServiceKind.classify(processName: processName, port: port)
    }

    /// True when the socket listens on loopback or all interfaces and is reachable via `localhost`.
    public var isLocalhostBind: Bool {
        let lower = address.lowercased()
        return lower == "127.0.0.1" || lower == "::1" || lower == "*" || lower == "0.0.0.0" || lower == "::" || lower == "localhost"
    }

    /// The HTTP URL to open or copy for this listening port.
    public var urlString: String {
        let host = isLocalhostBind ? "localhost" : address
        let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "http://\(formattedHost):\(port)"
    }

    public var url: URL? { URL(string: urlString) }

    /// Short human-readable host tag for row subtitles.
    public var bindLabel: String {
        isLocalhostBind ? "localhost" : address
    }

    /// Ephemeral dynamic ports are sorted below standard development server ports.
    public var isEphemeral: Bool { port >= 49152 }

    public func matches(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let needle = trimmed.hasPrefix(":") ? String(trimmed.dropFirst()) : trimmed
        guard !needle.isEmpty else { return true }
        return String(port).localizedCaseInsensitiveContains(needle)
            || processName.localizedCaseInsensitiveContains(needle)
            || serviceKind.label.localizedCaseInsensitiveContains(needle)
            || address.localizedCaseInsensitiveContains(needle)
    }
}

/// Parses `lsof -nP -iTCP -sTCP:LISTEN -F pcn` output into deduplicated, sorted `LocalPortEntry` rows.
public enum LocalPortParser {
    public static func parseLsof(_ output: String, excludingPID: Int32? = nil) -> [LocalPortEntry] {
        struct Key: Hashable {
            let pid: Int32
            let port: Int
        }

        var currentPID: Int32?
        var currentCommand = ""
        var entriesByKey: [Key: LocalPortEntry] = [:]

        for rawLine in output.split(whereSeparator: \.isNewline) {
            guard let field = rawLine.first else { continue }
            let value = String(rawLine.dropFirst())
            switch field {
            case "p":
                currentPID = Int32(value)
                currentCommand = ""
            case "c":
                currentCommand = decodeLsofEscapes(value)
            case "n":
                guard let pid = currentPID, pid > 0, pid != excludingPID else { continue }
                guard let (address, port) = parseEndpoint(value) else { continue }
                let name = currentCommand.isEmpty ? "PID \(pid)" : currentCommand
                let candidate = LocalPortEntry(pid: pid, port: port, processName: name, address: address)
                let key = Key(pid: pid, port: port)
                if let existing = entriesByKey[key] {
                    if shouldPrefer(candidate, over: existing) {
                        entriesByKey[key] = candidate
                    }
                } else {
                    entriesByKey[key] = candidate
                }
            default:
                continue
            }
        }

        return entriesByKey.values.sorted { lhs, rhs in
            if lhs.isEphemeral != rhs.isEphemeral { return !lhs.isEphemeral }
            if lhs.port != rhs.port { return lhs.port < rhs.port }
            let nameOrder = lhs.processName.localizedCaseInsensitiveCompare(rhs.processName)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return lhs.pid < rhs.pid
        }
    }

    /// Parses a listening socket name like `127.0.0.1:3000`, `[::1]:5173`, `*:8080`, or `127.0.0.1:3000 (LISTEN)`.
    public static func parseEndpoint(_ raw: String) -> (address: String, port: Int)? {
        var endpoint = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if endpoint.contains("->") { return nil }
        if let paren = endpoint.firstIndex(of: " ") {
            endpoint = String(endpoint[..<paren])
        }
        guard !endpoint.isEmpty else { return nil }

        let address: String
        let portString: Substring
        if endpoint.hasPrefix("[") {
            guard let close = endpoint.firstIndex(of: "]") else { return nil }
            address = String(endpoint[endpoint.index(after: endpoint.startIndex)..<close])
            let afterBracket = endpoint.index(after: close)
            guard afterBracket < endpoint.endIndex, endpoint[afterBracket] == ":" else { return nil }
            portString = endpoint[endpoint.index(after: afterBracket)...]
        } else {
            guard let colon = endpoint.lastIndex(of: ":") else { return nil }
            address = String(endpoint[..<colon])
            portString = endpoint[endpoint.index(after: colon)...]
        }

        guard let port = Int(portString), (1...65535).contains(port) else { return nil }
        return (address.isEmpty ? "*" : address, port)
    }

    /// Decodes `\xNN` escape sequences emitted by `lsof` for spaces and special bytes in process names.
    static func decodeLsofEscapes(_ raw: String) -> String {
        guard raw.contains("\\x") else { return raw }
        var bytes: [UInt8] = []
        let utf8 = Array(raw.utf8)
        var i = 0
        while i < utf8.count {
            if utf8[i] == 0x5C, i + 3 < utf8.count, utf8[i + 1] == 0x78,
               let hi = hexValue(utf8[i + 2]), let lo = hexValue(utf8[i + 3]) {
                bytes.append((hi << 4) | lo)
                i += 4
            } else {
                bytes.append(utf8[i])
                i += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }

    /// When a process binds both IPv4 and IPv6 on the same port, prefer the IPv4 loopback or wildcard representation.
    private static func shouldPrefer(_ candidate: LocalPortEntry, over existing: LocalPortEntry) -> Bool {
        rank(of: candidate.address) < rank(of: existing.address)
    }

    private static func rank(of address: String) -> Int {
        switch address.lowercased() {
        case "127.0.0.1", "localhost": 0
        case "*", "0.0.0.0": 1
        case "::1": 2
        case "::": 3
        default: 4
        }
    }
}

/// One concrete `Host` alias defined in `~/.ssh/config` or an included file.
public struct SSHHostEntry: Equatable, Hashable, Sendable, Identifiable {
    public let alias: String
    public let hostName: String?
    public let user: String?
    public let port: Int?
    public let proxyJump: String?
    public let identityFile: String?

    public var id: String { alias }

    public init(alias: String, hostName: String? = nil, user: String? = nil, port: Int? = nil,
                proxyJump: String? = nil, identityFile: String? = nil) {
        self.alias = alias
        self.hostName = hostName
        self.user = user
        self.port = port
        self.proxyJump = proxyJump
        self.identityFile = identityFile
    }

    /// Compact `user@host:port` subtitle, omitting the default SSH port 22.
    public var subtitle: String {
        let host = hostName?.isEmpty == false ? hostName! : nil
        let target: String? = if let host, host != alias {
            host
        } else if user != nil || (port != nil && port != 22) {
            host ?? alias
        } else {
            nil
        }

        var parts: [String] = []
        if let target {
            var line = ""
            if let user, !user.isEmpty { line += "\(user)@" }
            line += target
            if let port, port != 22 { line += ":\(port)" }
            parts.append(line)
        }
        if let proxyJump, !proxyJump.isEmpty {
            parts.append("via \(proxyJump)")
        }
        return parts.joined(separator: " · ")
    }

    public func matches(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return alias.localizedCaseInsensitiveContains(trimmed)
            || (hostName?.localizedCaseInsensitiveContains(trimmed) ?? false)
            || (user?.localizedCaseInsensitiveContains(trimmed) ?? false)
            || (proxyJump?.localizedCaseInsensitiveContains(trimmed) ?? false)
    }
}

/// Pure parser for OpenSSH client configuration files (`~/.ssh/config`).
public enum SSHConfigParser {
    private static let maxIncludeDepth = 5

    private struct HostDraft {
        var hostName: String?
        var user: String?
        var port: Int?
        /// `""` marks an explicit `ProxyJump none` so later wildcards cannot fill it.
        var proxyJump: String?
        var identityFile: String?
    }

    private struct Rule {
        var patterns: [String]
        var draft = HostDraft()
    }

    private struct ParseContext {
        var order: [String] = []
        var seenAliases: Set<String> = []
        /// Directives before the first `Host` or `Match` apply unconditionally (implicit `Host *`).
        var rules: [Rule] = [Rule(patterns: ["*"])]
        var visitedIncludes: Set<String> = []
    }

    /// Parses OpenSSH config text using OpenSSH first-match-wins precedence across global
    /// directives, wildcard blocks, negations, and concrete `Host` entries.
    /// `includeResolver` receives the raw include pattern and returns `(key, contents)` pairs for cycle-safe expansion.
    public static func parse(_ text: String, includeResolver: ((String) -> [(key: String, contents: String)])? = nil) -> [SSHHostEntry] {
        var context = ParseContext()
        parseLines(of: text, depth: 0, context: &context, includeResolver: includeResolver)
        return context.order.map { alias in
            var resolved = HostDraft()
            for rule in context.rules where matches(alias: alias, patterns: rule.patterns) {
                if resolved.hostName == nil { resolved.hostName = rule.draft.hostName }
                if resolved.user == nil { resolved.user = rule.draft.user }
                if resolved.port == nil { resolved.port = rule.draft.port }
                if resolved.proxyJump == nil { resolved.proxyJump = rule.draft.proxyJump }
                if resolved.identityFile == nil { resolved.identityFile = rule.draft.identityFile }
            }
            let proxyJump = resolved.proxyJump.flatMap { $0.isEmpty ? nil : $0 }
            return SSHHostEntry(
                alias: alias,
                hostName: resolved.hostName,
                user: resolved.user,
                port: resolved.port,
                proxyJump: proxyJump,
                identityFile: resolved.identityFile
            )
        }
    }

    /// Convenience overload when include files are already unique strings without explicit keys.
    public static func parse(_ text: String, includeContents: ((String) -> [String])?) -> [SSHHostEntry] {
        parse(text, includeResolver: includeContents.map { resolver in
            { pattern in resolver(pattern).enumerated().map { ("\(pattern)#\($0.offset)", $0.element) } }
        })
    }

    private static func parseLines(of text: String, depth: Int, context: inout ParseContext,
                                   includeResolver: ((String) -> [(key: String, contents: String)])?) {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = stripComment(String(rawLine)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            guard let (keyword, value) = splitDirective(line) else { continue }

            switch keyword.lowercased() {
            case "include":
                guard depth < maxIncludeDepth, let includeResolver else { continue }
                let outerPatterns = context.rules.last?.patterns ?? ["*"]
                for pattern in tokenize(value) {
                    for included in includeResolver(pattern) {
                        guard context.visitedIncludes.insert(included.key).inserted else { continue }
                        context.rules.append(Rule(patterns: outerPatterns))
                        parseLines(of: included.contents, depth: depth + 1, context: &context, includeResolver: includeResolver)
                    }
                }
                context.rules.append(Rule(patterns: outerPatterns))
            case "host":
                let tokens = tokenize(value)
                for token in tokens where isSafeConcreteAlias(token) {
                    if context.seenAliases.insert(token).inserted {
                        context.order.append(token)
                    }
                }
                context.rules.append(Rule(patterns: tokens))
            case "match":
                // Conditional Match blocks are skipped so their options never bleed onto concrete hosts.
                context.rules.append(Rule(patterns: []))
            case "hostname":
                apply(value: unquote(value), to: &context) { draft, val in
                    if draft.hostName == nil { draft.hostName = val }
                }
            case "user":
                apply(value: unquote(value), to: &context) { draft, val in
                    if draft.user == nil { draft.user = val }
                }
            case "port":
                if let port = Int(unquote(value)), (1...65535).contains(port) {
                    apply(value: port, to: &context) { draft, val in
                        if draft.port == nil { draft.port = val }
                    }
                }
            case "proxyjump":
                let val = unquote(value)
                let stored = val.lowercased() == "none" ? "" : val
                apply(value: stored, to: &context) { draft, jump in
                    if draft.proxyJump == nil { draft.proxyJump = jump }
                }
            case "identityfile":
                apply(value: unquote(value), to: &context) { draft, file in
                    if draft.identityFile == nil { draft.identityFile = file }
                }
            default:
                continue
            }
        }
    }

    private static func apply<T>(value: T, to context: inout ParseContext, update: (inout HostDraft, T) -> Void) {
        guard !context.rules.isEmpty else { return }
        let lastIndex = context.rules.index(before: context.rules.endIndex)
        guard !context.rules[lastIndex].patterns.isEmpty else { return }
        update(&context.rules[lastIndex].draft, value)
    }

    /// Evaluates an OpenSSH `Host` pattern list: requires at least one positive match and zero negated (`!`) matches.
    private static func matches(alias: String, patterns: [String]) -> Bool {
        var matched = false
        for pattern in patterns {
            if pattern.hasPrefix("!") {
                if globMatch(pattern: String(pattern.dropFirst()), text: alias) {
                    return false
                }
            } else if globMatch(pattern: pattern, text: alias) {
                matched = true
            }
        }
        return matched
    }

    /// Wildcard glob matcher supporting OpenSSH `*` and `?` tokens without exponential backtracking.
    private static func globMatch(pattern: String, text: String) -> Bool {
        let p = Array(pattern), t = Array(text)
        var pi = 0, ti = 0
        var starIndex: Int?
        var matchIndex = 0

        while ti < t.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == t[ti]) {
                pi += 1
                ti += 1
            } else if pi < p.count && p[pi] == "*" {
                starIndex = pi
                matchIndex = ti
                pi += 1
            } else if let star = starIndex {
                pi = star + 1
                matchIndex += 1
                ti = matchIndex
            } else {
                return false
            }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    /// Rejects wildcard patterns, negations, leading hyphens (CLI option injection), and whitespace/control chars.
    public static func isSafeConcreteAlias(_ token: String) -> Bool {
        guard !token.isEmpty, !token.hasPrefix("-"), !token.hasPrefix("!") else { return false }
        for scalar in token.unicodeScalars {
            if scalar == "*" || scalar == "?" || scalar.properties.isWhitespace || scalar.value < 0x20 || scalar.value == 0x7F {
                return false
            }
        }
        return true
    }

    private static func stripComment(_ line: String) -> String {
        var inQuotes = false
        var result = ""
        result.reserveCapacity(line.count)
        for char in line {
            if char == "\"" {
                inQuotes.toggle()
            } else if char == "#", !inQuotes {
                break
            }
            result.append(char)
        }
        return result
    }

    /// Splits `Key Value` or `Key=Value` or `Key = Value`.
    private static func splitDirective(_ line: String) -> (String, String)? {
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch.isWhitespace || ch == "=" { break }
            idx = line.index(after: idx)
        }
        guard idx > line.startIndex else { return nil }
        let keyword = String(line[..<idx])
        var rest = line[idx...].drop { $0.isWhitespace }
        if rest.first == "=" {
            rest = rest.dropFirst().drop { $0.isWhitespace }
        }
        let value = String(rest).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        return (keyword, value)
    }

    private static func tokenize(_ value: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        for char in value {
            if char == "\"" {
                inQuotes.toggle()
            } else if char.isWhitespace, !inQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(char)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private static func unquote(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2, trimmed.first == "\"", trimmed.last == "\"" {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }
}

/// The terminals Lilt can launch an SSH session into, preferring one the user already has open.
public struct TerminalApp: Equatable, Hashable, Sendable {
    public enum LaunchStyle: Equatable, Hashable, Sendable {
        /// Opens a self-deleting `.command` script in the terminal app via Launch Services (no Automation permission needed).
        case commandScript
        /// Runs the terminal binary directly inside the `.app` bundle with argv (no shell).
        case bundleBinary(executable: String, prefixArguments: [String])
    }

    public let bundleID: String
    public let name: String
    public let launchStyle: LaunchStyle

    public init(bundleID: String, name: String, launchStyle: LaunchStyle) {
        self.bundleID = bundleID
        self.name = name
        self.launchStyle = launchStyle
    }

    public static let terminal = TerminalApp(bundleID: "com.apple.Terminal", name: "Terminal", launchStyle: .commandScript)
    public static let ghostty = TerminalApp(bundleID: "com.mitchellh.ghostty", name: "Ghostty", launchStyle: .commandScript)
    public static let iterm = TerminalApp(bundleID: "com.googlecode.iterm2", name: "iTerm", launchStyle: .commandScript)
    public static let warp = TerminalApp(bundleID: "dev.warp.Warp-Stable", name: "Warp", launchStyle: .commandScript)
    public static let kitty = TerminalApp(bundleID: "net.kovidgoyal.kitty", name: "kitty",
                                          launchStyle: .bundleBinary(executable: "kitty", prefixArguments: ["--single-instance"]))
    public static let alacritty = TerminalApp(bundleID: "org.alacritty", name: "Alacritty",
                                              launchStyle: .bundleBinary(executable: "alacritty", prefixArguments: ["-e"]))
    public static let wezterm = TerminalApp(bundleID: "com.github.wez.wezterm", name: "WezTerm",
                                            launchStyle: .bundleBinary(executable: "wezterm", prefixArguments: ["start", "--"]))

    /// Ordered by preference when selecting among running or installed terminals.
    public static let known: [TerminalApp] = [
        ghostty, iterm, warp, kitty, alacritty, wezterm, terminal,
    ]

    /// Picks the user's preferred terminal if installed; else a currently running terminal; else the first installed one; else Terminal.app.
    public static func pick(preferred: String? = nil, open: Set<String>, installed: Set<String>) -> TerminalApp {
        if let preferred, installed.contains(preferred), let match = known.first(where: { $0.bundleID == preferred }) {
            return match
        }
        if let running = known.first(where: { open.contains($0.bundleID) && installed.contains($0.bundleID) }) {
            return running
        }
        return known.first(where: { installed.contains($0.bundleID) }) ?? terminal
    }

    /// POSIX single-quote escaping for safe `.command` script generation.
    public static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    /// Returns a shell-safe `ssh` command string for clipboard copy, quoting aliases containing shell metacharacters.
    public static func sshCLICommand(for alias: String) -> String {
        if isPlainShellToken(alias) {
            return "ssh \(alias)"
        }
        return "ssh -- \(shellQuote(alias))"
    }

    private static func isPlainShellToken(_ value: String) -> Bool {
        guard !value.isEmpty, !value.hasPrefix("-"), !value.hasPrefix("#") else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "." || scalar == "_" || scalar == "-" || scalar == ":" || scalar == "@" || scalar == "+"
        }
    }

    /// Generates a self-cleaning `.command` script that execs `ssh -- <alias>` without shell interpretation of `alias`.
    public static func sshCommandScript(for alias: String) -> String? {
        guard SSHConfigParser.isSafeConcreteAlias(alias) else { return nil }
        return "#!/bin/sh\nrm -f -- \"$0\"\nexec /usr/bin/ssh -- \(shellQuote(alias))\n"
    }
}

/// Which view the developer drawer is currently showing.
public enum DevToolsTab: String, Equatable, Hashable, Sendable, CaseIterable {
    case ports
    case ssh

    public var title: String {
        switch self {
        case .ports: "Ports"
        case .ssh: "SSH"
        }
    }
}
