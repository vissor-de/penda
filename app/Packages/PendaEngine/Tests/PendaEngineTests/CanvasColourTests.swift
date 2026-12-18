import Foundation
import simd
import Testing
@testable import PendaEngine

/// Step C2: free colour on canvas and linen. Each mark lays the colour active when it is laid;
/// paint already on the canvas keeps its colour; wet paint still mixes as pigment.
@Suite("CanvasColourTests", .serialized, .gpuHeavy)
struct CanvasColourTests {
    static let materials: [MaterialDefinition] = [.canvas, .linen]

    /// A broad flat brush, for wide horizontal strokes.
    static var broad: BrushSettings {
        var brush = BrushSettings.defaults(for: .flat)
        brush.size = 120
        return brush
    }

    /// The scripted strokes: three flat strokes, then a round one across them while wet.
    static func strokes(_ session: OffscreenSession, id: UInt64 = 1) throws {
        let paths: [(Tool, SIMD2<Float>, SIMD2<Float>)] = [
            (.brush(.flat), SIMD2(900, 700), SIMD2(2600, 760)),
            (.brush(.flat), SIMD2(900, 1000), SIMD2(2600, 1060)),
            (.brush(.flat), SIMD2(900, 1300), SIMD2(2600, 1360)),
            (.brush(.round), SIMD2(1200, 500), SIMD2(2200, 1500)),
        ]
        for (index, (tool, from, to)) in paths.enumerated() {
            UndoTests.gesture(session, id: id * 10 + UInt64(index), tool: tool, from: from, to: to, seconds: 0.4)
            try session.run(until: session.time + 0.6)
        }
    }

    /// The scripted strokes painted the old way (slot `slot`'s ink): state hashes from the slot
    /// path, which leaves each mark its slot's colour exactly as before step C2.
    static let pinned: [String: String] = [
        "canvas-0": "5fead2c695d18cd07dac09377e505ece6b92421013a727aefbaa558695ef6088",
        "canvas-1": "47dca074cc9ade74216676576d46d430fb3ab129975a072bece8b67231aa4c71",
        "canvas-2": "3886b1c677f68dd30f3414e8eadd66d814161b0a132e68a48b55b0696356610a",
        "canvas-3": "f68cc3fed41e9a6d987033679b2bad7f5a198f659fb712860c8c1afdda3a04cb",
        "linen-0": "97c1ba58ddf0aa576158f47eab779db5ceaf14baa10b2604abcb6647b40a3f90",
        "linen-1": "e5bb809c149fb8af4020fc7abc5dfcc5d83b932f29fc421d6adf9c0e7a6d8063",
        "linen-2": "1ba5efe4c6889385405fcaaef9124e29cb78aac288268dd4d84eee62cd1f0c2e",
        "linen-3": "95cd8ac015333a2bd7e5b3e8027622221afca0a45b495c9a9ea7f66657d8c7e7",
    ]

    // MARK: - Bit-identical

    /// A default pigment's own colour picked with setPaintColour paints exactly as its slot did.
    @Test(arguments: materials)
    func ownColoursAreBitIdentical(_ definition: MaterialDefinition) throws {
        for (slot, ink) in definition.inks.enumerated() {
            let old = try OffscreenSession(definition: definition)
            old.inkSlot = slot
            try Self.strokes(old)
            let oldHash = try old.stateHash()

            let new = try OffscreenSession(definition: definition)
            new.inkSlot = slot
            let colour = PaintColour(hex: ink.colorHex, materialID: definition.id)
            new.setPaintColour(colour)
            #expect(new.paintColour == colour)
            try Self.strokes(new)
            let newHash = try new.stateHash()
            print("C2-HASH \(definition.id) slot \(slot) \(colour.hexString): slots \(oldHash) · colour \(newHash)")
            #expect(newHash == oldHash, "\(definition.id) slot \(slot)")
            if let expected = Self.pinned["\(definition.id)-\(slot)"] {
                #expect(oldHash == expected, "\(definition.id) slot \(slot) moved from its pinned hash")
            }
        }
    }

    // MARK: - Many colours

    static let eight: [UInt32] = [0x3050AA, 0xB8263A, 0xE8B62A, 0x2E9E5B, 0x5B2A86, 0xD98A2B, 0x14325E, 0xF1EEE6]

