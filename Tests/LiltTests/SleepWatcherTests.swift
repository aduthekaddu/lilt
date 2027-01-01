import AppKit
import Testing
@testable import Lilt
import LiltCore

@Suite("Sleep and wake as macOS reports them")
@MainActor
struct SleepWatcherTests {
    private final class Mac {
        let center = NotificationCenter()
        var displaysAsleep = false
        var isOnScreen = true
        var waits: [DispatchWorkItem] = []
        var log: [String] = []
        @MainActor lazy var watcher: SleepWatcher = {
            let watcher = SleepWatcher(workspace: center, displaysAreAsleep: { self.displaysAsleep },
                                       sessionIsOnScreen: { self.isOnScreen }, after: { self.waits.append($1) })
            watcher.onRest = { self.log.append("rest") }
            watcher.onRecover = { self.log.append("recover") }
            watcher.start()
            return watcher
        }()

        func post(_ names: Notification.Name...) { names.forEach { center.post(name: $0, object: nil) } }
        /// The time every wait asked for has passed. A cancelled one does nothing.
        func settle() {
            let due = waits
            waits = []
            due.forEach { $0.perform() }
        }
    }

    @Test func theLidClosesAndOpensAgain() {
        let mac = Mac()
        _ = mac.watcher
        mac.displaysAsleep = true
        mac.post(NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification)
        #expect(mac.log == ["rest"])
        mac.post(NSWorkspace.didWakeNotification)
        mac.settle()
        #expect(mac.log == ["rest"], "the displays are still dark")
        mac.displaysAsleep = false
        mac.post(NSWorkspace.screensDidWakeNotification)
        #expect(mac.watcher.isResting)
        mac.settle()
        #expect(mac.log == ["rest", "recover"])
        #expect(!mac.watcher.isResting)
    }

    @Test func aMissingReportOfLitDisplaysDoesNotKeepTheIslandAway() {
        let mac = Mac()
        _ = mac.watcher
        mac.post(NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification)
        mac.settle()
        #expect(mac.log == ["rest", "recover"])
        mac.displaysAsleep = true
        mac.post(NSWorkspace.screensDidSleepNotification)
        mac.displaysAsleep = false
        mac.watcher.screensChanged()
        mac.settle()
        #expect(mac.log == ["rest", "recover", "rest", "recover"])
    }

    /// Nothing says that they are lit now, and nothing is connected or moved.
    @Test func displaysThatLightUpLateAreNoticed() {
        let mac = Mac()
        _ = mac.watcher
        mac.displaysAsleep = true
        mac.post(NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification)
        mac.settle()
        mac.displaysAsleep = false
        mac.settle()
        mac.settle()
        #expect(mac.log == ["rest", "recover"])
    }

    /// The Mac woke to do something by itself. It is not looked at for as long as that takes.
    @Test func displaysThatStayDarkAreLeftAlone() {
        let mac = Mac()
        _ = mac.watcher
        mac.displaysAsleep = true
        mac.post(NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification)
        for _ in 0..<20 { mac.settle() }
        #expect(mac.waits.isEmpty)
        #expect(mac.log == ["rest"])
    }

    /// Lilt starts at login, while another user is still in front.
    @Test func aSessionInTheBackgroundRestsFromTheStart() {
        let mac = Mac()
        mac.isOnScreen = false
        _ = mac.watcher
        #expect(mac.log == ["rest"])
        mac.post(NSWorkspace.sessionDidBecomeActiveNotification)
        mac.settle()
        #expect(mac.log == ["rest", "recover"])
    }

    @Test func anotherUsersSessionCountsAsSleep() {
        let mac = Mac()
        _ = mac.watcher
        mac.post(NSWorkspace.sessionDidResignActiveNotification)
        #expect(mac.log == ["rest"])
        mac.watcher.screensChanged()
        mac.settle()
        #expect(mac.log == ["rest"], "lit displays show the other user's session")
        mac.post(NSWorkspace.sessionDidBecomeActiveNotification)
        mac.settle()
        #expect(mac.log == ["rest", "recover"])
    }

    @Test func aStoppedWatcherHearsNothing() {
        let mac = Mac()
        mac.watcher.stop()
        mac.post(NSWorkspace.screensDidSleepNotification)
        #expect(mac.log.isEmpty)
    }
}
