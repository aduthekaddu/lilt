// AirPods that do not exist, to see what Lilt does when some connect: swift scripts/fake-airpods.swift [left right case]
// macOS lets any program publish the battery of an accessory. These connect, run low after ten seconds, and are gone when
// the program ends, ten seconds later or with Control-C.
import Foundation

func find<Function>(_ name: String) -> Function {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) ?? dlsym(dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY), name) else { fatalError("This macOS has no \(name).") }
    return unsafeBitCast(symbol, to: Function.self)
}
// IOKit exports these without a header.
let create: @convention(c) (UnsafeMutablePointer<UnsafeRawPointer?>) -> Int32 = find("IOPSCreatePowerSource")
let describe: @convention(c) (UnsafeRawPointer, CFDictionary) -> Int32 = find("IOPSSetPowerSourceDetails")

let asked = CommandLine.arguments.dropFirst().compactMap { Int($0) }, levels = asked.count == 3 ? asked : [81, 78, 40]
let parts = ["Left", "Right", "Case"].map { part -> (name: String, source: UnsafeRawPointer) in
    var source: UnsafeRawPointer?
    guard create(&source) == 0, let source else { fatalError("macOS took no accessory.") }
    return (part, source)
}

func publish(_ levels: [Int]) {
    for (part, level) in zip(parts, levels) {
        let words: [String: Any] = ["Type": "Accessory Source", "Transport Type": "Bluetooth", "Name": "Test’s AirPods Pro", "Accessory Category": part.name == "Case" ? "Audio Battery Case" : "Headphone",
                                    "Accessory Identifier": "02:00:00:00:00:01-\(part.name)", "Group Identifier": "02:00:00:00:00:01", "Part Identifier": part.name,
                                    "Current Capacity": level, "Max Capacity": 100, "Is Present": true, "Is Charging": part.name == "Case", "Power Source State": "Battery Power"]
        guard describe(part.source, words as CFDictionary) == 0 else { fatalError("macOS took no battery.") }
    }
    print("Left \(levels[0]) %, right \(levels[1]) %, case \(levels[2]) %")
}

publish(levels)
sleep(10)
publish([18, 18, levels[2]])
sleep(10)
