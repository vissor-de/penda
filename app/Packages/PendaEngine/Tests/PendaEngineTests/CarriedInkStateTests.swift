import CoreGraphics
import Foundation
import ImageIO
import PendaScenes
import simd
import Testing
@testable import PendaEngine

/// Step D3 (docs/16 section 6, step 3): water and honey's carried colour undoes, saves and
/// separates. The conversion is its own undo step ("Carry Colour"); undo snapshots and files keep
/// the mode, the carried and scatter fields and the colour state; separations quantise each cell to
/// the artwork's colour table.
@Suite("CarriedInkStateTests", .serialized, .gpuHeavy)
struct CarriedInkStateTests {
    /// Step D1's twelve colours (Scenes.carriedColours, the d1-water-colours scene's).
    static let twelve: [UInt32] = [0x3050AA, 0xB8263A, 0xE8B62A, 0x2E9E5B, 0x5B2A86, 0xD98A2B,
                                   0x14325E, 0x8FC1B5, 0xC0315E, 0x6B4B3A, 0x00A3A3, 0xF2C46B]

    /// FNV-1a over a picture's half-float bits (byte-identical pictures hash alike).
    static func pictureHash(_ session: OffscreenSession) throws -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for value in try session.render(width: 1280, height: 720) {
            hash = (hash ^ UInt64(value)) &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    static func point(_ session: OffscreenSession, _ index: Int, columns: Int = 4, rows: Int = 4) -> SIMD2<Float> {
        let canvas = session.canvasSize
        return SIMD2(Float(canvas.width) * (Float(index % columns) + 0.5) / Float(columns),
                     Float(canvas.height) * (Float(index / columns % rows) + 0.5) / Float(rows))
    }

    static func pick(_ session: OffscreenSession, _ hex: UInt32, _ definition: MaterialDefinition) {
        session.setPaintColour(PaintColour(hex: hex, materialID: definition.id))
    }

    // MARK: - Undo

    /// Three pigment drops, a free colour picked (the conversion, its own step), four more drops;
    /// then undo to the start and redo to the end. Every picture on the way back and forward again
    /// is byte-identical to the one recorded going forward, and the mode follows the steps.
    @Test(arguments: [MaterialDefinition.water, .honey])
    func undoAcrossTheConversion(_ definition: MaterialDefinition) throws {
        let session = try OffscreenSession(definition: definition)
        try session.run(until: 0.1)
        let slots = try CarriedInkTests.slots(session)
        var pictures = [try Self.pictureHash(session)]
        var carried = [false]
        var names: [String] = []
        // Three pigment colours: the slots' own, no conversion.
        let pigments = session.inks.filter { !LiquidSlotAllocator.scatters($0) }.prefix(3).map { $0.colorHex & 0xFF_FFFF }
        #expect(pigments.count == 3)
        for (index, hex) in pigments.enumerated() {
            Self.pick(session, hex, definition)
            try LiquidColourTests.drop(session, id: UInt64(index + 1), at: Self.point(session, index), settle: 0.4)
            pictures.append(try Self.pictureHash(session))
            carried.append(slots.carried)
            names.append(session.undoName ?? "")
        }
        #expect(!slots.carried)
        // A free colour: the conversion, its own undo step.
        let free = CarriedInkTests.absorbingColours(5, for: definition)
        Self.pick(session, free[0], definition)
        #expect(slots.carried && slots.fieldCarried)
        #expect(session.undoName == FluidSimulation.carryStepName)
        try session.flush()
        let convertedField = try session.liquidFields()
        pictures.append(try Self.pictureHash(session))
        carried.append(true)
        names.append(session.undoName ?? "")
        for index in 0..<4 {
            Self.pick(session, free[index + 1], definition)
            try LiquidColourTests.drop(session, id: UInt64(index + 10), at: Self.point(session, index + 4), settle: 0.4)
            pictures.append(try Self.pictureHash(session))
            carried.append(slots.carried)
            names.append(session.undoName ?? "")
        }
        #expect(session.undoCount == 8)
        #expect(names[3] == FluidSimulation.carryStepName)

        var backward = 0
        for step in stride(from: 7, through: 0, by: -1) {
            let name = try session.undo()
            #expect(name == names[step])
            if try Self.pictureHash(session) == pictures[step] { backward += 1 }
            #expect(slots.carried == carried[step], "undo to \(step)")
        }
        var forward = 0
        for step in 1...8 {
            _ = try session.redo()
            if try Self.pictureHash(session) == pictures[step] { forward += 1 }
            #expect(slots.carried == carried[step], "redo to \(step)")
            if step == 4 {
                let field = try session.liquidFields()
                #expect(field.ink == convertedField.ink && field.scatter == convertedField.scatter, "redo of Carry Colour converts as before")
            }
        }
        print("D3-UNDO \(definition.id): \(backward) of 8 pictures identical going back, \(forward) of 8 going forward; steps \(names)")
        #expect(backward == 8)
        #expect(forward == 8)
    }

    // MARK: - Files

    /// A carried artwork with milk (the liquid's scattering ink) and twelve colours: reopened, it
    /// hashes and renders as saved, and the next drop gives what it gives without saving.
    @Test(arguments: [MaterialDefinition.water, .honey])
    func saveAndReopen(_ definition: MaterialDefinition) throws {
        let original = try OffscreenSession(definition: definition)
        try original.run(until: 0.1)
        let scattering = try #require(original.inks.firstIndex(where: LiquidSlotAllocator.scatters))
        original.inkSlot = scattering
        try LiquidColourTests.drop(original, id: 1, at: Self.point(original, 0, columns: 5, rows: 3), settle: 0.3)
        original.inkSlot = 0
        let colours = CarriedInkTests.absorbingColours(13, for: definition)
        for index in 0..<12 {
            Self.pick(original, colours[index], definition)
            try LiquidColourTests.drop(original, id: UInt64(index + 2), at: Self.point(original, index + 1, columns: 5, rows: 3),
                                       settle: 0.15)
        }
        try original.run(until: original.time + 0.5)
        let slots = try CarriedInkTests.slots(original)
        #expect(slots.fieldCarried && slots.scatterHoldsInk)
        #expect(slots.colourTable.count == 12)
        let hash = try original.stateHash()
        let picture = try Self.pictureHash(original)
        let file = try original.captureArtwork().data()

        let reopened = try OffscreenSession(definition: definition)
        try reopened.restoreArtwork(try ArtworkSnapshot(data: file))
        let reopenedSlots = try CarriedInkTests.slots(reopened)
        #expect(reopenedSlots.fieldCarried)
        #expect(reopenedSlots.colourTable == slots.colourTable)
        #expect(try reopened.stateHash() == hash, "state hash after reopening")
        #expect(try Self.pictureHash(reopened) == picture, "picture after reopening")

        // The next drop: the picked colour, laid on both.
        for session in [original, reopened] {
            try LiquidColourTests.drop(session, id: 40, at: Self.point(session, 13, columns: 5, rows: 3), settle: 1)
        }
        let nextSame = try original.stateHash() == reopened.stateHash()
        let pictureSame = try Self.pictureHash(original) == Self.pictureHash(reopened)
        print("D3-FILE \(definition.id): \(file.count) bytes; table \(slots.colourTable.count) colours; reopened hash same; next drop state same \(nextSame), picture same \(pictureSame)")
        #expect(nextSame)
        #expect(pictureSame)
    }

    /// A file from before step D1 (slots only: no colour state, no scatter field) opens in slots
    /// with the picture it was saved with, into a fresh session and into one that carries colour.
    @Test func oldFileOpensInSlots() throws {
        let definition = MaterialDefinition.water
        let session = try OffscreenSession(definition: definition)
        try session.run(until: 0.1)
        for slot in 0..<3 {
            session.inkSlot = slot
            try LiquidColourTests.drop(session, id: UInt64(slot + 1), at: Self.point(session, slot), settle: 0.3)
        }
        let recorded = try Self.pictureHash(session)
        let saved = try session.captureArtwork()
        // The file as step C6 wrote it: its carrier state without the step D3 fields.
        var carrier = try #require(JSONSerialization.jsonObject(with: saved.header.carrier) as? [String: Any])
        carrier["colour"] = nil
        carrier["scatterRead"] = nil
        var header = saved.header
        header.carrier = try JSONSerialization.data(withJSONObject: carrier)
        let old = try ArtworkSnapshot(data: ArtworkSnapshot(header: header, bytes: saved.bytes).data())
        let keys = try #require(JSONSerialization.jsonObject(with: old.header.carrier) as? [String: Any]).keys
        #expect(!keys.contains("colour") && !keys.contains("scatterRead"))

        let fresh = try OffscreenSession(definition: definition)
        try fresh.restoreArtwork(old)
        #expect(try CarriedInkTests.slots(fresh).carried == false)
        let freshHash = try Self.pictureHash(fresh)

        // Into a session that carries colour now: back to slots, the same picture.
        let carrying = try OffscreenSession(definition: definition)
        try carrying.run(until: 0.1)
        Self.pick(carrying, CarriedInkTests.absorbingColours(1, for: definition)[0], definition)
        try LiquidColourTests.drop(carrying, id: 9, at: Self.point(carrying, 5), settle: 0.2)
        #expect(try CarriedInkTests.slots(carrying).fieldCarried)
        CarriedInkTests.unpick(carrying)
        try carrying.restoreArtwork(old)
        #expect(try CarriedInkTests.slots(carrying).carried == false)
        let carryingHash = try Self.pictureHash(carrying)
        print(String(format: "D3-OLD-FILE recorded %016llx, fresh %016llx, into carried %016llx", recorded, freshHash, carryingHash))
        #expect(freshHash == recorded)
        #expect(carryingHash == recorded)
    }

    // MARK: - Export

    /// The twelve-colour water scene (d1-water-colours): a TIFF drawn band by band matches the
    /// whole render within the export's tolerance (1/255 a channel); its outline SVG has one layer
    /// per colour, each named by its hex.
    @Test func exportOfTheTwelveColourScene() throws {
        let scene = try #require(Scenes.scene(named: "d1-water-colours"))
        let canvas = try #require(scene.canvas)
        let session = try OffscreenSession(definition: MaterialLibrary().material(id: scene.materialID), canvas: canvas)
        try SceneMeasures.play(scene, on: session, times: [scene.frameTimes.max() ?? 20]) { _, _ in }
        let slots = try CarriedInkTests.slots(session)
        #expect(slots.fieldCarried)
        #expect(Set(slots.colourTable.map(\.hex)) == Set(Self.twelve))

        // TIFF, band by band.
        let normal = try session.render(width: canvas.width, height: canvas.height)
        var settings = PictureSettings()
        settings.format = .tiff
        let bands = (canvas.height + PictureBands.bandPixels / canvas.width - 1) / (PictureBands.bandPixels / canvas.width)
        let url = ExportFiles.uniqueURL(in: ExportTests.folder, name: "carried bands", fileExtension: "tiff")
        try session.exportPicture(settings, title: "carried", to: url, control: ExportControl())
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
        print("D3-BANDS TIFF in \(bands) bands: worst \(worst) of 65535 (1/255 = 257)")
        #expect(bands > 1)
        #expect(worst <= 257)

        // Outline SVG: one layer per table colour, named by its hex.
        var vector = VectorSettings()
        vector.mode = .outline
        vector.width = 200
        let svg = ExportFiles.uniqueURL(in: ExportTests.folder, name: "carried layers", fileExtension: "svg")
        let layers = try session.exportVectors(vector, inks: [], title: "carried", to: svg, control: ExportControl())
        defer { try? FileManager.default.removeItem(at: svg) }
        let parser = try #require(XMLParser(contentsOf: svg))
        let check = ExportTests.SVGCheck()
        parser.delegate = check
        #expect(parser.parse())
        let names = layers.map(\.name)
        print("D3-SVG \(layers.count) layers: \(names.joined(separator: " "))")
        #expect(check.layers == 12)
        #expect(Set(names) == Set(Self.twelve.map { String(format: "#%06X", $0) }))
        #expect(layers.allSatisfy { String(format: "#%06X", $0.colorHex) == $0.name })
    }

    /// The quantisation's error (docs/16 section 6.8): a cell of one colour redraws as itself; a
    /// 50/50 overlap of #3050AA and #E8B62A at a = 0.3 each goes whole to one layer, which
    /// redraws it in that colour alone (measured in sRGB steps over white).
    @Test func overlapSeparationError() throws {
        let inks = [0x3050AA, 0xE8B62A].map { PaintColour(hex: $0, materialID: "water").inkSlot() }
        let table = inks.map { LiquidSlotAllocator.TableEntry($0) }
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
            for amount: Float in [0.05, 0.3, 1, 2.5] {
                let a = amount * entry.absorption
                let best = try #require(LiquidSlotAllocator.dominant(a, in: table))
                #expect(best.index == index)
                single = max(single, simd_reduce_max(simd_abs(srgb(shown(best.amount * table[best.index].absorption)) - srgb(shown(a)))))
            }
        }
        let a = 0.3 * table[0].absorption + 0.3 * table[1].absorption
        let best = try #require(LiquidSlotAllocator.dominant(a, in: table))
        let mixed = srgb(shown(a)), layer = srgb(shown(best.amount * table[best.index].absorption))
        let error = simd_reduce_max(simd_abs(layer - mixed))
        print(String(format: "D3-OVERLAP 50/50 #3050AA + #E8B62A at a = 0.3 each: goes to %@ at %.3f; cell (%.0f, %.0f, %.0f), layer (%.0f, %.0f, %.0f): %.1f sRGB steps; one colour alone %.4f steps",
                     String(format: "#%06X", table[best.index].hex), best.amount, mixed.x, mixed.y, mixed.z, layer.x, layer.y, layer.z,
                     error, single))
        #expect(single <= 0.01)
        #expect(error < 100)
    }

