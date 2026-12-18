import Foundation
import Metal
import simd
import Testing
@testable import PendaEngine
import PendaScenes

/// Step 3.54, the three v1 presets: each a variation of a finished material (its own file naming
/// the parent, a few values of its own), not a new engine. Linen varies Canvas, Milk in tea varies
/// Water (ink in water), Suminagashi varies Marbling; the parents are unchanged.
@Suite("Presets", .mainRun)
struct PresetTests {
    static let library = MaterialLibrary()

    @Test func presetsLoadMatchTheirSwiftCopiesAndKeepTheirParents() throws {
        let presets: [(MaterialDefinition, String)] = [(.linen, "canvas"), (.milkInTea, "water"), (.suminagashi, "marbling")]
        for (copy, parentID) in presets {
            let loaded = Self.library.material(id: copy.id)
            #expect(loaded == copy, "\(copy.id) differs from its Swift copy")
            #expect(loaded.parent == parentID)
            let parent = Self.library.material(id: parentID)
            #expect(parent.parent == nil)
            #expect(parent.kind == loaded.kind && parent.view == loaded.view)
            #expect(loaded.validationErrors().isEmpty)
        }
        // The parents are exactly as they were.
        #expect(Self.library.material(id: "canvas") == MaterialDefinition.canvas)
        #expect(Self.library.material(id: "water") == MaterialDefinition.water)
        #expect(Self.library.material(id: "marbling") == MaterialDefinition.marbling)
        #expect(MaterialDefinition.canvas.params.paint?.threadThickness == PaintParams.defaultThreadThickness)
        #expect(MaterialDefinition.marbling.params.marbling?.spread == 1)
        #expect(MaterialDefinition.marbling.params.marbling?.drift == 0)
        #expect(MaterialDefinition.marbling.params.marbling?.jitter == 0)
        #expect(MaterialDefinition.canvas.params.paint?.catchPixels == PaintParams.defaultCatchPixels)
        #expect(MaterialDefinition.canvas.params.paint?.catchSoftness == PaintParams.defaultCatchSoftness)
        // Linen paints as Canvas does: only its weave, ground and thin paint's catch (step 3.55)
        // differ.
        var linenPaint = try #require(MaterialDefinition.linen.params.paint)
        let canvasPaint = try #require(MaterialDefinition.canvas.params.paint)
        linenPaint.canvasColourHex = canvasPaint.canvasColourHex
        linenPaint.weaveSize = canvasPaint.weaveSize
        linenPaint.threadThickness = canvasPaint.threadThickness
        linenPaint.slubRise = canvasPaint.slubRise
        linenPaint.slubFrom = canvasPaint.slubFrom
        linenPaint.catchPixels = canvasPaint.catchPixels
        linenPaint.thinBreakup = canvasPaint.thinBreakup
        #expect(linenPaint == canvasPaint)
        #expect(MaterialDefinition.linen.inks == MaterialDefinition.canvas.inks)
    }

    /// Linen: a finer weave (threads 5 px apart since step 3.55, canvas 6), more irregular threads (a
    /// wider spread of crest heights and more slubs than canvas) and a warmer ground.
    @Test func linenHasAFinerMoreIrregularWeave() throws {
        let canvas = try PresetMeasures.weave(OffscreenSession(definition: Self.library.material(id: "canvas")))
        let linen = try PresetMeasures.weave(OffscreenSession(definition: Self.library.material(id: "linen")))
        print(String(format: "Linen weave: thread peak %.2f px (%.2f of the strongest, %.2f px; canvas %.2f px), crest variation %.3f (canvas %.3f), slubs %.1f%% (canvas %.1f%%), ground b* %.1f (canvas %.1f)",
                     linen.threadPeriod, linen.threadPower, linen.period, canvas.threadPeriod, linen.crestVariation,
                     canvas.crestVariation, linen.slubShare * 100, canvas.slubShare * 100, linen.ground.z, canvas.ground.z))
        #expect(linen.threadPeriod >= 4.6 && linen.threadPeriod <= 5.4)
        #expect(linen.threadPower >= 0.5)
        #expect(abs(canvas.threadPeriod - 6) <= 0.4)
        #expect(linen.crestVariation > canvas.crestVariation * 1.1)
        #expect(linen.slubShare > canvas.slubShare)
        #expect(linen.ground.z > canvas.ground.z + 2)
        #expect(linen.ground.x > 88)
    }

