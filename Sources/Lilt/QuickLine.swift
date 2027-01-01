import AppKit
import LiltCore
import Observation

/// The field on the island that the line is typed into.
@MainActor
protocol QuickLineTyping: AnyObject {
    /// Shows a line that Lilt wrote, with the caret at its end.
    func show(_ text: String)
    func takeKeys()
}

/// The line that is being typed, and every way to understand it. It reads only when a key was pressed: with the line
/// closed, and with it open and nobody typing, nothing runs. What Return does is the `QuickLineSource`'s.
@MainActor @Observable
final class QuickLine {
    private(set) var typing = LineTyping()
    /// The likeliest first.
    private(set) var readings: [LineReading] = []
    /// The reading that Return takes.
    private(set) var choice = 0
    /// Counts what Return could not do, so the answer can shake its head.
    private(set) var refusals = 0
    /// The user's snippets and commands, and the tape.
    private(set) var book = LineBook()
    /// An edit that did not fit leaves the book alone. A failed write leaves it open for another try.
    enum BookError: String {
        case tooLarge = "That change would make the book too large."
        case unsaved = "Could not save changes. They will be lost when Lilt quits."
    }
    var bookError: BookError?
    /// What Undo would take back.
    private(set) var undoName: String?
    /// The user's commands that still run, for as long as there is one to stop.
    private(set) var runs: [LineContext.Run] = []
    /// The line was closed with these words on it, and nothing was typed since.
    private(set) var isKept = false

    /// What Lilt writes on the line is in the field at once, before the next key. Two quick keys can come without a pause
    /// in which SwiftUI would draw.
    @ObservationIgnored weak var field: QuickLineTyping?
    /// The user opened the line to type, and its field is still on its way.
    @ObservationIgnored private(set) var wantsKeys = false

    /// A sum that "=" has closed: the line shows its answer and goes on from there, as on a calculator.
    @ObservationIgnored private var closed: (entry: LineBook.Entry, text: String)?
    /// Where the arrow keys are on the tape, and what was on the line before.
    @ObservationIgnored private var rewind: Int?
    @ObservationIgnored private var leftAt: Date?
    /// How long a line that was closed is kept: long enough for a click beside the island, not for a surprise.
    private static let draftDuration: TimeInterval = 60

    /// Everything a line can be about, at this moment.
    @ObservationIgnored var gather: () -> LineContext = { LineContext(now: Date(), calendar: .current) }
    /// Does it. Nil when it is done, or else the words that say why not.
    @ObservationIgnored var perform: (LineReading, LineAct) -> String? = { _, _ in nil }
    /// The answer is kept on the tape.
    @ObservationIgnored var remember: (LineBook.Entry) -> Void = { _ in }
    /// The line has opened: time to look which apps there are.
    @ObservationIgnored var opened: () -> Void = {}

    var text: String { typing.text }
    var chosen: LineReading? { readings.indices.contains(choice) ? readings[choice] : nil }
    /// The other readings, in their order.
    var others: [(index: Int, reading: LineReading)] { readings.indices.filter { $0 != choice }.map { ($0, readings[$0]) } }
    /// The line already says this, so there is no need to say it again below.
    func says(_ words: String) -> Bool {
        func plain(_ text: String) -> String { text.filter { !$0.isWhitespace }.lowercased() }
        return plain(text).contains(plain(words))
    }

    /// The end of the word being typed.
    var ghost: String { LineReader.ghost(for: text, chosen) }

    /// Newest first.
    var tape: [LineBook.Entry] { book.tape }

    func show(_ book: LineBook) { if self.book != book { self.book = book } }
    func show(undoName: String?) { if self.undoName != undoName { self.undoName = undoName } }
    func show(_ runs: [LineContext.Run]) {
        guard self.runs != runs else { return }
        self.runs = runs
        // What is typed can be about one of them.
        if !text.isEmpty { readAgain() }
    }

    // MARK: Opening and closing

    func open(now: Date = Date()) {
        if let leftAt, now.timeIntervalSince(leftAt) > Self.draftDuration || now < leftAt { clear() }
        isKept = leftAt != nil && !text.isEmpty
        leftAt = nil
        opened()
        read()
    }

    func close(now: Date = Date()) {
        leftAt = now
        rewind = nil
    }

    /// The user opened the line to type.
    func takeKeys() {
        wantsKeys = true
        field?.takeKeys()
    }

    /// The field has the keys, or the island gave them back.
    func settleKeys() { wantsKeys = false }

    // MARK: Typing

    /// The field reads `new` now.
    func type(_ new: String, isComposing: Bool = false, isPasted: Bool = false) {
        guard new != text else { return }
        rewind = nil
        isKept = false
        let old = text, sum = chosen
        if let closed, new.count == closed.text.count + 1, new.hasPrefix(closed.text), let key = new.last, key.isNumber {
            // The next sum, not more digits on this one.
            self.closed = nil
            return write(String(key))
        }
        typing.type(new, isComposing: isComposing, isPasted: isPasted)
        // "=" closes the sum.
        if new == old + "=", let sum, sum.state == .ready, sum.kind == .sum || sum.kind == .unit, case .copy(let digits, let shown) = sum.act {
            let entry = LineBook.Entry(line: old, answer: shown, copied: digits)
            remember(entry)
            // $40, 8 km and 25% go on as they are, and a plain number without its groups.
            let isPlain = digits.contains("e") || !shown.contains { $0.isLetter || $0 == "%" || $0.isCurrencySymbol }
            closed = (entry, isPlain ? digits : shown)
            return write(isPlain ? digits : shown)
        }
        read()
    }

    private func write(_ line: String, isForeign: Bool = false) {
        isKept = false
        typing.put(line, isForeign: isForeign)
        field?.show(line)
        read()
    }

