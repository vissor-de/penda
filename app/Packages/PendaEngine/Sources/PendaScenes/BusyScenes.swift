import Foundation
import PendaEngine

/// Timing scenarios (step 3.61): what a frame costs while a material is at its busiest, played
/// headless and measured frame by frame (docs/04 Performance). Each is a scene plus the Brush
/// panel's settings over time and the second its 600 measured frames start; the 2 s before are
/// the warm-up. The timing suite measures them at High (one step and the final pass at 3024×1964
/// a frame, undo on, as the app runs).
public struct TimingScenario: Sendable {
    /// The material's name in the table ("ink in water" plays on water with its own inks).
    public var name: String
    public var materialID: String
    public var scene: Scene
    /// The Brush panel from each time on (size, water), applied before that step.
    public var brushes: [(time: Double, settings: BrushSettings)] = []
    /// The first measured frame's time, seconds; the warm-up runs the 2 s before.
    public var measureFrom: Double

    /// Frames measured, and the warm-up before them, in seconds.
    public static let measuredFrames = 600
    public static let warmUp = 2.0

    /// The time the measured frames end (600 frames of one step each at 120 Hz).
    public var measureEnd: Double { measureFrom + Double(Self.measuredFrames) * OffscreenSession.timeStep }

    /// The Brush panel at `time` (nil: as the scene player leaves it).
    public func brush(at time: Double) -> BrushSettings? {
        brushes.last { $0.time <= time + OffscreenSession.timeStep / 2 }?.settings
    }
}

extension Scene: @unchecked Sendable {}

public enum TimingScenarios {
    static var width: Float { Scenes.canvasWidth }
    static var height: Float { Scenes.canvasHeight }
    static var centre: SIMD2<Float> { SIMD2(width / 2, height / 2) }

    /// The twelve materials' busy scenarios, in the table's order.
    public static var busy: [TimingScenario] {
        [liquid("water", materialID: "water", inks: [1, 2, 3]),
         liquid("honey", materialID: "honey", inks: [1, 2, 3]),
         liquid("ink in water", materialID: "water", inks: [2, 3]),
         liquid("milk in tea", materialID: "milk-in-tea", inks: [1]),
         oil,
         marbling, suminagashi,
         paper("watercolour paper", materialID: "watercolour-paper", pencil: true),
         paper("rice paper", materialID: "rice-paper", pencil: true),
         paper("silk", materialID: "silk", pencil: false),
         paint("canvas", materialID: "canvas", knife: false),
         paint("linen", materialID: "linen", knife: false)]
    }

    /// The tools' scenarios kept from the earlier frame-budget tests (steps 3.18 to 3.55).
    public static var tools: [TimingScenario] {
        [toolOnPaper("mop over wet paper", tool: "brush:mop", speed: 3000, wet: true),
         toolOnPaper("pen", tool: "pen", speed: 2100, wet: false),
         toolOnPaper("pencil", tool: "pencil", speed: 2400, wet: false),
         blotting, deepWashDrying,
         paint("knife on canvas", materialID: "canvas", knife: true),
         marblingPull, marblingBurst, suminagashiDrift]
    }

    // MARK: - Paths

    /// A zigzag over the canvas: `legs` passes from side to side, moving down, as the stroke's
    /// time s goes 0...1 (a fast stroke covering the canvas).
    static func zigzag(legs: Double, margin: Float = 300) -> (Double) -> SIMD2<Float> {
        { s in
            let phase = s * legs
            let leg = floor(phase)
            let along = Float(phase - leg)
            let forward = Int(leg) % 2 == 0
            let x = margin + (width - 2 * margin) * (forward ? along : 1 - along)
            let y = margin + (height - 2 * margin) * Float(s)
            return SIMD2(x, y)
        }
    }

    /// The finger stirring across the middle: side to side every 4 s, with a slow wave up and down.
    static func stirPath(duration: Double) -> (Double) -> SIMD2<Float> {
        { s in
            let t = s * duration
            return SIMD2(width / 2 + 1100 * Float(sin(2 * .pi * t / 4)), height / 2 + 160 * Float(sin(2 * .pi * t / 1.3)))
        }
    }

