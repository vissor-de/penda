/// How a liquid looks and moves. Values follow the web prototype's units so tuning carries over.
/// Bundled materials load from JSON (see MaterialLibrary); the keys are the CodingKeys below.
public struct MaterialParams: Sendable, Equatable, Codable {
    /// The prototype ran its velocity grid at 256 texels on the short side. Velocity-like values
    /// below are in texels of that grid and are scaled to the real sim grid, so motion looks the
    /// same on screen at any grid size.
    public static let referenceGridShortSide: Float = 256

    /// Shown to people; the file's `displayName`.
    public var name: String
    /// The liquid's own colour, sRGB 0...1. Everything is seen through it.
    public var mediumColor: SIMD3<Float>
    /// Soft vertical light behind the liquid: how much brighter the top is than the bottom.
    public var backgroundGradient: Float
    /// Vorticity confinement strength, in reference-grid texels per second.
    public var vorticity: Float
    /// Velocity dissipation per second: v / (1 + fade × dt).
    public var velocityFade: Float
    /// Ink dissipation per second: density / (1 + fade × dt).
    public var inkFade: Float
    /// Radius of a drop's ink splat, as a fraction of the canvas short side.
    public var dropSize: Float
    /// Strength of the vortex ring a new drop lands with, in reference-grid texels per second.
    public var dropSwirl: Float
    /// A landing drop's sag in a thick liquid: a downward push on the drop's lower half, in canvas
    /// px per second, so its bottom drops into a teardrop before gravity takes over. 0 (Water) adds none.
    public var dropPush: Float
    /// Finger force (prototype stirForce): each splat adds pointer velocity × its share of the time × stirStrength,
    /// so a stroke adds its displacement in sim texels × stirStrength to the velocity.
    public var stirStrength: Float
    /// Finger radius as a fraction of the canvas short side.
    public var stirRadius: Float
    /// How much a finger carries the liquid with it (0 to 1): within stirRadius the velocity moves
    /// this far toward the finger's own velocity at each finger splat, as a thick liquid sticks
    /// to whatever moves through it. 0 (Water) leaves only stirStrength's push.
    public var stirDrag: Float
    /// Buoyancy: downward acceleration per unit of ink density × the slot's weight, in prototype
    /// velocity texels per second squared (prototype `inkWeight`).
    public var gravityScale: Float
    /// Background drift: the curl of slow noise, so the water is never completely still. 1 is a
    /// speed scale of 50 reference-grid texels per second (see FluidSimulation.driftSpeedPerStrength).
    /// It moves ink and liquid but is never amplified by vorticity confinement.
    public var driftStrength: Float
    /// Drift noise features across the canvas short side. Lower means larger, calmer swirls.
    public var driftScale: Float
    /// How fast the drift noise changes, in noise units per second of simulation time.
    public var driftSpeed: Float
    /// Surface ripples: height of a landing drop's dip (finger strokes make smaller ones). 0 keeps
    /// the surface flat.
    public var rippleStrength: Float
    /// Ripple height kept per simulation step (1 never settles).
    public var rippleDamping: Float
    /// How far ripples bend the view of ink and background: 1 offsets it by 6 canvas px per unit of
    /// surface tilt.
    public var refraction: Float
    /// Implicit velocity diffusion, in reference-grid texels squared per second. 0 skips the pass.
    public var viscosity: Float
    /// Red-black Gauss-Seidel sweeps of the viscosity solve per step; more for thick liquids.
    public var viscosityIterations: Int
    /// Multigrid V-cycles of the pressure solve per step (see FluidSimulation.encodeMultigrid).
    /// Too few leave divergence behind, and ink is lost and gained where the liquid moves.
    public var pressureCycles: Int
    /// How the ink is lit in the final picture. Read every frame.
    public var light: LightParams
    /// The paper of a surface material (seen from above, `view` "top"); nil for liquids. A material
    /// with paper runs on SurfaceSimulation, and of the fields above uses only `name`, `stirStrength`,
    /// `stirRadius` and `light`.
    public var paper: PaperParams?
    /// The ground and paint of a paint material (seen from above, `kind` "paint", step 3.28): opaque
    /// thick paint on canvas. A material with paint runs on PaintSimulation, and of the fields above
    /// uses only `name` and `light`.
    public var paint: PaintParams?
    /// A liquid seen from above (`view` "top", step 3.41): its surface, and what floats on it. nil
    /// for the side-view liquids. FluidSimulation runs a top-view liquid without gravity, buoyancy
    /// or drift, with a light surface drag.
    public var topView: TopViewParams?

    /// The keys in material files. Stable: renaming a property must not change its key.
    enum CodingKeys: String, CodingKey {
        case name = "displayName"
        case mediumColor, backgroundGradient, vorticity, velocityFade, inkFade, dropSize, dropSwirl, dropPush
        case stirStrength, stirRadius, stirDrag, gravityScale, driftStrength, driftScale, driftSpeed
        case rippleStrength, rippleDamping, refraction, viscosity, viscosityIterations, pressureCycles, light
        case paper, paint, topView
    }

    /// True for a surface material: it has paper and runs on SurfaceSimulation.
    public var isSurface: Bool { paper != nil }
    /// True for a paint material: it has paint and runs on PaintSimulation (step 3.28).
    public var isPaint: Bool { paint != nil }
    /// True for a liquid seen from above (step 3.41).
    public var isTopViewLiquid: Bool { topView != nil }
    /// Oil floating on the water (step 3.41), if any.
    public var oil: OilParams? { topView?.oil }
    /// Marbling (step 3.43), if this is it: paint films moved by analytic maps, not the fluid.
    public var marbling: MarblingParams? { topView?.marbling }

    public init(name: String, mediumColor: SIMD3<Float>, backgroundGradient: Float, vorticity: Float,
                velocityFade: Float, inkFade: Float, dropSize: Float, dropSwirl: Float, dropPush: Float = 0,
                stirStrength: Float, stirRadius: Float, stirDrag: Float = 0,
                gravityScale: Float = 0, driftStrength: Float = 0, driftScale: Float = 2.2, driftSpeed: Float = 0,
                rippleStrength: Float = 0, rippleDamping: Float = 0.985, refraction: Float = 0,
                viscosity: Float = 0, viscosityIterations: Int = 20, pressureCycles: Int = 2,
                light: LightParams = LightParams(), paper: PaperParams? = nil, paint: PaintParams? = nil,
                topView: TopViewParams? = nil) {
        self.paper = paper
        self.paint = paint
        self.topView = topView
        self.viscosity = viscosity
        self.viscosityIterations = viscosityIterations
        self.pressureCycles = pressureCycles
        self.rippleStrength = rippleStrength
        self.rippleDamping = rippleDamping
        self.refraction = refraction
        self.name = name
        self.mediumColor = mediumColor
        self.backgroundGradient = backgroundGradient
        self.vorticity = vorticity
        self.velocityFade = velocityFade
        self.inkFade = inkFade
        self.dropSize = dropSize
        self.dropSwirl = dropSwirl
        self.dropPush = dropPush
        self.stirStrength = stirStrength
        self.stirRadius = stirRadius
        self.stirDrag = stirDrag
        self.gravityScale = gravityScale
        self.driftStrength = driftStrength
        self.driftScale = driftScale
        self.driftSpeed = driftSpeed
        self.light = light
    }

    /// Ink in clear water: variant C of step 3.8, without ripples (Water is a side view). The
    /// Swift copy of Materials/water.json, used if the file cannot load.
    public static let water = waterC

    /// Water as in the prototype (prototype-web/src/materials/water.ts), variant A of step 3.8.
    /// For the preview tool only.
    public static let waterA = MaterialParams(
        name: "Water A",
        mediumColor: SIMD3(0.953, 0.945, 0.925),
        backgroundGradient: 0.12,
        vorticity: 15,
        velocityFade: 0.15,
        inkFade: 0.05,
        dropSize: 0.03,
        dropSwirl: 40,
        stirStrength: 25,
        stirRadius: 0.06,
        gravityScale: 1.5,
        driftStrength: 0.6,
        driftScale: 2.2,
        driftSpeed: 0.04,
        rippleStrength: 0,
        rippleDamping: 0.985,
        refraction: 0.6
    )

    /// Gravity of variants B and C, calibrated so a held drop's plume falls at least 500 canvas px
    /// in the 8 s after release (penda-preview `sink`).
    public static let calibratedGravityScale: Float = 11

