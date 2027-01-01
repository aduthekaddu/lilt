import AppKit
import LiltCore
import Testing
@testable import Lilt

/// A held key opens the tray during a file drag (#272). The watcher is told of the drag, the keys, the pointer and the
/// time, so nothing here needs a real drag, a real key or a real clock.
@MainActor
@Suite("Drag watcher", .serialized)
struct DragWatcherTests {
    @MainActor private final class Rig {
        let watcher = DragWatcher()
        var keys: NSEvent.ModifierFlags = []
        var time: TimeInterval = 1_000
        var point = CGPoint(x: 400, y: 300)
        var buttons = 1
        var trays: [CGPoint] = []

        init(_ options: DragWatcher.Options) {
            watcher.heldKeys = { [unowned self] in self.keys }
            watcher.pointer = { [unowned self] in self.point }
            watcher.now = { [unowned self] in self.time }
            watcher.pressedButtons = { [unowned self] in self.buttons }
            watcher.onSummonTray = { [unowned self] in self.trays.append($0) }
            watcher.options = options
            // The real mouse, which other tests move, tells it of nothing. The test tells it of the drag.
            watcher.stop()
        }

        /// The drag turns out to carry files at the present time.
        func beginDrag() {
            watcher.beginFileDrag(at: time)
        }

        /// Looks at the key at the present time, as the watcher's timer does.
        func look(after seconds: TimeInterval) {
            time += seconds
            watcher.lookAtKey(at: time)
        }

        func end() {
            watcher.stop()
        }
    }

    private static func keyOnly(_ key: TrayKey) -> DragWatcher.Options {
        DragWatcher.Options(shake: false, approach: false, trayKey: key)
    }

    @Test func holdingTheChosenKeyOpensTheTrayWhereThePointerIs() {
        let rig = Rig(Self.keyOnly(.shift))
        defer { rig.end() }
        rig.keys = [.shift]
        rig.beginDrag()
        #expect(rig.watcher.isWatchingKey)
        rig.look(after: 0.1)
        #expect(rig.trays.isEmpty)
        rig.point = CGPoint(x: 420, y: 310)
        rig.look(after: 0.1)
        #expect(rig.trays == [CGPoint(x: 420, y: 310)])
        // Nothing is left to look for until the next drag.
        #expect(!rig.watcher.isWatchingKey)
        rig.look(after: 0.5)
        #expect(rig.trays.count == 1)
    }

    @Test func anotherKeyOpensNothing() {
        let rig = Rig(Self.keyOnly(.shift))
        defer { rig.end() }
        rig.keys = [.option, .command]
        rig.beginDrag()
        for _ in 0..<20 { rig.look(after: 0.05) }
        #expect(rig.trays.isEmpty)
        #expect(rig.watcher.isWatchingKey)
    }

    @Test func aKeyLetGoTooSoonOpensNothing() {
        let rig = Rig(Self.keyOnly(.control))
        defer { rig.end() }
        rig.beginDrag()
        rig.keys = [.control]
        rig.look(after: 0.05)
        rig.look(after: 0.1)
        rig.keys = []
        rig.look(after: 0.1)
        rig.look(after: 0.5)
        #expect(rig.trays.isEmpty)
    }

    /// A drop over another app may not reach the monitors. A key held after the drop opens nothing, and the drag ends.
    @Test func aKeyHeldAfterTheDropOpensNothing() {
        let rig = Rig(Self.keyOnly(.option))
        defer { rig.end() }
        rig.keys = [.option]
        rig.beginDrag()
        rig.look(after: 0.15)
        rig.buttons = 0
        rig.look(after: 0.05)
        rig.look(after: 0.1)
        #expect(rig.trays.isEmpty)
        #expect(!rig.watcher.isFollowingDrag && !rig.watcher.isWatchingKey)
    }

    /// Lilt hears of a key only while a file drag goes on, and only when a key is chosen.
    @Test func theKeyIsLookedAtOnlyDuringAFileDrag() {
        let rig = Rig(DragWatcher.Options())
        defer { rig.end() }
        rig.beginDrag()
        #expect(rig.watcher.isFollowingDrag && !rig.watcher.isWatchingKey)
        rig.end()

        let keyed = Rig(Self.keyOnly(.option))
        defer { keyed.end() }
        #expect(!keyed.watcher.isWatchingKey)
        keyed.keys = [.option]
        keyed.look(after: 0.5)
        #expect(keyed.trays.isEmpty, "No drag, no tray.")
        keyed.beginDrag()
        #expect(keyed.watcher.isWatchingKey)
        keyed.end()
        #expect(!keyed.watcher.isWatchingKey && !keyed.watcher.isFollowingDrag)
    }

    @Test func eachDragCanOpenTheTrayOnce() {
        let rig = Rig(Self.keyOnly(.option))
        defer { rig.end() }
        rig.keys = [.option]
        rig.beginDrag()
        rig.look(after: 0.25)
        #expect(rig.trays.count == 1)
        rig.end()
        rig.beginDrag()
        rig.look(after: 0.1)
        #expect(rig.trays.count == 1)
        rig.look(after: 0.1)
        #expect(rig.trays.count == 2)
    }

    /// With both on, whichever comes first opens the tray, and the other does not open it a second time.
    @Test func aShakeAndTheKeyOpenOneTray() {
        let rig = Rig(DragWatcher.Options(shake: true, approach: false, trayKey: .option))
        defer { rig.end() }
        rig.beginDrag()
        let start = rig.time
        for step in 0...72 {
            let t = Double(step) / 120
            let phase = (t / 0.1).truncatingRemainder(dividingBy: 2)
            rig.point = CGPoint(x: 500 + 60 * (phase < 1 ? phase : 2 - phase), y: 400)
            rig.time = start + t
            rig.watcher.sample(at: rig.time)
        }
        #expect(rig.trays.count == 1)
        #expect(!rig.watcher.isWatchingKey)
        rig.keys = [.option]
        rig.look(after: 0.1)
        rig.look(after: 0.2)
        #expect(rig.trays.count == 1)
    }

    /// The watcher's own timer looks at the key, so a key held on a pointer that does not move still opens the tray.
    @Test func theTimerLooksAtAKeyOnAStillPointer() async {
        let rig = Rig(Self.keyOnly(.shift))
        defer { rig.end() }
        rig.keys = [.shift]
        rig.beginDrag()
        rig.time += 0.3
        #expect(await until { !rig.trays.isEmpty })
        #expect(rig.trays.count == 1)
    }
}
