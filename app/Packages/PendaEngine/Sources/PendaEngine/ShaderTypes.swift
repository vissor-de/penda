// Swift mirrors of the structs in Shaders/Fluid.metal (SimParams, Splat, ForceParams, SpreadParams) and Shaders/Present.metal
// (RenderUniforms). Layouts must match exactly; `ShaderTypes.validateLayouts()` checks the sizes at startup.

/// Per-step values for the simulation kernels (32 bytes).
struct SimParams {
    var dt: Float
    var vorticity: Float
    var velocityFade: Float
    var inkFade: Float
    /// Damping of each Jacobi iteration (1 is plain Jacobi).
    var jacobiWeight: Float
    /// Multiplies the pressure read by a Jacobi iteration; PRESSURE_KEEP on the first one, else 1.
    var pressureScale: Float
    var splatCount: UInt32
    /// Steps since the start: seeds the ink fade's dithered rounding.
    var step: UInt32 = 0
}

/// One soft round addition to velocity or ink (32 bytes).
struct Splat {
    enum Kind: UInt32 {
        /// Adds `value.xy` to velocity (sim texels per second, +y down).
        case force = 0
        /// Adds a soft vortex of strength `value.x` (sim texels per second at the radius); positive turns counter-clockwise on screen.
        case vortex = 1
        /// Adds `value` to the four ink densities, in a soft Gaussian of 1/e radius `radius`.
        case ink = 2
        /// Adds `value` to the four ink densities in a disc of radius `radius` whose edge goes from
        /// full to zero over its outer quarter: a crisp landing drop.
        case inkDisc = 3
        /// Adds `value.x` to the surface height (current and previous, so it starts at rest) in a
        /// smooth bump 0.5 (1 + cos(π d / radius)) that ends at `radius`.
        case ripple = 4
        /// Moves velocity toward `value.xy` (sim texels per second) by `value.z` × the Gaussian
        /// falloff: a finger carrying a thick liquid with it.
        case drag = 5
        /// Surfaces: adds water, and pigment in it, in a disc whose edge goes from full to zero over
        /// its outer quarter. value: x water at the centre, y ink slot (negative: clear water), z
        /// pigment per unit of water, w the depth the water fills toward. A wet dab.
        case wetDisc = 6
        /// Surfaces: as wetDisc, with the edge over the outer half. A wet stroke.
        case wet = 7
        /// Silk (step 3.39): draws resist (gutta) in a disc of radius `radius`, with a soft edge one
        /// cell wide; water and pigment never cross it.
        case resist = 8
        /// Oil on water (step 3.41): fills a disc of radius `radius` (soft over its last two dye
        /// texels) with oil to a fraction of 1, adding to the slots as `value` (a unit vector of the
        /// oil's slot): the oil never stacks past 1.
        case oilDisc = 9
        /// Step OL1: as oilDisc, but inside the disc the drop's colour replaces the oil's (a drop of
        /// another colour inside a body is its own lens); the amount is filled as oilDisc fills it.
        /// oilDisc becomes this while `OilLook.ol1` is on.
        case oilLens = 10

        var isInk: Bool { self == .ink || self == .inkDisc || self == .oilDisc || self == .oilLens }
        var isWater: Bool { self == .wetDisc || self == .wet }
    }

    var isInk: Bool { Kind(rawValue: kind)?.isInk ?? false }
    var isRipple: Bool { kind == Kind.ripple.rawValue }
    var isWater: Bool { Kind(rawValue: kind)?.isWater ?? false }
    /// Force, vortex and drag splats, applied to the velocity.
    var isVelocity: Bool { kind == Kind.force.rawValue || kind == Kind.vortex.rawValue || kind == Kind.drag.rawValue }

    /// Centre in canvas coordinates 0...1, origin top left.
    var position: SIMD2<Float>
    /// Gaussian radius as a fraction of the canvas short side.
    var radius: Float
    var kind: UInt32
    var value: SIMD4<Float>

