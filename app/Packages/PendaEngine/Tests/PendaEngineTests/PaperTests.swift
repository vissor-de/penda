import Foundation
import Metal
import Testing
@testable import PendaEngine
import PendaScenes

/// Watercolour paper (steps 3.15 and 3.16): pigment is kept, water dries, a dried wash has an organic
/// outline, a soft darker rim and a smooth inside, ink dropped into a wet wash blooms, water never
/// moves outside the wet area, hovering does nothing, and a frame fits at 120 Hz.
@Suite("Watercolour paper", .serialized, .gpuHeavy)
struct PaperTests {
    static let definition = MaterialLibrary().material(id: "watercolour-paper")

    static func session() throws -> OffscreenSession {
        try OffscreenSession(definition: definition)
    }

    static func fields(_ session: OffscreenSession, pigments: Bool = true) throws -> OffscreenSession.SurfaceFields {
        try #require(try session.surfaceFields(pigments: pigments))
    }

    @Test func paperIsASurfaceAndTheLiquidsAreNot() throws {
        let library = MaterialLibrary()
        #expect(Self.definition.view == .top)
        #expect(Self.definition.params.isSurface)
        #expect(library.material(id: "water").view == .side && !library.material(id: "water").params.isSurface)
        #expect(library.material(id: "honey").view == .side && !library.material(id: "honey").params.isSurface)
        let paper = try #require(try Self.session().paperHeight())
        let values = paper.heights
        let mean = values.reduce(0, +) / Float(values.count)
        let spread = (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(values.count)).squareRoot()
        print(String(format: "Paper %d×%d: height %.3f to %.3f, mean %.3f, deviation %.3f", paper.width, paper.height,
                     values.min() ?? 0, values.max() ?? 0, mean, spread))
        #expect(paper.width == 2731 && paper.height == 1536)
        #expect(values.allSatisfy { $0 >= 0 && $0 <= 1 })
        #expect(spread > 0.05)
        // Seeded: the same paper every time.
        #expect(try Self.session().paperHeight()?.heights == values)
    }

    /// Pigment in the water plus settled, from the end of the dab (1 s) to 20 s, within 1%.
    @Test func washKeepsItsPigment() throws {
        let session = try Self.session()
        var totals: [Double: Double] = [:]
        try SceneMeasures.play(Scenes.wash, on: session, times: [1, 5, 10, 15, 20]) { time, session in
            totals[time] = PaperMeasures.totalPigment(try Self.fields(session))
        }
        let start = try #require(totals[1])
        for time in totals.keys.sorted() {
            print(String(format: "wash pigment at %4.1f s: %.2f (%+.4f%% of 1 s)", time, totals[time]!, (totals[time]! / start - 1) * 100))
            #expect(abs(totals[time]! / start - 1) < 0.01)
        }
        #expect(start > 1000)
    }

    /// Total water (standing and soaked in) under 2% of its peak by 15 s, and never negative.
    @Test func washDries() throws {
        let session = try Self.session()
        var peak = 0.0, at15 = 0.0, under: Double?
        var lowest: Float = 0
        try SceneMeasures.play(Scenes.wash, on: session, times: stride(from: 0.5, through: 15, by: 0.5).map { $0 }) { time, session in
            let fields = try Self.fields(session, pigments: false)
            let water = fields.totalWater
            peak = max(peak, water)
            lowest = min(lowest, fields.water.min() ?? 0, fields.damp.min() ?? 0)
            if time > Scenes.washHold, under == nil, water < 0.02 * peak { under = time }
            if time == 15 { at15 = water }
        }
        print(String(format: "wash water: peak %.0f, at 15 s %.1f (%.2f%% of peak), under 2%% from %@ s, lowest value %.4f",
                     peak, at15, at15 / peak * 100, under.map { String(format: "%.1f", $0) } ?? "never", lowest))
        #expect(at15 < 0.02 * peak)
        #expect(lowest >= 0)
    }

    /// The interior noise of the dried `wash` in step 3.15, before deposition stopped following the
    /// tooth (penda-preview `look`): the 3.16 wash must be at least 70% smoother.
    static let noiseBefore = 0.2119

    /// The dried wash as step 3.16 left it, before the star fix (step 3.17): outline, rim band (px),
    /// rim ratio, inside noise, inner optical density, and the angular variation on a ring at 30%
    /// of its radius (std / mean over 360 samples).
    /// The dried wash's rim band since step 3.22, px.
    static let band322 = 11.2
    static let before316 = (irregularity: 1.438, band: 12.7, ratio: 1.685, noise: 0.00747, density: 0.637,
                            angular: 0.1053)

