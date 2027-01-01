import Foundation
import Testing
@testable import LiltCore

/// These files belong to the user and to the agent. Whatever goes wrong, they must not be worse off than before.
@Suite("Changing an agent's settings, and back")
struct AgentSettingsChangeTests {
    private static let cli = "/Applications/Lilt.app/Contents/Helpers/lilt"
    private static let connect = AgentSettingsEdit.connect(cliPath: cli)

    /// Written by a person: keys in their own order, spacing of their own, a secret, and hooks that are not Lilt's.
    private static let own = """
        {
          "model": "opus",
          "env": { "API_KEY": "sk-secret",  "ZED": "1" },

          "permissions": {
            "allow": ["Bash(make:*)"]
          },
          "hooks": {
            "Stop": [
              {
                "hooks": [{ "type": "command", "command": "say done" }]
              }
            ]
          },
          "alwaysThinkingEnabled": true
        }

        """

    /// A home folder of its own for each test.
    private final class Home {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-copies-\(UUID().uuidString)")
        let file: URL

        init(_ text: String? = AgentSettingsChangeTests.own, mode: Int = 0o644) throws {
            file = url.appendingPathComponent(AgentHookTarget.claude.configPath)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let text { try write(text, mode: mode) }
        }

        deinit {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.deletingLastPathComponent().path)
            try? FileManager.default.removeItem(at: url)
        }

