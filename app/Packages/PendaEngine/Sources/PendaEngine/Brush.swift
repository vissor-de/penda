import Foundation
import simd

/// The Brush's types (step 3.17). Each is a set of bristle tips laid out in its own shape.
public enum BrushType: String, Sendable, CaseIterable, Codable {
    /// About 60 tips in a disc; the mark tapers with pressure.
    case round
    /// About 70 tips in a line, held at a fixed angle: wide pulled sideways, thin pulled along its edge.
    case flat
    /// About 120 tips in a large soft disc; holds the most water.
    case mop
    /// About 12 tips in a long narrow shape: thin lines, holds water for long strokes.
    case rigger
    /// About 40 tips (eleven clumps of four) in an arc: broken, grassy marks.
    case fan
    /// The palette knife (step 3.37, canvas only): a rigid blade held across the stroke. Loaded, it
    /// lays a flat plane of paint with thin ridges squeezed out at its ends; clean (Water 0), it
    /// scrapes wet paint thin and pushes it aside.
    case knife

    /// The bristle brushes, in their key order (Shift-1 to Shift-5); the knife is not one.
    public static let brushes: [BrushType] = [.round, .flat, .mop, .rigger, .fan]

    /// Size (canvas px) a brush of this type starts with.
    /// Canvas px on canvas (step 3.29): paint brushes are bigger than watercolour ones.
    public var paintSize: Float {
        switch self {
        case .round: 70
        case .flat: 100
        case .mop: 140
        case .rigger, .fan, .knife: defaultSize
        }
    }

    public var defaultSize: Float {
        switch self {
        case .round: 40
        case .flat: 60
        case .mop: 90
        case .rigger: 10
        case .fan: 70
        case .knife: KnifeModel.width
        }
    }

    /// Stroke length (canvas px) over which a full brush of the default size thins out: with the
    /// load ℓ, dℓ/ds = -(ℓ / 0.7)² × width / default width × touch / reach. A bigger brush runs out sooner.
    var reach: Float {
        switch self {
        case .round: 3000
        case .flat: 3200
        case .mop: 3600
        case .rigger: 10000
        case .fan: 2800
        case .knife: 3000
        }
    }
}

/// The Brush panel's values.
public struct BrushSettings: Sendable, Equatable, Codable {
    public var type: BrushType
    /// Canvas px: the width of the mark at full pressure.
    public var size: Float
    /// How much water a stroke starts with, 0...1.
    public var water: Float
    /// How much pigment the water carries, 0...1.
    public var pigment: Float
    /// The stroke also lays a little clear water ahead, so it blends into wet areas.
    public var wetOnWet: Bool
    /// On paper (step P1): the flat held to move along its thin edge (a hairline), or the rigger
    /// laid on its side; either drags over the tooth as dry brush.
    public var onEdge: Bool

    public init(type: BrushType, size: Float, water: Float = 0.7, pigment: Float = 0.6, wetOnWet: Bool = false,
                onEdge: Bool = false) {
        self.type = type
        self.size = size
        self.water = water
        self.pigment = pigment
        self.wetOnWet = wetOnWet
        self.onEdge = onEdge
    }

    private enum CodingKeys: String, CodingKey { case type, size, water, pigment, wetOnWet, onEdge }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(BrushType.self, forKey: .type)
        size = try container.decode(Float.self, forKey: .size)
        water = try container.decode(Float.self, forKey: .water)
        pigment = try container.decode(Float.self, forKey: .pigment)
        wetOnWet = try container.decode(Bool.self, forKey: .wetOnWet)
        onEdge = try container.decodeIfPresent(Bool.self, forKey: .onEdge) ?? false
    }

    /// Files written before step P1 have no `onEdge`; it is written only when on.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encode(size, forKey: .size)
        try container.encode(water, forKey: .water)
        try container.encode(pigment, forKey: .pigment)
        try container.encode(wetOnWet, forKey: .wetOnWet)
        if onEdge { try container.encode(true, forKey: .onEdge) }
    }

    /// The panel's Dry setting for Water: dry brush from the start of the stroke (step 3.18).
    public static let dryWater: Float = 0.15

    /// The defaults for `type`: its own size, water 0.7, pigment 0.6, Wet on wet off.
    public static func defaults(for type: BrushType) -> BrushSettings {
        BrushSettings(type: type, size: type.defaultSize)
    }

    /// How far (canvas px) a straight stroke of `type` at `pressure` goes before the brush starts
    /// to run dry, from the load model alone; `onPaper` with paper's rules (step P1), at 600 px/s.
    public func wetLength(for type: BrushType, pressure: Float = 1, onPaper: Bool = false) -> Float {
        var stroke = BrushStroke(type: type, settings: self, seed: 1)
        stroke.onPaper = onPaper
        var end = SIMD2<Float>(0, 0)
        while !stroke.isDry, stroke.length < 100_000 {
            let start = end
            end.y += 50
            _ = stroke.stamps(from: start, to: end, seconds: onPaper ? 50 / 600 : 0, pressure: { _ in pressure },
                              inkSlot: 0, pigmentLoad: 1, cellsPerPixel: 0.711, first: stroke.length == 0)
        }
        return stroke.length
    }

    /// The settings for a stroke of `type` on paint (step 3.29): the panel's size if it is set to
    /// that type and changed from the default, else the type's paint size.
    func onPaint(_ type: BrushType) -> BrushSettings {
        var settings = self
        if type != self.type || size == type.defaultSize {
            settings.type = type
            settings.size = type.paintSize
        }
        return settings
    }

    /// Size for a stroke with `type`: this size if the panel is set to that type, else its default.
    func size(for type: BrushType) -> Float {
        type == self.type ? size : type.defaultSize
    }
}

/// The state hash dumps the contact processor (pinned scene hashes): `onEdge` shows only when on,
/// so every state from before step P1 dumps exactly as it did.
extension BrushSettings: CustomReflectable {
    public var customMirror: Mirror {
        var children: [(label: String?, value: Any)] = [("type", type), ("size", size), ("water", water), ("pigment", pigment),
                                                         ("wetOnWet", wetOnWet)]
        if onEdge { children.append(("onEdge", onEdge)) }
        return Mirror(self, children: children, displayStyle: .struct)
    }
}

