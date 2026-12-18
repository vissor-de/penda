import Accelerate
import simd
import Foundation
import PendaEngine

/// Measurements of paint on canvas (step 3.28), shared by CanvasTests and penda-preview.
public enum CanvasMeasures {
    /// Target A: impasto ridges of a flat white stroke.
    public struct Ridges {
        /// Ridges (local peaks rising at least 30% of the mean thickness above the valleys either
        /// side) on each line across the stroke; the fewest.
        public var ridges: [Int]
        /// Mean thickness inside the stroke, canvas px.
        public var meanThickness: Double
        /// Mean peak-to-valley of the counted ridges over the mean thickness.
        public var peakToValley: Double
        /// Standard deviation of luminance across the stroke's inside, lit and flat-shaded.
        public var litVariation: Double
        public var flatVariation: Double
        public var ratio: Double { litVariation / max(flatVariation, 1e-9) }
    }

    /// Target B: the weave through a dry-brush stroke.
    public struct DryBrush {
        /// Share of the paint's coverage on the weave's peaks (its highest quarter).
        public var onPeaks: Double
        /// Pearson correlation of rendered luminance with weave height inside the stroke.
        public var correlation: Double
        /// Share of the stroke's band the paint covers.
        public var covered: Double
    }

    /// Lines across a downward stroke centred at `Scenes.centre`: at these canvas y.
    public static let lineYs: [Float] = [780, 930, 1080, 1230, 1380]

    /// Relative luminance of linear RGB.
    static func luminance(_ pixels: [UInt16], _ index: Int) -> Double {
        let c = (0..<3).map { Double(Float(Float16(bitPattern: pixels[index * 4 + $0]))) }
        return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
    }

    static func deviation(_ values: [Double]) -> Double {
        let mean = values.reduce(0, +) / Double(max(values.count, 1))
        return (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(max(values.count, 1))).squareRoot()
    }

    /// Peaks of `profile` rising at least `prominence` above the lowest point between them and the
    /// nearest higher-or-equal ground on each side (or the profile's ends).
    static func peaks(_ profile: [Double], prominence: Double) -> [Double] {
        var result: [Double] = []
        for i in 1..<(profile.count - 1) where profile[i] > profile[i - 1] && profile[i] >= profile[i + 1] {
            var leftMin = profile[i], rightMin = profile[i]
            var j = i - 1
            while j >= 0, profile[j] <= profile[i] { leftMin = min(leftMin, profile[j]); j -= 1 }
            j = i + 1
            while j < profile.count, profile[j] <= profile[i] { rightMin = min(rightMin, profile[j]); j += 1 }
            let drop = profile[i] - max(leftMin, rightMin)
            if drop >= prominence { result.append(drop) }
        }
        return result
    }

    /// Plays `Scenes.canvasWhite`, then measures its ridges on the paint height and its luminance
    /// across the inside, lit by the material's light and flat-shaded (shading and sheen off).
    public static func ridges(_ session: OffscreenSession) throws -> Ridges {
        var result = Ridges(ridges: [], meanThickness: 0, peakToValley: 0, litVariation: 0, flatVariation: 0)
        try SceneMeasures.play(Scenes.canvasWhite, on: session, times: [3]) { _, session in
            guard let fields = try session.paintFields() else { return }
            let cells = Float(fields.width) / Scenes.canvasWidth
            // The stroke's rows: where the centre column holds paint.
            var profiles: [[Double]] = []
            for y in lineYs {
                let row = Int(y * cells)
                let profile = (0..<fields.width).map { Double(fields.thickness[row * fields.width + $0]) }
                let painted = profile.indices.filter { profile[$0] > 0.02 }
                guard let first = painted.first, let last = painted.last else { continue }
                profiles.append(Array(profile[first...last]))
            }
            let all = profiles.flatMap { $0 }
            let mean = all.reduce(0, +) / Double(max(all.count, 1))
            var drops: [Double] = []
            result.meanThickness = mean
            result.ridges = profiles.map { profile in
                let found = peaks(profile, prominence: 0.3 * mean)
                drops += found
                return found.count
            }
            result.peakToValley = drops.reduce(0, +) / Double(max(drops.count, 1)) / max(mean, 1e-9)

            // Luminance across the inside of the stroke (its middle 80%), at the canvas's own size.
            let width = Int(Scenes.canvasWidth), height = Int(Scenes.canvasHeight)
            let lit = try session.render(width: width, height: height)
            var flatLight = session.material.light
            flatLight.shading = 0
            flatLight.sheen = 0
            let flat = try session.render(width: width, height: height, light: flatLight)
            var litValues: [Double] = [], flatValues: [Double] = []
            for y in lineYs {
                let row = Int(y * cells)
                let columns = (0..<fields.width).filter { fields.thickness[row * fields.width + $0] > 0.02 }
                guard let first = columns.first, let last = columns.last else { continue }
                let left = Float(first) / cells, right = Float(last + 1) / cells
                let inset = 0.1 * (right - left)
                for x in Int(left + inset)...Int(right - inset) {
                    litValues.append(luminance(lit, Int(y) * width + x))
                    flatValues.append(luminance(flat, Int(y) * width + x))
                }
            }
            result.litVariation = deviation(litValues)
            result.flatVariation = deviation(flatValues)
        }
        return result
    }

