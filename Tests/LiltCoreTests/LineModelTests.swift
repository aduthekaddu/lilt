import Foundation
import Testing
@testable import LiltCore

/// The quick line on the island: how it opens, what it does with the keyboard, and that the island never comes back to it
/// by itself.
@Suite struct LineModelTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func model(_ events: IslandEvent...) -> IslandModel {
        var model = IslandModel()
        for event in events { _ = model.reduce(event, now: now) }
        return model
    }

    private let build = Activity(id: "build", source: "external", priority: .active,
                                 content: .generic(GenericContent(title: "Build", symbol: "hammer")), startedAt: Date(timeIntervalSinceReferenceDate: 799_999_999))

    @Test func theShortcutOpensItFromAnywhereReadyToTypeAndClosesIt() {
        var model = model(.upsert(build, alert: false))
        let effects = model.reduce(.lineShortcut, now: now)
        #expect(model.expansion == .expanded(page: .line, origin: .shortcut))
        #expect(model.isEditing)
        #expect(effects.contains(.claimKeyboardFocus) && effects.contains(.feedback(.expand)))
        #expect(model.presentation == .expanded(page: .line, activity: nil))
        #expect(model.reduce(.lineShortcut, now: now).contains(.releaseKeyboardFocus))
        #expect(!model.isExpanded)
    }

    @Test func itTakesTheKeysOnAnIslandThatAHoverOpened() {
        var model = model(.pointerEntered, .pointerRested)
        #expect(model.expansion == .expanded(page: .home, origin: .hover))
        #expect(model.reduce(.openLine, now: now).contains(.claimKeyboardFocus))
        // Typing holds it open while the pointer goes away.
        let effects = model.reduce(.pointerExited, now: now)
        #expect(model.isEditing && !effects.contains { if case .schedule(let token, _) = $0 { token.slot == .collapse } else { false } })
    }

    @Test func theIslandNeverComesBackToItByItself() {
        var model = model(.openLine, .command(.collapse), .pointerEntered, .pointerRested)
        #expect(model.expansion.page == .home)
        _ = model.reduce(.command(.collapse), now: now)
        _ = model.reduce(.shortcut, now: now)
        #expect(model.expansion.page == .home)
        #expect(!model.pages.contains(.line))
        _ = model.reduce(.selectPage(.line), now: now)
        #expect(model.expansion.page == .home, "a page button cannot name it")
    }

    /// Its place is Home's, also when the user took Home out of the header. Two fingers then still lead away from it.
    @Test func itHasAPlaceWhereHomeIsHidden() {
        var behavior = IslandBehavior()
        behavior.toolbox = Toolbox(hidden: [.home])
        var model = model(.setBehavior(behavior), .upsert(build, alert: false), .shortcut)
        #expect(model.pages == [.activity("build")])
        _ = model.reduce(.openLine, now: now)
        #expect(model.expansion.page == .line && model.pages == [.activity("build"), .home])
        _ = model.reduce(.stepPage(forward: false), now: now)
        #expect(model.expansion.page == .activity("build"))
        for event: IslandEvent in [.command(.collapse), .shortcut] { _ = model.reduce(event, now: now) }
        #expect(model.pages == [.activity("build")])
    }

    /// Settings can be open beside the pinned line.
    @Test func theLineStaysWhenThePagesAreRearranged() {
        var model = model(.upsert(build, alert: false), .openLine, .setPinned(true)), behavior = IslandBehavior()
        behavior.toolbox = Toolbox(order: [.home, .part(.scripts)], hidden: [.home])
        _ = model.reduce(.setBehavior(behavior), now: now)
        #expect(model.expansion.page == .line && model.pages.contains(.home))
    }

    @Test func theIslandComesBackToThePageBeforeIt() {
        var model = model(.upsert(build, alert: false), .shortcut)
        #expect(model.expansion.page == .activity("build"))
        for event: IslandEvent in [.openLine, .command(.collapse), .shortcut] { _ = model.reduce(event, now: now) }
        #expect(model.expansion.page == .activity("build"))
    }

    /// A sleep ends the typing, as the field goes away with the island.
    @Test func aPinnedLineIsThereAfterASleepAndTakesNoKeys() {
        var model = model(.openLine, .setPinned(true), .suppress(.asleep, true), .editing(false))
        #expect(model.presentation == .hidden)
        let effects = model.reduce(.suppress(.asleep, false), now: now)
        #expect(model.presentation == .expanded(page: .line, activity: nil))
        #expect(!model.isEditing && !effects.contains(.claimKeyboardFocus))
        #expect(!self.model(.openLine, .suppress(.asleep, true)).isExpanded)
    }

    @Test func itsShortcutBringsTheKeysBackToAPinnedLine() {
        var model = model(.openLine, .setPinned(true), .editing(false))
        #expect(model.isExpanded && !model.isEditing)
        #expect(model.reduce(.lineShortcut, now: now).contains(.claimKeyboardFocus))
        #expect(model.isPinned && model.isEditing && model.expansion.page == .line)
        _ = model.reduce(.lineShortcut, now: now)
        #expect(!model.isExpanded)
    }

    @Test func itOpensNeitherOnAHiddenIslandNorDuringADrag() {
        #expect(!model(.suppress(.userHidden, true), .openLine).isExpanded)
        #expect(!model(.suppress(.fullscreen, true), .lineShortcut).isExpanded)
        #expect(model(.dragEntered, .openLine).expansion.page == .dropZone)
    }

    @Test func aPeekMakesWayForItAndAnAlertShowsInItsHeader() {
        var model = model(.upsert(build, alert: true))
        #expect(model.peek == "build")
        _ = model.reduce(.openLine, now: now)
        #expect(model.peek == nil && model.expansion.page == .line)
        var news = build
        news.id = "tests"
        _ = model.reduce(.upsert(news, alert: true), now: now)
        #expect(model.headerAlert?.id == "tests")
        #expect(model.expansion.page == .line && model.isEditing)
    }

    @Test func leavingItGivesTheKeysBackToTheIsland() {
        var model = model(.upsert(build, alert: false), .openLine)
        let effects = model.reduce(.selectPage(.activity("build")), now: now)
        #expect(effects.contains(.endEditing) && !model.isEditing)
        _ = model.reduce(.openLine, now: now)
        // It stands where Home does.
        _ = model.reduce(.stepPage(forward: false), now: now)
        #expect(model.expansion.page == .activity("build"))
    }

    @Test func twoFingersPassItWhereHomeIs() {
        var model = model(.upsert(build, alert: false), .openLine)
        for touch: PageSwipe.Touch in [.began(drawn: 0, distance: 400, at: 0), .moved(x: 80, y: 0, at: 0.05), .moved(x: 200, y: 0, at: 0.1)] {
            _ = model.reduce(.pageSwipe(touch), now: now)
        }
        #expect(model.pageSlide?.beside.map(\.page) == [.activity("build")] || model.expansion.page == .activity("build"))
        _ = model.reduce(.pageSwipe(.lifted(at: 0.12)), now: now)
        #expect(model.expansion.page == .activity("build"))
        #expect(!model.isEditing)
    }

    @Test func itIsAsLargeAsHome() {
        let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)
        for size in OpenSize.allCases {
            let line = IslandLayout.expandedSize(for: .line, activity: nil, notch: notch, openSize: size)
            #expect(line == IslandLayout.expandedSize(for: .home, activity: nil, notch: notch, openSize: size))
        }
        #expect(PageLabel(page: .line, activity: nil).title == "Quick Line")
    }

    @Test func commandKOpensItAndNoOtherChordDoes() {
        #expect(IslandKeyChord(code: 40, command: true).isOpenLine)
        #expect(!IslandKeyChord(code: 40).isOpenLine)
        #expect(!IslandKeyChord(code: 40, shift: true, command: true).isOpenLine)
    }
}

