import Accelerate
import Foundation
import PendaEngine
import simd

/// Marbling measures (step 3.43), read from the live picture: per canvas px a colour, a second one at
/// edges and its coverage. A colour's field f is how much of each px it covers (0...1).
public enum MarblingMeasures {
    public struct Picture {
        public var width: Int
        public var height: Int
        public var first: [UInt8]
        public var second: [UInt8]
        public var coverage: [UInt8]

        public init(_ session: OffscreenSession) throws {
            guard let picture = try session.marblingPicture() else { throw MeasureError.notMarbling }
            width = picture.width
            height = picture.height
            first = picture.first
            second = picture.second
            coverage = picture.coverage
        }

        /// How much of px `index` colour `colour` (1-based) covers.
        public func cover(_ colour: UInt8, _ index: Int) -> Float {
            let c = Float(coverage[index]) / 255
            return (first[index] == colour ? 1 - c : 0) + (second[index] == colour ? c : 0)
        }

        /// The area of `colour`, px², over the whole canvas or where `inside` holds.
        public func area(_ colour: UInt8, inside: ((Int, Int) -> Bool)? = nil) -> Double {
            var total = 0.0
            for y in 0..<height {
                for x in 0..<width {
                    if let inside, !inside(x, y) { continue }
                    total += Double(cover(colour, y * width + x))
                }
            }
            return total
        }

        /// The widest 10–90% boundary of `colour`, px: on 64 px tiles, the px in transition
        /// (0.1 < f < 0.9) over the boundary's length (marching squares at f = ½), for tiles with at
        /// least 24 px of boundary; the widest tile. A px in transition counts only on an edge between
        /// solid paint and none: the colour crosses ½ within its 3×3 neighbourhood, and within its 5×5
        /// it both covers 90% of some px and 10% or less of another. A film thinner than a px (step
        /// 3.44: the stone base squeezes early drops into such veins) has no solid side to measure an
        /// edge's width from, and is not counted.
        public func boundaryWidth(_ colour: UInt8) -> (widest: Float, mean: Float) {
            let tile = 64
            var widest: Float = 0
            var band = 0.0, length = 0.0
            for ty in stride(from: 0, to: height - 1, by: tile) {
                for tx in stride(from: 0, to: width - 1, by: tile) {
                    var tileBand = 0.0, tileLength = 0.0
                    for y in ty..<min(ty + tile, height - 1) {
                        for x in tx..<min(tx + tile, width - 1) {
                            let i = y * width + x
                            let f00 = cover(colour, i), f10 = cover(colour, i + 1)
                            let f01 = cover(colour, i + width), f11 = cover(colour, i + width + 1)
                            if f00 > 0.1 && f00 < 0.9 && isEdge(colour, x, y) { tileBand += 1 }
                            tileLength += Double(MarblingMeasures.contour(f00, f10, f01, f11))
                        }
                    }
                    band += tileBand
                    length += tileLength
                    if tileLength >= 24 {
                        widest = max(widest, Float(tileBand / tileLength))
                    }
                }
            }
            return (widest, Float(band / max(length, 1)))
        }

