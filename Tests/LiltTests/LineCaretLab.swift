import AppKit
import LiltCore
import Testing
@testable import Lilt

extension PointerTests {
    @MainActor
    @Suite("Caret lab")
    struct CaretLab {
        @Test func caret() async throws {
            let island = PointedIsland()
            defer { island.close() }
            island.controller.send(.openLine)
            await island.until { island.pointer.panel.firstResponder is NSTextView }
            let editor = try #require(island.pointer.panel.firstResponder as? NSTextView)
            func say(_ when: String) {
                let field = editor.delegate as! NSView
                let end = (editor.string.trimmingCharacters(in: .whitespaces) as NSString).length
                let last = editor.firstRect(forCharacterRange: NSRange(location: max(0, end - 1), length: 1), actualRange: nil)
                let clip = editor.superview
                print("LAB \(when): field \(field.frame.width) subviews \(field.subviews.map { "\(type(of: $0)) \($0.frame)" }) clip \(clip.map { "\(type(of: $0)) f\($0.frame) b\($0.bounds)" } ?? "none") editor \(editor.frame) visible \(editor.visibleRect) last \(last) tk2 \(editor.textLayoutManager != nil) h \(editor.isHorizontallyResizable) sel \(editor.selectedRange())")
            }
            func shown() -> Bool {
                let end = (editor.string.trimmingCharacters(in: .whitespaces) as NSString).length
                return editor.firstRect(forCharacterRange: NSRange(location: max(0, end - 1), length: 1), actualRange: nil).width > 1
            }
            let line = "1234567.89 + 98765432.10 * 12.5% - 250000 / 4 + 2^20"
            var typed = ""
            for letter in line {
                typed.append(letter)
                await island.pointer.type(String(letter))
                await island.pointer.settle(0.03)
                guard letter != " ", !shown() else { continue }
                say("gone after \(typed)")
                let ways: [(String, () -> Void)] = [
                    ("fit", { editor.sizeToFit() }),
                    ("laid out and fit", { if let m = editor.textLayoutManager { m.ensureLayout(for: m.documentRange) }; editor.sizeToFit() }),
                    ("invalidated and fit", { if let m = editor.textLayoutManager { m.invalidateLayout(for: m.documentRange); m.ensureLayout(for: m.documentRange) }; editor.sizeToFit() }),
                    ("frame by hand", { editor.setFrameSize(NSSize(width: ceil(editor.attributedString().size().width) + 5, height: editor.frame.height)) }),
                    ("told of a change", { editor.didChangeText() })
                ]
                for (name, way) in ways {
                    way()
                    editor.scrollRangeToVisible(editor.selectedRange())
                    say("  \(name)")
                    if shown() { break }
                }
            }
            print("LAB done, \(island.actions.line.text)")
        }
    }
}