/// One bristle tip, in brush units (the brush's half width): x across the brush, y along it.
/// Must match BrushTip in Surface.metal (16 bytes).
struct BrushTip: Equatable {
    var offset: SIMD2<Float>
    /// Radius, in brush units.
    var radius: Float
    /// How much water and pigment it lays, about 1 (0: lifted for this stroke).
    var flow: Float
}

/// One stamp of the brush on a surface: every active tip at once. Must match BrushStamp in
/// Surface.metal (128 bytes).
struct BrushStamp: Equatable {
    /// Surface cells.
    var position: SIMD2<Float>
    /// The brush's across axis (unit); along is this turned a quarter.
    var axis: SIMD2<Float>
    /// Half width, in surface cells.
    var radius: Float
    /// Water depth laid where the tips cover the paper fully.
    var water: Float
    /// Pigment per unit of water.
    var concentration: Float
    /// Dry brush: only paper higher than this takes paint (negative: all of it).
    var dryThreshold: Float
    /// Ink slot (negative: clear water).
    var slot: Int32
    /// First tip in the frame's tip buffer, and how many are active.
    var tipOffset: UInt32
    var tipCount: UInt32
    /// The stamp reaches this far from its centre, in surface cells.
    var extent: Float
    /// Tip offsets across the brush are scaled by this (pressure, for rigger and fan).
    var acrossScale: Float
    /// Pigment let out into standing water under and around the brush, per unit depth there (step 3.18).
    var bleed: Float = 0
    /// How far that reaches, in surface cells...
    var bleedRadius: Float = 0
    /// ...in a band this long along the stroke, beside the brush (cells)...
    var bleedBand: Float = 0
    /// ...across the brush's motion (unit; for the flat this is not `axis`)...
    var motionAcross: SIMD2<Float> = .zero
    /// ...from this far out (cells), beyond the stroke's own wet margin.
    var bleedInner: Float = 0
    /// The share of the pigment that goes straight into the paper under the tips (step 3.18).
    var stain: Float = 0
    /// A pool stamp (step 3.20): water only up to this depth, the pigment with the water added.
    var poolCap: Float = 0
    /// Paint (step 3.28): bristle clumps across the brush; each leaves a ridge.
    var ridges: Float = 0
    /// Paint: the brush's load when it laid this stamp (step 3.30; the shader takes a dry brush's
    /// richness, BrushModel.dryRichness, from it, and thins the ridges with it).
    var load: Float = 0.7
    /// Paint (step 3.29): body at the stroke's start, where the loaded brush lands and bulges,
    /// with the touch-down taper's thinning undone (the width still tapers).
    var body: Float = 1
    /// Paint (step 3.35): 1 on a stroke's first stamp, which empties what the tips carried from
    /// the last stroke (the brush is cleaned and loaded afresh).
    var fresh: Float = 0
    /// The palette knife (step 3.37): 1 for a blade stamp, 2 for the heap left where it lifts, 0
    /// for a brush.
    var knife: Float = 0
    /// Watercolour paper (step P2): 1 lets the brush's pigment out sideways only into standing
    /// water, where it mixes and levels with the wash; damp paper alone would fix it on the spot.
    var standing: Float = 0
    /// Paint (step C2): the colour this mark lays, linear Display P3 (w unused). The paint
    /// simulation sets it as it lays the stamp, from the colour active then; other materials
    /// ignore it.
    var colour: SIMD4<Float> = .zero
}

/// A brush's tip layouts and load model (step 3.17).
enum BrushModel {
    /// Water depth a full default brush lays (at load 0.7, the default Water).
    static let fullDepth: Float = 0.6
    /// The load at which a brush starts to go dry (its tips catch only the paper's high points)...
    static let dryLoad: Float = 0.38
    /// ...how fast the threshold rises below it (load)...
    static let drySpan: Float = 0.15
    /// ...and the paper height it levels off at.
    static let dryTop: Float = 0.75
    /// Below this load the brush lays nothing more.
    static let emptyLoad: Float = 0.04
    /// No water deeper than this is added (more pigment still is).
    static let maxDepth: Float = 1.2
    /// Clear water a Wet on wet stroke lays ahead, against the stroke's own water.
    static let wetAheadShare: Float = 0.4
    /// Pigment per unit of water at the default Pigment (0.6), against the paper's pigmentLoad.
    static let defaultPigment: Float = 0.6

    // MARK: Paper (step P1)

    /// On paper a loaded brush lays an even, continuous wash: it goes dry only once its reservoir
    /// (the load, 0...1; the panel's Water fills it at every stroke) is below this, fading in over
    /// `paperDrySpan` of load...
    static let paperDryLoad: Float = 0.2
    static let paperDrySpan: Float = 0.05
    /// ...or once it moves faster than this (canvas px/s), fading in up to twice as fast, where it
    /// catches only paper higher than `paperSpeedTop`...
    static let paperDrySpeed: Float = 1500
    static let paperSpeedTop: Float = 0.5
    /// ...or when a flat or rigger is dragged on its side (`BrushSettings.onEdge`).
    static let paperEdgeTop: Float = 0.45
    /// A bigger brush holds more water: on paper the load runs out over this many times the type's
    /// reach whatever its size (canvas lays what it lays per width, and keeps its old rule).
    static let paperReachScale: Float = 1.4
    /// A paper stroke keeps its water as it goes (it used to thin with the square of the load), so
    /// it lays this share of the full depth, about what the old rule laid on average along a stroke:
    /// the same strength (a centre optical density of about 0.6, step 3.18) and wet edges.
    static let paperDepthScale: Float = 0.6
    /// The round's pool on paper, where it lifts with more water left than it used to: this share
    /// of its water and of its cap, so it stays inside the stroke (the others' pools keep theirs:
    /// smaller pools on the flat stopped capping one another and stacked).
    static let paperRoundPoolShare: Float = 0.6

