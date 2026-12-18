import Foundation
import simd

// The physics panel (step 4.6): the material parameters people may change while they paint, each
// with the range in which the simulation stays stable and within its frame budget, the controls each
// material's panel shows (PhysicsWater … PhysicsLinen, PhysicsInks, PhysicsLight) and its built-in
// presets (PhysicsPresets).

/// One material parameter the physics panel changes, by id ("viscosity", "paper.absorbency",
/// "light.sheen"), with its safe range.
public struct PhysicsParameter: Sendable, Identifiable {
    public enum Scale: Sendable, Equatable {
        case linear
        /// Even steps in the logarithm (the range must be above 0).
        case log
    }

    public let id: String
    /// Where the simulation stays stable (no NaN or Inf, conserved within its limit) and a frame
    /// costs at most the bundled one plus 10 % (step 4.6, derived per parameter; docs/04).
    public let range: ClosedRange<Float>
    public let scale: Scale
    /// A switch (on above 0.5), shown as a toggle.
    public let isSwitch: Bool
    private let read: @Sendable (MaterialParams, MaterialParams) -> Float?
    private let write: @Sendable (inout MaterialParams, Float, MaterialParams) -> Void

    init(_ id: String, _ range: ClosedRange<Float>, _ scale: Scale = .linear, isSwitch: Bool = false,
         read: @escaping @Sendable (MaterialParams, MaterialParams) -> Float?,
         write: @escaping @Sendable (inout MaterialParams, Float, MaterialParams) -> Void) {
        self.id = id
        self.range = range
        self.scale = scale
        self.isSwitch = isSwitch
        self.read = read
        self.write = write
    }

    /// The value in `material`, nil where the material has no such parameter. `bundled` is the
    /// material's own definition (some parameters are read relative to it).
    public func value(in material: MaterialParams, bundled: MaterialParams) -> Float? { read(material, bundled) }

    /// `material` with the parameter at `value`, held to its range.
    public func set(_ value: Float, in material: inout MaterialParams, bundled: MaterialParams) {
        guard read(material, bundled) != nil else { return }
        write(&material, min(max(value, range.lowerBound), range.upperBound), bundled)
    }

    /// Where `value` sits in the range, 0...1.
    public func fraction(of value: Float) -> Double {
        let lower = range.lowerBound, upper = range.upperBound
        guard upper > lower else { return 0 }
        let f: Float = switch scale {
        case .linear: (value - lower) / (upper - lower)
        case .log: (log(max(value, lower)) - log(lower)) / (log(upper) - log(lower))
        }
        return Double(min(max(f, 0), 1))
    }

    /// The value at `fraction` (0...1) of the range.
    public func value(at fraction: Double) -> Float {
        let f = Float(min(max(fraction, 0), 1))
        let lower = range.lowerBound, upper = range.upperBound
        let value: Float = switch scale {
        case .linear: lower + (upper - lower) * f
        case .log: exp(log(lower) + (log(upper) - log(lower)) * f)
        }
        return min(max(value, lower), upper)
    }
}

/// The parameters by id.
public enum PhysicsParameters {
    private static func plain(_ id: String, _ range: ClosedRange<Float>, _ scale: PhysicsParameter.Scale = .linear,
                              _ path: WritableKeyPath<MaterialParams, Float> & Sendable) -> PhysicsParameter {
        PhysicsParameter(id, range, scale, read: { m, _ in m[keyPath: path] }, write: { m, v, _ in m[keyPath: path] = v })
    }

    private static func paper(_ id: String, _ range: ClosedRange<Float>, _ scale: PhysicsParameter.Scale = .linear,
                              _ path: WritableKeyPath<PaperParams, Float> & Sendable) -> PhysicsParameter {
        PhysicsParameter(id, range, scale, read: { m, _ in m.paper?[keyPath: path] }, write: { m, v, _ in m.paper?[keyPath: path] = v })
    }

