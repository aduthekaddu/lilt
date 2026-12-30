import AppKit
@testable import LiltCore
import SwiftUI
import Testing
@testable import Lilt

/// A request as it is drawn: all of it, or a way to all of it.
@MainActor
@Suite("Reading a request")
struct AgentReviewPageTests {
    private static let width = 420.0

    private static func command(_ text: String) -> AgentRequest.Subject {
        .permission(AgentToolCall(name: "Bash", subject: "x", stage: .command(AgentCommand(text))), warning: nil)
    }

    private static func diff(_ lines: [String]) -> AgentRequest.Subject {
        .permission(AgentToolCall(name: "Edit", subject: "a", stage: .diff(AgentDiff(path: "Sources/a.swift", added: 1, removed: 0, lines: lines.map { AgentDiffLine(.added, $0, number: 12) }))), warning: nil)
    }

    private static func tool(_ details: [String]) -> AgentRequest.Subject {
        var call = AgentToolCall(name: "github create issue", subject: "")
        call.details = details
        return .permission(call, warning: nil)
    }

    static let texts: [String] = {
        let words = "swift build --configuration release --arch arm64 --product Lilt && codesign --force build/Lilt.app"
        let path = "/Users/me/Library/Application-Support/a-very-long-folder/another_long_folder/file.swift"
        return ["ls", words, words + "\n\n" + words, path + path + path, String(repeating: "W", count: 200), String(repeating: "数字 ", count: 60),
                String(repeating: "👩‍💻", count: 70), "a" + String(repeating: " ", count: 150) + "b", "echo ok" + String(repeating: " ", count: 700) + "; ls", "\n\n\nx", String(repeating: "ab-", count: 90)]
            + (0x21...0x7E).map { String(repeating: Character(UnicodeScalar($0)!), count: 130) }
            + ["देवनागरी में लिखा हुआ ", "نص عربي طويل ", "ภาษาไทย ", "한국어 문장 ", "ⅷ ℀ ⟶ ▓ ", "հայերեն գրված ", "ქართული ტექსტი ", "tiếng Việt được viết ", "አማርኛ ጽሑፍ ", "မြန်မာစာ ", "អក្សរខ្មែរ "]
                .map { String(repeating: $0, count: 30) }
            // The widest letters of each of these languages.
            + ["ՠ", "Խ", "Ⴧ", "ლ", "Ẁ", "Ỻ", "ጬ", "ᎀ", "ဤ", "ဏ", "ဿ", "ឈ", "ណ", "࠷", "ܞ", "䷀", "㈝", "￥"].map { String(repeating: $0, count: 130) }
            + random
    }()

