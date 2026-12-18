import Foundation
import simd
import PendaEngine

/// One scripted input sample, in canvas pixels and simulation seconds. Ink is 1-based, as in the app.
public struct ScriptEvent: Codable, Equatable {
    public enum Kind: String, Codable {
        case press, move, release, end
    }

    public var time: Double
    public var kind: Kind
    public var id: UInt64
    public var tool: String
    public var ink: Int
    public var x: Float
    public var y: Float
    public var velocityX: Float
    public var velocityY: Float
    /// Pressure 0...1 and the device (step 3.17); a mouse at full pressure when absent.
    public var pressure: Float?
    public var source: String?
    /// Canvas and linen (step C2): the free colour ("#RRGGBB") a press picks before it paints.
    public var colour: String?
    /// Step P1: the brush's size (canvas px, its type taken from the tool) and Pigment (0...1)
    /// a press sets before it paints; the scene's or the panel's when absent.
    public var brushSize: Float?
    public var brushPigment: Float?

    public init(time: Double, kind: Kind, id: UInt64, tool: String, ink: Int, x: Float, y: Float,
                velocityX: Float, velocityY: Float, pressure: Float? = nil, source: String? = nil) {
        self.time = time
        self.kind = kind
        self.id = id
        self.tool = tool
        self.ink = ink
        self.x = x
        self.y = y
        self.velocityX = velocityX
        self.velocityY = velocityY
        self.pressure = pressure
        self.source = source
    }

    /// The tool: "dropper", "finger", "resist" (silk, step 3.39), "comb", "pen" (step 3.46), "pencil" (step 3.48), "blot" (step 3.51), or "brush:<type>" (with ":wet"
    /// for Wet on wet).
    public var contactTool: Tool {
        if tool == "finger" { return .finger }
        if tool == "resist" { return .resist }
        if tool == "comb" { return .comb }
        if tool == "pen" { return .pen }
        if tool == "pencil" { return .pencil }
        if tool == "blot" { return .blot }
        let parts = tool.split(separator: ":")
        if parts.first == "brush" {
            return .brush(parts.count > 1 ? BrushType(rawValue: String(parts[1])) ?? .round : .round)
        }
        return .dropper
    }

    /// A brush event with Wet on wet on.
    public var isWetOnWet: Bool { tool.hasSuffix(":wet") }

    /// A brush event with the panel's Water at Dry (`BrushSettings.dryWater`).
    public var isDry: Bool { tool.contains(":dry") }

    /// A palette knife event with the knife clean (the panel's Water at 0, step 3.37).
    public var isClean: Bool { tool.contains(":clean") }
    /// A thirsty brush (step P3): clean, no pigment, holding little water (Water 0.2).
    public var isThirsty: Bool { tool.contains(":thirsty") }

    /// A flat moved along its thin edge, or a rigger on its side (`BrushSettings.onEdge`, step P1).
    public var isOnEdge: Bool { tool.contains(":edge") }

    /// The event the app's input layer would deliver for this sample (a mouse at full pressure
    /// unless the event says otherwise).
    public var contactEvent: ContactEvent {
        if kind == .end {
            return .ended(id: id, timestamp: time)
        }
        return .update(Contact(id: id, position: SIMD2(x, y), velocity: SIMD2(velocityX, velocityY),
                               touching: kind != .release, pressure: pressure ?? 1, tool: contactTool,
                               source: source.flatMap(ContactSource.init(rawValue:)) ?? .mouse, timestamp: time))
    }
}

/// Ink placed directly at t = 0, with no push on the water.
public struct Marker: Codable, Equatable {
    public var x: Float
    public var y: Float
    /// Fraction of the canvas short side.
    public var radius: Float
    public var ink: Int
    public var density: Float
    /// When it is placed, seconds; nil at the start.
    public var time: Double? = nil
    /// Step BC2: the drop's radius in canvas px (6 to 420), in place of `radius`, and its free
    /// colour ("#RRGGBB"), in place of `ink`'s.
    public var r: Float? = nil
    public var colour: String? = nil

    /// The radii a drop's `r` may have, in canvas px at 2560 × 1440 (in proportion on other canvases).
    public static let dropRadii: ClosedRange<Float> = 6...420

    /// A drop of `colour`, `r` canvas px, at (x, y).
    public static func drop(_ x: Float, _ y: Float, r: Float, colour: String, time: Double? = nil) -> Marker {
        precondition(dropRadii.contains(r), "A drop's r is 6 to 420 px")
        return Marker(x: x, y: y, radius: 0, ink: 1, density: 1, time: time, r: r, colour: colour)
    }
}

extension Scene {
    /// Step OL1: the same scene on a canvas `factor` times as large each way (5120 × 2880 for 2),
    /// everything placed in canvas px scaled with it: drops, their radii, strokes and speeds.
    public func scaled(by factor: Float) -> Scene {
        var scene = self
        let canvas = self.canvas ?? GridSize(width: 2560, height: 1440)
        scene.canvas = GridSize(width: Int((Float(canvas.width) * factor).rounded()),
                                height: Int((Float(canvas.height) * factor).rounded()))
        scene.markers = markers.map { marker in
            var marker = marker
            marker.x *= factor
            marker.y *= factor
            marker.r = marker.r.map { $0 * factor }
            return marker
        }
        scene.events = events.map { event in
            var event = event
            event.x *= factor
            event.y *= factor
            event.velocityX *= factor
            event.velocityY *= factor
            return event
        }
        return scene
    }
}

public struct Scene {
    public var name: String
    public var frameTimes: [Double]
    public var events: [ScriptEvent] = []
    public var markers: [Marker] = []
    /// Print liquid speed at each frame.
    public var reportsVelocity = false
    /// Times at which the surface height is also written, as greyscale.
    public var heightFrames: [Double] = []
    /// Canvas paint left to dry (step 3.35): at each `time` the paint ages by `seconds` at once.
    public var paintAging: [(time: Double, seconds: Double)] = []
    /// On paper (step 3.51): at each `time` the surface inside `box` (canvas px: x0, y0, x1, y1)
    /// is aged dry at once.
    public var paperDrying: [(time: Double, box: SIMD4<Float>)] = []
    /// The brush's size (canvas px) for the whole scene (step C4b); nil: the default.
    public var brushSize: Float?
    /// On paper (step 3.51): washes laid at once at `time`, discs of `radius` canvas px at
    /// `centre`, `water` deep, carrying `pigment` per unit of water in `ink` (1-based).
    public var washes: [(time: Double, centre: SIMD2<Float>, radius: Float, water: Float, ink: Int, pigment: Float)] = []

    /// The canvas the scene is played on (step C2); nil: the standard 3840 × 2160.
    public var canvas: GridSize?
    /// Step BC1: the canvas's base colour ("#RRGGBB"); nil keeps the material's own.
    public var base: String?

    public var defaultSeconds: Double { frameTimes.max() ?? 0 }
    /// The material the scene is played on (step 3.56): set from Scenes.materialID(ofScene:) by
    /// Scenes.scene(named:); previews and measures use it unless told otherwise.
    public var materialID = "water"

    public init(name: String, frameTimes: [Double], events: [ScriptEvent] = [], markers: [Marker] = [],
                reportsVelocity: Bool = false, heightFrames: [Double] = []) {
        self.name = name
        self.frameTimes = frameTimes
        self.events = events
        self.markers = markers
        self.reportsVelocity = reportsVelocity
        self.heightFrames = heightFrames
    }
}

public enum Scenes {
    public static let canvasWidth = Float(OffscreenSession.canvas.width)
    public static let canvasHeight = Float(OffscreenSession.canvas.height)
    /// Input samples per second while a contact moves.
    public static let sampleRate = 240.0

    public static let names = ["drops", "stir", "sink", "drift", "light", "droplanding", "ripples", "fold"]
    /// Scenes for surface materials (paper, step 3.15).
    public static let paperNames = ["wash", "wetonwet", "strokes", "glaze", "granulation", "backrun", "backrun-control"]
    /// Brush scenes on paper (step 3.17).
    /// Rice paper scenes (step 3.25); their frames are named dab, strokes and enso.
    public static let riceNames = ["rice-dab", "rice-strokes", "enso", "halo"]
    public static let silkNames = ["silk", "silk-red"]
    /// Oil on water scenes (step 3.41).
    public static let oilNames = ["oil"]
    /// Marbling scenes (step 3.43).
    public static let marblingNames = ["marbling"]
    /// Canvas scenes (step 3.28); their frames are named strokes, drybrush and impasto.
    public static let canvasNames = ["canvas-strokes", "canvas-drybrush", "canvas-impasto", "canvas-body", "canvas-wetblend", "canvas-knife"]
    public static let brushNames = ["brushtypes", "load", "flatangle", "pressure", "wetblend", "drybrush", "sketch"]
    /// Step P1's previews for review, watercolour paper on a 2560 × 1440 canvas.
    public static let p1Names = ["p1-flat-wash", "p1-graded-wash", "p1-wet-in-wet", "p1-glaze", "p1-drybrush", "p1-flat-brush"]
    /// Step P2's preview, watercolour paper on a 2560 × 1440 canvas.
    public static let p2Names = ["p2-sky"]
    /// Step P3's preview: p1-wet-in-wet once dried.
    public static let p3Names = ["p3-bloom-dry"]
    /// A thirsty brush's Water in scenes (step P3).
    public static let thirstyWater: Float = 0.2

    /// Every scene `scene(named:)` knows (step 3.56).
    public static var allNames: [String] {
        names + ["dab", "stroke1"] + paperNames + brushNames + riceNames + silkNames + oilNames + marblingNames + canvasNames
            + penNames + pencilNames + blotNames + deepWashNames + presetNames + colourNames + p1Names + p2Names + p3Names + s0Names + m0Names + mk1Names + mk2Names + bc1Names
    }

    /// Step BC1's previews: light colours on a dark base, and paper's texture on a cream one.
    public static let bc1Names = ["bc1-oil-dark", "bc1-water-dark", "bc1-paper-cream", "bc2-oil-night", "bc2-oil-cream",
                                  "bc2-water-night", "ol1-oil-night", "ol1-oil-cream", "ol1-lone",
                                  "ol1-oil-night-2x", "ol2-small"]

    /// Step OL2: small pearl drops (r under 24: no dark band) and one r 100 (with one), apart, on
    /// #0B0D12, to 3 s.
    public static let ol2Small: [(centre: SIMD2<Float>, r: Float)] = [
        (SIMD2(400, 400), 10), (SIMD2(800, 400), 16), (SIMD2(1200, 400), 22), (SIMD2(1900, 900), 100),
    ]

    static var ol2SmallScene: Scene {
        let markers = ol2Small.map { Marker.drop($0.centre.x, $0.centre.y, r: $0.r, colour: bc1Pearl) }
        var scene = Scene(name: "ol2-small", frameTimes: [3], markers: markers)
        scene.canvas = GridSize(width: 2560, height: 1440)
        scene.base = bc1Night
        return scene
    }

    /// Step OL1: the three ice-blue drops inside the pearl body, and when they fall (after the
    /// pearl and gold have merged).
    public static let ol1IceDrops: [(centre: SIMD2<Float>, r: Float)] = [
        (SIMD2(1620, 760), 40), (SIMD2(1840, 900), 26), (SIMD2(1700, 1040), 18),
    ]
    public static let ol1IceTime = 2.5
    /// Step OL1: the lone drops' centres and radii (canvas px), far enough apart that the flow from
    /// placing one does not reach the others.
    public static let ol1Lone: [(centre: SIMD2<Float>, r: Float)] = [
        (SIMD2(260, 260), 40), (SIMD2(760, 1000), 160), (SIMD2(1800, 640), 380),
    ]

    /// Step OL1: three lone pearl drops (r 40, 160, 380) on #0B0D12, to 6 s, for roundness.
    static var ol1LoneScene: Scene {
        let markers = ol1Lone.map { Marker.drop($0.centre.x, $0.centre.y, r: $0.r, colour: bc1Pearl) }
        var scene = Scene(name: "ol1-lone", frameTimes: [6], markers: markers)
        scene.canvas = GridSize(width: 2560, height: 1440)
        scene.base = bc1Night
        return scene
    }

    /// Step BC2's oil bodies: centre and radius (canvas px). The gold touches the pearl at its
    /// upper left (centres r + r apart, at 225°), so they merge into one body.
    public static let bc2Pearl = (centre: SIMD2<Float>(1700, 820), r: Float(380))
    public static let bc2Gold = (centre: SIMD2<Float>(1700, 820) - (380 + 220) * SIMD2<Float>(0.7071, 0.7071), r: Float(220))
    public static let bc2Rose = (centre: SIMD2<Float>(620, 520), r: Float(160))

    /// Step BC2 on oil on water, 2560 × 1440, played to 6 s: a large pearl body with gold merged at
    /// its upper left and three small ice-blue drops inside it, a rose drop at the upper left, 40
    /// small drops (r 6 to 30, the four colours) scattered loosely and denser near the bodies, and
    /// one slow stir from (300, 1200) curving to (1100, 900) between the bodies.
    /// `iceInside` (step OL1): the ice-blue drops fall inside the pearl body at `ol1IceTime`, after
    /// the merge, where OL1 keeps each its own lens.
    static func bc2Oil(name: String, base: String, iceInside: Bool = false) -> Scene {
        var markers = [
            Marker.drop(bc2Pearl.centre.x, bc2Pearl.centre.y, r: bc2Pearl.r, colour: bc1Pearl),
            Marker.drop(bc2Gold.centre.x, bc2Gold.centre.y, r: bc2Gold.r, colour: bc1Gold),
            Marker.drop(bc2Rose.centre.x, bc2Rose.centre.y, r: bc2Rose.r, colour: bc1Rose),
        ]
        markers += iceInside
            ? ol1IceDrops.map { Marker.drop($0.centre.x, $0.centre.y, r: $0.r, colour: bc1Ice, time: ol1IceTime) }
            : [Marker.drop(1600, 700, r: 40, colour: bc1Ice), Marker.drop(1820, 900, r: 26, colour: bc1Ice),
               Marker.drop(1660, 1010, r: 18, colour: bc1Ice)]
        let colours = [bc1Pearl, bc1Gold, bc1Ice, bc1Rose]
        let bodies = [bc2Pearl, bc2Gold, bc2Rose]
        var seed: UInt64 = 0xBC2_5EED
        func random() -> Float {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(seed >> 40) / Float(1 << 24)
        }
        var placed = 0
        while placed < 40 {
            let r = 6 + 24 * random() * random()
            var point: SIMD2<Float>
            if placed < 28 {
                // Near a body: in a band 30 to 260 px past its edge.
                let body = bodies[Int(random() * 3) % 3]
                let angle = 2 * Float.pi * random()
                let distance = body.r + 30 + 230 * random()
                point = body.centre + distance * SIMD2(cos(angle), sin(angle))
            } else {
                point = SIMD2(80 + 2400 * random(), 80 + 1280 * random())
            }
            guard point.x > r + 20, point.x < 2560 - r - 20, point.y > r + 20, point.y < 1440 - r - 20,
                  !bodies.contains(where: { simd_distance($0.centre, point) < $0.r + r + 12 }) else { continue }
            markers.append(Marker.drop(point.x, point.y, r: r, colour: colours[placed % 4]))
            placed += 1
        }
        // The stir: a slow curve below the rose and left of the pearl and gold (about 160 px/s).
        let curve = (0...16).map { index -> SIMD2<Float> in
            let s = Float(index) / 16
            let a = SIMD2<Float>(300, 1200), c = SIMD2<Float>(860, 1180), b = SIMD2<Float>(1100, 900)
            return (1 - s) * (1 - s) * a + 2 * (1 - s) * s * c + s * s * b
        }
        let events = stir(id: 1, from: 0.8, through: curve, speed: 180)
        var scene = Scene(name: name, frameTimes: [6], events: events, markers: markers)
        scene.canvas = GridSize(width: 2560, height: 1440)
        scene.base = base
        return scene
    }

