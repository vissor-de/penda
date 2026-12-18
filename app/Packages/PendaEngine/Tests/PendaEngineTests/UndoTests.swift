import Foundation
import Metal
import Testing
@testable import PendaEngine

/// Undo and redo (step 3.57): snapshots of the active simulation's whole state.
@Suite("Undo", .serialized, .gpuHeavy)
struct UndoTests {
    /// A gesture: `tool` touching down at `from`, moving to `to` over `seconds`, then lifting.
    static func gesture(_ session: OffscreenSession, id: UInt64, tool: Tool, from: SIMD2<Float>, to: SIMD2<Float>,
                        seconds: Double = 0.25, slot: Int = 0) {
        let start = session.time + OffscreenSession.timeStep / 2
        let samples = max(1, Int(seconds * 120))
        let velocity = (to - from) / Float(seconds)
        for index in 0...samples {
            let share = Float(index) / Float(samples)
            session.push(.update(Contact(id: id, position: from + (to - from) * share, velocity: velocity, touching: true,
                                         pressure: 0.8, tool: tool, source: .pencil,
                                         timestamp: start + Double(index) / 120)))
        }
        let end = start + Double(samples) / 120 + 1.0 / 240
        session.push(.update(Contact(id: id, position: to, velocity: .zero, touching: false, pressure: 0, tool: tool,
                                     source: .pencil, timestamp: end)))
        session.push(.ended(id: id, timestamp: end))
    }

    struct Case: CustomStringConvertible, Sendable {
        let name: String
        let definition: MaterialDefinition
        /// Three different gestures, with ink slots.
        let tools: [(Tool, Int)]
        var description: String { name }
    }

    static let cases: [Case] = [
        Case(name: "water", definition: .water, tools: [(.dropper, 0), (.finger, 0), (.brush(.round), 1)]),
        Case(name: "honey", definition: .honey, tools: [(.dropper, 0), (.finger, 0), (.brush(.round), 1)]),
        // Ink in water has no material file of its own (milk in tea is its preset; the medium is
        // water): water with drops of three inks, then a drag through them.
        Case(name: "ink in water", definition: .water, tools: [(.dropper, 1), (.dropper, 2), (.finger, 0)]),
        Case(name: "milk in tea", definition: .milkInTea, tools: [(.dropper, 0), (.finger, 0), (.brush(.round), 0)]),
        Case(name: "oil on water", definition: .oilOnWater, tools: [(.dropper, 0), (.finger, 0), (.dropper, 1)]),
        Case(name: "marbling", definition: .marbling, tools: [(.dropper, 0), (.finger, 0), (.comb, 0)]),
        Case(name: "suminagashi", definition: .suminagashi, tools: [(.dropper, 0), (.dropper, 3), (.finger, 0)]),
        Case(name: "watercolour paper", definition: .watercolourPaper, tools: [(.brush(.round), 0), (.pencil, 0), (.blot, 0)]),
        Case(name: "rice paper", definition: .ricePaper, tools: [(.brush(.mop), 1), (.pen, 0), (.pencil, 0)]),
        Case(name: "silk", definition: .silk, tools: [(.resist, 0), (.brush(.round), 2), (.pen, 0)]),
        Case(name: "canvas", definition: .canvas, tools: [(.brush(.flat), 0), (.brush(.knife), 1), (.brush(.round), 2)]),
        Case(name: "linen", definition: .linen, tools: [(.brush(.round), 1), (.brush(.knife), 0), (.brush(.fan), 2)]),
    ]

    /// Runs the case's three gestures, each followed by simulation time.
    static func play(_ session: OffscreenSession, _ tools: [(Tool, Int)]) throws {
        let paths: [(SIMD2<Float>, SIMD2<Float>)] = [
            (SIMD2(1500, 900), SIMD2(2100, 1000)),
            (SIMD2(1800, 700), SIMD2(1900, 1400)),
            (SIMD2(1300, 1200), SIMD2(2300, 1250)),
        ]
        for (index, (tool, slot)) in tools.enumerated() {
            session.inkSlot = slot
            let (from, to) = paths[index]
            gesture(session, id: UInt64(index + 1), tool: tool, from: tool == .dropper ? from : from,
                    to: tool == .dropper ? from : to)
            try session.run(until: session.time + 0.6)
        }
    }

    /// Target A: three gestures undone give back the state before the first, exactly; redone,
    /// the state when the first undo was pressed.
    @Test(arguments: cases)
    func undoRestoresExactly(_ item: Case) throws {
        let session = try OffscreenSession(definition: item.definition)
        try session.run(until: 0.25)
        let before = try session.stateHash()
        try Self.play(session, item.tools)
        #expect(session.undoCount == 3)
        let names = item.tools.reversed().map { GestureName.of($0.0, material: item.definition.params) }
        let atUndo = try session.stateHash()
        for name in names {
            #expect(try session.undo() == name)
        }
        #expect(try session.undo() == nil)
        let undone = try session.stateHash()
        for name in names.reversed() {
            #expect(try session.redo() == name)
        }
        #expect(try session.redo() == nil)
        let redone = try session.stateHash()
        print("UNDO \(item.name): before \(before.prefix(16)) undone \(undone.prefix(16)) | at undo \(atUndo.prefix(16)) redone \(redone.prefix(16)) | state \(session.stateLength) B")
        #expect(undone == before)
        #expect(redone == atUndo)
    }

