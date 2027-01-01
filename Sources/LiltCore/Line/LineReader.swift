import Foundation

/// Understands one typed line. Nothing here acts, waits or looks anything up: the same line in the same context always
/// reads the same way.
public enum LineReader {
    public static let maximumReadings = 6
    /// The longest timer, as for one typed on Home.
    static let longestTimer: TimeInterval = 86_400

    /// Every way to understand `line`, the likeliest first.
    public static func read(_ line: String, in context: LineContext) -> [LineReading] {
        // A long paste gets no action, even if its first few words would start a timer.
        guard line.utf8.count <= 4096 else { return [LineReading(.hint, "The line is too long", state: .refused)] }
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return [] }
        let reader = LineWords(line: line, context: context)
        var found: [(weight: Int, reading: LineReading)] = []
        for (weight, readings) in reader.all { found += readings.map { (weight, $0) } }
        // A line with a sure answer is no note, and neither is one word that names something.
        let isOneWord = reader.words.count == 1
        if found.contains(where: { ($0.weight >= 800 || isOneWord) && $0.reading.state == .ready && !$0.reading.isGuess }) {
            found.removeAll { $0.reading.isGuess && [.note, .clip].contains($0.reading.kind) }
        }
        // A stable sort: of two that fit as well, the one found first stays first.
        let sorted = found.enumerated().sorted { ($0.element.weight, $1.offset) > ($1.element.weight, $0.offset) }.map(\.element.reading)
        var unique: [LineReading] = []
        for reading in sorted where !unique.contains(where: { $0.answer == reading.answer && $0.act == reading.act }) { unique.append(reading) }
        return Array(unique.prefix(maximumReadings))
    }

    /// The start of a longer text, without its line breaks.
    public static func oneLine(_ text: String) -> String {
        let line = text.prefix(200).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.count > 200 ? line + "…" : line
    }

    /// The end of the word being typed, to stand after it in grey.
    public static func ghost(for line: String, _ reading: LineReading?) -> String {
        guard let whole = reading?.completes, whole.count > line.count, whole.lowercased().hasPrefix(line.lowercased()) else { return "" }
        return String(whole.dropFirst(line.count))
    }

    /// What an empty line shows it can do, each a line to try.
    public static let examples = ["18% of 240", "15m tea", "5 km in miles", "3pm in Tokyo", "stay awake 1h"]

    /// What an example does, which is the same everywhere and always.
    public static func sample(_ example: String) -> LineReading {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = .gmt
        return read(example, in: LineContext(now: Date(timeIntervalSince1970: 0), calendar: calendar, numbers: LineNumbers())).first ?? LineReading(.hint, example)
    }
}

/// One line, and the ways to read it.
private struct LineWords {
    let line: String
    let context: LineContext
    let typed: [String]
    let words: [String]
    let numbers: LineNumbers
    let moment: LineMoment

    init(line: String, context: LineContext) {
        self.line = line
        self.context = context
        typed = line.split(whereSeparator: \.isWhitespace).map(String.init)
        words = typed.map { $0.lowercased() }
        numbers = context.numbers
        moment = context.moment
    }

    /// Readings with how likely each is. What the user named or asked for in so many words comes before what merely fits.
    var all: [(Int, [LineReading])] {
        var result: [(Int, [LineReading])] = []
        result.append((1000, undo))
        result += own
        result.append((900, notes + snippetToSave + focus + awake + stops + timerActs + media))
        let timers = self.timers
        result.append((timers.isSure ? 850 : 650, timers.readings))
        let moments = self.moments
        result.append((840, moments))
        // 12/3/2027 and 2026-12-25 are days and nothing to divide or take away.
        if words.count > 1 || !moments.contains(where: { $0.kind == .date }) { result += sums }
        result.append((800, colour))
        result += places
        result.append((900, clips))
        result.append((300, hints))
        result.append((100, plainNote))
        result.append((90, clipSearch))
        return result
    }

    /// The words after `starts`, as typed, or nil if the line does not begin with any of them. "note" begins "note milk", not "notebook".
    private func rest(after starts: [String]) -> [String]? {
        for start in starts {
            let start = start.split(separator: " ").map(String.init)
            if words.starts(with: start) { return Array(typed.dropFirst(start.count)) }
        }
        return nil
    }

    // MARK: Undo

    private var undo: [LineReading] {
        guard words == ["undo"], let what = context.undo else { return [] }
        return [LineReading(.undo, "Undo \(what)", verb: "Undo", act: .undo)]
    }

    // MARK: Snippets and commands

    /// The user's own snippets and commands, by name.
    private var own: [(Int, [LineReading])] {
        let plain = LineNames.plain(line)
        var result: [(Int, [LineReading])] = []
        for snippet in context.snippets {
            guard let fit = LineNames.fit(plain, LineNames.plain(snippet.name)) else { continue }
            // The whole name of an app or a page comes first, and the text is shown once its own name is there.
            result.append((fit == 100 ? 950 : min(599, 560 + fit), [
                LineReading(.snippet, fit == 100 ? LineReader.oneLine(snippet.text) : "Copy \(snippet.name)", reading: "Snippet \(snippet.name)", verb: "Copy",
                            act: .copySnippet(snippet), completes: snippet.name),
            ]))
        }
        var matches: [(length: Int, reading: LineReading)] = []
        for command in context.commands {
            let name = command.name.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
            guard !name.isEmpty, words.starts(with: name) else {
                // A part of the name finishes it. Only the whole of it runs something.
                if context.mayRunCommands, let fit = LineNames.fit(plain, LineNames.plain(command.name)) {
                    result.append((min(599, 550 + fit), [
                        LineReading(.command, "Run \(command.name)", reading: command.shown(with: []), verb: "Go On", act: .complete(command.name + " "), completes: command.name),
                    ]))
                }
                continue
            }
            let after = Array(typed.dropFirst(name.count))
            let reading = if !context.mayRunCommands {
                LineReading(.command, "Not from pasted text", reading: "Type \(command.name) yourself to run it", state: .refused)
            } else if !after.isEmpty, !command.takesWords {
                LineReading(.command, "It takes no words", reading: "Put \"$@\" where they go, in Settings > Quick Line", state: .refused)
            } else if after.isEmpty, command.needsWords {
                LineReading(.command, "Run \(command.name)", reading: "Then the word that it needs", state: .partial)
            } else {
                LineReading(.command, "Run \(command.name)", reading: command.shown(with: after), verb: "Run", act: .run(command, words: after), completes: command.name)
            }
            matches.append((name.count, reading))
        }
        // "build preview" names that command before it means "build" with an argument.
        result.append((945, matches.sorted { $0.length > $1.length }.map(\.reading)))
        return result
    }

