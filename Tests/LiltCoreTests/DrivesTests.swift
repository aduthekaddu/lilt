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
        #expect(AudioTransport(code: 0x7669_7274) == .virtual) // 'virt'
        #expect(AudioTransport(code: 0x6169_7270) == .airPlay) // 'airp'
        #expect(AudioTransport(code: 0x6470_7274) == .displayPort) // 'dprt'
        #expect(AudioTransport(code: 0x7468_756E) == .thunderbolt) // 'thun'
        #expect(AudioTransport(code: 0x7573_6220) == .usb) // 'usb '
        #expect(AudioTransport(code: 0) == .other)
    }

    @Test func thePeekNamesTheDevice() {
        #expect(AudioOutputChange.content(deviceName: "AirPods", transport: .bluetooth).title == "Playing through AirPods")
    }

    @Test func theRouteAlreadyCurrentAtLaunchDoesNotPeek() {
        let speakers = route(81, "MacBook Air Speakers", .builtIn)
        #expect(AudioOutputChange.decision(previous: nil, current: speakers, fromPicker: false).skip == .launch)
        #expect(AudioOutputChange.decision(previous: nil, current: speakers, fromPicker: true).skip == .launch)
    }

    @Test func aRepeatedRouteDoesNotPeek() {
        let speakers = route(81, "MacBook Air Speakers", .builtIn)
        #expect(AudioOutputChange.decision(previous: speakers, current: speakers, fromPicker: false).skip == .sameRoute)
    }

    @Test func aChoiceInTheOutputMenuDoesNotPeek() {
        let speakers = route(81, "MacBook Air Speakers", .builtIn)
        let airPods = route(90, "AirPods Pro", .bluetooth)
        #expect(AudioOutputChange.decision(previous: speakers, current: airPods, fromPicker: true).skip == .fromPicker)
    }

    @Test func aVirtualDevicePeeksAndSoDoesTheReturnToBuiltInSpeakers() {
        let speakers = route(81, "MacBook Air Speakers", .builtIn)
        let teams = route(57, "Microsoft Teams Audio", .virtual)
        let toTeams = AudioOutputChange.decision(previous: speakers, current: teams, fromPicker: false)
        #expect(toTeams.peek?.title == "Playing through Microsoft Teams Audio")
        #expect(toTeams.peek?.symbol == "hifispeaker.fill")
        let back = AudioOutputChange.decision(previous: teams, current: speakers, fromPicker: false)
        #expect(back.peek?.title == "Playing through MacBook Air Speakers")
        #expect(back.peek?.symbol == "speaker.wave.2.fill")
    }

    @Test func renamingTheBuiltInOutputPeeks() {
        let speakers = route(81, "MacBook Air Speakers", .builtIn)
        let headphones = route(81, "External Headphones", .builtIn)
        let peek = AudioOutputChange.decision(previous: speakers, current: headphones, fromPicker: false)
        #expect(peek.peek?.title == "Playing through External Headphones")
        #expect(peek.peek?.symbol == "headphones")
    }

    @Test func aNewTransportPeeksWhenTheNameMatches() {
        let builtIn = route(81, "Speakers", .builtIn)
        let usb = route(81, "Speakers", .usb)
        #expect(AudioOutputChange.decision(previous: builtIn, current: usb, fromPicker: false).peek?.symbol == "hifispeaker.fill")
    }

    @Test func anotherDeviceWithTheSameNamePeeks() {
        let first = route(81, "Speakers", .builtIn)
        let second = route(82, "Speakers", .builtIn)
        let peek = AudioOutputChange.decision(previous: first, current: second, fromPicker: false)
        #expect(peek.peek?.title == "Playing through Speakers")
        #expect(peek.peek?.symbol == "speaker.wave.2.fill")
    }

    @Test func anEmptyNameDoesNotPeek() {
        let speakers = route(81, "MacBook Air Speakers", .builtIn)
        let blank = route(40, "", .usb)
        #expect(AudioOutputChange.decision(previous: speakers, current: blank, fromPicker: false).skip == .emptyName)
    }

    @Test func thePeekCarriesTheSymbolForThatRoute() {
        let speakers = route(81, "MacBook Air Speakers", .builtIn)
        let routes: [(AudioRoute, String)] = [
            (route(1, "Alex's AirPods Pro", .bluetooth), "airpodspro"),
            (route(2, "AirPods Max", .bluetooth), "airpodsmax"),
            (route(3, "AirPods", .bluetooth), "airpods"),
            (route(4, "WH-1000XM5", .bluetooth), "headphones"),
            (route(5, "Beats Fit Pro", .bluetooth), "beats.headphones"),
            (route(6, "External Headphones", .builtIn), "headphones"),
            (route(7, "MacBook Pro Speakers", .builtIn), "speaker.wave.2.fill"),
            (route(8, "LG UltraFine", .hdmi), "display"),
            (route(9, "Studio Display", .displayPort), "display"),
            (route(10, "Pro Display XDR", .thunderbolt), "display"),
            (route(11, "Thunderbolt Dock", .thunderbolt), "hifispeaker.fill"),
            (route(12, "Apple TV", .airPlay), "appletv.fill"),
            (route(13, "Living Room", .airPlay), "airplayaudio"),
            (route(14, "Scarlett 2i2", .usb), "hifispeaker.fill"),
            (route(15, "Microsoft Teams Audio", .virtual), "hifispeaker.fill"),
            (route(16, "Multi-Output Device", .aggregate), "hifispeaker.fill"),
            (route(17, "Unknown Output", .other), "hifispeaker.fill"),
        ]
        for (current, symbol) in routes {
            let peek = AudioOutputChange.decision(previous: speakers, current: current, fromPicker: false)
            #expect(peek.peek?.title == "Playing through \(current.name)")
            #expect(peek.peek?.symbol == symbol)
        }
    }

    @Test func aMatchingReadClearsTheHold() {
        var hold = OutputChoiceHold()
        let start = Date(timeIntervalSince1970: 1_000)
        hold.arm(deviceID: 57, now: start)
        let matched = hold.suppresses(57, now: start.addingTimeInterval(0.1))
        #expect(matched)
        #expect(!hold.isHolding)
        let again = hold.suppresses(57, now: start.addingTimeInterval(0.2))
        #expect(!again)
    }

    @Test func aDifferentDeviceLeavesTheHold() {
        var hold = OutputChoiceHold()
        let start = Date(timeIntervalSince1970: 1_000)
        hold.arm(deviceID: 57, now: start)
        let other = hold.suppresses(81, now: start.addingTimeInterval(0.2))
        #expect(!other)
        #expect(hold.isHolding)
        #expect(hold.deviceID == 57)
        let matched = hold.suppresses(57, now: start.addingTimeInterval(0.3))
        #expect(matched)
        #expect(!hold.isHolding)
    }

    @Test func aFailedWriteClearsTheHold() {
        var hold = OutputChoiceHold()
        let start = Date(timeIntervalSince1970: 1_000)
        hold.arm(deviceID: 57, now: start)
        hold.fail()
        #expect(!hold.isHolding)
        let matched = hold.suppresses(57, now: start.addingTimeInterval(0.1))
        #expect(!matched)
    }

    @Test func theHoldSuppressesUntilTheDeadline() {
        var hold = OutputChoiceHold()
        let start = Date(timeIntervalSince1970: 1_000)
        hold.arm(deviceID: 57, now: start)
        let justBefore = start.addingTimeInterval(OutputChoiceHold.timeout - 0.001)
        let matched = hold.suppresses(57, now: justBefore)
        #expect(matched)
        #expect(!hold.isHolding)
    }

    @Test func atTheDeadlineTheChoiceIsNotHeld() {
        var hold = OutputChoiceHold()
        let start = Date(timeIntervalSince1970: 1_000)
        hold.arm(deviceID: 57, now: start)
        let deadline = start.addingTimeInterval(OutputChoiceHold.timeout)
        let atDeadline = hold.suppresses(57, now: deadline)
        #expect(!atDeadline)
        #expect(!hold.isHolding)
        let later = hold.suppresses(57, now: deadline.addingTimeInterval(1))
        #expect(!later)
    }

    @Test func expiryBeforeTheDeadlineKeepsIt() {
        var hold = OutputChoiceHold()
        let start = Date(timeIntervalSince1970: 1_000)
        let serial = hold.arm(deviceID: 57, now: start)
        hold.expire(serial: serial, now: start.addingTimeInterval(OutputChoiceHold.timeout - 0.001))
        #expect(hold.isHolding)
        let matched = hold.suppresses(57, now: start.addingTimeInterval(0.1))
        #expect(matched)
    }

    @Test func anOlderExpiryLeavesTheNewHold() {
        var hold = OutputChoiceHold()
        let start = Date(timeIntervalSince1970: 1_000)
        let first = hold.arm(deviceID: 57, now: start)
        let secondStart = start.addingTimeInterval(1)
        let second = hold.arm(deviceID: 81, now: secondStart)
        hold.expire(serial: first, now: start.addingTimeInterval(OutputChoiceHold.timeout))
        #expect(hold.deviceID == 81)
        hold.expire(serial: second, now: secondStart.addingTimeInterval(OutputChoiceHold.timeout - 0.001))
        #expect(hold.deviceID == 81)
        hold.expire(serial: second, now: secondStart.addingTimeInterval(OutputChoiceHold.timeout))
        #expect(!hold.isHolding)
    }

    private func route(_ id: UInt32, _ name: String, _ transport: AudioTransport) -> AudioRoute {
        AudioRoute(id: id, name: name, transport: transport)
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
