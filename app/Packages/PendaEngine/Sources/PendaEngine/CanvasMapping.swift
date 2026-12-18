import Foundation

/// Where the canvas sits in a view, and conversions between view points and canvas pixels.
///
/// The canvas is fitted inside a margin with its aspect ratio kept and centred, snapped to whole
/// device pixels. View points have their origin at the top left, y down. The renderer and the input
/// both use this, so what you see is exactly where you touch.
public struct CanvasMapping: Sendable, Equatable {
    public struct Rect: Sendable, Equatable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    public let viewSize: SIMD2<Double>
    public let scale: Double
    public let canvasSize: SIMD2<Double>
    /// The canvas rectangle in view points.
    public let canvasRect: Rect

    /// - Parameters:
    ///   - viewWidth, viewHeight: The view size in points.
    ///   - scale: Device pixels per point.
    ///   - canvas: Canvas size in pixels.
    ///   - margin: Space around the canvas, in points.
    public init(viewWidth: Double, viewHeight: Double, scale: Double, canvas: GridSize, margin: Double) {
        let scale = scale > 0 ? scale : 1
        self.scale = scale
        viewSize = SIMD2(viewWidth, viewHeight)
        canvasSize = SIMD2(Double(canvas.width), Double(canvas.height))

        // Work in device pixels so the rectangle lands on whole pixels.
        let pixelsWide = viewWidth * scale
        let pixelsHigh = viewHeight * scale
        let marginPixels = margin * scale
        let availableWidth = max(pixelsWide - 2 * marginPixels, 1)
        let availableHeight = max(pixelsHigh - 2 * marginPixels, 1)
        let aspect = Double(canvas.width) / Double(canvas.height)
        let fittedWidth = max(min(availableWidth, availableHeight * aspect).rounded(.down), 1)
        let fittedHeight = max((fittedWidth / aspect).rounded(.down), 1)
        let left = ((pixelsWide - fittedWidth) / 2).rounded(.down)
        let top = ((pixelsHigh - fittedHeight) / 2).rounded(.down)

        canvasRect = Rect(x: left / scale, y: top / scale, width: fittedWidth / scale, height: fittedHeight / scale)
    }

    /// A canvas drawn at `rect` (view points; zoomed, step 4.7), its corners snapped to device
    /// pixels. The rectangle may reach past the view.
    public init(viewWidth: Double, viewHeight: Double, scale: Double, canvas: GridSize, rect: Rect) {
        let scale = scale > 0 ? scale : 1
        self.scale = scale
        viewSize = SIMD2(viewWidth, viewHeight)
        canvasSize = SIMD2(Double(canvas.width), Double(canvas.height))
        let left = (rect.x * scale).rounded(.down)
        let top = (rect.y * scale).rounded(.down)
        let width = max((rect.width * scale).rounded(), 1)
        let height = max((rect.height * scale).rounded(), 1)
        canvasRect = Rect(x: left / scale, y: top / scale, width: width / scale, height: height / scale)
    }

    /// Canvas pixels per view point.
    public var canvasPixelsPerPoint: Double { canvasSize.x / canvasRect.width }

    /// Canvas pixels for a point in the view. Not clamped.
    public func canvasPoint(fromView point: SIMD2<Double>) -> SIMD2<Double> {
        let local = point - SIMD2(canvasRect.x, canvasRect.y)
        return local / SIMD2(canvasRect.width, canvasRect.height) * canvasSize
    }

    /// The view point for canvas pixels.
    public func viewPoint(fromCanvas point: SIMD2<Double>) -> SIMD2<Double> {
        point / canvasSize * SIMD2(canvasRect.width, canvasRect.height) + SIMD2(canvasRect.x, canvasRect.y)
    }

    public func contains(canvasPoint point: SIMD2<Double>) -> Bool {
        point.x >= 0 && point.y >= 0 && point.x <= canvasSize.x && point.y <= canvasSize.y
    }

    /// Keeps a canvas point on the canvas.
    public func clamped(_ point: SIMD2<Double>) -> SIMD2<Double> {
        point.clamped(lowerBound: .zero, upperBound: canvasSize)
    }

    /// The canvas rectangle in normalised device coordinates: bottom-left and top-right corners.
    var normalizedDeviceRect: (min: SIMD2<Float>, max: SIMD2<Float>) {
        let left = canvasRect.x / viewSize.x * 2 - 1
        let right = (canvasRect.x + canvasRect.width) / viewSize.x * 2 - 1
        let top = 1 - canvasRect.y / viewSize.y * 2
        let bottom = 1 - (canvasRect.y + canvasRect.height) / viewSize.y * 2
        return (SIMD2(Float(left), Float(bottom)), SIMD2(Float(right), Float(top)))
    }
}