    private static func paint(_ id: String, _ range: ClosedRange<Float>, _ scale: PhysicsParameter.Scale = .linear,
                              _ path: WritableKeyPath<PaintParams, Float> & Sendable) -> PhysicsParameter {
        PhysicsParameter(id, range, scale, read: { m, _ in m.paint?[keyPath: path] }, write: { m, v, _ in m.paint?[keyPath: path] = v })
    }

    private static func oil(_ id: String, _ range: ClosedRange<Float>, _ scale: PhysicsParameter.Scale = .linear,
                            _ path: WritableKeyPath<OilParams, Float> & Sendable) -> PhysicsParameter {
        PhysicsParameter(id, range, scale, read: { m, _ in m.topView?.oil?[keyPath: path] },
                         write: { m, v, _ in m.topView?.oil?[keyPath: path] = v })
    }

    private static func marbling(_ id: String, _ range: ClosedRange<Float>, _ scale: PhysicsParameter.Scale = .linear,
                                 _ path: WritableKeyPath<MarblingParams, Float> & Sendable) -> PhysicsParameter {
        PhysicsParameter(id, range, scale, read: { m, _ in m.topView?.marbling?[keyPath: path] },
                         write: { m, v, _ in m.topView?.marbling?[keyPath: path] = v })
    }

    /// Every parameter the panel may change. Ranges from the step 4.6 sweep (PhysicsRangeTests):
    /// each end keeps every material that has the parameter finite, conserved within its limit
    /// and within its frame budget.
    public static let all: [PhysicsParameter] = [
        // Liquids seen from the side.
        plain("viscosity", 0...150, .linear, \.viscosity),
        plain("vorticity", 0...12, .linear, \.vorticity),
        plain("driftStrength", 0...0.3, .linear, \.driftStrength),
        plain("gravityScale", 0...30, .linear, \.gravityScale),
        plain("velocityFade", 0.05...6, .log, \.velocityFade),
        plain("stirDrag", 0...1, .linear, \.stirDrag),
        plain("dropSwirl", 0...120, .linear, \.dropSwirl),
        plain("inkFade", 0...0.05, .linear, \.inkFade),
        // Tea strength: the tea's colour, darker or lighter than the bundled one by this factor of
        // its depth (1 - colour), 1 for the bundled tea.
        PhysicsParameter("tea", 0.3...1.4, read: { m, b in
            let depth = 1 - b.mediumColor.z
            return depth > 0 ? (1 - m.mediumColor.z) / depth : nil
        }, write: { m, v, b in
            m.mediumColor = v == 1 ? b.mediumColor : simd.simd_clamp(1 - (1 - b.mediumColor) * v, SIMD3(repeating: 0), SIMD3(repeating: 1))
        }),
        // Oil on water.
        oil("oil.surfaceTension", 200_000...5_000_000, .log, \.surfaceTension),
        oil("oil.lensDepth", 0.4...4, .linear, \.lensDepth),
        oil("oil.interfaceWidth", 0.5...1, .linear, \.interfaceWidth),
        oil("oil.rimBrightness", 0...1, .linear, \.rimBrightness),
        // Marbling and suminagashi.
        marbling("marbling.falloffLength", 10...160, .log, \.falloffLength),
        marbling("marbling.spread", 0.5...3, .linear, \.spread),
        marbling("marbling.combShift", 8...200, .log, \.combShift),
        marbling("marbling.spreadTime", 0.1...2, .log, \.spreadTime),
        marbling("marbling.drift", 0...12, .linear, \.drift),
        marbling("marbling.stylusShift", 5...120, .log, \.stylusShift),
        // Paper and silk.
        paper("paper.dabWater", 2...30, .log, \.dabWater),
        paper("paper.dryingRate", 0.003...0.3, .log, \.dryingRate),
        paper("paper.absorbency", 0.05...10, .log, \.absorbency),
        paper("paper.edgeDarkening", 0...1.5, .linear, \.edgeDarkening),
        paper("paper.toothStrength", 0...1, .linear, \.toothStrength),
        paper("paper.fibreLayer", 0...1, .linear, \.fibreLayer),
        paper("paper.wicking", 2...20, .log, \.wicking),
        paper("paper.dampSpread", 100...2000, .log, \.dampSpread),
        paper("paper.weave", 0...12, .linear, \.weave),
        paper("paper.granulation", 0...1, .linear, \.granulation),
        paper("paper.pigmentLoad", 0.3...3, .log, \.pigmentLoad),
        // Paint.
        paint("paint.thickness", 2...20, .log, \.thickness),
        paint("paint.dryingTime", 30...2000, .log, \.dryingTime),
        paint("paint.weaveStrength", 0...0.5, .linear, \.weaveStrength),
        paint("paint.depositWetness", 0.2...1, .linear, \.depositWetness),
        paint("paint.pickupRate", 0...0.8, .linear, \.pickupRate),
        // Light (PhysicsLight).
        plain("light.directionDegrees", 0...360, .linear, \.light.directionDegrees),
        plain("light.elevationDegrees", 10...80, .linear, \.light.elevationDegrees),
        plain("light.shading", 0...1, .linear, \.light.shading),
        plain("light.selfShadow", 0...1, .linear, \.light.selfShadow),
        plain("light.edgeGlow", 0...1, .linear, \.light.edgeGlow),
        plain("light.sheen", 0...1, .linear, \.light.sheen),
        plain("light.grain", 0...1, .linear, \.light.grain),
        PhysicsParameter("light.softStudioLight", 0...1, isSwitch: true, read: { m, _ in m.light.softStudioLight ? 1 : 0 },
                         write: { m, v, _ in m.light.softStudioLight = v > 0.5 }),
    ]

    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    public static func parameter(_ id: String) -> PhysicsParameter? { byID[id] }

