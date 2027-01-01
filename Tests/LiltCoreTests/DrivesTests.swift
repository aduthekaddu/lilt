import Foundation
import Testing
@testable import LiltCore

@Suite("Drives")
struct DrivesTests {
    private func usb(_ path: String = "/Volumes/USB", name: String = "USB") -> VolumeFacts {
        VolumeFacts(path: path, name: name, isInternal: false, isRemovable: true, isEjectable: true,
                    totalBytes: 64_000_000_000, availableBytes: 12_400_000_000)
    }

    @Test func removableAndExternalDrivesCount() {
        #expect(Drives.counts(usb()))
        // An external SSD is not removable media but is ejectable.
        #expect(Drives.counts(VolumeFacts(path: "/Volumes/T7", name: "T7", isInternal: false, isEjectable: true)))
        // A disk image the user opened from Downloads.
        #expect(Drives.counts(VolumeFacts(path: "/Volumes/Installer", name: "Installer", isInternal: nil, isEjectable: true)))
        // A Time Machine backup disk is a real drive.
        #expect(Drives.counts(usb("/Volumes/TimeMachine Backups", name: "TimeMachine Backups")))
    }

    @Test func theBootVolumeAndInternalVolumesDoNot() {
        #expect(!Drives.counts(VolumeFacts(path: "/", name: "Macintosh HD", isRootFileSystem: true, isInternal: true)))
        #expect(!Drives.counts(VolumeFacts(path: "/Volumes/Data", name: "Data", isInternal: true, isEjectable: true)))
        // Fixed, not ejectable.
        #expect(!Drives.counts(VolumeFacts(path: "/Volumes/Other", name: "Other", isInternal: false)))
    }

    @Test func systemDiskImagesDoNot() {
        // Hidden from the Finder.
        var hidden = usb("/Volumes/Cryptex", name: "Cryptex")
        hidden.isBrowsable = false
        #expect(!Drives.counts(hidden))
        // Mounted by the system outside /Volumes.
        #expect(!Drives.counts(usb("/Library/Developer/CoreSimulator/Volumes/iOS_23A343", name: "iOS")))
        #expect(!Drives.counts(usb("/System/Volumes/Update/mnt1", name: "Update")))
        #expect(!Drives.counts(usb("/private/var/run/com.apple.security.cryptexd/mnt/x", name: "x")))
    }

    @Test func timeMachineSnapshotsDoNot() {
        // Mounted as a snapshot, whatever its name or place.
        var flagged = usb("/Volumes/2026-10-21-101010.backup", name: "2026-10-21-101010.backup")
        flagged.isSnapshot = true
        #expect(!Drives.counts(flagged))
        // Mounted from a snapshot of a disk, or by Time Machine, even without the flag.
        var fromSnapshot = usb("/Volumes/Backup Snapshot", name: "Backup Snapshot")
        fromSnapshot.mountedFrom = "com.apple.TimeMachine.2026-10-21-101010.backup@/dev/disk6s2"
        #expect(!Drives.counts(fromSnapshot))
        var namedSnapshot = usb("/Volumes/Snap", name: "Snap")
        namedSnapshot.mountedFrom = "nightly@/dev/disk6s2"
        #expect(!Drives.counts(namedSnapshot))
        // Time Machine's own folders under /Volumes are hidden or nested.
        #expect(!Drives.counts(usb("/Volumes/.timemachine/ABCD-1234/2026-10-21-101010.backup", name: "2026-10-21-101010.backup")))
        #expect(!Drives.counts(usb("/Volumes/com.apple.TimeMachine.localsnapshots/Backups.backupdb/Mac", name: "Mac")))
    }

    @Test func aDriveNamedLikeABackupStillCounts() {
        var archive = usb("/Volumes/archive.backup", name: "archive.backup")
        archive.mountedFrom = "/dev/disk4s1"
        #expect(Drives.counts(archive))
        #expect(Drives.counts(usb("/Volumes/2026-10-21-101010.backup", name: "2026-10-21-101010.backup")))
        // A Time Machine backup drive is mounted from its own disk, not a snapshot.
        var destination = usb("/Volumes/Backups", name: "Backups")
        destination.mountedFrom = "/dev/disk5s2"
        #expect(Drives.counts(destination))
    }

    @Test func networkSharesDoNot() {
        var share = usb("/Volumes/Team", name: "Team")
        share.isLocal = false
        #expect(!Drives.counts(share))
    }

