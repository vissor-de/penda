import Foundation
import simd
import PendaEngine

/// Measures of the ink pen (step 3.46), read on the surface fields (pigment in the water and
/// settled, every slot) of the `pen` scene at 4 s.
public enum PenMeasures {
    /// One sample across a line: where it is, the peak pigment across it, and the two edges
    /// (canvas px from the path, left negative) where the pigment crosses half the line's peak.
    public struct Cut {
        public var s: Double
        public var peak: Float
        public var centre: Float
        public var left: Float
        public var right: Float
        public var width: Float { right - left }
    }

    /// `count` cuts along `path`, each read out to `reach` px either side every 0.25 px and averaged
    /// over 2 px along the line (`averaged`; single cuts for the edges' roughness). The edges
    /// are at half the line's peak, the highest peak within 3 px along: a line about one surface
    /// cell wide read between cells has a lower, wider peak, and half of its own peak would put its
    /// edges further out; half the line's peak keeps them where they are however it falls.
    public static func cuts(_ fields: OffscreenSession.SurfaceFields, path: (Double) -> SIMD2<Float>, count: Int,
                            reach: Float = 16, range: ClosedRange<Double> = 0...1, averaged: Bool = true) -> [Cut] {
        let step: Float = 0.25
        let n = Int(2 * reach / step) + 1
        struct Profile { var s: Double; var point: SIMD2<Float>; var values: [Float]; var peak: Float; var peakIndex: Int }
        let profiles = (0..<count).map { index -> Profile in
            let s = range.lowerBound + (range.upperBound - range.lowerBound) * (Double(index) + 0.5) / Double(count)
            let point = path(s)
            let ahead = path(min(s + 0.001, 1)), behind = path(max(s - 0.001, 0))
            var direction = ahead - behind
            direction = simd_length(direction) > 0 ? simd_normalize(direction) : SIMD2(1, 0)
            let normal = SIMD2(-direction.y, direction.x)
            // The profile averaged over the sample's own 2 px of the line (five cuts 0.5 px apart).
            let values = (0..<n).map { k -> Float in
                var sum: Float = 0
                for a in averaged ? -2...2 : 0...0 {
                    sum += BrushMeasures.density(fields, at: point + direction * (0.5 * Float(a)) + normal * (-reach + Float(k) * step))
                }
                return sum / (averaged ? 5 : 1)
            }
            let peakIndex = values.indices.max { values[$0] < values[$1] } ?? n / 2
            return Profile(s: s, point: point, values: values, peak: values[peakIndex], peakIndex: peakIndex)
        }
        return profiles.indices.map { index in
            let profile = profiles[index], values = profile.values
            var linePeak = profile.peak
            for other in profiles where simd_distance(other.point, profile.point) <= 3 {
                linePeak = max(linePeak, other.peak)
            }
            let level = min(0.5 * linePeak, profile.peak)
            // Out from the peak to the first crossing on either side.
            var l = profile.peakIndex
            while l > 0, values[l - 1] >= level { l -= 1 }
            var r = profile.peakIndex
            while r < n - 1, values[r + 1] >= level { r += 1 }
            func crossing(_ inside: Int, _ outside: Int) -> Float {
                guard outside >= 0, outside < n else { return -reach + Float(inside) * step }
                let a = values[inside], b = values[outside]
                let t = a != b ? (a - level) / (a - b) : 0
                return -reach + (Float(inside) + t * Float(outside - inside)) * step
            }
            return Cut(s: profile.s, peak: profile.peak, centre: values[n / 2], left: crossing(l, l - 1), right: crossing(r, r + 1))
        }
    }

