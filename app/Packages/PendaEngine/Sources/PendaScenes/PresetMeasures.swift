import Foundation
import PendaEngine
import simd

/// Measures of the three v1 presets (steps 3.54, 3.55): linen, milk in tea and suminagashi.
public enum PresetMeasures {
    public enum PresetError: Error { case wrongMaterial }

    // MARK: - Linen

    /// A paint material's weave, read from its generated weave height (0...1, on the surface grid).
    public struct Weave: Sendable {
        /// The weave's dominant thread period, canvas px: the strongest peak of the row and column
        /// power spectra (averaged over the middle 1024 cells square), wavelengths 2.5 to 20 px.
        public var period: Double
        /// Thread irregularity: the coefficient of variation (SD / mean) of the weave's local
        /// maxima along rows and columns (each thread's crest).
        public var crestVariation: Double
        /// Slubs: the share of crests standing 20% or more above the median crest.
        public var slubShare: Double
        /// The primed ground, CIELAB (D65).
        public var ground: SIMD3<Double>
        /// The strongest wavelength within ±25% of the material's thread size, px, and its power over
        /// the dominant peak's.
        public var threadPeriod: Double
        public var threadPower: Double
    }

    /// The weave of the material in `session` (a paint material), on bare canvas.
    public static func weave(_ session: OffscreenSession) throws -> Weave {
        try session.run(until: 0.05)
        guard let fields = try session.paintFields(), let paint = session.material.paint else { throw PresetError.wrongMaterial }
        let width = fields.width, height = fields.height
        let pxPerCell = Double(OffscreenSession.canvas.width) / Double(width)
        let n = 1024
        let x0 = width / 2 - n / 2, y0 = height / 2 - n / 2
        func value(_ x: Int, _ y: Int) -> Double { Double(fields.weave[(y0 + y) * width + x0 + x]) }
        // Power spectra along rows and along columns (a plain DFT per frequency, averaged over lines).
        var power = [Double](repeating: 0, count: n / 2 + 1)
        let lines = stride(from: 0, to: n, by: 8)
        for line in lines {
            for direction in 0..<2 {
                var samples = (0..<n).map { k in direction == 0 ? value(k, line) : value(line, k) }
                let mean = samples.reduce(0, +) / Double(n)
                for k in 0..<n {
                    samples[k] = (samples[k] - mean) * 0.5 * (1 - cos(2 * .pi * Double(k) / Double(n)))
                }
                for f in 1...(n / 2) {
                    let wavelength = Double(n) / Double(f) * pxPerCell
                    guard wavelength >= 2.5, wavelength <= 20 else { continue }
                    var re = 0.0, im = 0.0
                    let w = 2 * Double.pi * Double(f) / Double(n)
                    for k in 0..<n {
                        re += samples[k] * cos(w * Double(k))
                        im -= samples[k] * sin(w * Double(k))
                    }
                    power[f] += re * re + im * im
                }
            }
        }
        // The peak, refined by a parabola through its neighbours.
        let best = power.indices.max { power[$0] < power[$1] } ?? 1
        var peak = Double(best)
        if best > 1, best < n / 2 {
            let a = power[best - 1], b = power[best], c = power[best + 1]
            let denominator = a - 2 * b + c
            if denominator != 0 { peak += 0.5 * (a - c) / denominator }
        }
        let period = Double(n) / peak * pxPerCell
        let size = Double(paint.weaveSize)
        let near = power.indices.filter { f in
            f > 0 && Double(n) / Double(f) * pxPerCell >= 0.75 * size && Double(n) / Double(f) * pxPerCell <= 1.25 * size
        }
        let thread = near.max { power[$0] < power[$1] } ?? best
        let threadPeriod = Double(n) / Double(thread) * pxPerCell
        let threadPower = power[thread] / max(power[best], 1e-12)
        // Crests: local maxima along rows and columns, over the whole field's middle.
        var crests: [Double] = []
        for y in stride(from: 1, to: n - 1, by: 3) {
            for x in 1..<(n - 1) {
                let v = value(x, y)
                if v > value(x - 1, y) && v >= value(x + 1, y) && v > 0.2 { crests.append(v) }
                if v > value(x, y - 1) && v >= value(x, y + 1) && v > 0.2 { crests.append(v) }
            }
        }
        let mean = crests.reduce(0, +) / Double(max(crests.count, 1))
        let sd = (crests.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(max(crests.count, 1))).squareRoot()
        let median = crests.sorted()[crests.count / 2]
        let slubs = Double(crests.filter { $0 >= 1.2 * median }.count) / Double(max(crests.count, 1))
        let hex = paint.canvasColourHex
        let srgb = SIMD3<Float>(Float((hex >> 16) & 0xFF), Float((hex >> 8) & 0xFF), Float(hex & 0xFF)) / 255
        return Weave(period: period, crestVariation: sd / max(mean, 1e-9), slubShare: slubs, ground: Self.lab(srgb: srgb),
                     threadPeriod: threadPeriod, threadPower: threadPower)
    }

