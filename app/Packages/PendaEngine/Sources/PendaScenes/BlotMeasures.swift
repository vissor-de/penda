import Foundation
import simd
import PendaEngine

/// Measures of blotting paper (steps 3.51 to 3.53), on the `blot` scene (watercolour paper): the
/// surface's fields on the dye grid, and the picture at canvas resolution under the default light.
/// Places are in the blob's ellipse units: ρ = |p / half size| (1 on the nominal ellipse).
public enum BlotMeasures {
    public struct Result {
        /// Within the blob's inner 60% (ρ ≤ 0.6), against the same wash outside it (ρ 1.6 to 2.4):
        /// the pigment (in the water and settled) lifted at 6 s, and the water at release.
        public var pigmentLift: Double = 0
        public var waterLift: Double = 0
        /// Target A (3.53): the pigment kept inside, 1 − the lift.
        public var tint: Double { 1 - pigmentLift }
        /// The staining wash's pigment lift against the non-staining one's.
        public var stainingLift: Double = 0
        public var stainingRatio: Double { stainingLift / max(pigmentLift, 1e-9) }
        /// The dry wash: its pigment within the inner 60% at 6 s against before the press.
        public var dryChange: Double = 1
        // The look (the non-staining blot, picture at 6 s)
        /// The lift's edge, 10–90% of the way from the lift to the wash: median over 72 radial
        /// profiles (px).
        public var edgeTransition: Double = 0
        public var edgeProfiles = 0
        /// No beads: the 95th percentile of the optical density (against the bare paper) from 10 px
        /// inside the outline to 20 px outside it, over the untouched wash's 95th percentile.
        public var beads: Double = 0
        /// The outline's radius (where the picture first falls below half way from the lift to the
        /// wash, every 0.5°): its SD over its mean, raw and over the nominal ellipse's radius.
        public var radiusSD: Double = 0
        public var radiusSDOffEllipse: Double = 0
        /// Luminance SD inside the lift (ρ ≤ 0.6), and of the untouched wash (the same shape 150 px
        /// above).
        public var liftSD: Double = 0
        public var washSD: Double = 0
        public var textureRatio: Double { liftSD / max(washSD, 1e-9) }
        /// The longest run of the outline that stays within 2 px of a straight line (px).
        public var longestStraight: Double = 0
    }