    /// Step BC2: bc1-water-dark with more ice blue (two drops, each held 1.2 s), so the blue shows
    /// beside the white.
    static var bc2WaterNight: Scene {
        var scene = bc1WaterDark
        scene.name = "bc2-water-night"
        var events = scene.events.filter { $0.id != 10 }
        let release = (events.filter { $0.id == 3 }.map(\.time).max() ?? 0) + 0.05
        events += coloured(press(id: 10, ink: 1, at: SIMD2(1320, 700), from: release, hold: 1.2), bc1Ice)
        events += coloured(press(id: 11, ink: 1, at: SIMD2(1040, 860), from: release + 1.3, hold: 1.2), bc1Ice)
        // The curl starts after them.
        let shift = 2.6 - 0.8 + 0.05
        events = events.map { event in
            var event = event
            if event.id == 20 { event.time += shift }
            return event
        }
        scene.events = events
        scene.frameTimes = [(events.map(\.time).max() ?? 0) + 2.5]
        return scene
    }
    public static let bc1Night = "#0B0D12"
    public static let bc1Cream = "#EFE6D2"
    public static let bc1Pearl = "#F3F1EC"
    public static let bc1Gold = "#E8C77A"
    public static let bc1Ice = "#A9C7E8"
    public static let bc1Rose = "#E8A9B8"

    /// The pearl oil drops of bc1-oil-dark: centre and how long the dropper is held (canvas px, s).
    public static let bc1PearlDrops: [(centre: SIMD2<Float>, hold: Double)] = [
        (SIMD2(520, 470), 0.9), (SIMD2(1240, 980), 0.7), (SIMD2(2020, 420), 0.5), (SIMD2(1980, 1120), 0.3),
    ]

    /// Step BC1 on oil on water, base #0B0D12 on a 2560 × 1440 canvas: drops of pearl, gold, ice
    /// blue and rose oil, large and small, two pairs dropped touching so they merge, then two gentle
    /// finger stirs through two of the drops. Frame 2.5 s after the last stir.
    static var bc1OilDark: Scene {
        var events: [ScriptEvent] = []
        var start = 0.0
        var id: UInt64 = 1
        func drop(_ point: SIMD2<Float>, _ hold: Double, _ colour: String) {
            events += coloured(press(id: id, ink: 1, at: point, from: start, hold: hold), colour)
            id += 1
            start += hold + 0.15
        }
        for (centre, hold) in bc1PearlDrops { drop(centre, hold, bc1Pearl) }
        // Large and small in the other three colours.
        drop(SIMD2(900, 360), 0.6, bc1Gold)
        drop(SIMD2(1600, 640), 0.8, bc1Ice)
        drop(SIMD2(320, 1100), 0.45, bc1Rose)
        drop(SIMD2(2300, 760), 0.25, bc1Gold)
        drop(SIMD2(760, 1240), 0.3, bc1Ice)
        // Two touching pairs that merge: gold beside rose, ice beside rose.
        drop(SIMD2(1380, 300), 0.55, bc1Gold)
        drop(SIMD2(1470, 300), 0.45, bc1Rose)
        drop(SIMD2(1700, 1180), 0.5, bc1Ice)
        drop(SIMD2(1785, 1180), 0.35, bc1Rose)
        start += 0.6
        // Two gentle stirs: a slow arc through the big ice drop and one through the small gold.
        events += stroke(id: 60, from: start, duration: 3) { s in
            SIMD2(Float(1440 + 320 * s), Float(640 + 120 * sin(.pi * s)))
        }
        events += stroke(id: 61, from: start + 3.4, duration: 2.5) { s in
            SIMD2(Float(2200 + 200 * s), Float(860 - 160 * s))
        }
        let last = events.map(\.time).max() ?? 0
        var scene = Scene(name: "bc1-oil-dark", frameTimes: [last + 2.5], events: events)
        scene.canvas = GridSize(width: 2560, height: 1440)
        scene.base = bc1Night
        return scene
    }

    /// Where bc1-water-dark's white ink is dropped (canvas px), each held 0.8 s.
    public static let bc1WhiteDrops: [SIMD2<Float>] = [SIMD2(900, 620), SIMD2(1500, 760), SIMD2(1180, 980)]

    /// Step BC1 on water, base #0B0D12 on a 2560 × 1440 canvas: three drops of white ink #F3F1EC and
    /// a little ice blue, then one slow curling stroke through them. Frame 2.5 s after the stroke.
    static var bc1WaterDark: Scene {
        var events: [ScriptEvent] = []
        var start = 0.0
        for (index, point) in bc1WhiteDrops.enumerated() {
            events += coloured(press(id: UInt64(index + 1), ink: 1, at: point, from: start, hold: 0.8), bc1Pearl)
            start += 0.95
        }
        events += coloured(press(id: 10, ink: 1, at: SIMD2(1320, 700), from: start, hold: 0.3), bc1Ice)
        start += 0.8
        // A curl: a slow spiral out through the drops.
        events += stroke(id: 20, from: start, duration: 4) { s in
            let angle = Float(s) * 3 * .pi
            let radius = Float(80 + 260 * s)
            return SIMD2(1200 + radius * cos(angle), 800 + radius * 0.8 * sin(angle))
        }
        let last = events.map(\.time).max() ?? 0
        var scene = Scene(name: "bc1-water-dark", frameTimes: [last + 2.5], events: events)
        scene.canvas = GridSize(width: 2560, height: 1440)
        scene.base = bc1Night
        return scene
    }

    /// Step BC1 on watercolour paper, base Cream #EFE6D2: one glaze of #3050AA, four strokes,
    /// to show the paper's texture and grain survive the tint.
    static var bc1PaperCream: Scene {
        var events: [ScriptEvent] = []
        _ = p1Rows(firstID: 1, from: 0, rows: 4, top: 420, step: 140, x: 520...2040, colour: "#3050AA", into: &events)
        var scene = p1Scene("bc1-paper-cream", events)
        scene.base = bc1Cream
        return scene
    }

    /// Free colour scenes (step C2), on canvas and on linen.
    public static let colourNames = ["c2-canvas-colours", "c2-linen-colours", "c3-marbling-colours", "c3-sumi-colours",
                                     "c4-paper-colours", "c4-silk-colours", "c5-water-colours", "c5-honey-colours",
                                     "d1-water-colours", "d1-honey-colours", "c5d-oil-colours", "d2-milk-colours"]

    /// Step C4b, paper and silk on a 2560 × 1440 canvas: eight broad overlapping vertical washes
    /// left to right in eight colours (round brush, 300 px, 600 px/s), each aged dry before the next
    /// so dry paint locks when a fifth colour needs a slot; then one wet horizontal wash of #B8263A
    /// across the top third. On silk the silk scene's resist circle and wavy line come first (scaled
    /// to the canvas). Frame 2.5 s after the last event.
    static func paperColours(name: String, silk: Bool) -> Scene {
        let colours = ["#3050AA", "#B8263A", "#E8B62A", "#2E9E5B", "#5B2A86", "#D98A2B", "#14325E", "#8FC1B5"]
        let speed: Float = 600
        let whole = SIMD4<Float>(0, 0, 2560, 1440)
        var events: [ScriptEvent] = []
        var drying: [(time: Double, box: SIMD4<Float>)] = []
        var start = 0.0
        if silk {
            let scale: Float = 2.0 / 3.0, l = silkLayout
            events += stroke(id: 100, from: 0, duration: silkLineSeconds, tool: "resist") { s in
                let angle = Float(s) * 2 * .pi * 1.02
                return (l.circleCentre + l.circleRadius * SIMD2(cos(angle), sin(angle))) * scale
            }
            events += stroke(id: 101, from: 0, duration: silkLineSeconds, tool: "resist") { s in
                (l.waveStart + SIMD2(l.waveLength * Float(s), l.waveAmplitude * sin(Float(s) * 4 * .pi))) * scale
            }
            start = silkLineSeconds + 0.4
        }
        for (index, colour) in colours.enumerated() {
            let x = Float(330 + index * 270)
            let from = SIMD2<Float>(x, 160), to = SIMD2<Float>(x + 40, 1280)
            let length = distance(from, to)
            events += coloured(brushStroke(id: UInt64(index + 1), from: start, type: .round, ink: 1, length: length,
                                           speed: speed) { s in from + (to - from) * Float(s) }, colour)
            let end = start + Double(length / speed)
            drying.append((end + 1.0, whole))
            start = end + 1.3
        }
        let from = SIMD2<Float>(150, 260), to = SIMD2<Float>(2410, 300)
        let length = distance(from, to)
        events += coloured(brushStroke(id: 20, from: start, type: .round, ink: 1, length: length, speed: speed) { s in
            from + (to - from) * Float(s)
        }, "#B8263A")
        let last = events.map(\.time).max() ?? 0
        var scene = Scene(name: name, frameTimes: [last + 2.5], events: events)
        scene.canvas = GridSize(width: 2560, height: 1440)
        scene.paperDrying = drying
        scene.brushSize = 300
        return scene
    }

    // MARK: Step P1 previews

    /// The P1 previews' round brush: large, at the app's normal speed.
    static let p1Size: Float = 200
    static let p1Speed: Float = 600

    /// `events` with a press's colour, brush size and Pigment set.
    static func p1Brush(_ events: [ScriptEvent], colour: String, size: Float, pigment: Float? = nil) -> [ScriptEvent] {
        coloured(events, colour).map { event in
            var event = event
            event.brushSize = size
            event.brushPigment = pigment
            return event
        }
    }

    /// One straight brush stroke from `from` to `to` at `speed`, from `start`; returns its end time.
    static func p1Stroke(id: UInt64, from start: Double, tool: BrushType = .round, dry: Bool = false, edge: Bool = false,
                         _ from: SIMD2<Float>, _ to: SIMD2<Float>, speed: Float = p1Speed, colour: String, size: Float = p1Size,
                         pigment: Float? = nil, into events: inout [ScriptEvent]) -> Double {
        let length = distance(from, to)
        var stroke = brushStroke(id: id, from: start, type: tool, ink: 1, dry: dry, length: length, speed: speed) { s in
            from + (to - from) * Float(s)
        }
        if edge { stroke = stroke.map { var e = $0; e.tool += ":edge"; return e } }
        events += p1Brush(stroke, colour: colour, size: size, pigment: pigment)
        return start + Double(length / speed)
    }

    /// Back-and-forth horizontal strokes, each starting where the last ended, one row lower: a wash
    /// over `x` from row `top` down by `step`. `pigments` per stroke (nil: the panel's).
    static func p1Rows(firstID: UInt64, from start: Double, rows: Int, top: Float, step: Float, x: ClosedRange<Float>,
                       colour: String, pigments: [Float]? = nil, into events: inout [ScriptEvent]) -> Double {
        var time = start
        for row in 0..<rows {
            let y = top + step * Float(row)
            let left = SIMD2(x.lowerBound, y), right = SIMD2(x.upperBound, y)
            let (from, to) = row.isMultiple(of: 2) ? (left, right) : (right, left)
            time = p1Stroke(id: firstID + UInt64(row), from: time, from, to, colour: colour, pigment: pigments?[row], into: &events) + 0.15
        }
        return time
    }

    static func p1Scene(_ name: String, _ events: [ScriptEvent], drying: [(time: Double, box: SIMD4<Float>)] = []) -> Scene {
        let last = events.map(\.time).max() ?? 0
        var scene = Scene(name: name, frameTimes: [last + 2], events: events)
        scene.canvas = GridSize(width: 2560, height: 1440)
        scene.paperDrying = drying
        scene.brushSize = p1Size
        return scene
    }

    /// Step P1: one #3050AA wash of eight overlapping horizontal strokes, top to bottom, each from
    /// where the last ended, wet into wet (round 200 px, 600 px/s). Graded: each stroke has less
    /// pigment, from the default Pigment (0.6, 100%) down to 20% of it, as a graded sky.
    static func p1Wash(name: String, graded: Bool) -> Scene {
        var events: [ScriptEvent] = []
        let pigments = graded ? (0..<8).map { 0.6 * (1 - 0.8 * Float($0) / 7) } : nil
        _ = p1Rows(firstID: 1, from: 0, rows: 8, top: 260, step: 130, x: 320...2240, colour: "#3050AA", pigments: pigments,
                   into: &events)
        return p1Scene(name, events)
    }

    /// Step P1: a wet #8FC1B5 wash over the top half (four strokes), then #B8263A and #E8B62A
    /// dropped into it while it is wet: soft blooms.
    static var p1WetInWet: Scene {
        var events: [ScriptEvent] = []
        var time = p1Rows(firstID: 1, from: 0, rows: 4, top: 150, step: 140, x: 240...2320, colour: "#8FC1B5", into: &events)
        let drops: [(SIMD2<Float>, String)] = [(SIMD2(640, 300), "#B8263A"), (SIMD2(1120, 460), "#E8B62A"),
                                               (SIMD2(1560, 280), "#B8263A"), (SIMD2(2000, 480), "#E8B62A")]
        for (index, (point, colour)) in drops.enumerated() {
            events += coloured(stroke(id: UInt64(20 + index), from: time, duration: 0.4, tool: "dropper", ink: 1) { _ in point }, colour)
            time += 0.55
        }
        return p1Scene("p1-wet-in-wet", events)
    }

    /// Step P1: three glazes of #E8B62A, #B8263A and #3050AA as overlapping rectangles (four
    /// strokes each), each painted once the last is dry: transparent layering.
    static var p1Glaze: Scene {
        var events: [ScriptEvent] = []
        var drying: [(time: Double, box: SIMD4<Float>)] = []
        var time = 0.0
        let glazes: [(String, SIMD2<Float>)] = [("#E8B62A", SIMD2(320, 220)), ("#B8263A", SIMD2(820, 480)), ("#3050AA", SIMD2(1320, 740))]
        for (index, (colour, corner)) in glazes.enumerated() {
            let end = p1Rows(firstID: UInt64(10 * index + 1), from: time, rows: 4, top: corner.y + 100, step: 130,
                             x: corner.x...(corner.x + 920), colour: colour, into: &events)
            drying.append((end + 1.0, SIMD4(0, 0, 2560, 1440)))
            time = end + 1.3
        }
        return p1Scene("p1-glaze", events, drying: drying)
    }

    /// Step P1: deliberate dry brush: a nearly empty round (the panel's Dry), a fast full round
    /// (3000 px/s), and a flat (120 px) moved along its thin edge.
    static var p1DryBrush: Scene {
        var events: [ScriptEvent] = []
        var time = p1Stroke(id: 1, from: 0, dry: true, SIMD2(300, 300), SIMD2(2260, 300), colour: "#3050AA", into: &events) + 0.3
        time = p1Stroke(id: 2, from: time, SIMD2(300, 720), SIMD2(2260, 720), speed: 3000, colour: "#3050AA", into: &events) + 0.3
        _ = p1Stroke(id: 3, from: time, tool: .flat, edge: true, SIMD2(300, 1140), SIMD2(2260, 1140), colour: "#3050AA", size: 120,
                     into: &events)
        return p1Scene("p1-drybrush", events)
    }