    /// Watercolour paper (step P2): a loaded brush lays this many times the water, the same
    /// pigment in it, so a wash stays wet while the next stroke joins it.
    static let washWater: Float = 3.5
    /// The width at touch-down and lift-off never tapers below this on watercolour paper (step P2):
    /// a loaded wash brush leaves a soft round end, not a point. Step P3: 0.9 (was 0.75), the
    /// stroke's own end size (washEnds) doing the rest, so its ends are 0.85 to 1.15 of its body.
    static let washTaper: Float = 0.9
    /// Its water ramps from this share at touch-down and lift-off: a soft end, its outline left to
    /// the wet edge's own unevenness.
    static let washContact: Float = 1
    /// The leftover water at a lift-off, as a share of the stroke's own (the pool is 4): it joins
    /// the wash and spreads with it.
    static let washPool: Float = 0
    /// Watercolour paper (step P2): the share of its depth the brush lays at once where it lands
    /// and lifts (it dwells there a moment): the end gets the water the stroke's middle does.
    /// Step P3: where it lands, fullest, a little more (washDwellStart): the start blooms slightly
    /// and its pale edge reaches the body's width.
    static let washDwell: Float = 0.5
    static let washDwellStart: Float = 0.7
    /// Below this Water a clean round or mop on watercolour paper is thirsty (step P3).
    public static let thirstyWater: Float = 0.3
    /// The flat's ragged ends on watercolour paper: over this share of its size from where it
    /// touches down or lifts, its dry threshold falls from washRagTop to washRagLow, then none.
    static let washRagShare: Float = 0.25
    static let washRagTop: Float = 0.7
    static let washRagLow: Float = 0.1

    static func washRag(_ x: Float, top: Float = washRagTop) -> Float {
        x >= 1 ? -1 : top - (top - washRagLow) * max(x, 0)
    }

    /// Natural ends on watercolour paper (step P3), each stroke its own from its seed: the size at
    /// its start and end as a share of the body's (washEndLow...washEndHigh), and how far into the
    /// paper's grain its first and last marks catch (the rag's top, washEndRag). The round and mop
    /// catch the grain over washEndRagShare of their size.
    static let washEndLow: Float = 0.85
    static let washEndHigh: Float = 1.15
    static let washEndRag: ClosedRange<Float> = 0.25...0.5
    static let washEndRagShare: Float = 0.15

    static func washEnds(seed: UInt64) -> SIMD4<Float> {
        var state = seed &+ 0x9E37_79B9_7F4A_7C15
        func next() -> Float {
            state = state &+ 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            return Float(z >> 40) / Float(1 << 24)
        }
        let start = washEndLow + (washEndHigh - washEndLow) * next()
        let end = washEndLow + (washEndHigh - washEndLow) * next()
        let rag = washEndRag.upperBound - washEndRag.lowerBound
        return SIMD4(start, end, washEndRag.lowerBound + rag * next(), washEndRag.lowerBound + rag * next())
    }

    /// The size near an end (x: distance from it over the touch-down or lift length): `end` at the
    /// end, easing to the body's.
    static func washSpread(_ type: BrushType, at x: Float, end: Float) -> Float {
        guard type != .rigger, type != .fan else { return 1 }
        let u = min(max(x, 0), 1)
        return end + (1 - end) * u * u * (3 - 2 * u)
    }
    /// The share of a wet wash's pigment pressed straight into the paper (elsewhere `stain`): the
    /// rest stays in the water, so overlapping strokes level into one wash.
    static let washStain: Float = 0.5

    /// The width taper on watercolour paper: round, flat and mop end soft and wide; the rigger and
    /// fan keep theirs.
    static func washTaper(_ type: BrushType, at x: Float) -> Float {
        let width = taper(type, at: x)
        return type == .rigger || type == .fan ? width : max(width, washTaper)
    }

    /// The water's ramp at touch-down and lift-off on watercolour paper.
    static func washContact(at x: Float) -> Float {
        let u = min(max(x, 0), 1)
        return washContact + (1 - washContact) * u * u * (3 - 2 * u)
    }

    /// The flat lays this share of the others' water on paper: always at its full width now, it
    /// needs less to keep its pool inside the stroke.
    static func paperWater(_ type: BrushType) -> Float {
        type == .flat ? 0.75 : 1
    }

    /// Each type's pigment on paper against `strength(type)`, for the same centre optical density
    /// now that the flat always lays its full width and the rigger keeps its water.
    static func paperStrength(_ type: BrushType) -> Float {
        switch type {
        case .flat: 0.73
        case .rigger: 1.12
        default: 1
        }
    }

    /// The share of the full depth a brush lays on paper at load ℓ: 0.6 √(ℓ / 0.7), so it thins gently
    /// as it empties instead of with the square (which left a thin film the tooth broke up).
    static func paperDepthShare(load: Float) -> Float {
        paperDepthScale * (max(load, 0) / 0.7).squareRoot()
    }

    /// Dry brush on paper: the paper height above which tips still touch (negative: wet). Each
    /// cause fades in from 0 (where nearly all the paper is touched), never a hard switch.
    static func paperDryThreshold(load: Float, speed: Float, onEdge: Bool) -> Float {
        let fromLoad = load >= paperDryLoad ? -1 : dryTop * (1 - exp(-(paperDryLoad - load) / paperDrySpan))
        var fromSpeed: Float = -1
        if speed > paperDrySpeed {
            let x = min((speed - paperDrySpeed) / paperDrySpeed, 1)
            fromSpeed = paperSpeedTop * x * x * (3 - 2 * x)
        }
        return max(fromLoad, fromSpeed, onEdge ? paperEdgeTop : -1)
    }

    /// Width (and, for round, mop and flat, the share of tips touching) at `pressure` 0...1:
    /// 0.25 + 0.75 × pressure.
    static func pressureWidth(_ pressure: Float) -> Float {
        0.25 + 0.75 * min(max(pressure, 0), 1)
    }

    /// Water depth laid at load ℓ (the brush thins out as it empties).
    static func depth(load: Float) -> Float {
        fullDepth * (load / 0.7) * (load / 0.7)
    }

    /// Dry brush: the paper height above which tips still touch, or negative while the brush is
    /// wet. It rises quickly once the brush starts to dry, then levels off towards the top of the
    /// tooth (step 3.18).
    static func dryThreshold(load: Float) -> Float {
        load >= dryLoad ? -1 : dryTop * (1 - exp(-(dryLoad - load) / drySpan))
    }

    /// The share of the paper a dry brush still touches: the paper's height is about normal around
    /// 0.5 with a spread of 0.26.
    static func touchedShare(dryThreshold: Float) -> Float {
        guard dryThreshold >= 0 else { return 1 }
        let z = (dryThreshold - 0.5) / 0.26
        return 0.5 * (1 - Float(erf(Double(z) / 2.0.squareRoot())))
    }

