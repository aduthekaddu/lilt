import CoreGraphics
import Foundation
import Testing
@testable import LiltCore

/// Samples at 120 Hz along `path`, which maps seconds since the start to a position.
private func drag(for duration: TimeInterval, start: TimeInterval = 1_000, _ path: (Double) -> (x: Double, y: Double)) -> [DragSample] {
    stride(from: 0.0, through: duration, by: 1.0 / 120).map { t in
        let p = path(t)
        return DragSample(time: start + t, x: p.x, y: p.y)
    }
}

/// A triangle wave between 0 and `amplitude`, one leg every `leg` seconds.
private func zigzag(_ t: Double, amplitude: Double, leg: Double) -> Double {
    let phase = (t / leg).truncatingRemainder(dividingBy: 2)
    return amplitude * (phase < 1 ? phase : 2 - phase)
}

/// How many samples reported a shake.
private func shakes(_ samples: [DragSample], _ sensitivity: ShakeSensitivity = .medium) -> Int {
    var detector = ShakeDetector(sensitivity: sensitivity)
    return samples.filter { detector.add($0) }.count
}

@Suite("Shake")
struct ShakeTests {
    @Test func quickSideToSideShakeIsDetected() {
        let samples = drag(for: 0.6) { t in (500 + zigzag(t, amplitude: 60, leg: 0.1), 400) }
        #expect(shakes(samples) == 1)
    }

    @Test func verticalShakeIsDetected() {
        let samples = drag(for: 0.6) { t in (500, 400 + zigzag(t, amplitude: 50, leg: 0.09)) }
        #expect(shakes(samples) == 1)
    }

    /// The drag starts in the middle of the shake: no leg goes far from where the button went down,
    /// but every leg is long enough.
    @Test(arguments: ShakeSensitivity.allCases)
    func aShakeAroundTheStartIsDetected(_ sensitivity: ShakeSensitivity) {
        let reach = sensitivity.legLength * 0.8
        let samples = drag(for: 0.8) { t in (500 - reach + zigzag(t + 0.04, amplitude: 2 * reach, leg: 0.08), 400) }
        #expect(abs(samples[0].x - 500) < 1)
        #expect(shakes(samples, sensitivity) == 1)
    }

    /// A shake whose legs are all too short stays one, wherever it starts.
    @Test(arguments: ShakeSensitivity.allCases)
    func shortLegsAroundTheStartAreNotAShake(_ sensitivity: ShakeSensitivity) {
        let reach = sensitivity.legLength * 0.45
        let samples = drag(for: 0.8) { t in (500 - reach + zigzag(t + 0.04, amplitude: 2 * reach, leg: 0.08), 400) }
        #expect(shakes(samples, sensitivity) == 0)
    }

    @Test func straightDragIsNotAShake() {
        let samples = drag(for: 1.2) { t in (100 + 600 * t, 200 + 250 * t) }
        #expect(shakes(samples, .high) == 0)
    }

    @Test func slowWiggleIsNotAShake() {
        let wiggle = drag(for: 3) { t in (500 + zigzag(t, amplitude: 80, leg: 0.3), 400) }
        #expect(shakes(wiggle) == 0)
        let slower = drag(for: 3) { t in (500 + zigzag(t, amplitude: 80, leg: 0.55), 400) }
        #expect(shakes(slower, .high) == 0)
    }

    @Test func tinyJitterIsNotAShake() {
        let samples = drag(for: 1) { t in (500 + zigzag(t, amplitude: 10, leg: 0.03), 400 + zigzag(t, amplitude: 8, leg: 0.04)) }
        #expect(shakes(samples, .high) == 0)
    }

    @Test func reversalsOnTheMinorAxisDoNotCount() {
        // A fast vertical sweep with a sideways wobble: the wobble alone would pass as a shake.
        let samples = drag(for: 0.6) { t in (500 + zigzag(t, amplitude: 30, leg: 0.1), 100 + 1_500 * t) }
        #expect(shakes(samples) == 0)
        let wobble = drag(for: 0.6) { t in (500 + zigzag(t, amplitude: 30, leg: 0.1), 400) }
        #expect(shakes(wobble) == 1)
    }

