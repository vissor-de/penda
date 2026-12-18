import Foundation
import PendaEngine

/// Runs scenes without rendering, and the measurements that calibrate thick materials.
public enum SceneMeasures {
    /// Ink counts as present above this total density.
    public static let inkThreshold: Float = 0.05

    /// A marker: a drop of `r` px in its free colour (step BC2), else ink `ink` at `radius`.
    static func place(_ marker: Marker, on session: OffscreenSession) throws {
        if let r = marker.r {
            let scale = Float(session.canvasSize.shortSide) / 1440
            guard r >= Marker.dropRadii.lowerBound * scale - 1e-3, r <= Marker.dropRadii.upperBound * scale + 1e-3 else {
                throw SceneError.dropRadius(r)
            }
            let hex = marker.colour ?? "#000000"
            guard let colour = PaintColour(hexString: hex, materialID: session.materialID) else { throw SceneError.colour(hex) }
            try session.placeDrop(at: SIMD2(marker.x, marker.y), radius: r, colour: colour, density: marker.density)
        } else {
            try session.placeInk(at: SIMD2(marker.x, marker.y), radius: marker.radius, slot: marker.ink - 1, density: marker.density)
        }
    }

    public enum SceneError: Error {
        case dropRadius(Float)
        case colour(String)
    }

    /// Plays `scene` on `session` up to each of `times`, calling `stop` at each.
    /// `frame`, when given, runs in place of each step (step 3.60: a timed frame of the quality tier,
    /// which runs its own steps).
    public static func play(_ scene: Scene, on session: OffscreenSession, markers: Bool = true, times: [Double],
                            frame: ((OffscreenSession) throws -> Void)? = nil,
                            stop: (Double, OffscreenSession) throws -> Void) throws {
        let events = scene.events.sorted { $0.time < $1.time }
        for event in events {
            session.push(event.contactEvent)
        }
        if let size = scene.brushSize { session.brush.size = size }
        // Step BC1: the scene's base colour.
        if let base = scene.base.flatMap(BaseColour.parse) { session.setBaseColour(base) }
        // Markers with a time are placed when it comes (marbling's drops, step 3.43).
        var timed = markers ? scene.markers.filter { ($0.time ?? 0) > 0 }.sorted { $0.time! < $1.time! } : []
        if markers {
            for marker in scene.markers where (marker.time ?? 0) <= 0 {
                try place(marker, on: session)
            }
        }
        let presses = events.filter { $0.kind == .press && ($0.tool == "dropper" || $0.tool == "pen" || $0.tool.hasPrefix("brush")) }
        var aging = scene.paintAging.sorted { $0.time < $1.time }
        var drying = scene.paperDrying.sorted { $0.time < $1.time }
        var washes = scene.washes.sorted { $0.time < $1.time }
        for time in Array(Set(times)).sorted() {
            while session.time + OffscreenSession.timeStep / 2 < time {
                while let next = aging.first, next.time <= session.time + OffscreenSession.timeStep / 2 {
                    try session.agePaint(seconds: next.seconds)
                    aging.removeFirst()
                }
                while let next = washes.first, next.time <= session.time + OffscreenSession.timeStep / 2 {
                    try session.placeWater(at: next.centre, radius: next.radius / Float(OffscreenSession.canvas.shortSide),
                                           water: next.water, slot: next.ink - 1, pigment: next.pigment)
                    washes.removeFirst()
                }
                while let next = drying.first, next.time <= session.time + OffscreenSession.timeStep / 2 {
                    try session.dryOut(box: next.box)
                    drying.removeFirst()
                }
                while let next = timed.first, next.time! <= session.time + OffscreenSession.timeStep / 2 {
                    try place(next, on: session)
                    timed.removeFirst()
                }
                // The input the next step takes runs to its frame's end (step 3.60: Balanced's frames hold two steps).
                let stepEnd = session.inputEnd
                if let press = presses.last(where: { $0.time <= stepEnd }) {
                    session.inkSlot = press.ink - 1
                    // Canvas and linen (step C2): the press's free colour.
                    if let hex = press.colour, let colour = PaintColour(hexString: hex, materialID: session.materialID),
                       colour != session.paintColour {
                        session.setPaintColour(colour)
                    }
                    session.brush.wetOnWet = press.isWetOnWet
                    if press.tool.hasPrefix("brush") {
                        session.brush.water = press.isClean ? 0 : press.isThirsty ? Scenes.thirstyWater
                            : press.isDry ? BrushSettings.dryWater : BrushSettings.defaults(for: .round).water
                        // Step P1: a press's own size (for its type), Pigment and edge.
                        if let size = press.brushSize, case let .brush(type) = press.contactTool {
                            session.brush.type = type
                            session.brush.size = size
                        }
                        if let pigment = press.brushPigment { session.brush.pigment = pigment }
                        if press.isThirsty { session.brush.pigment = 0 }
                        session.brush.onEdge = press.isOnEdge
                    }
                }
                if let frame { try frame(session) } else { try session.step() }
            }
            try stop(time, session)
        }
    }

