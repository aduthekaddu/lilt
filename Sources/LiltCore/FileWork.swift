import Foundation

/// One transform the user asked for, as the island shows it: what it works on, how far it is and what came of it.
public struct FileWork: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// The share that is done, or nil while that is not known.
        case working(Double?)
        /// The files it made. They are on the shelf, beside the ones they were made from.
        case made([String], summary: String)
        case read(FileReading)
        case failed(title: String, reason: String)
    }

    /// Tells this one apart from every other since launch.
    public let number: Int
    public let kind: FileTransformKind
    /// The files it reads, by path.
    public let files: [String]
    public var phase: Phase
    /// Its Copy button was pressed.
    public var isCopied = false
    /// Another one has the encoder, and it is next.
    public var isWaiting = false
    /// How much smaller it made the files, for one that is there to do that.
    public var saving: FileSaving?
    /// The sizes it can be given instead, for a video on its own.
    public var sizes: SizeChoice?
    /// The one that was chosen on the slider, in bytes.
    public var limit: Int64?
    /// Why the size that was asked for last could not be made.
    public var remark: String?
    /// It has stood still for so long that macOS has to be getting something ready for it (`FileTransformKind.preparation`).
    public var isPreparing = false

    public init(number: Int, kind: FileTransformKind, files: [String], phase: Phase = .working(nil)) {
        self.number = number
        self.kind = kind
        self.files = files
        self.phase = phase
    }

    public static let source = "transform"
    public var activityID: ActivityID { Self.activityID(number) }
    public static func activityID(_ number: Int) -> ActivityID { ActivityID("\(source).\(number)") }
    /// The number of the one an activity stands for.
    public static func number(of id: ActivityID) -> Int? {
        id.rawValue.hasPrefix("\(source).") ? Int(id.rawValue.dropFirst(source.count + 1)) : nil
    }

    public var isWorking: Bool { if case .working = phase { true } else { false } }
    public var isDone: Bool {
        switch phase {
        case .made, .read: true
        case .working, .failed: false
        }
    }

    public var progress: Double? { if case .working(let share) = phase { share } else { nil } }
    public var reading: FileReading? { if case .read(let reading) = phase { reading } else { nil } }
    public var made: [String] { if case .made(let files, _) = phase { files } else { [] } }

    /// The sizes its slider offers and the one the copy has. Nil while there is no slider on its page.
    public var slider: (sizes: SizeChoice, size: Int64)? {
        guard !isWorking, let sizes, let saving else { return nil }
        return (sizes, saving.after)
    }

    /// "portrait.jpg", or "4 files".
    public var subject: String { files.count == 1 ? Self.name(files[0]) : "\(files.count) files" }

    public var title: String {
        switch phase {
        case .working: isWaiting ? "Next in line" : limit.map { "Fitting it in \(Self.size($0))" } ?? kind.doing
        case .made: limit.map { "Fits in \(Self.size($0))" } ?? kind.done
        case .read(let reading): reading.title
        case .failed(let title, _): title
        }
    }

    public var detail: String {
        switch phase {
        case .working: isPreparing ? kind.preparation ?? subject : subject
        case .made where remark != nil: remark ?? ""
        // How much was saved is what counts, and there is not room for the name too.
        case .made(let files, let summary): files.count == 1 && saving == nil ? "\(Self.name(files[0])) · \(summary)" : summary
        case .read(let reading): reading.detail
        case .failed(_, let reason): reason
        }
    }

    public var symbol: String { if case .failed = phase { "exclamationmark.triangle.fill" } else { kind.symbol } }

    public enum Action: String, Sendable {
        case stop, copy, show, undo, openLink
        /// Copies the reading that could not go to the clipboard at once.
        case copyText
    }

    public var actions: [ActivityAction] {
        func button(_ action: Action, _ title: String, _ symbol: String) -> ActivityAction {
            let isCopied = action == .copy && isCopied
            return ActivityAction(id: action.rawValue, title: isCopied ? "Copied" : title, symbol: isCopied ? "checkmark" : symbol)
        }
        switch phase {
        case .working: return [button(.stop, "Stop", "stop.fill")]
        case .made(let files, _):
            let copy = kind.hasPage && files.count == 1 ? [button(.copy, "Copy", "doc.on.doc")] : []
            return copy + [button(.show, "Show", "folder"), button(.undo, "Undo", "arrow.uturn.backward")]
        case .read(let reading):
            let copyText = reading.copied == nil && reading.clipboardText != nil
                ? [button(.copyText, reading.text.isEmpty ? "Copy" : "Copy Text", "doc.on.doc")] : []
            let codeButtons: [ActivityAction] = switch reading.code?.content {
            // Without any words the code itself is on the clipboard already.
            case .link: [button(.openLink, "Open", "safari")] + (reading.text.isEmpty ? [] : [button(.copy, "Copy Link", "link")])
            case .wifi(_, password: _?): [button(.copy, "Copy Password", "key.fill")]
            case .words where !reading.text.isEmpty: [button(.copy, "Copy Code", "doc.on.doc")]
            case .signIn: [button(.copy, "Copy Secret", "key.fill")]
            case .words, .wifi, nil: []
            }
            return codeButtons + copyText
        case .failed: return []
        }
    }

    static func name(_ path: String) -> String { AgentText.visible((path as NSString).lastPathComponent) }
    /// "3.4 MB"
    public static func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }
}