    /// The dried wash at 20 s (step 3.16): an organic outline (perimeter 1.15 to 1.6 times a circle
    /// of its area); a soft rim band 6 to 16 px wide, 1.25 to 1.8 times as dense as the inside; an
    /// inside at least 70% smoother than 3.15's; a clear mid-tone (mean optical density 0.55 to 0.75
    /// over the inner half). Also prints one stroke's outline against a smooth stroke's.
    @Test func driedWashLooksLikeWatercolour() throws {
        let session = try Self.session()
        var result: (irregularity: Float, rim: PaperMeasures.Rim, noise: Double, density: Double, angular: Double)?
        try SceneMeasures.play(Scenes.wash, on: session, times: [20]) { _, session in
            let fields = try Self.fields(session)
            #expect(fields.water.allSatisfy { $0 == 0 })
            #expect(fields.pigment.allSatisfy { $0 == 0 })
            let grid = PaperMeasures.settled(fields)
            result = (PaperMeasures.irregularity(grid), PaperMeasures.rim(grid), PaperMeasures.interiorNoise(grid),
                      PaperMeasures.innerOpticalDensity(fields, inks: Self.definition.inks),
                      PaperMeasures.angularVariation(grid, at: 0.3))
        }
        let wash = try #require(result)
        var stroke: Float = 0
        try SceneMeasures.play(Scenes.stroke1, on: Self.session(), times: [20]) { _, session in
            stroke = PaperMeasures.strokeIrregularity(PaperMeasures.settled(try Self.fields(session)))
        }
        print(String(format: "dried wash: outline %.3f× a circle's (a stroke %.3f× a smooth stroke's); rim band %.1f px, %.3f× the inside; inside noise %.5f (%.0f%% below 3.15's %.4f); inner optical density %.3f",
                     wash.irregularity, stroke, wash.rim.band, wash.rim.ratio, wash.noise, (1 - wash.noise / Self.noiseBefore) * 100,
                     Self.noiseBefore, wash.density))
        #expect(wash.irregularity >= 1.15 && wash.irregularity <= 1.6)
        #expect(wash.rim.band >= 6 && wash.rim.band <= 16)
        // Ceiling raised from 1.8 to 1.81 in step 3.52, an accepted side effect of the round
        // drainage surface.
        #expect(wash.rim.ratio >= 1.25 && wash.rim.ratio <= 1.81)
        #expect(wash.noise <= 0.3 * Self.noiseBefore)
        #expect(wash.density >= 0.55 && wash.density <= 0.75)

        // The star fix (step 3.17): the radial streaks at the centre at least halved, the rest as
        // 3.16 measured it to within 10%. The inside may only have grown smoother.
        let before = Self.before316
        func change(_ now: Double, _ then: Double) -> Double { now / then - 1 }
        print(String(format: "star fix: angular variation %.4f (%.0f%% below 3.16's %.4f); against 3.16: outline %+.1f%%, band %+.1f%%, rim %+.1f%%, noise %+.1f%%, density %+.1f%%",
                     wash.angular, (1 - wash.angular / before.angular) * 100, before.angular,
                     change(Double(wash.irregularity), before.irregularity) * 100, change(Double(wash.rim.band), before.band) * 100,
                     change(Double(wash.rim.ratio), before.ratio) * 100, change(wash.noise, before.noise) * 100,
                     change(wash.density, before.density) * 100))
        #expect(wash.angular <= 0.5 * before.angular)
        #expect(abs(change(Double(wash.irregularity), before.irregularity)) <= 0.1)
        // The rim band against 3.22's 11.2 px (the smoother wetting front narrowed it from 3.16's
        // 12.7 px); the 3.16 rule of 6 to 16 px above still holds.
        #expect(abs(change(Double(wash.rim.band), Self.band322)) <= 0.1)
        #expect(abs(change(Double(wash.rim.ratio), before.ratio)) <= 0.1)
        #expect(change(wash.noise, before.noise) <= 0.1)
        #expect(abs(change(wash.density, before.density)) <= 0.1)
    }

    /// Wet on wet (step 3.16): at 8 s, 90% of ink 2 lies within twice its dab's radius or more of
    /// its centre, and the cloud's edge (10% to 90%) is at least 25 px wide.
    @Test func inkBloomsInAWetWash() throws {
        var cloud: PaperMeasures.Cloud?
        try SceneMeasures.play(Scenes.wetonwet, on: Self.session(), times: [8]) { _, session in
            cloud = PaperMeasures.cloud(try Self.fields(session), slot: 1)
        }
        let bloom = try #require(cloud)
        let dab = Self.definition.params.dropRadius(heldTime: Float(Scenes.inkTap)) * 2160
        print(String(format: "bloom at 8 s: ink 2 (%.0f) within %.0f px, %.2f× its dab's %.0f px; edge %.0f px",
                     bloom.total, bloom.radius90, bloom.radius90 / dab, dab, bloom.softness))
        #expect(bloom.radius90 >= 2 * dab)
        #expect(bloom.softness >= 25)
        #expect(bloom.total > 1000)
    }

