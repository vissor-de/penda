import Foundation
import PendaScenes
import simd
import Testing
@testable import PendaEngine

/// Step MK1: every drop, coloured or clear, pushes all the paint already in the bath outward by
/// Jaffer's area-keeping drop map, live and baked, while it grows and after it settles; and the
/// edges are smooth and antialiased.
@Suite("MarblingDropTests", .serialized, .gpuHeavy)
struct MarblingDropTests {
    static let marbling = MaterialLibrary().material(id: "marbling")

    /// Suminagashi with its drops landing exactly where they are put (no jitter), so rings can be
    /// measured from one centre; the water still drifts.
    static var suminagashi: MaterialDefinition {
        var definition = MaterialLibrary().material(id: "suminagashi")
        definition.params.topView?.marbling?.jitter = 0
        return definition
    }

    /// The clear drop's place in the suminagashi palette (0-based).
    static var clearSlot: Int { suminagashi.params.marbling!.palette.firstIndex(of: MarblingParams.clear)! }

    typealias Picture = MarblingMeasures.Picture

    /// Colour `colour`'s coverage at canvas point `p`, bilinear between px centres.
    static func cover(_ picture: Picture, _ colour: UInt8, _ p: SIMD2<Float>) -> Float {
        let x = p.x - 0.5, y = p.y - 0.5
        let x0 = Int(floor(x)), y0 = Int(floor(y))
        let fx = x - Float(x0), fy = y - Float(y0)
        func at(_ i: Int, _ j: Int) -> Float {
            let cx = min(max(i, 0), picture.width - 1), cy = min(max(j, 0), picture.height - 1)
            return picture.cover(colour, cy * picture.width + cx)
        }
        let top = at(x0, y0) * (1 - fx) + at(x0 + 1, y0) * fx
        let bottom = at(x0, y0 + 1) * (1 - fx) + at(x0 + 1, y0 + 1) * fx
        return top * (1 - fy) + bottom * fy
    }

    /// Where `colour` crosses ½ along the ray from `centre` at `angle`, from `from` to `to` px,
    /// sampled every 0.05 px: the radii, in order.
    static func crossings(_ picture: Picture, _ colour: UInt8, centre: SIMD2<Float>, angle: Float, from: Float, to: Float)
        -> [Float] {
        let direction = SIMD2(cos(angle), sin(angle))
        var result: [Float] = []
        var r = from
        var last = cover(picture, colour, centre + direction * r)
        while r < to {
            let next = r + 0.05
            let value = cover(picture, colour, centre + direction * next)
            if (last - 0.5) * (value - 0.5) < 0 || (value == 0.5 && last != 0.5) {
                result.append(r + 0.05 * (0.5 - last) / (value - last))
            }
            last = value
            r = next
        }
        return result
    }

    /// Runs until everything is baked: the operation list empty and at least one bake more.
    static func bakeAll(_ session: OffscreenSession, _ marbling: MarblingSimulation) throws {
        let bakes = marbling.bakeCount
        let limit = session.time + 10
        // Step MK3: bakes wait for a long list; these measure the base, so they bake everything.
        marbling.bakesEverything = true
        defer { marbling.bakesEverything = false }
        while !(marbling.operations.isEmpty && marbling.bakeCount > bakes), session.time < limit {
            try session.run(until: session.time + 0.05)
        }
    }

    // MARK: - Area

    /// 50 random drops in four colours: each colour's area is its drops' Σ π r² within 1%.
    @Test func areaIsKept() throws {
        let session = try OffscreenSession(definition: Self.marbling)
        let marbling = try #require(session.marbling)
        var seed: UInt64 = 0x00D1_0B50
        func random() -> Float {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(seed >> 40) / Float(1 << 24)
        }
        var expected = [Double](repeating: 0, count: 4)
        for index in 0..<50 {
            let radius = 30 + 60 * random()
            let colour = index % 4
            marbling.addDrop(at: SIMD2(1300 + 1240 * random(), 650 + 860 * random()), radius: radius, colour: colour)
            expected[colour] += Double.pi * Double(radius * radius)
            try session.run(until: session.time + 0.1)
        }
        try session.run(until: session.time + 1)
        let areas = try session.marblingAreas(margin: MarblingMeasures.areaMargin)
        var worst = 0.0
        for colour in 0..<4 {
            let error = areas[colour + 1] / expected[colour] - 1
            print(String(format: "MK1 area: colour %d: %.0f px² of %.0f (%+.3f%%)", colour + 1, areas[colour + 1], expected[colour],
                         error * 100))
            worst = max(worst, abs(error))
        }
        #expect(worst <= 0.01)
    }

