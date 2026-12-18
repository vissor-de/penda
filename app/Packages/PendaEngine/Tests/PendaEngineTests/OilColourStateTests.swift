import CoreGraphics
import Foundation
import ImageIO
import PendaScenes
import simd
import Testing
@testable import PendaEngine

/// Step C5e: oil on water's carried colour (rgb = Σ K φ, a = φ) undoes, saves and separates, by
/// step D3's paths: the conversion is its own undo step ("Carry Colour"), snapshots and files keep
/// the mode, the field, oil's balance totals and the colour state, and separations quantise each
/// cell's colour per unit of oil (rgb/φ) to the artwork's colour table.
@Suite("OilColourStateTests", .serialized, .gpuHeavy)
struct OilColourStateTests {
    static let definition = MaterialDefinition.oilOnWater

    /// The sixteen colours (Scenes.oilColours, the c5d-oil-colours scene's), none an oil's own.
    static var sixteen: [UInt32] { OilColourTests.hueColours() }

    static func session() throws -> OffscreenSession {
        let session = try OffscreenSession(definition: definition)
        try session.run(until: 0.1)
        return session
    }

    static func pick(_ session: OffscreenSession, _ hex: UInt32) {
        session.setPaintColour(PaintColour(hex: hex, materialID: definition.id))
    }

    /// Two oils of the material's own, a free colour picked (the conversion), five more drops.
    /// Returns the forward pictures and each step's mode and name.
    static func play(_ session: OffscreenSession, record: Bool) throws
        -> (pictures: [UInt64], carried: [Bool], names: [String], converted: [UInt16]) {
        let slots = try CarriedInkTests.slots(session)
        var pictures = record ? [try CarriedInkStateTests.pictureHash(session)] : []
        var carried = [false], names: [String] = []
        let own = definition.inks.prefix(2).map { $0.colorHex & 0xFF_FFFF }
        for (index, hex) in own.enumerated() {
            pick(session, hex)
            try LiquidColourTests.drop(session, id: UInt64(index + 1), at: CarriedInkStateTests.point(session, index), settle: 0.4)
            if record { pictures.append(try CarriedInkStateTests.pictureHash(session)) }
            carried.append(slots.carried)
            names.append(session.undoName ?? "")
        }
        let free = sixteen
        pick(session, free[0])
        try session.flush()
        let converted = try session.liquidFields().ink
        if record { pictures.append(try CarriedInkStateTests.pictureHash(session)) }
        carried.append(slots.carried)
        names.append(session.undoName ?? "")
        for index in 0..<5 {
            pick(session, free[index + 1])
            try LiquidColourTests.drop(session, id: UInt64(index + 10), at: CarriedInkStateTests.point(session, index + 2), settle: 0.4)
            if record { pictures.append(try CarriedInkStateTests.pictureHash(session)) }
            carried.append(slots.carried)
            names.append(session.undoName ?? "")
        }
        return (pictures, carried, names, converted)
    }

    // MARK: - Undo