/// What a file took before and takes now.
public struct FileSaving: Equatable, Sendable {
    public var before: Int64
    public var after: Int64

    public init(before: Int64, after: Int64) {
        self.before = before
        self.after = after
    }

    /// What is left of it, as a share.
    public var share: Double { before > 0 ? min(1, max(0, Double(after) / Double(before))) : 1 }
    /// In whole percents, and never one hundred.
    public var percent: Int { min(99, Int(((1 - share) * 100).rounded())) }
}

/// How a transform ended.
public enum FileWorkOutcome: Equatable, Sendable {
    /// The island always shows a result that left something out.
    case made([String], summary: String, leaving: [FileTransformRefusal] = [])
    /// The original changed after the island offered another size.
    case originalChanged
    case read(FileReading)
    case nothing([FileTransformRefusal])
}

public enum FileWorkEvent: Equatable, Sendable {
    case start(FileTransformKind, files: [String])
    case progressed(Int, Double)
    case finished(Int, FileWorkOutcome, saving: FileSaving? = nil, sizes: SizeChoice? = nil)
    /// The user wants what it made in so many bytes instead.
    case resize(Int, Int64)
    /// It has been running for `FileWorkLedger.patience`.
    case tookLong(Int)
    /// It came this far `FileWorkLedger.stillness` ago.
    case stoodStill(Int, at: Double)
    /// The user called it off, or is done with its result.
    case dismiss(Int)
    case copied(Int)
    /// The text now occupies the clipboard after an explicit press.
    case copiedText(Int)
    /// Undo found a file that was worked on since it was made.
    case keptChanged(Int)
    /// Its page came on screen, or left it.
    case viewed(Int, Bool)
    /// The time of its result is up, unless it was given another since.
    case expired(Int, deadline: Int)
    /// The shelf was turned off, or Lilt quits. Nothing goes on, and nothing that waits begins. What was made stays where it is.
    case allOff
}

public enum FileWorkEffect: Equatable, Sendable {
    case run(FileWork)
    /// Stop working on it. What it has made so far goes too.
    case stop(Int)
    case publish(Activity, alert: Bool)
    case end(ActivityID)
    /// Send `tookLong` after so many seconds.
    case tellIfLong(Int, after: TimeInterval)
    /// Send `stoodStill` with this share after so many seconds.
    case tellIfStill(Int, at: Double, after: TimeInterval)
    /// Send `expired` with this deadline after so many seconds.
    case expire(Int, deadline: Int, after: TimeInterval)
}

/// The transforms that run and those whose result can still be seen, with every rule about them.
///
/// - **What shows.** One whose result is something to look at (`FileTransformKind.hasPage`) is on the island from the
///   start. Any other shows only once it takes long, and then with its result, or when it left anything out.
/// - **One after the other.** Of those that need the video encoder (`FileTransformKind.isHeavy`) one runs, and the others
///   wait for it in the order they were asked for.
/// - **Another size.** A finished video can be made once more in another size (`resize`), on the same page. The copy that is
///   there stays until the new one is, and stopping goes back to it.
/// - **Twice.** The same transform of the same files, started again while it runs, is the one that runs.
/// - **Standing still.** What macOS has to get ready for it the first time is said, once (`preparation`).
/// - **Results** stay for a while, and as long as somebody looks at them.
public struct FileWorkLedger: Sendable {
    /// What takes no longer than this comes and goes without a word.
    public static let patience: TimeInterval = 1
    /// How long one that says how far it is may stand before the island says why.
    public static let stillness: TimeInterval = 3
    /// How long a result stays, in seconds on screen.
    public static let resultStay: TimeInterval = 8