    /// Milk in tea: three drops of milk sink slowly (slightly denser than the tea) and billow out
    /// into wider clouds; milk is the only ink.
    @Test func milkSinksAndBillowsIntoTea() throws {
        let frames = try PresetMeasures.milk(OffscreenSession(definition: Self.library.material(id: "milk-in-tea")))
        for m in frames {
            print(String(format: "Milk in tea at %.0f s: centre y %.0f, area %.0f px², total %.0f, other ink %.3f",
                         m.time, m.centre.y, m.area, m.total, m.otherInk))
        }
        try #require(frames.count == 3)
        #expect(frames[1].centre.y > frames[0].centre.y + 40)
        #expect(frames[2].centre.y > frames[1].centre.y + 40)
        // Slower than Water's inks, which fall 500 px in 8 s.
        #expect(frames[2].centre.y - frames[0].centre.y < 400)
        #expect(frames[2].area > frames[0].area * 1.4)
        #expect(abs(frames[2].total / frames[0].total - 1) < 0.05)
        #expect(frames.allSatisfy { $0.otherInk == 0 })
    }

    /// Every slot of Milk in tea is milk: a drop with ink 1 lays into the scattering slot 4.
    @Test func everyMilkSlotDropsMilk() throws {
        let milk = Self.library.material(id: "milk-in-tea")
        #expect((0..<4).map(milk.dropSlot) == [3, 3, 3, 3])
        #expect((0..<4).map(Self.library.material(id: "water").dropSlot) == [0, 1, 2, 3])
        let session = try OffscreenSession(definition: milk)
        session.inkSlot = 0
        for event in Scenes.press(id: 1, ink: 1, at: SIMD2(1920, 600), from: 0, hold: 0.2) {
            session.push(event.contactEvent)
        }
        try session.run(until: 0.5)
        let milkTotal = try session.inkField(slot: 3).density.reduce(0.0) { $0 + Double($1) }
        let first = try session.inkField(slot: 0).density.reduce(0.0) { $0 + Double($1) }
        #expect(milkTotal > 0)
        #expect(first == 0)
    }

    /// Step 3.55, the presets' look. Target A, linen: the dry brush's weave peak at linen's own
    /// thread wavelengths at most 4.42× bare linen beside it (Canvas's accepted value), at least 60%
    /// of its painted cells partly covered, and bare linen's thread period 4.6 to 5.4 px.
    /// Target B, suminagashi at 60 s: every ring bent from a circle by at least 3% (its outline
    /// radius's SD over its mean), the spacing between neighbouring rings varying by at least 20%,
    /// and the rings never crossing (sumi's and indigo's areas kept within 2%, boundaries at most
    /// 2 px wide). Also: the swirls' top speed about 3 px/s, the pattern about a third of the tray.
    @Test func presetsLookRight() throws {
        let linen = Self.library.material(id: "linen")
        let weave = try PresetMeasures.weave(OffscreenSession(definition: linen))
        let drag = try PresetMeasures.linenDrag(OffscreenSession(definition: linen))
        let ratio = drag.weavePeak / max(drag.bareWeavePeak, 1e-9)
        print(String(format: "Target A, linen: dry brush weave peak %.2fx bare linen (limit 4.42), partial coverage %.1f%% (60%%), bare thread period %.2f px (4.6 to 5.4)",
                     ratio, drag.partial * 100, weave.threadPeriod))
        #expect(ratio <= 4.42)
        #expect(drag.partial >= 0.6)
        #expect(weave.threadPeriod >= 4.6 && weave.threadPeriod <= 5.4)

        let frames = try PresetMeasures.rings(OffscreenSession(definition: Self.library.material(id: "suminagashi")))
        for r in frames {
            print(String(format: "Suminagashi at %.0f s: %d of %d rings all round (%d regions); bend least %.2f%%, median %.2f%%; spacing variation %.1f%% (pairs' median %.1f%%); sumi area %.4f, indigo %.4f; boundaries %.2f, %.2f px; pattern %.1f%% of the tray; top speed %.2f px/s",
                         r.time, r.rings, r.expected, r.regions, r.leastBend * 100, r.medianBend * 100, r.spacingVariation * 100,
                         r.pairSpacingVariation * 100, r.sumiArea, r.indigoArea, r.sumiBoundary, r.indigoBoundary, r.pattern * 100,
                         r.topSpeed))
        }
        try #require(frames.count == 3)
        let last = frames[2]
        #expect(last.rings >= 10)
        #expect(last.leastBend >= 0.03)
        #expect(last.spacingVariation >= 0.2)
        for r in frames {
            #expect(abs(r.sumiArea - 1) <= 0.02)
            #expect(abs(r.indigoArea - 1) <= 0.02)
            #expect(r.sumiBoundary <= 2 && r.indigoBoundary <= 2)
            #expect(r.topSpeed >= 2.5 && r.topSpeed <= 3.5)
        }
        #expect(last.pattern >= 0.25 && last.pattern <= 0.42)
        // Before the second point's drops, the rings already bend unevenly (jitter and swirls).
        // Step R1: at 10 s, 18 rings, one more than the 17 expected. MK1 made drops displace the
        // surface correctly, so a ring the old drops merged now stays apart.
        #expect(frames[0].rings == 18)
        #expect(frames[0].medianBend >= 0.02)
    }

