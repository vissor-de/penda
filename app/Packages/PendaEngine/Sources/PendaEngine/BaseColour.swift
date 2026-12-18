import Foundation
import simd

/// Step BC1: the colour of what lies under the paint (the water, the bath, the size, the paper
/// or the primed canvas), per canvas. nil everywhere means the material's own, exactly as before.
public enum BaseColour {
    /// The colour sheet's and the new canvas screen's presets (sRGB).
    public static let presets: [(name: String, hex: UInt32)] = [
        ("Paper white", 0xF7F5F0), ("Cream", 0xEFE6D2), ("Tea", 0xC9A27A), ("Slate", 0x3A3F47), ("Night", 0x0B0D12),
    ]
    public static let paperWhite: UInt32 = 0xF7F5F0

    /// The material's own background as sRGB 0xRRGGBB: the paper's or the canvas's colour, else
    /// the liquid's medium (rounded to 8 bits).
    public static func materialDefault(_ material: MaterialParams) -> UInt32 {
        if let paint = material.paint { return paint.canvasColourHex }
        if let paper = material.paper { return paper.paperColourHex }
        let c = simd_clamp(material.mediumColor, .zero, SIMD3(repeating: 1))
        let r = UInt32((c.x * 255).rounded()), g = UInt32((c.y * 255).rounded()), b = UInt32((c.z * 255).rounded())
        return r << 16 | g << 8 | b
    }

    /// Paper materials (the new canvas screen chooses Paper white for them).
    public static func isPaper(_ materialID: String) -> Bool {
        ["watercolour-paper", "rice-paper", "silk", "canvas", "linen"].contains(materialID)
    }

    /// "#RRGGBB".
    public static func hexString(_ hex: UInt32) -> String { String(format: "#%06X", hex & 0xFF_FFFF) }

    /// "#RRGGBB" or "RRGGBB".
    public static func parse(_ text: String) -> UInt32? {
        var body = Substring(text)
        if body.hasPrefix("#") { body = body.dropFirst() }
        guard body.count == 6, body.allSatisfy(\.isHexDigit) else { return nil }
        return UInt32(body, radix: 16)
    }
}

/// A change of the canvas's base colour (step BC1): one undo step of the value only; undo puts
/// `before` back, redo `after` (nil: the material's own).
struct BaseColourStep: Equatable {
    var before: UInt32?
    var after: UInt32?
    static let name = "Change Base Colour"
}
