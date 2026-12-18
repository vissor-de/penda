import Foundation
import simd

/// The ink pen's flexible dip-pen nib (step 3.46): two tines that spread under pressure, a small
/// reservoir filled by a dip at the start of every stroke, and ink laid into the paper's wet layer
/// at a small volume, so each paper treats it its own way (crisp on watercolour paper, feathered on
/// rice paper, wicking on silk). It works on surfaces with paper only.
public enum PenModel {
    /// Line width at the lightest touch and at full pressure, canvas px, at a steady pace.
    public static let hairline: Float = 1.5
    public static let fullWidth: Float = 9.5
    /// Width rises with pressure as p^flexPower (the tines hold together under a light touch).
    public static let flexPower: Float = 1.4
    /// Faster than `steadySpeed` (canvas px/s) the line thins: width / (1 + (v − steady) / thinSpeed).
    public static let steadySpeed: Float = 800
    public static let thinSpeed: Float = 1200
    /// Pressure and speed ease along the stroke over this many canvas px, so the width changes
    /// smoothly from stamp to stamp whatever the input's sampling.
    static let easeLength: Float = 6
    /// Canvas px between stamps.
    static let spacing: Float = 0.75
    /// A dip fills the reservoir with enough ink for this much line (width × length, canvas px²).
    public static let capacity: Float = 5600
    /// The ink thins as the reservoir empties: full strength down to `thinLoad`, `driedStrength` of
    /// it at `skipLoad`. Below that the nib skips on the paper's grain (step 3.47): what still
    /// catches on the grain's peaks is the last, thick ink scraped off a nearly dry nib, dark and
    /// pressed straight in: its strength rises toward `brokenStrength` as the marks break up.
    static let thinLoad: Float = 0.45
    static let skipLoad: Float = 0.12
    static let driedStrength: Float = 0.4
    static let brokenStrength: Float = 0.9
    /// How fast skipping sets in below skipLoad (load) and the grain height it levels off at.
    static let skipSpan: Float = 0.05
    static let skipTop: Float = 0.8
    /// Railroading: pressed hard (pressure over railPressure) on a nearly dry nib (load under
    /// railLoad) the tines part and each lays its own thin line, this wide (canvas px).
    static let railPressure: Float = 0.7
    static let railLoad: Float = 0.3
    static let tineWidth: Float = 1.8
    /// Water depth laid where the nib covers the paper fully: a small volume (step 3.47: a third of
    /// 3.46's, so on watercolour paper it soaks in at the line rather than standing and spreading).
    static let depth: Float = 0.1
    /// Pigment per unit of water against the paper's pigmentLoad: the ink laid per px is
    /// depth × strength, as in 3.46 (0.3 × 6).
    static let strength: Float = 18
    /// The share of the ink the nib presses straight into sized paper; the rest rides the water. A
    /// thirsty paper draws the ink in with its water instead: the share is stain / (1 + drink ×
    /// absorbency) (watercolour paper 0.65, rice paper 0.26, silk 0.05).
    static let stain: Float = 0.85
    static let drink: Float = 1.5
    /// A paper that draws ink (rice paper's brushDraw, step 3.25) pulls more of the ink's water out
    /// of the nib by capillarity: the water laid is (1 + pull × draw) times as much, the pigment
    /// the same. Rice paper (draw 3) gets the same water as in 3.46 (0.84 deep), so its line keeps
    /// its feathering.
    static let pull: Float = 2.4667
    /// On sized paper the paper takes India ink in at the line (step 3.47): the ink in the pen's
    /// water settles `sizedSettle` + 1 times as fast as a watercolour slot's on a paper with no
    /// absorbency, falling to once as fast at `sizedAbsorbency` and over (rice paper, silk), so its
    /// water runs on almost clear and leaves no halo.
    static let sizedSettle: Float = 60
    static let sizedAbsorbency: Float = 0.5
    /// The pen's ink slot in the surface simulation: its own India ink channel, not one of the
    /// paper's four. Must match PenInkSlot in Surface.metal.
    static let inkSlot = 4
    /// Blobs (step 3.47): where the pen lands, stops or pauses (slower than pauseSpeed for
    /// pauseTime) the ink gathers in a teardrop along the stroke: a round head `blobScale` × the
    /// line's width across (at least `blobMinimum` px) where the nib stood, tapering into the line
    /// over `blobTail` head widths (ahead of a landing, behind a stop), with `blobInk` times the
    /// line's ink per px. The pen lands, then lays its landing blob once it has moved `blobDelay`
    /// px and so has a direction.
    static let blobScale: Float = 1.7
    static let blobMinimum: Float = 4.5
    static let blobTail: Float = 3
    static let blobInk: Float = 1.5
    static let blobDelay: Float = 2
    static let pauseSpeed: Float = 40
    static let pauseTime: Float = 0.12
    /// A blob uses this much of the reservoir per px² of its head.
    static let blobUse: Float = 0.5

