import Foundation

/// A JSON object from outside, read by trying the names different agents give the same thing.
struct AgentFields {
    let raw: [String: Any]

    init(_ raw: [String: Any]) { self.raw = raw }

    init?(_ data: Data) {
        guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        self.raw = raw
    }

    /// The first of these that is a text with something in it.
    func string(_ keys: String...) -> String? { string(keys) }

    func string(_ keys: [String]) -> String? {
        for key in keys {
            if let text = raw[key] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        return nil
    }

    /// The first of these that is a text, even an empty one.
    func text(_ keys: String...) -> String? { text(keys) }
    func text(_ keys: [String]) -> String? { keys.lazy.compactMap { raw[$0] as? String }.first }
    func object(_ keys: String...) -> AgentFields? { keys.lazy.compactMap { raw[$0] as? [String: Any] }.first.map(AgentFields.init) }
    func list(_ keys: String...) -> [AgentFields]? { keys.lazy.compactMap { raw[$0] as? [[String: Any]] }.first.map { $0.map(AgentFields.init) } }
    func number(_ keys: String...) -> Double? { keys.lazy.compactMap { (raw[$0] as? NSNumber)?.doubleValue }.first }
    func flag(_ keys: String...) -> Bool { keys.contains { raw[$0] as? Bool == true } }
    func strings(_ key: String) -> [String] { raw[key] as? [String] ?? [] }

    /// An id that some agents write as a text and others as a number.
    func id(_ keys: String...) -> String? {
        keys.lazy.compactMap { key in (raw[key] as? String) ?? (raw[key] as? NSNumber)?.stringValue }.first { !$0.isEmpty }
    }
}
