import Foundation
@testable import PendaEngine
import PendaScenes
import Testing

/// Step 4.3: the tool panels' settings (ToolOptions). Defaults are the old constants (the scenes'
/// hashes are pinned below from the engine before 4.3); each setting moves the result the way its
/// control says.
@MainActor
struct ToolOptionsTests {
    static let canvas = GridSize(width: 3840, height: 2160)
    static let library = MaterialLibrary()

    /// Full state hashes from the engine before 4.3 (step 4.2 code), default settings: a scene for
    /// each tool the new settings touch.
    static let pinned: [(scene: String, hash: String)] = PinnedHashes.scenes

    @Test(arguments: PinnedHashes.scenes.map(\.scene))
    func defaultsKeepSceneHashes(_ name: String) throws {
        let scene = try #require(Scenes.scene(named: name))
        let end = min(scene.frameTimes.max() ?? 8, 8)
        let session = try OffscreenSession(definition: Self.library.material(id: scene.materialID))
        session.options = ToolOptions()
        try SceneMeasures.play(scene, on: session, times: [end]) { _, _ in }
        // Step RP2: a pinned scene's picture settled before its hash (only marbling owes any).
        #expect(try session.settleForPin())
        let expected = try #require(PinnedHashes.scenes.first { $0.scene == name }?.hash)
        #expect(try session.stateHash() == expected, "\(name)")
    }

    @Test func defaultsAreTheOldConstants() {
        let options = ToolOptions()
        #expect(options.pourRate == 1 && options.brushSoftness == 1)
        #expect(options.knifePressure == 1 && options.knifePickup)
        #expect(options.penWidth == 1 && options.penInkFlow == 1 && options.penPressureGamma == 1.4 && options.penBleed == 1)
        #expect(options.resistWidth == 3 && options.resistSmoothing == 0 && options.resistColour == .clear)
        #expect(!options.closesResistShapes && !options.combAlternate)
        #expect(PenModel.width(pressure: 0.5, speed: 0) == PenModel.width(pressure: 0.5, speed: 0, options: options))
    }

    // MARK: Contact processor helpers

    static func contact(_ position: SIMD2<Float>, tool: Tool, time: Double, touching: Bool = true,
                        velocity: SIMD2<Float> = SIMD2(2400, 0), pressure: Float = 1, source: ContactSource = .mouse) -> ContactEvent {
        .update(Contact(id: 1, position: position, velocity: velocity, touching: touching, pressure: pressure, tool: tool,
                        source: source, timestamp: time))
    }

    /// `points` touched in order 1/120 s apart, then lifted; every splat and stamp laid.
    static func run(_ points: [SIMD2<Float>], tool: Tool, material: MaterialParams, options: ToolOptions,
                    brush: BrushSettings = .defaults(for: .round), source: ContactSource = .mouse, pressure: Float = 1)
        -> (splats: [Splat], stamps: [BrushStamp]) {
        var processor = ContactProcessor(canvas: canvas, simSize: GridSize(width: 512, height: 288), material: material)
        processor.options = options
        processor.brush = brush
        var events = points.enumerated().map { contact($1, tool: tool, time: Double($0) / 120, pressure: pressure, source: source) }
        let end = Double(points.count) / 120
        events.append(contact(points.last!, tool: tool, time: end, touching: false))
        events.append(.ended(id: 1, timestamp: end))
        let output = processor.process(events, steps: 1, frameStart: 0, frameEnd: end + 0.01, inkSlot: 1, dt: 1.0 / 120)
        return (output.splatsPerStep.flatMap { $0 }, output.stampsPerStep.flatMap { $0 })
    }

    static func line(from: SIMD2<Float>, to: SIMD2<Float>, count: Int = 40) -> [SIMD2<Float>] {
        (0...count).map { from + (to - from) * Float($0) / Float(count) }
    }

    // MARK: Dropper