    /// The values of `ids` in `material`.
    public static func values(_ ids: [String], in material: MaterialParams, bundled: MaterialParams) -> [String: Float] {
        var values: [String: Float] = [:]
        for id in ids {
            if let value = parameter(id)?.value(in: material, bundled: bundled) { values[id] = value }
        }
        return values
    }

    /// `material` with `values` applied (unknown ids and parameters the material lacks are skipped).
    public static func applying(_ values: [String: Float], to material: MaterialParams, bundled: MaterialParams) -> MaterialParams {
        var result = material
        for (id, value) in values.sorted(by: { $0.key < $1.key }) {
            parameter(id)?.set(value, in: &result, bundled: bundled)
        }
        return result
    }
}

/// What one physics change did, for undo: the values before and after, by parameter id.
public struct PhysicsStep: Sendable, Equatable {
    /// A slider's drag joins one step while its changes come less than this apart, seconds.
    public static let joinWindow: TimeInterval = 0.8

    public var before: [String: Float]
    public var after: [String: Float]
    public init(before: [String: Float], after: [String: Float]) {
        self.before = before
        self.after = after
    }
}

// MARK: - The panels

/// The physics panel's content per material, from the boards.
public enum PhysicsCatalog {
    /// How a control's value reads ("60 %", "Thin", "Warm").
    public enum Readout: Sendable, Equatable {
        case percent
        /// Words for the slider's span, evenly: the first at 0, the last at 1.
        case words([String])
    }

    public struct Control: Sendable, Identifiable {
        public var id: String { parameter + ":" + label }
        public let label: String
        public let parameter: String
        /// The slider runs against the value (Drying speed against drying time, Temperature against
        /// the liquid's damping).
        public let inverted: Bool
        public let readout: Readout
        public init(_ label: String, _ parameter: String, inverted: Bool = false, readout: Readout = .percent) {
            self.label = label
            self.parameter = parameter
            self.inverted = inverted
            self.readout = readout
        }
    }

    public struct Section: Sendable {
        public let title: String
        public let controls: [Control]
        public init(title: String, controls: [Control]) {
            self.title = title
            self.controls = controls
        }
    }

    public struct Preset: Sendable, Identifiable {
        public let id: String
        public let name: String
        public let line: String
        /// Slider positions (0...1) per parameter id; parameters not listed keep the bundled value.
        public let positions: [String: Double]
    }

