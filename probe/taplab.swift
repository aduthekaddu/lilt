import AVFoundation
import CoreAudio
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let system = AudioObjectID(kAudioObjectSystemObject)
let name = CommandLine.arguments.dropFirst().first ?? ""
func say(_ s: String) { print(String(format: "%8.3f ", CFAbsoluteTimeGetCurrent().truncatingRemainder(dividingBy: 10000)) + name + ": " + s) }

func addr(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}
func ids(_ o: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
    var a = addr(s, scope), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(o, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
    var v = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    guard AudioObjectGetPropertyData(o, &a, 0, nil, &size, &v) == noErr else { return [] }
    return v
}
func u32(_ o: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
    var a = addr(s, scope), size: UInt32 = 4, v: UInt32 = 0
    return AudioObjectGetPropertyData(o, &a, 0, nil, &size, &v) == noErr ? v : nil
}
func f64(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> Double? {
    var a = addr(s), size: UInt32 = 8, v = 0.0
    return AudioObjectGetPropertyData(o, &a, 0, nil, &size, &v) == noErr ? v : nil
}
func str(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> String {
    var a = addr(s), size = UInt32(MemoryLayout<CFString?>.size), v: Unmanaged<CFString>?
    guard AudioObjectGetPropertyData(o, &a, 0, nil, &size, &v) == noErr else { return "?" }
    return v?.takeRetainedValue() as String? ?? "?"
}
func processObject(_ pid: pid_t) -> AudioObjectID {
    var a = addr(kAudioHardwarePropertyTranslatePIDToProcessObject), p = pid, size: UInt32 = 4, v: AudioObjectID = 0
    AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<pid_t>.size), &p, &size, &v)
    return v
}
func defaultOutput() -> AudioObjectID { u32(system, kAudioHardwarePropertyDefaultOutputDevice) ?? 0 }
func format(_ tap: AudioObjectID) -> String {
    var a = addr(kAudioTapPropertyFormat), d = AudioStreamBasicDescription(), size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    let e = AudioObjectGetPropertyData(tap, &a, 0, nil, &size, &d)
    return "err \(e) rate \(d.mSampleRate) ch \(d.mChannelsPerFrame) flags \(d.mFormatFlags) bytes \(d.mBytesPerFrame)"
}

final class Meter { var calls = 0, peak: Float = 0, buffers = "", frames = 0 }

func aggregate(tap uuid: UUID?, output: AudioObjectID?, autoStart: Bool, noInput: Bool = false) -> AudioObjectID {
    var d: [String: Any] = [kAudioAggregateDeviceNameKey: "TapLab", kAudioAggregateDeviceUIDKey: "dev.taplab." + UUID().uuidString,
                            kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceIsStackedKey: false,
                            kAudioAggregateDeviceTapAutoStartKey: autoStart]
    if let output {
        let uid = str(output, kAudioDevicePropertyDeviceUID)
        d[kAudioAggregateDeviceMainSubDeviceKey] = uid
        d[kAudioAggregateDeviceSubDeviceListKey] = [noInput ? [kAudioSubDeviceUIDKey: uid, kAudioSubDeviceInputChannelsKey: 0] : [kAudioSubDeviceUIDKey: uid]]
    }
    if let uuid { d[kAudioAggregateDeviceTapListKey] = [[kAudioSubTapUIDKey: uuid.uuidString, kAudioSubTapDriftCompensationKey: true]] }
    var id: AudioObjectID = 0
    let e = AudioHardwareCreateAggregateDevice(d as CFDictionary, &id)
    say("aggregate err \(e) id \(id) rate \(f64(id, kAudioDevicePropertyNominalSampleRate) ?? -1) buffer \(u32(id, kAudioDevicePropertyBufferFrameSize) ?? 0) in streams \(ids(id, kAudioDevicePropertyStreams, kAudioDevicePropertyScopeInput).count) out streams \(ids(id, kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput).count)")
    return id
}
func makeTap(_ processes: [AudioObjectID], global: Bool, _ mute: CATapMuteBehavior) -> (AudioObjectID, UUID) {
    let d = global ? CATapDescription(stereoGlobalTapButExcludeProcesses: processes) : CATapDescription(stereoMixdownOfProcesses: processes)
    d.name = "TapLab"; d.isPrivate = true; d.muteBehavior = mute
    var id: AudioObjectID = 0
    let e = AudioHardwareCreateProcessTap(d, &id)
    say("tap err \(e) id \(id) format \(format(id))")
    return (id, d.uuid)
}
func peak(_ list: UnsafePointer<AudioBufferList>) -> (Float, String, Int) {
    var top: Float = 0, text = "", frames = 0
    for b in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list)) {
        text += "[\(b.mNumberChannels)ch \(b.mDataByteSize)b \(b.mData == nil ? "nil" : "ok")]"
        guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
        let n = Int(b.mDataByteSize) / 4
        frames = n / max(1, Int(b.mNumberChannels))
        for i in 0..<n { top = max(top, abs(p[i])) }
    }
    return (top, text, frames)
}
func report(_ meter: Meter, seconds: Double, step: Double = 0.25) {
    let end = CFAbsoluteTimeGetCurrent() + seconds
    while CFAbsoluteTimeGetCurrent() < end {
        RunLoop.current.run(until: Date() + step)
        say(String(format: "level %.4f calls %d frames %d %@", meter.peak, meter.calls, meter.frames, meter.buffers))
        meter.peak = 0; meter.calls = 0
    }
}

