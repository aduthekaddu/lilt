import AVFoundation
import LiltCore
import os

/// Plays the focus soundscape while a Focus block runs. The audio engine runs only then, and for the fade
/// out after it; the rest of the time nothing is allocated and the audio device is not held.
@MainActor
final class SoundscapePlayer {
    /// The soundscape the user chose, Off included.
    var soundscape: FocusSoundscape = .off { didSet { update() } }
    /// From 0 to 1.
    var volume: Double = 0.5 { didSet { update() } }
    /// Whether a Focus block runs now.
    var isFocusing = false { didSet { update() } }

    /// Behind a lock: the audio thread plays the mixer, and the main thread only says what is wanted.
    private var mixer: OSAllocatedUnfairLock<SoundscapeMixer>?
    private var engine: AVAudioEngine?
    /// Counts the changes, so that a stop planned for an earlier fade does not stop a later sound.
    private var generation = 0
    /// A new output device stops the engine, so it is made again for the new device.
    private var deviceObserver: NSObjectProtocol?

    private var wanted: FocusSoundscape { isFocusing ? soundscape : .off }

    private func update() {
        generation += 1
        let wanted = self.wanted
        let volume = Float(max(0, min(1, self.volume)))
        if wanted != .off, engine == nil { startEngine() }
        guard let mixer else { return }
        mixer.withLock {
            $0.wanted = wanted
            $0.volume = volume
        }
        guard wanted == .off else { return }
        let planned = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + SoundscapeMixer.fadeSeconds + 0.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == planned else { return }
                self.stopIfSilent()
            }
        }
    }

    private func startEngine() {
        let engine = AVAudioEngine()
        let outputRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let rate = outputRate > 0 ? outputRate : 44_100
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
        let mixer = OSAllocatedUnfairLock(initialState: SoundscapeMixer(sampleRate: rate, seed: UInt64.random(in: 1...UInt64.max)))
        let node = AVAudioSourceNode(format: format, renderBlock: Self.render(mixer))
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            engine.detach(node)
            return
        }
        self.engine = engine
        self.mixer = mixer
        deviceObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.release()
                self?.update()
            }
        }
    }

    /// Made outside the main actor: the block runs on the audio thread, and must not be taken as the main actor's.
    private nonisolated static func render(_ mixer: OSAllocatedUnfairLock<SoundscapeMixer>) -> AVAudioSourceNodeRenderBlock {
        { _, _, frameCount, buffers in
            let list = UnsafeMutableAudioBufferListPointer(buffers)
            guard let first = list.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let samples = UnsafeMutableBufferPointer(start: data, count: Int(frameCount))
            mixer.withLockUnchecked { $0.fill(samples) }
            // A mono format has one buffer; copy to any other so that both ears hear the same.
            for buffer in list.dropFirst() {
                buffer.mData?.copyMemory(from: data, byteCount: Int(frameCount) * MemoryLayout<Float>.size)
            }
            return noErr
        }
    }

    private func stopIfSilent() {
        guard let mixer, mixer.withLock({ $0.isSilent }) else { return }
        release()
    }

    private func release() {
        if let deviceObserver { NotificationCenter.default.removeObserver(deviceObserver) }
        deviceObserver = nil
        engine?.stop()
        engine = nil
        mixer = nil
    }
}