    // MARK: Looks (step 3.18)

    /// Pigment strength per type at the default settings, so every type reads clearly (a mean
    /// optical density of about 0.6 along its centre).
    static func strength(_ type: BrushType) -> Float {
        switch type {
        case .round: 2.75
        case .flat: 7.1
        case .mop: 2
        case .rigger: 2.35
        case .fan: 5.6
        case .knife: 1
        }
    }

    /// The touch-down (and lift-off) taper: the width at `x` (0 at the very end, 1 and over at full
    /// width) as a share of the full width, from `taperStart(type)` up, easing in.
    static func taper(_ type: BrushType, at x: Float) -> Float {
        let low = taperStart(type)
        let u = min(max(x, 0), 1)
        return low + (1 - low) * u * u
    }

    /// Round and rigger start at 20% of their width, flat and mop at 60%, the fan at full width.
    static func taperStart(_ type: BrushType) -> Float {
        switch type {
        case .round, .rigger: 0.2
        case .flat, .mop: 0.6
        case .fan, .knife: 1
        }
    }

    /// The touch-down's length, canvas px: 6% of a 1400 px stroke. A stroke's length is not known
    /// when it starts, so the start uses this; the lift-off uses 6% of the real length.
    static let touchDown: Float = 84
    /// The end is held back this many canvas px at most...
    static let holdLength: Float = 120
    /// ...and at most this long at the brush's speed, s.
    static let holdTime: Float = 0.12
    /// Marks kept for the pool, canvas px.
    static let historyLength: Float = 200
    /// The pool: extra water over the last 4% of the stroke, as a share of the stroke's own, at
    /// least this share of the brush's width.
    static let poolWater: Float = 4
    /// The pool fills the paper with water up to this depth at most (its saturation for a pool):
    /// a stroke ending where an earlier pool stands adds no further pool (step 3.20).
    static let poolCap: Float = 0.9
    static let poolWidth: Float = 0.7

    /// Dry brush is crisp: as the brush dries its little water carries more pigment, up to
    /// 0.7 / load times as much when fully dry, so the marks stay dark and do not spread.
    static func dryRichness(load: Float, from dryLoad: Float = dryLoad) -> Float {
        let dryness = min(max((dryLoad - load) / 0.15, 0), 1)
        return 1 + dryness * (0.7 / max(load, 0.05) - 1)
    }

    /// A loaded brush in standing water lets pigment out into it: per unit of standing depth, this
    /// share of what the stamp lays...
    static let bleedRate: Float = 1.5
    /// ...out to this many times the brush's half width, from this many times it (beyond the
    /// stroke's own wet margin).
    static let bleedReach: Float = 3.5
    static let bleedInner: Float = 1.05
    /// The share of a wet brush's pigment pressed straight into the paper under the tips.
    static let stain: Float = 0.7
    /// Paint (step 3.29): extra thickness where the loaded brush lands, falling off over this
    /// many brush widths.
    static let paintBulge: Float = 0.6
    static let paintBulgeLength: Float = 0.5

    /// How many clumps across the brush its load varies over (a few canvas px each).
    static func streakKnots(_ type: BrushType) -> Int {
        switch type {
        case .round: 8
        case .flat: 10
        case .mop: 7
        case .rigger: 1
        case .fan: 2
        case .knife: 1
        }
    }

    /// A small deterministic random generator for a stroke's tip variation.
    struct Random {
        var state: UInt64
        mutating func next() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float((state >> 40) & 0xFFFFFF) / Float(0x1000000)
        }
        mutating func signed() -> Float { next() * 2 - 1 }
    }

    /// Tips of `type` for a stroke seeded with `seed`, in the order pressure brings them onto the
    /// paper (centre first for round, mop and flat).
    static func tips(_ type: BrushType, seed: UInt64) -> [BrushTip] {
        var random = Random(state: seed ^ 0x9E37_79B9_7F4A_7C15)
        _ = random.next()
        // Each tip's load for the stroke, 0.6 to 1.4: the low ones leave fainter streaks (step 3.18).
        // Bristles clump, so neighbours across the brush carry about the same: the load follows a
        // seeded profile across the brush (`knots` values, a few px apart), a little varied per tip.
        let knots = (0..<streakKnots(type)).map { _ in 0.6 + 0.8 * random.next() }
        func flow(at x: Float = 0) -> Float {
            let f = (min(max(x, -1), 1) + 1) / 2 * Float(knots.count - 1)
            let base = knots[min(Int(f.rounded()), knots.count - 1)]
            return min(max(base * (1 + 0.1 * random.signed()), 0.6), 1.4)
        }
        switch type {
        case .round, .mop:
            // A sunflower spiral fills the disc evenly, centre first.
            let count = type == .round ? 60 : 120
            let tipRadius: Float = type == .round ? 0.2 : 0.17
            return (0..<count).map { index in
                let r = ((Float(index) + 0.5) / Float(count)).squareRoot()
                let angle = Float(index) * 2.399_963
                let jitter = SIMD2(random.signed(), random.signed()) * 0.04
                let offset = r * SIMD2(cos(angle), sin(angle)) + jitter
                return BrushTip(offset: offset, radius: tipRadius * (1 + 0.15 * random.signed()), flow: flow(at: offset.x))
            }
        case .flat:
            // A line across the brush, two hairs deep; centre first.
            let count = 70
            let tips = (0..<count).map { index -> BrushTip in
                let x = -1 + 2 * (Float(index) + 0.5) / Float(count) + 0.01 * random.signed()
                return BrushTip(offset: SIMD2(x, 0.015 * random.signed()), radius: 0.05 * (1 + 0.15 * random.signed()),
                                flow: flow(at: x))
            }
            return tips.sorted { abs($0.offset.x) < abs($1.offset.x) }
        case .rigger:
            // Long and narrow along the stroke.
            let count = 12
            return (0..<count).map { index in
                let y = -2 + 4 * (Float(index) + 0.5) / Float(count)
                let x = 0.4 * random.signed()
                return BrushTip(offset: SIMD2(x, y + 0.05 * random.signed()),
                                radius: 0.6 * (1 + 0.1 * random.signed()), flow: flow(at: x))
            }
        case .fan:
            // Eleven clumps of four along an arc bowed forward; the middle one, a little thicker,
            // always touches, and some side clumps lift for the stroke.
            var tips: [BrushTip] = []
            for clump in 0..<11 {
                let centre = (-50 + 100 * Float(clump) / 10 + (clump == 5 ? 0 : 3 * random.signed())) * .pi / 180
                let lifted = abs(clump - 5) > 1 && random.next() < 0.2
                for _ in 0..<4 {
                    let angle = centre + 4 * .pi / 180 * random.signed()
                    tips.append(BrushTip(offset: SIMD2(sin(angle), cos(angle) - 0.85) + 0.02 * SIMD2(random.signed(), random.signed()),
                                         radius: 0.1 * (1 + 0.2 * random.signed()),
                                         flow: lifted ? 0 : flow()))
                }
            }
            return tips
        case .knife:
            // The blade is one wide tip (step 3.37): the pickup and carry treat it as a single tip.
            return [BrushTip(offset: .zero, radius: 1, flow: 1)]
        }
    }

    /// True if pressure brings more tips onto the paper (round, mop, flat); rigger and fan spread
    /// their tips wider instead.
    static func pressureAddsTips(_ type: BrushType) -> Bool {
        type == .round || type == .mop || type == .flat
    }

    /// How many of `tips` touch at pressure width `width` (pressureWidth): those within that share
    /// of the brush's radius (round, mop) or half width (flat).
    static func activeCount(_ tips: [BrushTip], type: BrushType, width: Float) -> Int {
        guard pressureAddsTips(type) else { return tips.count }
        let count = tips.filter { (type == .flat ? abs($0.offset.x) : simd_length($0.offset)) <= width + 0.02 }.count
        return max(count, min(3, tips.count))
    }
}