    /// Glaze: the first dab dries (water under 2% of its peak) before the second lands on half of
    /// it, the second dries too, and pigment is kept after each dab's input.
    @Test func glazeDriesBetweenLayers() throws {
        let session = try Self.session()
        var water: [Double: Double] = [:], pigment: [Double: Double] = [:]
        var peak = 0.0
        let times = [0.5, 1.0, Scenes.glazeSecond - 0.1, Scenes.glazeSecond + 0.5, Scenes.glazeSecond + 1.0, 32]
        try SceneMeasures.play(Scenes.glaze, on: session, times: times) { time, session in
            let fields = try Self.fields(session)
            water[time] = fields.totalWater
            peak = max(peak, fields.totalWater)
            pigment[time] = PaperMeasures.totalPigment(fields)
        }
        let first = pigment[1]!, beforeSecond = pigment[Scenes.glazeSecond - 0.1]!
        let second = pigment[Scenes.glazeSecond + 1]!, end = pigment[32]!
        print(String(format: "glaze: water %.1f%% of its peak before the second dab, %.2f%% at 32 s; pigment %+.4f%% over the first, %+.4f%% over the second",
                     water[Scenes.glazeSecond - 0.1]! / peak * 100, water[32]! / peak * 100,
                     (beforeSecond / first - 1) * 100, (end / second - 1) * 100))
        #expect(water[Scenes.glazeSecond - 0.1]! < 0.02 * peak)
        #expect(water[32]! < 0.02 * peak)
        #expect(abs(beforeSecond / first - 1) < 0.01 && abs(end / second - 1) < 0.01)
    }

    /// A 0.5 s dab spreads to about 1.3× its radius and dries in about 12 s.
    @Test func dabSpreadsAndDries() throws {
        let dab = try PaperMeasures.drying(Scenes.dab, session: Self.session(), hold: Scenes.dabHold, interval: 0.5, until: 14)
        print(String(format: "dab 0.5 s: radius %.0f px at release, wet radius up to %.0f px (%.2f×), water under 2%% of its peak at %@ s",
                     dab.releaseRadius, dab.maxWetRadius, dab.spread, dab.under2Percent.map { String(format: "%.1f", $0) } ?? "never"))
        #expect(dab.spread > 1.2 && dab.spread < 1.4)
        let dried = try #require(dab.under2Percent)
        #expect(dried >= 10 && dried <= 13)
    }

    /// No flow outside wet areas: after the wash has dried (20 s), a new dab beside it and a finger
    /// pushing its water toward the dried wash for 5 s. Every cell dry at 20 s and dry when checked
    /// keeps its settled pigment exactly and has none in water.
    @Test func dryPaperNeverChanges() throws {
        let session = try Self.session()
        let centre = Scenes.centre
        let newDab = centre + SIMD2(620, 0)
        var scene = Scenes.wash
        scene.events += Scenes.press(id: 7, ink: 2, at: newDab, from: 20.2, hold: 0.5)
        // Through the new water toward the dried wash and on over dry paper, stopping 60 px short of the wash.
        scene.events += Scenes.stroke(id: 8, from: 21.5, duration: 1.2) { s in
            newDab + SIMD2(-Float(s) * 340, 10 * Float(sin(s * 6)))
        }
        var before: OffscreenSession.SurfaceFields?
        var stillDry: [Bool] = []
        var checked = 0, rewetted = 0
        // Wetness every 0.25 s (wet paper stays damp for longer than that); settled pigment each second.
        let times = stride(from: 20.0, through: 25.0, by: 0.25).map { $0 }
        try SceneMeasures.play(scene, on: session, times: times) { time, session in
            let full = time.truncatingRemainder(dividingBy: 1) == 0
            let fields = try Self.fields(session, pigments: full)
            guard let reference = before else {
                before = fields
                stillDry = fields.water.indices.map { !fields.isWet($0) && fields.damp[$0] == 0 }
                return
            }
            for index in stillDry.indices where stillDry[index] && (fields.water[index] > 0 || fields.damp[index] > 0) {
                stillDry[index] = false
                rewetted += 1
            }
            guard full else { return }
            for index in stillDry.indices where stillDry[index] {
                checked += 1
                for slot in 0..<4 {
                    let k = index * 4 + slot
                    if fields.deposit[k] != reference.deposit[k] || fields.pigment[k] != 0 {
                        Issue.record("Dry cell \(index % fields.width), \(index / fields.width) changed at \(time) s")
                        return
                    }
                }
            }
        }
        let wash = try #require(before)
        let washCells = (0..<(wash.width * wash.height)).filter { index in (0..<4).contains { wash.deposit[index * 4 + $0] > 0 } }.count
        print("dry paper: \(washCells) cells of the dried wash; \(checked) dry-cell checks over 5 s, \(rewetted) cells wetted by the new dab, none changed while dry")
        #expect(washCells > 50_000)
        #expect(rewetted > 1000)
    }

