import Foundation
import simd

/// The graphite pencil, HB (steps 3.48 and 3.49): a dry medium. Its graphite lives in a channel of
/// its own at the canvas's full resolution (SurfaceSimulation.graphite, one value per canvas px),
/// never in the water or the pigment, so water does not move it and washes over it leave it in
/// place.
///
/// The tip is a soft cone (its width from pressure, step 3.50), drawn along the stroke as a continuous band: each stamp
/// covers the piece of the path since the last one, so every pixel the stroke crosses gets exactly
/// one pass, with no gaps or bumps between stamps (step 3.49). Where it passes it catches on the
/// tooth: the paper's height (from the surface grid, upsampled smoothly) plus a fine grain at
/// canvas resolution and the tip's own streaks along the stroke; at a light touch only the highest
/// points take graphite (soft, irregular specks and streaks along the stroke), at full pressure the
/// valleys too. Each pass covers a share of the room left below the pass's ceiling, which varies
/// with the grain and the streaks, so heavy graphite stays textured and shows the strokes'
/// direction; and the pressure the hand keeps wavers slowly along each stroke. Dense graphite
/// burnishes to a sheen that catches the light at an angle (Present.metal). The finger smudges it
/// (`SmudgeModel`). Works on watercolour and rice paper only.
public enum PencilModel {
    /// The line's width (half its full density, canvas px) at pressure 0, 0.5 and 1 is about 2, 3
    /// and 4.5 (step 3.50): `lightWidth` + (`fullWidth` − `lightWidth`) × pressure^widthCurve.
    public static let lightWidth: Float = 2
    public static let fullWidth: Float = 4.5
    static let widthCurve: Float = 1.2
    /// The tip's profile in the kernel: a cone `tipFlat` times its height, clamped at 1, so its
    /// middle is flat and its rim soft. Must match GraphiteTipFlat in Surface.metal.
    static let tipFlat: Float = 1.3
    /// Canvas px between stamps (each covers the path since the last, so this sets only the cost).
    static let spacing: Float = 1
    /// Pressure eases along the stroke over this many canvas px.
    static let easeLength: Float = 4
    /// Every stroke tapers (step 3.50): its pressure eases in over its first `taperLength` px and
    /// out over its last, whatever the input's pressure (a mouse's too). The last `taperLength`
    /// px are held until the pencil moves on or lifts, so the end can taper.
    public static let taperLength: Float = 20
    /// The hand's pressure flutters slowly along the stroke: ± `flutter` over about `flutterLength` px.
    static let flutter: Float = 0.05
    static let flutterLength: Float = 70
    /// A pass covers this share of the room left below its ceiling where the tip touches fully, at
    /// full pressure (times pressure^rateCurve).
    static let rate: Float = 1.0
    static let rateCurve: Float = 0.6
    /// The paper height (0...1) above which the tip touches: `heightAtNone` at no pressure, falling
    /// by `heightFall` to full pressure (below 0: the valleys fill).
    static let heightAtNone: Float = 0.8
    static let heightFall: Float = 1.3
    /// The surface simulation's graphite stamp slot (SurfaceSimulation sends it to surfaceGraphite).
    static let slot: Int32 = 5
    /// A stroke's tail (step 3.51): drawn on the shown graphite only, again each frame, until the
    /// pencil lifts and the tail is committed with its taper.
    static let tailSlot: Int32 = 7

    /// The line's width at `pressure`, canvas px.
    public static func width(pressure: Float) -> Float {
        lightWidth + (fullWidth - lightWidth) * pow(min(max(pressure, 0), 1), widthCurve)
    }

    /// The paper height above which the tip touches at `pressure`.
    public static func threshold(pressure: Float) -> Float {
        heightAtNone - heightFall * min(max(pressure, 0), 1)
    }

    /// The share of the remaining room a full touch fills in one pass at `pressure`.
    public static func passRate(pressure: Float) -> Float {
        rate * pow(min(max(pressure, 0), 1), rateCurve)
    }

