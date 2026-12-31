import AppKit
import LiltCore
import Testing
@testable import Lilt

/// The line as it is typed on: what the keys do before anything is done.
@MainActor
@Suite("Quick line")
struct QuickLineTests {
    /// A line whose acts are written down and not done.
    @MainActor
    private final class Desk {
        let line = QuickLine()
        var now = Date(timeIntervalSince1970: 1_798_705_800)
        var done: [LineAct] = []
        var refusal: String?

        init() {
            line.gather = { [unowned self] in
                var calendar = Calendar(identifier: .gregorian)
                calendar.locale = Locale(identifier: "en_US")
                calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
                var context = LineContext(now: now, calendar: calendar)
                context.apps = [.init(name: "Safari", path: "/Applications/Safari.app")]
                context.commands = [LineCommand(name: "deploy", script: "make deploy")]
                context.mayRunCommands = !line.typing.holdsPaste
                context.lastAnswer = line.book.lastAnswer(context.numbers)
                return context
            }
            line.perform = { [unowned self] _, act in
                if refusal == nil { done.append(act) }
                return refusal
            }
            line.remember = { [unowned self] entry in
                var book = line.book
                book.remember(entry)
                line.show(book)
            }
        }

        /// One key after the other.
        func type(_ text: String) { for key in text { line.type(line.text + String(key)) } }
    }

    @Test func returnTakesTheAnswerAndTheLineIsEmptyAgain() {
        let desk = Desk()
        desk.type("18% of 240")
        #expect(desk.line.chosen?.answer == "43.2")
        desk.line.accept()
        #expect(desk.done == [.copy("43.2", shown: "43.2")])
        #expect(desk.line.text.isEmpty && desk.line.readings.isEmpty)
        #expect(desk.line.tape == [.init(line: "18% of 240", answer: "43.2", copied: "43.2")])
    }

    @Test func optionReturnCopiesTheUnitToo() {
        let desk = Desk()
        desk.type("5 km in miles")
        desk.line.accept(whole: true)
        #expect(desk.done == [.copy("3.10686 mi", shown: "3.10686 mi")])
    }

    @Test func nothingHappensToALineThatIsNotFinished() {
        let desk = Desk()
        for text in ["", "12 *", "1/0", "42"] {
            desk.line.clear()
            desk.type(text)
            let refusals = desk.line.refusals
            desk.line.accept()
            #expect(desk.line.refusals == refusals + 1, "\(text)")
            #expect(desk.line.text == text)
        }
        #expect(desk.done.isEmpty)
    }

    @Test func whatCouldNotBeDoneStaysAndSaysWhy() {
        let desk = Desk()
        desk.refusal = "8 timers are the most"
        desk.type("15m tea")
        desk.line.accept()
        #expect(desk.line.text == "15m tea")
        #expect(desk.line.chosen?.answer == "8 timers are the most")
        #expect(desk.line.chosen?.state == .refused)
        #expect(desk.line.refusals == 1)
    }

    @Test func equalsClosesASumAndGoesOnFromItsAnswer() {
        let desk = Desk()
        desk.type("12*4=")
        #expect(desk.line.text == "48")
        // The answer is on the line, and after it stands the sum it came from.
        #expect(desk.line.chosen?.answer == "12*4")
        #expect(desk.line.chosen?.act == .copy("48", shown: "48"))
        #expect(desk.line.tape.count == 1)
        desk.type(" + 2")
        #expect(desk.line.chosen?.answer == "50")
        desk.type("=")
        #expect(desk.line.text == "50")
        // A digit now begins the next sum.
        desk.type("7*3")
        #expect(desk.line.text == "7*3")
        #expect(desk.line.chosen?.answer == "21")
        desk.line.accept()
        #expect(desk.line.tape.map(\.answer) == ["21", "50", "48"])
    }

    @Test func equalsKeepsAUnitAndACurrency() {
        let desk = Desk()
        desk.type("20% off $50=")
        #expect(desk.line.text == "$40")
        desk.type(" + $2")
        #expect(desk.line.chosen?.answer == "$42")
        desk.line.clear()
        desk.type("5 km + 3 km=")
        desk.type(" in m")
        #expect(desk.line.chosen?.answer == "8,000 m")
        // Copied again without a new sum: the tape stays as it is.
        desk.line.clear()
        desk.type("2*3=")
        let count = desk.line.tape.count
        desk.line.accept()
        #expect(desk.done.last == .copy("6", shown: "6"))
        #expect(desk.line.tape.count == count)
    }

    @Test func theLastAnswerHasAName() {
        let desk = Desk()
        desk.type("6*7")
        desk.line.accept()
        desk.type("ans / 2")
        #expect(desk.line.chosen?.answer == "21")
    }

    @Test func tabFinishesAWordAndThenGoesThroughTheReadings() {
        let desk = Desk()
        desk.type("saf")
        #expect(desk.line.ghost == "ari")
        desk.line.tab()
        #expect(desk.line.text == "safari")
        #expect(desk.line.ghost.isEmpty)
        desk.line.clear()
        desk.type("3pm in Tokyo")
        let answers = desk.line.readings.map(\.answer)
        desk.line.tab()
        #expect(desk.line.chosen?.answer == answers[1])
        desk.line.choose(forward: false)
        desk.line.choose(forward: false)
        #expect(desk.line.chosen?.answer == answers.last)
        #expect(desk.line.others.map(\.reading.answer) == Array(answers.dropLast()))
        // A key that changes nothing about the readings leaves the choice, and any other starts from the likeliest again.
        desk.type("!")
        #expect(desk.line.chosen?.answer == answers.last)
        desk.type(" and Paris")
        #expect(desk.line.choice == 0)
    }

