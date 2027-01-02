import Foundation

/// A program that has the Mac's sound open, as Core Audio lists it.
public struct SoundProcess: Equatable, Sendable {
    /// Core Audio's number for it.
    public var id: UInt32
    /// The app it belongs to, or its own file (`AppUse.owner`).
    public var owner: String
    public var isPlaying: Bool
    /// The device it plays on. Nil for none.
    public var device: UInt32?

    public init(id: UInt32, owner: String, isPlaying: Bool, device: UInt32? = nil) {
        self.id = id
        self.owner = owner
        self.isPlaying = isPlaying
        self.device = device
    }

    /// The services of macOS play for other programs, or a beep. They are nothing to turn down.
    static func isService(_ owner: String) -> Bool {
        !owner.hasSuffix(".app") && ["/System/", "/usr/libexec/", "/usr/sbin/"].contains(where: owner.hasPrefix)
    }
}

/// An app on the mixer's page.
public struct MixerApp: Equatable, Sendable, Identifiable {
    /// The app's bundle, or the program's file.
    public let id: String
    /// Where its slider is, from 0 to 1.
    public fileprivate(set) var volume = 1.0
    public fileprivate(set) var isMuted = false
    public fileprivate(set) var isPlaying: Bool
    fileprivate var processes: [UInt32]
    fileprivate var device: UInt32?

    public var name: String { AppUse(id: id, cpu: 0, memory: 0).name }

    /// It is as loud as its maker wants it, and Lilt keeps its hands off its sound.
    public var isUntouched: Bool { volume >= 1 && !isMuted }

    /// Still to be heard, and so Lilt has to hear it.
    fileprivate var isTurnedDown: Bool { !isUntouched && gain > 0 }

    /// Half way along the slider it sounds half as loud, which is 10 decibels less.
    public var gain: Float { isMuted ? 0 : Float(pow(volume, 1 / 0.6)) }
}

/// What has to be done to the sound of one app.
public struct VolumePlan: Equatable, Sendable {
    public var processes: [UInt32]
    public var gain: Float
    public var device: UInt32?
    /// While it plays nothing, nothing needs to be made quieter. It stays silenced, so that it does not start at full volume.
    public var isPlaying: Bool
}

/// The volume of each app, kept until the app quits.
///
/// To mute an app takes nobody's leave. To turn one down, Lilt silences it and plays it again, quieter, and for that
/// macOS has to let Lilt hear it. Nothing says whether it does: without the leave all is silent, and the app would be
/// muted instead. So the first time Lilt only listens (`question`), and it takes an app over once it heard something.
public struct MixerLedger: Equatable, Sendable {
    public enum Access: Equatable, Sendable {
        /// Nobody asked yet.
        case unknown
        case granted
        /// An app played, and Lilt heard nothing.
        case refused
    }

    /// In the order in which they first played.
    public private(set) var apps: [MixerApp] = []
    public private(set) var access: Access

    public init(access: Access = .unknown) {
        self.access = access
    }

    /// The programs that have the sound open now. An app that ended takes its volume with it. `isRunning` tells for one
    /// that only closed its sound, as a browser does when its last tab falls silent.
    public mutating func took(_ processes: [SoundProcess], isRunning: (String) -> Bool) {
        let groups = Dictionary(grouping: processes.filter { !SoundProcess.isService($0.owner) }, by: \.owner)
        for index in apps.indices {
            let group = groups[apps[index].id] ?? []
            apps[index].take(group)
        }
        apps.removeAll { groups[$0.id] == nil && !isRunning($0.id) }
        // In the order of the list, as a dictionary has none.
        for process in processes where process.isPlaying && !apps.contains(where: { $0.id == process.owner }) {
            guard let group = groups[process.owner] else { continue }
            var app = MixerApp(id: process.owner, isPlaying: true, processes: [])
            app.take(group)
            apps.append(app)
        }
    }

    /// Nobody looks any more. What stopped playing leaves the page, so that it does not fill up over the days.
    public mutating func closed() {
        apps.removeAll { !$0.isPlaying && $0.isUntouched }
    }

    /// An app that is turned up again is heard again.
    public mutating func setVolume(_ volume: Double, of id: String) {
        change(id) {
            $0.volume = min(1, max(0, volume))
            $0.isMuted = false
        }
    }

    public mutating func toggleMute(of id: String) {
        change(id) {
            // One that was dragged all the way down has nothing to come back to.
            if $0.volume == 0 { $0.volume = 1 } else { $0.isMuted.toggle() }
        }
    }

    private mutating func change(_ id: String, _ change: (inout MixerApp) -> Void) {
        guard let index = apps.firstIndex(where: { $0.id == id }) else { return }
        change(&apps[index])
        // Another try, as the user may have allowed it since.
        if access == .refused { access = .unknown }
    }

    /// Whom to listen to for a moment before anything is silenced. Nil when that is known, or nobody is to be turned down.
    public var question: [UInt32]? {
        guard access == .unknown, let app = apps.first(where: { $0.isTurnedDown && $0.isPlaying && !$0.processes.isEmpty }) else { return nil }
        return app.processes
    }

    /// The answer. Without the leave an app that was turned down is as loud as before, and the page says so.
    public mutating func heard(_ something: Bool) {
        access = something ? .granted : .refused
        guard !something else { return }
        for index in apps.indices where apps[index].isTurnedDown { apps[index].volume = 1 }
    }

    /// What is to be done now, by app. An app at 100 % is in no plan.
    public var plans: [String: VolumePlan] {
        let apps = apps.filter { !$0.isUntouched && !$0.processes.isEmpty && (access == .granted || !$0.isTurnedDown) }
        return Dictionary(uniqueKeysWithValues: apps.map {
            ($0.id, VolumePlan(processes: $0.processes, gain: $0.gain, device: $0.device, isPlaying: $0.isPlaying))
        })
    }

    /// Whether an app is turned down, so that its comings and goings matter while nobody looks.
    public var isNeeded: Bool { apps.contains { !$0.isUntouched } }
}

extension MixerApp {
    fileprivate mutating func take(_ group: [SoundProcess]) {
        processes = group.map(\.id).sorted()
        isPlaying = group.contains(where: \.isPlaying)
        device = (group.first { $0.isPlaying && $0.device != nil } ?? group.first { $0.device != nil })?.device
    }
}
