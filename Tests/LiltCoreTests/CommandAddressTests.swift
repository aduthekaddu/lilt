import Foundation
import Testing
@testable import LiltCore

@Suite("Command addressing")
struct CommandAddressTests {
    @Test func aCommandWithoutAPidIsForEveryone() {
        #expect(CommandAddress.isFor(4242, userInfo: nil))
        #expect(CommandAddress.isFor(4242, userInfo: [ExternalActivityRequest.payloadKey: "{}"]))
    }

    @Test func aCommandNamingThisProcessIsForIt() {
        #expect(CommandAddress.isFor(4242, userInfo: ["pid": 4242]))
        #expect(CommandAddress.isFor(4242, userInfo: ["pid": NSNumber(value: 4242)]))
        #expect(CommandAddress.isFor(4242, userInfo: ["pid": "4242"]))
    }

    @Test func aCommandNamingAnotherProcessIsIgnored() {
        #expect(!CommandAddress.isFor(4242, userInfo: ["pid": 4243]))
        // An external activity request carries its payload alongside the pid.
        let request: [AnyHashable: Any] = ["pid": "4243", ExternalActivityRequest.payloadKey: "{}"]
        #expect(!CommandAddress.isFor(4242, userInfo: request))
        #expect(CommandAddress.isFor(4243, userInfo: request))
    }

    @Test func aMalformedPidIsForNobody() {
        for value: Any in ["", "abc", "-4242", 0, -1, 4242.5, Int64(Int32.max) + 4242, ["4242"]] {
            #expect(!CommandAddress.isFor(4242, userInfo: ["pid": value]), "\(value)")
        }
    }

    @Test func trueIsNotProcessOne() {
        for value: Any in [true, NSNumber(value: true), kCFBooleanTrue as Any] {
            #expect(!CommandAddress.isFor(1, userInfo: ["pid": value]), "\(value)")
        }
        #expect(CommandAddress.isFor(1, userInfo: ["pid": 1]))
    }

    @Test func parsingAcceptsOnlyPositiveProcessIDs() {
        #expect(CommandAddress.parse("4242") == 4242)
        #expect(CommandAddress.parse(" 17 ") == 17)
        #expect(CommandAddress.parse("0") == nil)
        #expect(CommandAddress.parse("-3") == nil)
        #expect(CommandAddress.parse("12x") == nil)
        #expect(CommandAddress.parse("99999999999") == nil)
    }
}
