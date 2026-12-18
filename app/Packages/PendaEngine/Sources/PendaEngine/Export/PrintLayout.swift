import CoreGraphics
import Foundation

/// The paper sizes a picture prints at (step 4.8), in millimetres, portrait.
public enum PaperSize: Sendable, Equatable, Hashable, Codable {
    case a4
    case a3
    case a2
    case letter
    case custom(width: Double, height: Double)

    public static let standard: [PaperSize] = [.a4, .a3, .a2, .letter]
    /// A custom side, millimetres: at 300 dpi the long side stays under Metal's 16 384 px.
    public static let customRange: ClosedRange<Double> = 50...1000

    /// Width and height in mm, short side first for the standard sizes.
    public var millimetres: (width: Double, height: Double) {
        switch self {
        case .a4: (210, 297)
        case .a3: (297, 420)
        case .a2: (420, 594)
        case .letter: (215.9, 279.4)
        case let .custom(width, height):
            (min(max(width, Self.customRange.lowerBound), Self.customRange.upperBound),
             min(max(height, Self.customRange.lowerBound), Self.customRange.upperBound))
        }
    }

    public var name: String {
        switch self {
        case .a4: "A4"
        case .a3: "A3"
        case .a2: "A2"
        case .letter: "Letter"
        case .custom: "Custom"
        }
    }
}

/// Where a picture lies on its output (step 4.8): the whole output in pixels, and the canvas's
/// rectangle in them. A print also has its page in millimetres, trim and bleed.
public struct PrintLayout: Sendable, Equatable {
    /// Margin round the picture on a print without bleed (the ExportPrint board: 34 px of a
    /// 720 px A3 sheet, about 20 mm).
    public static let margin = 20.0
    /// Bleed past the trim when it is on, and the crop marks' length and gap from the trim.
    public static let bleed = 3.0
    public static let markLength = 5.0
    public static let markOffset = 3.0
    /// The highest print resolution offered.
    public static let maximumDPI = 300.0

    /// The output's pixels: the page (with its bleed) for a print.
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// The canvas in output pixels (top-left origin); it may reach past the output (bleed).
    public var canvasRect: CanvasMapping.Rect
    /// Pixels per inch written into the file.
    public var dpi: Double
    /// A print: the trimmed page in mm, and whether bleed and crop marks are on.
    public var trim: (width: Double, height: Double)?
    public var hasBleed: Bool

    /// The canvas alone at `pixels` long side (Canvas, 4K, 8K): no margin, 72 dpi.
    public static func canvas(_ canvas: GridSize, longSide: Int? = nil) -> PrintLayout {
        let long = Double(longSide ?? canvas.longSide)
        let scale = long / Double(canvas.longSide)
        let width = max(Int((Double(canvas.width) * scale).rounded()), 1)
        let height = max(Int((Double(canvas.height) * scale).rounded()), 1)
        return PrintLayout(pixelWidth: width, pixelHeight: height,
                           canvasRect: CanvasMapping.Rect(x: 0, y: 0, width: Double(width), height: Double(height)),
                           dpi: 72, trim: nil, hasBleed: false)
    }

    /// A print on `paper` at `dpi`, turned to the canvas's orientation. Without bleed the canvas
    /// fits inside the margin, centred, on white; with bleed it covers the page and the bleed.
    public static func print(_ canvas: GridSize, paper: PaperSize, dpi: Double, bleed: Bool) -> PrintLayout {
        let dpi = min(max(dpi, 1), maximumDPI)
        var (width, height) = paper.millimetres
        if (canvas.width > canvas.height) != (width > height), canvas.width != canvas.height { swap(&width, &height) }
        let extra = bleed ? Self.bleed : 0
        let pixels = { (mm: Double) in Int((mm / 25.4 * dpi).rounded()) }
        let pixelWidth = pixels(width + 2 * extra)
        let pixelHeight = pixels(height + 2 * extra)
        let aspect = Double(canvas.width) / Double(canvas.height)
        let rect: CanvasMapping.Rect
        if bleed {
            // Cover the whole output; the canvas's overflow is cut off.
            let w = max(Double(pixelWidth), Double(pixelHeight) * aspect).rounded(.up)
            let h = (w / aspect).rounded(.up)
            rect = CanvasMapping.Rect(x: ((Double(pixelWidth) - w) / 2).rounded(.down),
                                      y: ((Double(pixelHeight) - h) / 2).rounded(.down), width: w, height: h)
        } else {
            let margin = Double(pixels(Self.margin))
            let availableWidth = Double(pixelWidth) - 2 * margin
            let availableHeight = Double(pixelHeight) - 2 * margin
            let w = min(availableWidth, availableHeight * aspect).rounded(.down)
            let h = (w / aspect).rounded(.down)
            rect = CanvasMapping.Rect(x: ((Double(pixelWidth) - w) / 2).rounded(.down),
                                      y: ((Double(pixelHeight) - h) / 2).rounded(.down), width: w, height: h)
        }
        return PrintLayout(pixelWidth: pixelWidth, pixelHeight: pixelHeight, canvasRect: rect, dpi: dpi,
                           trim: (width, height), hasBleed: bleed)
    }

    /// The part of the output the canvas covers (its picture in a PDF), in output pixels.
    public var pictureRect: (x: Int, y: Int, width: Int, height: Int) {
        let left = max(Int(canvasRect.x), 0), top = max(Int(canvasRect.y), 0)
        let right = min(Int(canvasRect.x + canvasRect.width), pixelWidth)
        let bottom = min(Int(canvasRect.y + canvasRect.height), pixelHeight)
        return (left, top, max(right - left, 1), max(bottom - top, 1))
    }

    public static func == (a: PrintLayout, b: PrintLayout) -> Bool {
        a.pixelWidth == b.pixelWidth && a.pixelHeight == b.pixelHeight && a.canvasRect == b.canvasRect && a.dpi == b.dpi
            && a.trim?.width == b.trim?.width && a.trim?.height == b.trim?.height && a.hasBleed == b.hasBleed
    }
}
