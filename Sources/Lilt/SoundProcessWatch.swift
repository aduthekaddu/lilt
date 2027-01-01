import CoreAudio
import Darwin
import Foundation
import LiltCore

/// Which app a program belongs to.
enum ProcessOwner {
    /// The app around the program, or its file. Safari plays through a service of macOS that lies in no app: then the
    /// app is the one macOS holds responsible for it.
    static func of(_ pid: pid_t) -> String? {
        guard let path = path(of: pid) else { return nil }
        let owner = AppUse.owner(of: path)
        guard !owner.hasSuffix(".app"), owner.hasPrefix("/System/"), let asked = responsible?(pid), asked > 0, asked != pid,
              let app = Self.path(of: asked).map(AppUse.owner), app.hasSuffix(".app") else { return owner }
        return app
    }

    private static func path(of pid: pid_t) -> String? {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Int(4 * MAXPATHLEN)) { buffer in
            let length = proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count))
            return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
        }
    }

    /// The call behind the names in Activity Monitor and in Privacy & Security. No header has it.
    private static let responsible: (@convention(c) (pid_t) -> pid_t)? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: (@convention(c) (pid_t) -> pid_t).self) }
}

/// Tells when a program opens or closes the sound, starts or stops, or plays on another device. Core Audio calls when
/// one of these changes, so it costs nothing in between.
final class SoundProcessWatch: @unchecked Sendable {
    private struct Listened: Hashable {
        var object: AudioObjectID
        var selector: AudioObjectPropertySelector
        var scope = kAudioObjectPropertyScopeGlobal

        var address: AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        }
    }

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    /// Several of them come at once. One look answers them all.
    private static let gather = DispatchTimeInterval.milliseconds(40)

    /// Everything below belongs to this queue.
    private let queue = DispatchQueue(label: "dev.lilt.sound-programs", qos: .userInitiated)
    private let onChange: @MainActor ([SoundProcess]) -> Void
    private var listener: AudioObjectPropertyListenerBlock?
    private var listened: Set<Listened> = []
    private var isLooking = false

    /// `onChange` is called with the programs of now after `start`, and again whenever they change.
    init(onChange: @escaping @MainActor ([SoundProcess]) -> Void) {
        self.onChange = onChange
    }

    func start() {
        queue.async { [self] in
            guard listener == nil else { return }
            listener = { [weak self] _, _ in self?.changed() }
            look()
        }
    }

    func stop() {
        queue.async { [self] in
            listen(to: [])
            listener = nil
        }
    }

    private func changed() {
        guard !isLooking else { return }
        isLooking = true
        queue.asyncAfter(deadline: .now() + Self.gather) { [weak self] in
            self?.isLooking = false
            self?.look()
        }
    }

    private func look() {
        guard listener != nil else { return }
        let processes = AudioDevices.processes()
        // macOS 26 tells nothing of a program's output alone, only that its sound runs.
        listen(to: Set(processes.flatMap { process in
            [Listened(object: process.id, selector: kAudioProcessPropertyIsRunning), Listened(object: process.id, selector: kAudioProcessPropertyIsRunningOutput),
             Listened(object: process.id, selector: kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput)]
        } + [Listened(object: Self.system, selector: kAudioHardwarePropertyProcessObjectList), Listened(object: Self.system, selector: kAudioHardwarePropertyDefaultOutputDevice)]))
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onChange(processes) }
        }
    }

    private func listen(to wanted: Set<Listened>) {
        guard let listener else { return }
        for old in listened.subtracting(wanted) {
            var address = old.address
            AudioObjectRemovePropertyListenerBlock(old.object, &address, queue, listener)
        }
        for new in wanted.subtracting(listened) {
            var address = new.address
            AudioObjectAddPropertyListenerBlock(new.object, &address, queue, listener)
        }
        listened = wanted
    }
}
