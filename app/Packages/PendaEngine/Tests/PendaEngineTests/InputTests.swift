import Foundation
import Testing
@testable import PendaEngine

// MARK: - Canvas mapping

@Suite("Canvas mapping", .mainRun)
struct CanvasMappingTests {
    private let landscape = CanvasMapping(viewWidth: 1600, viewHeight: 1000, scale: 2,
                                          canvas: GridSize(width: 3840, height: 2160), margin: 48)
    private let portrait = CanvasMapping(viewWidth: 1600, viewHeight: 1000, scale: 2,
                                         canvas: GridSize(width: 2160, height: 3840), margin: 48)

    @Test func landscapeRect() {
        // 3008 × 1692 device pixels inside the 96-pixel margin, centred.
        #expect(landscape.canvasRect == CanvasMapping.Rect(x: 48, y: 77, width: 1504, height: 846))
    }

    @Test func portraitRect() {
        // Height-limited: 1808 device pixels high, 1017 wide, centred and snapped down to whole pixels.
        #expect(portrait.canvasRect == CanvasMapping.Rect(x: 545.5, y: 48, width: 508.5, height: 904))
    }

    @Test(arguments: [true, false])
    func roundTripIsExact(isLandscape: Bool) {
        let mapping = isLandscape ? landscape : portrait
        var worst = 0.0
        for x in stride(from: 0.0, through: 1600, by: 37.3) {
            for y in stride(from: 0.0, through: 1000, by: 23.9) {
                let point = SIMD2(x, y)
                let back = mapping.viewPoint(fromCanvas: mapping.canvasPoint(fromView: point))
                worst = max(worst, abs(back.x - point.x), abs(back.y - point.y))
            }
        }
        #expect(worst < 0.01)
    }

    @Test func cornersMapToCanvasCorners() {
        let topLeft = landscape.canvasPoint(fromView: SIMD2(48, 77))
        let bottomRight = landscape.canvasPoint(fromView: SIMD2(48 + 1504, 77 + 846))
        #expect(topLeft == SIMD2(0, 0))
        #expect(abs(bottomRight.x - 3840) < 1e-9 && abs(bottomRight.y - 2160) < 1e-9)
        #expect(!landscape.contains(canvasPoint: landscape.canvasPoint(fromView: SIMD2(10, 10))))
        #expect(landscape.clamped(SIMD2(-50, 3000)) == SIMD2(0, 2160))
    }
}

// MARK: - Segments

@Suite("Stroke interpolation", .mainRun)
struct SegmentTests {
    @Test func longSegmentHasNoGaps() throws {
        let start = SIMD2<Float>(120, 340)
        let end = start + SIMD2<Float>(600, 800)   // 1000 pixels long
        let radius: Float = 20
        let points = ContactProcessor.interpolate(from: start, to: end, spacing: ContactProcessor.maxSpacing * radius)

        let gaps = zip(points, points.dropFirst()).map { distance($0, $1) }
        let largest = try #require(gaps.max())
        print(String(format: "Segment: %d points, largest gap %.3f px (limit 7)", points.count, largest))
        #expect(largest <= 7 + 1e-3)
        #expect(points.first == start)
        #expect(points.last == end)
    }

    @Test func pressureScale() {
        #expect(ContactProcessor.pressureScale(0.2, source: .trackpad) == 0.6)
        #expect(ContactProcessor.pressureScale(1.0, source: .trackpad) == 1.4)
        #expect(abs(ContactProcessor.pressureScale(0.6, source: .trackpad) - 1.0) < 1e-6)
        #expect(ContactProcessor.pressureScale(0, source: .trackpad) == 0.6)
        // The mouse has no pressure: exactly 1.0× whatever value it carries.
        #expect(ContactProcessor.pressureScale(0.5, source: .mouse) == 1)
        #expect(ContactProcessor.pressureScale(0.2, source: .mouse) == 1)
    }
}

// MARK: - One Euro filter

@Suite("One Euro filter", .mainRun)
struct OneEuroFilterTests {
    private let rate = 120.0

