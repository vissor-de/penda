import Foundation
import PendaEngine
import simd

// MARK: - Step S0: silk previews for review

extension Scenes {
    /// Step S0's silk previews, 2560 × 1440, on silk: dye painted with the brush on stretched silk,
    /// held by resist (gutta) lines.
    public static let s0Names = ["s0-resist-flowers", "s0-wet-blend", "s0-salt-like", "s0-lines", "s0-dry"]

    static let s0FlowerCentres: [SIMD2<Float>] = [SIMD2(560, 600), SIMD2(1280, 560), SIMD2(2000, 620)]
    static let s0FlowerColours = ["#B8263A", "#E8B62A", "#5B2A86"]
    static let s0Petals = 5
    static let s0PetalRadius: Float = 250
    static let s0HeartRadius: Float = 60
    static let s0Leaf = (centre: SIMD2<Float>(1280, 1150), half: SIMD2<Float>(290, 105))
    /// Seconds the dye is left to wick before the next colour.
    static let s0Wick = 2.5

    /// The outline of a five-petalled flower: its radius at `angle`, deepest between the petals.
    static func s0FlowerRadius(_ angle: Float) -> Float {
        s0PetalRadius * (0.45 + 0.55 * abs(cos(Float(s0Petals) / 2 * angle)))
    }

    /// A resist line along `path`, at 1200 px/s, from `start`; returns its end time.
    static func s0Resist(id: UInt64, from start: Double, length: Float, into events: inout [ScriptEvent],
                         path: @escaping (Double) -> SIMD2<Float>) -> Double {
        let duration = Double(max(length / 1200, 0.15))
        events += stroke(id: id, from: start, duration: duration, tool: "resist", path: path)
        return start + duration + 0.1
    }

    /// A dye brush stroke along `path` (`length` px at 600 px/s): `type`, `size`, `colour`.
    static func s0Dye(id: UInt64, from start: Double, type: BrushType = .round, size: Float, colour: String, length: Float,
                      into events: inout [ScriptEvent], path: @escaping (Double) -> SIMD2<Float>) -> Double {
        let stroke = brushStroke(id: id, from: start, type: type, ink: 1, length: length, speed: p1Speed, path: path)
        events += p1Brush(stroke, colour: colour, size: size)
        return start + Double(length / p1Speed) + 0.1
    }

    static func s0Scene(_ name: String, _ events: [ScriptEvent], drying: [(time: Double, box: SIMD4<Float>)] = [],
                        after: Double = 2) -> Scene {
        let last = events.map(\.time).max() ?? 0
        var scene = Scene(name: name, frameTimes: [last + after], events: events)
        scene.canvas = GridSize(width: 2560, height: 1440)
        scene.paperDrying = drying
        scene.brushSize = 120
        return scene
    }

