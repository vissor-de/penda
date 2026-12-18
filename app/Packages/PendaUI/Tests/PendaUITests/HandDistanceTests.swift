import CoreGraphics
import Foundation
@testable import PendaStudio
import PendaUI
import Testing
import simd

/// Step HD1: each hand's size, its home (learned when held still for 2 s) and its working
/// distance (0.70 to 1.35 of home size). Synthetic poses: `HandPose.make` has no middle knuckle,
/// so its size is 1.6 palm widths; a bigger palm is a hand nearer the camera.
@MainActor
@Suite("HandDistanceTests")
struct HandDistanceTests {
    typealias D = HandDistanceSettings
    static let still = SIMD2(0.5, 0.45)

    /// A pose whose knuckle is at `knuckle`, its palm `palm` wide.
    static func pose(_ knuckle: SIMD2<Double> = still, palm: Double = 0.08, pinch: Double = 1) -> HandPose {
        HandPose.make(.right, index: knuckle + SIMD2(0, 0.09), palm: palm, pinch: pinch)
    }

    /// Feeds the tracker `seconds` of one pose at 60 Hz from `t`; returns the next time.
    @discardableResult
    static func feed(_ tracker: inout HandDistanceTracker, _ pose: (Double) -> HandPose, from t: Double, seconds: Double,
                     inside: Bool = true) -> Double {
        var time = t
        while time < t + seconds - 1e-9 {
            tracker.update(.right, pose: pose(time), inside: inside, busy: false, at: time)
            time += 1.0 / 60
        }
        return time
    }

    @Test func sizeFallsBackToThePalm() {
        let pose = Self.pose(palm: 0.08)
        #expect(pose.middleKnuckle == nil)
        #expect(abs(pose.handSize - 1.6 * 0.08) < 1e-12)
        var measured = pose
        measured.middleKnuckle = measured.wrist + SIMD2(0, 0.2)
        #expect(abs(measured.handSize - 0.2) < 1e-12)
        #expect(D.palmToSize == 1.6 && D.sizeSmoothing == 0.5)
    }

    @Test func calibrationNeedsTwoSecondsStill() {
        // Moving: the knuckle sweeps 0.3 hand units a second, back and forth: never still for 2 s.
        var moving = HandDistanceTracker()
        let unit = 1.6 * 0.08
        let t = Self.feed(&moving, { t in Self.pose(Self.still + SIMD2(0.3 * unit * sin(t * 2), 0)) }, from: 0, seconds: 4)
        #expect(moving.state(of: .right, at: t)?.calibrated == false)
        #expect(moving.learned.isEmpty)
        // Still: 1.9 s is not enough, 2 s is; the ring fills on the way.
        var still = HandDistanceTracker()
        var time = Self.feed(&still, { _ in Self.pose() }, from: 0, seconds: 1.0)
        #expect(abs((still.state(of: .right, at: time - 1.0 / 60)?.progress ?? 0) - 0.49) < 0.02)
        time = Self.feed(&still, { _ in Self.pose() }, from: time, seconds: 0.9)
        #expect(still.learned.isEmpty)
        time = Self.feed(&still, { _ in Self.pose() }, from: time, seconds: 0.15)
        let home = still.learned[.right]
        #expect(home != nil && abs((home?.size ?? 0) - unit) < 1e-9)
        #expect(simd_length((home?.position ?? .zero) - Self.still) < 1e-9)
        #expect(still.pill(of: .right, at: time) == .ready)
        #expect(still.pill(of: .right, at: time + 1.01) == nil)
        #expect(still.takeEvents().map(\.description).first == "calibration start right")
        // Outside the active area, held still, it never calibrates.
        var outside = HandDistanceTracker()
        let end = Self.feed(&outside, { _ in Self.pose() }, from: 0, seconds: 3, inside: false)
        #expect(outside.learned.isEmpty && outside.pill(of: .right, at: end) == .calibrating(progress: 0))
    }

    @Test func savedHomeIsUsedUntilCalibrated() {
        // Saved home: a hand half this size, so r is 2 (too close) at once.
        var tracker = HandDistanceTracker(saved: [.right: HandHome(size: 0.064, position: Self.still)])
        var t = Self.feed(&tracker, { _ in Self.pose() }, from: 0, seconds: 0.5)
        #expect(tracker.state(of: .right, at: t)?.home?.size == 0.064)
        #expect(tracker.state(of: .right, at: t)?.range == .close)
        // Held still 2 s, home is learned from this hand: r 1, in range.
        t = Self.feed(&tracker, { _ in Self.pose() }, from: t, seconds: 2.1)
        #expect(tracker.state(of: .right, at: t)?.calibrated == true)
        #expect(abs((tracker.state(of: .right, at: t)?.ratio ?? 0) - 1) < 1e-6)
        #expect(tracker.state(of: .right, at: t)?.range == .good)
        // With none saved: the first 2 s seen give a provisional home (the median).
        var fresh = HandDistanceTracker()
        let u = Self.feed(&fresh, { _ in Self.pose() }, from: 0, seconds: 2.05, inside: false)
        #expect(abs((fresh.state(of: .right, at: u)?.home?.size ?? 0) - 0.128) < 1e-9)
    }