    @Test func theUpKeyGoesBackThroughTheTape() {
        let desk = Desk()
        for sum in ["1+1", "2+2", "3+3"] {
            desk.type(sum)
            desk.line.accept()
        }
        desk.line.arrow(up: true)
        #expect(desk.line.text == "3+3")
        desk.line.arrow(up: true)
        desk.line.arrow(up: true)
        desk.line.arrow(up: true)
        #expect(desk.line.text == "1+1")
        desk.line.arrow(up: false)
        #expect(desk.line.text == "2+2")
        desk.line.arrow(up: false)
        desk.line.arrow(up: false)
        #expect(desk.line.text.isEmpty)
        desk.line.arrow(up: false)
        #expect(desk.line.text.isEmpty)
    }

    @Test func anEndThatComesNearerIsStillTheSame() {
        let desk = Desk()
        desk.type("focus until 5pm")
        desk.now += 5
        desk.line.accept()
        desk.type("stay awake until 6pm")
        desk.now += 5
        desk.line.accept()
        #expect(desk.done == [.focus(10_795), .stayAwake(14_390)])
        // Five has passed. The next one is tomorrow, and that is shown before anything starts.
        desk.type("focus until 5pm")
        desk.now += 10_800
        desk.line.accept()
        #expect(desk.done.count == 2 && desk.line.text == "focus until 5pm")
    }

    /// "at 5pm" is a length of time from now, and now is when Return is pressed.
    @Test func aTimerUntilATimeCountsFromReturn() {
        let desk = Desk()
        desk.type("ship at 5pm")
        #expect(desk.line.chosen?.act == .startTimer(10_800, label: "Ship"))
        desk.now += 600
        desk.line.accept()
        #expect(desk.done == [.startTimer(10_200, label: "Ship")])
        // Past it, the same words mean tomorrow. That is shown before it is done.
        desk.type("ship at 5pm")
        desk.now += 10_300
        desk.line.accept()
        #expect(desk.done.count == 1)
        #expect(desk.line.chosen?.answer == "Ship, tomorrow at 5:00 PM")
        desk.line.accept()
        #expect(desk.done.count == 2)
    }

    @Test func pastedTextNeverEndsInACommand() {
        let desk = Desk()
        desk.line.type("deploy")
        #expect(desk.line.typing.holdsPaste)
        #expect(desk.line.chosen?.state == .refused)
        desk.line.accept()
        desk.type(" now")
        desk.line.accept()
        #expect(desk.done.isEmpty)
        // Emptied, the line is the user's own again.
        desk.line.clear()
        desk.type("deploy")
        desk.line.accept()
        #expect(desk.done == [.run(LineCommand(name: "deploy", script: "make deploy"), words: [])])
    }

    @Test func aPartOfACommandsNameIsFinishedAndRunsNothing() {
        let desk = Desk()
        desk.type("dep")
        desk.line.accept()
        #expect(desk.line.text == "deploy " && desk.done.isEmpty)
        desk.line.accept()
        #expect(desk.done == [.run(LineCommand(name: "deploy", script: "make deploy"), words: [])])
    }

    @Test func aLineFromTheTapeAndANameFromOutsideEndInNoCommand() {
        let desk = Desk()
        desk.line.remember(.init(line: "deploy now", answer: "1", copied: "1"))
        desk.line.arrow(up: true)
        #expect(desk.line.text == "deploy now")
        #expect(desk.line.chosen?.state == .refused)
        desk.line.accept()
        #expect(desk.done.isEmpty)
        desk.line.clear()
        desk.type("saf")
        desk.line.tab()
        #expect(desk.line.typing.holdsPaste)
    }

    @Test func anExampleIsPutOnTheLineAndNotDone() {
        let desk = Desk()
        desk.line.tryOut("15m tea")
        #expect(desk.line.text == "15m tea")
        #expect(desk.line.wantsKeys)
        #expect(desk.done.isEmpty)
        desk.line.clear()
        desk.type("tim")
        desk.line.accept()
        #expect(desk.line.text == "timer ")
        #expect(desk.done.isEmpty)
    }

    @Test func aLineClosedByMistakeIsKeptForAMinute() {
        let desk = Desk(), start = Date(timeIntervalSince1970: 1000)
        desk.type("12*4")
        desk.line.close(now: start)
        desk.line.open(now: start + 30)
        #expect(desk.line.text == "12*4")
        desk.line.close(now: start + 40)
        desk.line.open(now: start + 200)
        #expect(desk.line.text.isEmpty)
    }
}

@Suite("Apps on this Mac")
struct LineAppsTests {
    @Test func appsAreFoundInFoldersAndTheFoldersInside() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiltApps-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for path in ["Paint.app", "Utilities/Meter.app", "Utilities/deep/Hidden.app", "Paint 2.app/Contents/Inside.app", ".Secret.app", "notes.txt"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        #expect(LineApps.apps(in: [folder, folder]).map(\.name).sorted() == ["Meter", "Paint", "Paint 2"])
        #expect(LineApps.apps(in: [folder.appendingPathComponent("nothing here")]).isEmpty)
    }

    @Test func thisMacHasTheFinder() {
        #expect(LineApps.apps(in: LineApps.systemFolders).contains { $0.path.hasSuffix("Finder.app") })
    }
}