    /// A new gesture after undo clears redo: redo then does nothing; and a restored state runs on
    /// exactly as the original did.
    @Test func redoAndBranching() throws {
        let session = try OffscreenSession(definition: .watercolourPaper)
        try session.run(until: 0.25)
        Self.gesture(session, id: 1, tool: .brush(.round), from: SIMD2(1500, 900), to: SIMD2(2100, 1000))
        try session.run(until: session.time + 0.5)
        let before = try session.stateHash()
        try session.run(until: session.time + 0.5)
        let later = try session.stateHash()
        // The second stroke, undone, then the same half second again: the same state as without it.
        Self.gesture(session, id: 2, tool: .brush(.flat), from: SIMD2(1700, 600), to: SIMD2(1800, 1300))
        try session.run(until: session.time + 0.4)
        #expect(try session.undo() == "Brush Stroke")
        #expect(try session.stateHash() == later)
        #expect(session.redoCount == 1)
        // Undo of the first stroke too, then a new gesture: redo is gone.
        #expect(try session.undo() == "Brush Stroke")
        Self.gesture(session, id: 3, tool: .pencil, from: SIMD2(1200, 1200), to: SIMD2(1600, 1300))
        try session.run(until: session.time + 0.3)
        #expect(session.redoCount == 0)
        let branched = try session.stateHash()
        #expect(try session.redo() == nil)
        #expect(try session.stateHash() == branched)
        #expect(try session.undo() == "Pencil Stroke")
        #expect(before != branched)
    }
}

extension UndoTests {
    /// 50 mop strokes over the whole canvas, each followed by simulation time; every step's GPU
    /// time, the gesture-start steps apart.
    static func fullCanvasWork(_ session: OffscreenSession) throws -> (start: [Double], stroke: [Double]) {
        var strokeFrames: [Double] = []
        var startFrames: [Double] = []
        for index in 0..<50 {
            let row = Float(index / 5), column = Float(index % 5)
            let from = SIMD2<Float>(200 + column * 700, 150 + row * 200)
            session.inkSlot = index % 4
            Self.gesture(session, id: UInt64(index + 1), tool: .brush(.mop), from: from, to: from + SIMD2(650, 60), seconds: 0.2)
            let end = session.time + 0.35
            var first = true
            while session.time + OffscreenSession.timeStep / 2 < end {
                let cost = try session.timedStep()
                if first { startFrames.append(cost) } else { strokeFrames.append(cost) }
                first = false
            }
        }
        return (startFrames, strokeFrames)
    }

    /// Step 3.58, target A: `count` round-brush strokes, each followed by 0.35 s; the start
    /// frames' and stroke frames' GPU times, and the bytes each start frame's capture copied.
    static func gestureFrames(_ session: OffscreenSession, count: Int) throws
        -> (start: [Double], stroke: [Double], copied: [Int]) {
        var result: (start: [Double], stroke: [Double], copied: [Int]) = ([], [], [])
        for index in 0..<count {
            let from = SIMD2<Float>(400 + Float(index % 6) * 520, 500 + Float(index / 6) * 500)
            session.inkSlot = index % 3
            Self.gesture(session, id: UInt64(500 + index), tool: .brush(.round), from: from, to: from + SIMD2(380, 90), seconds: 0.2)
            let end = session.time + 0.35
            var first = true
            while session.time + OffscreenSession.timeStep / 2 < end {
                let cost = try session.timedStep()
                if first {
                    result.start.append(cost)
                    result.copied.append(session.lastCaptureBytes ?? 0)
                } else {
                    result.stroke.append(cost)
                }
                first = false
            }
        }
        return result
    }

    /// A fresh watercolour-paper canvas, or one under a full-canvas wet wash (half a second on).
    static func targetSession(wash: Bool) throws -> OffscreenSession {
        let session = try OffscreenSession(definition: .watercolourPaper)
        try session.run(until: 0.25)
        if wash {
            try session.placeWater(at: SIMD2(1920, 1080), radius: 1.05, water: 0.2, slot: 0, pigment: 1)
            try session.run(until: session.time + 0.5)
        }
        return session
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
    }