    /// Three five-petalled flowers and a leaf drawn in resist: each flower's outline, a heart circle
    /// and a line from the heart to each dip between petals, so every petal is closed; the leaf's
    /// outline and midrib. Each petal is filled with a short dye stroke in its flower's colour
    /// (#B8263A, #E8B62A, #5B2A86), the leaf's halves in #2E9E5B; the dye wicks to the lines.
    /// Silk holds four colours at once, so the canvas is dried before the #8FC1B5 background is
    /// painted round the shapes. Frame `after` s after the last event: 2, or 60 for s0-dry.
    static func s0ResistFlowers(name: String, after: Double) -> Scene {
        var events: [ScriptEvent] = []
        var time = 0.0
        var id: UInt64 = 100
        let tau = 2 * Float.pi
        for centre in s0FlowerCentres {
            time = s0Resist(id: id, from: time, length: 2 * .pi * s0PetalRadius, into: &events) { s in
                let angle = Float(s) * tau * 1.03
                return centre + s0FlowerRadius(angle) * SIMD2(cos(angle), sin(angle))
            }
            id += 1
            time = s0Resist(id: id, from: time, length: 2 * .pi * s0HeartRadius, into: &events) { s in
                let angle = Float(s) * tau * 1.05
                return centre + s0HeartRadius * SIMD2(cos(angle), sin(angle))
            }
            id += 1
            for petal in 0..<s0Petals {
                // The dips between petals: |cos(2.5 angle)| is 0 there.
                let dip = Float.pi / Float(s0Petals) * (2 * Float(petal) + 1)
                let direction = SIMD2(cos(dip), sin(dip))
                let inner = s0HeartRadius * 0.9, outer = s0FlowerRadius(dip) * 1.08
                time = s0Resist(id: id, from: time, length: outer - inner, into: &events) { s in
                    centre + direction * (inner + (outer - inner) * Float(s))
                }
                id += 1
            }
        }
        let leaf = s0Leaf
        time = s0Resist(id: id, from: time, length: 1500, into: &events) { s in
            // A pointed leaf: the curve y = ±half.y · sin(π u) over u 0...1, top then bottom.
            let u = Float(s) * 2.06
            let along = u <= 1 ? u : 2 - min(u, 2)
            let side: Float = u <= 1 ? -1 : 1
            return leaf.centre + SIMD2(-leaf.half.x + 2 * leaf.half.x * along, side * leaf.half.y * sin(.pi * along))
        }
        id += 1
        time = s0Resist(id: id, from: time, length: 2 * leaf.half.x, into: &events) { s in
            leaf.centre + SIMD2(-leaf.half.x * 1.02 + 2.04 * leaf.half.x * Float(s), 0)
        }
        time += 0.3

        var stroke: UInt64 = 1
        for (centre, colour) in zip(s0FlowerCentres, s0FlowerColours) {
            for petal in 0..<s0Petals {
                let middle = 2 * Float.pi * Float(petal) / Float(s0Petals)
                let direction = SIMD2(cos(middle), sin(middle))
                let from = centre + direction * (s0HeartRadius + 50), to = centre + direction * (s0PetalRadius - 70)
                time = s0Dye(id: stroke, from: time, size: 80, colour: colour, length: distance(from, to), into: &events) { s in
                    from + (to - from) * Float(s)
                }
                stroke += 1
            }
        }
        for side in [Float(-1), 1] {
            let from = leaf.centre + SIMD2(-leaf.half.x * 0.6, side * leaf.half.y * 0.45)
            let to = leaf.centre + SIMD2(leaf.half.x * 0.6, side * leaf.half.y * 0.45)
            time = s0Dye(id: stroke, from: time, size: 70, colour: "#2E9E5B", length: distance(from, to), into: &events) { s in
                from + (to - from) * Float(s)
            }
            stroke += 1
        }
        time += s0Wick
        let dry = time
        time += 0.3
        // The background, round the shapes: bands top and bottom, and down the gaps between them.
        let background: [(SIMD2<Float>, SIMD2<Float>)] = [
            (SIMD2(80, 110), SIMD2(2480, 110)), (SIMD2(2480, 1350), SIMD2(80, 1350)),
            (SIMD2(130, 200), SIMD2(130, 1260)), (SIMD2(920, 200), SIMD2(920, 1260)),
            (SIMD2(1640, 200), SIMD2(1640, 1260)), (SIMD2(2430, 200), SIMD2(2430, 1260)),
            (SIMD2(200, 1000), SIMD2(860, 1000)), (SIMD2(1700, 1000), SIMD2(2380, 1000)),
        ]
        for (from, to) in background {
            time = s0Dye(id: stroke, from: time, size: 140, colour: "#8FC1B5", length: distance(from, to), into: &events) { s in
                from + (to - from) * Float(s)
            }
            stroke += 1
        }
        var drying: [(time: Double, box: SIMD4<Float>)] = [(dry, SIMD4(0, 0, 2560, 1440))]
        if after > 2 {
            // s0-dry: left to dry, and the whole canvas aged dry 2 s before its frame, so nothing
            // there is still wet however slowly silk dries.
            let last = events.map(\.time).max() ?? 0
            drying.append((last + after - 2, SIMD4(0, 0, 2560, 1440)))
        }
        return s0Scene(name, events, drying: drying, after: after)
    }