    /// Variant B: calmer drift in larger swirls, weaker confinement, sinking ink that never fades.
    /// For the preview tool only.
    public static let waterB: MaterialParams = {
        var material = waterA
        material.name = "Water B"
        material.vorticity = waterA.vorticity * 0.4
        material.driftStrength = waterA.driftStrength * 0.25
        material.driftScale = 1.2
        material.gravityScale = calibratedGravityScale
        material.inkFade = 0
        return material
    }()

    /// Variant C: calm large swirls, sinking plumes, no fading. The app's Water. Written out in
    /// full (vorticity A × 0.2, drift A × 0.1) so it equals water.json exactly.
    public static let waterC = MaterialParams(
        name: "Water",
        mediumColor: SIMD3(0.953, 0.945, 0.925),
        backgroundGradient: 0.12,
        vorticity: 3,
        velocityFade: 0.15,
        inkFade: 0,
        dropSize: 0.03,
        dropSwirl: 40,
        stirStrength: 25,
        stirRadius: 0.06,
        gravityScale: 11,
        driftStrength: 0.06,
        driftScale: 0.8,
        driftSpeed: 0.04,
        rippleStrength: 0,
        rippleDamping: 0.985,
        refraction: 0.6
    )

    /// Ink in honey (prototype-web/src/materials/honey.ts): thick and slow, no vorticity, motion
    /// stops within about a second, inks barely sink. The Swift copy of Materials/honey.json.
    public static let honey = MaterialParams(
        name: "Honey",
        mediumColor: SIMD3(0.88, 0.62, 0.26),
        backgroundGradient: 0.2,
        vorticity: 0,
        velocityFade: 2.5,
        inkFade: 0.002,
        dropSize: 0.03,
        dropSwirl: 6,
        dropPush: HoneyCalibration.dropPush,
        stirStrength: HoneyCalibration.stirStrength,
        stirRadius: HoneyCalibration.stirRadius,
        stirDrag: HoneyCalibration.stirDrag,
        gravityScale: HoneyCalibration.gravityScale,
        driftStrength: 0.003,
        driftScale: 0.8,
        driftSpeed: 0.04,
        rippleStrength: 0,
        rippleDamping: 0.909,
        refraction: 0.6,
        viscosity: 60,
        viscosityIterations: 40,
        pressureCycles: HoneyCalibration.pressureCycles,
        // Glossy: full shading and a strong edge glow make thick ink read as rounded and shiny.
        light: LightParams(shading: 1, selfShadow: 0.6, edgeGlow: 0.8, grain: 0.08)
    )
}

extension MaterialParams {
    /// Watercolour paper (05-materials.md): warm white cotton paper, absorbent, soft wet edges that
    /// dry darker. The Swift copy of Materials/watercolour-paper.json. Of the liquid fields only the
    /// finger (stirStrength, stirRadius) and the light are used; the rest are neutral.
    public static let watercolourPaper = MaterialParams(
        name: "Watercolour paper",
        mediumColor: SIMD3(0.965, 0.949, 0.918),
        backgroundGradient: 0,
        vorticity: 0,
        velocityFade: 0,
        inkFade: 0,
        dropSize: PaperCalibration.dabSize,
        dropSwirl: 0,
        stirStrength: PaperCalibration.fingerStrength,
        stirRadius: PaperCalibration.fingerRadius,
        driftScale: 0.8,
        light: LightParams(directionDegrees: 225, shading: 0.6, selfShadow: 0, edgeGlow: 0, grain: 0.06,
                           softStudioLight: true, sheen: 0.3),
        paper: PaperParams(toothScale: PaperCalibration.toothScale, toothStrength: PaperCalibration.toothStrength,
                           fibreAnisotropy: PaperCalibration.fibreAnisotropy, paperColourHex: 0xF6F2EA,
                           absorbency: PaperCalibration.absorbency, dryingRate: PaperCalibration.dryingRate,
                           edgeDarkening: PaperCalibration.edgeDarkening, dabSize: PaperCalibration.dabSize,
                           dabWater: PaperCalibration.dabWater, pigmentLoad: PaperCalibration.pigmentLoad,
                           granulation: PaperCalibration.granulation, pigmentDiffusion: PaperCalibration.pigmentDiffusion,
                           dampSpread: PaperCalibration.dampSpread, backrunStrength: PaperCalibration.backrunStrength)
    )
}

extension MaterialParams {
    /// Rice paper (05-materials.md, step 3.25): thin and very absorbent, a very fine tooth and long
    /// fibres in every direction; ink spreads fast, feathers along the fibres and sets almost at
    /// once. The Swift copy of Materials/rice-paper.json.
    public static let ricePaper = MaterialParams(
        name: "Rice paper",
        mediumColor: SIMD3(0.953, 0.933, 0.886),
        backgroundGradient: 0,
        vorticity: 0,
        velocityFade: 0,
        inkFade: 0,
        dropSize: RiceCalibration.dabSize,
        dropSwirl: 0,
        stirStrength: PaperCalibration.fingerStrength,
        stirRadius: PaperCalibration.fingerRadius,
        driftScale: 0.8,
        light: LightParams(directionDegrees: 225, shading: 0.6, selfShadow: 0, edgeGlow: 0, grain: 0.04,
                           softStudioLight: true, sheen: 0.1),
        paper: PaperParams(toothScale: RiceCalibration.toothScale, toothStrength: RiceCalibration.toothStrength,
                           fibreAnisotropy: RiceCalibration.fibreAnisotropy, paperColourHex: 0xF3EEE2,
                           absorbency: RiceCalibration.absorbency, dryingRate: RiceCalibration.dryingRate,
                           edgeDarkening: RiceCalibration.edgeDarkening, dabSize: RiceCalibration.dabSize,
                           dabWater: RiceCalibration.dabWater, pigmentLoad: RiceCalibration.pigmentLoad,
                           granulation: 0, pigmentDiffusion: RiceCalibration.pigmentDiffusion,
                           dampSpread: RiceCalibration.dampSpread, backrunStrength: 0,
                           fibreLayer: RiceCalibration.fibreLayer, brushDraw: RiceCalibration.brushDraw)
    )
}

extension MaterialParams {
    /// Silk (05-materials.md, step 3.39): a very fine, smooth plain weave; dye wicks fast and far
    /// with soft edges, stains like a dye, never granulates, and stops at resist lines. The Swift
    /// copy of Materials/silk.json.
    public static let silk = MaterialParams(
        name: "Silk",
        mediumColor: SIMD3(0.984, 0.973, 0.945),
        backgroundGradient: 0,
        vorticity: 0,
        velocityFade: 0,
        inkFade: 0,
        dropSize: SilkCalibration.dabSize,
        dropSwirl: 0,
        stirStrength: PaperCalibration.fingerStrength,
        stirRadius: PaperCalibration.fingerRadius,
        driftScale: 0.8,
        light: LightParams(directionDegrees: 225, shading: 0.4, selfShadow: 0, edgeGlow: 0, grain: 0.03,
                           softStudioLight: true, sheen: SilkCalibration.sheen),
        paper: PaperParams(toothScale: SilkCalibration.toothScale, toothStrength: SilkCalibration.toothStrength,
                           fibreAnisotropy: 0, paperColourHex: 0xFBF8F1,
                           absorbency: SilkCalibration.absorbency, dryingRate: SilkCalibration.dryingRate,
                           edgeDarkening: SilkCalibration.edgeDarkening, dabSize: SilkCalibration.dabSize,
                           dabWater: SilkCalibration.dabWater, pigmentLoad: SilkCalibration.pigmentLoad,
                           granulation: 0, pigmentDiffusion: SilkCalibration.pigmentDiffusion,
                           dampSpread: SilkCalibration.dampSpread, backrunStrength: 0, fibreLayer: 0, brushDraw: 0,
                           wicking: SilkCalibration.wicking, weave: SilkCalibration.weave, resistLine: true,
                           holding: SilkCalibration.holding)
    )
}

/// Silk's chosen values (step 3.39, SilkTests). The dab is watercolour paper's, so the same drop
/// can be compared on both.
enum SilkCalibration {
    static let toothScale: Float = 3
    static let toothStrength: Float = 0.1
    static let absorbency: Float = 10
    static let dryingRate: Float = 0.01
    static let edgeDarkening: Float = 0.6
    static let dabSize: Float = 0.035
    static let dabWater: Float = 10
    static let pigmentLoad: Float = 1.05
    static let pigmentDiffusion: Float = 2000
    static let dampSpread: Float = 900
    static let wicking: Float = 10
    static let weave: Float = 4
    static let holding: Float = 0.25
    static let sheen: Float = 0.15
}