    private struct Entry: Sendable {
        var work: FileWork
        var startedAt: Date
        var isShown: Bool
        /// How many views show it: on the way from half the island to all of it, both do.
        var viewers = 0
        var isViewed: Bool { viewers > 0 }
        var deadline = 0
        /// The result that is there while it is made in another size.
        var former: FileWork?
        /// Its place among those that wait.
        var turn: Int
    }

    private var entries: [Int: Entry] = [:]
    private var last = 0
    private var lastTurn = 0
    /// The kinds macOS got ready for since launch. A slow Mac does not say it again.
    private var prepared: Set<FileTransformKind> = []

    public init() {}

    public func work(_ number: Int) -> FileWork? { entries[number]?.work }
    /// That of the one that starts next.
    public var nextNumber: Int { last + 1 }
    public var running: [FileWork] { entries.values.map(\.work).filter(\.isWorking).sorted { $0.number < $1.number } }

    /// The one that already does this.
    public func running(_ kind: FileTransformKind, _ files: [String]) -> FileWork? {
        // One that is made again in a size chosen by hand is not what a menu asks for.
        running.first { $0.kind == kind && $0.limit == nil && (kind.isOrdered ? $0.files == files : Set($0.files) == Set(files)) }
    }

    public mutating func reduce(_ event: FileWorkEvent, now: Date) -> [FileWorkEffect] {
        switch event {
        case .start(let kind, let files):
            guard !files.isEmpty, running(kind, files) == nil else { return [] }
            var work = FileWork(number: nextNumber, kind: kind, files: files)
            work.isWaiting = kind.isHeavy && running.contains { $0.kind.isHeavy }
            last = work.number
            entries[last] = Entry(work: work, startedAt: now, isShown: kind.hasPage || work.isWaiting, turn: nextTurn())
            return publish(last, alert: false) + (work.isWaiting ? [] : [.run(work)]) + (kind.hasPage || work.isWaiting ? [] : [.tellIfLong(last, after: Self.patience)])

        case .progressed(let number, let share):
            // Whole percents, so that a long one does not draw the island more often than it can be seen.
            let share = (min(1, max(0, share)) * 100).rounded(.down) / 100
            guard let work = entries[number]?.work, work.isWorking, share > work.progress ?? -1 else { return [] }
            entries[number]?.work.phase = .working(share)
            settle(number)
            let canStand = work.kind.preparation != nil && !prepared.contains(work.kind)
            return publish(number, alert: false) + (canStand ? [.tellIfStill(number, at: share, after: Self.stillness)] : [])

        case .stoodStill(let number, let share):
            guard let work = entries[number]?.work, work.progress == share, !work.isPreparing, !prepared.contains(work.kind) else { return [] }
            entries[number]?.work.isPreparing = true
            return publish(number, alert: false)

        case .tookLong(let number):
            guard let entry = entries[number], entry.work.isWorking, !entry.isShown else { return [] }
            entries[number]?.isShown = true
            return publish(number, alert: false)

        case .finished(let number, let outcome, let saving, let sizes):
            guard let entry = entries[number], entry.work.isWorking else { return [] }
            entries[number]?.work.saving = saving
            entries[number]?.work.sizes = sizes ?? entry.work.sizes
            defer { entries[number]?.former = nil }
            settle(number)
            switch outcome {
            case .made(let files, let summary, let refusals):
                guard entry.isShown || !refusals.isEmpty else {
                    entries[number] = nil
                    return startNext()
                }
                entries[number]?.isShown = true
                entries[number]?.work.phase = .made(files, summary: summary)
            case .originalChanged:
                guard let former = entry.former else { return [] }
                entries[number]?.work = former
                entries[number]?.work.sizes = nil
                entries[number]?.work.remark = "The original changed. Start again to choose another size."
            case .read(let reading):
                entries[number]?.work.phase = .read(reading)
            case .nothing(let refusals) where entry.former != nil:
                entries[number]?.work = entry.former ?? entry.work
                entries[number]?.work.remark = refusals.contains(.noSpace) ? "Not enough space on the disk for another size." : "It could not be made in that size."
            case .nothing(let refusals):
                let words = FileTransformPlan.refusal(entry.work.kind, of: entry.work.files.map { ($0 as NSString).lastPathComponent }, because: refusals)
                entries[number]?.work.phase = .failed(title: words.title, reason: words.reason)
                entries[number]?.isShown = true
            }
            return publish(number, alert: true) + startDeadline(number) + startNext()

        case .resize(let number, let bytes):
            guard let entry = entries[number], entry.work.isDone, let sizes = entry.work.sizes, bytes != entry.work.limit ?? entry.work.kind.limit else { return [] }
            var work = entry.work
            work.phase = .working(nil)
            (work.saving, work.isCopied, work.remark) = (nil, false, nil)
            work.limit = min(sizes.largest, max(sizes.smallest, bytes))
            work.isWaiting = running.contains { $0.kind.isHeavy }
            entries[number]?.former = entry.work
            entries[number]?.work = work
            let turn = nextTurn()
            entries[number]?.turn = turn
            return publish(number, alert: false) + (work.isWaiting ? [] : [.run(work)])

        case .dismiss(let number):
            if let former = entries[number]?.former {
                entries[number]?.former = nil
                entries[number]?.work = former
                return [.stop(number)] + publish(number, alert: false) + startDeadline(number) + startNext()
            }
            guard let entry = entries.removeValue(forKey: number) else { return [] }
            return (entry.work.isWorking ? [.stop(number)] : []) + (entry.isShown ? [.end(entry.work.activityID)] : []) + startNext()

        case .copiedText(let number):
            guard var reading = entries[number]?.work.reading else { return [] }
            reading.copiedByHand()
            entries[number]?.work.phase = .read(reading)
            return publish(number, alert: false)

        case .copied(let number):
            guard let work = entries[number]?.work, !work.isCopied else { return [] }
            entries[number]?.work.isCopied = true
            return publish(number, alert: false)

        case .keptChanged(let number):
            guard let work = entries[number]?.work, work.isDone else { return [] }
            entries[number]?.work.phase = .failed(title: work.made.count == 1 ? "\(FileWork.name(work.made[0])) stays" : "The changed files stay",
                                                  reason: "Something may have been changed since it was made.")
            entries[number]?.work.saving = nil
            entries[number]?.work.sizes = nil
            return publish(number, alert: false) + startDeadline(number)

        case .viewed(let number, let isViewed):
            guard let entry = entries[number] else { return [] }
            entries[number]?.viewers = max(0, entry.viewers + (isViewed ? 1 : -1))
            return startDeadline(number)

        case .expired(let number, let deadline):
            guard let entry = entries[number], entry.deadline == deadline, !entry.isViewed, !entry.work.isWorking else { return [] }
            entries[number] = nil
            return [.end(entry.work.activityID)]

        case .allOff:
            defer { entries = [:] }
            return entries.values.sorted { $0.work.number < $1.work.number }.flatMap {
                ($0.work.isWorking ? [.stop($0.work.number)] : []) + ($0.isShown ? [.end($0.work.activityID)] : []) as [FileWorkEffect]
            }
        }
    }

