import Foundation
import LiltCore
@testable import Lilt

extension GalleryScene {
    /// A quick line with `typed` on it, on a Mac with a few apps, clips and snippets.
    private static func line(_ name: String, _ typed: String, ready: @escaping (QuickLine) -> Void = { _ in }) -> GalleryScene {
        GalleryScene(name: "line-" + name, look: .line) { rig in
            let line = rig.actions.line
            line.gather = {
                var calendar = Calendar(identifier: .gregorian)
                calendar.locale = Locale(identifier: "en_US")
                calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
                var context = LineContext(now: Date(timeIntervalSince1970: 1_798_719_900), calendar: calendar)
                context.apps = ["Safari", "Notes", "Slack", "System Settings", "Visual Studio Code"].map { .init(name: $0, path: "/Applications/\($0).app") }
                context.snippets = [LineSnippet(name: "sig", text: "Best, Ada"), LineSnippet(name: "safety-note", text: "Mind the gap")]
                context.commands = [LineCommand(name: "deploy", script: "cd ~/code/site && make deploy")]
                context.clips = [ClipboardItem(kind: .text, text: "safe travels, see you on Monday", copiedAt: Date())]
                context.mayRunCommands = !line.typing.holdsPaste
                return context
            }
            for key in typed { line.type(line.text + String(key)) }
            ready(line)
        }
    }

    static let lines: [GalleryScene] = [
        line("empty", ""),
        line("tape", "") { line in
            line.show(LineBook(tape: [.init(line: "1,299 - 15%", answer: "1,104.15", copied: "1104.15"), .init(line: "3pm in Tokyo", answer: "6:30 PM in Tokyo", copied: "6:30 PM in Tokyo")]))
            line.show(undoName: "the Tea timer")
        },
        line("running", "") { line in
            line.show([LineContext.Run(id: "line.run.1", name: "serve")])
            line.show(LineBook(tape: [.init(line: "6*7", answer: "42", copied: "42")]))
        },
        line("half", "12 * (4 + "),
        line("share", "18% of 240"),
        line("sum", "(1299 - 15%) / 3"),
        line("unit", "5 km in miles"),
        line("height", "180 cm"),
        line("zone", "3pm in Tokyo"),
        line("date", "days until 25 dec"),
        line("timer", "15m tea"),
        line("reminder", "remind me to ship v2 at 9pm"),
        line("missing", "remind me to call mum"),
        line("ghost", "saf"),
        line("app", "safari"),
        line("apps", "s"),
        line("hint", "rem"),
        line("note", "call the bank about the card"),
        line("part", "dep"),
        line("command", "deploy staging"),
        line("colour", "#3b82f6"),
        line("zero", "1/0"),
        line("mixed", "5 km + 2 kg"),
        line("long", "(1234567.89 + 98765432.10) * 12.5% + 1000000 - 250000 / 4 + 2^20"),
        line("paragraph", "remember that the plumber comes back on Thursday between ten and noon, and wants the key"),
        line("equals", "12*4="),
        line("second", "3pm in Tokyo") { $0.choose(forward: true) },
    ]
}
