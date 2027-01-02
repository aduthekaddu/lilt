import Foundation

/// `lilt://` addresses, for Raycast, a Stream Deck, a Shortcut or a link in a note (#245). Each does what the `lilt`
/// command of the same words does: `lilt://timer/5m/Tea` is `lilt timer 5m Tea`, with each word after the first as one
/// part of the path.
///
/// Any app, and any web page that the user lets open it, can open such an address, so only the commands that are harmless
/// from anywhere are there: opening, closing and pinning the island, starting and cancelling timers, Stay Awake, the
/// clipboard page and Settings. Live activities, questions, commands to run and the state of the Mac are not.
public enum CommandURL {
    public static let scheme = "lilt"
    /// The commands an address can name, as the `lilt` command spells them.
    public static let commands: Set<String> = ["open", "expand", "close", "collapse", "toggle", "pin", "timer", "awake", "clipboard", "settings"]
    /// Longer addresses are not read.
    public static let longest = 1024

    private static let usage = "lilt:// addresses: open, close, toggle, pin[/on|/off], timer/<duration>[/<label>], timer/cancel/<id>, "
        + "awake[/<duration>|/indefinite|/off], clipboard, settings"

    /// What the island is told for `url`, in the words that the `lilt` command sends it, or why it is not.
    public static func command(for url: URL, now: Date = Date()) throws(LiltCommand.Refusal) -> String {
        guard url.absoluteString.utf8.count <= longest, url.scheme?.lowercased() == scheme,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { throw refusal("not a lilt:// address") }
        guard parts.user == nil, parts.password == nil, parts.port == nil, parts.query == nil, parts.fragment == nil else {
            throw refusal("a lilt:// address has a command and words after it, and nothing else")
        }
        let command = (parts.host ?? "").lowercased()
        guard commands.contains(command) else {
            throw refusal(command.isEmpty ? usage : "lilt:// does not take '\(printable(command))'; \(usage)")
        }
        // Each part is decoded by itself, so a label can hold a slash.
        var words: [String] = []
        for part in parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true) {
            guard let word = String(part).removingPercentEncoding, !word.isEmpty, word.unicodeScalars.allSatisfy(isShown) else {
                throw refusal("a word of the address cannot be read")
            }
            words.append(word)
        }
        // The first word is a duration or a word the command knows (cancel, list, on, off, indefinite), in any case, as
        // the command itself is. What comes after it, a timer's id or name, keeps its letters.
        if !words.isEmpty { words[0] = words[0].lowercased() }
        if command == "timer", words.first == "list" {
            throw refusal("an address cannot show the list of timers; lilt timer list does")
        }
        if command == "timer", words.count > 1, words.first != "cancel" {
            let label = words.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespaces.union(joiners))
            let longest = TimerLedger.maximumNameLength
            guard label.count <= longest else { throw refusal("a timer's name has \(longest) letters at most") }
            words = [words[0]] + (label.isEmpty ? [] : [label])
        }
        let delivery = try LiltCommand.delivery(for: [command] + words, options: [:], now: now, usage: usage)
        guard delivery.name == LiltCommand.notificationName, let object = delivery.object else { throw refusal(usage) }
        return object
    }

    /// What joins two signs to one, as a woman and a laptop to a woman at her laptop, or keeps them apart. Persian and
    /// Hindi words are spelled with them.
    private static let joiners = CharacterSet(charactersIn: "\u{200C}\u{200D}")

    /// No control characters, and no format characters but the joiners, as they could hide what a name says.
    private static func isShown(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .format where joiners.contains(c): true
        case .control, .format, .unassigned, .privateUse, .surrogate, .lineSeparator, .paragraphSeparator: false
        default: true
        }
    }

    private static func printable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter(isShown).prefix(40)))
    }

    private static func refusal(_ message: String) -> LiltCommand.Refusal {
        LiltCommand.Refusal(message: message, status: LiltCommand.usageStatus)
    }
}