extension MaterialParams {
    /// Canvas (05-materials.md, step 3.28): primed cotton canvas with opaque, thick paint standing on
    /// it as a relief. The Swift copy of Materials/canvas.json.
    public static let canvas = MaterialParams(
        name: "Canvas",
        mediumColor: SIMD3(0.937, 0.922, 0.886),
        backgroundGradient: 0,
        vorticity: 0,
        velocityFade: 0,
        inkFade: 0,
        dropSize: 0.035,
        dropSwirl: 0,
        stirStrength: 0,
        stirRadius: 0.03,
        driftScale: 0.8,
        light: LightParams(directionDegrees: 225, shading: CanvasCalibration.shading, selfShadow: 0, edgeGlow: 0,
                           grain: 0.04, softStudioLight: true, sheen: CanvasCalibration.sheen),
        paint: PaintParams(canvasColourHex: 0xEFEBE2, weaveSize: CanvasCalibration.weaveSize,
                           weaveStrength: CanvasCalibration.weaveStrength, weaveIrregularity: CanvasCalibration.weaveIrregularity,
                           thickness: CanvasCalibration.thickness, coverDepth: CanvasCalibration.coverDepth,
                           relief: CanvasCalibration.relief, dryingTime: CanvasCalibration.dryingTime,
                           edgeWobble: CanvasCalibration.edgeWobble, ridgeWander: CanvasCalibration.ridgeWander,
                           ridgeVariation: CanvasCalibration.ridgeVariation, thinBreakup: CanvasCalibration.thinBreakup)
    )
}

/// Canvas's chosen values (step 3.28, CanvasTests).
enum CanvasCalibration {
    static let weaveSize: Float = 6
    static let weaveStrength: Float = 0.12
    static let weaveIrregularity: Float = 0.3
    static let thickness: Float = 9.5
    static let coverDepth: Float = 0.12
    static let relief: Float = 1
    static let dryingTime: Float = 240
    static let edgeWobble: Float = 0.3
    static let ridgeWander: Float = 0.4
    static let ridgeVariation: Float = 1
    static let thinBreakup: Float = 0.4
    static let shading: Float = 0.8
    static let sheen: Float = 0.5
}

/// Rice paper's calibrated values (penda-preview `rice-measure`, step 3.25).
enum RiceCalibration {
    static let toothScale: Float = 4
    static let toothStrength: Float = 0.2
    static let fibreAnisotropy: Float = 0.05
    static let absorbency: Float = 1.5
    static let dryingRate: Float = 0.08
    static let edgeDarkening: Float = 0.1
    static let dabSize: Float = 0.035
    static let dabWater: Float = 10
    /// Step 3.26: a round stroke of sumi dries near-black along its centre line (L* 11.7).
    static let pigmentLoad: Float = 1.6
    static let pigmentDiffusion: Float = 1500
    static let dampSpread: Float = 600
    static let fibreLayer: Float = 0.6
    static let brushDraw: Float = 3
}

/// Watercolour paper's calibrated values (penda-preview `paper` and `look --material watercolour-paper`,
/// steps 3.15 and 3.16): a 0.5 s dab spreads to 1.27× its radius and its water is under 2% of its
/// peak at 12 s; the 1 s `wash` at 14 s. The dried wash's outline is 1.44× a circle's, its rim band
/// 12.7 px wide and 1.69× as dense as its inside, its inner half at optical density 0.64; ink 2 of
/// `wetonwet` spreads to 2.2× its dab's radius by 8 s.
enum PaperCalibration {
    static let toothScale: Float = 9
    static let toothStrength: Float = 0.5
    static let fibreAnisotropy: Float = 0.35
    static let absorbency: Float = 0.2
    static let dryingRate: Float = 0.038
    static let edgeDarkening: Float = 0.6
    static let dabSize: Float = 0.035
    static let dabWater: Float = 10
    static let pigmentLoad: Float = 1.05
    static let granulation: Float = 0.1
    static let pigmentDiffusion: Float = 1500
    static let dampSpread: Float = 300
    static let backrunStrength: Float = 0.45
    static let fingerStrength: Float = 2
    static let fingerRadius: Float = 0.03
}

/// Honey's calibrated values (penda-preview `thick --material honey`, step 3.12).
enum HoneyCalibration {
    /// The blue drop of `sink` sinks 60 to 250 canvas px in 16 s.
    static let gravityScale: Float = 2.5
    /// The `droplanding` drop is at least 1.3× taller than wide at 2 s, in one piece.
    static let dropPush: Float = 800
    /// The finger carries the liquid with it (stirDrag) rather than pushing it. Narrower than a
    /// drop, it pulls the `stir` drop out into a crisp ribbon at least 3× its diameter (step 3.13).
    static let stirStrength: Float = 0
    static let stirRadius: Float = 0.02
    static let stirDrag: Float = 0.5
    /// V-cycles per step: after a strong stroke the max |divergence| is 18× below Jacobi 100's (step 3.14).
    static let pressureCycles = 2
}

/// Lighting of the ink in the final picture: shading, self shadow, edge glow, grain and a soft
/// studio light on the background. Every amount is 0...1; 0 turns the effect off.
public struct LightParams: Sendable, Codable, Equatable {
    /// Where the light comes from, in screen space: 0 from the right, 90 from below, 180 from the
    /// left, 270 from above.
    public var directionDegrees: Float
    /// Ink thickness read as height, lit from `directionDegrees` at 35° above the canvas.
    public var shading: Float
    /// Thicker ink between a point and the light darkens it.
    public var selfShadow: Float
    /// Thin ink lets more light through and brightens slightly, never above the background.
    public var edgeGlow: Float
    /// Fixed photographic grain.
    public var grain: Float
    /// The background brightens gently toward the light side, at most 3%.
    public var softStudioLight: Bool
    /// A faint highlight where ripples tilt the surface toward the light; flat water shows none.
    public var sheen: Float
    /// The light's elevation above the canvas, degrees (step 3.48; 90: head-on, straight above).
    /// Not in material files: the light there is always at 35°; previews and measures set it.
    public var elevationDegrees: Float = 35

    /// The keys in material files.
    enum CodingKeys: String, CodingKey {
        case directionDegrees, shading, selfShadow, edgeGlow, grain, softStudioLight, sheen
    }

    public init(directionDegrees: Float = 225, shading: Float = 0.55, selfShadow: Float = 0.40,
                edgeGlow: Float = 0.35, grain: Float = 0.08, softStudioLight: Bool = true, sheen: Float = 0.20) {
        self.sheen = sheen
        self.directionDegrees = directionDegrees
        self.shading = shading
        self.selfShadow = selfShadow
        self.edgeGlow = edgeGlow
        self.grain = grain
        self.softStudioLight = softStudioLight
    }

    /// Every effect off: the picture is exactly the unlit one.
    public static let off = LightParams(shading: 0, selfShadow: 0, edgeGlow: 0, grain: 0, softStudioLight: false, sheen: 0)
}

/// One of the four ink slots, stored in the R, G, B and A channels of the ink field.
public struct InkSlot: Sendable, Equatable, Codable {
    public enum Mode: Sendable, Equatable {
        /// Takes light away per channel (Beer-Lambert).
        case absorb
        /// Blends toward the ink's colour by 1 - exp(-density × strength).
        case scatter(strength: Float)
    }

    /// sRGB colour as 0xRRGGBB.
    public var colorHex: UInt32
    public var mode: Mode
    /// Buoyancy: positive sinks, negative rises; multiplied by the material's `gravityScale`.
    public var weight: Float
    /// Diffusion in dye-grid texels squared per second; 0 means none.
    public var spread: Float
    /// Its deepest colour on paper, layered thickly (sRGB 0xRRGGBB, step 3.21); nil = no limit.
    public var masstoneHex: UInt32?
    /// On paper, whether it settles into the tooth's valleys as it dries (the material's
    /// granulation sets how much; step 3.22).
    public var granulates: Bool = false
    /// On paper, the share of what settles out of water that stains the paper and can never be
    /// lifted again (step 3.24); the rest stays loose.
    public var staining: Float = 0