    init(kind: Kind, position: SIMD2<Float>, radius: Float, value: SIMD4<Float>) {
        self.position = position
        self.radius = radius
        self.kind = kind.rawValue
        self.value = value
    }
}

/// Body forces for one step: drift and buoyancy (32 bytes).
struct ForceParams {
    /// Buoyancy per ink slot: weight × gravityScale × dt × gridScale (sim texels per second per unit density).
    var weights: SIMD4<Float>
    /// Drift noise time: simulation time × driftSpeed.
    var driftTime: Float
    /// Drift speed scale in sim texels per second (see FluidSimulation.forceParams).
    var driftStrength: Float
    /// Drift noise features per canvas short side (the material's driftScale).
    var driftFrequency: Float
    /// Bit 0: drift on. Bit 1: buoyancy on.
    var flags: UInt32
}

/// Ink spread for one Gauss-Seidel pass (32 bytes).
/// How oil on water is drawn (steps 3.41 and 3.42, OilRender in Present.metal; 176 bytes).
struct OilRender {
    /// Each oil's own colour, linear Display P3.
    var colour: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    /// Each oil's absorbance per channel at unit thickness.
    var absorbance: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    /// Lens depth, lens body, rim brightness, edge darkening.
    var look: SIMD4<Float>
    /// Refraction (px of offset per unit of surface tilt), lens relief (px of height per unit of
    /// lens height), glow per unit height, film thickness at the edge.
    var lens: SIMD4<Float>
    /// Tray mottling, overhead reflection, water tint, 1 / canvas short side.
    var tray: SIMD4<Float>
    /// Step OL1: x 1 shades each body as a thin clear lens (rim, inner band, highlight, refraction),
    /// 0 as before.
    var ol1: SIMD4<Float> = .zero
}

/// One marbling operation (step 3.43, MarblingOp in Marbling.metal; 64 bytes).
struct MarblingOpData {
    /// 0 a drop, 1 a path (stylus or comb), 2 a rake whose neighbouring tines alternate (step 4.3).
    var kind: UInt32
    /// Drop: colour index (1 = palette colour 1). Path: tine count.
    var colour: UInt32
    var pointStart: UInt32
    var pointCount: UInt32
    /// Drop: centre xy, radius. Path: shift, 1 / falloff length, log2 of the falloff base, tine spacing.
    var a: SIMD4<Float>
    /// Path: the traversed length (its head).
    var b: SIMD4<Float>
    /// Path: the box it moves anything in (min xy, max xy).
    var box: SIMD4<Float>
    /// Path: its drag window (a comb's box near the path, step MK3), the tines summed either side,
    /// its reach across. w, every operation: when it started, seconds (step 3.54, for the swirl).
    var c: SIMD4<Float> = .zero
    /// Comb (step MK3): κmax, 1 / |T(0)|, the box's width near the path, its spread across.
    var d: SIMD4<Float> = .zero
}

/// One marbling pass (steps 3.43 to 3.45, 3.54; MarblingStep in Marbling.metal; 144 bytes).
struct MarblingStepParams {
    var opCount: UInt32
    var padding0: UInt32 = 0
    /// The first texel the pass writes (it covers a box from here).
    var origin: SIMD2<UInt32> = .zero
    /// The area the written texture covers (canvas px: top left corner, size) and its texels.
    var targetOrigin: SIMD2<Float>
    var targetExtent: SIMD2<Float>
    var targetSize: SIMD2<Float>
    /// The same for the base.
    var baseOrigin: SIMD2<Float>
    var baseExtent: SIMD2<Float>
    var baseSize: SIMD2<Float>
    /// The active drag's place in the list and its field's texel size, canvas px (step 3.45).
    var fieldOp: UInt32
    var fieldTexel: Float
    /// Skipping (step 3.45): 1 lets a px keep its value if the active drag's nearest segment there is
    /// before `firstChanged` by `skipMargin` px; never inside `keep` (min xy, max xy), where
    /// something else changed.
    var firstChanged: UInt32 = 0
    var skip: UInt32 = 0
    var skipMargin: Float = 0
    /// 0 every px; 1 or 2 only the px with (x + y) even or odd (a large update while things move,
    /// split over two frames, step 3.45); 3 + q a quarter, q = (x & 1) + 2 (y & 1) (a still one, over
    /// four frames).
    var split: UInt32 = 0
    /// Antialiasing samples at edges (step MK1): 8, or 4 while drops spread or a drag moves.
    var samples: UInt32 = 8
    /// 1: the base is read smoothly, its colours' bilinear weights (step MK1); 0: nearest.
    var smoothBase: UInt32 = 7
    var keep: SIMD4<Float> = SIMD4(1, 1, -1, -1)
    /// The water's swirls (steps 3.54, 3.55; MarblingSimulation.swirlData; zero: none), the
    /// shader's `drift[4]`.
    var drift: SIMD4<Float> = .zero
    var drift1: SIMD4<Float> = .zero
    var drift2: SIMD4<Float> = .zero
    var drift3: SIMD4<Float> = .zero
    /// x: the time the pass shows, seconds; y: the time the base holds.
    var times: SIMD4<Float> = .zero
}