    /// Flow: a held drop grows faster at a higher pour rate.
    @Test func pourRateGrowsTheDrop() {
        func radius(_ rate: Float) -> Float {
            var processor = ContactProcessor(canvas: Self.canvas, simSize: GridSize(width: 512, height: 288), material: .water)
            processor.options.pourRate = rate
            var output: ContactProcessor.FrameOutput?
            let start = Self.contact(SIMD2(1900, 1000), tool: .dropper, time: 0, velocity: .zero)
            output = processor.process([start], steps: 60, frameStart: 0, frameEnd: 0.5, inkSlot: 0, dt: 1.0 / 120)
            return output!.splatsPerStep.last!.last { $0.kind == Splat.Kind.inkDisc.rawValue }!.radius
        }
        #expect(radius(2) > radius(1) * 1.1)
        #expect(radius(0.5) < radius(1))
    }

    /// Ink weight and Sinks/Floats: a floating ink (negative weight) rises; a sinking one falls.
    @Test func inkWeightSinksOrFloats() throws {
        func centreY(_ weight: Float) throws -> Float {
            let session = try OffscreenSession(definition: Self.library.material(id: "water"))
            session.inkSlot = 0
            session.inkWeight = weight
            try session.placeInk(at: SIMD2(1920, 1080), radius: 0.03, slot: 0, density: 1)
            try session.run(until: 2)
            return try #require(try session.inkCentre(slot: 0)).position.y
        }
        let sinking = try centreY(2), floating = try centreY(-2)
        #expect(floating < 1080 && sinking > 1080, "floating \(floating), sinking \(sinking)")
    }

    // MARK: Brush on liquids

    /// Softness: the trail's falloff is wider; the ink it lays is the same.
    @Test func softnessWidensTheTrail() {
        let points = Self.line(from: SIMD2(1000, 1000), to: SIMD2(1500, 1000))
        func ink(_ softness: Float) -> (radius: Float, total: Float) {
            var options = ToolOptions()
            options.brushSoftness = softness
            let splats = Self.run(points, tool: .brush(.round), material: .water, options: options).splats
                .filter { $0.kind == Splat.Kind.ink.rawValue }
            // A Gaussian of 1/e radius r holds π r² × its peak.
            return (splats[0].radius, splats.reduce(0) { $0 + $1.value[1] * $1.radius * $1.radius })
        }
        let soft = ink(2), hard = ink(1)
        #expect(abs(soft.radius / hard.radius - 2) < 1e-4)
        #expect(abs(soft.total / hard.total - 2) < 0.05, "ink per length stays: density falls as the trail widens")
    }

    // MARK: Palette knife

    /// Pressure: pressed harder, the blade lays a thinner plane.
    @Test func knifePressureThinsThePlane() {
        let canvasParams = Self.library.material(id: "canvas").params
        let points = Self.line(from: SIMD2(1000, 1000), to: SIMD2(1400, 1000))
        func level(_ pressure: Float) -> Float {
            var options = ToolOptions()
            options.knifePressure = pressure
            let stamps = Self.run(points, tool: .brush(.knife), material: canvasParams, options: options,
                                  brush: .defaults(for: .knife)).stamps.filter { $0.knife == 1 }
            return stamps.map(\.water).reduce(0, +) / Float(stamps.count)
        }
        #expect(level(4) < level(1) * 0.8)
        #expect(level(0.25) > level(1))
    }

    /// Pick up wet paint: off, the blade lifts none of the wet paint it crosses.
    @Test func knifePickupOff() throws {
        func lifted(_ pickup: Bool) throws -> Float {
            let session = try OffscreenSession(definition: Self.library.material(id: "canvas"))
            try session.run(until: 0.1)
            UndoTests.gesture(session, id: 1, tool: .brush(.round), from: SIMD2(1500, 1000), to: SIMD2(2300, 1000))
            try session.run(until: session.time + 0.5)
            var options = ToolOptions()
            options.knifePickup = pickup
            session.options = options
            session.brush = .defaults(for: .knife)
            UndoTests.gesture(session, id: 2, tool: .brush(.knife), from: SIMD2(1900, 800), to: SIMD2(1900, 1300))
            try session.run(until: session.time + 0.5)
            try session.flush()
            return try #require(session.paint).pickupTotals.lifted
        }
        let on = try lifted(true), off = try lifted(false)
        #expect(on > 0)
        #expect(off == 0)
    }