    /// Dropper drops at `perSecond` from `start` to `end`, held 0.1 s, at points around the middle,
    /// cycling through `inks`.
    static func drops(from start: Double, to end: Double, perSecond: Double, inks: [Int], firstID: UInt64) -> [ScriptEvent] {
        var events: [ScriptEvent] = []
        var index = 0
        var time = start
        while time < end {
            let angle = Float(index) * 2.39996
            let radius = 250 + Float(index % 5) * 120
            let point = centre + SIMD2(radius * cos(angle), 0.6 * radius * sin(angle))
            events += Scenes.press(id: firstID + UInt64(index), ink: inks[index % inks.count], at: point, from: time, hold: 0.1)
            index += 1
            time = start + Double(index) / perSecond
        }
        return events
    }

    // MARK: - Busy scenarios

    /// Liquids: a continuous finger stir across the middle plus 3 drops a second; measured from
    /// 10 s in.
    static func liquid(_ name: String, materialID: String, inks: [Int]) -> TimingScenario {
        let end = 16.0
        var events = Scenes.stroke(id: 1, from: 0.5, duration: end - 0.5, path: stirPath(duration: end - 0.5))
        events += drops(from: 0.2, to: end, perSecond: 3, inks: inks, firstID: 100)
        var scene = Scene(name: "busy-\(materialID)", frameTimes: [10, 15], events: events)
        scene.materialID = materialID
        return TimingScenario(name: name, materialID: materialID, scene: scene, measureFrom: 10)
    }

    /// Oil on water: 12 drops on the water, then a continuous S-stir through them; from 10 s in.
    static var oil: TimingScenario {
        var markers: [Marker] = []
        for row in 0..<3 {
            for column in 0..<4 {
                let index = row * 4 + column
                let point = SIMD2(700 + 800 * Float(column), 500 + 580 * Float(row))
                let radius: Float = [40, 55, 70, 90][index % 4]
                markers.append(Marker(x: point.x, y: point.y, radius: radius / height, ink: index % 2 + 1, density: 1))
            }
        }
        let duration = 15.0
        let events = Scenes.stroke(id: 1, from: 1, duration: duration) { s in
            let t = s * duration
            return SIMD2(width / 2 + 1300 * Float(sin(2 * .pi * t / 6)), height / 2 + 450 * Float(sin(4 * .pi * t / 6)))
        }
        var scene = Scene(name: "busy-oil", frameTimes: [10, 15], events: events, markers: markers)
        scene.materialID = "oil-on-water"
        return TimingScenario(name: "oil on water", materialID: "oil-on-water", scene: scene, measureFrom: 10)
    }

    /// A burst of `count` drops from `start`, one every 0.05 s over the tray, cycling the palette.
    static func burst(count: Int, from start: Double, radius: ClosedRange<Float>, inks: Int) -> [Marker] {
        (0..<count).map { index in
            let angle = Float(index) * 2.39996
            let reach = 300 + Float(index % 7) * 180
            let point = centre + SIMD2(reach * cos(angle), 0.55 * reach * sin(angle))
            let size = radius.lowerBound + (radius.upperBound - radius.lowerBound) * Float(index % 5) / 4
            return Marker(x: point.x, y: point.y, radius: size / height, ink: index % inks + 1, density: 1,
                          time: start + 0.05 * Double(index))
        }
    }

    /// Marbling: the 3.44 scene (400 stones, gel-git, a rake pull), then a curved rake dragged
    /// down the whole tray from 12 s, and a burst of 20 drops as the measuring starts (14 s).
    static var marbling: TimingScenario {
        var scene = Scenes.marbling
        let rake = (start: 12.0, duration: 8.0)
        scene.events += Scenes.stroke(id: 300, from: rake.start, duration: rake.duration, tool: "comb") { s in
            SIMD2(1920 + 700 * Float(sin(2 * Double.pi * s)), -1100 + 4360 * Float(s))
        }
        scene.markers += burst(count: 20, from: 14, radius: 60...110, inks: 4)
        scene.name = "busy-marbling"
        scene.frameTimes = [14, 19]
        scene.materialID = "marbling"
        return TimingScenario(name: "marbling", materialID: "marbling", scene: scene, measureFrom: 14)
    }