    @Test func reportsOncePerDrag() {
        let samples = drag(for: 3) { t in (500 + zigzag(t, amplitude: 70, leg: 0.08), 400) }
        var detector = ShakeDetector()
        let reported = samples.filter { detector.add($0) }.count
        #expect(reported == 1)
        #expect(detector.hasShaken)
        // A new drag gets a new detector and can shake again.
        #expect(shakes(samples) == 1)
    }

    @Test func samplesGoingBackInTimeAreIgnored() {
        var detector = ShakeDetector()
        let first = detector.add(DragSample(time: 10, x: 0, y: 0))
        let earlier = detector.add(DragSample(time: 9, x: 100, y: 0))
        #expect(!first && !earlier)
        let samples = drag(for: 0.6, start: 10) { t in (zigzag(t, amplitude: 60, leg: 0.1), 0) }
        let reported = samples.filter { detector.add($0) }.count
        #expect(reported == 1)
    }

    @Test func oldTurningPointsExpireAgainstTheCurrentTime() {
        // Three quick legs, a long pause, then one more leg: the reversals are 0.2 s apart,
        // but all of them are 4.7 s or more before the sample that would complete the shake.
        let points: [(Double, Double)] = [(0, 0), (0.1, 60), (0.2, 0), (0.3, 60), (5, 0)]
        var detector = ShakeDetector(sensitivity: .medium)
        let early = points.map { detector.add(DragSample(time: 1_000 + $0.0, x: $0.1, y: 400)) }
        #expect(!early.contains(true))
        #expect(!detector.hasShaken)
        // A real shake after the pause is still recognised.
        let later = drag(for: 0.6, start: 1_005.01) { t in (zigzag(t, amplitude: 60, leg: 0.1), 400) }
        let reported = later.filter { detector.add($0) }.count
        #expect(reported == 1)
    }

    @Test func sensitivityScalesLegLengthAndReversals() {
        #expect(ShakeSensitivity.low.legLength > ShakeSensitivity.medium.legLength)
        #expect(ShakeSensitivity.medium.legLength > ShakeSensitivity.high.legLength)
        #expect(ShakeSensitivity.low.reversals > ShakeSensitivity.medium.reversals)
        #expect(ShakeSensitivity.medium.reversals > ShakeSensitivity.high.reversals)
        #expect(ShakeSensitivity.medium.legLength == 24 && ShakeSensitivity.medium.reversals == 3)

        // 20 pt legs: only high sensitivity takes them.
        let small = drag(for: 0.6) { t in (500 + zigzag(t, amplitude: 20, leg: 0.08), 400) }
        #expect(shakes(small, .high) == 1)
        #expect(shakes(small, .medium) == 0)

        // Exactly three reversals of 30 pt legs: medium and high, not low.
        let threeReversals = drag(for: 0.4) { t in (500 + zigzag(t, amplitude: 30, leg: 0.1), 400) }
        #expect(shakes(threeReversals, .high) == 1)
        #expect(shakes(threeReversals, .medium) == 1)
        #expect(shakes(threeReversals, .low) == 0)
    }

    @Test func reversalsMustFallInsideTheWindow() {
        // Three reversals 0.3 s apart span 0.6 s: too slow at medium.
        let samples = drag(for: 1.25) { t in (500 + zigzag(t, amplitude: 60, leg: 0.3), 400) }
        #expect(shakes(samples) == 0)
        // At high, two reversals 0.3 s apart are enough.
        #expect(shakes(samples, .high) == 1)
    }
}

/// How many looks completed a hold. Each look is the time and whether the key was down.
private func holds(_ looks: [(time: TimeInterval, isDown: Bool)]) -> Int {
    var hold = KeyHold()
    return looks.filter { hold.look(isDown: $0.isDown, at: $0.time) }.count
}

