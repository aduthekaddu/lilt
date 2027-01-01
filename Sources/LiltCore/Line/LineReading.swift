import Foundation

/// What Return does with a line.
public enum LineAct: Equatable, Sendable {
    public static let source = "line"
    public static let receiptID: ActivityID = "line"

    /// Copies an answer: the digits alone, or `shown` with its groups and its unit.
    case copy(String, shown: String)
    case startTimer(TimeInterval, label: String)
    case toggleTimer(ActivityID)
    case addTime(ActivityID, by: TimeInterval)
    case stopTimer(ActivityID)
    case focus(TimeInterval)
    /// Nil: until it is turned off.
    case stayAwake(TimeInterval?)
    case letSleep
    case media(LineMedia)
    case note(String)
    case copySnippet(LineSnippet)
    case saveSnippet(LineSnippet)
    /// Runs a command the user set up, with these words after it.
    case run(LineCommand, words: [String])
    /// Stops a command that runs.
    case stopRun(ActivityID)
    /// Opens an app or a file.
    case open(path: String)
    case show(ExpandedPage)
    case settings
    case copyClip(UUID)
    case undo
    /// Puts this on the line, for the user to go on from.
    case complete(String)
    case none

    /// The part that does it, and that has to be on for it.
    public var part: LiltPart? {
        switch self {
        case .startTimer, .toggleTimer, .addTime, .stopTimer, .focus: .timers
        case .stayAwake, .letSleep: .stayAwake
        case .media: .nowPlaying
        case .note, .copyClip: .clipboard
        case .copy, .copySnippet, .saveSnippet, .run, .stopRun, .open, .show, .settings, .undo, .complete, .none: nil
        }
    }

    /// Whether this ends when `old` did, some time later: "focus until 5pm" is shorter with every second. After 5 it is a day longer.
    public func isLater(than old: LineAct) -> Bool {
        switch (self, old) {
        case (.focus(let new), .focus(let old)), (.stayAwake(let new?), .stayAwake(let old?)): new <= old
        default: false
        }
    }
}

public enum LineMedia: String, Equatable, Sendable {
    case playPause, next, previous
}

/// A piece of text the user keeps under a short name.
public struct LineSnippet: Equatable, Sendable, Codable, Identifiable {
    public var name: String
    public var text: String
    public var id: String { name.lowercased() }

    public init(name: String, text: String) {
        self.name = name
        self.text = text
    }
}

/// A shell command the user set up in Settings, under a short name.
public struct LineCommand: Equatable, Sendable, Codable, Identifiable {
    public var name: String
    public var script: String
    /// Whether the last line it wrote stands on the closed island, where others can see it.
    public var showsOutput: Bool
    public var id: String { name.lowercased() }

    public init(name: String, script: String, showsOutput: Bool = false) {
        self.name = name
        self.script = script
        self.showsOutput = showsOutput
    }
}

/// One way to understand a line.
public struct LineReading: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case sum, unit, colour, time, date, timer, focus, awake, media, note, snippet, command, app, page, clip, file, undo, hint
    }

    public enum State: Sendable {
        case ready
        /// The line ends too early. This is what it comes to so far, and Return does nothing with it.
        case partial
        /// Understood, and it cannot be done. `answer` says why.
        case refused
    }

    public var kind: Kind
    public var state: State
    /// What stands after the typed words: the answer, or what Return will do.
    public var answer: String
    /// How the line was understood, or what else there is to know about the answer.
    public var reading: String
    /// What the Return key does, in one word.
    public var verb: String
    public var act: LineAct
    /// The whole line, for Tab to finish a word that has begun.
    public var completes: String?
    public var color: ActivityColor?
    /// Nothing says that the user means this, as with a note that any words could be. It stands there quietly.
    public var isGuess: Bool

    public init(_ kind: Kind, _ answer: String, reading: String = "", verb: String = "", act: LineAct = .none, state: State = .ready,
                completes: String? = nil, color: ActivityColor? = nil, isGuess: Bool = false) {
        self.kind = kind
        self.state = state
        self.answer = answer
        self.reading = reading
        self.verb = verb
        self.act = act
        self.completes = completes
        self.color = color
        self.isGuess = isGuess
    }

    public var symbol: String {
        switch kind {
        case .sum: "equal"
        case .unit: "ruler"
        case .colour: "paintpalette.fill"
        case .time: "clock"
        case .date: "calendar"
        case .timer: "timer"
        case .focus: "brain.head.profile"
        case .awake: "cup.and.saucer.fill"
        case .media:
            switch act {
            case .media(.next): "forward.fill"
            case .media(.previous): "backward.fill"
            default: "playpause.fill"
            }
        case .note: "note.text"
        case .snippet: "text.quote"
        case .command: "terminal.fill"
        case .app: "app.dashed"
        case .page: act == .settings ? "gearshape.fill" : "rectangle.topthird.inset.filled"
        case .clip: "doc.on.clipboard"
        case .file: "doc.fill"
        case .undo: "arrow.uturn.backward"
        case .hint: "sparkles"
        }
    }
}