let args = Array(CommandLine.arguments.dropFirst())
func mute(_ s: String) -> CATapMuteBehavior { s == "muted" ? .muted : s == "whenTapped" ? .mutedWhenTapped : .unmuted }

switch args.first ?? "" {
case "devices":
    for d in ids(system, kAudioHardwarePropertyDevices) {
        say("\(d) '\(str(d, kAudioObjectPropertyName))' uid \(str(d, kAudioDevicePropertyDeviceUID)) in \(ids(d, kAudioDevicePropertyStreams, kAudioDevicePropertyScopeInput).count) out \(ids(d, kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput).count) rate \(f64(d, kAudioDevicePropertyNominalSampleRate) ?? -1) buffer \(u32(d, kAudioDevicePropertyBufferFrameSize) ?? 0) default \(d == defaultOutput())")
    }
case "default":
    for d in ids(system, kAudioHardwarePropertyDevices) where str(d, kAudioObjectPropertyName).contains(args[1]) {
        var a = addr(kAudioHardwarePropertyDefaultOutputDevice), v = d
        say("set default \(AudioObjectSetPropertyData(system, &a, 0, nil, 4, &v))")
    }
case "procs":
    for p in ids(system, kAudioHardwarePropertyProcessObjectList) {
        say("\(p) pid \(u32(p, kAudioProcessPropertyPID) ?? 0) '\(str(p, kAudioProcessPropertyBundleID))' running \(u32(p, kAudioProcessPropertyIsRunning) ?? 9) out \(u32(p, kAudioProcessPropertyIsRunningOutput) ?? 9) devices \(ids(p, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput))")
    }
case "watch":
    let p = processObject(pid_t(args[1])!)
    say("object \(p)")
    for (name, s) in [("isRunning", kAudioProcessPropertyIsRunning), ("isRunningOutput", kAudioProcessPropertyIsRunningOutput), ("devices", kAudioProcessPropertyDevices)] {
        var a = addr(s, s == kAudioProcessPropertyDevices ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeGlobal)
        AudioObjectAddPropertyListenerBlock(p, &a, .main) { _, _ in say("\(name) changed: running \(u32(p, kAudioProcessPropertyIsRunning) ?? 9) out \(u32(p, kAudioProcessPropertyIsRunningOutput) ?? 9)") }
    }
    var a = addr(kAudioHardwarePropertyProcessObjectList)
    AudioObjectAddPropertyListenerBlock(system, &a, .main) { _, _ in say("process list changed: \(ids(system, kAudioHardwarePropertyProcessObjectList).count)") }
    RunLoop.current.run(until: Date() + Double(args[2])!)
case "record":   // what really reaches the output: the input side of a loopback device
    guard let d = ids(system, kAudioHardwarePropertyDevices).first(where: { str($0, kAudioObjectPropertyName).contains(args[1]) }) else { say("no device"); exit(1) }
    let meter = Meter(); var last: Float = -1
    var proc: AudioDeviceIOProcID?
    AudioDeviceCreateIOProcIDWithBlock(&proc, d, nil) { _, input, _, _, _ in
        let (p, text, frames) = peak(input); meter.calls += 1;
        if abs(p - last) > 0.03 { last = p; let t = CFAbsoluteTimeGetCurrent(); DispatchQueue.main.async { print(String(format: "%8.3f STEP %.3f", t.truncatingRemainder(dividingBy: 10000), p)) } }; meter.peak = max(meter.peak, p); meter.buffers = text; meter.frames = frames
    }
    say("start \(AudioDeviceStart(d, proc))")
    RunLoop.current.run(until: Date() + Double(args[2])!)
case "listen":   // listen <pid|global> <seconds> <mute> <tapOnly|withOutput> [autostart]
    let (tap, uuid) = makeTap(args[1] == "global" ? [] : args[1].split(separator: ",").map { processObject(pid_t($0)!) }, global: args[1] == "global", mute(args[3]))
    let began = CFAbsoluteTimeGetCurrent()
    let agg = aggregate(tap: uuid, output: args[4] == "withOutput" ? defaultOutput() : nil, autoStart: args.count > 5)
    let meter = Meter()
    var proc: AudioDeviceIOProcID?, first = false
    AudioDeviceCreateIOProcIDWithBlock(&proc, agg, nil) { _, input, _, _, _ in
        let (p, text, frames) = peak(input); meter.calls += 1; meter.peak = max(meter.peak, p); meter.buffers = text; meter.frames = frames
        if p > 0, !first { first = true; let t = CFAbsoluteTimeGetCurrent() - began; DispatchQueue.main.async { say(String(format: "first sound after %.3f s", t)) } }
    }
    say("start \(AudioDeviceStart(agg, proc))")
    report(meter, seconds: Double(args[2])!)
    let end = CFAbsoluteTimeGetCurrent()
    AudioDeviceStop(agg, proc); AudioDeviceDestroyIOProcID(agg, proc!); AudioHardwareDestroyAggregateDevice(agg); AudioHardwareDestroyProcessTap(tap)
    say(String(format: "torn down in %.1f ms", (CFAbsoluteTimeGetCurrent() - end) * 1000))
case "hold":     // hold <pid> <seconds> <mute>: a tap nobody reads
    let (tap, uuid) = makeTap([processObject(pid_t(args[1])!)], global: false, mute(args[3]))
    var agg: AudioObjectID = 0
    if args.count > 4 { agg = aggregate(tap: uuid, output: nil, autoStart: false) }
    RunLoop.current.run(until: Date() + Double(args[2])!)
    if agg != 0 { say("aggregate gone \(AudioHardwareDestroyAggregateDevice(agg))"); RunLoop.current.run(until: Date() + 0.5) }
    say("destroy \(AudioHardwareDestroyProcessTap(tap))")
case "gain":     // gain <pid> <gain> <seconds> <mute> [frames]
    let (tap, uuid) = makeTap([processObject(pid_t(args[1])!)], global: false, mute(args[4]))
    let out = defaultOutput(), gain = Float(args[2])!
    let agg = aggregate(tap: uuid, output: out, autoStart: false, noInput: args.count > 6)
    if args.count > 5 { var a = addr(kAudioDevicePropertyBufferFrameSize), v = UInt32(args[5])!; say("buffer \(AudioObjectSetPropertyData(agg, &a, 0, nil, 4, &v))") }
    let meter = Meter(); var outText = ""
    var proc: AudioDeviceIOProcID?
    AudioDeviceCreateIOProcIDWithBlock(&proc, agg, nil) { _, input, _, output, _ in
        let (p, text, frames) = peak(input); meter.calls += 1; meter.peak = max(meter.peak, p); meter.buffers = text; meter.frames = frames
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)), outs = UnsafeMutableAudioBufferListPointer(output)
        if outText.isEmpty { outText = outs.map { "[\($0.mNumberChannels)ch \($0.mDataByteSize)b]" }.joined() }
        guard let from = ins.last?.mData?.assumingMemoryBound(to: Float.self), let to = outs.first, let dest = to.mData?.assumingMemoryBound(to: Float.self) else { return }
        let n = min(Int(ins.last!.mDataByteSize), Int(to.mDataByteSize)) / 4
        for i in 0..<n { dest[i] = from[i] * gain }
    }
    say("proc made")
    // Only the tap's stream: the device's own microphone stays closed.
    let streams = ids(agg, kAudioDevicePropertyStreams, kAudioDevicePropertyScopeInput).count
    let size = MemoryLayout<AudioHardwareIOProcStreamUsage>.size + 4 * max(0, streams - 1)
    let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
    let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
    usage.pointee.mIOProc = unsafeBitCast(proc, to: UnsafeMutableRawPointer.self); usage.pointee.mNumberStreams = UInt32(streams)
    let flags = raw.advanced(by: MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!).assumingMemoryBound(to: UInt32.self)
    for i in 0..<streams { flags[i] = i == streams - 1 ? 1 : 0 }
    var ua = addr(kAudioDevicePropertyIOProcStreamUsage, kAudioDevicePropertyScopeInput)
    say("usage \(AudioObjectSetPropertyData(agg, &ua, 0, nil, UInt32(size), raw)) of \(streams) streams")
    say("start \(AudioDeviceStart(agg, proc))")
    report(meter, seconds: Double(args[3])!, step: 0.5)
    say("output buffers \(outText)")
    AudioDeviceStop(agg, proc); AudioDeviceDestroyIOProcID(agg, proc!); AudioHardwareDestroyAggregateDevice(agg); AudioHardwareDestroyProcessTap(tap)
