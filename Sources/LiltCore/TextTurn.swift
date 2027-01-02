import CryptoKit
import Foundation

/// What Lilt can make of a copied text, offered beside its card on the clipboard page (#255). A turn reads the whole text
/// and gives back another one to copy, or nothing when the text is not what the turn reads. It all happens on the Mac.
public enum TextTurn: String, CaseIterable, Sendable {
    case formatJSON, minifyJSON, decodeJWT, decodeBase64, decodeURL, readTimestamp, sha256

    public var title: String {
        switch self {
        case .formatJSON: "Format JSON"
        case .minifyJSON: "Minify JSON"
        case .decodeJWT: "Decode JWT"
        case .decodeBase64: "Decode Base64"
        case .decodeURL: "Decode URL Encoding"
        case .readTimestamp: "Timestamp as Date"
        case .sha256: "Copy SHA-256"
        }
    }

    /// A text longer than this in UTF-8 is not turned. The clipboard keeps no clip of more than 200,000 characters.
    public static let longestText = 800_000
    /// JSON nested deep grows with each level it is laid out at. Past this many bytes it is not laid out.
    public static let longestResult = 2_000_000
    /// Two spaces, as in most JSON files.
    static let indent = "  "

    /// The turns that give something for `text`, in the order above. The menu asks this for every clip it shows, so it
    /// measures and does not write: JSON is offered to lay out when it is on one line, holds something and fits in
    /// `longestResult` laid out, and to put on one line when it has space to lose. The hash fits every text.
    public static func fitting(_ text: String, timeZone: TimeZone = .current) -> [TextTurn] {
        guard let trimmed = usable(text) else { return [] }
        var turns: [TextTurn] = []
        if let shape = jsonShape(trimmed) {
            var size = ByteCount()
            if !shape.hasLineBreak, !shape.isEmpty, layOut(Array(trimmed.utf8), indent: Array(indent.utf8), into: &size) {
                turns.append(.formatJSON)
            }
            if shape.hasSpace { turns.append(.minifyJSON) }
        }
        turns += [TextTurn.decodeJWT, .decodeBase64, .decodeURL, .readTimestamp].filter { $0.turned(text, timeZone: timeZone) != nil }
        return turns + [.sha256]
    }

