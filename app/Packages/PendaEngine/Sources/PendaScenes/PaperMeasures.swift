import Foundation
import PendaEngine

/// Measurements of surface materials (paper, step 3.15): spread, drying, pigment and edge darkening.
public enum PaperMeasures {
    /// Settled pigment above this total counts as part of a dried wash.
    public static let pigmentThreshold: Float = 0.02

    /// Canvas pixels per surface cell.
    static func scale(_ fields: OffscreenSession.SurfaceFields) -> Float {
        Float(OffscreenSession.canvas.width) / Float(fields.width)
    }

    /// The radius of a circle as large as the wet area, in canvas px.
    public static func wetRadius(_ fields: OffscreenSession.SurfaceFields) -> Float {
        let count = fields.water.indices.reduce(0) { $0 + (fields.isWet($1) ? 1 : 0) }
        return (Float(count) / .pi).squareRoot() * scale(fields)
    }

    /// Water over the canvas, standing and soaked in, in water units × cells.
    public static func totalWater(_ fields: OffscreenSession.SurfaceFields) -> Double { fields.totalWater }

    /// Pigment over the canvas, all slots, in the water plus settled.
    public static func totalPigment(_ fields: OffscreenSession.SurfaceFields) -> Double {
        let totals = fields.pigmentTotals
        return (totals.inWater + totals.settled).sum()
    }

    /// Edge darkening of a dried wash: mean settled pigment in the outer 15% of its radius against
    /// the inner 50%. The wash's centre is its pigment's centre of mass and its radius that of a
    /// circle as large as the area holding settled pigment.
    public struct Edge {
        public var radius: Float
        public var outer: Double
        public var inner: Double
        public var ratio: Double { inner > 0 ? outer / inner : 0 }
    }

    public static func edge(_ fields: OffscreenSession.SurfaceFields) -> Edge {
        let width = fields.width, height = fields.height
        var settled = [Float](repeating: 0, count: width * height)
        var total = 0.0, sumX = 0.0, sumY = 0.0, count = 0
        for index in 0..<(width * height) {
            let value = (0..<4).reduce(Float(0)) { $0 + fields.deposit[index * 4 + $1] }
            settled[index] = value
            guard value > pigmentThreshold else { continue }
            count += 1
            total += Double(value)
            sumX += Double(value) * Double(index % width)
            sumY += Double(value) * Double(index / width)
        }
        guard total > 0 else { return Edge(radius: 0, outer: 0, inner: 0) }
        let centre = SIMD2(Float(sumX / total), Float(sumY / total))
        let radius = (Float(count) / .pi).squareRoot()
        var outer = 0.0, outerCount = 0, inner = 0.0, innerCount = 0
        for index in 0..<(width * height) {
            let d = distance(SIMD2(Float(index % width), Float(index / width)), centre) / radius
            if d >= 0.85, d <= 1 {
                outer += Double(settled[index]); outerCount += 1
            } else if d <= 0.5 {
                inner += Double(settled[index]); innerCount += 1
            }
        }
        return Edge(radius: radius * scale(fields), outer: outer / Double(max(outerCount, 1)),
                    inner: inner / Double(max(innerCount, 1)))
    }

    static func distance(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        let d = a - b
        return (d * d).sum().squareRoot()
    }

    /// A dab's spread and drying, sampled every `interval` seconds up to `until`.
    public struct Drying {
        /// The dab's radius when it was released, canvas px.
        public var releaseRadius: Float
        /// The largest wet radius seen, canvas px.
        public var maxWetRadius: Float
        public var spread: Float { maxWetRadius / releaseRadius }
        /// Peak of total water, and when standing water was all gone and total water fell under 2% of the peak.
        public var peakWater: Double
        public var standingGone: Double?
        public var under2Percent: Double?
        /// Smallest total water and smallest single value of standing water seen (never negative).
        public var minimumWater: Float
        public var samples: [(time: Double, water: Double, standing: Double, wetRadius: Float)]
    }

    public static func drying(_ scene: Scene, session: OffscreenSession, hold: Double, interval: Double = 0.25,
                              until: Double = 20) throws -> Drying {
        let times = stride(from: interval, through: until + 1e-9, by: interval).map { $0 }
        var result = Drying(releaseRadius: session.material.dropRadius(heldTime: Float(hold)) * Float(OffscreenSession.canvas.shortSide),
                            maxWetRadius: 0, peakWater: 0, minimumWater: 0, samples: [])
        try SceneMeasures.play(scene, on: session, times: times) { time, session in
            guard let fields = try session.surfaceFields(pigments: false) else { return }
            let water = fields.totalWater
            let standing = fields.water.reduce(0.0) { $0 + Double($1) }
            let radius = wetRadius(fields)
            result.minimumWater = min(result.minimumWater, fields.water.min() ?? 0, fields.damp.min() ?? 0)
            result.samples.append((time, water, standing, radius))
            result.maxWetRadius = max(result.maxWetRadius, radius)
            result.peakWater = max(result.peakWater, water)
            if time > hold, result.standingGone == nil, standing == 0 { result.standingGone = time }
            if time > hold, result.under2Percent == nil, water < 0.02 * result.peakWater { result.under2Percent = time }
        }
        return result
    }
}

