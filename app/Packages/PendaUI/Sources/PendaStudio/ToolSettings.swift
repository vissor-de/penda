import PendaEngine

/// The engine's tool settings as the studio's panels see them (step 4.2): the tool, the Brush
/// panel's values, the ink slot and the material's live params. The app copies them from the
/// renderer and writes them back after a panel changes them.
public struct ToolSettings: Equatable, Sendable {
    public var tool: Tool
    public var brush: BrushSettings
    public var inkSlot: Int
    public var material: MaterialParams
    /// The other tool panels' engine settings (step 4.3).
    public var options: ToolOptions
    /// The current ink slot's weight on a liquid seen from the side, nil elsewhere (step 4.3), and
    /// the bundled ink's, round which its slider's range sits.
    public var inkWeight: Float?
    public var bundledInkWeight: Float?
    /// The marbling pattern lifted last (the Comb panel lights it).
    public var pattern: MarblingPattern
    /// The canvas's short side, px (step 4.4): drop and finger sizes, a fraction of it, read in px.
    public var canvasShortSide: Float

    public init(tool: Tool = .dropper, brush: BrushSettings = .defaults(for: .round), inkSlot: Int = 0,
                material: MaterialParams, options: ToolOptions = ToolOptions(), inkWeight: Float? = nil,
                bundledInkWeight: Float? = nil, pattern: MarblingPattern = .free,
                canvasShortSide: Float = ToolPanels.standardShortSide) {
        self.tool = tool
        self.brush = brush
        self.inkSlot = inkSlot
        self.material = material
        self.options = options
        self.inkWeight = inkWeight
        self.bundledInkWeight = bundledInkWeight
        self.pattern = pattern
        self.canvasShortSide = canvasShortSide
    }

    /// Ink weight applies on a liquid seen from the side: there ink sinks or floats.
    public static func hasInkWeight(_ material: MaterialParams) -> Bool {
        material.isLiquid && material.topView == nil
    }

    /// Chooses `tool` as the renderer does: a new brush type takes that type's size and keeps the
    /// water, pigment and Wet on wet.
    public mutating func select(_ tool: Tool) {
        if let type = tool.brushType, type != brush.type {
            var settings = BrushSettings.defaults(for: type)
            settings.water = brush.water
            settings.pigment = brush.pigment
            settings.wetOnWet = brush.wetOnWet
            brush = settings
        }
        self.tool = tool
    }

    /// The brush's size as strokes use it: on paint an untouched size is the type's paint size.
    public var effectiveBrushSize: Float {
        material.isPaint && brush.size == brush.type.defaultSize ? brush.type.paintSize : brush.size
    }
}

/// Changes the settings: the app applies the change to the renderer; tests and snapshots to a copy.
public typealias ToolSettingsUpdate = @MainActor (_ change: (inout ToolSettings) -> Void) -> Void

/// Where a material's settings sit, for the panels.
extension MaterialParams {
    var isMarblingBath: Bool { marbling != nil }
    var isLiquid: Bool { paper == nil && !isPaint && marbling == nil }
}

/// A slider's range over an engine value: linear, or logarithmic for sizes and strengths that
/// span several times their default.
struct ParamRange {
    let low: Float
    let high: Float
    let logarithmic: Bool

    static func linear(_ low: Float, _ high: Float) -> ParamRange { ParamRange(low: low, high: high, logarithmic: false) }
    static func log(_ low: Float, _ high: Float) -> ParamRange { ParamRange(low: low, high: high, logarithmic: true) }

    /// A quarter to four times `value` (the material's own setting sits in the middle).
    static func around(_ value: Float) -> ParamRange { .log(value / Self.spread, value * Self.spread) }
    static let spread: Float = 4

    func fraction(_ value: Float) -> Double {
        guard high > low else { return 0 }
        let clamped = min(max(value, low), high)
        let f = logarithmic ? Foundation.log(clamped / low) / Foundation.log(high / low) : (clamped - low) / (high - low)
        return Double(f)
    }

    func value(_ fraction: Double) -> Float {
        let f = Float(min(max(fraction, 0), 1))
        return logarithmic ? low * pow(high / low, f) : low + (high - low) * f
    }
}

import Foundation