case "out":      // out <device> <seconds>: plays through a device with a proc of its own, as the HAL has it
    let d = ids(system, kAudioHardwarePropertyDevices).first { str($0, kAudioObjectPropertyName).contains(args[1]) }!
    var proc: AudioDeviceIOProcID?, phase = 0.0
    AudioDeviceCreateIOProcIDWithBlock(&proc, d, nil) { _, _, _, output, _ in
        for b in UnsafeMutableAudioBufferListPointer(output) { let p = b.mData!.assumingMemoryBound(to: Float.self); for i in 0..<Int(b.mDataByteSize) / 8 { phase += 0.05; p[2 * i] = Float(0.2 * sin(phase)); p[2 * i + 1] = p[2 * i] } }
    }
    say("proc made"); say("start \(AudioDeviceStart(d, proc))")
    RunLoop.current.run(until: Date() + Double(args[2])!)
case "unit":     // unit <device> <seconds>: the same through an audio unit whose input is off
    let d = ids(system, kAudioHardwarePropertyDevices).first { str($0, kAudioObjectPropertyName).contains(args[1]) }!
    var what = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
    var unit: AudioUnit?
    AudioComponentInstanceNew(AudioComponentFindNext(nil, &what)!, &unit)
    var id = d; say("device \(AudioUnitSetProperty(unit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, 4))")
    var callback = AURenderCallbackStruct(inputProc: { _, _, _, _, frames, data in
        for b in UnsafeMutableAudioBufferListPointer(data!) { let p = b.mData!.assumingMemoryBound(to: Float.self); for i in 0..<Int(b.mDataByteSize) / 4 { p[i] = 0.2 * sin(Float(i) * 0.05) } }
        return noErr
    }, inputProcRefCon: nil)
    say("callback \(AudioUnitSetProperty(unit!, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)))")
    say("init \(AudioUnitInitialize(unit!)) start \(AudioOutputUnitStart(unit!))")
    RunLoop.current.run(until: Date() + Double(args[2])!)