        /// How smooth the colour boundaries are (step 3.44): in a 1200 px square in the middle, each
        /// colour's ½ contour (marching squares) is chained into lines; every point with 4 px of line
        /// either side is compared with the mean of the line within ±4 px of it (an 8 px smoothing).
        /// The RMS distance, px, over all colours, and how many points. A staircase of px steps
        /// scores about 0.3–0.5; a smooth curve of radius R about 2.7/R.
        /// How sharply the colour boundaries turn (step 3.45): in the same 1200 px square, every point
        /// of each colour's ½ contour with 4 px of line either side; the angle between the chord of
        /// the 4 px before it and the chord of the 4 px after it (the turn over 4 px of contour),
        /// degrees. Points within `exclusion` px of an x in `tineLines` are left out (the rake's own
        /// tines pull sharp feathers), and (step MK3) points whose 4 px of contour either side cross
        /// a y in `stylusRows`, the exact paths of stylus strokes, where Jaffer's V is sharp by
        /// design. The largest, the 99.9th percentile, and how many points.
        public func turning(tineLines: [Float] = [], stylusRows: [Float] = [], exclusion: Float = 6, solidity: Float = 3, side: Int = 1200)
            -> (largest: Float, p999: Float, points: Int) {
            let x0 = (width - side) / 2, y0 = (height - side) / 2
            var angles: [Float] = []
            let span: Float = 4
            for colour in UInt8(1)...4 {
                for line in contourLines(colour, x0: x0, y0: y0, side: side) {
                    var arc = [Float](repeating: 0, count: line.count)
                    for i in 1..<line.count { arc[i] = arc[i - 1] + simd_distance(line[i], line[i - 1]) }
                    guard let total = arc.last, total > 2 * span else { continue }
                    // The point at arc length a along the line (linear between points).
                    var cursor = 0
                    func point(at a: Float, from start: Int) -> SIMD2<Float> {
                        var j = start
                        while j + 1 < line.count, arc[j + 1] < a { j += 1 }
                        while j > 0, arc[j] > a { j -= 1 }
                        let length = arc[min(j + 1, line.count - 1)] - arc[j]
                        let t = length > 0 ? (a - arc[j]) / length : 0
                        return line[j] + (line[min(j + 1, line.count - 1)] - line[j]) * min(max(t, 0), 1)
                    }
                    for i in line.indices where arc[i] >= span && arc[i] <= total - span {
                        let p = line[i]
                        if tineLines.contains(where: { abs(p.x - $0) <= exclusion }) { continue }
                        cursor = i
                        let start = point(at: arc[i] - span, from: cursor), end = point(at: arc[i] + span, from: cursor)
                        let low = min(start.y, end.y, p.y), high = max(start.y, end.y, p.y)
                        if stylusRows.contains(where: { $0 >= low && $0 <= high }) { continue }
                        let before = p - start
                        let after = end - p
                        let lengths = simd_length(before) * simd_length(after)
                        guard lengths > 1e-6 else { continue }
                        // Only edges between solid paint and none 3 px either side (a film or vein
                        // thinner than that has tips and junctions of its own, not corners).
                        let tangent = simd_normalize(before / simd_length(before) + after / simd_length(after) + SIMD2(1e-6, 0))
                        let normal = SIMD2(-tangent.y, tangent.x)
                        func coverAt(_ q: SIMD2<Float>) -> Float {
                            let x = min(max(Int(q.x), 0), width - 1), y = min(max(Int(q.y), 0), height - 1)
                            return cover(colour, y * width + x)
                        }
                        let a = coverAt(p + normal * solidity), b = coverAt(p - normal * solidity)
                        if solidity > 0, !((a >= 0.9 && b <= 0.1) || (b >= 0.9 && a <= 0.1)) { continue }
                        let cosine = min(max(simd_dot(before, after) / lengths, -1), 1)
                        angles.append(acos(cosine) * 180 / .pi)
                    }
                }
            }
            guard !angles.isEmpty else { return (0, 0, 0) }
            angles.sort()

            return (angles[angles.count - 1], angles[min(angles.count * 999 / 1000, angles.count - 1)], angles.count)
        }

        public func roughness(window: Float = 8, side: Int = 1200) -> (rms: Float, points: Int) {
            let x0 = (width - side) / 2, y0 = (height - side) / 2
            var sum = 0.0, count = 0
            for colour in UInt8(1)...4 {
                for line in contourLines(colour, x0: x0, y0: y0, side: side) {
                    // Arc length along the line.
                    var arc = [Float](repeating: 0, count: line.count)
                    for i in 1..<line.count { arc[i] = arc[i - 1] + simd_distance(line[i], line[i - 1]) }
                    let half = window / 2
                    guard let total = arc.last, total >= 4 * half else { continue }
                    var low = 0, high = 0
                    var running = SIMD2<Double>(0, 0)
                    for i in line.indices {
                        while high < line.count, arc[high] <= arc[i] + half {
                            running += SIMD2<Double>(line[high]); high += 1
                        }
                        while arc[low] < arc[i] - half {
                            running -= SIMD2<Double>(line[low]); low += 1
                        }
                        guard arc[i] >= half, arc[i] <= total - half else { continue }
                        let mean = running / Double(high - low)
                        let d = simd_distance(SIMD2<Double>(line[i]), mean)
                        sum += d * d
                        count += 1
                    }
                }
            }
            return (Float((sum / Double(max(count, 1))).squareRoot()), count)
        }

