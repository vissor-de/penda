import Foundation
import PendaEngine
import simd

/// Material previews (step 4.5): one scene per material composed for its thumbnail, played on a
/// canvas of the tile's shape at the smallest size allowed (1024 px on the short side), so brushes
/// and drops read large: the material's signature behaviour fills the frame. Plus Welcome's
/// backdrop: ink in dark water, kept to the sides so the middle stays calm for the text.
public enum PreviewScenes {
    public struct Preview {
        public var id: String
        public var materialID: String
        public var scene: Scene
        public var canvas: GridSize
        /// When the still is taken, seconds.
        public var time: Double
        /// Material changes for the still (Welcome: dark water and its glowing ink).
        public var adjust: (@Sendable (inout MaterialDefinition) -> Void)?
    }

    /// New canvas's card shapes: liquids four to a row (≈ 1.78 : 1), the rest three (≈ 2 : 1).
    public static let liquidCanvas = GridSize(width: 1824, height: 1024)
    public static let wideCanvas = GridSize(width: 2048, height: 1024)
    public static let welcomeCanvas = GridSize(width: 1920, height: 1080)

    public static let ids = ["water", "milk-in-tea", "honey", "oil-on-water", "watercolour-paper", "rice-paper", "canvas", "linen",
                             "silk", "marbling", "suminagashi", "welcome"]

    public static func preview(_ id: String) -> Preview? {
        switch id {
        case "water": water
        case "milk-in-tea": milkInTea
        case "honey": honey
        case "oil-on-water": oil
        case "watercolour-paper": watercolour
        case "rice-paper": rice
        case "canvas": canvas
        case "linen": linen
        case "silk": silk
        case "marbling": marbling
        case "suminagashi": suminagashi
        case "welcome": welcome
        default: nil
        }
    }

    // MARK: Helpers

    private static func line(_ id: UInt64, from start: Double, tool: String, ink: Int, _ a: SIMD2<Float>, _ b: SIMD2<Float>,
                             speed: Float) -> [ScriptEvent] {
        Scenes.stroke(id: id, from: start, duration: Double(distance(a, b) / speed), tool: tool, ink: ink) { s in
            a + (b - a) * Float(s)
        }
    }

    private static func brush(_ id: UInt64, from start: Double, type: BrushType, ink: Int, dry: Bool = false, clean: Bool = false,
                              speed: Float, _ path: [SIMD2<Float>]) -> [ScriptEvent] {
        let route = Scenes.polyline(path)
        return Scenes.brushStroke(id: id, from: start, type: type, ink: ink, dry: dry, clean: clean, length: route.length,
                                  speed: speed, path: route.path)
    }

    private static func end(_ events: [ScriptEvent]) -> Double { (events.map(\.time).max() ?? 0) + 0.1 }

    // MARK: Liquids

    /// Water: five big drops across the top, held long so they plunge and billow, then a slow
    /// stroke under them rolls the plumes over.
    static var water: Preview {
        let c = liquidCanvas, w = Float(c.width), h = Float(c.height)
        var events: [ScriptEvent] = []
        let drops: [(Float, Float)] = [(0.08, 0.1), (0.24, 0.16), (0.4, 0.08), (0.56, 0.15), (0.72, 0.09), (0.9, 0.14),
                                       (0.16, 0.36), (0.48, 0.34), (0.8, 0.38)]
        for (index, drop) in drops.enumerated() {
            events += Scenes.press(id: UInt64(index + 1), ink: index % 3 + 1, at: SIMD2(drop.0 * w, drop.1 * h),
                                   from: Double(index) * 0.2, hold: 1.6)
        }
        events += Scenes.stroke(id: 20, from: 3, duration: 2) { s in
            SIMD2(w * (0.04 + 0.92 * Float(s)), h * (0.55 + 0.12 * sin(Float(s) * 2 * .pi)))
        }
        events += Scenes.stroke(id: 21, from: 5.4, duration: 1.6) { s in
            SIMD2(w * (0.96 - 0.92 * Float(s)), h * (0.75 + 0.08 * sin(Float(s) * 3 * .pi)))
        }
        return Preview(id: "water", materialID: "water", scene: Scene(name: "preview-water", frameTimes: [8], events: events),
                       canvas: c, time: 8)
    }

