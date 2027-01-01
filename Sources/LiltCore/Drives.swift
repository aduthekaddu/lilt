import Foundation

/// What the file system says about a mounted volume, read once when it mounts.
public struct VolumeFacts: Equatable, Sendable {
    public var path: String
    public var name: String
    public var isRootFileSystem: Bool
    /// Nil when the system does not say (some disk images).
    public var isInternal: Bool?
    public var isRemovable: Bool
    public var isEjectable: Bool
    public var isLocal: Bool
    /// False for volumes the Finder hides: system-internal disk images, snapshots, recovery.
    public var isBrowsable: Bool
    public var totalBytes: Int64?
    public var availableBytes: Int64?
    /// The mount is a file system snapshot (`MNT_SNAPSHOT` in `statfs`).
    public var isSnapshot: Bool
    /// What `statfs` says is mounted: "/dev/disk4s1" for a drive, "<snapshot>@/dev/disk3s5" for a snapshot.
    public var mountedFrom: String?
    /// Tells this volume from another one mounted at the same path later. Some volumes have none.
    public var uuid: String?

    public init(path: String, name: String, isRootFileSystem: Bool = false, isInternal: Bool? = false,
                isRemovable: Bool = false, isEjectable: Bool = false, isLocal: Bool = true, isBrowsable: Bool = true,
                totalBytes: Int64? = nil, availableBytes: Int64? = nil, isSnapshot: Bool = false, mountedFrom: String? = nil, uuid: String? = nil) {
        self.path = path
        self.uuid = uuid
        self.name = name
        self.isRootFileSystem = isRootFileSystem
        self.isInternal = isInternal
        self.isRemovable = isRemovable
        self.isEjectable = isEjectable
        self.isLocal = isLocal
        self.isBrowsable = isBrowsable
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.isSnapshot = isSnapshot
        self.mountedFrom = mountedFrom
    }
}

/// Which volumes are drives worth announcing, and how their activity reads.
public enum Drives {
    public static let symbol = "externaldrive.fill"
    public static let ejectAction = ActivityAction(id: "eject", title: "Eject", symbol: "eject.fill")
    /// The activity leaves this long after it last changed.
    public static let linger: TimeInterval = 8

    /// A removable or external volume the user would see in the Finder. Not the boot volume, not
    /// network shares, and not what the system mounts for itself: hidden disk images (simulator
    /// runtimes, cryptexes, installers' payloads), Time Machine snapshots and anything outside /Volumes.
    /// Disk images the user opens (an installer from Downloads) do count: ejecting one from the island saves a trip to the Finder.
    public static func counts(_ volume: VolumeFacts) -> Bool {
        guard !volume.isRootFileSystem, volume.isLocal, volume.isBrowsable else { return false }
        guard volume.isInternal != true, volume.isRemovable || volume.isEjectable else { return false }
        guard !isTimeMachineSnapshot(volume) else { return false }
        let components = volume.path.split(separator: "/")
        guard components.count == 2, components[0] == "Volumes" else { return false }
        return !components[1].hasPrefix(".")
    }

    /// A snapshot Time Machine mounted, told by how it is mounted rather than by its name, so a
    /// drive the user named "archive.backup" still counts. A Time Machine backup drive itself is
    /// an ordinary mount of a real disk and counts too.
    public static func isTimeMachineSnapshot(_ volume: VolumeFacts) -> Bool {
        if volume.isSnapshot { return true }
        guard let source = volume.mountedFrom else { return false }
        // Snapshots mount as "<snapshot name>@/dev/diskN…"; Time Machine's are "com.apple.TimeMachine.…".
        return source.contains("@/dev/") || source.hasPrefix("com.apple.TimeMachine.")
    }

    public static func activityID(for path: String) -> ActivityID { ActivityID("drive:\(path)") }

    public enum Stage: Equatable, Sendable {
        case connected
        case ejecting
        case ejected
        /// The system's reason, such as a file in use.
        case failed(String)
    }

    public static func content(for volume: VolumeFacts, stage: Stage) -> GenericContent {
        switch stage {
        case .connected:
            GenericContent(title: "\(volume.name) connected", subtitle: space(volume), symbol: symbol, actions: [ejectAction])
        case .ejecting:
            GenericContent(title: "Ejecting \(volume.name)…", subtitle: space(volume), symbol: symbol)
        case .ejected:
            GenericContent(title: "Ejected", subtitle: "\(volume.name) can be removed", symbol: "checkmark.circle.fill",
                           accent: ActivityColor(red: 0.24, green: 0.86, blue: 0.36))
        case .failed(let reason):
            GenericContent(title: "Couldn't eject \(volume.name)", subtitle: reason, symbol: "exclamationmark.triangle.fill",
                           accent: ActivityColor(red: 1.0, green: 0.62, blue: 0.04), actions: [ejectAction])
        }
    }

    /// An unmount ends the activity, except the one Lilt itself asked for: then the result of
    /// the eject decides what shows.
    public static func endsOnUnmount(_ stage: Stage) -> Bool {
        switch stage {
        case .connected, .failed: true
        case .ejecting, .ejected: false
        }
    }

    /// "12.4 GB free of 64 GB", or nil when the volume did not report its size.
    public static func space(_ volume: VolumeFacts) -> String? {
        guard let total = volume.totalBytes, total > 0 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let totalText = formatter.string(fromByteCount: total)
        guard let available = volume.availableBytes, available >= 0 else { return totalText }
        return "\(formatter.string(fromByteCount: min(available, total))) free of \(totalText)"
    }
}

/// Orders a mount's slow facts read against the notifications around it. Each mount gets a new
/// generation; an unmount, or the source stopping, retires it, so facts that arrive late for a
/// volume already gone (or mounted again since) are dropped instead of bringing back its Eject.
public struct DriveMounts: Equatable, Sendable {
    private var live: [String: UInt64] = [:]
    private var counter: UInt64 = 0

    public init() {}

    /// A volume mounted at `path`; its facts read carries the returned generation.
    public mutating func mounted(_ path: String) -> UInt64 {
        counter &+= 1
        live[path] = counter
        return counter
    }

    public mutating func unmounted(_ path: String) {
        live[path] = nil
    }

    public mutating func reset() {
        live.removeAll()
    }

    /// Whether facts read for the mount `generation` at `path` may still show it: that mount is the
    /// latest at the path, not unmounted since, and the volume was still mounted when they were read.
    public func accepts(_ path: String, generation: UInt64, stillMounted: Bool) -> Bool {
        stillMounted && live[path] == generation
    }
}