    public init(colorHex: UInt32, mode: Mode, weight: Float = 1, spread: Float = 0, masstoneHex: UInt32? = nil,
                granulates: Bool = false, staining: Float = 0) {
        self.colorHex = colorHex
        self.mode = mode
        self.weight = weight
        self.spread = spread
        self.masstoneHex = masstoneHex
        self.granulates = granulates
        self.staining = staining
    }

    /// In material files: `{"color": "#2747FF", "mode": "absorb", "scatterStrength": 0, "weight": 1, "spread": 0}`.
    enum CodingKeys: String, CodingKey {
        case color, mode, scatterStrength, weight, spread, masstone, granulates, staining
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let color = try container.decode(String.self, forKey: .color)
        guard color.count == 7, color.hasPrefix("#"), let value = UInt32(color.dropFirst(), radix: 16) else {
            throw DecodingError.dataCorruptedError(forKey: .color, in: container,
                                                   debugDescription: "Ink colour \(color) is not #RRGGBB")
        }
        colorHex = value
        let strength = try container.decode(Float.self, forKey: .scatterStrength)
        switch try container.decode(String.self, forKey: .mode) {
        case "absorb": mode = .absorb
        case "scatter": mode = .scatter(strength: strength)
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .mode, in: container,
                                                   debugDescription: "Ink mode \(other) is not absorb or scatter")
        }
        weight = try container.decode(Float.self, forKey: .weight)
        spread = try container.decode(Float.self, forKey: .spread)
        if let masstone = try container.decodeIfPresent(String.self, forKey: .masstone) {
            guard masstone.count == 7, masstone.hasPrefix("#"), let value = UInt32(masstone.dropFirst(), radix: 16) else {
                throw DecodingError.dataCorruptedError(forKey: .masstone, in: container,
                                                       debugDescription: "Masstone \(masstone) is not #RRGGBB")
            }
            masstoneHex = value
        }
        granulates = try container.decodeIfPresent(Bool.self, forKey: .granulates) ?? false
        staining = try container.decodeIfPresent(Float.self, forKey: .staining) ?? 0
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(String(format: "#%06X", colorHex), forKey: .color)
        switch mode {
        case .absorb:
            try container.encode("absorb", forKey: .mode)
            try container.encode(Float(0), forKey: .scatterStrength)
        case let .scatter(strength):
            try container.encode("scatter", forKey: .mode)
            try container.encode(strength, forKey: .scatterStrength)
        }
        try container.encode(weight, forKey: .weight)
        try container.encode(spread, forKey: .spread)
        if let masstoneHex {
            try container.encode(String(format: "#%06X", masstoneHex), forKey: .masstone)
        }
        if granulates {
            try container.encode(true, forKey: .granulates)
        }
        if staining > 0 {
            try container.encode(staining, forKey: .staining)
        }
    }

    /// Default palette: three absorbing inks and one scattering ink. In Water every ink sinks
    /// equally (weight 1 × gravityScale 1.5 = the prototype's inkWeight) and none spreads.
    public static let defaultPalette: [InkSlot] = [
        InkSlot(colorHex: 0x2747FF, mode: .absorb),
        InkSlot(colorHex: 0xFF2E7E, mode: .absorb),
        InkSlot(colorHex: 0xFFA51F, mode: .absorb),
        InkSlot(colorHex: 0xF4F2ED, mode: .scatter(strength: 1.5)),
    ]
}

extension InkSlot {
    /// Honey's inks (05-materials.md): chocolate, deep red and gold absorb, cream scatters. Chosen
    /// (step 3.12) so that at density 1 over the honey medium every ink, and the medium, is at least
    /// ΔE2000 20 from every other (see HoneyTests). Each colour is what the ink shows at density 1
    /// over white.
    public static let honeyPalette: [InkSlot] = [
        InkSlot(colorHex: 0x361908, mode: .absorb),                  // deep chocolate
        InkSlot(colorHex: 0xB02033, mode: .absorb),                  // deep red
        InkSlot(colorHex: 0xCC8F0E, mode: .absorb),                  // warm gold
        InkSlot(colorHex: 0xFDF5E9, mode: .scatter(strength: 2.1)),  // cream
    ]

    /// Watercolour inks (step 3.15): ultramarine, alizarin and raw sienna absorb, Chinese white
    /// scatters. They do not sink or spread; the water carries them.
    public static let watercolourPalette: [InkSlot] = [
        InkSlot(colorHex: 0x2A3F9E, mode: .absorb, weight: 0, masstoneHex: 0x1C2366, granulates: true, staining: 0.2),   // ultramarine
        InkSlot(colorHex: 0xB3263E, mode: .absorb, weight: 0, masstoneHex: 0x5E1020, staining: 0.6),   // alizarin
        InkSlot(colorHex: 0xC27A2C, mode: .absorb, weight: 0, masstoneHex: 0x6B3A12, granulates: true, staining: 0.3),   // raw sienna
        InkSlot(colorHex: 0xFAF9F4, mode: .scatter(strength: 1.5), weight: 0),  // Chinese white
    ]

    /// Rice paper's inks (step 3.25): sumi black, indigo, vermilion and a white; all stain strongly.
    public static let ricePalette: [InkSlot] = [
        InkSlot(colorHex: 0x1A1A1C, mode: .absorb, weight: 0, masstoneHex: 0x0B0B0C, staining: 0.7),   // sumi black
        InkSlot(colorHex: 0x2B3A5C, mode: .absorb, weight: 0, staining: 0.7),   // indigo
        InkSlot(colorHex: 0xC23B22, mode: .absorb, weight: 0, staining: 0.7),   // vermilion
        InkSlot(colorHex: 0xFAF9F4, mode: .scatter(strength: 1.5), weight: 0, staining: 0.7),  // white
    ]
}

extension InkSlot {
    /// Silk's dyes (step 3.39): transparent, bright, fixed in the silk as they dry (staining 1, so
    /// nothing lifts), none granulates.
    public static let silkPalette: [InkSlot] = [
        InkSlot(colorHex: 0xD21F3C, mode: .absorb, weight: 0, staining: 1),   // crimson
        InkSlot(colorHex: 0x1F4FB4, mode: .absorb, weight: 0, staining: 1),   // cobalt blue
        InkSlot(colorHex: 0xF2B705, mode: .absorb, weight: 0, staining: 1),   // golden yellow
        InkSlot(colorHex: 0xFAF9F4, mode: .scatter(strength: 1.5), weight: 0, staining: 1),  // white
    ]
}

extension InkSlot {
    /// Canvas's paints (step 3.28): titanium white, ultramarine, cadmium red and yellow ochre, all
    /// opaque (on canvas a slot's colour is the paint's own; the mode is not used).
    public static let canvasPalette: [InkSlot] = [
        InkSlot(colorHex: 0xF4F2EC, mode: .absorb, weight: 0),   // titanium white
        InkSlot(colorHex: 0x233A8F, mode: .absorb, weight: 0),   // ultramarine
        InkSlot(colorHex: 0xC8281E, mode: .absorb, weight: 0),   // cadmium red
        InkSlot(colorHex: 0xC99A3C, mode: .absorb, weight: 0),   // yellow ochre
    ]
}