    /// "snippet sig: Best, Ada" keeps the text under the name.
    private var snippetToSave: [LineReading] {
        guard let rest = rest(after: ["snippet", "save snippet", "new snippet"]), !rest.isEmpty else { return [] }
        let after = line.drop { !$0.isWhitespace }
        guard let mark = after.firstIndex(where: { $0 == ":" || $0 == "=" }) else {
            return [LineReading(.snippet, "Save “\(rest.joined(separator: " "))”", reading: "Then a colon and the text", state: .partial)]
        }
        var name = after[..<mark].trimmingCharacters(in: .whitespaces)
        for word in ["snippet "] where name.lowercased().hasPrefix(word) { name = String(name.dropFirst(word.count)) }
        let text = after[after.index(after: mark)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 40 else { return [] }
        guard !text.isEmpty else { return [LineReading(.snippet, "Save “\(name)”", reading: "Then the text to keep", state: .partial)] }
        let snippet = LineSnippet(name: name, text: text), old = context.snippets.first { $0.id == snippet.id }
        return [LineReading(.snippet, "\(old == nil ? "Save" : "Replace") “\(name)”", reading: LineReader.oneLine(old == nil ? text : "Now: \(old!.text)"),
                            verb: old == nil ? "Save" : "Replace", act: .saveSnippet(snippet))]
    }

    // MARK: Notes

    private var notes: [LineReading] {
        guard let rest = rest(after: ["note", "note:", "jot", "todo", "todo:", "remember"]), !rest.isEmpty else { return [] }
        var text = line.drop { !$0.isWhitespace }.trimmingCharacters(in: .whitespacesAndNewlines)
        // "remember that …" and "remember to …" keep what comes after.
        if words.count > 2, words[0] == "remember", ["that", "to"].contains(words[1]) {
            text = text.drop { !$0.isWhitespace }.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard context.keepsNotes else {
            return [LineReading(.note, "Notes are off", reading: "Clipboard & Notes in Settings turns them on", state: .refused)]
        }
        return [LineReading(.note, "Add to your note", reading: LineReader.oneLine(text), verb: "Add", act: .note(text))]
    }

    /// Anything can be kept as a note, when nothing better comes to mind.
    private var plainNote: [LineReading] {
        guard context.keepsNotes, line.count > 2, line.contains(where: \.isLetter), rest(after: ["note", "undo"]) == nil else { return [] }
        return [LineReading(.note, "Keep as a note", reading: LineReader.oneLine(line), verb: "Add", act: .note(line), isGuess: true)]
    }

    // MARK: Timers

    private func timer(_ seconds: TimeInterval, _ label: [String], at date: Date? = nil) -> LineReading {
        let name = Self.capitalized(label.joined(separator: " "))
        guard seconds >= 1, seconds <= LineReader.longestTimer else {
            return LineReading(.timer, seconds < 1 ? "A timer needs a second" : "Timers go up to 24 hours", state: .refused)
        }
        let length = LineDuration.text(seconds, numbers: numbers), ends = date ?? context.now.addingTimeInterval(seconds)
        let isToday = context.calendar.isDate(ends, inSameDayAs: context.now)
        let clock = "\(isToday ? "" : "tomorrow ")at \(moment.time(ends))"
        let fallback = date != nil ? moment.time(ends) : CustomTimerInput.parse("\(Int(seconds.rounded()))s")?.label ?? length
        return LineReading(.timer, date == nil ? (name.isEmpty ? "\(length) timer" : "\(name), \(length)") : "\(name.isEmpty ? "Ring" : name + ",") \(clock)",
                           reading: date == nil ? "Rings \(clock)" : "In \(length)", verb: "Start",
                           act: .startTimer(seconds, label: String((name.isEmpty ? fallback : name).prefix(TimerLedger.maximumNameLength))))
    }

    /// "15m tea", "tea 15m", "timer 20", "call mum in 20 min", "remind me to ship at 5pm". `isSure` where a length or the word itself says so.
    private var timers: (readings: [LineReading], isSure: Bool) {
        var rest = typed[...], isAsked = false, isAlarm = false, isTimer = false, begins = false
        for start in ["set a timer", "start a timer", "set timer", "start timer", "timer", "remind me", "reminder", "set an alarm", "alarm", "wake me up", "wake me"] {
            if let after = self.rest(after: [start]) {
                (rest, isAsked, isAlarm, isTimer, begins) = (after[...], true, start.hasPrefix("wake") || start.hasSuffix("alarm"), start.hasSuffix("timer"), true)
                break
            }
        }
        if !isAsked, rest.count > 1, rest.last?.lowercased() == "timer" { rest = rest.dropLast(); (isAsked, isTimer) = (true, true) }
        let words = rest.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",")) }, names = Array(rest)
        guard !words.isEmpty else { return ([], false) }

