import Foundation
import simd
import Testing
@testable import PendaEngine

/// Step C3: free colour in marbling and suminagashi. Each drop takes an entry of the artwork's
/// colour table (the palette first, then every colour picked, 255 at most); paint already in the
/// bath keeps its entry, and entries never change colour.
@Suite("MarblingColourTests", .serialized, .gpuHeavy)
struct MarblingColourTests {
    static let twelve: [UInt32] = [0x3050AA, 0xB8263A, 0xE8B62A, 0x2E9E5B, 0x5B2A86, 0xD98A2B, 0x14325E, 0xF1EEE6,
                                   0x8FC1B5, 0xC0315E, 0x6B4B3A, 0x00A3A3]

    /// A dropper press held `hold` seconds at `point`.
    static func drop(_ session: OffscreenSession, id: UInt64, at point: SIMD2<Float>, hold: Double = 0.3) {
        UndoTests.gesture(session, id: id, tool: .dropper, from: point, to: point, seconds: hold)
    }

    /// The twelve drops in a loose 4 × 3 grid, each picked as a free colour; settled.
    static func twelveDrops(_ session: OffscreenSession, materialID: String) throws -> [SIMD2<Float>] {
        var centres: [SIMD2<Float>] = []
        for (index, hex) in twelve.enumerated() {
            session.setPaintColour(PaintColour(hex: hex, materialID: materialID))
            let centre = SIMD2<Float>(700 + Float(index % 4) * 820, 500 + Float(index / 4) * 580)
            try session.placeInk(at: centre, radius: 0.06, slot: 0, density: 1)
            centres.append(centre)
        }
        try session.run(until: session.time + 2)
        return centres
    }

    /// The live picture's colour index at canvas point `p`.
    static func index(at p: SIMD2<Float>, in session: OffscreenSession) throws -> Int {
        let picture = try #require(try session.marblingPicture())
        let scale = Float(picture.width) / Float(session.canvasSize.width)
        return Int(picture.first[Int(p.y * scale) * picture.width + Int(p.x * scale)])
    }

    // MARK: - Bit-identical

    /// The same scripted drops by slot and by picking each palette colour give the same hash.
    @Test(arguments: [MaterialDefinition.marbling, .suminagashi])
    func paletteColoursAreBitIdentical(_ definition: MaterialDefinition) throws {
        let palette = try #require(definition.params.marbling?.palette)
        func play(picking: Bool) throws -> String {
            let session = try OffscreenSession(definition: definition)
            for (slot, hex) in palette.enumerated() where hex != MarblingParams.clear {
                session.inkSlot = slot
                if picking { session.setPaintColour(PaintColour(hex: hex, materialID: definition.id)) }
                Self.drop(session, id: UInt64(slot + 1), at: SIMD2(800 + Float(slot) * 400, 900 + Float(slot % 2) * 300))
                try session.run(until: session.time + 0.6)
            }
            UndoTests.gesture(session, id: 50, tool: .finger, from: SIMD2(600, 1000), to: SIMD2(3200, 1100))
            try session.run(until: session.time + 1)
            #expect(session.marblingPalette == palette)
            return try session.stateHash()
        }
        let bySlot = try play(picking: false)
        let byColour = try play(picking: true)
        print("C3-HASH \(definition.id): slots \(bySlot) · colours \(byColour)")
        #expect(bySlot == byColour)
    }

    // MARK: - Many colours