/// The ground of a paint material and how its paint lies on it (step 3.28): a primed canvas
/// weave, opaque paint standing on it with a thickness, drying slowly.
public struct PaintParams: Sendable, Equatable, Codable {
    /// The primed canvas's colour, sRGB 0xRRGGBB.
    public var canvasColourHex: UInt32
    /// Canvas px per thread of the weave.
    public var weaveSize: Float
    /// How high the weave stands in the light, and so how much shows through thin paint (0...1).
    public var weaveStrength: Float
    /// How unevenly the threads are spun and laid: width, height and position (0: perfectly even).
    public var weaveIrregularity: Float
    /// Paint thickness a full default brush lays, in canvas px of height.
    public var thickness: Float
    /// Paint this thick (canvas px) covers 63% of what is below; three times it covers 95%.
    public var coverDepth: Float
    /// How strongly the paint's relief shows in the light (1: its true slope).
    public var relief: Float
    /// Seconds for wet paint's wetness to fall to 37%.
    public var dryingTime: Float
    /// How far a stroke's edge wobbles in from the brush's edge, as a share of its half width (step 3.29).
    public var edgeWobble: Float
    /// How far each bristle ridge wanders sideways along a stroke, in clump spacings (step 3.30).
    public var ridgeWander: Float
    /// How much ridges rise, fall and fade out along a stroke, 0...1 (step 3.30).
    public var ridgeVariation: Float
    /// Share of organic noise (against the weave) in where thin paint catches, 0...1 (step 3.30).
    public var thinBreakup: Float
    /// Irregular threads (step 3.34, values since step 3.54): each thread's own thickness spread
    /// (±share), how much thicker a slub is (share), and where in the slub noise's 0...1 range slubs
    /// begin (lower: more slubs; they are full 0.17 above it). Canvas's values are the defaults; a
    /// file states them only when they differ (linen, step 3.54).
    public var threadThickness: Float = PaintParams.defaultThreadThickness
    public var slubRise: Float = PaintParams.defaultSlubRise
    public var slubFrom: Float = PaintParams.defaultSlubFrom
    public static let defaultThreadThickness: Float = 0.2
    public static let defaultSlubRise: Float = 0.35
    public static let defaultSlubFrom: Float = 0.68
    /// Where slubs are full in the slub noise's range.
    public var slubTo: Float { slubFrom + 0.17 }
    /// The soft weave catch of thin paint (step 3.32; a material value since step 3.55): the
    /// ramp's half width in catch height, widened where the catch height changes faster than over
    /// `catchPixels` canvas px, so the catch never aliases into single-cell dots. Canvas's values
    /// are the defaults; a file states them only when they differ (linen, whose finer threads span
    /// fewer cells).
    public var catchPixels: Float = PaintParams.defaultCatchPixels
    public var catchSoftness: Float = PaintParams.defaultCatchSoftness
    public static let defaultCatchPixels: Float = 2
    public static let defaultCatchSoftness: Float = 0.25
    /// Wet blending (step 4.6, the 3.35 pickup's rate until then a shader constant): the share of
    /// wet paint's height a bristle at full touch lifts per stamp, before its own share (up to
    /// 1.25×). 0.8 makes the heaviest bristle lift all of it, so that is also the most.
    public var pickupRate: Float = PaintParams.defaultPickupRate
    /// How wet fresh paint is when it is laid, 0...1 (step 4.6; 1 until then). Wetter paint blends
    /// longer before it dries.
    public var depositWetness: Float = PaintParams.defaultDepositWetness
    public static let defaultPickupRate: Float = 0.8
    public static let defaultDepositWetness: Float = 1

    public init(canvasColourHex: UInt32, weaveSize: Float, weaveStrength: Float, weaveIrregularity: Float,
                thickness: Float, coverDepth: Float, relief: Float, dryingTime: Float, edgeWobble: Float,
                ridgeWander: Float, ridgeVariation: Float, thinBreakup: Float,
                threadThickness: Float = PaintParams.defaultThreadThickness, slubRise: Float = PaintParams.defaultSlubRise,
                slubFrom: Float = PaintParams.defaultSlubFrom) {
        self.threadThickness = threadThickness
        self.slubRise = slubRise
        self.slubFrom = slubFrom
        self.edgeWobble = edgeWobble
        self.ridgeWander = ridgeWander
        self.ridgeVariation = ridgeVariation
        self.thinBreakup = thinBreakup
        self.canvasColourHex = canvasColourHex
        self.weaveSize = weaveSize
        self.weaveStrength = weaveStrength
        self.weaveIrregularity = weaveIrregularity
        self.thickness = thickness
        self.coverDepth = coverDepth
        self.relief = relief
        self.dryingTime = dryingTime
    }

    enum CodingKeys: String, CodingKey {
        case canvasColour, weaveSize, weaveStrength, weaveIrregularity, thickness, coverDepth, relief, dryingTime, edgeWobble
        case ridgeWander, ridgeVariation, thinBreakup, threadThickness, slubRise, slubFrom
        case catchPixels, catchSoftness, pickupRate, depositWetness
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let colour = try container.decode(String.self, forKey: .canvasColour)
        guard colour.count == 7, colour.hasPrefix("#"), let value = UInt32(colour.dropFirst(), radix: 16) else {
            throw DecodingError.dataCorruptedError(forKey: .canvasColour, in: container,
                                                   debugDescription: "Canvas colour \(colour) is not #RRGGBB")
        }
        canvasColourHex = value
        weaveSize = try container.decode(Float.self, forKey: .weaveSize)
        weaveStrength = try container.decode(Float.self, forKey: .weaveStrength)
        weaveIrregularity = try container.decode(Float.self, forKey: .weaveIrregularity)
        thickness = try container.decode(Float.self, forKey: .thickness)
        coverDepth = try container.decode(Float.self, forKey: .coverDepth)
        relief = try container.decode(Float.self, forKey: .relief)
        dryingTime = try container.decode(Float.self, forKey: .dryingTime)
        edgeWobble = try container.decode(Float.self, forKey: .edgeWobble)
        ridgeWander = try container.decode(Float.self, forKey: .ridgeWander)
        ridgeVariation = try container.decode(Float.self, forKey: .ridgeVariation)
        thinBreakup = try container.decode(Float.self, forKey: .thinBreakup)
        threadThickness = try container.decodeIfPresent(Float.self, forKey: .threadThickness) ?? Self.defaultThreadThickness
        slubRise = try container.decodeIfPresent(Float.self, forKey: .slubRise) ?? Self.defaultSlubRise
        slubFrom = try container.decodeIfPresent(Float.self, forKey: .slubFrom) ?? Self.defaultSlubFrom
        catchPixels = try container.decodeIfPresent(Float.self, forKey: .catchPixels) ?? Self.defaultCatchPixels
        catchSoftness = try container.decodeIfPresent(Float.self, forKey: .catchSoftness) ?? Self.defaultCatchSoftness
        pickupRate = try container.decodeIfPresent(Float.self, forKey: .pickupRate) ?? Self.defaultPickupRate
        depositWetness = try container.decodeIfPresent(Float.self, forKey: .depositWetness) ?? Self.defaultDepositWetness
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(String(format: "#%06X", canvasColourHex), forKey: .canvasColour)
        try container.encode(weaveSize, forKey: .weaveSize)
        try container.encode(weaveStrength, forKey: .weaveStrength)
        try container.encode(weaveIrregularity, forKey: .weaveIrregularity)
        try container.encode(thickness, forKey: .thickness)
        try container.encode(coverDepth, forKey: .coverDepth)
        try container.encode(relief, forKey: .relief)
        try container.encode(dryingTime, forKey: .dryingTime)
        try container.encode(edgeWobble, forKey: .edgeWobble)
        try container.encode(ridgeWander, forKey: .ridgeWander)
        try container.encode(ridgeVariation, forKey: .ridgeVariation)
        try container.encode(thinBreakup, forKey: .thinBreakup)
        if threadThickness != Self.defaultThreadThickness { try container.encode(threadThickness, forKey: .threadThickness) }
        if slubRise != Self.defaultSlubRise { try container.encode(slubRise, forKey: .slubRise) }
        if slubFrom != Self.defaultSlubFrom { try container.encode(slubFrom, forKey: .slubFrom) }
        if catchPixels != Self.defaultCatchPixels { try container.encode(catchPixels, forKey: .catchPixels) }
        if catchSoftness != Self.defaultCatchSoftness { try container.encode(catchSoftness, forKey: .catchSoftness) }
        if pickupRate != Self.defaultPickupRate { try container.encode(pickupRate, forKey: .pickupRate) }
        if depositWetness != Self.defaultDepositWetness { try container.encode(depositWetness, forKey: .depositWetness) }
    }
}

