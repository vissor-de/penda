import Foundation
import Metal
import Testing
@testable import PendaEngine

// MARK: - Grid sizes

@Suite("Fluid grid sizes", .mainRun)
struct FluidGridSizeTests {
    @Test func landscapeCanvas() {
        let canvas = GridSize(width: 3840, height: 2160)
        #expect(FluidGrids.size(canvas: canvas, shortSide: 384) == GridSize(width: 683, height: 384))
        #expect(FluidGrids.size(canvas: canvas, shortSide: 1536) == GridSize(width: 2731, height: 1536))
    }

    @Test func portraitCanvas() {
        let canvas = GridSize(width: 2160, height: 3840)
        #expect(FluidGrids.size(canvas: canvas, shortSide: 384) == GridSize(width: 384, height: 683))
        #expect(FluidGrids.size(canvas: canvas, shortSide: 1536) == GridSize(width: 1536, height: 2731))
    }

    @Test func squareCanvas() {
        let canvas = GridSize(width: 2000, height: 2000)
        #expect(FluidGrids.size(canvas: canvas, shortSide: 384) == GridSize(width: 384, height: 384))
    }
}

// MARK: - GPU tests

private func meanAbsolute(_ values: [Float]) -> Double {
    values.reduce(0) { $0 + Double(abs($1)) } / Double(values.count)
}

@Suite("Fluid solver on the GPU", .serialized, .gpuHeavy)
struct FluidSolverTests {
    /// Mean |divergence| of a fixed random field before and after one projection with `solver`.
    static func projection(_ solver: FluidSimulation.PressureSolver, cycles: Int = MaterialParams.water.pressureCycles) throws -> (before: Double, after: Double) {
        var material = MaterialParams.water
        material.pressureCycles = cycles
        let gpu = try GPUHarness(material: material)
        let simulation = gpu.simulation
        simulation.pressureSolver = solver
        let size = simulation.grids.simSize

        // A fixed random velocity field, up to 20 sim texels per second in each direction.
        var random = SeededRandom(seed: 3)
        let field = (0..<(size.width * size.height * 2)).map { _ in random.nextFloat(in: -20...20) }
        try gpu.write(field, to: simulation.grids.velocity.read)

        try gpu.run { recorder in
            recorder.compute(.divergence) { simulation.encodeDivergence(encoder: $0) }
        }
        let before = meanAbsolute(try gpu.read(simulation.grids.divergence))

        let params = simulation.stepParams()
        try gpu.run { recorder in
            recorder.compute(.pressure) {
                switch solver {
                case .multigrid: simulation.encodeMultigrid(cycles: material.pressureCycles, keep: 1, encoder: $0)
                case let .jacobi(iterations): simulation.encodePressure(params: params, iterations: iterations, keep: 1, encoder: $0)
                }
            }
            recorder.compute(.gradient) { simulation.encodeSubtractGradient(encoder: $0) }
            recorder.compute(.divergence) { simulation.encodeDivergence(encoder: $0) }
        }
        return (before, meanAbsolute(try gpu.read(simulation.grids.divergence)))
    }

    @Test func projectionRemovesDivergence() throws {
        let multigrid = try Self.projection(.multigrid)
        let jacobi = try Self.projection(.jacobi(iterations: FluidSimulation.pressureIterations))
        let reduction = 1 - multigrid.after / multigrid.before
        print(String(format: "Projection: mean |divergence| before %.4f, after %.5f with %d V-cycle(s): reduction %.3f%% (Jacobi %d: after %.5f, reduction %.3f%%)",
                     multigrid.before, multigrid.after, MaterialParams.water.pressureCycles, reduction * 100,
                     FluidSimulation.pressureIterations, jacobi.after, (1 - jacobi.after / jacobi.before) * 100))
        #expect(reduction >= 0.999)
    }

    /// Still ink fades at its rate: a per-step fade is below half a half-float step, so rounding to
    /// the nearest half would undo it (step 3.14 rounds faded ink at random instead).
    @Test func stillInkFadesAtItsRate() throws {
        for fade: Float in [0.002, 0.02] {
            var still = MaterialParams.honey
            still.inkFade = fade
            still.gravityScale = 0
            still.velocityFade = 0
            still.vorticity = 0
            let gpu = try GPUHarness(material: still)
            let simulation = gpu.simulation
            let drop = Splat(kind: .ink, position: SIMD2(0.5, 0.5), radius: 0.05, value: SIMD4(1.5, 0, 0, 0))
            try gpu.run { simulation.encodeStep(into: $0, splats: [drop]) }
            let start = try totalInk(gpu)
            let steps = 1560
            try gpu.run { recorder in
                for _ in 0..<steps { simulation.encodeStep(into: recorder, splats: []) }
            }
            let kept = try totalInk(gpu) / start
            let expected = pow(1 / (1 + Double(fade) * FluidSimulation.timeStep), Double(steps))
            print(String(format: "Ink fade %.3f/s on still ink, 13 s: kept %.3f%%, expected %.3f%%", fade, kept * 100, expected * 100))
            #expect(abs(kept / expected - 1) < 0.002)
        }
    }

    @Test func inkIsConservedWithoutFadeOrMotion() throws {
        var still = MaterialParams.water
        still.inkFade = 0
        still.velocityFade = 0
        still.vorticity = 0
        let gpu = try GPUHarness(material: still)
        let simulation = gpu.simulation

        let drop = Splat(kind: .ink, position: SIMD2(0.5, 0.5), radius: 0.05, value: SIMD4(1.5, 0, 0, 0))
        try gpu.run { simulation.encodeStep(into: $0, splats: [drop]) }
        let start = try totalInk(gpu)

        try gpu.run { recorder in
            for _ in 0..<120 {
                simulation.encodeStep(into: recorder, splats: [])
            }
        }
        let end = try totalInk(gpu)

        let change = abs(end - start) / start
        print(String(format: "Ink: total before %.3f, after 120 steps %.3f, change %.4f%%", start, end, change * 100))
        #expect(start > 0)
        #expect(change < 0.01)
    }

    @Test func crispDropDiscHoldsTheSameInkAsTheSoftDrop() throws {
        func total(_ splat: Splat) throws -> Double {
            let gpu = try GPUHarness()
            try gpu.run { gpu.simulation.encodeSplatsOnly(into: $0, splats: [splat]) }
            return try totalInk(gpu)
        }
        let soft = try total(Splat(kind: .ink, position: SIMD2(0.5, 0.5), radius: 0.04, value: SIMD4(1, 0, 0, 0)))
        let disc = try total(Splat(kind: .inkDisc, position: SIMD2(0.5, 0.5), radius: 0.04,
                                   value: SIMD4(DropShape.discDensityScale, 0, 0, 0)))
        let change = disc / soft - 1
        print(String(format: "Drop disc: ink %.1f vs soft drop %.1f (%+.3f%%)", disc, soft, change * 100))
        #expect(abs(change) < 0.005)
    }

    /// Sum of slot 1's density over the dye grid.
    private func totalInk(_ gpu: GPUHarness) throws -> Double {
        let values = try gpu.read(gpu.simulation.grids.ink.read)
        return stride(from: 0, to: values.count, by: 4).reduce(0) { $0 + Double(values[$1]) }
    }
}