    /// The taper at `x` px from a stroke's end: 0 there, 1 from `taperLength` on, easing.
    public static func taper(_ x: Float) -> Float {
        let t = min(max(x / taperLength, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// One stamp: the band of the path from `length` px back along `direction` (unit) to `point`
    /// (canvas px), or a round touch of the tip where `length` is 0. `travelled` is how far along
    /// the stroke it is, `seed` the stroke's own (its streaks and the hand's wavering).
    static func stamp(at point: SIMD2<Float>, direction: SIMD2<Float>, length: Float, travelled: Float, seed: Float,
                      pressure: Float) -> BrushStamp {
        // The cone's radius: its half height (where the clamped profile is 0.5) is at half the width.
        let radius = 0.5 * width(pressure: pressure) / (1 - 0.5 / tipFlat)
        var stamp = BrushStamp(position: point, axis: direction, radius: radius, water: 0,
                               concentration: passRate(pressure: pressure), dryThreshold: threshold(pressure: pressure),
                               slot: slot, tipOffset: 0, tipCount: 0, extent: radius + length + 2, acrossScale: seed)
        stamp.bleedBand = length
        stamp.load = travelled
        return stamp
    }
}

/// One pencil stroke: its pressure eases along the path and flutters; a mark every `spacing` px,
/// each covering the path since the last. Marks are held until the stroke is `taperLength` px past
/// them, so that when the pencil lifts the last of them taper out; the first taper in.
struct PencilStroke {
    private struct Mark {
        var point: SIMD2<Float>
        var direction: SIMD2<Float>
        var length: Float
        var travelled: Float
        var pressure: Float
    }

    private var point: SIMD2<Float>
    private var last: SIMD2<Float>
    private var direction = SIMD2<Float>(1, 0)
    private(set) var pressure: Float
    private var travelled: Float = 0
    private var length: Float = 0
    private var held: [Mark] = []
    private let seed: Float

    init(at point: SIMD2<Float>, pressure: Float) {
        self.point = point
        last = point
        self.pressure = pressure
        // Each stroke its own streaks and flutter: from where it starts.
        let hash = sin(simd_dot(point, SIMD2(12.9898, 78.233))) * 43_758.547
        seed = (hash - hash.rounded(.down)) * 1000
    }

    /// The line's width where the pencil is now (for the hover ring).
    var width: Float { PencilModel.width(pressure: pressure) }

    /// The tip touches down: nothing yet (the stroke tapers in from here).
    func land() -> [BrushStamp] { [] }

    /// The slow flutter of the hand's pressure at `x` px along the stroke: 1 ± flutter.
    private func flutter(_ x: Float) -> Float {
        let u = x / PencilModel.flutterLength + seed
        let wave = 0.6 * sin(u * 2.1) + 0.4 * sin(u * 3.7 + 1.3)
        return 1 + PencilModel.flutter * wave
    }

    /// A held mark as a stamp, its pressure tapered at either end (`end`: the stroke's length, once known).
    private func stamp(_ mark: Mark, end: Float?) -> BrushStamp {
        var taper = PencilModel.taper(mark.travelled)
        if let end { taper *= PencilModel.taper(end - mark.travelled) }
        return PencilModel.stamp(at: mark.point, direction: mark.direction, length: mark.length, travelled: mark.travelled,
                                 seed: seed, pressure: mark.pressure * taper)
    }

    /// Stamps from the last point to `end` at pressure `pressure(t)`, each with the fraction of the
    /// way at which it is released (marks are held `taperLength` px behind the pencil).
    mutating func stamps(to end: SIMD2<Float>, pressure target: (Float) -> Float) -> [(t: Float, stamp: BrushStamp)] {
        let start = point
        let segment = distance(start, end)
        var result: [(Float, BrushStamp)] = []
        var at = PencilModel.spacing - travelled
        let ease = 1 - exp(-PencilModel.spacing / PencilModel.easeLength)
        while at <= segment {
            let t = at / segment
            pressure += (target(t) - pressure) * ease
            let here = start + (end - start) * t
            let piece = distance(last, here)
            if piece > 0 {
                direction = (here - last) / piece
                length += piece
                held.append(Mark(point: here, direction: direction, length: piece, travelled: length,
                                 pressure: min(pressure * flutter(length), 1)))
                last = here
                while let first = held.first, length - first.travelled >= PencilModel.taperLength {
                    result.append((t, stamp(first, end: nil)))
                    held.removeFirst()
                }
            }
            at += PencilModel.spacing
        }
        travelled = segment - (at - PencilModel.spacing)
        point = end
        return result
    }

    /// The stroke's tail as it shows while the pencil is down (step 3.51): the held marks and the
    /// path since the last of them, tapered in where the stroke starts but not yet out, in the
    /// tail slot. Nothing is committed.
    func tail() -> [BrushStamp] {
        var marks = held
        let piece = distance(last, point)
        if piece > 0 {
            marks.append(Mark(point: point, direction: (point - last) / piece, length: piece, travelled: length + piece,
                              pressure: min(pressure * flutter(length + piece), 1)))
        }
        return marks.map { mark in
            var stamp = stamp(mark, end: nil)
            stamp.slot = PencilModel.tailSlot
            return stamp
        }
    }

    /// The tip lifts: the rest of the path since the last mark, then every held mark, tapering out.
    mutating func finish() -> [BrushStamp] {
        let piece = distance(last, point)
        if piece > 0 {
            direction = (point - last) / piece
            length += piece
            held.append(Mark(point: point, direction: direction, length: piece, travelled: length,
                             pressure: min(pressure * flutter(length), 1)))
            last = point
        }
        let marks = held
        held = []
        return marks.map { stamp($0, end: length) }
    }
}

/// The finger smudging graphite on paper (step 3.48): under a soft round fingertip a share of the
/// graphite is picked up, softened (spread over its neighbours) and laid down again a step further
/// along the drag. Nothing is lost or made: what is picked up is laid down. Repeated as the finger
/// moves, it carries graphite along the drag with a soft falloff and wipes out the grain pattern.
/// Where there is no graphite it changes nothing. At the graphite's full resolution (step 3.49).
public enum SmudgeModel {
    /// The fingertip's radius, canvas px.
    public static let radius: Float = 24
    /// The share picked up at the fingertip's middle at each stamp (falling off to 0 at its rim).
    static let carry: Float = 0.8
    /// Canvas px between stamps: each moves what it picks up this far.
    static let spacing: Float = 1
    /// The surface simulation's smudge stamp slot (SurfaceSimulation sends it to surfaceSmudge).
    static let slot: Int32 = 6

    /// Smudge stamps from `start` to `end` (canvas px), with the fraction of the way each lies at.
    static func stamps(from start: SIMD2<Float>, to end: SIMD2<Float>) -> [(t: Float, stamp: BrushStamp)] {
        let length = distance(start, end)
        guard length > 0 else { return [] }
        let count = max(Int((length / spacing).rounded(.up)), 1)
        let move = (end - start) / Float(count)
        return (1...count).map { index in
            let t = Float(index) / Float(count)
            // Centred where the finger is after the move; `axis` holds the move in canvas px.
            let stamp = BrushStamp(position: start + (end - start) * t, axis: move, radius: radius,
                                   water: 0, concentration: carry, dryThreshold: -1, slot: slot, tipOffset: 0, tipCount: 0,
                                   extent: radius + simd_length(move) + 3, acrossScale: 0)
            return (t, stamp)
        }
    }
}