// MARK: - Look (step 3.16)

extension PaperMeasures {
    /// A field on the surface grid, cropped to a region, with canvas px per cell.
    public struct Grid {
        public var width: Int
        public var height: Int
        public var values: [Float]
        public var scale: Float

        func at(_ x: Int, _ y: Int) -> Float {
            guard x >= 0, y >= 0, x < width, y < height else { return 0 }
            return values[y * width + x]
        }
    }

    /// Settled pigment of every slot (or one `slot`), cropped to the cells above `pigmentThreshold`
    /// with a margin.
    public static func settled(_ fields: OffscreenSession.SurfaceFields, slot: Int? = nil, inWater: Bool = false,
                               margin: Int = 8) -> Grid {
        let width = fields.width, height = fields.height
        var total = [Float](repeating: 0, count: width * height)
        var minX = width, minY = height, maxX = -1, maxY = -1
        for index in 0..<(width * height) {
            var value: Float = 0
            for s in 0..<4 where slot == nil || slot == s {
                value += fields.deposit[index * 4 + s] + (inWater ? fields.pigment[index * 4 + s] : 0)
            }
            total[index] = value
            if value > pigmentThreshold {
                let x = index % width, y = index / width
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return Grid(width: 0, height: 0, values: [], scale: scale(fields)) }
        minX = max(minX - margin, 0); minY = max(minY - margin, 0)
        maxX = min(maxX + margin, width - 1); maxY = min(maxY + margin, height - 1)
        let w = maxX - minX + 1, h = maxY - minY + 1
        var values = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w { values[y * w + x] = total[(y + minY) * width + x + minX] }
        }
        return Grid(width: w, height: h, values: values, scale: scale(fields))
    }

    /// The level that outlines a dried wash: a fifth of the mean of its pigment.
    public static func outlineLevel(_ grid: Grid) -> Float {
        let inside = grid.values.filter { $0 > pigmentThreshold }
        return 0.2 * inside.reduce(0, +) / Float(max(inside.count, 1))
    }

    /// Length of the contour at `level` (marching squares, linear interpolation), and the area above
    /// it, in canvas px and px².
    public static func contour(_ grid: Grid, level: Float) -> (length: Float, area: Float) {
        var length: Float = 0
        var count = 0
        for v in grid.values where v > level { count += 1 }
        for y in -1..<grid.height {
            for x in -1..<grid.width {
                let a = grid.at(x, y), b = grid.at(x + 1, y), c = grid.at(x + 1, y + 1), d = grid.at(x, y + 1)
                var points: [SIMD2<Float>] = []
                func edge(_ p: Float, _ q: Float, _ from: SIMD2<Float>, _ to: SIMD2<Float>) {
                    guard (p > level) != (q > level) else { return }
                    let t = (level - p) / (q - p)
                    points.append(from + (to - from) * t)
                }
                edge(a, b, SIMD2(0, 0), SIMD2(1, 0))
                edge(b, c, SIMD2(1, 0), SIMD2(1, 1))
                edge(c, d, SIMD2(1, 1), SIMD2(0, 1))
                edge(d, a, SIMD2(0, 1), SIMD2(0, 0))
                if points.count == 2 {
                    length += distance(points[0], points[1])
                } else if points.count == 4 {
                    length += distance(points[0], points[1]) + distance(points[2], points[3])
                }
            }
        }
        return (length * grid.scale, Float(count) * grid.scale * grid.scale)
    }

    /// Perimeter of a dried wash divided by that of a circle of the same area (1 for a perfect circle).
    public static func irregularity(_ grid: Grid) -> Float {
        let outline = contour(grid, level: outlineLevel(grid))
        return outline.length / (2 * (Float.pi * outline.area).squareRoot())
    }

