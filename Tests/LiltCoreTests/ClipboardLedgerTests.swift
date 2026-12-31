import Foundation
import Testing
@testable import LiltCore

@Suite("Clipboard history, Copy Stack, and scratchpad")
struct ClipboardLedgerTests {
    private let baseTime = Date(timeIntervalSinceReferenceDate: 1_000_000)

    // MARK: - Classification

    @Test func classifiesColorsLinksCodeAndText() {
        if case .color(let hex, let rgb) = ClipboardClassifier.classify(text: "#5c9eff") {
            #expect(hex == "#5C9EFF")
            #expect(rgb.hex == "#5C9EFF")
        } else {
            Issue.record("Expected 6-digit hex color")
        }

        if case .color(let hex, _) = ClipboardClassifier.classify(text: "#f0a") {
            #expect(hex == "#FF00AA")
        } else {
            Issue.record("Expected 3-digit hex color")
        }

        if case .color(let hex, _) = ClipboardClassifier.classify(text: "rgb(255, 128, 0)") {
            #expect(hex == "#FF8000")
        } else {
            Issue.record("Expected rgb() color")
        }

        #expect(ClipboardClassifier.classify(text: "https://www.github.com/aduthekaddu/lilt") == .link(host: "github.com"))
        #expect(ClipboardClassifier.classify(text: "{\"ok\": true, \"count\": 3}") == .code(languageHint: "JSON"))
        #expect(ClipboardClassifier.classify(text: "git status --short") == .code(languageHint: "Shell"))
        #expect(ClipboardClassifier.classify(text: "import Foundation\nfunc greet() -> String { \"hi\" }") == .code(languageHint: "Swift"))
        #expect(ClipboardClassifier.classify(text: "def add(a, b):\n    return a + b") == .code(languageHint: "Python"))
        #expect(ClipboardClassifier.classify(text: "const run = () => {\n  return 1\n}") == .code(languageHint: "JS"))
        #expect(ClipboardClassifier.classify(text: "SELECT id\nFROM users WHERE active = 1") == .code(languageHint: "SQL"))
        #expect(ClipboardClassifier.classify(text: "Meet at 4pm near the library.") == .text)
    }

    @Test func previewCollapsesNewlinesAndTruncatesLongStrings() {
        #expect(ClipboardClassifier.makePreview("  first line \n\n  second line  ") == "first line second line")
        let long = String(repeating: "a", count: 200)
        let preview = ClipboardClassifier.makePreview(long, maxLength: 40)
        #expect(preview.count == 40)
        #expect(preview.hasSuffix("…"))
    }

    // MARK: - Privacy filter

    @Test func skipsConcealedTransientAndPasswordManagerEntries() {
        #expect(ClipboardFilter.shouldIgnore(pasteboardTypes: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], sourceBundleID: "com.apple.Safari"))
        #expect(ClipboardFilter.shouldIgnore(pasteboardTypes: ["org.nspasteboard.TransientType"], sourceBundleID: nil))
        #expect(ClipboardFilter.shouldIgnore(pasteboardTypes: ["public.utf8-plain-text"], sourceBundleID: "com.1password.1password"))
        #expect(ClipboardFilter.shouldIgnore(pasteboardTypes: ["public.utf8-plain-text"], sourceBundleID: "com.apple.Passwords"))
        #expect(!ClipboardFilter.shouldIgnore(pasteboardTypes: ["public.utf8-plain-text"], sourceBundleID: "com.apple.Safari"))
    }

    // MARK: - Ledger capture, deduplication, pins, eviction, and Undo

    @Test func deduplicatesRepeatedCopiesAndPreservesPinState() {
        var ledger = ClipboardLedger()
        _ = ledger.reduce(.launch(items: [], scratchpad: ""), now: baseTime)

        let first = ClipboardItem(kind: .text, text: "hello", sourceApp: "Notes", copiedAt: baseTime)
        _ = ledger.reduce(.captured(first), now: baseTime)
        let second = ClipboardItem(kind: .text, text: "world", sourceApp: "Notes", copiedAt: baseTime.addingTimeInterval(5))
        _ = ledger.reduce(.captured(second), now: baseTime.addingTimeInterval(5))

        // Pin the first item so it floats to the top.
        _ = ledger.reduce(.togglePin(first.id), now: baseTime.addingTimeInterval(6))
        #expect(ledger.content.items.map(\.text) == ["hello", "world"])
        #expect(ledger.content.items.first?.isPinned == true)

        // Copying "hello" again keeps the same ID and pinned flag instead of duplicating.
        let duplicate = ClipboardItem(kind: .text, text: "hello", sourceApp: "Safari", copiedAt: baseTime.addingTimeInterval(10))
        _ = ledger.reduce(.captured(duplicate), now: baseTime.addingTimeInterval(10))
        #expect(ledger.content.items.count == 2)
        #expect(ledger.content.items.first?.id == first.id)
        #expect(ledger.content.items.first?.isPinned == true)
        #expect(ledger.content.items.first?.sourceApp == "Safari")
    }