    /// A field of density on the dye grid, read in canvas pixels.
    public struct Field {
        public var width: Int
        public var height: Int
        public var density: [Float]
        /// Canvas pixels per dye texel.
        public var scale: Float { Float(OffscreenSession.canvas.width) / Float(width) }

        public init(width: Int, height: Int, density: [Float]) {
            self.width = width
            self.height = height
            self.density = density
        }

        /// Density at canvas point `p` (nearest texel); 0 outside.
        public func at(_ p: SIMD2<Float>) -> Float {
            let x = Int((p.x / scale).rounded(.down)), y = Int((p.y / scale).rounded(.down))
            guard x >= 0, y >= 0, x < width, y < height else { return 0 }
            return density[y * width + x]
        }

        /// Area above the threshold, in canvas px².
        public var inkArea: Float {
            Float(density.filter { $0 > SceneMeasures.inkThreshold }.count) * scale * scale
        }
    }

    // MARK: - Ribbons

    /// The ink region of a field cut to its bounding box: mask, distance to the edge and density,
    /// on the dye grid.
    struct Region {
        var width: Int
        var height: Int
        /// Dye texel of (0, 0).
        var origin: (x: Int, y: Int)
        var inside: [Bool]
        var density: [Float]

        init?(_ field: Field, minimumShare: Double = 0.01) {
            var x0 = Int.max, y0 = Int.max, x1 = Int.min, y1 = Int.min
            for y in 0..<field.height {
                for x in 0..<field.width where field.density[y * field.width + x] > SceneMeasures.inkThreshold {
                    x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x); y1 = max(y1, y)
                }
            }
            guard x0 <= x1 else { return nil }
            // One texel of margin, so every inked texel has a full neighbourhood.
            x0 -= 1; y0 -= 1; x1 += 1; y1 += 1
            width = x1 - x0 + 1
            height = y1 - y0 + 1
            origin = (x0, y0)
            var inside = [Bool](repeating: false, count: width * height)
            var density = [Float](repeating: 0, count: width * height)
            for y in 0..<height {
                for x in 0..<width {
                    let fx = x + x0, fy = y + y0
                    guard fx >= 0, fy >= 0, fx < field.width, fy < field.height else { continue }
                    let value = field.density[fy * field.width + fx]
                    density[y * width + x] = value
                    inside[y * width + x] = value > SceneMeasures.inkThreshold
                }
            }
            // Specks below minimumShare of the largest piece are left out.
            let labels = Self.components(inside, width: width, height: height)
            let largest = labels.sizes.max() ?? 0
            for index in inside.indices where inside[index] {
                if Double(labels.sizes[labels.label[index]]) < minimumShare * Double(largest) { inside[index] = false }
            }
            self.inside = inside
            self.density = density
        }

        /// 8-connected pieces: a label per texel (-1 outside) and each piece's size.
        static func components(_ inside: [Bool], width: Int, height: Int) -> (label: [Int], sizes: [Int]) {
            var label = [Int](repeating: -1, count: inside.count)
            var sizes: [Int] = []
            var stack: [Int] = []
            for start in inside.indices where inside[start] && label[start] < 0 {
                let id = sizes.count
                label[start] = id
                stack.append(start)
                var count = 0
                while let index = stack.popLast() {
                    count += 1
                    let x = index % width, y = index / width
                    for dy in -1...1 {
                        for dx in -1...1 where dx != 0 || dy != 0 {
                            let nx = x + dx, ny = y + dy
                            guard nx >= 0, ny >= 0, nx < width, ny < height else { continue }
                            let n = ny * width + nx
                            if inside[n], label[n] < 0 {
                                label[n] = id
                                stack.append(n)
                            }
                        }
                    }
                }
                sizes.append(count)
            }
            return (label, sizes)
        }