    // MARK: - Displacement

    /// Drop A, then drop B at A's centre: A becomes a ring whose inner radius is B's radius within
    /// 1 px on every ray, and keeps its area within 1%. With `bake`, A is baked before B lands.
    static func ring(bake: Bool) throws -> (inner: [Float], outer: [Float], area: Double, expected: Double, bakes: Int) {
        let session = try OffscreenSession(definition: Self.marbling)
        let marbling = try #require(session.marbling)
        let centre = SIMD2<Float>(1920.3, 1080.6), a: Float = 150, b: Float = 90
        marbling.addDrop(at: centre, radius: a, colour: 0)
        if bake {
            try session.run(until: 1)
            try bakeAll(session, marbling)
            #expect(marbling.operations.isEmpty && marbling.bakeCount >= 1)
        } else {
            // B lands as A settles, before any bake.
            try session.run(until: Double(marbling.params.spreadTime) + 0.02)
            #expect(marbling.bakeCount == 0)
        }
        marbling.addDrop(at: centre, radius: b, colour: 1)
        try session.run(until: session.time + 1)
        let picture = try Picture(session)
        var inner: [Float] = [], outer: [Float] = []
        for k in 0..<72 {
            let angle = Float(k) * 2 * .pi / 72 + 0.013
            let found = crossings(picture, 1, centre: centre, angle: angle, from: 40, to: 230)
            if found.count == 2 {
                inner.append(found[0])
                outer.append(found[1])
            }
        }
        let area = try session.marblingAreas(margin: MarblingMeasures.areaMargin)[1]
        return (inner, outer, area, Double.pi * Double(a * a), marbling.bakeCount)
    }

    @Test(arguments: [false, true])
    func aLaterDropTurnsAnEarlierOneIntoARing(bake: Bool) throws {
        let result = try Self.ring(bake: bake)
        let b: Float = 90, outer = (150 * 150 + b * b).squareRoot()
        let innerError = result.inner.map { abs($0 - b) }.max() ?? .infinity
        let outerError = result.outer.map { abs($0 - outer) }.max() ?? .infinity
        print(String(format: "MK1 ring%@: %d rays, inner %.2f–%.2f px (B %.0f, worst %.2f), outer worst %.2f px, area %.0f of %.0f (%+.3f%%), %d bakes",
                     bake ? " (baked)" : "", result.inner.count, result.inner.min() ?? 0, result.inner.max() ?? 0, b, innerError,
                     outerError, result.area, result.expected, (result.area / result.expected - 1) * 100, result.bakes))
        #expect(result.inner.count == 72)
        #expect(innerError <= 1)
        #expect(outerError <= 1)
        #expect(abs(result.area / result.expected - 1) <= 0.01)
    }

    /// A drop held down keeps pushing everything, drops laid while it grows included: B, laid
    /// beside A while A is held, is pushed outward by A's later growth and keeps its area.
    @Test func aHeldDropPushesDropsLaidWhileItGrows() throws {
        let session = try OffscreenSession(definition: Self.marbling)
        let marbling = try #require(session.marbling)
        let centre = SIMD2<Float>(1920, 1080), beside = SIMD2<Float>(2060, 1080)
        session.inkSlot = 0
        UndoTests.gesture(session, id: 1, tool: .dropper, from: centre, to: centre, seconds: 2.5)
        try session.run(until: 0.5)
        let radiusAtB = marbling.dropRadius(heldTime: Float(session.time))
        session.inkSlot = 1
        UndoTests.gesture(session, id: 2, tool: .dropper, from: beside, to: beside, seconds: 0.05)
        try session.run(until: 4)
        let picture = try Picture(session)
        // B's colour: its centroid, distance from A's centre, and area.
        var sum = SIMD2<Double>(0, 0), weight = 0.0
        for y in 700..<1500 {
            for x in 1500..<2800 {
                let f = Double(picture.cover(2, y * picture.width + x))
                sum += SIMD2(Double(x) + 0.5, Double(y) + 0.5) * f
                weight += f
            }
        }
        let centroid = sum / max(weight, 1)
        let distance = simd_distance(centroid, SIMD2<Double>(Double(centre.x), Double(centre.y)))
        let full = marbling.dropRadius(heldTime: 2.5)
        // Where A's growth after B landed pushes B's centre: |p'|² = |p|² + (R² − r²).
        let expected = (Double(140 * 140) + Double(full * full - radiusAtB * radiusAtB)).squareRoot()
        print(String(format: "MK1 held: A %.0f px when B landed, %.0f px in the end; B's centre %.1f px from A's (pushed: about %.1f; not pushed: 140)",
                     radiusAtB, full, distance, expected))
        #expect(distance > 140 + 0.5 * (expected - 140))
        let areas = try session.marblingAreas(margin: MarblingMeasures.areaMargin)
        let aArea = Double.pi * Double(full * full)
        print(String(format: "MK1 held: A area %.0f of %.0f, B area %.0f", areas[1], aArea, areas[2]))
        #expect(abs(areas[1] / aArea - 1) <= 0.01)
    }

