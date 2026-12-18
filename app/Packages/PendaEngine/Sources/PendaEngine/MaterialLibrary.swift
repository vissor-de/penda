import Foundation
import os

/// How a material is seen: from the side (a liquid: ink sinks down the screen, FluidSimulation) or
/// from above (a surface such as paper, SurfaceSimulation).
public enum MaterialView: String, Sendable, Codable, CaseIterable {
    case side
    case top
}

/// What a material is made of (step 3.28): a liquid (FluidSimulation), paper (SurfaceSimulation) or
/// paint on a ground (PaintSimulation). In a file only paint states it (`kind` "paint"); the others
/// follow from the view and the paper.
public enum MaterialKind: String, Sendable, Codable, CaseIterable {
    case liquid
    case paper
    case paint
}

/// One material as stored in a file: its id, how it is seen, every MaterialParams field (at the
/// top level, `displayName` and `light` included) and its four default ink slots.
public struct MaterialDefinition: Sendable, Equatable, Codable {
    public var id: String
    public var view: MaterialView
    public var params: MaterialParams
    public var inks: [InkSlot]
    /// A preset (step 3.54) names the finished material it varies (`parent`): same kind and view,
    /// its own values. Nil for the materials themselves.
    public var parent: String?

    public init(id: String, view: MaterialView, params: MaterialParams, inks: [InkSlot], parent: String? = nil) {
        self.id = id
        self.view = view
        self.params = params
        self.inks = inks
        self.parent = parent
    }

    /// The slot a dropper with ink slot `slot` (0...3) lays. A liquid's slot 1 to 3 that repeats slot
    /// 4's scattering ink (Milk in tea, step 3.54: milk is its only ink) is that ink, and lays into
    /// slot 4, the one the final pass draws scattering.
    public func dropSlot(_ slot: Int) -> Int {
        kind == .liquid ? InkSlot.dropSlot(slot, in: inks) : slot
    }

    public var displayName: String { params.name }

    /// What the material is made of, from its params.
    public var kind: MaterialKind { params.isPaint ? .paint : params.isSurface ? .paper : .liquid }

