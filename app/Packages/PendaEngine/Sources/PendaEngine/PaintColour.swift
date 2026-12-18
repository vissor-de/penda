import Foundation
import simd

/// A freely picked colour on a material (step C1). Whatever the colour, it behaves like the
/// material's nearest real pigment (OKLab): that pigment's mode, weight, spread, granulation and
/// staining, with the picked colour. A pigment's own colour behaves exactly as that pigment.
public struct PaintColour: Sendable, Equatable, Codable, Hashable {
    /// The colour exactly as picked: sRGB 0xRRGGBB.
    public var hex: UInt32
    public var materialID: String

    public init(hex: UInt32, materialID: String) {
        self.hex = hex & 0xFF_FFFF
        self.materialID = materialID
    }

    /// "#RRGGBB" or "RRGGBB", either case.
    public init?(hexString: String, materialID: String) {
        var text = Substring(hexString)
        if text.hasPrefix("#") { text = text.dropFirst() }
        guard text.count == 6, text.allSatisfy(\.isHexDigit), let value = UInt32(text, radix: 16) else { return nil }
        self.init(hex: value, materialID: materialID)
    }

    /// Linear Display P3, as the engine holds colour.
    public var linear: SIMD3<Float> { PigmentMix.colour(hex: hex) }

    /// "#3050AA".
    public var hexString: String { String(format: "#%06X", hex) }

    // MARK: - Behaviour

    /// The material's pigments a colour can take after: all but the clear drop.
    private var candidates: [Pigment] {
        PigmentLibrary.pigments(for: materialID).filter { !$0.isClear }
    }

    /// The material's pigment this colour behaves like: a pigment's own ink colour is that pigment
    /// (the first in list order if two share it); any other colour, the pigment whose swatch is
    /// nearest in OKLab (the first in list order on a tie).
    public func basePigment() -> Pigment {
        let pigments = candidates
        if let own = pigments.first(where: { $0.ink.colorHex == hex }) { return own }
        let lab = OKLab.lab(fromSRGBHex: hex)
        var best = pigments[0]
        var bestDistance = Float.infinity
        for pigment in pigments {
            let distance = simd_length_squared(OKLab.lab(fromSRGBHex: pigment.swatchHex) - lab)
            if distance < bestDistance {
                best = pigment
                bestDistance = distance
            }
        }
        return best
    }

    /// The engine's ink for this colour: the base pigment's with the picked colour, and its masstone
    /// moved by the same per-channel ratio (linear) as the colour moved.
    public func inkSlot() -> InkSlot {
        let base = basePigment()
        if hex == base.ink.colorHex { return base.ink }
        var ink = base.ink
        ink.colorHex = hex
        if let masstone = base.ink.masstoneHex {
            let pigmentLinear = PigmentMix.colour(hex: base.ink.colorHex)
            let masstoneLinear = PigmentMix.colour(hex: masstone)
            let moved = linear * (masstoneLinear / simd_max(pigmentLinear, SIMD3(repeating: 1e-4)))
            ink.masstoneHex = LinearColor.srgbHex(linearDisplayP3: simd_clamp(moved, .zero, SIMD3(repeating: 1)))
        } else {
            ink.masstoneHex = nil
        }
        return ink
    }

    /// Marbling and suminagashi: the bath's palette entry. A picked colour is never the clear drop.
    public var marblingPaint: UInt32 { hex }

    // MARK: - Description

    public func paintsLike() -> String {
        "Paints like \(basePigment().name)"
    }

    /// Up to three: granulates; staining or lifts (lifting only on papers and silk); opaque or
    /// transparent.
    public func tags() -> [String] {
        let ink = inkSlot()
        var tags: [String] = []
        if ink.granulates { tags.append("Granulates") }
        if ink.staining >= 0.5 {
            tags.append("Staining")
        } else if ["watercolour-paper", "rice-paper", "silk"].contains(materialID) {
            tags.append("Lifts")
        }
        if case .scatter = ink.mode { tags.append("Opaque") } else { tags.append("Transparent") }
        return Array(tags.prefix(3))
    }

    // MARK: - Tones

    /// The lightness of the 11 tones, lightest first (OKLCH L).
    public static let toneLightness: [Float] = [0.93, 0.86, 0.78, 0.70, 0.62, 0.54, 0.46, 0.39, 0.32, 0.26, 0.20]

    /// Eleven tones of this colour's hue on the same material, lightest first, at its chroma (lowered
    /// only where a tone falls outside sRGB). Below chroma 0.02 there is no hue: greys.
    public func tones() -> [PaintColour] {
        let lab = OKLab.lab(fromSRGBHex: hex)
        var chroma = (lab.y * lab.y + lab.z * lab.z).squareRoot()
        let hue = atan2(lab.z, lab.y)
        if chroma < 0.02 { chroma = 0 }
        return Self.toneLightness.map { l in
            PaintColour(hex: OKLab.hex(fromOKLCH: l, c: chroma, h: hue), materialID: materialID)
        }
    }