    /// Milk in tea: milk poured in long presses across the top blooms into one big cloud.
    static var milkInTea: Preview {
        let c = liquidCanvas, w = Float(c.width), h = Float(c.height)
        var events: [ScriptEvent] = []
        for (index, x) in [0.08, 0.24, 0.4, 0.56, 0.72, 0.9].enumerated() {
            events += Scenes.press(id: UInt64(index + 1), ink: 4, at: SIMD2(Float(x) * w, (0.12 + 0.08 * Float(index % 2)) * h),
                                   from: Double(index) * 0.25, hold: 1.6)
        }
        events += Scenes.stroke(id: 20, from: 2.6, duration: 2) { s in
            SIMD2(w * (0.04 + 0.92 * Float(s)), h * (0.45 + 0.12 * sin(Float(s) * 3 * .pi)))
        }
        return Preview(id: "milk-in-tea", materialID: "milk-in-tea",
                       scene: Scene(name: "preview-milk", frameTimes: [8], events: events), canvas: c, time: 8)
    }

    /// Honey: a row of drops folded back and forth by slow passes into one thick ribbon.
    static var honey: Preview {
        let c = liquidCanvas, w = Float(c.width), h = Float(c.height)
        var events: [ScriptEvent] = []
        var id: UInt64 = 1
        for (row, y) in [0.32, 0.5, 0.68].enumerated() {
            for (index, x) in [0.12, 0.27, 0.42, 0.57, 0.72, 0.87].enumerated() {
                events += Scenes.press(id: id, ink: (index + row) % 3 + 1, at: SIMD2(Float(x) * w, Float(y) * h),
                                       from: Double(id - 1) * 0.12, hold: 0.9)
                id += 1
            }
        }
        for pass in 0..<6 {
            let y = h * (0.24 + 0.1 * Float(pass))
            let left = SIMD2(0.03 * w, y), right = SIMD2(0.97 * w, y)
            let (a, b) = pass % 2 == 0 ? (left, right) : (right, left)
            events += line(UInt64(100 + pass), from: 3 + Double(pass) * 2.2, tool: "finger", ink: 1, a, b, speed: 480)
        }
        return Preview(id: "honey", materialID: "honey", scene: Scene(name: "preview-honey", frameTimes: [17], events: events),
                       canvas: c, time: 17)
    }

    /// Oil on water: lenses of all four oils, big and small, some pairs touching so they merge, and
    /// a gentle stir that sets them drifting.
    static var oil: Preview {
        let c = liquidCanvas, w = Float(c.width), h = Float(c.height)
        let drops: [(Float, Float, Float, Int)] = [
            (0.14, 0.3, 120, 1), (0.25, 0.32, 80, 2), (0.42, 0.22, 150, 3), (0.6, 0.3, 95, 4), (0.69, 0.33, 70, 1),
            (0.86, 0.26, 130, 2), (0.12, 0.74, 95, 3), (0.3, 0.68, 140, 4), (0.45, 0.78, 60, 1), (0.58, 0.7, 110, 2),
            (0.76, 0.72, 150, 3), (0.92, 0.8, 70, 4), (0.5, 0.48, 55, 2), (0.36, 0.48, 45, 1), (0.83, 0.5, 50, 4),
            (0.05, 0.5, 90, 2), (0.22, 0.5, 70, 4), (0.68, 0.52, 85, 3), (0.97, 0.45, 75, 1), (0.04, 0.1, 80, 4),
            (0.3, 0.06, 70, 1), (0.74, 0.08, 90, 4), (0.97, 0.1, 60, 3), (0.22, 0.95, 85, 2), (0.62, 0.95, 75, 4),
        ]
        let markers = drops.map { Marker(x: $0.0 * w, y: $0.1 * h, radius: $0.2 / h, ink: $0.3, density: 1) }
        let events = Scenes.stroke(id: 1, from: 0.6, duration: 1.4) { s in
            SIMD2(w * (0.15 + 0.7 * Float(s)), h * (0.5 - 0.12 * sin(2 * .pi * Float(s))))
        }
        return Preview(id: "oil-on-water", materialID: "oil-on-water",
                       scene: Scene(name: "preview-oil", frameTimes: [4], events: events, markers: markers), canvas: c, time: 4)
    }

