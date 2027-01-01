import Foundation
import Testing
@testable import LiltCore

@Suite("Opening a file in the editor")
struct CodeEditorTests {
    private static let zed = "dev.zed.Zed", code = "com.microsoft.VSCode", xcode = "com.apple.dt.Xcode", terminal = "com.apple.Terminal"

    @Test func theEditorTheAgentRunsInComesFirst() {
        #expect(CodeEditor.pick(place: Self.code, chosen: Self.xcode, open: [Self.zed, Self.xcode]).bundleID == Self.code)
    }

    @Test func thenTheChosenOneThatIsOpenThenAnyThatIsOpen() {
        #expect(CodeEditor.pick(place: Self.terminal, chosen: Self.xcode, open: [Self.zed, Self.xcode]).bundleID == Self.xcode)
        #expect(CodeEditor.pick(place: Self.terminal, chosen: Self.xcode, open: [Self.zed]).bundleID == Self.zed)
        #expect(CodeEditor.pick(place: nil, chosen: Self.xcode, open: [CodeEditor.textEdit.bundleID]).bundleID == Self.xcode)
    }

    /// Terminal would run a `.command` file, and a browser would run a page.
    @Test(arguments: [terminal, "com.apple.Safari", "com.apple.ScriptEditor2", "com.example.unknown"])
    func aFileNeverGoesToAnAppThatMayRunIt(chosen: String) {
        #expect(CodeEditor.pick(place: Self.terminal, chosen: chosen, open: [chosen, Self.terminal]) == .textEdit)
    }

    @Test func theLineGoesAlongWhereTheEditorKnowsLines() {
        func opening(_ bundleID: String, _ line: Int?) -> CodeEditor.Opening? { CodeEditor.known.first { $0.bundleID == bundleID }?.opening("/p/my app/a#b?.swift", line: line) }
        #expect(opening(Self.code, 42) == .address(URL(string: "vscode://file/p/my%20app/a%23b%3F.swift:42")!))
        #expect(opening(Self.zed, nil) == .address(URL(string: "zed://file/p/my%20app/a%23b%3F.swift")!))
        #expect(opening(Self.xcode, 42) == .command("/usr/bin/xed", ["--line", "42", "/p/my app/a#b?.swift"]))
        #expect(opening("com.panic.Nova", 42) == .file(URL(fileURLWithPath: "/p/my app/a#b?.swift")))
    }
}