/// One stroke of the brush on a surface: its tips (fixed for the stroke), its load, and where its
/// next stamp goes. The last stretch of the stroke is held back briefly, so that when the brush
/// lifts its end can taper and pool (step 3.18).
struct BrushStroke {
    /// One place the brush touches: what is needed to make its stamp once it is released.
    struct Mark {
        var point: SIMD2<Float>
        var direction: SIMD2<Float>
        /// Pressure width times the touch-down taper.
        var width: Float
        /// The taper alone (1 at full contact).
        var contact: Float = 1
        /// Canvas px of travel it stands for.
        var step: Float
        /// Canvas px from the stroke's start.
        var distance: Float
        var slot: Int
        /// Watercolour paper (step P3): the brush's size near its ends, as a share of the body's.
        var spread: Float = 1
    }

    let type: BrushType
    let settings: BrushSettings
    let tips: [BrushTip]
    /// The load, 0...1: starts at the panel's Water and falls with the water laid.
    private(set) var load: Float
    /// Canvas px travelled since the last stamp.
    private var travelled: Float = 0
    /// Water laid so far (depth × surface cells), by the load model.
    private(set) var laid: Float = 0
    /// Canvas px from its start.
    private(set) var length: Float = 0
    /// Marks not yet stamped: the last `hold` px, so the end can taper when the brush lifts.
    private var pending: [Mark] = []
    /// Marks stamped over the last `BrushModel.historyLength` px, for the pool.
    private var history: [Mark] = []
    private var hold: Float = 0
    private var pigmentLoad: Float = 1
    private var cellsPerPixel: Float = 1
    /// Whether this stroke has made a stamp yet (its first is marked `fresh`, step 3.35).
    private var stamped = false
    /// On paper (watercolour, rice, silk; step P1), not canvas: the paper's own load rules.
    var onPaper = false
    /// On watercolour paper (step P2): not rice paper (which draws) or silk (which wicks). The
    /// brush lays a wash: water that stays standing long enough for the next stroke to join it.
    var wash = false
    /// The brush's speed, canvas px/s, eased over the input's samples (paper's dry brush, step P1).
    private(set) var speed: Float = 0
    /// A thirsty brush (step P3): on watercolour paper a clean round or mop (no pigment) holding
    /// less than BrushModel.thirstyWater of water drinks from wetter paint instead of laying any.
    var thirsty: Bool {
        wash && (type == .round || type == .mop) && settings.pigment <= 0 && settings.water < BrushModel.thirstyWater
    }
    /// True once the brush has started to go dry (its tips catch only the paper's high points).
    var isDry: Bool { dryThreshold >= 0 }
    /// Only paper higher than this takes paint (negative: all of it).
    var dryThreshold: Float {
        onPaper ? BrushModel.paperDryThreshold(load: load, speed: speed, onEdge: settings.onEdge && (type == .flat || type == .rigger))
            : BrushModel.dryThreshold(load: load)
    }

    /// The stroke's seed (the knife's blade profile and thickness noise come from it, step 3.38).
    let seed: UInt64
    /// Watercolour paper (step P3): this stroke's own ends (BrushModel.washEnds).
    let ends: SIMD4<Float>

    init(type: BrushType, settings: BrushSettings, seed: UInt64) {
        self.type = type
        self.settings = settings
        self.seed = seed
        tips = BrushModel.tips(type, seed: seed)
        ends = BrushModel.washEnds(seed: seed)
        load = min(max(settings.water, 0), 1)
    }


    var size: Float { settings.size(for: type) }

    /// Canvas px between stamps: half the smallest tip, at least 1 px.
    func spacing(size: Float) -> Float {
        if type == .knife { return KnifeModel.spacing }
        let smallest = tips.map(\.radius).min() ?? 0.1
        return max(0.5 * smallest * size / 2, 1)
    }