    @Test func constantInputConverges() {
        var filter = OneEuroFilter(minCutoff: 1.0, beta: 0.007, derivativeCutoff: 1.0)
        var output = 0.0
        for index in 0..<240 {
            output = filter.filter(42, at: Double(index) / rate)
        }
        #expect(abs(output - 42) < 1e-9)
    }

    @Test func stepReaches95PercentWithin100ms() throws {
        var filter = OneEuroFilter(minCutoff: 1.0, beta: 0.007, derivativeCutoff: 1.0)
        for index in 0..<120 {
            _ = filter.filter(0, at: Double(index) / rate)
        }
        // A 100-pixel jump, sampled at 120 Hz.
        let stepTime = 120 / rate
        var reachedAt: Double?
        for index in 0..<60 {
            let time = stepTime + Double(index) / rate
            if filter.filter(100, at: time) >= 95, reachedAt == nil {
                reachedAt = time - stepTime
            }
        }
        let elapsed = try #require(reachedAt)
        print(String(format: "One Euro: 100 px step reached 95%% after %.1f ms", elapsed * 1000))
        #expect(elapsed <= 0.1)
    }

    @Test func velocityFollowsSteadyMotion() {
        var filter = PointFilter()
        for index in 0..<240 {
            let time = Double(index) / rate
            filter.update(SIMD2(Float(time * 500), 0), at: time)   // 500 px/s to the right
        }
        #expect(abs(filter.velocity.x - 500) < 5)
        #expect(abs(filter.velocity.y) < 1e-3)
    }
}

// MARK: - Velocity estimator

@Suite("Velocity estimator", .mainRun)
struct VelocityEstimatorTests {
    private let rate = 120.0

    /// Feeds x(t) sampled at 120 Hz and returns (time, velocity.x) per sample.
    private func run(samples: Int, position: (Double) -> Double) -> [(time: Double, velocity: Double)] {
        var estimator = VelocityEstimator()
        return (0..<samples).map { index in
            let time = Double(index) / rate
            estimator.update(SIMD2(Float(position(time)), 0), at: time)
            return (time, Double(estimator.velocity.x))
        }
    }

    @Test func stepReaches90PercentWithin40ms() throws {
        let start = 1.0
        let output = run(samples: 240) { time in time < start ? 0 : 500 * (time - start) }
        let reached = try #require(output.first { $0.time >= start && $0.velocity >= 450 })
        let elapsed = reached.time - start
        print(String(format: "Velocity: 0 → 500 px/s step reached 90%% after %.1f ms", elapsed * 1000))
        #expect(elapsed <= 0.040 + 1e-9)
    }

    @Test func constantVelocityConverges() throws {
        let output = run(samples: 240) { time in 500 * time }
        let final = try #require(output.last).velocity
        print(String(format: "Velocity: constant 500 px/s converged to %.4f px/s", final))
        #expect(abs(final - 500) <= 5)
    }

    @Test func stillnessDecaysWithin120ms() throws {
        let stop = 1.0
        let output = run(samples: 360) { time in 500 * min(time, stop) }
        let reached = try #require(output.first { $0.time >= stop && abs($0.velocity) < 25 })
        let elapsed = reached.time - stop
        let at120 = try #require(output.first { $0.time >= stop + 0.120 - 1e-9 }).velocity
        print(String(format: "Velocity: after stopping, below 5%% after %.1f ms (%.4f px/s at 120 ms)", elapsed * 1000, at120))
        #expect(elapsed <= 0.120 + 1e-9)
        #expect(abs(at120) < 25)
    }

    /// With one sample in the window (a pause in the input), the last velocity decays, it does not jump to zero.
    @Test func sparseSamplesDecay() {
        var estimator = VelocityEstimator()
        for index in 0..<60 {
            let time = Double(index) / rate
            estimator.update(SIMD2(Float(500 * time), 0), at: time)
        }
        let before = estimator.velocity.x
        estimator.update(SIMD2(Float(500 * 59 / rate), 0), at: 59 / rate + 0.1)
        #expect(estimator.velocity.x > 0)
        #expect(estimator.velocity.x < before)
    }
}