    /// sRGB 0...255 per channel of a linear Display P3 colour.
    static func srgb(_ linear: SIMD3<Float>) -> SIMD3<Int> {
        let hex = LinearColor.srgbHex(linearDisplayP3: linear)
        return SIMD3(Int(hex >> 16 & 0xFF), Int(hex >> 8 & 0xFF), Int(hex & 0xFF))
    }

    /// The paint's colour (linear Display P3) averaged over the painted cells of a 9 × 9 cell patch
    /// round a canvas point.
    static func colour(at point: SIMD2<Float>, in session: OffscreenSession) throws -> SIMD3<Float> {
        let colours = try #require(try session.paintColours())
        let fields = try #require(try session.paintFields())
        let scale = Float(fields.width) / Float(session.canvasSize.width)
        let cx = Int(point.x * scale), cy = Int(point.y * scale)
        var sum = SIMD3<Float>.zero
        var count: Float = 0
        for y in (cy - 4)...(cy + 4) {
            for x in (cx - 4)...(cx + 4) where fields.thickness[y * fields.width + x] > 0 {
                sum += colours[y * fields.width + x]
                count += 1
            }
        }
        return sum / max(count, 1)
    }

    /// Eight strokes in eight free colours, apart: each shows its colour as the shader lays it on
    /// the bare ground (the first stamp's share of the ground is total / (total + min(h, skin))
    /// with h = 0: the paint covers, and paint alone keeps its exact colour through the K-M mix).
    @Test(arguments: materials)
    func eightColours(_ definition: MaterialDefinition) throws {
        let session = try OffscreenSession(definition: definition)
        session.brush = Self.broad
        let ground = PigmentMix.colour(hex: definition.params.paint!.canvasColourHex)
        var centres: [SIMD2<Float>] = []
        for (index, hex) in Self.eight.enumerated() {
            session.setPaintColour(PaintColour(hex: hex, materialID: definition.id))
            let y = Float(260 + index * 230)
            UndoTests.gesture(session, id: UInt64(100 + index), tool: .brush(.flat), from: SIMD2(900, y), to: SIMD2(2900, y),
                              seconds: 0.4)
            try session.run(until: session.time + 0.6)
            centres.append(SIMD2(1900, y))
        }
        for (hex, centre) in zip(Self.eight, centres) {
            let picked = PigmentMix.colour(hex: hex)
            let share: Float = 1 // bare ground: h = 0
            let expected = Self.srgb(simd_mix(ground, picked, SIMD3(repeating: share)))
            let measured = Self.srgb(try Self.colour(at: centre, in: session))
            print("C2-EIGHT \(definition.id) #\(String(format: "%06X", hex)): measured \(measured) expected \(expected)")
            #expect(simd_reduce_max(simd_abs(measured &- expected)) <= 3, "\(definition.id) #\(String(format: "%06X", hex))")
        }
    }

    // MARK: - The palette knife (step FX1)

    /// The knife lays the chosen colour, as the brushes do, not its slot's ink (slot 0, titanium
    /// white, painted white before).
    @Test(arguments: materials)
    func knifeLaysTheChosenColour(_ definition: MaterialDefinition) throws {
        let session = try OffscreenSession(definition: definition)
        session.inkSlot = 0
        var knife = BrushSettings.defaults(for: .knife)
        knife.size = 160
        session.brush = knife
        let blue: UInt32 = 0x3050AA
        session.setPaintColour(PaintColour(hex: blue, materialID: definition.id))
        UndoTests.gesture(session, id: 900, tool: .brush(.knife), from: SIMD2(900, 1000), to: SIMD2(2900, 1000), seconds: 0.5)
        try session.run(until: session.time + 0.7)
        let measured = Self.srgb(try Self.colour(at: SIMD2(1900, 1000), in: session))
        let expected = Self.srgb(PigmentMix.colour(hex: blue))
        print("FX1-KNIFE \(definition.id): measured \(measured) chosen \(expected)")
        #expect(simd_reduce_max(simd_abs(measured &- expected)) <= 6, "\(definition.id): the knife lays the chosen colour")
    }

    // MARK: - No recolouring

