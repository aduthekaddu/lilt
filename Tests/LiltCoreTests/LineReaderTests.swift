import Foundation
import Testing
@testable import LiltCore

/// What a line is taken for, and what Return would do with it.
@Suite struct LineReaderTests {
    /// Thursday, December 31, 2026, 2:00 PM in India.
    static let now = Date(timeIntervalSince1970: 1_798_705_800)

    static func context(_ zone: String = "Asia/Kolkata", locale: String = "en_US") -> LineContext {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: locale)
        calendar.timeZone = TimeZone(identifier: zone)!
        return LineContext(now: now, calendar: calendar)
    }

    private var full: LineContext {
        var context = Self.context()
        context.apps = ["Safari", "System Settings", "Visual Studio Code", "Café", "Notes"].map { .init(name: $0, path: "/Applications/\($0).app") }
        context.files = [.init(name: "invoice-march.pdf", path: "/tmp/invoice-march.pdf")]
        context.snippets = [LineSnippet(name: "sig", text: "Best,\nAda"), LineSnippet(name: "address", text: "1 Main Street")]
        context.commands = [LineCommand(name: "deploy", script: "make deploy")]
        context.clips = [ClipboardItem(kind: .text, text: "safe travels, see you on Monday", copiedAt: Self.now)]
        context.pages = [.init(title: "Shelf", page: .activity("shelf")), .init(title: "Clipboard & Notes", page: .activity("clipboard"))]
        context.timers = [.init(id: "timer.2", label: "Tea", isRunning: true), .init(id: "timer.1", label: "Bread", isRunning: false)]
        context.isPlaying = true
        return context
    }

    private func first(_ line: String, _ context: LineContext? = nil) -> LineReading? {
        LineReader.read(line, in: context ?? Self.context()).first
    }

    // MARK: Timers

    @Test("Timers", arguments: [
        ("15m tea", 900, "Tea"), ("tea 15m", 900, "Tea"), ("15 min tea", 900, "Tea"), ("1h30m bake", 5400, "Bake"), ("1 h 30 min", 5400, "90 min"),
        ("90s", 90, "90s"), ("5m", 300, "5 min"), ("timer 12m", 720, "12 min"), ("timer 20", 1200, "20 min"), ("timer 5 tea", 300, "Tea"), ("20 min timer", 1200, "20 min"),
        ("set a timer for 20 minutes", 1200, "20 min"), ("timer for 1h", 3600, "1 hr"), ("in 20 min call mum", 1200, "Call mum"), ("call mum in 20 min", 1200, "Call mum"),
        ("remind me in 20 min to call mum", 1200, "Call mum"), ("remind me to call mum in half an hour", 1800, "Call mum"), ("Pasta 9 min", 540, "Pasta"),
        ("remind me to ship v2 at 5pm", 10_800, "Ship v2"), ("ship v2 at 17:00", 10_800, "Ship v2"), ("until 5:30pm", 12_600, "5:30 PM"), ("5pm", 10_800, "5:00 PM"),
        ("alarm 7am", 61_200, "7:00 AM"), ("wake me at 7", 18_000, "7:00 PM"), ("alarm 1", 39_600, "1:00 AM"), ("standup at 5", 10_800, "Standup"),
        ("remind me to call at 3 pm", 3600, "Call"), ("call tomorrow at 9am", 68_400, "Call"), ("24h", 86_400, "24 hr"), ("iPhone update 10m", 600, "iPhone update"),
        // Halves, quarters and words for numbers.
        ("timer for an hour and a half", 5400, "90 min"), ("an hour and a half", 5400, "90 min"), ("timer for 2 and a half hours", 9000, "150 min"), ("nap half an hour", 1800, "Nap"),
        ("timer 1 and a half hours", 5400, "90 min"), ("timer for quarter of an hour", 900, "15 min"), ("three quarters of an hour", 2700, "45 min"), ("1/2 hour", 1800, "30 min"),
        ("1 1/2 h bread", 5400, "Bread"), ("remind me in five minutes to stretch", 300, "Stretch"), ("timer twenty five min", 1500, "25 min"), ("timer 1,5 h", 5400, "90 min"),
        ("1,500 s", 1500, "25 min"), ("timer 5:00", 300, "5 min"), ("timer for 1:30 eggs", 90, "Eggs"), ("phase two 15m", 900, "Phase two"),
        // Bare numbers, and the words around them.
        ("timer for 20", 1200, "20 min"), ("remind me in 20", 1200, "20 min"), ("remind me to call mum in 20", 1200, "Call mum"), ("remind me in 20 to call mum", 1200, "Call mum"),
        ("alarm 630", 16_200, "6:30 PM"), ("wake me at 0630", 59_400, "6:30 AM"), ("alarm 1845", 17_100, "6:45 PM"), ("wake me in 20", 1200, "20 min"), ("alarm for 7", 18_000, "7:00 PM"),
        // Days, and halves of them.
        ("remind me on friday at 9am to ship", 68_400, "Ship"), ("remind me friday 9am to ship", 68_400, "Ship"), ("remind me on 1 jan at 9am", 68_400, "9:00 AM"),
        ("call tomorrow at 9", 68_400, "Call"), ("remind me to call at 9 tomorrow", 68_400, "Call"), ("remind me tomorrow to call at 9", 68_400, "Call"), ("call tomorrow at 1", 82_800, "Call"),
        ("remind me tomorrow morning at 8", 64_800, "8:00 AM"), ("remind me tonight at 8", 21_600, "8:00 PM"), ("remind me tonight at 12", 36_000, "12:00 AM"), ("remind me at 9 in the morning", 68_400, "9:00 AM"),
        ("remind me to send friday report at 5pm", 10_800, "Send friday report"), ("remind me to call at 5:30", 12_600, "Call"), ("tomorrow at 9am", 68_400, "9:00 AM"),
        // On another clock.
        ("remind me at 9am UTC", 1800, "2:30 PM"), ("remind me at 9am utc to call", 1800, "Call"), ("alarm 9am Tokyo time", 55_800, "5:30 AM"),
        ("remind me to ship at 5pm PST", 59_400, "Ship"), ("remind me at 8am tomorrow in London to call", 84_600, "Call"), ("remind me at 9 am UTC+1 to call", 84_600, "Call"),
        ("remind me at 9am in WET", 1800, "2:30 PM"), ("remind me at 9am WET to call", 1800, "Call"), ("remind me at 8am London tomorrow", 84_600, "1:30 PM"),
        ("remind me at 9am pst standup", 30_600, "Standup"), ("remind me at 9am utc+1 tomorrow", 84_600, "1:30 PM"),
        ("remind me on fri at 9am to ship", 68_400, "Ship"), ("remind me on the 1st of january at 9am", 68_400, "9:00 AM"),
        ("remind me at 8am on the 1st of january in London to call", 84_600, "Call"),
        // On the same day, and in the same night.
        ("remind me this thursday at 5pm", 10_800, "5:00 PM"), ("remind me thu at 5pm to call", 10_800, "Call"), ("remind me on thursday at 9pm", 25_200, "9:00 PM"),
        ("remind me tonight at 2am", 43_200, "2:00 AM"), ("remind me tonight at midnight", 36_000, "12:00 AM"), ("remind me tonight at 2", 43_200, "2:00 AM"),
        // These are about the thing to do.
        ("remind me sat prep at 5pm", 10_800, "Sat prep"), ("remind me at 5pm sat prep", 10_800, "Sat prep"), ("remind me at 6pm on 5th avenue", 14_400, "On 5th avenue"), ("remind me to get some sun at 5pm", 10_800, "Get some sun"),
        ("remind me to ship 1.2.3 at 5pm", 10_800, "Ship 1.2.3"), ("remind me to sit in the sun at 5pm", 10_800, "Sit in the sun"),
        ("remind me to call 555-123-4567 at 5pm", 10_800, "Call 555-123-4567"), ("remind me at 5pm to read 3/4 of it", 10_800, "Read 3/4 of it"),
        ("remind me at 5pm Paris trip", 10_800, "Paris trip"), ("remind me at 5pm eat", 10_800, "Eat"), ("remind me at 6pm PT session", 14_400, "PT session"),
        ("remind me at 5pm GST filing", 10_800, "GST filing"), ("remind me at 5pm wet the plants", 10_800, "Wet the plants"),
    ] as [(String, TimeInterval, String)])
    func timers(line: String, seconds: TimeInterval, label: String) {
        #expect(first(line)?.act == .startTimer(seconds, label: label))
    }

    @Test func aLongPasteNeverStartsATimerFromItsBeginning() {
        let paste = "5pm" + String(repeating: " morning", count: 2_000)
        #expect(first(paste)?.state == .refused)
        #expect(first("15m " + paste)?.state == .refused)
        #expect(Self.context().moment.day(["on", "the", "5th", "of", "january", "2027", "morning"]) == nil)
    }

    @Test func aDayAfterTheLabelSetsTheReminderDay() {
        var monday = Self.context()
        monday.now = Self.now.addingTimeInterval(-78 * 3600)
        let line = "remind me at 9am to call mum on Friday"
        #expect(first(line, monday)?.state == .refused)
        #expect(first(line)?.act == .startTimer(68_400, label: "Call mum"))
        #expect(first("remind me at 5pm today to call mum on Friday")?.state == .refused)
        #expect(first("remind me at 5pm to get some sun")?.act == .startTimer(10_800, label: "Get some sun"))
        // It can be the day of the call or of the trip, also where it is tomorrow.
        for line in ["remind me at 9am to call mum on Friday about the trip", "remind me to call mum on Friday about the trip at 9am", "remind me at 9am to call mum on 1 Jan about the trip"] {
            for context in [monday, Self.context()] { #expect(first(line, context)?.state == .refused, "\(line)") }
        }
        #expect(first("remind me at 5pm to get on with friday report")?.act == .startTimer(10_800, label: "Get on with friday report"))
    }

    @Test func aDayAtTheBeginningCountsAlsoWhereNothingAsksForATimer() {
        var monday = Self.context()
        monday.now = Self.now.addingTimeInterval(-78 * 3600)
        for line in ["on Friday call mum at 9am", "Friday call mum at 9am"] {
            #expect(first(line)?.act == .startTimer(68_400, label: "Call mum"), "\(line)")
            #expect(!LineReader.read(line, in: monday).contains { if case .startTimer = $0.act { true } else { false } }, "\(line)")
        }
        #expect(first("tomorrow call mum at 9am")?.act == .startTimer(68_400, label: "Call mum"))
        #expect(first("sun cream at 5pm")?.act == .startTimer(10_800, label: "Sun cream"))
    }

    @Test("Where a zone can be the name of the thing to do, both are there", arguments: [
        ("remind me at 9am ET standup", [.startTimer(19_800, label: "Standup"), .startTimer(68_400, label: "ET standup")]),
        ("remind me at 6pm PT session", [.startTimer(14_400, label: "PT session"), .startTimer(63_000, label: "Session")]),
        ("remind me at 5pm Paris trip", [.startTimer(10_800, label: "Paris trip"), .startTimer(27_000, label: "Trip")]),
        ("remind me at 5pm nice dinner", [.startTimer(10_800, label: "Nice dinner")]),
        ("remind me at 9am PST time", [.startTimer(30_600, label: "10:30 PM")]),
    ] as [(String, [LineAct])])
    func eitherClock(line: String, acts: [LineAct]) {
        #expect(LineReader.read(line, in: Self.context()).filter { $0.kind == .timer }.map(\.act) == acts)
    }

    @Test("What a timer cannot do is said, and nothing rings at another time", arguments: [
        "remind me on saturday at 5pm to ship", "remind me at 5pm on 25 dec to call", "remind me next friday at 5pm", "remind me every day at 9", "remind me to stand every 20 min",
        "remind me friday at 5pm to ship", "remind me today at 9am", "call mum saturday at 5pm", "timer for two thirds of an hour", "timer an hour and three fifths",
        "timer for 25 hours", "remind me daily at 9", "remind me at 9am London tomorrow",
        "remind me at 5pm on 2027-02-30", "remind me at 5pm on 30 feb", "remind me on feb 30 at 5pm to call", "remind me on the 5th at 5pm", "remind me on the 5th of january at 5pm",
        "remind me on fri at 5pm to ship", "remind me sat at 5pm", "remind me next month at 5pm", "remind me this weekend at 5pm", "remind me in march at 5pm to file",
        "remind me the day after tomorrow at 9am to call", "remind me a week from tomorrow at 9am", "remind me at 5pm on 5/1", "remind me at 5pm on 5/1 with Bob", "remind me at 5pm on the 5th with Bob", "remind me at 5pm on 12/3/27",
        "remind me every sat at 9", "remind me thursday at 9am", "remind me next thursday at 5pm", "remind me tomorrow night at 2am", "remind me to call mum sat at 5pm", "remind me sat to call at 5pm", "remind me at 5pm sat to call", "remind me two days after tomorrow at 9am",
    ])
    func refusedTimers(line: String) {
        let readings = LineReader.read(line, in: Self.context())
        #expect(!readings.contains { if case .startTimer = $0.act { true } else { false } }, "\(readings.map(\.answer))")
        #expect(readings.first?.kind == .timer && readings.first?.state == .refused, "\(readings.map(\.answer))")
    }

    @Test("A reminder without a time asks for one, and Return leaves it alone", arguments: [
        ("remind me to call mum", "When?"), ("timer tea", "How long?"), ("timer for two hundred minutes", "How long?"), ("wake me", nil), ("alarm bread", "When?"),
    ])
    func unfinishedTimers(line: String, answer: String?) {
        guard let answer else { return #expect(first(line)?.state != .refused) }
        #expect(first(line)?.answer == answer && first(line)?.state == .partial && first(line)?.act == LineAct.none)
    }

    @Test("After midnight, tonight is the night that goes on")
    func smallHours() {
        var context = Self.context()
        context.now += 11 * 3600
        #expect(first("remind me tonight at 2am", context)?.act == .startTimer(3600, label: "2:00 AM"))
        #expect(first("remind me tonight at 9pm", context)?.act == .startTimer(72_000, label: "9:00 PM"))
        #expect(first("remind me this night at 2am", context)?.act == .startTimer(3600, label: "2:00 AM"))
        // The night of this Friday has not begun.
        #expect(first("remind me friday night at 2am", context)?.state == .refused)
    }

    @Test("In a place with 24 hours, 5:30 is in the morning")
    func wholeDays() {
        #expect(first("remind me to call at 5:30", Self.context(locale: "de_DE"))?.act == .startTimer(55_800, label: "Call"))
        #expect(first("focus until 3:30")?.act == .focus(5400))
        #expect(first("focus until 3:30", Self.context(locale: "de_DE"))?.act == .focus(48_600))
    }

    @Test("A timer says when it rings")
    func timerWords() {
        #expect(first("15m tea")?.answer == "Tea, 15 min")
        #expect(first("15m tea")?.reading == "Rings at 2:15 PM")
        #expect(first("remind me to ship at 5pm")?.answer == "Ship, at 5:00 PM")
        #expect(first("remind me to ship at 5pm")?.reading == "In 3 h")
        #expect(first("remind me at 9am UTC")?.answer == "Ring at 2:30 PM")
        #expect(first("remind me at 9am UTC")?.reading == "9:00 AM in UTC")
        #expect(first("alarm 7am")?.answer == "Ring tomorrow at 7:00 AM")
        #expect(first("timer 30h")?.answer == "Timers go up to 24 hours")
        #expect(first("timer 30h")?.act == LineAct.none)
        #expect(first("15m tee", Self.context(locale: "de_DE"))?.reading == "Rings at 14:15")
    }

    @Test("A number or a length inside other words starts no timer", arguments: [
        "iphone 15", "look at 5 apples", "15", "version 2 at last", "5 of 12", "what time is it", "90 min in hours", "2h before 6pm", "how many min in 2 h", "10 km",
        "a second opinion", "one day we should travel", "maybe one day", "look at 500", "sold every friday at 5pm", "most of an hour",
    ])
    func noTimers(line: String) {
        #expect(!LineReader.read(line, in: Self.context()).contains { if case .startTimer = $0.act { true } else { false } })
    }

    @Test("Running timers answer to their names")
    func timerActs() {
        #expect(first("pause", full)?.act == .toggleTimer("timer.2"))
        #expect(first("resume", full)?.act == .toggleTimer("timer.1"))
        #expect(first("stop bread", full)?.act == .stopTimer("timer.1"))
        #expect(first("cancel the tea timer", full)?.act == .stopTimer("timer.2"))
        #expect(first("stop the timer", full)?.act == first("stop timer", full)?.act)
        #expect(first("stop the timer", full)?.kind == .timer)
        #expect(first("add 5 min to tea", full)?.act == .addTime("timer.2", by: 300))
        #expect(first("+5m", full)?.act == .addTime("timer.2", by: 300))
        #expect(first("pause coffee", full)?.act != .toggleTimer("timer.2"))
        #expect(LineReader.read("pause", in: full).contains { $0.act == .media(.playPause) })
    }

    // MARK: Focus, awake, music, notes

    @Test func focusAndAwake() {
        #expect(first("focus")?.act == .focus(1500))
        #expect(first("focus 50")?.act == .focus(3000))
        #expect(first("focus for 1h 30m")?.act == .focus(5400))
        #expect(first("focus until 3pm")?.act == .focus(3600))
        #expect(first("focus group notes")?.act == .note("focus group notes"))
        #expect(first("awake 1h")?.act == .stayAwake(3600))
        #expect(first("stay awake until 6pm")?.act == .stayAwake(14_400))
        #expect(first("awake")?.act == .stayAwake(nil))
        #expect(first("awake 30h")?.state == .refused)
        #expect(first("awake off")?.state == .refused)
        var context = Self.context()
        context.isAwake = true
        #expect(first("awake off", context)?.act == .letSleep)
        #expect(first("awake", context)?.act == .letSleep)
        #expect(first("awake 1h", context)?.act == .stayAwake(3600))
    }

    @Test func music() {
        #expect(first("next", full)?.act == .media(.next))
        #expect(LineReader.read("play", in: full).allSatisfy { $0.act != .media(.playPause) })
        #expect(!LineReader.read("next", in: Self.context()).contains { $0.kind == .media })
    }

    @Test func notes() {
        #expect(first("note buy milk: 2 l")?.act == .note("buy milk: 2 l"))
        #expect(first("Todo Call Priya")?.act == .note("Call Priya"))
        #expect(first("the bank closes early")?.act == .note("the bank closes early"))
        #expect(first("remember that the bank closes early")?.act == .note("the bank closes early"))
        #expect(first("remember to call Priya")?.act == .note("call Priya"))
        #expect(first("remember the milk")?.act == .note("the milk"))
        // What has a sure answer is not offered as a note too.
        for line in ["5 km in miles", "15m tea", "3pm in Tokyo", "sqrt 16", "safari", "saf"] {
            #expect(!LineReader.read(line, in: full).contains { $0.kind == .note }, "\(line)")
        }
        #expect(LineReader.read("5 km + 2 kg", in: full).contains { $0.kind == .note })
        #expect(first("notebook shop")?.act == .note("notebook shop"))
        var context = Self.context()
        context.keepsNotes = false
        #expect(first("note buy milk", context)?.state == .refused)
        #expect(first("the bank closes early", context) == nil)
    }

    // MARK: Snippets and commands

    @Test func snippets() {
        #expect(first("sig", full)?.act == .copySnippet(LineSnippet(name: "sig", text: "Best,\nAda")))
        #expect(first("sig", full)?.answer == "Best, Ada")
        #expect(first("addr", full)?.act == .copySnippet(LineSnippet(name: "address", text: "1 Main Street")))
        #expect(first("snippet iban: DE00 1234", full)?.act == .saveSnippet(LineSnippet(name: "iban", text: "DE00 1234")))
        #expect(first("save snippet home = https://example.com/a?b=c", full)?.act == .saveSnippet(LineSnippet(name: "home", text: "https://example.com/a?b=c")))
        #expect(first("snippet sig: Cheers", full)?.answer == "Replace “sig”")
        #expect(first("snippet sig", full)?.state == .partial)
        #expect(first("snippet sig:", full)?.act == LineAct.none)
    }

    @Test("A command is shown whole before it runs, and pasted text never ends in one")
    func commands() {
        let deploy = LineCommand(name: "deploy", script: "make deploy")
        #expect(first("deploy", full)?.act == .run(deploy, words: []))
        #expect(first("deploy", full)?.reading == "make deploy")
        #expect(first("deploy staging 'two words' $(whoami)", full)?.act == .run(deploy, words: ["staging", "'two", "words'", "$(whoami)"]))
        #expect(first("deploy a;b", full)?.reading == "make deploy 'a;b'")
        #expect(first("deploy it's", full)?.reading == "make deploy 'it'\\''s'")
        // Only the whole name runs it. A part of the name finishes that.
        #expect(first("dep", full)?.act == .complete("deploy "))
        var pasted = full
        pasted.mayRunCommands = false
        for line in ["deploy", "deploy now", "dep"] {
            #expect(!LineReader.read(line, in: pasted).contains { if case .run = $0.act { true } else { false } })
        }
        #expect(first("deploy", pasted)?.state == .refused)
        #expect(!LineReader.read("deployment plan", in: full).contains { if case .run = $0.act { true } else { false } })
    }

    @Test("A command waits for the word it needs, and takes none where they would be lost or run by themselves")
    func commandWords() {
        var context = full
        context.commands = [LineCommand(name: "clean", script: "rm -rf ~/builds/$1"), LineCommand(name: "make", script: "make all\nmake install"),
                            LineCommand(name: "safari", script: "x"), LineCommand(name: "safari reset", script: "y"), LineCommand(name: "column", script: "awk '{print $1}'")]
        #expect(first("clean", context)?.state == .partial)
        #expect(first("clean old", context)?.reading == "rm -rf ~/builds/$1 ← old")
        #expect(first("make", context)?.reading == "make all ⏎ make install")
        #expect(first("make x", context)?.state == .refused)
        #expect(first("column a", context)?.reading == "awk '{print $1}' a")
        // The app's own name is the app, whatever a command that begins like it does.
        context.commands.remove(at: 2)
        #expect(first("safari", context)?.act == .open(path: "/Applications/Safari.app"))
    }

    @Test func theLongestCompleteCommandNameWins() {
        var context = full
        let preview = LineCommand(name: "build preview", script: "echo second")
        context.commands = [LineCommand(name: "build", script: "echo first"), preview]
        #expect(first("build preview", context)?.act == .run(preview, words: []))
        #expect(first("build preview debug", context)?.act == .run(preview, words: ["debug"]))
    }

    @Test func onlyTheWholeNameStopsATimerOrCommand() {
        var context = full
        context.runs = [.init(id: "serve", name: "serve")]
        for name in ["Team", "Teach", "Teapot"] {
            context.timers.insert(.init(id: ActivityID(name), label: name, isRunning: true), at: 0)
            context.runs.insert(.init(id: ActivityID(name), name: "serve " + name), at: 0)
        }
        #expect(first("stop tea", context)?.act == .stopTimer("timer.2"))
        #expect(first("stop serve", context)?.act == .stopRun("serve"))
        #expect(first("stop te", context)?.act == .complete("stop Teapot"))
        #expect(first("kill serv", context)?.act == .complete("kill serve Teapot"))
        #expect(first("pause tea", context)?.act == .toggleTimer("timer.2"))
        #expect(first("add 5 min to tea", context)?.act == .addTime("timer.2", by: 300))
        context.runs.insert(.init(id: "team", name: "Team"), at: 0)
        #expect(first("stop tea", context)?.act == .stopTimer("timer.2"))
    }

    @Test("A command that runs can be stopped by name")
    func runs() {
        var context = full
        context.runs = [.init(id: "line.run.2", name: "serve")]
        #expect(first("stop serve", context)?.act == .stopRun("line.run.2"))
        #expect(first("stop bread", context)?.act == .stopTimer("timer.1"))
    }

    @Test("A snippet's text is shown once its whole name is there")
    func snippetText() {
        #expect(first("addr", full)?.answer == "Copy address")
        #expect(first("address", full)?.answer == "1 Main Street")
    }

    // MARK: Places

    @Test func places() {
        #expect(first("safari", full)?.act == .open(path: "/Applications/Safari.app"))
        #expect(first("saf", full)?.act == .open(path: "/Applications/Safari.app"))
        #expect(first("vsc", full)?.act == .open(path: "/Applications/Visual Studio Code.app"))
        #expect(first("cafe", full)?.act == .open(path: "/Applications/Café.app"))
        #expect(first("open code", full)?.act == .open(path: "/Applications/Visual Studio Code.app"))
        #expect(first("shelf", full)?.act == .show(.activity("shelf")))
        #expect(first("settings", full)?.act == .settings)
        #expect(first("open invoice", full)?.act == .open(path: "/tmp/invoice-march.pdf"))
    }

    /// A key that was copied must not come up because its first letters were typed.
    @Test func noClipIsShownBeforeItIsAskedFor() {
        #expect(first("clip monday", full)?.answer == "safe travels, see you on Monday")
        for line in ["travels", "saf", "see you", "safe travels, see you on Monday"] {
            #expect(!LineReader.read(line, in: full).contains { $0.answer.contains("travels") }, "\(line)")
        }
        #expect(LineReader.read("travels", in: full).last?.act == .complete("clip travels"))
        #expect(!LineReader.read("safari", in: full).contains { $0.kind == .clip })
        #expect(!LineReader.read("travels", in: Self.context()).contains { $0.kind == .clip })
    }

    @Test("Tab finishes the word that has begun")
    func ghosts() {
        #expect(LineReader.ghost(for: "saf", first("saf", full)) == "ari")
        #expect(LineReader.ghost(for: "SAF", first("SAF", full)) == "ari")
        #expect(LineReader.ghost(for: "vsc", first("vsc", full)) == "")
        #expect(LineReader.ghost(for: "tim", first("tim")) == "er ")
        #expect(LineReader.ghost(for: "18% of 240", first("18% of 240")) == "")
    }

    @Test("A word that has begun shows what it can do")
    func hints() {
        #expect(first("timer")?.act == .complete("timer "))
        #expect(first("rem")?.answer == "remind me to stretch in 20 min")
        #expect(first("note")?.act == .complete("note "))
        #expect(LineReader.read("", in: full).isEmpty)
        #expect(LineReader.read("  \n ", in: full).isEmpty)
        for example in LineReader.examples { #expect(!LineReader.read(example, in: full).isEmpty, "\(example)") }
    }

    @Test func undo() {
        #expect(first("undo") == nil || first("undo")?.kind != .undo)
        var context = Self.context()
        context.undo = "the Tea timer"
        #expect(first("undo", context)?.act == .undo)
        #expect(first("undo", context)?.answer == "Undo the Tea timer")
    }

    // MARK: Clocks

    @Test("Time zones", arguments: [
        ("3pm in Tokyo", "6:30 PM in Tokyo", "3:00 PM here"), ("9am PT to IST", "10:30 PM in IST", "9:00 AM in PT"), ("3pm Tokyo", "11:30 AM here", "3:00 PM in Tokyo"),
        ("9:30 am new york in london", "2:30 PM in London", "9:30 AM in New York"), ("15:00 utc", "8:30 PM here", "3:00 PM in UTC"),
        ("9pm in sydney", "2:30 AM in Sydney, the next day", "9:00 PM here"), ("3am in sf", "1:30 PM in SF, the day before", "3:00 AM here"),
        ("time in tokyo", "5:30 PM in Tokyo", "3 h 30 min ahead of here"), ("new york time", "3:30 AM in New York", "10 h 30 min behind here"),
        ("time in delhi", "2:00 PM in Delhi", "Same time as here"), ("noon utc+5:45", "11:45 AM here", "12:00 PM in UTC+5:45"), ("now in london", "8:30 AM in London", "5 h 30 min behind here"),
        ("6pm est to here", "4:30 AM here, the next day", "6:00 PM in EST"),
    ])
    func zones(line: String, answer: String, reading: String) {
        #expect(first(line)?.answer == answer)
        #expect(first(line)?.reading == reading)
    }

    @Test("A time with a place can be meant either way, so both are there")
    func bothWays() {
        let readings = LineReader.read("3pm in Tokyo", in: Self.context()).filter { $0.kind == .time }
        #expect(readings.map(\.answer) == ["6:30 PM in Tokyo", "11:30 AM here"])
        #expect(readings.map(\.reading) == ["3:00 PM here", "3:00 PM in Tokyo"])
    }

    @Test("Summer time counts where it is summer")
    func summer() {
        var context = Self.context("Europe/London")
        context.now = Date(timeIntervalSince1970: 1_783_000_000)
        #expect(first("9am PST", context)?.answer == "5:00 PM here")
        #expect(first("12:00 gmt", context)?.answer == "1:00 PM here")
    }

    @Test("Clocks and lengths", arguments: [
        ("9:30 to 17:15", "7 h 45 min"), ("9am - 5:30pm", "8 h 30 min"), ("from 9am to 5pm", "8 h"), ("9am-5pm", "8 h"), ("11pm to 7am", "8 h"),
        ("now + 90 min", "3:30 PM"), ("3pm - 45 min", "2:15 PM"), ("90 min before 6pm", "4:30 PM"), ("90 min from now", "3:30 PM"), ("2h ago", "12:00 PM"),
        ("now + 12h", "2:00 AM, the next day"), ("9:30 to 5:30", "8 h"), ("9am to 5:30", "8 h 30 min"), ("10pm to 6:30", "8 h 30 min"), ("2:15 to 4:00", "1 h 45 min"),
    ])
    func clocks(line: String, answer: String) {
        #expect(first(line)?.answer == answer)
    }

    @Test("Dates", arguments: [
        ("days until 25 dec", "359 days", "Until Sat, Dec 25, 2027"), ("days until dec 31", "0 days", "Until Thu, Dec 31, 2026"), ("days since 2026-01-01", "364 days", "Since Thu, Jan 1, 2026"),
        ("how many days until new year", "1 day", "Until Fri, Jan 1, 2027"), ("days between 2024-01-01 and 2024-03-01", "60 days", "Mon, Jan 1, 2024 to Fri, Mar 1, 2024"),
        ("weeks until 25 dec", "51 weeks 2 days", "Until Sat, Dec 25, 2027"), ("today + 45 days", "Sun, Feb 14, 2027", "45 days after Thu, Dec 31, 2026"),
        ("2 weeks from today", "Thu, Jan 14, 2027", "14 d after Thu, Dec 31, 2026"), ("in 3 weeks", "Thu, Jan 21, 2027", "21 days from today"), ("christmas", "Sat, Dec 25, 2027", "In 359 days"),
        ("4 july 2027", "Sun, Jul 4, 2027", "In 185 days"), ("july 4th, 2027", "Sun, Jul 4, 2027", "In 185 days"), ("friday", "Fri, Jan 1, 2027", "Tomorrow"),
        ("tomorrow", "Fri, Jan 1, 2027", "Tomorrow"), ("feb 29", "Tue, Feb 29, 2028", "In 425 days"), ("2026-12-25", "Fri, Dec 25, 2026", "6 days ago"),
        ("12/3/2027", "Fri, Dec 3, 2027", "In 337 days"), ("25.12.2027", "Sat, Dec 25, 2027", "In 359 days"), ("days until 12/25/2027", "359 days", "Until Sat, Dec 25, 2027"),
        ("in 10,000 days", "Mon, May 18, 2054", "10,000 days from today"), ("two weeks from today", "Thu, Jan 14, 2027", "14 d after Thu, Dec 31, 2026"),
    ])
    func dates(line: String, answer: String, reading: String) {
        #expect(first(line)?.answer == answer)
        #expect(first(line)?.reading == reading)
    }

    @Test("A date in numbers goes by this place, shows the other way too, and is nothing to divide")
    func numberedDates() {
        let british = LineReader.read("3/12/2027", in: Self.context(locale: "en_GB")).filter { $0.kind == .date }.map(\.answer)
        #expect(british.count == 2 && british[0].contains("3 Dec") && british[1].contains("12 Mar"), "\(british)")
        #expect(LineReader.read("12/25/2027", in: Self.context(locale: "en_GB")).map(\.kind).filter { $0 == .date }.count == 1)
        for line in ["12/3/2027", "2026-12-25", "25-12-2027"] { #expect(!LineReader.read(line, in: Self.context()).contains { $0.kind == .sum }, "\(line)") }
    }

    @Test("A day that is on no calendar, or that reads two ways, is no date", arguments: ["30 feb", "feb 30 2027", "2027-02-30", "3/4", "32 jan", "13/25/2026"])
    func noDates(line: String) {
        #expect(!LineReader.read(line, in: Self.context()).contains { $0.kind == .date })
    }

    @Test("Any words are read, with numbers of any size, and nothing breaks", arguments: 0..<4)
    func anyWords(seed: UInt64) {
        let words = ["in", "to", "at", "of", "is", "what", "%", "+", "-", "*", "/", "(", ")", "=", "5", "0", "3pm", "15:30", "99999999999999999999", "999999999999999999",
                     "1e100", "1e-100", "0.0000001", "days", "weeks", "h", "min", "s", "km", "miles", "kg", "$", "usd", "until", "since", "between", "and", "from", "now",
                     "before", "after", "ago", "timer", "remind", "me", "focus", "awake", "for", "add", "stop", "pause", "tokyo", "utc", "utc+99", "time", "here", "today",
                     "tomorrow", "25", "dec", "feb", "30", "9999", "0xff", "hex", "binary", "ans", "off", "on", "tip", "crore", "million", "k", "half", "an", "how", "many", "snippet", ":", "note",
                     "open", "clip", "undo", "change", "as", "a", "mod", "!", "^", "sqrt", "#fff", "rgb(1,2,3)", "🍏", "ß", "٣", "१२", "\u{202E}", "’", ",", "."]
        var random = SplitMix64(seed: seed), context = full
        context.undo = "that"
        context.lastAnswer = Decimal(string: "9e120")
        for _ in 0..<6000 {
            let line = (0..<Int.random(in: 1...9, using: &random)).map { _ in words.randomElement(using: &random)! }
                .joined(separator: Int.random(in: 0...4, using: &random) == 0 ? "" : " ")
            for reading in LineReader.read(line, in: context) {
                #expect(!reading.answer.isEmpty, "\(line)")
                #expect(reading.state != .ready || (reading.act != .none && !reading.verb.isEmpty), "\(line): \(reading.answer)")
            }
        }
        #expect(first("in 99999999999999999999 days")?.kind != .date)
        // Exactly as many days as no whole number holds.
        #expect(first("in 442721857769029238784h30")?.kind != .date)
        #expect(first("442721857769029238784h30 ago")?.kind != .time)
        #expect(first("focus 999999999999999999")?.state == .refused)
        #expect(first("awake 999999999999999999")?.state == .refused)
    }

    // MARK: Colours

    @Test func colours() {
        #expect(first("#3b82f6")?.act == .copy("rgb(59, 130, 246)", shown: "rgb(59, 130, 246)"))
        #expect(first("#fff")?.answer == "rgb(255, 255, 255)")
        #expect(first("rgb(59,130,246)")?.answer == "#3B82F6")
        #expect(first("#3b82f6")?.color != nil)
        for line in ["#12", "#ggg", "rgb(1,2)", "rgb(300,0,0)", "#"] { #expect(!LineReader.read(line, in: Self.context()).contains { $0.kind == .colour }) }
    }
}