    /// Step P1: three flat strokes (160 px), horizontal, vertical and diagonal: each a full-width band.
    static var p1FlatBrush: Scene {
        var events: [ScriptEvent] = []
        var time = p1Stroke(id: 1, from: 0, tool: .flat, SIMD2(300, 260), SIMD2(1500, 260), colour: "#3050AA", size: 160,
                            into: &events) + 0.3
        time = p1Stroke(id: 2, from: time, tool: .flat, SIMD2(2000, 200), SIMD2(2000, 1240), colour: "#3050AA", size: 160,
                        into: &events) + 0.3
        _ = p1Stroke(id: 3, from: time, tool: .flat, SIMD2(300, 560), SIMD2(1100, 1260), colour: "#3050AA", size: 160, into: &events)
        return p1Scene("p1-flat-brush", events)
    }

    /// Step P2: a graded sky over the top 60%, six overlapping wet strokes from #8FC1B5 down to
    /// #3050AA; while wet, three clouds lifted (step P3: with a thirsty round, Water 0.2 and no
    /// pigment, scrubbed in a small loop); once dry, a #6B4B3A hill band across the bottom. Frame
    /// 2 s after the last event.
    static var p2Sky: Scene {
        var events: [ScriptEvent] = []
        let top = SIMD3<Float>(0x8F, 0xC1, 0xB5), bottom = SIMD3<Float>(0x30, 0x50, 0xAA)
        var time = 0.0
        for row in 0..<6 {
            let mixed = top + (bottom - top) * Float(row) / 5
            let colour = "#" + [mixed.x, mixed.y, mixed.z].map { String(format: "%02X", Int($0.rounded())) }.joined()
            let y: Float = 120 + 130 * Float(row)
            let left = SIMD2<Float>(80, y), right = SIMD2<Float>(2480, y)
            let (from, to) = row.isMultiple(of: 2) ? (left, right) : (right, left)
            time = p1Stroke(id: UInt64(row + 1), from: time, from, to, colour: colour, into: &events) + 0.15
        }
        for (index, point) in [SIMD2<Float>(620, 330), SIMD2<Float>(1380, 230), SIMD2<Float>(2040, 420)].enumerated() {
            // Two turns of a 70 × 40 px loop, 1000 px of travel at 600 px/s.
            let loop = brushStroke(id: UInt64(20 + index), from: time, type: .round, ink: 1, length: 1000, speed: p1Speed) { s in
                let angle = Float(s) * 4 * .pi
                return point + SIMD2(70 * cos(angle), 40 * sin(angle))
            }
            events += p1Brush(loop.map { var e = $0; e.tool += ":thirsty"; return e }, colour: "#F1EEE6", size: 160)
            time += Double(1000 / p1Speed) + 0.15
        }
        let dry = time + 1.0
        time = dry + 0.3
        time = p1Stroke(id: 30, from: time, SIMD2(80, 1190), SIMD2(2480, 1140), colour: "#6B4B3A", pigment: 0.6, into: &events) + 0.15
        _ = p1Stroke(id: 31, from: time, SIMD2(2480, 1300), SIMD2(80, 1320), colour: "#6B4B3A", pigment: 0.6, into: &events)
        return p1Scene("p2-sky", events, drying: [(dry, SIMD4(0, 0, 2560, 1440))])
    }

    /// Step P3: `p1-wet-in-wet` captured once it has dried (30 s after its last drop), its blooms'
    /// soft cauliflower edges.
    static var p3BloomDry: Scene {
        var scene = p1WetInWet
        scene.name = "p3-bloom-dry"
        let last = scene.events.map(\.time).max() ?? 0
        scene.frameTimes = [last + 30]
        return scene
    }

    /// Step C5b, water on a 2560 × 1440 canvas: six dropper drops in a row across the middle, each
    /// colour picked just before its drop; then one slow stir through all of them. The app's Water
    /// never fades its ink (inkFade 0), so no rest frees a slot: drops 5 and 6, with four colours
    /// live, lay the nearest live colour (the fallback). Frame 2 s after the stir.
    static var waterColours: Scene {
        var events: [ScriptEvent] = []
        var start = 0.0
        for (index, colour) in ["#3050AA", "#B8263A", "#E8B62A", "#2E9E5B", "#5B2A86", "#D98A2B"].enumerated() {
            let point = SIMD2<Float>(2560 * Float(index + 1) / 7, 560)
            events += coloured(press(id: UInt64(index + 1), ink: 1, at: point, from: start, hold: 0.45), colour)
            start += 0.8
        }
        start += 1
        events += stroke(id: 40, from: start, duration: 6, tool: "finger") { s in
            SIMD2(Float(200 + 2160 * s), Float(700 + 140 * sin(3 * .pi * s)))
        }
        let last = events.map(\.time).max() ?? 0
        var scene = Scene(name: "c5-water-colours", frameTimes: [last + 2], events: events)
        scene.canvas = GridSize(width: 2560, height: 1440)
        return scene
    }

    /// Step C5b, honey on a 2560 × 1440 canvas: four drops in a row across the middle, the centre
    /// left free; then a fifth colour picked with all four slots live (the fallback: it lays the
    /// nearest live colour) and dropped at the centre; then one slow drag through the row. Frame
    /// 2 s after the drag.
    /// Step D1's twelve colours.
    static let carriedColours = ["#3050AA", "#B8263A", "#E8B62A", "#2E9E5B", "#5B2A86", "#D98A2B",
                                 "#14325E", "#8FC1B5", "#C0315E", "#6B4B3A", "#00A3A3", "#F2C46B"]

    /// Step D1, water on a 2560 × 1440 canvas: twelve dropper drops in twelve colours, two rows of
    /// six, then one slow S-shaped stir through both rows. Water carries colour from the first
    /// free colour, so every drop keeps its own.
    static var carriedWaterColours: Scene {
        var events: [ScriptEvent] = []
        var start = 0.0
        for (index, colour) in carriedColours.enumerated() {
            let point = SIMD2<Float>(2560 * Float(index % 6 + 1) / 7, index < 6 ? 380 : 760)
            events += coloured(press(id: UInt64(index + 1), ink: 1, at: point, from: start, hold: 0.45), colour)
            start += 0.7
        }
        start += 1
        // An S through both rows: across at the first row's height, back down through the second.
        events += stroke(id: 40, from: start, duration: 8, tool: "finger") { s in
            let x = Float(220 + 2120 * s)
            return SIMD2(x, Float(570 - 260 * sin(2 * .pi * s)))
        }
        let last = events.map(\.time).max() ?? 0
        var scene = Scene(name: "d1-water-colours", frameTimes: [last + 2], events: events)
        scene.canvas = GridSize(width: 2560, height: 1440)
        return scene
    }

    /// Step C5d's sixteen colours, as OilColourTests picks them: around the hue circle at OKLCH
    /// lightness 0.68 and chroma 0.13, from 10°.
    public static var oilColours: [String] {
        (0..<16).map { String(format: "#%06X", OKLab.hex(fromOKLCH: 0.68, c: 0.13, h: 360 * Float($0) / 16 + 10)) }
    }

    /// Step C5d, oil on water on a 2560 × 1440 canvas: sixteen dropper drops of oil in the sixteen
    /// colours in a 4 × 4 grid, then one slow S-shaped drag through the middle two rows. Oil carries
    /// colour from the first, so every drop keeps its own. Frame 2.5 s after the drag.
    static var carriedOilColours: Scene {
        var events: [ScriptEvent] = []
        var start = 0.0
        for (index, colour) in oilColours.enumerated() {
            let point = SIMD2<Float>(2560 * (Float(index % 4) + 0.5) / 4, 1440 * (Float(index / 4) + 0.5) / 4)
            events += coloured(press(id: UInt64(index + 1), ink: 1, at: point, from: start, hold: 0.45), colour)
            start += 0.6
        }
        start += 1
        // An S through the middle rows (540 and 900 px): across the canvas, up through one, down
        // through the other.
        events += stroke(id: 40, from: start, duration: 8, tool: "finger") { s in
            SIMD2(Float(220 + 2120 * s), Float(720 - 180 * sin(2 * .pi * s)))
        }
        let last = events.map(\.time).max() ?? 0
        var scene = Scene(name: "c5d-oil-colours", frameTimes: [last + 2.5], events: events)
        scene.canvas = GridSize(width: 2560, height: 1440)
        return scene
    }

    /// Step D2's light colours after milk: cream, and two free light colours.
    public static let lightColours = ["#FDF5E9", "#F4E3C1", "#E8F0F7"]

    /// Step D2, milk in tea on a 2560 × 1440 canvas: three drops of milk across the middle, then six
    /// drops spaced in a ring, cream, #F4E3C1 and #E8F0F7 (with milk, four light colours) then
    /// #3050AA, #B8263A and #E8B62A; then one slow stir round the ring. Frame 2.5 s after the stir.
    static var milkColours: Scene {
        var events: [ScriptEvent] = []
        var start = 0.0
        let centre = SIMD2<Float>(1280, 720)
        for (index, x) in [Float(980), 1280, 1580].enumerated() {
            events += press(id: UInt64(index + 1), ink: 4, at: SIMD2(x, 700), from: start, hold: milkHold)
            start += 0.4
        }
        start += 0.6
        for (index, colour) in (lightColours + ["#3050AA", "#B8263A", "#E8B62A"]).enumerated() {
            let angle = Float(index) / 6 * 2 * .pi - .pi / 2
            let point = centre + SIMD2(cos(angle), sin(angle)) * SIMD2(560, 400)
            events += coloured(press(id: UInt64(index + 10), ink: 1, at: point, from: start, hold: 0.45), colour)
            start += 0.7
        }
        start += 1
        // One slow loop round the ring, a little inside it.
        events += stroke(id: 40, from: start, duration: 9, tool: "finger") { s in
            let angle = Float(s) * 2 * .pi - .pi / 2
            return centre + SIMD2(cos(angle), sin(angle)) * SIMD2(470, 330)
        }
        let last = events.map(\.time).max() ?? 0
        var scene = Scene(name: "d2-milk-colours", frameTimes: [last + 2.5], events: events)
        scene.canvas = GridSize(width: 2560, height: 1440)
        return scene
    }

    /// Step D1, honey on a 2560 × 1440 canvas: eight drops in the first eight colours in a ring,
    /// then one slow spiral drag out from the centre.
    static var carriedHoneyColours: Scene {
        var events: [ScriptEvent] = []
        var start = 0.0
        let centre = SIMD2<Float>(1280, 640)
        for (index, colour) in carriedColours.prefix(8).enumerated() {
            let angle = Float(index) / 8 * 2 * .pi
            let point = centre + SIMD2(cos(angle), sin(angle)) * SIMD2(420, 330)
            events += coloured(press(id: UInt64(index + 1), ink: 1, at: point, from: start, hold: 0.6), colour)
            start += 0.9
        }
        start += 0.5
        events += stroke(id: 40, from: start, duration: 8, tool: "finger") { s in
            let angle = Float(s) * 4 * .pi
            let radius = Float(20 + 480 * s)
            return centre + SIMD2(cos(angle), sin(angle)) * SIMD2(radius, radius * 0.78)
        }
        let last = events.map(\.time).max() ?? 0
        var scene = Scene(name: "d1-honey-colours", frameTimes: [last + 2], events: events)
        scene.canvas = GridSize(width: 2560, height: 1440)
        return scene
    }

    static var honeyColours: Scene {
        var events: [ScriptEvent] = []
        var start = 0.0
        let points: [SIMD2<Float>] = [SIMD2(420, 640), SIMD2(860, 640), SIMD2(1700, 640), SIMD2(2140, 640), SIMD2(1280, 640)]
        for (index, colour) in ["#3050AA", "#B8263A", "#E8B62A", "#F1EEE6", "#2E9E5B"].enumerated() {
            events += coloured(press(id: UInt64(index + 1), ink: 1, at: points[index], from: start, hold: 0.6), colour)
            start += 1
        }
        start += 0.5
        events += stroke(id: 40, from: start, duration: 6, tool: "finger") { s in
            SIMD2(Float(240 + 2080 * s), Float(700 + 60 * sin(2 * .pi * s)))
        }
        let last = events.map(\.time).max() ?? 0
        var scene = Scene(name: "c5-honey-colours", frameTimes: [last + 2], events: events)
        scene.canvas = GridSize(width: 2560, height: 1440)
        return scene
    }

    /// The twelve colours of step C3's review.
    public static let colourTwelve = colourEight + ["#8FC1B5", "#C0315E", "#6B4B3A", "#00A3A3"]

    /// `events` with every event carrying the free colour `colour` (a press picks it).
    static func coloured(_ events: [ScriptEvent], _ colour: String) -> [ScriptEvent] {
        events.map { event in
            var event = event
            event.colour = colour
            return event
        }
    }

    /// Step C3, marbling on a 2560 × 1440 canvas: twelve drops in the twelve colours in a loose
    /// 4 × 3 grid, then a gentle S-shaped stylus path through the middle, then one comb pass left to
    /// right. Frame 2 s after the last event.
    static var marblingColours: Scene {
        var events: [ScriptEvent] = []
        var start = 0.0
        let nudges: [SIMD2<Float>] = [SIMD2(30, -20), SIMD2(-25, 35), SIMD2(10, 15), SIMD2(-35, -10)]
        for (index, colour) in colourTwelve.enumerated() {
            let point = SIMD2<Float>(430 + Float(index % 4) * 570, 330 + Float(index / 4) * 390) + nudges[index % 4]
            events += coloured(press(id: UInt64(index + 1), ink: 1, at: point, from: start, hold: 0.45), colour)
            start += 0.55
        }
        start += 0.8
        events += stroke(id: 40, from: start, duration: 2.4, tool: "finger") { s in
            SIMD2(Float(160 + 2240 * s), Float(720 + 220 * sin(2 * .pi * s)))
        }
        start += 2.4 + 0.6
        events += stroke(id: 41, from: start, duration: 2.4, tool: "comb") { s in
            SIMD2(Float(80 + 2400 * s), 720)
        }
        let last = (events.map(\.time).max() ?? 0)
        var scene = Scene(name: "c3-marbling-colours", frameTimes: [last + 2], events: events)
        scene.canvas = GridSize(width: 2560, height: 1440)
        return scene
    }

    /// Step C3, suminagashi on a 2560 × 1440 canvas: six drops at the centre, one inside the last,
    /// alternating dark and white rings; then one slow S-shaped stylus path. Frame 2 s after the
    /// last event.
    static var sumiColours: Scene {
        var events: [ScriptEvent] = []
        var start = 0.0
        let centre = SIMD2<Float>(1280, 720)
        for (index, colour) in ["#14325E", "#F1EEE6", "#5B2A86", "#F1EEE6", "#B8263A", "#F1EEE6"].enumerated() {
            events += coloured(press(id: UInt64(index + 1), ink: 1, at: centre, from: start, hold: 0.7), colour)
            start += 1.1
        }
        start += 0.8
        events += stroke(id: 40, from: start, duration: 5, tool: "finger") { s in
            SIMD2(Float(500 + 1560 * s), Float(720 + 260 * sin(2 * .pi * s)))
        }
        let last = (events.map(\.time).max() ?? 0)
        var scene = Scene(name: "c3-sumi-colours", frameTimes: [last + 2], events: events)
        scene.canvas = GridSize(width: 2560, height: 1440)
        return scene
    }

    /// The eight colours of step C2's review, top to bottom.
    public static let colourEight = ["#3050AA", "#B8263A", "#E8B62A", "#2E9E5B", "#5B2A86", "#D98A2B", "#14325E", "#F1EEE6"]