    /// Perimeter of a dried horizontal stroke divided by that of a stadium (a smooth stroke) of the
    /// same length and area.
    public static func strokeIrregularity(_ grid: Grid) -> Float {
        let level = outlineLevel(grid)
        let outline = contour(grid, level: level)
        var minX = grid.width, maxX = 0
        for y in 0..<grid.height {
            for x in 0..<grid.width where grid.values[y * grid.width + x] > level {
                minX = min(minX, x); maxX = max(maxX, x)
            }
        }
        let length = Float(maxX - minX + 1) * grid.scale, area = outline.area
        // A stadium of overall length L and end radius r has area 2 r L - (4 - π) r².
        let k = 4 - Float.pi
        let r = (2 * length - (4 * length * length - 4 * k * area).squareRoot()) / (2 * k)
        let perimeter = 2 * (length - 2 * r) + 2 * .pi * r
        return outline.length / perimeter
    }

    /// Distance of each cell above `level` to the nearest cell below it, in cells (chamfer 3-4).
    static func edgeDistance(_ grid: Grid, level: Float) -> [Float] {
        let w = grid.width, h = grid.height
        var d = grid.values.map { $0 > level ? Float.infinity : 0 }
        func relax(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int, _ cost: Float) {
            let nx = x + dx, ny = y + dy
            let other = (nx < 0 || ny < 0 || nx >= w || ny >= h) ? 0 : d[ny * w + nx]
            d[y * w + x] = min(d[y * w + x], other + cost)
        }
        for y in 0..<h {
            for x in 0..<w where d[y * w + x] > 0 {
                relax(x, y, -1, 0, 1); relax(x, y, 0, -1, 1); relax(x, y, -1, -1, 1.4142); relax(x, y, 1, -1, 1.4142)
            }
        }
        for y in stride(from: h - 1, through: 0, by: -1) {
            for x in stride(from: w - 1, through: 0, by: -1) where d[y * w + x] > 0 {
                relax(x, y, 1, 0, 1); relax(x, y, 0, 1, 1); relax(x, y, 1, 1, 1.4142); relax(x, y, -1, 1, 1.4142)
            }
        }
        return d
    }

    /// The rim of a dried wash: density against distance in from its edge.
    public struct Rim {
        /// Mean density deeper than half the wash's radius.
        public var interior: Double
        /// The highest density within 40 px of the edge, and how far in it is (px).
        public var peak: Double
        public var peakDepth: Float
        /// From the edge inward until the density falls to the interior plus 10% of the rim excess, px.
        public var band: Float
        /// Mean density over the band, against the interior.
        public var ratio: Double
        /// Density per 1-cell step in from the edge.
        public var profile: [Double]
    }

    public static func rim(_ grid: Grid) -> Rim {
        let level = outlineLevel(grid)
        let depth = edgeDistance(grid, level: level)
        let radius = (Float(grid.values.filter { $0 > level }.count) / .pi).squareRoot()
        let bins = Int(radius) + 1
        var sums = [Double](repeating: 0, count: bins), counts = [Int](repeating: 0, count: bins)
        var interior = 0.0, interiorCount = 0
        for index in grid.values.indices where depth[index] > 0 && depth[index].isFinite {
            let bin = min(Int(depth[index] - 0.5), bins - 1)
            sums[bin] += Double(grid.values[index]); counts[bin] += 1
            if depth[index] > 0.5 * radius { interior += Double(grid.values[index]); interiorCount += 1 }
        }
        let profile = zip(sums, counts).map { $1 > 0 ? $0 / Double($1) : 0 }
        interior /= Double(max(interiorCount, 1))
        let reach = min(Int(40 / grid.scale), profile.count - 1)
        var peakBin = 0
        for bin in 0...max(reach, 0) where profile[bin] > profile[peakBin] { peakBin = bin }
        let peak = profile[peakBin]
        let floor = interior + 0.1 * (peak - interior)
        var end = peakBin
        while end + 1 < profile.count, profile[end + 1] > floor { end += 1 }
        let bandMean = profile[0...end].reduce(0, +) / Double(end + 1)
        return Rim(interior: interior, peak: peak, peakDepth: (Float(peakBin) + 0.5) * grid.scale,
                   band: Float(end + 1) * grid.scale, ratio: interior > 0 ? bandMean / interior : 0, profile: profile)
    }

    /// High-frequency energy inside the inner half of a dried wash: mean squared Laplacian of the
    /// settled pigment over its mean squared.
    public static func interiorNoise(_ grid: Grid) -> Double {
        let level = outlineLevel(grid)
        let w = grid.width
        var count = 0.0, sumX = 0.0, sumY = 0.0
        for index in grid.values.indices where grid.values[index] > level {
            count += 1; sumX += Double(index % w); sumY += Double(index / w)
        }
        let centre = SIMD2(Float(sumX / count), Float(sumY / count))
        let radius = Float((count / .pi).squareRoot())
        var energy = 0.0, mean = 0.0, n = 0.0
        for y in 1..<(grid.height - 1) {
            for x in 1..<(w - 1) where distance(SIMD2(Float(x), Float(y)), centre) < 0.5 * radius {
                let v = grid.values[y * w + x]
                let laplacian = grid.values[y * w + x - 1] + grid.values[y * w + x + 1] + grid.values[(y - 1) * w + x]
                    + grid.values[(y + 1) * w + x] - 4 * v
                energy += Double(laplacian * laplacian); mean += Double(v); n += 1
            }
        }
        mean /= max(n, 1)
        return mean > 0 ? energy / n / (mean * mean) : 0
    }