    // MARK: - Suminagashi

    /// 12 drops at one centre, ink and clear in turn: along every ray, exactly 12 rings (runs of
    /// ink and clear) out to the outermost ring, each thinner than the one inside it.
    @Test func suminagashiMakesTwelveRings() throws {
        let session = try OffscreenSession(definition: Self.suminagashi)
        let marbling = try #require(session.marbling)
        let centre = SIMD2<Float>(1920.3, 1080.6), radius: Float = 50
        for index in 0..<12 {
            marbling.addDrop(at: centre, radius: radius, colour: index % 2 == 0 ? 0 : Self.clearSlot)
            try session.run(until: session.time + 0.8)
        }
        try session.run(until: session.time + 1)
        let picture = try Picture(session)
        let outer = (12 * radius * radius).squareRoot()
        var counts: [Int] = []
        var widths = [[Float]](repeating: [], count: 12)
        for k in 0..<36 {
            let angle = Float(k) * 2 * .pi / 36 + 0.021
            let found = Self.crossings(picture, 1, centre: centre, angle: angle, from: 0, to: outer + 80)
            // The clear centre, then ink and clear in turn: 11 crossings inside, the 12th the edge.
            counts.append(found.count + 1)
            if found.count == 12 {
                let edges = [Float(0)] + found
                for ring in 0..<12 { widths[ring].append(edges[ring + 1] - edges[ring]) }
            }
        }
        let rings = Set(counts)
        for (k, count) in counts.enumerated() where count != 13 {
            let found = Self.crossings(picture, 1, centre: centre, angle: Float(k) * 2 * .pi / 36 + 0.021, from: 0, to: outer + 80)
            print("MK1 suminagashi ray \(k): " + found.map { String(format: "%.1f", $0) }.joined(separator: " "))
        }
        let mean = widths.map { $0.isEmpty ? 0 : $0.reduce(0, +) / Float($0.count) }
        print("MK1 suminagashi: rings per ray \(rings.sorted()), mean widths from the centre out "
              + mean.map { String(format: "%.1f", $0) }.joined(separator: ", ") + " px")
        // Runs, counted from the centre: 12 rings and then the open water.
        #expect(counts.allSatisfy { $0 == 13 })
        // Each ring thinner than the one inside it.
        #expect(zip(mean, mean.dropFirst()).allSatisfy { $0 > $1 })
    }

    /// A clear drop at the centre of an ink drop opens it into a ring of the same area (still
    /// water, so the ring stays round to measure).
    @Test func aClearDropOpensARing() throws {
        var definition = Self.suminagashi
        definition.params.topView?.marbling?.drift = 0
        let session = try OffscreenSession(definition: definition)
        let marbling = try #require(session.marbling)
        let centre = SIMD2<Float>(1920.3, 1080.6), ink: Float = 120, clear: Float = 70
        marbling.addDrop(at: centre, radius: ink, colour: 0)
        try session.run(until: 1)
        marbling.addDrop(at: centre, radius: clear, colour: Self.clearSlot)
        try session.run(until: 2)
        let picture = try Picture(session)
        var inner: [Float] = []
        for k in 0..<36 {
            let found = Self.crossings(picture, 1, centre: centre, angle: Float(k) * 2 * .pi / 36 + 0.02, from: 0, to: 200)
            if let first = found.first { inner.append(first) }
        }
        let area = try session.marblingAreas(margin: MarblingMeasures.areaMargin)[1]
        let expected = Double.pi * Double(ink * ink)
        print(String(format: "MK1 clear: inner radius %.2f–%.2f px (clear drop %.0f), ink area %.0f of %.0f (%+.3f%%)",
                     inner.min() ?? 0, inner.max() ?? 0, clear, area, expected, (area / expected - 1) * 100))
        #expect(inner.count == 36)
        #expect(inner.allSatisfy { abs($0 - clear) <= 2 })
        #expect(abs(area / expected - 1) <= 0.01)
    }