    /// Step C2, on a 2560 × 1440 canvas: eight broad horizontal flat strokes in the eight colours,
    /// then two diagonal strokes across all of them while wet, in #F1EEE6 and #14325E. Frame at 7 s.
    static func colourStrokes(name: String) -> Scene {
        var events: [ScriptEvent] = []
        func painted(_ stroke: [ScriptEvent], _ colour: String) -> [ScriptEvent] {
            stroke.map { event in
                var event = event
                event.colour = colour
                return event
            }
        }
        var start = 0.0
        for (index, colour) in colourEight.enumerated() {
            let y = Float(230 + index * 140)
            let from = SIMD2<Float>(300, y), to = SIMD2<Float>(2260, y)
            events += painted(brushStroke(id: UInt64(index + 1), from: start, type: .flat, ink: 1, length: distance(from, to),
                                          speed: 3000) { s in from + (to - from) * Float(s) }, colour)
            start += 0.75
        }
        for (index, (colour, from, to)) in [("#F1EEE6", SIMD2<Float>(500, 120), SIMD2<Float>(1500, 1320)),
                                            ("#14325E", SIMD2<Float>(1100, 120), SIMD2<Float>(2100, 1320))].enumerated() {
            events += painted(brushStroke(id: UInt64(20 + index), from: start, type: .round, ink: 1, length: distance(from, to),
                                          speed: 1500) { s in from + (to - from) * Float(s) }, colour)
            start += 1
        }
        var scene = Scene(name: name, frameTimes: [7], events: events)
        scene.canvas = GridSize(width: 2560, height: 1440)
        return scene
    }

    /// The material each scene is played on (step 3.56): its own declaration, so a preview or a
    /// measure never falls back to another material by accident.
    public static func materialID(ofScene name: String) -> String? {
        switch name {
        case _ where Self.names.contains(name): "water"
        case "dab", "stroke1", "pen", "pencil", "blot", "deep-wash", "c4-paper-colours": "watercolour-paper"
        case _ where paperNames.contains(name) || brushNames.contains(name) || p1Names.contains(name)
            || p2Names.contains(name) || p3Names.contains(name): "watercolour-paper"
        case "pen-rice", "pencil-rice", "deep-wash-rice": "rice-paper"
        case _ where riceNames.contains(name): "rice-paper"
        case _ where silkNames.contains(name) || s0Names.contains(name), "c4-silk-colours": "silk"
        case "m0-sumi": "suminagashi"
        case _ where m0Names.contains(name) || mk1Names.contains(name) || mk2Names.contains(name): "marbling"
        case _ where oilNames.contains(name): "oil-on-water"
        case _ where marblingNames.contains(name), "c3-marbling-colours": "marbling"
        case _ where canvasNames.contains(name), "c2-canvas-colours": "canvas"
        case "linen", "linen-drybrush", "c2-linen-colours": "linen"
        case "milk-in-tea": "milk-in-tea"
        case "suminagashi", "c3-sumi-colours": "suminagashi"
        case "c5-water-colours": "water"
        case "c5-honey-colours": "honey"
        case "d1-water-colours": "water"
        case "d1-honey-colours": "honey"
        case "c5d-oil-colours", "bc1-oil-dark", "bc2-oil-night", "bc2-oil-cream", "ol1-oil-night", "ol1-oil-cream",
             "ol1-lone", "ol1-oil-night-2x", "ol2-small": "oil-on-water"
        case "bc1-water-dark", "bc2-water-night": "water"
        case "bc1-paper-cream": "watercolour-paper"
        case "d2-milk-colours": "milk-in-tea"
        default: nil
        }
    }

    public static func scene(named name: String) -> Scene? {
        guard var scene = declaredScene(named: name), let material = materialID(ofScene: name) else { return nil }
        scene.materialID = material
        return scene
    }

    private static func declaredScene(named name: String) -> Scene? {
        switch name {
        case "drops", "light": drops
        case "stir": stir
        case "sink": sink
        case "drift": drift
        case "droplanding": droplanding
        case "ripples": ripples
        case "fold": fold
        case "wash": wash
        case "wetonwet": wetonwet
        case "strokes": strokes
        case "dab": dab
        case "stroke1": stroke1
        case "glaze": glaze
        case "bc1-oil-dark": bc1OilDark
        case "bc1-water-dark": bc1WaterDark
        case "bc1-paper-cream": bc1PaperCream
        case "bc2-oil-night": bc2Oil(name: "bc2-oil-night", base: bc1Night)
        case "bc2-oil-cream": bc2Oil(name: "bc2-oil-cream", base: bc1Cream)
        case "bc2-water-night": bc2WaterNight
        case "ol1-oil-night": bc2Oil(name: "ol1-oil-night", base: bc1Night, iceInside: true)
        case "ol1-oil-cream": bc2Oil(name: "ol1-oil-cream", base: bc1Cream, iceInside: true)
        case "ol1-lone": ol1LoneScene
        case "ol2-small": ol2SmallScene
        case "ol1-oil-night-2x": bc2Oil(name: "ol1-oil-night-2x", base: bc1Night, iceInside: true).scaled(by: 2)
        case "granulation": granulation
        case "backrun": backrun
        case "backrun-control": backrunControl
        case "brushtypes": brushtypes
        case "load": load
        case "flatangle": flatangle
        case "pressure": pressure
        case "wetblend": wetblend
        case "drybrush": drybrush
        case "sketch": sketch
        case "rice-dab": riceDab
        case "rice-strokes": riceStrokes
        case "enso": enso
        case "halo": halo
        case "canvas-strokes": canvasStrokes
        case "canvas-drybrush": canvasDrybrush
        case "canvas-impasto": canvasImpasto
        case "canvas-body": canvasBody
        case "canvas-wetblend": canvasWetblend
        case "canvas-knife": canvasKnife
        case "silk": silk
        case "silk-red": silkRed(ink: 1)
        case "oil": oil
        case "marbling": marbling
        case "pen": pen(rice: false)
        case "pen-rice": pen(rice: true)
        case "pencil": pencil(rice: false)
        case "pencil-rice": pencil(rice: true)
        case "blot": blot
        case "deep-wash": deepWash(rice: false)
        case "deep-wash-rice": deepWash(rice: true)
        case "linen": linenBody
        case "c2-canvas-colours", "c2-linen-colours": colourStrokes(name: name)
        case "c3-marbling-colours": marblingColours
        case "c4-paper-colours": paperColours(name: name, silk: false)
        case "p1-flat-wash": p1Wash(name: name, graded: false)
        case "p1-graded-wash": p1Wash(name: name, graded: true)
        case "p1-wet-in-wet": p1WetInWet
        case "p1-glaze": p1Glaze
        case "p1-drybrush": p1DryBrush
        case "p1-flat-brush": p1FlatBrush
        case "p2-sky": p2Sky
        case "p3-bloom-dry": p3BloomDry
        case "s0-resist-flowers": s0ResistFlowers(name: name, after: 2)
        case "s0-wet-blend": s0WetBlend
        case "s0-salt-like": s0SaltLike
        case "s0-lines": s0Lines
        case "s0-dry": s0ResistFlowers(name: name, after: 60)
        case _ where m0Names.contains(name) || mk1Names.contains(name) || mk2Names.contains(name): m0Scene(named: name)
        case "c4-silk-colours": paperColours(name: name, silk: true)
        case "c3-sumi-colours": sumiColours
        case "c5-water-colours": waterColours
        case "c5-honey-colours": honeyColours
        case "d1-water-colours": carriedWaterColours
        case "d1-honey-colours": carriedHoneyColours
        case "c5d-oil-colours": carriedOilColours
        case "d2-milk-colours": milkColours
        case "linen-drybrush": linenDrybrush
        case "milk-in-tea": milkInTea
        case "suminagashi": suminagashi
        default: nil
        }
    }

    /// Step BC2: a stir, the Finger along `points` (canvas px) at `speed` canvas px per second,
    /// straight between the points.
    public static func stir(id: UInt64, from start: Double, through points: [SIMD2<Float>], speed: Float) -> [ScriptEvent] {
        precondition(points.count >= 2 && speed > 0, "A stir needs two points and a speed")
        let lengths = zip(points, points.dropFirst()).map { simd_distance($0, $1) }
        let total = lengths.reduce(0, +)
        return stroke(id: id, from: start, duration: Double(total / speed)) { s in
            var along = Float(s) * total
            for (index, length) in lengths.enumerated() {
                if along <= length || index == lengths.count - 1 {
                    return points[index] + (points[index + 1] - points[index]) * min(along / max(length, 1e-6), 1)
                }
                along -= length
            }
            return points[points.count - 1]
        }
    }

    /// A dropper held still at one point for `hold` seconds, then lifted.
    public static func press(id: UInt64, ink: Int, at point: SIMD2<Float>, from start: Double, hold: Double) -> [ScriptEvent] {
        func event(_ time: Double, _ kind: ScriptEvent.Kind) -> ScriptEvent {
            ScriptEvent(time: time, kind: kind, id: id, tool: "dropper", ink: ink, x: point.x, y: point.y,
                        velocityX: 0, velocityY: 0)
        }
        return [event(start, .press), event(start + hold, .release), event(start + hold + 0.05, .end)]
    }

    /// A stroke following `path` (canvas pixels for 0...1 of the stroke's time): the finger, or the
    /// dropper with ink `ink` (1-based; 0 is clear water on a surface).
    public static func stroke(id: UInt64, from start: Double, duration: Double, tool: String = "finger", ink: Int = 1,
                              path: (Double) -> SIMD2<Float>) -> [ScriptEvent] {
        let samples = max(Int((duration * sampleRate).rounded()), 1)
        var events: [ScriptEvent] = []
        for index in 0...samples {
            let s = Double(index) / Double(samples)
            let point = path(s)
            // Velocity from the path, in canvas pixels per second.
            let h = 1e-3
            let ahead = path(min(s + h, 1)), behind = path(max(s - h, 0))
            let velocity = (ahead - behind) / Float((min(s + h, 1) - max(s - h, 0)) * duration)
            events.append(ScriptEvent(time: start + s * duration, kind: index == 0 ? .press : .move, id: id,
                                      tool: tool, ink: ink, x: point.x, y: point.y,
                                      velocityX: velocity.x, velocityY: velocity.y))
        }
        var last = events[events.count - 1]
        last.time += 1 / sampleRate
        last.kind = .release
        last.velocityX = 0
        last.velocityY = 0
        events.append(last)
        last.time += 0.05
        last.kind = .end
        events.append(last)
        return events
    }

    /// One drop of ink 1 at the centre held 0.2 s, then at 2 s a slow finger stroke across the left
    /// third, 400 px at 400 px/s.
    public static var ripples: Scene {
        let centre = SIMD2(canvasWidth / 2, canvasHeight / 2)
        let left = SIMD2(canvasWidth / 6 - 200, canvasHeight / 2)
        let events = press(id: 1, ink: 1, at: centre, from: 0, hold: 0.2)
            + stroke(id: 2, from: 2, duration: 1) { s in left + SIMD2(400 * Float(s), 0) }
        return Scene(name: "ripples", frameTimes: [0.3, 0.5, 0.8, 1.2, 2.5, 3.0, 4.0, 6.0], events: events,
                     heightFrames: [0.5, 3.0])
    }

    /// When the `droplanding` drop is released.
    public static let droplandingRelease = 0.3

    /// One drop of ink 1 at the centre, held 0.3 s: how a drop lands.
    public static var droplanding: Scene {
        let centre = SIMD2(canvasWidth / 2, canvasHeight / 2)
        return Scene(name: "droplanding", frameTimes: [0.05, 0.15, 0.3, 0.6, 1.0, 2.0],
                     events: press(id: 1, ink: 1, at: centre, from: 0, hold: droplandingRelease))
    }

    /// 6 dropper presses across the canvas, 1 s apart, inks 1, 2, 3, 1, 2, 3, each held 0.4 s.
    public static var drops: Scene {
        let points: [SIMD2<Float>] = [
            SIMD2(0.25, 0.35), SIMD2(0.50, 0.35), SIMD2(0.75, 0.35),
            SIMD2(0.25, 0.65), SIMD2(0.50, 0.65), SIMD2(0.75, 0.65),
        ].map { $0 * SIMD2(canvasWidth, canvasHeight) }
        let events = points.enumerated().flatMap { index, point in
            press(id: UInt64(index + 1), ink: index % 3 + 1, at: point, from: Double(index), hold: 0.4)
        }
        return Scene(name: "drops", frameTimes: [1.5, 6, 15], events: events)
    }

    /// 3 drops at the centre, then a slow S-curve stroke across the middle at 2 s (1.5 s, about
    /// 600 px/s), then a fast flick at 5 s (0.25 s).
    public static var stir: Scene {
        let centre = SIMD2(canvasWidth / 2, canvasHeight / 2)
        var events = (0..<3).flatMap { index in
            press(id: UInt64(index + 1), ink: index + 1, at: centre, from: Double(index) * 0.5, hold: 0.4)
        }
        events += stroke(id: 10, from: stirStart, duration: stirDuration, path: stirCurve)
        let flickStart = SIMD2<Float>(1500, 1350), flickEnd = SIMD2<Float>(2500, 850)
        events += stroke(id: 11, from: 5, duration: 0.25) { s in flickStart + (flickEnd - flickStart) * Float(s) }
        return Scene(name: "stir", frameTimes: [4, 7, 10], events: events)
    }

    /// The stir's S-curve: 900 canvas px long, from 2 s to 3.5 s.
    public static var stirCurve: (Double) -> SIMD2<Float> { sCurve(centre: SIMD2(canvasWidth / 2, canvasHeight / 2), length: 900, amplitude: 200) }
    public static let stirStart = 2.0
    public static let stirDuration = 1.5

    /// Fold drops sit this far apart along the middle row, in canvas px, so each pass crosses all three.
    public static let foldSpacing: Float = 250
    /// Fold passes run this far either side of the middle, in canvas px (2 s at 300 px/s is 600 px).
    public static let foldReach: Float = 300
    /// Each fold pass runs this much lower than the one before, canvas px: passes along one line
    /// only shear the ink sideways and partly undo each other; stepping folds fresh strips over it.
    public static let foldPassStep: Float = 60

    /// Three drops in a row across the middle (inks 1, 2, 3), then three slow finger passes back and
    /// forth through them at 300 px/s, each 2 s, with 0.5 s pauses, each foldPassStep lower.
    public static var fold: Scene {
        let centre = SIMD2(canvasWidth / 2, canvasHeight / 2)
        var events = (0..<3).flatMap { index in
            press(id: UInt64(index + 1), ink: index + 1, at: centre + SIMD2(Float(index - 1) * foldSpacing, 0),
                  from: Double(index) * 0.3, hold: 0.3)
        }
        for pass in 0..<3 {
            // Each pass runs a little lower than the last, so it folds a fresh strip over the previous one.
            let y = centre.y + Float(pass - 1) * foldPassStep
            let left = SIMD2(centre.x - foldReach, y), right = SIMD2(centre.x + foldReach, y)
            let from = pass % 2 == 0 ? left : right, to = pass % 2 == 0 ? right : left
            events += stroke(id: UInt64(10 + pass), from: 1.5 + Double(pass) * 2.5, duration: 2) { s in
                from + (to - from) * Float(s)
            }
        }
        return Scene(name: "fold", frameTimes: [1, 3, 5.5, 8, 10, 14], events: events)
    }

    // MARK: - Paper (step 3.15)

    /// The canvas centre.
    public static var centre: SIMD2<Float> { SIMD2(canvasWidth / 2, canvasHeight / 2) }
    /// How long the `wash` dab is held.
    public static let washHold = 1.0
    /// How long the `dab` scene's dab is held: the spread and drying calibration.
    public static let dabHold = 0.5
    /// The small dabs of ink in `wetonwet`: a tap of two steps (a radius of about 87 canvas px), so a
    /// bloom has room to spread to twice its dab's radius inside the clear wash (about 215 px), which
    /// a 0.1 s dab (104 px, step 3.15) cannot.
    public static let inkTap = 1.0 / 60