    private mutating func nextTurn() -> Int {
        lastTurn += 1
        return lastTurn
    }

    /// The first of those that wait, once nothing keeps the encoder.
    private mutating func startNext() -> [FileWorkEffect] {
        guard !running.contains(where: { $0.kind.isHeavy && !$0.isWaiting }),
              let next = entries.values.filter({ $0.work.isWorking && $0.work.isWaiting }).min(by: { $0.turn < $1.turn })?.work else { return [] }
        entries[next.number]?.work.isWaiting = false
        return publish(next.number, alert: false) + (entries[next.number].map { [.run($0.work)] } ?? [])
    }

    /// It goes on, so macOS is ready.
    private mutating func settle(_ number: Int) {
        guard let work = entries[number]?.work, work.isPreparing else { return }
        prepared.insert(work.kind)
        entries[number]?.work.isPreparing = false
    }

    private func publish(_ number: Int, alert: Bool) -> [FileWorkEffect] {
        guard let entry = entries[number], entry.isShown else { return [] }
        return [.publish(Activity(id: entry.work.activityID, source: FileWork.source, priority: .active, content: .files(entry.work),
                                  startedAt: entry.startedAt), alert: alert)]
    }

    /// Counts again from now, also for one that was looked at until now.
    private mutating func startDeadline(_ number: Int) -> [FileWorkEffect] {
        guard let entry = entries[number], !entry.isViewed, !entry.work.isWorking else { return [] }
        entries[number]?.deadline += 1
        return [.expire(number, deadline: entry.deadline + 1, after: Self.resultStay)]
    }
}
