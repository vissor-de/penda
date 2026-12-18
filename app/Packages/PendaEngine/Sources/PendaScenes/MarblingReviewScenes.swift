import PendaEngine
import simd

/// Step M0: marbling previews for review (no marbling changes). Each on a 2560 × 1440 canvas,
/// played with the real tools (dropper, stylus, comb as the rake), its frame 2 s after its last
/// event. There is no print lift in the engine (the Paper press shows the bath's picture on paper),
/// so there is no "m0-print".
extension Scenes {
    public static let m0Names = ["m0-stone", "m0-gelgit", "m0-nonpareil", "m0-bouquet", "m0-rake", "m0-sumi"]
    /// Step MK1: a bullseye on the marbling bath.
    public static let mk1Names = ["mk1-target"]
    /// Step MK2: stripes combed into scallops.
    public static let mk2Names = ["mk2-stripes"]
    /// mk2-stripes's comb pull (step MK3): along x, from y = `from`, `length` px down; and its bands.
    public static let mk2StripesPull = (x: Float(1280.5), from: Float(560), length: Float(160))
    public static let mk2StripesCentre = SIMD2<Float>(1280, 41_440)
    public static let mk2StripesBand: Float = 180

    /// Eight horizontal bands, 180 px each, palette colours 1 to 4 in turn (drops at one centre far
    /// below the tray, 41.4 k px from its top edge, so the rings they push out are bands that bow
    /// by under 20 px across the tray; laid in one step, oldest first, since a bake keeps only what
    /// lies over the tray), then one comb pull down the middle (step MK3: 160 px, from y = 560 to
    /// 720 along x = 1280.5, so a px column runs on every tine): every band edge becomes a row of
    /// tall pointed arches, one per tine, as tall as the pull at the tines and 0.3 of that midway
    /// between them (a pull through the whole tray, as before, would shift the paint on each tine
    /// by over 3000 px, arches far taller than the tray).
    static var mk2Stripes: Scene {
        let centre = mk2StripesCentre
        // Band boundaries at y = 0, 180, ... 1440; the drop under them all (radius 40 000) last.
        let radii = (0...8).map { centre.y - mk2StripesBand * Float($0) }
        var markers: [Marker] = []
        for band in 0...8 {
            let outer = radii[band]
            let r = band < 8 ? (outer * outer - radii[band + 1] * radii[band + 1]).squareRoot() : outer
            markers.append(Marker(x: centre.x, y: centre.y, radius: r / Float(m0Canvas.shortSide), ink: band % 4 + 1, density: 1,
                                  time: 0.1 + 0.0001 * Double(band)))
        }
        let comb = stroke(id: 700, from: 2, duration: 1, tool: "comb") { s in SIMD2(mk2StripesPull.x, mk2StripesPull.from + Float(s) * mk2StripesPull.length) }
        var scene = Scene(name: "mk2-stripes", frameTimes: [m0End(comb) + 2], events: comb, markers: markers)
        scene.canvas = m0Canvas
        return scene
    }

    /// Six drops at one centre, #B8263A and #F1EEE6 in turn, each held 2 s and landing after the
    /// last has settled: each pushes all before it out into a ring, a bullseye.
    static var mk1Target: Scene {
        var events: [ScriptEvent] = []
        let centre = SIMD2<Float>(1280, 720)
        for index in 0..<6 {
            events += coloured(press(id: UInt64(index + 1), ink: 1, at: centre, from: Double(index) * 2.6, hold: 2),
                               index % 2 == 0 ? "#B8263A" : "#F1EEE6")
        }
        return m0Scene("mk1-target", events)
    }

    static let m0Canvas = GridSize(width: 2560, height: 1440)
    /// The stone pattern's five colours.
    public static let m0StoneColours = ["#B8263A", "#E8B62A", "#3050AA", "#F1EEE6", "#14325E"]
    /// Stone: drops, one landing every 0.15 s, each held 2.5 s (about 83 px across on this tray).
    public static let m0StoneDrops = 220
    static let m0StoneEvery = 0.15
    static let m0StoneHold = 2.5

    /// Ebru stone: drops all over the tray, at seeded random spots in the five colours, each new
    /// drop pushing those it lands in or beside into thin rings, until the tray is covered.
    static var m0StoneEvents: [ScriptEvent] {
        var seed: UInt64 = 0x0E6B_0570
        func random() -> Float {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(seed >> 40) / Float(1 << 24)
        }
        var events: [ScriptEvent] = []
        for index in 0..<m0StoneDrops {
            let point = SIMD2(-40 + 2640 * random(), -40 + 1520 * random())
            let colour = m0StoneColours[Int(random() * 5) % 5]
            events += coloured(press(id: UInt64(index + 1), ink: 1, at: point, from: Double(index) * m0StoneEvery,
                                     hold: m0StoneHold), colour)
        }
        return events
    }

