import Foundation
@testable import PendaEngine
import Testing

/// Step C1: the free-colour model. Every colour behaves like the material's nearest pigment
/// (OKLab); a pigment's own colour behaves exactly as that pigment.
@Suite("ColourModelTests")
struct ColourModelTests {
    static let materialIDs = MaterialLibrary().materials.map(\.id)

    @Test("A pigment's own colour is that pigment, exactly", arguments: materialIDs)
    func roundTrip(materialID: String) {
        let pigments = PigmentLibrary.pigments(for: materialID).filter { !$0.isClear }
        #expect(!pigments.isEmpty)
        for pigment in pigments {
            // Two pigments sharing a colour: the first in list order is the one.
            let expected = pigments.first { $0.ink.colorHex == pigment.ink.colorHex }!
            let colour = PaintColour(hex: pigment.ink.colorHex, materialID: materialID)
            #expect(colour.basePigment().id == expected.id, "\(materialID) \(pigment.id)")
            #expect(colour.inkSlot() == expected.ink, "\(materialID) \(pigment.id)")
        }
    }

    @Test("Eleven tones, lightest first, valid; a grey gives greys", arguments: [0x3050AA, 0xC27A2C, 0x00C2D1, 0xFFD21F, 0x808080, 0x000000, 0xFFFFFF] as [UInt32])
    func tones(hex: UInt32) {
        let tones = PaintColour(hex: hex, materialID: "watercolour-paper").tones()
        #expect(tones.count == 11)
        let lightness = tones.map { OKLab.lab(fromSRGBHex: $0.hex).x }
        for (a, b) in zip(lightness, lightness.dropFirst()) { #expect(a > b, "\(String(format: "%06X", hex))") }
        for tone in tones {
            #expect(tone.hex <= 0xFF_FFFF)
            #expect(tone.materialID == "watercolour-paper")
        }
        let lab = OKLab.lab(fromSRGBHex: hex)
        if (lab.y * lab.y + lab.z * lab.z).squareRoot() < 0.02 {
            for tone in tones {
                let r = Int(tone.hex >> 16 & 0xFF), g = Int(tone.hex >> 8 & 0xFF), b = Int(tone.hex & 0xFF)
                #expect(abs(r - g) <= 1 && abs(g - b) <= 1 && abs(r - b) <= 1, "\(tone.hexString)")
            }
        }
    }

    @Test("Hex strings parse and format")
    func hexStrings() {
        #expect(PaintColour(hexString: "#3050AA", materialID: "water")?.hexString == "#3050AA")
        #expect(PaintColour(hexString: "3050aa", materialID: "water")?.hexString == "#3050AA")
        #expect(PaintColour(hexString: "#FFFFFF", materialID: "water")?.hexString == "#FFFFFF")
        #expect(PaintColour(hexString: "#FFFFFF", materialID: "water")?.hex == 0xFFFFFF)
        #expect(PaintColour(hexString: "#12345", materialID: "water") == nil)
        #expect(PaintColour(hexString: "zzzzzz", materialID: "water") == nil)
    }

    @Test("#3050AA on watercolour paper paints like the nearest pigment")
    func freeColourOnPaper() {
        let colour = PaintColour(hex: 0x3050AA, materialID: "watercolour-paper")
        let lab = OKLab.lab(fromSRGBHex: colour.hex)
        let pigments = PigmentLibrary.pigments(for: "watercolour-paper").filter { !$0.isClear }
        var nearest = pigments[0]
        var best = Float.infinity
        for pigment in pigments {
            let d = OKLab.lab(fromSRGBHex: pigment.swatchHex) - lab
            let distance = (d * d).sum()
            if distance < best { best = distance; nearest = pigment }
        }
        let base = colour.basePigment()
        #expect(base.id == nearest.id)
        let ink = colour.inkSlot()
        #expect(ink.colorHex == 0x3050AA)
        #expect(ink.granulates == nearest.ink.granulates)
        #expect(ink.staining == nearest.ink.staining)
        #expect(ink.mode == nearest.ink.mode && ink.weight == nearest.ink.weight && ink.spread == nearest.ink.spread)
        print("C1 #3050AA on watercolour-paper: \(colour.paintsLike()) · \(colour.tags().joined(separator: ", "))")
    }

    @Test("No picked colour is marbling's clear drop", arguments: ["marbling", "suminagashi"])
    func neverClear(materialID: String) {
        for step in stride(from: UInt32(0), through: 0xFF_FFFF, by: 0x01_0101 * 7) {
            let colour = PaintColour(hex: step, materialID: materialID)
            #expect(colour.marblingPaint != MarblingParams.clear)
            #expect(!colour.basePigment().isClear)
        }
        for pigment in PigmentLibrary.pigments(for: materialID) {
            let colour = PaintColour(hex: pigment.ink.colorHex, materialID: materialID)
            #expect(colour.marblingPaint != MarblingParams.clear)
        }
        #expect(PaintColour(hex: MarblingParams.clear, materialID: materialID).marblingPaint != MarblingParams.clear)
    }

    @Test("The default colour is the default palette's first pigment", arguments: materialIDs)
    func defaultColour(materialID: String) {
        let palette = PigmentLibrary.defaultPalette(for: materialID)
        let first = PigmentLibrary.pigment(palette.pigments[0], for: materialID)!
        #expect(PaintColour.defaultColour(for: materialID).hex == first.ink.colorHex)
    }
}