    /// Suminagashi: the 3.55 scene (its rings and breath, inputs to 30 s), then the stylus drawn in
    /// slow loops through the rings from 31 s, and a burst of 20 drops as the measuring starts (33 s).
    static var suminagashi: TimingScenario {
        var scene = Scenes.suminagashi
        let duration = 8.0
        scene.events += Scenes.stroke(id: 900, from: 31, duration: duration, tool: "finger") { s in
            let t = s * duration
            return centre + SIMD2(900 * Float(sin(2 * .pi * t / 5)), 450 * Float(sin(2 * .pi * t / 2.5)))
        }
        scene.markers += burst(count: 20, from: 33, radius: 50...90, inks: 2).map { marker in
            var marker = marker
            marker.ink = marker.ink == 1 ? 1 : 4
            return marker
        }
        scene.name = "busy-suminagashi"
        scene.frameTimes = [33, 38]
        scene.materialID = "suminagashi"
        return TimingScenario(name: "suminagashi", materialID: "suminagashi", scene: scene, measureFrom: 33)
    }

    /// Papers: pencil (watercolour and rice paper) and pen lines across the canvas (0 to 6 s), a
    /// wet wash over the whole canvas at 7.5 s, then a fast round brush stroke (3000 px/s)
    /// zigzagging over it from 8 s; from 10 s in.
    static func paper(_ name: String, materialID: String, pencil: Bool) -> TimingScenario {
        var events: [ScriptEvent] = []
        var id: UInt64 = 1
        for row in 0..<4 {
            let y = 300 + 450 * Float(row)
            let start = 0.2 + 1.4 * Double(row)
            if pencil {
                events += Scenes.stroke(id: id, from: start, duration: 0.6, tool: "pencil") { s in
                    SIMD2(300 + 3240 * Float(s), y + 80 * Float(s))
                }
                id += 1
            }
            events += Scenes.stroke(id: id, from: start + 0.7, duration: 0.6, tool: "pen") { s in
                SIMD2(300 + 3240 * Float(s), y + 200 + 60 * Float(s))
            }
            id += 1
        }
        let strokeStart = 8.0, strokeSeconds = 7.5
        events += Scenes.brushStroke(id: 50, from: strokeStart, type: .round, ink: 2, length: 3000 * Float(strokeSeconds),
                                     speed: 3000, path: zigzag(legs: (3000 * strokeSeconds / 3300).rounded()))
        var scene = Scene(name: "busy-\(materialID)", frameTimes: [10, 15], events: events)
        scene.washes = [(time: 7.5, centre: centre, radius: 2400, water: 0.2, ink: 1, pigment: 0.8)]
        scene.materialID = materialID
        return TimingScenario(name: name, materialID: materialID, scene: scene, measureFrom: 10)
    }

    /// Canvas and linen: the left half covered in wet paint (wide flat strokes, 0 to 7.5 s), then a
    /// fast flat stroke (3000 px/s; the clean palette knife for `knife`) zigzagging over the whole
    /// canvas from 8 s, through the wet paint and over bare canvas; from 10 s in.
    static func paint(_ name: String, materialID: String, knife: Bool) -> TimingScenario {
        var events: [ScriptEvent] = []
        let columns = 9
        for column in 0..<columns {
            let x = 110 + 215 * Float(column)
            events += Scenes.brushStroke(id: UInt64(column + 1), from: 0.2 + 0.8 * Double(column), type: .flat,
                                         ink: column % 2 + 1, length: 2000, speed: 3000) { s in
                SIMD2(x, 80 + 2000 * Float(s))
            }
        }
        let strokeStart = 8.0, strokeSeconds = 7.5
        events += Scenes.brushStroke(id: 50, from: strokeStart, type: knife ? .knife : .flat, ink: 3, clean: knife,
                                     length: 3000 * Float(strokeSeconds), speed: 3000,
                                     path: zigzag(legs: (3000 * strokeSeconds / 3300).rounded()))
        var scene = Scene(name: "busy-\(materialID)\(knife ? "-knife" : "")", frameTimes: [10, 15], events: events)
        scene.materialID = materialID
        var wide = BrushSettings.defaults(for: .flat)
        wide.size = 240
        return TimingScenario(name: name, materialID: materialID, scene: scene,
                              brushes: [(0, wide), (strokeStart - 0.2, BrushSettings.defaults(for: knife ? .knife : .flat))],
                              measureFrom: 10)
    }