        /// The ½ contour of `colour` in a square, as lines of points (canvas px).
        func contourLines(_ colour: UInt8, x0: Int, y0: Int, side: Int) -> [[SIMD2<Float>]] {
            // Crossings sit on grid edges between px centres: edge id 2·i for the one going right
            // from px i, 2·i + 1 for the one going down.
            var position: [Int: SIMD2<Float>] = [:]
            var links: [Int: [Int]] = [:]
            func crossing(_ id: Int, _ a: Float, _ b: Float, _ pa: SIMD2<Float>, _ pb: SIMD2<Float>) -> Int? {
                guard (a < 0.5) != (b < 0.5) else { return nil }
                if position[id] == nil { position[id] = pa + (pb - pa) * ((0.5 - a) / (b - a)) }
                return id
            }
            func link(_ a: Int, _ b: Int) {
                links[a, default: []].append(b)
                links[b, default: []].append(a)
            }
            for y in y0..<(y0 + side - 1) {
                for x in x0..<(x0 + side - 1) {
                    let i = y * width + x
                    let f00 = cover(colour, i), f10 = cover(colour, i + 1)
                    let f01 = cover(colour, i + width), f11 = cover(colour, i + width + 1)
                    let p00 = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                    let p10 = p00 + SIMD2(1, 0), p01 = p00 + SIMD2(0, 1), p11 = p00 + SIMD2(1, 1)
                    let top = crossing(2 * i, f00, f10, p00, p10)
                    let right = crossing(2 * (i + 1) + 1, f10, f11, p10, p11)
                    let bottom = crossing(2 * (i + width), f01, f11, p01, p11)
                    let left = crossing(2 * i + 1, f00, f01, p00, p01)
                    let found = [top, right, bottom, left].compactMap { $0 }
                    if found.count == 2 {
                        link(found[0], found[1])
                    } else if found.count == 4, let top, let right, let bottom, let left {
                        // A saddle: join by the cell's mean.
                        if ((f00 + f10 + f01 + f11) / 4 >= 0.5) == (f00 >= 0.5) {
                            link(top, right); link(bottom, left)
                        } else {
                            link(top, left); link(bottom, right)
                        }
                    }
                }
            }
            var visited = Set<Int>()
            var lines: [[SIMD2<Float>]] = []
            // Open lines from their ends first, then closed loops.
            let starts = links.keys.filter { links[$0]!.count == 1 } + links.keys.filter { links[$0]!.count != 1 }
            for start in starts where !visited.contains(start) {
                var line: [SIMD2<Float>] = []
                var current = start, previous = -1
                while !visited.contains(current) {
                    visited.insert(current)
                    line.append(position[current]!)
                    guard let next = links[current]!.first(where: { $0 != previous && !visited.contains($0) }) else { break }
                    previous = current
                    current = next
                }
                if line.count >= 3 { lines.append(line) }
            }
            return lines
        }