    /// Step 3.55, target A: linen's dry brush (`Scenes.linenDrybrush` at 5 s), measured as Canvas's
    /// (CanvasMeasures.thinDrag): the share of painted cells partly covered (0.1 to 0.9) and the
    /// luminance peak at linen's own thread wavelengths inside the stroke and on bare linen beside
    /// it. The band is Canvas's (5 to 8 px for 6 px threads) scaled to the material's thread size.
    public static func linenDrag(_ session: OffscreenSession) throws -> CanvasMeasures.Drag {
        guard let paint = session.material.paint else { throw PresetError.wrongMaterial }
        let size = Double(paint.weaveSize)
        var result: CanvasMeasures.Drag?
        try SceneMeasures.play(Scenes.linenDrybrush, on: session, times: [5]) { _, session in
            let half = Float(100) / 2 * 0.8
            let top = Scenes.centre.y - Scenes.canvasLength / 2, bottom = Scenes.centre.y + Scenes.canvasLength / 2
            result = try CanvasMeasures.drag(session, alongX: false, start: top + 100, end: bottom - 100, centre: Scenes.centre.x,
                                             half: half, segmentsFrom: top + 50, segmentsTo: bottom - 50,
                                             crop: (Int(Scenes.centre.x) - 32, Int(Scenes.centre.y) - 256, 64, 512),
                                             bareCrop: (Int(Scenes.centre.x) + 120, Int(Scenes.centre.y) - 256),
                                             weaveBand: (5 * size / 6, 8 * size / 6))
        }
        guard let result else { throw PresetError.wrongMaterial }
        return result
    }

