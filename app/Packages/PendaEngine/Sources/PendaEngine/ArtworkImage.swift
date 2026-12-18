import CoreGraphics
import Metal
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An artwork's picture as an image (step 4.7): the thumbnail the Gallery shows.
public enum ArtworkImage {
    /// The thumbnail's long side, px.
    public static let thumbnailLongSide = 512

    /// The thumbnail's size for `canvas`: `longSide` on the long side, the canvas's shape.
    public static func thumbnailSize(canvas: GridSize, longSide: Int = thumbnailLongSide) -> GridSize {
        let long = Double(max(canvas.width, canvas.height))
        let scale = Double(longSide) / long
        return GridSize(width: max(Int((Double(canvas.width) * scale).rounded()), 1),
                        height: max(Int((Double(canvas.height) * scale).rounded()), 1))
    }

    /// A picture from linear Display P3 RGBA half floats (bit patterns, rows from the top).
    public static func image(halfFloats pixels: [UInt16], width: Int, height: Int) -> CGImage? {
        guard pixels.count >= width * height * 4,
              let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) else { return nil }
        var opaque = pixels
        for index in stride(from: 3, to: opaque.count, by: 4) { opaque[index] = 0x3C00 }
        let data = opaque.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder16Little.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: width * 8,
                       space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)
    }

    /// PNG bytes of a picture, in Display P3 (8 bits a channel).
    public static func png(_ image: CGImage) throws -> Data {
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ArtworkStateError.noStaging
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let flattened = context.makeImage() else { throw ArtworkStateError.noStaging }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw ArtworkStateError.noStaging
        }
        CGImageDestinationAddImage(destination, flattened, nil)
        guard CGImageDestinationFinalize(destination) else { throw ArtworkStateError.noStaging }
        return data as Data
    }

    public static func png(halfFloats pixels: [UInt16], width: Int, height: Int) throws -> Data {
        guard let image = image(halfFloats: pixels, width: width, height: height) else { throw ArtworkStateError.noStaging }
        return try png(image)
    }
}

/// A picture of the canvas: linear Display P3 RGBA half floats, rows from the top (step 4.7).
public struct ArtworkPicture: Sendable {
    public let width: Int
    public let height: Int
    public let halfFloats: [UInt16]

    public init(width: Int, height: Int, halfFloats: [UInt16]) {
        self.width = width
        self.height = height
        self.halfFloats = halfFloats
    }

    public var image: CGImage? { ArtworkImage.image(halfFloats: halfFloats, width: width, height: height) }
    public func png() throws -> Data { try ArtworkImage.png(halfFloats: halfFloats, width: width, height: height) }
}

/// A picture's buffers, kept until its copy is read.
final class PictureReadback: @unchecked Sendable {
    let buffer: any MTLBuffer
    let uniforms: any MTLBuffer
    init(buffer: any MTLBuffer, uniforms: any MTLBuffer) {
        self.buffer = buffer
        self.uniforms = uniforms
    }
}
