import Foundation
import Testing
@testable import LiltCore

/// `lilt://` addresses (#245): the commands that are harmless from anywhere, in the words the `lilt` command sends.
@Suite("lilt:// addresses")
struct CommandURLTests {
    private func command(_ address: String) throws -> String {
        try CommandURL.command(for: try #require(URL(string: address)))
    }

    private func refusal(_ address: String) -> String? {
        guard let url = URL(string: address) else { return "not an address" }
        do {
            _ = try CommandURL.command(for: url)
            return nil
        } catch {
            return String(describing: error)
        }
    }

    @Test func eachCommandSaysWhatTheLiltCommandSays() throws {
        #expect(try command("lilt://open") == "expand")
        #expect(try command("lilt://close") == "collapse")
        #expect(try command("lilt://toggle") == "toggle")
        #expect(try command("lilt://pin") == "pin")
        #expect(try command("lilt://pin/on") == "pin:on")
        #expect(try command("lilt://pin/off/") == "pin:off")
        #expect(try command("lilt://timer/5m") == "timer:300:Timer")
        #expect(try command("lilt://timer/25m/Focus") == "timer:1500:Focus")
        #expect(try command("lilt://timer/cancel/timer.1") == "cancel-timer:timer.1")
        #expect(try command("lilt://awake") == "awake")
        #expect(try command("lilt://awake/1h") == "awake:3600")
        #expect(try command("lilt://awake/indefinite") == "awake:indefinite")
        #expect(try command("lilt://awake/off") == "awake:off")
        #expect(try command("lilt://clipboard") == "clipboard")
        #expect(try command("lilt://settings") == "settings")
    }

    @Test func lettersOfAnyCaseAndEncodedWordsAreRead() throws {
        #expect(try command("LILT://Open") == "expand")
        #expect(try command("lilt://Pin/ON") == "pin:on")
        #expect(try command("lilt://timer/Cancel/Timer.1") == "cancel-timer:Timer.1")
        #expect(try command("lilt://timer/5M/Tea") == "timer:300:Tea")
        #expect(try command("lilt://timer/10m/Tea%20break") == "timer:600:Tea break")
        // A slash in a name is one part of the address, not two.
        #expect(try command("lilt://timer/10m/In%2FOut") == "timer:600:In/Out")
        #expect(try command("lilt://timer/10m/Tea/break") == "timer:600:Tea break")
        #expect(try command("lilt://timer/5m/caf%C3%A9") == "timer:300:café")
        // A joiner makes one sign of two: a woman, a joiner and a laptop.
        #expect(try command("lilt://timer/5m/%F0%9F%91%A9%E2%80%8D%F0%9F%92%BB%20Code") == "timer:300:\u{1F469}\u{200D}\u{1F4BB} Code")
    }

    /// A timer's row would stand there without a word.
    @Test func aBlankNameIsNoName() throws {
        #expect(try command("lilt://timer/5m/%20") == "timer:300:Timer")
        #expect(try command("lilt://timer/5m/%E2%80%8D%20%E2%80%8C") == "timer:300:Timer")
        #expect(try command("lilt://timer/5m/%20Tea%20") == "timer:300:Tea")
    }

    /// What is not harmless from any web page stays with the `lilt` command, which only this Mac's own programs run.
    @Test func onlyHarmlessCommandsCanBeOpened() {
        for address in ["lilt://activity/start/build", "lilt://ask", "lilt://run/make", "lilt://doctor", "lilt://state",
                        "lilt://version", "lilt://agent/install/claude", "lilt://hook", "lilt://timer/list", "lilt://delete"] {
            #expect(refusal(address) != nil, "\(address)")
        }
    }

    @Test func wrongWordsAreRefusedWithTheReason() {
        #expect(refusal("lilt://timer")?.contains("duration") == true)
        #expect(refusal("lilt://timer/0s")?.contains("duration") == true)
        #expect(refusal("lilt://timer/25h") != nil)
        #expect(refusal("lilt://pin/maybe")?.contains("pin takes on, off") == true)
        #expect(refusal("lilt://awake/tomorrow") != nil)
        #expect(refusal("lilt://clipboard/now") != nil)
        #expect(refusal("lilt://timer/5m/" + String(repeating: "a", count: TimerLedger.maximumNameLength + 1))?.contains("40 letters") == true)
    }

    /// An address carries a command and its words and nothing that another reader could take another way.
    @Test func everythingElseInAnAddressIsRefused() {
        for address in ["https://open", "lilt:open", "lilt://", "lilt://open?x=1", "lilt://open#top", "lilt://me@open",
                        "lilt://open:8080", "lilt://timer/5m/Tea%00", "lilt://timer/5m/%E2%80%AEaeT",
                        "lilt://timer/5m/" + String(repeating: "a", count: CommandURL.longest)] {
            #expect(refusal(address) != nil, "\(address)")
        }
    }
}
