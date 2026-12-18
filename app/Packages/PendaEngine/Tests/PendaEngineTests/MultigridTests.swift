import Foundation
import Testing
@testable import PendaEngine
import PendaScenes

/// The multigrid pressure solve (step 3.14) against the Jacobi iterations it replaced.
@Suite("Multigrid pressure", .serialized, .gpuHeavy)
struct MultigridTests {
    /// Max |divergence| after one projection of a strong finger stroke in Honey: 1500 canvas px/s,
    /// straight across the middle, drag splats as the finger leaves them in one step.
    static func strokeDivergence(_ solver: FluidSimulation.PressureSolver, cycles: Int = MaterialParams.honey.pressureCycles) throws -> Float {
        var honey = MaterialLibrary().material(id: "honey").params
        honey.pressureCycles = cycles
        let gpu = try GPUHarness(material: honey)
        let simulation = gpu.simulation
        simulation.pressureSolver = solver
        let simPerCanvas = Float(simulation.grids.simSize.shortSide) / Float(OffscreenSession.canvas.shortSide)
        let speed: Float = 1500 * simPerCanvas
        // The finger moves 1500 px/s × 1/120 s = 12.5 px in a step; splats every 2.5 px over 50 px.
        let splats = (0..<20).map { k in
            let x = (1900 + 2.5 * Float(k)) / Float(OffscreenSession.canvas.width)
            return Splat(kind: .drag, position: SIMD2(x, 0.5), radius: honey.stirRadius, value: SIMD4(speed, 0, honey.stirDrag, 0))
        }
        let params = simulation.stepParams()
        try gpu.run { recorder in
            simulation.encodeSplatsOnly(into: recorder, splats: splats)
            recorder.compute(.viscosity) { simulation.encodeViscosity(encoder: $0) }
            recorder.compute(.divergence) { simulation.encodeDivergence(encoder: $0) }
            recorder.compute(.pressure) {
                switch solver {
                case .multigrid: simulation.encodeMultigrid(cycles: honey.pressureCycles, keep: 1, encoder: $0)
                case let .jacobi(iterations): simulation.encodePressure(params: params, iterations: iterations, keep: 1, encoder: $0)
                }
            }
            recorder.compute(.gradient) { simulation.encodeSubtractGradient(encoder: $0) }
            recorder.compute(.divergence) { simulation.encodeDivergence(encoder: $0) }
        }
        return try gpu.read(simulation.grids.divergence).map(abs).max() ?? 0
    }

    @Test func strongStrokeLeavesLittleDivergence() throws {
        let multigrid = try Self.strokeDivergence(.multigrid)
        let jacobi = try Self.strokeDivergence(.jacobi(iterations: 100))
        print(String(format: "Strong Honey stroke, one projection: max |divergence| %.4f with %d V-cycle(s), %.4f with Jacobi 100 (%.1f× smaller)",
                     multigrid, MaterialParams.honey.pressureCycles, jacobi, jacobi / max(multigrid, 1e-9)))
        #expect(multigrid * 10 <= jacobi)
    }

    /// Each ink's total (density × dye texels) at `times` in `scene`.
    static func inkTotals(_ scene: Scene, definition: MaterialDefinition, solver: FluidSimulation.PressureSolver = .multigrid,
                          balance: Bool = true, times: [Double]) throws -> [Double: [Double]] {
        let session = try OffscreenSession(definition: definition)
        session.pressureSolver = solver
        session.inkBalanceEnabled = balance
        var totals: [Double: [Double]] = [:]
        try SceneMeasures.play(scene, on: session, times: times) { time, session in
            totals[time] = try (0..<4).map { try session.inkCentre(slot: $0)?.total ?? 0 }
        }
        return totals
    }

    /// Relative change of each of the first three inks and of all four together, from `start` to `end`.
    static func change(_ totals: [Double: [Double]], from start: Double, to end: Double) throws -> (inks: [Double], total: Double) {
        let a = try #require(totals[start]), b = try #require(totals[end])
        return ((0..<3).map { b[$0] / a[$0] - 1 }, b.reduce(0, +) / a.reduce(0, +) - 1)
    }

    /// What Honey's ink fade leaves of the ink over `seconds`.
    static func fadeKept(_ material: MaterialParams, seconds: Double) -> Double {
        pow(1 / (1 + Double(material.inkFade) * FluidSimulation.timeStep), seconds / FluidSimulation.timeStep)
    }