/// Everything about this Mac and this moment that a line can be about.
public struct LineContext: Sendable {
    public struct Place: Equatable, Sendable {
        public var name: String
        public var path: String
        /// `name` as it is compared: no capitals and no accents.
        let plain: String

        public init(name: String, path: String) {
            self.name = name
            self.path = path
            plain = LineNames.plain(name)
        }
    }

    public struct Page: Equatable, Sendable {
        public var title: String
        public var page: ExpandedPage

        public init(title: String, page: ExpandedPage) {
            self.title = title
            self.page = page
        }
    }

    public struct Timer: Equatable, Sendable {
        public var id: ActivityID
        public var label: String
        public var isRunning: Bool

        public init(id: ActivityID, label: String, isRunning: Bool) {
            self.id = id
            self.label = label
            self.isRunning = isRunning
        }
    }

    /// A command of the user's that runs.
    public struct Run: Equatable, Sendable, Identifiable {
        public var id: ActivityID
        public var name: String

        public init(id: ActivityID, name: String) {
            self.id = id
            self.name = name
        }

        /// A command gets time to finish before Force Stop appears.
        public enum Phase: Sendable, Equatable {
            /// The command still accepts Stop.
            case running
            /// Lilt is waiting for the command to exit.
            case stopping
            /// The command kept running after Stop.
            case canForceStop
        }

        /// What the island can offer while the command runs.
        public var phase: Phase = .running

        /// The line offers the same action as the command on the island.
        public var stopping: LineReading {
            switch phase {
            case .running: LineReading(.command, "Stop \(name)", reading: "It is running", verb: "Stop", act: .stopRun(id))
            case .stopping: LineReading(.command, "Stopping \(name)", reading: "Waiting for it to finish", state: .partial)
            case .canForceStop: LineReading(.command, "Force Stop \(name)", reading: "It is still running", verb: "Force Stop", act: .stopRun(id))
            }
        }
    }

    public var now: Date
    /// With the locale and the time zone.
    public var calendar: Calendar
    public var numbers: LineNumbers
    public var lastAnswer: Decimal?
    public var apps: [Place] = []
    public var files: [Place] = []
    public var snippets: [LineSnippet] = []
    public var commands: [LineCommand] = []
    /// False while the line holds text that was pasted. Someone else may have written that, so it must not end in a command.
    public var mayRunCommands = true
    /// Newest first.
    public var runs: [Run] = []
    public var clips: [ClipboardItem] = []
    public var pages: [Page] = []
    /// Newest first.
    public var timers: [Timer] = []
    public var isAwake = false
    /// Nil where nothing plays or could.
    public var isPlaying: Bool?
    public var keepsNotes = true
    /// What Undo would take back.
    public var undo: String?

    public init(now: Date, calendar: Calendar, numbers: LineNumbers? = nil, lastAnswer: Decimal? = nil) {
        self.now = now
        self.calendar = calendar
        self.numbers = numbers ?? LineNumbers(locale: calendar.locale ?? .current)
        self.lastAnswer = lastAnswer
    }

    var moment: LineMoment { LineMoment(now: now, calendar: calendar, numbers: numbers) }
}

/// How well typed words fit a name.
enum LineNames {
    static func plain(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// 100 for the name itself, less for its beginning, the beginning of one of its words, and its initials. Nil for no match.
    /// Both in `plain` letters.
    static func fit(_ typed: String, _ name: String) -> Int? {
        guard !typed.isEmpty else { return nil }
        if typed == name { return 100 }
        if name.hasPrefix(typed) { return 80 }
        let words = name.split { !$0.isLetter && !$0.isNumber }
        if words.dropFirst().contains(where: { name[$0.startIndex...].hasPrefix(typed) }) { return 60 }
        // vsc is Visual Studio Code.
        if typed.count > 1, words.count > 1, String(words.compactMap(\.first)).hasPrefix(typed) { return 50 }
        return nil
    }
}