    /// Plays `Scenes.canvasDrybrush`, then measures where its paint lies on the weave and how the
    /// weave shows in the render, over the stroke's band (its middle 80% across, 200 px from its ends).
    /// The stroke runs down the canvas.
    public static func dryBrush(_ session: OffscreenSession) throws -> DryBrush {
        var result = DryBrush(onPeaks: 0, correlation: 0, covered: 0)
        try SceneMeasures.play(Scenes.canvasDrybrush, on: session, times: [5]) { _, session in
            guard let fields = try session.paintFields(), let paint = session.material.paint else { return }
            let cells = Float(fields.width) / Scenes.canvasWidth
            let half = BrushType.flat.defaultSize / 2 * 0.8
            let y0 = Int((Scenes.centre.y - Scenes.canvasLength / 2 + 200) * cells)
            let y1 = Int((Scenes.centre.y + Scenes.canvasLength / 2 - 200) * cells)
            let x0 = Int((Scenes.centre.x - half) * cells), x1 = Int((Scenes.centre.x + half) * cells)
            var band: [Int] = []
            for y in y0..<y1 { for x in x0..<x1 { band.append(y * fields.width + x) } }
            let weaves = band.map { Double(fields.weave[$0]) }
            let peak = weaves.sorted()[weaves.count * 3 / 4]
            var onPeaks = 0.0, total = 0.0, covered = 0.0
            for index in band {
                let cover = 1 - exp(-Double(fields.thickness[index]) / Double(paint.coverDepth))
                total += cover
                if Double(fields.weave[index]) >= peak { onPeaks += cover }
                if cover > 0.5 { covered += 1 }
            }
            result.onPeaks = onPeaks / max(total, 1e-9)
            result.covered = covered / Double(band.count)
            // The render at the grid's own size: one pixel a cell.
            let pixels = try session.render(width: fields.width, height: fields.height)
            let lum = band.map { luminance(pixels, $0) }
            let mw = weaves.reduce(0, +) / Double(weaves.count), ml = lum.reduce(0, +) / Double(lum.count)
            var sxy = 0.0, sxx = 0.0, syy = 0.0
            for i in band.indices {
                sxy += (weaves[i] - mw) * (lum[i] - ml)
                sxx += (weaves[i] - mw) * (weaves[i] - mw)
                syy += (lum[i] - ml) * (lum[i] - ml)
            }
            result.correlation = sxy / max((sxx * syy).squareRoot(), 1e-12)
        }
        return result
    }

    // MARK: - Body and weave (step 3.29)

    /// Target A of step 3.29: the body of a round red stroke.
    public struct Body {
        /// Mean thickness over the first 20% of the stroke, canvas px.
        public var startThickness: Double
        /// Mean thickness across the stroke at 10% and 80% of its length.
        public var at10: Double
        public var at80: Double
        /// Perimeter of the paint over a stadium's of the same length and area.
        public var outline: Double
        /// Standard deviation of the paint height inside the stroke (its middle 80% along, 4 px in
        /// from its sides), canvas px (step 3.37).
        public var interiorDeviation: Double = 0
        public var thinning: Double { at80 / max(at10, 1e-9) }
    }

    /// Plays `Scenes.canvasRed` and measures its paint height.
    public static func body(_ session: OffscreenSession) throws -> Body {
        var result = Body(startThickness: 0, at10: 0, at80: 0, outline: 0)
        try SceneMeasures.play(Scenes.canvasRed, on: session, times: [3]) { _, session in
            guard let fields = try session.paintFields() else { return }
            let cells = Float(fields.width) / Scenes.canvasWidth
            let start = Scenes.centre.x - Scenes.bodyLength / 2
            func mean(_ from: Float, _ to: Float) -> Double {
                var sum = 0.0, count = 0
                for x in Int((start + from * Scenes.bodyLength) * cells)..<Int((start + to * Scenes.bodyLength) * cells) {
                    for y in 0..<fields.height {
                        let h = fields.thickness[y * fields.width + x]
                        if h > 0.05 { sum += Double(h); count += 1 }
                    }
                }
                return sum / Double(max(count, 1))
            }
            result.startThickness = mean(0, 0.2)
            result.at10 = mean(0.08, 0.12)
            result.at80 = mean(0.78, 0.82)
            var grid = PaperMeasures.Grid(width: fields.width, height: fields.height, values: fields.thickness, scale: 1 / cells)
            // Crop to the stroke with a margin.
            let x0 = max(Int((start - 150) * cells), 0), x1 = min(Int((start + Scenes.bodyLength + 150) * cells), fields.width)
            let y0 = max(Int((Scenes.centre.y - 250) * cells), 0), y1 = min(Int((Scenes.centre.y + 250) * cells), fields.height)
            var values: [Float] = []
            for y in y0..<y1 { for x in x0..<x1 { values.append(fields.thickness[y * fields.width + x]) } }
            grid = PaperMeasures.Grid(width: x1 - x0, height: y1 - y0, values: values, scale: 1 / cells)
            result.outline = Double(PaperMeasures.strokeIrregularity(grid))
            // Inside: per column across the middle 80%, the painted run less 4 px at each side.
            var inside: [Double] = []
            let margin = Int((4 * cells).rounded())
            for x in Int((start + 0.1 * Scenes.bodyLength) * cells)..<Int((start + 0.9 * Scenes.bodyLength) * cells) {
                let rows = (y0..<y1).filter { fields.thickness[$0 * fields.width + x] > 0.05 }
                guard let first = rows.first, let last = rows.last, last - first > 2 * margin else { continue }
                for y in (first + margin)...(last - margin) { inside.append(Double(fields.thickness[y * fields.width + x])) }
            }
            result.interiorDeviation = deviation(inside)
        }
        return result
    }

    /// Target B of step 3.29: how much bare canvas shows its weave.
    public struct Bare {
        /// Standard deviation of rendered luminance.
        public var deviation: Double
        /// The strongest periodic peak of the luminance spectrum outside the lowest frequencies,
        /// as amplitude (luminance units).
        public var peak: Double
    }