    /// The stamps ready from `start` to `end` (canvas px, travelled in `seconds`) at the given
    /// pressures, each with the fraction of the way it lies at (0 for stamps held from earlier),
    /// using up the load. `cellsPerPixel` converts to surface cells.
    mutating func stamps(from start: SIMD2<Float>, to end: SIMD2<Float>, seconds: Float = 0, pressure: (Float) -> Float,
                         inkSlot: Int, pigmentLoad: Float, cellsPerPixel: Float, first: Bool,
                         draw: Float = 0, options: ToolOptions = .defaults) -> [(t: Float, stamp: BrushStamp)] {
        self.pigmentLoad = pigmentLoad
        self.cellsPerPixel = cellsPerPixel
        let spacing = spacing(size: size)
        let segment = distance(start, end)
        var direction = segment > 0 ? (end - start) / segment : SIMD2<Float>(1, 0)
        if !direction.x.isFinite { direction = SIMD2(1, 0) }
        var positions: [(Float, Float)] = []   // (t, distance of travel it stands for)
        if first {
            positions.append((0, spacing))
        }
        if segment > 0 {
            var at = spacing - travelled
            while at <= segment, positions.count < 4000 {
                positions.append((at / segment, spacing))
                at += spacing
            }
            travelled = segment - (at - spacing)
            if seconds > 0 {
                hold = min(BrushModel.holdLength, BrushModel.holdTime * segment / seconds)
                let now = segment / seconds
                speed = speed == 0 ? now : 0.7 * speed + 0.3 * now
            }
        }
        var fresh: [(Float, Mark)] = []
        for (t, step) in positions {
            let taper = BrushModel.taper(type, at: length / BrushModel.touchDown)
            let width = wash ? BrushModel.washTaper(type, at: length / BrushModel.touchDown) : taper
            let contact = wash ? BrushModel.washContact(at: length / BrushModel.touchDown) : taper
            fresh.append((t, Mark(point: start + (end - start) * t, direction: direction,
                                  width: BrushModel.pressureWidth(pressure(t)) * width, contact: contact, step: step,
                                  distance: length, slot: inkSlot,
                                  spread: wash ? BrushModel.washSpread(type, at: length / BrushModel.touchDown, end: ends.x) : 1)))
            length += step
        }
        var result: [(Float, BrushStamp)] = []
        let ready = length - hold
        // Held marks first, then this segment's, in order: each is stamped once it is `hold` behind.
        while let mark = pending.first, mark.distance < ready {
            pending.removeFirst()
            result += make(mark, options: options).map { (0, $0) }
        }
        for (t, mark) in fresh {
            if mark.distance < ready, pending.isEmpty {
                result += make(mark, options: options).map { (t, $0) }
            } else {
                pending.append(mark)
            }
        }
        // On a paper that draws (step 3.25, rice paper), the brush keeps letting its water and ink
        // out into the paper under it, held still or moving (step 3.26): draw × seconds of depth at
        // a full load, so a slower stroke lays more and bleeds wider.
        if draw > 0, seconds > 0 {
            let mark = Mark(point: end, direction: direction, width: BrushModel.pressureWidth(pressure(1)),
                            step: spacing, distance: length, slot: inkSlot)
            result += make(mark, wetAhead: false, held: draw * seconds, options: options).map { (1, $0) }
        }
        return result
    }

    /// The brush lifts: the held marks taper out over the end's length (6% of the stroke, 20 to
    /// 120 px, as far as is held), and the water left at the end pools over its last 4%.
    mutating func finish(options: ToolOptions = .defaults) -> [BrushStamp] {
        if type == .knife { return finishKnife(options: options) }
        var result: [BrushStamp] = []
        let lift = min(max(0.06 * length, 20), 120)
        for var mark in pending {
            let x = (length - mark.distance - mark.step) / lift
            let taper = BrushModel.taper(type, at: x)
            mark.width *= wash ? BrushModel.washTaper(type, at: x) : taper
            if wash {
                // Toward the lift its own end size (step P3), from the body's.
                if mark.distance >= BrushModel.touchDown { mark.spread = BrushModel.washSpread(type, at: x, end: ends.y) }
            }
            mark.contact *= wash ? BrushModel.washContact(at: x) : taper
            result += make(mark, fromEnd: length - mark.distance - mark.step, options: options)
        }
        pending = []
        // The pool: the brush's last water gathers where it lifts. Not for a dry brush.
        guard load >= (onPaper ? BrushModel.paperDryLoad : BrushModel.dryLoad) else { return result }
        // Watercolour paper (step P2): the brush dwells as it lifts, as where it landed.
        if wash, type != .flat, let last = history.last {
            result += make(last, wetAhead: false, dwell: BrushModel.washDwell, options: options)
        }
        let poolLength = max(0.04 * length, spacing(size: size))
        let pool = history.filter { $0.distance >= length - poolLength }
        // In the brush's own shape (its tips at full width), the amount following what is left in
        // the brush (the depth falls with the load), only up to the pool's saturation.
        for var mark in pool {
            // The rigger's pool is smaller, or it runs out of the thin line's silhouette (step 3.20).
            mark.width = max(mark.width, BrushModel.poolWidth)
            mark.contact = 1
            let share: Float = onPaper && type == .round ? BrushModel.paperRoundPoolShare : 1
            let water = wash ? BrushModel.washPool
                : (type == .rigger ? BrushModel.poolWater * 0.5 : BrushModel.poolWater) * share
            result += make(mark, water: water, wetAhead: false, options: options).map { stamp in
                var pooled = stamp
                // On watercolour paper (step P2) the leftover water joins the wash, uncapped.
                pooled.poolCap = wash ? 0 : BrushModel.poolCap * share
                pooled.bleed = 0
                pooled.bleedRadius = 0
                return pooled
            }
        }
        return result
    }

