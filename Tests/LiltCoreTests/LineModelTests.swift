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
        ("for f in \"$@\"; do echo $f; done", true, "for f in \"$@\"; do echo $f; done"),
    ])
    func scripts(script: String, takes: Bool, shell: String) {
        #expect(LineCommand(name: "x", script: script).script(takes: takes) == shell)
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
    }

    @Test func anInputMethodTypes() {
        var typing = LineTyping()
        typing.type("nihao", isComposing: true)
        typing.type("你好", isComposing: true)
        #expect(!typing.holdsPaste)
    }
}