    /// The studio's way to the clear drop (its ink chosen: the slot and its swatch as the colour)
    /// lays water, not a grey paint: a dark drop, then the clear ink at its centre, is a ring.
    @Test func theClearInkIsWater() throws {
        var definition = Self.suminagashi
        definition.params.topView?.marbling?.drift = 0
        let session = try OffscreenSession(definition: definition)
        let marbling = try #require(session.marbling)
        let centre = SIMD2<Float>(1920, 1080)
        session.inkSlot = 0
        session.setPaintColour(PaintColour(hex: 0x14325E, materialID: definition.id))
        UndoTests.gesture(session, id: 1, tool: .dropper, from: centre, to: centre, seconds: 1)
        try session.run(until: 2)
        session.inkSlot = Self.clearSlot
        session.setPaintColour(PaintColour(hex: MarblingParams.clearSwatch, materialID: definition.id))
        UndoTests.gesture(session, id: 2, tool: .dropper, from: centre, to: centre, seconds: 0.5)
        try session.run(until: 4)
        let picture = try Picture(session)
        let middle = Int(centre.y) * picture.width + Int(centre.x)
        let found = Self.crossings(picture, UInt8(marbling.colourTable.firstIndex(of: 0x14325E)! + 1), centre: centre + 0.5,
                                   angle: 0.3, from: 0, to: 400)
        print("MK1 clear ink: centre index \(picture.first[middle]), table \(marbling.colourTable.map { String(format: "%06X", $0) }), dark edges at "
              + found.map { String(format: "%.1f", $0) }.joined(separator: ", "))
        #expect(picture.first[middle] == 0)
        #expect(!marbling.colourTable.contains(MarblingParams.clearSwatch))
        #expect(found.count == 2)
    }

    // MARK: - Pins

    /// The marbling and suminagashi pinned scenes, played as ToolOptionsTests plays them: their
    /// hashes now, against the pins (step MK1 changes them; they are reported, not re-pinned).
    @Test func marblingPinsNow() throws {
        // Step PF3: also with its exact settle off (the pins as they were).
        for pf3 in [true, false] {
            MarblingSimulation.pf3 = pf3
            defer { MarblingSimulation.pf3 = true }
            for name in ["marbling", "suminagashi"] {
                let scene = try #require(Scenes.scene(named: name))
                let end = min(scene.frameTimes.max() ?? 8, 8)
                let session = try OffscreenSession(definition: MaterialLibrary().material(id: scene.materialID))
                session.options = ToolOptions()
                try SceneMeasures.play(scene, on: session, times: [end]) { _, _ in }
                let pinned = try #require(PinnedHashes.scenes.first { $0.scene == name }?.hash)
                let owes = try #require(session.marbling).owesUpdate
                try session.settleForPin()
                print("MK1 pin \(name)\(pf3 ? "" : " (PF3 off)"): pinned \(pinned) · now \(try session.stateHash()) · update owed at \(end) s before settling: \(owes)")
            }
        }
    }

    /// Step RP2: each pinned scene played as ToolOptionsTests plays it, PF3 on, then settled for
    /// its pin (the due drift step, one whole exact redraw), against the same scene played with
    /// PF3 off and no drag frames, then given a whole exact evaluation: equal state hashes and
    /// pictures, so the pin is the exact picture.
    @Test(arguments: ["marbling", "suminagashi"])
    func pinnedScenesAreExactPictures(_ name: String) throws {
        func played(exactOnly: Bool) throws -> (hash: String, picture: Picture) {
            MarblingSimulation.pf3 = !exactOnly
            MarblingSimulation.dragFrames = !exactOnly
            MarblingSimulation.stylusMotion = !exactOnly
            defer {
                MarblingSimulation.pf3 = true
                MarblingSimulation.dragFrames = true
                MarblingSimulation.stylusMotion = true
            }
            let scene = try #require(Scenes.scene(named: name))
            let end = min(scene.frameTimes.max() ?? 8, 8)
            let session = try OffscreenSession(definition: MaterialLibrary().material(id: scene.materialID))
            session.options = ToolOptions()
            try SceneMeasures.play(scene, on: session, times: [end]) { _, _ in }
            #expect(try session.settleForPin())
            let hash = try session.stateHash()
            return (hash, try Picture(session))
        }
        let pin = try played(exactOnly: false)
        let exact = try played(exactOnly: true)
        let differing = pin.picture.first.indices.filter {
            pin.picture.first[$0] != exact.picture.first[$0] || pin.picture.second[$0] != exact.picture.second[$0]
                || pin.picture.coverage[$0] != exact.picture.coverage[$0]
        }.count
        print("RP2 \(name): PF3 on, settled \(pin.hash) · whole exact evaluation \(exact.hash) · \(differing) px differ")
        #expect(pin.hash == exact.hash)
        #expect(differing == 0)
    }