    static func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    public struct Result {
        // Target A
        public var lightWidth: Float = 0
        public var fullWidth: Float = 0
        public var flex: Float { fullWidth / max(lightWidth, 1e-6) }
        /// The largest change in width between neighbouring 2 px samples of the S stroke (pools left out).
        public var largestStep: Float = 0
        public var steadyMidWidth: Float = 0
        public var fastMidWidth: Float = 0
        public var speedRatio: Float { fastMidWidth / max(steadyMidWidth, 1e-6) }
        /// RMS distance of the S stroke's edges from their own 6 px smoothed course, px.
        public var edgeRMS: Float = 0
        // Target B
        public var startPool: Float = 0
        public var stopPool: Float = 0
        public var startSteady: Float = 0
        public var stopSteady: Float = 0
        public var startPoolRatio: Float { startPool / max(startSteady, 1e-6) }
        public var stopPoolRatio: Float { stopPool / max(stopSteady, 1e-6) }
        /// The run-out stroke: its density at the start, where skipping begins (s of the run), the
        /// density just before against the start, and the coverage of its last 15%.
        public var runStartDensity: Float = 0
        public var skipStart: Double = 1
        public var densityBeforeSkip: Float = 0
        public var endCoverage: Double = 0
        /// The final press: centre density against the lower of the two edge peaks, and the gap
        /// between them, px.
        public var railCentre: Float = 0
        public var railGap: Float = 0
        /// The S stroke's outline against a smooth line's (twice its length plus the round ends), on
        /// watercolour and rice paper.
        public var paperOutline: Float = 0
        public var riceOutline: Float = 0
        public var outlineRatio: Float { riceOutline / max(paperOutline, 1e-6) }
        // Step 3.47, target A: India ink and clean edges (watercolour paper).
        /// CIELAB L* and chroma of the S stroke's centre where the pressure is held at 1.
        public var inkLightness: Double = 100
        public var inkChroma: Double = 100
        /// Its a* and b* (both a little over 0: a warm black).
        public var inkAB = SIMD2<Double>(0, 0)
        /// Ink in the band 3 to 8 px outside the S stroke's half-peak edges against the line's peak.
        public var haloShare: Float = 1
        // Step 3.47, target B: blobs and run-out.
        /// Each end blob's length along the stroke (from its outer tip to where its width is back
        /// within half the excess over the line's) against its width across.
        public var startAspect: Float = 0
        public var stopAspect: Float = 0
        /// The lowest ink on the stroke's axis between each blob's densest point and the line 40 px
        /// in, against the line's ink there (1 or more: no ring).
        public var startDip: Float = 0
        public var stopDip: Float = 0
        /// The run-out region (the skipping part, 8 px either side): its lightest pixel against the
        /// same pixel of the bare paper before the stroke (luminance; 0.02 = 2% lighter).
        public var runOutLighter: Double = 1
    }

    /// The `pen` scene on `paper` and `pen-rice` on `rice`, at 4 s.
    public static func pen(paper: OffscreenSession, rice: OffscreenSession) throws -> Result {
        var result = Result()
        let canvas = OffscreenSession.canvas
        var bare: [UInt16] = []
        try SceneMeasures.play(Scenes.pen(rice: false), on: paper, times: [1, 4]) { time, session in
            // Before the run-out stroke (it starts at 1.35 s): its region is bare paper.
            if time < 2 {
                bare = try session.render(width: canvas.width, height: canvas.height)
                return
            }
            guard let fields = try session.surfaceFields() else { return }
            let picture = try session.render(width: canvas.width, height: canvas.height)
            looks(fields, picture: picture, bare: bare, into: &result)
            measureS(fields, into: &result)
            result.paperOutline = outline(fields)
            // Speed: the fast stroke against the run-out stroke's start, both at mid pressure.
            let fast = cuts(fields, path: Scenes.penFastPath, count: 200, range: 0.1...0.9)
            let steady = cuts(fields, path: Scenes.penRunPath, count: 200, range: 0.05...0.3)
            result.fastMidWidth = median(fast.map(\.width))
            result.steadyMidWidth = median(steady.map(\.width))
            runOut(fields, into: &result)
        }
        try SceneMeasures.play(Scenes.pen(rice: true), on: rice, times: [4]) { _, session in
            guard let fields = try session.surfaceFields() else { return }
            result.riceOutline = outline(fields)
        }
        return result
    }

