import CoreGraphics

private typealias T = PendaTokens

/// Where the dock sits (step DK1, Settings > Interface): at the top by default, where the camera
/// sees a hand best; the bottom keeps the earlier layout.
public enum DockPosition: String, Sendable, Codable, CaseIterable {
    case top
    case bottom

    public var title: String { self == .top ? "Top" : "Bottom" }
}

/// The row the dock takes (step DK1).
public enum DockRow: Sendable, Equatable {
    /// Bottom centre (DockPosition.bottom): the earlier layout.
    case bottom
    /// Top centre, between the document bar and the action bar.
    case topRow
    /// Top centre on a second row, under the top bars (the window is too narrow to share).
    case secondRow

    public var isTop: Bool { self != .bottom }
}

/// Where the studio puts its panel and its canvas (step 4.2). Pure geometry, in points.
public enum StudioGeometry {
    /// Where the canvas view goes (step Z1): at the fit it hugs the canvas (plus the margin);
    /// zoomed, it covers the window and the canvas is drawn at `shownRect` inside it. One view,
    /// so zoom never changes its identity.
    public struct CanvasPlacement: Equatable, Sendable {
        public var frame: CGSize
        public var centre: CGPoint
        public var shownRect: CGRect?
    }

    public static func canvasPlacement(zoom: CanvasZoom, fit: CGRect, window: CGSize, margin: CGFloat) -> CanvasPlacement {
        if zoom.isFit {
            return CanvasPlacement(frame: CGSize(width: fit.width + 2 * margin, height: fit.height + 2 * margin),
                                   centre: CGPoint(x: fit.midX, y: fit.midY), shownRect: nil)
        }
        return CanvasPlacement(frame: window, centre: CGPoint(x: window.width / 2, y: window.height / 2),
                               shownRect: zoom.rect(fit: fit))
    }

    /// Where a panel sits: against an edge of the window, between the bars.
    public enum Placement: Sendable, Equatable {
        /// Right of the canvas, centred in the window (tool panels).
        case right
        /// Under the top-right bar (physics).
        case topRight
        /// Under the top-left bar (material picker).
        case topLeft
        /// Centred above the dock (palette, All tools).
        case bottom
    }

    /// The bars' band at the top and the bottom: margin, bar and the gap below it.
    public static var band: CGFloat { T.Layout.windowMargin + T.Layout.barHeight + T.Layout.panelGap }

    // MARK: Hand pill (step QL1)

    /// Step QL1: the hand pill's top (the distance pill and the hand hints, one at a time): top
    /// centre, under the top bars and the dock's row when it is on top; a notice showing there
    /// takes that place, and the pill goes a bar and a gap lower.
    public static func handPillTop(dock: DockRow, notice: Bool) -> CGFloat {
        band + hudShift(dock) + (notice ? T.Layout.barHeight + T.Layout.panelGap : 0)
    }

    /// Step QL1: the hand pill's frame for a pill `size`, centred across a `window`, kept inside
    /// its margin.
    public static func handPillFrame(size: CGSize, window: CGSize, dock: DockRow, notice: Bool = false) -> CGRect {
        let width = min(size.width, max(window.width - 2 * T.Layout.windowMargin, 0))
        return CGRect(x: (window.width - width) / 2, y: handPillTop(dock: dock, notice: notice), width: width, height: size.height)
    }

    // MARK: Dock (step DK1)

    /// The dock's row: with the dock on top, it shares the top row when it clears both bars by a
    /// panel gap, centred in a window `window.width` wide; otherwise it takes a second row.
    /// `documentBar`, `actionBar` and `dock` are the measured widths.
    public static func dockRow(_ position: DockPosition, window: CGSize, documentBar: CGFloat, actionBar: CGFloat,
                               dock: CGFloat) -> DockRow {
        guard position == .top else { return .bottom }
        let margin = T.Layout.windowMargin, gap = T.Layout.panelGap
        let left = (window.width - dock) / 2, right = (window.width + dock) / 2
        let clearsDocument = left - (margin + documentBar) >= gap
        let clearsAction = (window.width - margin - actionBar) - right >= gap
        return clearsDocument && clearsAction ? .topRow : .secondRow
    }

    /// The dock's top: windowMargin from the window's top on the top row, under the top bars and a
    /// panel gap on the second, standing windowMargin above the bottom edge at the bottom.
    public static func dockTop(_ row: DockRow, window: CGSize) -> CGFloat {
        switch row {
        case .bottom: window.height - T.Layout.windowMargin - T.Layout.barHeight
        case .topRow: T.Layout.windowMargin
        case .secondRow: T.Layout.windowMargin + T.Layout.barHeight + T.Layout.panelGap
        }
    }

    /// The dock's frame, centred across the window, `width` wide.
    public static func dockFrame(_ row: DockRow, width: CGFloat, window: CGSize) -> CGRect {
        CGRect(x: (window.width - width) / 2, y: dockTop(row, window: window), width: width, height: T.Layout.barHeight)
    }

