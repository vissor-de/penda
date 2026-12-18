import Foundation
import simd
import PendaEngine

/// Measures of the graphite pencil (steps 3.48 and 3.49), on the `pencil` scene (watercolour
/// paper): its graphite (at canvas resolution), the paper's height, and the picture at canvas
/// resolution under the default light (35°), the light head-on, and the light at 45° elevation.
public enum PencilMeasures {
    /// The light straight above the canvas (head-on), and at 45° elevation; the direction is the
    /// light's own, so the paper's soft studio light is the same in all three.
    public static func headOn(_ light: LightParams) -> LightParams {
        var lit = light
        lit.elevationDegrees = 90
        return lit
    }

    public static func angled(_ light: LightParams) -> LightParams {
        var lit = light
        lit.elevationDegrees = 45
        return lit
    }

    public struct Result {
        // Kept from step 3.48
        /// Correlation of graphite with the paper's height on the ramp's light part (pressure up to
        /// about 0.2), pixels within 0.75 px of its path.
        public var lightCorrelation: Double = 0
        public var riceLightCorrelation: Double = 0
        /// L* of the ramp's line (its darkest pixel across, median along): the lightest part (first
        /// 8%) and at full pressure (85 to 98%).
        public var lightTone: Double = 0
        public var fullTone: Double = 100
        /// The smudge: graphite after against before, over its whole area.
        public var smudgeConserved: Double = 0
        // Target A (step 3.49)
        /// In the hatched patch's strokes (its upper half, away from the smudge): the energy of the
        /// picture's gradients pointing along the x and y axes (within 22.5°) against those
        /// pointing along the diagonals. Blocks on the grid put their edges along the axes.
        public var axisEnergyRatio: Double = 9
        /// The dense patch's middle: luminance SD against its mean, and the autocorrelation of its
        /// fine texture (the luminance less its 15 px mean) along the two hatch directions against
        /// along the axes, across them, each averaged over lags of 1 to 6 px (so the lines' own
        /// 2 px period averages out and the streaks along the strokes remain).
        public var denseSD: Double = 0
        public var denseAlong: Double = 0
        public var denseAcross: Double = 0
        public var denseAutocorrelationRatio: Double { denseAlong / max(denseAcross, 0.02) }
        // Target B (step 3.49)
        /// The smudged half of the hatched patch, each pixel against the same pixel of the bare
        /// paper before anything was drawn: the most it is lighter (0.01 = 1%), and its mean against
        /// the paper's (0.97 = 3% darker).
        public var smudgeLightest: Double = 1
        public var smudgeMean: Double = 1
        /// The dense patch's middle under the default 35° light, and under the light at 45°
        /// elevation, against head-on.
        public var sheenDefault: Double = 0
        public var sheen45: Double = 0
        // Step 3.50, target A: the line, in the hatch strokes (pressure 0.4) where clear of the
        // smudge (above y 640): medians over the strokes of the half-max width at mid-stroke (its graphite across,
        // averaged along its middle), the 10–90% edge transition (both edges' mean), and the width
        // 5 px from either end against mid-stroke (at half the mid-stroke peak).
        public var hatchWidth: Float = 0
        public var hatchEdge: Float = 0
        public var hatchStartWidth: Float = 1
        public var hatchEndWidth: Float = 1
        public var hatchLinesMeasured = 0
        // Step 3.50, target B: organic patches. The dense patch's outline position SD along each
        // side (px; the least of the four), and along each hatch stroke the darkness's SD against
        // its mean (median over the strokes).
        public var outlineSD: [Float] = []
        public var hatchDarknessVariation: Double = 0
    }

    /// The graphite at canvas point `p`, read bilinearly.
    static func graphite(_ fields: OffscreenSession.SurfaceFields, _ p: SIMD2<Float>) -> Float {
        let width = OffscreenSession.canvas.width, height = OffscreenSession.canvas.height
        let q = p - 0.5
        let x0 = min(max(Int(q.x.rounded(.down)), 0), width - 2), y0 = min(max(Int(q.y.rounded(.down)), 0), height - 2)
        let tx = min(max(q.x - Float(x0), 0), 1), ty = min(max(q.y - Float(y0), 0), 1)
        func at(_ x: Int, _ y: Int) -> Float { fields.graphite[y * width + x] }
        return (at(x0, y0) * (1 - tx) + at(x0 + 1, y0) * tx) * (1 - ty) + (at(x0, y0 + 1) * (1 - tx) + at(x0 + 1, y0 + 1) * tx) * ty
    }

