import Foundation

/// A line from Lilt to a Liltlet.
public enum LiltletEvent: Equatable, Sendable {
    /// Its page is on screen.
    case open
    /// One of its buttons or rows was pressed.
    case press(String)
    /// A line was typed into one of its fields, and sent with Return.
    case submit(String, text: String)
    /// Its page is closed. Three seconds later it is told to stop, unless the card says that it is live.
    case close

    /// What Lilt sends, with the line's end.
    public var line: Data {
        var fields: [String: String]
        switch self {
        case .open: fields = ["event": "open"]
        case .press(let id): fields = ["event": "press", "id": id]
        case .submit(let id, let text): fields = ["event": "submit", "id": id, "text": text]
        case .close: fields = ["event": "close"]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return ((try? encoder.encode(fields)) ?? Data("{}".utf8)) + Data("\n".utf8)
    }

    /// Nil for an event this version does not know, which a Liltlet passes over.
    public init?(_ data: Data) {
        guard let fields = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        switch (fields["event"], fields["id"]) {
        case ("open", _): self = .open
        case ("press", let id?): self = .press(id)
        case ("submit", let id?): self = .submit(id, text: fields["text"] ?? "")
        case ("close", _): self = .close
        default: return nil
        }
    }
}