case "play":     // play <file> <step,step,…>: seconds of sound and of pause by turns, the sound closed in the pauses
    let engine = AVAudioEngine(), node = AVAudioPlayerNode(), file = try! AVAudioFile(forReading: URL(fileURLWithPath: args[1]))
    engine.attach(node); engine.connect(node, to: engine.mainMixerNode, format: file.processingFormat)
    for (i, step) in args[2].split(separator: ",").enumerated() {
        if i % 2 == 0 { say("sound on"); try! engine.start(); node.scheduleFile(file, at: nil); node.play() } else { say("sound off"); node.stop(); engine.stop() }
        RunLoop.current.run(until: Date() + Double(step)!)
    }
    say("quits")
case "buffer":   // buffer <pid> <frames>…: a tap alone, with larger buffers
    let (tap, uuid) = makeTap([processObject(pid_t(args[1])!)], global: false, .unmuted)
    for frames in args.dropFirst(2) {
        let agg = aggregate(tap: uuid, output: nil, autoStart: false)
        var a = addr(kAudioDevicePropertyBufferFrameSize), v = UInt32(frames)!
        let e = AudioObjectSetPropertyData(agg, &a, 0, nil, 4, &v), meter = Meter()
        var proc: AudioDeviceIOProcID?
        AudioDeviceCreateIOProcIDWithBlock(&proc, agg, nil) { _, input, _, _, _ in let (p, text, n) = peak(input); meter.calls += 1; meter.peak = max(meter.peak, p); meter.buffers = text; meter.frames = n }
        say("buffer \(frames) set \(e) start \(AudioDeviceStart(agg, proc))")
        report(meter, seconds: 1, step: 1)
        AudioDeviceStop(agg, proc); AudioDeviceDestroyIOProcID(agg, proc!); AudioHardwareDestroyAggregateDevice(agg)
    }
    AudioHardwareDestroyProcessTap(tap)