/// The paper of a surface material and how water and pigment behave on it (step 3.15).
public struct PaperParams: Sendable, Equatable, Codable {
    /// Size of the paper's tooth (its grain of bumps and fibres), in canvas pixels.
    public var toothScale: Float
    /// How strongly the tooth shows in the light, steers the water and decides where pigment settles (0...1).
    public var toothStrength: Float
    /// How much the fibres line up along one direction (0: no bias, 1: long parallel fibres).
    public var fibreAnisotropy: Float
    /// The paper's colour, sRGB 0xRRGGBB.
    public var paperColourHex: UInt32
    /// Water soaked into the paper per second, while the paper can still take some.
    public var absorbency: Float
    /// Water evaporated per second.
    public var dryingRate: Float
    /// How strongly evaporation at the edge of a wash draws water and pigment outward, so the dried
    /// wash is darker at its rim (0: not at all).
    public var edgeDarkening: Float
    /// A wet dab's radius as a fraction of the canvas short side; it grows while held, like a drop.
    public var dabSize: Float
    /// Water a held dab adds per second at its centre, as the water there approaches full depth (1).
    public var dabWater: Float
    /// Pigment per unit of water a dab or wet stroke carries in the current ink.
    public var pigmentLoad: Float
    /// How strongly pigment settles into the paper's tooth as it dries (0: a flat wash dries smooth;
    /// higher values gather it in the tooth's valleys), for inks that granulate (step 3.22).
    public var granulation: Float
    /// Spread of pigment through standing water, in canvas px² per second, in water deeper than the
    /// engine's deep depth (less in shallower water): ink dropped into a wet wash blooms outward.
    public var pigmentDiffusion: Float
    /// Spread of pigment from water into damp paper beside it (no standing water), in canvas px² per
    /// second at full dampness: the feathery fringe of a bloom.
    public var dampSpread: Float
    /// Backruns (step 3.23): how strongly water landing in a damp wash, past its shine, runs out
    /// into it, lifting the loose pigment and leaving it at a dark, branching edge. 0 turns them off.
    public var backrunStrength: Float
    /// Long fibres laid through the paper (step 3.25, rice paper): how many there are and how
    /// strongly wet paper wicks along them, so ink feathers out along the fibres (0: none).
    public var fibreLayer: Float
    /// Water a brush held still lets out into the paper, as depth per second under it at a full
    /// load (step 3.25: thirsty rice paper draws ink from a resting brush). 0: a still brush lays
    /// nothing more.
    public var brushDraw: Float
    /// How readily water wicks into dry fibres (step 3.39, silk): the wetting front moves on in water
    /// this many times shallower than on paper (1: paper).
    public var wicking: Float
    /// A woven surface (step 3.39, silk): the thread width in canvas px of a fine plain weave that
    /// replaces the paper's fibres (0: paper, no weave).
    public var weave: Float
    /// The surface takes resist lines (step 3.39, silk gutta): water and pigment never cross them.
    public var resistLine: Bool
    /// How much water the surface holds when saturated, as a multiple of paper's (step 3.39: thin
    /// silk holds little, so the same drop wicks much further; 1: paper).
    public var holding: Float

    public init(toothScale: Float, toothStrength: Float, fibreAnisotropy: Float, paperColourHex: UInt32,
                absorbency: Float, dryingRate: Float, edgeDarkening: Float, dabSize: Float, dabWater: Float,
                pigmentLoad: Float, granulation: Float, pigmentDiffusion: Float, dampSpread: Float,
                backrunStrength: Float = 0, fibreLayer: Float = 0, brushDraw: Float = 0,
                wicking: Float = 1, weave: Float = 0, resistLine: Bool = false, holding: Float = 1) {
        self.toothScale = toothScale
        self.toothStrength = toothStrength
        self.fibreAnisotropy = fibreAnisotropy
        self.paperColourHex = paperColourHex
        self.absorbency = absorbency
        self.dryingRate = dryingRate
        self.edgeDarkening = edgeDarkening
        self.dabSize = dabSize
        self.dabWater = dabWater
        self.pigmentLoad = pigmentLoad
        self.granulation = granulation
        self.pigmentDiffusion = pigmentDiffusion
        self.dampSpread = dampSpread
        self.backrunStrength = backrunStrength
        self.fibreLayer = fibreLayer
        self.brushDraw = brushDraw
        self.wicking = wicking
        self.weave = weave
        self.resistLine = resistLine
        self.holding = holding
    }

    enum CodingKeys: String, CodingKey {
        case toothScale, toothStrength, fibreAnisotropy, paperColour, absorbency, dryingRate, edgeDarkening
        case dabSize, dabWater, pigmentLoad, granulation, pigmentDiffusion, dampSpread, backrunStrength, fibreLayer, brushDraw
        case wicking, weave, resistLine, holding
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let colour = try container.decode(String.self, forKey: .paperColour)
        guard colour.count == 7, colour.hasPrefix("#"), let value = UInt32(colour.dropFirst(), radix: 16) else {
            throw DecodingError.dataCorruptedError(forKey: .paperColour, in: container,
                                                   debugDescription: "Paper colour \(colour) is not #RRGGBB")
        }
        paperColourHex = value
        toothScale = try container.decode(Float.self, forKey: .toothScale)
        toothStrength = try container.decode(Float.self, forKey: .toothStrength)
        fibreAnisotropy = try container.decode(Float.self, forKey: .fibreAnisotropy)
        absorbency = try container.decode(Float.self, forKey: .absorbency)
        dryingRate = try container.decode(Float.self, forKey: .dryingRate)
        edgeDarkening = try container.decode(Float.self, forKey: .edgeDarkening)
        dabSize = try container.decode(Float.self, forKey: .dabSize)
        dabWater = try container.decode(Float.self, forKey: .dabWater)
        pigmentLoad = try container.decode(Float.self, forKey: .pigmentLoad)
        granulation = try container.decode(Float.self, forKey: .granulation)
        pigmentDiffusion = try container.decode(Float.self, forKey: .pigmentDiffusion)
        dampSpread = try container.decode(Float.self, forKey: .dampSpread)
        backrunStrength = try container.decodeIfPresent(Float.self, forKey: .backrunStrength) ?? 0
        fibreLayer = try container.decodeIfPresent(Float.self, forKey: .fibreLayer) ?? 0
        brushDraw = try container.decodeIfPresent(Float.self, forKey: .brushDraw) ?? 0
        wicking = try container.decodeIfPresent(Float.self, forKey: .wicking) ?? 1
        weave = try container.decodeIfPresent(Float.self, forKey: .weave) ?? 0
        resistLine = try container.decodeIfPresent(Bool.self, forKey: .resistLine) ?? false
        holding = try container.decodeIfPresent(Float.self, forKey: .holding) ?? 1
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(toothScale, forKey: .toothScale)
        try container.encode(toothStrength, forKey: .toothStrength)
        try container.encode(fibreAnisotropy, forKey: .fibreAnisotropy)
        try container.encode(String(format: "#%06X", paperColourHex), forKey: .paperColour)
        try container.encode(absorbency, forKey: .absorbency)
        try container.encode(dryingRate, forKey: .dryingRate)
        try container.encode(edgeDarkening, forKey: .edgeDarkening)
        try container.encode(dabSize, forKey: .dabSize)
        try container.encode(dabWater, forKey: .dabWater)
        try container.encode(pigmentLoad, forKey: .pigmentLoad)
        try container.encode(granulation, forKey: .granulation)
        try container.encode(pigmentDiffusion, forKey: .pigmentDiffusion)
        try container.encode(dampSpread, forKey: .dampSpread)
        try container.encode(backrunStrength, forKey: .backrunStrength)
        try container.encode(fibreLayer, forKey: .fibreLayer)
        try container.encode(brushDraw, forKey: .brushDraw)
        // Silk's fields (step 3.39), only where they differ from paper's.
        if wicking != 1 { try container.encode(wicking, forKey: .wicking) }
        if weave != 0 { try container.encode(weave, forKey: .weave) }
        if resistLine { try container.encode(resistLine, forKey: .resistLine) }
        if holding != 1 { try container.encode(holding, forKey: .holding) }
    }
}

/// A liquid seen from above (step 3.41): a general mode of FluidSimulation (no gravity, buoyancy or
/// drift; the finger stirs the surface), shared by every top-view liquid.
public struct TopViewParams: Sendable, Equatable, Codable {
    /// Extra velocity dissipation per second, on top of velocityFade: a light drag from the
    /// surface's skin, so motion settles calmly.
    public var surfaceDrag: Float
    /// Coloured oil floating on the water, never mixing with it; nil for none.
    public var oil: OilParams?
    /// Marbling paint on thickened water (step 3.43); nil for none. Not with oil.
    public var marbling: MarblingParams?

    public init(surfaceDrag: Float, oil: OilParams? = nil, marbling: MarblingParams? = nil) {
        self.surfaceDrag = surfaceDrag
        self.oil = oil
        self.marbling = marbling
    }
}

