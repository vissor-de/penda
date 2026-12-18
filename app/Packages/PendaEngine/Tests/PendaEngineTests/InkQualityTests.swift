import Foundation
import Metal
import Testing
@testable import PendaEngine

/// MacCormack advection, ink spread, ink weight and drift, on the real GPU at full size
/// (sim grid 683×384, dye grid 2731×1536).
@Suite("Ink quality on the GPU", .serialized, .gpuHeavy)
struct InkQualityTests {
    /// Water with nothing moving the liquid on its own and no fading, so tests isolate one effect.
    private static var stillWater: MaterialParams {
        var material = MaterialParams.water
        material.driftStrength = 0
        material.gravityScale = 0
        material.inkFade = 0
        return material
    }

    private static func slots(slot0Weight weight: Float = 0, spread: Float = 0) -> [InkSlot] {
        InkSlot.defaultPalette.enumerated().map { index, slot in
            var slot = slot
            slot.weight = index == 0 ? weight : 0
            slot.spread = index == 0 ? spread : 0
            return slot
        }
    }

    /// Ink slot 0 set to `value` inside a rectangle of dye texels, zero elsewhere.
    private static func inkRectangle(_ size: GridSize, x: Range<Int>, y: Range<Int>, value: Float) -> [Float] {
        var ink = [Float](repeating: 0, count: size.width * size.height * 4)
        for row in y {
            for column in x {
                ink[(row * size.width + column) * 4] = value
            }
        }
        return ink
    }

    /// Slot 0 of an interleaved ink field.
    private static func slot0(_ ink: [Float]) -> [Float] {
        stride(from: 0, to: ink.count, by: 4).map { ink[$0] }
    }

    // MARK: - MacCormack

    /// Solid rotation about the grid centre at `omega` radians per second, on the staggered grid.
    private static func rotation(_ sim: GridSize, omega: Float) -> [Float] {
        let centre = SIMD2(Float(sim.width), Float(sim.height)) / 2
        var field = [Float](repeating: 0, count: sim.width * sim.height * 2)
        for j in 0..<sim.height {
            for i in 0..<sim.width {
                let index = (j * sim.width + i) * 2
                field[index] = i == 0 ? 0 : -omega * (Float(j) + 0.5 - centre.y)       // u at (i, j + 0.5)
                field[index + 1] = j == 0 ? 0 : omega * (Float(i) + 0.5 - centre.x)    // v at (i + 0.5, j)
            }
        }
        return field
    }

    /// 10% to 90% width of both edges of a bright run in `profile`, averaged.
    private static func edgeWidth(_ profile: [Float]) -> Float {
        let peak = profile.max() ?? 0
        func crossing(_ values: [Float], _ level: Float) -> Float {
            for index in 1..<values.count where values[index] >= level && values[index - 1] < level {
                return Float(index - 1) + (level - values[index - 1]) / (values[index] - values[index - 1])
            }
            return Float(values.count)
        }
        let rising = crossing(profile, 0.9 * peak) - crossing(profile, 0.1 * peak)
        let reversed = Array(profile.reversed())
        let falling = crossing(reversed, 0.9 * peak) - crossing(reversed, 0.1 * peak)
        return (rising + falling) / 2
    }

    /// A 160-texel square of ink makes one full turn (240 steps) in a solid rotation; returns the
    /// mean edge width across its middle rows and the whole final field.
    private func turnSquare(_ advection: FluidSimulation.InkAdvection) throws -> (width: Float, ink: [Float]) {
        let gpu = try GPUHarness(material: Self.stillWater)
        let simulation = gpu.simulation
        simulation.inkAdvection = advection
        let dye = simulation.grids.dyeSize
        let centreX = dye.width / 2
        let centreY = dye.height / 2
        let left = centreX + 240
        try gpu.write(Self.inkRectangle(dye, x: left..<(left + 160), y: (centreY - 80)..<(centreY + 80), value: 1),
                      to: simulation.grids.ink.read)
        // Ink moves with the flow (velocity plus drift), which the step writes before advection.
        try gpu.write(Self.rotation(simulation.grids.simSize, omega: .pi), to: simulation.grids.flow)

        let params = simulation.stepParams()
        try gpu.run { recorder in
            for _ in 0..<240 {
                recorder.compute(.advectInk) { simulation.encodeAdvectInk(params: params, encoder: $0) }
            }
        }
        let ink = try gpu.read(simulation.grids.ink.read)
        let density = Self.slot0(ink)
        // Mean profile across the square's middle rows, from 80 texels left of it to 80 right.
        let rows = (centreY - 8)..<(centreY + 8)
        let columns = (left - 80)..<(left + 240)
        let profile = columns.map { column in
            rows.map { density[$0 * dye.width + column] }.reduce(0, +) / Float(rows.count)
        }
        return (Self.edgeWidth(profile), ink)
    }

