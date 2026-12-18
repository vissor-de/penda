import simd

/// Paint colours mixed as pigments (step 3.35): two-constant Kubelka-Munk per colour channel, as
/// the canvas shaders mix them (pigmentOf / pigmentColour in Surface.metal; see the decision there).
/// Each paint's absorption K and scattering S come from its own linear colour: the reflectance R
/// (held between `floor` and `ceiling`) gives K/S = (1 - R)² / 2R, and S = 0.3 + 0.7 × its
/// luminance. A mix sums K and S by amount and turns K/S back into R; the part of each colour the
/// floor took off is mixed linearly and added back, so a paint alone keeps its exact colour.
public enum PigmentMix {
    public static let floor: Float = 0.18

    /// A design colour (sRGB hex, as the inks are given) in the linear Display P3 the paint holds.
    public static func colour(hex: UInt32) -> SIMD3<Float> {
        LinearColor.linearDisplayP3(hex: hex)
    }
    public static let ceiling: Float = 0.995

    struct Pigment {
        var k: SIMD3<Float>
        var s: Float
        var residual: SIMD3<Float>
    }

    static func pigment(_ colour: SIMD3<Float>) -> Pigment {
        let r = simd_clamp(colour, SIMD3(repeating: floor), SIMD3(repeating: ceiling))
        let s = 0.3 + 0.7 * simd_dot(r, SIMD3(0.2290, 0.6917, 0.0793))
        return Pigment(k: s * (1 - r) * (1 - r) / (2 * r), s: s, residual: colour - r)
    }

    /// `a` and `b` (linear colours) mixed as pigments, `b`'s share `t`.
    public static func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
        let pa = pigment(a), pb = pigment(b)
        let k = pa.k + (pb.k - pa.k) * t, s = pa.s + (pb.s - pa.s) * t
        let residual = pa.residual + (pb.residual - pa.residual) * t
        let ks = k / max(s, 1e-6)
        let r = 1 + ks - (ks * ks + 2 * ks).squareRoot()
        return simd_max(r + residual, .zero)
    }
}
