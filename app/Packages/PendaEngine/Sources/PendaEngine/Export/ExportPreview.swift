import CoreGraphics
import Foundation
import simd

/// The Export sheet's previews of machine output (step 4.8): the relief lit from the top left,
/// and the plot's lines drawn in their inks on white.
public enum ExportPreview {
    /// The relief's heights (0...1, `width` × `height`) shaded as a grey model lit from the top left.
    public static func relief(_ heights: [Float], width: Int, height: Int, invert: Bool = false) -> CGImage? {
        guard width > 1, height > 1, heights.count == width * height else { return nil }
        let highest = max(heights.max() ?? 1, 1e-6)
        func h(_ x: Int, _ y: Int) -> Float {
            let value = heights[min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)] / highest
            return invert ? 1 - value : value
        }
        let light = simd_normalize(SIMD3<Float>(-1, -1, 1.4))
        let relief = Float(width) * 0.04
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let dx = (h(x + 1, y) - h(x - 1, y)) * relief, dy = (h(x, y + 1) - h(x, y - 1)) * relief
                let normal = simd_normalize(SIMD3<Float>(-dx, -dy, 1))
                let shade = 0.25 + 0.75 * max(simd_dot(normal, light), 0) + 0.1 * h(x, y)
                let value = UInt8(min(max(shade * 0.78, 0), 1) * 255)
                let k = (y * width + x) * 4
                pixels[k] = value
                pixels[k + 1] = value
                pixels[k + 2] = UInt8(min(Float(value) * 1.02, 255))
            }
        }
        return image(pixels, width: width, height: height)
    }

    /// The plot: every layer's paths stroked in its ink on white, `width` px wide for a page
    /// `pageWidth` × `pageHeight` mm.
    public static func vectors(_ layers: [Vectoriser.Layer], pageWidth: Double, pageHeight: Double, width: Int,
                               lineWidth: Double) -> CGImage? {
        let height = max(Int((Double(width) * pageHeight / pageWidth).rounded()), 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let scale = Double(width) / pageWidth
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(scale), y: CGFloat(-scale))
        context.setLineWidth(CGFloat(max(lineWidth, 1 / scale)))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for layer in layers {
            let hex = layer.colorHex
            context.setStrokeColor(CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1))
            for level in layer.levels {
                for path in level {
                    guard let first = path.points.first else { continue }
                    context.move(to: CGPoint(x: first.x, y: first.y))
                    for point in path.points.dropFirst() { context.addLine(to: CGPoint(x: point.x, y: point.y)) }
                    if path.closed { context.closePath() }
                }
                context.strokePath()
            }
        }
        return context.makeImage()
    }

    static func image(_ pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