    // MARK: - Busy frames (step PF3)

    /// The four busy cases, each played until everything settles (its drops grown, its tool still,
    /// its redraws done; the drifting ones between drift steps): the picture equals a whole exact
    /// evaluation of the same operations (at the drift time it shows), byte for byte. Also step
    /// PF1's comb and ring drops a second after they end (before PF3, 310 and 6 px differed).
    static let busyCases: [(name: String, end: Double)] = [
        ("marbling", 21.5), ("suminagashi", 41), ("marbling 40 colours", 21.5), ("suminagashi drift", 36.3),
        ("marbling comb after m0-stone", 45.4), ("suminagashi ring drops", 26),
    ]

    @Test(arguments: busyCases.map(\.name))
    func busySettledPictureIsExact(_ name: String) throws {
        let end = try #require(Self.busyCases.first { $0.name == name }?.end)
        let all = TimingScenarios.busy + TimingScenarios.tools + ColourTimingScenarios.all + TimingScenarios.l1
        let scenario = try #require(all.first { $0.name == name })
        let session = try OffscreenSession(definition: MaterialLibrary().material(id: scenario.materialID))
        let marbling = try #require(session.marbling)
        try SceneMeasures.play(scenario.scene, on: session, times: [end]) { _, _ in }
        let settled = try Picture(session)
        marbling.holdsDrift = true
        defer { marbling.holdsDrift = false }
        marbling.redrawWholeExactly()
        let whole = try Picture(session)
        var differing = 0
        for i in settled.first.indices
        where settled.first[i] != whole.first[i] || settled.second[i] != whole.second[i] || settled.coverage[i] != whole.coverage[i] {
            differing += 1
        }
        print("PF3 \(name) settled at \(end) s against a whole evaluation: \(differing) of \(settled.first.count) px differ")
        #expect(differing == 0)
    }

    // MARK: - Cost

    /// The extra GPU time of MK1's edges (8 samples over 1.25 px at edge px, the base read
    /// smoothly) against step 3.45's (4 samples over 1 px, nearest), on the marbling scene's 7 s
    /// state (400 stones and 42 gel-git lines, baked; 3840 × 2160): a whole still redraw (four
    /// quarter frames), best of 5.
    @Test func edgeCost() throws {
        let bench = try MarblingTests.Bench()
        defer {
            MarblingSimulation.stillSamples = 8
            MarblingSimulation.smoothBase = true
        }
        func redraw(samples: UInt32, smooth: Bool) throws -> Double {
            MarblingSimulation.stillSamples = samples
            MarblingSimulation.smoothBase = smooth
            var best = Double.infinity
            for _ in 0..<5 {
                bench.marbling.setMaterial(bench.marbling.material)
                var total = 0.0, frames = 0
                while bench.marbling.owesUpdate && frames < 16 {
                    total += try bench.time { bench.marbling.encode(into: $0) }
                    frames += 1
                }
                best = min(best, total)
            }
            return best
        }
        let old = try redraw(samples: 4, smooth: false)
        let new = try redraw(samples: 8, smooth: true)
        let samplesOnly = try redraw(samples: 8, smooth: false)
        print(String(format: "MK1 cost: whole still redraw %.2f ms (3.45: 4 samples, nearest) → %.2f ms (MK1), +%.2f ms; 8 samples alone %.2f ms; per quarter frame +%.2f ms",
                     old, new, new - old, samplesOnly, (new - old) / 4))
        #expect(new < old * 3)
    }

    // MARK: - Edges