/// Marbling (ebru, step 3.43): paint floating on thickened water, moved by area-keeping maps
/// (Jaffer's mathematical marbling, see Marbling.metal). Lengths are canvas px.
public struct MarblingParams: Sendable, Equatable, Codable {
    /// The paint colours (sRGB), 1 to 8; the selected ink slot picks one. `clear` (the file's
    /// "clear", step 3.54) is a drop of surfactant: it pushes the rings like paint, but is water.
    public var palette: [UInt32]
    /// The palette entry of a clear drop.
    public static let clear: UInt32 = 0xFF00_0000
    /// How the clear drop shows in a swatch (the water's own colour), sRGB.
    public static let clearSwatch: UInt32 = 0xE3E3DE
    /// How long a drop takes to spread to its full size, seconds.
    public var spreadTime: Float
    /// How far the stylus pulls paint on its path (the shift z).
    public var stylusShift: Float
    /// How far each of the rake's tines pulls paint on its own line.
    public var combShift: Float
    /// The stylus's shift falls off smoothly across its line (step 3.45), as
    /// falloffBase^((d / falloffLength)²): to `falloffBase` of itself at `falloffLength`, with no
    /// cusp on the line itself.
    public var falloffLength: Float
    public var falloffBase: Float
    /// The comb is a rake (step 3.44): tines this far apart across the drag, spanning the whole
    /// tray, one operation per pull. Each tine's shift falls off over `combFalloff`, well under the
    /// spacing, so each pulls its own narrow feather.
    public var combSpacing: Float
    public var combFalloff: Float
    /// Sheen of the paint film: how much of the overhead light it reflects (very faint).
    public var sheen: Float
    /// How much wider than its drop size a drop spreads (step 3.54): 1 on size (thickened water),
    /// more on plain water (suminagashi). A file states it only when it is not 1.
    public var spread: Float = 1
    /// A very slow ambient swirl of the water (step 3.54, suminagashi), its top speed in canvas px
    /// per second: a large differential rotation, so it keeps every area. 0 (marbling): none. A
    /// file states it only when it is not 0.
    public var drift: Float = 0
    /// Each drop lands off where it was placed (step 3.55, suminagashi: the hand is never exact):
    /// by `jitter` canvas px at most and 3/8 of it at least, in a direction and by an amount fixed
    /// per drop (its count since the tray was cleared). 0 (marbling): exactly where placed. A file
    /// states it only when it is not 0.
    public var jitter: Float = 0

    /// Whether the rake does anything: not with no comb shift (suminagashi, step 3.54).
    public var hasRake: Bool { combShift > 0 }

    public init(palette: [UInt32], spreadTime: Float, stylusShift: Float, combShift: Float, falloffLength: Float,
                falloffBase: Float, combSpacing: Float, combFalloff: Float, sheen: Float, spread: Float = 1, drift: Float = 0,
                jitter: Float = 0) {
        self.spread = spread
        self.drift = drift
        self.jitter = jitter
        self.palette = palette
        self.spreadTime = spreadTime
        self.stylusShift = stylusShift
        self.combShift = combShift
        self.falloffLength = falloffLength
        self.falloffBase = falloffBase
        self.combSpacing = combSpacing
        self.combFalloff = combFalloff
        self.sheen = sheen
    }

    enum CodingKeys: String, CodingKey {
        case palette, spreadTime, stylusShift, combShift, falloffLength, falloffBase, combSpacing, combFalloff, sheen
        case spread, drift, jitter
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let hex = try container.decode([String].self, forKey: .palette)
        palette = try hex.map { text in
            if text == "clear" { return Self.clear }
            guard text.hasPrefix("#"), text.count == 7, let value = UInt32(text.dropFirst(), radix: 16) else {
                throw DecodingError.dataCorruptedError(forKey: .palette, in: container, debugDescription: "\(text) is not #RRGGBB")
            }
            return value
        }
        spreadTime = try container.decode(Float.self, forKey: .spreadTime)
        stylusShift = try container.decode(Float.self, forKey: .stylusShift)
        combShift = try container.decode(Float.self, forKey: .combShift)
        falloffLength = try container.decode(Float.self, forKey: .falloffLength)
        falloffBase = try container.decode(Float.self, forKey: .falloffBase)
        combSpacing = try container.decode(Float.self, forKey: .combSpacing)
        combFalloff = try container.decode(Float.self, forKey: .combFalloff)
        sheen = try container.decode(Float.self, forKey: .sheen)
        spread = try container.decodeIfPresent(Float.self, forKey: .spread) ?? 1
        drift = try container.decodeIfPresent(Float.self, forKey: .drift) ?? 0
        jitter = try container.decodeIfPresent(Float.self, forKey: .jitter) ?? 0
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(palette.map { $0 == Self.clear ? "clear" : String(format: "#%06X", $0) }, forKey: .palette)
        try container.encode(spreadTime, forKey: .spreadTime)
        try container.encode(stylusShift, forKey: .stylusShift)
        try container.encode(combShift, forKey: .combShift)
        try container.encode(falloffLength, forKey: .falloffLength)
        try container.encode(falloffBase, forKey: .falloffBase)
        try container.encode(combSpacing, forKey: .combSpacing)
        try container.encode(combFalloff, forKey: .combFalloff)
        try container.encode(sheen, forKey: .sheen)
        if spread != 1 { try container.encode(spread, forKey: .spread) }
        if drift != 0 { try container.encode(drift, forKey: .drift) }
        if jitter != 0 { try container.encode(jitter, forKey: .jitter) }
    }

    /// The traditional palette: indigo, madder red, ochre, white, black, green earth.
    public static let traditionalPalette: [UInt32] = [0x2E3A6B, 0xA8322D, 0xC9942E, 0xF2EEE4, 0x1F1D1C, 0x6F7F5A]
}

/// Oil on water (step 3.41). The ink slots hold the oil: each slot's density is the fraction of
/// the cell filled with oil of that slot's colour, and their sum is the oil fraction (0 water, 1
/// oil). The ink advection's balance keeps each slot's total, so the oil's volume is kept; colours
/// mix only where oil meets oil.
public struct OilParams: Sendable, Equatable, Codable {
    /// Surface tension, in canvas px³ per second squared (the liquids' density is 1): pulls oil
    /// round and makes touching drops merge.
    public var surfaceTension: Float
    /// The interface's thickness scale ε of the sharpening (conservative phase field), in dye
    /// texels: its 10–90% width is about 4.4 ε.
    public var interfaceWidth: Float
    /// Sharpening pseudo-time per simulation step, in dye texels (how fast a smeared interface is
    /// pulled back to its width); passes of it per step.
    public var sharpening: Float
    public var sharpeningPasses: Int
    /// How deeply a lens tints what is under it: absorbance of the oil's colour per unit of oil.
    public var lensDepth: Float
    /// How much of the oil's own colour a lens shows over the water, 0...1.
    public var lensBody: Float
    /// Brightness of the thin refractive rim, in linear light.
    public var rimBrightness: Float
    /// Darkening of the band just inside a lens's edge, 0...1.
    public var edgeDarkening: Float

    public init(surfaceTension: Float, interfaceWidth: Float, sharpening: Float, sharpeningPasses: Int,
                lensDepth: Float, lensBody: Float, rimBrightness: Float, edgeDarkening: Float) {
        self.surfaceTension = surfaceTension
        self.interfaceWidth = interfaceWidth
        self.sharpening = sharpening
        self.sharpeningPasses = sharpeningPasses
        self.lensDepth = lensDepth
        self.lensBody = lensBody
        self.rimBrightness = rimBrightness
        self.edgeDarkening = edgeDarkening
    }
}

/// Oil on water's chosen values (step 3.41, OilTests).
enum OilCalibration {
    static let velocityFade: Float = 0.5
    static let surfaceDrag: Float = 1.5
    static let surfaceTension: Float = 1_000_000
    static let interfaceWidth: Float = 0.5
    static let sharpening: Float = 0.25
    static let sharpeningPasses = 8
    /// A little viscosity damps capillary waves at the grid scale, which a surface tension this
    /// strong would otherwise drive unstable at a 1/120 s step.
    static let viscosity: Float = 10
    /// Gentler than water's finger (25): oil stretches into ribbons that pinch off, rather than
    /// shredding into films thinner than the interface.
    static let stirStrength: Float = 10
    static let stirRadius: Float = 0.04
}