    /// Suminagashi: the rake does nothing, the stylus works (the water drifts in all three).
    @Test func suminagashiRakeDoesNothingTheStylusWorks() throws {
        let definition = Self.library.material(id: "suminagashi")
        let tools = try PresetMeasures.tools(alone: OffscreenSession(definition: definition), rake: OffscreenSession(definition: definition),
                                             stylus: OffscreenSession(definition: definition))
        print("Suminagashi tools: rake changed \(tools.rakePixels) px (\(tools.rakeOperations) operations), stylus \(tools.stylusPixels) px")
        #expect(tools.rakePixels == 0)
        #expect(tools.rakeOperations == 0)
        #expect(tools.stylusPixels > 5000)
    }

    /// Step 3.55: each suminagashi drop lands 3 to 8 px off where it was placed, the same for the
    /// same drop after a clear; marbling's drops land exactly. The swirls keep areas: the drift
    /// undone after it is done returns every point.
    @Test func suminagashiDropsLandOffTheirPointAndTheDriftInverts() throws {
        for (id, low, high) in [("suminagashi", Float(3), Float(8)), ("marbling", Float(0), Float(0))] {
            let definition = Self.library.material(id: id)
            let gpu = try GPUHarness(material: definition.params)
            let library = try EngineResources.makeLibrary(device: gpu.device)
            let marbling = try MarblingSimulation(device: gpu.device, library: library, canvas: GridSize(width: 3840, height: 2160),
                                                  dyeSize: gpu.simulation.grids.dyeSize, material: definition.params)
            func landings() throws -> [SIMD2<Float>] {
                try gpu.run { marbling.encodeClear(into: $0) }
                for _ in 0..<40 { marbling.addDrop(at: SIMD2(1000, 1000), radius: 50, colour: 0) }
                return marbling.operations.compactMap { operation in
                    if case let .drop(centre, _, _) = operation.shape { return centre }
                    return nil
                }
            }
            let first = try landings(), again = try landings()
            #expect(first == again)
            let offsets = first.map { simd_distance($0, SIMD2(1000, 1000)) }
            #expect(offsets.allSatisfy { $0 >= low - 0.01 && $0 <= high + 0.01 }, "\(id): \(offsets)")
            if id == "suminagashi" {
                #expect(Set(first.map { [$0.x, $0.y] }).count == first.count)
                for point in [SIMD2<Float>(1540, 1080), SIMD2(2300, 1500), SIMD2(600, 400)] {
                    let back = marbling.undrifted(marbling.drifted(point, at: 60), at: 60)
                    #expect(simd_distance(back, point) < 0.05)
                }
            }
        }
    }

}