    /// One large wet dab of ink 1 held 1 s at the centre, then left to dry.
    /// Three washes side by side (step 3.22): ultramarine, alizarin and raw sienna, each a 0.8 s
    /// dab. Frame at 20 s.
    public static let granulationCentres: [SIMD2<Float>] = [0.25, 0.5, 0.75].map { SIMD2($0 * canvasWidth, 0.5 * canvasHeight) }
    public static var granulation: Scene {
        let events = granulationCentres.enumerated().flatMap { index, point in
            press(id: UInt64(index + 1), ink: index + 1, at: point, from: Double(index), hold: 0.8)
        }
        return Scene(name: "granulation", frameTimes: [20], events: events)
    }

    public static var wash: Scene {
        Scene(name: "wash", frameTimes: [0.5, 2, 5, 10, 15, 20],
              events: press(id: 1, ink: 1, at: centre, from: 0, hold: washHold), heightFrames: [2, 10])
    }

    /// One wet dab of ink 1 held 0.5 s at the centre: how far water spreads and how long it takes to dry.
    public static var dab: Scene {
        Scene(name: "dab", frameTimes: [0.5, 2, 6, 12], events: press(id: 1, ink: 1, at: centre, from: 0, hold: dabHold))
    }

    /// A large dab of clear water held 1 s; at 1.5 s a small dab of ink 2 inside it; at 2.5 s a small
    /// dab of ink 3 overlapping that one.
    /// A 1 s ultramarine wash; at `at` seconds a 0.3 s dab of clear water at its centre (step
    /// 3.23). At 14 s the wash is damp, past its shine (a backrun; step 3.24; at 6 s, as first planned, its
    /// water still stands 0.2 deep); at 1.5 s still wet (none). Frames 1 s before the dab, then 1,
    /// 4, 14 and 24 s after it.
    public static let backrunDab = 14.0, backrunControlDab = 1.5
    public static let backrunEnd = backrunDab + 24
    public static func backrun(at dab: Double, name: String, frames: [Double]) -> Scene {
        let events = press(id: 1, ink: 1, at: centre, from: 0, hold: 1) + press(id: 2, ink: 0, at: centre, from: dab, hold: 0.3)
        return Scene(name: name, frameTimes: frames, events: events)
    }
    public static var backrun: Scene {
        backrun(at: backrunDab, name: "backrun", frames: [-1, 1, 4, 14, 24].map { backrunDab + $0 })
    }
    public static var backrunControl: Scene { backrun(at: backrunControlDab, name: "backrun-control", frames: [backrunEnd]) }

    public static var wetonwet: Scene {
        let events = press(id: 1, ink: 0, at: centre, from: 0, hold: 1)
            + press(id: 2, ink: 2, at: centre + SIMD2(-50, 20), from: 1.5, hold: inkTap)
            + press(id: 3, ink: 3, at: centre + SIMD2(45, -15), from: 2.5, hold: inkTap)
        return Scene(name: "wetonwet", frameTimes: [2, 4, 8, 15, 25], events: events)
    }

    /// Length of each `strokes` stroke, canvas px, and its speed.
    public static let paperStrokeLength: Float = 1000
    public static let paperStrokeSpeed: Float = 400

    /// Three dragged wet strokes, inks 1, 2 and 3, crossing at the centre, one after another at 400 px/s.
    public static var strokes: Scene {
        let half = paperStrokeLength / 2
        let directions: [SIMD2<Float>] = [SIMD2(1, 0), SIMD2(0.6, 0.8), SIMD2(0.6, -0.8)]
        let duration = Double(paperStrokeLength / paperStrokeSpeed)
        var events: [ScriptEvent] = []
        for (index, direction) in directions.enumerated() {
            let from = centre - direction * half
            events += stroke(id: UInt64(index + 1), from: Double(index) * (duration + 0.2), duration: duration,
                             tool: "dropper", ink: index + 1) { s in from + direction * (paperStrokeLength * Float(s)) }
        }
        return Scene(name: "strokes", frameTimes: [2, 6, 12, 25], events: events)
    }

    /// The first stroke of `strokes` on its own (ink 1, left to right), for measuring a stroke's edge.
    public static var stroke1: Scene {
        var scene = strokes
        scene.name = "stroke1"
        scene.events = scene.events.filter { $0.id == 1 }
        scene.frameTimes = [20]
        return scene
    }

    // MARK: - Rice paper (step 3.25)

    /// How long the rice paper dab is held.
    public static let riceDabHold = 0.3

    /// A round brush held still at the centre for 0.3 s with ink 1 (sumi black).
    public static var riceDab: Scene {
        let events = stroke(id: 1, from: 0, duration: riceDabHold, tool: "brush:round", ink: 1) { _ in centre }
        return Scene(name: "dab", frameTimes: [0.3, 1, 3, 10], events: events)
    }

    /// A round brush stroke and a rigger stroke of sumi black, then a flat stroke of indigo, one
    /// above the other, each 1400 px at 1600 px/s.
    public static var riceStrokes: Scene {
        var events: [ScriptEvent] = []
        let length: Float = 1400, speed: Float = 1600
        let rows: [(BrushType, Int, Float)] = [(.round, 1, 700), (.rigger, 1, 1080), (.flat, 2, 1460)]
        for (index, row) in rows.enumerated() {
            let from = SIMD2(centre.x - length / 2, row.2)
            events += brushStroke(id: UInt64(index + 1), from: Double(index) * (Double(length / speed) + 0.1),
                                  type: row.0, ink: row.1, length: length, speed: speed) { s in
                from + SIMD2(length * Float(s), 0)
            }
        }
        return Scene(name: "strokes", frameTimes: [3, 15], events: events)
    }

    /// An ensō: one round brush stroke of sumi black around about 330° of a circle of radius 500 px,
    /// at 350 px/s.
    public static let ensoRadius: Float = 500
    public static var enso: Scene {
        let sweep = Float(330) / 180 * .pi, start = Float(0.6) * .pi
        let length = ensoRadius * sweep
        let events = brushStroke(id: 1, from: 0, type: .round, ink: 1, length: length, speed: 350) { s in
            let a = start + sweep * Float(s)
            return centre + ensoRadius * SIMD2(cos(a), -sin(a))
        }
        return Scene(name: "enso", frameTimes: [15], events: events)
    }

    /// Two round strokes of sumi (step 3.26), left to right, `haloLength` px long: at
    /// `haloSpeeds[0]` along `haloRows[0]`, then at `haloSpeeds[1]` along `haloRows[1]`.
    public static let haloLength: Float = 700
    public static let haloSpeeds: [Float] = [500, 250]
    public static let haloRows: [Float] = [760, 1400]
    public static var halo: Scene {
        var events: [ScriptEvent] = []
        var time = 0.0
        for (index, speed) in haloSpeeds.enumerated() {
            let from = SIMD2(centre.x - haloLength / 2, haloRows[index])
            events += brushStroke(id: UInt64(index + 1), from: time, type: .round, ink: 1, length: haloLength, speed: speed) { s in
                from + SIMD2(haloLength * Float(s), 0)
            }
            time += Double(haloLength / speed) + 0.2
        }
        return Scene(name: "halo", frameTimes: [15], events: events)
    }

    // MARK: - Silk (step 3.39)

    /// The silk scene's layout: a closed resist circle, an open wavy resist line, and where the three
    /// dye drops land (red just outside the circle, blue at its centre, yellow below the wavy line).
    public static let silkLayout = (circleCentre: SIMD2<Float>(1200, 1080), circleRadius: Float(160),
                                    red: SIMD2<Float>(1480, 1080), blue: SIMD2<Float>(1200, 1080),
                                    waveStart: SIMD2<Float>(2300, 900), waveLength: Float(1000), waveAmplitude: Float(40),
                                    yellow: SIMD2<Float>(2800, 1010))
    /// Resist lines are drawn in this long; the drops follow, each held `dabHold`, a little apart.
    public static let silkLineSeconds = 0.6
    public static let silkDropTimes = (red: 0.6, blue: 1.15, yellow: 1.7)

    /// Step 3.39: on silk, a closed resist circle (radius 160 px) and an open wavy resist line are
    /// drawn; then a red drop just outside the circle, a blue drop inside it and a yellow drop near
    /// the wavy line. Frames at 1, 4 and 12 s.
    public static var silk: Scene {
        let l = silkLayout
        var events = stroke(id: 1, from: 0, duration: silkLineSeconds, tool: "resist") { s in
            let angle = Float(s) * 2 * .pi * 1.02
            return l.circleCentre + l.circleRadius * SIMD2(cos(angle), sin(angle))
        }
        events += stroke(id: 2, from: 0, duration: silkLineSeconds, tool: "resist") { s in
            l.waveStart + SIMD2(l.waveLength * Float(s), l.waveAmplitude * sin(Float(s) * 4 * .pi))
        }
        events += press(id: 3, ink: 1, at: l.red, from: silkDropTimes.red, hold: dabHold)
        events += press(id: 4, ink: 2, at: l.blue, from: silkDropTimes.blue, hold: dabHold)
        events += press(id: 5, ink: 3, at: l.yellow, from: silkDropTimes.yellow, hold: dabHold)
        return Scene(name: "silk", frameTimes: [1, 4, 12], events: events)
    }

    /// The silk scene's red drop alone at the centre (ink `ink`: 1 on silk, 2, the red, on watercolour
    /// paper), the same dab on any surface, for comparing how far it spreads. Frame at 12 s.
    public static func silkRed(ink: Int) -> Scene {
        Scene(name: "silk-red", frameTimes: [12], events: press(id: 1, ink: ink, at: centre, from: silkDropTimes.red, hold: dabHold))
    }

    // MARK: - Oil on water (step 3.41)

    /// One oil drop of the oil scene: centre (canvas px), radius (canvas px) and oil (1 amber, 2 teal).
    public struct OilDrop: Sendable {
        public var centre: SIMD2<Float>
        public var radius: Float
        public var ink: Int
    }

    /// The oil scene's drops: two touching pairs on the left, away from the stir (amber 60 + amber
    /// 40, amber 25 + teal 50, each pair overlapping by 2 px so they touch), and two drops on the
    /// stir's path (teal 70 and amber 45).
    public static let oilDrops: [OilDrop] = [
        OilDrop(centre: SIMD2(700, 600), radius: 60, ink: 1),
        OilDrop(centre: SIMD2(798, 600), radius: 40, ink: 1),
        OilDrop(centre: SIMD2(700, 1500), radius: 25, ink: 1),
        OilDrop(centre: SIMD2(773, 1500), radius: 50, ink: 2),
        OilDrop(centre: SIMD2(1950, 1080), radius: 70, ink: 2),
        OilDrop(centre: SIMD2(2275, 1380), radius: 45, ink: 1),
    ]
    /// Which drops of `oilDrops` touch, in pairs.
    public static let oilPairs = [(0, 1), (2, 3)]
    /// The stir: the finger from 1.0 s to 2.0 s along an S through the middle, through both drops
    /// on its path.
    public static let oilStir = (start: 1.0, duration: 1.0)
    public static func oilStirPath(_ s: Double) -> SIMD2<Float> {
        SIMD2(1300 + 1300 * Float(s), 1080 - 300 * sin(2 * .pi * Float(s)))
    }

    /// Step 3.41: six oil drops in amber and teal (radii 25 to 70 px, two pairs touching), placed
    /// at t = 0, and a finger stir in an S through the middle from 1 to 2 s. Frames at 0.5, 1.5, 3
    /// and 6 s.
    public static var oil: Scene {
        let markers = oilDrops.map { drop in
            Marker(x: drop.centre.x, y: drop.centre.y, radius: drop.radius / canvasHeight, ink: drop.ink, density: 1)
        }
        let events = stroke(id: 1, from: oilStir.start, duration: oilStir.duration, path: oilStirPath)
        return Scene(name: "oil", frameTimes: [0.5, 1.5, 3, 6], events: events, markers: markers)
    }

    // MARK: - Marbling (step 3.43)

    /// A marbling drop: centre and radius (canvas px), palette colour (1-based), when it falls.
    public struct MarblingDrop {
        public var centre: SIMD2<Float>
        public var radius: Float
        public var ink: Int
        public var time: Double
    }

    /// Where the rings are dropped (the ring check, on an empty tray).
    public static let marblingRingCentre = SIMD2<Float>(1920, 1080)
    /// The rings' drops, in order (each pushes the earlier ones out into a ring): radii in px,
    /// alternating indigo and ochre.
    public static let marblingRingRadii: [Float] = [60, 50, 45, 40, 35, 30]
    public static let marblingRingInks = [1, 3, 1, 3, 1, 3]

    /// The stone base (step 3.44): 400 drops in 4 colours over the whole tray, from the middle out,
    /// in 10 bursts of 40 at once every 0.25 s from 0, so they press into each other. Drops never
    /// cover water, they push it (and every curve around them) out by their own area, so only water
    /// pushed off the tray leaves it: from the middle out, the tray's edge is mostly water while it
    /// is pushed out. Radii of 30 to 70 px (Σ π r² ≈ 3.3 Mpx², 40% of the tray) cannot cover it;
    /// 65 to 120 px (Σ π r² ≈ 11 Mpx², 1.3 trays) cover 96% and spill little past the tray. All have
    /// spread by 2.65 s.
    public static let marblingStoneRadii: ClosedRange<Float> = 65...120
    public static var marblingDrops: [MarblingDrop] {
        var drops: [MarblingDrop] = []
        var seed: UInt64 = 0x5EED_0E8B
        func random() -> Float {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(seed >> 40) / Float(1 << 24)
        }
        var stones: [(centre: SIMD2<Float>, radius: Float, ink: Int)] = []
        for _ in 0..<400 {
            let centre = SIMD2(3840 * random(), 2160 * random())
            let radius = marblingStoneRadii.lowerBound + (marblingStoneRadii.upperBound - marblingStoneRadii.lowerBound) * random()
            stones.append((centre, radius, Int(random() * 4) % 4 + 1))
        }
        // From the middle out (by distance in tray proportions), so the water goes out first.
        func order(_ p: SIMD2<Float>) -> Float {
            max(abs(p.x - 1920) / 1920, abs(p.y - 1080) / 1080)
        }
        stones.sort { order($0.centre) < order($1.centre) }
        for (index, stone) in stones.enumerated() {
            drops.append(MarblingDrop(centre: stone.centre, radius: stone.radius, ink: stone.ink, time: Double(index / 40) * 0.25))
        }
        return drops
    }

    /// Gel-git: the stylus back and forth along horizontal lines 60 px apart over the whole tray,
    /// 3.0 to 7.0 s, each line 0.095 s, wall to wall: each starts and ends 700 px past the canvas,
    /// outside the paint the tray keeps (a stroke's ends squeeze and stretch what lies there).
    public static let marblingGelGitRows: [Float] = (0..<42).map { -150 + 60 * Float($0) }
    public static let marblingGelGitTime = (start: 3.0, each: 4.0 / 42)

    /// One vertical rake pull down the whole tray along x = 1920, 8.0 to 11.5 s, wall to wall (from
    /// 1100 px above the canvas to 1100 px below it).
    public static let marblingRake = (start: 8.0, duration: 3.5, x: Float(1920), from: Float(-1100), to: Float(3260))

    /// The classic sequence: a stone base, gel-git, one rake pull (feathers). Frames at 3 s (the
    /// stones), 7 s (after the stylus) and 12 s (after the rake).
    public static var marbling: Scene { marbling(curvedRake: false) }

