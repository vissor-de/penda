import Foundation
import Metal
import Testing
@testable import PendaEngine

/// Velocity diffusion (viscosity) on the real GPU at full size.
@Suite("Viscosity", .serialized, .gpuHeavy)
struct ViscosityTests {
    /// Honey with nothing moving the liquid on its own, so the impulse is all there is.
    static func still(viscosity: Float) -> MaterialParams {
        var material = MaterialParams.honey
        material.viscosity = viscosity
        material.driftStrength = 0
        material.gravityScale = 0
        material.vorticity = 0
        return material
    }

    static let impulse = Splat(kind: .force, position: SIMD2(0.5, 0.5), radius: 0.02, value: SIMD4(300, 0, 0, 0))

    struct Motion {
        var energy: Double = 0
        var peak: Double = 0
        var width: Double = 0
    }

    /// Kinetic energy (sum of squared face velocities), the peak speed at cell centres (canvas px/s)
    /// and the RMS distance of the motion from the impulse's centre (sim cells, energy weighted).
    static func motion(_ gpu: GPUHarness) throws -> Motion {
        let velocity = try gpu.read(gpu.simulation.grids.velocity.read)
        let size = gpu.simulation.grids.simSize
        let canvasPerSim = Double(gpu.simulation.canvas.shortSide) / Double(size.shortSide)
        var result = Motion()
        var weighted = 0.0, weights = 0.0
        let centre = SIMD2(Double(size.width) / 2, Double(size.height) / 2)
        for j in 0..<size.height {
            for i in 0..<size.width {
                let index = (j * size.width + i) * 2
                let u = Double(velocity[index]), v = Double(velocity[index + 1])
                result.energy += u * u + v * v
                guard i + 1 < size.width, j + 1 < size.height else { continue }
                let cu = 0.5 * (u + Double(velocity[index + 2]))
                let cv = 0.5 * (v + Double(velocity[index + size.width * 2 + 1]))
                let speed2 = cu * cu + cv * cv
                result.peak = max(result.peak, speed2.squareRoot() * canvasPerSim)
                let dx = Double(i) + 0.5 - centre.x, dy = Double(j) + 0.5 - centre.y
                weighted += speed2 * (dx * dx + dy * dy)
                weights += speed2
            }
        }
        result.width = weights > 0 ? (weighted / weights).squareRoot() : 0
        return result
    }

    /// The impulse, then `steps` more steps; the motion after every step.
    static func run(_ material: MaterialParams, steps: Int) throws -> [Motion] {
        let gpu = try GPUHarness(material: material)
        try gpu.run { gpu.simulation.encodeStep(into: $0, splats: [impulse]) }
        var motions = [try motion(gpu)]
        for _ in 0..<steps {
            try gpu.run { gpu.simulation.encodeStep(into: $0, splats: []) }
            motions.append(try motion(gpu))
        }
        return motions
    }

    @Test func viscositySpreadsAndSlowsAnImpulseWithoutAddingEnergy() throws {
        let on = try Self.run(Self.still(viscosity: MaterialParams.honey.viscosity), steps: 60)
        let off = try Self.run(Self.still(viscosity: 0), steps: 60)
        var rises = 0
        var largestRise = 0.0
        for (before, after) in zip(on, on.dropFirst()) where after.energy > before.energy {
            rises += 1
            largestRise = max(largestRise, after.energy / before.energy - 1)
        }
        let a = on[60], b = off[60]
        print(String(format: "Viscosity: after 0.5 s, peak speed %.1f canvas px/s with Honey's viscosity vs %.1f without (start %.1f / %.1f); width %.2f vs %.2f sim cells (start %.2f / %.2f); energy %.4g vs %.4g; energy rose in %d of 60 steps (largest %.2e)",
                     a.peak, b.peak, on[0].peak, off[0].peak, a.width, b.width, on[0].width, off[0].width,
                     a.energy, b.energy, rises, largestRise))
        #expect(a.peak / on[0].peak < b.peak / off[0].peak)
        #expect(a.width > b.width)
        #expect(rises == 0)
    }

    @Test func noViscosityIsBitIdenticalToNoPass() throws {
        func fields(_ material: MaterialParams, passEnabled: Bool) throws -> [Float] {
            let gpu = try GPUHarness(material: material)
            gpu.simulation.viscosityEnabled = passEnabled
            let drop = gpu.simulation.dropSplats(InkDrop(position: SIMD2(0.4, 0.4), slot: 0))
            try gpu.run { recorder in
                gpu.simulation.encodeStep(into: recorder, splats: drop + [Self.impulse])
                for _ in 0..<119 { gpu.simulation.encodeStep(into: recorder, splats: []) }
            }
            return try gpu.read(gpu.simulation.grids.velocity.read) + gpu.read(gpu.simulation.grids.ink.read)
        }
        var zero = MaterialParams.water
        zero.viscosity = 0
        zero.viscosityIterations = 40
        var skipped = MaterialParams.water
        skipped.viscosity = 60
        let withZero = try fields(zero, passEnabled: true)
        let withoutPass = try fields(skipped, passEnabled: false)
        let different = zip(withZero, withoutPass).filter { $0.0.bitPattern != $0.1.bitPattern }.count
        print("Viscosity 0: \(different) of \(withZero.count) velocity and ink values differ from a run without the pass")
        #expect(different == 0)
    }

}

extension ViscosityTests {
    @Test func tiledSolveMatchesGlobalSweeps() throws {
        func solve(_ solver: FluidSimulation.ViscositySolver) throws -> [Float] {
            let gpu = try GPUHarness(material: Self.still(viscosity: MaterialParams.honey.viscosity))
            gpu.simulation.viscositySolver = solver
            try gpu.run { recorder in
                gpu.simulation.encodeSplatsOnly(into: recorder, splats: [Self.impulse,
                    Splat(kind: .vortex, position: SIMD2(0.02, 0.97), radius: 0.03, value: SIMD4(400, 0, 0, 0))])
                recorder.compute(.viscosity) { gpu.simulation.encodeViscosity(encoder: $0) }
            }
            return try gpu.read(gpu.simulation.grids.velocity.read)
        }
        let tiled = try solve(.tiled)
        let global = try solve(.global)
        let peak = global.map(abs).max() ?? 1
        let largest = zip(tiled, global).map { abs($0 - $1) }.max() ?? 0
        print(String(format: "Viscosity tiles vs global sweeps (40 each): largest difference %.4f sim texels/s of a %.1f peak (%.3f%%)",
                     largest, peak, largest / peak * 100))
        #expect(largest / peak < 0.005)
    }
}