/// How marbling is drawn (step 3.43, MarblingRender in Present.metal; 32 bytes). The colours are
/// the colour table, a buffer of its own (step C3).
struct MarblingRender {
    /// Tray mottling, overhead reflection, water tint, 1 / canvas short side.
    var tray: SIMD4<Float>
    /// Sheen of the paint film.
    var look: SIMD4<Float>
}

/// Oil sharpening (step 3.41, oilSharpen in Oil.metal; 16 bytes).
struct OilSharpenParams {
    /// ε, dye texels.
    var epsilon: Float
    /// Pseudo-time per pass, dye texels.
    var dtau: Float
    /// Differs every pass: seeds the stochastic rounding.
    var seed: UInt32 = 0
    var padding0: Float = 0
}

/// Oil surface tension (step 3.41, oilSurfaceTension in Oil.metal; 16 bytes).
struct OilForceParams {
    /// σ × dt, in sim texels cubed per second.
    var strength: Float
    var padding0: Float = 0
    var padding1: Float = 0
    var padding2: Float = 0
}

struct SpreadParams {
    /// Per slot, in half-resolution texels squared; 0 means the slot does not spread.
    var alpha: SIMD4<Float>
    /// Over-relaxation.
    var omega: Float
    var padding0: Float = 0
    var padding1: Float = 0
    var padding2: Float = 0
}

/// Values for the final picture (144 bytes).
struct RenderUniforms {
    /// Absorption per channel of ink slots 1 to 3 (w unused).
    var absorption0: SIMD4<Float>
    var absorption1: SIMD4<Float>
    var absorption2: SIMD4<Float>
    /// Slot 4's scatter colour in linear Display P3 (w: strength).
    var scatter: SIMD4<Float>
    /// Medium colour in linear Display P3 (w: background gradient).
    var medium: SIMD4<Float>
    /// Bottom-left and top-right corners of the canvas on screen, in normalised device coordinates.
    var rectMin: SIMD2<Float>
    var rectMax: SIMD2<Float>
    /// Hover ring: centre in canvas pixels (xy), radius in canvas pixels (z), opacity (w, 0 hides it).
    var hover: SIMD4<Float>
    /// Hover ring: half line width (x) and one screen pixel (y), in canvas pixels; canvas size (zw).
    var hoverStyle: SIMD4<Float>
    /// Hover ring colour, display-encoded: linear Display P3 raised to 1/2.2 (w unused).
    var hoverColor: SIMD4<Float>
    /// Toward the light on screen, unit, +y down (xy); cosine (z) and sine (w) of its elevation.
    var lightDirection: SIMD4<Float>
    /// Shading, self shadow, edge glow and grain amounts; 0 turns one off.
    var lightAmounts: SIMD4<Float>
    /// Soft studio light on (x, 0 or 1); height per unit of thickness in dye texels (y); one dye texel in uv (zw).
    var lightExtra: SIMD4<Float>
    /// Mean absorption of ink slots 1 to 3, 0 for scatter slots (w unused).
    var thicknessWeights: SIMD4<Float>
    /// Refraction in canvas px per unit of tilt (x), sheen intensity (y), tilt per unit of height per
    /// surface cell (z), 1 if the surface is on (w).
    var surface: SIMD4<Float>
    /// One surface cell in uv (xy), one canvas pixel in uv (zw).
    var surfaceTexel: SIMD4<Float>
    /// Blinn-Phong half vector between light and viewer (xyz), and its lobe on flat water (w).
    var surfaceLight: SIMD4<Float>
    /// Ink slots 1 to 3 on paper: the most absorbance per channel, reached at infinite density,
    /// where the ink shows its masstone over the paper; 0 = no limit (step 3.21).
    var saturation0: SIMD4<Float> = .zero
    var saturation1: SIMD4<Float> = .zero
    var saturation2: SIMD4<Float> = .zero
    /// The quality tier's lighting (step 3.60): x 1 for Efficient's lighter lighting (one-sided
    /// relief differences), 0 for all of it.
    var quality: SIMD4<Float> = .zero
    /// Step BC1: oil on water's canvas base (linear Display P3; w 1 when one is set, 0 for the
    /// material's own water). Oil is drawn against its own water, then the base shows where the oil
    /// does not cover (every other material takes its base in `medium`).
    var base: SIMD4<Float> = .zero