    /// The blob's ellipse units of `p` (canvas px from its middle).
    static func rho(_ p: SIMD2<Float>) -> Float { simd_length(p / (0.5 * BlotModel.size)) }
    /// Sums over the dye grid's cells whose middle (canvas px, from `centre`) passes `keep`.
    static func cellMean(_ fields: OffscreenSession.SurfaceFields, centre: SIMD2<Float>, reach: Float,
                         keep: (SIMD2<Float>) -> Bool, value: (Int) -> Double) -> Double {
        let scale = Float(OffscreenSession.canvas.width) / Float(fields.width)
        let x0 = max(Int((centre.x - reach) / scale), 0), x1 = min(Int((centre.x + reach) / scale) + 1, fields.width)
        let y0 = max(Int((centre.y - reach) / scale), 0), y1 = min(Int((centre.y + reach) / scale) + 1, fields.height)
        var sum = 0.0, count = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let p = (SIMD2(Float(x), Float(y)) + 0.5) * scale - centre
                guard keep(p) else { continue }
                sum += value(y * fields.width + x)
                count += 1
            }
        }
        return sum / Double(max(count, 1))
    }

    /// The blob's inner 60%.
    static func inner(_ p: SIMD2<Float>) -> Bool { rho(p) <= 0.6 }
    /// The same wash outside the blob.
    static func band(_ p: SIMD2<Float>) -> Bool { rho(p) >= 1.6 && rho(p) <= 2.4 }

    public static func blot(on session: OffscreenSession) throws -> Result {
        var result = Result()
        let scene = Scenes.blot
        let centres = Scenes.blotWashes
        func pigment(_ fields: OffscreenSession.SurfaceFields, slot: Int) -> (Int) -> Double {
            { Double(fields.pigment[$0 * 4 + slot] + fields.deposit[$0 * 4 + slot]) }
        }
        var dryBefore = 0.0
        let release = Scenes.blotStart + Scenes.blotHold
        try SceneMeasures.play(scene, on: session, times: [Scenes.blotStart - 0.02, release - 0.01, 6]) { time, session in
            guard let fields = try session.surfaceFields() else { return }
            if time < Scenes.blotStart {
                dryBefore = cellMean(fields, centre: centres[2], reach: 220, keep: inner, value: pigment(fields, slot: 0))
            } else if time < 3 {
                let water: (Int) -> Double = { Double(fields.water[$0]) }
                let inside = cellMean(fields, centre: centres[0], reach: 220, keep: inner, value: water)
                let outside = cellMean(fields, centre: centres[0], reach: 220, keep: band, value: water)
                result.waterLift = 1 - inside / max(outside, 1e-9)
            } else {
                func lift(_ index: Int, slot: Int) -> Double {
                    let inside = cellMean(fields, centre: centres[index], reach: 220, keep: inner, value: pigment(fields, slot: slot))
                    let outside = cellMean(fields, centre: centres[index], reach: 220, keep: band, value: pigment(fields, slot: slot))
                    return 1 - inside / max(outside, 1e-9)
                }
                result.pigmentLift = lift(0, slot: 0)
                result.stainingLift = lift(1, slot: 1)
                let dryAfter = cellMean(fields, centre: centres[2], reach: 220, keep: inner, value: pigment(fields, slot: 0))
                result.dryChange = dryAfter / max(dryBefore, 1e-9)
                try look(session, centre: centres[0], into: &result)
            }
        }
        return result
    }

    /// The look of the non-staining blot, on the picture at canvas resolution.
    static func look(_ session: OffscreenSession, centre: SIMD2<Float>, into result: inout Result) throws {
        let canvas = OffscreenSession.canvas
        let picture = try session.render(width: canvas.width, height: canvas.height)
        let cx = Int(centre.x), cy = Int(centre.y)
        func at(_ x: Int, _ y: Int) -> Double { PenMeasures.luminance(PenMeasures.pixel(picture, cx + x, cy + y)) }
        let reach = 220
        let side = 2 * reach + 1
        var smoothed = [Double](repeating: 0, count: side * side)
        do {
            var raw = [Double](repeating: 0, count: side * side)
            for j in 0..<side { for i in 0..<side { raw[j * side + i] = at(i - reach, j - reach) } }
            for j in 2..<(side - 2) {
                for i in 2..<(side - 2) {
                    var sum = 0.0
                    for b in -2...2 { for a in -2...2 { sum += raw[(j + b) * side + i + a] } }
                    smoothed[j * side + i] = sum / 25
                }
            }
        }
        // Smoothed (5 × 5): the outline, the edge and the beads.
        func smooth(_ p: SIMD2<Double>) -> Double {
            let x = min(max(Int(p.x.rounded()) + reach, 2), side - 3), y = min(max(Int(p.y.rounded()) + reach, 2), side - 3)
            return smoothed[y * side + x]
        }
        func median(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.sorted()[values.count / 2] }
        func sd(_ values: [Double]) -> Double {
            let mean = values.reduce(0, +) / Double(max(values.count, 1))
            return (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(max(values.count, 1))).squareRoot()
        }
        let half = 0.5 * SIMD2<Double>(Double(BlotModel.size.x), Double(BlotModel.size.y))
        func rho(_ x: Int, _ y: Int) -> Double { simd_length(SIMD2(Double(x), Double(y)) / half) }
        var lifted: [Double] = [], wash: [Double] = [], outsideValues: [Double] = []
        for y in -reach...reach {
            for x in -reach...reach {
                let r = rho(x, y)
                if r <= 0.6 {
                    lifted.append(at(x, y))
                    wash.append(at(x, y - 150))
                } else if r >= 1.6 && r <= 2.4 && abs(y) < reach - 3 && abs(x) < reach - 3 {
                    outsideValues.append(smooth(SIMD2(Double(x), Double(y))))
                }
            }
        }
        let insideLevel = median(lifted), outsideLevel = median(outsideValues)
        result.liftSD = sd(lifted)
        result.washSD = sd(wash)
        // Edge: 72 radial profiles; from the middle outward, the first fall below 90% and then 10%
        // of the way from the wash to the lift.
        var transitions: [Double] = []
        for k in 0..<72 {
            let angle = Double(k) * 2 * Double.pi / 72
            let direction = SIMD2(cos(angle), sin(angle))
            var r90: Double?, r10: Double?
            var r = 0.0
            while r < 200 {
                let n = (smooth(direction * r) - outsideLevel) / (insideLevel - outsideLevel)
                if r90 == nil, n < 0.9 { r90 = r }
                if r90 != nil, n < 0.1 { r10 = r; break }
                r += 0.5
            }
            if let a = r90, let b = r10 { transitions.append(b - a) }
        }
        result.edgeTransition = median(transitions)
        result.edgeProfiles = transitions.count
        // Outline: every 0.5°, from the middle outward, where the picture first falls below half way
        // from the lift to the wash and stays there for 6 px.
        let level = 0.5 * (insideLevel + outsideLevel)
        var outline: [SIMD2<Double>] = []
        var radii: [Double] = [], offEllipse: [Double] = []
        for k in 0..<720 {
            let angle = Double(k) * Double.pi / 360
            let direction = SIMD2(cos(angle), sin(angle))
            func light(_ r: Double) -> Bool { smooth(direction * r) >= level }
            var r = 5.0
            while r < 200 {
                if !light(r), stride(from: r, through: r + 6, by: 0.5).allSatisfy({ !light($0) }) {
                    outline.append(direction * r)
                    radii.append(r)
                    // The nominal ellipse's radius along this direction.
                    let ellipse = 1 / simd_length(direction / half)
                    offEllipse.append(r / ellipse)
                    break
                }
                r += 0.25
            }
        }
        func relativeSD(_ values: [Double]) -> Double { sd(values) / max(values.reduce(0, +) / Double(max(values.count, 1)), 1e-9) }
        result.radiusSD = relativeSD(radii)
        result.radiusSDOffEllipse = relativeSD(offEllipse)
        // Beads: the density from 10 px inside the outline to 20 px outside it.
        var paperValues: [Double] = []
        for y in -10...10 { for x in -10...10 { paperValues.append(PenMeasures.luminance(PenMeasures.pixel(picture, cx + x, cy - 450 + y))) } }
        let paperLevel = median(paperValues)
        func density(_ value: Double) -> Double { -log(max(value, 1e-6) / paperLevel) }
        let washDensity = density(outsideLevel)
        var boundary: [Double] = []
        for p in outline {
            let direction = p / max(simd_length(p), 1e-9)
            for d in stride(from: -10.0, through: 20.0, by: 1.0) { boundary.append(density(smooth(p + direction * d))) }
        }
        let sorted = boundary.sorted()
        // Against the untouched wash's own 95th percentile (a granulating wash's grain puts that
        // well above its median).
        let washSorted = outsideValues.map(density).sorted()
        let washP95 = washSorted.isEmpty ? washDensity : washSorted[Int(0.95 * Double(washSorted.count - 1))]
        result.beads = sorted.isEmpty ? 0 : sorted[Int(0.95 * Double(sorted.count - 1))] / max(washP95, 1e-9)
        // The longest run of consecutive outline points within 2 px of their least-squares line.
        func straight(_ points: ArraySlice<SIMD2<Double>>) -> Bool {
            let n = Double(points.count)
            let mean = points.reduce(SIMD2<Double>.zero, +) / n
            var sxx = 0.0, syy = 0.0, sxy = 0.0
            for p in points { let d = p - mean; sxx += d.x * d.x; syy += d.y * d.y; sxy += d.x * d.y }
            let angle = 0.5 * atan2(2 * sxy, sxx - syy)
            let normal = SIMD2(-sin(angle), cos(angle))
            return points.allSatisfy { abs(simd_dot($0 - mean, normal)) <= 2 }
        }
        var longest = 0.0
        let count = outline.count
        if count > 2 {
            let ring = outline + outline
            for start in 0..<count {
                var end = start + 2
                while end < start + count, straight(ring[start...end]) { end += 1 }
                let run = ring[start..<end]
                var length = 0.0
                for i in run.indices.dropFirst() { length += simd_distance(ring[i], ring[i - 1]) }
                longest = max(longest, length)
            }
        }
        result.longestStraight = longest
    }
}
