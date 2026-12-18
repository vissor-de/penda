import CoreGraphics

/// The canvas's zoom and pan (step 4.7, StudioZoomIn and StudioZoomOut): a multiple of the fit
/// (1 is the canvas fitted beside the open panel) and the canvas centre's offset from the fit's,
/// in points. Zooming keeps the point under the cursor still; panning keeps a zoomed canvas over
/// the window (and a small one inside it), and a canvas at or under the fit stays centred.
public struct CanvasZoom: Sendable, Equatable {
    public var zoom: CGFloat = 1
    public var pan: CGSize = .zero

    /// The readout's stops, percent of the canvas's own pixels (display pixels per canvas pixel).
    public static let stops: [CGFloat] = [25, 33, 50, 67, 100, 150, 200, 300, 400, 600, 800]
    public static let minimumPercent: CGFloat = 25
    public static let maximumPercent: CGFloat = 800

    public init(zoom: CGFloat = 1, pan: CGSize = .zero) {
        self.zoom = zoom
        self.pan = pan
    }

    public var isFit: Bool { zoom == 1 && pan == .zero }

    /// The canvas rectangle shown, from the fitted one.
    public func rect(fit: CGRect) -> CGRect {
        let size = CGSize(width: fit.width * zoom, height: fit.height * zoom)
        return CGRect(x: fit.midX + pan.width - size.width / 2, y: fit.midY + pan.height - size.height / 2,
                      width: size.width, height: size.height)
    }

    /// The percent the fit shows the canvas at.
    public static func fitPercent(fit: CGRect, canvasPixels: CGSize, displayScale: CGFloat) -> CGFloat {
        guard canvasPixels.width > 0 else { return 100 }
        return fit.width * displayScale / canvasPixels.width * 100
    }

    /// The zoom for a percent, kept to 25–800% (the fit itself is always allowed).
    public static func zoom(forPercent percent: CGFloat, fitPercent: CGFloat) -> CGFloat {
        guard fitPercent > 0 else { return 1 }
        return min(max(percent, minimumPercent), maximumPercent) / fitPercent
    }

    /// The percent shown.
    public func percent(fitPercent: CGFloat) -> CGFloat { fitPercent * zoom }

    /// The next stop above the shown percent (zoom in), or below it (zoom out).
    public func steppedZoom(in direction: Int, fitPercent: CGFloat) -> CGFloat {
        let shown = percent(fitPercent: fitPercent)
        let tolerance: CGFloat = 0.5
        let target = direction > 0
            ? Self.stops.first { $0 > shown + tolerance } ?? Self.maximumPercent
            : Self.stops.last { $0 < shown - tolerance } ?? Self.minimumPercent
        return Self.zoom(forPercent: target, fitPercent: fitPercent)
    }

    /// Zooms to `newZoom` keeping `anchor` (a window point) over the same canvas point.
    public mutating func zoom(to newZoom: CGFloat, around anchor: CGPoint, fit: CGRect, window: CGSize) {
        guard zoom > 0, newZoom > 0 else { return }
        let centre = CGPoint(x: fit.midX + pan.width, y: fit.midY + pan.height)
        let ratio = newZoom / zoom
        let moved = CGPoint(x: anchor.x - (anchor.x - centre.x) * ratio, y: anchor.y - (anchor.y - centre.y) * ratio)
        zoom = newZoom
        pan = CGSize(width: moved.x - fit.midX, height: moved.y - fit.midY)
        clamp(fit: fit, window: window)
    }

    /// Moves the canvas by `delta` points (two-finger scroll, space-drag).
    public mutating func pan(by delta: CGSize, fit: CGRect, window: CGSize) {
        pan.width += delta.width
        pan.height += delta.height
        clamp(fit: fit, window: window)
    }

    /// Keeps the pan in bounds: none at or under the fit; past it, on each axis the canvas covers
    /// the window where it is larger, and stays inside it where it is smaller.
    public mutating func clamp(fit: CGRect, window: CGSize) {
        guard zoom > 1 else {
            pan = .zero
            return
        }
        let size = CGSize(width: fit.width * zoom, height: fit.height * zoom)
        func axis(_ centre: CGFloat, _ length: CGFloat, _ span: CGFloat) -> CGFloat {
            let a = length / 2, b = span - length / 2
            return min(max(centre, min(a, b)), max(a, b))
        }
        let x = axis(fit.midX + pan.width, size.width, window.width)
        let y = axis(fit.midY + pan.height, size.height, window.height)
        pan = CGSize(width: x - fit.midX, height: y - fit.midY)
    }

    /// The window's view of the canvas, as a share of it (0...1 each way), for the navigator.
    public func visibleShare(fit: CGRect, window: CGSize) -> CGRect {
        let shown = rect(fit: fit)
        guard shown.width > 0, shown.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let visible = shown.intersection(CGRect(origin: .zero, size: window))
        guard !visible.isNull else { return .zero }
        return CGRect(x: (visible.minX - shown.minX) / shown.width, y: (visible.minY - shown.minY) / shown.height,
                      width: visible.width / shown.width, height: visible.height / shown.height)
    }
}