    // MARK: - Weight

    /// After the conversion the weight control acts on new ink only: changing it leaves the ink
    /// already laid (its Σwa, the buoyancy field) bit for bit as a run without the change, and the
    /// next drop lays the new weight. Undo of the change puts the control's value back and never
    /// rewrites the field.
    @Test(arguments: [MaterialDefinition.water, .honey])
    func weightActsOnNewInk(_ definition: MaterialDefinition) throws {
        let colour = CarriedInkTests.absorbingColours(1, for: definition)[0]
        func prepared() throws -> OffscreenSession {
            let session = try OffscreenSession(definition: definition)
            try session.run(until: 0.1)
            Self.pick(session, colour, definition)
            try LiquidColourTests.drop(session, id: 1, at: Self.point(session, 5), settle: 0.5)
            return session
        }
        let changed = try prepared(), unchanged = try prepared()
        #expect(try CarriedInkTests.slots(changed).fieldCarried)
        let before = changed.inkWeight
        let weight = before * -0.5
        let fieldBefore = try changed.liquidFields().ink
        changed.changeInkWeight(weight)
        #expect(changed.inkWeight == weight)
        #expect(changed.undoName == InkWeightStep.name)
        // Undo and redo: the value only.
        #expect(try changed.undo() == InkWeightStep.name)
        #expect(changed.inkWeight == before)
        #expect(try changed.liquidFields().ink == fieldBefore)
        #expect(try changed.redo() == InkWeightStep.name)
        #expect(changed.inkWeight == weight)
        #expect(try changed.liquidFields().ink == fieldBefore)

        // The ink already laid moves exactly as without the change.
        try changed.run(until: changed.time + 1)
        try unchanged.run(until: unchanged.time + 1)
        let same = try changed.liquidFields().ink == unchanged.liquidFields().ink
        #expect(same)

        // The next drop lays the new weight: its Σwa per unit of K at the drop's peak.
        let centre = Self.point(changed, 10)
        let fieldsBefore = try CarriedInkTests.Fields(changed)
        try LiquidColourTests.drop(changed, id: 2, at: centre, settle: 0.05)
        let fieldsAfter = try CarriedInkTests.Fields(changed)
        let k = try CarriedInkTests.slots(changed).colourTable[0].absorption
        let scale = Float(fieldsAfter.width) / Float(changed.canvasSize.width)
        let x = Int(centre.x * scale), y = Int(centre.y * scale)
        var laid = SIMD4<Float>.zero
        for dy in -2...2 {
            for dx in -2...2 { laid += fieldsAfter.ink(x + dx, y + dy) - fieldsBefore.ink(x + dx, y + dy) }
        }
        let amount = simd_dot(SIMD3(laid.x, laid.y, laid.z), k) / simd_length_squared(k)
        let laidWeight = laid.w / amount
        print("D3-WEIGHT \(definition.id): weight \(before) -> \(weight); laid ink field unchanged \(same); new drop's weight \(laidWeight)")
        #expect(abs(laidWeight - weight) <= 0.01 * abs(weight))
    }
}