    /// The fold from just after the drops land (1 s, before the first pass at 1.5 s) to 14 s, with
    /// Honey as it is: the ink is what its fade leaves, within 2% in all and 3% for each ink.
    @Test func honeyFoldKeepsItsInk() throws {
        let honey = MaterialLibrary().material(id: "honey")
        let kept = try Self.change(Self.inkTotals(Scenes.fold, definition: honey, times: [1, 14]), from: 1, to: 14)
        let unbalanced = try Self.change(Self.inkTotals(Scenes.fold, definition: honey, balance: false, times: [1, 14]), from: 1, to: 14)
        let fade = Self.fadeKept(honey.params, seconds: 13)
        let total = (1 + kept.total) / fade - 1
        let inks = kept.inks.map { (1 + $0) / fade - 1 }
        print(String(format: "Honey fold, 1 s to 14 s: total ink %+.2f%%, the fade alone %+.2f%%; beyond the fade: total %+.2f%% (within 2%%), inks 1 to 3 %+.2f%%, %+.2f%%, %+.2f%% (each within 3%%); without the ink balance %+.2f%%",
                     kept.total * 100, (fade - 1) * 100, total * 100, inks[0] * 100, inks[1] * 100, inks[2] * 100, unbalanced.total * 100))
        #expect(abs(total) <= 0.02)
        for value in inks {
            #expect(abs(value) <= 0.03)
        }
    }

    /// Water's stir from before the S-curve (2 s) to 10 s, after the S-curve and the flick: the total
    /// ink within 1%.
    @Test func waterStirKeepsItsInk() throws {
        let water = MaterialLibrary().material(id: "water")
        let times = [Scenes.stirStart, 10]
        let kept = try Self.change(Self.inkTotals(Scenes.stir, definition: water, times: times), from: 2, to: 10)
        let unbalanced = try Self.change(Self.inkTotals(Scenes.stir, definition: water, balance: false, times: times), from: 2, to: 10)
        print(String(format: "Water stir, 2 s to 10 s: total ink %+.2f%% (within 1%%), inks 1 to 3 %+.2f%%, %+.2f%%, %+.2f%%; without the ink balance %+.2f%%",
                     kept.total * 100, kept.inks[0] * 100, kept.inks[1] * 100, kept.inks[2] * 100, unbalanced.total * 100))
        #expect(abs(kept.total) <= 0.01)
    }

    /// Water's stir: the divergence the projection leaves in the flow during the S-curve and the flick
    /// is at least 10× below Jacobi 25's.
    @Test func waterStirFlowIsDivergenceFree() throws {
        let water = MaterialLibrary().material(id: "water")
        let times = [2.5, 3, 5.1]
        func run(_ solver: FluidSimulation.PressureSolver) throws -> [Double: Double] {
            let session = try OffscreenSession(definition: water)
            session.pressureSolver = solver
            var residual: [Double: Double] = [:]
            try SceneMeasures.play(Scenes.stir, on: session, times: times) { time, session in
                residual[time] = try session.projectionResidual().after
            }
            return residual
        }
        let multigrid = try run(.multigrid)
        let jacobi = try run(.jacobi(iterations: 25))
        for time in times {
            let a = try #require(multigrid[time]), b = try #require(jacobi[time])
            print(String(format: "Water stir at %.1f s: mean |divergence| of the flow %.4f with %d V-cycles, %.4f with Jacobi 25 (%.1f× smaller)",
                         time, a, water.params.pressureCycles, b, b / a))
            #expect(a * 10 <= b)
        }
    }
}

extension MultigridTests {
    /// GPU time per step, best of 3 batches of `count`, in ms.
    static func timed(_ gpu: GPUHarness, _ count: Int = 120, _ body: (FrameRecorder) -> Void) throws -> Double {
        var best = Double.infinity
        for _ in 0..<3 {
            let recorder = try #require(FrameRecorder(queue: gpu.queue, timer: nil, slot: 0))
            for _ in 0..<count { body(recorder) }
            recorder.commit {}
            recorder.commandBuffer.waitUntilCompleted()
            best = min(best, (recorder.commandBuffer.gpuEndTime - recorder.commandBuffer.gpuStartTime) * 1000 / Double(count))
        }
        return best
    }

    /// The final pass at 3024×1964 with `material`'s light, in ms.
    static func finalPass(_ material: MaterialParams) throws -> Double {
        let harness = try RenderHarness(material: material)
        let dye = harness.dyeSize
        try harness.setInk { p in
            let u = p.x / Float(dye.height), v = p.y / Float(dye.height)
            return SIMD4(max(0, 1.4 * sin(u * 7 + 2 * sin(v * 5))), 0, max(0, 0.8 * cos(v * 9)), 0.3)
        }
        var values = harness.uniformValues(light: material.light)
        withUnsafeBytes(of: &values) { harness.uniforms.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        let target = try harness.makeTarget(width: 3024, height: 1964)
        return try timed(harness.gpu, 100) { recorder in
            harness.presenter.encode(into: recorder, ink: harness.gpu.simulation.grids.ink.read,
                                     surface: harness.gpu.simulation.grids.surface.read, uniforms: harness.uniforms,
                                     offset: 0, light: material.light, pass: RenderHarness.pass(target))
        }
    }

}