    enum CodingKeys: String, CodingKey {
        case id, view, inks, kind, parent
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        view = try container.decode(MaterialView.self, forKey: .view)
        inks = try container.decode([InkSlot].self, forKey: .inks)
        parent = try container.decodeIfPresent(String.self, forKey: .parent)
        params = try MaterialParams(from: decoder)
        // A material seen from above has paper, paint or a top-view liquid (step 3.41); a side-view
        // liquid has none of them.
        guard (view == .top) == (params.isSurface || params.isPaint || params.isTopViewLiquid) else {
            throw DecodingError.dataCorruptedError(forKey: .view, in: container,
                                                   debugDescription: view == .top ? "A top-view material needs paper, paint or topView"
                                                                                  : "Only a top-view material has paper, paint or topView")
        }
        let stated = try container.decodeIfPresent(MaterialKind.self, forKey: .kind)
        guard stated == nil || stated == kind, (stated == .paint) == params.isPaint else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container,
                                                   debugDescription: "kind \"paint\" goes with paint, and only with it")
        }
        // A liquid seen from above states its kind, as paint does: from above, paper is the default.
        guard stated != nil || !params.isTopViewLiquid else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container,
                                                   debugDescription: "A top-view liquid states kind \"liquid\"")
        }
        // A preset (step 3.54) states its kind.
        guard stated != nil || parent == nil else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "A preset states its kind")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(view, forKey: .view)
        if kind == .paint || params.isTopViewLiquid || parent != nil {
            try container.encode(kind, forKey: .kind)
        }
        try container.encode(inks, forKey: .inks)
        try container.encodeIfPresent(parent, forKey: .parent)
        try params.encode(to: encoder)
    }

    /// The Swift copies of the bundled materials, used when a file cannot load in Release.
    public static let water = MaterialDefinition(id: "water", view: .side, params: .water, inks: InkSlot.defaultPalette)
    public static let honey = MaterialDefinition(id: "honey", view: .side, params: .honey, inks: InkSlot.honeyPalette)
    public static let watercolourPaper = MaterialDefinition(id: "watercolour-paper", view: .top,
                                                            params: .watercolourPaper, inks: InkSlot.watercolourPalette)
    public static let ricePaper = MaterialDefinition(id: "rice-paper", view: .top, params: .ricePaper, inks: InkSlot.ricePalette)
    public static let silk = MaterialDefinition(id: "silk", view: .top, params: .silk, inks: InkSlot.silkPalette)
    public static let canvas = MaterialDefinition(id: "canvas", view: .top, params: .canvas, inks: InkSlot.canvasPalette)
    public static let oilOnWater = MaterialDefinition(id: "oil-on-water", view: .top, params: .oilOnWater, inks: InkSlot.oilPalette)
    public static let marbling = MaterialDefinition(id: "marbling", view: .top, params: .marbling, inks: InkSlot.marblingPalette)
    // Presets (step 3.54): variations of a finished material.
    public static let linen = MaterialDefinition(id: "linen", view: .top, params: .linen, inks: InkSlot.canvasPalette,
                                                 parent: "canvas")
    public static let milkInTea = MaterialDefinition(id: "milk-in-tea", view: .side, params: .milkInTea,
                                                     inks: InkSlot.milkPalette, parent: "water")
    public static let suminagashi = MaterialDefinition(id: "suminagashi", view: .top, params: .suminagashi,
                                                       inks: InkSlot.suminagashiPalette, parent: "marbling")
    public static let builtIn: [MaterialDefinition] = [water, honey, oilOnWater, marbling, watercolourPaper, ricePaper, silk, canvas,
                                                       linen, milkInTea, suminagashi]

    // MARK: - Validation

    /// The allowed range of every number in a material file, in one table.
    struct Range {
        let key: String
        let min: Double
        let max: Double
        let values: @Sendable (MaterialDefinition) -> [Double]
    }

    static let ranges: [Range] = [
        Range(key: "mediumColor", min: 0, max: 1) { d in [d.params.mediumColor.x, d.params.mediumColor.y, d.params.mediumColor.z].map(Double.init) },
        Range(key: "backgroundGradient", min: 0, max: 0.5) { [Double($0.params.backgroundGradient)] },
        Range(key: "vorticity", min: 0, max: 100) { [Double($0.params.vorticity)] },
        Range(key: "velocityFade", min: 0, max: 10) { [Double($0.params.velocityFade)] },
        Range(key: "inkFade", min: 0, max: 1) { [Double($0.params.inkFade)] },
        Range(key: "dropSize", min: 0.005, max: 0.2) { [Double($0.params.dropSize)] },
        Range(key: "dropSwirl", min: 0, max: 200) { [Double($0.params.dropSwirl)] },
        Range(key: "dropPush", min: 0, max: 3000) { [Double($0.params.dropPush)] },
        Range(key: "stirStrength", min: 0, max: 100) { [Double($0.params.stirStrength)] },
        Range(key: "stirRadius", min: 0.005, max: 0.3) { [Double($0.params.stirRadius)] },
        Range(key: "stirDrag", min: 0, max: 1) { [Double($0.params.stirDrag)] },
        Range(key: "gravityScale", min: -50, max: 50) { [Double($0.params.gravityScale)] },
        Range(key: "driftStrength", min: 0, max: 2) { [Double($0.params.driftStrength)] },
        Range(key: "driftScale", min: 0.1, max: 10) { [Double($0.params.driftScale)] },
        Range(key: "driftSpeed", min: 0, max: 1) { [Double($0.params.driftSpeed)] },
        Range(key: "rippleStrength", min: 0, max: 2) { [Double($0.params.rippleStrength)] },
        Range(key: "rippleDamping", min: 0.5, max: 0.999) { [Double($0.params.rippleDamping)] },
        Range(key: "refraction", min: 0, max: 2) { [Double($0.params.refraction)] },
        Range(key: "viscosity", min: 0, max: 500) { [Double($0.params.viscosity)] },
        Range(key: "viscosityIterations", min: 1, max: 100) { [Double($0.params.viscosityIterations)] },
        Range(key: "pressureCycles", min: 1, max: 10) { [Double($0.params.pressureCycles)] },
        Range(key: "light.directionDegrees", min: 0, max: 360) { [Double($0.params.light.directionDegrees)] },
        Range(key: "light.shading", min: 0, max: 1) { [Double($0.params.light.shading)] },
        Range(key: "light.selfShadow", min: 0, max: 1) { [Double($0.params.light.selfShadow)] },
        Range(key: "light.edgeGlow", min: 0, max: 1) { [Double($0.params.light.edgeGlow)] },
        Range(key: "light.grain", min: 0, max: 1) { [Double($0.params.light.grain)] },
        Range(key: "light.sheen", min: 0, max: 1) { [Double($0.params.light.sheen)] },
        Range(key: "paper.toothScale", min: 1, max: 100) { d in d.params.paper.map { [Double($0.toothScale)] } ?? [] },
        Range(key: "paper.toothStrength", min: 0, max: 1) { d in d.params.paper.map { [Double($0.toothStrength)] } ?? [] },
        Range(key: "paper.fibreAnisotropy", min: 0, max: 1) { d in d.params.paper.map { [Double($0.fibreAnisotropy)] } ?? [] },
        Range(key: "paper.absorbency", min: 0, max: 10) { d in d.params.paper.map { [Double($0.absorbency)] } ?? [] },
        Range(key: "paper.dryingRate", min: 0.001, max: 10) { d in d.params.paper.map { [Double($0.dryingRate)] } ?? [] },
        Range(key: "paper.edgeDarkening", min: 0, max: 2) { d in d.params.paper.map { [Double($0.edgeDarkening)] } ?? [] },
        Range(key: "paper.dabSize", min: 0.005, max: 0.2) { d in d.params.paper.map { [Double($0.dabSize)] } ?? [] },
        Range(key: "paper.dabWater", min: 0.1, max: 50) { d in d.params.paper.map { [Double($0.dabWater)] } ?? [] },
        Range(key: "paper.pigmentLoad", min: 0, max: 10) { d in d.params.paper.map { [Double($0.pigmentLoad)] } ?? [] },
        Range(key: "paper.granulation", min: 0, max: 1) { d in d.params.paper.map { [Double($0.granulation)] } ?? [] },
        Range(key: "paper.wicking", min: 0.5, max: 20) { d in d.params.paper.map { [Double($0.wicking)] } ?? [] },
        Range(key: "paper.holding", min: 0.05, max: 1) { d in d.params.paper.map { [Double($0.holding)] } ?? [] },
        Range(key: "paper.weave", min: 0, max: 20) { d in d.params.paper.map { [Double($0.weave)] } ?? [] },
        Range(key: "paper.pigmentDiffusion", min: 0, max: 2000) { d in d.params.paper.map { [Double($0.pigmentDiffusion)] } ?? [] },
        Range(key: "paper.dampSpread", min: 0, max: 2000) { d in d.params.paper.map { [Double($0.dampSpread)] } ?? [] },
        Range(key: "paper.backrunStrength", min: 0, max: 5) { d in d.params.paper.map { [Double($0.backrunStrength)] } ?? [] },
        Range(key: "paper.brushDraw", min: 0, max: 20) { d in d.params.paper.map { [Double($0.brushDraw)] } ?? [] },
        Range(key: "paper.fibreLayer", min: 0, max: 1) { d in d.params.paper.map { [Double($0.fibreLayer)] } ?? [] },
        Range(key: "paint.weaveSize", min: 2, max: 40) { d in d.params.paint.map { [Double($0.weaveSize)] } ?? [] },
        Range(key: "paint.weaveStrength", min: 0, max: 1) { d in d.params.paint.map { [Double($0.weaveStrength)] } ?? [] },
        Range(key: "paint.weaveIrregularity", min: 0, max: 1) { d in d.params.paint.map { [Double($0.weaveIrregularity)] } ?? [] },
        Range(key: "paint.thickness", min: 0.01, max: 20) { d in d.params.paint.map { [Double($0.thickness)] } ?? [] },
        Range(key: "paint.coverDepth", min: 0.001, max: 10) { d in d.params.paint.map { [Double($0.coverDepth)] } ?? [] },
        Range(key: "paint.relief", min: 0, max: 10) { d in d.params.paint.map { [Double($0.relief)] } ?? [] },
        Range(key: "paint.edgeWobble", min: 0, max: 0.5) { d in d.params.paint.map { [Double($0.edgeWobble)] } ?? [] },
        Range(key: "paint.ridgeWander", min: 0, max: 1) { d in d.params.paint.map { [Double($0.ridgeWander)] } ?? [] },
        Range(key: "paint.ridgeVariation", min: 0, max: 1) { d in d.params.paint.map { [Double($0.ridgeVariation)] } ?? [] },
        Range(key: "paint.thinBreakup", min: 0, max: 1) { d in d.params.paint.map { [Double($0.thinBreakup)] } ?? [] },
        Range(key: "paint.threadThickness", min: 0, max: 0.6) { d in d.params.paint.map { [Double($0.threadThickness)] } ?? [] },
        Range(key: "paint.slubRise", min: 0, max: 1) { d in d.params.paint.map { [Double($0.slubRise)] } ?? [] },
        Range(key: "paint.slubFrom", min: 0.3, max: 0.82) { d in d.params.paint.map { [Double($0.slubFrom)] } ?? [] },
        Range(key: "paint.catchPixels", min: 1, max: 8) { d in d.params.paint.map { [Double($0.catchPixels)] } ?? [] },
        Range(key: "paint.catchSoftness", min: 0.05, max: 0.6) { d in d.params.paint.map { [Double($0.catchSoftness)] } ?? [] },
        Range(key: "paint.pickupRate", min: 0, max: 1) { d in d.params.paint.map { [Double($0.pickupRate)] } ?? [] },
        Range(key: "paint.depositWetness", min: 0, max: 1) { d in d.params.paint.map { [Double($0.depositWetness)] } ?? [] },
        Range(key: "paint.dryingTime", min: 1, max: 100_000) { d in d.params.paint.map { [Double($0.dryingTime)] } ?? [] },
        Range(key: "topView.surfaceDrag", min: 0, max: 20) { d in d.params.topView.map { [Double($0.surfaceDrag)] } ?? [] },
        Range(key: "topView.oil.surfaceTension", min: 0, max: 10_000_000) { d in d.params.oil.map { [Double($0.surfaceTension)] } ?? [] },
        Range(key: "topView.oil.interfaceWidth", min: 0.5, max: 4) { d in d.params.oil.map { [Double($0.interfaceWidth)] } ?? [] },
        Range(key: "topView.oil.sharpening", min: 0, max: 0.25) { d in d.params.oil.map { [Double($0.sharpening)] } ?? [] },
        Range(key: "topView.oil.sharpeningPasses", min: 0, max: 8) { d in d.params.oil.map { [Double($0.sharpeningPasses)] } ?? [] },
        Range(key: "topView.oil.lensDepth", min: 0, max: 10) { d in d.params.oil.map { [Double($0.lensDepth)] } ?? [] },
        Range(key: "topView.oil.lensBody", min: 0, max: 1) { d in d.params.oil.map { [Double($0.lensBody)] } ?? [] },
        Range(key: "topView.oil.rimBrightness", min: 0, max: 1) { d in d.params.oil.map { [Double($0.rimBrightness)] } ?? [] },
        Range(key: "topView.oil.edgeDarkening", min: 0, max: 1) { d in d.params.oil.map { [Double($0.edgeDarkening)] } ?? [] },
        Range(key: "topView.marbling.palette", min: 1, max: 8) { d in d.params.marbling.map { [Double($0.palette.count)] } ?? [] },
        Range(key: "topView.marbling.spreadTime", min: 0.01, max: 5) { d in d.params.marbling.map { [Double($0.spreadTime)] } ?? [] },
        Range(key: "topView.marbling.stylusShift", min: 0, max: 500) { d in d.params.marbling.map { [Double($0.stylusShift)] } ?? [] },
        Range(key: "topView.marbling.combShift", min: 0, max: 500) { d in d.params.marbling.map { [Double($0.combShift)] } ?? [] },
        Range(key: "topView.marbling.falloffLength", min: 1, max: 1000) { d in d.params.marbling.map { [Double($0.falloffLength)] } ?? [] },
        Range(key: "topView.marbling.falloffBase", min: 0.01, max: 0.99) { d in d.params.marbling.map { [Double($0.falloffBase)] } ?? [] },
        Range(key: "topView.marbling.combFalloff", min: 1, max: 1000) { d in d.params.marbling.map { [Double($0.combFalloff)] } ?? [] },
        Range(key: "topView.marbling.combSpacing", min: 1, max: 500) { d in d.params.marbling.map { [Double($0.combSpacing)] } ?? [] },
        Range(key: "topView.marbling.spread", min: 0.5, max: 4) { d in d.params.marbling.map { [Double($0.spread)] } ?? [] },
        Range(key: "topView.marbling.drift", min: 0, max: 20) { d in d.params.marbling.map { [Double($0.drift)] } ?? [] },
        Range(key: "topView.marbling.jitter", min: 0, max: 20) { d in d.params.marbling.map { [Double($0.jitter)] } ?? [] },
        Range(key: "topView.marbling.sheen", min: 0, max: 1) { d in d.params.marbling.map { [Double($0.sheen)] } ?? [] },
        Range(key: "inks.weight", min: -5, max: 5) { $0.inks.map { Double($0.weight) } },
        Range(key: "inks.spread", min: 0, max: 500) { $0.inks.map { Double($0.spread) } },
        Range(key: "inks.scatterStrength", min: 0, max: 10) { d in
            d.inks.map { if case let .scatter(strength) = $0.mode { Double(strength) } else { 0 } }
        },
    ]

    /// Every problem with this definition; empty when it is valid.
    public func validationErrors() -> [String] {
        var errors: [String] = []
        if id.isEmpty { errors.append("id is empty") }
        if params.name.isEmpty { errors.append("displayName is empty") }
        if let parent, parent.isEmpty || parent == id { errors.append("parent must name another material") }
        if (view == .top) != (params.isSurface || params.isPaint || params.isTopViewLiquid) {
            errors.append(view == .top ? "a top-view material needs paper, paint or topView"
                                       : "only a top-view material has paper, paint or topView")
        }
        if [params.isSurface, params.isPaint, params.isTopViewLiquid].filter({ $0 }).count > 1 {
            errors.append("a material has at most one of paper, paint and topView")
        }
        for range in Self.ranges {
            for value in range.values(self) where !(value >= range.min && value <= range.max) {
                errors.append("\(range.key) = \(value) is outside \(range.min)...\(range.max)")
            }
        }
        if params.oil != nil, params.marbling != nil {
            errors.append("topView has oil or marbling, not both")
        }
        if inks.count != 4 {
            errors.append("inks has \(inks.count) slots, needs 4")
        } else if params.oil != nil || params.marbling != nil {
            // Oil (step 3.41): every slot is an oil colour that tints.
            for (index, ink) in inks.enumerated() {
                if case .scatter = ink.mode { errors.append("inks[\(index)] must absorb") }
            }
        } else if !params.isPaint {
            // The final pass draws slots 1 to 3 as absorbing inks and slot 4 as a scattering one
            // (paint is opaque: its slots are plain colours).
            for (index, ink) in inks.enumerated() {
                let scatters = if case .scatter = ink.mode { true } else { false }
                // A liquid's slot may repeat slot 4's scattering ink (dropSlot lays it there).
                let repeatsScatter = index < 3 && !params.isSurface && ink == inks[3]
                if scatters != (index == 3) && !repeatsScatter {
                    errors.append("inks[\(index)] must \(index == 3 ? "scatter" : "absorb")")
                }
            }
        }
        return errors
    }
}