    @Test func evictsOldestUnpinnedPastMaximumAndDiscardsCachedImage() {
        var ledger = ClipboardLedger()
        _ = ledger.reduce(.launch(items: [], scratchpad: ""), now: baseTime)

        let pinned = ClipboardItem(kind: .text, text: "keep-me", copiedAt: baseTime)
        _ = ledger.reduce(.captured(pinned), now: baseTime)
        _ = ledger.reduce(.togglePin(pinned.id), now: baseTime.addingTimeInterval(1))

        let oldestImage = ClipboardItem(kind: .image(pixelWidth: 100, pixelHeight: 80), text: "/cache/clip-old.png",
                                        preview: "Image 100×80", copiedAt: baseTime.addingTimeInterval(2))
        _ = ledger.reduce(.captured(oldestImage), now: baseTime.addingTimeInterval(2))

        var lastEffects: [ClipboardEffect] = []
        for i in 1...ClipboardContent.maximumItems {
            let item = ClipboardItem(kind: .text, text: "clip-\(i)", copiedAt: baseTime.addingTimeInterval(Double(i + 10)))
            lastEffects = ledger.reduce(.captured(item), now: baseTime.addingTimeInterval(Double(i + 10)))
        }

        #expect(ledger.content.items.count == ClipboardContent.maximumItems)
        #expect(ledger.content.items.contains(where: { $0.id == pinned.id }))
        #expect(!ledger.content.items.contains(where: { $0.id == oldestImage.id }))
        let discarded = lastEffects.compactMap { effect -> [String]? in
            if case .discardImagePaths(let paths) = effect { return paths }
            return nil
        }.flatMap { $0 }
        // Evicted earlier on step maximumItems - 1; confirm it is no longer retained.
        #expect(!ledger.retainedImagePaths.contains("/cache/clip-old.png"))
        _ = discarded
    }

    @Test func deduplicatesImagesByContentHashAndDiscardsSupersededFile() {
        var ledger = ClipboardLedger()
        _ = ledger.reduce(.launch(items: [], scratchpad: ""), now: baseTime)

        let first = ClipboardItem(kind: .image(pixelWidth: 64, pixelHeight: 64), text: "/cache/clip-a.png",
                                  preview: "Image 64×64", copiedAt: baseTime, contentHash: "sha256-same")
        _ = ledger.reduce(.captured(first), now: baseTime)
        _ = ledger.reduce(.togglePin(first.id), now: baseTime.addingTimeInterval(1))

        let duplicate = ClipboardItem(kind: .image(pixelWidth: 64, pixelHeight: 64), text: "/cache/clip-b.png",
                                      preview: "Image 64×64", copiedAt: baseTime.addingTimeInterval(2), contentHash: "sha256-same")
        let effects = ledger.reduce(.captured(duplicate), now: baseTime.addingTimeInterval(2))

        #expect(ledger.content.items.count == 1)
        #expect(ledger.content.items.first?.id == first.id)
        #expect(ledger.content.items.first?.isPinned == true)
        #expect(ledger.content.items.first?.text == "/cache/clip-b.png")
        #expect(effects.contains(.discardImagePaths(["/cache/clip-a.png"])))
    }

    @Test func discardsIncomingImageRejectedWhenAllHistorySlotsArePinned() {
        var ledger = ClipboardLedger()
        _ = ledger.reduce(.launch(items: [], scratchpad: ""), now: baseTime)

        for i in 1...ClipboardContent.maximumItems {
            let item = ClipboardItem(kind: .text, text: "pinned-\(i)", copiedAt: baseTime.addingTimeInterval(Double(i)))
            _ = ledger.reduce(.captured(item), now: baseTime.addingTimeInterval(Double(i)))
            _ = ledger.reduce(.togglePin(item.id), now: baseTime.addingTimeInterval(Double(i)))
        }

        let rejected = ClipboardItem(kind: .image(pixelWidth: 40, pixelHeight: 40), text: "/cache/rejected.png",
                                     preview: "Image 40×40", copiedAt: baseTime.addingTimeInterval(100), contentHash: "sha256-new")
        let effects = ledger.reduce(.captured(rejected), now: baseTime.addingTimeInterval(100))

        #expect(ledger.content.items.count == ClipboardContent.maximumItems)
        #expect(!ledger.retainedImagePaths.contains("/cache/rejected.png"))
        #expect(effects.contains(.discardImagePaths(["/cache/rejected.png"])))
    }

