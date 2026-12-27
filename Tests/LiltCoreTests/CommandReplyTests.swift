import Foundation
import Testing
@testable import LiltCore

@Suite("lilt command replies")
struct CommandReplyTests {
    @Test(arguments: [
        CommandReply.Outcome.accepted(),
        .accepted(warning: "the symbol is \"unknown\""),
        .refused(reason: "no such activity"),
        .state("{\n  \"presentation\" : \"dormant\"\n}"),
        .timers([.init(id: "timer.1", label: "Tea", remainingSeconds: 90, state: .paused)]),
    ])
    func aReplyArrivesAsItWasSent(outcome: CommandReply.Outcome) throws {
        #expect(CommandReply.outcome(in: try CommandReply(outcome).userInfo()) == outcome)
    }

    /// The JSON other versions send. It has to keep its meaning when this type changes.
    @Test func theFirstVersionStaysReadable() {
        #expect(Self.read(#"{"version":1,"outcome":{"accepted":{}}}"#) == .accepted())
        #expect(Self.read(#"{"version":1,"outcome":{"accepted":{"warning":"w","later":1}},"later":2}"#) == .accepted(warning: "w"))
        #expect(Self.read(#"{"version":1,"outcome":{"refused":{"reason":"r"}}}"#) == .refused(reason: "r"))
    }

    /// They go to the terminal, and any process of the user can make them up.
    @Test func reasonsAndWarningsArriveOnOneLineWithoutControlCharacters() {
        #expect(Self.read(#"{"version":1,"outcome":{"refused":{"reason":"a\u001b[2J\nb"}}}"#) == .refused(reason: "a [2J b"))
        #expect(Self.read(#"{"version":1,"outcome":{"accepted":{"warning":"a\u009b2J\u2028b"}}}"#) == .accepted(warning: "a 2J b"))
        #expect(Self.read(#"{"version":1,"outcome":{"asking":{"process":7,"warning":"a\u007f\tb"}}}"#) == .asking(process: 7, warning: "a  b"))
    }

    @Test func aReplyThisVersionCannotReadIsNoAnswer() {
        #expect(Self.read(#"{"version":2,"outcome":{"accepted":{}}}"#) == nil)
        #expect(Self.read(#"{"version":1,"outcome":{"postponed":{}}}"#) == nil)
        #expect(Self.read("accepted") == nil)
        #expect(CommandReply.outcome(in: [:]) == nil)
        #expect(CommandReply.outcome(in: nil) == nil)
    }

    @Test func onlyAnIdThatIsAUUIDAsksForAnAnswer() {
        let id = UUID().uuidString
        #expect(CommandReply.requestID(in: [CommandReply.requestKey: id, CommandAddress.key: 4]) == id)
        #expect(CommandReply.requestID(in: [CommandReply.requestKey: "dev.lilt.command"]) == nil)
        #expect(CommandReply.requestID(in: [CommandReply.requestKey: 7]) == nil)
        #expect(CommandReply.requestID(in: [:]) == nil)
        #expect(CommandReply.requestID(in: nil) == nil)
    }

    @Test func oneLiltThatTookTheRequestIsEnough() {
        let no = CommandReply.Outcome.refused(reason: "first")
        #expect(CommandReply.settled([], listeners: 1) == nil)
        #expect(CommandReply.settled([no], listeners: 1) == no)
        // Another Lilt may still take it.
        #expect(CommandReply.settled([no], listeners: 2) == nil)
        #expect(CommandReply.settled([no, .accepted()], listeners: 3) == .accepted())
        #expect(CommandReply.settled([no, .refused(reason: "second")], listeners: 2) == no)
    }

    /// `lilt timer cancel timer.2` with two Lilts, one of which cannot be looked up. The other
    /// answers first, and has no such timer.
    @Test func aRefusalWaitsWhileAnotherLiltMayTakeTheRequest() {
        let lilt = "/Applications/Lilt.app/Contents/MacOS/Lilt"
        let lookup = LiltProcesses.lookup(target: nil, list: .ids([4, 5]), executable: { $0 == 4 ? .path(lilt) : .unread })
        let listeners = LiltAudience.resolve(target: nil, lookup: lookup).listeners
        let no = CommandReply.Outcome.refused(reason: "there is no timer 'timer.2'")
        #expect(CommandReply.settled([no], listeners: listeners) == nil)
        #expect(CommandReply.settled([no, .accepted()], listeners: listeners) == .accepted())
        // Nothing more came in time, so the refusal is what is known.
        #expect(CommandReply.settled([no], listeners: listeners, isOverdue: true) == no)
        #expect(CommandReply.settled([], listeners: listeners, isOverdue: true) == nil)
        // A second Lilt is there and silent. It may be an old one that did what was asked.
        #expect(CommandReply.settled([no], listeners: 2, isOverdue: true) == nil)
    }

    private static func read(_ text: String) -> CommandReply.Outcome? {
        CommandReply.outcome(in: [CommandReply.payloadKey: text])
    }
}
