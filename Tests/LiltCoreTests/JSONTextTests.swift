import Foundation
import Testing
@testable import LiltCore

/// A settings file is someone else's text. Only what has to change in it may change.
@Suite("A JSON text that changes in one place")
struct JSONTextTests {
    private func rewritten(_ text: String, _ change: (inout [String: Any]) -> Void) throws -> String {
        var root = JSONText.value(of: Data(text.utf8)) ?? [:]
        change(&root)
        return String(decoding: try JSONText.rewritten(Data(text.utf8), to: root), as: UTF8.self)
    }

    private let own = """
        {
            "zebra": 1.50,
            "model": "caf\\u00e9 \\/ x",

            "list": [ 1,2 ,3 ],
            "nested": { "b": [
                {"x": 1},
                {"y": 2}
            ] }
        }

        """

    @Test func aNewKeyComesLastAndNothingElseMoves() throws {
        let new = try rewritten(own) { $0["hooks"] = ["Stop": [["command": "a/b"]], "Begin": [["command": "c", "timeout": 5]]] }
        #expect(new == own.replacingOccurrences(of: """
                {"y": 2}
            ] }
        """, with: """
                {"y": 2}
            ] },
            "hooks": {
                "Begin": [{"command": "c", "timeout": 5}],
                "Stop": [{"command": "a/b"}]
            }
        """))
    }

    @Test func aKeyThatGoesTakesOnlyItsComma() throws {
        #expect(try rewritten(own) { $0["zebra"] = nil } == own.replacingOccurrences(of: "\"zebra\": 1.50,\n    ", with: ""))
        #expect(try rewritten(own) { $0["list"] = nil } == own.replacingOccurrences(of: ",\n\n    \"list\": [ 1,2 ,3 ]", with: "") .replacingOccurrences(of: "x\"\n", with: "x\",\n"))
        #expect(try rewritten(own) { $0["nested"] = nil }.hasSuffix("[ 1,2 ,3 ]\n}\n"))
        #expect(try rewritten("{ \"a\": 1 }\n") { $0["a"] = nil } == "{}\n")
    }

    @Test func aChangeDeepInsideLeavesItsNeighbours() throws {
        let new = try rewritten(own) { root in
            root["nested"] = ["b": [["x": 1], ["y": 3], ["z": 4]]]
        }
        #expect(new == own.replacingOccurrences(of: "{\"y\": 2}", with: "{\"y\": 3},\n        {\"z\": 4}"))
    }

    @Test func aFileOnOneLineStaysOnOneLine() throws {
        #expect(try rewritten(#"{"a":[1,2],"b":{}}"#) { $0["b"] = ["c": [["d": true]]] } == #"{"a":[1,2],"b":{"c": [{"d": true}]}}"#)
        #expect(try rewritten(#"{"a":[1,2]}"#) { $0["c"] = "x" } == #"{"a":[1,2],"c": "x"}"#)
    }

    @Test func theFilesOwnLineEndsAndTabsAreUsed() throws {
        #expect(try rewritten("{\r\n\t\"a\": {}\r\n}\r\n") { $0["a"] = ["b": 1]; $0["c"] = ["d": [2]] }
                == "{\r\n\t\"a\": {\r\n\t\t\"b\": 1\r\n\t},\r\n\t\"c\": {\r\n\t\t\"d\": [2]\r\n\t}\r\n}\r\n")
    }

    @Test(arguments: ["", " \n", "{}", "{ }\n"]) func anEmptyFileGetsAReadableOne(text: String) throws {
        #expect(try rewritten(text) { $0["hooks"] = ["Stop": [["command": "a"]]]; $0["version"] = 1 } == """
            {
              "hooks": {
                "Stop": [{"command": "a"}]
              },
              "version": 1
            }

            """)
    }

    @Test func aFileItCannotBeSureAboutIsRefused() {
        #expect(throws: JSONText.Problem.notCertain) { try JSONText.rewritten(Data(#"{"a": 1, "a": 2}"#.utf8), to: ["b": 1]) }
        for text in ["{ // words\n}", "[1]", "{\"a\": 1", "nothing"] {
            #expect(throws: JSONText.Problem.notJSON) { try JSONText.rewritten(Data(text.utf8), to: ["b": 1]) }
        }
    }

    /// Any value from any other one, in many shapes and spacings: the text always says the new value.
    @Test func anyChangeSaysExactlyWhatItShould() throws {
        var random = SplitMix64(seed: 7)
        func value(_ depth: Int) -> Any {
            switch Int.random(in: 0..<(depth > 0 ? 7 : 4), using: &random) {
            case 0: return Int.random(in: -9...9, using: &random)
            case 1: return "wörd \"\(Int.random(in: 0...5, using: &random))\"\n\\"
            case 2: return NSNull()
            case 3: return 0.25
            case 4: return (0..<Int.random(in: 0...3, using: &random)).map { _ in value(depth - 1) }
            default: return object(depth - 1)
            }
        }
        func object(_ depth: Int) -> [String: Any] {
            Dictionary((0..<Int.random(in: 0...4, using: &random)).map { _ in ("k\(Int.random(in: 0...5, using: &random))", value(depth)) }) { $1 }
        }
        func changed(_ old: Any) -> Any {
            if Int.random(in: 0..<4, using: &random) == 0 { return value(2) }
            if let list = old as? [Any] { return list.filter { _ in Int.random(in: 0..<4, using: &random) > 0 }.map(changed) + (Bool.random(using: &random) ? [value(1)] : []) }
            if let old = old as? [String: Any] { return old.filter { _ in Int.random(in: 0..<4, using: &random) > 0 }.mapValues(changed).merging(object(1)) { $1 } }
            return old
        }
        for _ in 0..<2000 {
            let old = object(3), new = changed(old) as? [String: Any] ?? [:]
            for options: JSONSerialization.WritingOptions in [[], .prettyPrinted] {
                let text = try JSONSerialization.data(withJSONObject: old, options: options)
                let result = try JSONText.rewritten(text, to: new)
                #expect(JSONText.isSame(JSONText.value(of: result) ?? [:], new))
            }
        }
    }

    /// When the first of two items goes, the second is not written into its place.
    @Test func anItemOfOursNeverBecomesAnother() throws {
        let ours = #"{"id": "ours"}"#, theirs = #"{"say": "\/x \u00e9", "wait": 1.50, "more": {"id": "ours"}}"#
        let root: [String: Any] = ["a": [["say": "/x é", "wait": 1.5]]]
        let new = try JSONText.rewritten(Data("{\"a\": [\(ours), \(theirs)]}".utf8), to: root) { ($0 as? [String: Any])?["id"] as? String == "ours" }
        #expect(String(decoding: new, as: UTF8.self) == #"{"a": [{"say": "\/x \u00e9", "wait": 1.50}]}"#)
    }
}