    /// Step BC1: the canvas's base colour (sRGB 0xRRGGBB) in place of the material's background;
    /// nil keeps the material's own, exactly.
    mutating func applyBase(_ hex: UInt32?, oil: Bool) {
        guard let hex else { return }
        let linear = LinearColor.linearDisplayP3(hex: hex)
        if oil {
            base = SIMD4(linear, 1)
        } else {
            medium = SIMD4(linear, medium.w)
        }
    }

    /// Efficient's lighting (step 3.60): no self shadow march, no sheen, and the relief's slope
    /// from one-sided differences, so fewer texture samples a pixel.
    mutating func useLighterLighting() {
        lightAmounts.y = 0
        surface.y = 0
        quality.x = 1
    }
}

/// One red or black half sweep of the viscosity solve (16 bytes).
struct ViscosityParams {
    /// Viscosity × dt, in sim texels squared.
    var alpha: Float
    /// Global sweep: which cells it updates, (i + j) & 1. Tiled: how many full sweeps.
    var parity: UInt32
    var padding0: Float = 0
    var padding1: Float = 0
}

/// Values for the ink balance in the final ink advection pass (16 bytes).
struct InkBalanceParams {
    /// 0 in MacCormack's forward pass, which only feeds the correction.
    var enabled: UInt32
    /// 1 / (1 + inkFade × dt): a step's total relative to the total before it.
    var fadeFactor: Float
    var padding0: Float = 0
    var padding1: Float = 0
}

/// Values for the multigrid kernels (16 bytes).
struct MultigridParams {
    /// Smoothing: which cells a sweep updates, (i + j) & 1.
    var parity: UInt32 = 0
    /// mgScale: the warm start's factor.
    var scale: Float = 1
    var padding0: Float = 0
    var padding1: Float = 0
}

/// One step of a surface (Surface.metal, 96 bytes). See SurfaceSimulation for the values.
struct SurfaceParams {
    var dt: Float
    var gravity: Float
    var damping: Float
    var maxSpeed: Float
    var slope: Float
    var edgePush: Float
    var edgeEvaporation: Float
    var absorbency: Float
    var capacity: Float
    var dryingRate: Float
    var pinDepth: Float
    var wetThreshold: Float
    var capillary: Float
    var anisotropy: Float
    var depositRate: Float
    var liftRate: Float
    var shallowDepth: Float
    var deepDepth: Float
    var granulation: Float
    var step: UInt32
    var forceCount: UInt32
    var forceReach: Float
    var frontRoughness: Float
    var frontTexels: Float
    var diffusion: Float
    var dampSpread: Float
    var rimSettle: Float
    /// Backrun strength (step 3.23), 0 = none.
    var backrun: Float = 0
    /// 1 for each ink slot that granulates (step 3.22).
    var granulates: SIMD4<Float> = .zero
    /// Share of what settles out of water that is fixed in the paper, per slot (step 3.24).
    var staining: SIMD4<Float> = .zero
    /// How much the long fibres lower the wetting front's pinning depth (step 3.25).
    var fibreWick: Float = 0
    /// Fibre amount at which the pinning depth is unchanged; less holds the front back.
    var fibreBase: Float = 0
    /// Silk (step 3.39): how fast damp wicks between wet cells along the warp and weft, per second
    /// (0: paper, no wicking).
    var wickRate: Float = 0
    /// Silk: a dry cell becomes wet once a warp or weft neighbour is this damp.
    var wickLevel: Float = 0
}

