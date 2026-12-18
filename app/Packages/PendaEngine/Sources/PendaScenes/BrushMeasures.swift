import Foundation
import simd
import PendaEngine

/// Measures of brush marks on paper (step 3.17), read along a stroke's path on the whole field:
/// pigment in the water plus pigment settled, of every slot.
public enum BrushMeasures {
    /// Pigment (in the water and settled) at a canvas point, bilinear.
    static func density(_ fields: OffscreenSession.SurfaceFields, at point: SIMD2<Float>, slot: Int? = nil) -> Float {
        let scale = Float(fields.width) / Float(OffscreenSession.canvas.width)
        let p = point * scale - 0.5
        let x0 = Int(p.x.rounded(.down)), y0 = Int(p.y.rounded(.down))
        let tx = p.x - Float(x0), ty = p.y - Float(y0)
        func at(_ x: Int, _ y: Int) -> Float {
            guard x >= 0, y >= 0, x < fields.width, y < fields.height else { return 0 }
            let index = (y * fields.width + x) * 4
            var sum: Float = 0
            for s in 0..<4 where slot == nil || slot == s { sum += fields.deposit[index + s] + fields.pigment[index + s] }
            // The pen's India ink (step 3.47; slot 4, its own channel): zero where the pen was not used.
            if slot == nil || slot == 4, !fields.pen.isEmpty {
                let pen = (y * fields.width + x) * 2
                sum += fields.pen[pen] + fields.pen[pen + 1]
            }
            return sum
        }
        let top = at(x0, y0) * (1 - tx) + at(x0 + 1, y0) * tx
        let bottom = at(x0, y0 + 1) * (1 - tx) + at(x0 + 1, y0 + 1) * tx
        return top * (1 - ty) + bottom * ty
    }

    public static func densityAt(_ fields: OffscreenSession.SurfaceFields, _ point: SIMD2<Float>) -> Float {
        density(fields, at: point)
    }

    /// One sample along a stroke: where it is, the pigment on the centre line, the pigment across
    /// the stroke per canvas px of its length, and the mark's width.
    public struct Sample {
        public var s: Double
        public var point: SIMD2<Float>
        public var centre: Float
        /// ∫ pigment across the stroke (canvas px × pigment).
        public var across: Float
        /// The mark's width: from the first to the last point across where the pigment is above a
        /// quarter of its peak across (a dried mark is darker at its rims), canvas px.
        public var width: Float
    }

    /// `count` samples along `path` (s 0...1 to canvas px), each read across the stroke out to
    /// `reach` canvas px either side.
    public static func profile(_ fields: OffscreenSession.SurfaceFields, path: (Double) -> SIMD2<Float>, count: Int = 400,
                               reach: Float, slot: Int? = nil) -> [Sample] {
        (0..<count).map { index in
            let s = (Double(index) + 0.5) / Double(count)
            let point = path(s)
            let ahead = path(min(s + 0.002, 1)), behind = path(max(s - 0.002, 0))
            var direction = ahead - behind
            direction = simd_length(direction) > 0 ? simd_normalize(direction) : SIMD2(1, 0)
            let normal = SIMD2(-direction.y, direction.x)
            let step: Float = 0.5
            var values: [Float] = []
            var offset = -reach
            while offset <= reach {
                values.append(density(fields, at: point + normal * offset, slot: slot))
                offset += step
            }
            let peak = values.max() ?? 0
            let across = values.reduce(0, +) * step
            var width: Float = 0
            if peak > 0, let first = values.firstIndex(where: { $0 >= 0.25 * peak }),
               let last = values.lastIndex(where: { $0 >= 0.25 * peak }) {
                width = Float(last - first + 1) * step
            }
            return Sample(s: s, point: point, centre: density(fields, at: point, slot: slot), across: across, width: width)
        }
    }

    static func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    /// Gaps: the lowest centre-line pigment over the samples with s in `range`, against the median
    /// of those samples.
    public static func lowestCentre(_ samples: [Sample], in range: ClosedRange<Double>) -> (lowest: Float, median: Float) {
        let inside = samples.filter { range.contains($0.s) }.map(\.centre)
        return (inside.min() ?? 0, median(inside))
    }

    /// The median width of the mark over the samples with s in `range`.
    public static func width(_ samples: [Sample], in range: ClosedRange<Double>) -> Float {
        median(samples.filter { range.contains($0.s) }.map(\.width))
    }