    @Test(arguments: materials)
    func paintedColourNeverChanges(_ definition: MaterialDefinition) throws {
        let session = try OffscreenSession(definition: definition)
        session.setPaintColour(PaintColour(hex: 0x3050AA, materialID: definition.id))
        UndoTests.gesture(session, id: 1, tool: .brush(.flat), from: SIMD2(900, 1000), to: SIMD2(2600, 1000), seconds: 0.4)
        try session.run(until: session.time + 0.6)
        let fields = try #require(try session.paintFields())
        let before = try #require(try session.paintColours())
        session.setPaintColour(PaintColour(hex: 0xB8263A, materialID: definition.id))
        for _ in 0..<60 { try session.stepFrame() }
        let after = try #require(try session.paintColours())
        let painted = fields.thickness.indices.filter { fields.thickness[$0] > 0 }
        #expect(painted.count > 1000)
        let changed = painted.filter { before[$0] != after[$0] }.count
        print("C2-RECOLOUR \(definition.id): \(painted.count) painted cells, \(changed) changed")
        #expect(changed == 0)
    }

    // MARK: - Mixing

    @Test(arguments: materials)
    func wetPaintMixesFreeColours(_ definition: MaterialDefinition) throws {
        let session = try OffscreenSession(definition: definition)
        session.setPaintColour(PaintColour(hex: 0x3050AA, materialID: definition.id))
        UndoTests.gesture(session, id: 1, tool: .brush(.flat), from: SIMD2(900, 1000), to: SIMD2(2900, 1000), seconds: 0.4)
        try session.run(until: session.time + 0.3)
        session.setPaintColour(PaintColour(hex: 0xE8B62A, materialID: definition.id))
        UndoTests.gesture(session, id: 2, tool: .brush(.flat), from: SIMD2(1900, 600), to: SIMD2(1900, 1400), seconds: 0.4)
        try session.run(until: session.time + 0.6)
        let overlap = try Self.colour(at: SIMD2(1900, 1000), in: session)
        let rgb = Self.srgb(overlap)
        print("C2-MIX \(definition.id): overlap \(rgb)")
        #expect(rgb.y > rgb.z, "\(definition.id): \(rgb)")
    }

    // MARK: - Undo, save and load

    /// Undo puts the painted colour back and leaves the active colour as it is.
    @Test func undoKeepsTheActiveColour() throws {
        let session = try OffscreenSession(definition: .canvas)
        try session.run(until: 0.25)
        let blank = try #require(try session.paintColours())
        let blue = PaintColour(hex: 0x3050AA, materialID: "canvas")
        let red = PaintColour(hex: 0xB8263A, materialID: "canvas")
        session.setPaintColour(blue)
        UndoTests.gesture(session, id: 1, tool: .brush(.flat), from: SIMD2(900, 1000), to: SIMD2(2600, 1000), seconds: 0.4)
        try session.run(until: session.time + 0.6)
        session.setPaintColour(red)
        #expect(try session.undo() != nil)
        #expect(session.paintColour == red)
        #expect(try session.paintColours() == blank)
    }

    @Test(arguments: materials)
    func activeColourSavesAndLoads(_ definition: MaterialDefinition) throws {
        let colour = PaintColour(hex: 0x2E9E5B, materialID: definition.id)
        let session = try OffscreenSession(definition: definition)
        session.setPaintColour(colour)
        UndoTests.gesture(session, id: 1, tool: .brush(.flat), from: SIMD2(900, 1000), to: SIMD2(2600, 1000), seconds: 0.4)
        try session.run(until: session.time + 0.6)
        let snapshot = try ArtworkSnapshot(data: try session.captureArtwork().data())
        #expect(snapshot.paintColour == colour)

        let opened = try OffscreenSession(definition: definition)
        #expect(opened.paintColour == PaintColour.defaultColour(for: definition.id))
        try opened.restoreArtwork(snapshot)
        #expect(opened.paintColour == colour)
        #expect(try opened.paintColours() == session.paintColours())

        // An older file, saved before step C2: no colour in it, so the material's default.
        var host = try JSONDecoder().decode(HostFileState.self, from: snapshot.header.host)
        host.paintColour = nil
        var header = snapshot.header
        header.host = try JSONEncoder().encode(host)
        #expect(!String(decoding: header.host, as: UTF8.self).contains("paintColour"))
        let old = ArtworkSnapshot(header: header, bytes: snapshot.bytes)
        #expect(old.paintColour == nil)
        let reopened = try OffscreenSession(definition: definition)
        reopened.setPaintColour(PaintColour(hex: 0xB8263A, materialID: definition.id))
        try reopened.restoreArtwork(old)
        #expect(reopened.paintColour == PaintColour.defaultColour(for: definition.id))
    }
}