        /// The dominant period along rows (step 3.44): rows every 16 px over the middle 2048 px of the
        /// canvas width, each colour's edges (the change of its cover from px to px, so large flat
        /// shapes do not swamp the spectrum) with a Hann window, power spectra summed. The period (step
        /// MK3: the fundamental, see below) between 8 and 128 px, and between 8 and 1024 px (px).
        public func rowPeriod() -> (Float, Float) {
            let n = 2048
            let x0 = (width - n) / 2
            guard let setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .FORWARD) else { return (0, 0) }
            defer { vDSP_DFT_DestroySetup(setup) }
            var power = [Float](repeating: 0, count: n / 2)
            var hann = [Float](repeating: 0, count: n)
            vDSP_hann_window(&hann, vDSP_Length(n), Int32(vDSP_HANN_NORM))
            let zeros = [Float](repeating: 0, count: n)
            var realOut = [Float](repeating: 0, count: n), imagOut = [Float](repeating: 0, count: n)
            for y in stride(from: 16, to: height - 16, by: 16) {
                for colour in UInt8(1)...4 {
                    var signal = (0..<n).map { cover(colour, y * width + x0 + $0 + 1) - cover(colour, y * width + x0 + $0) }
                    for k in 0..<n { signal[k] *= hann[k] }
                    vDSP_DFT_Execute(setup, signal, zeros, &realOut, &imagOut)
                    for k in 0..<(n / 2) { power[k] += realOut[k] * realOut[k] + imagOut[k] * imagOut[k] }
                }
            }
            // Step MK3: the fundamental, from the autocorrelation (the summed power spectrum's
            // cosine transform): the shortest lag in the range at a local peak within 10% of the
            // range's largest (parabolic peak). A comb that carries paint on its tines by its whole
            // travel packs each period with fine films, so the spectrum's strongest bin can be a
            // harmonic (8 px, a third of the tines' 24) though the pattern repeats every 24 px.
            func peak(shortest: Float, longest: Float) -> Float {
                let low = Int(shortest), high = Int(longest)
                let lags = Array((low - 1)...(high + 1))
                let correlation = lags.map { lag in
                    (1..<(n / 2)).reduce(Float(0)) { $0 + power[$1] * cos(2 * Float.pi * Float($1 * lag) / Float(n)) }
                }
                let largest = correlation[1..<(correlation.count - 1)].max() ?? 0
                for i in 1..<(correlation.count - 1) where correlation[i] >= 0.9 * largest
                    && correlation[i] >= correlation[i - 1] && correlation[i] >= correlation[i + 1] {
                    let a = correlation[i - 1], b = correlation[i], c = correlation[i + 1]
                    let shift = (a - c) / (2 * (a - 2 * b + c))
                    return Float(lags[i]) + (shift.isFinite ? shift : 0)
                }
                return 0
            }
            return (peak(shortest: 8, longest: 128), peak(shortest: 8, longest: 1024))
        }

        /// Whether (x, y) is on an edge of `colour` between solid paint and none (see boundaryWidth).
        func isEdge(_ colour: UInt8, _ x: Int, _ y: Int) -> Bool {
            guard crossesHalf(colour, x, y) else { return false }
            var solid = false, clear = false
            for dy in -2...2 {
                for dx in -2...2 {
                    let nx = min(max(x + dx, 0), width - 1), ny = min(max(y + dy, 0), height - 1)
                    let f = cover(colour, ny * width + nx)
                    if f >= 0.9 { solid = true }
                    if f <= 0.1 { clear = true }
                }
            }
            return solid && clear
        }

        /// Whether `colour` is at least ½ and below ½ in the 3×3 px around (x, y).
        func crossesHalf(_ colour: UInt8, _ x: Int, _ y: Int) -> Bool {
            var above = false, below = false
            for dy in -1...1 {
                for dx in -1...1 {
                    let nx = min(max(x + dx, 0), width - 1), ny = min(max(y + dy, 0), height - 1)
                    if cover(colour, ny * width + nx) >= 0.5 { above = true } else { below = true }
                }
            }
            return above && below
        }