    /// CIELAB (D65) of an sRGB colour.
    public static func lab(srgb: SIMD3<Float>) -> SIMD3<Double> {
        func linear(_ c: Float) -> Double {
            let v = Double(c)
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let r = linear(srgb.x), g = linear(srgb.y), b = linear(srgb.z)
        let x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116 }
        return SIMD3(116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)))
    }

    // MARK: - Milk in tea

    /// Milk in the tea at one time.
    public struct Milk: Sendable {
        public var time: Double
        /// The milk's centre of mass, canvas px, and its total (dye units).
        public var centre: SIMD2<Float>
        public var total: Double
        /// Where the milk shows: dye area above density 0.05, canvas px².
        public var area: Double
        /// The ink in slots 1 to 3 (should be none: milk is the only ink).
        public var otherInk: Double
    }

    /// Plays the milk-in-tea scene, measuring at each of its frames.
    public static func milk(_ session: OffscreenSession) throws -> [Milk] {
        var result: [Milk] = []
        let scene = Scenes.milkInTea
        try SceneMeasures.play(scene, on: session, times: scene.frameTimes) { time, session in
            let centre = try session.inkCentre(slot: 3)
            let field = try session.inkField(slot: 3)
            let scale = Double(OffscreenSession.canvas.width) / Double(field.width)
            let area = Double(field.density.filter { $0 > SceneMeasures.inkThreshold }.count) * scale * scale
            var other = 0.0
            for slot in 0..<3 {
                other += try session.inkField(slot: slot).density.reduce(0.0) { $0 + Double(max($1, 0)) }
            }
            result.append(Milk(time: time, centre: centre?.position ?? .zero, total: centre?.total ?? 0, area: area, otherInk: other))
        }
        return result
    }

    // MARK: - Suminagashi

    /// Suminagashi's rings (step 3.55) at one frame of its scene.
    public struct Rings: Sendable {
        public var time: Double
        /// The sumi rings expected (one per sumi drop laid by then), the sumi regions found (each
        /// ring one region: 8-connected, at least half covered, 200 px or more) and the rings among
        /// them (regions going all the way round: their outline found in 330 or more of 360
        /// directions about their own centre).
        public var expected: Int
        public var regions: Int
        public var rings: Int
        /// Each ring's outline radius (its farthest px in each degree about its own centre): its
        /// SD over its mean, how far it has bent from a circle. The least and the median over the
        /// rings, and the outermost ring's.
        public var leastBend: Double
        public var medianBend: Double
        public var outerBend: Double
        /// The spacing between neighbouring rings (outline to outline, in each degree about the
        /// sumi's centre of mass, where both have one): SD over mean over all of them; and the
        /// median over neighbouring pairs of that pair's own variation around the rings (how
        /// unevenly two rings drift apart).
        public var spacingVariation: Double
        public var pairSpacingVariation: Double
        /// Sumi's and indigo's areas over their drops' π r² (each colour's area kept).
        public var sumiArea: Double
        public var indigoArea: Double
        /// The widest 10–90% boundary of sumi and of indigo, px (rings never cross or smear).
        public var sumiBoundary: Float
        public var indigoBoundary: Float
        /// The pattern's share of the tray: paint, and water enclosed by paint (not reachable from
        /// the tray's edge without crossing paint).
        public var pattern: Double
        /// The drift's fastest point now, px/s.
        public var topSpeed: Float
        /// The rings' median width (area over the outline's mean circumference), px.
        public var medianWidth: Double
    }

    /// Plays the suminagashi scene, measuring at each of its frames (10, 30 and 60 s).
    public static func rings(_ session: OffscreenSession) throws -> [Rings] {
        guard let marbling = session.marbling else { throw MarblingMeasures.MeasureError.notMarbling }
        let scene = Scenes.suminagashi
        var result: [Rings] = []
        try SceneMeasures.play(scene, on: session, times: scene.frameTimes) { time, session in
            let picture = try MarblingMeasures.Picture(session)
            result.append(measure(picture, time: time, marbling: marbling))
        }
        return result
    }

    static func measure(_ picture: MarblingMeasures.Picture, time: Double, marbling: MarblingSimulation) -> Rings {
        let sumi: UInt8 = 1, indigo: UInt8 = 2
        let radius = Double(Scenes.suminagashiRadius)
        let laidA = min(Int(((time - 0.001) / Scenes.suminagashiEvery).rounded(.down)) + 1, Scenes.suminagashiDrops)
        let laidB = time < Scenes.suminagashiSecondStart ? 0
            : min(Int(((time - Scenes.suminagashiSecondStart) / Scenes.suminagashiEvery).rounded(.down)) + 1, Scenes.suminagashiSecondDrops)
        let sumiDrops = (laidA + 1) / 2, indigoDrops = (laidB + 1) / 2
        let width = picture.width, height = picture.height, count = width * height
        let mask = (0..<count).map { picture.cover(sumi, $0) >= 0.5 }
        var total = 0.0, sum = SIMD2<Double>(0, 0)
        for i in 0..<count where mask[i] {
            total += 1
            sum += SIMD2(Double(i % width) + 0.5, Double(i / width) + 0.5)
        }
        let centre = sum / max(total, 1)
        // Sumi regions, 8-connected.
        var label = [Int32](repeating: -1, count: count)
        var regions: [[Int]] = []
        for seed in 0..<count where mask[seed] && label[seed] < 0 {
            var pixels: [Int] = [], stack = [seed]
            label[seed] = Int32(regions.count)
            while let i = stack.popLast() {
                pixels.append(i)
                let x = i % width, y = i / width
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, ny >= 0, nx < width, ny < height else { continue }
                        let j = ny * width + nx
                        if mask[j] && label[j] < 0 { label[j] = Int32(regions.count); stack.append(j) }
                    }
                }
            }
            regions.append(pixels)
        }
        regions = regions.filter { $0.count >= 200 }
        // The farthest px in each degree about `about`.
        func outline(_ pixels: [Int], about: SIMD2<Double>) -> [Double?] {
            var far = [Double?](repeating: nil, count: 360)
            for i in pixels {
                let d = SIMD2(Double(i % width) + 0.5, Double(i / width) + 0.5) - about
                var degree = Int((atan2(d.y, d.x) / (2 * .pi) * 360).rounded(.down))
                if degree < 0 { degree += 360 }
                let r = simd_length(d)
                far[min(degree, 359)] = max(far[min(degree, 359)] ?? 0, r)
            }
            return far
        }
        func variation(_ values: [Double]) -> Double {
            guard values.count > 1 else { return 0 }
            let mean = values.reduce(0, +) / Double(values.count)
            let sd = (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot()
            return sd / max(abs(mean), 1e-9)
        }
        func median(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.sorted()[values.count / 2] }
        var bends: [(radius: Double, bend: Double)] = [], widths: [Double] = []
        var shared: [(mean: Double, far: [Double?])] = []
        for pixels in regions {
            var own = SIMD2<Double>(0, 0)
            for i in pixels { own += SIMD2(Double(i % width) + 0.5, Double(i / width) + 0.5) }
            own /= Double(pixels.count)
            let far = outline(pixels, about: own).compactMap { $0 }
            guard far.count >= 330 else { continue }
            let mean = far.reduce(0, +) / Double(far.count)
            bends.append((mean, variation(far)))
            widths.append(Double(pixels.count) / (2 * .pi * mean))
            let common = outline(pixels, about: centre)
            let found = common.compactMap { $0 }
            shared.append((found.reduce(0, +) / Double(max(found.count, 1)), common))
        }
        bends.sort { $0.radius < $1.radius }
        shared.sort { $0.mean < $1.mean }
        var spacings: [Double] = [], pairs: [Double] = []
        for (inner, outer) in zip(shared, shared.dropFirst()) {
            let gaps = (0..<360).compactMap { k -> Double? in
                guard let a = inner.far[k], let b = outer.far[k] else { return nil }
                return b - a
            }
            spacings += gaps
            pairs.append(variation(gaps))
        }
        // The pattern: water reachable from the edge (4-connected, under half painted) is outside.
        let painted = (0..<count).map { picture.cover(sumi, $0) + picture.cover(indigo, $0) + picture.cover(3, $0) >= 0.5 }
        var outside = [Bool](repeating: false, count: count)
        var stack: [Int] = []
        for x in 0..<width { stack.append(x); stack.append((height - 1) * width + x) }
        for y in 0..<height { stack.append(y * width); stack.append(y * width + width - 1) }
        while let i = stack.popLast() {
            guard !outside[i], !painted[i] else { continue }
            outside[i] = true
            let x = i % width, y = i / width
            if x > 0 { stack.append(i - 1) }
            if x < width - 1 { stack.append(i + 1) }
            if y > 0 { stack.append(i - width) }
            if y < height - 1 { stack.append(i + width) }
        }
        let pattern = Double(outside.filter { !$0 }.count) / Double(count)
        var top: Float = 0
        for y in stride(from: 0, through: height, by: 32) {
            for x in stride(from: 0, through: width, by: 32) {
                top = max(top, simd_length(marbling.driftVelocity(at: SIMD2(Float(x), Float(y)), time: time)))
            }
        }
        return Rings(time: time, expected: sumiDrops, regions: regions.count, rings: bends.count,
                     leastBend: bends.map(\.bend).min() ?? 0, medianBend: median(bends.map(\.bend)), outerBend: bends.last?.bend ?? 0,
                     spacingVariation: variation(spacings), pairSpacingVariation: median(pairs),
                     sumiArea: picture.area(sumi) / (Double(sumiDrops) * .pi * radius * radius),
                     indigoArea: indigoDrops == 0 ? 1 : picture.area(indigo) / (Double(indigoDrops) * .pi * radius * radius),
                     sumiBoundary: picture.boundaryWidth(sumi).widest,
                     indigoBoundary: indigoDrops == 0 ? 0 : picture.boundaryWidth(indigo).widest,
                     pattern: pattern, topSpeed: top, medianWidth: median(widths))
    }

    /// The tools on suminagashi after its scene's 8 s, each against a session left alone to the
    /// same time (the water drifts in all three): a rake pull through the rings changes how many px
    /// (none: it does nothing) and adds how many operations; a stylus stroke changes how many px.
    public static func tools(alone: OffscreenSession, rake: OffscreenSession, stylus: OffscreenSession) throws
        -> (rakePixels: Int, rakeOperations: Int, stylusPixels: Int) {
        let end = 8.75
        func play(_ session: OffscreenSession, tool: String?) throws -> (MarblingMeasures.Picture, Int) {
            guard let marbling = session.marbling else { throw MarblingMeasures.MeasureError.notMarbling }
            var scene = Scenes.suminagashi
            if let tool {
                let p = Scenes.suminagashiPoint
                scene.events = Scenes.stroke(id: 900, from: 8.05, duration: 0.5, tool: tool) { s in
                    SIMD2(p.x - 300 + 600 * Float(s), p.y + 20)
                }
            }
            var picture: MarblingMeasures.Picture?
            try SceneMeasures.play(scene, on: session, times: [end]) { _, session in
                picture = try MarblingMeasures.Picture(session)
            }
            return (picture!, marbling.operationCount)
        }
        func differing(_ a: MarblingMeasures.Picture, _ b: MarblingMeasures.Picture) -> Int {
            a.first.indices.filter { a.first[$0] != b.first[$0] }.count
        }
        let (base, baseOperations) = try play(alone, tool: nil)
        let (raked, rakeOperations) = try play(rake, tool: "comb")
        let (styled, _) = try play(stylus, tool: "finger")
        return (differing(base, raked), rakeOperations - baseOperations, differing(base, styled))
    }
}