    /// A board control with no engine parameter, and why. Step 4.6 ships none: each such control
    /// was removed, linked to where its setting lives, or wired (`unwired` stays empty, tested).
    public struct Unwired: Sendable {
        public let label: String
        public let reason: String
    }

    /// A row that opens where a setting already lives instead of copying it.
    public struct Link: Sendable, Equatable {
        public enum Target: Sendable, Equatable {
            /// The Inks tab's Weight slider (the Dropper's ink weight, 4.3).
            case inkWeight
        }
        public let label: String
        public let target: Target
    }

    public struct Panel: Sendable {
        public let materialID: String
        public let material: Section
        public let links: [Link]
        public let unwired: [Unwired]
        public let presets: [Preset]

        init(materialID: String, material: Section, links: [Link] = [], unwired: [Unwired] = [], presets: [Preset]) {
            self.materialID = materialID
            self.material = material
            self.links = links
            self.unwired = unwired
            self.presets = presets
        }
    }

    static let thickness = Readout.words(["Thin", "Light", "Medium", "Thick", "Very thick"])

    /// The Material tab's section and presets for `materialID`.
    public static func panel(for materialID: String) -> Panel {
        switch materialID {
        case "honey":
            Panel(materialID: materialID, material: Section(title: "Liquid", controls: [
                Control("Thickness", "viscosity", readout: thickness),
                Control("Temperature", "velocityFade", inverted: true, readout: .words(["Cold", "Cool", "Mild", "Warm", "Hot"])),
                Control("Folding", "stirDrag"),
                Control("Gloss", "light.edgeGlow"),
                Control("Settling", "gravityScale"),
            ]), presets: [
                Preset(id: "warm", name: "Warm honey", line: "Flows, folds softly", positions: ["viscosity": 0.3, "velocityFade": 0.55, "stirDrag": 0.45]),
                Preset(id: "cold", name: "Cold honey", line: "Slow, thick ribbons", positions: ["viscosity": 0.85, "velocityFade": 0.85, "stirDrag": 0.7]),
                Preset(id: "syrup", name: "Syrup", line: "Thin and glossy", positions: ["viscosity": 0.12, "velocityFade": 0.4, "light.edgeGlow": 1, "gravityScale": 0.15]),
                Preset(id: "molasses", name: "Molasses", line: "Very slow, dark", positions: ["viscosity": 1, "velocityFade": 0.95, "gravityScale": 0.05, "light.edgeGlow": 0.5]),
                Preset(id: "caramel", name: "Caramel fold", line: "Rich layered folds", positions: ["viscosity": 0.55, "stirDrag": 1, "light.edgeGlow": 0.9]),
                Preset(id: "pour", name: "Golden pour", line: "Long falling threads", positions: ["viscosity": 0.45, "gravityScale": 0.6, "stirDrag": 0.3]),
            ])
        case "milk-in-tea":
            Panel(materialID: materialID, material: Section(title: "Cup", controls: [
                Control("Tea strength", "tea"),
                Control("Warmth", "driftStrength"),
                Control("Bloom", "dropSwirl"),
                Control("Swirl", "vorticity"),
            ]), links: [Link(label: "Milk weight", target: .inkWeight)], presets: [
                Preset(id: "morning", name: "Morning cup", line: "Soft, slow bloom", positions: ["tea": 0.5, "dropSwirl": 0.4, "vorticity": 0.2]),
                Preset(id: "strong", name: "Strong brew", line: "Dark tea, bright milk", positions: ["tea": 1, "dropSwirl": 0.35]),
                Preset(id: "slow", name: "Slow cloud", line: "Lazy billows", positions: ["vorticity": 0.1, "driftStrength": 0.05, "dropSwirl": 0.2]),
                Preset(id: "cream", name: "Cream swirl", line: "Rich, thick curls", positions: ["vorticity": 0.6, "dropSwirl": 0.8]),
                Preset(id: "iced", name: "Iced tea", line: "Cold, sinking milk", positions: ["tea": 0.4, "driftStrength": 0, "vorticity": 0.1]),
                Preset(id: "chai", name: "Spiced chai", line: "Warm, busy motion", positions: ["tea": 0.8, "driftStrength": 0.7, "vorticity": 0.55]),
            ])
        case "oil-on-water":
            Panel(materialID: materialID, material: Section(title: "Two liquids", controls: [
                Control("Surface tension", "oil.surfaceTension"),
                Control("Oil thickness", "oil.lensDepth"),
                Control("Merge", "oil.interfaceWidth"),
                Control("Shimmer", "oil.rimBrightness"),
                Control("Drift", "driftStrength"),
            ]), presets: [
                Preset(id: "puddle", name: "Puddle", line: "Flat, wide drops", positions: ["oil.surfaceTension": 0.2, "oil.lensDepth": 0.1]),
                Preset(id: "lava", name: "Lava lamp", line: "Slow rising blobs", positions: ["oil.surfaceTension": 0.8, "oil.lensDepth": 0.7, "driftStrength": 0.15]),
                Preset(id: "beads", name: "Tiny beads", line: "Many small drops", positions: ["oil.surfaceTension": 1, "oil.interfaceWidth": 0]),
                Preset(id: "big", name: "Big drops", line: "Few large pools", positions: ["oil.surfaceTension": 0.45, "oil.interfaceWidth": 0.8]),
                Preset(id: "rainbow", name: "Rainbow slick", line: "Thin shimmering film", positions: ["oil.lensDepth": 0, "oil.rimBrightness": 1]),
                Preset(id: "salad", name: "Salad bowl", line: "Busy, mixed sizes", positions: ["oil.interfaceWidth": 0.4, "driftStrength": 0.5]),
            ])
        case "marbling":
            Panel(materialID: materialID, material: Section(title: "Bath", controls: [
                Control("Bath thickness", "marbling.falloffLength"),
                Control("Paint spread", "marbling.spread"),
                Control("Comb drag", "marbling.combShift"),
                Control("Surface tension", "marbling.spreadTime", inverted: true),
            ]), presets: [
                Preset(id: "ebru", name: "Turkish ebru", line: "Thick bath, bold rings", positions: ["marbling.falloffLength": 0.75, "marbling.spread": 0.5]),
                Preset(id: "stone", name: "Italian stone", line: "Tight, small stones", positions: ["marbling.spread": 0.1, "marbling.falloffLength": 0.3]),
                Preset(id: "chevron", name: "Chevron", line: "Combed both ways", positions: ["marbling.combShift": 0.8]),
                Preset(id: "gel", name: "Gel bath", line: "Slow, very precise", positions: ["marbling.falloffLength": 0.2, "marbling.spreadTime": 0.8]),
                Preset(id: "feathered", name: "Feathered", line: "Fine combed veins", positions: ["marbling.combShift": 0.45, "marbling.falloffLength": 0.25]),
                Preset(id: "loose", name: "Loose float", line: "Paint wanders", positions: ["marbling.falloffLength": 1, "marbling.spreadTime": 0.2]),
            ])
        case "suminagashi":
            Panel(materialID: materialID, material: Section(title: "Bath", controls: [
                Control("Ring spread", "marbling.spread"),
                Control("Drift", "marbling.drift"),
                Control("Breath strength", "marbling.stylusShift"),
            ]), presets: [
                Preset(id: "still", name: "Still pond", line: "Calm, even rings", positions: ["marbling.drift": 0]),
                Preset(id: "breath", name: "Breath ripples", line: "Rings bend softly", positions: ["marbling.stylusShift": 0.7]),
                Preset(id: "concentric", name: "Concentric", line: "Tight, many rings", positions: ["marbling.spread": 0.15, "marbling.drift": 0.1]),
                Preset(id: "drifting", name: "Drifting", line: "Rings wander away", positions: ["marbling.drift": 0.8]),
                Preset(id: "two", name: "Two inks", line: "Dark and pale rings", positions: ["marbling.spread": 0.5]),
                Preset(id: "river", name: "River", line: "Long flowing lines", positions: ["marbling.drift": 1, "marbling.stylusShift": 0.9]),
            ])
        case "watercolour-paper":
            Panel(materialID: materialID, material: Section(title: "Paper", controls: [
                Control("Wetness", "paper.dabWater"),
                Control("Drying speed", "paper.dryingRate"),
                Control("Absorbency", "paper.absorbency"),
                Control("Edge darkening", "paper.edgeDarkening"),
                Control("Paper grain", "paper.toothStrength"),
            ]), presets: [
                Preset(id: "wet", name: "Wet on wet", line: "Soft, open blooms", positions: ["paper.dabWater": 0.85, "paper.dryingRate": 0.25]),
                Preset(id: "damp", name: "Damp wash", line: "Even, gentle edges", positions: ["paper.dabWater": 0.55, "paper.edgeDarkening": 0.2]),
                Preset(id: "dry", name: "Dry brush", line: "Broken, textured", positions: ["paper.dabWater": 0.15, "paper.toothStrength": 0.9]),
                Preset(id: "fast", name: "Fast drying", line: "Crisp hard edges", positions: ["paper.dryingRate": 0.85, "paper.edgeDarkening": 0.8]),
                Preset(id: "granulating", name: "Granulating", line: "Pigment settles", positions: ["paper.toothStrength": 0.8, "paper.granulation": 0.7]),
                Preset(id: "bleeding", name: "Bleeding edges", line: "Runs into the fibres", positions: ["paper.absorbency": 0.75, "paper.dabWater": 0.7]),
            ])
        case "rice-paper":
            Panel(materialID: materialID, material: Section(title: "Paper", controls: [
                Control("Absorbency", "paper.absorbency"),
                Control("Fibre bleed", "paper.fibreLayer"),
                Control("Drying speed", "paper.dryingRate"),
                Control("Ink pooling", "paper.edgeDarkening"),
                Control("Paper grain", "paper.toothStrength"),
            ]), presets: [
                Preset(id: "thirsty", name: "Thirsty", line: "Drinks ink fast", positions: ["paper.absorbency": 0.95, "paper.dryingRate": 0.7]),
                Preset(id: "feathered", name: "Feathered", line: "Soft fibre bleed", positions: ["paper.fibreLayer": 0.9]),
                Preset(id: "wash", name: "Sumi wash", line: "Smooth grey tones", positions: ["paper.fibreLayer": 0.3, "paper.edgeDarkening": 0.05]),
                Preset(id: "soft", name: "Soft bleed", line: "Gentle haloes", positions: ["paper.fibreLayer": 0.7, "paper.dryingRate": 0.4]),
                Preset(id: "crisp", name: "Crisp", line: "Clean, sharp strokes", positions: ["paper.absorbency": 0.55, "paper.fibreLayer": 0.1, "paper.dryingRate": 0.9]),
                Preset(id: "raw", name: "Raw xuan", line: "Wild, open spread", positions: ["paper.absorbency": 1, "paper.fibreLayer": 1, "paper.dryingRate": 0.3]),
            ])
        case "silk":
            Panel(materialID: materialID, material: Section(title: "Silk", controls: [
                Control("Flow along threads", "paper.wicking"),
                Control("Bleed", "paper.dampSpread"),
                Control("Drying speed", "paper.dryingRate"),
                Control("Weave", "paper.weave"),
            ]), presets: [
                Preset(id: "habotai", name: "Fine habotai", line: "Fast, even flow", positions: ["paper.wicking": 0.9, "paper.weave": 0.2]),
                Preset(id: "crepe", name: "Heavy crepe", line: "Slow, soft bleed", positions: ["paper.wicking": 0.3, "paper.weave": 0.75]),
                Preset(id: "salt", name: "Salt bloom", line: "Starburst textures", positions: ["paper.dampSpread": 1, "paper.dryingRate": 0.6]),
                Preset(id: "wet", name: "Wet silk", line: "Colours melt together", positions: ["paper.dampSpread": 0.85, "paper.dryingRate": 0.1]),
                Preset(id: "steamed", name: "Steamed set", line: "Crisp, fixed lines", positions: ["paper.dampSpread": 0.2, "paper.dryingRate": 0.8]),
                Preset(id: "watercolour", name: "Watercolour silk", line: "Soft fading edges", positions: ["paper.wicking": 0.5, "paper.dampSpread": 0.7]),
            ])
        case "canvas":
            Panel(materialID: materialID, material: Section(title: "Canvas", controls: [
                Control("Paint thickness", "paint.thickness"),
                Control("Wetness", "paint.depositWetness"),
                Control("Blending", "paint.pickupRate"),
                Control("Drying speed", "paint.dryingTime", inverted: true),
                Control("Weave", "paint.weaveStrength"),
            ]), presets: [
                Preset(id: "fresh", name: "Fresh paint", line: "Wet, blends easily", positions: ["paint.dryingTime": 0.15, "paint.pickupRate": 0.9]),
                Preset(id: "impasto", name: "Impasto", line: "Thick, holds ridges", positions: ["paint.thickness": 1]),
                Preset(id: "glaze", name: "Thin glaze", line: "See-through layers", positions: ["paint.thickness": 0.1]),
                Preset(id: "scrape", name: "Dry scrape", line: "Broken, rough", positions: ["paint.dryingTime": 0.95, "paint.thickness": 0.35, "paint.depositWetness": 0.2, "paint.pickupRate": 0.2]),
                Preset(id: "blend", name: "Wet blend", line: "Soft colour mixing", positions: ["paint.dryingTime": 0.05, "paint.thickness": 0.6, "paint.pickupRate": 1]),
                Preset(id: "primed", name: "Primed smooth", line: "Even, gentle weave", positions: ["paint.weaveStrength": 0.08]),
            ])
        case "linen":
            Panel(materialID: materialID, material: Section(title: "Linen", controls: [
                Control("Weave", "paint.weaveStrength"),
                Control("Drying speed", "paint.dryingTime", inverted: true),
            ]), presets: [
                Preset(id: "raw", name: "Raw linen", line: "Coarse, thirsty", positions: ["paint.weaveStrength": 0.6, "paint.dryingTime": 0.7]),
                Preset(id: "primed", name: "Primed", line: "Smooth, slow soak", positions: ["paint.weaveStrength": 0.1, "paint.dryingTime": 0.3]),
                Preset(id: "coarse", name: "Coarse weave", line: "Strong texture", positions: ["paint.weaveStrength": 1]),
                Preset(id: "soft", name: "Soft wash", line: "Pale, even colour", positions: ["paint.weaveStrength": 0.2]),
                Preset(id: "dyed", name: "Dyed cloth", line: "Colour into threads", positions: ["paint.weaveStrength": 0.45, "paint.dryingTime": 0.9]),
                Preset(id: "sail", name: "Old sail", line: "Worn, uneven", positions: ["paint.weaveStrength": 0.8, "paint.dryingTime": 0.6]),
            ])
        default:
            Panel(materialID: materialID, material: Section(title: "Liquid", controls: [
                Control("Thickness", "viscosity", readout: thickness),
                Control("Swirl", "vorticity"),
                Control("Drift", "driftStrength"),
                Control("Settling", "gravityScale"),
            ]), presets: [
                Preset(id: "still", name: "Still pond", line: "Barely moves", positions: ["vorticity": 0.05, "driftStrength": 0, "gravityScale": 0.25]),
                Preset(id: "stream", name: "Gentle stream", line: "Soft steady drift", positions: ["driftStrength": 0.5, "vorticity": 0.2]),
                Preset(id: "bloom", name: "Ink bloom", line: "Slow, rich clouds", positions: ["vorticity": 0.35, "gravityScale": 0.25]),
                Preset(id: "deep", name: "Deep and slow", line: "Heavy, calm motion", positions: ["viscosity": 0.25, "gravityScale": 0.6]),
                Preset(id: "stormy", name: "Stormy", line: "Fast and swirling", positions: ["vorticity": 0.9, "driftStrength": 0.8]),
                Preset(id: "rainy", name: "Rainy window", line: "Drops run and bead", positions: ["gravityScale": 0.9, "viscosity": 0.1, "vorticity": 0.15]),
            ])
        }
    }