/// The bundled materials (Materials/*.json), loaded and validated at init. A file that fails to
/// load or validate stops a Debug build; in Release its Swift copy is used instead, with a log line.
public final class MaterialLibrary: Sendable {
    /// Every material, in file name order.
    public let materials: [MaterialDefinition]

    public init() {
        let urls = (Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: "Materials") ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var loaded: [MaterialDefinition] = []
        for url in urls {
            let id = url.deletingPathExtension().lastPathComponent
            do {
                let definition = try Self.load(url)
                loaded.append(definition)
            } catch {
                Self.failed("Material \(url.lastPathComponent): \(error)")
                if let fallback = MaterialDefinition.builtIn.first(where: { $0.id == id }) {
                    loaded.append(fallback)
                }
            }
        }
        for fallback in MaterialDefinition.builtIn where !loaded.contains(where: { $0.id == fallback.id }) {
            Self.failed("Material \(fallback.id).json is missing")
            loaded.append(fallback)
        }
        // A preset's parent must exist, be no preset itself, and share its kind and view.
        for definition in loaded {
            guard let parentID = definition.parent else { continue }
            guard let parent = loaded.first(where: { $0.id == parentID }), parent.parent == nil,
                  parent.kind == definition.kind, parent.view == definition.view else {
                Self.failed("Material \(definition.id): parent \(parentID) is missing or of another kind")
                continue
            }
        }
        materials = loaded
    }