    /// Flex, smoothness, edges and pools on the S stroke.
    static func measureS(_ fields: OffscreenSession.SurfaceFields, into result: inout Result) {
        let length = Double(Scenes.penSLength)
        // Light and full pressure: where the pressure is held at 0 and at 1 (away from the pools).
        let light = cuts(fields, path: Scenes.penSPath, count: 60, range: (12 / length)...0.14)
            + cuts(fields, path: Scenes.penSPath, count: 60, range: 0.86...(1 - 12 / length))
        let full = cuts(fields, path: Scenes.penSPath, count: 60, range: 0.42...0.58)
        result.lightWidth = median(light.map(\.width))
        result.fullWidth = median(full.map(\.width))
        // Neighbouring 2 px samples, pools left out (12 px at either end).
        let along = cuts(fields, path: Scenes.penSPath, count: Int(Scenes.penSLength / 2),
                         range: (12 / length)...(1 - 12 / length))
        result.largestStep = zip(along, along.dropFirst()).map { abs($1.width - $0.width) }.max() ?? 0
        // Edges every px against their own 6 px running mean.
        let fine = cuts(fields, path: Scenes.penSPath, count: Int(Scenes.penSLength), range: (12 / length)...(1 - 12 / length),
                        averaged: false)
        var squares: Float = 0
        var points = 0
        for edge in [fine.map(\.left), fine.map(\.right)] {
            for index in 3..<(edge.count - 3) {
                let window = edge[(index - 3)...(index + 3)]
                let mean = window.reduce(0, +) / Float(window.count)
                squares += (edge[index] - mean) * (edge[index] - mean)
                points += 1
            }
        }
        result.edgeRMS = (squares / Float(max(points, 1))).squareRoot()
        // Pools: the widest cut within 3 px of either end against the line 15 to 40 px in.
        let start = cuts(fields, path: Scenes.penSPath, count: 7, range: 0...(3 / length))
        let end = cuts(fields, path: Scenes.penSPath, count: 7, range: (1 - 3 / length)...1)
        result.startPool = start.map(\.width).max() ?? 0
        result.stopPool = end.map(\.width).max() ?? 0
        result.startSteady = median(cuts(fields, path: Scenes.penSPath, count: 25, range: (15 / length)...(40 / length)).map(\.width))
        result.stopSteady = median(cuts(fields, path: Scenes.penSPath, count: 25, range: (1 - 40 / length)...(1 - 15 / length)).map(\.width))
    }

    /// The run-out stroke: density, skipping, end coverage and the railroading press.
    static func runOut(_ fields: OffscreenSession.SurfaceFields, into result: inout Result) {
        let run = cuts(fields, path: Scenes.penRunPath, count: Int(Scenes.penRunLength), reach: 8)
        let startDensity = median(run.filter { (0.03...0.15).contains($0.s) }.map(\.peak))
        result.runStartDensity = startDensity
        // Skipping begins at the first px whose peak falls under a quarter of the start's (a gap),
        // past the first tenth.
        let gap = run.first { $0.s > 0.1 && $0.peak < 0.25 * startDensity }
        result.skipStart = gap?.s ?? 1
        let before = run.filter { $0.s >= result.skipStart - 0.04 && $0.s < result.skipStart - 0.005 }.map(\.peak)
        result.densityBeforeSkip = median(before) / max(startDensity, 1e-6)
        // The last 15%: the share of px along it with ink across (peak over a quarter of the start's).
        let last = run.filter { $0.s >= 0.85 }
        result.endCoverage = Double(last.filter { $0.peak >= 0.25 * startDensity }.count) / Double(max(last.count, 1))
        // The press, after its first 15 px (the pressure ramp): the profile across, averaged along.
        let reach: Float = 10, step: Float = 0.25
        let n = Int(2 * reach / step) + 1
        var profile = [Float](repeating: 0, count: n)
        let samples = 100
        for index in 0..<samples {
            let s = 15 / Double(Scenes.penPressLength) + (1 - 15 / Double(Scenes.penPressLength)) * (Double(index) + 0.5) / Double(samples)
            let point = Scenes.penPressPath(min(s, 0.97))
            for k in 0..<n {
                profile[k] += BrushMeasures.density(fields, at: point + SIMD2(0, -reach + Float(k) * step)) / Float(samples)
            }
        }
        let middle = n / 2
        let leftPeak = profile[0..<middle].indices.max { profile[$0] < profile[$1] } ?? 0
        let rightPeak = profile[(middle + 1)...].indices.max { profile[$0] < profile[$1] } ?? n - 1
        let low = profile[leftPeak...rightPeak].min() ?? 0
        result.railCentre = low / max(min(profile[leftPeak], profile[rightPeak]), 1e-6)
        result.railGap = Float(rightPeak - leftPeak) * step
    }

    /// A pixel of a render (canvas size) in linear Display P3.
    static func pixel(_ picture: [UInt16], _ x: Int, _ y: Int) -> SIMD3<Float> {
        let index = (y * OffscreenSession.canvas.width + x) * 4
        return SIMD3(Float(Float16(bitPattern: picture[index])), Float(Float16(bitPattern: picture[index + 1])),
                     Float(Float16(bitPattern: picture[index + 2])))
    }

    static func luminance(_ c: SIMD3<Float>) -> Double {
        Double(0.2289746 * c.x + 0.6917385 * c.y + 0.0792869 * c.z)
    }