    // MARK: Surfaces

    /// Watercolour paper: big overlapping washes of all three pigments (ultramarine and sienna
    /// granulate) left to dry, so tide lines form at their edges.
    static var watercolour: Preview {
        let c = wideCanvas, w = Float(c.width), h = Float(c.height)
        var scene = Scene(name: "preview-watercolour", frameTimes: [24])
        let washes: [(Float, Float, Float, Int)] = [
            (0.16, 0.4, 380, 1), (0.4, 0.62, 380, 3), (0.62, 0.36, 360, 2), (0.86, 0.6, 360, 1), (0.36, 0.16, 260, 2),
            (0.06, 0.88, 300, 3), (0.62, 0.94, 280, 1), (0.9, 0.08, 260, 3), (0.24, 0.92, 220, 2),
        ]
        scene.washes = washes.enumerated().map { index, item in
            (time: Double(index) * 0.6, centre: SIMD2(item.0 * w, item.1 * h), radius: item.2, water: 0.16, ink: item.3,
             pigment: 3)
        }
        return Preview(id: "watercolour-paper", materialID: "watercolour-paper", scene: scene, canvas: c, time: 24)
    }

    /// Rice paper: sumi strokes with the mop and round brushes, pausing so the ink feathers into
    /// the fibres, and a touch of indigo and vermilion.
    static var rice: Preview {
        let c = wideCanvas, w = Float(c.width), h = Float(c.height)
        func p(_ x: Float, _ y: Float) -> SIMD2<Float> { SIMD2(x * w, y * h) }
        var events = brush(1, from: 0, type: .mop, ink: 1, speed: 500, [p(0.04, 0.3), p(0.3, 0.22), p(0.55, 0.34), p(0.96, 0.24)])
        var t = end(events)
        events += brush(2, from: t, type: .mop, ink: 2, speed: 380, [p(0.06, 0.7), p(0.35, 0.58), p(0.6, 0.74), p(0.95, 0.62)])
        t = end(events)
        events += brush(3, from: t, type: .round, ink: 1, speed: 300, [p(0.15, 0.08), p(0.22, 0.5), p(0.18, 0.94)])
        t = end(events)
        events += brush(4, from: t, type: .round, ink: 1, speed: 300, [p(0.72, 0.06), p(0.8, 0.5), p(0.74, 0.95)])
        t = end(events)
        events += Scenes.stroke(id: 5, from: t, duration: 0.5, tool: "brush:mop", ink: 3) { _ in p(0.46, 0.48) }
        t = end(events)
        events += brush(6, from: t, type: .round, ink: 1, speed: 260, [p(0.3, 0.92), p(0.5, 0.86), p(0.66, 0.93)])
        t = end(events)
        events += brush(7, from: t, type: .mop, ink: 1, speed: 320, [p(0.02, 0.48), p(0.3, 0.42), p(0.62, 0.5), p(0.98, 0.44)])
        t = end(events)
        events += brush(8, from: t, type: .mop, ink: 2, speed: 300, [p(0.9, 0.04), p(0.58, 0.12), p(0.34, 0.06)])
        t = end(events)
        events += brush(9, from: t, type: .mop, ink: 1, speed: 300, [p(0.98, 0.94), p(0.7, 0.82), p(0.42, 0.96), p(0.02, 0.86)])
        return Preview(id: "rice-paper", materialID: "rice-paper",
                       scene: Scene(name: "preview-rice", frameTimes: [end(events) + 8], events: events), canvas: c,
                       time: end(events) + 8)
    }