    /// The material with `id`, or Water.
    public func material(id: String) -> MaterialDefinition {
        materials.first { $0.id == id } ?? materials.first { $0.id == "water" } ?? .water
    }

    /// Decodes and validates one material file.
    public static func load(_ url: URL) throws -> MaterialDefinition {
        let definition = try JSONDecoder().decode(MaterialDefinition.self, from: Data(contentsOf: url))
        let errors = definition.validationErrors()
        guard errors.isEmpty else { throw MaterialError.invalid(url.lastPathComponent, errors) }
        guard definition.id == url.deletingPathExtension().lastPathComponent else {
            throw MaterialError.invalid(url.lastPathComponent, ["id \(definition.id) does not match the file name"])
        }
        return definition
    }

    /// Encodes a material the way the bundled files are written: sorted keys, pretty printed.
    public static func encode(_ definition: MaterialDefinition) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(definition)
    }

    private static func failed(_ message: String) {
        EngineLog.logger.error("material_load_failed \(message, privacy: .public)")
        #if DEBUG
        preconditionFailure(message)
        #endif
    }
}

public enum MaterialError: Error, CustomStringConvertible {
    case invalid(String, [String])

    public var description: String {
        switch self {
        case let .invalid(file, errors): "\(file) is invalid: \(errors.joined(separator: "; "))"
        }
    }
}