    /// How many times as fast the pen's ink settles out of its water as a slot's, on a paper of
    /// `absorbency`.
    public static func settle(absorbency: Float) -> Float {
        1 + sizedSettle * min(max(1 - absorbency / sizedAbsorbency, 0), 1)
    }

    /// The nib's width at `pressure` 0...1 and `speed` canvas px/s, with the Pen panel's width
    /// and pressure response (step 4.3).
    public static func width(pressure: Float, speed: Float, options: ToolOptions = .defaults) -> Float {
        let p = min(max(pressure, 0), 1)
        let flexed = (hairline + (fullWidth - hairline) * pow(p, options.penPressureGamma)) * options.penWidth
        return flexed / (1 + max(speed - steadySpeed, 0) / thinSpeed)
    }

    /// The ink's strength at reservoir load `load` (1 full, 0 empty), where the nib still touches
    /// a share `touched` of the paper.
    static func strength(load: Float, touched: Float = 1) -> Float {
        let t = min(max((load - skipLoad) / (thinLoad - skipLoad), 0), 1)
        let wet = driedStrength + (1 - driedStrength) * t * t * (3 - 2 * t)
        // Breaking up: from 90% of the paper touched down to 60%, the marks turn dark.
        let broken = min(max((0.9 - touched) / 0.3, 0), 1)
        return wet + (brokenStrength - wet) * broken * broken * (3 - 2 * broken)
    }

    /// The paper height above which a drying nib still touches, or negative while it is wet.
    static func skipThreshold(load: Float) -> Float {
        load >= skipLoad ? -1 : skipTop * (1 - exp(-(skipLoad - load) / skipSpan))
    }

    /// How far apart the tines are, 0 (together) to 1 (fully parted).
    static func rail(pressure: Float, load: Float) -> Float {
        func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
            let t = min(max((x - a) / (b - a), 0), 1)
            return t * t * (3 - 2 * t)
        }
        return smooth(railPressure, 0.95, pressure) * smooth(railLoad, railLoad - 0.15, load)
    }

    /// The pen's two tines, in tip units: the stamp's `acrossScale` sets how far apart they are.
    static let tips = [BrushTip(offset: SIMD2(-1, 0), radius: 1, flow: 1),
                       BrushTip(offset: SIMD2(1, 0), radius: 1, flow: 1)]
}

/// One stroke of the pen: a dip fills its reservoir; its pressure and speed ease along the path.
struct PenStroke {
    private(set) var load: Float = 1
    private(set) var length: Float = 0
    private var pressure: Float
    private var speed: Float
    private var travelled: Float = 0
    private var point: SIMD2<Float>
    private var direction = SIMD2<Float>(1, 0)
    /// The landing point, until its blob is laid.
    private var landing: SIMD2<Float>?
    /// Seconds spent slower than the pause speed since the last blob or real movement.
    private var paused: Float = 0
    private var blobbedHere = false
    private let cellsPerPixel: Float
    private let pigmentLoad: Float
    private let stain: Float
    private let drawn: Float
    /// The Pen panel's settings (step 4.3).
    private let options: ToolOptions