@Suite struct LineBookTests {
    @Test func theTapeIsNewestFirstAndEverySumOnce() {
        var book = LineBook()
        for number in 1...60 { book.remember(.init(line: "\(number)*1", answer: "\(number)", copied: "\(number)")) }
        #expect(book.tape.count == LineBook.maximumTape && book.tape.first?.answer == "60")
        book.remember(.init(line: "30*1", answer: "30", copied: "30"))
        #expect(book.tape.count == LineBook.maximumTape && book.tape.first?.answer == "30")
        #expect(book.tape.count(where: { $0.line == "30*1" }) == 1)
    }

    @Test func twoSumsWithOneAnswerShowItOnce() {
        let tape = [("6*7", "42"), ("40+2", "42"), ("1+1", "2"), ("3", "3")].map { LineBook.Entry(line: $0.0, answer: $0.1, copied: $0.1) }
        #expect(LineBook(tape: tape).recent(2).map(\.line) == ["6*7", "1+1"])
        #expect(LineBook().recent(2).isEmpty)
    }

    @Test func theLastAnswerIsTheNewestNumber() {
        var book = LineBook()
        #expect(book.lastAnswer(LineNumbers()) == nil)
        book.remember(.init(line: "7/2", answer: "3,5", copied: "3,5"))
        book.remember(.init(line: "3pm in Tokyo", answer: "6:30 PM in Tokyo", copied: "6:30 PM in Tokyo"))
        #expect(book.lastAnswer(LineNumbers(decimal: ",", grouping: ".")) == Decimal(string: "3.5"))
    }