/// A look every 50 ms, as the drag watcher's timer does, with the key down while `down` says so.
private func looks(for duration: TimeInterval, start: TimeInterval = 1_000, _ down: (Double) -> Bool) -> [(time: TimeInterval, isDown: Bool)] {
    stride(from: 0.0, through: duration, by: 0.05).map { t in (time: start + t, isDown: down(t)) }
}

@Suite("Key hold")
struct KeyHoldTests {
    @Test func aKeyHeldForAFifthOfASecondCounts() {
        var hold = KeyHold()
        #expect(!hold.look(isDown: true, at: 1_000))
        #expect(!hold.look(isDown: true, at: 1_000.15))
        #expect(hold.look(isDown: true, at: 1_000.2))
        #expect(hold.hasFired)
    }

    /// 0.3 - 0.1 is a little less than 0.2, and looks come on a timer.
    @Test func aHoldThatIsJustLongEnoughCounts() {
        var hold = KeyHold()
        #expect(!hold.look(isDown: true, at: 0.1))
        #expect(hold.look(isDown: true, at: 0.3))
    }

    @Test func aTapCountsForNothing() {
        #expect(holds(looks(for: 2) { (0.5..<0.65).contains($0) }) == 0)
        #expect(holds(looks(for: 2) { _ in false }) == 0)
    }

    @Test func lettingGoStartsTheHoldAgain() {
        var hold = KeyHold()
        #expect(!hold.look(isDown: true, at: 10))
        #expect(!hold.look(isDown: true, at: 10.15))
        #expect(!hold.look(isDown: false, at: 10.2))
        #expect(!hold.look(isDown: true, at: 10.25))
        #expect(!hold.look(isDown: true, at: 10.4))
        #expect(hold.look(isDown: true, at: 10.45))
    }

    @Test func reportsOncePerDrag() {
        #expect(holds(looks(for: 3) { _ in true }) == 1)
        #expect(holds(looks(for: 3) { $0.truncatingRemainder(dividingBy: 1) < 0.5 }) == 1)
    }

    /// The key went down before the drag turned out to carry files: the hold counts from the first look.
    @Test func aKeyDownAtTheFirstLookCountsFromThere() {
        var hold = KeyHold()
        #expect(!hold.look(isDown: true, at: 5))
        #expect(hold.look(isDown: true, at: 5.2))
    }

    @Test func looksFromBeforeTheLastOneAreIgnored() {
        var hold = KeyHold()
        #expect(!hold.look(isDown: true, at: 20))
        // Taken as it comes, it would break the hold.
        #expect(!hold.look(isDown: false, at: 19.9))
        #expect(!hold.look(isDown: false, at: .nan))
        #expect(!hold.look(isDown: true, at: 20.1))
        #expect(hold.look(isDown: true, at: 20.2))
    }

    @Test func everyKeyButNoneIsAKey() {
        #expect(TrayKey.allCases.filter { $0 != TrayKey.none } == [.option, .control, .shift, .command])
        #expect(TrayKey(rawValue: "none") == TrayKey.none)
    }
}

@Suite("Drag approach")
struct DragApproachTests {
    let zone = CGRect(x: 500, y: 700, width: 450, height: 154)

    @Test func distanceIsZeroInsideAndEuclideanOutside() {
        #expect(DragApproach.distance(from: CGPoint(x: 600, y: 800), to: zone) == 0)
        #expect(DragApproach.distance(from: CGPoint(x: 700, y: 600), to: zone) == 100)
        #expect(DragApproach.distance(from: CGPoint(x: 470, y: 660), to: zone) == 50)
    }

    @Test func turnsNearOnceWithinRange() {
        var approach = DragApproach()
        #expect(approach.update(pointer: CGPoint(x: 700, y: 300), zone: zone) == nil)
        #expect(!approach.isNear)
        #expect(approach.update(pointer: CGPoint(x: 700, y: 561), zone: zone) == .approached)
        #expect(approach.isNear)
        #expect(approach.update(pointer: CGPoint(x: 700, y: 650), zone: zone) == nil)
        #expect(approach.update(pointer: CGPoint(x: 700, y: 750), zone: zone) == nil)
    }