// MARK: - Touch model

@Suite("Touch model on the GPU", .serialized, .gpuHeavy)
struct TouchModelTests {
    private let canvas = GridSize(width: 3840, height: 2160)

    /// Runs contact samples through the full pipeline (tracker, queue, processor, simulation), one step each.
    private func run(_ gpu: GPUHarness, samples: Int, touching: Bool, tool: Tool) throws -> Int {
        let simulation = gpu.simulation
        let queue = ContactQueue()
        var tracker = ContactTracker()
        var processor = ContactProcessor(canvas: canvas, simSize: simulation.grids.simSize, material: .water)
        let dt = FluidSimulation.timeStep
        var splatCount = 0

        try gpu.run { recorder in
            for index in 0..<samples {
                let time = Double(index) * dt
                let position = SIMD2<Float>(800 + Float(index) * 30, 600 + Float(index) * 12)
                queue.push(tracker.contact(id: 1, position: position, timestamp: time, touching: touching,
                                           pressure: 0.5, tool: tool, source: .mouse))
                let output = processor.process(queue.drain(), steps: 1, frameStart: time - dt, frameEnd: time,
                                               inkSlot: 0, dt: Float(dt))
                splatCount += output.splatsPerStep[0].count
                simulation.encodeStep(into: recorder, splats: output.splatsPerStep[0])
            }
        }
        return splatCount
    }

    @Test(arguments: [Tool.dropper, Tool.finger, Tool.brush(.round), Tool.brush(.mop)])
    func hoverNeverChangesTheMaterial(tool: Tool) throws {
        // Water without its background drift, which moves the liquid on its own.
        var material = MaterialParams.water
        material.driftStrength = 0
        let gpu = try GPUHarness(material: material)
        let splats = try run(gpu, samples: 60, touching: false, tool: tool)

        let ink = try gpu.read(gpu.simulation.grids.ink.read)
        let velocity = try gpu.read(gpu.simulation.grids.velocity.read)
        let nonZeroInk = ink.filter { $0 != 0 }.count
        let nonZeroVelocity = velocity.filter { $0 != 0 }.count
        print("Hover (\(tool.name)): \(splats) splats, \(nonZeroInk) non-zero ink values, \(nonZeroVelocity) non-zero velocity values")
        #expect(splats == 0)
        #expect(nonZeroInk == 0)
        #expect(nonZeroVelocity == 0)
    }

    /// The control: the same path while touching does change the material.
    @Test func touchingDropperAddsInkAndMotion() throws {
        let gpu = try GPUHarness()
        let splats = try run(gpu, samples: 60, touching: true, tool: .dropper)
        let ink = try gpu.read(gpu.simulation.grids.ink.read)
        let velocity = try gpu.read(gpu.simulation.grids.velocity.read)
        #expect(splats > 0)
        #expect(ink.contains { $0 > 0 })
        #expect(velocity.contains { $0 != 0 })
    }
}

// MARK: - Key routing

@Suite("Key routing", .mainRun)
struct KeyRoutingTests {
    @Test func singleLettersSelectToolsAndInks() {
        #expect(KeyRouting.action(for: "a", modifiers: []) == .selectTool(.dropper))
        #expect(KeyRouting.action(for: "s", modifiers: []) == .selectTool(.finger))
        #expect(KeyRouting.action(for: "A", modifiers: [.shift]) == .selectTool(.dropper))
        // 5 and 6 pick marbling's fifth and sixth paints (step 3.43).
        for slot in 1...6 {
            #expect(KeyRouting.action(for: "\(slot)", modifiers: []) == .selectInkSlot(slot - 1))
        }
        #expect(KeyRouting.action(for: "7", modifiers: []) == nil)
        #expect(KeyRouting.action(for: "d", modifiers: []) == nil)
        #expect(KeyRouting.action(for: "a", modifiers: [], isRepeat: true) == nil)
        #expect(KeyRouting.action(for: "b", modifiers: []) == .selectTool(.brush(.round)))
        #expect(KeyRouting.action(for: "k", modifiers: []) == .selectTool(.brush(.knife)))
    }