    /// The graphite across `line` at `d` px along it (from its start), averaged over `along` px:
    /// offsets −8...8 px every 0.1 px.
    static func profile(_ fields: OffscreenSession.SurfaceFields, _ line: Scenes.PencilLine, from: Float, to: Float) -> [Float] {
        let n = 161
        var values = [Float](repeating: 0, count: n)
        var count = 0
        var d = from
        while d <= to {
            let s = Double(d / line.length)
            let p = line.path(s)
            let ahead = line.path(min(s + 0.002, 1)), behind = line.path(max(s - 0.002, 0))
            let direction = simd_normalize(ahead - behind)
            let normal = SIMD2(-direction.y, direction.x)
            for k in 0..<n { values[k] += graphite(fields, p + normal * (Float(k - 80) * 0.1)) }
            count += 1
            d += 0.5
        }
        return values.map { $0 / Float(max(count, 1)) }
    }

    /// Crossings of `level` either side of a profile's peak (px from its start), nil if none.
    static func crossings(_ values: [Float], level: Float) -> (left: Float, right: Float)? {
        guard let top = values.indices.max(by: { values[$0] < values[$1] }), values[top] >= level else { return nil }
        var l = top, r = top
        while l > 0, values[l - 1] >= level { l -= 1 }
        while r < values.count - 1, values[r + 1] >= level { r += 1 }
        func cross(_ inside: Int, _ outside: Int) -> Float {
            guard outside >= 0, outside < values.count else { return Float(inside) * 0.1 }
            let a = values[inside], b = values[outside]
            return (Float(inside) + (a - level) / max(a - b, 1e-9) * Float(outside - inside)) * 0.1
        }
        return (cross(l, l - 1), cross(r, r + 1))
    }

