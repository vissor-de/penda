import Foundation
import simd
import PendaEngine

/// Step SA1: a showcase scene file (docs/showcase/scenes/*.json, the author's format), played on
/// the real engine.
///
/// x and y are fractions of the canvas width and height (a little outside is allowed, the canvas
/// clips it); r and width are fractions of the canvas height. Drops land at `t`; a drop with
/// `hold` is the dropper held that long, one with `push` gets a kick (canvas heights per second).
/// Strokes are tools moved along `points` ([t, x, y]).
///
/// Seed 0 plays the file exactly. The engine is deterministic, so every other seed moves each drop
/// and stroke a little (`ShowcaseScript.jitter`) to show how the scene varies.
public struct ShowcaseScript: Decodable {
    public var name: String
    public var material: String
    public var base: String?
    public var seconds: Double
    public var moments: [Double]
    public var seeds: Int
    public var drops: [Drop]
    public var strokes: [Stroke]
    public var tuning: [String: TuningValue]?

    public struct Drop: Decodable {
        public var t: Double
        public var x: Float
        public var y: Float
        public var r: Float
        public var colour: String
        public var hold: Double?
        public var push: [Float]?
    }

    public struct Stroke: Decodable {
        public var tool: String
        public var colour: String?
        public var width: Float?
        public var load: Load?
        public var points: [[Double]]
        public var spacing: Float?
        public var direction: String?
        public var amplitude: Float?
        public var wavelength: Float?
        public var release: String?
    }