    // MARK: Pen

    static let paper = MaterialParams.watercolourPaper

    static func penStroke(_ options: ToolOptions, pressure: Float = 0.5) -> [BrushStamp] {
        Self.run(Self.line(from: SIMD2(1000, 1000), to: SIMD2(1300, 1000), count: 60), tool: .pen, material: paper,
                 options: options, source: .pencil, pressure: pressure).stamps
    }

    /// Width: a wider nib at a higher width.
    @Test func penWidthWidens() {
        var wide = ToolOptions()
        wide.penWidth = 2
        #expect(PenModel.width(pressure: 0.5, speed: 0, options: wide) == 2 * PenModel.width(pressure: 0.5, speed: 0))
        let normal = Self.penStroke(ToolOptions()), wider = Self.penStroke(wide)
        #expect(wider[10].radius > normal[10].radius * 1.5)
    }

    /// Ink flow: more ink per length, and the reservoir runs dry sooner.
    @Test func penInkFlowLaysMore() {
        var more = ToolOptions()
        more.penInkFlow = 2
        let normal = Self.penStroke(ToolOptions()), heavy = Self.penStroke(more)
        #expect(heavy[10].concentration > normal[10].concentration * 1.5)
        // The reservoir (each line stamp keeps the load it was laid with) runs down faster.
        #expect(heavy[40].load < normal[40].load)
    }

    /// Pressure: a lower gamma reaches a wide line at a lighter touch.
    @Test func penPressureCurve() {
        var light = ToolOptions()
        light.penPressureGamma = 0.5
        #expect(PenModel.width(pressure: 0.3, speed: 0, options: light) > PenModel.width(pressure: 0.3, speed: 0) * 1.5)
        #expect(PenModel.width(pressure: 1, speed: 0, options: light) == PenModel.width(pressure: 1, speed: 0))
    }

    /// Bleed when wet: more water with the same pigment.
    @Test func penBleedCarriesMoreWater() {
        var wet = ToolOptions()
        wet.penBleed = 3
        let normal = Self.penStroke(ToolOptions())[10], bleeding = Self.penStroke(wet)[10]
        #expect(abs(bleeding.water / normal.water - 3) < 1e-4)
        #expect(abs(bleeding.water * bleeding.concentration - normal.water * normal.concentration) < 1e-4 * normal.water * normal.concentration)
    }

    // MARK: Resist line

    static let silk = MaterialParams.silk

    static func resist(_ points: [SIMD2<Float>], _ options: ToolOptions) -> [Splat] {
        Self.run(points, tool: .resist, material: silk, options: options).splats.filter { $0.kind == Splat.Kind.resist.rawValue }
    }

    /// Width: the line's discs follow the width.
    @Test func resistWidth() {
        var wide = ToolOptions()
        wide.resistWidth = 9
        let points = Self.line(from: SIMD2(1000, 1000), to: SIMD2(1100, 1000))
        #expect(abs(Self.resist(points, wide)[0].radius / Self.resist(points, ToolOptions())[0].radius - 3) < 1e-4)
    }

    /// Smoothing: a shaky hand's zigzag comes out flatter.
    @Test func resistSmoothing() {
        let zigzag = (0...60).map { SIMD2<Float>(1000 + Float($0) * 5, 1000 + ($0 % 2 == 0 ? 6 : -6)) }
        func spread(_ smoothing: Float) -> Float {
            var options = ToolOptions()
            options.resistSmoothing = smoothing
            let ys = Self.resist(zigzag, options).dropFirst(40).map { $0.position.y * 2160 }
            return (ys.max() ?? 0) - (ys.min() ?? 0)
        }
        #expect(spread(0.7) < spread(0) * 0.6, "smoothed \(spread(0.7)), raw \(spread(0))")
    }