    /// Of the paper within `halfWidth` canvas px of the path for s in `range`, the share holding
    /// pigment above `level`.
    public static func coverage(_ fields: OffscreenSession.SurfaceFields, path: (Double) -> SIMD2<Float>,
                                range: ClosedRange<Double>, halfWidth: Float, level: Float) -> Double {
        let scale = Float(fields.width) / Float(OffscreenSession.canvas.width)
        // The cells near the path: walk it finely and mark every cell within the half width.
        var marked = Set<Int>()
        let r = Int((halfWidth * scale).rounded(.up))
        let steps = 2000
        for index in 0...steps {
            let s = range.lowerBound + (range.upperBound - range.lowerBound) * Double(index) / Double(steps)
            let c = path(s) * scale
            let cx = Int(c.x), cy = Int(c.y)
            for y in (cy - r)...(cy + r) where y >= 0 && y < fields.height {
                for x in (cx - r)...(cx + r) where x >= 0 && x < fields.width {
                    let d = SIMD2(Float(x) + 0.5, Float(y) + 0.5) - c
                    if simd_length(d) <= halfWidth * scale { marked.insert(y * fields.width + x) }
                }
            }
        }
        guard !marked.isEmpty else { return 0 }
        var covered = 0
        for index in marked {
            var sum: Float = 0
            for s in 0..<4 { sum += fields.deposit[index * 4 + s] + fields.pigment[index * 4 + s] }
            if sum > level { covered += 1 }
        }
        return Double(covered) / Double(marked.count)
    }

    /// Mean pigment per canvas px of length over each of `parts` equal parts of the stroke.
    public static func perLength(_ samples: [Sample], parts: Int) -> [Float] {
        (0..<parts).map { part in
            let lower = Double(part) / Double(parts), upper = Double(part + 1) / Double(parts)
            let inside = samples.filter { $0.s >= lower && $0.s < upper }.map(\.across)
            return inside.reduce(0, +) / Float(max(inside.count, 1))
        }
    }
}

// MARK: - Looks (step 3.18)

extension BrushMeasures {
    /// Optical density (base 10, mean of the three channels) of what is laid at a canvas point:
    /// pigment in the water and settled, bilinear.
    public static func opticalDensity(_ fields: OffscreenSession.SurfaceFields, at point: SIMD2<Float>,
                                      inks: [InkSlot]) -> Float {
        let k = inks.prefix(4).map { $0.absorption }
        var absorbance = SIMD3<Float>(repeating: 0)
        for slot in 0..<min(4, k.count) {
            absorbance += density(fields, at: point, slot: slot) * k[slot]
        }
        return (absorbance.x + absorbance.y + absorbance.z) / 3 / Float(M_LN10)
    }

    /// Mean optical density on the stroke's centre line for s in `range`.
    public static func centreOpticalDensity(_ fields: OffscreenSession.SurfaceFields, path: (Double) -> SIMD2<Float>,
                                            range: ClosedRange<Double>, inks: [InkSlot], count: Int = 300) -> Double {
        var sum = 0.0
        for index in 0..<count {
            let s = range.lowerBound + (range.upperBound - range.lowerBound) * (Double(index) + 0.5) / Double(count)
            sum += Double(opticalDensity(fields, at: path(s), inks: inks))
        }
        return sum / Double(count)
    }

    /// Taper: the mark's width at 2% of the stroke (mean over 1.5% to 2.5%) over its width at 50%
    /// (median over 45% to 55%). Needs a profile with at least 400 samples.
    public static func taper(_ samples: [Sample]) -> Float {
        let start = samples.filter { (0.015...0.025).contains($0.s) }.map(\.width)
        let middle = width(samples, in: 0.45...0.55)
        return start.reduce(0, +) / Float(max(start.count, 1)) / max(middle, 1e-6)
    }

    /// The pool: mean centre-line pigment over the last 4% of the stroke over the median over all of it.
    public static func endPool(_ samples: [Sample]) -> Float {
        let end = samples.filter { $0.s >= 0.96 }.map(\.centre)
        return end.reduce(0, +) / Float(max(end.count, 1)) / max(median(samples.map(\.centre)), 1e-9)
    }

