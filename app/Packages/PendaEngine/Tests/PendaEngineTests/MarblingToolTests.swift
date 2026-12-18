import CryptoKit
import Foundation
import Metal
import PendaScenes
import simd
import Testing
@testable import PendaEngine

/// Step MK2: the stylus, comb and rake pull paint by Jaffer's smooth line deformation, z·u^(d/λ)
/// across the tine, each straight piece of the path the exact flow of a tine moving along it (so a
/// path's displacement does not depend on how finely it is sampled); and edges a later drop
/// stretched show no streaky fringe. Step MK3: the comb pulls as far as it travels (arches as tall
/// as the pull, 0.03 of that midway between tines, step MK3b), the fringe is removed at render time with the
/// base back to one byte a texel, and bakes wait for a long list.
@Suite("MarblingToolTests", .serialized, .gpuHeavy)
struct MarblingToolTests {
    static let marbling = MaterialLibrary().material(id: "marbling")
    typealias Picture = MarblingMeasures.Picture

    static let canvas = GridSize(width: 2560, height: 1440)
    static var params: MarblingParams { marbling.params.marbling! }

    /// A seeded random in [0, 1).
    struct Seeded {
        var seed: UInt64
        mutating func next() -> Float {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(seed >> 40) / Float(1 << 24)
        }
    }

    /// `count` seeded drops (radius 30–90 px, colours 1 to 4) within `box`, laid at once and spread.
    /// Returns each colour's Σ π r².
    @discardableResult
    static func drops(_ session: OffscreenSession, count: Int, seed: UInt64, box: (SIMD2<Float>, SIMD2<Float>)) throws -> [Double] {
        let marbling = try #require(session.marbling)
        var random = Seeded(seed: seed)
        var areas = [Double](repeating: 0, count: 4)
        for _ in 0..<count {
            let centre = box.0 + (box.1 - box.0) * SIMD2(random.next(), random.next())
            let radius = 30 + 60 * random.next()
            let colour = Int(random.next() * 4) % 4
            marbling.addDrop(at: centre, radius: radius, colour: colour)
            areas[colour] += Double.pi * Double(radius * radius)
        }
        try session.run(until: session.time + 1)
        return areas
    }

    /// The presented colour of every px, sRGB 0–255: its two colours by its coverage (no paint: the
    /// bath's colour).
    static func colours(_ picture: Picture, table: [UInt32]) -> [SIMD3<Float>] {
        func rgb(_ index: UInt8) -> SIMD3<Float> {
            let hex: UInt32 = index == 0 ? 0xE0DBCE : table[Int(index) - 1]
            return SIMD3(Float((hex >> 16) & 0xFF), Float((hex >> 8) & 0xFF), Float(hex & 0xFF))
        }
        return (0..<picture.first.count).map { i in
            let c = Float(picture.coverage[i]) / 255
            return rgb(picture.first[i]) * (1 - c) + rgb(picture.second[i]) * c
        }
    }

    /// Every straight piece of `points` split into `split` pieces in line.
    static func split(_ points: [SIMD2<Float>], _ split: Int) -> [SIMD2<Float>] {
        var result = [points[0]]
        for (a, b) in zip(points, points.dropFirst()) {
            for k in 1...split {
                result.append(a + (b - a) * Float(k) / Float(split))
            }
        }
        return result
    }

    // MARK: - Sampling independence

    /// The same path laid on the same drops with every piece split into 1, 2 and 4 pieces in line
    /// (kept as separate pieces): the presented px, and how many of them differ from the unsplit
    /// path's by more than 1 sRGB step in any channel.
    static func sampling(_ path: [SIMD2<Float>], comb: Bool) throws -> [(split: Int, off: Int, total: Int, worst: Float)] {
        var pictures: [[SIMD3<Float>]] = []
        for parts in [1, 2, 4] {
            let session = try OffscreenSession(definition: Self.marbling, canvas: Self.canvas)
            let marbling = try #require(session.marbling)
            try drops(session, count: 60, seed: 0x5A3D, box: (SIMD2(200, 150), SIMD2(2360, 1290)))
            marbling.addPath(split(path, parts), comb: comb, simplify: false)
            try session.run(until: session.time + 1)
            pictures.append(colours(try Picture(session), table: marbling.colourTable))
        }
        return [2, 4].enumerated().map { k, parts in
            var off = 0
            var worst: Float = 0
            for (a, b) in zip(pictures[0], pictures[k + 1]) {
                let d = abs(a - b).max()
                worst = max(worst, d)
                if d > 1 { off += 1 }
            }
            return (parts, off, pictures[0].count, worst)
        }
    }

    @Test func aCombPullDoesNotDependOnItsSampling() throws {
        for r in try Self.sampling([SIMD2(1280.3, -900), SIMD2(1280.3, 2340)], comb: true) {
            print(String(format: "MK2 sampling comb x%d: %d of %d px differ by more than 1 step (%.4f%%), worst %.1f", r.split, r.off, r.total,
                         100 * Double(r.off) / Double(r.total), r.worst))
            #expect(Double(r.off) <= 0.001 * Double(r.total))
        }
    }

