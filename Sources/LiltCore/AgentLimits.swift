import Foundation

/// How much of a plan's allowance is used, as the agent itself reports it.
public struct AgentLimits: Equatable, Sendable {
    public struct Window: Equatable, Sendable, Identifiable {
        /// "5h" or "Week".
        public var name: String
        /// 0...1
        public var used: Double
        public var resetsAt: Date

        public init(name: String, used: Double, resetsAt: Date) {
            self.name = name
            self.used = min(1, max(0, used))
            self.resetsAt = resetsAt
        }

        public var id: String { name }
        /// After its reset a window is empty, though no agent has said so yet.
        public func used(at date: Date) -> Double { date >= resetsAt ? 0 : used }
    }

    public var agent: AgentKind
    public var windows: [Window]
    public var readAt: Date

    public init(agent: AgentKind, windows: [Window], readAt: Date) {
        self.agent = agent
        self.windows = windows
        self.readAt = readAt
    }

    /// The window closest to its end.
    public func tightest(at date: Date) -> Window? { windows.max { $0.used(at: date) < $1.used(at: date) } }

    /// Several sessions report the same plan, some late. The same window only fills up.
    func merged(with newer: AgentLimits) -> AgentLimits {
        var result = newer
        for (index, window) in result.windows.enumerated() {
            guard let old = windows.first(where: { $0.name == window.name }) else { continue }
            if old.resetsAt > window.resetsAt.addingTimeInterval(60) || (abs(old.resetsAt.timeIntervalSince(window.resetsAt)) <= 60 && old.used > window.used) {
                result.windows[index] = old
            }
        }
        result.windows += windows.filter { old in !result.windows.contains { $0.name == old.name } }
        return result
    }

    /// `rate_limits` of Claude Code's status line.
    static func claude(_ limits: [String: Any], now: Date) -> AgentLimits? {
        make(.claude, [("5h", limits["five_hour"]), ("Week", limits["seven_day"])], percent: "used_percentage", now: now)
    }

    /// `rate_limits` of a `token_count` line in a Codex session file.
    static func codex(_ limits: [String: Any], now: Date) -> AgentLimits? {
        make(.codex, [("5h", limits["primary"]), ("Week", limits["secondary"])], percent: "used_percent", now: now)
    }

    private static func make(_ agent: AgentKind, _ raw: [(String, Any?)], percent: String, now: Date) -> AgentLimits? {
        let windows = raw.compactMap { name, value -> Window? in
            guard let value = value as? [String: Any], let used = (value[percent] as? NSNumber)?.doubleValue,
                  let resets = (value["resets_at"] as? NSNumber)?.doubleValue, used >= 0, resets > 0,
                  resets < now.timeIntervalSince1970 + 400 * 86_400 else { return nil }
            return Window(name: name, used: used / 100, resetsAt: Date(timeIntervalSince1970: resets))
        }
        return windows.isEmpty ? nil : AgentLimits(agent: agent, windows: windows, readAt: now)
    }

    /// The newest `token_count` in the end of a Codex session file: its limits, and how full its memory is.
    public static func codexTail(_ tail: Data, now: Date) -> (limits: AgentLimits?, context: Double?) {
        for line in String(decoding: tail, as: UTF8.self).split(separator: "\n").reversed() where line.contains("\"token_count\"") {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let payload = object["payload"] as? [String: Any], payload["type"] as? String == "token_count" else { continue }
            let info = payload["info"] as? [String: Any]
            let last = ((info?["last_token_usage"] as? [String: Any])?["total_tokens"] as? NSNumber)?.doubleValue
            let size = (info?["model_context_window"] as? NSNumber)?.doubleValue
            let context = last.flatMap { last in size.map { $0 > 0 ? min(1, last / $0) : 0 } }
            return ((payload["rate_limits"] as? [String: Any]).flatMap { codex($0, now: now) }, context)
        }
        return (nil, nil)
    }
}
