import Foundation
import PendaStudio
import PendaUI

/// Synthetic hand-pose sequences (step 4.10), as Vision would report them from the camera: the
/// index tip in Vision's image coordinates (0...1, origin bottom left, unmirrored), a palm 0.08
/// of the frame wide, the thumb `pinch` palm widths from the index tip. Deterministic noise
/// stands in for Vision's jitter. No camera is ever opened.
enum HandFixtures {
    static let rate = 60.0
    static let palm = 0.08

    /// A small, repeatable noise source (a linear congruential generator), -1...1.
    struct Noise {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53) * 2 - 1
        }
    }

    /// One hand sampled at `rate` for `seconds`: `at(t)` gives its index tip and pinch.
    static func sequence(_ hand: Hand? = .right, seconds: Double, rate: Double = rate, start: Double = 100,
                         noise: Double = 0, seed: UInt64 = 1,
                         _ at: (Double) -> (index: SIMD2<Double>, pinch: Double)?) -> [HandFrame] {
        var random = Noise(state: seed)
        return (0..<Int((seconds * rate).rounded())).map { frame in
            let t = Double(frame) / rate
            guard let sample = at(t) else { return HandFrame(time: start + t, poses: []) }
            let jitter = SIMD2(random.next(), random.next()) * noise
            return HandFrame(time: start + t, poses: [HandPose.make(hand, index: sample.index + jitter, palm: palm, pinch: sample.pinch)])
        }
    }

    /// Still: a hand held open in the middle, with Vision's jitter (±0.0015 of the frame).
    static let still = sequence(seconds: 2, noise: 0.0015) { _ in (SIMD2(0.5, 0.5), 1) }

    /// Slow move: across the active box at 0.1 of the frame a second.
    static let slowMove = sequence(seconds: 2) { t in (SIMD2(0.3 + 0.1 * t, 0.5), 1) }

    /// Moderate move: 0.3 of the frame a second (about 550 pt a second on a 1280 pt canvas).
    static let moderateMove = sequence(seconds: 1.2) { t in (SIMD2(0.32 + 0.3 * t, 0.5), 1) }

    /// Fast move: 1 frame width a second.
    static let fastMove = sequence(seconds: 0.5) { t in (SIMD2(0.25 + 1.0 * t, 0.5), 1) }

    /// Pinch and release: open, closing to touching, held, opening.
    static let pinchAndRelease = sequence(seconds: 2) { t in
        let pinch: Double = switch t {
        case ..<0.5: 1
        case ..<0.8: 1 - (t - 0.5) / 0.3 * 0.95 // 1 → 0.05
        case ..<1.2: 0.05
        case ..<1.5: 0.05 + (t - 1.2) / 0.3 * 0.95
        default: 1
        }
        return (SIMD2(0.5, 0.5), pinch)
    }

    /// A jittery pinch on the threshold: after one firm entry (0.2), the ratio wanders 0.21–0.37,
    /// across the 0.25 entry again and again but never over 0.38; then opens.
    static let jitteryPinch: [HandFrame] = {
        var random = Noise(state: 7)
        return sequence(seconds: 3) { t in
            switch t {
            case ..<0.3: (SIMD2(0.5, 0.5), 1)
            case ..<0.4: (SIMD2(0.5, 0.5), 0.2)
            case ..<2.6: (SIMD2(0.5, 0.5), 0.29 + 0.08 * random.next())
            default: (SIMD2(0.5, 0.5), 1)
            }
        }
    }()

    /// Two hands: the left pinching on the left of the screen, the right hovering on the right.
    static let twoHands: [HandFrame] = (0..<60).map { frame in
        let t = Double(frame) / rate
        // Mirrored: the left hand is on the right of the camera's image.
        let left = HandPose.make(.left, index: SIMD2(0.7 - 0.05 * t, 0.5), palm: palm, pinch: 0.05)
        let right = HandPose.make(.right, index: SIMD2(0.3, 0.4 + 0.05 * t), palm: palm, pinch: 1)
        return HandFrame(time: 100 + t, poses: [left, right])
    }

    /// A hand pinching and moving right on the canvas (left in the camera's image), past the
    /// active box's edge at 0.5 s (0.53 s with the edge's margin), out of the frame at 0.6 s.
    static let leavesMidStroke = sequence(seconds: 1) { t in
        t < 0.6 ? (SIMD2(0.4 - 0.5 * t, 0.5), 0.05) : nil
    }

    /// A pinching hand Vision stops seeing at 0.5 s (still in the box), at `rate` frames a second.
    static func lostMidStroke(rate: Double) -> [HandFrame] {
        sequence(seconds: 1, rate: rate) { t in t < 0.5 ? (SIMD2(0.5 + 0.1 * t, 0.5), 0.05) : nil }
    }
}

/// Steps HM4 and HB1: steering a synthetic hand. The index tip maps onto the hand area: across
/// by the active area (mirrored), up by the vertical range (0.15 bottom to 0.63 top with no
/// home). These give the tip (Vision's image point) for a wanted window point.
enum TipHand {
    static let palm = 0.08

    /// The index tip that points at window point `point`.
    static func tip(_ point: CGPoint, chrome: HandChrome, settings: HandTrackingSettings = HandTrackingSettings(),
                    vertical: ClosedRange<Double>? = nil) -> SIMD2<Double> {
        let range = vertical ?? settings.vertical(home: nil)
        let area = settings.activeArea, low = (1 - area) / 2
        let x = Double((point.x - chrome.handArea.minX) / chrome.handArea.width)
        let y = Double((point.y - chrome.handArea.minY) / chrome.handArea.height)
        return SIMD2(1 - (low + area * x), range.upperBound - y * (range.upperBound - range.lowerBound))
    }

    /// A pose with its index tip at `tip`, the pinch `ratio` (the tip stays put as it closes).
    static func pose(_ tip: SIMD2<Double>, pinch ratio: Double = 1, hand: Hand = .right) -> HandPose {
        HandPose.make(hand, index: tip, palm: palm, pinch: ratio)
    }

    /// A pose pointing at window point `point`.
    static func pose(at point: CGPoint, chrome: HandChrome, pinch ratio: Double = 1, hand: Hand = .right) -> HandPose {
        pose(tip(point, chrome: chrome), pinch: ratio, hand: hand)
    }
}