        /// They stand between the time and what it is for.
        let links = ["to", "for", "about", "that", "and"]
        func label(_ names: some Collection<String>, _ words: some Collection<String>) -> [String] {
            var names = Array(names)[...], words = Array(words)[...]
            while let first = words.first, links.contains(first) { names.removeFirst(); words.removeFirst() }
            while let last = words.last, ["in", "for", "at", "until", "till", "by", "on"].contains(last) { names.removeLast(); words.removeLast() }
            return Array(names)
        }
        /// What was asked for and cannot be done is said. Words that nobody asked a timer for are something else.
        func refused(_ why: String, _ more: String) -> ([LineReading], Bool) {
            isAsked ? ([LineReading(.timer, why, reading: more, state: .refused)], true) : ([], false)
        }
        /// A timer for a time of day, from the words on both sides of it. Nil if they are about something else.
        func ring(_ clock: LineMoment.Clock, _ first: (words: [String], names: [String]), _ last: (words: [String], names: [String]), in zone: LineZone? = nil) -> ([LineReading], Bool)? {
            var before = first.words, beforeNames = first.names, after = last.words, afterNames = last.names, there = moment
            if let zone { there.calendar.timeZone = zone.zone }
            // The day stands right beside the time, as in "on friday at 5pm" and "at 9 tomorrow", or first of all.
            var day = LineMoment.Day()
            func take(_ found: LineMoment.Day) {
                day = LineMoment.Day(date: day.date ?? found.date, half: day.half ?? found.half, isUnsure: day.isUnsure || found.isUnsure, isTonight: day.isTonight || found.isTonight)
            }
            /// The day that `words` begin with. "sat prep" and "sun cream" begin with none.
            func start(_ words: [String]) -> Int? {
                let isWord = words.count > 1 && ["sat", "sun"].contains(words[0]) && !links.contains(words[1])
                return isWord ? nil : LineMoment.dayLengths.reversed().first { $0 <= words.count && there.day(words.prefix($0)) != nil }
            }
            /// Words that are written like a day and are none.
            func isUnclear(_ words: [String]) -> Bool {
                LineMoment.dayLengths.contains { $0 <= words.count && LineMoment.isLikeDay(words.prefix($0), before: $0 < words.count ? words[$0] : nil) }
            }
            /// "in the sun at 5pm" and "get some sun" are about no Sunday.
            func isSunshine(_ words: [String]) -> Bool {
                words.last == "sun" && words.count > 1 && ["the", "some", "more", "any", "enough", "much", "of", "no", "morning", "evening", "afternoon"].contains(words[words.count - 2])
            }
            for _ in 0..<2 {
                if let count = LineMoment.dayLengths.reversed().first(where: { $0 <= before.count && there.day(before.suffix($0)) != nil }), !isSunshine(before) {
                    take(there.day(before.suffix(count))!)
                    before.removeLast(count)
                    beforeNames.removeLast(count)
                }
                if let count = start(after) {
                    take(there.day(after.prefix(count))!)
                    after.removeFirst(count)
                    afterNames.removeFirst(count)
                }
            }
            if day.date == nil, let count = start(before) {
                take(there.day(before.prefix(count))!)
                before.removeFirst(count)
                beforeNames.removeFirst(count)
            }
            // In "at 9am to call mum on Friday" the day follows the label.
            if isAsked, !isSunshine(after),
               let count = LineMoment.dayLengths.reversed().first(where: { $0 <= after.count && there.day(after.suffix($0)) != nil }),
               let end = there.day(after.suffix(count)) {
                after.removeLast(count)
                afterNames.removeLast(count)
                guard day.date == nil || end.date == nil || day.date == end.date,
                      !["after", "from", "before"].contains(after.last) else {
                    return refused("Which day is that?", "For example tomorrow, or 5 Jan")
                }
                take(end)
            }
            // In "to call mum on Friday about the trip" it can be the day of the call or of the trip.
            func holdsDay(_ words: [String]) -> Bool {
                words.indices.contains { index in
                    words[index] == "on" && LineMoment.dayLengths.contains { index + 1 + $0 <= words.count && there.day(words[(index + 1)...].prefix($0)) != nil }
                }
            }
            if isAsked, holdsDay(before) || holdsDay(after) { return refused("Which day is that?", "Put the day beside the time") }
            // A day that is there and cannot be placed is asked about. It would ring today instead.
            if day.date != nil && ["after", "from", "before"].contains(before.last) || isUnclear(after) || isUnclear(before)
                || LineMoment.dayLengths.contains(where: { LineMoment.isLikeDay(before.suffix($0)) || LineMoment.isLikeDay(after.suffix($0)) }) {
                return refused("Which day is that?", "For example tomorrow, or 5 Jan")
            }
            guard isAsked || (after.isEmpty && Self.isName(before)) || before.isEmpty && after.isEmpty else { return nil }
            let isSure = isAsked || before.isEmpty
            if day.isUnsure { return refused("Timers go up to 24 hours", "") }
            guard let date = there.next(clock, on: day.date, half: day.half, isTonight: day.isTonight) else {
                return ([LineReading(.timer, "That time has passed", state: .refused)], isSure)
            }
            var reading = timer(date.timeIntervalSince(context.now), label(beforeNames + afterNames, before + after), at: date)
            if let zone, reading.state == .ready { reading.reading = "\(there.time(date)) in \(zone.name)" }
            return ([reading], isSure)
        }
        if isRepeated(words) { return refused("Timers ring once", "Lilt has no reminders that come again") }