        /// Where colour `colour` crosses ½ in row `y` going right from `from` to `to`, px from the
        /// canvas's left edge (px centres at x + ½); nil if it does not.
        public func crossing(row y: Int, from: Int, to: Int, colour: UInt8) -> Float? {
            var previous = cover(colour, y * width + from)
            for x in (from + 1)...to {
                let value = cover(colour, y * width + x)
                if (previous < 0.5) != (value < 0.5) {
                    let t = (0.5 - previous) / (value - previous)
                    return Float(x - 1) + 0.5 + t
                }
                previous = value
            }
            return nil
        }
    }

    public enum MeasureError: Error { case notMarbling }

    /// The length of the f = ½ contour in one cell between four px centres (marching squares).
    static func contour(_ f00: Float, _ f10: Float, _ f01: Float, _ f11: Float) -> Float {
        var points: [SIMD2<Float>] = []
        func edge(_ a: Float, _ b: Float, _ pa: SIMD2<Float>, _ pb: SIMD2<Float>) {
            if (a < 0.5) != (b < 0.5) {
                let t = (0.5 - a) / (b - a)
                points.append(pa + (pb - pa) * t)
            }
        }
        edge(f00, f10, SIMD2(0, 0), SIMD2(1, 0))
        edge(f10, f11, SIMD2(1, 0), SIMD2(1, 1))
        edge(f11, f01, SIMD2(1, 1), SIMD2(0, 1))
        edge(f01, f00, SIMD2(0, 1), SIMD2(0, 0))
        if points.count == 2 { return simd_distance(points[0], points[1]) }
        if points.count == 4 { return simd_distance(points[0], points[1]) + simd_distance(points[2], points[3]) }
        return 0
    }

    public struct Result {
        /// Each colour's area (px², colours 1 to 4) over the canvas and `areaMargin` around it (the whole plane the base keeps, and what the rake carries past it), at 3 s (before
        /// the stylus and rake) and at 12 s.
        public var areasBefore: [Double]
        public var areasAfter: [Double]
        /// The largest |after / before − 1| over the colours.
        public var areaChange: Double
        /// The widest 10–90% boundary over colours and 64 px tiles, at 3, 7 and 12 s; and its mean.
        public var boundaryWidth: Float
        public var meanBoundaryWidth: Float
        /// At 12 s: the RMS distance of the colour boundaries from their own 8 px smoothed contour, px.
        public var roughness: Float
        public var roughnessPoints: Int
        /// The share of the canvas covered by paint at 3 s.
        public var coverage: Double
        /// At 12 s, along rows (across the rake's pull): the dominant period of the pattern between
        /// 8 and 128 px, and over all periods up to 1024 px.
        public var period: Float
        public var widePeriod: Float
        /// Step 3.45: the turn over 4 px of contour at 7 s and at 12 s (away from the rake's tines):
        /// largest and 99.9th percentile, degrees.
        public var turningAt7: (largest: Float, p999: Float, points: Int) = (0, 0, 0)
        public var turningAt12: (largest: Float, p999: Float, points: Int) = (0, 0, 0)
    }

    /// The margin around the canvas the areas are counted over: the base's margin (where paint is
    /// kept through bakes) and room for what the stylus and rake carry past it (step MK3: a comb
    /// shifts the paint on its tines by its whole travel, 4360 px in the scene's pull).
    public static let areaMargin: Float = 4500

    /// Plays the marbling scene and measures it.
    public static func marbling(_ session: OffscreenSession) throws -> Result {
        var before: [Double] = [], after: [Double] = []
        var widest: Float = 0, means: [Float] = []
        var roughness: (rms: Float, points: Int) = (0, 0)
        var coverage = 0.0
        var period: (Float, Float) = (0, 0)
        var turning7: (largest: Float, p999: Float, points: Int) = (0, 0, 0), turning12 = turning7
        // The scene's rake is pulled straight down: its tines run along vertical lines.
        func rakeTineLines(_ session: OffscreenSession) -> [Float] {
            let spacing = session.material.marbling?.combSpacing ?? 24
            return (-200...200).map { Scenes.marblingRake.x + Float($0) * spacing }.filter { $0 >= -10 && $0 <= 3850 }
        }
        try SceneMeasures.play(Scenes.marbling, on: session, times: [3, 7, 12]) { time, session in
            let picture = try Picture(session)
            for colour in UInt8(1)...4 {
                let width = picture.boundaryWidth(colour)
                widest = max(widest, width.widest)
                means.append(width.mean)
            }
            if time == 3 {
                before = Array(try session.marblingAreas(margin: areaMargin)[1...4])
                coverage = 1 - picture.area(0) / Double(picture.width * picture.height)
            } else if time == 12 {
                after = Array(try session.marblingAreas(margin: areaMargin)[1...4])
                roughness = picture.roughness()
                period = picture.rowPeriod()
                turning12 = picture.turning(tineLines: rakeTineLines(session))
            } else if time == 7 {
                turning7 = picture.turning()
            }
        }
        let change = zip(before, after).map { abs($1 / $0 - 1) }.max() ?? 1
        return Result(areasBefore: before, areasAfter: after, areaChange: change, boundaryWidth: widest,
                      meanBoundaryWidth: means.reduce(0, +) / Float(max(means.count, 1)), roughness: roughness.rms,
                      roughnessPoints: roughness.points, coverage: coverage, period: period.0, widePeriod: period.1,
                      turningAt7: turning7, turningAt12: turning12)
    }

    /// Target A of step 3.45, corners from the stylus and rake alone: smooth paint (13 concentric
    /// rings, 80 px wide, out to 1000 px, round the tray's middle) then the scene's own gel-git and
    /// rake at the scene's times. The turn over 4 px of contour at 7 s and at 12 s (12 s away from the
    /// rake's tines): any corner is one they made.
    public static func strokeTurning(_ session: OffscreenSession)
        throws -> (at7: (largest: Float, p999: Float, points: Int), at12: (largest: Float, p999: Float, points: Int)) {
        guard let marbling = session.marbling, let params = session.material.marbling else { throw MeasureError.notMarbling }
        let outer = (0...13).map { 1000 - 75 * Float($0) }
        for k in 0..<13 {
            let r2 = outer[k] * outer[k] - outer[k + 1] * outer[k + 1]
            marbling.addDrop(at: Scenes.marblingRingCentre, radius: k == 12 ? outer[k] : r2.squareRoot(), colour: k % 4)
        }
        let tines = (-200...200).map { Scenes.marblingRake.x + Float($0) * params.combSpacing }
        var at7: (largest: Float, p999: Float, points: Int) = (0, 0, 0), at12 = at7
        try SceneMeasures.play(Scenes.marbling, on: session, markers: false, times: [7, 12]) { time, session in
            let picture = try Picture(session)
            // Jaffer's wake is sharp exactly on a tine's path (a V), so the turns whose 4 px span
            // crosses a gel-git row's exact path are left out (step MK3; step MK2 left out 6 px).
            if time == 7 {
                at7 = picture.turning(stylusRows: Scenes.marblingGelGitRows, solidity: 0)
            } else {
                at12 = picture.turning(tineLines: tines, stylusRows: Scenes.marblingGelGitRows, solidity: 0)
            }
        }
        return (at7, at12)
    }

    /// Step 3.45, the curved drag's shortcuts (a field of nearest segments, px that keep their
    /// value, updates split over frames, 2 samples while moving): the scene with its rake dragged
    /// along an S curve. At 11.45 s (the drag still held) the live picture, as built frame by frame,
    /// against the same picture evaluated whole from scratch: the share of px whose colour differs.
    /// Also every colour's area (3 s against 11.45 s, the whole plane), the widest boundary and the
    /// edges' roughness then.
    public static func curvedRake(_ session: OffscreenSession) throws
        -> (mismatch: Double, areaChange: Double, boundaryWidth: Float, roughness: Float) {
        guard let marbling = session.marbling else { throw MeasureError.notMarbling }
        var before: [Double] = []
        var result: (mismatch: Double, areaChange: Double, boundaryWidth: Float, roughness: Float) = (1, 1, 0, 0)
        // 11.45 s: the drag has crossed the tray and is still held (not yet baked into the base,
        // which would resample it).
        try SceneMeasures.play(Scenes.marbling(curvedRake: true), on: session, times: [3, 11.45]) { time, session in
            if time == 3 {
                before = Array(try session.marblingAreas(margin: areaMargin)[1...4])
                return
            }
            let live = try Picture(session)
            marbling.setMaterial(session.material)
            let fresh = try Picture(session)
            let differing = zip(live.first, fresh.first).filter { $0 != $1 }.count
            let after = Array(try session.marblingAreas(margin: areaMargin)[1...4])
            let change = zip(before, after).map { abs($1 / $0 - 1) }.max() ?? 1
            let widest = (UInt8(1)...4).map { live.boundaryWidth($0).widest }.max() ?? 0
            result = (Double(differing) / Double(live.first.count), change, widest, live.roughness().rms)
        }
        return result
    }

    /// The 3.43 ring check on an empty tray: the six ring drops at one point, measured at 1 s. Each
    /// ring's area over its drop's π r², outermost first, and the colour runs from the centre out.
    public static func rings(_ session: OffscreenSession) throws -> (areas: [Double], runs: Int) {
        guard let marbling = session.marbling else { throw MeasureError.notMarbling }
        for (radius, ink) in zip(Scenes.marblingRingRadii, Scenes.marblingRingInks) {
            marbling.addDrop(at: Scenes.marblingRingCentre, radius: radius, colour: ink - 1)
        }
        try session.run(until: 1)
        return ringMeasure(try Picture(session))
    }

    /// Ring k (the k-th of the six drops) should fill the annulus between √(Σ_{j>k} r_j²) and
    /// √(Σ_{j≥k} r_j²) with exactly π r_k²: its colour's area within that annulus widened by 3 px
    /// (its neighbours, 15 px or more thick, are the other colour).
    static func ringMeasure(_ picture: Picture) -> ([Double], Int) {
        let radii = Scenes.marblingRingRadii, inks = Scenes.marblingRingInks
        let centre = Scenes.marblingRingCentre
        var areas: [Double] = []
        for k in radii.indices {
            let outer = radii[k...].map { $0 * $0 }.reduce(0, +).squareRoot()
            let inner = radii[(k + 1)...].map { $0 * $0 }.reduce(0, +).squareRoot()
            let low = max(inner - 3, 0), high = outer + 3
            let area = picture.area(UInt8(inks[k])) { x, y in
                let d = simd_distance(SIMD2(Float(x) + 0.5, Float(y) + 0.5), centre)
                return d >= low && d <= high
            }
            areas.append(area / (Double.pi * Double(radii[k] * radii[k])))
        }
        // Runs of colour along the ray to the right, from the centre to past the outer ring.
        var runs = 0
        var last: UInt8 = 255
        let y = Int(centre.y)
        let outer = radii.map { $0 * $0 }.reduce(0, +).squareRoot()
        for x in Int(centre.x)...Int(centre.x + outer - 1) {
            let colour = picture.first[y * picture.width + x]
            if colour != last {
                runs += colour == 0 ? 0 : 1
                last = colour
            }
        }
        return (areas, runs)
    }

    /// The rake's falloff (step 3.44; step MK3): a drop of 800 px radius, then one horizontal comb
    /// pull of 100 px along y = 1080.5 (from x = 1000 to 1100, so a tine runs along row 1080). The
    /// drop's left edge (nearly vertical there) moves right by the comb's travel times
    /// T(d)/T(0) at each row, Jaffer's line deformation with z the travel: measured on the tine and
    /// 4, 8 and 12 px (half the spacing) from it, against that model, T(d) = Σ_k u^(ρ(d − k·s)/λ)
    /// over the tines (ρ the rounded tine, MarblingSimulation.combProfile).
    public static let rakeTravel: Float = 100

    public static func rakeFalloff(_ session: OffscreenSession) throws -> [(distance: Float, measured: Float, model: Float)] {
        guard let marbling = session.marbling, let params = session.material.marbling else { throw MeasureError.notMarbling }
        let centre = SIMD2<Float>(1920, 1080), radius: Float = 800, line: Float = 1080.5
        marbling.addDrop(at: centre, radius: radius, colour: 0)
        try session.run(until: 1)
        marbling.addPath([SIMD2(1000, line), SIMD2(1000 + rakeTravel, line)], comb: true)
        try session.run(until: 1.5)
        let picture = try Picture(session)
        let falloff = marbling.combFalloff(spacing: params.combSpacing)
        let peak = marbling.combProfile(0, spacing: params.combSpacing, falloff: falloff)
        return try [Float(0), 4, 8, 12].map { distance in
            let row = Int(line - 0.5 + distance)
            let y = Float(row) + 0.5
            let edge = centre.x - (radius * radius - (y - centre.y) * (y - centre.y)).squareRoot()
            guard let measured = picture.crossing(row: row, from: Int(edge) - 40, to: Int(edge) + 400, colour: 1) else {
                throw MeasureError.notMarbling
            }
            let kappa = marbling.combProfile(y - line, spacing: params.combSpacing, falloff: falloff) / peak
            return (distance, measured - edge, rakeTravel * kappa)
        }
    }

    /// Many operations with bakes (step 3.43): `drops` drops in colours 1 to 4 (seeded, radii 20–60 px
    /// in the middle of the tray) and `combs` rake pulls of 300 px over them (step MK3; across the
    /// whole tray before), alternating horizontal and vertical. Every colour's area must equal its drops' Σ π r²: returns the largest
    /// |area / Σ π r² − 1|, the widest boundary, and the bakes made.
    public static func baked(_ session: OffscreenSession, drops: Int = 180, combs: Int = 20) throws
        -> (areaError: Double, boundaryWidth: Float, bakes: Int, operations: Int) {
        guard let marbling = session.marbling else { throw MeasureError.notMarbling }
        var seed: UInt64 = 0xBA4E
        func random() -> Float {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(seed >> 40) / Float(1 << 24)
        }
        var expected = [Double](repeating: 0, count: 4)
        let every = max(drops / combs, 1)
        var combIndex = 0
        for index in 0..<drops {
            let radius = 20 + 40 * random()
            let colour = index % 4
            marbling.addDrop(at: SIMD2(1300 + 1240 * random(), 700 + 760 * random()), radius: radius, colour: colour)
            expected[colour] += Double.pi * Double(radius * radius)
            if index % every == every - 1, combIndex < combs {
                let at = 700 + 2440 * random()
                let flip: Float = combIndex % 4 < 2 ? 1 : -1
                // Step MK3: 300 px pulls over the drops (a comb shifts the paint on its tines by its
                // whole travel; a pull wall to wall, as before, would carry it past the base, which
                // a bake does not keep).
                if combIndex % 2 == 0 {
                    let y = 800 + 560 * (at - 700) / 2440
                    marbling.addPath([SIMD2(1920 - 150 * flip, y), SIMD2(1920 + 150 * flip, y)], comb: true)
                } else {
                    let x = 1300 + 1240 * (at - 700) / 2440
                    marbling.addPath([SIMD2(x, 1080 - 150 * flip), SIMD2(x, 1080 + 150 * flip)], comb: true)
                }
                combIndex += 1
            }
        }
        try session.run(until: 1)
        // The picture redone from the baked base (and the operations left), so the bakes are measured.
        marbling.setMaterial(session.material)
        let picture = try Picture(session)
        // Areas point-sampled over the canvas from the operations and base (unbiased however thin the
        // films the rakes draw; the picture's antialiasing samples only where px centres differ).
        let areas = try session.marblingAreas(margin: areaMargin)
        var error = 0.0
        var widest: Float = 0
        for colour in 0..<4 {
            error = max(error, abs(areas[colour + 1] / expected[colour] - 1))
            widest = max(widest, picture.boundaryWidth(UInt8(colour + 1)).widest)
        }
        return (error, widest, marbling.bakeCount, marbling.operationCount)
    }
}
