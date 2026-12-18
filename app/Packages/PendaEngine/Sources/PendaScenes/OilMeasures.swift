import Foundation
import PendaEngine
import simd

/// Measurements of oil on water (step 3.41), from the oil fraction φ (the sum of the ink slots) on
/// the dye grid.
public enum OilMeasures {
    /// A drop is a connected region (4-neighbours) with φ ≥ 0.5.
    public struct Drop {
        /// Centroid, canvas px.
        public var centre: SIMD2<Float>
        /// Area, canvas px² (cells with φ ≥ 0.5).
        public var area: Float
        /// The 0.5 contour's length, canvas px (marching squares).
        public var perimeter: Float
        /// Equivalent radius √(area / π), canvas px.
        public var radius: Float { (area / .pi).squareRoot() }
        /// 4π area / perimeter²: 1 for a circle.
        public var circularity: Float { 4 * .pi * area / max(perimeter * perimeter, 1e-9) }
    }

    /// Smaller regions than this equivalent radius (canvas px) are specks, not drops.
    public static let minimumDropRadius: Float = 3
    /// The residue target: oil below this fraction counts as clean water.
    public static let residueFloor: Float = 0.005

    /// One look at the oil.
    public struct Snapshot {
        public var time: Double
        /// Σφ × cell area, canvas px².
        public var volume: Double
        /// Every region with φ ≥ 0.5, largest first, specks included.
        public var regions: [Drop]
        /// Mean 10–90% interface width, canvas px: cells with 0.1 < φ < 0.9 over the 0.5 contour's length.
        public var interfaceWidth: Float
        /// Largest φ in water cells (φ < 0.5) more than 4 px from any oil cell (φ ≥ 0.5), leaving
        /// out micro-droplets: oil clusters with no cell at 0.5 holding less oil than a drop of
        /// `minimumDropRadius` (sub-resolution droplets, not oil dissolved in the water).
        public var residue: Float
        /// The same, micro-droplets included.
        public var residueWithSpecks: Float
        /// Micro-droplets.
        public var specks: Int
        /// Where that residue is, canvas px.
        public var residueAt: SIMD2<Float>
        /// For each probe point given, the index in `regions` of the region it lies in, if any.
        public var probeRegions: [Int?]
        /// Drops (regions at least minimumDropRadius).
        public var drops: [Drop] { regions.filter { $0.radius >= minimumDropRadius } }
    }

    public static func snapshot(_ session: OffscreenSession, probes: [SIMD2<Float>] = []) throws -> Snapshot {
        let field = try session.inkTotal()
        return snapshot(width: field.width, height: field.height, phi: field.density, time: session.time, probes: probes)
    }