    /// The Inks tab's controls on `material` (PhysicsInks): those that act on it. The ink's
    /// weight is the Dropper's (4.3) and stays there; it is shown by the app beside these.
    public static func inks(for material: MaterialParams) -> Section {
        var controls: [Control] = []
        if !material.isSurface, !material.isPaint, !material.isTopViewLiquid {
            controls.append(Control("Lasts", "inkFade", inverted: true, readout: .words(["Short", "Brief", "Medium", "Long", "Always"])))
            controls.append(Control("Drop swirl", "dropSwirl"))
        }
        if material.isSurface {
            controls.append(Control("Strength", "paper.pigmentLoad"))
            if (material.paper?.weave ?? 0) == 0 { controls.append(Control("Granulation", "paper.granulation")) }
        }
        return Section(title: "Motion", controls: controls)
    }

    /// The board's Inks controls with no engine parameter (none: Behaviour and Spread show the
    /// chosen pigment's, read only, with a link to the palette).
    public static let inksUnwired: [Unwired] = []

    /// The chosen pigment's behaviour, as the Inks tab reads it.
    public static func behaviour(of ink: InkSlot) -> String {
        if case .scatter = ink.mode { return "Scatters" }
        return "Absorbs"
    }

    /// The chosen pigment's spread in words: none, soft (up to 8 texels² a second), wide.
    public static func spread(of ink: InkSlot) -> String {
        ink.spread <= 0 ? "None" : ink.spread <= 8 ? "Soft" : "Wide"
    }