    /// The same sequence with the rake dragged along an S curve (700 px either side of x = 1920,
    /// one full wave down the tray), for the curved-drag checks of step 3.45.
    public static func marbling(curvedRake: Bool) -> Scene {
        let markers = marblingDrops.map { drop in
            Marker(x: drop.centre.x, y: drop.centre.y, radius: drop.radius / canvasHeight, ink: drop.ink, density: 1,
                   time: drop.time)
        }
        var events: [ScriptEvent] = []
        for (index, y) in marblingGelGitRows.enumerated() {
            let forward = index % 2 == 0
            events += stroke(id: UInt64(10 + index), from: marblingGelGitTime.start + Double(index) * marblingGelGitTime.each,
                             duration: marblingGelGitTime.each - 0.012) { s in
                SIMD2(forward ? -700 + 5240 * Float(s) : 4540 - 5240 * Float(s), y)
            }
        }
        let rake = marblingRake
        events += stroke(id: 100, from: rake.start, duration: rake.duration, tool: "comb") { s in
            SIMD2(rake.x + (curvedRake ? 700 * Float(sin(2 * Double.pi * s)) : 0), rake.from + (rake.to - rake.from) * Float(s))
        }
        return Scene(name: curvedRake ? "marbling-curved" : "marbling", frameTimes: [3, 7, 12], events: events, markers: markers)
    }

    // MARK: - Canvas (step 3.28)

    /// Canvas strokes go 1200 px at 800 px/s (1.5 s).
    public static let canvasLength: Float = 1200
    public static let canvasSpeed: Float = 800

    /// A canvas stroke of `type` in `ink` (1-based) down the canvas at `x`, centred, `shift` px
    /// further down. Downward, so the flat (its edge held horizontal) lays its full width.
    public static func canvasStroke(id: UInt64, from start: Double, type: BrushType, ink: Int, x: Float, dry: Bool = false,
                                    shift: Float = 0) -> [ScriptEvent] {
        let from = SIMD2(x, centre.y - canvasLength / 2 + shift)
        return brushStroke(id: id, from: start, type: type, ink: ink, dry: dry, length: canvasLength, speed: canvasSpeed) { s in
            from + SIMD2(0, canvasLength * Float(s))
        }
    }

    /// Flat titanium white down the left middle, round ultramarine down the right middle, and round
    /// cadmium red crossing both on a diagonal. Frame at 5 s.
    public static var canvasStrokes: Scene {
        var events = canvasStroke(id: 1, from: 0, type: .flat, ink: 1, x: 1600)
        events += canvasStroke(id: 2, from: 1.6, type: .round, ink: 2, x: 2240)
        let from = SIMD2<Float>(1300, 700), to = SIMD2<Float>(2540, 1460)
        events += brushStroke(id: 3, from: 3.2, type: .round, ink: 3, length: distance(from, to), speed: 1200) { s in
            from + (to - from) * Float(s)
        }
        return Scene(name: "strokes", frameTimes: [5], events: events)
    }

    /// Target A of step 3.29: a 1000 px round stroke of cadmium red across the middle, left to
    /// right at 800 px/s, default settings.
    public static let bodyLength: Float = 1000
    public static var canvasRed: Scene {
        let from = SIMD2(centre.x - bodyLength / 2, centre.y)
        return Scene(name: "red", frameTimes: [3],
                     events: brushStroke(id: 1, from: 0, type: .round, ink: 3, length: bodyLength, speed: canvasSpeed) { s in
                         from + SIMD2(bodyLength * Float(s), 0)
                     })
    }

    /// Step 3.35, wet blending on canvas: on the right a horizontal red stroke (round) is left to dry
    /// (aged 1000 s at once, its wetness to 0.016), then on the left another red stroke, and 0.5 s
    /// after it a vertical blue stroke (flat, fresh load) down across it while it is wet; then the
    /// same blue stroke down across the dried red one. Frame at the end.
    public static let wetBlend = (wetRedY: Float(700), dryRedY: Float(700), wetBlueX: Float(1000), dryBlueX: Float(2840),
                                  redLength: Float(900), blueStart: Float(-200), blueLength: Float(700))
    public static var canvasWetblend: Scene {
        let w = wetBlend
        let redSeconds = Double(w.redLength / canvasSpeed), blueSeconds = Double(w.blueLength / canvasSpeed)
        func red(_ id: UInt64, _ start: Double, centreX: Float, y: Float) -> [ScriptEvent] {
            let from = SIMD2(centreX - w.redLength / 2, y)
            return brushStroke(id: id, from: start, type: .round, ink: 3, length: w.redLength, speed: canvasSpeed) { s in
                from + SIMD2(w.redLength * Float(s), 0)
            }
        }
        func blue(_ id: UInt64, _ start: Double, x: Float, redY: Float) -> [ScriptEvent] {
            let from = SIMD2(x, redY + w.blueStart)
            return brushStroke(id: id, from: start, type: .flat, ink: 2, length: w.blueLength, speed: canvasSpeed) { s in
                from + SIMD2(0, w.blueLength * Float(s))
            }
        }
        let dryRedStart = 0.0, wetRedStart = redSeconds + 0.4
        let wetBlueStart = wetRedStart + redSeconds + 0.5, dryBlueStart = wetBlueStart + blueSeconds + 0.4
        var events = red(1, dryRedStart, centreX: w.dryBlueX, y: w.dryRedY)
        events += red(2, wetRedStart, centreX: w.wetBlueX, y: w.wetRedY)
        events += blue(3, wetBlueStart, x: w.wetBlueX, redY: w.wetRedY)
        events += blue(4, dryBlueStart, x: w.dryBlueX, redY: w.dryRedY)
        let end = ((dryBlueStart + blueSeconds + 0.5) * 10).rounded(.up) / 10
        var scene = Scene(name: "wetblend", frameTimes: [end], events: events)
        scene.paintAging = [(time: redSeconds + 0.2, seconds: 1000)]
        return scene
    }

    /// Step 3.37, the palette knife: a loaded knife stroke of yellow ochre (step 3.38; white hid it)
    /// across the upper left;
    /// a thick wet round stroke of ultramarine across the middle right and, 0.5 s after it, a clean
    /// knife down across it; a second such blue stroke lower down, aged dry (1000 s at once), and
    /// the same clean knife down across it. Frame at the end.
    public static let knife = (whiteY: Float(500), whiteStart: Float(700), whiteLength: Float(1200),
                               wetY: Float(1000), dryY: Float(1600), blueStart: Float(2000), blueLength: Float(1000),
                               knifeX: Float(2500), knifeReach: Float(220))
    public static let knifeTimes = (beforeWetKnife: 3.4, beforeDryKnife: 5.85)
    public static var canvasKnife: Scene {
        let k = knife
        let whiteSeconds = Double(k.whiteLength / canvasSpeed), blueSeconds = Double(k.blueLength / canvasSpeed)
        let knifeLength = 2 * k.knifeReach, knifeSeconds = Double(knifeLength / canvasSpeed)
        let white = SIMD2(k.whiteStart, k.whiteY)
        var events = brushStroke(id: 1, from: 0, type: .knife, ink: 4, length: k.whiteLength, speed: canvasSpeed) { s in
            white + SIMD2(k.whiteLength * Float(s), 0)
        }
        func blue(_ id: UInt64, _ start: Double, y: Float) -> [ScriptEvent] {
            let from = SIMD2(k.blueStart, y)
            return brushStroke(id: id, from: start, type: .round, ink: 2, length: k.blueLength, speed: canvasSpeed) { s in
                from + SIMD2(k.blueLength * Float(s), 0)
            }
        }
        func scrape(_ id: UInt64, _ start: Double, y: Float) -> [ScriptEvent] {
            let from = SIMD2(k.knifeX, y - k.knifeReach)
            return brushStroke(id: id, from: start, type: .knife, ink: 1, clean: true, length: knifeLength, speed: canvasSpeed) { s in
                from + SIMD2(0, knifeLength * Float(s))
            }
        }
        let wetBlueStart = whiteSeconds + 0.2, wetKnifeStart = wetBlueStart + blueSeconds + 0.5
        let dryBlueStart = wetKnifeStart + knifeSeconds + 0.2, aging = dryBlueStart + blueSeconds + 0.1
        let dryKnifeStart = aging + 0.4
        events += blue(2, wetBlueStart, y: k.wetY)
        events += scrape(3, wetKnifeStart, y: k.wetY)
        events += blue(4, dryBlueStart, y: k.dryY)
        events += scrape(5, dryKnifeStart, y: k.dryY)
        let end = ((dryKnifeStart + knifeSeconds + 0.5) * 10).rounded(.up) / 10
        var scene = Scene(name: "knife", frameTimes: [end], events: events)
        scene.paintAging = [(time: aging, seconds: 1000)]
        return scene
    }

    /// Target A of step 3.30: a 1000 px flat stroke of titanium white down the middle, 800 px/s.
    public static var canvasFlatRidges: Scene {
        let from = SIMD2(centre.x, centre.y - bodyLength / 2)
        return Scene(name: "ridges", frameTimes: [3],
                     events: brushStroke(id: 1, from: 0, type: .flat, ink: 1, length: bodyLength, speed: canvasSpeed) { s in
                         from + SIMD2(0, bodyLength * Float(s))
                     })
    }

    /// One long round stroke of cadmium red across the upper canvas (2400 px) and one flat stroke of
    /// yellow ochre down the lower right (1000 px). Frame at 5 s.
    public static var canvasBody: Scene {
        let from = SIMD2<Float>(720, 620)
        var events = brushStroke(id: 1, from: 0, type: .round, ink: 3, length: 2400, speed: 1000) { s in
            from + SIMD2(2400 * Float(s), 40 * sin(Float(s) * .pi))
        }
        let top = SIMD2<Float>(2600, 1000)
        events += brushStroke(id: 2, from: 2.6, type: .flat, ink: 4, length: 1000, speed: 800) { s in
            top + SIMD2(120 * Float(s), 1000 * Float(s))
        }
        return Scene(name: "body", frameTimes: [5], events: events)
    }

    /// A dry flat stroke (the panel's Water at Dry) of ultramarine down the middle. Frame at 5 s.
    public static var canvasDrybrush: Scene {
        Scene(name: "drybrush", frameTimes: [5], events: canvasStroke(id: 1, from: 0, type: .flat, ink: 2, x: centre.x, dry: true))
    }

    /// One flat stroke of titanium white down the middle at the default load (target A of step 3.28).
    public static var canvasWhite: Scene {
        Scene(name: "white", frameTimes: [3], events: canvasStroke(id: 1, from: 0, type: .flat, ink: 1, x: centre.x))
    }

    /// Three thick, overlapping flat strokes: titanium white, yellow ochre over it, cadmium red over
    /// both, each 30 px to the right and a little further down. Frame at 5 s.
    public static var canvasImpasto: Scene {
        var events = canvasStroke(id: 1, from: 0, type: .flat, ink: 1, x: centre.x - 30)
        events += canvasStroke(id: 2, from: 1.6, type: .flat, ink: 4, x: centre.x, shift: 40)
        events += canvasStroke(id: 3, from: 3.2, type: .flat, ink: 3, x: centre.x + 30, shift: 80)
        return Scene(name: "impasto", frameTimes: [5], events: events)
    }

    // MARK: - Brush (step 3.17)

    /// A brush stroke along `path` (s 0...1 to canvas px), `length` canvas px long at `speed` px/s,
    /// with pressure `pressure(s)` from `source`.
    public static func brushStroke(id: UInt64, from start: Double, type: BrushType, ink: Int, wet: Bool = false, dry: Bool = false,
                                   clean: Bool = false, length: Float, speed: Float, source: String? = nil,
                                   pressure: ((Double) -> Float)? = nil, path: @escaping (Double) -> SIMD2<Float>) -> [ScriptEvent] {
        let tool = "brush:\(type.rawValue)" + (dry ? ":dry" : "") + (clean ? ":clean" : "") + (wet ? ":wet" : "")
        var events = stroke(id: id, from: start, duration: Double(length / speed), tool: tool, ink: ink, path: path)
        let duration = Double(length / speed)
        for index in events.indices {
            let s = min(max((events[index].time - start) / duration, 0), 1)
            events[index].pressure = pressure.map { $0(s) }
            events[index].source = source
        }
        return events
    }

    /// A path of `length` px through `points` (at least two), at constant speed: s 0...1 to canvas px.
    public static func polyline(_ points: [SIMD2<Float>]) -> (length: Float, path: (Double) -> SIMD2<Float>) {
        let pieces = zip(points, points.dropFirst()).map { distance($0, $1) }
        let total = pieces.reduce(0, +)
        return (total, { s in
            var remaining = Float(s) * total
            for (index, piece) in pieces.enumerated() {
                if remaining <= piece || index == pieces.count - 1 {
                    return points[index] + (points[index + 1] - points[index]) * min(remaining / max(piece, 1e-6), 1)
                }
                remaining -= piece
            }
            return points[points.count - 1]
        })
    }

    /// A gentle S-curve: `length` px from `top` downward, swinging ±`swing` px sideways.
    public static func sCurve(top: SIMD2<Float>, length: Float, swing: Float) -> (Double) -> SIMD2<Float> {
        // Arc length is close to `length` for a gentle swing; the sideways sway is one full sine.
        { s in top + SIMD2(swing * Float(sin(2 * .pi * s)), length * 0.985 * Float(s)) }
    }

    /// The `brushtypes` stroke of the type at `index`: a gentle S-curve down its column.
    public static func brushtypesPath(_ index: Int) -> (Double) -> SIMD2<Float> {
        let x = canvasWidth * (Float(index) + 0.5) / Float(BrushType.brushes.count)
        return sCurve(top: SIMD2(x, (canvasHeight - 1400) / 2), length: 1400, swing: 60)
    }

    /// The `drybrush` stroke: 1200 px left to right with a slight rise.
    public static func drybrushPath(_ s: Double) -> SIMD2<Float> {
        SIMD2<Float>(1320, 1120) + SIMD2(1195, -100) * Float(s)
    }

    /// The round brush at Dry (Water 0.15), one 1200 px stroke of ink 1. Frames at 4 and 20 s.
    public static var drybrush: Scene {
        Scene(name: "drybrush", frameTimes: [4, 20],
              events: brushStroke(id: 1, from: 0, type: .round, ink: 1, dry: true, length: 1200, speed: brushSpeed,
                                  path: drybrushPath))
    }

    /// A small painting of brush strokes only (step 3.18): a mop sky of ink 1 across the top third,
    /// a flat band of ink 3 across the middle (land, nine overlapping sideways passes, step 3.20), three rigger stems of ink 2 rising from it,
    /// five round dabs of ink 2 at their tops (flowers), and a dry-brush stroke of ink 3 along the
    /// bottom (grass). Frames wet (8 s) and dry (30 s).
    /// Nine flat strokes, one after another 0.3 s apart, each 600 px straight down to the same end
    /// point (step 3.20). The end point and the path.
    public static let stackEnd = SIMD2<Float>(1920, 1500)
    public static func stackPath(_ s: Double) -> SIMD2<Float> { stackEnd + SIMD2(0, -600 * Float(1 - s)) }
    public static var stack: Scene {
        var events: [ScriptEvent] = []
        var time = 0.0
        for index in 0..<9 {
            events += brushStroke(id: UInt64(index + 1), from: time, type: .flat, ink: 1, length: 600, speed: brushSpeed,
                                  path: stackPath)
            time += Double(600 / brushSpeed) + 0.3
        }
        return Scene(name: "stack", frameTimes: [30], events: events)
    }

    /// The height of the middle of the `sketch` scene's land band.
    public static let sketchLandCentre: Float = 1140