    /// With the Brush active, Shift-1 to Shift-5 choose its type, by the key's position.
    @Test func shiftDigitsChooseTheBrushType() {
        let expected: [BrushType] = [.round, .flat, .mop, .rigger, .fan]
        for (index, character) in ["!", "@", "#", "$", "%"].enumerated() {
            #expect(KeyRouting.action(for: character, modifiers: [.shift], digit: index + 1, brushActive: true)
                == .selectBrushType(expected[index]))
            // Not with another tool, and never with Command.
            #expect(KeyRouting.action(for: character, modifiers: [.shift], digit: index + 1, brushActive: false) == nil)
            #expect(KeyRouting.action(for: character, modifiers: [.shift, .command], digit: index + 1, brushActive: true) == nil)
        }
        // Without Shift the digits still choose the ink.
        #expect(KeyRouting.action(for: "2", modifiers: [], digit: 2, brushActive: true) == .selectInkSlot(1))
        #expect(KeyRouting.action(for: "^", modifiers: [.shift], digit: 6, brushActive: true) == nil)
    }

    @Test func menuShortcutsAreNeverHandledByTheCanvas() {
        // Command-Shift-D (debug overlay), Command-Shift-E (demo drops), Command-A.
        #expect(KeyRouting.action(for: "d", modifiers: [.command, .shift]) == nil)
        #expect(KeyRouting.action(for: "e", modifiers: [.command, .shift]) == nil)
        #expect(KeyRouting.action(for: "a", modifiers: [.command]) == nil)
        #expect(KeyRouting.action(for: "s", modifiers: [.command]) == nil)
        #expect(KeyRouting.action(for: "1", modifiers: [.command]) == nil)
        #expect(KeyRouting.action(for: "a", modifiers: [.option]) == nil)
        #expect(KeyRouting.action(for: "a", modifiers: [.control]) == nil)

        #expect(KeyRouting.routesToMenu(modifiers: [.command, .shift]))
        #expect(KeyRouting.routesToMenu(modifiers: [.command]))
        #expect(!KeyRouting.routesToMenu(modifiers: []))
        #expect(!KeyRouting.routesToMenu(modifiers: [.shift]))
    }
}

// MARK: - Step scheduler

@Suite("Step scheduler", .mainRun)
struct StepSchedulerTests {
    private let step = 1.0 / 120.0

    @Test func stepsPerFrameFollowTheDisplayRate() {
        let scheduler = StepScheduler(timeStep: step)
        #expect(scheduler.maxSteps(frameDuration: 1.0 / 120) == 1)
        #expect(scheduler.maxSteps(frameDuration: 1.0 / 60) == 2)
        #expect(scheduler.maxSteps(frameDuration: 1.0 / 80) == 2)
        #expect(scheduler.maxSteps(frameDuration: 1.0 / 30) == 4)
    }

    @Test func hiccupAt120HzDropsTimeInsteadOfCatchingUp() {
        var scheduler = StepScheduler(timeStep: step)
        let frame = 1.0 / 120
        for _ in 0..<120 {
            let result = scheduler.advance(by: frame, frameDuration: frame)
            #expect(result.steps == 1)
            #expect(result.dropped == 0)
        }
        let hiccup = scheduler.advance(by: 0.100, frameDuration: frame)
        print(String(format: "Scheduler: 100 ms hiccup at 120 Hz ran %d step, dropped %.2f ms", hiccup.steps, hiccup.dropped * 1000))
        #expect(hiccup.steps == 1)
        #expect(abs(hiccup.dropped * 1000 - 91.67) < 0.05)
        let next = scheduler.advance(by: frame, frameDuration: frame)
        #expect(next.steps == 1)
        #expect(next.dropped == 0)
    }

    @Test func sixtyHertzRunsTwoStepsAFrame() {
        var scheduler = StepScheduler(timeStep: step)
        let frame = 1.0 / 60
        for _ in 0..<60 {
            let result = scheduler.advance(by: frame, frameDuration: frame)
            #expect(result.steps == 2)
            #expect(result.dropped == 0)
        }
    }
}