    static func m0End(_ events: [ScriptEvent]) -> Double { events.map(\.time).max() ?? 0 }

    /// Gel-git: one continuous stylus pass, back and forth across the tray and down, rows 48 px
    /// apart from top to bottom, turning 400 px outside the canvas.
    static func m0GelGit(from start: Double) -> [ScriptEvent] {
        let rows = (0..<30).map { 24 + 48 * Float($0) }
        let left: Float = -400, right: Float = 2960
        // Corners of the zigzag; the path runs through them at one speed.
        var corners: [SIMD2<Float>] = []
        for (index, y) in rows.enumerated() {
            let forward = index % 2 == 0
            corners.append(SIMD2(forward ? left : right, y))
            corners.append(SIMD2(forward ? right : left, y))
        }
        var lengths: [Float] = [0]
        for index in 1..<corners.count { lengths.append(lengths[index - 1] + simd_distance(corners[index - 1], corners[index])) }
        let total = lengths.last!
        return stroke(id: 300, from: start, duration: 12) { s in
            let at = Float(s) * total
            let index = min(max((lengths.firstIndex { $0 >= at } ?? corners.count - 1), 1), corners.count - 1)
            let span = lengths[index] - lengths[index - 1]
            let t = span > 0 ? (at - lengths[index - 1]) / span : 0
            return corners[index - 1] + (corners[index] - corners[index - 1]) * t
        }
    }

    /// Nonpareil: one comb pass left to right across the middle (the comb's tines, 24 px apart,
    /// span the whole tray).
    static func m0Nonpareil(from start: Double) -> [ScriptEvent] {
        stroke(id: 400, from: start, duration: 4, tool: "comb") { s in SIMD2(Float(-600 + 3760 * s), 720) }
    }

    /// Bouquet: the stylus pulling small loops (about 140 px across, one every 160 px) along the
    /// middle row, left to right.
    static func m0Bouquet(from start: Double) -> [ScriptEvent] {
        let loops = 14.5, pitch: Float = 160, loop: Float = 70
        return stroke(id: 500, from: start, duration: 8) { s in
            let angle = Float(s * loops * 2 * Double.pi)
            return SIMD2(120 + pitch / (2 * .pi) * angle - loop * sin(angle), 720 - loop * cos(angle) + loop)
        }
    }

    /// The rake: one vertical pull down the whole tray along the middle, wall to wall.
    static func m0Rake(from start: Double) -> [ScriptEvent] {
        stroke(id: 600, from: start, duration: 3.5, tool: "comb") { s in SIMD2(1280, Float(-900 + 3240 * s)) }
    }

    static func m0Scene(_ name: String, _ events: [ScriptEvent]) -> Scene {
        var scene = Scene(name: name, frameTimes: [m0End(events) + 2], events: events)
        scene.canvas = m0Canvas
        return scene
    }

    static func m0Scene(named name: String) -> Scene? {
        let stone = m0StoneEvents
        let afterStone = m0End(stone) + 0.8
        let gelGit = stone + m0GelGit(from: afterStone)
        let nonpareil = gelGit + m0Nonpareil(from: m0End(gelGit) + 0.8)
        switch name {
        case "m0-stone": return m0Scene(name, stone)
        case "m0-gelgit": return m0Scene(name, gelGit)
        case "m0-nonpareil": return m0Scene(name, nonpareil)
        case "m0-bouquet": return m0Scene(name, nonpareil + m0Bouquet(from: m0End(nonpareil) + 0.8))
        case "m0-rake": return m0Scene(name, stone + m0Rake(from: afterStone))
        case "m0-sumi": return m0Sumi
        case "mk1-target": return mk1Target
        case "mk2-stripes": return mk2Stripes
        default: return nil
        }
    }

    /// Suminagashi: twelve drops at the centre, #14325E and clear water in turn, each held 3 s
    /// and landing inside the last, so they make twelve rings; then 6 s with nothing touched (the
    /// bath's own slow drift, a breath), then one gentle stylus curve, slow, through the rings.
    static var m0Sumi: Scene {
        var events: [ScriptEvent] = []
        let centre = SIMD2<Float>(1280, 720)
        var start = 0.0
        for index in 0..<12 {
            // The clear drops choose the clear ink as the studio does (its slot and its swatch,
            // step MK1); before, they kept the last colour picked and were dark too.
            let drop = press(id: UInt64(index + 1), ink: index % 2 == 0 ? 1 : 4, at: centre, from: start, hold: 3)
            events += coloured(drop, index % 2 == 0 ? "#14325E" : "#E3E3DE")
            start += 3.3
        }
        start += 6
        events += stroke(id: 700, from: start, duration: 5) { s in
            SIMD2(Float(820 + 920 * s), Float(720 + 160 * sin(Double.pi * s) - 80 * s))
        }
        var scene = Scene(name: "m0-sumi", frameTimes: [m0End(events) + 2], events: events)
        scene.canvas = m0Canvas
        return scene
    }
}