    /// 50 steps of full-canvas work on watercolour paper stay within 1.5 GB (stored and staging),
    /// and a lower limit drops the oldest steps (after a new gesture, which clears the redo states).
    /// Undo's frame costs are measured in the timing suite (`TimingTests.undoCosts`, step 3.61).
    @Test func undoMemory() throws {
        let session = try OffscreenSession(definition: .watercolourPaper)
        try session.run(until: 0.25)
        _ = try Self.fullCanvasWork(session)
        try session.settleUndo()
        #expect(session.undoCount == 50)
        let stored = session.undoBytes
        let perStep = Double(stored) / Double(session.undoCount)
        let staging = session.undoStagingBytes
        #expect(stored + staging <= 1_500_000_000)
        print("UNDO-B steps 50 stored \(stored) B, per step \(Int(perStep)) B, staging \(staging) B, raw state \(session.stateLength) B")
        try session.undo()
        try session.flush()
        Self.gesture(session, id: 99, tool: .brush(.round), from: SIMD2(1000, 1000), to: SIMD2(1400, 1100))
        try session.run(until: session.time + 0.4)
        #expect(session.redoCount == 0)
        session.undoLimits = (50, Int(perStep * 10))
        try session.settleUndo()
        #expect(session.undoBytes <= Int(perStep * 10))
        print("UNDO-B with a limit of \(Int(perStep * 10)) B: \(session.undoCount) steps, \(session.undoBytes) B")
    }

    /// Step 3.58: every lean capture (only what changed since the last one, on the papers) holds
    /// the same bytes as a full copy, through the case's gestures, undos, redos and a new gesture;
    /// and the resources made once with the canvas (the paper, its fibres, the canvas weave) never
    /// change.
    @Test(arguments: cases)
    func leanCapturesMatchFullCopies(_ item: Case) throws {
        let session = try OffscreenSession(definition: item.definition)
        session.verifyLeanCaptures = true
        try session.run(until: 0.25)
        let immutable = try session.immutableHashes()
        try Self.play(session, item.tools)
        try session.settleUndo()
        try session.undo()
        try session.run(until: session.time + 0.3)
        try session.settleUndo()
        try session.undo()
        try session.settleUndo()
        try session.redo()
        try session.run(until: session.time + 0.3)
        try session.settleUndo()
        Self.gesture(session, id: 77, tool: item.tools[0].0, from: SIMD2(900, 500), to: SIMD2(1300, 700))
        try session.run(until: session.time + 0.6)
        try session.settleUndo()
        let checks = session.leanCaptureChecks
        let after = try session.immutableHashes()
        print("UNDO-LEAN \(item.name): \(checks.captures) lean captures checked, differing \(checks.mismatches); immutable \(immutable.keys.sorted()) unchanged \(immutable == after)")
        #expect(checks.mismatches.isEmpty)
        #expect(immutable == after)
        if item.definition.params.isSurface {
            #expect(checks.captures >= 4)
        }
    }

    /// Bytes one undo step takes per material after the case's three gestures (compressed), and
    /// the bytes a capture copies.
    @Test(arguments: cases)
    func bytesPerStep(_ item: Case) throws {
        let session = try OffscreenSession(definition: item.definition)
        try session.run(until: 0.25)
        try Self.play(session, item.tools)
        try session.settleUndo()
        // Step 3.58: what a capture copies; on the papers only what changed since the last one
        // (the case's third gesture's capture).
        let copied = session.lastCaptureBytes.map { "\($0) B (changed only)" } ?? "\(session.stateLength) B (all)"
        print("UNDO-BYTES \(item.name): \(session.undoBytes / max(session.undoCount, 1)) B per step, raw \(session.stateLength) B, copied at a capture \(copied)")
    }

    /// A restored state runs on exactly as the original: two sessions with the same history, one
    /// with an extra gesture undone, reach the same state. The surface's running total of what
    /// brushes laid is summed by unordered float atomics, so it differs in its last bits from run
    /// to run (the determinism probe, step 3.57); it alone is left out of this comparison.
    @Test(arguments: [MaterialDefinition.watercolourPaper, .water, .marbling, .canvas])
    func restoredStateContinuesExactly(_ definition: MaterialDefinition) throws {
        func session(extra: Bool) throws -> String {
            let session = try OffscreenSession(definition: definition)
            try session.run(until: 0.25)
            let tools: [Tool] = definition.params.isSurface || definition.params.isPaint ? [.brush(.round), .brush(.flat)] : [.dropper, .finger]
            Self.gesture(session, id: 1, tool: tools[0], from: SIMD2(1500, 900), to: SIMD2(2100, 1000))
            try session.run(until: 1.0)
            if extra {
                let before = session.time
                Self.gesture(session, id: 2, tool: tools[1], from: SIMD2(1700, 600), to: SIMD2(1800, 1300))
                try session.run(until: 1.4)
                try session.undo()
                #expect(session.time == before)
            }
            try session.run(until: 2.0)
            return try session.stateHash(skipping: ["SurfaceSimulation.brushLaidBuffer"])
        }
        let plain = try session(extra: false)
        let again = try session(extra: false)
        let undone = try session(extra: true)
        print("UNDO-CONT \(definition.id): plain \(plain.prefix(16)) again \(again.prefix(16)) undone \(undone.prefix(16))")
        #expect(plain == again)
        #expect(undone == plain)
    }
}