    /// The material's default colour: its default palette's first pigment.
    public static func defaultColour(for materialID: String) -> PaintColour {
        let palette = PigmentLibrary.defaultPalette(for: materialID)
        let pigment = palette.pigments.first.flatMap { PigmentLibrary.pigment($0, for: materialID) }
            ?? PigmentLibrary.pigments(for: materialID)[0]
        return PaintColour(hex: pigment.ink.colorHex, materialID: materialID)
    }
}

/// OKLab and OKLCH (Björn Ottosson, 2020), from and to sRGB.
public enum OKLab {
    /// OKLab (L, a, b) of a 24-bit sRGB colour.
    public static func lab(fromSRGBHex hex: UInt32) -> SIMD3<Float> {
        let srgb = SIMD3<Float>(Float((hex >> 16) & 0xFF), Float((hex >> 8) & 0xFF), Float(hex & 0xFF)) / 255
        return lab(fromLinearSRGB: SIMD3(decode(srgb.x), decode(srgb.y), decode(srgb.z)))
    }

    /// OKLab of a linear Display P3 colour (step D3).
    static func lab(fromLinearDisplayP3 c: SIMD3<Float>) -> SIMD3<Float> {
        lab(fromLinearSRGB: LinearColor.linearSRGB(linearDisplayP3: c))
    }

    static func lab(fromLinearSRGB c: SIMD3<Float>) -> SIMD3<Float> {
        let l = 0.412_221_470_8 * c.x + 0.536_332_536_3 * c.y + 0.051_445_992_9 * c.z
        let m = 0.211_903_498_2 * c.x + 0.680_699_545_1 * c.y + 0.107_396_956_6 * c.z
        let s = 0.088_302_461_9 * c.x + 0.281_718_837_6 * c.y + 0.629_978_700_5 * c.z
        let l3 = cbrt(l), m3 = cbrt(m), s3 = cbrt(s)
        return SIMD3(
            0.210_454_255_3 * l3 + 0.793_617_785_0 * m3 - 0.004_072_046_8 * s3,
            1.977_998_495_1 * l3 - 2.428_592_205_0 * m3 + 0.450_593_709_9 * s3,
            0.025_904_037_1 * l3 + 0.782_771_766_2 * m3 - 0.808_675_766_0 * s3
        )
    }

    static func linearSRGB(fromLab lab: SIMD3<Float>) -> SIMD3<Float> {
        let l3 = lab.x + 0.396_337_777_4 * lab.y + 0.215_803_757_3 * lab.z
        let m3 = lab.x - 0.105_561_345_8 * lab.y - 0.063_854_172_8 * lab.z
        let s3 = lab.x - 0.089_484_177_5 * lab.y - 1.291_485_548_0 * lab.z
        let l = l3 * l3 * l3, m = m3 * m3 * m3, s = s3 * s3 * s3
        return SIMD3(
            4.076_741_662_1 * l - 3.307_711_591_3 * m + 0.230_969_929_2 * s,
            -1.268_438_004_6 * l + 2.609_757_401_1 * m - 0.341_319_396_5 * s,
            -0.004_196_086_3 * l - 0.703_418_614_7 * m + 1.707_614_701_0 * s
        )
    }

    /// A 24-bit sRGB colour for OKLCH (hue in radians). Outside sRGB the chroma is lowered in steps
    /// of 0.002 until every channel is in 0...1; channels are never clipped.
    public static func hex(fromOKLCH l: Float, c: Float, h: Float) -> UInt32 {
        var chroma = max(c, 0)
        var linear = linearSRGB(fromLab: SIMD3(l, chroma * cos(h), chroma * sin(h)))
        // Float rounding at the edge of the gamut: a millionth either way is in gamut.
        let tolerance: Float = 1e-6
        while chroma > 0, linear.min() < -tolerance || linear.max() > 1 + tolerance {
            chroma = max(chroma - 0.002, 0)
            linear = linearSRGB(fromLab: SIMD3(l, chroma * cos(h), chroma * sin(h)))
        }
        if chroma == 0 { linear = SIMD3(repeating: linearSRGB(fromLab: SIMD3(l, 0, 0)).x) }
        func channel(_ value: Float) -> UInt32 {
            UInt32((LinearColor.encode(min(max(value, 0), 1)) * 255).rounded())
        }
        return channel(linear.x) << 16 | channel(linear.y) << 8 | channel(linear.z)
    }

    private static func decode(_ value: Float) -> Float {
        value <= 0.040_45 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
}