        /// Chamfer (3-4) distance from each inside texel to the nearest outside texel, in texels.
        func distances() -> [Float] {
            let big = 1_000_000
            var d = inside.map { $0 ? big : 0 }
            func at(_ x: Int, _ y: Int) -> Int { x < 0 || y < 0 || x >= width || y >= height ? 0 : d[y * width + x] }
            for y in 0..<height {
                for x in 0..<width where inside[y * width + x] {
                    d[y * width + x] = min(d[y * width + x], at(x - 1, y) + 3, at(x, y - 1) + 3,
                                           at(x - 1, y - 1) + 4, at(x + 1, y - 1) + 4)
                }
            }
            for y in stride(from: height - 1, through: 0, by: -1) {
                for x in stride(from: width - 1, through: 0, by: -1) where inside[y * width + x] {
                    d[y * width + x] = min(d[y * width + x], at(x + 1, y) + 3, at(x, y + 1) + 3,
                                           at(x + 1, y + 1) + 4, at(x - 1, y + 1) + 4)
                }
            }
            return d.map { Float($0) / 3 }
        }

        /// The medial axis by Zhang-Suen thinning: one texel wide, 8-connected.
        func skeleton() -> [Bool] {
            var on = inside
            var candidates = inside.indices.filter { inside[$0] }
            func value(_ x: Int, _ y: Int) -> Int { x < 0 || y < 0 || x >= width || y >= height ? 0 : (on[y * width + x] ? 1 : 0) }
            var changed = true
            while changed {
                changed = false
                for pass in 0..<2 {
                    var remove: [Int] = []
                    for index in candidates where on[index] {
                        let x = index % width, y = index / width
                        // Neighbours p2...p9, clockwise from north.
                        let p = [value(x, y - 1), value(x + 1, y - 1), value(x + 1, y), value(x + 1, y + 1),
                                 value(x, y + 1), value(x - 1, y + 1), value(x - 1, y), value(x - 1, y - 1)]
                        let count = p.reduce(0, +)
                        guard count >= 2, count <= 6 else { continue }
                        var transitions = 0
                        for k in 0..<8 where p[k] == 0 && p[(k + 1) % 8] == 1 { transitions += 1 }
                        guard transitions == 1 else { continue }
                        if pass == 0 {
                            guard p[0] * p[2] * p[4] == 0, p[2] * p[4] * p[6] == 0 else { continue }
                        } else {
                            guard p[0] * p[2] * p[6] == 0, p[0] * p[4] * p[6] == 0 else { continue }
                        }
                        remove.append(index)
                    }
                    for index in remove { on[index] = false }
                    if !remove.isEmpty { changed = true }
                }
                candidates = candidates.filter { on[$0] }
            }
            return on
        }
    }

    public struct Ribbon {
        /// Skeleton length (the longest path through each piece's medial axis, summed over pieces), canvas px.
        public var length: Float
        /// Median width across the skeleton, canvas px.
        public var width: Float
        /// Median 10%-to-90% edge width across the ribbon, canvas px.
        public var edge: Float
        /// Diameter of a circle with the ink region's area, canvas px.
        public var equivalentDiameter: Float
        /// Total ink (sum of every slot's density over the dye grid).
        public var ink: Double
    }

    /// Distance from `start` along `direction` (dye texels) at which the density first falls below
    /// 90% and below 10% of its peak, the peak taken within `peakReach` of the start; nil if the
    /// profile does not fall that far within `limit`.
    static func edgeWidth(_ field: Field, start: SIMD2<Float>, direction: SIMD2<Float>, peakReach: Float, limit: Float) -> Float? {
        func sample(_ p: SIMD2<Float>) -> Float {
            // Bilinear on the dye grid, texel centres at +0.5.
            let q = p - 0.5
            let x0 = Int(q.x.rounded(.down)), y0 = Int(q.y.rounded(.down))
            let fx = q.x - Float(x0), fy = q.y - Float(y0)
            func at(_ x: Int, _ y: Int) -> Float {
                x < 0 || y < 0 || x >= field.width || y >= field.height ? 0 : field.density[y * field.width + x]
            }
            return (at(x0, y0) * (1 - fx) + at(x0 + 1, y0) * fx) * (1 - fy) + (at(x0, y0 + 1) * (1 - fx) + at(x0 + 1, y0 + 1) * fx) * fy
        }
        let step: Float = 0.25
        var peak: Float = 0, peakAt: Float = 0
        var t: Float = 0
        while t <= peakReach {
            let value = sample(start + direction * t)
            if value > peak { peak = value; peakAt = t }
            t += step
        }
        guard peak > inkThreshold else { return nil }
        var d90: Float?
        t = peakAt
        while t <= limit {
            let value = sample(start + direction * t)
            if d90 == nil, value < 0.9 * peak { d90 = t }
            if value < 0.1 * peak { return d90.map { t - $0 } }
            t += step
        }
        return nil
    }

    static func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    /// Length, width and edge of the inked region of `field`, read as a ribbon.
    public static func ribbon(_ field: Field) -> Ribbon {
        let total = field.density.reduce(0.0) { $0 + Double($1) }
        guard let region = Region(field) else { return Ribbon(length: 0, width: 0, edge: 0, equivalentDiameter: 0, ink: total) }
        let w = region.width, h = region.height
        let distance = region.distances()
        let skeleton = region.skeleton()
        let area = Float(region.inside.filter { $0 }.count) * field.scale * field.scale
        let points = skeleton.indices.filter { skeleton[$0] }

        // Longest path through each skeleton piece: the farthest point from any point, then the
        // farthest from that (exact on a tree, and a ribbon's skeleton is one).
        func neighbours(_ index: Int) -> [(Int, Float)] {
            let x = index % w, y = index / w
            var result: [(Int, Float)] = []
            for dy in -1...1 {
                for dx in -1...1 where dx != 0 || dy != 0 {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < w, ny < h, skeleton[ny * w + nx] else { continue }
                    result.append((ny * w + nx, dx != 0 && dy != 0 ? 1.414_213_6 : 1))
                }
            }
            return result
        }
        func farthest(from source: Int) -> (index: Int, distance: Float, reached: [Int]) {
            var best = [Int: Float]()
            best[source] = 0
            var frontier = [(source, Float(0))]
            while !frontier.isEmpty {
                // Small graphs: pick the nearest open node (Dijkstra without a heap).
                let k = frontier.indices.min { frontier[$0].1 < frontier[$1].1 }!
                let (node, d) = frontier.remove(at: k)
                if d > best[node]! { continue }
                for (next, cost) in neighbours(node) where d + cost < best[next, default: .infinity] {
                    best[next] = d + cost
                    frontier.append((next, d + cost))
                }
            }
            let end = best.max { $0.value < $1.value }!
            return (end.key, end.value, Array(best.keys))
        }
        var seen = Set<Int>()
        var length: Float = 0
        for point in points where !seen.contains(point) {
            let first = farthest(from: point)
            seen.formUnion(first.reached)
            length += farthest(from: first.index).distance
        }

        // Width and edge at every skeleton texel; the ribbon's normal from the skeleton nearby.
        var widths: [Float] = []
        var edges: [Float] = []
        for index in points {
            let x = index % w, y = index / w
            let half = distance[index]
            widths.append((2 * half - 1) * field.scale)
            var sxx: Float = 0, sxy: Float = 0, syy: Float = 0
            for dy in -4...4 {
                for dx in -4...4 {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < w, ny < h, skeleton[ny * w + nx] else { continue }
                    sxx += Float(dx * dx); sxy += Float(dx * dy); syy += Float(dy * dy)
                }
            }
            // The tangent is the main axis of the nearby skeleton; the normal is across it.
            let angle = 0.5 * atan2(2 * sxy, sxx - syy)
            let normal = SIMD2(-sin(angle), cos(angle))
            let centre = SIMD2(Float(x + region.origin.x) + 0.5, Float(y + region.origin.y) + 0.5)
            for side: Float in [-1, 1] {
                if let edge = edgeWidth(field, start: centre, direction: normal * side, peakReach: max(half - 1, 0),
                                        limit: 3 * half + 20) {
                    edges.append(edge * field.scale)
                }
            }
        }
        return Ribbon(length: length * field.scale, width: median(widths), edge: median(edges),
                      equivalentDiameter: 2 * (area / .pi).squareRoot(), ink: total)
    }

    /// Median 10%-to-90% edge width of a single drop, along 72 rays from its centre, canvas px.
    public static func dropEdge(_ field: Field) -> Float {
        var sum = 0.0, sx = 0.0, sy = 0.0
        for y in 0..<field.height {
            for x in 0..<field.width {
                let value = Double(field.density[y * field.width + x])
                guard value > Double(inkThreshold) else { continue }
                sum += value; sx += value * (Double(x) + 0.5); sy += value * (Double(y) + 0.5)
            }
        }
        guard sum > 0 else { return 0 }
        let centre = SIMD2(Float(sx / sum), Float(sy / sum))
        var edges: [Float] = []
        for k in 0..<72 {
            let angle = Float(k) * 2 * .pi / 72
            // Peak within the inner half of the drop (about 50 texels at this size).
            if let edge = edgeWidth(field, start: centre, direction: SIMD2(cos(angle), sin(angle)), peakReach: 40, limit: 400) {
                edges.append(edge * field.scale)
            }
        }
        return median(edges)
    }

    public struct Stir {
        /// The drops before the stroke (t = 2 s) and the ribbon after it.
        public var before: Ribbon
        public var beforeEdge: Float
        public var after: [Double: Ribbon]
    }

    /// The stir scene on `session`'s material: the ink before the S-curve and as a ribbon at `times`.
    public static func stir(_ session: OffscreenSession, times: [Double] = [4, 10]) throws -> Stir {
        var before: Field?
        var after: [Double: Ribbon] = [:]
        try play(Scenes.stir, on: session, times: [Scenes.stirStart] + times) { time, session in
            let total = try session.inkTotal()
            let field = Field(width: total.width, height: total.height, density: total.density)
            if time == Scenes.stirStart { before = field } else { after[time] = ribbon(field) }
        }
        let field = before!
        let ribbonBefore = ribbon(field)
        return Stir(before: ribbonBefore, beforeEdge: dropEdge(field), after: after)
    }

    // MARK: - Fold

    public struct Layers {
        /// Per ink 1 to 3: the share of its inked texels where another ink is also above the threshold.
        public var overlap: [Float]
        /// Changes from one ink to another down the vertical line through the middle of the fold.
        public var crossings: Int
        /// That line's x, canvas px.
        public var middle: Float = 0
        /// Crossings down lines 40 canvas px left and right of it.
        public var nearby: [Int] = []
    }

    /// The fold scene's layering at `time` (14 s).
    public static func layers(_ session: OffscreenSession, time: Double = 14) throws -> Layers {
        var result = Layers(overlap: [], crossings: 0)
        try play(Scenes.fold, on: session, times: [time]) { _, session in
            let fields = try (0..<3).map { try session.inkField(slot: $0) }
            let width = fields[0].width, height = fields[0].height
            let count = width * height
            var own = [Int](repeating: 0, count: 3), shared = [Int](repeating: 0, count: 3)
            for index in 0..<count {
                let present = (0..<3).map { fields[$0].density[index] > inkThreshold }
                let inked = present.filter { $0 }.count
                for slot in 0..<3 where present[slot] {
                    own[slot] += 1
                    if inked > 1 { shared[slot] += 1 }
                }
            }
            result.overlap = (0..<3).map { own[$0] > 0 ? Float(shared[$0]) / Float(own[$0]) : 0 }
            // Down the middle of the folded ink (its centre of mass, every ink together): the
            // strongest ink wherever any is above the threshold. The passes carry the ink right of the
            // canvas centre, so the canvas's own middle can miss it.
            var sum = 0.0, sumX = 0.0
            for index in 0..<count {
                let value = Double(fields[0].density[index] + fields[1].density[index] + fields[2].density[index])
                sum += value
                sumX += value * (Double(index % width) + 0.5)
            }
            let x = sum > 0 ? min(Int(sumX / sum), width - 1) : width / 2
            let texelsPerCanvas = Float(width) / Float(OffscreenSession.canvas.width)
            result.middle = (Float(x) + 0.5) / texelsPerCanvas
            func crossings(_ x: Int) -> Int {
                var count = 0
                var last: Int?
                for y in 0..<height {
                    let values = (0..<3).map { fields[$0].density[y * width + x] }
                    guard let strongest = values.indices.max(by: { values[$0] < values[$1] }),
                          values[strongest] > inkThreshold else { continue }
                    if let last, last != strongest { count += 1 }
                    last = strongest
                }
                return count
            }
            result.crossings = crossings(x)
            let offset = Int((40 * texelsPerCanvas).rounded())
            result.nearby = [crossings(max(x - offset, 0)), crossings(min(x + offset, width - 1))]
        }
        return result
    }

    // MARK: - Drop shape

    public struct Shape {
        /// Bounding box of the largest connected inked region, canvas px.
        public var width: Float
        public var height: Float
        public var aspect: Float { width > 0 ? height / width : 0 }
        /// Connected inked regions holding at least 1% of the largest one's area.
        public var pieces: Int
        /// Share of the inked area outside the largest region.
        public var strayArea: Float
        /// Top and bottom of the largest region, canvas px.
        public var top: Float
        public var bottom: Float
    }

    /// The connected shape of the ink in `field`.
    public static func shape(_ field: Field) -> Shape {
        let w = field.width, h = field.height
        var label = [Int32](repeating: -1, count: w * h)
        var sizes: [Int] = []
        var boxes: [(Int, Int, Int, Int)] = []
        var stack: [Int] = []
        for start in 0..<(w * h) where label[start] < 0 && field.density[start] > inkThreshold {
            let id = Int32(sizes.count)
            label[start] = id
            stack.append(start)
            var count = 0
            var box = (Int.max, Int.max, Int.min, Int.min)
            while let index = stack.popLast() {
                count += 1
                let x = index % w, y = index / w
                box = (min(box.0, x), min(box.1, y), max(box.2, x), max(box.3, y))
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
                    let n = ny * w + nx
                    if label[n] < 0, field.density[n] > inkThreshold {
                        label[n] = id
                        stack.append(n)
                    }
                }
            }
            sizes.append(count)
            boxes.append(box)
        }
        guard let largest = sizes.indices.max(by: { sizes[$0] < sizes[$1] }) else {
            return Shape(width: 0, height: 0, pieces: 0, strayArea: 0, top: 0, bottom: 0)
        }
        let box = boxes[largest]
        let total = sizes.reduce(0, +)
        return Shape(width: Float(box.2 - box.0 + 1) * field.scale, height: Float(box.3 - box.1 + 1) * field.scale,
                     pieces: sizes.filter { $0 * 100 >= sizes[largest] }.count,
                     strayArea: Float(total - sizes[largest]) / Float(total),
                     top: Float(box.1) * field.scale, bottom: Float(box.3 + 1) * field.scale)
    }

    /// The droplanding drop's shape at each of `times`.
    public static func dropShapes(_ session: OffscreenSession, times: [Double]) throws -> [Double: Shape] {
        var shapes: [Double: Shape] = [:]
        try play(Scenes.droplanding, on: session, times: times) { time, session in
            let ink = try session.inkTotal()
            shapes[time] = shape(Field(width: ink.width, height: ink.height, density: ink.density))
        }
        return shapes
    }

    /// How far the blue drop of `sink` (released at 1 s) has moved down at each of `after` seconds
    /// after its release, canvas px.
    public static func sinkTravel(_ session: OffscreenSession, after: [Double]) throws -> [Double: Float] {
        let release = 1.0
        var start: Float?
        var travel: [Double: Float] = [:]
        try play(Scenes.sink, on: session, times: [release] + after.map { release + $0 }) { time, session in
            guard let centre = try session.inkCentre(slot: 0)?.position else { return }
            if time == release { start = centre.y } else if let start { travel[time - release] = centre.y - start }
        }
        return travel
    }
}