    @Test func macCormackKeepsEdgesSharpWithoutOvershoot() throws {
        let semiLagrangian = try turnSquare(.semiLagrangian)
        let macCormack = try turnSquare(.macCormack)
        let narrower = 1 - macCormack.width / semiLagrangian.width
        let density = Self.slot0(macCormack.ink)
        let low = density.min() ?? 0
        let high = density.max() ?? 0
        print(String(format: "MacCormack: edge width after one turn %.2f dye texels vs semi-Lagrangian %.2f (%.0f%% narrower); range %.4f...%.4f (start 0...1)",
                     macCormack.width, semiLagrangian.width, narrower * 100, low, high))
        #expect(narrower >= 0.30)
        #expect(low >= 0)
        #expect(high <= 1)
    }

    // MARK: - Spread

    @Test func spreadWidensInkAndKeepsIt() throws {
        let gpu = try GPUHarness(material: Self.stillWater)
        let simulation = gpu.simulation
        simulation.setInkSlots(Self.slots(spread: 200))
        let dye = simulation.grids.dyeSize
        let cx = dye.width / 2
        let cy = dye.height / 2
        try gpu.write(Self.inkRectangle(dye, x: (cx - 20)..<(cx + 20), y: (cy - 20)..<(cy + 20), value: 1),
                      to: simulation.grids.ink.read)

        func moments() throws -> (total: Double, variance: Double) {
            let density = Self.slot0(try gpu.read(simulation.grids.ink.read))
            var total = 0.0, sumX = 0.0, sumXX = 0.0
            for (index, value) in density.enumerated() where value != 0 {
                let x = Double(index % dye.width) + 0.5
                total += Double(value)
                sumX += Double(value) * x
                sumXX += Double(value) * x * x
            }
            let mean = sumX / total
            return (total, sumXX / total - mean * mean)
        }
        let before = try moments()
        try gpu.run { recorder in
            for _ in 0..<120 { simulation.encodeStep(into: recorder, splats: []) }
        }
        let after = try moments()
        let change = (after.total - before.total) / before.total
        print(String(format: "Spread: width (std dev) %.2f → %.2f dye texels over 120 steps; ink %.3f → %.3f (%.3f%%)",
                     before.variance.squareRoot(), after.variance.squareRoot(), before.total, after.total, change * 100))
        // Calibration: step 3.4's full-resolution solve grew the width 11.54 → 20.84 in this setup.
        let growth = after.variance.squareRoot() - before.variance.squareRoot()
        let reference = 20.84 - 11.54
        print(String(format: "Spread calibration: width growth %.2f dye texels vs %.2f before (%+.1f%%)",
                     growth, reference, (growth / reference - 1) * 100))
        #expect(abs(growth / reference - 1) <= 0.10)
        #expect(abs(change) < 0.01)
    }

    @Test func spreadKeepsSlotsThatDoNotSpreadExactly() throws {
        let gpu = try GPUHarness(material: Self.stillWater)
        let simulation = gpu.simulation
        var slots = Self.slots()
        slots[1].spread = 200
        simulation.setInkSlots(slots)
        let dye = simulation.grids.dyeSize
        let cx = dye.width / 2
        let cy = dye.height / 2
        // Slot 0: a sharp-edged band (no spread). Slot 1: a soft blob that spreads, over the same place.
        var ink = [Float](repeating: 0, count: dye.width * dye.height * 4)
        for row in (cy - 120)..<(cy + 120) {
            for column in (cx - 120)..<(cx + 120) {
                let index = (row * dye.width + column) * 4
                ink[index] = column < cx ? 1 : 0.25
                let dx = Float(column - cx), dy = Float(row - cy)
                ink[index + 1] = Float(Float16(exp(-(dx * dx + dy * dy) / (2 * 30 * 30))))
            }
        }
        try gpu.write(ink, to: simulation.grids.ink.read)
        try gpu.run { recorder in
            for _ in 0..<60 { simulation.encodeStep(into: recorder, splats: []) }
        }
        let after = try gpu.read(simulation.grids.ink.read)
        var changedSlot0 = 0
        var changedSlot1 = 0
        for index in stride(from: 0, to: after.count, by: 4) {
            if after[index] != ink[index] { changedSlot0 += 1 }
            if after[index + 1] != ink[index + 1] { changedSlot1 += 1 }
        }
        print("Spread detail: after 60 steps, \(changedSlot0) texels changed in the slot without spread, \(changedSlot1) in the spreading slot")
        #expect(changedSlot0 == 0)
        #expect(changedSlot1 > 0)
    }