    /// The edges of a baked drop pushed into a thin ring by a large drop landing inside it, off its
    /// centre (its edge stretched up to 5.6 times along itself, the ring 3.6 to 14 px thick): along
    /// every ray across them, the px go from paint to none in a monotonic run of 1 to 3 px, and no
    /// px stands alone in a colour none of its 8 neighbours has. Returns the faults.
    static func edgeFaults() throws -> (faults: Int, noise: Int, rays: Int, badRays: Int, widths: [Int: Int]) {
        let session = try OffscreenSession(definition: Self.marbling)
        let marbling = try #require(session.marbling)
        let a = SIMD2<Float>(1900.4, 1080.3), b = SIMD2<Float>(1920.4, 1080.3)
        marbling.addDrop(at: a, radius: 60, colour: 0)
        try session.run(until: 1)
        try bakeAll(session, marbling)
        marbling.addDrop(at: b, radius: 220, colour: 1)
        try session.run(until: session.time + 1)
        try bakeAll(session, marbling)
        let picture = try Picture(session)
        // Isolated px: the dominant colour differs from all 8 neighbours'.
        func dominant(_ x: Int, _ y: Int) -> UInt8 {
            let i = y * picture.width + x
            return picture.coverage[i] > 127 ? picture.second[i] : picture.first[i]
        }
        var noise = 0
        let low = SIMD2<Int>(Int(b.x) - 300, Int(b.y) - 300), high = SIMD2<Int>(Int(b.x) + 300, Int(b.y) + 300)
        for y in low.y..<high.y {
            for x in low.x..<high.x {
                let c = dominant(x, y)
                var same = false
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        same = same || dominant(x + dx, y + dy) == c
                    }
                }
                if !same { noise += 1 }
            }
        }
        // Rays from B's centre across A's ring: the px they cross, in order.
        var rays = 0, badRays = 0
        var widths: [Int: Int] = [:]
        for k in 0..<720 {
            let angle = Float(k) * 2 * .pi / 720
            let direction = SIMD2(cos(angle), sin(angle))
            // The px the ray crosses, 4-connected (a diagonal step goes through the side px the
            // ray passes nearer), so no px of the edge is skipped.
            var pixels: [Int] = []
            var lastCell: SIMD2<Int>?
            var r: Float = 200
            while r < 280 {
                let p = b + direction * r
                let cell = SIMD2(Int(p.x), Int(p.y))
                if let last = lastCell, cell != last {
                    if cell.x != last.x && cell.y != last.y {
                        let a = SIMD2(cell.x, last.y), c = SIMD2(last.x, cell.y)
                        func gap(_ q: SIMD2<Int>) -> Float {
                            let d = SIMD2(Float(q.x) + 0.5, Float(q.y) + 0.5) - b
                            return abs(d.x * direction.y - d.y * direction.x)
                        }
                        let side = gap(a) <= gap(c) ? a : c
                        pixels.append(side.y * picture.width + side.x)
                    }
                }
                if lastCell != cell { pixels.append(cell.y * picture.width + cell.x) }
                lastCell = cell
                r += 0.1
            }
            let f = pixels.map { picture.cover(1, $0) }
            // Only rays where the ring is solid somewhere.
            guard let peak = f.indices.max(by: { f[$0] < f[$1] }), f[peak] >= 0.98 else { continue }
            rays += 1
            func side(_ indices: [Int]) -> (Int, Bool) {
                // From the solid px outward: the run of partial px until the first empty one.
                var width = 0, monotonic = true, last: Float = 1
                for i in indices {
                    let v = f[i]
                    if v <= 0.02 { return (width, monotonic) }
                    if v < 0.98 { width += 1 }
                    if v > last + 0.02 { monotonic = false }
                    last = v
                }
                return (width, monotonic)
            }
            let solidEnd = (peak..<f.count).last { f[$0] >= 0.98 && (peak...$0).allSatisfy { f[$0] >= 0.98 } } ?? peak
            let solidStart = (0...peak).first { f[$0] >= 0.98 && ($0...peak).allSatisfy { f[$0] >= 0.98 } } ?? peak
            let outward = side(Array((solidEnd + 1)..<f.count))
            let inward = side(Array((0..<solidStart).reversed()))
            for (width, monotonic) in [outward, inward] {
                widths[width, default: 0] += 1
                if !monotonic || width < 1 || width > 3 { badRays += 1 }
            }
        }
        return (noise + badRays, noise, rays, badRays, widths)
    }

    @Test func edgesAreSmooth() throws {
        let result = try Self.edgeFaults()
        print("MK1 edges: \(result.rays) rays across the ring, \(result.badRays) bad edges, \(result.noise) isolated px; edge widths "
              + result.widths.sorted { $0.key < $1.key }.map { "\($0.key) px: \($0.value)" }.joined(separator: ", ")
              + "; faults \(result.faults)")
        #expect(result.rays > 100)
        #expect(result.faults == 0)
    }
}