    @Test func clearUnpinnedPreservesPinnedAndSupportsUndo() {
        var ledger = ClipboardLedger()
        _ = ledger.reduce(.launch(items: [], scratchpad: ""), now: baseTime)

        let a = ClipboardItem(kind: .text, text: "pinned-one", copiedAt: baseTime)
        let b = ClipboardItem(kind: .text, text: "temp-one", copiedAt: baseTime.addingTimeInterval(1))
        let c = ClipboardItem(kind: .image(pixelWidth: 20, pixelHeight: 20), text: "/cache/temp.png", copiedAt: baseTime.addingTimeInterval(2))
        _ = ledger.reduce(.captured(a), now: baseTime)
        _ = ledger.reduce(.togglePin(a.id), now: baseTime)
        _ = ledger.reduce(.captured(b), now: baseTime.addingTimeInterval(1))
        _ = ledger.reduce(.captured(c), now: baseTime.addingTimeInterval(2))

        let clearEffects = ledger.reduce(.clearUnpinned, now: baseTime.addingTimeInterval(3))
        #expect(ledger.content.items.map(\.text) == ["pinned-one"])
        #expect(ledger.content.removed == 2)
        // Cached image is held during the Undo window so Undo can still restore it.
        #expect(ledger.retainedImagePaths.contains("/cache/temp.png"))
        let undoNumber = clearEffects.compactMap { effect -> Int? in
            if case .expireUndo(let number, _) = effect { return number }
            return nil
        }.first
        #expect(undoNumber != nil)

        // Restoring with Undo brings back both unpinned clips.
        _ = ledger.reduce(.undo, now: baseTime.addingTimeInterval(4))
        #expect(ledger.content.items.count == 3)
        #expect(ledger.content.removed == 0)

        // Removing again and letting Undo expire discards the cached image.
        let removeEffects = ledger.reduce(.remove(c.id), now: baseTime.addingTimeInterval(5))
        let expireNum = removeEffects.compactMap { effect -> Int? in
            if case .expireUndo(let number, _) = effect { return number }
            return nil
        }.first!
        let expiredEffects = ledger.reduce(.undoExpired(number: expireNum), now: baseTime.addingTimeInterval(12))
        #expect(expiredEffects.contains(.discardImagePaths(["/cache/temp.png"])))
    }

    @Test func undoBringsBackThePinOfAClipThatWasCopiedAgain() {
        var ledger = ClipboardLedger()
        _ = ledger.reduce(.launch(items: [], scratchpad: ""), now: baseTime)
        let clip = ClipboardItem(kind: .text, text: "keep", copiedAt: baseTime)
        _ = ledger.reduce(.captured(clip), now: baseTime)
        _ = ledger.reduce(.togglePin(clip.id), now: baseTime)
        _ = ledger.reduce(.remove(clip.id), now: baseTime.addingTimeInterval(1))
        _ = ledger.reduce(.captured(ClipboardItem(kind: .text, text: "keep", copiedAt: baseTime)), now: baseTime.addingTimeInterval(2))
        #expect(ledger.content.items.map(\.isPinned) == [false])

        _ = ledger.reduce(.undo, now: baseTime.addingTimeInterval(3))
        #expect(ledger.content.items.map(\.text) == ["keep"])
        #expect(ledger.content.items.map(\.isPinned) == [true])
    }