    /// The stamp for `mark` (and a clear one ahead with Wet on wet), using up the load; `water`
    /// scales its water (the pool).
    private mutating func make(_ mark: Mark, water waterScale: Float = 1, wetAhead: Bool = true,
                               held: Float? = nil, dwell: Float = 0, fromEnd: Float? = nil,
                               options: ToolOptions) -> [BrushStamp] {
        if type == .knife { return [knifeStamp(mark, options: options)] }
        // Watercolour paper (step P2): where the brush lands it dwells a moment and lays this share
        // of its depth at once, so the end holds as much water as the stroke and dries with it.
        if wash, type != .flat, dwell == 0, held == nil, waterScale == 1, mark.distance == 0, load > BrushModel.emptyLoad {
            let stroke = make(mark, held: nil, dwell: -1, options: options)
            return stroke + make(mark, wetAhead: false, dwell: BrushModel.washDwellStart, options: options)
        }
        guard load > BrushModel.emptyLoad else { return [] }
        history.append(mark)
        if let first = history.first, first.distance < mark.distance - BrushModel.historyLength {
            history.removeAll { $0.distance < mark.distance - BrushModel.historyLength }
        }
        let point = mark.point, direction = mark.direction, width = mark.width, step = mark.step, slot = mark.slot
        // The across axis: across the stroke. On canvas the flat's is fixed (a horizontal edge). On
        // paper (step P1) the flat is pulled sideways, its broad side across the stroke, a band its
        // full width whichever way it goes; on its edge it moves along its thin edge, a hairline.
        let across = SIMD2(-direction.y, direction.x)
        let axis = type != .flat ? across : !onPaper ? SIMD2<Float>(1, 0) : settings.onEdge ? direction : across
        let along = SIMD2(axis.y, -axis.x)
        let active = BrushModel.activeCount(tips, type: type, width: width)
        // The rigger's few long hairs press flatter all over (the whole brush scales with the
        // width); the fan spreads its tips wider; the others press more tips down.
        let acrossScale: Float = BrushModel.pressureAddsTips(type) || type == .rigger ? 1 : width
        // Watercolour paper (step P3): near its ends its own size.
        let half = size / 2 * (type == .rigger ? width : 1) * mark.spread
        // Extents of the active tips along and across the stroke, canvas px.
        var alongMin = Float.infinity, alongMax = -Float.infinity, acrossMin = Float.infinity, acrossMax = -Float.infinity
        var reach: Float = 0
        // Over every touching tip, lifted ones too: the brush holds and loses water by its whole shape,
        // the same whichever tips this stroke lifts.
        for tip in tips.prefix(active) {
            let offset = (axis * tip.offset.x * acrossScale + along * tip.offset.y) * half
            let r = max(tip.radius * half, 1 / cellsPerPixel)
            let a = dot(offset, direction), c = dot(offset, SIMD2(-direction.y, direction.x))
            alongMin = min(alongMin, a - r); alongMax = max(alongMax, a + r)
            acrossMin = min(acrossMin, c - r); acrossMax = max(acrossMax, c + r)
            reach = max(reach, simd_length(offset) + r)
        }
        guard alongMax > alongMin else { return [] }
        let alongExtent = alongMax - alongMin, acrossExtent = acrossMax - acrossMin
        // The flat on watercolour paper (step P2): where it touches down and lifts, its edge catches
        // only the tooth's high points at first, then all of it: a soft, slightly ragged end the
        // band's width, not a square cut.
        // Step P3: the round and mop too, less far and each stroke by its own amount.
        let ragLength = (type == .flat ? BrushModel.washRagShare : BrushModel.washEndRagShare) * size
        let startTop = type == .flat ? BrushModel.washRagTop : ends.z, endTop = type == .flat ? BrushModel.washRagTop : ends.w
        let rag = wash && type != .rigger && type != .fan && held == nil && dwell == 0
            ? max(BrushModel.washRag(mark.distance / ragLength, top: startTop),
                  fromEnd.map { BrushModel.washRag($0 / ragLength, top: endTop) } ?? -1) : -1
        let threshold = max(dryThreshold, rag)
        // A light touch lets out less water as well as touching less of the paper; touching down
        // and lifting off, the brush lets out less again.
        let full = onPaper ? BrushModel.fullDepth * BrushModel.paperDepthShare(load: load) * BrushModel.paperWater(type)
            : BrushModel.depth(load: load)
        // On watercolour paper (step P2) the brush lays washWater times the water, at 1 / washWater
        // the concentration; the load runs down by the water it would have laid before.
        let washScale: Float = wash ? BrushModel.washWater : 1
        let depth = full * width * mark.contact * waterScale * washScale
        // Each stamp lays its share of the depth: a point under the brush is passed over by
        // alongExtent / step stamps.
        // A brush held still (step 3.25) lays `held` depth, thinning as it empties.
        let water = held.map { $0 * (load / 0.7) * (load / 0.7) } ?? (dwell > 0 ? depth * dwell : depth * step / alongExtent)
        // A dwell lays what this many px of stroke would.
        let laidStep = dwell > 0 ? dwell * alongExtent : step
        let concentration = slot >= 0
            ? pigmentLoad * settings.pigment / BrushModel.defaultPigment * BrushModel.strength(type)
                * BrushModel.dryRichness(load: load, from: onPaper ? BrushModel.paperDryLoad : BrushModel.dryLoad)
                * (onPaper ? BrushModel.paperStrength(type) : 1) / washScale
            : 0
        // The flat's ragged ends only mask where it touches: they stay a wet stroke.
        let wet = dryThreshold < 0
        if thirsty {
            // A thirsty brush (step P3): it lays nothing and drinks from wetter paint under it.
            var drinking = BrushStamp(position: point * cellsPerPixel, axis: axis, radius: half * cellsPerPixel, water: 0,
                                      concentration: 0, dryThreshold: -1, slot: -1, tipOffset: 0, tipCount: UInt32(active),
                                      extent: reach * cellsPerPixel + 2, acrossScale: acrossScale)
            drinking.load = load
            drinking.standing = 2
            stamped = true
            return [drinking]
        }
        var main = BrushStamp(position: point * cellsPerPixel, axis: axis, radius: half * cellsPerPixel, water: water,
                              concentration: concentration, dryThreshold: threshold, slot: Int32((0..<4).contains(slot) ? slot : -1),
                              tipOffset: 0, tipCount: UInt32(active), extent: reach * cellsPerPixel + 2,
                              acrossScale: acrossScale)
        main.ridges = Float(BrushModel.streakKnots(type))
        main.load = load
        let landing = BrushModel.taper(type, at: mark.distance / BrushModel.touchDown)
        main.body = (1 + BrushModel.paintBulge * exp(-mark.distance / (BrushModel.paintBulgeLength * size)))
            / max(landing, 0.2)
        main.fresh = stamped ? 0 : 1
        main.standing = wash ? 1 : 0
        stamped = true
        if wet, concentration > 0 {
            // Each place beside the brush is in the band about once: the whole release at once.
            main.bleed = depth * concentration * BrushModel.bleedRate
            main.bleedRadius = BrushModel.bleedReach * acrossExtent / 2 * cellsPerPixel
            main.bleedBand = step * cellsPerPixel
            main.motionAcross = SIMD2(-direction.y, direction.x)
            main.bleedInner = BrushModel.bleedInner * acrossExtent / 2 * cellsPerPixel
        }
        // Bristles press some pigment straight into the paper, so their streaks stay; a dry brush
        // presses all of it, crisp.
        main.stain = wet ? (wash ? BrushModel.washStain : BrushModel.stain) : 1
        var result = [main]
        var used = (held == nil ? depth * laidStep : water * alongExtent) * acrossExtent
            * BrushModel.touchedShare(dryThreshold: threshold)
        if settings.wetOnWet, wetAhead {
            var clear = main
            clear.position = (point + direction * (alongExtent / 2 + 0.25 * acrossExtent)) * cellsPerPixel
            clear.water = water * BrushModel.wetAheadShare
            clear.concentration = 0
            clear.slot = -1
            clear.dryThreshold = -1
            clear.bleed = 0
            clear.bleedRadius = 0
            clear.stain = 0
            result.append(clear)
            used *= 1 + BrushModel.wetAheadShare
        }
        // The load falls with the water laid, relative to what this type holds at its default size.
        // On paper (step P1) a brush holds water by its size, so any size goes as far.
        let defaultExtent = type.defaultSize * (type == .rigger ? 1 : 0.9)
        if onPaper {
            load = max(load - (depth / washScale / BrushModel.fullDepth) * laidStep / (type.reach * BrushModel.paperReachScale)
                * BrushModel.touchedShare(dryThreshold: threshold) * (settings.wetOnWet ? 1 + BrushModel.wetAheadShare : 1), 0)
        } else {
            load = max(load - (depth / BrushModel.fullDepth) * (acrossExtent / defaultExtent) * step / type.reach
                * BrushModel.touchedShare(dryThreshold: threshold) * (settings.wetOnWet ? 1 + BrushModel.wetAheadShare : 1), 0)
        }
        laid += used * cellsPerPixel * cellsPerPixel
        return result
    }

