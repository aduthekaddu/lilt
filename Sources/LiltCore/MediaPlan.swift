import Foundation

/// What is known of a video or a sound before it is written again.
public struct MediaFacts: Equatable, Sendable {
    public var bytes: Int64
    public var duration: TimeInterval
    /// As it is looked at, upright. Zero for a sound.
    public var width: Int
    public var height: Int
    /// Where it is at its quickest. A recorded screen has frames only while something moves.
    public var frameRate: Double
    /// Bits per second.
    public var videoRate: Double
    public var audioRate: Double
    public var channels: Int

    public init(bytes: Int64, duration: TimeInterval, width: Int = 0, height: Int = 0, frameRate: Double = 0, videoRate: Double = 0,
                audioRate: Double = 0, channels: Int = 0) {
        self.bytes = bytes
        self.duration = duration
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.videoRate = videoRate
        self.audioRate = audioRate
        self.channels = channels
    }

    public var hasPicture: Bool { width > 0 && height > 0 }
    public var hasSound: Bool { channels > 0 }
}

/// How a video or a sound is written again: small enough to send, and as good as that allows.
public struct MediaPlan: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var frameRate: Double
    /// Bits per second.
    public var videoRate: Double
    public var audioRate: Double
    public var channels: Int

    public init(width: Int, height: Int, frameRate: Double, videoRate: Double = 0, audioRate: Double = 0, channels: Int = 0) {
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.videoRate = videoRate
        self.audioRate = audioRate
        self.channels = channels
    }

    /// What H.264 needs for a picture without blocks: bits for each pixel of each frame.
    private static let goodPicture = 0.075
    /// Below this a film is a smear, and a smaller picture looks better.
    private static let leastPicture = 0.045
    /// The same for a screen on which hardly anything moves.
    private static let leastStill = 0.008
    /// How much of its rate is left to a video that was written well before.
    private static let mostRate = 0.55
    /// Smaller than this is only for one that has to fit.
    private static let leastSide = 848
    private static let sides = [1920, 1600, 1280, 960, 848, 640, 480, 320]
    private static let mostFrames = 30.0
    /// What the file itself takes, besides picture and sound: a share, and its tables.
    private static let wrapping = 0.03
    /// Less than this is not worth a second file.
    private static let leastSaving = 0.12

    /// Good to look at and no larger than it has to be. Nil for one that is that small already.
    public static func smaller(_ facts: MediaFacts) -> MediaPlan? {
        guard facts.duration > 0 else { return nil }
        guard facts.hasPicture else {
            guard facts.hasSound, facts.audioRate > 0 else { return nil }
            let rate = facts.channels > 1 ? 128_000.0 : 64_000
            guard rate <= facts.audioRate * (1 - leastSaving) else { return nil }
            return MediaPlan(width: 0, height: 0, frameRate: 0, videoRate: 0, audioRate: rate, channels: min(2, facts.channels))
        }
        let frames = min(mostFrames, max(1, facts.frameRate)), sound = facts.hasSound ? soundRate(facts.audioRate) : 0
        for side in sides where side >= leastSide {
            let size = size(of: facts, side: side)
            let rate = min(Double(size.width * size.height) * frames * goodPicture, facts.videoRate > 0 ? facts.videoRate * mostRate : .infinity)
            guard rate >= least(facts, size, frames) else { continue }
            guard (rate + sound) * facts.duration / 8 <= Double(facts.bytes) * (1 - leastSaving) else { return nil }
            return MediaPlan(width: size.width, height: size.height, frameRate: frames, videoRate: rate, audioRate: sound, channels: min(2, facts.channels))
        }
        return nil
    }

    /// One of the rates that AAC knows: no more than the sound had, and enough for music.
    private static func soundRate(_ rate: Double) -> Double { [128_000, 112_000, 96_000, 80_000].first { $0 <= rate } ?? 64_000 }

    /// The bits each second below which a picture of this size falls apart. Where the video itself gets by with few, as
    /// a recorded screen does, so does its copy, though a smaller picture needs a little more for each of its pixels.
    private static func least(_ facts: MediaFacts, _ size: (width: Int, height: Int), _ frames: Double) -> Double {
        let pixels = Double(size.width * size.height) * frames, own = Double(facts.width) * Double(facts.height) * max(1, facts.frameRate)
        guard facts.videoRate > 0 else { return pixels * leastPicture }
        return pixels * min(leastPicture, max(leastStill, facts.videoRate / own * pow(min(1, pixels / own), -0.2)))
    }

    /// The best that fits in `bytes`. Nil when so long a video would be nothing to look at.
    public static func fitting(_ facts: MediaFacts, in bytes: Int64) -> MediaPlan? {
        guard facts.duration > 0, facts.hasPicture else { return nil }
        let bits = Double(bytes) * 8 * (1 - wrapping) / facts.duration
        let sound = !facts.hasSound ? 0 : bits > 900_000 ? 128_000 : bits > 300_000 ? 64_000 : 40_000.0
        let rest = bits - sound
        for side in sides {
            for frames in [mostFrames, 24, 15] where frames == mostFrames || side <= 640 {
                let size = size(of: facts, side: side), frames = min(frames, max(1, facts.frameRate))
                guard rest >= least(facts, size, frames) else { continue }
                // Room that is left over makes nothing better.
                let rate = min(rest, Double(size.width * size.height) * frames * goodPicture * 1.6)
                return MediaPlan(width: size.width, height: size.height, frameRate: frames, videoRate: rate, audioRate: sound, channels: min(sound < 64_000 ? 1 : 2, facts.channels))
            }
        }
        return nil
    }

    /// What a video of so many seconds comes to.
    public func bytes(for duration: TimeInterval) -> Double { (videoRate + audioRate) * duration / 8 / (1 - Self.wrapping) }

    /// The least that this video can be brought to with its longer side at `side`.
    static func leastBytes(_ facts: MediaFacts, side: Int) -> Double {
        facts.duration / longest(facts, in: 1_000_000, side: side) * 1_000_000
    }

    /// The longest video of this shape that fits in `bytes`, in seconds.
    public static func longest(_ facts: MediaFacts, in bytes: Int64, side: Int? = nil) -> TimeInterval {
        let size = size(of: facts, side: side ?? sides.last ?? 0), frames = min(15, max(1, facts.frameRate))
        let bits = least(facts, size, frames) + (facts.hasSound ? 40_000 : 0)
        return Double(bytes) * 8 * (1 - wrapping) / bits
    }

    /// The same once more after `duration` seconds of it came out as `bytes` where only `limit` fit.
    public func tighter(_ bytes: Int64, for limit: Int64, duration: TimeInterval) -> MediaPlan {
        var plan = self
        let share = Double(limit) / Double(max(1, bytes)), asked = self.bytes(for: duration) / Double(max(1, bytes))
        guard min(share, asked) < 0.9 else {
            plan.videoRate = max(20_000, (videoRate + audioRate) * share * 0.95 - audioRate)
            return plan
        }
        // So far off what fits, or what it was asked for, the encoder has done what it can for a picture where everything moves.
        // Only a smaller one takes less.
        plan.width = Self.even(Double(width) * (share * 0.8).squareRoot())
        plan.height = Self.even(Double(height) * (share * 0.8).squareRoot())
        plan.videoRate = max(20_000, (videoRate + audioRate) * 0.9 - audioRate)
        return plan
    }

    /// No side longer than `side`, and even numbers, as the encoder wants them.
    static func size(of facts: MediaFacts, side: Int) -> (width: Int, height: Int) {
        let scale = min(1, Double(side) / Double(max(facts.width, facts.height)))
        return (even(Double(facts.width) * scale), even(Double(facts.height) * scale))
    }

    private static func even(_ length: Double) -> Int { max(2, Int((length / 2).rounded()) * 2) }
}

/// The frames of a GIF: small, short and no faster than it plays everywhere.
public struct GIFPlan: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var frames: Int
    /// Seconds each frame is shown. GIF counts in hundredths.
    public var step: TimeInterval
    /// Less than the video when only its beginning is taken.
    public var duration: TimeInterval

    public static let longest: TimeInterval = 15

    public init?(_ facts: MediaFacts) {
        guard facts.hasPicture, facts.duration > 0 else { return nil }
        duration = min(Self.longest, facts.duration)
        // A long one gets fewer frames and fewer pixels, as every frame is written out whole.
        step = duration <= 6 ? 0.06 : duration <= 10 ? 0.08 : 0.10
        if facts.frameRate > 0 { step = max(step, (100 / max(1, facts.frameRate)).rounded(.up) / 100) }
        (width, height) = MediaPlan.size(of: facts, side: duration <= 6 ? 640 : duration <= 10 ? 540 : 480)
        frames = max(1, Int((duration / step).rounded(.down)))
    }

    public func isWhole(_ facts: MediaFacts) -> Bool { duration >= facts.duration - 0.05 }
}
