import Foundation
import Metal
import Testing
@testable import PendaEngine

/// The water surface: ripple waves, their sources, and how they render.
@Suite("Surface ripples", .serialized, .gpuHeavy)
struct RippleTests {
    /// Water seen from above, with ripples as step 3.10 tuned them. Water itself is a side view
    /// with ripples off; the ripple system stays for top-down materials.
    static var topDown: MaterialParams {
        var material = MaterialParams.water
        material.rippleStrength = 0.5
        return material
    }
    // MARK: - Helpers

    private static func heights(_ gpu: GPUHarness) throws -> [Float] {
        try gpu.read(gpu.simulation.grids.surface.read)
    }

    private static func ripple(_ gpu: GPUHarness, at cell: SIMD2<Float>, radiusCells: Float, depth: Float) throws {
        let size = gpu.simulation.grids.surfaceSize
        let splat = Splat(kind: .ripple, position: cell / SIMD2(Float(size.width), Float(size.height)),
                          radius: radiusCells / Float(size.shortSide), value: SIMD4(-depth, 0, 0, 0))
        try gpu.run { gpu.simulation.encodeSplatsOnly(into: $0, splats: [splat]) }
    }

    private static func waveSteps(_ gpu: GPUHarness, _ count: Int = 1) throws {
        try gpu.run { recorder in
            for _ in 0..<count {
                recorder.compute(.ripples) { gpu.simulation.encodeWaveStep(encoder: $0) }
            }
        }
    }

    // MARK: - Bit-identical with no ripples