    /// Mean optical density (base 10, mean of the three channels) of the settled pigment inside the
    /// inner half of a dried wash.
    public static func innerOpticalDensity(_ fields: OffscreenSession.SurfaceFields, inks: [InkSlot]) -> Double {
        let grid = settled(fields)
        let edge = PaperMeasures.edge(fields)
        _ = grid
        var sum = 0.0, n = 0.0
        let width = fields.width
        // Centre and radius as in `edge`: the pigment's centre of mass and its equivalent circle.
        var total = 0.0, sx = 0.0, sy = 0.0
        for index in 0..<(width * fields.height) {
            let v = (0..<4).reduce(Float(0)) { $0 + fields.deposit[index * 4 + $1] }
            guard v > pigmentThreshold else { continue }
            total += Double(v); sx += Double(v) * Double(index % width); sy += Double(v) * Double(index / width)
        }
        let centre = SIMD2(Float(sx / total), Float(sy / total))
        let radius = edge.radius / scale(fields)
        let k = inks.prefix(3).map { $0.absorption }
        for index in 0..<(width * fields.height) {
            let p = SIMD2(Float(index % width), Float(index / width))
            guard distance(p, centre) < 0.5 * radius else { continue }
            var absorbance = SIMD3<Float>(repeating: 0)
            for slot in 0..<3 { absorbance += fields.deposit[index * 4 + slot] * k[slot] }
            sum += Double((absorbance.x + absorbance.y + absorbance.z) / 3 / Float(M_LN10)); n += 1
        }
        return sum / max(n, 1)
    }

    /// A cloud of one ink (in water and settled), over the whole surface: its total, the radius
    /// holding 90% of it around its centre, and its edge's 10% to 90% width (azimuthal mean
    /// profile), both in canvas px.
    public struct Cloud {
        public var total: Double
        public var radius90: Float
        public var softness: Float
    }

    public static func cloud(_ fields: OffscreenSession.SurfaceFields, slot: Int) -> Cloud {
        let width = fields.width, height = fields.height
        var total = 0.0, sx = 0.0, sy = 0.0
        for index in 0..<(width * height) {
            let v = Double(fields.deposit[index * 4 + slot] + fields.pigment[index * 4 + slot])
            guard v != 0 else { continue }
            total += v; sx += v * (Double(index % width) + 0.5); sy += v * (Double(index / width) + 0.5)
        }
        guard total > 0 else { return Cloud(total: 0, radius90: 0, softness: 0) }
        let centre = SIMD2(sx / total, sy / total)
        let rings = Int((Double(width * width + height * height)).squareRoot()) + 2
        var sums = [Double](repeating: 0, count: rings), counts = [Double](repeating: 0, count: rings)
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                let d = ((Double(x) + 0.5 - centre.x) * (Double(x) + 0.5 - centre.x)
                         + (Double(y) + 0.5 - centre.y) * (Double(y) + 0.5 - centre.y)).squareRoot()
                let ring = Int(d)
                sums[ring] += Double(fields.deposit[index * 4 + slot] + fields.pigment[index * 4 + slot])
                counts[ring] += 1
            }
        }
        var running = 0.0, r90: Float = 0
        for ring in 0..<rings {
            running += sums[ring]
            if running >= 0.9 * total {
                // Within the ring, linearly.
                let before = running - sums[ring]
                r90 = Float(ring) + Float((0.9 * total - before) / max(sums[ring], 1e-12))
                break
            }
        }
        let profile = zip(sums, counts).map { $1 > 0 ? $0 / $1 : 0 }
        let top = profile.max() ?? 0
        let peakRing = profile.firstIndex(of: top) ?? 0
        func outward(_ level: Double) -> Float {
            var ring = peakRing
            while ring + 1 < profile.count, profile[ring + 1] > level { ring += 1 }
            let a = profile[ring], b = ring + 1 < profile.count ? profile[ring + 1] : 0
            return Float(ring) + Float(a > b ? (a - level) / (a - b) : 0)
        }
        let scale = scale(fields)
        return Cloud(total: total, radius90: r90 * scale, softness: (outward(0.1 * top) - outward(0.9 * top)) * scale)
    }


    /// Angular variation of settled pigment on a ring at `fraction` of a dried wash's radius (step
    /// 3.17): the standard deviation of 360 bilinear samples over their mean. Around the pigment's
    /// centre of mass; the radius is that of a circle of the wash's area.
    public static func angularVariation(_ grid: Grid, at fraction: Float = 0.3) -> Double {
        let level = outlineLevel(grid)
        let w = grid.width
        var count = 0.0, sx = 0.0, sy = 0.0, mass = 0.0
        for index in grid.values.indices where grid.values[index] > level {
            let v = Double(grid.values[index])
            count += 1; mass += v
            sx += v * (Double(index % w) + 0.5); sy += v * (Double(index / w) + 0.5)
        }
        let centre = SIMD2(Float(sx / mass), Float(sy / mass))
        let radius = Float((count / .pi).squareRoot()) * fraction
        func sample(_ p: SIMD2<Float>) -> Float {
            let q = p - 0.5
            let x0 = Int(q.x.rounded(.down)), y0 = Int(q.y.rounded(.down))
            let fx = q.x - Float(x0), fy = q.y - Float(y0)
            let top = grid.at(x0, y0) * (1 - fx) + grid.at(x0 + 1, y0) * fx
            let bottom = grid.at(x0, y0 + 1) * (1 - fx) + grid.at(x0 + 1, y0 + 1) * fx
            return top * (1 - fy) + bottom * fy
        }
        let samples = (0..<360).map { degree -> Double in
            let angle = Float(degree) * .pi / 180
            return Double(sample(centre + radius * SIMD2(cos(angle), sin(angle))))
        }
        let mean = samples.reduce(0, +) / 360
        let deviation = (samples.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / 360).squareRoot()
        return mean > 0 ? deviation / mean : 0
    }
}