    // MARK: Palette knife (step 3.37)

    /// One stamp of the blade at `mark`: rigid, full width whatever the pressure, held across the
    /// stroke. `water` is the plane's height in canvas px (0: a clean knife), `knife` 1, `ridges`
    /// the stroke's blade seed (its profile's nicks and unevenness, step 3.38). The plane is thinner
    /// under more pressure, varies slowly along the stroke (about ±15%) and heaps a little where the
    /// blade lands; the knife's load runs thin along the stroke, so its end breaks up on the weave.
    private mutating func knifeStamp(_ mark: Mark, dump: Bool = false, options: ToolOptions) -> BrushStamp {
        history = [mark]
        let direction = mark.direction
        let axis = SIMD2(-direction.y, direction.x)
        let half = size / 2
        let loaded = settings.water > BrushModel.emptyLoad
        if loaded {
            let used = mark.distance / KnifeModel.reach
            load = max(settings.water * (1 - used * used * used), 0)
        }
        let pressure = min(max((mark.width - 0.25) / 0.75, 0), 1)
        let level = KnifeModel.level * (1.1 - 0.2 * pressure * options.knifePressure)
            * (1 + KnifeModel.drift * KnifeModel.noise(mark.distance / KnifeModel.driftLength, seed: seed))
            * (1 + KnifeModel.landing * exp(-mark.distance / KnifeModel.landingLength))
        let reach = (simd_length(SIMD2(half + KnifeModel.edgeReach, KnifeModel.heap)) + 2) * cellsPerPixel
        var stamp = BrushStamp(position: mark.point * cellsPerPixel, axis: axis, radius: half * cellsPerPixel,
                               water: loaded ? level : 0, concentration: 0, dryThreshold: -1,
                               slot: Int32((0..<4).contains(mark.slot) ? mark.slot : 0), tipOffset: 0, tipCount: 1,
                               extent: reach, acrossScale: 1)
        stamp.load = loaded ? load : 0
        stamp.ridges = Float(seed % 997)
        stamp.knife = dump ? 2 : 1
        // Pickup off (step 4.3): the blade lifts nothing (stain is unused by knife stamps).
        if !options.knifePickup { stamp.stain = 1 }
        stamp.fresh = stamped ? 0 : 1
        stamped = true
        return stamp
    }

    /// The knife lifts: its held marks, then what the blade still carries is left where it lifts.
    private mutating func finishKnife(options: ToolOptions) -> [BrushStamp] {
        var result = pending.map { knifeStamp($0, options: options) }
        pending = []
        if let last = history.last {
            result.append(knifeStamp(last, dump: true, options: options))
        }
        return result
    }
}

/// The palette knife's blade (step 3.37). Must match the Knife constants in Surface.metal.
public enum KnifeModel {
    /// Blade width, canvas px.
    public static let width: Float = 48
    /// Height of the plane a loaded blade lays, canvas px.
    public static let level: Float = 1.6
    /// The soft lip squeezed out at each end of a loaded blade: canvas px wide (step 3.38).
    public static let ridgeWidth: Float = 3
    /// The furthest anything reaches beyond the blade's end: the scrape's pushed ridges and the
    /// edges' wander, canvas px.
    static let edgeReach: Float = 12
    /// The plane's slow variation along the stroke: ± this share, over about this many canvas px...
    static let drift: Float = 0.15
    static let driftLength: Float = 140
    /// ...the heap where the blade lands, as a share of the plane, falling off over this length...
    static let landing: Float = 0.3
    static let landingLength: Float = 40
    /// ...and the stroke length over which a loaded knife's load runs out, falling with the cube of
    /// the length laid: it holds well, then runs thin over the last part (step 3.38; from Water 0.7
    /// it breaks up on the weave from about 900 px, mostly over the last fifth of 1200 px).
    static let reach: Float = 1250

    /// Smooth 1D value noise, -1...1, seeded.
    static func noise(_ x: Float, seed: UInt64) -> Float {
        func hash(_ i: Int) -> Float {
            var h = UInt64(bitPattern: Int64(i)) &* 0x9E37_79B9_7F4A_7C15 ^ seed &* 0xBF58_476D_1CE4_E5B9
            h ^= h >> 31; h = h &* 0x94D0_49BB_1331_11EB; h ^= h >> 29
            return Float(h >> 40) / Float(1 << 24) * 2 - 1
        }
        let i = Int(x.rounded(.down)), f = x - Float(i)
        let u = f * f * (3 - 2 * f)
        return hash(i) + (hash(i + 1) - hash(i)) * u
    }
    /// How far the heap left where the knife lifts reaches ahead of the blade, canvas px.
    public static let heap: Float = 8
    /// Canvas px between stamps.
    static let spacing: Float = 1
}