extension MaterialParams {
    /// Oil on water (05-materials.md, step 3.41), seen from above: coloured oil lenses floating on
    /// calm water in a porcelain tray (step 3.42). The Swift copy of Materials/oil-on-water.json.
    public static let oilOnWater = MaterialParams(
        name: "Oil on water",
        mediumColor: SIMD3(0.88, 0.86, 0.81),
        backgroundGradient: 0.04,
        vorticity: 0,
        velocityFade: OilCalibration.velocityFade,
        inkFade: 0,
        dropSize: 0.0116,
        dropSwirl: 0,
        stirStrength: OilCalibration.stirStrength,
        stirRadius: OilCalibration.stirRadius,
        refraction: 1,
        viscosity: OilCalibration.viscosity,
        viscosityIterations: 20,
        pressureCycles: 2,
        light: LightParams(directionDegrees: 225, shading: 0, selfShadow: 0, edgeGlow: 0, grain: 0.04,
                           softStudioLight: true, sheen: 0),
        topView: TopViewParams(surfaceDrag: OilCalibration.surfaceDrag,
                               oil: OilParams(surfaceTension: OilCalibration.surfaceTension,
                                              interfaceWidth: OilCalibration.interfaceWidth,
                                              sharpening: OilCalibration.sharpening,
                                              sharpeningPasses: OilCalibration.sharpeningPasses,
                                              lensDepth: 1.6, lensBody: 0.15, rimBrightness: 0.6, edgeDarkening: 0.2))
    )

    /// Marbling (ebru, step 3.43), seen from above: paint films on thickened water in the 3.42
    /// porcelain tray. The Swift copy of Materials/marbling.json. Only the look and the dropper's
    /// size are read from the liquid's own values; MarblingSimulation moves the paint.
    public static let marbling = MaterialParams(
        name: "Marbling",
        mediumColor: SIMD3(0.88, 0.86, 0.81),
        backgroundGradient: 0.04,
        vorticity: 0,
        velocityFade: 1,
        inkFade: 0,
        dropSize: 0.02,
        dropSwirl: 0,
        stirStrength: 0,
        stirRadius: 0.02,
        light: LightParams(directionDegrees: 225, shading: 0, selfShadow: 0, edgeGlow: 0, grain: 0.04,
                           softStudioLight: true, sheen: 0),
        topView: TopViewParams(surfaceDrag: 0,
                               marbling: MarblingParams(palette: MarblingParams.traditionalPalette, spreadTime: 0.4,
                                                        stylusShift: 30, combShift: 72, falloffLength: 40, falloffBase: 0.5,
                                                        combSpacing: 24, combFalloff: 8, sheen: 0.04))
    )
}

extension InkSlot {
    /// Oil on water's oils (step 3.41): amber, teal, rose and violet, all tinting (absorb).
    public static let oilPalette: [InkSlot] = [
        InkSlot(colorHex: 0xE09A2B, mode: .absorb, weight: 0),   // amber
        InkSlot(colorHex: 0x1E9C94, mode: .absorb, weight: 0),   // teal
        InkSlot(colorHex: 0xD0506E, mode: .absorb, weight: 0),   // rose
        InkSlot(colorHex: 0x6A55C2, mode: .absorb, weight: 0),   // violet
    ]

    /// Marbling's first four paints as ink slots (step 3.43), for the parts of the app that use four
    /// slots; the full palette is MarblingParams.palette.
    public static let marblingPalette: [InkSlot] = MarblingParams.traditionalPalette.prefix(4).map {
        InkSlot(colorHex: $0, mode: .absorb, weight: 0)
    }
}

// MARK: - Presets (step 3.54)

extension MaterialParams {
    /// Linen (preset of Canvas, step 3.54): primed linen, a finer weave (5 px a thread since step
    /// 3.55, canvas 6; 4 px aliased the dry brush's catch into a dot screen) of more irregular
    /// threads, thicker and thinner and with more slubs, on a slightly warmer off-white ground.
    /// Paint behaves exactly as on Canvas. The Swift copy of Materials/linen.json.
    public static let linen: MaterialParams = {
        var material = canvas
        material.name = "Linen"
        material.mediumColor = SIMD3(0.937, 0.902, 0.839)
        material.paint?.canvasColourHex = 0xEFE6D6
        material.paint?.weaveSize = 5
        material.paint?.threadThickness = 0.35
        material.paint?.slubRise = 0.45
        material.paint?.slubFrom = 0.58
        material.paint?.catchPixels = 4
        material.paint?.thinBreakup = 0.6
        return material
    }()

    /// Milk in tea (preset of Water, step 3.54): transparent amber tea, deeper at the bottom; its
    /// only ink is milk (every slot), white and scattering, a little denser than the tea, so it
    /// sinks slowly and billows into soft clouds. Moves as Water does. The Swift copy of
    /// Materials/milk-in-tea.json.
    public static let milkInTea: MaterialParams = {
        var material = water
        material.name = "Milk in tea"
        material.mediumColor = SIMD3(0.8, 0.55, 0.3)
        material.backgroundGradient = 0.2
        return material
    }()

    /// Suminagashi (preset of Marbling, step 3.54): ink floating on plain water, not size, so drops
    /// spread wider; small drops of sumi, indigo and iron red alternate with clear drops into fine
    /// concentric rings, which a very slow swirl of the water bends. The stylus works; the rake
    /// does nothing. The Swift copy of Materials/suminagashi.json.
    public static let suminagashi: MaterialParams = {
        var material = marbling
        material.name = "Suminagashi"
        material.mediumColor = SIMD3(0.89, 0.89, 0.87)
        material.dropSize = 0.008
        material.topView = TopViewParams(surfaceDrag: 0,
                                         marbling: MarblingParams(palette: InkSlot.suminagashiColours, spreadTime: 0.6,
                                                                  stylusShift: 30, combShift: 0, falloffLength: 40, falloffBase: 0.5,
                                                                  combSpacing: 24, combFalloff: 8, sheen: 0.03, spread: 1.6, drift: 3,
                                                                  jitter: 8))
        return material
    }()
}

extension InkSlot {
    /// Milk (step 3.54): white, scattering, a little denser than the tea (weight 0.4: Water's inks
    /// are 1), softening as it billows. Every slot is milk.
    public static let milk = InkSlot(colorHex: 0xFBF8F1, mode: .scatter(strength: 2.5), weight: 0.4, spread: 4)
    public static let milkPalette: [InkSlot] = [milk, milk, milk, milk]

    /// In a liquid, the slot a dropper with ink slot `slot` (0...3) lays: slot 4 if `slot` repeats
    /// slot 4's scattering ink (MaterialDefinition.dropSlot), else `slot`.
    public static func dropSlot(_ slot: Int, in inks: [InkSlot]) -> Int {
        guard slot >= 0, slot < 3, inks.count == 4, case .scatter = inks[3].mode, inks[slot] == inks[3] else { return slot }
        return 3
    }

    /// Suminagashi's paints (step 3.54): sumi black, indigo, iron red (bengara) and a clear drop.
    public static let suminagashiColours: [UInt32] = [0x1B1B1D, 0x2A3A66, 0x9A3F2B, MarblingParams.clear]
    /// As ink slots: the clear drop shows as the water's own colour.
    public static let suminagashiPalette: [InkSlot] = suminagashiColours.map {
        InkSlot(colorHex: $0 == MarblingParams.clear ? MarblingParams.clearSwatch : $0, mode: .absorb, weight: 0)
    }
}

/// The state hash reads the paint's CPU state as text (`dump`), and that holds these values (the
/// weave version). The wet pickup rate and fresh paint's wetness (step 4.6) show only when they
/// differ from their bundled values, so the text, and every pinned hash, is what it was before them.
extension PaintParams: CustomReflectable {
    public var customMirror: Mirror {
        var children: [(label: String?, value: Any)] = [
            ("canvasColourHex", canvasColourHex), ("weaveSize", weaveSize), ("weaveStrength", weaveStrength),
            ("weaveIrregularity", weaveIrregularity), ("thickness", thickness), ("coverDepth", coverDepth),
            ("relief", relief), ("dryingTime", dryingTime), ("edgeWobble", edgeWobble), ("ridgeWander", ridgeWander),
            ("ridgeVariation", ridgeVariation), ("thinBreakup", thinBreakup), ("threadThickness", threadThickness),
            ("slubRise", slubRise), ("slubFrom", slubFrom), ("catchPixels", catchPixels), ("catchSoftness", catchSoftness),
        ]
        if pickupRate != Self.defaultPickupRate { children.append(("pickupRate", pickupRate)) }
        if depositWetness != Self.defaultDepositWetness { children.append(("depositWetness", depositWetness)) }
        return Mirror(self, children: children, displayStyle: .struct)
    }
}
