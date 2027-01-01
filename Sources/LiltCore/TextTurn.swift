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
    /// Two spaces, as in most JSON files.
    static let indent = "  "

    /// The turns that give something for `text`, in the order above.
    public static func fitting(_ text: String, timeZone: TimeZone = .current) -> [TextTurn] {
        allCases.filter { $0.turned(text, timeZone: timeZone) != nil }
    }

    /// What `text` becomes, or nil when this turn does not fit it or would change nothing. Space around the text does not
    /// count, except for the hash, which is of the text exactly as it was copied.
    public func turned(_ text: String, timeZone: TimeZone = .current) -> String? {
        guard !text.isEmpty, text.utf8.count <= Self.longestText else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let result: String? = switch self {
        case .formatJSON: Self.isJSON(trimmed, container: true) ? Self.reindented(trimmed, indent: Self.indent) : nil
        case .minifyJSON: Self.isJSON(trimmed, container: true) ? Self.reindented(trimmed, indent: nil) : nil
        case .decodeJWT: Self.decodedJWT(trimmed)
        case .decodeBase64: Self.decodedBase64(trimmed)
        case .decodeURL: Self.decodedURL(trimmed)
        case .readTimestamp: Self.date(fromTimestamp: trimmed, timeZone: timeZone)
        case .sha256: SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        guard let result, result != trimmed else { return nil }
        return result
    }

    // MARK: JSON

    /// Whether `text` is JSON, and with `container` an object or a list, which are the ones worth laying out.
    static func isJSON(_ text: String, container: Bool) -> Bool {
        if container {
            guard let first = text.unicodeScalars.first, first == "{" || first == "[" else { return false }
        }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: container ? [] : [.fragmentsAllowed])) != nil
    }

    /// Valid JSON laid out again, each member on its own line with `indent`, or on one line without any. The order of the
    /// keys and every number and string stay as they were written, which parsing and writing it again would not keep.
    static func reindented(_ json: String, indent: String?) -> String {
        let scalars = Array(json.unicodeScalars)
        var out = String.UnicodeScalarView()
        var depth = 0
        var inString = false
        var escaped = false
        func newline() {
            guard let indent else { return }
            out.append("\n")
            for _ in 0..<max(0, depth) { out.append(contentsOf: indent.unicodeScalars) }
        }
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            defer { i += 1 }
            if inString {
                out.append(c)
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                continue
            }
            switch c {
            case "\"":
                inString = true
                out.append(c)
            case "{", "[":
                // An empty object or list stays on its line.
                let close: Unicode.Scalar = c == "{" ? "}" : "]"
                var next = i + 1
                while next < scalars.count, isJSONSpace(scalars[next]) { next += 1 }
                out.append(c)
                if next < scalars.count, scalars[next] == close {
                    out.append(close)
                    i = next
                } else {
                    depth += 1
                    newline()
                }
            case "}", "]":
                depth -= 1
                newline()
                out.append(c)
            case ",":
                out.append(c)
                newline()
            case ":":
                out.append(c)
                if indent != nil { out.append(" ") }
            case _ where isJSONSpace(c):
                break
            default:
                out.append(c)
            }
        }
        return String(out)
    }

    private static func isJSONSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" }

    // MARK: JWT, Base64, URL

    /// A JSON web token's header and payload, as one JSON object laid out for reading. Its signature is not checked, and
    /// the copy says nothing of whether the token can be trusted.
    static func decodedJWT(_ text: String) -> String? {
        guard !text.contains(where: \.isWhitespace) else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty, parts.allSatisfy({ $0.unicodeScalars.allSatisfy(isBase64URL) }),
              let header = base64URLText(parts[0]), let payload = base64URLText(parts[1]),
              let fields = (try? JSONSerialization.jsonObject(with: Data(header.utf8))) as? [String: Any], fields["alg"] is String,
              isJSON(payload, container: true), payload.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{")
        else { return nil }
        return reindented("{\"header\":\(header),\"payload\":\(payload)}", indent: indent)
    }

    /// Text that was written in Base64, also across several lines or in its URL form. Only text that reads as text
    /// comes out: most words are valid Base64 too, and they come out as bytes that are no text.
    static func decodedBase64(_ text: String) -> String? {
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
        guard text.range(of: "%[0-9A-Fa-f]{2}", options: .regularExpression) != nil, let decoded = text.removingPercentEncoding,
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
    static func isReadable(_ text: String) -> Bool {
        var hasWord = false
        for c in text.unicodeScalars {
            switch c.properties.generalCategory {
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
        guard text.count == 10 || text.count == 13, text.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }),
              let number = Int64(text)
        else { return nil }
        let milliseconds = text.count == 13 ? number : number * 1000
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