    /// The width across a line at `point` (crossing `normal`) where its ink is over `level`: the
    /// run around the densest point within `reach`, 0 for none; and that densest value.
    static func span(_ fields: OffscreenSession.SurfaceFields, at point: SIMD2<Float>, along direction: SIMD2<Float>,
                     level: Float, reach: Float = 16) -> (width: Float, peak: Float) {
        let step: Float = 0.25
        let n = Int(2 * reach / step) + 1
        let normal = SIMD2(-direction.y, direction.x)
        let values = (0..<n).map { k -> Float in
            var sum: Float = 0
            // Averaged over 2 px along, as the line's cuts are (a hairline about a cell wide).
            for a in -2...2 { sum += BrushMeasures.density(fields, at: point + direction * (0.5 * Float(a)) + normal * (-reach + Float(k) * step)) }
            return sum / 5
        }
        let top = values.indices.max { values[$0] < values[$1] } ?? n / 2
        guard values[top] >= level else { return (0, values[top]) }
        var l = top, r = top
        while l > 0, values[l - 1] >= level { l -= 1 }
        while r < n - 1, values[r + 1] >= level { r += 1 }
        func crossing(_ inside: Int, _ outside: Int) -> Float {
            guard outside >= 0, outside < n else { return Float(inside) * step }
            let a = values[inside], b = values[outside]
            return (Float(inside) + (a - level) / max(a - b, 1e-9) * Float(outside - inside)) * step
        }
        return (crossing(r, r + 1) - crossing(l, l - 1), values[top])
    }

    /// Target A's colour and halo and target B's blobs and run-out (step 3.47).
    static func looks(_ fields: OffscreenSession.SurfaceFields, picture: [UInt16], bare: [UInt16], into result: inout Result) {
        let length = Double(Scenes.penSLength)
        // Colour: the S stroke's centre pixels where the pressure is held at 1, median L*, chroma.
        var labs: [SIMD3<Double>] = []
        for index in 0..<160 {
            let p = Scenes.penSPath(0.44 + 0.12 * (Double(index) + 0.5) / 160)
            labs.append(CanvasMeasures.lab(pixel(picture, Int(p.x), Int(p.y))))
        }
        result.inkLightness = labs.map(\.x).sorted()[labs.count / 2]
        result.inkChroma = labs.map { ($0.y * $0.y + $0.z * $0.z).squareRoot() }.sorted()[labs.count / 2]
        result.inkAB = SIMD2(labs.map(\.y).sorted()[labs.count / 2], labs.map(\.z).sorted()[labs.count / 2])
        // Halo: along the S stroke (ends left out), the mean ink 3 to 8 px out from either
        // half-peak edge against the mean of the cuts' peaks.
        let line = cuts(fields, path: Scenes.penSPath, count: 400, range: (20 / length)...(1 - 20 / length))
        var band: Float = 0, peaks: Float = 0
        for cut in line {
            let point = Scenes.penSPath(cut.s)
            let ahead = Scenes.penSPath(min(cut.s + 0.001, 1)), behind = Scenes.penSPath(max(cut.s - 0.001, 0))
            let direction = simd_normalize(ahead - behind)
            let normal = SIMD2(-direction.y, direction.x)
            var sum: Float = 0
            var count = 0
            for k in 0...20 {
                let out = 3 + Float(k) * 0.25
                sum += BrushMeasures.density(fields, at: point + normal * (cut.right + out))
                sum += BrushMeasures.density(fields, at: point + normal * (cut.left - out))
                count += 2
            }
            band += sum / Float(count)
            peaks += cut.peak
        }
        result.haloShare = band / max(peaks, 1e-9)
        // Blobs: along the stroke's axis (extended straight past its ends) every 0.5 px, the width
        // at half the line's peak.
        let lineCuts = cuts(fields, path: Scenes.penSPath, count: 25, range: (15 / length)...(40 / length))
            + cuts(fields, path: Scenes.penSPath, count: 25, range: (1 - 40 / length)...(1 - 15 / length))
        let level = 0.5 * median(lineCuts.map(\.peak))
        func end(atStart: Bool) -> (aspect: Float, dip: Float) {
            let s0: Double = atStart ? 0 : 1
            let tip = Scenes.penSPath(s0)
            let inward = simd_normalize(Scenes.penSPath(atStart ? 0.002 : 0.998) - tip)
            // d px from the end: before it (negative) on the straight extension, after it on the path.
            func at(_ d: Float) -> (SIMD2<Float>, SIMD2<Float>) {
                if d <= 0 { return (tip + inward * d, inward) }
                let s = atStart ? Double(d) / length : 1 - Double(d) / length
                let ahead = Scenes.penSPath(min(max(s + (atStart ? 0.001 : -0.001), 0), 1))
                let behind = Scenes.penSPath(min(max(s - (atStart ? 0.001 : -0.001), 0), 1))
                return (Scenes.penSPath(s), simd_normalize(ahead - behind))
            }
            let ds = stride(from: Float(-15), through: 40, by: 0.5).map { $0 }
            let spans = ds.map { d -> (width: Float, peak: Float) in
                let (point, direction) = at(d)
                return span(fields, at: point, along: direction, level: level)
            }
            let lineWidth = median(spans.indices.filter { ds[$0] >= 25 }.map { spans[$0].width })
            let lineInk = median(spans.indices.filter { ds[$0] >= 25 }.map { spans[$0].peak })
            guard let widest = spans.indices.max(by: { spans[$0].width < spans[$1].width }),
                  let outer = spans.indices.first(where: { spans[$0].width > 0 }) else { return (0, 0) }
            let across = spans[widest].width
            let half = lineWidth + 0.5 * (across - lineWidth)
            var inner = widest
            while inner + 1 < spans.count, spans[inner + 1].width >= half { inner += 1 }
            let along = ds[inner] - ds[outer]
            // No ring: from the blob's densest point to its end (where its width is back within 10%
            // of the line's), the ink on the axis never dips below the line's (the line itself
            // ripples a few percent along, a hairline about a cell wide on the grid).
            let densest = spans.indices.filter { ds[$0] <= 10 }.max { spans[$0].peak < spans[$1].peak } ?? widest
            var blobEnd = widest
            while blobEnd + 1 < spans.count, spans[blobEnd].width > 1.1 * lineWidth { blobEnd += 1 }
            let lowest = spans[min(densest, blobEnd)...blobEnd].map(\.peak).min() ?? 0
            return (along / max(across, 1e-6), lowest / max(lineInk, 1e-9))
        }
        (result.startAspect, result.startDip) = end(atStart: true)
        (result.stopAspect, result.stopDip) = end(atStart: false)
        // Run-out: the skipping part of the run stroke, 8 px either side, every pixel against the
        // same pixel before the stroke.
        guard !bare.isEmpty else { return }
        let run = cuts(fields, path: Scenes.penRunPath, count: Int(Scenes.penRunLength), reach: 8)
        let startDensity = median(run.filter { (0.03...0.15).contains($0.s) }.map(\.peak))
        let skip = run.first { $0.s > 0.1 && $0.peak < 0.25 * startDensity }?.s ?? 1
        var lighter = -1.0
        let a = Scenes.penRunPath(max(skip - 0.02, 0)), b = Scenes.penRunPath(1)
        for y in Int(min(a.y, b.y) - 8)...Int(max(a.y, b.y) + 8) {
            for x in Int(min(a.x, b.x))...Int(max(a.x, b.x)) {
                let now = luminance(pixel(picture, x, y)), before = luminance(pixel(bare, x, y))
                lighter = max(lighter, now / max(before, 1e-9) - 1)
            }
        }
        result.runOutLighter = lighter
    }

