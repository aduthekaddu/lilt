import Foundation
import Testing
@testable import LiltCore

/// What a copied text can become on the clipboard page (#255).
@Suite("Text turns")
struct TextTurnTests {
    private let kolkata = TimeZone(identifier: "Asia/Kolkata")!
    private let utc = TimeZone(identifier: "UTC")!

    // MARK: JSON

    /// The keys keep their order and every string its words, commas and colons inside it included.
    @Test func minifiedJSONIsLaidOutAsItWasWritten() {
        let json = #"{"b":1,"a":[1,2.50,{}],"s":"x, y: {z}","q":"say \"hi\" \\","e":[]}"#
        #expect(TextTurn.formatJSON.turned(json) == """
        {
          "b": 1,
          "a": [
            1,
            2.50,
            {}
          ],
          "s": "x, y: {z}",
          "q": "say \\"hi\\" \\\\",
          "e": []
        }
        """)
        #expect(TextTurn.fitting(json) == [.formatJSON, .sha256])
    }

    @Test func laidOutJSONGoesBackOnOneLine() {
        let json = "{\r\n    \"name\": \"Lilt\",\n\t\"tags\": [ \"notch\" , \"island\" ]\n}\n"
        #expect(TextTurn.minifyJSON.turned(json) == #"{"name":"Lilt","tags":["notch","island"]}"#)
        #expect(TextTurn.formatJSON.turned(json) == "{\n  \"name\": \"Lilt\",\n  \"tags\": [\n    \"notch\",\n    \"island\"\n  ]\n}")
    }

    /// What is laid out already, or on one line already, is not offered again. The menu looks at the shape and does not
    /// lay the text out to find out: JSON on one line is offered to lay out, and JSON with space to lose to minify.
    @Test func aTurnThatChangesNothingIsNotOffered() {
        #expect(TextTurn.formatJSON.turned("{\n  \"a\": 1\n}") == nil)
        #expect(TextTurn.minifyJSON.turned(#"{"a":1}"#) == nil)
        #expect(TextTurn.fitting(#"{"a":1}"#) == [.formatJSON, .sha256])
        #expect(TextTurn.fitting("{\n  \"a\": 1\n}") == [.minifyJSON, .sha256])
        #expect(TextTurn.fitting(#"{"a": 1}"#) == [.formatJSON, .minifyJSON, .sha256])
        // Space inside a string is no space to lose.
        #expect(TextTurn.fitting(#"{"a":"b c"}"#) == [.formatJSON, .sha256])
        // An empty object or list looks the same laid out.
        #expect(TextTurn.fitting("{}") == [.sha256])
        #expect(TextTurn.fitting("[ ]") == [.minifyJSON, .sha256])
        #expect(TextTurn.fitting("[[]]") == [.formatJSON, .sha256])
        #expect(TextTurn.formatJSON.turned("{}") == nil)
    }

    /// Some parsers take a comma before a closing bracket. The copy would keep it, and it would be no JSON.
    @Test func codeInBracesAndLoneValuesAreNotJSON() {
        for text in ["{ foo(); }", "[1, 2,]", "{\"a\":1,}", "[1,\n]", "{\"a\":[1,] }", "{'a': 1}", "42", "\"just a string\"", "true",
                     "[1] and [2]"] {
            #expect(TextTurn.formatJSON.turned(text) == nil, "\(text)")
            #expect(TextTurn.minifyJSON.turned(text) == nil, "\(text)")
        }
    }

    /// JSON nested deep grows with each level it is laid out at. It is laid out only up to a size, and quickly.
    @Test(.timeLimit(.minutes(1))) func deepJSONIsLaidOutOnlyUpToASize() {
        let zeros = Array(repeating: "0", count: 5_000).joined(separator: ",")
        let nested = String(repeating: "[", count: 50) + zeros + String(repeating: "]", count: 50)
        #expect(TextTurn.fitting(nested) == [.formatJSON, .sha256])
        let laidOut = TextTurn.formatJSON.turned(nested)
        #expect(laidOut.map { $0.utf8.count <= TextTurn.longestResult } ?? true)
        #expect(laidOut?.hasPrefix("[\n  [\n    [") == true)

        // Four hundred levels laid out would be far past the size.
        let deeper = String(repeating: "[", count: 400) + Array(repeating: "0", count: 20_000).joined(separator: ",") + String(repeating: "]", count: 400)
        #expect(TextTurn.formatJSON.turned(deeper) == nil)
        #expect(TextTurn.minifyJSON.turned(deeper) == nil)
        // So the menu does not offer it: a press would copy nothing.
        #expect(TextTurn.fitting(deeper) == [.sha256])
    }

    // MARK: JWT

    private let token = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"

    @Test func aTokenIsReadAsItsHeaderAndPayload() {
        #expect(TextTurn.decodeJWT.turned("  \(token)\n") == """
        {
          "header": {
            "alg": "HS256",
            "typ": "JWT"
          },
          "payload": {
            "sub": "1234567890",
            "name": "John Doe",
            "iat": 1516239022
          }
        }
        """)
        #expect(TextTurn.fitting(token) == [.decodeJWT, .sha256])
    }

    /// An unsigned token has nothing after its last dot.
    @Test func aTokenWithoutASignatureIsReadToo() {
        let unsigned = "eyJhbGciOiJub25lIn0.eyJzdWIiOiJsaWx0In0."
        #expect(TextTurn.decodeJWT.turned(unsigned) == "{\n  \"header\": {\n    \"alg\": \"none\"\n  },\n  \"payload\": {\n    \"sub\": \"lilt\"\n  }\n}")
    }

    /// JSON may have space around it, in a token too.
    @Test func aTokenWithSpaceAroundItsJSONIsRead() {
        // {"alg":"HS256"} and, with a space and a line break around it, {"sub":"x"}
        let spaced = "eyJhbGciOiJIUzI1NiJ9.IHsic3ViIjoieCJ9Cg.c2ln"
        #expect(TextTurn.decodeJWT.turned(spaced) == "{\n  \"header\": {\n    \"alg\": \"HS256\"\n  },\n  \"payload\": {\n    \"sub\": \"x\"\n  }\n}")
    }

    @Test func threeWordsWithDotsAreNoToken() {
        let parts = token.split(separator: ".").map(String.init)
        for text in ["www.example.com", "v1.2.3", parts[0] + "." + parts[1],
                     "eyJ0eXAiOiJKV1QifQ." + parts[1] + "." + parts[2], // a header without "alg"
                     parts[0] + ".bm90IGpzb24." + parts[2], // a payload that is no JSON
                     parts[0] + "." + parts[1] + ".sig nature"] {
            #expect(TextTurn.decodeJWT.turned(text) == nil, "\(text)")
        }
    }

    // MARK: Base64 and URLs

    @Test func base64ThatHoldsTextIsRead() {
        #expect(TextTurn.decodeBase64.turned("aGVsbG8gd29ybGQ=") == "hello world")
        #expect(TextTurn.decodeBase64.turned("SGVsbG8s\nIExpbHQh") == "Hello, Lilt!")
        #expect(TextTurn.decodeBase64.turned("aGVsbG8-d29ybGQ_") == "hello>world?")
        #expect(TextTurn.decodeBase64.turned("QmFzZTY0IHRleHQ") == "Base64 text")
        #expect(TextTurn.fitting("aGVsbG8gd29ybGQ=") == [.decodeBase64, .sha256])
    }

    /// Most words are Base64 too. They come out as bytes that are no text, or they are too short to be worth it.
    @Test func wordsAndBytesAreNotRead() {
        for text in ["password", "Question", "Lighthouse", "Wednesday", "deadbeefcafe", "ConfigurationManager", "TGlsdA",
                     "1234567890123", "AAECAwQFBgc=", "hello world"] {
            #expect(TextTurn.decodeBase64.turned(text) == nil, "\(text)")
        }
    }

    @Test func urlEncodingIsRead() {
        #expect(TextTurn.decodeURL.turned("https%3A%2F%2Fexample.com%2F%3Fq%3Da%20b") == "https://example.com/?q=a b")
        #expect(TextTurn.decodeURL.turned("caf%C3%A9") == "café")
        // A Persian word is spelled with a sign that keeps two letters apart, which draws nothing itself.
        #expect(TextTurn.decodeURL.turned("https://fa.wikipedia.org/wiki/%D9%85%DB%8C%E2%80%8C%D8%AE%D9%88%D8%A7%D9%87%D9%85") == "https://fa.wikipedia.org/wiki/\u{645}\u{6CC}\u{200C}\u{62E}\u{648}\u{627}\u{647}\u{645}")
        for text in ["100% sure", "50%", "a%00b", "a%E2%80%AEb", "plain"] {
            #expect(TextTurn.decodeURL.turned(text) == nil, "\(text)")
        }
    }

    // MARK: Times and hashes

    @Test func aTimestampIsADateInTheMacsTimeZone() {
        #expect(TextTurn.readTimestamp.turned("1735689600", timeZone: utc) == "2025-01-01T00:00:00Z")
        #expect(TextTurn.readTimestamp.turned("1735689600", timeZone: kolkata) == "2025-01-01T05:30:00+05:30")
        #expect(TextTurn.readTimestamp.turned(" 1735689600123 ", timeZone: utc) == "2025-01-01T00:00:00.123Z")
        #expect(TextTurn.readTimestamp.turned("1735689600000", timeZone: utc) == "2025-01-01T00:00:00Z")
        #expect(TextTurn.fitting("1735689600", timeZone: utc) == [.readTimestamp, .sha256])
    }

    /// A phone number or an order number of the same length is seldom inside 2001 to 2099.
    @Test func otherLongNumbersAreNoTimestamps() {
        for text in ["9876543210", "0000000000", "123456789", "12345678901", "4102444800", "+1735689600", "1735689600.5"] {
            #expect(TextTurn.readTimestamp.turned(text, timeZone: utc) == nil, "\(text)")
        }
    }

    /// The hash is of the text exactly as it was copied, its line break included.
    @Test func theHashIsOfTheTextAsCopied() {
        #expect(TextTurn.sha256.turned("hello") == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        #expect(TextTurn.sha256.turned("hello\n") == "5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03")
        #expect(TextTurn.fitting("hello") == [.sha256])
    }

    @Test func nothingIsOfferedForNothingOrTooMuch() {
        #expect(TextTurn.fitting("").isEmpty)
        #expect(TextTurn.fitting(" \n\t").isEmpty)
        #expect(TextTurn.fitting(String(repeating: "a", count: TextTurn.longestText + 1)).isEmpty)
    }

    @Test func onlyTextClipsTakeTurns() {
        #expect(ClipboardItemKind.text.takesTurns && ClipboardItemKind.code(languageHint: "json").takesTurns
                && ClipboardItemKind.link(host: "example.com").takesTurns)
        #expect(!ClipboardItemKind.image(pixelWidth: 1, pixelHeight: 1).takesTurns
                && !ClipboardItemKind.file(name: "a", isDirectory: false).takesTurns)
    }
}