    /// Silk: a resist line wandering across the frame, and dyes dropped either side that spread
    /// along the threads and stop at it, meeting where it opens.
    static var silk: Preview {
        let c = wideCanvas, w = Float(c.width), h = Float(c.height)
        func p(_ x: Float, _ y: Float) -> SIMD2<Float> { SIMD2(x * w, y * h) }
        var events = Scenes.stroke(id: 1, from: 0, duration: 1.2, tool: "resist") { s in
            p(0.02 + 0.96 * Float(s), 0.5 + 0.2 * sin(Float(s) * 3 * .pi))
        }
        events += Scenes.stroke(id: 2, from: 0, duration: 0.8, tool: "resist") { s in
            let a = Float(s) * 2 * .pi * 1.02
            return p(0.3, 0.27) + 150 * SIMD2(cos(a), sin(a))
        }
        let drops: [(Float, Float, Int)] = [
            (0.12, 0.22, 1), (0.3, 0.27, 2), (0.5, 0.2, 3), (0.7, 0.16, 1), (0.88, 0.26, 2),
            (0.1, 0.8, 3), (0.32, 0.86, 1), (0.52, 0.78, 2), (0.72, 0.86, 3), (0.9, 0.76, 1),
        ]
        for (index, drop) in drops.enumerated() {
            events += Scenes.press(id: UInt64(10 + index), ink: drop.2, at: p(drop.0, drop.1), from: 1.3 + Double(index) * 0.25,
                                   hold: 0.6)
        }
        return Preview(id: "silk", materialID: "silk", scene: Scene(name: "preview-silk", frameTimes: [12], events: events),
                       canvas: c, time: 12)
    }

    /// Canvas: thick flat strokes of every paint side by side, laid over each other, then the
    /// knife dragged through them while wet.
    static var canvas: Preview { paintPreview(id: "canvas", dry: false) }

    /// Linen: dry flat strokes across the fine weave, so the paint catches on the threads.
    static var linen: Preview { paintPreview(id: "linen", dry: true) }

    private static func paintPreview(id: String, dry: Bool) -> Preview {
        let c = wideCanvas, w = Float(c.width), h = Float(c.height)
        func p(_ x: Float, _ y: Float) -> SIMD2<Float> { SIMD2(x * w, y * h) }
        var events: [ScriptEvent] = []
        var t = 0.0
        let rows = 16
        let inks = [2, 3, 4, 2, 1, 3, 4, 2, 3, 1, 4, 2, 3, 4, 2, 3]
        for row in 0..<rows {
            let y = 0.02 + 0.96 * Float(row) / Float(rows - 1)
            let wobble = 0.025 * sin(Float(row) * 1.7)
            let forward = row % 2 == 0
            for piece in 0..<2 {
                // Each row in two strokes, so a full brush reaches across.
                let x0: Float = forward ? (piece == 0 ? -0.02 : 0.48) : (piece == 0 ? 1.02 : 0.52)
                let x1: Float = forward ? (piece == 0 ? 0.55 : 1.02) : (piece == 0 ? 0.45 : -0.02)
                let a = p(x0, y + wobble), b = p(x1, y - wobble)
                let type: BrushType = dry ? (row % 2 == 0 ? .flat : .fan) : (row % 3 == 2 ? .round : .flat)
                events += brush(UInt64(row * 2 + piece + 1), from: t, type: type, ink: inks[row], dry: dry && row % 3 != 1,
                                speed: dry ? 1100 : 900, [a, (a + b) / 2 + SIMD2(0, h * 0.02), b])
                t = end(events)
            }
        }
        if !dry {
            for (index, x) in [Float(0.22), 0.5, 0.78].enumerated() {
                events += brush(UInt64(50 + index), from: t, type: .knife, ink: 1, clean: true, speed: 700,
                                [p(x, -0.02), p(x + 0.06, 0.5), p(x - 0.02, 1.02)])
                t = end(events)
            }
        }
        return Preview(id: id, materialID: id, scene: Scene(name: "preview-\(id)", frameTimes: [t + 1], events: events),
                       canvas: c, time: t + 1)
    }

    // MARK: Marbling

