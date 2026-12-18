import Foundation
import simd
import PendaEngine

/// Measurements of silk (step 3.39), shared by SilkTests and penda-preview.
public enum SilkMeasures {
    /// Total pigment (in the water and settled) counts as dyed above this.
    public static let dyedThreshold: Float = 0.02

    public struct Spread {
        /// Radius of a disc of the dyed area, canvas px.
        public var radius: Double
        /// Width over which the dye falls from 90% to 10% of its inner level at the edge (the mean
        /// over the measured directions of each ray's last 90% and 10% crossings), canvas px.
        public var edgeWidth: Double
        /// The front's radius (the ray's last crossing of half the inner level), canvas px: its
        /// mean along the diagonals (±10°) over its mean along the axes (±10°) (step 3.40).
        public var diagonalOverAxes: Double
        /// The amplitude of the front radius's 4th angular harmonic, over its mean radius.
        public var harmonic4: Double
        /// The front radius's SD once its mean and 4th harmonic are removed, over its mean.
        public var irregularity: Double
        /// The dye in the 6 px band inside the front over the dye 20 to 40 px further inside: the
        /// tide line (summed over the rays).
        public var tide: Double
    }

    /// The spread of one drop centred at `centre` (canvas px), from the slot's total pigment, over
    /// rays every degree in `angles` (degrees, +y down).
    static func spread(_ fields: OffscreenSession.SurfaceFields, slot: Int, centre: SIMD2<Float>,
                       angles: [Int] = Array(0..<360)) -> Spread {
        let cells = Float(fields.width) / Scenes.canvasWidth
        func total(_ index: Int) -> Float { fields.pigment[index * 4 + slot] + fields.deposit[index * 4 + slot] }
        var dyed = 0
        for index in 0..<(fields.width * fields.height) where total(index) > dyedThreshold { dyed += 1 }
        let radius = (Double(dyed) / .pi).squareRoot() / Double(cells)
        func at(_ p: SIMD2<Float>) -> Float {
            let x = Int(p.x * cells), y = Int(p.y * cells)
            guard x >= 0, y >= 0, x < fields.width, y < fields.height else { return 0 }
            return total(y * fields.width + x)
        }
        func direction(_ angle: Int) -> SIMD2<Float> { SIMD2(cos(Float(angle) * .pi / 180), sin(Float(angle) * .pi / 180)) }
        // The inner level: the median over the inner half of the dyed disc, along the rays.
        var inner: [Float] = []
        for angle in angles where angle % 5 == 0 {
            for r in stride(from: Float(0), to: Float(radius) * 0.5, by: 2) { inner.append(at(centre + direction(angle) * r)) }
        }
        let level = inner.sorted()[inner.count / 2]
        let maxReach = Float(radius) * 2.5 + 50
        var fronts: [Double] = [], widths: [Double] = [], band = 0.0, further = 0.0
        for angle in angles {
            var last90: Float = 0, last50: Float = 0, last10: Float = 0
            var r: Float = 0
            while r < maxReach {
                let value = at(centre + direction(angle) * r)
                if value >= 0.9 * level { last90 = r }
                if value >= 0.5 * level { last50 = r }
                if value >= 0.1 * level { last10 = r }
                r += 0.5
            }
            fronts.append(Double(last50))
            widths.append(Double(max(last10 - last90, 0)))
            for r in stride(from: last50 - 6, to: last50, by: 0.5) { band += Double(at(centre + direction(angle) * r)) / 12 }
            for r in stride(from: last50 - 46, to: last50 - 26, by: 0.5) { further += Double(at(centre + direction(angle) * r)) / 40 }
        }
        func mean(around centres: [Int]) -> Double {
            var sum = 0.0, count = 0
            for (index, angle) in angles.enumerated() where centres.contains(where: { abs((angle - $0 + 540) % 360 - 180) <= 10 }) {
                sum += fronts[index]; count += 1
            }
            return sum / Double(max(count, 1))
        }
        // Least squares of the front radius on 1, cos 4θ, sin 4θ.
        var m = [[Double]](repeating: [0, 0, 0], count: 3), v = [0.0, 0, 0]
        for (index, angle) in angles.enumerated() {
            let t = Double(angle) * .pi / 180
            let basis = [1, cos(4 * t), sin(4 * t)]
            for a in 0..<3 {
                v[a] += basis[a] * fronts[index]
                for b in 0..<3 { m[a][b] += basis[a] * basis[b] }
            }
        }
        let fit = solve3(m, v)
        var residual = 0.0
        for (index, angle) in angles.enumerated() {
            let t = Double(angle) * .pi / 180
            let e = fronts[index] - fit[0] - fit[1] * cos(4 * t) - fit[2] * sin(4 * t)
            residual += e * e
        }
        let meanFront = fit[0]
        return Spread(radius: radius, edgeWidth: widths.reduce(0, +) / Double(widths.count),
                      diagonalOverAxes: mean(around: [45, 135, 225, 315]) / max(mean(around: [0, 90, 180, 270]), 1e-9),
                      harmonic4: (fit[1] * fit[1] + fit[2] * fit[2]).squareRoot() / max(meanFront, 1e-9),
                      irregularity: (residual / Double(angles.count)).squareRoot() / max(meanFront, 1e-9),
                      tide: band / max(further, 1e-12))
    }