    /// "full", "impasto" or an amount 0...1.
    public enum Load: Decodable, Equatable {
        case full, impasto
        case amount(Float)

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Float.self) {
                self = .amount(min(max(number, 0), 1))
            } else {
                let word = try container.decode(String.self)
                switch word {
                case "full": self = .full
                case "impasto": self = .impasto
                default: throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown load \(word)")
                }
            }
        }

        public var pigment: Float {
            switch self {
            case .full, .impasto: 1
            case let .amount(amount): amount
            }
        }
    }

    /// A tuning value: a number goes onto the material field of that name; words are notes.
    public enum TuningValue: Decodable, Equatable {
        case number(Double)
        case words(String)

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Double.self) { self = .number(number) } else {
                self = .words(try container.decode(String.self))
            }
        }
    }

    public enum ScriptError: Error, CustomStringConvertible {
        case unknownMaterial(String)
        case unknownTool(String)
        case colour(String)
        case notOn(tool: String, material: String)

        public var description: String {
            switch self {
            case let .unknownMaterial(id): "Unknown material \(id)"
            case let .unknownTool(tool): "Unknown tool \(tool)"
            case let .colour(hex): "Bad colour \(hex)"
            case let .notOn(tool, material): "The \(tool) does not work on \(material)"
            }
        }
    }

    public static func load(_ url: URL) throws -> ShowcaseScript {
        try JSONDecoder().decode(ShowcaseScript.self, from: Data(contentsOf: url))
    }

    /// The tools a file may name.
    public static let tools: Set<String> = ["finger", "breath", "stylus", "flat-brush", "round-brush", "palette-knife",
                                            "brush-in-water", "pour", "rake", "comb", "wave-comb"]

    /// How far a seed other than 0 moves things: drops and strokes by up to this share of the canvas
    /// height, drop radii by up to 6%, times by up to 0.04 s.
    public static let jitter: Float = 0.004

    /// The material, with the file's numeric tuning (unknown names and words are left out and
    /// listed in `notes`).
    public func material(in library: MaterialLibrary) throws -> (params: MaterialParams, notes: [String]) {
        guard library.materials.contains(where: { $0.id == material }) else { throw ScriptError.unknownMaterial(material) }
        var params = library.material(id: material).params
        var notes: [String] = []
        for (key, value) in (tuning ?? [:]).sorted(by: { $0.key < $1.key }) {
            switch (key, value) {
            case let ("inkFade", .number(number)): params.inkFade = Float(number)
            case let ("gravityScale", .number(number)): params.gravityScale = Float(number)
            case let ("viscosity", .number(number)): params.viscosity = Float(number)
            case let ("vorticity", .number(number)): params.vorticity = Float(number)
            case let ("driftStrength", .number(number)): params.driftStrength = Float(number)
            case ("note", _): break
            case let (_, .words(words)): notes.append("\(key) \"\(words)\" has no engine setting; left as the material's")
            case (_, .number): notes.append("\(key) has no engine setting; left as the material's")
            }
        }
        return (params, notes)
    }

    // MARK: - Playing

    /// One thing done at a time: before the step whose input reaches it.
    struct Action {
        var time: Double
        var order: Int
        var run: (OffscreenSession) throws -> Void
    }

    /// The file turned into the engine's input for `seed` on a canvas of `canvas`: contact events,
    /// and actions (drops placed, colours and brushes picked, marbling pulls) at their times.
    func plan(seed: Int, canvas: GridSize) throws -> (events: [ScriptEvent], actions: [Action]) {
        let width = Float(canvas.width), height = Float(canvas.height)
        var random = Jitter(seed: UInt64(seed))
        let amount: Float = seed == 0 ? 0 : 1
        func shift() -> SIMD2<Float> { SIMD2(random.signed(), random.signed()) * Self.jitter * height * amount }
        func when() -> Double { Double(random.signed() * 0.04 * amount) }
        func point(_ x: Float, _ y: Float) -> SIMD2<Float> { SIMD2(x * width, y * height) }

        var events: [ScriptEvent] = []
        var actions: [Action] = []
        var id: UInt64 = 1
        var order = 0
        func act(_ time: Double, _ run: @escaping (OffscreenSession) throws -> Void) {
            actions.append(Action(time: time, order: order, run: run))
            order += 1
        }
        let marbling = self.material == "marbling" || self.material == "suminagashi"

        func colour(_ hex: String, on session: OffscreenSession) throws -> PaintColour {
            guard let colour = PaintColour(hexString: hex, materialID: session.materialID) else { throw ScriptError.colour(hex) }
            return colour
        }

        // Drops.
        for drop in drops {
            let offset = shift(), dt = when()
            let scale = 1 + 0.06 * random.signed() * amount
            let centre = point(drop.x, drop.y) + offset
            let radius = drop.r * height * scale
            let time = max(drop.t + dt, 0.001)
            if let hold = drop.hold, !marbling, self.material != "oil-on-water" {
                // A held dropper: the drop grows while it is held; its size is the material's drop size.
                let hex = drop.colour
                let press = time
                act(press) { session in
                    var params = session.material
                    params.dropSize = radius / height
                    session.setMaterial(params)
                    let picked = try colour(hex, on: session)
                    if picked != session.paintColour { session.setPaintColour(picked) }
                }
                let dropID = id
                id += 1
                var event = ScriptEvent(time: press, kind: .press, id: dropID, tool: "dropper", ink: 1,
                                        x: centre.x, y: centre.y, velocityX: 0, velocityY: 0)
                events.append(event)
                event.kind = .move
                event.time = press + hold / 2
                events.append(event)
                event.kind = .release
                event.time = press + hold
                events.append(event)
                event.kind = .end
                event.time = press + hold + 0.05
                events.append(event)
                if let push = drop.push, push.count == 2 {
                    appendKick(at: centre, radius: radius, velocity: SIMD2(push[0], push[1]) * height, time: press + hold,
                               id: &id, events: &events, act: act)
                }
            } else {
                let hex = drop.colour
                act(time) { session in
                    if hex == "clear" {
                        try Self.placeClearDrop(at: centre, radius: radius, on: session)
                    } else {
                        // Step FX1: on marbling a file's drop lands at its full size (see addDrop).
                        try session.placeDrop(at: centre, radius: radius, colour: colour(hex, on: session), landed: marbling)
                    }
                }
                if let push = drop.push, push.count == 2 {
                    appendKick(at: centre, radius: radius, velocity: SIMD2(push[0], push[1]) * height, time: time,
                               id: &id, events: &events, act: act)
                }
            }
        }

        // Strokes.
        for stroke in strokes {
            guard Self.tools.contains(stroke.tool) else { throw ScriptError.unknownTool(stroke.tool) }
            let offset = shift(), dt = when()
            let samples = stroke.points.compactMap { values -> (time: Double, point: SIMD2<Float>)? in
                guard values.count == 3 else { return nil }
                return (max(values[0] + dt, 0.001), point(Float(values[1]), Float(values[2])) + offset)
            }
            guard samples.count >= 2, let start = samples.first?.time else { continue }
            switch stroke.tool {
            case "rake", "comb", "wave-comb":
                guard marbling else { throw ScriptError.notOn(tool: stroke.tool, material: self.material) }
                var path = samples.map(\.point)
                if stroke.tool == "wave-comb" {
                    path = Self.wave(along: path, amplitude: (stroke.amplitude ?? 0.02) * height,
                                     wavelength: (stroke.wavelength ?? 0.08) * height)
                }
                let spacing = (stroke.spacing ?? 0.05) * height
                act(start) { session in session.marbling?.addPath(path, comb: true, spacing: spacing, alternate: false) }
                continue
            default:
                break
            }
            let tool: String
            switch stroke.tool {
            case "finger", "breath", "stylus": tool = "finger"
            case "flat-brush": tool = stroke.load == .impasto ? "brush:flat:dry" : "brush:flat"
            case "round-brush": tool = stroke.load == .impasto ? "brush:round:dry" : "brush:round"
            case "palette-knife": tool = "brush:knife"
            case "brush-in-water": tool = "brush:round"
            case "pour": tool = "dropper"
            default: throw ScriptError.unknownTool(stroke.tool)
            }
            let strokeWidth = stroke.width.map { $0 * height }
            let hex = stroke.colour
            let pigment = stroke.load?.pigment ?? 1
            act(start) { session in
                if tool == "finger", let strokeWidth {
                    var params = session.material
                    params.stirRadius = strokeWidth / 2 / height
                    session.setMaterial(params)
                }
                if tool == "dropper", let strokeWidth {
                    var params = session.material
                    params.dropSize = strokeWidth / 2 / height
                    session.setMaterial(params)
                }
                // A brush of colour "clear" is a clean wet brush: water and no pigment.
                if let hex, hex != "clear", tool != "finger" {
                    let picked = try colour(hex, on: session)
                    if picked != session.paintColour { session.setPaintColour(picked) }
                }
                if tool.hasPrefix("brush") {
                    let type: BrushType = tool.hasPrefix("brush:flat") ? .flat : tool == "brush:knife" ? .knife : .round
                    session.brush.type = type
                    if let strokeWidth { session.brush.size = strokeWidth }
                    session.brush.pigment = hex == "clear" ? 0 : pigment
                    session.brush.water = tool.hasSuffix(":dry") ? BrushSettings.dryWater : BrushSettings.defaults(for: type).water
                    session.brush.wetOnWet = false
                    session.brush.onEdge = false
                }
            }
            let strokeID = id
            id += 1
            for (index, sample) in samples.enumerated() {
                let before = samples[max(index - 1, 0)], after = samples[min(index + 1, samples.count - 1)]
                let span = max(after.time - before.time, 1e-3)
                let velocity = (after.point - before.point) / Float(span)
                events.append(ScriptEvent(time: sample.time, kind: index == 0 ? .press : .move, id: strokeID, tool: tool, ink: 1,
                                          x: sample.point.x, y: sample.point.y, velocityX: velocity.x, velocityY: velocity.y))
            }
            // Lifted still, or (release "while-moving") lifted on the move.
            var last = events[events.count - 1]
            let moving = stroke.release == "while-moving"
            last.time += 1 / Scenes.sampleRate
            last.kind = .release
            if moving, samples.count >= 2 {
                let a = samples[samples.count - 2], b = samples[samples.count - 1]
                let velocity = (b.point - a.point) / Float(max(b.time - a.time, 1e-3))
                last.x += velocity.x / Float(Scenes.sampleRate)
                last.y += velocity.y / Float(Scenes.sampleRate)
                last.velocityX = velocity.x
                last.velocityY = velocity.y
            } else {
                last.velocityX = 0
                last.velocityY = 0
            }
            events.append(last)
            last.time += 0.05
            last.kind = .end
            events.append(last)
        }
        return (events, actions)
    }

    /// A push: the water under a drop kicked to `velocity` (canvas px per second), as a finger of
    /// the drop's radius moving with it for 0.15 s.
    private func appendKick(at centre: SIMD2<Float>, radius: Float, velocity: SIMD2<Float>, time: Double, id: inout UInt64,
                            events: inout [ScriptEvent], act: (Double, @escaping (OffscreenSession) throws -> Void) -> Void) {
        let duration = 0.15
        let shortSide = radius
        act(time) { session in
            var params = session.material
            params.stirRadius = shortSide / Float(session.canvasSize.shortSide)
            session.setMaterial(params)
        }
        let kickID = id
        id += 1
        let samples = 6
        for index in 0...samples {
            let s = Double(index) / Double(samples)
            let p = centre + velocity * Float(s * duration)
            events.append(ScriptEvent(time: time + s * duration, kind: index == 0 ? .press : .move, id: kickID, tool: "finger",
                                      ink: 1, x: p.x, y: p.y, velocityX: velocity.x, velocityY: velocity.y))
        }
        var last = events[events.count - 1]
        last.time += 1 / Scenes.sampleRate
        last.kind = .release
        events.append(last)
        last.time += 0.05
        last.kind = .end
        events.append(last)
    }

    /// The wave comb's path: `path` (a line) with a sine of `amplitude` and `wavelength` across it.
    static func wave(along path: [SIMD2<Float>], amplitude: Float, wavelength: Float) -> [SIMD2<Float>] {
        guard let first = path.first, let last = path.last else { return path }
        let span = last - first
        let length = simd_length(span)
        guard length > 1 else { return path }
        let along = span / length, across = SIMD2(-along.y, along.x)
        let count = max(Int((length / wavelength * 16).rounded(.up)), 2)
        return (0...count).map { index in
            let d = length * Float(index) / Float(count)
            return first + along * d + across * amplitude * sin(2 * .pi * d / wavelength)
        }
    }

    /// A clear drop on marbling or suminagashi: water that opens rings, in the palette's clear slot.
    static func placeClearDrop(at centre: SIMD2<Float>, radius: Float, on session: OffscreenSession) throws {
        guard let slot = session.inks.firstIndex(where: { $0.colorHex == MarblingParams.clearSwatch }),
              let clear = PaintColour(hexString: String(format: "#%06X", MarblingParams.clearSwatch), materialID: session.materialID)
        else { throw ScriptError.colour("clear") }
        session.setPaintColour(clear)
        try session.placeInk(at: centre, radius: radius / Float(session.canvasSize.shortSide), slot: slot, density: 1, landed: true)
    }

    /// Plays the file for `seed` on `session` (made with `material(in:)`'s params), calling `stop` at
    /// each of `times`.
    public func play(seed: Int, on session: OffscreenSession, times: [Double],
                     stop: (Double, OffscreenSession) throws -> Void) throws {
        let (events, actions) = try plan(seed: seed, canvas: session.canvasSize)
        for event in events.sorted(by: { $0.time < $1.time }) {
            session.push(event.contactEvent)
        }
        if let base, let hex = BaseColour.parse(base) { session.setBaseColour(hex) }
        var pending = actions.sorted { ($0.time, $0.order) < ($1.time, $1.order) }[...]
        for time in Array(Set(times)).sorted() {
            while session.time + OffscreenSession.timeStep / 2 < time {
                let stepEnd = session.inputEnd
                while let next = pending.first, next.time <= stepEnd {
                    try next.run(session)
                    pending.removeFirst()
                }
                try session.step()
            }
            try stop(time, session)
        }
    }
}

/// A small fixed random sequence (SplitMix64).
struct Jitter {
    var state: UInt64

    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x2545_F491_4F6C_DD1D }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// -1 ... 1.
    mutating func signed() -> Float { Float(next() >> 40) / Float(1 << 24) * 2 - 1 }
}
