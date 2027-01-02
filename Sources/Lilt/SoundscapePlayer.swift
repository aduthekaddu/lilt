import AVFoundation
import LiltCore
import os

/// Plays the focus soundscape while a Focus block runs, and for a moment when Settings asks for it. The audio engine runs
/// only then and for the fade out after it (`SoundscapeOutput`); the rest of the time nothing is allocated and the audio
/// device is not held.
@MainActor
final class SoundscapePlayer {
    static let shared = SoundscapePlayer()

    /// The soundscape the user chose, Off included.
    var soundscape: FocusSoundscape = .off { didSet { if soundscape != oldValue { update() } } }
    /// From 0 to 1.
    var volume: Double = 0.5 { didSet { if volume != oldValue { update() } } }
    /// Whether a Focus block runs now.
    var isFocusing = false { didSet { if isFocusing != oldValue { update() } } }
    private var isPreviewing = false { didSet { if isPreviewing != oldValue { update() } } }
    private var previewEnd: DispatchWorkItem?
    private let sound: Sound
    private static let previewLength = SoundscapeMixer.fadeSeconds + 2

    /// Tests play on an engine of their own, which makes no sound.
    init(open: @escaping Opener = { LiveEngine($0, broke: $1) }) { sound = Sound(open: open) }

    /// Lets the chosen soundscape be heard for a few seconds without a Focus block.
    func preview() {
        previewEnd?.cancel()
        isPreviewing = true
        let end = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.isPreviewing = false } }
        previewEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.previewLength, execute: end)
    }

    /// After a sleep, which can have stopped the engine.
    func lookAgain() { sound.lookAgain() }

    private func update() {
        sound.play(isFocusing || isPreviewing ? soundscape : .off, volume: Float(max(0, min(1, volume))))
    }

    typealias Mixer = OSAllocatedUnfairLock<SoundscapeMixer>
    /// Starts an engine that plays the mixer, or gives nothing when this Mac cannot play now. The engine says when the
    /// output has changed under it, which stops it.
    typealias Opener = @Sendable (Mixer, _ broke: @escaping @Sendable () -> Void) -> (any SoundscapeEngine)?

    /// Starting and stopping an audio engine makes its caller wait for the audio device, just as the island goes to the
    /// timer's page. So the engine lives on a queue of its own, as Lilt's other sounds do.
    private final class Sound: @unchecked Sendable {
        private let queue = DispatchQueue(label: "dev.lilt.soundscape", qos: .userInitiated)
        private let open: Opener
        private var output = SoundscapeOutput()
        private var soundscape = FocusSoundscape.off
        private var volume: Float = 0
        /// Behind a lock: the audio thread plays the mixer, and this queue only says what is wanted.
        private var playing: (engine: any SoundscapeEngine, mixer: Mixer)?
        private var starts = 0

        init(open: @escaping Opener) { self.open = open }

        func play(_ soundscape: FocusSoundscape, volume: Float) {
            queue.async { [self] in
                (self.soundscape, self.volume) = (soundscape, volume)
                tellMixer()
                send(.wanted(soundscape != .off))
            }
        }

        func lookAgain() {
            queue.async { [self] in
                if let playing, !playing.engine.isRunning { send(.broke) }
            }
        }

        private func send(_ event: SoundscapeOutput.Event) {
            for effect in output.reduce(event) { perform(effect) }
        }

        private func perform(_ effect: SoundscapeOutput.Effect) {
            switch effect {
            case .start:
                start()
                send(.started(playing != nil))
            case .stop:
                playing?.engine.stop()
                playing = nil
            case .after(let seconds, let plan):
                queue.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.send(.due(plan)) }
            }
        }

        private func start() {
            let mixer = Mixer(initialState: SoundscapeMixer(seed: .random(in: 1...UInt64.max)))
            starts += 1
            let engine = open(mixer) { [weak self, starts] in
                self?.queue.async {
                    // What an engine says that was let go of since is about nothing any more.
                    if self?.starts == starts { self?.send(.broke) }
                }
            }
            playing = engine.map { ($0, mixer) }
            tellMixer()
        }

        private func tellMixer() {
            playing?.mixer.withLock { ($0.wanted, $0.volume) = (soundscape, volume) }
        }
    }
}

protocol SoundscapeEngine: AnyObject {
    var isRunning: Bool { get }
    func stop()
}

/// Plays on the Mac's output device.
private final class LiveEngine: SoundscapeEngine {
    private let engine = AVAudioEngine()
    private var observer: (any NSObjectProtocol)?

    init?(_ mixer: SoundscapePlayer.Mixer, broke: @escaping @Sendable () -> Void) {
        let device = engine.outputNode.outputFormat(forBus: 0)
        guard device.sampleRate > 0, device.channelCount > 0,
              // The soundscape is made at one rate and converted to the device's: its filters sound brighter at a higher one.
              let format = AVAudioFormat(standardFormatWithSampleRate: mixer.withLock(\.sampleRate), channels: 2)
        else { return nil }
        let node = AVAudioSourceNode(format: format, renderBlock: Self.render(mixer))
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in broke() }
        do { try engine.start() } catch {
            stop()
            return nil
        }
    }

    var isRunning: Bool { engine.isRunning }

    func stop() {
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
        engine.stop()
    }

    private static func render(_ mixer: SoundscapePlayer.Mixer) -> AVAudioSourceNodeRenderBlock {
        { _, _, _, buffers in
            let ears = UnsafeMutableAudioBufferListPointer(buffers)
            guard ears.count == 2 else { return noErr }
            mixer.withLockUnchecked { $0.fill(left: UnsafeMutableBufferPointer(ears[0]), right: UnsafeMutableBufferPointer(ears[1])) }
            return noErr
        }
    }
}