    // MARK: - Tool scenarios

    /// A fast stroke of `tool` zigzagging over watercolour paper from 1 s (over a wet wash over a
    /// third of the canvas when `wet`); from 3 s in.
    static func toolOnPaper(_ name: String, tool: String, speed: Float, wet: Bool) -> TimingScenario {
        let seconds = 7.5
        // Legs of about 3240 px, so the stroke keeps `speed`.
        let path = zigzag(legs: (Double(speed) * seconds / 3300).rounded())
        let events = tool.hasPrefix("brush")
            ? Scenes.brushStroke(id: 1, from: 1, type: .mop, ink: 1, length: speed * Float(seconds), speed: speed, path: path)
            : Scenes.stroke(id: 1, from: 1, duration: seconds, tool: tool, ink: 1, path: path)
        var scene = Scene(name: "tool-\(name)", frameTimes: [3, 8], events: events)
        if wet {
            scene.washes = [(time: 0, centre: centre, radius: 700, water: 0.2, ink: 1, pigment: 0.8)]
        }
        scene.materialID = "watercolour-paper"
        return TimingScenario(name: name, materialID: "watercolour-paper", scene: scene, measureFrom: 3)
    }

    /// Blotting: the blot scene's three wet washes, the blotter pressed on each in turn, again and
    /// again (0.4 s each) from 1 s; from 3 s in.
    static var blotting: TimingScenario {
        var events: [ScriptEvent] = []
        for index in 0..<20 {
            let centre = Scenes.blotWashes[index % 3]
            events += Scenes.hold(id: UInt64(index + 1), tool: "blot", at: centre, from: 1 + 0.4 * Double(index), hold: 0.35)
        }
        var scene = Scene(name: "tool-blotting", frameTimes: [3, 8], events: events)
        scene.washes = Scenes.blotWashes.enumerated().map { index, centre in
            (time: 0, centre: centre, radius: Scenes.blotWashRadius, water: Scenes.blotWashWater, ink: Scenes.blotWashInks[index],
             pigment: Scenes.blotWashPigment)
        }
        scene.materialID = "watercolour-paper"
        return TimingScenario(name: "blotting", materialID: "watercolour-paper", scene: scene, measureFrom: 3)
    }

    /// A deep wash (0.2) over the whole canvas left to dry, its fronts moving; from 2 s in.
    static var deepWashDrying: TimingScenario {
        var scene = Scene(name: "tool-deep-wash", frameTimes: [2, 7])
        scene.washes = [(time: 0, centre: centre, radius: 2400, water: 0.2, ink: 1, pigment: 3)]
        scene.materialID = "watercolour-paper"
        return TimingScenario(name: "deep wash drying", materialID: "watercolour-paper", scene: scene, measureFrom: 2)
    }

    /// Marbling: the 3.44 scene, then a straight rake pull down the whole tray from 12 s; from 14 s.
    static var marblingPull: TimingScenario {
        var scene = Scenes.marbling
        scene.events += Scenes.stroke(id: 300, from: 12, duration: 8, tool: "comb") { s in
            SIMD2(1500, -1100 + 4360 * Float(s))
        }
        scene.name = "tool-marbling-pull"
        scene.materialID = "marbling"
        return TimingScenario(name: "marbling rake pull", materialID: "marbling", scene: scene, measureFrom: 14)
    }

    /// Marbling: the 3.44 scene, then a burst of 40 large drops spreading together at 14 s.
    static var marblingBurst: TimingScenario {
        var scene = Scenes.marbling
        scene.markers += burst(count: 40, from: 14, radius: 90...140, inks: 4).map { marker in
            var marker = marker
            marker.time = 14
            return marker
        }
        scene.name = "tool-marbling-burst"
        scene.materialID = "marbling"
        return TimingScenario(name: "marbling 40 drops", materialID: "marbling", scene: scene, measureFrom: 14)
    }