    /// Draws with the step 3.9 final pass: the thickness pass from the presenter, then the old fragment.
    private func renderStep39(_ harness: RenderHarness, light: LightParams, hover: InkPresenter.Hover) throws -> [Float] {
        let library = try harness.gpu.device.makeLibrary(source: Step39Present.source, options: MTLCompileOptions())
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "presentVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "presentFragment")
        descriptor.colorAttachments[0].pixelFormat = .rgba16Float
        let reference = try harness.gpu.device.makeRenderPipelineState(descriptor: descriptor)

        var values = harness.uniformValues(light: light, hover: hover)
        withUnsafeBytes(of: &values) { harness.uniforms.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        let target = try harness.makeTarget()
        let ink = harness.gpu.simulation.grids.ink.read
        try harness.gpu.run { recorder in
            recorder.compute(.inkThickness) { encoder in
                harness.presenter.encodeThickness(ink: ink, uniforms: harness.uniforms, offset: 0, encoder: encoder)
            }
            recorder.render(.render, descriptor: RenderHarness.pass(target)) { encoder in
                encoder.setRenderPipelineState(reference)
                encoder.setVertexBuffer(harness.uniforms, offset: 0, index: 0)
                encoder.setFragmentBuffer(harness.uniforms, offset: 0, index: 0)
                encoder.setFragmentTexture(ink, index: 0)
                encoder.setFragmentTexture(harness.presenter.thickness, index: 1)
                encoder.setFragmentTexture(harness.presenter.grain, index: 2)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
        return try harness.gpu.read(target)
    }

    @Test func flatOrOffIsBitIdenticalToStep39() throws {
        let hover = InkPresenter.Hover(ring: SIMD4(1900, 1000, 90, 0.28), lineWidth: SIMD2(1.5, 2.4),
                                       color: SIMD3(0.3, 0.3, 0.32))
        func setInk(_ harness: RenderHarness) throws {
            let dye = harness.dyeSize
            try harness.setInk { p in
                let u = p.x / Float(dye.height), v = p.y / Float(dye.height)
                return SIMD4(max(0, 1.4 * sin(u * 7 + 2 * sin(v * 5))),
                             (Int(u * 12) + Int(v * 12)) % 2 == 0 ? 0.9 : 0,
                             max(0, 0.8 * cos(v * 9 + 3 * sin(u * 4))),
                             max(0, 0.6 * sin((u + v) * 6)))
            }
        }

        // Water with ripples on, but the surface flat.
        let flat = try RenderHarness(material: Self.topDown)
        try setInk(flat)
        // Ripples off, with waves on the surface that must not show.
        var still = Self.topDown
        still.rippleStrength = 0
        let off = try RenderHarness(material: still)
        try setInk(off)
        try Self.ripple(off.gpu, at: SIMD2(171, 96), radiusCells: 20, depth: 0.5)
        try Self.waveSteps(off.gpu, 30)

        for (name, harness) in [("flat surface", flat), ("ripples off", off)] {
            for light in [LightParams(), LightParams.off] {
                let new = try harness.render(light: light, hover: hover)
                let old = try renderStep39(harness, light: light, hover: hover)
                let different = zip(new, old).filter { $0.0.bitPattern != $0.1.bitPattern }.count
                print("Ripples, \(name), lighting \(light == .off ? "off" : "on"): \(different) of \(new.count) values differ from step 3.9")
                #expect(different == 0)
            }
        }
    }

    // MARK: - Waves

    @Test func aDropsRipplesDieDownWithoutRegrowing() throws {
        let gpu = try GPUHarness(material: Self.topDown)
        let material = gpu.simulation.material
        let size = gpu.simulation.grids.surfaceSize
        let radius = DropShape.radius(material: material, heldTime: 0.2) * Float(size.shortSide)
        try Self.ripple(gpu, at: SIMD2(Float(size.width), Float(size.height)) / 2, radiusCells: radius,
                        depth: material.rippleStrength * DropShape.rippleDepth)

        // Σh² as asked, and the wave's full energy: motion (h - h_prev)² plus slope c² Δh·Δh_prev over
        // every pair of neighbours, the quantity the undamped leapfrog step keeps exactly. Σh² alone
        // swings as the dip's height turns into motion and back; the full energy only falls.
        let width = size.width, height = size.height
        let c2 = Double(FluidSimulation.waveSpeedSquared)
        var squares = [Double](), energies = [Double]()
        for _ in 0...360 {
            let h = try Self.heights(gpu)
            let previous = try gpu.read(gpu.simulation.grids.surface.write)
            squares.append(h.reduce(0) { $0 + Double($1 * $1) })
            var motion = 0.0, slope = 0.0
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * width + x
                    let dh = Double(h[i] - previous[i])
                    motion += dh * dh
                    if x + 1 < width { slope += Double(h[i + 1] - h[i]) * Double(previous[i + 1] - previous[i]) }
                    if y + 1 < height { slope += Double(h[i + width] - h[i]) * Double(previous[i + width] - previous[i]) }
                }
            }
            energies.append(motion + c2 * slope)
            try Self.waveSteps(gpu)
        }
        func rise(_ values: [Double]) -> (peak: Double, index: Int, rise: Double) {
            let peak = values.max() ?? 0
            let index = values.firstIndex(of: peak) ?? 0
            var lowest = peak, rise = 0.0
            for value in values[index...] {
                lowest = min(lowest, value)
                rise = max(rise, value - lowest)
            }
            return (peak, index, rise)
        }
        let heightsSquared = rise(squares)
        let total = rise(energies)
        let after3s = squares[360] / heightsSquared.peak
        print(String(format: "Ripple energy: Σh² peak %.3f at step %d, %.3f%% of it at 3 s, largest rise after the peak %.1f%% of it; full energy peak %.4f at step %d, %.4f%% of it at 3 s, largest rise after the peak %.4f%% of it",
                     heightsSquared.peak, heightsSquared.index, after3s * 100, heightsSquared.rise / heightsSquared.peak * 100,
                     total.peak, total.index, energies[360] / total.peak * 100, total.rise / total.peak * 100))
        #expect(after3s < 0.05)
        #expect(energies[360] / total.peak < 0.05)
        #expect(total.rise / total.peak <= 0.01)
    }

    @Test func wavesFadeAtTheWallsInsteadOfBouncing() throws {
        // The same small dip 16 cells from the left wall, and far from every wall; the probe 8 cells
        // from the dip toward the wall. What the wall adds at the probe is the reflection.
        func probe(dip: SIMD2<Float>, at cell: SIMD2<Int>) throws -> [Float] {
            let gpu = try GPUHarness(material: Self.topDown)
            try Self.ripple(gpu, at: dip, radiusCells: 3, depth: 0.5)
            let width = gpu.simulation.grids.surfaceSize.width
            var values = [Float]()
            for _ in 0..<160 {
                try Self.waveSteps(gpu)
                values.append(try Self.heights(gpu)[cell.y * width + cell.x])
            }
            return values
        }
        let nearWall = try probe(dip: SIMD2(16.5, 96.5), at: SIMD2(8, 96))
        let free = try probe(dip: SIMD2(170.5, 96.5), at: SIMD2(162, 96))
        let incoming = free.map(abs).max() ?? 0
        let reflected = zip(nearWall, free).map { abs($0 - $1) }.max() ?? 0
        print(String(format: "Wall: incoming peak %.4f, reflected peak %.4f (%.1f%%, limit 15%%)",
                     incoming, reflected, reflected / incoming * 100))
        #expect(incoming > 0)
        #expect(reflected / incoming < 0.15)
    }

    @Test func hoverNeverMakesRipples() throws {
        let gpu = try GPUHarness(material: Self.topDown)
        let simulation = gpu.simulation
        var processor = ContactProcessor(canvas: simulation.canvas, simSize: simulation.grids.simSize,
                                         material: simulation.material)
        let dt = FluidSimulation.timeStep
        var rippleSplats = 0
        try gpu.run { recorder in
            for index in 0..<60 {
                let time = Double(index) * dt
                let position = SIMD2<Float>(800 + 30 * Float(index), 1000 + 200 * sin(Float(index) * 0.2))
                let tool: Tool = index % 2 == 0 ? .dropper : .finger
                let contact = Contact(id: 1, position: position, velocity: SIMD2(3600, 0), touching: false, pressure: 0,
                                      tool: tool, source: index % 3 == 0 ? .pencil : .mouse, timestamp: time)
                let output = processor.process([.update(contact)], steps: 1, frameStart: time, frameEnd: time + dt,
                                               inkSlot: 0, dt: Float(dt))
                let splats = output.splatsPerStep[0]
                rippleSplats += splats.filter(\.isRipple).count
                simulation.encodeStep(into: recorder, splats: splats)
            }
        }
        let heights = try Self.heights(gpu)
        let raised = heights.filter { $0.bitPattern != 0 }.count
        print("Hover: 60 contacts, \(rippleSplats) ripple splats, \(raised) of \(heights.count) surface cells not flat")
        #expect(rippleSplats == 0)
        #expect(raised == 0)
    }

    // MARK: - Cost

}