// MARK: - Edge by direction (step 3.22)

extension PaperMeasures {
    /// The outline's irregularity on the left and right quarters of a wash and on its top and
    /// bottom quarters (seen from its centre): each half's contour length over half the perimeter
    /// of a circle of the wash's area.
    public static func directionalIrregularity(_ grid: Grid) -> (sides: Float, ends: Float) {
        let level = outlineLevel(grid)
        var centre = SIMD2<Float>.zero, count: Float = 0
        for y in 0..<grid.height {
            for x in 0..<grid.width where grid.values[y * grid.width + x] > level {
                centre += SIMD2(Float(x), Float(y)) + 0.5; count += 1
            }
        }
        centre /= max(count, 1)
        var sides: Float = 0, ends: Float = 0
        for y in -1..<grid.height {
            for x in -1..<grid.width {
                let a = grid.at(x, y), b = grid.at(x + 1, y), c = grid.at(x + 1, y + 1), d = grid.at(x, y + 1)
                var points: [SIMD2<Float>] = []
                func edge(_ p: Float, _ q: Float, _ from: SIMD2<Float>, _ to: SIMD2<Float>) {
                    guard (p > level) != (q > level) else { return }
                    let t = (level - p) / (q - p)
                    points.append(SIMD2(Float(x), Float(y)) + 0.5 + from + (to - from) * t)
                }
                edge(a, b, SIMD2(0, 0), SIMD2(1, 0))
                edge(b, c, SIMD2(1, 0), SIMD2(1, 1))
                edge(c, d, SIMD2(1, 1), SIMD2(0, 1))
                edge(d, a, SIMD2(0, 1), SIMD2(0, 0))
                for pair in stride(from: 0, to: points.count - 1, by: 2) {
                    let length = distance(points[pair], points[pair + 1])
                    let offset = (points[pair] + points[pair + 1]) / 2 - centre
                    if abs(offset.x) > abs(offset.y) { sides += length } else { ends += length }
                }
            }
        }
        let half = (Float.pi * count).squareRoot()   // half a circle's perimeter, in cells
        return (sides / half, ends / half)
    }
}

// MARK: - Granulation (step 3.22)