    @Test func eachStageReads() {
        let drive = usb()
        let connected = Drives.content(for: drive, stage: .connected)
        #expect(connected.title == "USB connected")
        #expect(connected.symbol == "externaldrive.fill")
        #expect(connected.subtitle?.contains("free of") == true)
        #expect(connected.actions == [Drives.ejectAction])
        #expect(Drives.content(for: drive, stage: .ejecting).actions.isEmpty)
        let ejected = Drives.content(for: drive, stage: .ejected)
        #expect(ejected.title == "Ejected")
        #expect(ejected.symbol == "checkmark.circle.fill")
        #expect(ejected.actions.isEmpty)
        let failed = Drives.content(for: drive, stage: .failed("A file is in use."))
        #expect(failed.subtitle == "A file is in use.")
        #expect(failed.actions == [Drives.ejectAction])
    }

    @Test func onlyLiltsOwnEjectOutlivesTheUnmount() {
        #expect(Drives.endsOnUnmount(.connected))
        #expect(Drives.endsOnUnmount(.failed("busy")))
        #expect(!Drives.endsOnUnmount(.ejecting))
        #expect(!Drives.endsOnUnmount(.ejected))
    }

    @Test func spaceNeedsATotal() {
        #expect(Drives.space(VolumeFacts(path: "/Volumes/X", name: "X")) == nil)
        var noFree = usb()
        noFree.availableBytes = nil
        #expect(Drives.space(noFree)?.contains("free") == false)
    }
}

@Suite("Audio output")
struct AudioOutputTests {
    @Test func symbolsFollowTheDevice() {
        #expect(AudioOutputChange.symbol(transport: .bluetooth, name: "Alex's AirPods Pro") == "airpodspro")
        #expect(AudioOutputChange.symbol(transport: .bluetooth, name: "AirPods Max") == "airpodsmax")
        #expect(AudioOutputChange.symbol(transport: .bluetooth, name: "AirPods") == "airpods")
        #expect(AudioOutputChange.symbol(transport: .bluetooth, name: "WH-1000XM5") == "headphones")
        #expect(AudioOutputChange.symbol(transport: .builtIn, name: "External Headphones") == "headphones")
        #expect(AudioOutputChange.symbol(transport: .builtIn, name: "MacBook Pro Speakers") == "speaker.wave.2.fill")
        #expect(AudioOutputChange.symbol(transport: .hdmi, name: "LG UltraFine") == "display")
        #expect(AudioOutputChange.symbol(transport: .displayPort, name: "Studio Display") == "display")
        #expect(AudioOutputChange.symbol(transport: .usb, name: "Scarlett 2i2") == "hifispeaker.fill")
    }

    @Test func transportCodes() {
        #expect(AudioTransport(code: 0x626C_746E) == .builtIn) // 'bltn'
        #expect(AudioTransport(code: 0x626C_7565) == .bluetooth) // 'blue'
        #expect(AudioTransport(code: 0x6864_6D69) == .hdmi) // 'hdmi'
        #expect(AudioTransport(code: 0) == .other)
    }

    @Test func thePeekNamesTheDevice() {
        #expect(AudioOutputChange.content(deviceName: "AirPods", transport: .bluetooth).title == "Playing through AirPods")
    }
}

@Suite("Drive mount ordering")
struct DriveMountsTests {
    private let path = "/Volumes/USB"

    @Test func factsForALiveMountShowIt() {
        var mounts = DriveMounts()
        let generation = mounts.mounted(path)
        #expect(mounts.accepts(path, generation: generation, stillMounted: true))
    }

    @Test func factsArrivingAfterTheUnmountAreDropped() {
        var mounts = DriveMounts()
        let generation = mounts.mounted(path)
        mounts.unmounted(path)
        #expect(!mounts.accepts(path, generation: generation, stillMounted: true))
    }

    @Test func factsArrivingAfterStopAreDropped() {
        var mounts = DriveMounts()
        let generation = mounts.mounted(path)
        mounts.reset()
        #expect(!mounts.accepts(path, generation: generation, stillMounted: true))
    }

    @Test func aRemountRetiresTheEarlierRead() {
        var mounts = DriveMounts()
        let first = mounts.mounted(path)
        mounts.unmounted(path)
        let second = mounts.mounted(path)
        #expect(first != second)
        #expect(!mounts.accepts(path, generation: first, stillMounted: true))
        #expect(mounts.accepts(path, generation: second, stillMounted: true))
    }

    @Test func aVolumeGoneWhenReadIsDroppedEvenBeforeItsUnmountArrives() {
        var mounts = DriveMounts()
        let generation = mounts.mounted(path)
        #expect(!mounts.accepts(path, generation: generation, stillMounted: false))
    }

    @Test func otherDrivesAreUnaffected() {
        var mounts = DriveMounts()
        let usb = mounts.mounted(path)
        let ssd = mounts.mounted("/Volumes/T7")
        mounts.unmounted("/Volumes/T7")
        #expect(mounts.accepts(path, generation: usb, stillMounted: true))
        #expect(!mounts.accepts("/Volumes/T7", generation: ssd, stillMounted: true))
        #expect(!mounts.accepts("/Volumes/T7", generation: usb, stillMounted: true))
    }
}
