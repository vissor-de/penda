import Foundation
import Metal
import Testing
@testable import PendaEngine

/// Step 3.27: flow, transport and pigment spread run only over the wet region and its margin. That
/// must be exact: the same bits as running them over the whole grid, on both papers, through a
/// wash, a wet dab, a finger push, brush strokes in and out of the wet area, and drying.
@Suite(.serialized, .gpuHeavy)
struct RegionTests {
    @Test(arguments: ["watercolour-paper", "rice-paper"]) func regionMatchesTheWholeGridBitForBit(material: String) throws {
        let gpu = try GPUHarness()
        let library = try EngineResources.makeLibrary(device: gpu.device)
        let definition = MaterialLibrary().material(id: material)
        let canvas = GridSize(width: 3840, height: 2160)
        let surfaces = try [false, true].map { whole in
            let surface = try SurfaceSimulation(device: gpu.device, library: library, canvas: canvas, material: definition.params)
            surface.setInkSlots(definition.inks)
            surface.wholeGridRegion = whole
            return surface
        }
        let cells = Float(surfaces[0].size.width) / Float(canvas.width)
        for surface in surfaces {
            var stroke = BrushStroke(type: .mop, settings: BrushSettings.defaults(for: .mop), seed: 7)
            var rigger = BrushStroke(type: .rigger, settings: BrushSettings.defaults(for: .rigger), seed: 9)
            try gpu.run { recorder in
                surface.beginFrame(slot: 0)
                surface.encodeClear(into: recorder)
                surface.encodeSplatsOnly(into: recorder, splats: [
                    Splat(kind: .wetDisc, position: SIMD2(0.4, 0.5), radius: 0.12, value: SIMD4(1e3, 0, 0.8, 0.7)),
                ])
            }
            for step in 0..<1500 {
                try gpu.run { recorder in
                    surface.beginFrame(slot: 0)
                    var stamps: [BrushStamp] = []
                    var splats: [Splat] = []
                    if (100..<160).contains(step) {
                        // A mop from inside the wash out over dry paper, 25 px a step.
                        let x = 1300 + Float(step - 100) * 25
                        surface.setBrushTips(stroke.tips)
                        stamps = stroke.stamps(from: SIMD2(x, 1000), to: SIMD2(x + 25, 1000), seconds: 1 / 120, pressure: { _ in 1 },
                                               inkSlot: 1, pigmentLoad: definition.params.paper!.pigmentLoad, cellsPerPixel: cells,
                                               first: step == 100, draw: definition.params.paper!.brushDraw).map(\.stamp)
                    } else if (400..<460).contains(step) {
                        // A rigger on dry paper far from the wash.
                        let y = 300 + Float(step - 400) * 10
                        surface.setBrushTips(rigger.tips)
                        stamps = rigger.stamps(from: SIMD2(3300, y), to: SIMD2(3300, y + 10), seconds: 1 / 120, pressure: { _ in 1 },
                                               inkSlot: 0, pigmentLoad: definition.params.paper!.pigmentLoad, cellsPerPixel: cells,
                                               first: step == 400, draw: definition.params.paper!.brushDraw).map(\.stamp)
                    }
                    if step == 300 {
                        splats.append(Splat(kind: .wetDisc, position: SIMD2(0.75, 0.3), radius: 0.03, value: SIMD4(1e3, 2, 0.8, 0.6)))
                    }
                    if (200..<230).contains(step) {
                        splats.append(Splat(kind: .force, position: SIMD2(0.4, 0.5), radius: 0.03, value: SIMD4(20, 5, 0, 0)))
                    }
                    surface.encodeStep(into: recorder, splats: splats, stamps: stamps)
                }
                if step == 159 { _ = stroke.finish() }
                if step == 459 { _ = rigger.finish() }
            }
        }
        func bits(_ surface: SurfaceSimulation) throws -> [[UInt32]] {
            try [surface.water.read, surface.damp.read, surface.velocity.read, surface.pigment.read, surface.deposit.read,
                 surface.fixedPigment.read, surface.water.write, surface.damp.write, surface.velocity.write,
                 surface.pigment.write, surface.deposit.write, surface.fixedPigment.write]
                .map { try gpu.read($0).map(\.bitPattern) }
        }
        let whole = try bits(surfaces[0]), region = try bits(surfaces[1])
        let differing = zip(whole, region).map { pair in zip(pair.0, pair.1).filter { $0 != $1 }.count }
        let settled = whole[4].indices.filter { whole[4][$0] != 0 }.count
        print("region vs whole grid on \(material): values differing per field \(differing); \(settled) settled values")
        #expect(settled > 0)
        #expect(differing.allSatisfy { $0 == 0 })
    }
}
