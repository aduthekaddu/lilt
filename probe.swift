import AVFoundation
import CoreAudio
import Foundation
import IOBluetooth
import IOKit
import IOKit.ps
import ObjectiveC

setvbuf(stdout, nil, _IOLBF, 0)
func section(_ name: String) { print("\n### \(name)") }
let any = UnsafeMutableRawPointer(bitPattern: -2)
func has(_ name: String) -> UnsafeMutableRawPointer? { dlsym(any, name) }

section("symbols")
for n in ["IOPSCopyPowerSourcesByType", "IOPSAccNotificationCreateRunLoopSource", "IOPSCreateAttachNotification", "IOPSAccCreateAttachNotification", "IOPSAccCreateLimitedPowerNotification", "IOPSCreatePowerSource", "IOPSSetPowerSourceDetails", "IOPSReleasePowerSource"] {
    print(n, has(n) != nil)
}

func methods(_ cls: String, _ words: [String]) {
    guard let c = NSClassFromString(cls) else { return print(cls, "no class") }
    for (kind, k) in [("-", c as AnyClass), ("+", object_getClass(c)!)] {
        var n: UInt32 = 0
        guard let list = class_copyMethodList(k, &n) else { continue }
        let found = (0..<Int(n)).compactMap { i -> String? in
            let s = NSStringFromSelector(method_getName(list[i]))
            guard words.contains(where: { s.lowercased().contains($0) }) else { return nil }
            return s + " " + String(cString: method_getTypeEncoding(list[i])!)
        }.sorted()
        for f in found { print(cls, kind, f) }
        free(list)
    }
}
section("IOBluetoothDevice")
methods("IOBluetoothDevice", ["battery", "listening", "anc", "transparen", "headphone", "isapple", "inear", "productid", "vendorid", "conversation", "adaptive"])
section("AVOutputDevice")
dlopen("/System/Library/PrivateFrameworks/MediaExperience.framework/MediaExperience", RTLD_NOW)
methods("AVOutputDevice", ["listening", "battery", "anc", "headphone"])
methods("AVOutputContext", ["shared", "outputdevice", "system"])

section("accessories without rights")
typealias CopyByType = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
typealias Create = @convention(c) (UnsafeMutablePointer<OpaquePointer?>) -> Int32
typealias SetDetails = @convention(c) (OpaquePointer?, CFDictionary) -> Int32
typealias Release = @convention(c) (OpaquePointer?) -> Int32
let copy = has("IOPSCopyPowerSourcesByType").map { unsafeBitCast($0, to: CopyByType.self) }
func accessories() -> String {
    guard let blob = copy?(4)?.takeRetainedValue() else { return "nil" }
    let list = IOPSCopyPowerSourcesList(blob).takeRetainedValue() as [CFTypeRef]
    return "\(list.count): " + list.map { "\(IOPSGetPowerSourceDescription(blob, $0)?.takeUnretainedValue() as NSDictionary? ?? [:])" }.joined(separator: "\n")
}
print(accessories())
nonisolated(unsafe) var counts: [String: Int] = [:]
for key in ["com.apple.system.accpowersources.attach", "com.apple.system.accpowersources.timeremaining", "com.apple.system.accpowersources.source"] {
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, name, _, _ in counts[(name!.rawValue as String), default: 0] += 1 }, key as CFString, nil, .deliverImmediately)
}
if let create = has("IOPSCreatePowerSource").map({ unsafeBitCast($0, to: Create.self) }),
   let set = has("IOPSSetPowerSourceDetails").map({ unsafeBitCast($0, to: SetDetails.self) }),
   let release = has("IOPSReleasePowerSource").map({ unsafeBitCast($0, to: Release.self) }) {
    section("fake accessories, uid \(getuid())")
    var made: [OpaquePointer?] = []
    for (part, level) in [("Left", 81), ("Right", 78), ("Case", 40)] {
        var id: OpaquePointer?
        let r = create(&id)
        let d: [String: Any] = ["Name": "AirPods Pro", "Type": "Accessory Source", "Transport Type": "Bluetooth", "Current Capacity": level, "Max Capacity": 100, "Is Present": true, "Is Charging": part == "Case",
                                "Power Source State": "Battery Power", "Accessory Category": part == "Case" ? "Audio Battery Case" : "Headphone", "Accessory Identifier": "AA:BB:CC:DD:EE:FF-\(part)", "Group Identifier": "AA:BB:CC:DD:EE:FF", "Part Identifier": part, "Part Name": "AirPods Pro \(part)", "Vendor ID": 76, "Product ID": 8228]
        let s = set(id, d as CFDictionary)
        print(part, String(r, radix: 16), String(s, radix: 16))
        made.append(id)
    }
    RunLoop.main.run(until: Date() + 2)
    print(accessories()); print(counts)
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["-g", "accps"]; try? p.run(); p.waitUntilExit()
    for id in made { _ = release(id) }
    RunLoop.main.run(until: Date() + 2)
    print("after", accessories()); print(counts)
}
section("cameras")
print("status", AVCaptureDevice.authorizationStatus(for: .video).rawValue)
let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified).devices
print(found.map { "\($0.localizedName) \($0.uniqueID) \($0.deviceType.rawValue)" }, "preferred", AVCaptureDevice.systemPreferredCamera?.localizedName ?? "none")
section("hid")
var it: io_iterator_t = 0
IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDeviceManagementHIDEventService"), &it)
var n = 0; while case let s = IOIteratorNext(it), s != 0 { n += 1; IOObjectRelease(s) }
print("AppleDeviceManagementHIDEventService", n)
section("paired (needs Bluetooth)")
if CommandLine.arguments.contains("bt") { print(IOBluetoothDevice.pairedDevices()?.count ?? -1) }
print("end")