/// How the paper is generated (32 bytes).
struct PaperGenParams {
    /// Tooth feature size in dye texels.
    var featureTexels: Float
    var anisotropy: Float
    var seed: UInt32
    /// Long fibres laid through the paper, 0...1 (step 3.25).
    var fibreLayer: Float = 0
    /// A long fibre's typical length and its width, in dye texels.
    var fibreTexels: Float = 1
    var fibreWidth: Float = 1
    /// Silk (step 3.39): the plain weave's thread width in dye texels (0: paper, no weave).
    var weaveTexels: Float = 0
    var padding1: Float = 0
}

enum ShaderTypes {
    static func validateLayouts() {
        precondition(MemoryLayout<SimParams>.stride == 32, "SimParams layout does not match the shader")
        precondition(MemoryLayout<Splat>.stride == 32, "Splat layout does not match the shader")
        precondition(MemoryLayout<MultigridParams>.stride == 16, "MultigridParams layout does not match the shader")
        precondition(MemoryLayout<InkBalanceParams>.stride == 16, "InkBalanceParams layout does not match the shader")
        precondition(MemoryLayout<ForceParams>.stride == 32, "ForceParams layout does not match the shader")
        precondition(MemoryLayout<SpreadParams>.stride == 32, "SpreadParams layout does not match the shader")
        precondition(MemoryLayout<OilSharpenParams>.stride == 16, "OilSharpenParams layout does not match the shader")
        precondition(MemoryLayout<OilRender>.stride == 192, "OilRender layout does not match the shader")
        precondition(MemoryLayout<LiquidSlots>.stride == 128, "LiquidSlots layout does not match the shader")
        precondition(MemoryLayout<MarblingOpData>.stride == 96, "MarblingOp layout does not match the shader")
        precondition(MemoryLayout<MarblingStepParams>.stride == 192, "MarblingStep layout does not match the shader")
        precondition(MemoryLayout<MarblingRender>.stride == 32, "MarblingRender layout does not match the shader")
        precondition(MemoryLayout<OilForceParams>.stride == 16, "OilForceParams layout does not match the shader")
        precondition(MemoryLayout<ViscosityParams>.stride == 16, "ViscosityParams layout does not match the shader")
        precondition(MemoryLayout<SurfaceParams>.stride == 160, "SurfaceParams layout does not match the shader")
        precondition(MemoryLayout<PaperGenParams>.stride == 32, "PaperGenParams layout does not match the shader")
        precondition(MemoryLayout<BrushTip>.stride == 16, "BrushTip layout does not match the shader")
        precondition(MemoryLayout<BrushStamp>.stride == 128, "BrushStamp layout does not match the shader")
        precondition(MemoryLayout<PaintGPUParams>.stride == 144, "PaintGPUParams layout does not match the shader")
        precondition(MemoryLayout<RenderUniforms>.stride == 336, "RenderUniforms layout does not match the shader")
    }
}

/// Step PF3: a busy frame's places in the list. Must match MarblingBusy in Marbling.metal.
struct MarblingBusyParams {
    var c: UInt32
    var mapTop: UInt32
    var gStart: UInt32
    var oldTop: UInt32
    var cacheTime: Float
    var padding0: Float = 0
    var padding1: Float = 0
    var padding2: Float = 0
}
