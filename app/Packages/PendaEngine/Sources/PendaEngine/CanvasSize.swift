/// The canvas sizes the engine supports (step 4.4).
///
/// Any width and height from 1024 to 4096 px whose area is at most the landscape canvas's, 8.3
/// megapixels: frame cost grows with the area (every grid scales with the canvas at the same canvas
/// px per cell), so the 4K frame budget holds for every size allowed.
public enum CanvasSize {
    /// The shortest side allowed, px.
    public static let minimumSide = 1024
    /// The longest side allowed, px.
    public static let maximumSide = 4096
    /// The most pixels allowed: the landscape canvas's 3840 × 2160 = 8 294 400.
    public static let maximumPixels = PendaRenderer.canvasWidth * PendaRenderer.canvasHeight

    /// Landscape 3840 × 2160 (the standard canvas), portrait 2160 × 3840 and square 2880 × 2880.
    public static let landscape = GridSize(width: PendaRenderer.canvasWidth, height: PendaRenderer.canvasHeight)
    public static let portrait = GridSize(width: PendaRenderer.canvasHeight, height: PendaRenderer.canvasWidth)
    public static let square = GridSize(width: 2880, height: 2880)

    /// What is wrong with one side.
    public enum SideProblem: Sendable, Equatable {
        case tooShort
        case tooLong
    }

    /// The side's problem, nil when it is allowed.
    public static func problem(side: Int) -> SideProblem? {
        side < minimumSide ? .tooShort : side > maximumSide ? .tooLong : nil
    }

    /// True when both sides are allowed and the area is at most `maximumPixels`.
    public static func isValid(width: Int, height: Int) -> Bool {
        problem(side: width) == nil && problem(side: height) == nil && hasAllowedArea(width: width, height: height)
    }

    /// True when `width × height` is at most `maximumPixels`.
    public static func hasAllowedArea(width: Int, height: Int) -> Bool {
        let (area, overflow) = width.multipliedReportingOverflow(by: height)
        return !overflow && area <= maximumPixels
    }

    /// The largest allowed size with the shape `width : height` (each side at most `maximumSide`,
    /// the area at most `maximumPixels`), rounded down to whole pixels.
    public static func largest(aspect width: Double, _ height: Double) -> GridSize {
        let ratio = width / height
        var h = min((Double(maximumPixels) / ratio).squareRoot(), Double(maximumSide), Double(maximumSide) / ratio)
        var w = h * ratio
        w.round(.down)
        h.round(.down)
        while Int(w) * Int(h) > maximumPixels { h -= 1 }
        return GridSize(width: Int(w), height: Int(h))
    }
}
