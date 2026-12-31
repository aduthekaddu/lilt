import AVFoundation
import Foundation
import ImageIO
import LiltCore
import UniformTypeIdentifiers
import VideoToolbox

/// Writes a video or a sound again, smaller, with the Mac's own encoders. Whoever calls it is off the main thread
/// and waits until it is done.
enum MediaShrinker {
    /// What there is to know before anything is written. Nil for a file that does not play.
    static func facts(_ url: URL) -> (asset: AVURLAsset, facts: MediaFacts)? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        return wait {
            guard let (duration, playable, protected) = try? await asset.load(.duration, .isPlayable, .hasProtectedContent), playable, !protected,
                  let videos = try? await asset.loadTracks(withMediaType: .video), let sounds = try? await asset.loadTracks(withMediaType: .audio) else { return nil }
            var facts = MediaFacts(bytes: Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), duration: duration.seconds)
            guard facts.duration.isFinite, facts.duration > 0, !videos.isEmpty || !sounds.isEmpty else { return nil }
            if let video = videos.first, let (size, turn, frames, beat, rate) = try? await video.load(.naturalSize, .preferredTransform, .nominalFrameRate, .minFrameDuration, .estimatedDataRate) {
                let upright = CGRect(origin: .zero, size: size).applying(turn)
                facts.width = Int(abs(upright.width).rounded())
                facts.height = Int(abs(upright.height).rounded())
                // `frames` is what there is each second on the whole, which says little of a recorded screen.
                let quickest = beat.isNumeric && beat.seconds > 0 ? 1 / beat.seconds : 0
                facts.frameRate = quickest > Double(frames) * 1.1 ? min(60, quickest) : Double(frames)
                facts.videoRate = Double(rate)
            }
            for sound in sounds {
                guard let (rate, formats) = try? await sound.load(.estimatedDataRate, .formatDescriptions) else { continue }
                facts.audioRate += Double(rate)
                facts.channels = max(facts.channels, Int(formats.first?.audioStreamBasicDescription?.mChannelsPerFrame ?? 2))
            }
            return (asset, facts)
        }
    }

    /// Writes `asset` to `file` as `plan` says: H.264 and AAC in an MP4 with a picture, and AAC in an M4A without. Whatever is in the
    /// file besides, such as where it was filmed, stays behind.
    static func write(_ asset: AVURLAsset, _ plan: MediaPlan, to file: URL, control: FileWorkControl, progress: @escaping (Double) -> Void) -> Bool {
        let hasPicture = plan.width > 0
        guard let videos = wait({ try? await asset.loadTracks(withMediaType: .video) }), let sounds = wait({ try? await asset.loadTracks(withMediaType: .audio) }),
              let duration = wait({ try? await asset.load(.duration) }),
              let reader = try? AVAssetReader(asset: asset), let writer = try? AVAssetWriter(outputURL: file, fileType: hasPicture ? .mp4 : .m4a) else { return false }
        writer.shouldOptimizeForNetworkUse = true

        var lines: [(input: AVAssetWriterInput, output: AVAssetReaderOutput, isPicture: Bool)] = []
        if hasPicture, let video = videos.first {
            guard let composition = composition(of: video, plan, duration) else { return false }
            let output = AVAssetReaderVideoCompositionOutput(videoTracks: [video], videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
            output.videoComposition = composition
            output.alwaysCopiesSampleData = false
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: plan.width, AVVideoHeightKey: plan.height,
                AVVideoColorPropertiesKey: colours,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: Int(plan.videoRate), AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoExpectedSourceFrameRateKey: Int(plan.frameRate.rounded(.up)), AVVideoMaxKeyFrameIntervalDurationKey: 4,
                ] as [String: Any],
            ])
            lines.append((input, output, true))
        }
        if plan.audioRate > 0, !sounds.isEmpty {
            // Several tracks, such as those of two microphones, are mixed as a player would mix them.
            let output = AVAssetReaderAudioMixOutput(audioTracks: sounds, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: plan.channels, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ])
            output.alwaysCopiesSampleData = false
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: plan.channels, AVEncoderBitRateKey: Int(plan.audioRate),
            ])
            lines.append((input, output, false))
        }
        guard !lines.isEmpty else { return false }
        for line in lines {
            line.input.expectsMediaDataInRealTime = false
            guard reader.canAdd(line.output), writer.canAdd(line.input) else { return false }
            reader.add(line.output)
            writer.add(line.input)
        }
        guard writer.startWriting(), reader.startReading() else { return false }
        writer.startSession(atSourceTime: .zero)

        let isRead = control.step(cancel: { reader.cancelReading() }) { () -> Bool in
            let group = DispatchGroup()
            for (index, line) in lines.enumerated() {
                group.enter()
                let queue = DispatchQueue(label: "dev.lilt.media.\(index)", qos: .userInitiated)
                var isOver = false
                line.input.requestMediaDataWhenReady(on: queue) {
                    guard !isOver else { return }
                    while line.input.isReadyForMoreMediaData {
                        guard !control.isStopped, reader.status == .reading, let sample = line.output.copyNextSampleBuffer(), line.input.append(sample) else {
                            isOver = true
                            line.input.markAsFinished()
                            group.leave()
                            return
                        }
                        if line.isPicture || !hasPicture {
                            progress(min(1, CMSampleBufferGetPresentationTimeStamp(sample).seconds / duration.seconds))
                        }
                    }
                }
            }
            group.wait()
            return reader.status == .completed
        }
        guard isRead, !control.isStopped, writer.status == .writing else {
            reader.cancelReading()
            writer.cancelWriting()
            return false
        }
        let isWritten = DispatchSemaphore(value: 0)
        writer.finishWriting { isWritten.signal() }
        isWritten.wait()
        return writer.status == .completed
    }

    /// The colours every display and every app takes. A phone films in more of them, which it says in a way that many players miss.
    private static let colours: [String: Any] = [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
    ]

    /// Turns the picture upright, makes it smaller and brings its frames to an even beat.
    private static func composition(of video: AVAssetTrack, _ plan: MediaPlan, _ duration: CMTime) -> AVVideoComposition? {
        guard let (size, turn) = wait({ try? await video.load(.naturalSize, .preferredTransform) }) else { return nil }
        let upright = CGRect(origin: .zero, size: size).applying(turn)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
        layer.setTransform(turn.concatenating(CGAffineTransform(translationX: -upright.minX, y: -upright.minY))
            .concatenating(CGAffineTransform(scaleX: CGFloat(plan.width) / abs(upright.width), y: CGFloat(plan.height) / abs(upright.height))), at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        instruction.layerInstructions = [layer]
        let composition = AVMutableVideoComposition()
        composition.instructions = [instruction]
        composition.renderSize = CGSize(width: plan.width, height: plan.height)
        composition.frameDuration = CMTime(value: 1000, timescale: CMTimeScale((plan.frameRate * 1000).rounded()))
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        return composition
    }

    // MARK: - GIF

    /// Writes the frames of `plan` as one GIF that starts over by itself.
    static func writeGIF(_ asset: AVURLAsset, _ plan: GIFPlan, to file: URL, control: FileWorkControl, progress: @escaping (Double) -> Void) -> Bool {
        guard let video = wait({ try? await asset.loadTracks(withMediaType: .video).first }), let duration = wait({ try? await asset.load(.duration) }),
              let composition = composition(of: video, MediaPlan(width: plan.width, height: plan.height, frameRate: 1 / plan.step), duration),
              let reader = try? AVAssetReader(asset: asset),
              let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.gif.identifier as CFString, plan.frames, nil) else { return false }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        // Read from beginning to end, which is many times quicker than asking for one frame after the other.
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: [video], videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.videoComposition = composition
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return false }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: plan.duration, preferredTimescale: 600))
        guard reader.startReading() else { return false }

        let shown = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: plan.step]] as CFDictionary
        var last: CGImage?
        for frame in 0..<plan.frames {
            guard !control.isStopped else { return false }
            let isRead = autoreleasepool { () -> Bool in
                guard let buffer = output.copyNextSampleBuffer().flatMap(CMSampleBufferGetImageBuffer) else { return false }
                var picture: CGImage?
                VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &picture)
                last = picture ?? last
                return true
            }
            // A video can end a moment before it says so. The file was promised this many frames.
            guard let last, isRead || reader.status == .completed else { return false }
            CGImageDestinationAddImage(destination, last, shown)
            progress(0.7 * Double(frame + 1) / Double(plan.frames))
        }
        reader.cancelReading()
        return !control.isStopped && CGImageDestinationFinalize(destination)
    }

    /// A frame near the beginning, to stand for the video.
    static func poster(_ url: URL, side: Int) -> CGImage? {
        guard let (asset, facts) = facts(url), facts.hasPicture else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: side, height: side)
        // Not one from before that, as the first frame of many a video is black.
        generator.requestedTimeToleranceBefore = .zero
        return try? generator.copyCGImage(at: CMTime(seconds: min(1, facts.duration / 4), preferredTimescale: 600), actualTime: nil)
    }

    /// AVFoundation answers only a caller that waits in Swift's way. This thread has nothing else to do.
    private static func wait<T>(_ body: @escaping () async -> T) -> T {
        let answer = Answer<T>(), isDone = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            answer.value = await body()
            isDone.signal()
        }
        isDone.wait()
        return answer.value!
    }

    /// Written before the signal, and read only after it.
    private final class Answer<T>: @unchecked Sendable { var value: T? }
}