    /// A large wet #3050AA area (five overlapping rows), then while it is wet #8FC1B5 and #F1EEE6
    /// touched in with short strokes: silk's fast wicking blends them. Frame 2 s after.
    static var s0WetBlend: Scene {
        var events: [ScriptEvent] = []
        var time = 0.0
        for row in 0..<5 {
            let y: Float = 300 + 210 * Float(row)
            let left = SIMD2<Float>(360, y), right = SIMD2<Float>(2200, y)
            let (from, to) = row.isMultiple(of: 2) ? (left, right) : (right, left)
            time = s0Dye(id: UInt64(row + 1), from: time, size: 220, colour: "#3050AA", length: distance(from, to),
                         into: &events) { s in from + (to - from) * Float(s) }
        }
        let touches: [(SIMD2<Float>, SIMD2<Float>, String)] = [
            (SIMD2(600, 420), SIMD2(900, 560), "#8FC1B5"), (SIMD2(1500, 380), SIMD2(1800, 300), "#8FC1B5"),
            (SIMD2(1100, 900), SIMD2(1400, 1020), "#8FC1B5"), (SIMD2(1000, 600), SIMD2(1200, 520), "#F1EEE6"),
            (SIMD2(1850, 820), SIMD2(2050, 960), "#F1EEE6"), (SIMD2(500, 1000), SIMD2(700, 920), "#F1EEE6"),
        ]
        for (index, touch) in touches.enumerated() {
            time = s0Dye(id: UInt64(20 + index), from: time, size: 120, colour: touch.2, length: distance(touch.0, touch.1),
                         into: &events) { s in touch.0 + (touch.1 - touch.0) * Float(s) }
        }
        return s0Scene("s0-wet-blend", events)
    }

    /// A #5B2A86 area (four rows); 1.5 s later, as it dries, 36 small drops of clear water (the
    /// dropper, ink 0, each held 0.05 s) in a loose grid: each pushes the drying dye outward into a
    /// pale starburst, the texture silk painters get from salt. Frame 2 s after the last drop.
    static var s0SaltLike: Scene {
        var events: [ScriptEvent] = []
        var time = 0.0
        for row in 0..<4 {
            let y: Float = 360 + 240 * Float(row)
            let left = SIMD2<Float>(420, y), right = SIMD2<Float>(2140, y)
            let (from, to) = row.isMultiple(of: 2) ? (left, right) : (right, left)
            time = s0Dye(id: UInt64(row + 1), from: time, size: 240, colour: "#5B2A86", length: distance(from, to),
                         into: &events) { s in from + (to - from) * Float(s) }
        }
        time += 1.5
        var drop: UInt64 = 40
        for row in 0..<4 {
            for column in 0..<9 {
                // A fixed scatter, so the grid does not read as one.
                let jitter = SIMD2<Float>(Float((column * 37 + row * 61) % 70) - 35, Float((column * 53 + row * 29) % 70) - 35)
                let point = SIMD2<Float>(560 + 180 * Float(column), 400 + 220 * Float(row)) + jitter
                events += press(id: drop, ink: 0, at: point, from: time, hold: 0.05)
                drop += 1
                time += 0.12
            }
        }
        return s0Scene("s0-salt-like", events)
    }

    /// On dry silk, thin lines in #14325E: three with the rigger (size 12) and three with the
    /// round (size 24), straight and gently curved, to show how far the dye bleeds along the weave.
    static var s0Lines: Scene {
        var events: [ScriptEvent] = []
        var time = 0.0
        for index in 0..<6 {
            let rigger = index < 3
            let y: Float = 220 + 200 * Float(index)
            let from = SIMD2<Float>(300, y), to = SIMD2<Float>(2260, y + 60)
            let curve = Float(index % 3) * 40
            time = s0Dye(id: UInt64(index + 1), from: time, type: rigger ? .rigger : .round, size: rigger ? 12 : 24,
                         colour: "#14325E", length: distance(from, to), into: &events) { s in
                let t = Float(s)
                return from + (to - from) * t + SIMD2(0, curve * sin(t * 2 * .pi))
            }
            time += 0.2
        }
        return s0Scene("s0-lines", events)
    }
}