    public static var sketch: Scene {
        var events: [ScriptEvent] = []
        var id: UInt64 = 0
        var time = 0.0
        func add(_ type: BrushType, ink: Int, dry: Bool = false, speed: Float, _ points: [SIMD2<Float>]) {
            id += 1
            let line = polyline(points)
            events += brushStroke(id: id, from: time, type: type, ink: ink, dry: dry, length: line.length, speed: speed,
                                  path: line.path)
            time += Double(line.length / speed) + 0.1
        }
        // Sky: four mop passes, each a fresh load.
        for y: Float in [150, 290, 430, 570] {
            add(.mop, ink: 1, speed: 3000, [SIMD2(200, y), SIMD2(1900, y + 20), SIMD2(3640, y)])
        }
        // Land: nine passes of the flat, 0.6 × its width (36 px) apart so they overlap, each pulled
        // sideways (down) through the band, where the flat lays its full width; alternating
        // direction (step 3.20; pulled along its edge, as in 3.19, a pass is only 2.5 px wide).
        let spacing = 0.6 * BrushType.flat.defaultSize
        for pass in 0..<9 {
            let x = 1920 + (Float(pass) - 4) * spacing
            let ends: [SIMD2<Float>] = [SIMD2(x, sketchLandCentre - 180), SIMD2(x, sketchLandCentre + 180)]
            add(.flat, ink: 3, speed: 3000, pass % 2 == 0 ? ends : ends.reversed())
        }
        // Stems: three riggers rising from the land, gently curved.
        let tops: [SIMD2<Float>] = [SIMD2(1300, 600), SIMD2(1900, 560), SIMD2(2500, 620)]
        for top in tops {
            add(.rigger, ink: 2, speed: 2000, [SIMD2(top.x - 20, 1100), SIMD2(top.x + 25, 850), top])
        }
        // Flowers: five small round loops, at the stems' tops and two between.
        for centre in tops + [SIMD2(1600, 680), SIMD2(2200, 660)] {
            let loop = (0...16).map { i -> SIMD2<Float> in
                let a = Float(i) / 16 * 2 * .pi
                return centre + 18 * SIMD2(cos(a), sin(a))
            }
            add(.round, ink: 2, speed: 600, loop)
        }
        // Grass: a dry-brush stroke along the bottom.
        add(.round, ink: 3, dry: true, speed: 3000, [SIMD2(300, 1900), SIMD2(1800, 1860), SIMD2(3500, 1910)])
        return Scene(name: "sketch", frameTimes: [8, 30], events: events)
    }

    /// Brush strokes are drawn at this speed unless a scene says otherwise.
    public static let brushSpeed: Float = 500

    /// One stroke per brush type, side by side as vertical rows across the canvas, each a gentle S-curve
    /// 1400 px long at 500 px/s, ink 1. Frames wet (4 s) and dry (20 s).
    public static var brushtypes: Scene {
        var events: [ScriptEvent] = []
        for (index, type) in BrushType.brushes.enumerated() {
            events += brushStroke(id: UInt64(index + 1), from: 0.2 * Double(index), type: type, ink: 1,
                                  length: 1400, speed: brushSpeed, path: brushtypesPath(index))
        }
        return Scene(name: "brushtypes", frameTimes: [4, 20], events: events)
    }

    /// The `load` stroke's corners: a slow zigzag 6400 px long, left to right (4000 px until step
    /// P1, when a loaded brush on paper started to last past the width of the canvas).
    public static var loadPath: (length: Float, path: (Double) -> SIMD2<Float>) {
        let rise: Float = 800, top: Float = (canvasHeight - rise) / 2
        // Eight legs of about 890 px: run 380 px across, 800 down or up... trimmed to 6400 px.
        var points: [SIMD2<Float>] = [SIMD2(400, top)]
        var x: Float = 400, down = true
        while points.count < 9 {
            x += 380
            points.append(SIMD2(x, down ? top + rise : top))
            down.toggle()
        }
        let full = polyline(points)
        let scale = 6400 / full.length
        return (6400, { s in full.path(min(s * Double(scale), 1)) })
    }
    public static let loadSpeed: Float = 400

    /// One long round-brush stroke of 6400 px in a slow zigzag with ink 2: the load runs out and the
    /// end turns into dry brush. Frames at 10 and 30 s.
    public static var load: Scene {
        let zigzag = loadPath
        return Scene(name: "load", frameTimes: [10, 30],
                     events: brushStroke(id: 1, from: 0, type: .round, ink: 2, length: zigzag.length, speed: loadSpeed,
                                         path: zigzag.path))
    }

    /// The flat brush pulled horizontally, then vertically, then diagonally: on paper (step P1) each
    /// a band its full width (before, horizontally was along its edge). Frame at 20 s.
    public static let flatStarts: [(SIMD2<Float>, SIMD2<Float>)] = [
        (SIMD2(500, 500), SIMD2(1, 0)),
        (SIMD2(1900, 400), SIMD2(0, 1)),
        (SIMD2(2600, 500), SIMD2(0.7071, 0.7071)),
    ]
    public static var flatangle: Scene {
        let length: Float = 900
        var events: [ScriptEvent] = []
        for (index, (start, direction)) in flatStarts.enumerated() {
            events += brushStroke(id: UInt64(index + 1), from: 2.2 * Double(index), type: .flat, ink: 1,
                                  length: length, speed: brushSpeed) { s in start + direction * length * Float(s) }
        }
        return Scene(name: "flatangle", frameTimes: [20], events: events)
    }

    /// The round brush, pressure ramping 0.2 to 1.0 along a straight stroke from a trackpad. Frame at 20 s.
    public static let pressureLength: Float = 1200
    public static func pressurePath(_ s: Double) -> SIMD2<Float> {
        SIMD2<Float>(700, canvasHeight / 2) + SIMD2(pressureLength * Float(s), 0)
    }
    public static var pressure: Scene {
        Scene(name: "pressure", frameTimes: [20],
              events: brushStroke(id: 1, from: 0, type: .round, ink: 1, length: pressureLength, speed: brushSpeed,
                                  source: "trackpad", pressure: { s in 0.2 + 0.8 * Float(s) }, path: pressurePath))
    }

    /// A mop stroke of clear water, then a round stroke of ink 3 through it with Wet on wet on.
    /// Frames at 3 and 20 s.
    public static func wetblendRoundPath(_ s: Double) -> SIMD2<Float> {
        SIMD2<Float>(1300, canvasHeight / 2 - 350) + SIMD2(1000, 700) / distance(SIMD2(1000, 700), .zero) * 900 * Float(s)
    }
    /// Where the `wetblend` round stroke crosses the mop's water.
    public static let wetblendCrossing: ClosedRange<Double> = 0.6...0.76

    public static var wetblend: Scene {
        let mopStart = SIMD2<Float>(1000, canvasHeight / 2), length: Float = 1600
        let mop = brushStroke(id: 1, from: 0, type: .mop, ink: 0, length: length, speed: brushSpeed) { s in
            mopStart + SIMD2(length * Float(s), 40 * Float(sin(3 * .pi * s)))
        }
        let round = brushStroke(id: 2, from: 3.3, type: .round, ink: 3, wet: true, length: 900, speed: brushSpeed,
                                path: wetblendRoundPath)
        return Scene(name: "wetblend", frameTimes: [3, 20], events: mop + round)
    }

    /// When the `glaze` scene's second dab starts: after the first has dried (its water under 2%
    /// of its peak by 14.5 s), and how far right of the first it lands (half overlapping).
    public static let glazeSecond = 16.0
    public static let glazeOffset: Float = 200

    /// A large dab of ink 1, left to dry fully; then a large dab of ink 3 overlapping half of it,
    /// dried again. Frames: after the first dry, while the second is wet, after the second dry.
    public static var glaze: Scene {
        let first = centre - SIMD2(glazeOffset / 2, 0), second = centre + SIMD2(glazeOffset / 2, 0)
        let events = press(id: 1, ink: 1, at: first, from: 0, hold: washHold)
            + press(id: 2, ink: 3, at: second, from: glazeSecond, hold: washHold)
        return Scene(name: "glaze", frameTimes: [15.5, 18, 32], events: events)
    }

    /// One large drop of each ink 1 to 3 in a row near the top, held 1 s each, then no input.
    public static var sink: Scene {
        let xs: [Float] = [0.3, 0.5, 0.7]
        let events = xs.enumerated().flatMap { index, x in
            press(id: UInt64(index + 1), ink: index + 1, at: SIMD2(x * canvasWidth, 0.18 * canvasHeight),
                  from: Double(index), hold: 1)
        }
        return Scene(name: "sink", frameTimes: [3, 8, 16], events: events)
    }

    /// No input: 40 small marker drops of ink 1 on an 8 × 5 grid at t = 0.
    public static var drift: Scene {
        var markers: [Marker] = []
        for row in 0..<5 {
            for column in 0..<8 {
                markers.append(Marker(x: (Float(column) + 0.5) / 8 * canvasWidth, y: (Float(row) + 0.5) / 5 * canvasHeight,
                                      radius: 0.006, ink: 1, density: 1))
            }
        }
        return Scene(name: "drift", frameTimes: [10, 30], markers: markers, reportsVelocity: true)
    }

    /// An S-shaped path through `centre`, left to right, `length` canvas pixels long, at constant
    /// speed along it (arc-length parameter).
    public static func sCurve(centre: SIMD2<Float>, length: Float, amplitude: Float) -> (Double) -> SIMD2<Float> {
        func shape(_ width: Float, _ s: Float) -> SIMD2<Float> {
            centre + SIMD2(width * (s - 0.5), -amplitude * sin(2 * .pi * s))
        }
        let samples = 2000
        func table(_ width: Float) -> [Float] {
            var lengths: [Float] = [0]
            for index in 1...samples {
                let a = shape(width, Float(index - 1) / Float(samples)), b = shape(width, Float(index) / Float(samples))
                let d = b - a
                lengths.append(lengths[index - 1] + (d * d).sum().squareRoot())
            }
            return lengths
        }
        // The straight width whose curve is `length` long.
        var low: Float = 0, high = length
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if table(mid)[samples] < length { low = mid } else { high = mid }
        }
        let width = (low + high) / 2
        let lengths = table(width)
        return { t in
            let target = Float(t) * lengths[samples]
            var index = lengths.firstIndex { $0 >= target } ?? samples
            index = max(index, 1)
            let span = lengths[index] - lengths[index - 1]
            let fraction = span > 0 ? (target - lengths[index - 1]) / span : 0
            return shape(width, (Float(index - 1) + fraction) / Float(samples))
        }
    }
}

// MARK: - Pen (step 3.46)

extension Scenes {
    /// Pen scenes: on watercolour paper (`pen`) and the S stroke alone on rice paper (`pen-rice`).
    public static let penNames = ["pen", "pen-rice"]
    /// The pen's steady pace and the fast stroke's (3×), canvas px/s.
    public static let penSpeed: Float = 700
    public static let penFastSpeed: Float = 3 * penSpeed

    /// The S stroke: 560 px through (800, 560), pressure light → full → light.
    public static let penSLength: Float = 560
    nonisolated(unsafe) public static let penSPath = sCurve(centre: SIMD2(800, 560), length: penSLength, amplitude: 110)
    public static func penSPressure(_ s: Double) -> Float {
        func smooth(_ a: Double, _ b: Double) -> Float {
            let t = min(max((s - a) / (b - a), 0), 1)
            return Float(t * t * (3 - 2 * t))
        }
        return smooth(0.15, 0.4) - smooth(0.6, 0.85)
    }
    /// The fast stroke: straight, 525 px at mid pressure.
    public static let penFastLength: Float = 525
    public static func penFastPath(_ s: Double) -> SIMD2<Float> { SIMD2(1500, 1000) + SIMD2(penFastLength * Float(s), 0) }
    public static let penMidPressure: Float = 0.5
    /// The run-out stroke: 1450 px at mid pressure, then a short press at full pressure, 70 px at
    /// a slower 200 px/s.
    public static let penRunLength: Float = 1450
    public static let penPressLength: Float = 70
    public static let penPressSpeed: Float = 200
    public static func penRunPath(_ s: Double) -> SIMD2<Float> { SIMD2(400, 1500) + SIMD2(penRunLength * Float(s), 0) }
    public static func penPressPath(_ s: Double) -> SIMD2<Float> { penRunPath(1) + SIMD2(penPressLength * Float(s), 0) }
    public static let penStarts = (s: 0.0, fast: 0.95, run: 1.35)

    /// A pen stroke along `path` (s 0...1 of its time to canvas px) taking `duration` s, with
    /// pressure `pressure(s)` from a pencil.
    public static func penStroke(id: UInt64, from start: Double, duration: Double, ink: Int = 1,
                                 pressure: @escaping (Double) -> Float, path: (Double) -> SIMD2<Float>) -> [ScriptEvent] {
        var events = stroke(id: id, from: start, duration: duration, tool: "pen", ink: ink, path: path)
        for index in events.indices {
            events[index].pressure = pressure(min(max((events[index].time - start) / duration, 0), 1))
            events[index].source = "pencil"
        }
        return events
    }

    /// On watercolour paper: the S stroke, the fast stroke, and the run-out stroke ending in a
    /// press; on rice paper the S stroke alone. Frame at 4 s.
    public static func pen(rice: Bool) -> Scene {
        var events = penStroke(id: 1, from: penStarts.s, duration: Double(penSLength / penSpeed),
                               pressure: penSPressure, path: penSPath)
        if !rice {
            events += penStroke(id: 2, from: penStarts.fast, duration: Double(penFastLength / penFastSpeed),
                                pressure: { _ in penMidPressure }, path: penFastPath)
            let run = Double(penRunLength / penSpeed), press = Double(penPressLength / penPressSpeed)
            let total = run + press
            events += penStroke(id: 3, from: penStarts.run, duration: total, pressure: { s in
                let t = s * total
                guard t > run else { return penMidPressure }
                return penMidPressure + (1 - penMidPressure) * Float(min((t - run) / 0.06, 1))
            }, path: { s in
                let t = s * total
                return t <= run ? penRunPath(t / run) : penPressPath((t - run) / press)
            })
        }
        return Scene(name: rice ? "pen-rice" : "pen", frameTimes: [4], events: events)
    }
}

// MARK: - Pencil (steps 3.48 and 3.49)

extension Scenes {
    /// Pencil scenes: on watercolour paper (`pencil`) and the ramp stroke alone on rice paper (`pencil-rice`).
    public static let pencilNames = ["pencil", "pencil-rice"]
    /// The pencil's pace, canvas px/s, and the dense patch's quicker hatching.
    public static let pencilSpeed: Float = 800
    public static let pencilHatchSpeed: Float = 2500

    /// A hand-drawn line (step 3.50): from `start` to `end` with a slight arc (`bow` px at its
    /// middle, to the left of its direction; negative to the right).
    public struct PencilLine: Sendable {
        public var start: SIMD2<Float>
        public var end: SIMD2<Float>
        public var bow: Float
        public var length: Float { distance(start, end) }
        public func path(_ s: Double) -> SIMD2<Float> {
            let t = Float(s)
            let direction = (end - start) / max(length, 1e-6)
            return start + (end - start) * t + SIMD2(direction.y, -direction.x) * (bow * 4 * t * (1 - t))
        }
    }

    /// A small fixed random generator for the scene's hand (xorshift), 0...1.
    struct Hand {
        var state: UInt64
        init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
        mutating func next() -> Float {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Float(state >> 40) / Float(1 << 24)
        }
        mutating func spread(_ amount: Float) -> Float { (2 * next() - 1) * amount }
    }