    init(at point: SIMD2<Float>, pressure: Float, cellsPerPixel: Float, pigmentLoad: Float, absorbency: Float,
         draw: Float = 0, options: ToolOptions = .defaults) {
        stain = PenModel.stain / (1 + PenModel.drink * absorbency)
        drawn = 1 + PenModel.pull * draw
        self.options = options
        self.point = point
        self.pressure = pressure
        speed = 0
        self.cellsPerPixel = cellsPerPixel
        self.pigmentLoad = pigmentLoad
    }

    var width: Float { PenModel.width(pressure: pressure, speed: speed, options: options) }

    /// The pen lands: its blob comes once it moves (it needs the stroke's direction), or when it lifts.
    mutating func land() -> [BrushStamp] {
        landing = point
        blobbedHere = true
        return []
    }

    /// Stamps from the last point to `end`, reached `seconds` later at pressure `pressure(t)`; each
    /// with the fraction of the way it lies at.
    mutating func stamps(to end: SIMD2<Float>, seconds: Float, pressure target: (Float) -> Float) -> [(t: Float, stamp: BrushStamp)] {
        let start = point
        let segment = distance(start, end)
        var result: [(Float, BrushStamp)] = []
        let speedNow = seconds > 0 ? segment / seconds : speed
        if segment > 0 {
            direction = (end - start) / segment
        }
        // A pause: the nib held (nearly) still lets a blob out, once per place.
        if seconds > 0, speedNow < PenModel.pauseSpeed {
            paused += seconds
            if paused >= PenModel.pauseTime, !blobbedHere {
                blobbedHere = true
                result += blob(at: point, toward: -direction).map { (1, $0) }
            }
        } else if segment > 0 {
            paused = 0
        }
        if segment > 2, landing == nil { blobbedHere = false }
        var at = PenModel.spacing - travelled
        while at <= segment {
            let t = at / segment
            let ease = 1 - exp(-PenModel.spacing / PenModel.easeLength)
            pressure += (target(t) - pressure) * ease
            speed += (speedNow - speed) * ease
            point = start + (end - start) * t
            if let stamp = make() {
                result.append((t, stamp))
            }
            length += PenModel.spacing
            at += PenModel.spacing
            if let landed = landing, length >= PenModel.blobDelay {
                landing = nil
                result += blob(at: landed, toward: simd_normalize(point - landed + direction * 1e-3)).map { (t, $0) }
            }
        }
        travelled = segment - (at - PenModel.spacing)
        point = end
        return result
    }

    /// The pen lifts: a blob where it stops (its tail back along the stroke), unless the nib is dry
    /// or it already left one here; a landing that never moved leaves a round one.
    mutating func finish() -> [BrushStamp] {
        if let landed = landing {
            landing = nil
            return blob(at: landed, toward: direction, tail: 0)
        }
        guard load >= PenModel.skipLoad, !blobbedHere else { return [] }
        blobbedHere = true
        return blob(at: point, toward: -direction)
    }

    /// One stamp of the nib at the current point, using up the reservoir.
    private mutating func make() -> BrushStamp? {
        guard load > 0 else { return nil }
        let w = width
        let rail = PenModel.rail(pressure: pressure, load: load)
        // Together the two tines cover one line `w` wide (two coincident soft discs of radius
        // 0.75 w read w wide); parted, each lays a line tineWidth wide at either edge.
        let tipRadius = 0.75 * w + (PenModel.tineWidth - 0.75 * w) * rail
        let centre = rail * max(w / 2 - PenModel.tineWidth / 2, 0)
        let threshold = PenModel.skipThreshold(load: load)
        let touched = BrushModel.touchedShare(dryThreshold: threshold)
        let strength = PenModel.strength(load: load, touched: touched)
        // A skipping nib's ink is scraped on dry: little water with it, all pressed straight in.
        let dry = threshold >= 0
        var stamp = makeStamp(at: point, along: direction, radius: tipRadius, centre: centre,
                              water: PenModel.depth * PenModel.spacing / (2 * tipRadius) * (dry ? touched * 0.5 : 1),
                              ink: strength * (dry ? 2 / max(touched, 0.2) : 1), threshold: threshold)
        if dry { stamp.stain = 1 }
        stamp.load = load
        // The line's ink: width × length, less where the nib skips; parted tines lay two thin lines.
        let inked = rail > 0 ? (1 - rail) * w + rail * 2 * PenModel.tineWidth : w
        load = max(load - inked * PenModel.spacing * touched * options.penInkFlow / PenModel.capacity, 0)
        return stamp
    }

