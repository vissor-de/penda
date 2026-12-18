import Foundation
import simd

/// Blotting paper (steps 3.51 to 3.53): a crumpled tissue or folded blotter pressed onto a wet wash
/// drinks its standing water and most of the pigment floating in it, leaving a soft, pale tint of
/// the colour (never bare paper) with a faint fibre texture, fading into the wash around. The longer
/// it is held, the more it lifts. Pigment already settled or stained stays; dye that stains is held
/// by the paper's fibres even in the water, so a staining ink lifts less. It leaves the paper damp,
/// so the wash around blends into the lift. Dry paint has no water and does not lift; the pen's India
/// ink lifts while wet; graphite never lifts. Watercolour paper, rice paper and silk.
///
/// The blob (step 3.53): an ellipse about 140 × 100 canvas px whose radius varies by about ±15 to
/// 20% around it (fixed for each press), its lift ramping from full in the middle to nothing at the
/// outline over 30 px.
public enum BlotModel {
    /// On watercolour paper (step P3) the blotter also lifts the settled pigment loose in paper
    /// that is wet or damp: this many times the share of the water it drinks.
    static let paperLift: Float = 0.07
    /// The ellipse's size, canvas px.
    public static let size = SIMD2<Float>(140, 100)
    /// The hover ring's radius, canvas px: around the blob (its half long axis and its wobble).
    static var ringRadius: Float { 0.5 * size.x * 1.25 }
    /// The lift's ramp inside the outline, canvas px (30, not 15: the wider ramp spreads the wash
    /// that runs back in, so no beads collect along the edge).
    public static let ramp: Float = 30
    /// How it drinks: the water under its full press falls with this time constant, seconds, at the
    /// depth of a wash; faster in deeper water, slower as the paper nears dry.
    public static let timeConstant: Float = 0.8
    /// The surface simulation's stamp slot for the blotter (SurfaceSimulation sends it to surfaceBlot).
    static let slot: Int32 = 8

    /// One step's press of the blob at `point` (canvas px) for `dt` seconds, at `pressure`; `seed`
    /// sets its outline and fibres. On the surface grid (`cellsPerPixel` cells a canvas px).
    static func stamp(at point: SIMD2<Float>, seed: Float, pressure: Float, dt: Float, cellsPerPixel: Float) -> BrushStamp {
        let axes = 0.5 * size * cellsPerPixel
        // Reach: the long half axis with its wobble, and a margin.
        let reach = axes.x * 1.3 + 4 * cellsPerPixel
        var stamp = BrushStamp(position: point * cellsPerPixel, axis: axes, radius: 0, water: 0,
                               concentration: dt / timeConstant * min(max(pressure, 0.2), 1),
                               dryThreshold: ramp * cellsPerPixel, slot: slot, tipOffset: 0, tipCount: 0,
                               extent: reach, acrossScale: seed)
        stamp.load = cellsPerPixel
        return stamp
    }

    /// A press's seed, from where it lands: each press has its own edge and fibres.
    static func seed(at point: SIMD2<Float>) -> Float {
        let hash = sin(simd_dot(point, SIMD2(39.3468, 11.135))) * 24_634.633
        return (hash - hash.rounded(.down)) * 997
    }

    /// The blotter works on paper (watercolour, rice, silk); on canvas and liquids it does nothing.
    static func works(on material: MaterialParams) -> Bool {
        material.paper != nil && !material.isPaint
    }
}