    /// The Light tab's sliders (PhysicsLight) after the direction: those the material's render
    /// reads. Liquids seen from the side shade their ink (shading, self shadow, edge glow); paper
    /// and paint light their relief by the shading (its intensity) and reflect the sheen; every
    /// render takes the grain. Sheen on a side-view liquid shows only on ripples, which it has none.
    public static func light(for material: MaterialParams) -> Section {
        var controls: [Control] = []
        if material.isSurface || material.isPaint {
            controls = [Control("Shading", "light.shading"), Control("Sheen", "light.sheen")]
        } else if !material.isTopViewLiquid {
            controls = [Control("Shading", "light.shading"), Control("Self shadow", "light.selfShadow"),
                        Control("Edge glow", "light.edgeGlow")]
        }
        controls.append(Control("Grain", "light.grain"))
        return Section(title: "Look", controls: controls)
    }

    /// Whether `material`'s render uses the light's direction and elevation (all but marbling,
    /// whose paint is lit from overhead).
    public static func hasLightDirection(_ material: MaterialParams) -> Bool { material.marbling == nil }

    /// Whether the render has the soft studio light (all but the top-view liquids).
    public static func hasSoftLight(_ material: MaterialParams) -> Bool { !material.isTopViewLiquid }

    /// Every parameter the panel shows on `material` (Material, Inks and Light tabs), in order.
    public static func parameterIDs(materialID: String, material: MaterialParams) -> [String] {
        var ids = panel(for: materialID).material.controls.map(\.parameter)
        ids += inks(for: material).controls.map(\.parameter)
        if hasLightDirection(material) { ids += ["light.directionDegrees", "light.elevationDegrees"] }
        ids += light(for: material).controls.map(\.parameter)
        if hasSoftLight(material) { ids.append("light.softStudioLight") }
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    /// The light's parameters among `ids`.
    public static func isLight(_ id: String) -> Bool { id.hasPrefix("light.") }

    /// A preset's values on `bundled`: each listed position on its control's slider (inverted
    /// controls read from the other end).
    public static func values(of preset: Preset, materialID: String) -> [String: Float] {
        let controls = panel(for: materialID).material.controls
        var values: [String: Float] = [:]
        for (id, position) in preset.positions {
            guard let parameter = PhysicsParameters.parameter(id) else { continue }
            let inverted = controls.first { $0.parameter == id }?.inverted ?? false
            values[id] = parameter.value(at: inverted ? 1 - position : position)
        }
        return values
    }
}
