import DiskArbitration
import Foundation
import IOKit

/// Each request owns its Disk Arbitration session. Only the worker thread waits for callbacks.
final class DriveEject {
    private let completed = DispatchSemaphore(value: 0)
    private let disappeared = DispatchSemaphore(value: 0)
    private var failure: Error?

    private static let completion: DADiskEjectCallback = { _, dissenter, context in
        let request = Unmanaged<DriveEject>.fromOpaque(context!).takeUnretainedValue()
        if let dissenter {
            let reason = DADissenterGetStatusString(dissenter) as String? ?? "The disk could not be ejected."
            request.failure = NSError(domain: NSOSStatusErrorDomain, code: Int(DADissenterGetStatus(dissenter)),
                                      userInfo: [NSLocalizedDescriptionKey: reason])
        }
        request.completed.signal()
    }

    /// `uuid` is the volume the user saw. Another one may be mounted at its path by now, and that one stays.
    static func eject(_ url: URL, uuid: String?) throws {
        guard let session = DASessionCreate(nil),
              let volume = DADiskCreateFromVolumePath(nil, session, url as CFURL),
              let info = DADiskCopyDescription(volume) as? [String: Any],
              let mount = info[kDADiskDescriptionVolumePathKey as String] as? URL,
              mount.standardizedFileURL.path == url.standardizedFileURL.path,
              try url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString == uuid,
              let whole = DADiskCopyWholeDisk(volume) else { throw CocoaError(.fileNoSuchFile) }

        guard let device = physicalDisk(whole, session: session),
              let name = DADiskGetBSDName(device) else { throw CocoaError(.fileNoSuchFile) }
        let match = [kDADiskDescriptionMediaBSDNameKey as String: String(cString: name)]
        let queue = DispatchQueue(label: "Lilt.DriveEject")
        let request = DriveEject()
        let context = Unmanaged.passUnretained(request).toOpaque()
        defer {
            DASessionSetDispatchQueue(session, nil)
            // Drain callbacks before releasing their unretained context.
            withExtendedLifetime(request) { queue.sync {} }
        }
        DARegisterDiskDisappearedCallback(session, match as CFDictionary, { _, context in
            Unmanaged<DriveEject>.fromOpaque(context!).takeUnretainedValue().disappeared.signal()
        }, context)
        DASessionSetDispatchQueue(session, queue)
        DADiskUnmount(whole, DADiskUnmountOptions(kDADiskUnmountOptionWhole), completion, context)
        request.completed.wait()
        if let failure = request.failure { throw failure }
        DADiskEject(device, DADiskEjectOptions(kDADiskEjectOptionDefault), completion, context)
        request.completed.wait()
        if let failure = request.failure { throw failure }
        guard request.disappeared.wait(timeout: .now() + 5) == .success else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                          userInfo: [NSLocalizedDescriptionKey: "The device is still attached."])
        }
    }

    /// An APFS whole disk is synthesized. Its physical store is a partition on the next
    /// whole IOMedia up the service tree. Ordinary disks have no such parent.
    private static func physicalDisk(_ whole: DADisk, session: DASession) -> DADisk? {
        var entry = DADiskCopyIOMedia(whole)
        guard entry != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(entry) }
        var parent: io_registry_entry_t = 0
        while IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS {
            IOObjectRelease(entry)
            entry = parent
            guard IOObjectConformsTo(entry, "IOMedia") != 0,
                  IORegistryEntryCreateCFProperty(entry, "Whole" as CFString, nil, 0)?.takeRetainedValue() as? Bool == true else { continue }
            return DADiskCreateFromIOMedia(nil, session, entry)
        }
        return whole
    }
}