    @Test func rangeHasHysteresis() {
        var tracker = HandDistanceTracker(saved: [.right: HandHome(size: 0.128, position: Self.still)])
        var t = 0.0
        // Each size held 3 s (the 0.5 s filter settles), outside the active area (no calibration).
        for (r, expected) in [(1.30, HandRange.good), (1.36, .close), (1.30, .close), (1.27, .good), (0.72, .good),
                              (0.69, .far), (0.74, .far), (0.76, .good), (1.4, .close), (0.6, .far)] {
            t = Self.feed(&tracker, { _ in Self.pose(palm: 0.08 * r) }, from: t, seconds: 3, inside: false)
            #expect(tracker.state(of: .right, at: t)?.range == expected, "r \(r)")
        }
        #expect(D.tooClose == 1.35 && D.closeBack == 1.28 && D.tooFar == 0.70 && D.farBack == 0.75)
    }

    @Test func pillWaits300ms() {
        var tracker = HandDistanceTracker(saved: [.right: HandHome(size: 0.128, position: Self.still)])
        // Calibrated at 2 s, "Ready" for 1 s, then nothing.
        var t = Self.feed(&tracker, { _ in Self.pose() }, from: 0, seconds: 2.2)
        #expect(tracker.pill(of: .right, at: t) == .ready)
        t = Self.feed(&tracker, { _ in Self.pose() }, from: t, seconds: 1.0)
        #expect(tracker.pill(of: .right, at: t) == nil)
        // Much nearer: out of range within a few frames; the pill 300 ms after that.
        var outAt: Double?
        while outAt == nil {
            tracker.update(.right, pose: Self.pose(palm: 0.2), inside: true, busy: false, at: t)
            if tracker.isPaused(.right) { outAt = t }
            t += 1.0 / 60
        }
        #expect(tracker.pill(of: .right, at: outAt! + 0.29) == nil)
        #expect(tracker.pill(of: .right, at: outAt! + 0.30) == .tooClose)
        // Back: hidden at once.
        while tracker.isPaused(.right) {
            tracker.update(.right, pose: Self.pose(), inside: true, busy: false, at: t)
            t += 1.0 / 60
        }
        #expect(tracker.pill(of: .right, at: t) == nil)
        #expect(D.pillDelay == 0.3)
    }

    /// A pipeline with this home saved, fed one hand at 60 Hz.
    /// A 1280 × 720 window: the canvas fills it; a panel on the right holds the Size slider.
    static let slider = HandChrome.Target(id: "slider.Size", kind: .slider(.horizontal), frame: CGRect(x: 1040, y: 300, width: 200, height: 40))
    static let chrome = HandChrome(canvas: CGRect(x: 0, y: 0, width: 1280, height: 720),
                                   regions: [CGRect(x: 1000, y: 100, width: 280, height: 400)], targets: [slider])
    static let home = HandHome(size: 0.128, position: still)
    static let tipAbove = 0.03

    @MainActor
    struct Driver {
        var pipeline = HandPipeline()
        var t = 100.0
        var outputs: [HandOutput] = []
        var events: [HandPointerEvent] = []

        init(chrome: HandChrome? = HandDistanceTests.chrome) {
            pipeline.chrome = chrome
            pipeline.savedHomes = [.right: HandDistanceTests.home]
        }

        mutating func step(_ knuckle: SIMD2<Double>, palm: Double = 0.08, pinch: Double = 1, frames: Int = 1) {
            for _ in 0..<frames {
                // HB1: the tip 0.03 above the knuckle, as in the real sessions (HandPose.make's
                // 0.09 is 0.7 hu here, which points over the top of a range fitted round the home).
                let tip = knuckle + SIMD2(0, HandDistanceTests.tipAbove)
                let pose = HandPose(hand: .right, thumbTip: tip + SIMD2(pinch * palm, 0), indexTip: tip, indexKnuckle: knuckle,
                                    littleKnuckle: knuckle + SIMD2(palm, 0), wrist: knuckle + SIMD2(palm / 2, -0.1))
                outputs += pipeline.process(HandFrame(time: t, poses: [pose]))
                events += pipeline.takePointerEvents()
                t += 1.0 / 60
            }
        }
    }

