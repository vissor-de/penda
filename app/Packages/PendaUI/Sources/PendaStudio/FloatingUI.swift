import PendaUI

/// Step KB1: what floats over the canvas and goes when the canvas is clicked or pinched: the
/// Colour and All tools sheets, the material picker, and a popover menu (a preset's or a
/// collection's "…"). The tool and physics panels are not floating: with one open, the canvas
/// paints as usual.
public struct FloatingUI: Sendable, Equatable {
    public var panel: StudioPanel
    /// A popover menu is open.
    public var popover: Bool

    public init(panel: StudioPanel, popover: Bool = false) {
        self.panel = panel
        self.popover = popover
    }

    /// A sheet-like panel: it floats and closes from the canvas.
    public var hasSheet: Bool { panel.isSheet || panel == .material }

    public var isOpen: Bool { hasSheet || popover }

    /// What a press on the canvas does.
    public enum CanvasPress: Sendable, Equatable {
        /// Close what floats; the press is used up (no stroke, no pick, no tool).
        case close
        /// Paint (or whatever the tool does), as with nothing open.
        case paint
    }

    public var canvasPress: CanvasPress { isOpen ? .close : .paint }

    /// After a canvas press closed it: popovers shut, a sheet-like panel closed, a side panel
    /// left as it was.
    public func closed() -> FloatingUI {
        FloatingUI(panel: hasSheet ? .none : panel, popover: false)
    }
}