    @Test func aSnippetTakesThePlaceOfTheOneWithItsName() {
        var book = LineBook(snippets: [LineSnippet(name: "Sig", text: "a"), LineSnippet(name: "b", text: "b")])
        #expect(book.keep(LineSnippet(name: "sig", text: "c"))?.text == "a")
        #expect(book.snippets.map(\.text) == ["c", "b"])
        #expect(book.keep(LineSnippet(name: "new", text: "d")) == nil)
        #expect(book.snippets.count == 3)
    }

    @Test func anOlderBookStillOpens() throws {
        let book = try JSONDecoder().decode(LineBook.self, from: Data(#"{"snippets":[{"name":"sig","text":"Best"}]}"#.utf8))
        #expect(book.snippets.count == 1 && book.commands.isEmpty && book.tape.isEmpty)
    }

    @Test("Words go to a command as its arguments", arguments: [
        ("make deploy", true, "make deploy \"$@\""), ("make deploy", false, "make deploy"), ("open \"https://x.test/$1\"", true, "open \"https://x.test/$1\""),
        ("for f in \"$@\"; do echo $f; done", true, "for f in \"$@\"; do echo $f; done"), ("make clean\n", true, "make clean \"$@\""), ("awk '{print $1}'", true, "awk '{print $1}' \"$@\""),
        ("echo \\$1", true, "echo \\$1 \"$@\""), ("open ${1:-.}", false, "open ${1:-.}"),
    ])
    func scripts(script: String, takes: Bool, shell: String) {
        #expect(LineCommand(name: "x", script: script).script(takes: takes) == shell)
    }

    @Test("Words that would be lost, or run by themselves, are not taken", arguments: [
        "make clean;", "serve &", "cat log |", "make a\nmake b", "make # all of it", "bash -s <<EOF", "if true; then x; fi", "(cd x && make)", "echo a \\",
        "LANG=C", "A=1 B='two words'", "cd /x && LANG=C", "make; A[1]+=2", "LANG=C >log", "A=$(date) B=2", "echo a >", "2>&1", "> log",
        "PATH=$(brew --prefix)/bin", "X=`date -u`", "X=${FOO:-a b}/c", "X=\"$(echo \"a b\")\"", "X=\"`echo \"a b\"`\"", "time", "make && time",
    ])
    func closedScripts(script: String) {
        #expect(!LineCommand(name: "x", script: script).takesWords)
    }

    @Test func aScriptSaysWhetherItNeedsAWord() {
        for script in ["rm $1", "rm \"${1}\"", "cp $2 x"] { #expect(LineCommand(name: "x", script: script).needsWords, "\(script)") }
        for script in ["ls \"$@\"", "open ${1:-.}", "awk '{print $1}'", "echo \\$1", "echo $HOME", "echo $"] { #expect(!LineCommand(name: "x", script: script).needsWords, "\(script)") }
        #expect(LineCommand(name: "x", script: "echo 'a # b' \"# c\"").takesWords)
        for script in ["LANG=C sort", "time make", "ls ${HOME}/x", "ls '$(x)' '`'", "echo $(date) \"$@\"", "echo A=1", "make >log 2>&1", "cd /x && make", "'A=1'"] { #expect(LineCommand(name: "x", script: script).takesWords, "\(script)") }
    }

    @Test func whatACommandWroteIsWords() {
        #expect(LineOutput.plain("\u{1B}[1;32mok\u{1B}[0m\r\n") == "ok")
        #expect(LineOutput.plain("10%\r50%\r100%\ndone\n") == "100%\ndone")
        #expect(LineOutput.plain("\u{1B}]0;title\u{07}a\u{1B}]8;;https://x.test\u{1B}\\b") == "ab")
        // Taking one code out must not leave another.
        #expect(!LineOutput.plain("\u{1B}[\u{1B}[0m201~x\u{9B}5Dy\u{08}").unicodeScalars.contains { $0.properties.generalCategory == .control })
        #expect(LineOutput.plain("a\tb\n\nc") == "a\tb\n\nc")
        #expect(LineOutput.lastLine(of: "one\n  two words 2 \n\n") == "two words 2")
        #expect(LineOutput.lastLine(of: "") == nil)
    }

    @Test func aScriptHasPlainQuotesAndDashes() {
        #expect(LineCommand.plain("git commit —amend -m “it’s done” – x") == "git commit --amend -m \"it's done\" - x")
        #expect(LineCommand.plain("echo 'é' | tr -d \"a\"") == "echo 'é' | tr -d \"a\"")
    }
}

@Suite struct LineTypingTests {
    private func type(_ steps: String...) -> LineTyping {
        var typing = LineTyping()
        for step in steps { typing.type(step) }
        return typing
    }

    @Test func keysAreTypedAndPiecesArePasted() {
        #expect(!type("d", "de", "dep", "de", "dep").holdsPaste)
        #expect(!type("a", "aa", "aaa", "aa").holdsPaste)
        #expect(type("deploy").holdsPaste)
        #expect(type("a", "ab", "a two b").holdsPaste)
        // One emoji is one key, however many parts it has.
        #expect(!type("👩‍👩‍👧").holdsPaste)
        // Typed over all that was selected.
        #expect(!type("a", "ab", "abc", "x").holdsPaste)
    }

    @Test func aPasteIsForgottenOnlyWithTheWholeLine() {
        #expect(type("deploy", "deplo", "deploy").holdsPaste)
        #expect(!type("deploy", "", "d").holdsPaste)
        var typing = type("deploy")
        typing.put("deploy now")
        #expect(typing.holdsPaste)
        typing.clear()
        #expect(!typing.holdsPaste)
        // A key typed over all of it.
        #expect(!type("deploy", "x").holdsPaste)
    }

    @Test func oneLetterCanBePastedAndLiltsOwnWordsCanBeForeign() {
        var typing = LineTyping()
        typing.type("a", isPasted: true)
        #expect(typing.holdsPaste)
        typing.clear()
        typing.put("time in Tokyo", isForeign: true)
        typing.type("time in Toky")
        #expect(typing.holdsPaste)
    }

    @Test func anInputMethodTypes() {
        var typing = LineTyping()
        typing.type("nihao", isComposing: true)
        typing.type("你好", isComposing: true)
        #expect(!typing.holdsPaste)
    }
}
