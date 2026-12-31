import Foundation

/// What a command wrote, as words for the island and the pasteboard.
public enum LineOutput {
    /// Without what only a terminal understands: colours, titles, links, and lines that were written over.
    public static func plain(_ text: String) -> String {
        let words = text.replacing(#/\u{1B}\][^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\)?/#, with: "")
            .replacing(#/(?:\u{1B}\[|\u{9B})[0-9;?]*[ -\/]*[@-~]/#, with: "")
            .replacing("\r\n", with: "\n")
        // A progress bar goes back to the start of its line. The last of it stays.
        let lines = words.split(separator: "\n", omittingEmptySubsequences: false).map { $0.split(separator: "\r").last ?? "" }
        // Nothing that is left can tell a terminal to do something when it is pasted there.
        let marks = lines.joined(separator: "\n").unicodeScalars.filter { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control }
        return String(String.UnicodeScalarView(marks)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The last line, for the closed island, where anyone can read it. Nil for one that looks like a key or a token.
    public static func lastLine(of text: String) -> String? {
        guard let last = text.split(whereSeparator: \.isNewline).last(where: { !$0.allSatisfy(\.isWhitespace) }) else { return nil }
        let line = last.trimmingCharacters(in: .whitespaces)
        let isKey = line.count >= 20 && !line.contains { $0.isWhitespace || $0 == "/" } && line.contains(where: \.isLetter) && line.contains(where: \.isNumber)
        return isKey ? nil : LineReader.oneLine(line)
    }
}