    /// Bare canvas rendered at the canvas's own size; a 1024 px square at the centre, its luminance
    /// standard deviation and the largest amplitude of its 2D spectrum (Hann window) beyond 8
    /// cycles across the square (wavelengths under 128 px).
    public static func bare(_ session: OffscreenSession) throws -> Bare {
        let width = Int(Scenes.canvasWidth), height = Int(Scenes.canvasHeight)
        let pixels = try session.render(width: width, height: height)
        let n = 1024, log2n: vDSP_Length = 10
        let x0 = width / 2 - n / 2, y0 = height / 2 - n / 2
        var lum = [Double](repeating: 0, count: n * n)
        for y in 0..<n { for x in 0..<n { lum[y * n + x] = luminance(pixels, (y0 + y) * width + x0 + x) } }
        let deviation = deviation(lum)
        let mean = lum.reduce(0, +) / Double(lum.count)
        var real = [Float](repeating: 0, count: n * n), imag = [Float](repeating: 0, count: n * n)
        var windowSum = 0.0
        for y in 0..<n {
            for x in 0..<n {
                let w = 0.25 * (1 - cos(2 * .pi * Double(x) / Double(n))) * (1 - cos(2 * .pi * Double(y) / Double(n)))
                windowSum += w
                real[y * n + x] = Float((lum[y * n + x] - mean) * w)
            }
        }
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return Bare(deviation: deviation, peak: 0) }
        defer { vDSP_destroy_fftsetup(setup) }
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft2d_zip(setup, &split, 1, 0, log2n, log2n, FFTDirection(FFT_FORWARD))
            }
        }
        var peak = 0.0
        for v in 0..<n {
            for u in 0..<n {
                let fu = u <= n / 2 ? u : u - n, fv = v <= n / 2 ? v : v - n
                guard fu * fu + fv * fv > 64 else { continue }
                let k = v * n + u
                let magnitude = Double(real[k] * real[k] + imag[k] * imag[k]).squareRoot()
                peak = max(peak, 2 * magnitude / windowSum)
            }
        }
        return Bare(deviation: deviation, peak: peak)
    }

    // MARK: - Organic ridges and thin paint (step 3.30)

    /// Target A of step 3.30: how the ridges of a flat stroke wander.
    public struct RidgeTracks {
        /// Ridges on each cross-line.
        public var counts: [Int]
        /// Mean sideways distance from each ridge to the nearest ridge 500 px further along, canvas px.
        public var drift: Double
        /// Coefficient of variation of the spacing of neighbouring ridges, over all cross-lines.
        public var spacingVariation: Double
        public var distinctCounts: Int { Set(counts).count }
    }

    /// Plays `Scenes.canvasFlatRidges` and finds the ridges on cross-lines every 50 px, from 100 px
    /// after its start to 100 px before its end: local peaks of the paint height rising at least 30%
    /// of the stroke's mean thickness above the valleys either side, placed to a fraction of a cell.
    public static func ridgeTracks(_ session: OffscreenSession) throws -> RidgeTracks {
        var result = RidgeTracks(counts: [], drift: 0, spacingVariation: 0)
        try SceneMeasures.play(Scenes.canvasFlatRidges, on: session, times: [3]) { _, session in
            guard let fields = try session.paintFields() else { return }
            let cells = Float(fields.width) / Scenes.canvasWidth
            let top = Scenes.centre.y - Scenes.bodyLength / 2
            let x0 = Int((Scenes.centre.x - 120) * cells), x1 = Int((Scenes.centre.x + 120) * cells)
            var lines: [[Double]] = []
            var profiles: [[Double]] = []
            for along in stride(from: Float(100), through: 900, by: 50) {
                let row = Int((top + along) * cells)
                profiles.append((x0..<x1).map { Double(fields.thickness[row * fields.width + $0]) })
            }
            let painted = profiles.flatMap { $0 }.filter { $0 > 0.05 }
            let mean = painted.reduce(0, +) / Double(max(painted.count, 1))
            for profile in profiles {
                var positions: [Double] = []
                let first = profile.firstIndex { $0 > 0.05 } ?? 0, last = profile.lastIndex { $0 > 0.05 } ?? 0
                guard last > first + 2 else { lines.append([]); continue }
                let inside = Array(profile[first...last])
                for i in 1..<(inside.count - 1) where inside[i] > inside[i - 1] && inside[i] >= inside[i + 1] {
                    var leftMin = inside[i], rightMin = inside[i]
                    var j = i - 1
                    while j >= 0, inside[j] <= inside[i] { leftMin = min(leftMin, inside[j]); j -= 1 }
                    j = i + 1
                    while j < inside.count, inside[j] <= inside[i] { rightMin = min(rightMin, inside[j]); j += 1 }
                    guard inside[i] - max(leftMin, rightMin) >= 0.3 * mean else { continue }
                    // A parabola through the peak and its neighbours.
                    let a = inside[i - 1], b = inside[i], c = inside[i + 1]
                    let denominator = a - 2 * b + c
                    let offset = denominator != 0 ? 0.5 * (a - c) / denominator : 0
                    positions.append((Double(first + i) + offset) / Double(cells))
                }
                lines.append(positions)
            }
            result.counts = lines.map(\.count)
            var drifts: [Double] = []
            for (index, line) in lines.enumerated() where index + 10 < lines.count {
                let later = lines[index + 10]
                guard !later.isEmpty else { continue }
                for x in line { drifts.append(later.map { abs($0 - x) }.min()!) }
            }
            result.drift = drifts.reduce(0, +) / Double(max(drifts.count, 1))
            let spacings = lines.flatMap { line in zip(line.dropFirst(), line).map { $0 - $1 } }
            let spacingMean = spacings.reduce(0, +) / Double(max(spacings.count, 1))
            result.spacingVariation = deviation(spacings) / max(spacingMean, 1e-9)
        }
        return result
    }

    /// The largest amplitude of the 2D spectrum (Hann window) of a `w` × `h` crop (powers of two)
    /// of rendered luminance at canvas size, over wavelengths `shortest` to `longest` px.
    static func spectrumPeak(_ pixels: [UInt16], width: Int, x0: Int, y0: Int, w: Int, h: Int,
                             shortest: Double = 3, longest: Double = 40) -> Double {
        var lum = [Double](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { lum[y * w + x] = luminance(pixels, (y0 + y) * width + x0 + x) } }
        let mean = lum.reduce(0, +) / Double(lum.count)
        var real = [Float](repeating: 0, count: w * h), imag = [Float](repeating: 0, count: w * h)
        var windowSum = 0.0
        for y in 0..<h {
            for x in 0..<w {
                let window = 0.25 * (1 - cos(2 * .pi * Double(x) / Double(w))) * (1 - cos(2 * .pi * Double(y) / Double(h)))
                windowSum += window
                real[y * w + x] = Float((lum[y * w + x] - mean) * window)
            }
        }
        let logW = vDSP_Length(log2(Double(w))), logH = vDSP_Length(log2(Double(h)))
        guard let setup = vDSP_create_fftsetup(max(logW, logH), FFTRadix(kFFTRadix2)) else { return 0 }
        defer { vDSP_destroy_fftsetup(setup) }
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft2d_zip(setup, &split, 1, 0, logW, logH, FFTDirection(FFT_FORWARD))
            }
        }
        var peak = 0.0
        for v in 0..<h {
            for u in 0..<w {
                let fu = Double(u <= w / 2 ? u : u - w) / Double(w), fv = Double(v <= h / 2 ? v : v - h) / Double(h)
                let frequency = (fu * fu + fv * fv).squareRoot()
                guard frequency >= 1 / longest, frequency <= 1 / shortest else { continue }
                let k = v * w + u
                let amplitude = 2 * Double(real[k] * real[k] + imag[k] * imag[k]).squareRoot() / windowSum
                peak = max(peak, amplitude)
            }
        }
        return peak
    }

    /// Target B of step 3.30: the strongest periodic peak (wavelengths 3 to 40 px) of the rendered
    /// luminance in the thin end of the body stroke (`Scenes.canvasRed`, its last 30%: 256 × 64 px
    /// on its centre line) and inside the dry-brush stroke (64 × 512 px at its centre).
    public static func thinPaintPeaks(red: OffscreenSession, dry: OffscreenSession) throws -> (red: Double, dry: Double) {
        let width = Int(Scenes.canvasWidth), height = Int(Scenes.canvasHeight)
        var redPeak = 0.0, dryPeak = 0.0
        try SceneMeasures.play(Scenes.canvasRed, on: red, times: [3]) { _, session in
            let pixels = try session.render(width: width, height: height)
            let x0 = Int(Scenes.centre.x - Scenes.bodyLength / 2 + 0.72 * Scenes.bodyLength)
            redPeak = spectrumPeak(pixels, width: width, x0: x0, y0: Int(Scenes.centre.y) - 32, w: 256, h: 64)
        }
        try SceneMeasures.play(Scenes.canvasDrybrush, on: dry, times: [5]) { _, session in
            let pixels = try session.render(width: width, height: height)
            dryPeak = spectrumPeak(pixels, width: width, x0: Int(Scenes.centre.x) - 32, y0: Int(Scenes.centre.y) - 256, w: 64, h: 512)
        }
        _ = height
        return (redPeak, dryPeak)
    }

    // MARK: - Dragged thin paint (step 3.31)

    /// Thin paint's coverage pattern in one stroke.
    public struct Drag: Sendable {
        /// Autocorrelation length (1/e) of the coverage along and across the stroke, canvas px.
        public var along: Double
        public var across: Double
        /// The largest change of mean coverage between neighbouring 50 px segments along the stroke.
        public var largestJump: Double
        /// The strongest periodic peak of rendered luminance at wavelengths 3 to 10 px.
        public var finePeak: Double
        /// Step 3.32: the share of painted cells (coverage over 0.02) whose coverage is 0.1 to 0.9.
        public var partial: Double = 0
        /// Step 3.32: the luminance peak at the weave's wavelengths (5 to 8 px) inside the stroke,
        /// and on bare canvas beside it.
        public var weavePeak: Double = 0
        public var bareWeavePeak: Double = 0
        public var ratio: Double { along / max(across, 1e-9) }
    }

    /// Coverage 0...1 of each cell: the paint's share of the top skin.
    static func coverage(_ fields: (width: Int, height: Int, weave: [Float], thickness: [Float], wetness: [Float]),
                         depth: Float) -> [Double] {
        fields.thickness.map { 1 - exp(-Double($0) / Double(depth)) }
    }

    /// The 1/e autocorrelation length, in cells, of `value(along, across)` over `alongCount` ×
    /// `acrossCount` cells, along (`alongLags`) or across the stroke.
    static func correlationLength(_ value: (Int, Int) -> Double, alongCount: Int, acrossCount: Int, alongLags: Bool) -> Double {
        var mean = 0.0
        for a in 0..<alongCount { for c in 0..<acrossCount { mean += value(a, c) } }
        mean /= Double(alongCount * acrossCount)
        func correlation(_ lag: Int) -> Double {
            var sum = 0.0, count = 0
            for a in 0..<(alongCount - (alongLags ? lag : 0)) {
                for c in 0..<(acrossCount - (alongLags ? 0 : lag)) {
                    let b = alongLags ? value(a + lag, c) : value(a, c + lag)
                    sum += (value(a, c) - mean) * (b - mean)
                    count += 1
                }
            }
            return sum / Double(max(count, 1))
        }
        let variance = correlation(0)
        guard variance > 0 else { return 0 }
        var previous = 1.0
        let limit = (alongLags ? alongCount : acrossCount) / 2
        for lag in 1..<max(limit, 2) {
            let r = correlation(lag) / variance
            if r < exp(-1) {
                return Double(lag - 1) + (previous - exp(-1)) / max(previous - r, 1e-9)
            }
            previous = r
        }
        return Double(limit)
    }

    /// Target A and B of step 3.31 in one stroke. `alongX`: the stroke runs along x. The band is
    /// `start`...`end` along and `centre` ± `half` across (canvas px); `segmentsFrom`...`segmentsTo`
    /// is where the 50 px segments run; the crop is the 3 to 10 px spectrum's.
    static func drag(_ session: OffscreenSession, alongX: Bool, start: Float, end: Float, centre: Float, half: Float,
                     segmentsFrom: Float, segmentsTo: Float, crop: (x: Int, y: Int, w: Int, h: Int),
                     bareCrop: (x: Int, y: Int)? = nil, weaveBand: (shortest: Double, longest: Double) = (5, 8)) throws -> Drag {
        guard let fields = try session.paintFields(), let paint = session.material.paint else {
            return Drag(along: 0, across: 0, largestJump: 0, finePeak: 0)
        }
        let cells = Float(fields.width) / Scenes.canvasWidth
        let cover = coverage(fields, depth: paint.coverDepth)
        func cell(_ alongPx: Int, _ acrossPx: Int) -> Double {
            alongX ? cover[acrossPx * fields.width + alongPx] : cover[alongPx * fields.width + acrossPx]
        }
        let a0 = Int(start * cells), a1 = Int(end * cells)
        let c0 = Int((centre - half) * cells), c1 = Int((centre + half) * cells)
        let value = { (a: Int, c: Int) in cell(a0 + a, c0 + c) }
        let along = correlationLength(value, alongCount: a1 - a0, acrossCount: c1 - c0, alongLags: true) / Double(cells)
        let across = correlationLength(value, alongCount: a1 - a0, acrossCount: c1 - c0, alongLags: false) / Double(cells)
        var means: [Double] = []
        var s = segmentsFrom
        while s + 50 <= segmentsTo {
            var sum = 0.0, count = 0
            for a in Int(s * cells)..<Int((s + 50) * cells) { for c in c0..<c1 { sum += cell(a, c); count += 1 } }
            means.append(sum / Double(count))
            s += 50
        }
        let jump = zip(means, means.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        var painted = 0, partial = 0
        for a in a0..<a1 {
            for c in c0..<c1 {
                let v = alongX ? cover[c * fields.width + a] : cover[a * fields.width + c]
                if v > 0.02 { painted += 1; if v > 0.1 && v < 0.9 { partial += 1 } }
            }
        }
        let width = Int(Scenes.canvasWidth), height = Int(Scenes.canvasHeight)
        let pixels = try session.render(width: width, height: height)
        let peak = spectrumPeak(pixels, width: width, x0: crop.x, y0: crop.y, w: crop.w, h: crop.h, shortest: 3, longest: 10)
        var result = Drag(along: along, across: across, largestJump: jump, finePeak: peak)
        result.partial = Double(partial) / Double(max(painted, 1))
        result.weavePeak = spectrumPeak(pixels, width: width, x0: crop.x, y0: crop.y, w: crop.w, h: crop.h,
                                        shortest: weaveBand.shortest, longest: weaveBand.longest)
        if let bare = bareCrop {
            result.bareWeavePeak = spectrumPeak(pixels, width: width, x0: bare.x, y0: bare.y, w: crop.w, h: crop.h,
                                                shortest: weaveBand.shortest, longest: weaveBand.longest)
        }
        return result
    }

    /// Step 3.31: thin paint in the last 40% of the body stroke (`Scenes.canvasRed`; its jumps over
    /// the whole stroke) and in the whole dry-brush stroke.
    public static func thinDrag(red: OffscreenSession, dry: OffscreenSession) throws -> (red: Drag, dry: Drag) {
        var redDrag = Drag(along: 0, across: 0, largestJump: 0, finePeak: 0), dryDrag = redDrag
        let redStart = Scenes.centre.x - Scenes.bodyLength / 2
        try SceneMeasures.play(Scenes.canvasRed, on: red, times: [3]) { _, session in
            let half = Float(70) / 2 * 0.6
            redDrag = try drag(session, alongX: true, start: redStart + 0.6 * Scenes.bodyLength, end: redStart + 0.97 * Scenes.bodyLength,
                               centre: Scenes.centre.y, half: half,
                               segmentsFrom: redStart + 0.05 * Scenes.bodyLength, segmentsTo: redStart + 0.95 * Scenes.bodyLength,
                               crop: (Int(redStart + 0.64 * Scenes.bodyLength), Int(Scenes.centre.y) - 16, 256, 32),
                               bareCrop: (Int(redStart + 0.64 * Scenes.bodyLength), Int(Scenes.centre.y) + 60))
        }
        try SceneMeasures.play(Scenes.canvasDrybrush, on: dry, times: [5]) { _, session in
            let half = Float(100) / 2 * 0.8
            let top = Scenes.centre.y - Scenes.canvasLength / 2, bottom = Scenes.centre.y + Scenes.canvasLength / 2
            dryDrag = try drag(session, alongX: false, start: top + 100, end: bottom - 100, centre: Scenes.centre.x, half: half,
                               segmentsFrom: top + 50, segmentsTo: bottom - 50,
                               crop: (Int(Scenes.centre.x) - 32, Int(Scenes.centre.y) - 256, 64, 512),
                               bareCrop: (Int(Scenes.centre.x) + 120, Int(Scenes.centre.y) - 256))
        }
        return (redDrag, dryDrag)
    }

    // MARK: - Wet blending (step 3.35)

    /// CIELAB (D65) of a linear Display P3 colour.
    public static func lab(_ c: SIMD3<Float>) -> SIMD3<Double> {
        let r = Double(c.x), g = Double(c.y), b = Double(c.z)
        let x = (0.4865709 * r + 0.2656677 * g + 0.1982173 * b) / 0.95047
        let y = 0.2289746 * r + 0.6917385 * g + 0.0792869 * b
        let z = (0.0451134 * g + 1.0439444 * b) / 1.08883
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        return SIMD3(116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)))
    }

    public struct WetBlend: Sendable {
        /// Share of red pigment in the blue stroke 30 px past the red one: wet and dry crossings.
        public var wetAt30: Double
        public var dryAt30: Double
        /// Distance past the wet crossing (px) where the red share has fallen to half its value at 30 px.
        public var halfDistance: Double
        /// The mixed colour in the wet crossing (L*, chroma, hue in degrees) and the parents'.
        public var mixed: SIMD3<Double>
        public var red: SIMD3<Double>
        public var blue: SIMD3<Double>
        /// Step 3.36: the red share's autocorrelation lengths (px) along and across the blue stroke from
        /// the wet crossing to 120 px past it, and its coefficient of variation across the stroke at 30 px.
        public var streakAlong: Double = 0
        public var streakAcross: Double = 0
        public var acrossVariation: Double = 0
        public var streakRatio: Double { streakAlong / max(streakAcross, 1e-9) }
        /// |lifted - laid back - emptied - still carried| over lifted.
        public var conservationError: Double
        public var lifted: Double

        /// Hue between the parents' on the purple side (from blue's hue up through 360° to red's).
        public var hueBetween: Bool {
            let h = mixed.z
            return blue.z > red.z ? (h >= blue.z || h <= red.z) : (h >= blue.z && h <= red.z)
        }
        public var chromaShare: Double { mixed.y / max((red.y + blue.y) / 2, 1e-9) }
        public var lightnessMargin: Double { mixed.x - (min(red.x, blue.x) - 10) }
    }

    static func lch(_ lab: SIMD3<Double>) -> SIMD3<Double> {
        var h = atan2(lab.z, lab.y) * 180 / .pi
        if h < 0 { h += 360 }
        return SIMD3(lab.x, (lab.y * lab.y + lab.z * lab.z).squareRoot(), h)
    }

    /// Plays `Scenes.canvasWetblend` and measures the red carried into the blue strokes, the mix
    /// where they cross wet, and how well the paint is conserved.
    public static func wetBlend(_ session: OffscreenSession) throws -> WetBlend {
        let red = PigmentMix.colour(hex: 0xC8281E), blue = PigmentMix.colour(hex: 0x233A8F)
        let candidates = (0...200).map { PigmentMix.mix(blue, red, Float($0) / 200) }
        func share(_ c: SIMD3<Float>) -> Double {
            var best = 0, distance = Float.infinity
            for (i, m) in candidates.enumerated() {
                let d = simd_length_squared(m - c)
                if d < distance { distance = d; best = i }
            }
            return Double(best) / 200
        }
        var result = WetBlend(wetAt30: 0, dryAt30: 0, halfDistance: 0, mixed: .zero, red: lch(lab(red)), blue: lch(lab(blue)),
                              conservationError: 0, lifted: 0)
        let scene = Scenes.canvasWetblend
        try SceneMeasures.play(scene, on: session, times: scene.frameTimes) { _, session in
            guard let fields = try session.paintFields(), let colours = try session.paintColours() else { return }
            let cells = Float(fields.width) / Scenes.canvasWidth
            let w = Scenes.wetBlend
            let redHalf: Float = 35
            // Mean red share over the blue stroke's middle (±30 px) in a 6 px band `d` px past the red.
            func band(x: Float, redY: Float, d: Float) -> Double {
                var sum = 0.0, count = 0
                for y in Int((redY + redHalf + d - 3) * cells)..<Int((redY + redHalf + d + 3) * cells) {
                    for cx in Int((x - 30) * cells)..<Int((x + 30) * cells) {
                        let index = y * fields.width + cx
                        guard fields.thickness[index] > 0.05 else { continue }
                        sum += share(colours[index]); count += 1
                    }
                }
                return sum / Double(max(count, 1))
            }
            result.wetAt30 = band(x: w.wetBlueX, redY: w.wetRedY, d: 30)
            // The red share over the blue stroke (±40 px) from the crossing's edge to 120 px past it.
            let a0 = Int((w.wetRedY + redHalf) * cells), a1 = Int((w.wetRedY + redHalf + 120) * cells)
            let c0 = Int((w.wetBlueX - 40) * cells), c1 = Int((w.wetBlueX + 40) * cells)
            var map = [Double](repeating: 0, count: (a1 - a0) * (c1 - c0))
            for a in 0..<(a1 - a0) { for c in 0..<(c1 - c0) { map[a * (c1 - c0) + c] = share(colours[(a0 + a) * fields.width + c0 + c]) } }
            let value = { (a: Int, c: Int) in map[a * (c1 - c0) + c] }
            result.streakAlong = correlationLength(value, alongCount: a1 - a0, acrossCount: c1 - c0, alongLags: true) / Double(cells)
            result.streakAcross = correlationLength(value, alongCount: a1 - a0, acrossCount: c1 - c0, alongLags: false) / Double(cells)
            var profile: [Double] = []
            let r0 = Int((w.wetRedY + redHalf + 27) * cells), r1 = Int((w.wetRedY + redHalf + 33) * cells)
            for c in c0..<c1 {
                var sum = 0.0
                for y in r0..<r1 { sum += share(colours[y * fields.width + c]) }
                profile.append(sum / Double(r1 - r0))
            }
            let mean = profile.reduce(0, +) / Double(profile.count)
            result.acrossVariation = deviation(profile) / max(mean, 1e-9)
            result.dryAt30 = band(x: w.dryBlueX, redY: w.dryRedY, d: 30)
            result.halfDistance = 400
            var d: Float = 30
            while d <= 400 {
                if band(x: w.wetBlueX, redY: w.wetRedY, d: d) <= result.wetAt30 / 2 { result.halfDistance = Double(d); break }
                d += 5
            }
            // The wet crossing: cells mixed between a quarter and three quarters red.
            var sum = SIMD3<Double>.zero, all = SIMD3<Double>.zero, count = 0, allCount = 0
            for y in Int((w.wetRedY - 25) * cells)..<Int((w.wetRedY + 25) * cells) {
                for x in Int((w.wetBlueX - 30) * cells)..<Int((w.wetBlueX + 30) * cells) {
                    let c = colours[y * fields.width + x], l = lab(c)
                    all += l; allCount += 1
                    let s = share(c)
                    if s >= 0.25 && s <= 0.75 { sum += l; count += 1 }
                }
            }
            result.mixed = lch(count > 0 ? sum / Double(count) : all / Double(max(allCount, 1)))
            if let totals = try session.paintPickupTotals() {
                let lifted = Double(totals.lifted)
                result.lifted = lifted
                result.conservationError = abs(lifted - Double(totals.laid) - Double(totals.emptied) - Double(totals.carried)) / max(lifted, 1e-9)
            }
        }
        return result
    }

    // MARK: - Palette knife (step 3.37, 3.38)

    public struct Knife {
        /// Target A: paint height deviation inside the loaded stroke (10% to 75% along, before it
        /// runs thin; per column, 4 px in from each painted side), canvas px; mean height there.
        public var planeDeviation: Double
        public var planeMean: Double
        /// The 3.28 ridge counter across the inside, on each of five lines along it.
        public var ridges: [Int]
        /// Mean of the side lips' peak heights (per column, the highest point from 4 px inside each
        /// painted side outward) over the inside's mean height.
        public var sideRatio: Double
        /// Standard deviation of each side edge's position (where the paint falls through 30% of
        /// the plane's mean, between cells), canvas px; the mean of the two sides.
        public var edgeDeviation: Double
        /// Share of the blade's band (±20 px) covered (paint 63% opaque or more) over the stroke's
        /// last 20%.
        public var endCoverage: Double
        /// Target B: mean thickness under the clean knife (its middle, 6 px in from the blade's ends,
        /// over the blue stroke's middle ±20 px) before and after, on the wet and the dried stroke.
        public var wetBefore: Double
        public var wetAfter: Double
        public var dryBefore: Double
        public var dryAfter: Double
        /// Pearson correlation of the residue's coverage with the weave's depth (1 - height) under
        /// the wet scrape (same region): positive when the film stays in the valleys.
        public var residueCorrelation: Double
        /// Standard deviation of the wet scrape's two edges (where the paint rises through half the
        /// stroke's thickness before, outward from the track's centre), canvas px, over the blue
        /// stroke's middle ±25 px; the mean of the two sides.
        public var scrapeEdgeDeviation: Double
        /// Paint volume around the wet crossing (240 px wide, the knife's whole path and 60 px
        /// beyond) before and after: |after - before| / before.
        public var conservationError: Double
        public var wetDrop: Double { 1 - wetAfter / max(wetBefore, 1e-9) }
        public var dryChange: Double { abs(dryAfter / max(dryBefore, 1e-9) - 1) }
    }

    static func pearson(_ a: [Double], _ b: [Double]) -> Double {
        let ma = a.reduce(0, +) / Double(max(a.count, 1)), mb = b.reduce(0, +) / Double(max(b.count, 1))
        var sab = 0.0, saa = 0.0, sbb = 0.0
        for i in a.indices {
            sab += (a[i] - ma) * (b[i] - mb); saa += (a[i] - ma) * (a[i] - ma); sbb += (b[i] - mb) * (b[i] - mb)
        }
        return sab / max((saa * sbb).squareRoot(), 1e-12)
    }

    /// Plays `Scenes.canvasKnife` and measures the loaded plane and the two scrapes.
    public static func knife(_ session: OffscreenSession) throws -> Knife {
        var result = Knife(planeDeviation: 0, planeMean: 0, ridges: [], sideRatio: 0, edgeDeviation: 0, endCoverage: 0,
                           wetBefore: 0, wetAfter: 0, dryBefore: 0, dryAfter: 0, residueCorrelation: 0,
                           scrapeEdgeDeviation: 0, conservationError: 0)
        let scene = Scenes.canvasKnife, k = Scenes.knife
        let end = scene.frameTimes.last ?? 7
        var volumeBefore = 0.0
        let coverDepth = Double(session.material.paint?.coverDepth ?? 0.4)
        try SceneMeasures.play(scene, on: session, times: [Scenes.knifeTimes.beforeWetKnife, Scenes.knifeTimes.beforeDryKnife, end]) { time, session in
            guard let fields = try session.paintFields() else { return }
            let cells = Float(fields.width) / Scenes.canvasWidth
            func at(_ x: Int, _ y: Int) -> Double { Double(fields.thickness[y * fields.width + x]) }
            func mean(x: Float, halfWidth: Float, y: Float, halfHeight: Float) -> Double {
                var sum = 0.0, count = 0
                for cy in Int((y - halfHeight) * cells)..<Int((y + halfHeight) * cells) {
                    for cx in Int((x - halfWidth) * cells)..<Int((x + halfWidth) * cells) { sum += at(cx, cy); count += 1 }
                }
                return sum / Double(max(count, 1))
            }
            let inner = KnifeModel.width / 2 - 6
            let volumeBox = { () -> Double in
                var sum = 0.0
                for cy in Int((k.wetY - k.knifeReach - 60) * cells)..<Int((k.wetY + k.knifeReach + 60) * cells) {
                    for cx in Int((k.knifeX - 120) * cells)..<Int((k.knifeX + 120) * cells) { sum += at(cx, cy) }
                }
                return sum
            }
            if time == Scenes.knifeTimes.beforeWetKnife {
                result.wetBefore = mean(x: k.knifeX, halfWidth: inner, y: k.wetY, halfHeight: 20)
                volumeBefore = volumeBox()
                return
            }
            if time == Scenes.knifeTimes.beforeDryKnife {
                result.wetAfter = mean(x: k.knifeX, halfWidth: inner, y: k.wetY, halfHeight: 20)
                result.conservationError = abs(volumeBox() - volumeBefore) / max(volumeBefore, 1e-9)
                result.dryBefore = mean(x: k.knifeX, halfWidth: inner, y: k.dryY, halfHeight: 20)
                // The residue against the weave's depth, under the track.
                var cover: [Double] = [], depth: [Double] = []
                for cy in Int((k.wetY - 20) * cells)..<Int((k.wetY + 20) * cells) {
                    for cx in Int((k.knifeX - inner) * cells)..<Int((k.knifeX + inner) * cells) {
                        cover.append(1 - exp(-at(cx, cy) / coverDepth))
                        depth.append(1 - Double(fields.weave[cy * fields.width + cx]))
                    }
                }
                result.residueCorrelation = pearson(cover, depth)
                // The scrape's edges: from the track's centre outward, where the paint first rises
                // through half the stroke's thickness before.
                let level = 0.5 * result.wetBefore
                var edges: [[Double]] = [[], []]
                let centre = Int(k.knifeX * cells)
                for cy in Int((k.wetY - 25) * cells)..<Int((k.wetY + 25) * cells) {
                    for (side, step) in [-1, 1].enumerated() {
                        var cx = centre
                        while abs(cx - centre) < Int(40 * cells), at(cx + step, cy) < level { cx += step }
                        let a = at(cx, cy), b = at(cx + step, cy)
                        let f = b > a ? (level - a) / (b - a) : 0
                        edges[side].append((Double(cx) + Double(step) * min(max(f, 0), 1)) / Double(cells))
                    }
                }
                result.scrapeEdgeDeviation = (deviation(edges[0]) + deviation(edges[1])) / 2
                return
            }
            result.dryAfter = mean(x: k.knifeX, halfWidth: inner, y: k.dryY, halfHeight: 20)
            // The loaded stroke, column by column: its painted sides, and the inside 4 px in from them.
            let x0 = Int((k.whiteStart + 0.1 * k.whiteLength) * cells), x1 = Int((k.whiteStart + 0.75 * k.whiteLength) * cells)
            let band0 = Int((k.whiteY - 40) * cells), band1 = Int((k.whiteY + 40) * cells)
            let margin = Int((4 * cells).rounded())
            var columns: [(x: Int, first: Int, last: Int)] = []
            for x in x0..<x1 {
                let rows = (band0..<band1).filter { at(x, $0) > 0.05 }
                guard let first = rows.first, let last = rows.last, last - first > 2 * margin + 2 else { continue }
                columns.append((x, first, last))
            }
            var values: [Double] = []
            for c in columns { for y in (c.first + margin)...(c.last - margin) { values.append(at(c.x, y)) } }
            result.planeDeviation = deviation(values)
            result.planeMean = values.reduce(0, +) / Double(max(values.count, 1))
            result.ridges = (0..<5).map { line in
                let c = columns[columns.count * (2 * line + 1) / 10]
                return peaks(((c.first + margin)...(c.last - margin)).map { at(c.x, $0) }, prominence: 0.3 * result.planeMean).count
            }
            var sides: [Double] = []
            var edges: [[Double]] = [[], []]
            let level = 0.3 * result.planeMean
            for c in columns {
                sides.append((c.first...(c.first + margin)).map { at(c.x, $0) }.max() ?? 0)
                sides.append(((c.last - margin)...c.last).map { at(c.x, $0) }.max() ?? 0)
                // Sub-cell edges: where the paint crosses `level`, from outside inward.
                for (side, start, step) in [(0, c.first, 1), (1, c.last, -1)] {
                    var y = start - step
                    while at(c.x, y + step) < level, abs(y - start) < margin * 2 { y += step }
                    let a = at(c.x, y), b = at(c.x, y + step)
                    let f = b > a ? (level - a) / (b - a) : 0
                    edges[side].append((Double(y) + Double(step) * min(max(f, 0), 1)) / Double(cells))
                }
            }
            result.sideRatio = sides.reduce(0, +) / Double(max(sides.count, 1)) / max(result.planeMean, 1e-9)
            result.edgeDeviation = (deviation(edges[0]) + deviation(edges[1])) / 2
            // The last 20%, over the blade's band.
            var covered = 0, total = 0
            for x in Int((k.whiteStart + 0.8 * k.whiteLength) * cells)..<Int((k.whiteStart + k.whiteLength) * cells) {
                for y in Int((k.whiteY - 20) * cells)..<Int((k.whiteY + 20) * cells) {
                    total += 1
                    if 1 - exp(-at(x, y) / coverDepth) >= 0.63 { covered += 1 }
                }
            }
            result.endCoverage = Double(covered) / Double(max(total, 1))
        }
        return result
    }
}