    /// The S stroke's outline (where its pigment crosses half the line's peak, in the S stroke's
    /// region) against a smooth line of its length and mean width.
    static func outline(_ fields: OffscreenSession.SurfaceFields) -> Float {
        let scale = Float(fields.width) / Float(OffscreenSession.canvas.width)
        let x0 = Int(300 * scale), x1 = Int(1300 * scale), y0 = Int(250 * scale), y1 = Int(900 * scale)
        var values: [Float] = []
        for y in y0..<y1 {
            for x in x0..<x1 {
                var sum: Float = 0
                let index = (y * fields.width + x) * 4
                for slot in 0..<4 { sum += fields.deposit[index + slot] + fields.pigment[index + slot] }
                if !fields.pen.isEmpty { sum += fields.pen[2 * (y * fields.width + x)] + fields.pen[2 * (y * fields.width + x) + 1] }
                values.append(sum)
            }
        }
        let grid = PaperMeasures.Grid(width: x1 - x0, height: y1 - y0, values: values, scale: 1 / scale)
        // At half the line's peak (the median along the stroke), where its edges are read.
        let peak = median(cuts(fields, path: Scenes.penSPath, count: 200, range: 0.05...0.95).map(\.peak))
        let contour = PaperMeasures.contour(grid, level: 0.5 * peak)
        let width = contour.area / Scenes.penSLength
        return contour.length / (2 * Scenes.penSLength + .pi * width)
    }
}