    func clear() {
        closed = nil
        rewind = nil
        write("")
    }

    /// One of the examples was pressed.
    func tryOut(_ example: String) {
        write(example)
        takeKeys()
    }

    /// The apps or anything else a line can be about has changed. What was chosen stays chosen.
    func readAgain() {
        let old = chosen
        read()
        if let index = old.flatMap(readings.firstIndex(of:)) { choice = index }
    }

    private func read() {
        if closed?.text != text { closed = nil }
        var found = LineReader.read(text, in: gather())
        if let entry = closed?.entry {
            // The answer is on the line already, so what stands after it is the sum it came from.
            found.insert(LineReading(.sum, entry.line, verb: "Copy", act: entry.reading.act, isGuess: true), at: 0)
        }
        // While a word is being finished the readings can stay the same, and then the choice does too.
        guard found != readings else { return }
        readings = found
        choice = 0
    }

    // MARK: Keys

    /// Tab: finishes the word, or else goes to the next reading.
    func tab() {
        guard !ghost.isEmpty else { return choose(forward: true) }
        // An app and a page can have any name, also that of a command.
        write(text + ghost, isForeign: chosen?.kind == .app || chosen?.kind == .page)
    }

    func choose(forward: Bool) {
        guard readings.count > 1 else { return }
        choice = (choice + (forward ? 1 : -1) + readings.count) % readings.count
    }

    func choose(_ index: Int) {
        guard readings.indices.contains(index) else { return }
        choice = index
    }

    /// The up and down keys: back through the tape from an empty line, and through the readings from any other.
    func arrow(up: Bool) {
        guard text.isEmpty || rewind != nil else { return choose(forward: !up) }
        let next = (rewind ?? -1) + (up ? 1 : -1)
        guard next < tape.count else { return }
        guard next >= 0 else { return clear() }
        write(tape[next].line, isForeign: true)
        rewind = next
    }

    /// Return. With `whole`, an answer is copied as it is shown, with its unit.
    func accept(whole: Bool = false) {
        guard let shown = chosen, shown.state == .ready else { return refuse() }
        // "at 5pm" was so many minutes away when it was typed, and is fewer now.
        read()
        let fresh = readings.first { $0 == shown } ?? readings.first { $0.kind == shown.kind && ($0.answer == shown.answer || $0.act.isLater(than: shown.act)) }
        if let index = fresh.flatMap(readings.firstIndex(of:)) { choice = index }
        switch shown.act {
        case .startTimer, .focus, .stayAwake:
            guard let fresh else { return refuse() }
            take(fresh, fresh.act)
        case .copy(_, let words):
            take(shown, whole ? .copy(words, shown: words) : shown.act)
        default:
            // A command edited in Settings or a timer paused elsewhere: the line shows what is so now, and the next Return takes that.
            guard fresh?.act == shown.act else { return refuse() }
            take(shown, shown.act)
        }
    }

    /// A pill was pressed.
    func accept(_ index: Int) {
        choose(index)
        accept()
    }

    /// An answer on the tape was pressed.
    func copy(_ entry: LineBook.Entry) { take(entry.reading, entry.reading.act) }

    func undo() { take(LineReading(.undo, "Undo", act: .undo), .undo) }

    func stop(_ run: LineContext.Run) { take(run.stopping, run.stopping.act) }

    private func take(_ reading: LineReading, _ act: LineAct) {
        if case .complete(let line) = act { return write(line) }
        let typed = text
        if let reason = perform(reading, act) {
            readings.insert(LineReading(reading.kind, reason, state: .refused), at: 0)
            choice = 0
            return refuse()
        }
        if case .copy(let copied, let shown) = act, reading.kind != .colour, !typed.isEmpty, closed == nil {
            remember(LineBook.Entry(line: typed, answer: shown, copied: copied))
        }
        clear()
    }

    private func refuse() { refusals += 1 }
}

extension LineBook.Entry {
    /// The answer, ready to be copied again.
    var reading: LineReading {
        LineReading(.sum, answer, reading: line, verb: "Copy", act: .copy(copied, shown: answer))
    }
}

/// The apps on this Mac. Their folders are listed when the line opens and nothing watches them meanwhile.
final class LineApps: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.lilt.quick-line-apps", qos: .userInitiated)
    private let folders: [URL]

    static let systemFolders: [URL] = [
        "/Applications", "/System/Applications", "/System/Applications/Utilities", "/System/Cryptexes/App/System/Applications",
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path,
    ].map { URL(fileURLWithPath: $0, isDirectory: true) }

    init(folders: [URL] = systemFolders) { self.folders = folders }

    /// Lists them off the main thread, and hands them over on it.
    func list(_ done: @escaping @MainActor ([LineContext.Place]) -> Void) {
        queue.async { [folders] in
            let apps = Self.apps(in: folders)
            DispatchQueue.main.async { MainActor.assumeIsolated { done(apps) } }
        }
    }

    /// The apps in these folders and in the folders right inside them, each name once.
    static func apps(in folders: [URL]) -> [LineContext.Place] {
        var places: [LineContext.Place] = [], names = Set<String>()
        func add(_ url: URL) {
            let name = FileManager.default.displayName(atPath: url.path).replacing(#/\.app$/#, with: "")
            if names.insert(name.lowercased()).inserted { places.append(.init(name: name, path: url.path)) }
        }
        for folder in folders {
            for item in contents(folder) {
                if item.pathExtension == "app" {
                    add(item)
                } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    contents(item).filter { $0.pathExtension == "app" }.forEach(add)
                }
            }
        }
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        if folders.contains(where: { $0.path == "/Applications" }), FileManager.default.fileExists(atPath: finder.path) { add(finder) }
        return places
    }

    private static func contents(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