    @Test func aStylusZigzagDoesNotDependOnItsSampling() throws {
        let zigzag: [SIMD2<Float>] = [SIMD2(200, 200), SIMD2(2360, 400), SIMD2(200, 600), SIMD2(2360, 800), SIMD2(200, 1000), SIMD2(2360, 1200)]
        for r in try Self.sampling(zigzag, comb: false) {
            print(String(format: "MK2 sampling zigzag x%d: %d of %d px differ by more than 1 step (%.4f%%), worst %.1f", r.split, r.off, r.total,
                         100 * Double(r.off) / Double(r.total), r.worst))
            #expect(Double(r.off) <= 0.001 * Double(r.total))
        }
    }

    // MARK: - The V wake

    /// Two straight bands (colour 1 left of x = 900, colour 2 from 900 to 1280, water beyond: two
    /// concentric drops 6000 px across centred far to the left), then one stylus pass along
    /// y = 720.5 from far left to far right. On each row d px from the tine, both boundaries must
    /// have moved by z·u^(d/λ) within 1 px.
    @Test func oneTineLeavesASmoothVWake() throws {
        let session = try OffscreenSession(definition: Self.marbling, canvas: Self.canvas)
        let marbling = try #require(session.marbling)
        let centre = SIMD2<Float>(-5000, 720.5)
        let inner: Float = 5900, outer: Float = 6280
        marbling.addDrop(at: centre, radius: (outer * outer - inner * inner).squareRoot(), colour: 1)
        marbling.addDrop(at: centre, radius: inner, colour: 0)
        try session.run(until: 1)
        let distances: [Float] = [0, 5, 10, 20, 30, 40, 60, 80, 120, 160]
        func boundaries(_ picture: Picture) throws -> [[Float]] {
            try distances.map { d in
                let row = Int(720.5 + d - 0.5)
                return [try #require(picture.crossing(row: row, from: 700, to: 1200, colour: 1)),
                        try #require(picture.crossing(row: row, from: 1100, to: 1500, colour: 2))]
            }
        }
        let before = try boundaries(try Picture(session))
        marbling.addPath([SIMD2(-600, 720.5), SIMD2(3200, 720.5)], comb: false)
        try session.run(until: 2)
        let after = try boundaries(try Picture(session))
        var worst: Float = 0
        for (k, d) in distances.enumerated() {
            let model = Self.params.stylusShift * pow(Self.params.falloffBase, d / Self.params.falloffLength)
            let shifts = zip(after[k], before[k]).map { $0 - $1 }
            worst = max(worst, shifts.map { abs($0 - model) }.max()!)
            print(String(format: "MK2 wake: %3.0f px from the tine: shifts %.2f, %.2f px, model z·u^(d/λ) %.2f px", d, shifts[0], shifts[1], model))
        }
        print(String(format: "MK2 wake: worst %.2f px from the model", worst))
        #expect(worst <= 1)
    }

    // MARK: - Scallops

    /// Horizontal stripes: `count` concentric drops centred far below the tray, so their boundaries
    /// cross it as near straight lines `spacing` px apart from y = `top`. Colours 1 to 4 in turn.
    static func stripes(_ marbling: MarblingSimulation, count: Int, top: Float, spacing: Float) {
        let centre = SIMD2<Float>(1280, 1440 + 6000)
        // Boundaries from the outermost (y = top) in: radii ρ_j; drop j's r² = ρ_j² − ρ_{j+1}².
        let radii = (0..<count).map { centre.y - (top + spacing * Float($0)) }
        for j in 0..<count {
            let next = j + 1 < count ? radii[j + 1] : 0
            marbling.addDrop(at: centre, radius: (radii[j] * radii[j] - next * next).squareRoot(), colour: j % 4)
        }
    }

    /// Step MK3: ten stripes 40 px apart (y = 430 to 790), then one comb pull of 30 px straight
    /// down the middle (x = 1280, y = 600 to 630): every boundary becomes a row of scallops, one per
    /// tine, the boundary shifted by the pull's travel times T(x)/T(0). Over 960 columns of each of the 8 inner boundaries, the boundary's second
    /// derivative along itself (its curvature, y'' / (1 + y'²)^1.5, from differences over 3 px, which
    /// the 8-sample antialiasing places to about 0.15 px), away from the tine lines (more than 5 px,
    /// where the V is sharp by design), keeps under the bound: the model's largest (the scallops' own
    /// round bottoms) plus 0.15 per px. And the scallops' cusps lie one tine spacing apart.
    @Test func aCombMakesEvenSmoothScallops() throws {
        let session = try OffscreenSession(definition: Self.marbling, canvas: Self.canvas)
        let marbling = try #require(session.marbling)
        let top: Float = 430, gap: Float = 40, travel: Float = 30
        Self.stripes(marbling, count: 10, top: top, spacing: gap)
        try session.run(until: 1)
        marbling.addPath([SIMD2(1280, 600), SIMD2(1280, 600 + travel)], comb: true)
        try session.run(until: 2)
        let picture = try Picture(session)
        let spacing = Self.params.combSpacing
        let lambda = marbling.combFalloff(spacing: spacing)
        let peak = marbling.combProfile(0, spacing: spacing, falloff: lambda)
        let h = 3
        var worst: Float = 0, model: Float = 0, columns = 0
        var cusps: [Float] = []
        func shape(_ x: Float) -> Float {
            travel * marbling.combProfile(x - 1280, spacing: spacing, falloff: lambda) / peak
        }
        for k in 1..<9 {
            let colour = UInt8(k % 4 + 1)
            let line = top + gap * Float(k)
            var ys: [Float] = []
            for x in 800..<1760 {
                var previous = picture.cover(colour, Int(line - 10) * picture.width + x)
                var found: Float = .nan
                for y in Int(line - 9)...Int(line + travel + 6) {
                    let value = picture.cover(colour, y * picture.width + x)
                    if (previous < 0.5) != (value < 0.5) {
                        found = Float(y - 1) + 0.5 + (0.5 - previous) / (value - previous)
                        break
                    }
                    previous = value
                }
                ys.append(found)
            }
            for i in h..<(ys.count - h) {
                let x = Float(800 + i) + 0.5
                let fromTine = abs((x - 1280).truncatingRemainder(dividingBy: spacing))
                guard min(fromTine, spacing - fromTine) > Float(h + 2), !ys[i - h].isNaN, !ys[i].isNaN, !ys[i + h].isNaN else { continue }
                let hh = Float(h)
                let second = (ys[i + h] - 2 * ys[i] + ys[i - h]) / (hh * hh)
                let first = (ys[i + h] - ys[i - h]) / (2 * hh)
                worst = max(worst, abs(second / pow(1 + first * first, 1.5)))
                let m2 = (shape(x + hh) - 2 * shape(x) + shape(x - hh)) / (hh * hh)
                let m1 = (shape(x + hh) - shape(x - hh)) / (2 * hh)
                model = max(model, abs(m2 / pow(1 + m1 * m1, 1.5)))
                columns += 1
            }
            if k == 4 {
                for i in 2..<(ys.count - 2) where ys[i] > ys[i - 1] && ys[i] >= ys[i + 1] && ys[i] > ys[i - 2] && ys[i] >= ys[i + 2] {
                    cusps.append(Float(800 + i) + 0.5)
                }
            }
        }
        let gaps = zip(cusps.dropFirst(), cusps).map { $0 - $1 }
        let bound = model + 0.15
        print(String(format: "MK3 scallops: %d columns, largest curvature %.3f per px, model %.3f, bound %.3f; cusps %d, spacing %.2f–%.2f px (tines %.0f px, λ %.2f px)",
                     columns, worst, model, bound, cusps.count, gaps.min() ?? 0, gaps.max() ?? 0, spacing, lambda))
        #expect(columns > 3000)
        #expect(worst <= bound)
        #expect(!gaps.isEmpty && gaps.allSatisfy { abs($0 - spacing) <= 1 })
    }

    // MARK: - Arches (step MK3)

    /// mk2-stripes as the previews play it: eight 180 px bands, then a 160 px comb pull down
    /// x = 1280.5. On every inner band edge (y = 180 to 1260), over the 25 tines within 300 px of
    /// the pull: the edge's shift on each tine's px column (the arch's height) is the pull's length
    /// within 5%, and midway between tines it is 0.03 of that (within 0.005; step MK3b, MK3: 0.3).
    @Test func aCombPullsArchesAsTallAsItsTravel() throws {
        let scene = try #require(Scenes.scene(named: "mk2-stripes"))
        let session = try OffscreenSession(definition: Self.marbling, canvas: try #require(scene.canvas))
        try SceneMeasures.play(scene, on: session, times: scene.frameTimes) { _, _ in }
        let picture = try Picture(session)
        let pull = Scenes.mk2StripesPull, centre = Scenes.mk2StripesCentre, band = Scenes.mk2StripesBand
        let spacing = Self.params.combSpacing
        var tips: [Float] = [], ratios: [Float] = [], troughs: [Float] = []
        for edge in 1...7 {
            let radius = centre.y - band * Float(edge)
            let colour = UInt8(edge % 4 + 1)
            // The edge's row before the pull, and the row where `colour` (the band below it) begins now.
            func shift(_ column: Int) throws -> Float {
                let dx = Float(column) + 0.5 - centre.x
                let before = centre.y - (radius * radius - dx * dx).squareRoot()
                var previous = picture.cover(colour, Int(before - 12) * picture.width + column)
                for y in Int(before - 11)...Int(before + band - 6) {
                    let value = picture.cover(colour, y * picture.width + column)
                    if previous < 0.5, value >= 0.5 {
                        return Float(y - 1) + 0.5 + (0.5 - previous) / (value - previous) - before
                    }
                    previous = value
                }
                throw MarblingMeasures.MeasureError.notMarbling
            }
            for j in -12...12 {
                let tine = Int(pull.x - 0.5) + j * Int(spacing)
                let tip = try shift(tine)
                let trough = try shift(tine + Int(spacing / 2))
                tips.append(tip)
                troughs.append(trough)
                ratios.append(trough / tip)
            }
        }
        let worstTip = tips.map { abs($0 / pull.length - 1) }.max() ?? 1
        let worstRatio = ratios.map { abs($0 - MarblingSimulation.combMidway) }.max() ?? 1
        print(String(format: "MK3 arches: pull %.0f px; arch height on the tines %.1f–%.1f px (worst %.2f%% from the pull); midway %.1f–%.1f px, ratio %.3f–%.3f (target %.2f)",
                     pull.length, tips.min() ?? 0, tips.max() ?? 0, 100 * worstTip, troughs.min() ?? 0, troughs.max() ?? 0,
                     ratios.min() ?? 0, ratios.max() ?? 0, MarblingSimulation.combMidway))
        #expect(tips.count == 175)
        #expect(worstTip <= 0.05)
        #expect(worstRatio <= 0.005)
    }

    // MARK: - Drag speed keeps the picture (step PF1)

    /// Step PF1's three busy drags (TimingScenarios.l1): the comb after m0-stone, the stylus over the
    /// 3.44 scene and suminagashi's ring drops, played past their end on the timing protocol's
    /// material and canvas. The still picture then (first, second, coverage of every px), hashed, is
    /// byte for byte what it was before PF1's speed-ups (recorded on the engine before them).
    static let stillPictures: [(name: String, time: Double, hash: String)] = [
        ("marbling comb after m0-stone", 0, "0be192f70f71998ff303613c2c47b96f64278c0d6f2ba424a210b021454a5720"),
        ("marbling stylus drag", 21, "200ea2c6994ac20bc84319ab07d39395c10f0e48b8b79b70c65bc7d5ec6a2dfd"),
        ("suminagashi ring drops", 26, "269aff01d5634c7d3e7d7d1d9973e86668adcb4a9ab5401f6a2c4250a8eb29d3"),
    ]

    @Test(arguments: stillPictures.map(\.name))
    func dragsLeaveTheStillPictureUnchanged(_ name: String) throws {
        let item = try #require(Self.stillPictures.first { $0.name == name })
        let scenario = try #require(TimingScenarios.l1.first { $0.name == name })
        if name == "marbling stylus drag" {
            // Step PF2: the stylus drags in motion frames and is redrawn exactly when it stops. Its
            // still picture against step PF1's (still updates while it moved), as drawn: they differ
            // where PF1's was not exact (px resolved against neighbours of the quarter before, and
            // px not redrawn after a bake): measured 4832 px (0.058%), up to 169.8 sRGB steps, every
            // one of them where PF1's picture differs from a whole evaluation. So the bound (1 sRGB
            // step, 0.1% of px) holds against PF1's operations evaluated whole, exactly: the same.
            func render(motion: Bool) throws -> (still: [UInt16], whole: [UInt16], hash: String?) {
                MarblingSimulation.stylusMotion = motion
                // Step PF3's exact settle off for PF1's picture (it is a whole evaluation, as PF2's).
                MarblingSimulation.pf3 = motion
                defer {
                    MarblingSimulation.stylusMotion = true
                    MarblingSimulation.pf3 = true
                }
                let session = try OffscreenSession(definition: MaterialLibrary().material(id: scenario.materialID))
                let marbling = try #require(session.marbling)
                try SceneMeasures.play(scenario.scene, on: session, times: [item.time]) { _, _ in }
                var hash: String?
                if !motion {
                    let picture = try Picture(session)
                    var hasher = SHA256()
                    hasher.update(data: Data(picture.first))
                    hasher.update(data: Data(picture.second))
                    hasher.update(data: Data(picture.coverage))
                    hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                }
                let width = session.canvasSize.width, height = session.canvasSize.height
                let still = try session.render(width: width, height: height)
                marbling.redrawWholeExactly()
                return (still, try session.render(width: width, height: height), hash)
            }
            func compare(_ a: [UInt16], _ b: [UInt16]) -> (share: Double, largest: Float, count: Int) {
                var largest: Float = 0
                var differing = 0
                for i in stride(from: 0, to: a.count, by: 4) where a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2] {
                    differing += 1
                    func linear(_ raw: [UInt16]) -> SIMD3<Float> {
                        SIMD3(Float(Float16(bitPattern: raw[i])), Float(Float16(bitPattern: raw[i + 1])), Float(Float16(bitPattern: raw[i + 2])))
                    }
                    largest = max(largest, CarriedInkTests.step(linear(a), linear(b)))
                }
                return (Double(differing) / Double(a.count / 4), largest, differing)
            }
            let before = try render(motion: false)
            let after = try render(motion: true)
            #expect(before.hash == item.hash)
            let raw = compare(before.still, after.still)
            let exact = compare(before.whole, after.still)
            print(String(format: "PF2 stylus still picture against PF1's: %d px differ (%.4f%%), largest %.2f sRGB steps; against PF1's operations evaluated whole: %d px (%.4f%%), largest %.2f",
                         raw.count, raw.share * 100, raw.largest, exact.count, exact.share * 100, exact.largest))
            #expect(exact.largest <= 1)
            #expect(exact.share <= 0.001)
            return
        }
        // The comb's drag runs 8 s from 2 s before its measuring starts; a second after it ends.
        let time = item.time > 0 ? item.time : scenario.measureFrom - 2 + 9
        // Step PF3: once nothing more is owed (and after a bake, and on each drift step of a still
        // bath) the picture is redrawn whole and exactly, so these pictures change by sampling: with
        // PF3 off the still picture is byte for byte PF1's; with it on, it is a whole evaluation of
        // the same operations (MarblingDropTests.busySettledPictureIsExact).
        MarblingSimulation.pf3 = false
        defer { MarblingSimulation.pf3 = true }
        let session = try OffscreenSession(definition: MaterialLibrary().material(id: scenario.materialID))
        try SceneMeasures.play(scenario.scene, on: session, times: [time]) { _, _ in }
        let picture = try Picture(session)
        var hasher = SHA256()
        hasher.update(data: Data(picture.first))
        hasher.update(data: Data(picture.second))
        hasher.update(data: Data(picture.coverage))
        let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        print(String(format: "PF1 still picture: %@ at %.2f s, PF3 off: %@ (before PF1: %@)", name, time, hash, item.hash))
        #expect(hash == item.hash)
    }

    /// Step PF2: after the stylus drags (motion frames) and stops, the still picture is what a whole
    /// evaluation of the same operations at the still picture's quality gives, byte for byte.
    @Test func stylusStopRedrawsExactly() throws {
        let scenario = try #require(TimingScenarios.l1.first { $0.name == "marbling stylus drag" })
        let session = try OffscreenSession(definition: MaterialLibrary().material(id: scenario.materialID))
        let marbling = try #require(session.marbling)
        try SceneMeasures.play(scenario.scene, on: session, times: [21]) { _, _ in }
        let stopped = try Picture(session)
        marbling.redrawWholeExactly()
        let whole = try Picture(session)
        var differing = 0
        for i in stopped.first.indices
        where stopped.first[i] != whole.first[i] || stopped.second[i] != whole.second[i] || stopped.coverage[i] != whole.coverage[i] {
            differing += 1
        }
        print(String(format: "PF2 stylus stop redraw against a whole evaluation: %d of %d px differ", differing, stopped.first.count))
        #expect(differing == 0)
    }

    // MARK: - No field drift (step MK3b)

    /// m0-stone, then a comb pulled wall to wall across it (along x, beyond both sides): the change
    /// in the share of the canvas's left and right 20% strips covered by paint. Report only (step
    /// L1): a long pull draws the paint into fine lines with water between them, as real nonpareil
    /// does (MK3b measured −44.9% left, −9.1% right).
    @Test func aLongCombPullKeepsTheField() throws {
        let scene = try #require(Scenes.scene(named: "m0-stone"))
        let session = try OffscreenSession(definition: Self.marbling, canvas: try #require(scene.canvas))
        let marbling = try #require(session.marbling)
        try SceneMeasures.play(scene, on: session, times: scene.frameTimes) { _, _ in }
        func strips(_ picture: Picture) -> (left: Double, right: Double) {
            let strip = picture.width / 5
            let rows = Double(picture.height * strip)
            let left = (1 - picture.area(0) { x, _ in x < strip } / rows)
            let right = (1 - picture.area(0) { x, _ in x >= picture.width - strip } / rows)
            return (left, right)
        }
        let before = strips(try Picture(session))
        let width = Float(session.canvasSize.width), height = Float(session.canvasSize.height)
        marbling.addPath([SIMD2(-200, 0.5 * height + 0.3), SIMD2(width + 200, 0.5 * height + 0.3)], comb: true)
        try session.run(until: session.time + 1)
        let after = strips(try Picture(session))
        let left = after.left / before.left - 1, right = after.right / before.right - 1
        print(String(format: "MK3b strips: a %.0f px pull; paint cover in the left 20%% %.2f%% → %.2f%% (%+.2f%%), right 20%% %.2f%% → %.2f%% (%+.2f%%); λ %.2f px",
                     width + 400, 100 * before.left, 100 * after.left, 100 * left, 100 * before.right, 100 * after.right, 100 * right,
                     marbling.combFalloff(spacing: Self.params.combSpacing)))
    }

    // MARK: - Area

    /// 60 drops in the middle of the tray, then a comb pull across, a stylus wave and an
    /// alternating rake pull down (all from beyond the tray to beyond it): every colour's area equals
    /// its drops' Σ π r² within 1%. Step MK3: a comb shifts the paint on its tines by its whole
    /// travel (up to 3960 px here), so the areas are counted 4500 px around the tray.
    @Test func toolsKeepEveryArea() throws {
        let session = try OffscreenSession(definition: Self.marbling, canvas: Self.canvas)
        let marbling = try #require(session.marbling)
        let expected = try Self.drops(session, count: 60, seed: 0xA4EA, box: (SIMD2(700, 420), SIMD2(1860, 1020)))
        marbling.addPath([SIMD2(-700, 700.3), SIMD2(3260, 700.3)], comb: true)
        try session.run(until: session.time + 0.5)
        marbling.addPath((0...200).map { k in
            let x = -700 + Float(k) * 19.8
            return SIMD2(x, 720 + 180 * sin(x / 260))
        }, comb: false)
        try session.run(until: session.time + 0.5)
        marbling.addPath([SIMD2(1300.7, -900), SIMD2(1300.7, 2340)], comb: true, alternate: true)
        try session.run(until: session.time + 1.5)
        let areas = try session.marblingAreas(margin: MarblingMeasures.areaMargin)
        var worst = 0.0
        for colour in 0..<4 {
            let area = areas[colour + 1]
            let change = area / expected[colour] - 1
            worst = max(worst, abs(change))
            print(String(format: "MK3 area: colour %d: %.0f px² of %.0f (%+.3f%%)", colour + 1, area, expected[colour], 100 * change))
        }
        #expect(worst <= 0.01)
    }

    // MARK: - Edge straightness

    /// The streak measure: every colour boundary of the presented picture, found where a column
    /// (for edges within 45° of horizontal) or a row (the others) passes from one colour to another
    /// (the ½ crossing of the first colour's coverage, px centres interpolated), chained from column
    /// to column (row to row) while the same two colours meet within 1.5 px; along each chain, every
    /// run of 8 px has a quadratic fitted to its offsets, and the variance of the residuals,
    /// measured along the edge's normal, is the run's straightness (px²). A smooth edge, even a
    /// curved one, scores about 0.001; a fringe of slivers, an edge whose position alternates from
    /// px to px, 0.05 and more.
    struct Straightness {
        var runs = 0
        var variances: [Float] = []
        var places: [(variance: Float, vertical: Bool, line: Int, at: Float, offsets: [Float])] = []
        var mean: Float { variances.isEmpty ? 0 : variances.reduce(0, +) / Float(variances.count) }
        func percentile(_ p: Float) -> Float {
            guard !variances.isEmpty else { return 0 }
            let sorted = variances.sorted()
            return sorted[min(Int(Float(sorted.count) * p), sorted.count - 1)]
        }
        func above(_ bound: Float) -> Int { variances.filter { $0 > bound }.count }
    }

    static func straightness(_ picture: Picture, inside: (Int, Int) -> Bool = { _, _ in true }) -> Straightness {
        var result = Straightness()
        let w = picture.width, h = picture.height
        func dominant(_ i: Int) -> UInt8 { picture.coverage[i] < 128 ? picture.first[i] : picture.second[i] }
        // Both directions: columns (an edge's offset y over x), then rows (x over y).
        for vertical in [true, false] {
            let lines = vertical ? w : h, length = vertical ? h : w
            func index(_ line: Int, _ k: Int) -> Int { vertical ? k * w + line : line * w + k }
            // Each line's crossings: position along the line, the two colours.
            var crossings: [[(at: Float, a: UInt8, b: UInt8)]] = Array(repeating: [], count: lines)
            for line in 0..<lines {
                var previous = dominant(index(line, 0))
                for k in 1..<length {
                    let colour = dominant(index(line, k))
                    if colour != previous {
                        let c0 = picture.cover(previous, index(line, k - 1)), c1 = picture.cover(previous, index(line, k))
                        let t = c0 - c1 > 1e-4 ? min(max((c0 - 0.5) / (c0 - c1), 0), 1) : 0.5
                        crossings[line].append((Float(k - 1) + 0.5 + t, previous, colour))
                    }
                    previous = colour
                }
            }
            // Chains: each crossing joined to the nearest one on the next line between the same
            // colours, within 1.5 px; each used once.
            var used = crossings.map { Array(repeating: false, count: $0.count) }
            for line in 0..<lines {
                for start in crossings[line].indices where !used[line][start] {
                    var chain: [(Int, Float)] = [(line, crossings[line][start].at)]
                    used[line][start] = true
                    var current = crossings[line][start]
                    var next = line + 1
                    while next < lines {
                        var best = -1
                        var gap: Float = 1.5
                        for (j, c) in crossings[next].enumerated() where !used[next][j] && c.a == current.a && c.b == current.b {
                            let d = abs(c.at - current.at)
                            if d < gap { gap = d; best = j }
                        }
                        guard best >= 0 else { break }
                        used[next][best] = true
                        current = crossings[next][best]
                        chain.append((next, current.at))
                        next += 1
                    }
                    guard chain.count >= 8 else { continue }
                    for first in stride(from: 0, through: chain.count - 8, by: 4) {
                        let run = chain[first..<first + 8]
                        let x0 = Float(run.first!.0)
                        guard inside(vertical ? run.first!.0 : Int(run.first!.1), vertical ? Int(run.first!.1) : run.first!.0) else { continue }
                        // Least squares quadratic y = c0 + c1 t + c2 t², t = x − x0 − 3.5.
                        var s = [Double](repeating: 0, count: 5), sy = [Double](repeating: 0, count: 3)
                        for (x, y) in run {
                            let t = Double(Float(x) - x0 - 3.5)
                            var p = 1.0
                            for k in 0..<5 {
                                s[k] += p
                                if k < 3 { sy[k] += p * Double(y) }
                                p *= t
                            }
                        }
                        let m = [[s[0], s[1], s[2]], [s[1], s[2], s[3]], [s[2], s[3], s[4]]]
                        guard let c = solve3(m, sy) else { continue }
                        // Only runs within 45° of this direction (the other direction measures the rest).
                        guard abs(c[1]) <= 1 else { continue }
                        var sum = 0.0
                        for (x, y) in run {
                            let t = Double(Float(x) - x0 - 3.5)
                            let r = Double(y) - (c[0] + c[1] * t + c[2] * t * t)
                            let slope = c[1] + 2 * c[2] * t
                            sum += r * r / (1 + slope * slope)
                        }
                        result.variances.append(Float(sum / 8))
                        if sum / 8 > 0.15 { result.places.append((Float(sum / 8), vertical, run.first!.0, run.first!.1, run.map { $0.1 })) }
                        result.runs += 1
                    }
                }
            }
        }
        return result
    }

    static func solve3(_ m: [[Double]], _ b: [Double]) -> [Double]? {
        func det(_ a: [[Double]]) -> Double {
            a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
                + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
        }
        let d = det(m)
        guard abs(d) > 1e-9 else { return nil }
        return (0..<3).map { k in
            var a = m
            for r in 0..<3 { a[r][k] = b[r] }
            return det(a) / d
        }
    }

    /// The m0-stone scene played as the previews play it (2560 × 1440), its last frame, and the
    /// bakes it made.
    static func stonePicture() throws -> (picture: Picture, bakes: Int) {
        let scene = try #require(Scenes.scene(named: "m0-stone"))
        let session = try OffscreenSession(definition: Self.marbling, canvas: try #require(scene.canvas))
        try SceneMeasures.play(scene, on: session, times: scene.frameTimes) { _, _ in }
        return (try Picture(session), try #require(session.marbling).bakeCount)
    }

    /// No streaks: along m0-stone's edges (220 drops, the later ones stretching the earlier
    /// edges round them), the boundary's offset along its normal, over every 8 px run, less a
    /// quadratic through it, varies by at most these (px²). Before step MK2 (bases of colour
    /// indices alone, re-quantized to the texel grid at each of the stone's 166 bakes): mean
    /// 0.0505, 99th percentile 0.240; step MK2 (edge lines in a 4-byte base): 0.0291, 0.152. One
    /// analytic ring, never baked: mean 0.011, 99th 0.038. Step MK3 (a 1-byte base again, read
    /// by a B-spline where two colours meet; bakes only past 64 operations, at least 32 at a time;
    /// edge px sampling the base along the stretch): the bounds below; and the stone's bakes at
    /// most half step MK2's 166 (its drops' cuts, step MK1, make about 11 operations a drop).
    static let streakMean: Float = 0.03
    static let streak99: Float = 0.17
    static let stoneBakes = 83

    @Test func stoneEdgesAreStraight() throws {
        let (picture, bakes) = try Self.stonePicture()
        let s = Self.straightness(picture)
        print(String(format: "MK3 streaks: %d runs of 8 px on m0-stone's edges, variance mean %.4f px², 99th percentile %.4f, 99.9th %.4f, largest %.4f; runs over 0.02: %d, over 0.05: %d (bounds: mean %.3f, 99th %.2f); bakes %d (MK2: 166)",
                     s.runs, s.mean, s.percentile(0.99), s.percentile(0.999), s.variances.max() ?? 0, s.above(0.02), s.above(0.05),
                     Self.streakMean, Self.streak99, bakes))
        #expect(s.runs > 5000)
        #expect(s.mean <= Self.streakMean)
        #expect(s.percentile(0.99) <= Self.streak99)
        #expect(bakes <= Self.stoneBakes)
    }

    // MARK: - Memory (step MK3)

    /// The two base textures at 3840 × 2160: one byte a texel again (step MK2's four came to
    /// 250.6 MB), under 70 MB.
    @Test func baseIsOneByteATexel() throws {
        let session = try OffscreenSession(definition: Self.marbling, canvas: GridSize(width: 3840, height: 2160))
        let marbling = try #require(session.marbling)
        let bytes = Double(marbling.base.width * marbling.base.height) * 2
        let allocated = Double(marbling.base.allocatedSize) * 2
        print(String(format: "MK3 memory: base %d × %d, %@, two textures %.1f MB (%.1f MB allocated; MK2: 250.6 MB)",
                     marbling.base.width, marbling.base.height, String(describing: marbling.base.pixelFormat), bytes / 1e6, allocated / 1e6))
        #expect(marbling.base.pixelFormat == .r8Uint)
        #expect(bytes < 70e6)
        #expect(allocated < 70e6)
    }

    // MARK: - Cost

    /// The GPU time of step MK3 at 3840 × 2160, on the marbling scene's baked state (400 stones,
    /// 42 gel-git lines): (1) a whole still redraw (four quarter frames) with 60 drops over the base,
    /// with and without the edge px's samples along the stretch, best of 3; (2) a whole bake of 64
    /// operations (40 drops, 24 comb and stylus pulls; the app spreads it over 24 frames), best of 5;
    /// (3) the frames of a comb drag down the tray and of a stylus zigzag across it (amplitude
    /// 400 px, legs 160 px wide), each over 1.5 s (median and p95, frame budget 6 ms; step 3.61
    /// measured marbling's busy frame at 5.9 to 6.6 ms p95).
    @Test func toolCost() throws {
        defer { MarblingSimulation.stretchSampling = true }
        do {
            let bench = try MarblingTests.Bench()
            var seed = Seeded(seed: 0x57E7)
            func float(_ a: Float, _ b: Float) -> Float { a + seed.next() * (b - a) }
            for k in 0..<60 {
                bench.marbling.addDrop(at: SIMD2(float(400, 3440), float(300, 1860)), radius: float(30, 120), colour: k % 4)
            }
            for _ in 0..<240 {
                bench.marbling.advance(by: 1.0 / 120)
                try bench.time { bench.marbling.encode(into: $0) }
            }
            func redraw(stretch: Bool) throws -> Double {
                MarblingSimulation.stretchSampling = stretch
                var best = Double.infinity
                for _ in 0..<3 {
                    bench.marbling.setMaterial(MarblingTests.definition.params)
                    var total = 0.0
                    for _ in 0..<4 {
                        total += try bench.time { bench.marbling.encode(into: $0) }
                    }
                    best = min(best, total)
                }
                return best
            }
            let plain = try redraw(stretch: false)
            let stretched = try redraw(stretch: true)
            print(String(format: "MK3 cost: whole still redraw over 60 live drops %.2f ms → %.2f ms with samples along the stretch, +%.2f ms (per quarter frame +%.3f ms)",
                         plain, stretched, stretched - plain, (stretched - plain) / 4))
        }
        do {
            let bench = try MarblingTests.Bench()
            var seed = Seeded(seed: 0xC057)
            func float(_ a: Float, _ b: Float) -> Float { a + seed.next() * (b - a) }
            for k in 0..<40 {
                bench.marbling.addDrop(at: SIMD2(float(400, 3440), float(300, 1860)), radius: float(30, 120), colour: k % 4)
            }
            for k in 0..<24 {
                let y = 200 + Float(k) * 75 + 0.3
                bench.marbling.addPath(k % 2 == 0 ? [SIMD2(-700, y), SIMD2(4540, y)] : [SIMD2(4540, y), SIMD2(-700, y)], comb: k % 3 == 0)
            }
            let marbling = bench.marbling
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Uint, width: marbling.base.width,
                                                                      height: marbling.base.height, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            let target = try #require(bench.gpu.device.makeTexture(descriptor: descriptor))
            let origin = marbling.baseOrigin, extent = marbling.baseExtent
            var best = Double.infinity
            for _ in 0..<5 {
                best = min(best, try bench.time { marbling.encodeComposite(into: $0, target: target, origin: origin, extent: extent) })
            }
            print(String(format: "MK3 cost: whole bake %.2f ms (MK2, with boundaries: 103.55 ms); per bake strip (1/%d) %.3f ms",
                         best, MarblingSimulation.bakeStrips, best / Double(MarblingSimulation.bakeStrips)))
        }
        let comb = try MarblingTests.Bench.best(passing: { $0.p95 <= 6 }) {
            try MarblingTests.rakeFrames(MarblingTests.Bench(), duration: 1.5) { s in SIMD2(1900.5, Float(-100 + 2360 * s)) }
        }
        let zigzag = try MarblingTests.Bench.best(passing: { $0.p95 <= 6 }) {
            try MarblingTests.rakeFrames(MarblingTests.Bench(), duration: 1.5, tool: .finger) { s in
                let x = Float(-100 + 4040 * s)
                let phase = (x / 160).truncatingRemainder(dividingBy: 2)
                return SIMD2(x, 1080 + 400 * (phase < 1 ? phase * 2 - 1 : 3 - phase * 2))
            }
        }
        print(String(format: "MK3 cost: comb drag %d frames, median %.2f ms, p95 %.2f, slowest %.2f; zigzag drag %d frames, median %.2f ms, p95 %.2f, slowest %.2f",
                     comb.frames, comb.median, comb.p95, comb.slowest, zigzag.frames, zigzag.median, zigzag.p95, zigzag.slowest))
    }
}
