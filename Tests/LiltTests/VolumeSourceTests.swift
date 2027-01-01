import Testing
@testable import Lilt
import LiltCore

/// The volume HUD for changes Core Audio's queue has read. No output is attached, so no volume is
/// read or changed.
@MainActor
@Suite("Volume source")
struct VolumeSourceTests {
    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                              behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    private let source = VolumeSource(defaultOutput: { nil })
    private let speakers = MediaKeySnapshot.Output(device: 7, name: "Speakers", elements: [0], hasMute: true, muteSettable: true)

    private func reading(_ level: Float?, isMuted: Bool? = false) -> OutputDevice.Reading {
        OutputDevice.Reading(controls: speakers, level: level, isMuted: isMuted)
    }

    private func hud(_ level: Float, isMuted: Bool = false) -> HUDState {
        HUDState(kind: .volume, level: Double(level), isMuted: isMuted, target: "Speakers")
    }

    @Test func aChangeShowsItsLevelAndItsMute() {
        source.start(ActivityHost(controller: controller))
        defer { source.stop() }
        source.volumeChanged(to: reading(0.5), attachment: source.attachment)
        #expect(controller.model.hud == hud(0.5))
        source.volumeChanged(to: reading(0.5, isMuted: true), attachment: source.attachment)
        #expect(controller.model.hud == hud(0.5, isMuted: true))
    }

    /// Core Audio reports each channel and the mute on their own, so one press can arrive three times.
    @Test func theSameLevelAgainShowsNothing() {
        source.start(ActivityHost(controller: controller))
        defer { source.stop() }
        source.volumeChanged(to: reading(0.5), attachment: source.attachment)
        controller.send(.hud(HUDState(kind: .brightness, level: 1)))
        source.volumeChanged(to: reading(0.5), attachment: source.attachment)
        source.volumeChanged(to: reading(nil), attachment: source.attachment)
        #expect(controller.model.hud?.kind == .brightness)
    }

    /// The change is read on Core Audio's queue, and the output can go before it reaches the main thread.
    @Test func aChangeReadBeforeAStopShowsNothingAfterIt() {
        let host = ActivityHost(controller: controller)
        source.start(host)
        let read = source.attachment
        source.stop()
        source.volumeChanged(to: reading(0.5), attachment: read)
        #expect(controller.model.hud == nil)
        #expect(source.keyOutput == nil, "The key tap was given an output that had gone.")
        source.start(host)
        defer { source.stop() }
        source.volumeChanged(to: reading(0.5), attachment: read)
        #expect(controller.model.hud == nil)
        #expect(source.keyOutput == nil)
        source.volumeChanged(to: reading(0.5), attachment: source.attachment)
        #expect(controller.model.hud == hud(0.5))
        #expect(source.keyOutput == speakers)
    }
}