    @Test func leavesOnlyBeyondTheAwayDistance() {
        var approach = DragApproach()
        _ = approach.update(pointer: CGPoint(x: 700, y: 650), zone: zone)
        // Between 140 and 200 pt it stays near.
        #expect(approach.update(pointer: CGPoint(x: 700, y: 530), zone: zone) == nil)
        #expect(approach.update(pointer: CGPoint(x: 700, y: 501), zone: zone) == nil)
        #expect(approach.isNear)
        #expect(approach.update(pointer: CGPoint(x: 700, y: 499), zone: zone) == .left)
        #expect(!approach.isNear)
        // Coming back into the band does not turn it near again; only within 140 pt does.
        #expect(approach.update(pointer: CGPoint(x: 700, y: 530), zone: zone) == nil)
        #expect(approach.update(pointer: CGPoint(x: 700, y: 570), zone: zone) == .approached)
    }

    @Test func dropZoneFrameHangsFromTheTopCentredOnTheNotch() {
        let notch = NotchMetrics(width: 179, height: 32, hasNotch: true)
        let layout = IslandLayout(notch: notch)
        let frame = layout.dropZoneFrame(centerX: 756, top: 982)
        let geometry = layout.geometry(for: .expanded(page: .dropZone, activity: nil))
        #expect(frame.maxY == 982)
        #expect(frame.midX == 756)
        #expect(Double(frame.height) == geometry.height)
        #expect(Double(frame.width) == geometry.width + 2 * geometry.topRadius)
    }
}

@Suite("Floating placement")
struct FloatingPlacementTests {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
    let size = CGSize(width: 230, height: 210)

    @Test func centresOnThePointWhenThereIsRoom() {
        let frame = FloatingPlacement.frame(size: size, centeredOn: CGPoint(x: 700, y: 500), within: screen)
        #expect(frame == CGRect(x: 585, y: 395, width: 230, height: 210))
    }

    @Test func staysInsideTheVisibleFrame() {
        let corner = FloatingPlacement.frame(size: size, centeredOn: CGPoint(x: 3, y: 940), within: screen)
        #expect(corner == CGRect(x: 8, y: 944 - 8 - 210, width: 230, height: 210))
        let other = FloatingPlacement.frame(size: size, centeredOn: CGPoint(x: 1510, y: 2), within: screen)
        #expect(other == CGRect(x: 1512 - 8 - 230, y: 8, width: 230, height: 210))
    }

    /// With less room than the inset asks for, the panel still ends inside the bounds.
    @Test func aPanelThatJustFitsStaysInside() {
        for room in [0.0, 6, 15] {
            let bounds = CGRect(x: 20, y: 30, width: size.width + room, height: size.height + room)
            for point in [CGPoint(x: 0, y: 0), CGPoint(x: 900, y: 900)] {
                let frame = FloatingPlacement.frame(size: size, centeredOn: point, within: bounds)
                #expect(bounds.contains(frame), "\(room) pt of room: \(frame) in \(bounds)")
            }
        }
    }

    /// A display that is going away can report a visible frame with no room for the inset, or none at all.
    @Test func boundsWithoutRoomForTheInsetStillPlaceThePanel() {
        let sliver = FloatingPlacement.frame(size: size, centeredOn: CGPoint(x: 100, y: 5), within: CGRect(x: 0, y: 0, width: 1512, height: 10))
        #expect(sliver == CGRect(x: 8, y: 10 - 210, width: 230, height: 210))
        let nothing = FloatingPlacement.frame(size: size, centeredOn: .zero, within: CGRect(x: 40, y: 30, width: 0, height: 0))
        #expect(nothing == CGRect(x: 40, y: 30 - 210, width: 230, height: 210))
    }
}
