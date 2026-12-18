import Foundation

/// Converts design colours (sRGB, as used in the design tokens and the prototype) into the
/// linear Display P3 values the engine renders in.
enum LinearColor {
    /// Linear Display P3 components for a 24-bit sRGB hex value such as `0x2747FF`.
    static func linearDisplayP3(hex: UInt32) -> SIMD3<Float> {
        linearDisplayP3(srgb: SIMD3<Float>(
            Float((hex >> 16) & 0xFF) / 255,
            Float((hex >> 8) & 0xFF) / 255,
            Float(hex & 0xFF) / 255
        ))
    }

    /// Linear Display P3 components for sRGB components in 0...1.
    static func linearDisplayP3(srgb: SIMD3<Float>) -> SIMD3<Float> {
        let linear = SIMD3<Float>(decode(srgb.x), decode(srgb.y), decode(srgb.z))
        // Linear sRGB to linear Display P3 (both D65).
        return SIMD3<Float>(
            0.822_462_1 * linear.x + 0.177_538_0 * linear.y,
            0.033_194_1 * linear.x + 0.966_805_8 * linear.y,
            0.017_082_7 * linear.x + 0.072_397_4 * linear.y + 0.910_519_9 * linear.z
        )
    }

    /// The sRGB electro-optical transfer function.
    private static func decode(_ value: Float) -> Float {
        value <= 0.040_45 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
}

extension InkSlot {
    /// What this ink takes away per unit of density, per channel (natural log, linear Display P3):
    /// the final pass's Beer-Lambert absorption. Density 1 shows the ink's own colour over white.
    public var absorption: SIMD3<Float> {
        let colour = LinearColor.linearDisplayP3(hex: colorHex)
        return SIMD3(-Foundation.log(max(colour.x, 0.02)), -Foundation.log(max(colour.y, 0.02)),
                     -Foundation.log(max(colour.z, 0.02)))
    }
}

extension LinearColor {
    /// The inverse of `linearDisplayP3(hex:)` (step C1): linear Display P3 to a 24-bit sRGB hex,
    /// each channel clamped to 0...1 in sRGB and rounded to the nearest of 255 steps.
    static func srgbHex(linearDisplayP3 p3: SIMD3<Float>) -> UInt32 {
        // Linear Display P3 to linear sRGB (both D65): the inverse of the matrix above.
        let linear = SIMD3<Float>(
            1.224_940_2 * p3.x - 0.224_940_2 * p3.y,
            -0.042_056_9 * p3.x + 1.042_057_0 * p3.y,
            -0.019_637_6 * p3.x - 0.078_636_0 * p3.y + 1.098_273_6 * p3.z
        )
        func channel(_ value: Float) -> UInt32 {
            UInt32((encode(min(max(value, 0), 1)) * 255).rounded())
        }
        return channel(linear.x) << 16 | channel(linear.y) << 8 | channel(linear.z)
    }

    /// Linear Display P3 to linear sRGB (both D65).
    static func linearSRGB(linearDisplayP3 p3: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(
            1.224_940_2 * p3.x - 0.224_940_2 * p3.y,
            -0.042_056_9 * p3.x + 1.042_057_0 * p3.y,
            -0.019_637_6 * p3.x - 0.078_636_0 * p3.y + 1.098_273_6 * p3.z
        )
    }

    /// The sRGB opto-electronic transfer function.
    static func encode(_ value: Float) -> Float {
        value <= 0.003_130_8 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }
}