    // MARK: - Weight

    /// Vertical centre of mass of slot 0 after `seconds`, minus before, in canvas pixels (+ is down),
    /// in Water (variant C) without drift.
    private func sink(weight: Float, seconds: Double) throws -> Double {
        var material = Self.stillWater
        material.gravityScale = MaterialParams.water.gravityScale
        let gpu = try GPUHarness(material: material)
        let simulation = gpu.simulation
        simulation.setInkSlots(Self.slots(slot0Weight: weight))
        let dye = simulation.grids.dyeSize
        let cx = dye.width / 2
        let cy = dye.height / 3
        try gpu.write(Self.inkRectangle(dye, x: (cx - 48)..<(cx + 48), y: (cy - 48)..<(cy + 48), value: 4),
                      to: simulation.grids.ink.read)

        func centreY() throws -> Double {
            let density = Self.slot0(try gpu.read(simulation.grids.ink.read))
            var total = 0.0, sumY = 0.0
            for (index, value) in density.enumerated() where value > 0 {
                total += Double(value)
                sumY += Double(value) * (Double(index / dye.width) + 0.5)
            }
            return sumY / total
        }
        let before = try centreY()
        let steps = Int((seconds / FluidSimulation.timeStep).rounded())
        for _ in 0..<(steps / 120) {
            try gpu.run { recorder in
                for _ in 0..<120 { simulation.encodeStep(into: recorder, splats: []) }
            }
        }
        let canvasPerDye = Double(simulation.canvas.shortSide) / Double(dye.shortSide)
        return (try centreY() - before) * canvasPerDye
    }

    @Test func heavyInkSinksInAPlumeAndLightInkRises() throws {
        let heavy = try sink(weight: 1, seconds: 8)
        let light = try sink(weight: -1, seconds: 1)
        print(String(format: "Weight: centre of mass moved %+.0f canvas px in 8 s with weight +1, %+.0f in 1 s with weight -1 (+ is down, need >= 400)",
                     heavy, light))
        // 500 until step 3.14: Jacobi's leftover divergence let heavy ink sink without pushing the
        // water aside. With the converged multigrid solve the same weight moves it about 450 px.
        #expect(heavy >= 400)
        #expect(light < -1)
    }

    // MARK: - Drift

    @Test func driftKeepsTheWaterGentlyMoving() throws {
        var material = MaterialParams.water
        material.gravityScale = 0
        let gpu = try GPUHarness(material: material)
        let simulation = gpu.simulation
        for _ in 0..<10 {
            try gpu.run { recorder in
                for _ in 0..<120 { simulation.encodeStep(into: recorder, splats: []) }
            }
        }
        // The flow that moves the ink: velocity plus drift.
        let flow = try gpu.read(simulation.grids.flow)
        let sim = simulation.grids.simSize
        var sum = 0.0
        var peak = 0.0
        for j in 0..<(sim.height - 1) {
            for i in 0..<(sim.width - 1) {
                let u = 0.5 * Double(flow[(j * sim.width + i) * 2] + flow[(j * sim.width + i + 1) * 2])
                let v = 0.5 * Double(flow[(j * sim.width + i) * 2 + 1] + flow[((j + 1) * sim.width + i) * 2 + 1])
                let speed = (u * u + v * v).squareRoot()
                sum += speed
                peak = max(peak, speed)
            }
        }
        let canvasPerSim = Double(simulation.canvas.shortSide) / Double(sim.shortSide)
        let mean = sum / Double((sim.width - 1) * (sim.height - 1)) * canvasPerSim
        print(String(format: "Drift: after 10 s from still water with no ink, mean speed %.1f canvas px/s, max %.1f (need 5 to 30)",
                     mean, peak * canvasPerSim))
        #expect(mean > 5)
        #expect(mean < 30)
    }
}