    /// The marbling bath: a full bed of stones in all six paints, then the stylus combed across the
    /// left half (feathers), the right half left as stones.
    static var marbling: Preview {
        let c = wideCanvas, w = Float(c.width), h = Float(c.height)
        var seed: UInt64 = 0x00C0_FFEE
        func random() -> Float {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(seed >> 40) / Float(1 << 24)
        }
        var stones: [(SIMD2<Float>, Float, Int)] = (0..<170).map { _ in
            (SIMD2(w * random(), h * random()), 45 + 50 * random(), Int(random() * 6) % 6 + 1)
        }
        stones.sort { distance($0.0, SIMD2(w / 2, h / 2)) < distance($1.0, SIMD2(w / 2, h / 2)) }
        let markers = stones.enumerated().map { index, stone in
            Marker(x: stone.0.x, y: stone.0.y, radius: stone.1 / h, ink: stone.2, density: 1, time: Double(index / 30) * 0.2)
        }
        var events: [ScriptEvent] = []
        let rows: [Float] = (0..<18).map { -40 + 62 * Float($0) }
        for (index, y) in rows.enumerated() {
            let forward = index % 2 == 0
            events += Scenes.stroke(id: UInt64(10 + index), from: 2 + Double(index) * 0.09, duration: 0.08) { s in
                SIMD2(forward ? -400 + 1500 * Float(s) : 1100 - 1500 * Float(s), y)
            }
        }
        events += Scenes.stroke(id: 100, from: 4, duration: 2, tool: "comb") { s in
            SIMD2(0.26 * w, -500 + (h + 1000) * Float(s))
        }
        return Preview(id: "marbling", materialID: "marbling",
                       scene: Scene(name: "preview-marbling", frameTimes: [7], events: events, markers: markers), canvas: c, time: 7)
    }

    /// Suminagashi: three points of rings, sumi, indigo and iron red each with clear between, grown
    /// until they fill the frame, then one breath bends them.
    static var suminagashi: Preview {
        let c = wideCanvas, w = Float(c.width), h = Float(c.height)
        let points: [(SIMD2<Float>, Int)] = [(SIMD2(0.24 * w, 0.48 * h), 1), (SIMD2(0.62 * w, 0.4 * h), 2), (SIMD2(0.86 * w, 0.72 * h), 3)]
        var markers: [Marker] = []
        var time = 0.001
        for round in 0..<34 {
            for (point, ink) in points {
                markers.append(Marker(x: point.x, y: point.y, radius: 70 / h, ink: round % 2 == 0 ? ink : 4, density: 1, time: time))
            }
            time += 0.25
        }
        let events = Scenes.stroke(id: 800, from: time + 0.5, duration: 1.4, tool: "finger") { s in
            SIMD2(w * (0.1 + 0.8 * Float(s)), h * (0.9 - 0.75 * Float(s)))
        }
        return Preview(id: "suminagashi", materialID: "suminagashi",
                       scene: Scene(name: "preview-suminagashi", frameTimes: [time + 3], events: events, markers: markers),
                       canvas: c, time: time + 3)
    }

    // MARK: Welcome

    /// Welcome's backdrop: on water as dark as the app, glowing ink poured down both sides and left
    /// to billow slowly; the middle, where the text sits, stays empty.
    static var welcome: Preview {
        let c = welcomeCanvas, w = Float(c.width), h = Float(c.height)
        var events: [ScriptEvent] = []
        let points: [(Float, Float)] = [(0.03, 0.06), (0.1, 0.1), (0.16, 0.04), (0.06, 0.3), (0.13, 0.28),
                                        (0.84, 0.05), (0.9, 0.09), (0.97, 0.04), (0.87, 0.28), (0.94, 0.3)]
        for (index, point) in points.enumerated() {
            events += Scenes.press(id: UInt64(index + 1), ink: 4, at: SIMD2(point.0 * w, point.1 * h), from: Double(index) * 0.3,
                                   hold: 0.9)
        }
        return Preview(id: "welcome", materialID: "water", scene: Scene(name: "preview-welcome", frameTimes: [11], events: events),
                       canvas: c, time: 11) { definition in
            definition.params.mediumColor = SIMD3(0.02, 0.02, 0.024)
            definition.params.backgroundGradient = 0
            definition.params.light.sheen = 0
            definition.inks[3] = InkSlot(colorHex: 0x8C7BFF, mode: .scatter(strength: 1.4))
        }
    }
}