extension PaperMeasures {
    /// Over the inner 60% (by radius) of the wash of `slot` around `centre` (canvas px): the
    /// correlation between its settled pigment and the paper's valley depth (1 - height).
    public static func granulation(_ fields: OffscreenSession.SurfaceFields, heights: [Float], slot: Int,
                                   centre: SIMD2<Float>, radius: Float) -> Double {
        let s = 1 / scale(fields)   // cells per canvas px
        let cx = centre.x * s, cy = centre.y * s, r = 0.6 * radius * s
        var xs: [Double] = [], ys: [Double] = []
        for y in max(Int(cy - r), 0)...min(Int(cy + r), fields.height - 1) {
            for x in max(Int(cx - r), 0)...min(Int(cx + r), fields.width - 1) {
                let dx = Float(x) + 0.5 - cx, dy = Float(y) + 0.5 - cy
                guard dx * dx + dy * dy <= r * r else { continue }
                let index = y * fields.width + x
                xs.append(Double(fields.deposit[index * 4 + slot]))
                ys.append(Double(1 - heights[index]))
            }
        }
        let n = Double(xs.count)
        let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for (a, b) in zip(xs, ys) { sxy += (a - mx) * (b - my); sxx += (a - mx) * (a - mx); syy += (b - my) * (b - my) }
        return sxy / max((sxx * syy).squareRoot(), 1e-12)
    }
}

// MARK: - Backruns (step 3.23)

extension PaperMeasures {
    public struct Bloom {
        /// Mean settled pigment inside the bloom (over 12 px from its outline) and on its edge band
        /// (the bloom's outer 8 px), each over the wash's just outside it (8 to 30 px out).
        public var inside: Double
        public var edge: Double
        /// The bloom's outline over a circle of its area.
        public var outline: Float
        public var area: Float
    }

    /// The bloom: `reached` marks the cells the new water reached; `fields` the dried result.
    public static func bloom(_ fields: OffscreenSession.SurfaceFields, reached: [Bool], slot: Int = 0) -> Bloom {
        let w = fields.width, h = fields.height, px = scale(fields)
        let mask = Grid(width: w, height: h, values: reached.map { $0 ? 1 : 0 }, scale: px)
        let outside = Grid(width: w, height: h, values: reached.map { $0 ? 0 : 1 }, scale: px)
        let inDistance = edgeDistance(mask, level: 0.5)      // cells to the outline, inside
        let outDistance = edgeDistance(outside, level: 0.5)  // cells to the bloom, outside
        let washLevel = outlineLevel(settled(fields, slot: slot))
        var sums = [0.0, 0.0, 0.0], counts = [0.0, 0.0, 0.0]
        for index in 0..<(w * h) {
            let value = Double(fields.deposit[index * 4 + slot])
            if reached[index] {
                let d = inDistance[index] * px
                if d > 12 { sums[0] += value; counts[0] += 1 } else if d <= 8 { sums[1] += value; counts[1] += 1 }
            } else {
                let d = outDistance[index] * px
                if d >= 8, d <= 30, value > Double(washLevel) { sums[2] += value; counts[2] += 1 }
            }
        }
        let mean = (0..<3).map { sums[$0] / max(counts[$0], 1) }
        let contourLine = contour(mask, level: 0.5)
        return Bloom(inside: mean[0] / max(mean[2], 1e-12), edge: mean[1] / max(mean[2], 1e-12),
                     outline: contourLine.length / (2 * (Float.pi * contourLine.area).squareRoot()), area: contourLine.area)
    }

    // MARK: - Rice paper (step 3.25)

    /// A dried mark on rice paper: its outline against a circle's of the same area, the share of
    /// that outline within `reach` canvas px of a fibre, and the share of all the paper around it
    /// that is (what the outline would show if it ignored the fibres).
    public struct Feathering {
        public var outline: Float
        public var nearFibre: Float
        public var paperNearFibre: Float
        public var area: Float
    }

    /// A texel counts as fibre where the paper's fibre layer is above this.
    public static let fibreLevel: Float = 0.3