    /// Where things that open from the top dock start: a panel gap under the dock. With the dock
    /// at the bottom, the band under the top bars.
    public static func topBand(_ row: DockRow) -> CGFloat {
        row.isTop ? dockTop(row, window: .zero) + T.Layout.barHeight + T.Layout.panelGap : band
    }

    /// How far the top-centre pills (status, notice, debug, hint, guide) move down so they stay
    /// under the dock: on the top row a pill's row for the status pill (it gives the bars' row to
    /// the dock), on the second row the dock's row as well.
    public static func hudShift(_ row: DockRow) -> CGFloat {
        let step = T.Layout.barHeight + T.Layout.panelGap
        switch row {
        case .bottom: return 0
        case .topRow: return step
        case .secondRow: return 2 * step
        }
    }

    /// The room a sheet centred on the dock may grow in. Dock at the bottom: from the gap under the
    /// top bar to the gap above the dock (the Colour sheet stands on its bottom edge, step
    /// C6-fix). Dock on top (DK1): from the gap under the dock to the window margin (it hangs from
    /// its top edge).
    public static func sheetArea(width: CGFloat, window: CGSize, dock: DockRow = .bottom) -> CGRect {
        guard dock.isTop else {
            return CGRect(x: (window.width - width) / 2, y: band, width: width, height: max(window.height - 2 * band, 0))
        }
        let top = topBand(dock)
        return CGRect(x: (window.width - width) / 2, y: top, width: width,
                      height: max(window.height - T.Layout.windowMargin - top, 0))
    }

    /// The panel's frame in a window of `window` size. With the dock on top (DK1), a sheet from
    /// the dock (`.bottom`) hangs a panel gap under it; on the dock's second row the panels under
    /// the top bars hang under the dock's row too (it would cover them), and a centred panel stays
    /// clear of it; they may reach the window margin.
    public static func panelFrame(_ placement: Placement, size: CGSize, window: CGSize, dock: DockRow = .bottom) -> CGRect {
        let margin = T.Layout.windowMargin
        let top = dock == .secondRow ? topBand(dock) : band
        switch placement {
        case .right:
            var y = (window.height - size.height) / 2
            if dock == .secondRow { y = max(y, min(top, window.height - margin - size.height)) }
            return CGRect(x: window.width - margin - size.width, y: y, width: size.width, height: size.height)
        case .topRight:
            return CGRect(x: window.width - margin - size.width, y: top, width: size.width, height: size.height)
        case .topLeft:
            return CGRect(x: margin, y: top, width: size.width, height: size.height)
        case .bottom:
            let y = dock.isTop ? topBand(dock) : window.height - band - size.height
            return CGRect(x: (window.width - size.width) / 2, y: y, width: size.width, height: size.height)
        }
    }

    /// The area the canvas may use (step FT1): the window inset by its margin on every side. The
    /// bars, dock, corner chips and every panel and sheet float over the canvas (FT2: an open side
    /// panel no longer moves or shrinks it).
    public static func freeArea(window: CGSize) -> CGRect {
        let margin = T.Layout.windowMargin
        return CGRect(x: margin, y: margin, width: max(0, window.width - 2 * margin), height: max(0, window.height - 2 * margin))
    }

    /// Step HM4: hand space, the window inset by its margin on every side (in full screen, the
    /// full-screen window, inset the same way). The bars, dock and panels all lie inside it.
    public static func handArea(window: CGSize) -> CGRect {
        CGRect(origin: .zero, size: window).insetBy(dx: PendaTokens.Layout.windowMargin, dy: PendaTokens.Layout.windowMargin)
    }

    /// The canvas at the fit (steps FT1, FT2): as large as the free area holds, keeping its aspect
    /// ratio, centred in the window, whatever panel or sheet is open.
    public static func canvasRect(window: CGSize, canvasPixels: CGSize) -> CGRect {
        guard canvasPixels.width > 0, canvasPixels.height > 0 else { return .zero }
        let free = freeArea(window: window)
        let scale = min(free.width / canvasPixels.width, free.height / canvasPixels.height)
        let size = CGSize(width: max(0, canvasPixels.width * scale), height: max(0, canvasPixels.height * scale))
        return CGRect(x: (window.width - size.width) / 2, y: (window.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// Full screen with the bars hiding (FullScreen board): the canvas as large as the window
    /// holds, centred, with no margin.
    public static func immersiveRect(window: CGSize, canvasPixels: CGSize) -> CGRect {
        guard canvasPixels.width > 0, canvasPixels.height > 0 else { return .zero }
        let scale = min(window.width / canvasPixels.width, window.height / canvasPixels.height)
        let size = CGSize(width: canvasPixels.width * scale, height: canvasPixels.height * scale)
        return CGRect(x: (window.width - size.width) / 2, y: (window.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// The zoom the canvas is shown at: its width in display pixels over its own width.
    public static func zoomPercent(canvas: CGRect, canvasPixels: CGSize, displayScale: CGFloat) -> Int {
        guard canvasPixels.width > 0 else { return 100 }
        return Int((canvas.width * displayScale / canvasPixels.width * 100).rounded())
    }
}