    // MARK: - Step L1

    /// Step L1's cases missing from the lists above, on the same protocol (default canvas, High, a
    /// 2 s warm-up, 600 frames).
    public static var l1: [TimingScenario] {
        [milkScatter, marblingStoneComb, marblingStylus, suminagashiRings]
    }

    /// Milk in tea: the liquids' busy scenario with its drops in the free-colour scatter palette
    /// (as "water carried 4 scatter slots"); from 10 s in.
    static var milkScatter: TimingScenario {
        var scenario = liquid("milk in tea 4 scatter slots", materialID: "milk-in-tea", inks: [1])
        let colours = ["#3050AA", "#FBF8F1", "#B8263A", "#FDF5E9", "#E8B62A", "#F4E3C1", "#2E9E5B", "#E8F0F7",
                       "#5B2A86", "#D98A2B", "#14325E", "#8FC1B5"]
        let stir = scenario.scene.events.filter { $0.id == 1 }
        let drops = scenario.scene.events.filter { $0.id >= 100 }.map { event in
            var event = event
            event.colour = colours[Int(event.id - 100) % colours.count]
            return event
        }
        scenario.scene.events = stir + drops
        scenario.scene.name = "colour-milk-in-tea"
        return scenario
    }

    /// Marbling: m0-stone (220 drops, laid on the 2560 × 1440 review tray, here scaled 1.5× onto
    /// the default canvas), then a comb dragged down the whole tray in a slow S from 1 s after the
    /// last drop; from 2 s into the drag.
    static var marblingStoneComb: TimingScenario {
        let stone = (Scenes.scene(named: "m0-stone")?.events ?? []).filter { $0.tool == "dropper" }.map { event in
            var event = event
            event.x *= 1.5
            event.y *= 1.5
            return event
        }
        let start = (stone.map(\.time).max() ?? 0) + 1
        var events = stone
        events += Scenes.stroke(id: 300, from: start, duration: 8, tool: "comb") { s in
            SIMD2(1920 + 700 * Float(sin(2 * Double.pi * s)), -1100 + 4360 * Float(s))
        }
        var scene = Scene(name: "l1-marbling-stone-comb", frameTimes: [start + 2, start + 7], events: events)
        scene.materialID = "marbling"
        return TimingScenario(name: "marbling comb after m0-stone", materialID: "marbling", scene: scene, measureFrom: start + 2)
    }

    /// Marbling: the 3.44 scene, then the stylus dragged in a fast zigzag over the tray from 12 s
    /// (3000 px/s); from 14 s in.
    static var marblingStylus: TimingScenario {
        var scene = Scenes.marbling
        let seconds = 7.5
        scene.events += Scenes.stroke(id: 300, from: 12, duration: seconds, tool: "finger", ink: 1,
                                      path: zigzag(legs: (3000 * seconds / 3300).rounded()))
        scene.events.sort { $0.time < $1.time }
        scene.name = "l1-marbling-stylus"
        scene.frameTimes = [14, 19]
        scene.materialID = "marbling"
        return TimingScenario(name: "marbling stylus drag", materialID: "marbling", scene: scene, measureFrom: 14)
    }

    /// Suminagashi: the 3.55 scene while its drops land at one point, one every 0.3 s (the rings
    /// they push out); from 3 s in (to 8 s).
    static var suminagashiRings: TimingScenario {
        var scene = Scenes.suminagashi
        scene.name = "l1-suminagashi-rings"
        scene.frameTimes = [3, 8]
        scene.materialID = "suminagashi"
        return TimingScenario(name: "suminagashi ring drops", materialID: "suminagashi", scene: scene, measureFrom: 3)
    }

    /// Suminagashi: the 3.55 scene, the tray drifting in its four swirls after its inputs (32 s).
    static var suminagashiDrift: TimingScenario {
        var scene = Scenes.suminagashi
        scene.materialID = "suminagashi"
        return TimingScenario(name: "suminagashi drift", materialID: "suminagashi", scene: scene, measureFrom: 32)
    }
}