    /// Streaks: across the stroke at its middle (the profile averaged along s 0.45 to 0.55, so the
    /// streaks running along it stay and the paper's grain averages out), the std of the pigment
    /// about its running mean over a third of the mark's width, over the mean, inside the mark, leaving out a rim band
    /// of 15% of the width (at least 8 px) at either side.
    public static func streaks(_ fields: OffscreenSession.SurfaceFields, path: (Double) -> SIMD2<Float>, reach: Float) -> Double {
        let step: Float = 0.5
        let count = Int(2 * reach / step) + 1
        var mean = [Double](repeating: 0, count: count)
        let rows = 41
        for row in 0..<rows {
            let s = 0.45 + 0.1 * Double(row) / Double(rows - 1)
            let point = path(s)
            var direction = path(min(s + 0.002, 1)) - path(max(s - 0.002, 0))
            direction = simd_length(direction) > 0 ? simd_normalize(direction) : SIMD2(1, 0)
            let normal = SIMD2(-direction.y, direction.x)
            for index in 0..<count {
                mean[index] += Double(density(fields, at: point + normal * (Float(index) * step - reach))) / Double(rows)
            }
        }
        let peak = mean.max() ?? 0
        guard peak > 0, let first = mean.firstIndex(where: { $0 >= 0.25 * peak }),
              let last = mean.lastIndex(where: { $0 >= 0.25 * peak }) else { return 0 }
        let rim = max(Int((Float(last - first) * 0.15).rounded()), Int(8 / step))
        guard last - rim > first + rim + 4 else { return 0 }
        // Streaks are fine: measured against the profile's running mean over a third of the mark's
        // width, so the broad
        // shape (a darker side where the water ran, the rim's slope) does not count.
        let window = max(Int(Float(last - first) / 6), 4)
        var residual: [Double] = [], level: [Double] = []
        for index in (first + rim)...(last - rim) {
            let lower = max(index - window, 0), upper = min(index + window, mean.count - 1)
            let local = mean[lower...upper].reduce(0, +) / Double(upper - lower + 1)
            residual.append(mean[index] - local)
            level.append(local)
        }
        let average = level.reduce(0, +) / Double(level.count)
        let variance = residual.map { $0 * $0 }.reduce(0, +) / Double(residual.count)
        return variance.squareRoot() / max(average, 1e-12)
    }

    /// Dry brush: of the paper within `halfWidth` canvas px of the path for s in `range`, the share
    /// covered (pigment above a quarter of the 90th percentile there) and the covered mean over the
    /// uncovered mean.
    public static func dryBrush(_ fields: OffscreenSession.SurfaceFields, path: (Double) -> SIMD2<Float>,
                                range: ClosedRange<Double>, halfWidth: Float) -> (covered: Double, contrast: Double) {
        let scale = Float(fields.width) / Float(OffscreenSession.canvas.width)
        var marked = Set<Int>()
        let r = Int((halfWidth * scale).rounded(.up))
        for index in 0...2000 {
            let s = range.lowerBound + (range.upperBound - range.lowerBound) * Double(index) / 2000
            let c = path(s) * scale
            let cx = Int(c.x), cy = Int(c.y)
            for y in (cy - r)...(cy + r) where y >= 0 && y < fields.height {
                for x in (cx - r)...(cx + r) where x >= 0 && x < fields.width {
                    if simd_length(SIMD2(Float(x) + 0.5, Float(y) + 0.5) - c) <= halfWidth * scale { marked.insert(y * fields.width + x) }
                }
            }
        }
        let values = marked.map { index in
            (0..<4).reduce(Float(0)) { $0 + fields.deposit[index * 4 + $1] + fields.pigment[index * 4 + $1] }
        }.sorted()
        guard !values.isEmpty else { return (0, 0) }
        let level = 0.25 * values[Int(Double(values.count - 1) * 0.9)]
        let covered = values.filter { $0 > level }, uncovered = values.filter { $0 <= level }
        let coveredMean = Double(covered.reduce(0, +)) / Double(max(covered.count, 1))
        let uncoveredMean = Double(uncovered.reduce(0, +)) / Double(max(uncovered.count, 1))
        return (Double(covered.count) / Double(values.count), coveredMean / max(uncoveredMean, 1e-9))
    }

    /// A bleed: the width of one ink's mark across `path` for s in `range` (median), and its edges'
    /// softness, the distance from 90% to 10% of the peak across on each side (median of both sides).
    public static func bleed(_ fields: OffscreenSession.SurfaceFields, path: (Double) -> SIMD2<Float>,
                             range: ClosedRange<Double>, slot: Int, reach: Float) -> (width: Float, softness: Float) {
        let step: Float = 0.5
        var widths: [Float] = [], soft: [Float] = []
        for index in 0..<40 {
            let s = range.lowerBound + (range.upperBound - range.lowerBound) * (Double(index) + 0.5) / 40
            let point = path(s)
            var direction = path(min(s + 0.002, 1)) - path(max(s - 0.002, 0))
            direction = simd_length(direction) > 0 ? simd_normalize(direction) : SIMD2(1, 0)
            let normal = SIMD2(-direction.y, direction.x)
            var values: [Float] = []
            var offset = -reach
            while offset <= reach {
                values.append(density(fields, at: point + normal * offset, slot: slot))
                offset += step
            }
            guard let peak = values.max(), peak > 0, let top = values.firstIndex(of: peak) else { continue }
            if let first = values.firstIndex(where: { $0 >= 0.25 * peak }), let last = values.lastIndex(where: { $0 >= 0.25 * peak }) {
                widths.append(Float(last - first + 1) * step)
            }
            // Outward from the peak on each side: where it falls under 90% and under 10%.
            for side in [-1, 1] {
                var i = top, at90: Int?, at10: Int?
                while i >= 0, i < values.count {
                    if at90 == nil, values[i] < 0.9 * peak { at90 = i }
                    if values[i] < 0.1 * peak { at10 = i; break }
                    i += side
                }
                if let a = at90, let b = at10 { soft.append(Float(abs(b - a)) * step) }
            }
        }
        return (median(widths), median(soft))
    }
}

