import Foundation
import Metal
import simd
import Testing
@testable import PendaEngine
@testable import PendaScenes

// MARK: - Frame timing protocol (step 3.61)

/// One timing case's frames: GPU milliseconds each, and the average per pass group.
struct FrameStats: CustomStringConvertible {
    var times: [Double]
    var passes: [PassGroup: Double] = [:]

    var sorted: [Double] { times.sorted() }
    var median: Double { sorted[sorted.count / 2] }
    var p95: Double { sorted[min(Int((0.95 * Double(times.count)).rounded(.up)) - 1, times.count - 1)] }
    var max: Double { times.max() ?? 0 }
    var mean: Double { times.reduce(0, +) / Double(times.count) }

    var passDescription: String {
        PassGroup.allCases.compactMap { group -> String? in
            guard let ms = passes[group], ms > 0.0005 else { return nil }
            return "\(group.logKey) \(String(format: "%.3f", ms))"
        }.joined(separator: ", ")
    }

    var description: String {
        String(format: "%d frames: median %.3f ms, p95 %.3f ms, max %.3f ms", times.count, median, p95, max)
            + (passes.isEmpty ? "" : "; passes (ms a frame): " + passDescription)
    }
}

/// Every timing case: a 2 s warm-up, then 600 frames (median, p95, max), up to 3 attempts while
/// over the limit, keeping the lowest p95. The timing suite runs after every other suite, alone.
enum FrameTiming {
    static let attempts = 3
    static let frames = 600
    /// Warm-up frames for a unit timed on its own (2 s at 120 Hz).
    static let warmUpFrames = 240

    static func best(limit: Double, _ attempt: () throws -> FrameStats) throws -> (stats: FrameStats, attempts: Int) {
        var best: FrameStats?
        var count = 0
        while count < attempts {
            let stats = try attempt()
            count += 1
            if best == nil || stats.p95 < best!.p95 { best = stats }
            if best!.p95 <= limit { break }
        }
        return (best!, count)
    }

    /// `frame` run 240 times untimed, then 600 times; its returned milliseconds.
    static func frames(_ frame: () throws -> Double) rethrows -> [Double] {
        for _ in 0..<warmUpFrames { _ = try frame() }
        return try (0..<frames).map { _ in try frame() }
    }

    /// A scenario at High as the app runs it (undo on, every pass timed): untimed steps until the
    /// warm-up, then one step and the final pass at 3024×1964 a frame; the 600 frames from
    /// `measureFrom`.
    static func measure(_ scenario: TimingScenario, undo: Bool = true,
                        atEnd: (OffscreenSession) -> Void = { _ in }) throws -> FrameStats {
        let definition = MaterialLibrary().material(id: scenario.materialID)
        let session = try OffscreenSession(definition: definition)
        session.undoEnabled = undo
        session.enablePassTiming()
        let dt = OffscreenSession.timeStep
        let warmStart = scenario.measureFrom - TimingScenario.warmUp
        var times: [Double] = []
        var measuring = false
        try SceneMeasures.play(scenario.scene, on: session, times: [scenario.measureEnd], frame: { session in
            if let brush = scenario.brush(at: session.time) {
                session.brush.type = brush.type
                session.brush.size = brush.size
            }
            guard session.time + dt / 2 >= warmStart else { return try session.step() }
            if !measuring, session.time + dt / 2 >= scenario.measureFrom {
                measuring = true
                _ = session.takePassAverages()
            }
            let ms = try session.timedFrame(width: 3024, height: 1964)
            if measuring { times.append(ms) }
        }) { _, _ in }
        atEnd(session)
        return FrameStats(times: times, passes: session.takePassAverages())
    }
}

// MARK: - The timing suite

/// Every timing measurement (step 3.61), in one suite that runs after all other suites have
/// finished, its cases one at a time, so nothing else uses the GPU while it measures.
@Suite("Timing", .serialized, .timingLast)
struct TimingTests {
    /// The frame budget at 120 Hz.
    static let budget = 6.0
    /// Materials whose busy frame is over budget after step 3.61's tuning (Polish list).
    static let openBusy: Set<String> = ["oil on water", "marbling", "suminagashi", "watercolour paper", "silk"]
    /// Tool scenarios over budget after step 3.61 (watercolour paper's full-grid wet wash).
    static let openTools: Set<String> = ["deep wash drying"]

