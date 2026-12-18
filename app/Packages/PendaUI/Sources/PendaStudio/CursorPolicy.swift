import Foundation

/// Where the pointer is, for the cursor.
public enum CursorRegion: Sendable, CaseIterable {
    /// Over the canvas itself, with nothing of the interface on top.
    case canvas
    /// Over a bar, the dock, a chip, a panel or a pill, even where it lies over the canvas.
    case interface
    /// Outside the window, or the window is not in front.
    case outside
}

/// What covers the studio: a sheet, a dialog or a menu takes the pointer away from the canvas.
public enum CursorCover: Sendable, CaseIterable {
    case none
    /// A sheet or dialog (Settings, About, Export, a confirm, a camera dialog, All tools, the
    /// print sheet).
    case sheet
    /// A menu is open (the menu bar or a pop-up).
    case menu
}

/// The tool in hand, for the cursor: whether it paints on this material.
public enum CursorTool: Sendable, CaseIterable {
    /// It changes the material: the hover ring stands in for the cursor.
    case paints
    /// It does nothing here (or none is chosen): the arrow stays.
    case none
}

/// When the system cursor hides (fix-1): only over the canvas, with a painting tool, while
/// nothing covers the studio. Everywhere else the system arrow shows (the I-beam in text fields).
public enum CursorPolicy {
    public static func hidesSystemCursor(region: CursorRegion, cover: CursorCover, tool: CursorTool) -> Bool {
        region == .canvas && cover == .none && tool == .paints
    }
}

/// Keeps NSCursor's hide and unhide balanced: it says when to call each, and only on a change, so
/// the cursor is never hidden twice or left hidden.
public struct CursorVisibility: Sendable, Equatable {
    public enum Change: Sendable, Equatable {
        case hide
        case unhide
    }

    public private(set) var isHidden = false

    public init() {}

    /// The cursor should be hidden or shown now: the call to make, if any.
    public mutating func set(hidden: Bool) -> Change? {
        guard hidden != isHidden else { return nil }
        isHidden = hidden
        return hidden ? .hide : .unhide
    }

    /// Applies the policy.
    public mutating func update(region: CursorRegion, cover: CursorCover, tool: CursorTool) -> Change? {
        set(hidden: CursorPolicy.hidesSystemCursor(region: region, cover: cover, tool: tool))
    }
}