    @Test func outOfRangeEndsAStrokeAndResumes() {
        var hand = Driver()
        hand.step(SIMD2(0.5, 0.4), frames: 30)
        hand.step(SIMD2(0.5, 0.4), pinch: 0.1, frames: 10)
        #expect(hand.outputs.last?.event == .touch)
        // Nearer the camera, still pinched: the stroke ends, nothing touches while out.
        hand.outputs = []
        hand.step(SIMD2(0.5, 0.4), palm: 0.2, pinch: 0.1, frames: 30)
        #expect(hand.outputs.contains { $0.event == .up })
        #expect(hand.outputs.suffix(10).allSatisfy { $0.event == .hover })
        #expect(hand.pipeline.distancePill(of: .right) == .tooClose)
        #expect(hand.pipeline.distancePill(of: .right)?.text == "Move your hand a little back")
        // Back in range: the pinch still closed does nothing until it opens; a new one paints.
        hand.outputs = []
        // (The size is smoothed over 0.5 s: r is back under 1.28 after about 0.85 s.)
        hand.step(SIMD2(0.5, 0.4), pinch: 0.1, frames: 90)
        #expect(!hand.pipeline.distanceState(of: .right)!.range.isOut)
        #expect(hand.outputs.allSatisfy { $0.event != .touch })
        #expect(hand.pipeline.distancePill(of: .right) != .tooClose)
        hand.step(SIMD2(0.5, 0.4), pinch: 1, frames: 10)
        hand.step(SIMD2(0.5, 0.4), pinch: 0.1, frames: 5)
        #expect(hand.outputs.last?.event == .touch)
    }

    @Test func outOfRangeReleasesAHold() {
        var hand = Driver()
        // The knuckle under the tip that points at the slider (the saved home's range).
        let tip = TipHand.tip(Self.slider.centre, chrome: Self.chrome, vertical: HandTrackingSettings().vertical(home: Self.home))
        let knuckle = tip - SIMD2(0, Self.tipAbove)
        hand.step(knuckle, frames: 30)
        hand.step(knuckle, pinch: 0.1, frames: 5)
        #expect(hand.pipeline.isPressing(.right))
        // Too far: the hold is let go as a normal release, the focus clears.
        hand.step(knuckle, palm: 0.04, pinch: 0.1, frames: 60)
        #expect(!hand.pipeline.isPressing(.right))
        #expect(hand.pipeline.lastOutcome(of: .right) == .release("slider.Size"))
        #expect(hand.events.contains { if case .dragEnded("slider.Size", _) = $0 { true } else { false } })
        #expect(hand.pipeline.focus(of: .right) == nil)
        #expect(hand.pipeline.distancePill(of: .right)?.text == "Bring your hand a little closer")
        #expect(hand.pipeline.learnedHomes.isEmpty || hand.pipeline.learnedHomes[.right]?.size == 0.128)
    }

    @Test func gaugeShowsEachHand() {
        let chip = HandsSpecs.chip(.running, left: .seen, right: .pinching, leftHanded: false,
                                   distances: [.left: .far, .right: .good], colours: [.left: 0x112233, .right: 0x445566])
        #expect(chip.leftDistance == .far && chip.rightDistance == .good)
        #expect(chip.leftColour == 0x112233 && chip.rightColour == 0x445566)
        let one = HandsSpecs.chip(.running, left: .notSeen, right: .seen, leftHanded: false, distances: [.left: .close, .right: .close])
        #expect(one.leftDistance == nil && one.rightDistance == .close)
        let off = HandsSpecs.chip(.off, left: nil, right: nil, leftHanded: false, distances: [.right: .good])
        #expect(off.rightDistance == nil)
        #expect(HandDistanceDot.allCases == [.close, .good, .far])
    }

    @Test func pillCopy() {
        let texts = [HandDistancePill.calibrating(progress: 0.5), .ready, .tooClose, .tooFar].map(\.text)
        #expect(texts == ["Hold your hand where it feels natural", "Ready", "Move your hand a little back",
                          "Bring your hand a little closer"])
        #expect(texts.allSatisfy { !$0.contains("\u{2014}") && !$0.contains("\u{2013}") && $0.first?.isUppercase == true })
        // One pill at a time: out of range first, the primary hand first.
        let spec = HandsSpecs.distancePill([.left: .tooFar, .right: .calibrating(progress: 0.25)], leftHanded: false)
        #expect(spec == HandDistancePillSpec(text: "Bring your hand a little closer", mirrored: true))
        let ring = HandsSpecs.distancePill([.right: .calibrating(progress: 0.25)], leftHanded: false)
        #expect(ring == HandDistancePillSpec(text: "Hold your hand where it feels natural", mirrored: false, progress: 0.25))
        #expect(HandsSpecs.distancePill([:], leftHanded: false) == nil)
    }
}

extension HandRange {
    var isOut: Bool { self != .good }
}