    /// Closed shapes: a square ending 20 px from its start is closed, with no gap.
    @Test func resistClosesShapes() {
        let start = SIMD2<Float>(1000, 1000)
        let square = Self.line(from: start, to: SIMD2(1300, 1000)) + Self.line(from: SIMD2(1300, 1000), to: SIMD2(1300, 1300))
            + Self.line(from: SIMD2(1300, 1300), to: SIMD2(1000, 1300)) + Self.line(from: SIMD2(1000, 1300), to: SIMD2(1000, 1020))
        let gap = SIMD2<Float>(1000, 1010)
        func covers(_ options: ToolOptions) -> Bool {
            Self.resist(square, options).contains { distance($0.position * SIMD2(3840, 2160), gap) < 1 }
        }
        var closing = ToolOptions()
        closing.closesResistShapes = true
        #expect(!covers(ToolOptions()))
        #expect(covers(closing))
        // A line ending far from its start stays open.
        let open = Self.line(from: start, to: SIMD2(1300, 1000), count: 60)
        #expect(Self.resist(open, closing).count == Self.resist(open, ToolOptions()).count)
    }

    /// Line colour: gold or black gutta changes the picture; clear keeps it.
    @Test func resistColour() throws {
        func picture(_ colour: ResistColour) throws -> [UInt16] {
            let session = try OffscreenSession(definition: Self.library.material(id: "silk"))
            var options = ToolOptions()
            options.resistColour = colour
            session.options = options
            try session.run(until: 0.1)
            UndoTests.gesture(session, id: 1, tool: .resist, from: SIMD2(1500, 1000), to: SIMD2(2300, 1000))
            try session.run(until: session.time + 0.4)
            return try session.render(width: 960, height: 540)
        }
        let clear = try picture(.clear), gold = try picture(.gold), black = try picture(.black)
        #expect(clear != gold && gold != black)
        // On the line (y 1000 of 2160 → row 250), gold is warmer than clear: more red than blue.
        let row = 250, x = 475
        let index = (row * 960 + x) * 4
        let goldRed = Float(Float16(bitPattern: gold[index])), goldBlue = Float(Float16(bitPattern: gold[index + 2]))
        #expect(goldRed > goldBlue)
    }

    // MARK: Comb

    /// Alternate: an alternating rake pull is its own kind of operation and moves the paint
    /// differently; areas are kept.
    @Test func combAlternates() throws {
        func picture(_ alternate: Bool) throws -> [UInt8] {
            let session = try OffscreenSession(definition: Self.library.material(id: "marbling"))
            var options = ToolOptions()
            options.combAlternate = alternate
            session.options = options
            for (index, x) in [1400, 1900, 2400].enumerated() {
                UndoTests.gesture(session, id: UInt64(index + 1), tool: .dropper, from: SIMD2(Float(x), 1080), to: SIMD2(Float(x), 1080))
                try session.run(until: session.time + 0.5)
            }
            UndoTests.gesture(session, id: 9, tool: .comb, from: SIMD2(1200, 600), to: SIMD2(2600, 600))
            try session.run(until: session.time + 1)
            return try #require(try session.marblingPicture()).first
        }
        #expect(try picture(true) != picture(false))
    }

    /// Pattern presets: each adds its pulls (chevron 2, nonpareil 2, bouquet 3, free none) as one
    /// undo step, and undo takes them all back.
    @Test(arguments: [(MarblingPattern.free, 0), (.chevron, 2), (.nonpareil, 2), (.bouquet, 3)])
    func patternPulls(_ pattern: MarblingPattern, _ pulls: Int) throws {
        let session = try OffscreenSession(definition: Self.library.material(id: "marbling"))
        UndoTests.gesture(session, id: 1, tool: .dropper, from: SIMD2(1900, 1080), to: SIMD2(1900, 1080))
        try session.run(until: session.time + 0.5)
        let marbling = try #require(session.marbling)
        let before = marbling.operationCount, steps = session.undoCount
        let hashBefore = try session.stateHash()
        try session.applyPattern(pattern)
        #expect(marbling.operationCount - before == pulls)
        #expect(session.undoCount - steps == (pulls > 0 ? 1 : 0))
        if pulls > 0 {
            #expect(try session.undo() == pattern.gestureName)
            #expect(try session.stateHash() == hashBefore)
        }
    }
}