    /// What `text` becomes, or nil when this turn does not fit it or would change nothing. Space around the text does not
    /// count, except for the hash, which is of the text exactly as it was copied.
    public func turned(_ text: String, timeZone: TimeZone = .current) -> String? {
        guard let trimmed = Self.usable(text) else { return nil }
        let result: String? = switch self {
        case .formatJSON: Self.jsonShape(trimmed) != nil ? Self.reindented(trimmed, indent: Self.indent) : nil
        case .minifyJSON: Self.jsonShape(trimmed) != nil ? Self.reindented(trimmed, indent: nil) : nil
        case .decodeJWT: Self.decodedJWT(trimmed)
        case .decodeBase64: Self.decodedBase64(trimmed)
        case .decodeURL: Self.decodedURL(trimmed)
        case .readTimestamp: Self.date(fromTimestamp: trimmed, timeZone: timeZone)
        case .sha256: SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        guard let result, result != trimmed else { return nil }
        return result
    }

    /// The text without the space around it, or nil when nothing is left or it is too long to turn.
    private static func usable(_ text: String) -> String? {
        guard !text.isEmpty, text.utf8.count <= longestText else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: JSON

    /// What JSON has outside its strings.
    struct JSONShape: Equatable {
        var hasSpace = false
        var hasLineBreak = false
        /// `{}` or `[]` with nothing in it, which looks the same laid out.
        var isEmpty = false
    }

    private static let quote = UInt8(ascii: "\""), backslash = UInt8(ascii: "\\"), comma = UInt8(ascii: ",")

    /// The shape of `text` when it is JSON with an object or a list outside, which are the ones worth laying out, or nil.
    /// A comma right before a closing bracket is no JSON, though some parsers take it, and the copy would keep it.
    static func jsonShape(_ text: String) -> JSONShape? {
        guard let first = text.utf8.first, first == UInt8(ascii: "{") || first == UInt8(ascii: "[") else { return nil }
        var shape = JSONShape()
        var inString = false, escaped = false
        var last: UInt8 = 0
        var signs = 0
        for c in text.utf8 {
            if !isJSONSpace(c) || inString { signs += 1 }
            if inString {
                if escaped { escaped = false } else if c == backslash { escaped = true } else if c == quote { inString = false }
                continue
            }
            switch c {
            case quote: inString = true
            case UInt8(ascii: " "), UInt8(ascii: "\t"): shape.hasSpace = true; continue
            case UInt8(ascii: "\n"), UInt8(ascii: "\r"): shape.hasSpace = true; shape.hasLineBreak = true; continue
            case UInt8(ascii: "]"), UInt8(ascii: "}"): if last == comma { return nil }
            default: break
            }
            last = c
        }
        guard (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil else { return nil }
        shape.isEmpty = signs == 2
        return shape
    }

    /// Valid JSON laid out again, each member on its own line with `indent`, or on one line without any. The order of the
    /// keys and every number and string stay as they were written, which parsing and writing it again would not keep.
    /// Nil when the result would be longer than `longestResult`.
    static func reindented(_ json: String, indent: String?) -> String? {
        var out = ByteBuffer()
        out.bytes.reserveCapacity(min(json.utf8.count * 2, longestResult))
        guard layOut(Array(json.utf8), indent: indent.map { Array($0.utf8) }, into: &out) else { return nil }
        return String(decoding: out.bytes, as: UTF8.self)
    }

    /// Where a layout goes: bytes, or only their count, so the menu can measure one without making it.
    protocol ByteSink {
        var count: Int { get }
        mutating func append(_ byte: UInt8)
        mutating func append(bytes: [UInt8])
    }

    struct ByteBuffer: ByteSink {
        var bytes: [UInt8] = []
        var count: Int { bytes.count }
        mutating func append(_ byte: UInt8) { bytes.append(byte) }
        mutating func append(bytes more: [UInt8]) { bytes.append(contentsOf: more) }
    }

    struct ByteCount: ByteSink {
        var count = 0
        mutating func append(_ byte: UInt8) { count += 1 }
        mutating func append(bytes more: [UInt8]) { count += more.count }
    }

    /// Lays `json` out into `out`, and returns false as soon as it is longer than `longestResult`.
    static func layOut<Sink: ByteSink>(_ bytes: [UInt8], indent: [UInt8]?, into out: inout Sink) -> Bool {
        var depth = 0
        var inString = false, escaped = false
        func newline(_ out: inout Sink) {
            guard let indent else { return }
            out.append(UInt8(ascii: "\n"))
            for _ in 0..<max(0, depth) { out.append(bytes: indent) }
        }
        var i = 0
        while i < bytes.count {
            let c = bytes[i]
            i += 1
            if inString {
                out.append(c)
                if escaped { escaped = false } else if c == backslash { escaped = true } else if c == quote { inString = false }
                continue
            }
            switch c {
            case quote:
                inString = true
                out.append(c)
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                // An empty object or list stays on its line.
                let close = c == UInt8(ascii: "{") ? UInt8(ascii: "}") : UInt8(ascii: "]")
                var next = i
                while next < bytes.count, isJSONSpace(bytes[next]) { next += 1 }
                out.append(c)
                if next < bytes.count, bytes[next] == close {
                    out.append(close)
                    i = next + 1
                } else {
                    depth += 1
                    newline(&out)
                }
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                newline(&out)
                out.append(c)
            case comma:
                out.append(c)
                newline(&out)
            case UInt8(ascii: ":"):
                out.append(c)
                if indent != nil { out.append(UInt8(ascii: " ")) }
            case _ where isJSONSpace(c):
                break
            default:
                out.append(c)
            }
            if out.count > longestResult { return false }
        }
        return true
    }

    private static func isJSONSpace(_ c: UInt8) -> Bool {
        c == UInt8(ascii: " ") || c == UInt8(ascii: "\t") || c == UInt8(ascii: "\n") || c == UInt8(ascii: "\r")
    }

    private static func isJSONSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" }

    // MARK: JWT, Base64, URL

    /// A JSON web token's header and payload, as one JSON object laid out for reading. Its signature is not checked, and
    /// the copy says nothing of whether the token can be trusted.
    static func decodedJWT(_ text: String) -> String? {
        let parts = text.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty, parts.allSatisfy({ $0.unicodeScalars.allSatisfy(isBase64URL) }),
              let header = base64URLText(parts[0])?.trimmingCharacters(in: .whitespacesAndNewlines),
              let payload = base64URLText(parts[1])?.trimmingCharacters(in: .whitespacesAndNewlines),
              jsonShape(header) != nil, jsonShape(payload) != nil, header.hasPrefix("{"), payload.hasPrefix("{"),
              let fields = (try? JSONSerialization.jsonObject(with: Data(header.utf8))) as? [String: Any], fields["alg"] is String
        else { return nil }
        return reindented("{\"header\":\(header),\"payload\":\(payload)}", indent: indent)
    }

    /// Text that was written in Base64, also across several lines or in its URL form. Only text that reads as text
    /// comes out: most words are valid Base64 too, and they come out as bytes that are no text.
    static func decodedBase64(_ text: String) -> String? {
        // The first full stop or comma settles it for most clips.
        guard text.unicodeScalars.allSatisfy({ isBase64URL($0) || isJSONSpace($0) || $0 == "+" || $0 == "/" || $0 == "=" }) else { return nil }
        let compact = String(String.UnicodeScalarView(text.unicodeScalars.filter { !isJSONSpace($0) }))
        let body = compact.hasSuffix("==") ? compact.dropLast(2) : compact.hasSuffix("=") ? compact.dropLast() : Substring(compact)
        guard compact.count >= 8, body.count % 4 != 1, body.unicodeScalars.allSatisfy({ isBase64URL($0) || $0 == "+" || $0 == "/" }),
              !body.allSatisfy(\.isNumber),
              // A short word of letters alone is a word: "Question" would read as four signs of Chinese and Latin.
              compact.count >= 16 || compact.unicodeScalars.contains(where: { ("0"..."9").contains($0) || "+/=-_".unicodeScalars.contains($0) }),
              let decoded = base64URLText(body), decoded.unicodeScalars.count >= 4, isReadable(decoded)
        else { return nil }
        return decoded
    }

    static func decodedURL(_ text: String) -> String? {
        guard text.utf8.contains(UInt8(ascii: "%")),
              text.range(of: "%[0-9A-Fa-f]{2}", options: .regularExpression) != nil, let decoded = text.removingPercentEncoding,
              isReadable(decoded)
        else { return nil }
        return decoded
    }

    private static func isBase64URL(_ c: Unicode.Scalar) -> Bool {
        ("A"..."Z").contains(c) || ("a"..."z").contains(c) || ("0"..."9").contains(c) || c == "-" || c == "_"
    }

    /// UTF-8 text from Base64 in either of its alphabets, with or without its padding.
    private static func base64URLText(_ part: Substring) -> String? {
        var standard = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while standard.count % 4 != 0 { standard += "=" }
        guard let data = Data(base64Encoded: standard) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// No control characters but line breaks and tabs, nothing that no font draws, and at least one letter or digit.
    /// The two joiners are part of the spelling of Persian and Hindi words, and of emoji such as a family.
    static func isReadable(_ text: String) -> Bool {
        var hasWord = false
        for c in text.unicodeScalars {
            switch c.properties.generalCategory {
            case .format where c == "\u{200C}" || c == "\u{200D}": break
            case .control where !["\n", "\r", "\t"].contains(c), .format, .unassigned, .privateUse, .surrogate: return false
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .otherLetter, .decimalNumber: hasWord = true
            default: break
            }
        }
        return hasWord
    }

    // MARK: Time

    /// Seconds, or milliseconds, since 1970 as a date in `timeZone`, written as ISO 8601 says. Only times from
    /// September 2001 to the end of 2099 count, so that most other long numbers are not taken for one.
    static func date(fromTimestamp text: String, timeZone: TimeZone) -> String? {
        let digits = text.utf8.count
        guard digits == 10 || digits == 13, text.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }),
              let number = Int64(text)
        else { return nil }
        let milliseconds = digits == 13 ? number : number * 1000
        guard (1_000_000_000_000...4_102_444_799_999).contains(milliseconds) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = milliseconds % 1000 == 0 ? [.withInternetDateTime] : [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: Double(milliseconds) / 1000))
    }
}

extension ClipboardItemKind {
    /// Whether a clip of this kind is text that a `TextTurn` can read. A colour, a picture and a file are not.
    public var takesTurns: Bool {
        switch self {
        case .text, .code, .link: true
        case .color, .image, .file: false
        }
    }
}