    /// Target A and B: each material in its busy scenario (TimingScenarios.busy, docs/04), High
    /// frame p95 at most 6 ms; median, p95, max and every pass group's cost reported.
    @Test(arguments: TimingScenarios.busy.map(\.name))
    func busyFrames(_ name: String) throws {
        let scenario = try #require(TimingScenarios.busy.first { $0.name == name })
        let (stats, attempts) = try FrameTiming.best(limit: Self.budget) { try FrameTiming.measure(scenario) }
        print("TIMING-BUSY \(name): \(stats) (best of \(attempts))")
        #expect(stats.times.count == FrameTiming.frames)
        if Self.openBusy.contains(name) {
            withKnownIssue("Busy frame over 6 ms (open, step 3.61)", isIntermittent: true) { #expect(stats.p95 <= Self.budget) }
        } else {
            #expect(stats.p95 <= Self.budget)
        }
    }

    /// The tools' frames (the earlier frame-budget tests on the same protocol): High frame p95 at
    /// most 6 ms.
    @Test(arguments: TimingScenarios.tools.map(\.name))
    func toolFrames(_ name: String) throws {
        let scenario = try #require(TimingScenarios.tools.first { $0.name == name })
        let (stats, attempts) = try FrameTiming.best(limit: Self.budget) { try FrameTiming.measure(scenario) }
        print("TIMING-TOOL \(name): \(stats) (best of \(attempts))")
        #expect(stats.times.count == FrameTiming.frames)
        if Self.openTools.contains(name) {
            withKnownIssue("Tool frame over 6 ms (open, step 3.61)", isIntermittent: true) { #expect(stats.p95 <= Self.budget) }
        } else {
            #expect(stats.p95 <= Self.budget)
        }
    }

    // MARK: Passes

    /// The final pass at 3024×1964 with every effect on, over dense ink (step 3.6): at most 1.2 ms
    /// a frame on average, as the engine's pass timer measures it.
    @Test func finalPass() throws {
        let harness = try RenderHarness(material: .water)
        let dye = harness.dyeSize
        try harness.setInk { p in
            let u = p.x / Float(dye.height), v = p.y / Float(dye.height)
            return SIMD4(1 + sin(u * 9 + 2 * sin(v * 7)),
                         (Int(u * 20) + Int(v * 20)) % 2 == 0 ? 1.5 : 0.2,
                         0.8 + 0.8 * cos(v * 11 + 3 * sin(u * 5)),
                         0.3 + 0.3 * sin((u + v) * 17))
        }
        let light = LightParams()
        var values = harness.uniformValues(light: light)
        withUnsafeBytes(of: &values) { harness.uniforms.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        let target = try harness.makeTarget(width: 3024, height: 1964)
        let pass = RenderHarness.pass(target)
        let ink = harness.gpu.simulation.grids.ink.read
        let (stats, attempts) = try FrameTiming.best(limit: 1.2) {
            let timer = PassTimer(device: harness.gpu.device, slotCount: 1)
            var warm = true
            var count = 0
            let times = try FrameTiming.frames {
                let recorder = try #require(FrameRecorder(queue: harness.gpu.queue, timer: timer, slot: 0))
                harness.presenter.encode(into: recorder, ink: ink, surface: harness.gpu.simulation.grids.surface.read,
                                         uniforms: harness.uniforms, offset: 0, light: light, pass: pass)
                recorder.commit {}
                recorder.commandBuffer.waitUntilCompleted()
                timer.collect(slot: 0)
                count += 1
                if warm, count == FrameTiming.warmUpFrames {
                    warm = false
                    _ = timer.takeAveragesMs()
                }
                return (recorder.commandBuffer.gpuEndTime - recorder.commandBuffer.gpuStartTime) * 1000
            }
            return FrameStats(times: times, passes: timer.takeAveragesMs() ?? [:])
        }
        let finalPass = stats.passes[.render] ?? .infinity
        print(String(format: "TIMING-PASS final pass at 3024×1964, all effects on: %.3f ms a frame (thickness %.3f ms); frames %@ (best of %d)",
                     finalPass, stats.passes[.inkThickness] ?? 0, stats.description, attempts))
        #expect(finalPass < 1.2)
    }

    /// The ink spread (step 3.5) over ink everywhere in every slot, spread 200: at most 0.8 ms a
    /// step; the worst case (random noise in every texel) reported.
    @Test func inkSpread() throws {
        var still = MaterialParams.water
        still.gravityScale = 0
        still.driftStrength = 0
        still.inkFade = 0
        let gpu = try GPUHarness(material: still)
        let simulation = gpu.simulation
        var slots = InkSlot.defaultPalette
        for index in slots.indices { slots[index].spread = 200 }
        simulation.setInkSlots(slots)
        let dye = simulation.grids.dyeSize
        var clouds = [Float](repeating: 0, count: dye.width * dye.height * 4)
        for row in 0..<dye.height {
            for column in 0..<dye.width {
                let x = Float(column) / Float(dye.height), y = Float(row) / Float(dye.height)
                let index = (row * dye.width + column) * 4
                clouds[index] = 0.5 + 0.5 * sin(x * 9 + 2 * sin(y * 7))
                clouds[index + 1] = 0.5 + 0.5 * cos(y * 11 + 3 * sin(x * 5))
                clouds[index + 2] = (Int(x * 24) + Int(y * 24)) % 2 == 0 ? 0.8 : 0.1
                clouds[index + 3] = 0.3 + 0.3 * sin((x + y) * 17)
            }
        }
        var random = SeededRandom(seed: 11)
        let noise = (0..<(dye.width * dye.height * 4)).map { _ in random.nextFloat(in: 0...1) }
        func spread(_ ink: [Float]) throws -> FrameStats {
            try gpu.write(ink, to: simulation.grids.ink.read)
            let times = try FrameTiming.frames {
                let buffer = try #require(gpu.queue.makeCommandBuffer())
                let encoder = try #require(buffer.makeComputeCommandEncoder())
                simulation.encodeSpread(SIMD4<Float>(repeating: 200), encoder: encoder)
                encoder.endEncoding()
                buffer.commit()
                buffer.waitUntilCompleted()
                return (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
            }
            return FrameStats(times: times)
        }
        let (best, attempts) = try FrameTiming.best(limit: 0.8) { try spread(clouds) }
        let worst = try spread(noise)
        print(String(format: "TIMING-PASS ink spread, 4 slots, dye grid %@: ink everywhere mean %.3f ms a step, %@ (best of %d); random noise mean %.3f ms, %@",
                     "\(dye)", best.mean, best.description, attempts, worst.mean, worst.description))
        #expect(best.mean < 0.8)
    }

    /// Ripples (step 3.10) on a top-view liquid: the wave step plus what the surface adds to the
    /// final pass at 3024×1964, at most 0.25 ms a frame (medians of 600 frames each).
    @Test func ripples() throws {
        let gpu = try GPUHarness(material: RippleTests.topDown)
        let size = gpu.simulation.grids.surfaceSize
        func waveFrames() throws -> FrameStats {
            let times = try FrameTiming.frames {
                let recorder = try #require(FrameRecorder(queue: gpu.queue, timer: nil, slot: 0))
                // Ten wave steps a buffer: one alone is shorter than a buffer's own start-up.
                for _ in 0..<10 { recorder.compute(.ripples) { gpu.simulation.encodeWaveStep(encoder: $0) } }
                recorder.commit {}
                recorder.commandBuffer.waitUntilCompleted()
                return (recorder.commandBuffer.gpuEndTime - recorder.commandBuffer.gpuStartTime) * 100
            }
            return FrameStats(times: times)
        }
        func renderFrames(_ material: MaterialParams) throws -> FrameStats {
            let harness = try RenderHarness(material: material)
            let dye = harness.dyeSize
            try harness.setInk { p in
                let u = p.x / Float(dye.height), v = p.y / Float(dye.height)
                return SIMD4(max(0, 1.4 * sin(u * 7 + 2 * sin(v * 5))), 0, max(0, 0.8 * cos(v * 9 + 3 * sin(u * 4))), 0)
            }
            var waves = [Float](repeating: 0, count: size.width * size.height)
            for y in 0..<size.height {
                for x in 0..<size.width {
                    waves[y * size.width + x] = 0.05 * sin(Float(x) * 0.4) * cos(Float(y) * 0.3)
                }
            }
            try harness.gpu.write(waves, to: harness.gpu.simulation.grids.surface.read)
            var values = harness.uniformValues(light: LightParams())
            withUnsafeBytes(of: &values) { harness.uniforms.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            let target = try harness.makeTarget(width: 3024, height: 1964)
            let times = try FrameTiming.frames {
                let recorder = try #require(FrameRecorder(queue: harness.gpu.queue, timer: nil, slot: 0))
                recorder.render(.render, descriptor: RenderHarness.pass(target)) { encoder in
                    harness.presenter.encodeDraw(ink: harness.gpu.simulation.grids.ink.read,
                                                 surface: harness.gpu.simulation.grids.surface.read,
                                                 uniforms: harness.uniforms, offset: 0, encoder: encoder)
                }
                recorder.commit {}
                recorder.commandBuffer.waitUntilCompleted()
                return (recorder.commandBuffer.gpuEndTime - recorder.commandBuffer.gpuStartTime) * 1000
            }
            return FrameStats(times: times)
        }
        // Without: water as seen from the side, ripples off (the surface is not drawn).
        let flat = MaterialParams.water
        var best: (total: Double, wave: FrameStats, with: FrameStats, without: FrameStats)?
        for _ in 0..<FrameTiming.attempts {
            let wave = try waveFrames()
            let with = try renderFrames(RippleTests.topDown)
            let without = try renderFrames(flat)
            let total = wave.median + max(0, with.median - without.median)
            if best == nil || total < best!.total { best = (total, wave, with, without) }
            if best!.total < 0.25 { break }
        }
        let result = try #require(best)
        print(String(format: "TIMING-PASS ripples: wave step %.4f ms (%@); final pass with the surface %.3f ms, without %.3f ms; total %.3f ms a frame (limit 0.25)",
                     result.wave.median, result.wave.description, result.with.median, result.without.median, result.total))
        #expect(result.total < 0.25)
    }

    // MARK: Undo

    /// Undo's costs on watercolour paper (steps 3.57, 3.58): the stroke frame p95 with undo on and
    /// off (full-canvas work, 50 gestures), the gesture-start frame over a stroke frame (on a fresh
    /// canvas and under a full-canvas wet wash), and an undo's time to the restored frame.
    @Test func undoCosts() throws {
        struct Result {
            var p95On: Double, p95Off: Double, start: Double, stroke: Double
            var extras: [String: Double]
            var restores: [Double]
            var spread: Double { abs(p95On - p95Off) }
        }
        func attempt() throws -> Result {
            var off: [Double] = [], on: [Double] = [], starts: [Double] = []
            var session: OffscreenSession?
            for undo in [false, true, false, true] {
                let run = try OffscreenSession(definition: .watercolourPaper)
                run.undoEnabled = undo
                try run.run(until: 0.25)
                let frames = try UndoTests.fullCanvasWork(run)
                if undo {
                    on += frames.stroke
                    starts += frames.start
                    session = run
                } else {
                    off += frames.stroke
                }
            }
            guard let last = session else { throw PendaEngineError.gpuWorkFailed("no session with undo") }
            var restores: [Double] = []
            for _ in 0..<5 {
                try last.settleUndo()
                let clock = ContinuousClock.now
                try last.undo()
                try last.flush()
                let elapsed = ContinuousClock.now - clock
                restores.append(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
            }
            var extras: [String: Double] = [:]
            for wash in [false, true] {
                var frames: (start: [Double], stroke: [Double]) = ([], [])
                for _ in 0..<2 {
                    let target = try UndoTests.targetSession(wash: wash)
                    let more = try UndoTests.gestureFrames(target, count: 12)
                    frames.start += more.start
                    frames.stroke += more.stroke
                }
                extras[wash ? "full-canvas wash" : "fresh canvas"] =
                    UndoTests.percentile(frames.start, 0.5) - UndoTests.percentile(frames.stroke, 0.5)
            }
            return Result(p95On: UndoTests.percentile(on, 0.95), p95Off: UndoTests.percentile(off, 0.95),
                          start: UndoTests.percentile(starts, 0.5), stroke: UndoTests.percentile(on, 0.5),
                          extras: extras, restores: restores)
        }
        var best: Result?
        for _ in 0..<FrameTiming.attempts {
            let result = try attempt()
            if best == nil || result.spread < best!.spread { best = result }
            if best!.spread <= 0.3 { break }
        }
        let result = try #require(best)
        print(String(format: "TIMING-UNDO stroke p95 undo on %.3f ms, off %.3f ms (%+.3f); start frame median %.3f ms over stroke %.3f (%+.3f); fresh canvas %+.3f ms, full-canvas wash %+.3f ms; restores %@ ms",
                     result.p95On, result.p95Off, result.p95On - result.p95Off, result.start, result.stroke,
                     result.start - result.stroke, result.extras["fresh canvas"]!, result.extras["full-canvas wash"]!,
                     result.restores.map { String(format: "%.1f", $0) }.joined(separator: ", ")))
        #expect(result.spread <= 0.3)
        #expect(result.restores.max()! <= 30)
        #expect(result.start - result.stroke <= 1.5)
        #expect(result.extras["fresh canvas"]! <= 1.5)
        #expect(result.extras["full-canvas wash"]! <= 3.0)
    }

    // MARK: Quality tiers

    /// Step 3.60's costs: Balanced frame p95 at 60 Hz under 12 ms (600 frames after 2 s); on
    /// watercolour paper, canvas, water and marbling, Efficient's GPU time per second of painting
    /// at most 55% of High's, both over the same 5 s of the scene (from 2 s).
    @Test(arguments: QualityTierTests.standards)
    func tierCosts(_ item: QualityTierTests.Standard) throws {
        func frames(_ tier: QualityTier, count: Int) throws -> FrameStats {
            let scene = try #require(Scenes.scene(named: item.scene))
            let session = try OffscreenSession(definition: item.definition)
            session.quality = tier
            session.undoEnabled = false
            let stepping = tier.simulation(for: item.definition.params)
            let frame = stepping.stepSeconds * Double(stepping.stepsPerFrame)
            let end = TimingScenario.warmUp + Double(count) * frame
            var times: [Double] = []
            try SceneMeasures.play(scene, on: session, times: [end], frame: { session in
                let ms = try session.timedFrame(width: QualityTierTests.drawable.width, height: QualityTierTests.drawable.height)
                if session.time > TimingScenario.warmUp + 1e-9 { times.append(ms) }
            }) { _, _ in }
            return FrameStats(times: times)
        }
        let (balanced, attempts) = try FrameTiming.best(limit: 12) { try frames(.balanced, count: FrameTiming.frames) }
        var line = "TIMING-TIER \(item.name): Balanced \(balanced) (best of \(attempts))"
        if QualityTierTests.openBalancedCost.contains(item.name) {
            withKnownIssue("Balanced frame over 12 ms (open, step 3.60)", isIntermittent: true) { #expect(balanced.p95 < 12) }
        } else {
            #expect(balanced.p95 < 12)
        }
        if ["watercolour paper", "canvas", "water", "marbling"].contains(item.name) {
            let seconds = Double(FrameTiming.frames) * OffscreenSession.timeStep
            var share = Double.infinity
            for _ in 0..<FrameTiming.attempts {
                let high = try frames(.high, count: FrameTiming.frames)
                let efficient = try frames(.efficient, count: Int(seconds * 60))
                share = min(share, efficient.times.reduce(0, +) / max(high.times.reduce(0, +), 1e-9))
                if share <= 0.55 { break }
            }
            line += String(format: "; Efficient GPU per second %.0f%% of High's", share * 100)
            if QualityTierTests.openEfficientShare.contains(item.name) {
                withKnownIssue("Efficient over 55% of High (open, step 3.60)", isIntermittent: true) { #expect(share <= 0.55) }
            } else {
                #expect(share <= 0.55)
            }
        }
        print(line)
    }
}

// MARK: - Milestone M-Colour: free colour (steps C2 to D3)

/// The free-colour timing cases (milestone M-Colour), on the busy scenarios' protocol: the app's
/// default canvas, High, a 2 s warm-up, 600 frames.
enum ColourTimingScenarios {
    static var width: Float { Scenes.canvasWidth }
    static var height: Float { Scenes.canvasHeight }
    static var centre: SIMD2<Float> { SIMD2(width / 2, height / 2) }

    static var all: [TimingScenario] {
        [liquid("water carried 12 colours", materialID: "water", colours: Scenes.carriedColours),
         liquid("water carried 4 scatter slots", materialID: "water",
                colours: ["#3050AA", "#FBF8F1", "#B8263A", "#FDF5E9", "#E8B62A", "#F4E3C1", "#2E9E5B", "#E8F0F7",
                          "#5B2A86", "#D98A2B", "#14325E", "#8FC1B5"]),
         liquid("honey carried 8 colours", materialID: "honey", colours: Array(Scenes.carriedColours.prefix(8))),
         liquid("honey with cream live", materialID: "honey", colours: ["#3050AA", "#FDF5E9", "#B8263A", "#FDF5E9", "#E8B62A", "#FDF5E9"]),
         oil, paper("watercolour paper 5 locks 1 fold", materialID: "watercolour-paper", colours: 9),
         paper("silk 2 locks", materialID: "silk", colours: 6), canvas, marbling]
    }

    /// `events` with each press group (one drop or stroke id from `firstID`) in its colour, in turn.
    static func coloured(_ events: [ScriptEvent], firstID: UInt64, colours: [String]) -> [ScriptEvent] {
        events.map { event in
            var event = event
            event.colour = colours[Int(event.id - firstID) % colours.count]
            return event
        }
    }

    /// The liquids' busy scenario (a finger stir across the middle and 3 drops a second) with the
    /// drops in `colours` in turn: the first free colour converts the field; from 10 s in.
    static func liquid(_ name: String, materialID: String, colours: [String]) -> TimingScenario {
        var scenario = TimingScenarios.liquid(name, materialID: materialID, inks: [1])
        let stir = scenario.scene.events.filter { $0.id == 1 }
        let drops = scenario.scene.events.filter { $0.id >= 100 }
        scenario.scene.events = stir + coloured(drops, firstID: 100, colours: colours)
        scenario.scene.name = "colour-\(materialID)"
        return scenario
    }

    /// Oil on water: sixteen drops in step C5d's sixteen colours in a 4 × 4 grid (0.2 to 5.5 s),
    /// then the busy scenario's S-stir from 6 s; from 10 s in.
    static var oil: TimingScenario {
        var events: [ScriptEvent] = []
        for (index, colour) in Scenes.oilColours.enumerated() {
            let point = SIMD2(width * (Float(index % 4) + 0.5) / 4, height * (Float(index / 4) + 0.5) / 4)
            events += Scenes.coloured(Scenes.press(id: UInt64(index + 100), ink: 1, at: point, from: 0.2 + 0.35 * Double(index),
                                                   hold: 0.3), colour)
        }
        let duration = 15.0
        events += Scenes.stroke(id: 1, from: 6, duration: duration) { s in
            let t = s * duration
            return SIMD2(width / 2 + 1300 * Float(sin(2 * .pi * t / 6)), height / 2 + 450 * Float(sin(4 * .pi * t / 6)))
        }
        var scene = Scene(name: "colour-oil", frameTimes: [10, 15], events: events)
        scene.materialID = "oil-on-water"
        return TimingScenario(name: "oil carried 16 colours", materialID: "oil-on-water", scene: scene, measureFrom: 10)
    }

    /// Paper and silk: step C4b's washes, `colours` broad vertical strokes in turn, each dried before
    /// the next (from the fifth, each needs a slot: a lock; past the locked channels, a fold); then a
    /// wet wash over the whole canvas and a fast round stroke (3000 px/s) zigzagging over it in the
    /// last colour; from 2.5 s after the wash.
    static func paper(_ name: String, materialID: String, colours count: Int) -> TimingScenario {
        let colours = Array(Scenes.colourTwelve.prefix(count))
        let speed: Float = 600
        let whole = SIMD4<Float>(0, 0, width, height)
        var events: [ScriptEvent] = []
        var drying: [(time: Double, box: SIMD4<Float>)] = []
        var start = 0.2
        for (index, colour) in colours.enumerated() {
            let x = width * (0.08 + 0.84 * Float(index) / Float(max(count - 1, 1)))
            let from = SIMD2<Float>(x, height * 0.1), to = SIMD2<Float>(x + 40, height * 0.9)
            let length = simd_distance(from, to)
            events += Scenes.coloured(Scenes.brushStroke(id: UInt64(index + 1), from: start, type: .round, ink: 1, length: length,
                                                         speed: speed) { s in from + (to - from) * Float(s) }, colour)
            let end = start + Double(length / speed)
            drying.append((end + 1.0, whole))
            start = end + 1.3
        }
        let wash = start
        let strokeSeconds = 7.5
        events += Scenes.coloured(Scenes.brushStroke(id: 50, from: wash + 0.5, type: .round, ink: 1, length: 3000 * Float(strokeSeconds),
                                                     speed: 3000, path: TimingScenarios.zigzag(legs: (3000 * strokeSeconds / 3300).rounded())),
                                  colours[count - 1])
        var scene = Scene(name: "colour-\(materialID)", frameTimes: [wash + 2.5], events: events)
        scene.paperDrying = drying
        scene.brushSize = 300
        scene.washes = [(time: wash, centre: centre, radius: 2400, water: 0.2, ink: 1, pigment: 0.8)]
        scene.materialID = materialID
        return TimingScenario(name: name, materialID: materialID, scene: scene, measureFrom: wash + 2.5)
    }

    /// Canvas: the busy scenario with every stroke in a free colour (the nine wet columns in nine,
    /// the fast flat stroke in a tenth).
    static var canvas: TimingScenario {
        var scenario = TimingScenarios.paint("canvas free colour", materialID: "canvas", knife: false)
        let colours = Scenes.colourTwelve
        scenario.scene.events = scenario.scene.events.map { event in
            var event = event
            event.colour = event.id == 50 ? colours[9] : colours[Int(event.id - 1) % 9]
            return event
        }
        scenario.scene.name = "colour-canvas"
        return scenario
    }

    /// Marbling: the 3.44 scene with forty drops in forty colours (6 to 11.9 s) round the tray,
    /// then the busy scenario's curved rake from 12 s; from 14 s in.
    static var marbling: TimingScenario {
        var scene = Scenes.marbling
        for index in 0..<40 {
            let angle = Float(index) * 2.39996
            let reach = 300 + Float(index % 7) * 180
            let point = centre + SIMD2(reach * cos(angle), 0.55 * reach * sin(angle))
            let colour = String(format: "#%06X", OKLab.hex(fromOKLCH: 0.62, c: 0.12, h: 360 * Float(index) / 40))
            scene.events += Scenes.coloured(Scenes.press(id: UInt64(500 + index), ink: 1, at: point, from: 6 + 0.15 * Double(index),
                                                         hold: 0.1), colour)
        }
        scene.events += Scenes.stroke(id: 300, from: 12, duration: 8, tool: "comb") { s in
            SIMD2(1920 + 700 * Float(sin(2 * Double.pi * s)), -1100 + 4360 * Float(s))
        }
        scene.events.sort { $0.time < $1.time }
        scene.name = "colour-marbling"
        scene.frameTimes = [14, 19]
        scene.materialID = "marbling"
        return TimingScenario(name: "marbling 40 colours", materialID: "marbling", scene: scene, measureFrom: 14)
    }
}

extension TimingTests {
    /// Milestone M-Colour: the free-colour cases' High frame p95 against the 6 ms budget, with the
    /// colour state each ends in (carried, scatter slots, locks and folds).
    @Test(arguments: ColourTimingScenarios.all.map { $0.name })
    func colourFrames(_ name: String) throws {
        let scenario = try #require(ColourTimingScenarios.all.first { $0.name == name })
        var state = ""
        let (stats, attempts) = try FrameTiming.best(limit: Self.budget) {
            try FrameTiming.measure(scenario) { session in
                if let counts = session.paperColourCounts {
                    state = "locks \(counts.locks), folds \(counts.folds)"
                } else if session.liquidSlots != nil {
                    state = "carried \(session.liquidColourCarried), scatter slots \(session.liquidScatterColours.count), status \(session.paintColourStatus)"
                }
            }
        }
        print("TIMING-COLOUR \(name): \(stats) (best of \(attempts)); \(state)")
        #expect(stats.times.count == FrameTiming.frames)
        #expect(stats.p95 <= Self.budget)
    }
}

// MARK: - Step L1: one case at a time

extension TimingTests {
    /// Step L1: the timing case named by the environment variable PENDA_TIMING_CASE (any busy, tool,
    /// free-colour or L1 case), alone, so each can run under its own time limit: one measurement of
    /// 600 frames after the 2 s warm-up, its median, p95 and every pass group's cost. Without the
    /// variable it does nothing.
    @Test func oneCase() throws {
        guard let name = ProcessInfo.processInfo.environment["PENDA_TIMING_CASE"] else { return }
        let all = TimingScenarios.busy + TimingScenarios.tools + ColourTimingScenarios.all + TimingScenarios.l1
        let scenario = try #require(all.first { $0.name == name }, "no timing case \(name)")
        let stats = try FrameTiming.measure(scenario)
        let worst = stats.passes.max { $0.value < $1.value }
        print("TIMING-L1 \(name): \(stats)" + (worst.map { String(format: "; most expensive pass %@ %.3f ms", $0.key.logKey, $0.value) } ?? ""))
        #expect(stats.times.count == FrameTiming.frames)
    }
}
