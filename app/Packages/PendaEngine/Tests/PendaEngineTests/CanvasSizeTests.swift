import Foundation
import Testing
@testable import PendaEngine
import PendaScenes

/// Step 4.4: canvas sizes. Portrait, square and a custom size on every material: a short scene
/// stays finite, keeps what it must within the material's own limit, and a step costs at most the
/// landscape step scaled by pixel area, plus 10 %.
@Suite("Canvas sizes", .serialized, .gpuHeavy)
struct CanvasSizeTests {
    /// The sizes checked besides landscape, with names.
    static let sizes: [(name: String, size: GridSize)] = [
        ("portrait", CanvasSize.portrait), ("square", CanvasSize.square), ("custom", GridSize(width: 3200, height: 2400)),
    ]

    /// The rules: sides 1024...4096 px, at most the landscape canvas's 8 294 400 px.
    @Test func sizeRules() {
        #expect(CanvasSize.isValid(width: 3840, height: 2160))
        #expect(CanvasSize.isValid(width: 2160, height: 3840))
        #expect(CanvasSize.isValid(width: 2880, height: 2880))
        #expect(CanvasSize.isValid(width: 1024, height: 1024))
        #expect(CanvasSize.isValid(width: 4096, height: 2025))
        #expect(!CanvasSize.isValid(width: 4096, height: 2026), "over 8.3 MP")
        #expect(!CanvasSize.isValid(width: 1023, height: 2000))
        #expect(!CanvasSize.isValid(width: 4097, height: 1024))
        #expect(!CanvasSize.isValid(width: 2881, height: 2880))
        #expect(CanvasSize.problem(side: 6000) == .tooLong && CanvasSize.problem(side: 800) == .tooShort)
        let a4 = CanvasSize.largest(aspect: 210, 297)
        #expect(CanvasSize.isValid(width: a4.width, height: a4.height))
        #expect(!CanvasSize.isValid(width: a4.width + 1, height: a4.height + 1))
    }

    /// Grids scale with the canvas at the cell size the landscape canvas has; landscape keeps its
    /// grids exactly.
    @Test func gridsScaleWithTheCanvas() {
        #expect(FluidGrids.simShortSide(for: CanvasSize.landscape) == 384)
        #expect(FluidGrids.dyeShortSide(for: CanvasSize.landscape) == 1536)
        #expect(FluidGrids.simShortSide(for: CanvasSize.portrait) == 384)
        #expect(FluidGrids.simShortSide(for: CanvasSize.square) == 512)
        #expect(FluidGrids.dyeShortSide(for: CanvasSize.square) == 2048)
        let portrait = FluidGrids.size(canvas: CanvasSize.portrait, shortSide: 1536)
        #expect(portrait.width == 1536 && portrait.height == 2731)
    }

    /// The gesture paths of the undo cases, placed on `size` at the same share of the canvas.
    static func play(_ session: OffscreenSession, _ tools: [(Tool, Int)], size: GridSize) throws {
        let scale = SIMD2(Float(size.width) / Float(CanvasSize.landscape.width),
                          Float(size.height) / Float(CanvasSize.landscape.height))
        let paths: [(SIMD2<Float>, SIMD2<Float>)] = [
            (SIMD2(1500, 900), SIMD2(2100, 1000)), (SIMD2(1800, 700), SIMD2(1900, 1400)), (SIMD2(1300, 1200), SIMD2(2300, 1250)),
        ]
        for (index, (tool, slot)) in tools.enumerated() {
            session.inkSlot = slot
            let from = paths[index].0 * scale, to = paths[index].1 * scale
            UndoTests.gesture(session, id: UInt64(index + 1), tool: tool, from: from, to: tool == .dropper ? from : to)
            try session.run(until: session.time + 0.6)
        }
    }

    /// The app's drawable the frame costs are measured for (a 3024 × 1964 view, as the timing tests).
    static let drawable = (width: 3024, height: 1964)

    /// The case's gestures on `size`: what is kept after them and a second later, and whether every
    /// field and the picture are finite. Leaves the session mid-scene for timing.
    static func played(_ item: UndoTests.Case, size: GridSize) throws -> (session: OffscreenSession, kept: (Double, Double), finite: Bool) {
        let session = try OffscreenSession(definition: item.definition, canvas: size)
        session.undoEnabled = false
        try session.run(until: 0.25)
        try play(session, item.tools, size: size)
        let before = try QualityTierTests.kept(session)
        try session.run(until: session.time + 0.5)
        let after = try QualityTierTests.kept(session)
        var finite = before.isFinite && after.isFinite
        if let fields = try session.surfaceFields() {
            finite = finite && fields.water.allSatisfy(\.isFinite) && fields.pigment.allSatisfy(\.isFinite)
        }
        if let paint = try session.paintFields() {
            finite = finite && paint.thickness.allSatisfy(\.isFinite)
        }
        if session.marbling == nil, session.surface == nil, session.paint == nil {
            let ink = try session.inkTotal()
            finite = finite && ink.density.allSatisfy(\.isFinite)
        }
        let picture = try session.render(width: size.width / 4, height: size.height / 4)
        finite = finite && picture.allSatisfy { Float(Float16(bitPattern: $0)).isFinite }
        return (session, (before, after), finite)
    }

    @Test(arguments: UndoTests.cases)
    func everySizeWorks(_ item: UndoTests.Case) throws {
        let limit = QualityTierTests.keptLimit(QualityTierTests.Standard(name: item.name, definition: item.definition, scene: ""))
        let all = [("landscape", CanvasSize.landscape)] + Self.sizes
        var sessions: [OffscreenSession] = []
        for (name, size) in all {
            let run = try Self.played(item, size: size)
            #expect(run.finite, "\(item.name) \(name): a field or the picture is not finite")
            let change = abs(run.kept.1 - run.kept.0) / max(abs(run.kept.0), 1e-9)
            #expect(change <= limit, "\(item.name) \(name): kept \(run.kept.0) → \(run.kept.1), \(change) over \(limit)")
            sessions.append(run.session)
        }
        // Frame costs: the sizes in turn, frame by frame, so clock changes fall on all of them alike.
        var costs = Array(repeating: [Double](), count: all.count)
        for round in 0..<150 {
            for index in sessions.indices {
                let ms = try sessions[index].timedFrame(width: Self.drawable.width, height: Self.drawable.height)
                if round >= 30 { costs[index].append(ms) }
            }
        }
        let medians = costs.map { $0.sorted()[$0.count / 2] }
        var line = String(format: "CANVAS-SIZES %@: landscape %.2f ms", item.name, medians[0])
        for index in 1..<all.count {
            let size = all[index].1
            let area = Double(size.width * size.height) / Double(CanvasSize.maximumPixels)
            let budget = medians[0] * area * 1.1
            line += String(format: " · %@ %@ %.2f ms (budget %.2f)", all[index].0, "\(size.width)×\(size.height)", medians[index], budget)
            #expect(medians[index] <= budget, "\(item.name) \(all[index].0): \(medians[index]) ms over \(budget) ms")
        }
        print(line)
    }
}
