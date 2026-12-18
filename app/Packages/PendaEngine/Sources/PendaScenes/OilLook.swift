import Foundation
import PendaEngine
import simd

/// How oil on water looks (step 3.42), from the final picture at full canvas size and the oil
/// fraction. Each drop is a region with φ ≥ 0.5 on the dye grid; its cells are measured at their
/// centres in the picture. Depth into a drop is d, the distance to the nearest water cell, and D is
/// its largest d: for a round drop of radius R, d = R − r, so "the inner 50% radius" is d ≥ D/2 and
/// "the outer 20% ring" d ≤ D/5. This holds for drops of any shape.
public enum OilLook {
    public struct Drop {
        public var centre: SIMD2<Float>
        /// Equivalent radius, canvas px.
        public var radius: Float
        /// Mean CIELAB chroma of the inner 50% over the outer 20% ring.
        public var chromaRatio: Float
        /// Mean chroma of the densest part (d ≥ ¾ D) over the chroma of the oil's own colour.
        public var chromaOfColour: Float
        /// The brightest rim pixels (98th percentile of luminance within 3 px of the edge) over the
        /// mean luminance of the tray 4 to 12 px outside.
        public var rimRatio: Float
        /// Lightness (L*) SD inside the lens (d ≥ D/5), with its mean at each depth removed, over
        /// the tray's outside (6 px to 6 px + max(D, 14 px) out), with its mean at each distance removed.
        public var seeThrough: Float
        /// Mean refraction offset at half the radius (d = D/2), canvas px.
        public var offsetAtHalf: Float
    }

    /// Linear Display P3 to CIE XYZ (D65).
    static func xyz(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(0.4865709 * c.x + 0.2656677 * c.y + 0.1982173 * c.z,
              0.2289746 * c.x + 0.6917385 * c.y + 0.0792869 * c.z,
              0.0451134 * c.y + 1.0439444 * c.z)
    }