        // The length first: "15m tea", "in 20 min call mum", "timer for 1h 30m".
        let skipped = ["in", "for"].contains(words[0]) ? 1 : 0
        if let length = LineDuration.first(in: Array(words.dropFirst(skipped)), numbers) {
            let used = skipped + length.count, after = words.dropFirst(used)
            if LineDuration.isCut(before: [String](), words[skipped..<used], after: after) { return refused("How long?", "For example 1 h 30 min") }
            // "90 min in hours" and "2h before 6pm" ask something else, and "a second opinion" has no number.
            let asks = ["in", "to", "as", "into", "from", "before", "after", "ago", "later", "of", "per", "is", "+", "-", "*", "/", "x", "×", "÷", "="]
            let isPlain = skipped == 1 || Self.startsWithNumber(words[0])
            if isAsked || after.isEmpty || (isPlain && !(asks.contains(after.first!) || after.first!.first?.isLetter != true)) {
                if isAsked || length.seconds <= LineReader.longestTimer { return ([timer(length.seconds, label(names.dropFirst(used), after))], true) }
            }
        }
        // The length last: "tea 15m", "call mum in 20 min".
        if words[0].first?.isLetter == true, let length = LineDuration.last(in: words, numbers), length.count < words.count {
            let before = words.dropLast(length.count), own = words.suffix(length.count)
            if LineDuration.isCut(before: before, own, after: [String]()) { return refused("How long?", "For example 1 h 30 min") }
            let isAfterIn = before.last == "in" || before.last == "for"
            let isPlain = isAfterIn || Self.startsWithNumber(own.first!)
            if isAsked || (isPlain && length.seconds <= LineReader.longestTimer && Self.isName(before)) {
                return ([timer(length.seconds, label(names.dropLast(length.count), before))], isAsked || isAfterIn || before.count == 1)
            }
        }
        // "timer 5:00" is five minutes. "timer until 5:00" is a time of day.
        if isTimer, case let parts = words[min(skipped, words.count - 1)].split(separator: ":", omittingEmptySubsequences: false), parts.count == 2,
           parts[0].count <= 2, parts[1].count == 2, let minutes = Int(parts[0]), let seconds = Int(parts[1]), seconds < 60 {
            return ([timer(TimeInterval(minutes * 60 + seconds), label(names.dropFirst(skipped + 1), words.dropFirst(skipped + 1)))], true)
        }
        // A time of day: "until 5pm", "ship v2 at 17:00", "alarm 7am". Only an alarm can do with a bare 7, and only where nothing says more.
        for isLoose in (isAlarm ? [false, true] : [false]) {
            for index in words.indices {
                let link = index > 0 ? words[index - 1] : "", isLinked = ["at", "until", "till", "by"].contains(link)
                guard link != "in", let clock = LineMoment.clock(words[index...], allowsBare: isLinked || isLoose, allowsDigits: isLoose || (isAsked && link == "at")),
                      clock.minutes != nil, isLinked || isAsked || clock.words == words.count || moment.day(words[(index + clock.words)...]) != nil else { continue }
                let start = isLinked ? index - 1 : index, end = index + clock.words
                // Without a request, only the two day expressions beside the clock can follow it.
                guard isAsked || words.count - end <= 2 * LineMoment.dayLengths.upperBound else { continue }
                let before = Array(words[..<start]), beforeNames = Array(names[..<start]), after = Array(words[end...]), afterNames = Array(names[end...])
                // "at 9am UTC" and "at 9am tomorrow in London" are on another clock, and so is their day. Where a line can be meant either way, both are there.
                for start in 0...min(LineMoment.dayLengths.upperBound, after.count) where isAsked && (start == 0 || moment.day(after.prefix(start)) != nil) {
                    guard let found = moment.zone(in: after.dropFirst(start), afterNames.dropFirst(start)) else { continue }
                    let end = start + found.count
                    let away = ring(clock, (before, beforeNames), (Array(after[..<start] + after[end...]), Array(afterNames[..<start] + afterNames[end...])), in: found.zone)
                    let here = found.isSure ? nil : ring(clock, (before, beforeNames), (after, afterNames))
                    return ((found.isLikely ? [away, here] : [here, away]).compactMap { $0?.0 }.flatMap(\.self), true)
                }
                guard let here = ring(clock, (before, beforeNames), (after, afterNames)) else { continue }
                return here
            }
        }
        // "timer 20" is in minutes, as on Home. "alarm 20" is not.
        let bare = Array(names.dropFirst(skipped)), plain = words.dropFirst(skipped)
        if isAsked, !isAlarm || skipped == 1, let parsed = CustomTimerInput.parse(bare.joined(separator: " ")) {
            let isFirst = bare.first.flatMap { Double($0) } != nil
            return ([timer(parsed.duration, label(isFirst ? bare.dropFirst() : bare.dropLast(), isFirst ? plain.dropFirst() : plain.dropLast()))], true)
        }
        // "remind me to call mum": the time is still missing.
        guard begins else { return ([], false) }
        return ([LineReading(.timer, isTimer ? "How long?" : "When?", reading: isTimer ? "For example 12 min" : "For example in 20 min, or at 5 pm", state: .partial)], true)
    }

    /// 15, 15m, ½ and half, but not "a" or "one", which words that are no length begin with too.
    private static func startsWithNumber(_ word: String) -> Bool { word == "half" || word.first.map { $0.isNumber } == true }

    /// "every 20 min", "every friday" and "daily".
    private func isRepeated(_ words: [String]) -> Bool {
        let often: Set<String> = ["daily", "weekly", "monthly", "hourly", "everyday"]
        if often.contains(words[0]) || often.contains(words[words.count - 1]) { return true }
        let lengths: Set<String> = ["minute", "min", "hour", "half", "month", "year", "other", "few", "couple"]
        return words.indices.dropLast().contains { index in
            guard words[index] == "every" else { return false }
            let next = words[index + 1]
            return next.first?.isNumber == true || lengths.contains(next) || moment.day(["every", next]) != nil
        }
    }

    /// Words that can name a timer, rather than ask or work something out.
    private static func isName(_ words: some Collection<String>) -> Bool {
        guard let first = words.first, first.first?.isLetter == true else { return false }
        return !["what", "how", "when", "days", "weeks", "time", "now", "today", "awake", "stay", "keep", "focus", "add", "note", "open", "is"].contains(first)
    }

    private static func capitalized(_ name: String) -> String {
        name == name.lowercased() ? name.prefix(1).uppercased() + name.dropFirst() : name
    }

    /// A partial name shows what is running. Return finishes the name before it can stop anything.
    private var stops: [LineReading] {
        guard let verb = words.first, ["stop", "cancel", "kill"].contains(verb) else { return [] }
        let name = LineNames.plain(words.dropFirst().joined(separator: " "))
        var matches: [(score: Int, reading: LineReading)] = []
        func add(_ query: String, _ title: String, _ reading: LineReading) {
            guard let score = query.isEmpty ? 100 : LineNames.fit(query, LineNames.plain(title)) else { return }
            let choice = score == 100 ? reading : LineReading(reading.kind, title, reading: reading.reading, verb: "Go On",
                                                            act: .complete("\(verb) \(title)"))
            matches.append((score, choice))
        }
        for run in context.runs { add(name, run.name, run.stopping) }
        if verb != "kill" {
            var label = words.dropFirst()
            if label.count > 1, label.first == "the" { label = label.dropFirst() }
            if label.last == "timer" { label = label.dropLast() }
            let query = LineNames.plain(label.joined(separator: " "))
            for timer in context.timers {
                let exact = LineNames.plain(timer.label) == name
                add(exact ? name : query, timer.label, LineReading(.timer, "Stop \(timer.label)", reading: timer.isRunning ? "Running timer" : "Paused timer",
                                                                 verb: "Stop", act: .stopTimer(timer.id)))
            }
        }
        let ranked = matches.sorted { $0.score > $1.score }
        if ranked.first?.score == 100 { return ranked.prefix { $0.score == 100 }.prefix(3).map(\.reading) }
        return ranked.prefix(3).map(\.reading)
    }

    /// "pause", "resume tea", "add 5 min to tea" and "+5m".
    private var timerActs: [LineReading] {
        guard !context.timers.isEmpty, let first = words.first else { return [] }
        if ["pause", "resume", "continue"].contains(first) {
            var name = Array(words.dropFirst())
            if name.first == "the" { name.removeFirst() }
            if name.last == "timer" { name.removeLast() }
            return named(name).filter { $0.isRunning == (first == "pause") }.prefix(3).map { timer in
                let verb = timer.isRunning ? "Pause" : "Resume"
                return LineReading(.timer, "\(verb) \(timer.label)", reading: "Timer", verb: verb, act: .toggleTimer(timer.id))
            }
        }
        var rest = words
        if first == "add" || first == "+" { rest.removeFirst() } else if first.hasPrefix("+") { rest[0].removeFirst() } else { return [] }
        guard let length = LineDuration.first(in: rest, numbers), length.seconds <= LineReader.longestTimer else { return [] }
        var name = Array(rest.dropFirst(length.count))
        if let link = name.first {
            guard link == "to" else { return [] }
            name.removeFirst()
        }
        let time = LineDuration.text(length.seconds, numbers: numbers)
        return named(name).prefix(3).map {
            LineReading(.timer, "Add \(time) to \($0.label)", reading: "Timer", verb: "Add", act: .addTime($0.id, by: length.seconds))
        }
    }

    /// The timers that `words` can mean, those that fit best first.
    private func named(_ words: [String]) -> [LineContext.Timer] {
        let name = LineNames.plain(words.joined(separator: " "))
        guard !name.isEmpty else { return context.timers }
        let fits = context.timers.compactMap { timer in LineNames.fit(name, LineNames.plain(timer.label)).map { (score: $0, timer: timer) } }
        return fits.sorted { $0.score > $1.score }.map(\.timer)
    }

    // MARK: Focus, awake, music

    /// The length or the end that `words` name: "2h", "for 2h", "until 6pm", "50" (minutes). Nil if they name neither.
    private func length(_ typed: [String]) -> (seconds: TimeInterval, date: Date?)? {
        let words = typed.map { $0.lowercased() }
        guard let first = words.first else { return nil }
        if ["until", "till"].contains(first) {
            let time = words.dropFirst()
            guard let clock = LineMoment.clock(time, allowsBare: true), clock.words == time.count, clock.minutes != nil,
                  let date = moment.next(clock) else { return nil }
            return (date.timeIntervalSince(context.now), date)
        }
        let rest = first == "for" ? words.dropFirst() : words[...]
        if let seconds = LineDuration.read(rest, numbers) { return (seconds, nil) }
        guard rest.count == 1, let minutes = Int(rest.first!), minutes > 0 else { return nil }
        return (TimeInterval(minutes) * 60, nil)
    }

    private var focus: [LineReading] {
        guard let rest = rest(after: ["focus", "pomodoro", "deep work"]) else { return [] }
        let length = self.length(rest)
        guard rest.isEmpty || length != nil else { return [] }
        let seconds = length?.seconds ?? FocusSession.defaultFocusDuration
        guard (60...LineReader.longestTimer).contains(seconds) else {
            return [LineReading(.focus, seconds < 60 ? "A minute is the shortest" : "Focus goes up to 24 hours", state: .refused)]
        }
        return [LineReading(.focus, "Focus, \(LineDuration.text(seconds, numbers: numbers))",
                            reading: "Ends at \(moment.time(length?.date ?? context.now.addingTimeInterval(seconds)))", verb: "Start",
                            act: .focus(seconds), completes: rest.isEmpty ? "focus" : nil)]
    }

    private var awake: [LineReading] {
        guard let rest = rest(after: ["stay awake", "keep awake", "awake", "caffeinate", "don't sleep", "no sleep"]) else { return [] }
        let words = rest.map { $0.lowercased() }
        if ["off", "stop", "no more"].contains(words.joined(separator: " ")) || (words.isEmpty && context.isAwake) {
            guard context.isAwake else { return [LineReading(.awake, "Stay Awake is off already", state: .refused)] }
            return [LineReading(.awake, "Let the display sleep", reading: "Turns Stay Awake off", verb: "Turn Off", act: .letSleep)]
        }
        guard !words.isEmpty, words != ["on"], words != ["forever"] else {
            return [LineReading(.awake, "Keep the display on", reading: "Until you turn it off", verb: "Start", act: .stayAwake(nil))]
        }
        guard let length = self.length(rest) else { return [] }
        guard length.seconds <= KeepAwakeLedger.maximumDuration else { return [LineReading(.awake, "Stay Awake goes up to 24 hours", state: .refused)] }
        let ends = moment.time(length.date ?? context.now.addingTimeInterval(length.seconds))
        return [LineReading(.awake, "Keep the display on, \(LineDuration.text(length.seconds, numbers: numbers))", reading: "Until \(ends)",
                            verb: "Start", act: .stayAwake(length.seconds))]
    }

    private var media: [LineReading] {
        guard let isPlaying = context.isPlaying else { return [] }
        let act: LineMedia? = switch words.joined(separator: " ") {
        case "play", "play music": isPlaying ? nil : .playPause
        case "pause", "pause music", "stop music": isPlaying ? .playPause : nil
        case "next", "skip", "next song", "next track": .next
        case "previous", "previous song", "previous track", "last song": .previous
        default: nil
        }
        guard let act else { return [] }
        let answer = act == .next ? "Next track" : act == .previous ? "Previous track" : isPlaying ? "Pause the music" : "Play"
        return [LineReading(.media, answer, reading: "Now Playing", verb: act == .playPause ? (isPlaying ? "Pause" : "Play") : "Skip", act: .media(act))]
    }

    // MARK: Answers

    private var moments: [LineReading] {
        moment.read(line).map {
            LineReading($0.kind == .time ? .time : .date, $0.answer, reading: $0.reading, verb: "Copy", act: .copy($0.answer, shown: $0.answer))
        }
    }

    /// The line without the words around a question.
    private var question: String {
        let asks = ["what is ", "what's ", "whats ", "how much is ", "calculate ", "calc ", "convert ", "= ", "="]
        let start = asks.first { line.lowercased().hasPrefix($0) && !line.lowercased().hasPrefix("what is what") }
        return String(line.dropFirst(start?.count ?? 0))
    }

    private var sums: [(Int, [LineReading])] {
        guard let tokens = LineLexer.tokens(question, numbers: numbers), !tokens.isEmpty else { return [] }
        if let conversion = conversion(tokens) { return conversion }
        switch LineSum.read(tokens[...], numbers: numbers, last: context.lastAnswer) {
        case .nothing: return []
        case .fault(let fault, _): return [(700, [Self.refusal(fault, .sum)])]
        case .answer(let answer):
            if let unit = answer.unit, unit.measures != .money { return amounts(answer, unit) }
            // An amount or a number by itself is not a question, unless it is written another way.
            if let unit = answer.unit, answer.reading == unit.write(numbers.show(answer.number, digits: 15).text) { return [] }
            guard !answer.isBare || question.contains(where: { "xXbBoO".contains($0) }) && question.hasPrefix("0") else { return [] }
            return [(answer.isPartial ? 400 : 800, [reading(answer)] + (answer.isPartial ? [] : aroundShare(tokens)))]
        }
    }

    private func reading(_ answer: LineSum.Answer) -> LineReading {
        let shown = answer.unit == nil ? numbers.show(answer.number) : numbers.showMoney(answer.number)
        let text = answer.isShare ? shown.text + "%" : answer.unit?.write(shown.text) ?? shown.text
        return LineReading(.sum, text, reading: answer.reading, verb: "Copy", act: answer.isPartial ? .none : .copy(shown.plain, shown: text),
                           state: answer.isPartial ? .partial : .ready)
    }

    /// After "18% of 240", the 240 with and without it.
    private func aroundShare(_ tokens: [LineToken]) -> [LineReading] {
        guard tokens.count == 4 || tokens.count == 5, tokens[0].number != nil, tokens[1].mark == "%", tokens[2].word == "of" else { return [] }
        return (["+", "-"] as [Character]).compactMap { sign in
            let turned = tokens[3...] + [LineToken(kind: .mark(sign), isAttached: false), tokens[0], tokens[1]]
            guard case .answer(let answer) = LineSum.read(turned[...], numbers: numbers) else { return nil }
            var reading = self.reading(answer)
            (reading.answer, reading.reading) = ("\(answer.reading) = \(reading.answer)", "")
            return reading
        }
    }

    /// An amount with no other unit asked for: worked out, or in the unit people usually want next.
    private func amounts(_ answer: LineSum.Answer, _ unit: LineUnit) -> [(Int, [LineReading])] {
        let isPlain = answer.reading == unit.write(numbers.show(answer.number, digits: 15).text)
        var result: [LineReading] = []
        if unit.measures == .time {
            let text = LineDuration.text((answer.number * unit.factor).double, numbers: numbers)
            if text != answer.reading {
                result.append(LineReading(.unit, text, reading: answer.reading, verb: "Copy", act: .copy(text, shown: text)))
            }
        } else {
            if !isPlain { result.append(converted(answer, to: unit)) }
            if let partner = LineUnits.partner(of: unit) {
                var reading = converted(answer, to: partner)
                if !isPlain { reading.reading = "" }
                result.append(reading)
            }
            if ["cm", "m"].contains(unit.symbol), let feet = feetAndInches(answer, unit) { result.append(feet) }
        }
        guard answer.isPartial else { return [(820, result)] }
        return [(400, result.map { var reading = $0; reading.state = .partial; reading.act = .none; return reading })]
    }

    private func converted(_ answer: LineSum.Answer, to target: LineUnit) -> LineReading {
        let unit = answer.unit ?? target
        // The last places of a long fraction come from cutting it, not from the amount.
        let amount = target.from(base: unit.base(answer.number)).rounded(places: 24)
        guard !amount.isNaN else { return Self.refusal(.tooLarge, .unit) }
        let shown = target == unit ? numbers.show(amount) : numbers.show(amount, exact: 8, digits: 6)
        let text = target.write(shown.text)
        return LineReading(.unit, text, reading: answer.reading, verb: "Copy", act: .copy(shown.plain, shown: text))
    }

    /// 180 cm is 5 ft 10.9 in.
    private func feetAndInches(_ answer: LineSum.Answer, _ unit: LineUnit) -> LineReading? {
        let inches = (answer.number * unit.factor / (Decimal(string: "0.0254") ?? 1)).rounded(places: 1)
        guard inches >= 12, inches < 1200 else { return nil }
        let feet = (inches / 12).roundedDown, rest = inches - feet * 12
        let text = "\(numbers.show(feet).text) ft" + (rest == 0 ? "" : " \(numbers.show(rest).text) in")
        return LineReading(.unit, text, reading: answer.reading, verb: "Copy", act: .copy(text, shown: text))
    }

    /// "5 km in miles", "72F to C", "255 in hex", "how many cm in 5 ft". Nil if the line asks for no such thing.
    private func conversion(_ tokens: [LineToken]) -> [(Int, [LineReading])]? {
        var tokens = tokens
        while let end = tokens.last?.mark, end == "?" || end == "=" { tokens.removeLast() }
        if tokens.count > 4, tokens[0].word == "how", tokens[1].word == "many", let link = tokens.firstIndex(where: { $0.word == "in" || $0.word == "is" || $0.word == "are" }), link > 2 {
            var after = tokens[(link + 1)...]
            if after.first?.word == "in" { after = after.dropFirst() }
            tokens = Array(after) + [LineToken(kind: .word("to"), isAttached: false)] + Array(tokens[2..<link])
        }
        for link in tokens.indices.reversed() where link > 0 && link < tokens.count - 1 && ["in", "to", "as", "into"].contains(tokens[link].word) {
            let left = tokens[..<link], right = tokens[(link + 1)...]
            guard right.allSatisfy({ $0.number == nil }) else { continue }
            let name = right.map { $0.typedWord ?? $0.mark.map(String.init) ?? "" }.joined(separator: right.contains { $0.mark == "/" } ? "" : " ")
            if let based = based(left, name) { return based }

            var targets = LineUnits.named(name)
            // A unit still being typed.
            if targets.isEmpty, right.count == 1, case .answer(let answer) = LineSum.read(left, numbers: numbers), let unit = answer.unit,
               let start = LineUnits.starting(with: name, measuring: unit.measures) { targets = [start] }
            guard !targets.isEmpty else { continue }

            var other: LineSum.Answer?
            for target in targets {
                // "5 in cm" leaves out one of its two "in".
                let ways = tokens[link].word == "in" ? [left, left + [LineToken(kind: .word("in"), isAttached: false)]] : [left]
                for way in ways {
                    guard case .answer(let answer) = LineSum.read(way, numbers: numbers, last: context.lastAnswer, measuring: target.measures),
                          !answer.isPartial, let unit = answer.unit else { continue }
                    other = answer
                    guard unit.measures == target.measures else { continue }
                    if unit.measures == .money, unit != target { return [(700, [Self.refusal(.needsRate, .unit)])] }
                    var result = [converted(answer, to: target)]
                    if target.symbol == "ft", let feet = feetAndInches(answer, unit), feet.answer != result[0].answer { result.append(feet) }
                    return [(830, result)]
                }
            }
            if let unit = other?.unit, let target = targets.first {
                return [(700, [LineReading(.unit, "\(unit.symbol) can't become \(target.symbol)", reading: "They measure different things", state: .refused)])]
            }
        }
        return nil
    }

    /// "255 in hex", "0xff in decimal" and "0.25 as %".
    private func based(_ left: ArraySlice<LineToken>, _ name: String) -> [(Int, [LineReading])]? {
        let bases: [String: (radix: Int, start: String)] = ["hex": (16, "0x"), "hexadecimal": (16, "0x"), "binary": (2, "0b"), "bin": (2, "0b"),
                                                            "octal": (8, "0o"), "oct": (8, "0o"), "decimal": (10, ""), "dec": (10, "")]
        let name = name.lowercased(), isShare = ["%", "percent", "a percentage", "percentage"].contains(name)
        guard isShare || bases[name] != nil, case .answer(var answer) = LineSum.read(left, numbers: numbers, last: context.lastAnswer),
              answer.unit == nil, !answer.isPartial else { return nil }
        if answer.isShare {
            answer.number /= 100
            answer.isShare = false
        }
        if isShare {
            answer.number *= 100
            answer.isShare = true
            return [(830, [reading(answer)])]
        }
        // 0xff, 3/8 and 25%, each as a plain number.
        if bases[name]?.radix == 10 { return [(830, [reading(answer)])] }
        guard let base = bases[name], answer.number.isWhole, let whole = UInt64(answer.number.rounded(places: 0).plainText) else {
            return [(700, [LineReading(.sum, "Only whole numbers have one", reading: answer.reading, state: .refused)])]
        }
        let text = base.start + String(whole, radix: base.radix, uppercase: true)
        return [(830, [LineReading(.sum, text, reading: answer.reading, verb: "Copy", act: .copy(text, shown: text))])]
    }

    private static func refusal(_ fault: LineFault, _ kind: LineReading.Kind) -> LineReading {
        let text: (answer: String, reading: String) = switch fault {
        case .dividesByZero: ("Can't divide by zero", "")
        case .tooLarge: ("Too large to work out", "")
        case .hasNoAnswer: ("There is no such number", "")
        case .mixes(let first, let second): ("\(first) and \(second) don't add up", "They measure different things")
        case .needsRate: ("Rates need the internet", "This line works without it")
        }
        return LineReading(kind, text.answer, reading: text.reading, state: .refused)
    }

    // MARK: Colours

    /// "#3b82f6" and "rgb(59, 130, 246)", each as the other.
    private var colour: [LineReading] {
        let text = line.lowercased()
        var parts: [Int]?
        if text.hasPrefix("#") {
            let digits = text.dropFirst()
            guard [3, 6].contains(digits.count), digits.allSatisfy(\.isHexDigit) else { return [] }
            let whole = digits.count == 3 ? digits.map { "\($0)\($0)" } : stride(from: 0, to: 6, by: 2).map { String(digits.dropFirst($0).prefix(2)) }
            parts = whole.compactMap { Int($0, radix: 16) }
        } else if text.hasPrefix("rgb("), text.hasSuffix(")") {
            parts = text.dropFirst(4).dropLast().split { $0 == "," || $0 == " " }.map { Int($0) ?? -1 }
        }
        guard let parts, parts.count == 3, parts.allSatisfy((0...255).contains) else { return [] }
        let hex = "#" + parts.map { ($0 < 16 ? "0" : "") + String($0, radix: 16, uppercase: true) }.joined()
        let rgb = "rgb(\(parts.map(String.init).joined(separator: ", ")))", answer = text.hasPrefix("#") ? rgb : hex
        return [LineReading(.colour, answer, reading: text.hasPrefix("#") ? hex : rgb, verb: "Copy", act: .copy(answer, shown: answer),
                            color: ActivityColor(red: Double(parts[0]) / 255, green: Double(parts[1]) / 255, blue: Double(parts[2]) / 255))]
    }

    // MARK: Places

    /// Apps, pages of the island, Settings and files on the shelf.
    private var places: [(Int, [LineReading])] {
        let isAsked = rest(after: ["open", "launch", "show", "go to"])
        let name = LineNames.plain((isAsked ?? typed).joined(separator: " "))
        guard !name.isEmpty else { return [] }
        var result: [(Int, [LineReading])] = []
        func add(_ fit: Int, _ base: Int, _ reading: LineReading) { result.append((base + fit + (isAsked == nil ? 0 : 300), [reading])) }
        for app in context.apps {
            guard let fit = LineNames.fit(name, app.plain) else { continue }
            add(fit, 500, LineReading(.app, app.name, reading: "App", verb: "Open", act: .open(path: app.path), completes: isAsked == nil ? app.name : nil))
        }
        for page in context.pages {
            guard let fit = LineNames.fit(name, LineNames.plain(page.title)) else { continue }
            add(fit, 520, LineReading(.page, page.title, reading: "In Lilt", verb: "Show", act: .show(page.page), completes: isAsked == nil ? page.title : nil))
        }
        if let fit = LineNames.fit(name, "settings") ?? LineNames.fit(name, "lilt settings") {
            add(fit, 519, LineReading(.page, "Settings", reading: "Of Lilt", verb: "Open", act: .settings, completes: isAsked == nil ? "Settings" : nil))
        }
        for file in context.files where name.count > 1 {
            guard let fit = LineNames.fit(name, file.plain) else { continue }
            add(fit, 450, LineReading(.file, file.name, reading: "On the shelf", verb: "Open", act: .open(path: file.path)))
        }
        return result
    }

    // MARK: Clipboard

    private var clipWords: [String]? { rest(after: ["clip", "clipboard", "paste"]) }

    /// "clip invoice": the clips that hold these words. A key can be among them and others can look on, so no clip is shown before it is asked for.
    private var clips: [LineReading] {
        guard let name = clipWords?.joined(separator: " "), !name.isEmpty else { return [] }
        let found = context.clips.lazy.filter { clip in
            if case .image = clip.kind { return false }
            return clip.preview.localizedCaseInsensitiveContains(name) || clip.text.prefix(2000).localizedCaseInsensitiveContains(name)
        }
        return Array(found.prefix(5)).map {
            LineReading(.clip, LineReader.oneLine($0.preview), reading: $0.sourceApp.map { "Copied from \($0)" } ?? "Clipboard", verb: "Copy", act: .copyClip($0.id))
        }
    }

    /// Any words can be looked for, when nothing better comes to mind.
    private var clipSearch: [LineReading] {
        guard !context.clips.isEmpty, clipWords == nil, line.count > 2, words.count < 5, line.contains(where: \.isLetter) else { return [] }
        return [LineReading(.clip, "Look in your clips", reading: "Clipboard", verb: "Look", act: .complete("clip \(line)"), isGuess: true)]
    }

    // MARK: Hints

    private static let verbs: [(word: String, says: String)] = [
        ("timer ", "timer 12 min tea"), ("remind me ", "remind me to stretch in 20 min"), ("focus ", "focus 50 min"),
        ("stay awake ", "stay awake until 6pm"), ("note ", "note call the bank"), ("snippet ", "snippet sig: Best, Ada"),
        ("days until ", "days until 25 Dec"), ("time in ", "time in Tokyo"), ("open ", "open Safari"), ("clip ", "clip invoice"),
    ]

    /// What a word that has begun, or stands alone, could go on to do.
    private var hints: [LineReading] {
        let typed = line.lowercased()
        return Self.verbs.filter { $0.word.hasPrefix(typed) || $0.word == typed + " " }.prefix(3).map {
            LineReading(.hint, $0.says, reading: "For example", verb: "Go On", act: .complete($0.word), completes: $0.word, isGuess: true)
        }
    }
}