    public static func feathering(_ fields: OffscreenSession.SurfaceFields, fibres: [Float], reach: Float = 3) -> Feathering {
        let width = fields.width, height = fields.height, px = scale(fields)
        var minX = width, minY = height, maxX = -1, maxY = -1
        for index in 0..<(width * height) {
            var value: Float = 0
            for s in 0..<4 { value += fields.deposit[index * 4 + s] }
            if value > pigmentThreshold {
                let x = index % width, y = index / width
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return Feathering(outline: 0, nearFibre: 0, paperNearFibre: 0, area: 0) }
        let margin = 8
        minX = max(minX - margin, 0); minY = max(minY - margin, 0)
        maxX = min(maxX + margin, width - 1); maxY = min(maxY + margin, height - 1)
        let w = maxX - minX + 1, h = maxY - minY + 1
        var values = [Float](repeating: 0, count: w * h)
        var near = [Bool](repeating: false, count: w * h)
        let r = reach / px, cells = Int(r.rounded(.up))
        for y in 0..<h {
            for x in 0..<w {
                let index = (y + minY) * width + x + minX
                for s in 0..<4 { values[y * w + x] += fields.deposit[index * 4 + s] }
                guard fibres[index] > fibreLevel else { continue }
                for dy in -cells...cells {
                    for dx in -cells...cells where Float(dx * dx + dy * dy) <= r * r {
                        let nx = x + dx, ny = y + dy
                        if nx >= 0, ny >= 0, nx < w, ny < h { near[ny * w + nx] = true }
                    }
                }
            }
        }
        let grid = Grid(width: w, height: h, values: values, scale: px)
        let level = outlineLevel(grid)
        var length: Float = 0, nearLength: Float = 0
        for y in -1..<h {
            for x in -1..<w {
                let a = grid.at(x, y), b = grid.at(x + 1, y), c = grid.at(x + 1, y + 1), d = grid.at(x, y + 1)
                var points: [SIMD2<Float>] = []
                func edge(_ p: Float, _ q: Float, _ from: SIMD2<Float>, _ to: SIMD2<Float>) {
                    guard (p > level) != (q > level) else { return }
                    points.append(from + (to - from) * ((level - p) / (q - p)))
                }
                edge(a, b, SIMD2(0, 0), SIMD2(1, 0))
                edge(b, c, SIMD2(1, 0), SIMD2(1, 1))
                edge(c, d, SIMD2(1, 1), SIMD2(0, 1))
                edge(d, a, SIMD2(0, 1), SIMD2(0, 0))
                guard points.count >= 2 else { continue }
                for pair in stride(from: 0, to: points.count - 1, by: 2) {
                    let segment = distance(points[pair], points[pair + 1])
                    let mid = SIMD2(Float(x), Float(y)) + 0.5 * (points[pair] + points[pair + 1])
                    let cx = min(max(Int(mid.x.rounded()), 0), w - 1), cy = min(max(Int(mid.y.rounded()), 0), h - 1)
                    length += segment
                    if near[cy * w + cx] { nearLength += segment }
                }
            }
        }
        let area = Float(values.filter { $0 > level }.count) * px * px
        let paperNear = Float(near.filter { $0 }.count) / Float(near.count)
        return Feathering(outline: length * px / (2 * (Float.pi * area).squareRoot()),
                          nearFibre: nearLength / max(length, 1e-6), paperNearFibre: paperNear, area: area)
    }

    /// Area, in canvas px², of the paper the ink has reached (in the water or settled).
    public static func inkedArea(_ fields: OffscreenSession.SurfaceFields) -> Float {
        let px = scale(fields)
        var count = 0
        for index in 0..<(fields.width * fields.height) {
            var value: Float = 0
            for s in 0..<4 { value += fields.deposit[index * 4 + s] + fields.pigment[index * 4 + s] }
            if value > pigmentThreshold { count += 1 }
        }
        return Float(count) * px * px
    }

    /// Cells with standing water.
    public static func standingCells(_ fields: OffscreenSession.SurfaceFields) -> Int {
        fields.water.filter { $0 > 0 }.count
    }

    /// The rice paper dab (step 3.25): inked area at each of `times` (the last the final one),
    /// standing water cells at 3 s and the dried mark's feathering at the last time.
    public struct RiceDab {
        public var areas: [(time: Double, area: Float)]
        public var standingAt3: Int
        public var feathering: Feathering
        /// Wet area (canvas px²) and the deepest standing water at each time, for calibration.
        public var wet: [(area: Float, deepest: Float)] = []
        /// The first time the inked area is at least 90% of its final area.
        public var ninetyPercentTime: Double {
            let final = areas.last?.area ?? 0
            return areas.first { $0.area >= 0.9 * final }?.time ?? .infinity
        }
    }

    public static let riceDabTimes: [Double] = [0.3, 0.5, 0.75, 1.0, 1.25, 1.5, 2, 3, 10]

    public static func riceDab(_ session: OffscreenSession) throws -> RiceDab {
        var areas: [(Double, Float)] = [], standing = -1, wet: [(Float, Float)] = []
        var result = Feathering(outline: 0, nearFibre: 0, paperNearFibre: 0, area: 0)
        try SceneMeasures.play(Scenes.riceDab, on: session, times: riceDabTimes) { time, session in
            guard let fields = try session.surfaceFields(pigments: true) else { return }
            areas.append((time, inkedArea(fields)))
            let px = scale(fields)
            wet.append((Float(fields.water.indices.filter { fields.isWet($0) }.count) * px * px, fields.water.max() ?? 0))
            if time == 3 { standing = standingCells(fields) }
            if time == riceDabTimes.last, let fibres = try session.paperFibres() {
                result = feathering(fields, fibres: fibres)
            }
        }
        return RiceDab(areas: areas, standingAt3: standing, feathering: result, wet: wet)
    }

    // MARK: - Black core and bleed halo (step 3.26)

    /// CIE L*a*b* (D65) of a linear Display P3 colour.
    public static func lab(_ c: SIMD3<Double>) -> SIMD3<Double> {
        let x = 0.4865709 * c.x + 0.2656677 * c.y + 0.1982173 * c.z
        let y = 0.2289746 * c.x + 0.6917385 * c.y + 0.0792869 * c.z
        let z = 0.0451134 * c.y + 1.0439444 * c.z
        func f(_ t: Double) -> Double { t > 0.008856 ? Foundation.pow(t, 1.0 / 3) : 7.787 * t + 16.0 / 116 }
        let fx = f(x / 0.95047), fy = f(y), fz = f(z / 1.08883)
        return SIMD3(116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    /// Median L* along a horizontal stroke's centre line at canvas row `row`, over the middle 80% of
    /// its `length` px centred at `centreX`, from a render at canvas size (one pixel per canvas px).
    /// The centre line is the darkest row within 12 px of `row`, column by column.
    public static func centreLineLightness(_ pixels: [UInt16], width: Int, row: Int, centreX: Float, length: Float) -> Double {
        func lightness(_ x: Int, _ y: Int) -> Double {
            let i = (y * width + x) * 4
            let c = (0..<3).map { max(Double(Float(Float16(bitPattern: pixels[i + $0]))), 0) }
            return lab(SIMD3(c[0], c[1], c[2])).x
        }
        var values: [Double] = []
        for x in Int(centreX - 0.4 * length)..<Int(centreX + 0.4 * length) {
            values.append((row - 12...row + 12).map { lightness(x, $0) }.min()!)
        }
        values.sort()
        return values[values.count / 2]
    }

    /// The halo beside a dried horizontal stroke at its middle: settled pigment across it, averaged
    /// over 40 px along it. The core's density is the median across the brush's middle (±14 px);
    /// its edge the outermost point still at half that; the halo runs from there out to where
    /// density falls below 10% of the core (both sides averaged). Width in canvas px, mean density
    /// as a share of the core's.
    public struct Halo {
        public var width: Float
        public var density: Float
        public var core: Float
    }

    public static func halo(_ fields: OffscreenSession.SurfaceFields, row: Float, x: Float) -> Halo {
        let px = scale(fields)
        let cx = Int(x / px), cy = Int(row / px), reach = Int(120 / px), half = Int(20 / px)
        var profile: [Float] = []
        for y in (cy - reach)...(cy + reach) {
            var sum: Float = 0
            for xx in (cx - half)...(cx + half) {
                let index = y * fields.width + xx
                for s in 0..<4 { sum += fields.deposit[index * 4 + s] }
            }
            profile.append(sum / Float(2 * half + 1))
        }
        // The core: the median density across the brush's middle (±14 px).
        let middle = Int(14 / px)
        let centreValues = profile[(reach - middle)...(reach + middle)].sorted()
        let core = centreValues[centreValues.count / 2]
        var widths: [Float] = [], means: [Float] = []
        for direction in [-1, 1] {
            // The core's edge: the outermost point at half the core or more; the halo runs from
            // there out to the first point below 10% of the core.
            var edge = reach
            var i = reach
            while i >= 0, i < profile.count {
                if profile[i] >= 0.5 * core { edge = i }
                i += direction
            }
            i = edge + direction
            var sum: Float = 0, n = 0
            while i >= 0, i < profile.count, profile[i] >= 0.1 * core { sum += profile[i]; n += 1; i += direction }
            widths.append(Float(n) * px)
            means.append(n > 0 ? sum / Float(n) / core : 0)
        }
        return Halo(width: (widths[0] + widths[1]) / 2, density: (means[0] + means[1]) / 2, core: core)
    }

    /// The `halo` scene dried (step 3.26): the centre-line L* and the halo of each stroke.
    public static func riceHalo(_ session: OffscreenSession) throws -> (lightness: [Double], halos: [Halo]) {
        var lightness: [Double] = [], halos: [Halo] = []
        let canvas = OffscreenSession.canvas
        try SceneMeasures.play(Scenes.halo, on: session, times: [15]) { _, session in
            guard let fields = try session.surfaceFields(pigments: true) else { return }
            let pixels = try session.render(width: canvas.width, height: canvas.height)
            for row in Scenes.haloRows {
                lightness.append(centreLineLightness(pixels, width: canvas.width, row: Int(row),
                                                     centreX: Scenes.centre.x, length: Scenes.haloLength))
                halos.append(halo(fields, row: row, x: Scenes.centre.x))
            }
        }
        return (lightness, halos)
    }
}
