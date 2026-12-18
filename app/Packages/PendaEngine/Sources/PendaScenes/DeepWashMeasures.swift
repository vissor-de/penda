import Foundation
import simd
import PendaEngine

/// Measures of dried deep washes (step 3.52), on the `deep-wash` scenes: the picture at canvas
/// resolution under the default light, around each wash.
public enum DeepWashMeasures {
    public struct Wash {
        /// The wash's outer radius (px): where its mean radial profile is half way from its middle to
        /// the paper.
        public var radius: Double = 0
        /// The 4th angular harmonic of the inner fronts' directions (edge pixels more than 25 px
        /// inside the outer edge, weighted by their gradient): 0 for no axis preference.
        public var harmonic4: Double = 1
        public var innerEdgePixels = 0
        /// The longest run (px) of inner edge pixels within 2 px of a straight line. (The wash's
        /// own outline, a circle 600 px across, runs about 70 px within 2 px of its chords.)
        public var longestStraight: Double = 0
    }

    public static func measure(on session: OffscreenSession, rice: Bool) throws -> [Wash] {
        var washes: [Wash] = []
        try SceneMeasures.play(Scenes.deepWash(rice: rice), on: session, times: [Scenes.deepWashEnd]) { _, session in
            let canvas = OffscreenSession.canvas
            let picture = try session.render(width: canvas.width, height: canvas.height)
            for centre in Scenes.deepWashCentres(rice: rice) {
                washes.append(wash(picture, centre: centre))
            }
        }
        return washes
    }