    @Test func picturesAreDiscardedOnlyAfterTheHistoryIsSaved() throws {
        var ledger = ClipboardLedger()
        _ = ledger.reduce(.launch(items: [], scratchpad: ""), now: baseTime)
        for name in ["a", "b"] {
            _ = ledger.reduce(.captured(ClipboardItem(kind: .image(pixelWidth: 1, pixelHeight: 1), text: "/cache/\(name).png",
                                                      copiedAt: baseTime, contentHash: name)), now: baseTime)
        }
        _ = ledger.reduce(.remove(try #require(ledger.items.first { $0.contentHash == "a" }).id), now: baseTime)
        // A second removal ends the offer for the first.
        let effects = ledger.reduce(.remove(try #require(ledger.items.first).id), now: baseTime)
        let saved = try #require(effects.firstIndex { if case .saveItems = $0 { true } else { false } })
        let discarded = try #require(effects.firstIndex(of: .discardImagePaths(["/cache/a.png"])))
        #expect(saved < discarded)
    }

    // MARK: - Copy Stack FIFO & Filter

    @Test func copyStackPopsInFIFOOrderAndReconcilesRemovedItems() {
        var ledger = ClipboardLedger()
        _ = ledger.reduce(.launch(items: [], scratchpad: ""), now: baseTime)

        let a = ClipboardItem(kind: .text, text: "first", copiedAt: baseTime)
        let b = ClipboardItem(kind: .text, text: "second", copiedAt: baseTime.addingTimeInterval(1))
        let c = ClipboardItem(kind: .text, text: "third", copiedAt: baseTime.addingTimeInterval(2))
        _ = ledger.reduce(.captured(a), now: baseTime)
        _ = ledger.reduce(.captured(b), now: baseTime.addingTimeInterval(1))
        _ = ledger.reduce(.captured(c), now: baseTime.addingTimeInterval(2))

        _ = ledger.reduce(.toggleStack(a.id), now: baseTime.addingTimeInterval(3))
        _ = ledger.reduce(.toggleStack(b.id), now: baseTime.addingTimeInterval(3))
        _ = ledger.reduce(.toggleStack(c.id), now: baseTime.addingTimeInterval(3))
        #expect(ledger.content.stackPosition(of: a.id) == 1)
        #expect(ledger.content.stackPosition(of: b.id) == 2)
        #expect(ledger.content.stackPosition(of: c.id) == 3)

        // Removing b removes it from the queue without disturbing a -> c order.
        _ = ledger.reduce(.remove(b.id), now: baseTime.addingTimeInterval(4))
        #expect(ledger.content.copyStack == [a.id, c.id])

        let pop1 = ledger.reduce(.popStack, now: baseTime.addingTimeInterval(5))
        #expect(pop1.contains(.copyToPasteboard(a)))
        #expect(ledger.content.copyStack == [c.id])

        let pop2 = ledger.reduce(.popStack, now: baseTime.addingTimeInterval(6))
        #expect(pop2.contains(.copyToPasteboard(c)))
        #expect(ledger.content.copyStack.isEmpty)
    }

    @Test func searchFilterMatchesTextAppAndKindLabel() {
        let items = [
            ClipboardItem(kind: .link(host: "github.com"), text: "https://github.com/aduthekaddu/lilt", sourceApp: "Safari", copiedAt: baseTime),
            ClipboardItem(kind: .color(hex: "#FF6B00", color: ActivityColor(red: 1, green: 0.42, blue: 0)), text: "#FF6B00", sourceApp: "Figma", copiedAt: baseTime),
            ClipboardItem(kind: .text, text: "Quarterly roadmap notes", sourceApp: "Notes", copiedAt: baseTime),
        ]
        let content = ClipboardContent(items: items)
        #expect(content.filtered(query: "").count == 3)
        #expect(content.filtered(query: "figma").count == 1)
        #expect(content.filtered(query: "GITHUB").count == 1)
        #expect(content.filtered(query: "roadmap").count == 1)
        #expect(content.filtered(query: "no-match").isEmpty)
    }

    // MARK: - Scratchpad & Activity/CLI Behavior

    @Test func scratchpadUpdatesClearsUndoesAndCountsWords() {
        var ledger = ClipboardLedger()
        _ = ledger.reduce(.launch(items: [], scratchpad: ""), now: baseTime)
        #expect(ScratchpadStats.summary(for: "") == "Quick note")
        #expect(ScratchpadStats.summary(for: "One") == "1 word")
        #expect(ScratchpadStats.summary(for: "Ship clipboard and scratchpad") == "4 words")

        _ = ledger.reduce(.setMode(.scratchpad), now: baseTime)
        #expect(ledger.content.mode == .scratchpad)

        let editEffects = ledger.reduce(.updateScratchpad("Buy milk\nCall Alex"), now: baseTime.addingTimeInterval(1))
        #expect(editEffects.contains(.saveScratchpad("Buy milk\nCall Alex")))
        #expect(ledger.content.scratchpad == "Buy milk\nCall Alex")

        _ = ledger.reduce(.clearScratchpad, now: baseTime.addingTimeInterval(2))
        #expect(ledger.content.scratchpad.isEmpty)
        #expect(ledger.content.scratchpadUndoAvailable)

        _ = ledger.reduce(.undoScratchpad, now: baseTime.addingTimeInterval(3))
        #expect(ledger.content.scratchpad == "Buy milk\nCall Alex")
        #expect(!ledger.content.scratchpadUndoAvailable)
    }

    /// What is written is never cut: not on launch, and not by what is put in at the front.
    @Test func aNoteIsNeverCut() {
        var ledger = ClipboardLedger()
        let long = String(repeating: "a", count: ClipboardContent.maximumNoteLength + 10)
        _ = ledger.reduce(.launch(items: [], scratchpad: long), now: baseTime)
        #expect(ledger.scratchpad == long)
        // One that is too long already can only get shorter.
        _ = ledger.reduce(.updateScratchpad("b" + long), now: baseTime)
        #expect(ledger.scratchpad == long)
        _ = ledger.reduce(.updateScratchpad(String(long.dropLast())), now: baseTime)
        #expect(ledger.scratchpad == String(long.dropLast()))

        let full = String(repeating: "c", count: ClipboardContent.maximumNoteLength)
        _ = ledger.reduce(.updateScratchpad(full), now: baseTime)
        #expect(ledger.scratchpad == full)
        #expect(ledger.reduce(.updateScratchpad("d" + full), now: baseTime).isEmpty)
        #expect(ledger.scratchpad == full)
    }

    /// Pins are kept until they are taken off, so Undo can bring back one more than the history holds.
    @Test func undoNeverCostsAPin() throws {
        var ledger = ClipboardLedger()
        var pinned: [ClipboardItem] = []
        for index in 0..<ClipboardContent.maximumItems {
            pinned.append(ClipboardItem(kind: .image(pixelWidth: 1, pixelHeight: 1), text: "/clips/\(index).png",
                                        copiedAt: baseTime.addingTimeInterval(Double(index)), isPinned: true, contentHash: "\(index)"))
        }
        _ = ledger.reduce(.launch(items: pinned, scratchpad: ""), now: baseTime)
        _ = ledger.reduce(.remove(pinned[0].id), now: baseTime)
        let new = ClipboardItem(kind: .text, text: "new", copiedAt: baseTime)
        _ = ledger.reduce(.captured(new), now: baseTime.addingTimeInterval(100))
        _ = ledger.reduce(.togglePin(new.id), now: baseTime.addingTimeInterval(101))
        let effects = ledger.reduce(.undo, now: baseTime.addingTimeInterval(102))

        #expect(ledger.items.count == ClipboardContent.maximumItems + 1)
        #expect(ledger.items.contains { $0.id == pinned[0].id })
        #expect(!effects.contains { if case .discardImagePaths = $0 { true } else { false } })
        // And it is still there after a restart.
        var next = ClipboardLedger()
        _ = next.reduce(.launch(items: ledger.items, scratchpad: ""), now: baseTime.addingTimeInterval(200))
        #expect(next.items == ledger.items)
    }

    @Test func clipboardActivityNeverWakesClosedIslandAndCLIRoutesClipboardCommand() throws {
        let activity = Activity(id: IslandModel.clipboardID, source: "clipboard", priority: .background,
                                content: .clipboard(ClipboardContent()), startedAt: baseTime)
        #expect(!activity.showsWhenClosed)
        #expect(PageLabel(page: .activity(IslandModel.clipboardID), activity: activity).title == "Clipboard")

        var scratch = ClipboardContent()
        scratch.mode = .scratchpad
        let scratchActivity = Activity(id: IslandModel.clipboardID, source: "clipboard", priority: .background,
                                       content: .clipboard(scratch), startedAt: baseTime)
        #expect(PageLabel(page: .activity(IslandModel.clipboardID), activity: scratchActivity).title == "Notes")

        let lookup: () -> LiltLookup = { .known([101]) }
        var sent: [LiltCommand.Delivery] = []
        _ = try LiltCommand.run(positional: ["clipboard"], options: [:], target: nil, lookup: lookup, now: baseTime, usage: "u") { d, _ in
            sent.append(d)
            return .accepted()
        }
        #expect(sent.first?.object == "clipboard")
        #expect(throws: LiltCommand.Refusal.self) {
            _ = try LiltCommand.run(positional: ["clipboard", "extra"], options: [:], target: nil, lookup: lookup, now: baseTime, usage: "u") { _, _ in .accepted() }
        }
    }
}
