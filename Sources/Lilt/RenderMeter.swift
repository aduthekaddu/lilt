import SwiftUI

/// Counts body evaluations, scrubber clock callbacks and turns of the motion preview in one
/// hosted view tree.
///
/// A test passes an instance down the environment. Production never sets it, so each call
/// is a nil check and nothing is recorded. The instance is a class so a count made while
/// SwiftUI is updating stays visible to the test that owns it. Equality is identity: a
/// count must not look like an environment change and schedule another update.
final class RenderMeter: Equatable {
    var page = 0
    var line = 0
    var scrubber = 0
    var face = 0
    var clock = 0
    var cover = 0
    var bars = 0
    var preview = 0

    func zero() {
        page = 0
        line = 0
        scrubber = 0
        face = 0
        clock = 0
        cover = 0
        bars = 0
        preview = 0
    }

    func pageBody() { page += 1 }
    func lineBody() { line += 1 }
    func scrubberBody() { scrubber += 1 }
    func facePaint() { face += 1 }
    func clockTick() { clock += 1 }
    func coverBody() { cover += 1 }
    func barsUpdate() { bars += 1 }
    func previewTurn() { preview += 1 }

    static func == (lhs: RenderMeter, rhs: RenderMeter) -> Bool { lhs === rhs }
}

private struct RenderMeterKey: EnvironmentKey {
    static let defaultValue: RenderMeter? = nil
}

extension EnvironmentValues {
    var renderMeter: RenderMeter? {
        get { self[RenderMeterKey.self] }
        set { self[RenderMeterKey.self] = newValue }
    }
}
