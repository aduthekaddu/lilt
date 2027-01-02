import Foundation
import LiltCore
@testable import Lilt

extension GalleryScene {
    /// Says at once what it was told to say, and touches no sound.
    private final class Hands: MixerHands {
        let hears: Bool?
        init(hears: Bool?) { self.hears = hears }
        func listen(to processes: [UInt32], answer: @escaping @MainActor (Bool) -> Void) {
            if let hears { MainActor.assumeIsolated { answer(hears) } }
        }
        func follow(_ plans: [String: VolumePlan]) {}
        func peak(of app: String) -> Float { 0.5 }
    }

    static let mixerApps = ["Music", "Podcasts", "TV", "FaceTime", "Chess"].map { "/System/Applications/\($0).app" }
    private static let speakers = MixerOutput(name: "MacBook Pro Speakers", symbol: "speaker.wave.2.fill", level: 0.62)

    /// The mixer with the first `count` apps playing. `hears` is macOS's answer, nil while it asks.
    private static func mixer(_ name: String, count: Int, output: MixerOutput = speakers, hears: Bool? = true, change: @escaping (MixerDesk) -> Void = { _ in }) -> GalleryScene {
        GalleryScene(name: "mixer-" + name, look: .open(IslandModel.mixerID)) { rig in
            let desk = MixerDesk(hands: Hands(hears: hears), leave: SoundLeave(), runs: { _ in true }, looks: false)
            rig.controller.state.mixer = desk
            MixerSource(desk: desk).start(rig.host)
            desk.setWatching(true)
            desk.show(output)
            desk.took(mixerApps.prefix(count).enumerated().map { SoundProcess(id: UInt32($0.offset), owner: $0.element, isPlaying: true, device: 1) })
            change(desk)
        }
    }

    static let mixers: [GalleryScene] = [
        mixer("three", count: 3) { desk in
            desk.setVolume(0.45, of: mixerApps[1])
            desk.toggleMute(of: mixerApps[2])
        },
        mixer("one", count: 1) { $0.setVolume(0.7, of: mixerApps[0]) },
        mixer("two", count: 2, output: MixerOutput(name: "Studio Display", symbol: "display", level: nil)),
        mixer("four", count: 4) { $0.setVolume(0.2, of: mixerApps[3]) },
        mixer("five", count: 5) { $0.setVolume(0, of: mixerApps[0]) },
        mixer("none", count: 0, output: MixerOutput(name: "AirPods Pro", symbol: "airpodspro", level: 0.3, isMuted: true)),
        mixer("asks", count: 2, hears: nil) { $0.setVolume(0.5, of: mixerApps[0]) },
        mixer("refused", count: 2, hears: false) { $0.setVolume(0.5, of: mixerApps[0]) },
    ]
}