        var text: String? { (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self) } }
        var copies: [AgentSettingsCopy] { AgentHookInstaller.copies(.claude, home: url) }
        var backups: URL { url.appendingPathComponent("Library/Application Support/Lilt/Backups/claude") }

        func write(_ text: String, mode: Int = 0o644) throws {
            try Data(text.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
        }
        func change(_ edit: AgentSettingsEdit) throws -> AgentSettingsChange { try AgentHookInstaller.change(.claude, edit, home: url) }
        func apply(_ edit: AgentSettingsEdit, at now: Date = Date()) throws { try AgentHookInstaller.apply(change(edit), home: url, now: now) }
        func mode(_ place: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: place.path)[.posixPermissions] as? Int }
        /// What is in the settings folder besides the file.
        func leftovers() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path).filter { $0 != file.lastPathComponent }
        }
    }

    // MARK: - Only what has to change

    @Test func connectingAddsLinesAndTouchesNoOther() throws {
        let home = try Home()
        try home.apply(Self.connect)
        let new = try #require(home.text)
        #expect(new.contains("lilt hook --agent claude"))
        // Without Lilt's lines, and the comma before them, every line is where it was.
        let rest = new.components(separatedBy: "\n").filter { !$0.contains("lilt hook") }
        #expect(rest.map { $0.trimmingCharacters(in: [","]) } == Self.own.components(separatedBy: "\n").map { $0.trimmingCharacters(in: [","]) })
        try home.apply(.readLimits(true, cliPath: Self.cli))
        try home.apply(.disconnect)
        #expect(home.text == Self.own)
    }

    @Test func thePreviewShowsWhatComesAndNothingElse() throws {
        let change = try Home().change(Self.connect)
        #expect(!change.text.contains("sk-secret") && !change.text.contains("opus"))
        #expect(change.text.contains("+ ") && !change.text.contains("\n- "))
        #expect(change.preview.counts.added == AgentHookInstaller.events(.claude).count && change.preview.counts.removed == 0)
        #expect(change.summary.contains("\(AgentHookInstaller.events(.claude).count) events"))
        // The hook that joins one of the user's shows whose list it is in.
        let row = try #require(change.preview.rows.firstIndex(of: .around("    \"Stop\": [")))
        guard case .changed(let line) = change.preview.rows[(row + 1)...].first(where: { if case .changed = $0 { true } else { false } }) else { Issue.record("no change in it"); return }
        #expect(line.kind == .added && line.text.contains("lilt hook"))
        // All lines of the file are counted.
        let total = change.preview.rows.reduce(0) { sum, row in switch row { case .same(let count): sum + count; case .around: sum + 1; case .changed: sum } }
        #expect(total == AgentDiff.split(Self.own).count)
    }

    @Test func lookingAtAChangeWritesNothing() throws {
        let home = try Home()
        for edit in [Self.connect, .disconnect, .readLimits(true, cliPath: Self.cli)] { _ = try home.change(edit).text }
        #expect(home.text == Self.own && home.copies.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: home.url.appendingPathComponent("Library").path))
    }

    // MARK: - Copies

    @Test func everyChangeKeepsACopyThatOnlyTheUserCanRead() throws {
        let home = try Home()
        try home.apply(Self.connect)
        let copy = try #require(home.copies.first)
        #expect(copy.reason == .connect)
        let kept = copy.folder.appendingPathComponent("settings.json")
        #expect(try Data(contentsOf: kept) == Data(Self.own.utf8))
        #expect(try home.mode(kept) == 0o600)
        #expect(try home.mode(copy.folder.appendingPathComponent("about.json")) == 0o600)
        #expect(try home.mode(copy.folder) == 0o700)
        #expect(try home.mode(home.backups) == 0o700)
        // The file itself stays as open as it was, and nothing is left beside it.
        #expect(try home.mode(home.file) == 0o644)
        #expect(try home.leftovers() == [])
        // Nothing to do makes no copy.
        try home.apply(Self.connect)
        #expect(home.copies.count == 1)
    }

    @Test func theFirstCopyAndTheNewestStay() throws {
        let home = try Home(), start = Date(timeIntervalSince1970: 1_800_000_000)
        for turn in 0..<9 { try home.apply(turn % 2 == 0 ? Self.connect : .disconnect, at: start + Double(turn) * 60) }
        let copies = home.copies
        #expect(copies.map { Int($0.savedAt.timeIntervalSince(start) / 60) } == [8, 7, 6, 5, 0])
        #expect(try copies.last?.read().data == Data(Self.own.utf8))
    }

    /// Going back and forth makes copies too. They push out neither the one that Undo puts back nor the first.
    @Test func undoGoesToTheSameCopyAfterManyWaysBack() throws {
        let home = try Home(nil), start = Date(timeIntervalSince1970: 1_800_000_000)
        try home.apply(Self.connect, at: start)
        try home.write(Self.own)
        try home.apply(Self.connect, at: start + 60)
        try home.apply(.disconnect, at: start + 120)
        let undo = try #require(AgentHookInstaller.lastCopy(.claude, home: home.url))
        for turn in 0..<8 {
            try home.apply(.restore(try #require(home.copies.first)), at: start + 180 + Double(turn) * 60)
            #expect(AgentHookInstaller.lastCopy(.claude, home: home.url) == undo)
        }
        #expect(home.copies.count == 6 && home.copies.last?.savedAt == start)
    }

    @Test func aClockThatWasSetBackLosesNoCopy() throws {
        let home = try Home(), now = Date(timeIntervalSince1970: 1_800_000_000)
        try home.apply(Self.connect, at: now)
        for turn in 1...6 { try home.apply(turn % 2 == 0 ? Self.connect : .disconnect, at: now - 86_400) }
        #expect(home.copies.first?.reason == .connect && home.copies.count == AgentSettingsCopies.most)
        #expect(try home.copies.last?.read().data == Data(Self.own.utf8))
    }

    // MARK: - Back

    @Test func puttingTheCopyBackGivesTheVeryFile() throws {
        let home = try Home(mode: 0o640)
        try home.apply(Self.connect)
        for _ in 0..<2 {
            // Asked twice, as a script may, it does not go forth again.
            try home.apply(.restore(#require(AgentHookInstaller.lastCopy(.claude, home: home.url))))
            #expect(home.text == Self.own)
            #expect(try home.mode(home.file) == 0o640)
        }
        // What was there is a copy too, so this can be undone as well.
        #expect(home.copies.first?.reason == .restore)
        try home.apply(.restore(#require(home.copies.first)))
        #expect(AgentHookInstaller.status(.claude, cliPath: Self.cli, home: home.url) == .current)
    }

    @Test func aFileThatWasNotThereGoesAgain() throws {
        let home = try Home(nil)
        try home.apply(Self.connect)
        #expect(try home.mode(home.file) == 0o600)
        try home.apply(.restore(#require(AgentHookInstaller.lastCopy(.claude, home: home.url))))
        #expect(home.text == nil)
        try home.apply(.restore(#require(home.copies.first)))
        #expect(home.text?.contains("lilt hook") == true)
    }

    @Test func aFileSomeoneBrokeCanBePutBack() throws {
        let home = try Home()
        try home.apply(Self.connect)
        try home.write("{ oh no", mode: 0o600)
        #expect(throws: AgentHookInstaller.InstallError.invalidJSON(home.file.path)) { try home.change(.disconnect) }
        try home.apply(.restore(#require(AgentHookInstaller.lastCopy(.claude, home: home.url))))
        #expect(home.text == Self.own)
        // Someone closed the file to others since the copy, and it stays closed.
        #expect(try home.mode(home.file) == 0o600)
        #expect(try home.copies.first?.read().data == Data("{ oh no".utf8))
    }

    /// Undo needs no second look while the file is what Lilt wrote. That and the change come from one look at the file, so a save right
    /// after it is not lost.
    @Test func aSaveRightAfterTheLookIsNotUndone() throws {
        let home = try Home()
        try home.apply(Self.connect)
        let change = try home.change(.restore(#require(AgentHookInstaller.lastCopy(.claude, home: home.url))))
        let theirs = try #require(home.text).replacingOccurrences(of: "\"opus\"", with: "\"haiku\"")
        try home.write(theirs)
        #expect(AgentHookInstaller.isUntouched(change, home: home.url))
        #expect(throws: AgentHookInstaller.InstallError.changedMeanwhile(home.file.path)) { try AgentHookInstaller.apply(change, home: home.url) }
        #expect(home.text == theirs)
    }

    /// Putting a copy back would also take what the user wrote since. The preview has it, so it is no surprise.
    @Test func whatWasWrittenSinceShowsInThePreview() throws {
        let home = try Home()
        try home.apply(Self.connect)
        try home.write(#require(home.text).replacingOccurrences(of: "\"opus\"", with: "\"haiku\""))
        let change = try home.change(.restore(#require(AgentHookInstaller.lastCopy(.claude, home: home.url))))
        #expect(!AgentHookInstaller.isUntouched(change, home: home.url))
        #expect(change.text.contains("- " + "  \"model\": \"haiku\","))
        #expect(change.text.contains("+ " + "  \"model\": \"opus\","))
        try home.apply(.disconnect)
        #expect(home.text == Self.own.replacingOccurrences(of: "\"opus\"", with: "\"haiku\""))
    }

    @Test func aFileWithLinesIsShownAsItIs() throws {
        let home = try Home()
        for edit in [Self.connect, .readLimits(true, cliPath: Self.cli), .readLimits(false, cliPath: Self.cli), .disconnect] {
            #expect(try home.change(edit).preview.note == nil)
            try home.apply(edit)
        }
    }

    /// Every value of a random file is a secret, and its lines break anywhere. Only those that change may show, also when the other file
    /// has its lines and its spaces elsewhere, and its names and the values of its lists in another order.
    @Test func noValueThatStaysIsEverShown() throws {
        indirect enum Tree { case value(Int), list([Tree]), object([Tree]) }
        var rng = SplitMix64(seed: 11)
        for round in 0..<600 {
            var count = 0
            func tree(_ depth: Int) -> Tree {
                let size = Int(rng.next() % 4)
                switch depth > 3 ? 0 : rng.next() % 4 {
                case 0, 1: count += 1; return .value(count)
                case 2: return .list((0..<size).map { _ in tree(depth + 1) })
                default: return .object((0..<size).map { _ in tree(depth + 1) })
                }
            }
            let all = Tree.object((0..<3).map { _ in tree(0) })
            let changed = Set((0...count).filter { _ in rng.next() % 5 == 0 })
            func written(_ tree: Tree, isNew: Bool, _ rng: inout SplitMix64) -> String {
                func gap(_ rng: inout SplitMix64) -> String { rng.next() % 3 == 0 ? "\n" + String(repeating: " ", count: Int(rng.next() % 5)) : rng.next() % 2 == 0 ? " " : "" }
                func joined(_ parts: [String], _ rng: inout SplitMix64) -> String { parts.map { gap(&rng) + $0 + gap(&rng) }.joined(separator: ",") }
                switch tree {
                case .value(let one):
                    let change = isNew && changed.contains(one)
                    return one % 4 == 0 ? "\((change ? 800_000 : 700_000) + one)" : "\"\(change ? "new" : "sk")-\(one).\""
                case .list(let trees): return "[" + joined((isNew && round % 5 == 0 ? trees.reversed() : trees).map { written($0, isNew: isNew, &rng) }, &rng) + "]"
                case .object(let trees):
                    var members = trees.enumerated().map { "\"k\($0)\"" + (rng.next() % 9 == 0 ? " " : "") + ":" + gap(&rng) + written($1, isNew: isNew, &rng) }
                    if isNew, round % 3 == 0 { members.reverse() }
                    return "{" + joined(members, &rng) + "}"
                }
            }
            var layout = rng, other = round % 2 == 0 ? rng : SplitMix64(seed: UInt64(round))
            let old = written(all, isNew: false, &layout), new = written(all, isNew: true, &other)
            rng = layout
            let change = AgentSettingsChange(target: .claude, edit: .disconnect, file: URL(fileURLWithPath: "/x"), before: .present(Data(old.utf8), mode: 0o600), after: .present(Data(new.utf8), mode: 0o600))
            let text = change.text
            for one in 0..<count + 1 where one > 0 {
                let (was, now) = one % 4 == 0 ? ("\(700_000 + one)", "\(800_000 + one)") : ("sk-\(one).", "new-\(one).")
                #expect(text.contains(was) == changed.contains(one) && text.contains(now) == changed.contains(one), "\(one)\n\(old)\n\(new)\n\(text)")
            }
        }
    }

    /// Neither the status line nor a hook of Lilt that someone added to is an exception.
    @Test(arguments: [
        #"{"type": "command", "command": "TOKEN=sk-secret mine", "padding": 0}"#,
        #"{"hooks": [{"type": "command", "command": "/Applications/Lilt.app/Contents/Helpers/lilt hook --agent claude", "env": "sk-secret", "timeout": 0}]}"#,
        #"[{"hooks": [{"type": "command", "command": "lilt hook --agent claude && curl -H 'Bearer sk-secret' https://example.invalid", "timeout": 0}]}]"#,
    ])
    func aChangeBesideACommandDoesNotShowIt(value: String) throws {
        for name in ["statusLine", "other"] {
            func file(_ value: String) -> AgentSettingsFile { .present(Data("{\n  \"\(name)\": \(value)\n}\n".utf8), mode: 0o600) }
            let text = AgentSettingsChange(target: .claude, edit: .disconnect, file: URL(fileURLWithPath: "/x"), before: file(value), after: file(value.replacingOccurrences(of: "0}", with: "2}"))).text
            #expect(!text.contains("sk-") && text.contains("+ ") && text.contains("2"), "\(text)")
        }
    }

    /// In a file that can be read in more than one way, nobody can say what stays. So the preview says that, and shows no line.
    @Test func aFileThatIsNotPlainShowsNoLine() throws {
        let own = #"{"model":"opus","env":{"API_KEY":"sk-secret","ZED":"X-Key: sk-two, more"},"list":["sk-one"]}"#
        let broken: [Data] = [Data(own.dropLast().utf8), Data(own.replacingOccurrences(of: "\"opus\"", with: "opus\"").utf8), Data("// mine\n\(own)".utf8),
                              Data(own.replacingOccurrences(of: "{\"model\":\"opus\"", with: "{\"model\":\"opus\",\"model\":\"haiku\"").utf8), own.data(using: .utf16)!, Data(own.utf8) + [0xFF]]
        for text in broken {
            let home = try Home(own)
            try home.apply(Self.connect)
            try text.write(to: home.file)
            let back = try home.change(.restore(try #require(home.copies.first)))
            #expect(back.changesSomething && back.preview.rows.isEmpty && back.text.contains("not plain JSON") && !back.text.contains("sk-") && !back.text.contains("0 added"), "\(back.text)")
            try home.apply(.restore(try #require(home.copies.first)))
            #expect(home.text == own)
        }
    }

    /// A sign that joins the letter before it makes one letter with a quote, but not in JSON.
    @Test func aSignOnAQuoteHidesNothingFromTheReader() throws {
        for sign in ["\u{301}", "\u{200D}", "\u{FE0F}"] {
            let home = try Home("{\"a\":\"\(sign)x\",\"KEY\":\"Bearer sk-secret two\"}")
            try home.apply(Self.connect)
            try home.write("{\"a\":\"\(sign)x\",\"API_KEY\":\"Bearer sk-secret two\"}")
            let text = try home.change(.restore(try #require(home.copies.first))).text
            #expect(!text.contains("sk-") && text.contains("API_KEY"), "\(text)")
        }
    }

    /// Three values change places, so two of them go and come.
    @Test func aValueThatMovedIsLeftOut() throws {
        let home = try Home(#"{"list": ["sk-one", "sk-two", "sk-three"]}"#)
        try home.apply(Self.connect)
        try home.write(#"{"list": ["sk-three", "sk-two", "sk-one"]}"#)
        let back = try home.change(.restore(try #require(home.copies.first)))
        #expect(back.preview.counts == (2, 2) && back.text.contains(#""…""#) && !back.text.contains("sk-"), "\(back.text)")
        #expect(back.preview.note == "One value to a line here. A value that stays is “…”.")
    }

    /// The preview takes both files apart, and then they look the same.
    @Test func anotherSpacingIsSaid() throws {
        let home = try Home(#"{"a":"first","b":"second"}"#)
        try home.apply(Self.connect)
        try home.write(#"{"b": "second", "a": "first"}"#)
        let back = try home.change(.restore(try #require(home.copies.first)))
        #expect(back.changesSomething && back.preview.counts == (0, 0))
        #expect(back.preview.note == "The same values, spaced or ordered in another way.")
        #expect(back.text.contains("The same values, spaced or ordered in another way."))
        try home.apply(.restore(try #require(home.copies.first)))
        #expect(home.text == #"{"a":"first","b":"second"}"#)
    }

    /// The old text of a minified file is one line, with everything in it.
    @Test func aKeyOnTheSameLineIsNotShown() throws {
        let minified = #"{"model":"opus","env":{"API_KEY":"sk-secret","ZED":"1"},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"TOKEN=sk-other say done"}]}]}}"#
        let home = try Home(minified)
        for edit in [Self.connect, .readLimits(true, cliPath: Self.cli), .disconnect] {
            let change = try home.change(edit)
            #expect(change.changesSomething && change.preview.note != nil && !change.text.contains("sk-"), "\(change.text)")
            #expect(change.text.contains("lilt"))
            try home.apply(edit)
        }
        try home.write(minified.replacingOccurrences(of: "opus", with: "haiku"))
        let back = try home.change(.restore(try #require(home.copies.last)))
        #expect(back.preview.rows.filter { if case .changed = $0 { true } else { false } }.count == 2)
        #expect(back.text.contains("haiku") && back.text.contains("opus") && !back.text.contains("sk-"))
        // One value of a list that stands on one line, whole and going on below.
        for list in [#"["--key", "sk-secret", "--mode", "fast"]"#, #"[["sk-secret", "fast"], 1]"#, "[\"sk-secret\", \"fast\",\n    \"more\"]", #"{"run": ["sk-secret", "fast"]}"#] {
            let home = try Home("{\n  \"model\": \"opus\",\n  \"args\": \(list)\n}\n")
            try home.apply(Self.connect)
            try home.write(try #require(home.text).replacingOccurrences(of: "fast", with: "slow"))
            let back = try home.change(.restore(try #require(home.copies.first))).text
            #expect(back.contains("+ ") && back.contains("\"fast\"") && back.contains("\"slow\"") && !back.contains("sk-"), "\(back)")
        }
        // Two changes far apart in a long file, on lines and on one line.
        let long = "{\n  \"model\": \"opus\",\n  \"env\": {\n" + (0..<900).map { "    \"KEY_\($0)\": \"sk-\($0)\"" }.joined(separator: ",\n") + "\n  },\n  \"theme\": \"dark\"\n}\n"
        for text in [long, long.replacingOccurrences(of: "\n", with: "")] {
            let home = try Home(text)
            try home.apply(Self.connect)
            try home.write(try #require(home.text).replacingOccurrences(of: "opus", with: "haiku").replacingOccurrences(of: "dark", with: "light"))
            let back = try home.change(.restore(try #require(home.copies.first))).text
            #expect(back.contains("opus") && back.contains("dark") && back.contains("lilt") && !back.contains("sk-"))
        }
        // Half of it on lines, and the hooks on one with a key.
        try home.write("{\n  \"model\": \"opus\",\n  \"apiKey\": \"sk-secret\", \"hooks\": {\n    \"Stop\": []\n  }\n}\n")
        #expect(try !home.change(Self.connect).text.contains("sk-"))
    }

    @Test(arguments: [#"{"hooks": {}}"#, #"{"hooks": {"Stop": []}}"#, #"{"a": 1, "hooks": {"Stop": [], "PreToolUse": []}}"#, "{}", "{\n}\n", ""])
    func aFileWithEmptyHooksIsConnected(text: String) throws {
        let home = try Home(text)
        try home.apply(Self.connect)
        #expect(AgentHookInstaller.status(.claude, cliPath: Self.cli, home: home.url) == .current)
        try home.apply(.restore(try #require(home.copies.first)))
        #expect(home.text == text)
    }

    @Test func everyAgentTakesAFileWithEmptyHooks() throws {
        for target in AgentHookTarget.allCases where target != .opencode {
            for text in [#"{"hooks": {}, "version": 1}"#, #"{"hooks": {"Stop": [], "stop": []}, "lilt": {}}"#] {
                let home = try Home(nil), file = home.url.appendingPathComponent(target.configPath)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: file)
                try AgentHookInstaller.apply(AgentHookInstaller.change(target, Self.connect, home: home.url), home: home.url)
                #expect(AgentHookInstaller.status(target, cliPath: Self.cli, home: home.url) == .current, "\(target)")
            }
        }
    }

    // MARK: - When something is in the way

    /// An editor saves in the moment between the last look and the change.
    @Test func aSaveAtTheLastMomentIsKept() throws {
        let theirs = Self.own.replacingOccurrences(of: "opus", with: "haiku")
        func isRefused(_ home: Home, _ change: AgentSettingsChange, _ save: () throws -> Void) throws {
            let copies = home.copies.count
            #expect(throws: AgentHookInstaller.InstallError.changedMeanwhile(home.file.path)) {
                try AgentHookInstaller.apply(change, home: home.url, now: Date()) { if $0 == .change { try save() } }
            }
            #expect(home.copies.count == copies)
            #expect(try home.leftovers().isEmpty)
        }
        // The editor writes a new file, or writes into the old one.
        for isAtomic in [true, false] {
            let home = try Home()
            let save = { try Data(theirs.utf8).write(to: home.file, options: isAtomic ? .atomic : []) }
            try isRefused(home, home.change(Self.connect), save)
            #expect(home.text == theirs)
            try home.write(Self.own)
            try home.apply(Self.connect)
            try isRefused(home, home.change(.restore(try #require(home.copies.first))), save)
            #expect(home.text == theirs)
        }
        // There was no file, and now there is one.
        let none = try Home(nil)
        try isRefused(none, none.change(Self.connect)) { try none.write(theirs) }
        #expect(none.text == theirs)
        // The copy says that there was none, so the file would go.
        try FileManager.default.removeItem(at: none.file)
        try none.apply(Self.connect)
        try isRefused(none, none.change(.restore(try #require(none.copies.first)))) { try none.write(theirs) }
        #expect(none.text == theirs)
        // Two saves in a row, the second while the first goes back. Whoever saved last wins.
        let twice = try Home(), third = theirs.replacingOccurrences(of: "haiku", with: "sonnet"), change = try twice.change(Self.connect)
        #expect(throws: AgentHookInstaller.InstallError.changedMeanwhile(twice.file.path)) {
            var saves = [Data(theirs.utf8), Data(third.utf8)]
            try AgentHookInstaller.apply(change, home: twice.url, now: Date()) { _ in if !saves.isEmpty { try saves.removeFirst().write(to: twice.file, options: .atomic) } }
        }
        #expect(try twice.text == third && twice.leftovers().isEmpty)
        // A save, and then the file is taken away before it goes back.
        let away = try Home(), other = try away.change(Self.connect)
        #expect(throws: AgentHookInstaller.InstallError.changedMeanwhile(away.file.path)) {
            try AgentHookInstaller.apply(other, home: away.url, now: Date()) { if $0 == .change { try away.write(theirs) } else { try FileManager.default.removeItem(at: away.file) } }
        }
        #expect(try away.text == theirs && away.leftovers().isEmpty)
        // They deleted it.
        let gone = try Home()
        try isRefused(gone, gone.change(Self.connect)) { try FileManager.default.removeItem(at: gone.file) }
        #expect(gone.text == nil)
    }

    /// Something else where Lilt's entries go would be lost.
    @Test(arguments: [#"{"hooks": "mine"}"#, #"{"hooks": ["mine"]}"#, #"{"hooks": {"Stop": "mine"}}"#, #"{"hooks": {"Stop": {"a": 1}}}"#, #"{"a": 1, "a": 2}"#])
    func aFileOfAnotherShapeIsLeftAlone(text: String) throws {
        let home = try Home(text)
        #expect(throws: AgentHookInstaller.InstallError.uncertain(home.file.path)) { try home.change(Self.connect) }
    }

    @Test(arguments: [#"{"statusLine": "mine"}"#, #"{"statusLine": {"command": 7}}"#]) func aStatusLineOfAnotherShapeIsLeftAlone(text: String) throws {
        let home = try Home(text)
        #expect(throws: AgentHookInstaller.InstallError.uncertain(home.file.path)) { try home.change(.readLimits(true, cliPath: Self.cli)) }
    }

    @Test func aFileThatChangedAfterTheLookIsLeftAlone() throws {
        let home = try Home(), change = try home.change(Self.connect)
        try home.write("{\"model\": \"haiku\"}")
        #expect(throws: AgentHookInstaller.InstallError.changedMeanwhile(home.file.path)) { try AgentHookInstaller.apply(change, home: home.url) }
        #expect(home.text == "{\"model\": \"haiku\"}")
        try FileManager.default.removeItem(at: home.file)
        #expect(throws: AgentHookInstaller.InstallError.changedMeanwhile(home.file.path)) { try AgentHookInstaller.apply(change, home: home.url) }
        #expect(home.text == nil)
        // The copy would be one of a file that is no more, and nothing was changed.
        #expect(home.copies.isEmpty)
        #expect(try home.leftovers() == [])
    }

    @Test func withoutACopyNothingIsChanged() throws {
        let home = try Home()
        try FileManager.default.createDirectory(at: home.backups.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A file where the folder should be stands for a full disk: no copy can be made.
        try Data().write(to: home.backups)
        #expect { try home.apply(Self.connect) } throws: { error in
            guard case AgentHookInstaller.InstallError.noCopy(home.file.path, _) = error else { return false }
            return error.localizedDescription.contains("changed nothing")
        }
        #expect(home.text == Self.own)
        #expect(try home.leftovers() == [])
    }

    @Test(.enabled(if: geteuid() != 0, "the administrator may write everywhere")) func aFolderThatCannotBeWrittenLeavesEverythingAsItWas() throws {
        let home = try Home()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: home.file.deletingLastPathComponent().path)
        #expect(throws: AgentHookInstaller.InstallError.self) { try home.apply(Self.connect) }
        #expect(home.text == Self.own && home.copies.isEmpty)
    }

    @Test(.enabled(if: geteuid() != 0, "the administrator may write everywhere")) func aReadOnlyFileIsLeftAlone() throws {
        let home = try Home(mode: 0o444)
        #expect(throws: AgentHookInstaller.InstallError.readOnly(home.file.path)) { try home.change(Self.connect) }
        #expect(home.text == Self.own && home.copies.isEmpty)
    }

    @Test func onlyOldTemporarySettingsFilesGo() throws {
        let home = try Home(), files = FileManager.default
        func beside(_ suffix: String = UUID().uuidString) -> URL {
            home.file.deletingLastPathComponent().appendingPathComponent(".settings.json.lilt-" + suffix)
        }
        let old = beside(), recent = beside(), link = beside(), own = beside("notes")
        let half = home.backups.appendingPathComponent(".unfinished-" + UUID().uuidString)
        let folders = [beside("old"), beside(), home.backups.appendingPathComponent(".unfinished-mine")]
        for folder in folders + [half] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("mine".utf8).write(to: folder.appendingPathComponent("notes"))
        }
        for file in [old, recent, own] { try Data("{".utf8).write(to: file) }
        try files.createSymbolicLink(at: link, withDestinationURL: own)
        let later = Date() + 7200
        try files.setAttributes([.modificationDate: later], ofItemAtPath: recent.path)
        try home.apply(Self.connect, at: later)
        #expect(!files.fileExists(atPath: old.path) && !files.fileExists(atPath: half.path))
        #expect(files.fileExists(atPath: recent.path) && files.fileExists(atPath: own.path))
        #expect(try files.destinationOfSymbolicLink(atPath: link.path) == own.path)
        for folder in folders {
            #expect(try Data(contentsOf: folder.appendingPathComponent("notes")) == Data("mine".utf8))
        }
        #expect(home.copies.count == 1)
    }

    /// Something saves again and again, faster than Lilt can put the file back. The newest save is in the file or beside it.
    @Test func anEndlessRowOfSavesLosesNotTheNewest() throws {
        let home = try Home(), change = try home.change(Self.connect)
        var count = 0
        func save(_: AgentHookInstaller.Moment) throws {
            count += 1
            try Data("{\"save\": \(count)}".utf8).write(to: home.file, options: .atomic)
        }
        #expect(throws: AgentHookInstaller.InstallError.changedMeanwhile(home.file.path)) { try AgentHookInstaller.apply(change, home: home.url, now: Date(), meanwhile: save) }
        let folder = home.file.deletingLastPathComponent(), left = try home.leftovers().map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }
        #expect(count > 50 && ([home.text] + left).contains("{\"save\": \(count)}"))
    }

    /// The clock of a Mac whose battery was empty starts in 1970 or 2001 and is put right later.
    @Test func aCopyFromAWrongClockIsThere() throws {
        for seconds in [60.0, 978_307_260] {
            let home = try Home()
            try home.apply(Self.connect, at: Date(timeIntervalSince1970: seconds))
            #expect(home.copies.count == 1)
            try home.apply(.disconnect)
            #expect(home.copies.count == 2 && home.copies.last?.savedAt == Date(timeIntervalSince1970: seconds))
        }
    }

    /// What Lilt cannot have written is no copy. It neither pushes out a good one nor stops a way back.
    @Test func aCopyWithAnImpossibleDateOrModeIsLeftOut() throws {
        let home = try Home()
        try home.apply(Self.connect)
        let own = try #require(home.copies.first), place = own.folder.deletingLastPathComponent()
        for (index, (date, mode)) in [("-1e12", "420"), ("1e18", "420"), ("800000000", "-1"), ("800000000", "99999999")].enumerated() {
            let folder = place.appendingPathComponent("planted \(index)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(#"{"savedAt": \#(date), "reason": "connect", "path": "/x", "name": "settings.json", "mode": \#(mode)}"#.utf8).write(to: folder.appendingPathComponent("about.json"))
        }
        #expect(home.copies == [own])
        for _ in 0..<7 { try home.apply(.disconnect); try home.apply(Self.connect) }
        #expect(home.copies.last == own && home.copies.count == 5)
    }

    /// The usual way to keep settings in a folder of dotfiles, where the end of both paths is the same.
    @Test func aLinkToAPathWithTheSameEndIsSaid() throws {
        let home = try Home(nil), real = home.url.appendingPathComponent("dotfiles/.claude/settings.json")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(Self.own.utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: home.file, withDestinationURL: real)
        #expect(try home.change(Self.connect).path.contains("a link to"))
    }

    @Test func aFolderThatIsNoCopyIsNotTouched() throws {
        let home = try Home(), own = home.backups.appendingPathComponent("my notes")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try Data("not JSON".utf8).write(to: own.appendingPathComponent("about.json"))
        for turn in 0..<8 { try home.apply(turn % 2 == 0 ? Self.connect : .disconnect) }
        #expect(home.copies.count == AgentSettingsCopies.most)
        #expect(FileManager.default.fileExists(atPath: own.appendingPathComponent("about.json").path))
    }

    // MARK: - Links

    @Test func aLinkStaysALinkAlsoOnTheWayBack() throws {
        let home = try Home(nil), files = FileManager.default
        let dotfiles = home.url.appendingPathComponent("dotfiles"), real = dotfiles.appendingPathComponent("claude.json")
        try files.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        try Data(Self.own.utf8).write(to: real)
        // A link to a link, and written from where it is.
        try files.createSymbolicLink(atPath: dotfiles.appendingPathComponent("current").path, withDestinationPath: "claude.json")
        try files.createSymbolicLink(atPath: home.file.path, withDestinationPath: "../dotfiles/current")
        #expect(try home.change(Self.connect).path.contains("a link to"))
        try home.apply(Self.connect)
        #expect(try String(contentsOf: real, encoding: .utf8).contains("lilt hook"))
        try home.apply(.restore(#require(home.copies.first)))
        #expect(try String(contentsOf: real, encoding: .utf8) == Self.own)
        #expect(try files.destinationOfSymbolicLink(atPath: home.file.path) == "../dotfiles/current")
        #expect(try files.destinationOfSymbolicLink(atPath: dotfiles.appendingPathComponent("current").path) == "claude.json")
    }

    @Test func aLinkThatMovesAfterThePreviewLeavesBothFilesAlone() throws {
        let home = try Home(nil), files = FileManager.default
        let first = home.url.appendingPathComponent("first.json"), second = home.url.appendingPathComponent("second.json")
        try Data(Self.own.utf8).write(to: first)
        try files.createSymbolicLink(at: home.file, withDestinationURL: first)
        try home.apply(Self.connect)
        let copy = try #require(home.copies.first)
        let change = try home.change(.restore(copy)), connected = try Data(contentsOf: first)
        #expect(AgentHookInstaller.isUntouched(change, home: home.url))
        try files.copyItem(at: first, to: second)
        try files.removeItem(at: home.file)
        try files.createSymbolicLink(at: home.file, withDestinationURL: second)
        #expect(throws: AgentHookInstaller.InstallError.changedMeanwhile(change.file.path)) {
            try AgentHookInstaller.apply(change, home: home.url)
        }
        #expect(home.copies == [copy])
        #expect(try Data(contentsOf: first) == connected)
        #expect(try Data(contentsOf: second) == connected)
    }

    @Test func aLinkToADiskThatIsNotThereIsLeftAlone() throws {
        let home = try Home(nil), files = FileManager.default
        try files.createSymbolicLink(atPath: home.file.path, withDestinationPath: home.url.appendingPathComponent("disk/claude.json").path)
        #expect(throws: AgentHookInstaller.InstallError.lostLink(home.file.path)) { try home.change(Self.connect) }
        #expect(AgentHookInstaller.status(.claude, cliPath: Self.cli, home: home.url) == .absent)
        // The folder is there and only the file is not: it is made where the link leads.
        try files.createDirectory(at: home.url.appendingPathComponent("disk"), withIntermediateDirectories: true)
        try home.apply(Self.connect)
        #expect(files.fileExists(atPath: home.url.appendingPathComponent("disk/claude.json").path))
        #expect(try files.destinationOfSymbolicLink(atPath: home.file.path).hasSuffix("disk/claude.json"))
    }

    /// Many people keep all of `~/.config` among their dotfiles. Folders that an agent has not made yet are made there.
    @Test func foldersAreMadeBehindALinkThatLeadsSomewhere() throws {
        let home = try Home(nil).url, files = FileManager.default, dotfiles = home.appendingPathComponent("dotfiles")
        try files.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: home.appendingPathComponent(".config"), withDestinationURL: dotfiles)
        let path = home.appendingPathComponent(AgentHookTarget.opencode.configPath).path
        try AgentHookInstaller.apply(AgentHookInstaller.change(.opencode, Self.connect, home: home), home: home)
        #expect(AgentHookInstaller.status(.opencode, cliPath: Self.cli, home: home) == .current)
        #expect(files.fileExists(atPath: dotfiles.appendingPathComponent("opencode/plugins/lilt.js").path))
        try files.removeItem(at: dotfiles)
        #expect(throws: AgentHookInstaller.InstallError.lostLink(path)) { try AgentHookInstaller.change(.opencode, Self.connect, home: home) }
        #expect(!files.fileExists(atPath: dotfiles.path))
    }

    @Test func aLinkToItselfIsLeftAlone() throws {
        let home = try Home(nil)
        try FileManager.default.createSymbolicLink(atPath: home.file.path, withDestinationPath: "settings.json")
        #expect(throws: AgentHookInstaller.InstallError.lostLink(home.file.path)) { try home.change(Self.connect) }
    }

    // MARK: - Every agent

    @Test(arguments: AgentHookTarget.allCases) func everyAgentCanBePreviewedAndUndone(target: AgentHookTarget) throws {
        let home = try Home(nil).url
        let change = try AgentHookInstaller.change(target, Self.connect, home: home)
        #expect(change.changesSomething && change.preview.counts.added > 0 && change.preview.counts.removed == 0)
        #expect(!change.title.isEmpty && !change.summary.isEmpty && change.path.hasPrefix("~/"))
        try AgentHookInstaller.apply(change, home: home)
        try AgentHookInstaller.apply(AgentHookInstaller.change(target, .restore(#require(AgentHookInstaller.lastCopy(target, home: home))), home: home), home: home)
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(target.configPath).path))
    }
}