    static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let n = Double(a.count)
        guard n > 2 else { return 0 }
        let ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
        var sab = 0.0, saa = 0.0, sbb = 0.0
        for index in a.indices {
            sab += (a[index] - ma) * (b[index] - mb)
            saa += (a[index] - ma) * (a[index] - ma)
            sbb += (b[index] - mb) * (b[index] - mb)
        }
        return sab / max((saa * sbb).squareRoot(), 1e-12)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.sorted()[values.count / 2]
    }

    /// The paper's height (on the surface grid) at canvas pixel (x, y), read bilinearly as the
    /// pencil's kernel reads it.
    static func paperHeight(_ height: (width: Int, height: Int, heights: [Float]), _ x: Int, _ y: Int) -> Double {
        let canvas = OffscreenSession.canvas
        let gx = (Float(x) + 0.5) / Float(canvas.width) * Float(height.width) - 0.5
        let gy = (Float(y) + 0.5) / Float(canvas.height) * Float(height.height) - 0.5
        let x0 = min(max(Int(gx.rounded(.down)), 0), height.width - 2), y0 = min(max(Int(gy.rounded(.down)), 0), height.height - 2)
        let tx = min(max(gx - Float(x0), 0), 1), ty = min(max(gy - Float(y0), 0), 1)
        func at(_ i: Int, _ j: Int) -> Float { height.heights[j * height.width + i] }
        let top = at(x0, y0) * (1 - tx) + at(x0 + 1, y0) * tx
        let bottom = at(x0, y0 + 1) * (1 - tx) + at(x0 + 1, y0 + 1) * tx
        return Double(top * (1 - ty) + bottom * ty)
    }

    /// The ramp's light part (to 15% of the way, past its 20 px taper): pixels within 0.75 px of
    /// its path (it arcs slightly, step 3.50), graphite against paper height.
    static func toothCorrelation(_ fields: OffscreenSession.SurfaceFields, height: (width: Int, height: Int, heights: [Float])) -> Double {
        let width = OffscreenSession.canvas.width
        let a = Scenes.pencilRampPath(0), b = Scenes.pencilRampPath(0.15)
        var graphite: [Double] = [], heights: [Double] = []
        for x in Int(a.x + PencilModel.taperLength)..<Int(b.x) {
            let s = Double((Float(x) + 0.5 - a.x) / (Scenes.pencilRampPath(1).x - a.x))
            let y0 = Scenes.pencilRampPath(s).y
            for y in Int(y0 - 2)...Int(y0 + 2) where abs(Float(y) + 0.5 - y0) <= 0.75 {
                graphite.append(Double(fields.graphite[y * width + x]))
                heights.append(paperHeight(height, x, y))
            }
        }
        return correlation(graphite, heights)
    }

    /// The `pencil` scene on `paper` (watercolour paper) and `pencil-rice` on `rice`.
    /// Step 3.51, no lag: a stylus stroke at full pressure (which fills the paper's valleys, so the
    /// line has no gaps for the tooth to leave) at 1200 px/s along y 1080 from x 400, one sample a
    /// frame at 120 Hz. Every fourth frame from 0.1 s to 0.6 s, the line's front (the furthest x
    /// where the graphite, its most within 4 px of the path, is at least 0.02) against the cursor:
    /// the newest sample the frame took. Returns the largest gap (px; negative: the line reaches
    /// past the cursor point, by the tip's half width) and the frames measured.
    public static func lag(on session: OffscreenSession) throws -> (worst: Float, frames: Int) {
        let speed: Float = 1200, start = SIMD2<Float>(400, 1080)
        let samples = 80
        for k in 0...samples {
            let t = Double(k) / 120
            session.push(.update(Contact(id: 1, position: start + SIMD2(speed * Float(t), 0), velocity: SIMD2(speed, 0),
                                         touching: true, pressure: 1, tool: .pencil, source: .pencil, timestamp: t)))
        }
        session.push(.ended(id: 1, timestamp: Double(samples) / 120 + 1e-4))
        let width = OffscreenSession.canvas.width
        var worst = -Float.infinity
        var frames = 0
        var frame = 0
        while session.time < 0.6 - 1e-6 {
            try session.step()
            frame += 1
            guard session.time >= 0.1 - 1e-6, frame % 4 == 0, let fields = try session.surfaceFields() else { continue }
            // The newest sample taken: the session takes those at or before the step's end.
            let newest = (0...samples).last { Double($0) / 120 <= session.time } ?? 0
            let cursor = start.x + speed * Float(newest) / 120
            var front: Float = 0
            for x in Int(start.x)..<min(Int(cursor) + 20, width) {
                let most = (1076...1084).map { fields.graphite[$0 * width + x] }.max() ?? 0
                if most >= 0.02 { front = Float(x) + 1 }
            }
            worst = max(worst, cursor - front)
            frames += 1
        }
        try session.run(until: 0.8)
        return (worst, frames)
    }

    public static func pencil(paper: OffscreenSession, rice: OffscreenSession) throws -> Result {
        var result = Result()
        let canvas = OffscreenSession.canvas
        let width = canvas.width
        guard let height = try paper.paperHeight() else { return result }
        // The smudge's whole area (the zigzag's reach, with a margin for the spread), and its
        // smudged half of the patch (inside the patch, under the fingertip's middle).
        let smudgeArea = (x: 340...860, y: 630...830)
        let smudged = (x: 410...790, y: 665...790)
        var bare: [UInt16] = []
        var before: [Float] = []
        func meanLuminance(_ picture: [UInt16], x: ClosedRange<Int>, y: ClosedRange<Int>) -> Double {
            var sum = 0.0
            for py in y { for px in x { sum += PenMeasures.luminance(PenMeasures.pixel(picture, px, py)) } }
            return sum / Double(x.count * y.count)
        }
        try SceneMeasures.play(Scenes.pencil(rice: false), on: paper, times: [0, 1.95, 4]) { time, session in
            if time < 0.5 {
                bare = try session.render(width: canvas.width, height: canvas.height)
                return
            }
            guard let fields = try session.surfaceFields() else { return }
            let g = fields.graphite
            if time < 3 {
                before = g
                return
            }
            result.lightCorrelation = toothCorrelation(fields, height: height)
            let light = session.material.light
            let picture = try session.render(width: canvas.width, height: canvas.height)
            let flat = try session.render(width: canvas.width, height: canvas.height, light: headOn(light))
            let lit = try session.render(width: canvas.width, height: canvas.height, light: angled(light))
            func lum(_ picture: [UInt16], _ x: Int, _ y: Int) -> Double { PenMeasures.luminance(PenMeasures.pixel(picture, x, y)) }
            // Tone on the ramp, under the default light.
            func tone(_ from: Double, _ to: Double) -> Double {
                var values: [Double] = []
                for index in 0..<300 {
                    let p = Scenes.pencilRampPath(from + (to - from) * (Double(index) + 0.5) / 300)
                    values.append((Int(p.y) - 2...Int(p.y) + 2).map { CanvasMeasures.lab(PenMeasures.pixel(picture, Int(p.x), $0)).x }.min() ?? 100)
                }
                return median(values)
            }
            result.lightTone = tone(0.0, 0.08)
            result.fullTone = tone(0.85, 0.98)
            // Conservation over the smudge's whole area.
            var after = 0.0, previous = 0.0
            for y in smudgeArea.y { for x in smudgeArea.x { after += Double(g[y * width + x]); previous += Double(before[y * width + x]) } }
            result.smudgeConserved = after / max(previous, 1e-12)
            // Target A: gradient orientation in the hatched strokes (upper half, clear of the smudge).
            let hatch = Scenes.pencilHatchOrigin
            var axis = 0.0, diagonal = 0.0
            for y in Int(hatch.y) + 8...Int(hatch.y) + 120 {
                for x in Int(hatch.x) + 8...Int(hatch.x + Scenes.pencilHatchSize.x) - 8 where g[y * width + x] >= 0.02 {
                    // Sobel.
                    func l(_ dx: Int, _ dy: Int) -> Double { lum(picture, x + dx, y + dy) }
                    let gx = (l(1, -1) + 2 * l(1, 0) + l(1, 1)) - (l(-1, -1) + 2 * l(-1, 0) + l(-1, 1))
                    let gy = (l(-1, 1) + 2 * l(0, 1) + l(1, 1)) - (l(-1, -1) + 2 * l(0, -1) + l(1, -1))
                    let energy = gx * gx + gy * gy
                    var angle = atan2(gy, gx) * 180 / .pi
                    angle = angle.truncatingRemainder(dividingBy: 90)
                    if angle < 0 { angle += 90 }
                    if angle < 22.5 || angle >= 67.5 { axis += energy } else { diagonal += energy }
                }
            }
            result.axisEnergyRatio = axis / max(diagonal, 1e-12)
            // Dense patch: its middle (30 px in from every side).
            let dense = Scenes.pencilDenseOrigin, size = Int(Scenes.pencilDenseSize)
            let denseX = Int(dense.x) + 30...Int(dense.x) + size - 30, denseY = Int(dense.y) + 30...Int(dense.y) + size - 30
            var values: [Double] = []
            for y in denseY { for x in denseX { values.append(lum(picture, x, y)) } }
            let mean = values.reduce(0, +) / Double(values.count)
            let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
            result.denseSD = variance.squareRoot() / mean
            // Fine texture: the head-on picture (no sheen) less its 15 px box mean.
            let w = denseX.count, h = denseY.count
            var plain = [Double](repeating: 0, count: w * h)
            for j in 0..<h { for i in 0..<w { plain[j * w + i] = lum(flat, denseX.lowerBound + i, denseY.lowerBound + j) } }
            var rows = [Double](repeating: 0, count: w * h)
            for j in 0..<h { for i in 7..<(w - 7) { rows[j * w + i] = (-7...7).reduce(0) { $0 + plain[j * w + i + $1] } / 15 } }
            var fine = [Double](repeating: 0, count: w * h)
            for j in 7..<(h - 7) {
                for i in 7..<(w - 7) {
                    fine[j * w + i] = plain[j * w + i] - (-7...7).reduce(0) { $0 + rows[(j + $1) * w + i] } / 15
                }
            }
            func autocorrelation(_ lag: SIMD2<Int>) -> Double {
                var product = 0.0, energy = 0.0
                for j in 7..<(h - 13) {
                    for i in 7..<(w - 13) {
                        let a = fine[j * w + i]
                        product += a * fine[(j + lag.y) * w + i + lag.x]
                        energy += a * a
                    }
                }
                return product / max(energy, 1e-18)
            }
            result.denseAlong = (1...4).reduce(0.0) { $0 + autocorrelation(SIMD2($1, -$1)) + autocorrelation(SIMD2($1, $1)) } / 8
            result.denseAcross = (1...6).reduce(0.0) { $0 + autocorrelation(SIMD2($1, 0)) + autocorrelation(SIMD2(0, $1)) } / 12
            // Target B: the smudge against the bare paper, pixel by pixel.
            var lightest = -1.0, ratio = 0.0
            for y in smudged.y {
                for x in smudged.x {
                    let r = lum(picture, x, y) / max(lum(bare, x, y), 1e-9)
                    lightest = max(lightest, r - 1)
                    ratio += r
                }
            }
            result.smudgeLightest = lightest
            result.smudgeMean = ratio / Double(smudged.x.count * smudged.y.count)
            // Step 3.50, the line: the hatch strokes' parts clear of the smudge (above y 640),
            // 25 px in from either end; an end is read where it is itself clear.
            func middle(_ values: [Float]) -> Float { values.isEmpty ? 0 : values.sorted()[values.count / 2] }
            func clear(_ line: Scenes.PencilLine, _ d: Float) -> Bool { line.path(Double(d / line.length)).y < 640 }
            var widths: [Float] = [], edges: [Float] = [], starts: [Float] = [], ends: [Float] = []
            var variations: [Double] = []
            for line in Scenes.pencilHatchLines {
                let inside = stride(from: Float(25), through: line.length - 25, by: 1).filter { clear(line, $0) }
                guard inside.count >= 40, let from = inside.first, let to = inside.last else { continue }
                let mid = profile(fields, line, from: from, to: to)
                let peak = mid.max() ?? 0
                guard peak > 0, let half = crossings(mid, level: 0.5 * peak),
                      let ten = crossings(mid, level: 0.1 * peak), let ninety = crossings(mid, level: 0.9 * peak) else { continue }
                let width = half.right - half.left
                widths.append(width)
                edges.append(0.5 * ((ninety.left - ten.left) + (ten.right - ninety.right)))
                if clear(line, 5) {
                    starts.append((crossings(profile(fields, line, from: 4, to: 6), level: 0.5 * peak).map { $0.right - $0.left } ?? 0) / width)
                }
                if clear(line, line.length - 5) {
                    ends.append((crossings(profile(fields, line, from: line.length - 6, to: line.length - 4), level: 0.5 * peak)
                        .map { $0.right - $0.left } ?? 0) / width)
                }
                // Darkness along it, 1 px steps, each the mean over ±1 px across, against the bare paper.
                var darkness: [Double] = []
                for d in inside {
                    let s = Double(d / line.length)
                    let p = line.path(s)
                    let direction = simd_normalize(line.path(min(s + 0.002, 1)) - line.path(max(s - 0.002, 0)))
                    let normal = SIMD2(-direction.y, direction.x)
                    var sum = 0.0
                    for k in -1...1 {
                        let q = p + normal * Float(k)
                        sum += 1 - lum(picture, Int(q.x), Int(q.y)) / max(lum(bare, Int(q.x), Int(q.y)), 1e-9)
                    }
                    darkness.append(sum / 3)
                }
                let mean = darkness.reduce(0, +) / Double(darkness.count)
                let sd = (darkness.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(darkness.count)).squareRoot()
                variations.append(sd / max(mean, 1e-9))
            }
            result.hatchWidth = middle(widths)
            result.hatchEdge = middle(edges)
            result.hatchStartWidth = middle(starts)
            result.hatchEndWidth = middle(ends)
            result.hatchLinesMeasured = widths.count
            result.hatchDarknessVariation = median(variations)
            // The dense patch's outline along each side: where the graphite (3 × 3 px mean) first
            // reaches 30% of the patch's middle's median, scanning in from 60 px outside.
            let interior = median(denseY.flatMap { y in denseX.map { Double(g[y * width + $0]) } })
            func smoothed(_ x: Int, _ y: Int) -> Double {
                var sum = 0.0
                for b in -1...1 { for a in -1...1 { sum += Double(g[(y + b) * width + x + a]) } }
                return sum / 9
            }
            let o = SIMD2<Int>(Int(dense.x), Int(dense.y))
            var sides: [Float] = []
            for side in 0..<4 {
                var positions: [Double] = []
                for u in 30...(size - 30) {
                    for step in 0...120 {
                        // Left, right, top, bottom: from 60 px outside, inward.
                        let (x, y): (Int, Int) = switch side {
                        case 0: (o.x - 60 + step, o.y + u)
                        case 1: (o.x + size + 60 - step, o.y + u)
                        case 2: (o.x + u, o.y - 60 + step)
                        default: (o.x + u, o.y + size + 60 - step)
                        }
                        if smoothed(x, y) >= 0.3 * interior {
                            positions.append(Double(step))
                            break
                        }
                    }
                }
                let mean = positions.reduce(0, +) / Double(max(positions.count, 1))
                sides.append(Float((positions.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(max(positions.count, 1))).squareRoot()))
            }
            result.outlineSD = sides
            // Sheen.
            let headOnMean = meanLuminance(flat, x: denseX, y: denseY)
            result.sheenDefault = meanLuminance(picture, x: denseX, y: denseY) / headOnMean - 1
            result.sheen45 = meanLuminance(lit, x: denseX, y: denseY) / headOnMean - 1
        }
        try SceneMeasures.play(Scenes.pencil(rice: true), on: rice, times: [4]) { _, session in
            guard let fields = try session.surfaceFields(), let riceHeight = try session.paperHeight() else { return }
            result.riceLightCorrelation = toothCorrelation(fields, height: riceHeight)
        }
        return result
    }
}