    /// Undo to the start and redo to the end: every picture byte-identical to the one recorded
    /// going forward, the conversion its own step, the mode following the steps. After the
    /// conversion is undone the pick waits: the field converts again only at the next stroke.
    @Test func undoAcrossTheConversion() throws {
        let session = try Self.session()
        let slots = try CarriedInkTests.slots(session)
        let forward = try Self.play(session, record: true)
        #expect(session.undoCount == 8)
        #expect(forward.names[2] == FluidSimulation.carryStepName)
        #expect(forward.carried == [false, false, false] + [Bool](repeating: true, count: 6))

        var back = 0
        for step in stride(from: 7, through: 0, by: -1) {
            #expect(try session.undo() == forward.names[step])
            if try CarriedInkStateTests.pictureHash(session) == forward.pictures[step] { back += 1 }
            #expect(slots.carried == forward.carried[step], "undo to \(step)")
        }
        var again = 0
        for step in 1...8 {
            _ = try session.redo()
            if try CarriedInkStateTests.pictureHash(session) == forward.pictures[step] { again += 1 }
            #expect(slots.carried == forward.carried[step], "redo to \(step)")
            if step == 3 { #expect(try session.liquidFields().ink == forward.converted, "redo of Carry Colour") }
        }
        print("C5E-UNDO \(back) of 8 pictures identical going back, \(again) of 8 going forward; steps \(forward.names)")
        #expect(back == 8)
        #expect(again == 8)

        // Undo the conversion, then wait: nothing converts while idle; the next stroke converts.
        for _ in 0..<5 { _ = try session.undo() }
        #expect(session.undoName == FluidSimulation.carryStepName)
        _ = try session.undo()
        try session.run(until: session.time + 0.2)
        #expect(!slots.carried, "no conversion while idle after the undo")
        try LiquidColourTests.drop(session, id: 90, at: CarriedInkStateTests.point(session, 12), settle: 0.1)
        #expect(slots.fieldCarried, "the next stroke converts")
    }

    /// Ten undo-to-start and redo-to-end cycles across the conversion leave oil's per-channel
    /// balance totals (both buffers) exactly as a straight run's, and the field with them.
    @Test func balanceHoldsAcrossUndo() throws {
        let cycled = try Self.session(), straight = try Self.session()
        _ = try Self.play(cycled, record: false)
        _ = try Self.play(straight, record: false)
        for _ in 0..<10 {
            while try cycled.undo() != nil {}
            while try cycled.redo() != nil {}
        }
        let balance = try cycled.inkBalanceValues(), expected = try straight.inkBalanceValues()
        print("C5E-BALANCE after 10 cycles: \(balance[0].prefix(8)) vs straight \(expected[0].prefix(8))")
        #expect(balance == expected)
        #expect(try cycled.liquidFields().ink == straight.liquidFields().ink)
        // Two seconds on: the balance holds the same totals on both.
        try cycled.run(until: cycled.time + 2)
        try straight.run(until: straight.time + 2)
        #expect(try cycled.inkBalanceValues() == straight.inkBalanceValues())
        #expect(try cycled.stateHash() == straight.stateHash())
    }

    // MARK: - Files

    /// Sixteen colours of carried oil: reopened, the state hashes and renders as saved, and the
    /// next drop gives what it gives without saving.
    @Test func saveAndReopen() throws {
        let original = try Self.session()
        for (index, hex) in Self.sixteen.enumerated() {
            Self.pick(original, hex)
            try LiquidColourTests.drop(original, id: UInt64(index + 1), at: CarriedInkStateTests.point(original, index), settle: 0.1)
        }
        try original.run(until: original.time + 0.5)
        let slots = try CarriedInkTests.slots(original)
        #expect(slots.fieldCarried && original.oilCarried)
        #expect(slots.colourTable.map(\.hex) == Self.sixteen)
        let hash = try original.stateHash()
        let picture = try CarriedInkStateTests.pictureHash(original)
        let file = try original.captureArtwork().data()

        let reopened = try OffscreenSession(definition: Self.definition)
        try reopened.restoreArtwork(try ArtworkSnapshot(data: file))
        #expect(reopened.oilCarried)
        #expect(try CarriedInkTests.slots(reopened).colourTable == slots.colourTable)
        #expect(try reopened.stateHash() == hash, "state hash after reopening")
        #expect(try CarriedInkStateTests.pictureHash(reopened) == picture, "picture after reopening")
        #expect(try reopened.inkBalanceValues() == original.inkBalanceValues())

        for session in [original, reopened] {
            try LiquidColourTests.drop(session, id: 40, at: SIMD2(Float(session.canvasSize.width) / 2, Float(session.canvasSize.height) / 2),
                                       settle: 1)
        }
        let state = try original.stateHash() == reopened.stateHash()
        let pictures = try CarriedInkStateTests.pictureHash(original) == CarriedInkStateTests.pictureHash(reopened)
        print("C5E-FILE \(file.count) bytes; table \(slots.colourTable.count) colours; next drop state same \(state), picture same \(pictures)")
        #expect(state)
        #expect(pictures)
    }

    /// A file from before step C5d (oil in slots: no colour state) opens in slots with the picture
    /// it was saved with, into a fresh session and into one carrying colour.
    @Test func oldFileOpensInSlots() throws {
        let session = try Self.session()
        for slot in 0..<3 {
            session.inkSlot = slot
            try LiquidColourTests.drop(session, id: UInt64(slot + 1), at: CarriedInkStateTests.point(session, slot), settle: 0.3)
        }
        let recorded = try CarriedInkStateTests.pictureHash(session)
        let saved = try session.captureArtwork()
        var carrier = try #require(JSONSerialization.jsonObject(with: saved.header.carrier) as? [String: Any])
        carrier["colour"] = nil
        carrier["scatterRead"] = nil
        var header = saved.header
        header.carrier = try JSONSerialization.data(withJSONObject: carrier)
        let old = try ArtworkSnapshot(data: ArtworkSnapshot(header: header, bytes: saved.bytes).data())
        let keys = try #require(JSONSerialization.jsonObject(with: old.header.carrier) as? [String: Any]).keys
        #expect(!keys.contains("colour"))

        let fresh = try OffscreenSession(definition: Self.definition)
        try fresh.restoreArtwork(old)
        #expect(!fresh.oilCarried)
        let freshHash = try CarriedInkStateTests.pictureHash(fresh)

        let carrying = try Self.session()
        Self.pick(carrying, Self.sixteen[0])
        try LiquidColourTests.drop(carrying, id: 9, at: CarriedInkStateTests.point(carrying, 5), settle: 0.2)
        #expect(carrying.oilCarried)
        CarriedInkTests.unpick(carrying)
        try carrying.restoreArtwork(old)
        #expect(!carrying.oilCarried)
        let carryingHash = try CarriedInkStateTests.pictureHash(carrying)
        print(String(format: "C5E-OLD-FILE recorded %016llx, fresh %016llx, into carried %016llx", recorded, freshHash, carryingHash))
        #expect(freshHash == recorded)
        #expect(carryingHash == recorded)
    }

    // MARK: - Export

    /// The sixteen-colour oil scene (c5d-oil-colours): a TIFF drawn band by band matches the whole
    /// render within the export's tolerance; its outline SVG has one layer per colour, named by hex.
    @Test func exportOfTheSixteenColourScene() throws {
        let scene = try #require(Scenes.scene(named: "c5d-oil-colours"))
        let canvas = try #require(scene.canvas)
        let session = try OffscreenSession(definition: Self.definition, canvas: canvas)
        try SceneMeasures.play(scene, on: session, times: [scene.frameTimes.max() ?? 21]) { _, _ in }
        let slots = try CarriedInkTests.slots(session)
        #expect(slots.fieldCarried && session.oilCarried)
        #expect(Set(slots.colourTable.map(\.hex)) == Set(Self.sixteen))

        let normal = try session.render(width: canvas.width, height: canvas.height)
        var settings = PictureSettings()
        settings.format = .tiff
        let rows = PictureBands.bandPixels / canvas.width
        let bands = (canvas.height + rows - 1) / rows
        let url = ExportFiles.uniqueURL(in: ExportTests.folder, name: "oil bands", fileExtension: "tiff")
        try session.exportPicture(settings, title: "oil", to: url, control: ExportControl())
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == canvas.width && image.height == canvas.height && image.bitsPerComponent == 16)
        let data = try #require(image.dataProvider?.data as Data?)
        let encoder = PixelEncoder(colour: .displayP3, bits: 16, channels: 4, transparent: false)
        var expected = Data(count: canvas.width * canvas.height * 8)
        expected.withUnsafeMutableBytes { out in
            normal.withUnsafeBufferPointer { encoder.encode($0, blank: nil, count: canvas.width * canvas.height, into: out.baseAddress!) }
        }
        let channels = image.bitsPerPixel / 16
        var worst = 0
        data.withUnsafeBytes { raw in
            expected.withUnsafeBytes { want in
                let w = want.bindMemory(to: UInt16.self)
                for y in 0..<canvas.height {
                    let row = raw.baseAddress!.advanced(by: y * image.bytesPerRow).assumingMemoryBound(to: UInt16.self)
                    for x in 0..<canvas.width {
                        for c in 0..<3 {
                            let got = Int(UInt16(bigEndian: row[x * channels + c]))
                            let alt = Int(UInt16(littleEndian: row[x * channels + c]))
                            let want = Int(UInt16(littleEndian: w[(y * canvas.width + x) * 4 + c]))
                            worst = max(worst, min(abs(got - want), abs(alt - want)))
                        }
                    }
                }
            }
        }
        print("C5E-BANDS TIFF in \(bands) bands: worst \(worst) of 65535 (1/255 = 257)")
        #expect(bands > 1)
        #expect(worst <= 257)

        var vector = VectorSettings()
        vector.mode = .outline
        vector.width = 200
        let svg = ExportFiles.uniqueURL(in: ExportTests.folder, name: "oil layers", fileExtension: "svg")
        let layers = try session.exportVectors(vector, inks: [], title: "oil", to: svg, control: ExportControl())
        defer { try? FileManager.default.removeItem(at: svg) }
        let parser = try #require(XMLParser(contentsOf: svg))
        let check = ExportTests.SVGCheck()
        parser.delegate = check
        #expect(parser.parse())
        let names = layers.map(\.name)
        print("C5E-SVG \(layers.count) layers: \(names.joined(separator: " "))")
        #expect(check.layers == 16)
        #expect(Set(names) == Set(Self.sixteen.map { String(format: "#%06X", $0) }))
    }