    static func lab(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let v = xyz(c) / SIMD3(0.95047, 1, 1.08883)
        func f(_ t: Float) -> Float { t > 0.008856 ? cbrt(t) : 7.787 * t + 16 / 116 }
        let fx = f(v.x), fy = f(v.y), fz = f(v.z)
        return SIMD3(116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    static func chroma(_ c: SIMD3<Float>) -> Float {
        let l = lab(c)
        return (l.y * l.y + l.z * l.z).squareRoot()
    }

    static func luminance(_ c: SIMD3<Float>) -> Float { xyz(c).y }

    static func deviation(_ values: [(bin: Int, value: Float)]) -> Float {
        var sums: [Int: (Float, Int)] = [:]
        for (bin, value) in values { sums[bin, default: (0, 0)].0 += value; sums[bin, default: (0, 0)].1 += 1 }
        var total: Float = 0
        for (bin, value) in values {
            let mean = sums[bin]!.0 / Float(sums[bin]!.1)
            total += (value - mean) * (value - mean)
        }
        return (total / Float(max(values.count, 1))).squareRoot()
    }

    /// Measures every drop of at least `OilMeasures.minimumDropRadius` on `session` as it is now.
    public static func measure(_ session: OffscreenSession) throws -> [Drop] {
        let canvas = OffscreenSession.canvas
        let pixels = try session.render(width: canvas.width, height: canvas.height)
        guard let lens = try session.oilLens() else { return [] }
        let field = try session.inkTotal()
        let slots = (0..<4).map { try? session.inkField(slot: $0) }
        let w = field.width, h = field.height, phi = field.density
        let scale = Float(canvas.width) / Float(w)
        func colour(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let px = min(Int((Float(x) + 0.5) * scale), canvas.width - 1), py = min(Int((Float(y) + 0.5) * scale), canvas.height - 1)
            let i = (py * canvas.width + px) * 4
            return SIMD3((0..<3).map { Float(Float16(bitPattern: pixels[i + $0])) })
        }

        // Regions, and the distance (cells) inside to water and outside to the nearest region,
        // with that region's label: a two-pass chamfer (1, √2).
        var label = [Int32](repeating: -1, count: w * h)
        var regions: [[Int]] = []
        var stack: [Int] = []
        for start in 0..<(w * h) where phi[start] >= 0.5 && label[start] < 0 {
            let id = Int32(regions.count)
            var cells: [Int] = []
            label[start] = id
            stack.append(start)
            while let index = stack.popLast() {
                cells.append(index)
                let x = index % w, y = index / w
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
                    let n = ny * w + nx
                    if phi[n] >= 0.5 && label[n] < 0 { label[n] = id; stack.append(n) }
                }
            }
            regions.append(cells)
        }
        let far = Float(1e9)
        var inside = phi.map { $0 >= 0.5 ? far : 0 }
        var outside = phi.map { $0 >= 0.5 ? 0 : far }
        var nearest = label
        let neighbours: [(Int, Int, Float)] = [(-1, 0, 1), (0, -1, 1), (-1, -1, 1.4142), (1, -1, 1.4142)]
        for pass in 0..<2 {
            let ys = pass == 0 ? Array(0..<h) : Array((0..<h).reversed())
            let xs = pass == 0 ? Array(0..<w) : Array((0..<w).reversed())
            let sign = pass == 0 ? 1 : -1
            for y in ys {
                for x in xs {
                    let i = y * w + x
                    for (dx, dy, cost) in neighbours {
                        let nx = x + dx * sign, ny = y + dy * sign
                        guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                        let n = ny * w + nx
                        if inside[n] + cost < inside[i] { inside[i] = inside[n] + cost }
                        if outside[n] + cost < outside[i] { outside[i] = outside[n] + cost; nearest[i] = nearest[n] }
                    }
                }
            }
        }

        func lensSlope(_ x: Int, _ y: Int) -> Float {
            // Lens height at a dye cell's centre (bilinear), its slope per canvas px.
            let cell = Float(canvas.width) / Float(lens.width)
            func height(_ p: SIMD2<Float>) -> Float {
                let q = p / cell - 0.5
                let x0 = max(min(Int(floor(q.x)), lens.width - 2), 0), y0 = max(min(Int(floor(q.y)), lens.height - 2), 0)
                let f = SIMD2(min(max(q.x - Float(x0), 0), 1), min(max(q.y - Float(y0), 0), 1))
                let a = lens.heights[y0 * lens.width + x0], b = lens.heights[y0 * lens.width + x0 + 1]
                let c = lens.heights[(y0 + 1) * lens.width + x0], d = lens.heights[(y0 + 1) * lens.width + x0 + 1]
                return (a * (1 - f.x) + b * f.x) * (1 - f.y) + (c * (1 - f.x) + d * f.x) * f.y
            }
            let p = (SIMD2(Float(x), Float(y)) + 0.5) * scale
            let gx = height(p + SIMD2(cell, 0)) - height(p - SIMD2(cell, 0))
            let gy = height(p + SIMD2(0, cell)) - height(p - SIMD2(0, cell))
            return (gx * gx + gy * gy).squareRoot() / (2 * cell)
        }

        var drops: [Drop] = []
        for (id, cells) in regions.enumerated() {
            let radius = (Float(cells.count) / .pi).squareRoot() * scale
            guard radius >= OilMeasures.minimumDropRadius else { continue }
            let depth = cells.map { inside[$0] }
            let deepest = depth.max() ?? 1
            var inner: [Float] = [], outer: [Float] = [], dense: [Float] = [], half: [Float] = []
            var lightness: [(bin: Int, value: Float)] = []
            var shares = SIMD4<Float>(repeating: 0)
            var sum = SIMD2<Float>(0, 0)
            for (k, index) in cells.enumerated() {
                let x = index % w, y = index / w, d = depth[k]
                let c = colour(x, y)
                let chroma = Self.chroma(c)
                if d >= 0.5 * deepest { inner.append(chroma) }
                if d <= 0.2 * deepest { outer.append(chroma) }
                if d >= 0.75 * deepest { dense.append(chroma) }
                if abs(d - 0.5 * deepest) < 0.5 { half.append(lensSlope(x, y) * lens.offsetPerSlope) }
                if d >= 0.2 * deepest { lightness.append((Int(d), lab(c).x)) }
                for slot in 0..<4 { shares[slot] += slots[slot]?.density[index] ?? 0 }
                sum += SIMD2(Float(x), Float(y))
            }
            let oil = lens.colours.indices.reduce(SIMD3<Float>(repeating: 0)) { $0 + lens.colours[$1] * shares[$1] } / max(shares.sum(), 1e-6)
            // Around the drop: its rim band and the tray beyond.
            let xs = cells.map { $0 % w }, ys = cells.map { $0 / w }
            let reach = Int(max(deepest, 14 / scale) + 12 / scale) + 2
            var rim: [Float] = [], tray: [Float] = []
            var trayLightness: [(bin: Int, value: Float)] = []
            let ringOuter = 6 / scale + max(deepest, 14 / scale)
            for y in max(ys.min()! - reach, 0)...min(ys.max()! + reach, h - 1) {
                for x in max(xs.min()! - reach, 0)...min(xs.max()! + reach, w - 1) {
                    let i = y * w + x
                    let mine = label[i] == Int32(id) || (label[i] < 0 && nearest[i] == Int32(id))
                    guard mine else { continue }
                    let c = colour(x, y)
                    if label[i] == Int32(id) ? inside[i] <= 3 / scale : outside[i] <= 3 / scale { rim.append(luminance(c)) }
                    if label[i] < 0 && outside[i] >= 4 / scale && outside[i] <= 12 / scale { tray.append(luminance(c)) }
                    if label[i] < 0 && outside[i] >= 6 / scale && outside[i] <= ringOuter { trayLightness.append((Int(outside[i]), lab(c).x)) }
                }
            }
            rim.sort()
            let rimTop = rim.isEmpty ? 0 : rim[min(Int(Float(rim.count) * 0.98), rim.count - 1)]
            let trayMean = tray.reduce(0, +) / Float(max(tray.count, 1))
            func mean(_ v: [Float]) -> Float { v.reduce(0, +) / Float(max(v.count, 1)) }
            drops.append(Drop(centre: sum / Float(cells.count) * scale + scale / 2, radius: radius,
                              chromaRatio: mean(inner) / max(mean(outer), 1e-6),
                              chromaOfColour: mean(dense) / max(chroma(oil), 1e-6),
                              rimRatio: rimTop / max(trayMean, 1e-6),
                              seeThrough: deviation(lightness) / max(deviation(trayLightness), 1e-6),
                              offsetAtHalf: mean(half)))
        }
        return drops.sorted { $0.radius > $1.radius }
    }

    /// Plays the oil scene to 6 s and measures it.
    public static func oil(_ session: OffscreenSession) throws -> [Drop] {
        var drops: [Drop] = []
        try SceneMeasures.play(Scenes.oil, on: session, times: [6]) { _, session in
            drops = try measure(session)
        }
        return drops
    }
}