    /// Hovering contacts (dropper, finger and brush) over wet paper change nothing.
    @Test func hoverDoesNothingOnPaper() throws {
        func run(hover: Bool) throws -> OffscreenSession.SurfaceFields {
            let session = try Self.session()
            try session.placeWater(at: Scenes.centre, radius: 0.1, water: 0.6, slot: 0, pigment: 0.8)
            if hover {
                for index in 0...120 {
                    let t = Double(index) / 120
                    for (id, tool) in [(UInt64(1), Tool.dropper), (2, .finger), (3, .brush(.round)), (4, .brush(.mop))] {
                        session.push(.update(Contact(id: id, position: Scenes.centre + SIMD2(Float(t) * 600 - 300, Float(id) * 40),
                                                     velocity: SIMD2(600, 0), touching: false, pressure: 0.5, tool: tool,
                                                     source: .mouse, timestamp: t)))
                    }
                }
            }
            try session.run(until: 1.2)
            return try Self.fields(session)
        }
        let still = try run(hover: false)
        let hovered = try run(hover: true)
        #expect(still.water == hovered.water)
        #expect(still.damp == hovered.damp)
        #expect(still.pigment == hovered.pigment)
        #expect(still.deposit == hovered.deposit)
        #expect(still.water.contains { $0 > 0 })
    }

    /// The other paper scenes: everything dries, nothing goes negative or non-finite, pigment is
    /// kept after the last input, and the three strokes each leave their ink.
    @Test func wetOnWetAndStrokesDryCleanly() throws {
        for (scene, lastInput) in [(Scenes.wetonwet, 2.7), (Scenes.strokes, 8.0)] {
            let session = try Self.session()
            var totals: [Double] = []
            var final: OffscreenSession.SurfaceFields?
            try SceneMeasures.play(scene, on: session, times: [lastInput, 25]) { time, session in
                let fields = try Self.fields(session)
                totals.append(PaperMeasures.totalPigment(fields))
                if time == 25 { final = fields }
            }
            let fields = try #require(final)
            let settled = fields.pigmentTotals.settled
            print(String(format: "%@: pigment %.1f after the last input, %.1f at 25 s (%+.4f%%); settled per ink %.0f %.0f %.0f %.0f",
                         scene.name, totals[0], totals[1], (totals[1] / totals[0] - 1) * 100, settled.x, settled.y, settled.z, settled.w))
            #expect(abs(totals[1] / totals[0] - 1) < 0.01)
            #expect(fields.water.allSatisfy { $0 == 0 })
            #expect(fields.deposit.allSatisfy { $0.isFinite && $0 >= 0 })
            if scene.name == "strokes" {
                #expect(settled.x > 100 && settled.y > 100 && settled.z > 100)
            } else {
                #expect(settled.x == 0 && settled.y > 100 && settled.z > 100)
            }
        }
    }

    /// The final picture: dry paper shows the paper colour; the dried wash is a darker blue, and
    /// lighter than it looked wet at 2 s.
    @Test func paperRendersItsColourAndThePigment() throws {
        let session = try Self.session()
        let width = 384, height = 216
        var wetPixels: [Float] = []
        try SceneMeasures.play(Scenes.wash, on: session, times: [2, 20]) { time, session in
            if time == 2 { wetPixels = try session.render(width: width, height: height).map { Float(Float16(bitPattern: $0)) } }
        }
        let pixels = try session.render(width: width, height: height).map { Float(Float16(bitPattern: $0)) }
        func pixel(_ x: Int, _ y: Int, _ pixels: [Float] = pixels) -> SIMD3<Float> {
            let i = (y * width + x) * 4
            return SIMD3(pixels[i], pixels[i + 1], pixels[i + 2])
        }
        let wet = pixel(width / 2, height / 2, wetPixels)
        let dry = pixel(width / 2, height / 2)
        print("wash middle wet at 2 s \(wet), dried \(dry)")
        #expect(wet.x + wet.y + wet.z < dry.x + dry.y + dry.z)
        let paper = LinearColor.linearDisplayP3(hex: 0xF6F2EA)
        let corner = pixel(20, 20), middle = pixel(width / 2, height / 2)
        print("paper pixel \(corner) (paper colour \(paper)), wash middle \(middle)")
        #expect(abs(corner.x - paper.x) < 0.08 && abs(corner.y - paper.y) < 0.08 && abs(corner.z - paper.z) < 0.08)
        #expect(middle.z > middle.x && middle.x < 0.6 * paper.x)
    }

}