case "tone":     // tone <file> <seconds> <hz> <amplitude>
    let rate = 48000.0, n = Int(rate * Double(args[2])!)
    let file = try! AVAudioFile(forWriting: URL(fileURLWithPath: args[1]), settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16])
    let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n))!
    b.frameLength = AVAudioFrameCount(n)
    for c in 0..<2 { for i in 0..<n { b.floatChannelData![c][i] = Float(args[4])! * Float(sin(2 * .pi * Double(args[3])! * Double(i) / rate)) } }
    try! file.write(from: b)
case "clickfile":   // a short burst every half second
    let rate = 48000.0, n = Int(rate * Double(args[2])!)
    let file = try! AVAudioFile(forWriting: URL(fileURLWithPath: args[1]), settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16])
    let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n))!
    b.frameLength = AVAudioFrameCount(n)
    for c in 0..<2 { for i in 0..<n { b.floatChannelData![c][i] = i % 24000 < 480 ? 0.8 * Float(cos(2 * .pi * 1000 * Double(i % 24000) / rate)) : 0 } }
    try! file.write(from: b)
case "rate":     // rate <device> <hz>
    let d = ids(system, kAudioHardwarePropertyDevices).first { str($0, kAudioObjectPropertyName).contains(args[1]) }!
    var a = addr(kAudioDevicePropertyNominalSampleRate), v = Double(args[2])!
    let e = AudioObjectSetPropertyData(d, &a, 0, nil, 8, &v); usleep(500_000); say("set \(e), now \(f64(d, kAudioDevicePropertyNominalSampleRate) ?? -1)")
case "hear":     // hear <device> <seconds>: the pitch, the level, and when within each half second a click comes
    let d = ids(system, kAudioHardwarePropertyDevices).first { str($0, kAudioObjectPropertyName).contains(args[1]) }!
    let rate = f64(d, kAudioDevicePropertyNominalSampleRate)!
    var proc: AudioDeviceIOProcID?, index = 0, silent = 0, before: Float = 0, rises = 0, top: Float = 0
    AudioDeviceCreateIOProcIDWithBlock(&proc, d, nil) { _, input, time, _, _ in
        let b = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))[0], x = b.mData!.assumingMemoryBound(to: Float.self), ch = Int(b.mNumberChannels)
        for i in 0..<Int(b.mDataByteSize) / 4 / ch {
            let v = x[i * ch]
            if before <= 0, v > 0 { rises += 1 }
            before = v; top = max(top, abs(v))
            if abs(v) > 0.05 {
                if silent > 96, silent < 20000 { let ms = Double(silent) / rate * 1000; DispatchQueue.main.async { say(String(format: "gap of %.1f ms", ms)) } }
                if silent > 2000 { let ms = (Double(index + i) / rate).truncatingRemainder(dividingBy: 0.5) * 1000; DispatchQueue.main.async { say(String(format: "click at %.1f ms, %.2f", ms, v)) } }
                silent = 0
            } else { silent += 1 }
        }
        index += Int(b.mDataByteSize) / 4 / ch
    }
    AudioDeviceStart(d, proc)
    for _ in 0..<Int(args[2])! { RunLoop.current.run(until: Date() + 1); let r = rises, t = top; rises = 0; top = 0; if t > 0 { say(String(format: "%d Hz, level %.3f", r, t)) } }
default: print("?")
}