    /// The quantisation's error for oil: a 50/50 overlap of #3050AA and #E8B62A oil (rgb/φ the mean
    /// of their absorbances) goes whole to one layer; one oil alone redraws as itself.
    @Test func overlapSeparationError() throws {
        let table = [0x3050AA, 0xE8B62A].map { LiquidSlotAllocator.TableEntry(oil: PaintColour(hex: $0, materialID: "oil-on-water").inkSlot()) }
        func shown(_ absorbance: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3(exp(-absorbance.x), exp(-absorbance.y), exp(-absorbance.z))
        }
        func srgb(_ c: SIMD3<Float>) -> SIMD3<Float> {
            let linear = LinearColor.linearSRGB(linearDisplayP3: c)
            return SIMD3(LinearColor.encode(min(max(linear.x, 0), 1)), LinearColor.encode(min(max(linear.y, 0), 1)),
                         LinearColor.encode(min(max(linear.z, 0), 1))) * 255
        }
        var single: Float = 0
        for (index, entry) in table.enumerated() {
            let best = try #require(LiquidSlotAllocator.dominant(entry.absorption, in: table))
            #expect(best.index == index)
            single = max(single, simd_reduce_max(simd_abs(srgb(shown(best.amount * entry.absorption)) - srgb(shown(entry.absorption)))))
        }
        let a = 0.5 * table[0].absorption + 0.5 * table[1].absorption
        let best = try #require(LiquidSlotAllocator.dominant(a, in: table))
        let mixed = srgb(shown(a)), layer = srgb(shown(best.amount * table[best.index].absorption))
        let error = simd_reduce_max(simd_abs(layer - mixed))
        print(String(format: "C5E-OVERLAP 50/50 #3050AA + #E8B62A oil: goes to #%06X at %.3f; cell (%.0f, %.0f, %.0f), layer (%.0f, %.0f, %.0f): %.1f sRGB steps; one oil alone %.4f steps",
                     table[best.index].hex, best.amount, mixed.x, mixed.y, mixed.z, layer.x, layer.y, layer.z, error, single))
        #expect(single <= 0.01)
    }
}