    public static func snapshot(width w: Int, height h: Int, phi: [Float], time: Double,
                                probes: [SIMD2<Float>] = []) -> Snapshot {
        let scale = Float(OffscreenSession.canvas.width) / Float(w)
        // Regions: flood fill over cells with φ ≥ 0.5.
        var label = [Int32](repeating: -1, count: w * h)
        var regionCells: [[Int]] = []
        var stack: [Int] = []
        for start in 0..<(w * h) where phi[start] >= 0.5 && label[start] < 0 {
            let id = Int32(regionCells.count)
            var cells: [Int] = []
            label[start] = id
            stack.append(start)
            while let index = stack.popLast() {
                cells.append(index)
                let x = index % w, y = index / w
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
                    let n = ny * w + nx
                    if phi[n] >= 0.5 && label[n] < 0 {
                        label[n] = id
                        stack.append(n)
                    }
                }
            }
            regionCells.append(cells)
        }
        // Perimeters: marching squares on the 0.5 contour, each square's segments going to the
        // region of any of its oil corners.
        var perimeters = [Float](repeating: 0, count: regionCells.count)
        var contour: Float = 0
        for y in 0..<(h - 1) {
            for x in 0..<(w - 1) {
                let i = y * w + x
                let corners = [phi[i], phi[i + 1], phi[i + w + 1], phi[i + w]]   // tl, tr, br, bl
                let inside = corners.map { $0 >= 0.5 }
                let count = inside.filter { $0 }.count
                guard count > 0 && count < 4 else { continue }
                // Crossing points on the four edges (top, right, bottom, left), in cell units.
                let positions: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)]
                var crossings: [SIMD2<Float>] = []
                for edge in 0..<4 {
                    let a = edge, b = (edge + 1) % 4
                    if inside[a] != inside[b] {
                        let t = (0.5 - corners[a]) / (corners[b] - corners[a])
                        crossings.append(positions[a] + (positions[b] - positions[a]) * t)
                    }
                }
                var length: Float = 0
                if crossings.count == 2 {
                    length = simd_distance(crossings[0], crossings[1])
                } else if crossings.count == 4 {
                    // Saddle: two segments.
                    length = simd_distance(crossings[0], crossings[1]) + simd_distance(crossings[2], crossings[3])
                }
                contour += length
                let corner = [i, i + 1, i + w + 1, i + w][inside.firstIndex(of: true)!]
                perimeters[Int(label[corner])] += length
            }
        }
        let unsorted: [Drop] = regionCells.enumerated().map { id, cells in
            var sum = SIMD2<Double>(0, 0)
            for index in cells {
                sum += SIMD2(Double(index % w) + 0.5, Double(index / w) + 0.5)
            }
            let centre = SIMD2<Float>(sum / Double(cells.count)) * scale
            return Drop(centre: centre, area: Float(cells.count) * scale * scale, perimeter: perimeters[id] * scale)
        }
        let order = unsorted.indices.sorted { unsorted[$0].area > unsorted[$1].area }
        let regions = order.map { unsorted[$0] }
        var rank = [Int](repeating: 0, count: order.count)
        for (position, id) in order.enumerated() { rank[id] = position }
        let probeRegions: [Int?] = probes.map { point in
            let x = Int(point.x / scale), y = Int(point.y / scale)
            guard x >= 0, y >= 0, x < w, y < h else { return nil }
            let id = label[y * w + x]
            return id < 0 ? nil : rank[Int(id)]
        }

        var volume = 0.0
        var band = 0
        for value in phi {
            volume += Double(value)
            if value > 0.1 && value < 0.9 { band += 1 }
        }
        // Micro-droplets: clusters (4-neighbours, φ > residueFloor) with no cell at 0.5 and less oil
        // than a drop of minimumDropRadius.
        var speck = [Bool](repeating: false, count: w * h)
        var seen = [Bool](repeating: false, count: w * h)
        var specks = 0
        let speckOil = Double(Float.pi * minimumDropRadius * minimumDropRadius / (scale * scale))
        for start in 0..<(w * h) where phi[start] > residueFloor && !seen[start] {
            var cells: [Int] = []
            var oil = 0.0
            var resolved = false
            seen[start] = true
            stack.append(start)
            while let index = stack.popLast() {
                cells.append(index)
                oil += Double(phi[index])
                if phi[index] >= 0.5 { resolved = true }
                let x = index % w, y = index / w
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
                    let n = ny * w + nx
                    if phi[n] > residueFloor && !seen[n] {
                        seen[n] = true
                        stack.append(n)
                    }
                }
            }
            if !resolved && oil < speckOil {
                specks += 1
                for index in cells { speck[index] = true }
            }
        }
        // Residue: water cells (φ < 0.5) with no oil cell within 4 px.
        let reach = 4 / scale
        let span = Int(reach.rounded(.up))
        var residue: Float = 0
        var residueWithSpecks: Float = 0
        var residueAt = SIMD2<Float>(0, 0)
        for y in 0..<h {
            for x in 0..<w {
                let value = phi[y * w + x]
                guard value < 0.5, value > min(residue, residueWithSpecks) else { continue }
                var near = false
                search: for dy in -span...span {
                    for dx in -span...span where Float(dx * dx + dy * dy) <= reach * reach {
                        let nx = x + dx, ny = y + dy
                        if nx >= 0 && ny >= 0 && nx < w && ny < h && phi[ny * w + nx] >= 0.5 {
                            near = true
                            break search
                        }
                    }
                }
                if !near {
                    residueWithSpecks = max(residueWithSpecks, value)
                    if !speck[y * w + x], value > residue {
                        residue = value
                        residueAt = SIMD2(Float(x) + 0.5, Float(y) + 0.5) * scale
                    }
                }
            }
        }
        return Snapshot(time: time, volume: volume * Double(scale * scale), regions: regions,
                        interfaceWidth: Float(band) / max(contour, 1e-9) * scale, residue: residue, residueWithSpecks: residueWithSpecks, specks: specks, residueAt: residueAt,
                        probeRegions: probeRegions)
    }

    /// The oil scene's results.
    public struct Result {
        /// Largest |volume / starting volume − 1| over the scene.
        public var volumeError: Double
        /// Widest interface (10–90%) of the frames, canvas px.
        public var interfaceWidth: Float
        /// Largest water-side residue more than 4 px from the oil, over the frames, micro-droplets
        /// left out and included, and the most micro-droplets in a frame.
        public var residue: Float
        public var residueWithSpecks: Float
        public var specks: Int
        /// The lowest circularity at 6 s of a drop under 60 px, and how many such drops there are.
        public var minimumCircularity: Float
        public var smallDrops: Int
        /// Per pair: seconds until merged (nil if never within the scene's look), merged area over
        /// the pair's area (at the merge and at 6 s).
        public var merges: [(time: Double?, areaAtMerge: Float, areaAt6: Float)]
        /// Drops in the stirred middle just before the stir and at 6 s.
        public var stirredBefore: Int
        public var stirredAfter: Int
        /// The frames' snapshots.
        public var snapshots: [Snapshot]
    }

    /// A pair counts as merged once the region at the larger drop's centre holds the oil of both
    /// (at least 90% of the pair's area) and is round: circularity at least `mergedCircularity`
    /// (two touching equal discs have 0.5).
    public static let mergedCircularity: Float = 0.85

    /// Looks every `mergeStep` seconds through the first `mergeWindow` seconds for the merges.
    public static let mergeStep = 0.05
    public static let mergeWindow = 0.6

    /// The stirred middle: drops with centres here are counted for the pinch-off.
    public static func inStirredMiddle(_ point: SIMD2<Float>) -> Bool {
        point.x > 1100 && point.x < 2900
    }

    /// Runs the oil scene on `session` (oil on water) and measures it.
    public static func oil(_ session: OffscreenSession) throws -> Result {
        let scene = Scenes.oil
        var times = stride(from: 0.0, through: mergeWindow + 1e-9, by: mergeStep).map { $0 }
        times += [0.95, 1.5, 2, 3, 4, 5, 6]
        var snapshots: [Snapshot] = []
        // Probes: the centre of each pair's larger drop.
        let probes = Scenes.oilPairs.map { pair in
            let a = Scenes.oilDrops[pair.0], b = Scenes.oilDrops[pair.1]
            return a.radius >= b.radius ? a.centre : b.centre
        }
        try SceneMeasures.play(scene, on: session, times: times) { _, session in
            snapshots.append(try snapshot(session, probes: probes))
        }
        let start = snapshots[0]
        let volumeError = snapshots.map { abs($0.volume / start.volume - 1) }.max() ?? 0
        let frames = snapshots.filter { snapshot in scene.frameTimes.contains { abs($0 - snapshot.time) < 1e-3 } }
        let interfaceWidth = frames.map(\.interfaceWidth).max() ?? 0
        let residue = frames.map(\.residue).max() ?? 0
        let residueWithSpecks = frames.map(\.residueWithSpecks).max() ?? 0
        let specks = frames.map(\.specks).max() ?? 0
        let last = snapshots[snapshots.count - 1]
        let small = last.drops.filter { $0.radius < 60 }
        let merges = Scenes.oilPairs.enumerated().map { index, pair -> (time: Double?, areaAtMerge: Float, areaAt6: Float) in
            let a = Scenes.oilDrops[pair.0], b = Scenes.oilDrops[pair.1]
            let pairArea = Float.pi * (a.radius * a.radius + b.radius * b.radius)
            func merged(_ snapshot: Snapshot) -> Drop? {
                guard let id = snapshot.probeRegions[index] else { return nil }
                let drop = snapshot.regions[id]
                return drop.area >= 0.9 * pairArea ? drop : nil
            }
            var time: Double?
            var areaAtMerge: Float = 0
            for snapshot in snapshots where snapshot.time <= mergeWindow + 1e-6 {
                if let drop = merged(snapshot), drop.circularity >= mergedCircularity {
                    time = snapshot.time
                    areaAtMerge = drop.area / pairArea
                    break
                }
            }
            return (time, areaAtMerge, (merged(last)?.area ?? 0) / pairArea)
        }
        let before = snapshots.last { $0.time < Scenes.oilStir.start }!
        return Result(volumeError: volumeError, interfaceWidth: interfaceWidth, residue: residue,
                      residueWithSpecks: residueWithSpecks, specks: specks,
                      minimumCircularity: small.map(\.circularity).min() ?? 0, smallDrops: small.count,
                      merges: merges,
                      stirredBefore: before.drops.filter { inStirredMiddle($0.centre) }.count,
                      stirredAfter: last.drops.filter { inStirredMiddle($0.centre) }.count,
                      snapshots: snapshots)
    }
}
