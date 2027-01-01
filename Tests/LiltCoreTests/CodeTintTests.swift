import Foundation
import Testing
@testable import LiltCore

@Suite("The colours of code")
struct CodeTintTests {
    /// "keyword:let string:"a"", in the order of the line.
    private func read(_ line: String, _ file: String) -> [String] { CodeTint.runs(in: line, of: file).map { "\($0.kind):\(line[$0.range])" } }

    @Test(arguments: [
        ("let limit = 30 // seconds", "a.swift", ["keyword:let", "number:30", "comment:// seconds"]),
        ("    guard let url = URL(string: \"https://a.b/#c\") else { return nil }", "a.swift",
         ["keyword:guard", "keyword:let", "string:\"https://a.b/#c\"", "keyword:else", "keyword:return", "keyword:nil"]),
        ("@MainActor final class Store: ObservableObject {", "Store.swift", ["keyword:@MainActor", "keyword:final", "keyword:class", "name:Store", "name:ObservableObject"]),
        ("#include <stdio.h>", "a.c", ["keyword:#include"]),
        (" * Reads it. Don't call it twice.", "a.ts", ["comment:* Reads it. Don't call it twice."]),
        ("const a = `b ${c}`, d = 'e\\'f'", "a.tsx", ["keyword:const", "string:`b ${c}`", "string:'e\\'f'"]),
        ("fn first<'a>(x: &'a str) -> &'a str {", "a.rs", ["keyword:fn"]),
        ("  default: return { type: 'a' }.map(x)", "a.js", ["keyword:default", "keyword:return", "string:'a'"]),
        ("def total(items):  # all of them", "a.py", ["keyword:def", "comment:# all of them"]),
        ("\"\"\"Adds two numbers.\"\"\"", "a.py", ["string:\"\"\"Adds two numbers.\"\"\""]),
        ("echo \"${#files} left\" $HOME # done", "a.sh", ["keyword:echo", "string:\"${#files} left\"", "name:$HOME", "comment:# done"]),
        ("swift test --filter IslandModel", "a.sh", []),
        ("  \"name\": \"lilt\", \"size\": 1.5, \"on\": true", "a.json", ["name:\"name\"", "string:\"lilt\"", "name:\"size\"", "number:1.5", "name:\"on\"", "keyword:true"]),
        ("runs-on: macos-26", "ci.yml", ["name:runs-on"]),
        ("SELECT name FROM people -- all", "a.sql", ["keyword:SELECT", "keyword:FROM", "comment:-- all"]),
        ("<a href=\"/x\">It's here</a>", "a.html", ["name:a", "name:href", "string:\"/x\"", "name:a"]),
        ("  color: #fff; /* white */", "a.css", ["name:color", "comment:/* white */"]),
        ("let words = \"never closed", "a.swift", ["keyword:let", "string:\"never closed"]),
        ("Nothing to colour in 3 words", "notes.txt", []),
        ("", "a.swift", []),
        ("    ", "a.swift", []),
        ("\"", "a.swift", ["string:\""]),
        ("a\\", "a.swift", []),
    ]) func aLineIsReadAsAnEditorWould(line: String, file: String, expected: [String]) {
        #expect(read(line, file) == expected)
    }

    /// Whatever comes in, the runs stand in order inside the line, so a view can colour the text with them.
    @Test func runsNeverOverlapOrLeaveTheLine() {
        let pieces = ["\"", "'", "`", "\\", "/*", "*/", "//", "#", "--", "<!--", "-->", "<", ">", "*", " ", "  ", "let", "Name", "x", "3.4", "é", "👩‍👩‍👧", "\u{301}", "$", "@", "\"\"\"", ":", "=", "\t"]
        let files = ["a.swift", "a.py", "a.sh", "a.json", "a.sql", "a.html", "a.css", "Dockerfile"]
        var random = SplitMix64(seed: 7)
        for _ in 0..<6000 {
            let line = (0..<Int.random(in: 0...14, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            var last = line.startIndex
            for run in CodeTint.runs(in: line, of: files.randomElement(using: &random)!) {
                #expect(run.range.lowerBound >= last && !run.range.isEmpty && run.range.upperBound <= line.endIndex, "\(line)")
                last = run.range.upperBound
            }
        }
    }

    @Test func onlyTheBeginningOfAVeryLongLineIsRead() {
        let line = String(repeating: "let a = 1; ", count: 5000)
        let runs = CodeTint.runs(in: line, of: "a.min.js")
        #expect(runs.count < 100)
        #expect(runs.last.map { line.distance(from: line.startIndex, to: $0.range.upperBound) } ?? 0 <= CodeTint.maximumLetters)
    }
}
