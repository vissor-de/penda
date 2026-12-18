import Foundation
@testable import PendaEngine
import Testing

/// Step QL1: auto quality's floor is Balanced (oil keeps its 1/120 s steps and full lighting) and
/// an explicit Efficient still holds. QL2: the live view draws at the tier's own scale. Pure
/// logic: no frames are rendered.
struct QualityFloorTests {
    /// Frames of `ms` at the tier's display rate from `start` for `seconds`; the end time.
    static func feed(_ auto: inout AutoQuality, ms: Double, from start: Double, seconds: Double) -> Double {
        var time = start
        while time < start + seconds {
            _ = auto.record(frameMs: ms, at: time, gestureActive: false)
            time += 1 / Double(auto.tier.displayRate)
        }
        return time
    }

    @Test func autoNeverGoesBelowBalanced() {
        var auto = AutoQuality()
        // Ten minutes of frames far over every budget.
        _ = Self.feed(&auto, ms: 40, from: 0, seconds: 600)
        #expect(auto.tier == .balanced)
        #expect(AutoQuality.autoFloor == .balanced && AutoQuality.stepDownMs(.balanced) == nil)
        // Balanced paints exactly as High: 120 steps a second, all lighting.
        #expect(auto.tier.stepsPerSecond == 120 && auto.tier.fullLighting && auto.tier.renderScale == 0.85)
    }

    @Test func explicitEfficientStillWorks() {
        var auto = AutoQuality(locked: .efficient)
        #expect(auto.tier == .efficient && !auto.isAuto)
        _ = Self.feed(&auto, ms: 1, from: 0, seconds: 60)
        #expect(auto.tier == .efficient)
        var later = AutoQuality()
        later.lock(.efficient)
        _ = Self.feed(&later, ms: 1, from: 0, seconds: 1)
        #expect(later.tier == .efficient)
        #expect(!QualityTier.efficient.fullLighting && QualityTier.efficient.stepsPerSecond == 60)
    }

    /// QL2: a 3840 × 2160 canvas at FT1's 98 % fit on a 2× display (about 7526 × 4234 device
    /// pixels, far more than the canvas grid) draws at each tier's own scale: no cap.
    @Test func liveScaleIsTheTiersOwn() {
        let canvas = GridSize(width: 3840, height: 2160)
        let drawn = SIMD2(3840.0 * 0.98 * 2, 2160.0 * 0.98 * 2)
        for tier in QualityTier.allCases {
            #expect(PendaRenderer.liveRenderScale(tier: tier, canvas: canvas, drawnPixels: drawn) == tier.renderScale, "\(tier)")
        }
        #expect(QualityTier.high.renderScale == 1 && QualityTier.balanced.renderScale == 0.85 && QualityTier.efficient.renderScale == 0.7)
    }
}