    /// Twelve free colours, apart: each drop's centre holds its own entry, and draws as the
    /// presenter's maths says (the colour lit by the tray's overhead reflection and the film's
    /// sheen; grain off; the dither is under a step).
    @Test func twelveColoursDrawTrue() throws {
        let definition = MaterialDefinition.marbling
        let session = try OffscreenSession(definition: definition)
        let centres = try Self.twelveDrops(session, materialID: definition.id)
        let table = session.marblingPalette
        #expect(table.count == definition.params.marbling!.palette.count + 12)

        var light = session.material.light
        light.grain = 0
        let width = session.canvasSize.width / 2, height = session.canvasSize.height / 2
        let pixels = try session.render(width: width, height: height, light: light)
        let sheen = definition.params.marbling!.sheen
        let canvas = SIMD2<Float>(Float(session.canvasSize.width), Float(session.canvasSize.height))
        for (hex, centre) in zip(Self.twelve, centres) {
            let index = try Self.index(at: centre, in: session)
            #expect(index > 0 && table[index - 1] == hex, "#\(String(format: "%06X", hex)): index \(index)")
            // marblingFragment: colour × (1 + sheen × reflection × 8) + reflection.
            let x = Int(centre.x) / 2, y = Int(centre.y) / 2
            let px = (SIMD2<Float>(Float(x), Float(y)) + 0.5) / SIMD2(Float(width), Float(height)) * canvas
            let lamp = (px - canvas * SIMD2(0.42, 0.3)) / Float(session.canvasSize.shortSide)
            let reflection = InkPresenter.trayReflection * exp(-simd_dot(lamp, lamp) * 1.2)
            let linear = LinearColor.linearDisplayP3(hex: hex)
            let expected = simd_clamp(linear * (1 + sheen * reflection * 8) + reflection, .zero, SIMD3(repeating: 1))
            let k = (y * width + x) * 4
            let drawn = SIMD3(Float(halfBits: pixels[k]), Float(halfBits: pixels[k + 1]), Float(halfBits: pixels[k + 2]))
            let a = CanvasColourTests.srgb(drawn), b = CanvasColourTests.srgb(expected)
            print("C3-TWELVE #\(String(format: "%06X", hex)): drawn \(a) expected \(b)")
            #expect(simd_reduce_max(simd_abs(a &- b)) <= 2, "#\(String(format: "%06X", hex))")
        }
    }

    // MARK: - No recolouring, reuse, cap

    @Test func paintInTheBathKeepsItsColour() throws {
        let session = try OffscreenSession(definition: .marbling)
        session.setPaintColour(PaintColour(hex: 0x3050AA, materialID: "marbling"))
        Self.drop(session, id: 1, at: SIMD2(1300, 1080))
        try session.run(until: session.time + 1)
        let blue = try Self.index(at: SIMD2(1300, 1080), in: session)
        session.setPaintColour(PaintColour(hex: 0xB8263A, materialID: "marbling"))
        Self.drop(session, id: 2, at: SIMD2(2500, 1080))
        try session.run(until: session.time + 1)
        UndoTests.gesture(session, id: 3, tool: .comb, from: SIMD2(400, 1080), to: SIMD2(3400, 1080), seconds: 0.6)
        try session.run(until: session.time + 1.5)
        let table = session.marblingPalette
        #expect(blue > 0 && table[blue - 1] == 0x3050AA)
        let picture = try #require(try session.marblingPicture())
        let blueTexels = picture.first.filter { Int($0) == blue }.count
        print("C3-RECOLOUR: entry \(blue) still #3050AA, \(blueTexels) texels after the comb")
        #expect(blueTexels > 1000)
    }

    @Test func aColourPickedTwiceIsOneEntry() throws {
        let session = try OffscreenSession(definition: .marbling)
        let before = session.marblingPalette.count
        session.setPaintColour(PaintColour(hex: 0x8FC1B5, materialID: "marbling"))
        Self.drop(session, id: 1, at: SIMD2(1200, 1000))
        try session.run(until: session.time + 0.6)
        Self.drop(session, id: 2, at: SIMD2(2600, 1000))
        try session.run(until: session.time + 0.6)
        #expect(session.marblingPalette.count == before + 1)
        #expect(try Self.index(at: SIMD2(1200, 1000), in: session) == Self.index(at: SIMD2(2600, 1000), in: session))
    }