    public static func wash(_ picture: [UInt16], centre: SIMD2<Float>) -> Wash {
        var result = Wash()
        let reach = 380
        let side = 2 * reach + 1
        let cx = Int(centre.x), cy = Int(centre.y)
        var lum = [Double](repeating: 0, count: side * side)
        for j in 0..<side {
            for i in 0..<side {
                lum[j * side + i] = PenMeasures.luminance(PenMeasures.pixel(picture, cx - reach + i, cy - reach + j))
            }
        }
        // Smoothed 3 × 3, so the grain's single pixels are not edges.
        var smooth = [Double](repeating: 0, count: side * side)
        for j in 1..<(side - 1) {
            for i in 1..<(side - 1) {
                var sum = 0.0
                for b in -1...1 { for a in -1...1 { sum += lum[(j + b) * side + i + a] } }
                smooth[j * side + i] = sum / 9
            }
        }
        // The outer radius from the mean radial profile.
        var rings = [Double](repeating: 0, count: reach + 1), counts = [Double](repeating: 0, count: reach + 1)
        for j in 0..<side {
            for i in 0..<side {
                let r = Int((Double((i - reach) * (i - reach) + (j - reach) * (j - reach))).squareRoot())
                if r <= reach { rings[r] += lum[j * side + i]; counts[r] += 1 }
            }
        }
        let profile = zip(rings, counts).map { $0 / max($1, 1) }
        let middle = profile[0..<50].reduce(0, +) / 50, paper = profile[(reach - 20)...].reduce(0, +) / 21
        let half = 0.5 * (middle + paper)
        result.radius = Double((50..<reach).first { profile[$0] >= half } ?? reach)
        // Edges: Sobel on the smoothed picture; edge pixels are local maxima along their gradient
        // with a magnitude over 4× the wash's median.
        var gx = [Double](repeating: 0, count: side * side), gy = gx, mag = gx
        for j in 2..<(side - 2) {
            for i in 2..<(side - 2) {
                func s(_ a: Int, _ b: Int) -> Double { smooth[(j + b) * side + i + a] }
                let x = (s(1, -1) + 2 * s(1, 0) + s(1, 1)) - (s(-1, -1) + 2 * s(-1, 0) + s(-1, 1))
                let y = (s(-1, 1) + 2 * s(0, 1) + s(1, 1)) - (s(-1, -1) + 2 * s(0, -1) + s(1, -1))
                gx[j * side + i] = x; gy[j * side + i] = y; mag[j * side + i] = (x * x + y * y).squareRoot()
            }
        }
        var insideMags: [Double] = []
        for j in stride(from: 0, to: side, by: 3) {
            for i in stride(from: 0, to: side, by: 3) {
                let r = Double((i - reach) * (i - reach) + (j - reach) * (j - reach)).squareRoot()
                if r < result.radius - 25 { insideMags.append(mag[j * side + i]) }
            }
        }
        let threshold = 4 * (insideMags.sorted().dropFirst(insideMags.count / 2).first ?? 0)
        var edge = [Bool](repeating: false, count: side * side)
        var sumW = 0.0, sumC = 0.0, sumS = 0.0
        for j in 3..<(side - 3) {
            for i in 3..<(side - 3) {
                let m = mag[j * side + i]
                guard m > threshold, m > 0 else { continue }
                let dx = gx[j * side + i] / m, dy = gy[j * side + i] / m
                let ahead = mag[(j + Int(dy.rounded())) * side + i + Int(dx.rounded())]
                let behind = mag[(j - Int(dy.rounded())) * side + i - Int(dx.rounded())]
                guard m >= ahead, m >= behind else { continue }
                let r = Double((i - reach) * (i - reach) + (j - reach) * (j - reach)).squareRoot()
                guard r < result.radius + 15 else { continue }
                edge[j * side + i] = true
                if r < result.radius - 25 {
                    let angle = atan2(dy, dx)
                    sumW += m; sumC += m * cos(4 * angle); sumS += m * sin(4 * angle)
                    result.innerEdgePixels += 1
                }
            }
        }
        result.harmonic4 = sumW > 0 ? (sumC * sumC + sumS * sumS).squareRoot() / sumW : 0
        // Straight runs: from each edge pixel along its tangent both ways, as long as an edge pixel
        // lies within 2 px across at every 1 px step.
        func isEdge(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < side && y < side && edge[y * side + x] }
        var longest = 0.0
        for j in stride(from: 3, to: side - 3, by: 1) {
            for i in stride(from: 3, to: side - 3, by: 1) where edge[j * side + i]
                && Double((i - reach) * (i - reach) + (j - reach) * (j - reach)).squareRoot() < result.radius - 25 {
                let m = mag[j * side + i]
                let tangent = SIMD2(-gy[j * side + i] / m, gx[j * side + i] / m)
                let normal = SIMD2(tangent.y, -tangent.x)
                func covered(_ t: Double) -> Bool {
                    let p = SIMD2(Double(i), Double(j)) + tangent * t
                    for k in stride(from: -2.0, through: 2.0, by: 1.0) {
                        let q = p + normal * k
                        if isEdge(Int(q.x.rounded()), Int(q.y.rounded())) { return true }
                    }
                    return false
                }
                var forward = 0.0, back = 0.0
                while forward < 200, covered(forward + 1) { forward += 1 }
                while back < 200, covered(-(back + 1)) { back += 1 }
                longest = max(longest, forward + back)
            }
        }
        result.longestStraight = longest
        return result
    }

    /// The 4th angular harmonic of the drainage surface's (the paper's broad height's) gradient directions, weighted by the
    /// gradient's magnitude, over the whole paper (step 3.52): 0 for no axis preference.
    public static func flowHarmonic(on session: OffscreenSession) throws -> Double {
        guard let field = try session.paperFlowHeight() else { return 0 }
        let w = field.width, h = field.height
        var sumW = 0.0, sumC = 0.0, sumS = 0.0
        for y in stride(from: 1, to: h - 1, by: 1) {
            for x in stride(from: 1, to: w - 1, by: 1) {
                func v(_ a: Int, _ b: Int) -> Double { Double(field.heights[(y + b) * w + x + a]) }
                let gx = (v(1, -1) + 2 * v(1, 0) + v(1, 1)) - (v(-1, -1) + 2 * v(-1, 0) + v(-1, 1))
                let gy = (v(-1, 1) + 2 * v(0, 1) + v(1, 1)) - (v(-1, -1) + 2 * v(0, -1) + v(1, -1))
                let m = (gx * gx + gy * gy).squareRoot()
                guard m > 0 else { continue }
                let angle = atan2(gy, gx)
                sumW += m; sumC += m * cos(4 * angle); sumS += m * sin(4 * angle)
            }
        }
        return sumW > 0 ? (sumC * sumC + sumS * sumS).squareRoot() / sumW : 0
    }
}
