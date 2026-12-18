import CoreGraphics
import Foundation

/// The colour an exported picture is written in (step 4.8).
public enum ExportColour: String, Sendable, Codable, CaseIterable {
    /// Display P3 (the engine's own colours), its profile embedded.
    case displayP3
    /// sRGB for the web: colours outside it are clipped.
    case sRGB

    public var name: String { self == .displayP3 ? "Display P3" : "sRGB" }

    public var colourSpace: CGColorSpace {
        CGColorSpace(name: self == .displayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
    }

    /// The ICC profile embedded in the file.
    public var iccProfile: Data { colourSpace.copyICCData() as Data? ?? Data() }
}

/// Turns the engine's linear Display P3 half floats into 8- or 16-bit encoded pixels (step 4.8):
/// Display P3 or sRGB with the sRGB curve, with or without alpha. A transparent picture takes its
/// alpha from the bare material: what the inks change of it (colour to alpha).
struct PixelEncoder {
    let colour: ExportColour
    let bits: Int
    let channels: Int
    let transparent: Bool

    private let table8: [UInt8]
    private let table16: [UInt16]
    private static let halfToFloat: [Float] = (0..<65536).map { Float(halfBits: UInt16($0)) }

    init(colour: ExportColour, bits: Int, channels: Int, transparent: Bool) {
        self.colour = colour
        self.bits = bits
        self.channels = channels
        self.transparent = transparent
        var table8 = [UInt8](repeating: 0, count: 65536)
        var table16 = [UInt16](repeating: 0, count: 65536)
        for index in 0..<65536 {
            let linear = Self.halfToFloat[index]
            let value = linear.isNaN ? 0 : min(max(linear, 0), 1)
            let encoded = value <= 0.003_130_8 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
            table8[index] = UInt8((encoded * 255).rounded())
            table16[index] = UInt16((encoded * 65535).rounded())
        }
        self.table8 = table8
        self.table16 = table16
    }

    var bytesPerPixel: Int { channels * bits / 8 }

    /// Linear Display P3 to linear sRGB.
    private static func toSRGB(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(1.224_940_2 * c.x - 0.224_940_4 * c.y,
              -0.042_056_96 * c.x + 1.042_057 * c.y,
              -0.019_637_555 * c.x - 0.078_636_04 * c.y + 1.098_273_6 * c.z)
    }

    /// Encodes `count` pixels of `pixels` (RGBA half floats) into `out`; `blank` is the bare
    /// material's picture of the same pixels when transparent.
    func encode(_ pixels: UnsafeBufferPointer<UInt16>, blank: UnsafeBufferPointer<UInt16>?, count: Int,
                into out: UnsafeMutableRawPointer) {
        let half = Self.halfToFloat
        let needsFloats = colour == .sRGB || transparent
        for index in 0..<count {
            let k = index * 4
            var bitsOut: (UInt16, UInt16, UInt16)
            var alpha: Float = 1
            if needsFloats {
                var c = SIMD3(half[Int(pixels[k])], half[Int(pixels[k + 1])], half[Int(pixels[k + 2])])
                if transparent, let blank {
                    let coverage = half[Int(pixels[k + 3])]
                    let b = SIMD3(half[Int(blank[k])], half[Int(blank[k + 1])], half[Int(blank[k + 2])])
                    var a: Float = 0
                    for channel in 0..<3 {
                        let r = c[channel], base = b[channel]
                        let share: Float = r > base ? (base < 1 ? (r - base) / (1 - base) : 0) : (base > 0 ? (base - r) / base : 0)
                        a = max(a, share)
                    }
                    a = min(max(a, 0), 1)
                    if a > 1e-5 {
                        c = ((c - b) / a + b).clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 1))
                    } else {
                        c = .zero
                    }
                    alpha = a * min(max(coverage, 0), 1)
                }
                if colour == .sRGB { c = Self.toSRGB(c) }
                bitsOut = (Float.halfBits(c.x), Float.halfBits(c.y), Float.halfBits(c.z))
            } else {
                bitsOut = (pixels[k], pixels[k + 1], pixels[k + 2])
            }
            if bits == 16 {
                let o = out.advanced(by: index * channels * 2).assumingMemoryBound(to: UInt16.self)
                o[0] = table16[Int(bitsOut.0)].littleEndian
                o[1] = table16[Int(bitsOut.1)].littleEndian
                o[2] = table16[Int(bitsOut.2)].littleEndian
                if channels == 4 { o[3] = UInt16((alpha * 65535).rounded()).littleEndian }
            } else {
                let o = out.advanced(by: index * channels).assumingMemoryBound(to: UInt8.self)
                o[0] = table8[Int(bitsOut.0)]
                o[1] = table8[Int(bitsOut.1)]
                o[2] = table8[Int(bitsOut.2)]
                if channels == 4 { o[3] = UInt8((alpha * 255).rounded()) }
            }
        }
    }
}

extension Float {
    /// A half float's bit pattern as a Float (no Float16 needed).
    init(halfBits h: UInt16) {
        let sign = UInt32(h >> 15) << 31
        let exponent = Int((h >> 10) & 0x1F)
        let mantissa = UInt32(h & 0x3FF)
        if exponent == 0 {
            self = (sign != 0 ? -1 : 1) * Float(mantissa) * Float(sign: .plus, exponent: -24, significand: 1)
        } else if exponent == 31 {
            self = Float(bitPattern: sign | 0x7F80_0000 | (mantissa << 13))
        } else {
            self = Float(bitPattern: sign | UInt32(exponent - 15 + 127) << 23 | (mantissa << 13))
        }
    }

    /// The nearest half float's bit pattern (overflow to infinity, NaN kept).
    static func halfBits(_ value: Float) -> UInt16 {
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        if value.isNaN { return sign | 0x7E00 }
        let magnitude = abs(value)
        if magnitude >= 65520 { return sign | 0x7C00 }
        if magnitude < Float(sign: .plus, exponent: -14, significand: 1) {
            // Subnormal halves: steps of 2^-24.
            return sign | UInt16((magnitude * 16_777_216).rounded(.toNearestOrEven))
        }
        let exponent = Int((bits >> 23) & 0xFF) - 127 + 15
        var mantissa = (bits & 0x7F_FFFF)
        // Round to nearest even on the 13 dropped bits.
        let dropped = mantissa & 0x1FFF
        mantissa >>= 13
        var result = UInt32(exponent) << 10 | mantissa
        if dropped > 0x1000 || (dropped == 0x1000 && (mantissa & 1) == 1) { result += 1 }
        return sign | UInt16(result)
    }
}