// MARK: - Stamp pattern and stroke ends (step 3.19)

extension BrushMeasures {
    /// The strongest periodic component of the pigment along the stroke's centre (s in `range`,
    /// sampled every 0.5 canvas px): the largest DFT amplitude leaving out the mean and the lowest 3
    /// frequencies, over the mean.
    public static func periodicPeak(_ fields: OffscreenSession.SurfaceFields, path: (Double) -> SIMD2<Float>,
                                    length: Float, range: ClosedRange<Double> = 0.1...0.9) -> Double {
        let count = Int(Float(range.upperBound - range.lowerBound) * length / 0.5)
        let values = (0..<count).map { index in
            Double(density(fields, at: path(range.lowerBound + (range.upperBound - range.lowerBound) * Double(index) / Double(count))))
        }
        let mean = values.reduce(0, +) / Double(count)
        var best = 0.0
        for k in 4...(count / 2) {
            var re = 0.0, im = 0.0
            let w = 2 * Double.pi * Double(k) / Double(count)
            for (n, v) in values.enumerated() {
                re += (v - mean) * cos(w * Double(n))
                im -= (v - mean) * sin(w * Double(n))
            }
            best = max(best, 2 * (re * re + im * im).squareRoot() / Double(count))
        }
        return best / max(mean, 1e-12)
    }

    /// The pool's edge at the stroke's end: along the path from 94% on and straight past its end,
    /// the distance from where the pigment falls under 90% of the pool's peak to where it falls
    /// under 10%, canvas px.
    public static func poolEdge(_ fields: OffscreenSession.SurfaceFields, path: (Double) -> SIMD2<Float>, length: Float) -> Float {
        let end = path(1)
        var direction = end - path(0.995)
        direction = simd_length(direction) > 0 ? simd_normalize(direction) : SIMD2(0, 1)
        let start: Float = 0.06 * length
        var values: [Float] = []
        var d: Float = -start
        while d <= 120 {
            let point = d <= 0 ? path(1 + Double(d / length)) : end + direction * d
            values.append(density(fields, at: point))
            d += 0.5
        }
        guard let peak = values.max(), peak > 0, let top = values.firstIndex(of: peak) else { return 0 }
        var at90: Int?, at10: Int?
        for index in top..<values.count {
            if at90 == nil, values[index] < 0.9 * peak { at90 = index }
            if values[index] < 0.1 * peak { at10 = index; break }
        }
        guard let a = at90, let b = at10 else { return 0 }
        return Float(b - a) * 0.5
    }
}

// MARK: - Pools (step 3.20)

extension BrushMeasures {
    /// Spill at the stroke's end: of the pigment within 3 half widths of its end point, the part
    /// farther than 1.15 half widths from the path over the part within it.
    public static func poolSpill(_ fields: OffscreenSession.SurfaceFields, path: (Double) -> SIMD2<Float>,
                                 halfWidth: Float) -> Double {
        let scale = Float(fields.width) / Float(OffscreenSession.canvas.width)
        let points = (0...300).map { path(0.7 + 0.3 * Double($0) / 300) }
        func distanceToPath(_ p: SIMD2<Float>) -> Float {
            var best = Float.infinity
            for (a, b) in zip(points, points.dropFirst()) {
                let ab = b - a
                let t = simd_length_squared(ab) > 0 ? min(max(simd_dot(p - a, ab) / simd_length_squared(ab), 0), 1) : 0
                best = min(best, simd_length(p - (a + ab * t)))
            }
            return best
        }
        let end = path(1), reach = 3 * halfWidth
        var inside = 0.0, outside = 0.0
        let minX = max(Int((end.x - reach) * scale), 0), maxX = min(Int((end.x + reach) * scale), fields.width - 1)
        let minY = max(Int((end.y - reach) * scale), 0), maxY = min(Int((end.y + reach) * scale), fields.height - 1)
        for y in minY...maxY {
            for x in minX...maxX {
                let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5) / scale
                guard simd_length(p - end) <= reach else { continue }
                let index = (y * fields.width + x) * 4
                var v = 0.0
                for s in 0..<4 { v += Double(fields.deposit[index + s] + fields.pigment[index + s]) }
                if distanceToPath(p) > 1.15 * halfWidth { outside += v } else { inside += v }
            }
        }
        return outside / max(inside, 1e-12)
    }
}