    @Test func theTableHoldsAt255() throws {
        let session = try OffscreenSession(definition: .marbling)
        for n in 0..<300 {
            // 300 distinct colours.
            let hex = UInt32((n * 0x2F5A3 + 0x10305) & 0xFF_FFFF)
            session.setPaintColour(PaintColour(hex: hex, materialID: "marbling"))
            let centre = SIMD2<Float>(200 + Float(n % 20) * 170, 150 + Float(n / 20) * 125)
            try session.placeInk(at: centre, radius: 0.012, slot: 0, density: 1)
            if n % 20 == 19 { try session.run(until: session.time + 0.5) }
        }
        try session.run(until: session.time + 1)
        let table = session.marblingPalette
        #expect(table.count == MarblingSimulation.tableCapacity)
        let picture = try #require(try session.marblingPicture())
        let highest = Int(max(picture.first.max() ?? 0, picture.second.max() ?? 0))
        print("C3-CAP: \(table.count) entries, highest index in the picture \(highest)")
        #expect(highest <= table.count)
    }

    // MARK: - Undo, save and load

    @Test func undoRestoresTheTable() throws {
        let session = try OffscreenSession(definition: .marbling)
        try session.run(until: 0.25)
        let palette = session.marblingPalette
        session.setPaintColour(PaintColour(hex: 0x00A3A3, materialID: "marbling"))
        Self.drop(session, id: 1, at: SIMD2(1500, 1000))
        try session.run(until: session.time + 0.6)
        #expect(session.marblingPalette == palette + [0x00A3A3])
        #expect(try session.undo() != nil)
        #expect(session.marblingPalette == palette)
        #expect(try session.redo() != nil)
        #expect(session.marblingPalette == palette + [0x00A3A3])
    }

    @Test(arguments: [MaterialDefinition.marbling, .suminagashi])
    func theTableSavesAndLoads(_ definition: MaterialDefinition) throws {
        let session = try OffscreenSession(definition: definition)
        let palette = session.marblingPalette
        for (n, hex) in Self.twelve.prefix(3).enumerated() {
            session.setPaintColour(PaintColour(hex: hex, materialID: definition.id))
            Self.drop(session, id: UInt64(n + 1), at: SIMD2(1000 + Float(n) * 800, 1000))
            try session.run(until: session.time + 0.6)
        }
        let snapshot = try ArtworkSnapshot(data: try session.captureArtwork().data())
        let opened = try OffscreenSession(definition: definition)
        try opened.restoreArtwork(snapshot)
        #expect(opened.marblingPalette == palette + Array(Self.twelve.prefix(3)))
        #expect(try opened.stateHash() == session.stateHash())

        // An older file, saved before step C3: no table in it, so the palette only.
        var carrier = try #require(try JSONSerialization.jsonObject(with: snapshot.header.carrier) as? [String: Any])
        #expect(carrier["colourTable"] != nil)
        carrier.removeValue(forKey: "colourTable")
        var header = snapshot.header
        header.carrier = try JSONSerialization.data(withJSONObject: carrier)
        let old = try OffscreenSession(definition: definition)
        try old.restoreArtwork(ArtworkSnapshot(header: header, bytes: snapshot.bytes))
        #expect(old.marblingPalette == palette)
    }

    // MARK: - Export

    /// An SVG outline of the twelve colours names every one of them.
    @Test func svgOutlineHasEveryColour() throws {
        let definition = MaterialDefinition.marbling
        let session = try OffscreenSession(definition: definition)
        _ = try Self.twelveDrops(session, materialID: definition.id)
        let inks = definition.params.marbling!.palette.enumerated().map { ExportInk(name: "Paint \($0.offset + 1)", colorHex: $0.element) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("penda-c3-\(getpid()).svg")
        defer { try? FileManager.default.removeItem(at: url) }
        var settings = VectorSettings()
        settings.mode = .outline
        try session.exportVectors(settings, inks: inks, title: "Twelve", to: url, control: ExportControl())
        let svg = try String(contentsOf: url, encoding: .utf8).uppercased()
        let missing = Self.twelve.filter { !svg.contains(String(format: "#%06X", $0)) }
        print("C3-SVG: \(svg.count) characters, missing \(missing.map { String(format: "#%06X", $0) })")
        #expect(missing.isEmpty)
    }
}