    /// Solves a 3×3 linear system by Cramer's rule.
    static func solve3(_ m: [[Double]], _ v: [Double]) -> [Double] {
        func det(_ a: [[Double]]) -> Double {
            a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
                + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
        }
        let d = det(m)
        return (0..<3).map { column in
            var c = m
            for row in 0..<3 { c[row][column] = v[row] }
            return det(c) / d
        }
    }

    /// The red drop alone on silk and the same drop on watercolour paper, at 12 s.
    public static func wicking(silk: OffscreenSession, paper: OffscreenSession) throws -> (silk: Spread, paper: Spread) {
        var onSilk: Spread?, onPaper: Spread?
        try SceneMeasures.play(Scenes.silkRed(ink: 1), on: silk, times: [12]) { _, session in
            guard let fields = try session.surfaceFields() else { return }
            onSilk = spread(fields, slot: 0, centre: Scenes.centre)
        }
        try SceneMeasures.play(Scenes.silkRed(ink: 2), on: paper, times: [12]) { _, session in
            guard let fields = try session.surfaceFields() else { return }
            onPaper = spread(fields, slot: 1, centre: Scenes.centre)
        }
        return (onSilk!, onPaper!)
    }

    public struct Resist {
        /// Red pigment inside the circle over red outside it.
        public var redInside: Double
        /// Share of a 4 px band just inside the circle that the blue reaches (dyed).
        public var blueFill: Double
        /// Mean blue within 4 px of the line over the mean blue inside the circle.
        public var bluePool: Double
        /// The yellow drop's spread, on the side away from the wavy line (step 3.40).
        public var yellow: Spread?
    }

    /// The silk scene at 12 s: the resist, and the yellow drop's spread.
    public static func resist(_ session: OffscreenSession) throws -> Resist {
        var result = Resist(redInside: 0, blueFill: 0, bluePool: 0)
        try SceneMeasures.play(Scenes.silk, on: session, times: [12]) { _, session in
            guard let fields = try session.surfaceFields() else { return }
            let cells = Float(fields.width) / Scenes.canvasWidth
            let l = Scenes.silkLayout
            // Inside: within the circle less the line's half width.
            let inner = l.circleRadius - 2
            var redIn = 0.0, redOut = 0.0, blueAll = 0.0, blueBand = 0.0, all = 0, band = 0, bandDyed = 0
            for y in 0..<fields.height {
                for x in 0..<fields.width {
                    let index = y * fields.width + x
                    let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5) / cells
                    let d = simd_distance(p, l.circleCentre)
                    let red = Double(fields.pigment[index * 4] + fields.deposit[index * 4])
                    let blue = fields.pigment[index * 4 + 1] + fields.deposit[index * 4 + 1]
                    if d < inner {
                        redIn += red
                        blueAll += Double(blue); all += 1
                        if d >= inner - 4 {
                            blueBand += Double(blue); band += 1
                            if blue > dyedThreshold { bandDyed += 1 }
                        }
                    } else if d > l.circleRadius + 2 {
                        redOut += red
                    }
                }
            }
            result.redInside = redIn / max(redOut, 1e-12)
            result.blueFill = Double(bandDyed) / Double(max(band, 1))
            result.bluePool = (blueBand / Double(max(band, 1))) / max(blueAll / Double(max(all, 1)), 1e-12)
            result.yellow = spread(fields, slot: 2, centre: l.yellow, angles: Array(0...180))
        }
        return result
    }
}