    /// A teardrop blob: a round head at `head`, tapering into the line along `toward` (unit) over
    /// `tail` head widths. Discs every spacing, each laying the line's ink per px times blobInk.
    private mutating func blob(at head: SIMD2<Float>, toward: SIMD2<Float>, tail: Float = PenModel.blobTail) -> [BrushStamp] {
        guard load > 0 else { return [] }
        let line = width
        let across = max(PenModel.blobScale * line, PenModel.blobMinimum)
        let length = tail * across
        let strength = PenModel.strength(load: load)
        var stamps: [BrushStamp] = []
        var d: Float = 0
        repeat {
            // Width: the head's across the first half head width, then easing down to the line's.
            let u = length > 0 ? min(max((d - 0.25 * across) / max(length - 0.25 * across, 1e-3), 0), 1) : 1
            let disc = line + (across - line) * (1 - u) * (1 - u)
            let radius = 0.75 * disc
            stamps.append(makeStamp(at: head + toward * d, along: toward, radius: radius, centre: 0,
                                    water: PenModel.depth * PenModel.spacing / (2 * radius),
                                    ink: strength * PenModel.blobInk * (1 - u), threshold: -1))
            d += PenModel.spacing
        } while d <= length
        load = max(load - PenModel.blobUse * across * across / PenModel.capacity, 0)
        return stamps
    }

    /// A stamp of both tines at `at`, moving along `along` (unit): each a soft disc of `radius`
    /// canvas px, `centre` px either side of the path, laying India ink at strength `ink`.
    private func makeStamp(at position: SIMD2<Float>, along: SIMD2<Float>, radius: Float, centre: Float, water: Float,
                           ink: Float, threshold: Float) -> BrushStamp {
        let axis = SIMD2(-along.y, along.x)
        let cells = radius * cellsPerPixel
        // Ink flow lays more ink per length; bleed more water with the same pigment (step 4.3).
        let concentration = pigmentLoad * PenModel.strength * ink * options.penInkFlow
        let carried = drawn * options.penBleed
        var stamp = BrushStamp(position: position * cellsPerPixel, axis: axis, radius: cells, water: water * carried,
                               concentration: concentration / carried, dryThreshold: threshold,
                               slot: Int32(PenModel.inkSlot), tipOffset: 0, tipCount: 2,
                               extent: (centre + radius) * cellsPerPixel + 2, acrossScale: centre / max(radius, 1e-3))
        stamp.stain = stain
        return stamp
    }
}

// The state hash dumps a pen stroke being drawn: its settings stay out (step 4.3, as for the
// contact processor), so a stroke with default settings dumps as it did before 4.3.
extension PenStroke: CustomReflectable {
    var customMirror: Mirror {
        let children: [(String, Any)] = [("load", load), ("length", length), ("pressure", pressure), ("speed", speed),
                                         ("travelled", travelled), ("point", point), ("direction", direction),
                                         ("landing", landing as Any), ("paused", paused), ("blobbedHere", blobbedHere),
                                         ("cellsPerPixel", cellsPerPixel), ("pigmentLoad", pigmentLoad), ("stain", stain),
                                         ("drawn", drawn)]
        return Mirror(self, children: children.map { (label: Optional($0.0), value: $0.1) }, displayStyle: .struct)
    }
}