    /// The same texts on every run.
    private static let random: [String] = {
        var state: UInt64 = 42
        func next(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(limit))
        }
        let signs = Array("abcdefghijklmnopqrstuvwxyzABCWM0123456789    //--..__=\"'$(){}[]|&;:,<>?!*@#%+\\~^`é—…数🍎")
        return (0..<400).map { index in
            (0..<(20 + next(400))).map { _ in
                let sign = signs[next(next(3) == 0 ? signs.count : 40)]
                return String(repeating: sign, count: sign == " " && index % 2 == 0 ? 1 + next(90) : 1)
            }.joined()
        } + (0..<300).map { _ in
            // Any sign there is, as the island writes it.
            AgentText.visible(String(String.UnicodeScalarView((0..<(10 + next(150))).compactMap { _ in UnicodeScalar(next(4) == 0 ? 0x1F300 + next(0x800) : next(0xFFFF)) })))
        }
    }()

    /// The buttons stand below as many rows as were counted, so a row too few would hide the last one.
    @Test(arguments: texts)
    func whatIsCountedHoldsWhatIsDrawn(text: String) throws {
        for request in [Self.command(text), Self.diff(text.components(separatedBy: "\n")), Self.tool(text.components(separatedBy: "\n")), .plan(text)] {
            let rows = try #require(AgentPeek.rowsNeeded(by: request, width: Self.width, most: 200))
            let height = NSHostingView(rootView: AgentReviewLines(request: request, scale: { $0 }).frame(width: Self.width)).fittingSize.height
            let isPlan = if case .plan = request { true } else { false }
            #expect(height <= Double(rows) * (isPlan ? AgentPeek.wordHeight : AgentPeek.lineHeight) + 1, "\(rows) rows")
        }
    }

    /// At the size it can shrink to, a question has no word too many for the pop-up or for the page beside its Send button.
    @Test(arguments: texts)
    func aQuestionThatIsAskedFits(text: String) {
        let question = AgentQuestion(text: text, options: [])
        guard question.rows <= AgentPeek.mostQuestionRows else { return }
        func height(_ size: Double, _ width: Double, _ weight: Font.Weight) -> Double {
            NSHostingView(rootView: Text(text).font(.system(size: size * AgentPeek.smallestQuestion, weight: weight)).fixedSize(horizontal: false, vertical: true).frame(width: width)).fittingSize.height
        }
        #expect(height(13, 185 + 2 * AgentPeek.wing - 2 * AgentPeek.inset, .medium) <= Double(question.rows) * 17 + 1)
        #expect(height(question.onPage.letters, 380, .semibold) <= question.onPage.height + 1)
    }

    /// An option of the narrowest page, with several sessions beside it and a mark before it, and one of the pop-up.
    @Test(arguments: texts)
    func anOptionThatIsAskedFits(text: String) {
        for label in [String(text.prefix(12)), String(text.prefix(30)), String(text.prefix(58))] where AgentPeek.holdsOption(label) {
            func height(_ lines: Int, _ width: Double) -> Double {
                NSHostingView(rootView: Text(label).font(.system(size: 12 * AgentPeek.smallestOption, weight: .semibold)).lineLimit(lines).fixedSize(horizontal: false, vertical: true).frame(width: width)).fittingSize.height
            }
            #expect(height(2, 170) == height(9, 170), "\(label)")
            #expect(height(1, 400) == height(9, 400), "\(label)")
        }
    }

    /// Every row of a request has words in it, whatever kinds of rows it has.
    @Test func eachRowIsDrawn() throws {
        var change = AgentToolCall(name: "Edit", subject: "a", stage: .diff(AgentDiff(path: "Sources/a.swift", added: 3, removed: 0, lines: ["one", "two", "three"].map { AgentDiffLine(.context, $0) })))
        change.details = ["replace_all: true", "Always covers: Edit"]
        var command = AgentToolCall(name: "Bash", subject: "x", stage: .command(AgentCommand("one\ntwo\nthree")))
        command.details = ["background: true", "Always covers: one"]
        for (call, rows) in [(change, 6), (command, 5)] {
            let request = AgentRequest.Subject.permission(call, warning: nil)
            #expect(AgentPeek.rowsNeeded(by: request, width: Self.width, most: 200) == rows)
            let view = NSHostingView(rootView: AgentReviewLines(request: request, scale: { $0 }).frame(width: Self.width).background(.black))
            view.frame = CGRect(x: 0, y: 0, width: Self.width, height: Double(rows) * AgentPeek.lineHeight)
            let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: picture)
            let scale = Double(picture.pixelsHigh) / view.bounds.height
            for row in 0..<rows {
                let lines = Int((Double(row) + 0.15) * AgentPeek.lineHeight * scale)..<Int((Double(row) + 0.85) * AgentPeek.lineHeight * scale)
                let hasInk = lines.contains { y in stride(from: 0, to: picture.pixelsWide, by: 1).contains { (picture.colorAt(x: $0, y: y)?.brightnessComponent ?? 0) > 0.3 } }
                #expect(hasInk, "row \(row) of \(call.name) is empty")
            }
        }
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
    }

    @Test func aLongRequestIsReadToItsEndWithoutClosingTheIsland() async throws {
        let island = PointedIsland()
        defer { island.close() }
        let key = AgentSessionKey(agent: .claude, id: "s")
        var session = AgentSession(key: key, project: "lilt", startedAt: Date())
        let text = (1...40).map { "echo \($0)" }.joined(separator: "\n") + "\nrm -rf old"
        session.requests = [AgentRequest(id: "r", subject: Self.command(text))]
        island.controller.send(.upsert(Activity(id: AgentLedger.activityID, source: AgentLedger.source, priority: .urgent,
                                                content: .agents(AgentBoard(sessions: [session], focus: key)), startedAt: Date()), alert: false))
        await island.pointer.settle(0.2)
        #expect(await !island.pointer.spoken().contains { $0.words == "Allow" }, "the closed island reads one phrase and not the command")
        await island.open()
        // On the page, as a hand that scrolls it is.
        island.controller.send(.pointerEntered)
        await island.pointer.settle(0.4)
        #expect(await island.pointer.spoken().contains { $0.words.contains("Scroll to read all of it") })
        let host = try #require(island.pointer.panel.contentView as? IslandHostView)
        let scroll = try #require(scrollViews(in: host).first { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 1 })
        let middle = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
        // Fingers up over the words read on, and over the header they still close the island.
        var trackpad = Trackpad(naturalScrolling: true)
        for event in try trackpad.gesture(x: 0, y: -12, steps: 8) { host.scrolled(event, at: middle) }
        #expect(island.controller.model.isExpanded)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView)
        await island.pointer.settle(0.3)
        let words = await island.pointer.spoken().map(\.words)
        #expect(words.contains { $0.contains("rm -rf old") }, "\(words)")
        for event in try trackpad.gesture(x: 0, y: -12, steps: 8) { host.scrolled(event, at: NSPoint(x: middle.x, y: host.bounds.maxY - 4)) }
        #expect(!island.controller.model.isExpanded)
    }
}
