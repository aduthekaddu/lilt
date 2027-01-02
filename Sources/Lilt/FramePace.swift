import AppKit
import LiltCore

/// How often each of Lilt's own clocks wants to draw. All of them are display links that exist only while
/// something moves.
enum FramePace {
    /// Pages and agents under the fingers and pieces in the hand, and as they settle.
    case glide
    /// The bars beside the notch while music plays.
    case bars
    /// The same bars while they follow the sound itself. A beat is over in a few pictures.
    case beat
    /// The slow pulse of an agent at work.
    case breath
    /// The lines of the vitals page, which move a point and a half a second.
    case trace
    /// The light that runs through the words of a song. Its edge is soft, and more pictures would show nothing more.
    case light

    func range(isLowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled) -> CAFrameRateRange {
        switch self {
        // A display that can draw 120 times a second does so only when asked. In Low Power Mode the system decides.
        case .glide: isLowPower ? .default : CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        case .bars: CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
        case .beat: CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        case .breath: CAFrameRateRange(minimum: 5, maximum: 8, preferred: 6)
        case .trace: CAFrameRateRange(minimum: 10, maximum: 20, preferred: 15)
        case .light: CAFrameRateRange(minimum: 24, maximum: 40, preferred: 30)
        }
    }
}

/// A view that moves by itself, and knows whether anyone could see it: not behind the lock screen, and not
/// covered by another window.
class SeenView: NSView {
    private(set) var isSeen = false
    private var occlusion: NSObjectProtocol?

    /// `isSeen` may have changed: start or stop what moves.
    func seenChanged() {}

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        occlusion.map(NotificationCenter.default.removeObserver)
        occlusion = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.look() }
            }
        }
        look()
    }

    private func look() {
        isSeen = window?.occlusionState.contains(.visible) == true
        seenChanged()
    }

    deinit { occlusion.map(NotificationCenter.default.removeObserver) }
}