    /// The line from `a` to `b` drawn by hand: its length ±15%, its start moved up to ±10 px along
    /// it, and an arc of up to ±1.5% of its length (`seed` picks the variation).
    public static func humanised(_ a: SIMD2<Float>, _ b: SIMD2<Float>, seed: UInt64, arc: Float = 0.015) -> PencilLine {
        var hand = Hand(seed)
        let length = distance(a, b)
        let direction = (b - a) / max(length, 1e-6)
        let start = a + direction * hand.spread(10)
        let stretched = length * (1 + hand.spread(0.15))
        return PencilLine(start: start, end: start + direction * stretched, bow: hand.spread(arc) * stretched)
    }

    /// Pressure easing in and out along a stroke (s 0...1): from 55% at either end to the full
    /// `pressure` over its first and last fifth.
    public static func handPressure(_ pressure: Float, _ s: Double) -> Float {
        func smooth(_ x: Double) -> Float {
            let t = min(max(x / 0.2, 0), 1)
            return Float(t * t * (3 - 2 * t))
        }
        return pressure * (0.55 + 0.45 * smooth(s) * smooth(1 - s))
    }

    /// The ramp stroke: about 1200 px left to right (by hand: see `humanised`, with a gentler
    /// arc), pressure from light (0.05) to full by 80% of the way, then held.
    public static let pencilRampLength: Float = 1200
    public static let pencilRampLine = humanised(SIMD2(400, 300), SIMD2(1600, 300), seed: 1, arc: 0.004)
    public static func pencilRampPath(_ s: Double) -> SIMD2<Float> { pencilRampLine.path(s) }
    public static func pencilRampPressure(_ s: Double) -> Float { min(0.05 + 0.95 * Float(s) / 0.8, 1) }

    /// The hatched patch (step 3.49): 400 × 300 px, 25 light (0.4) strokes at 45° (up and to the
    /// right) spread evenly across it, each clipped to the patch.
    public static let pencilHatchOrigin = SIMD2<Float>(400, 500)
    public static let pencilHatchSize = SIMD2<Float>(400, 300)
    public static let pencilHatchCount = 25
    public static let pencilHatchPressure: Float = 0.4

    /// The dense patch: 300 × 300 px cross-hatched at full pressure, at 45° and then at −45°, lines
    /// 2 px apart.
    public static let pencilDenseOrigin = SIMD2<Float>(1100, 500)
    public static let pencilDenseSize: Float = 300
    public static let pencilDenseSpacing: Float = 2

    /// The lines at 45° (`rising`: up and to the right, x + y constant; else down and to the
    /// right, x − y constant) through a box, `count` of them spread evenly or `spacing` px apart,
    /// each clipped to the box: start and end points.
    public static func diagonalLines(origin: SIMD2<Float>, size: SIMD2<Float>, rising: Bool, count: Int? = nil,
                                     spacing: Float = 0) -> [(SIMD2<Float>, SIMD2<Float>)] {
        // Along the line: (1, -1)/√2 rising, (1, 1)/√2 falling; c is x + y or x − y.
        let corners: [SIMD2<Float>] = [origin, origin + SIMD2(size.x, 0), origin + SIMD2(0, size.y), origin + size]
        let values: [Float] = corners.map { corner -> Float in rising ? corner.x + corner.y : corner.x - corner.y }
        let low = values.min()!, high = values.max()!
        let step: Float = spacing * Float(2).squareRoot()
        let n = count ?? Int(((high - low) / step).rounded(.down))
        return (0..<n).compactMap { index -> (SIMD2<Float>, SIMD2<Float>)? in
            let c = low + (high - low) * (Float(index) + 0.5) / Float(n)
            // Points of the line x + y = c (or x − y = c) inside the box, by x.
            func y(_ x: Float) -> Float { rising ? c - x : x - c }
            func x(_ y: Float) -> Float { rising ? c - y : y + c }
            var points: [SIMD2<Float>] = []
            for px in [origin.x, origin.x + size.x] where (origin.y...origin.y + size.y).contains(y(px)) { points.append(SIMD2(px, y(px))) }
            for py in [origin.y, origin.y + size.y] where (origin.x...origin.x + size.x).contains(x(py)) { points.append(SIMD2(x(py), py)) }
            guard let first = points.min(by: { $0.x < $1.x }), let last = points.max(by: { $0.x < $1.x }),
                  distance(first, last) > 4 else { return nil }
            return (first, last)
        }
    }

    /// The hatched patch's strokes, by hand.
    public static let pencilHatchLines: [PencilLine] = diagonalLines(origin: pencilHatchOrigin, size: pencilHatchSize,
                                                                     rising: true, count: pencilHatchCount)
        .enumerated().map { humanised($1.0, $1.1, seed: 100 + UInt64($0)) }

    /// The dense patch's strokes, by hand: at 45°, then at −45°, back and forth (every other
    /// stroke drawn the other way, so each side of the patch has starts and ends), with a gentler
    /// arc (up to ±0.4% of the length) so the strokes keep their direction.
    public static let pencilDenseLines: [PencilLine] = {
        let box = SIMD2(pencilDenseSize, pencilDenseSize)
        let lines = diagonalLines(origin: pencilDenseOrigin, size: box, rising: true, spacing: pencilDenseSpacing)
            + diagonalLines(origin: pencilDenseOrigin, size: box, rising: false, spacing: pencilDenseSpacing)
        return lines.enumerated().map { index, line in
            index % 2 == 0 ? humanised(line.0, line.1, seed: 1000 + UInt64(index), arc: 0.004)
                : humanised(line.1, line.0, seed: 1000 + UInt64(index), arc: 0.004)
        }
    }()

    /// The finger smudge: a zigzag over the hatched patch's lower half, rows 30 px apart, from
    /// 20 px left of the patch to 20 px right of it, at 1600 px/s, once the hatching is done.
    public static let smudgeRows: [Float] = [668, 698, 728, 758, 788]
    public static let smudgeX: ClosedRange<Float> = 380...820
    public static let smudgeSpeed: Float = 1600
    public static let smudgeTime = 2.0
    public static var smudgePath: (length: Float, path: (Double) -> SIMD2<Float>) {
        var points: [SIMD2<Float>] = []
        for (index, y) in smudgeRows.enumerated() {
            let a = index % 2 == 0 ? smudgeX.lowerBound : smudgeX.upperBound
            let b = index % 2 == 0 ? smudgeX.upperBound : smudgeX.lowerBound
            points += [SIMD2(a, y), SIMD2(b, y)]
        }
        return polyline(points)
    }

    /// A pencil stroke along `path` taking `duration` s, with pressure `pressure(s)` from a pencil.
    public static func pencilStroke(id: UInt64, from start: Double, duration: Double, pressure: @escaping (Double) -> Float,
                                    path: (Double) -> SIMD2<Float>) -> [ScriptEvent] {
        var events = stroke(id: id, from: start, duration: duration, tool: "pencil", path: path)
        for index in events.indices {
            events[index].pressure = pressure(min(max((events[index].time - start) / duration, 0), 1))
            events[index].source = "pencil"
        }
        return events
    }

    /// On watercolour paper: the ramp stroke, the hatched patch, the dense cross-hatched patch and
    /// the finger smudge over the hatched patch's lower half; on rice paper the ramp stroke alone.
    /// Frame at 4 s.
    public static func pencil(rice: Bool) -> Scene {
        // Every stroke by hand (step 3.50): see `humanised` and `handPressure`.
        var events = pencilStroke(id: 1, from: 0, duration: Double(pencilRampLine.length / pencilSpeed),
                                  pressure: pencilRampPressure, path: pencilRampPath)
        if !rice {
            for (index, line) in pencilHatchLines.enumerated() {
                events += pencilStroke(id: 10 + UInt64(index), from: 0.1 + 0.05 * Double(index),
                                       duration: Double(line.length / pencilSpeed),
                                       pressure: { handPressure(pencilHatchPressure, $0) }, path: line.path)
            }
            for (index, line) in pencilDenseLines.enumerated() {
                events += pencilStroke(id: 100 + UInt64(index), from: 0.1 + 0.006 * Double(index),
                                       duration: Double(line.length / pencilHatchSpeed),
                                       pressure: { handPressure(1, $0) }, path: line.path)
            }
            let smudge = smudgePath
            events += stroke(id: 50, from: smudgeTime, duration: Double(smudge.length / smudgeSpeed), tool: "finger", path: smudge.path)
        }
        return Scene(name: rice ? "pencil-rice" : "pencil", frameTimes: [4], events: events)
    }
}

// MARK: - Blotting paper (step 3.51)

extension Scenes {
    public static let blotNames = ["blot"]
    /// Three large wet washes side by side, laid at once (discs 600 px across, 0.6 deep, the
    /// watercolour paper's pigment load): ultramarine (ink 1, which hardly stains), alizarin (ink
    /// 2, which stains), and ultramarine again, aged dry at 0.9 s. At 1 s the blotter is pressed
    /// on each for 1.5 s. Frame at 6 s.
    public static let blotWashes: [SIMD2<Float>] = [SIMD2(1000, 1080), SIMD2(1920, 1080), SIMD2(2840, 1080)]
    public static let blotWashInks = [1, 2, 1]
    public static let blotWashRadius: Float = 300
    public static let blotWashWater: Float = 0.2
    public static let blotWashPigment: Float = 3
    public static let blotDryAt = 0.9
    public static let blotStart = 1.0
    public static let blotHold = 1.5
    /// The dry wash's square, aged dry at `blotDryAt`.
    public static var blotDryBox: SIMD4<Float> {
        let centre = blotWashes[2]
        return SIMD4(centre.x - 440, centre.y - 440, centre.x + 440, centre.y + 440)
    }

    /// A tool held still at `point` from `start` for `hold` seconds, then lifted.
    public static func hold(id: UInt64, tool: String, at point: SIMD2<Float>, from start: Double, hold: Double) -> [ScriptEvent] {
        func event(_ time: Double, _ kind: ScriptEvent.Kind) -> ScriptEvent {
            ScriptEvent(time: time, kind: kind, id: id, tool: tool, ink: 0, x: point.x, y: point.y, velocityX: 0, velocityY: 0)
        }
        return [event(start, .press), event(start + hold, .release), event(start + hold + 0.05, .end)]
    }

    public static var blot: Scene {
        var events: [ScriptEvent] = []
        for (index, centre) in blotWashes.enumerated() {
            events += hold(id: UInt64(index + 11), tool: "blot", at: centre, from: blotStart, hold: blotHold)
        }
        var scene = Scene(name: "blot", frameTimes: [6], events: events)
        scene.paperDrying = [(time: blotDryAt, box: blotDryBox)]
        scene.washes = blotWashes.enumerated().map { index, centre in
            (time: 0, centre: centre, radius: blotWashRadius, water: blotWashWater, ink: blotWashInks[index], pigment: blotWashPigment)
        }
        return scene
    }
}

// MARK: - Deep washes (step 3.52)

extension Scenes {
    public static let deepWashNames = ["deep-wash", "deep-wash-rice"]
    /// Flooded washes left to dry with no tools (step 3.52): on watercolour paper three, 0.2 deep,
    /// of ultramarine, alizarin and raw sienna (inks 1 to 3) side by side; on rice paper one of sumi
    /// (ink 1). Discs 600 px across, 3 of pigment per unit of water. Frame when dry.
    public static func deepWashCentres(rice: Bool) -> [SIMD2<Float>] {
        rice ? [SIMD2(1920, 1080)] : [SIMD2(900, 1080), SIMD2(1920, 1080), SIMD2(2940, 1080)]
    }
    public static let deepWashRadius: Float = 300
    public static let deepWashWater: Float = 0.2
    public static let deepWashPigment: Float = 3
    public static let deepWashEnd = 8.0

    public static func deepWash(rice: Bool) -> Scene {
        var scene = Scene(name: rice ? "deep-wash-rice" : "deep-wash", frameTimes: [deepWashEnd])
        scene.washes = deepWashCentres(rice: rice).enumerated().map { index, centre in
            (time: 0, centre: centre, radius: deepWashRadius, water: deepWashWater, ink: index + 1, pigment: deepWashPigment)
        }
        return scene
    }

    // MARK: - Presets (step 3.54)

    /// The presets' scenes, each played on its own material.
    public static let presetNames = ["linen", "linen-drybrush", "milk-in-tea", "suminagashi"]

    /// Canvas's body strokes repeated on linen. Frame at 5 s.
    public static var linenBody: Scene {
        var scene = canvasBody
        scene.name = "linen"
        return scene
    }

    /// Canvas's dry flat stroke repeated on linen. Frame at 5 s.
    public static var linenDrybrush: Scene {
        var scene = canvasDrybrush
        scene.name = "linen-drybrush"
        return scene
    }

    /// Where the three milk drops land, and when (each held 0.3 s): across the top of the tea.
    public static let milkDrops: [(point: SIMD2<Float>, time: Double)] = [
        (SIMD2(1280, 420), 0), (SIMD2(1920, 420), 0.4), (SIMD2(2560, 420), 0.8),
    ]
    public static let milkHold = 0.3

    /// Three drops of milk into tea. Frames at 2, 5 and 10 s.
    public static var milkInTea: Scene {
        let events = milkDrops.enumerated().flatMap { index, drop in
            press(id: UInt64(index + 1), ink: 4, at: drop.point, from: drop.time, hold: milkHold)
        }
        return Scene(name: "milk-in-tea", frameTimes: [2, 5, 10], events: events)
    }

    /// Suminagashi (step 3.55): 60 drops at one point, sumi and clear in turn, then 20 at a second
    /// point about 400 px away, indigo and clear in turn, one every 0.3 s; each lands a little off
    /// its point (the material's jitter). At 28.8 to 30 s one gentle breath of the stylus between
    /// the two. The drops are larger than the material's own (a scene's markers give their size),
    /// so the pattern covers about a third of the tray. Frames at 10 s (the first rings still
    /// growing), 30 s (all laid, the breath just drawn) and 60 s (the water's swirls at work).
    public static let suminagashiPoint = SIMD2<Float>(1540, 1080)
    public static let suminagashiSecondPoint = SIMD2<Float>(1880, 870)
    public static let suminagashiDrops = 60
    public static let suminagashiSecondDrops = 20
    public static let suminagashiEvery = 0.3
    /// Each drop's full radius, canvas px.
    public static let suminagashiRadius: Float = 100
    /// When the second point's drops start.
    public static var suminagashiSecondStart: Double { 0.001 + Double(suminagashiDrops) * suminagashiEvery }
    /// The stylus's breath: a gentle bow across the line between the two points, through its middle.
    public static let suminagashiBreath = (start: 28.8, duration: 1.2)
    public static func suminagashiBreathPoint(_ s: Double) -> SIMD2<Float> {
        let a = suminagashiPoint, b = suminagashiSecondPoint
        let along = simd_normalize(b - a), across = SIMD2(-along.y, along.x)
        let middle = (a + b) / 2
        let t = Float(s)
        return middle + across * (760 * t - 380) + along * 60 * sin(.pi * t)
    }
    public static var suminagashi: Scene {
        var markers = (0..<suminagashiDrops).map { index in
            Marker(x: suminagashiPoint.x, y: suminagashiPoint.y, radius: suminagashiRadius / canvasHeight,
                   ink: index % 2 == 0 ? 1 : 4, density: 1, time: 0.001 + Double(index) * suminagashiEvery)
        }
        markers += (0..<suminagashiSecondDrops).map { index in
            Marker(x: suminagashiSecondPoint.x, y: suminagashiSecondPoint.y, radius: suminagashiRadius / canvasHeight,
                   ink: index % 2 == 0 ? 2 : 4, density: 1, time: suminagashiSecondStart + Double(index) * suminagashiEvery)
        }
        let events = stroke(id: 800, from: suminagashiBreath.start, duration: suminagashiBreath.duration, tool: "finger",
                            path: suminagashiBreathPoint)
        return Scene(name: "suminagashi", frameTimes: [10, 30, 60], events: events, markers: markers)
    }
}
