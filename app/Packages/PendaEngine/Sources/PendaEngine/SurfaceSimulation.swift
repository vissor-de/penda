import Foundation
import Metal

/// A surface seen from above (a material with paper, step 3.15): paper with a thin layer of water on
/// it, pigment carried in the water and pigment settled on the paper. Runs alongside FluidSimulation,
/// which runs the liquids; the renderer and the offscreen session pick one by the material's kind.
///
/// Every field is on the dye grid (2731×1536 for the 3840×2160 canvas). One step (Surface.metal):
/// wet splats add water and pigment; the wet area is blurred at a quarter of the resolution, to find
/// a wash's edge; the water's velocity follows the differences in surface height, damped strongly
/// and only between wet cells; then water and pigment move across faces, the paper absorbs water,
/// water evaporates (faster at the edge), a wet edge moves on while the water next to it is deep,
/// and pigment settles where the water is shallow and the paper low. Where no water is left, all
/// the pigment in it settles.
final class SurfaceSimulation {
    static let timeStep = FluidSimulation.timeStep
    /// The length of one step (step 3.60): 1/120 s, or 1/60 s in the Efficient quality tier.
    var stepSeconds: Double = FluidSimulation.timeStep
    static let threadgroupSize = FluidSimulation.threadgroupSize
    /// The paper's seed: one paper per canvas.
    static let paperSeed: UInt32 = 0x3150_A9E1

    /// The engine's surface constants (see SurfaceTuning).
    var tuning: SurfaceTuning

    // Splats
    static let maxForceSplatsPerSlot = 1024
    static let splatSlots = 3
    /// Force splats act out to this many radii.
    static let forceReach: Float = 3
    /// Wet splats reach their radius.
    static let wetReach: Float = 1

    let canvas: GridSize
    let size: GridSize
    let coarseSize: GridSize
    var material: MaterialParams
    private(set) var time: Double = 0
    private(set) var stepCount = 0
    /// Watercolour paper (step P3): how long water a wash brush laid counts as fresh (see
    /// `washFresh`), and the margin around a stamp, as a multiple of its half width, that its
    /// water reaches.
    static let washHold: Float = 4
    static let washFreshReach: Float = 1.6
    /// This step's wash stamps for `washFresh`: centre (cells) and reach (cells).
    private var washMarks: [SIMD4<Float>] = []
    /// Counts the times the paper was made, so its lighting is remade with it.
    private(set) var paperVersion = 0

    let paper: any MTLTexture
    /// The paper's long fibres 0...1 (step 3.25; 0 everywhere without a fibre layer), apart from
    /// the height so the step reads them only on a paper that has them.
    let fibres: any MTLTexture
    /// How readily silk wicks at each cell (step 3.59): exp of its fixed, seeded unevenness, made
    /// once for the front's noise scale (`wickKey`). Unused on paper.
    let wickUneven: any MTLTexture
    private var wickKey: Float?
    private(set) var water: PingPongTexture
    private(set) var damp: PingPongTexture
    private(set) var velocity: PingPongTexture
    private(set) var pigment: PingPongTexture
    private(set) var deposit: PingPongTexture
    /// The settled pigment's fixed part, per slot (step 3.24): never lifted again.
    private(set) var fixedPigment: PingPongTexture
    /// The pen's India ink (step 3.47), a channel of its own beside the four ink slots, so the pen
    /// draws in India ink on every paper and the papers' palettes and slots stay as they are:
    /// r in the water (moved, spread and settled as the slots are, settling `penSettle` times as
    /// fast), g settled and fixed (waterproof once dry). Zero until the pen is used, when nothing
    /// else changes.
    private(set) var pen: PingPongTexture
    /// The pencil's graphite (step 3.48), density 0...1: a channel of its own, never in the water
    /// or the pigment, so the step never reads or moves it (washes leave it in place). At the
    /// canvas's full resolution, one value per canvas px (step 3.49), so the tooth's catches are
    /// fine specks, not surface cells. Only pencil and smudge stamps change it; `graphiteScratch`
    /// holds a smudge stamp's result before it is copied back. Zero until the pencil is used, when
    /// nothing else changes.
    ///
    /// What is shown (step 3.51): `graphiteCommitted` plus the tails of the strokes still drawing.
    /// A stroke's last `PencilModel.taperLength` px are drawn at once as its tail, so the line
    /// reaches the pencil; each frame the tails are taken off (the shown graphite set back to the
    /// committed over their square) and drawn again. When the pencil lifts its tail is committed
    /// with the end's taper. Pencil and smudge stamps change the committed graphite.
    let graphite: any MTLTexture
    let graphiteCommitted: any MTLTexture
    let graphiteScratch: any MTLTexture
    /// The square (canvas px: x0, y0, x1, y1) the tails drawn last cover, nil for none.
    private var tailBox: SIMD4<Int32>?
    /// Silk's resist lines (step 3.39): r the line (over 0.5: never wet), g the proximity beside
    /// it (1 at the line, 0 `resistReach` px out), where drying dye pools. 0 on paper.
    let resist: any MTLTexture
    let coarseMask: any MTLTexture
    let coarseTemp: any MTLTexture
    let coarseBlurred: any MTLTexture
    /// Watercolour paper (step P3), at a quarter of the resolution: how fresh the water a wash
    /// brush laid is, 1 where it was laid this step, falling to 0 over washHold seconds. Where it
    /// is fresh, a wet area's border is where the next stroke of the wash will join it: it dries
    /// no faster there and grows no rim. Carried from step to step: state, as a trailing resource
    /// (step R1; undo and saved files keep it, the state hash leaves it out).
    let washFresh: any MTLTexture

    private struct Pipelines {
        let generate: any MTLComputePipelineState
        let zero: any MTLComputePipelineState
        let splatWet: any MTLComputePipelineState
        /// Watercolour paper's drops (negative depth, step P3).
        let splatWetWash: any MTLComputePipelineState
        let coarseMask: any MTLComputePipelineState
        let blur: any MTLComputePipelineState
        let flow: any MTLComputePipelineState
        /// Built with and without the pen's ink and the resist lines (step 3.58): [pen][resist], [pen].
        let transport: [[any MTLComputePipelineState]]
        /// Silk's transport, with the wicking and the pigment spread (step 3.59): [pen]. Always built
        /// with the resist lines: built without them it rounds differently while none is laid.
        let transportWick: [any MTLComputePipelineState]
        let diffuse: [any MTLComputePipelineState]
        let brush: any MTLComputePipelineState
        let tiles: any MTLComputePipelineState
        let tileArguments: any MTLComputePipelineState
        let snapshotReset: any MTLComputePipelineState
        let snapshotList: any MTLComputePipelineState
        let snapshotCopy: any MTLComputePipelineState
        let regionClear: any MTLComputePipelineState
        let resist: any MTLComputePipelineState
        let graphite: any MTLComputePipelineState
        let smudge: any MTLComputePipelineState
        let smudgeCopy: any MTLComputePipelineState
        let graphiteRestore: any MTLComputePipelineState
        let blot: any MTLComputePipelineState
        let dryOut: any MTLComputePipelineState
        let wickUneven: any MTLComputePipelineState
    }

    /// Where flow, transport and pigment spread run this step (steps 3.27, 3.58; Surface.metal,
    /// Active region): 64×64 tiles flagged on the GPU from the wet area, the list of their 16×16
    /// blocks and the indirect dispatch over it; also each tile's flag for changed since the last
    /// undo snapshot.
    let regionBuffer: any MTLBuffer
    static let regionArgsOffset = 8 * MemoryLayout<UInt32>.stride
    static let regionTile = 64
    /// Tiles across and down the grid, and where their flags and the block list start (bytes).
    let regionTiles: (x: Int, y: Int)
    var regionTileCount: Int { regionTiles.x * regionTiles.y }
    var dirtyFlagsOffset: Int { (16 + 2 * regionTileCount) * MemoryLayout<UInt32>.stride }
    var blockListOffset: Int { (16 + 3 * regionTileCount) * MemoryLayout<UInt32>.stride }
    /// Cells splats and brush stamps changed since the last step (x0, y0, x1, y1), nil for none;
    /// the whole grid until the first clear.
    private var touched: SIMD4<Int32>?
    /// Run every step over the whole grid, as before step 3.27 (for measuring the region's saving).
    var wholeGridRegion = false
    /// Whether any pen ink or resist line has been laid since the last clear (step 3.58). Until
    /// then those fields are zero on both sides, and the transport and the spread skip them.
    private(set) var hasPen = true
    private(set) var hasResist = true
    /// Whether any pencil or smudge stamp has changed the graphite since the last clear (only the
    /// picture reads it).
    private(set) var hasGraphite = true
    /// Whether the graphite changed since the last undo capture or restore (step 3.58).
    private var graphiteChanged = true
    /// The tiles a lean undo capture copies (Surface.metal, Undo snapshots): arguments, then the list.
    private let snapshotList: any MTLBuffer
    /// The last lean capture's copy: bytes per cell of the fields copied, bytes copied whole.
    private var lastCapture: (perCell: Int, whole: Int) = (0, 0)
    /// Always run the transport and the spread with every channel (for checking the skip is exact).
    var allChannels = false {
        didSet { if allChannels { hasPen = true; hasResist = true; hasGraphite = true } }
    }

    private let pipelines: Pipelines
    private let forceBuffer: any MTLBuffer
    /// The brush strokes' tips, one region per frame slot (step 3.17).
    static let maxBrushTipsPerSlot = 4096
    private let brushTipBuffer: any MTLBuffer
    private var brushTipBase = 0
    /// What brushes have laid since the last clear, summed on the GPU: water, then pigment per slot.
    private let brushLaidBuffer: any MTLBuffer
    private var forceSlotStart = 0
    /// Where the next step's force splats go: each step of a frame has its own part of the slot.
    private var forceCursor = 0
    /// The paper the `paper` texture holds (tooth scale, anisotropy, seed); nil before it is made.
    private var paperKey: SIMD4<Float>?

    init(device: any MTLDevice, library: any MTLLibrary, canvas: GridSize, material: MaterialParams,
         tuning: SurfaceTuning = .standard) throws {
        ShaderTypes.validateLayouts()
        self.tuning = tuning
        self.canvas = canvas
        self.material = material
        let grid = FluidGrids.size(canvas: canvas, shortSide: FluidGrids.dyeShortSide(for: canvas))
        let coarse = GridSize(width: (grid.width + 3) / 4, height: (grid.height + 3) / 4)
        size = grid
        coarseSize = coarse

        func make(_ name: String) throws -> any MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw PendaEngineError.shaderFunctionMissing(name) }
            return try device.makeComputePipelineState(function: function)
        }
        func make(_ name: String, pen: Bool, resist: Bool, wick: Bool = false) throws -> any MTLComputePipelineState {
            let constants = MTLFunctionConstantValues()
            var pen = pen, resist = resist, wick = wick
            constants.setConstantValue(&pen, type: .bool, index: 10)
            constants.setConstantValue(&resist, type: .bool, index: 11)
            constants.setConstantValue(&wick, type: .bool, index: 13)
            let function = try library.makeFunction(name: name, constantValues: constants)
            return try device.makeComputePipelineState(function: function)
        }
        pipelines = Pipelines(generate: try make("paperGenerate"), zero: try make("surfaceZero"),
                              splatWet: try make("surfaceSplatWet"), splatWetWash: try make("surfaceSplatWetWash"), coarseMask: try make("surfaceCoarseMask"),
                              blur: try make("surfaceBlur"), flow: try make("surfaceFlow"),
                              transport: try [false, true].map { pen in try [false, true].map { try make("surfaceTransport", pen: pen, resist: $0) } },
                              transportWick: try [false, true].map { try make("surfaceTransport", pen: $0, resist: true, wick: true) },
                              diffuse: try [false, true].map { try make("surfaceDiffuse", pen: $0, resist: true) },
                              brush: try make("surfaceBrush"), tiles: try make("surfaceTiles"), tileArguments: try make("surfaceTileArguments"),
                              snapshotReset: try make("surfaceSnapshotReset"), snapshotList: try make("surfaceSnapshotList"),
                              snapshotCopy: try make("surfaceSnapshotCopy"), regionClear: try make("surfaceRegionClear"),
                              resist: try make("surfaceResist"), graphite: try make("surfaceGraphite"),
                              smudge: try make("surfaceSmudge"), smudgeCopy: try make("surfaceSmudgeCopy"),
                              graphiteRestore: try make("surfaceGraphiteRestore"),
                              blot: try make("surfaceBlot"), dryOut: try make("surfaceDryOut"),
                              wickUneven: try make("surfaceWickUneven"))

        func texture(_ format: MTLPixelFormat, _ size: GridSize, _ label: String) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.width,
                                                                      height: size.height, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = [.shaderRead, .shaderWrite]
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw PendaEngineError.resourceAllocationFailed(label)
            }
            texture.label = label
            return texture
        }
        func pair(_ format: MTLPixelFormat, _ label: String) throws -> PingPongTexture {
            PingPongTexture(read: try texture(format, grid, "\(label) A"), write: try texture(format, grid, "\(label) B"))
        }
        paper = try texture(.rg16Float, grid, "Paper Height")
        fibres = try texture(.r16Float, grid, "Paper Fibres")
        wickUneven = try texture(.r16Float, grid, "Silk Unevenness")
        water = try pair(.r16Float, "Surface Water")
        damp = try pair(.r16Float, "Paper Damp")
        velocity = try pair(.rg16Float, "Water Velocity")
        pigment = try pair(.rgba16Float, "Pigment In Water")
        deposit = try pair(.rgba16Float, "Deposited Pigment")
        fixedPigment = try pair(.rgba16Float, "Fixed Pigment")
        pen = try pair(.rg16Float, "Pen Ink")
        graphite = try texture(.r16Float, canvas, "Graphite")
        graphiteCommitted = try texture(.r16Float, canvas, "Graphite Committed")
        graphiteScratch = try texture(.r32Float, canvas, "Graphite Smudge")
        resist = try texture(.rg16Float, grid, "Surface Resist")
        // r: the wet share; g (step P3): the wash's freshness.
        coarseMask = try texture(.rg16Float, coarse, "Wet Area")
        coarseTemp = try texture(.rg16Float, coarse, "Wet Area Blur X")
        coarseBlurred = try texture(.rg16Float, coarse, "Wet Area Blurred")
        washFresh = try texture(.r16Float, coarse, "Wash Fresh")

        let length = Self.maxForceSplatsPerSlot * Self.splatSlots * MemoryLayout<Splat>.stride
        guard let forceBuffer = device.makeBuffer(length: length, options: .storageModeShared) else {
            throw PendaEngineError.resourceAllocationFailed("surface force splats")
        }
        forceBuffer.label = "Surface Force Splats"
        self.forceBuffer = forceBuffer
        let tipLength = Self.maxBrushTipsPerSlot * Self.splatSlots * MemoryLayout<BrushTip>.stride
        guard let brushTipBuffer = device.makeBuffer(length: tipLength, options: .storageModeShared),
              let brushLaidBuffer = device.makeBuffer(length: 16 * MemoryLayout<UInt32>.stride, options: .storageModeShared) else {
            throw PendaEngineError.resourceAllocationFailed("brush tips")
        }
        brushTipBuffer.label = "Brush Tips"
        brushLaidBuffer.label = "Brush Laid"
        memset(brushLaidBuffer.contents(), 0, brushLaidBuffer.length)
        self.brushTipBuffer = brushTipBuffer
        self.brushLaidBuffer = brushLaidBuffer
        let tiles = (x: (grid.width + Self.regionTile - 1) / Self.regionTile, y: (grid.height + Self.regionTile - 1) / Self.regionTile)
        regionTiles = tiles
        // Flags (now, last, changed) and up to 16 blocks a tile.
        let words = 16 + 3 * tiles.x * tiles.y + 16 * tiles.x * tiles.y
        guard let regionBuffer = device.makeBuffer(length: words * MemoryLayout<UInt32>.stride, options: .storageModeShared) else {
            throw PendaEngineError.resourceAllocationFailed("surface region")
        }
        regionBuffer.label = "Surface Region"
        // No tile active and none last step; the first step runs everywhere (touched below).
        memset(regionBuffer.contents(), 0, regionBuffer.length)
        self.regionBuffer = regionBuffer
        guard let snapshotList = device.makeBuffer(length: (4 + tiles.x * tiles.y) * MemoryLayout<UInt32>.stride,
                                                   options: .storageModeShared) else {
            throw PendaEngineError.resourceAllocationFailed("surface snapshot list")
        }
        snapshotList.label = "Surface Snapshot Tiles"
        self.snapshotList = snapshotList
        slots = try PaperSlotAllocator(device: device, library: library, size: grid, inks: [])
        touched = SIMD4(0, 0, Int32(grid.width), Int32(grid.height))
    }

    // MARK: Free colour (step C4b)

    /// The four slots' inks with free colour, and the locked paint (docs/15 section 3).
    let slots: PaperSlotAllocator

    /// The allocator's locked layers (step C4c), kept here so the state layout walks them: undo
    /// and files carry their bytes once they exist (nil, they are not in the layout at all).
    struct LockedLayers {
        var paint: (any MTLTexture)?
        var absorbance: (any MTLTexture)?
    }
    private(set) var lockedLayers = LockedLayers()
    /// The locked layers changed since the last undo capture or restore (the next capture copies them).
    private var lockedChanged = true
    /// The last file opened carried slot state (step C4c): its picked colour is already in place.
    private(set) var openedWithSlots = false

    /// Picks `colour` for the strokes that follow (nil: none, strokes use the host's slot).
    func pickColour(_ colour: PaintColour?) {
        slots.pick(colour, step: stepCount)
        syncSlots()
    }

    /// Step FX1: the slot a stroke owner other than the active one paints `colour` in: the slot
    /// holding it, else one reserved for it; nil: none (the fallback).
    func sourceSlot(for colour: PaintColour) -> Int? {
        let slot = slots.heldSlot(for: colour) ?? slots.reserve(colour)
        syncSlots()
        return slot
    }

    /// Slots held for colours before any stroke paints them (the second hand appeared).
    func reserveColours(_ colours: [PaintColour]) {
        for colour in colours { _ = slots.reserve(colour) }
        syncSlots()
    }

    func releaseReservations() {
        slots.releaseReservations()
        syncSlots()
    }

    /// Applies the pick rule again: at a stroke's start (`atStrokeStart`), or while nothing touches
    /// the paper. A lock it makes waits in `slots` until `encodeSlotOperations`.
    func resolveColour(atStrokeStart: Bool) {
        slots.resolve(atStrokeStart: atStrokeStart)
        syncSlots()
    }

    /// The locks and folds waiting, now: they change settled pigment anywhere, so every tile runs
    /// (and is captured for undo) once.
    func encodeSlotOperations(into recorder: FrameRecorder) {
        guard slots.hasOperations else { return }
        touch(0, 0, size.width, size.height)
        lockedChanged = true
        recorder.compute(.splats) { encoder in
            slots.encodeOperations(encoder: encoder, deposit: deposit, fixed: fixedPigment)
        }
    }

    /// The slots' inks and locked layers as the allocator holds them.
    private func syncSlots() {
        syncSlotInks()
        lockedLayers = LockedLayers(paint: slots.locked, absorbance: slots.folded)
    }

    /// A slot check now, over the last step's region (an offscreen session waits for it, so a
    /// colour picked there gets its slot at once).
    func encodeSlotCheck(into recorder: FrameRecorder) {
        guard slots.wantsCheck else { return }
        recorder.compute(.splats) { encoder in
            slots.encodeCheck(encoder: encoder, water: water.read, damp: damp.read, pigment: pigment.read,
                              deposit: deposit.read, step: stepCount, commandBuffer: recorder.commandBuffer) { encoder, index in
                dispatchRegion(encoder, index: index)
            }
        }
    }

    /// The settling's per-slot behaviour follows the slots' inks.
    private func syncSlotInks() {
        let inks = slots.slotInks
        granulates = SIMD4((0..<4).map { inks[$0].granulates ? Float(1) : 0 })
        staining = SIMD4((0..<4).map { inks[$0].staining })
    }

    /// Adds cells x0..<x1, y0..<y1 to those touched since the last step.
    private func touch(_ minX: Int, _ minY: Int, _ maxX: Int, _ maxY: Int) {
        let box = SIMD4(Int32(minX), Int32(minY), Int32(maxX), Int32(maxY))
        if let current = touched {
            touched = SIMD4(min(current.x, box.x), min(current.y, box.y), max(current.z, box.z), max(current.w, box.w))
        } else {
            touched = box
        }
    }

    /// The frame's brush tips: stamps of this frame refer to them by index. Call after beginFrame.
    /// Returns false (and the frame's stamps must be dropped) if there are too many.
    @discardableResult
    func setBrushTips(_ tips: [BrushTip]) -> Bool {
        guard !tips.isEmpty else { return true }
        guard tips.count <= Self.maxBrushTipsPerSlot else {
            EngineLog.logger.error("Brush tips over the frame limit: \(tips.count, privacy: .public)")
            return false
        }
        tips.withUnsafeBytes { bytes in
            brushTipBuffer.contents().advanced(by: brushTipBase * MemoryLayout<BrushTip>.stride)
                .copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
        return true
    }

    /// What brushes have laid since the last clear (read when the GPU is idle): water depth × cells,
    /// and pigment per slot.
    var brushLaid: (water: Double, pigment: SIMD4<Double>) {
        // Fixed-point sums (step 3.60; accountAdd in Surface.metal), as for the canvas's pickup.
        let words = brushLaidBuffer.contents().bindMemory(to: UInt32.self, capacity: 10)
        let values = (0..<5).map { Double(Int64(bitPattern: UInt64(words[2 * $0 + 1]) << 32 | UInt64(words[2 * $0]))) / PaintSimulation.accountScale }
        return (values[0], SIMD4(values[1], values[2], values[3], values[4]))
    }

    /// Starts a frame that uses `slot`; its force splat region is free once that slot's previous frame completed.
    func beginFrame(slot: Int) {
        forceSlotStart = (slot % Self.splatSlots) * Self.maxForceSplatsPerSlot
        forceCursor = forceSlotStart
        brushTipBase = (slot % Self.splatSlots) * Self.maxBrushTipsPerSlot
    }

    var allTextures: [any MTLTexture] {
        [water.read, water.write, damp.read, damp.write, velocity.read, velocity.write, pigment.read, pigment.write,
         deposit.read, deposit.write, fixedPigment.read, fixedPigment.write, coarseMask, coarseTemp, coarseBlurred, washFresh, resist,
         pen.read, pen.write, graphite, graphiteCommitted]
    }

    /// 1 for each ink slot that granulates (step 3.22); set with the inks.
    var granulates = SIMD4<Float>.zero

    /// Per slot, the share of what settles out of water that stains the paper (step 3.24).
    var staining = SIMD4<Float>.zero

    func setInkSlots(_ inks: [InkSlot]) {
        granulates = SIMD4((0..<4).map { $0 < inks.count && inks[$0].granulates ? Float(1) : 0 })
        staining = SIMD4((0..<4).map { $0 < inks.count ? inks[$0].staining : 0 })
        slots.setBaseInks(inks)
        lockedLayers = LockedLayers()
    }

    var paperParams: PaperParams {
        material.paper ?? MaterialParams.watercolourPaper.paper!
    }

    // MARK: - Step

    /// Cells per canvas pixel, squared: converts spreads in canvas px²/s to cells²/s.
    private var cellsPerPixelSquared: Float {
        let ratio = Float(size.shortSide) / Float(canvas.shortSide)
        return ratio * ratio
    }

    /// A spread pass moves k of each difference to the cells 1 to 6 away along x and y (Surface.metal
    /// SpreadReach), which spreads D t = k Σ s² = 91 k cells², and k is at most 1 / (4 × 6).
    static let spreadPerK: Float = 91
    /// A long fibre's typical length and width, canvas px (step 3.25, rice paper).
    static let fibreLength: Float = 300
    static let fibreWidth: Float = 1.5
    static let maxSpreadK: Float = 1.0 / 24.0
    static let maxSpreadPasses = 4

    /// Explicit pigment-spread passes per step: enough that k stays under its limit (1 to
    /// maxSpreadPasses; past it the shader holds k at the limit). A pair of cells exchanges through
    /// water or into damp paper, never both, so the larger of the two spreads sets it.
    var diffusionPasses: Int {
        let paper = paperParams
        let k = max(paper.pigmentDiffusion, paper.dampSpread) * cellsPerPixelSquared * Float(stepSeconds) / Self.spreadPerK
        // An even number: passes alternate along the axes and the diagonals.
        let passes = min(max(Int((k / Self.maxSpreadK).rounded(.up)), 1), Self.maxSpreadPasses)
        return passes + passes % 2
    }

    /// The surface wicks (silk, step 3.39): its transport moves all the water and spreads the
    /// pigment (step 3.59); the flow and the spread passes do not run.
    var wicks: Bool { paperParams.wicking > 1 }

    /// Silk's spread in its transport (step 3.59): D t per unit of k a step on average, Σ weight ×
    /// r² over an axis step's pairs (1...9: 285) and a diagonal step's (1...7 at the diagonal
    /// weight 15333 / 18704, each r² twice: 2 × 0.820 × 140), halved.
    static let wickSpreadPerK: Float = (285 + 2 * (15333 / 18704) * 140) / 2

    func stepParams(forceCount: Int = 0) -> SurfaceParams {
        let paper = paperParams
        let dt = Float(stepSeconds)
        let passDt = dt / Float(diffusionPasses)
        // Silk spreads once a step over its wicking pairs (step 3.59).
        let spreadDt = wicks ? dt : passDt
        let spreadPerK = wicks ? Self.wickSpreadPerK : Self.spreadPerK
        return SurfaceParams(
            dt: dt,
            gravity: tuning.gravity,
            damping: tuning.damping,
            maxSpeed: SurfaceTuning.maxCourant / dt,
            slope: tuning.paperSlope * paper.toothStrength,
            edgePush: tuning.edgePush * paper.edgeDarkening,
            edgeEvaporation: tuning.edgeEvaporation * paper.edgeDarkening,
            absorbency: paper.absorbency,
            capacity: tuning.capacity * paper.holding,
            dryingRate: paper.dryingRate,
            // Silk wicks (step 3.39): its front moves on in shallower water.
            pinDepth: tuning.pinDepth / paper.wicking,
            wetThreshold: tuning.wetThreshold,
            capillary: tuning.capillary,
            anisotropy: paper.fibreAnisotropy,
            depositRate: tuning.depositRate,
            liftRate: tuning.liftRate,
            shallowDepth: tuning.shallowDepth,
            deepDepth: tuning.deepDepth,
            granulation: paper.granulation,
            step: UInt32(truncatingIfNeeded: stepCount),
            forceCount: UInt32(forceCount),
            forceReach: Self.forceReach,
            frontRoughness: tuning.frontRoughness,
            frontTexels: tuning.frontScale * Float(size.shortSide) / Float(canvas.shortSide),
            diffusion: paper.pigmentDiffusion * cellsPerPixelSquared * spreadDt / spreadPerK,
            dampSpread: paper.dampSpread * cellsPerPixelSquared * spreadDt / spreadPerK,
            rimSettle: tuning.rimSettle,
            backrun: paper.backrunStrength,
            granulates: granulates,
            staining: staining,
            fibreWick: tuning.fibreWick * paper.fibreLayer,
            fibreBase: tuning.fibreBase,
            wickRate: paper.wicking > 1 ? SurfaceTuning.wickRate * paper.wicking : 0,
            wickLevel: SurfaceTuning.wickLevel
        )
    }

    /// Encodes one fixed time step. Wet splats and brush stamps add water and pigment; force
    /// splats push the water.
    func encodeStep(into recorder: FrameRecorder, splats: [Splat], stamps: [BrushStamp] = []) {
        encodePaperIfNeeded(into: recorder)
        // Locks and folds (step C4b) the host has not encoded yet, before the step's stamps.
        encodeSlotOperations(into: recorder)
        for stamp in stamps where (0..<4).contains(Int(stamp.slot)) && (stamp.concentration > 0 || stamp.bleed > 0) {
            slots.painted(slot: Int(stamp.slot), step: stepCount)
        }
        washMarks = stamps.filter { $0.standing > 0 }.map { stamp in
            SIMD4(stamp.position.x, stamp.position.y, Self.washFreshReach * max(stamp.radius, 0.5 * stamp.extent), 0)
        }
        let wet = splats.filter(\.isWater)
        for splat in wet where splat.value.z > 0 {
            slots.painted(slot: Int(splat.value.y), step: stepCount)
        }
        let forces = splats.filter { $0.kind == Splat.Kind.force.rawValue }
        let resists = splats.filter { $0.kind == Splat.Kind.resist.rawValue }
        if !wet.isEmpty || !stamps.isEmpty || !resists.isEmpty {
            recorder.compute(.splats) { encoder in
                if !resists.isEmpty {
                    hasResist = true
                    encodeResist(resists, encoder: encoder)
                }
                if !wet.isEmpty { encodeWetSplats(wet, encoder: encoder) }
                if !stamps.isEmpty { encodeBrushStamps(stamps, encoder: encoder) }
            }
        }
        let count = min(forces.count, forceSlotStart + Self.maxForceSplatsPerSlot - forceCursor)
        if count < forces.count {
            EngineLog.logger.error("Surface force splats over the frame limit: \(forces.count - count, privacy: .public) skipped")
        }
        let forceOffset = forceCursor * MemoryLayout<Splat>.stride
        if count > 0 {
            forces.withUnsafeBytes { bytes in
                forceBuffer.contents().advanced(by: forceOffset)
                    .copyMemory(from: bytes.baseAddress!, byteCount: count * MemoryLayout<Splat>.stride)
            }
            forceCursor += count
        }
        var params = stepParams(forceCount: count)
        if wicks && wickKey != params.frontTexels {
            wickKey = params.frontTexels
            recorder.compute(.splats) { encoder in
                encoder.setComputePipelineState(pipelines.wickUneven)
                encoder.setTexture(wickUneven, index: 0)
                encoder.setBytes(&params, length: MemoryLayout<SurfaceParams>.stride, index: 0)
                dispatch(encoder, size: size)
            }
        }
        recorder.compute(.paperFlow) { encoder in
            encodeWetArea(params: &params, encoder: encoder)
            // Silk (step 3.59): the wicking moves all its water, so the flow does not run.
            if !wicks {
                encodeFlow(params: &params, forceOffset: forceOffset, encoder: encoder)
            }
        }
        recorder.compute(.paperWater) { encoder in
            encodeTransport(params: &params, encoder: encoder)
            // Silk's spread runs in its transport (step 3.59).
            if !wicks && (params.diffusion > 0 || params.dampSpread > 0) {
                encodeDiffusion(params: &params, encoder: encoder)
            }
            // A picked colour waiting for a slot (step C4b): which slots are dry enough to lock.
            slots.encodeCheck(encoder: encoder, water: water.read, damp: damp.read, pigment: pigment.read,
                              deposit: deposit.read, step: stepCount, commandBuffer: recorder.commandBuffer) { encoder, index in
                dispatchRegion(encoder, index: index)
            }
        }
        time += stepSeconds
        stepCount += 1
    }

    /// Applies wet splats without advancing time, for setting up a scene.
    func encodeSplatsOnly(into recorder: FrameRecorder, splats: [Splat]) {
        encodePaperIfNeeded(into: recorder)
        let wet = splats.filter(\.isWater)
        guard !wet.isEmpty else { return }
        recorder.compute(.splats) { encoder in encodeWetSplats(wet, encoder: encoder) }
    }

    /// Zeroes the water, dampness, velocity and pigment; the paper stays (and is made if needed).
    func encodeClear(into recorder: FrameRecorder) {
        encodePaperIfNeeded(into: recorder)
        memset(brushLaidBuffer.contents(), 0, brushLaidBuffer.length)
        // Every field zero on both sides: no tile needs to run (step 3.58), and none has changed
        // since the base an undo capture starts from, made right after the clear (UndoMachine.prime).
        touched = nil
        slots.cleared()
        syncSlots()
        graphiteChanged = true
        hasPen = allChannels
        hasResist = allChannels
        hasGraphite = allChannels
        recorder.compute(.splats) { encoder in
            encoder.setComputePipelineState(pipelines.zero)
            for texture in allTextures {
                encoder.setTexture(texture, index: 0)
                dispatch(encoder, size: GridSize(width: texture.width, height: texture.height))
            }
            encodeRegionClear(encoder: encoder)
        }
    }

    /// Makes the paper's height field when the paper's tooth or fibres differ from the one made.
    func encodePaperIfNeeded(into recorder: FrameRecorder) {
        let paper = paperParams
        let key = SIMD4(paper.toothScale + 1000 * paper.weave, paper.fibreAnisotropy, Float(Self.paperSeed % 65_536), paper.fibreLayer)
        guard key != paperKey else { return }
        paperKey = key
        paperVersion += 1
        let texelsPerPixel = Float(size.shortSide) / Float(canvas.shortSide)
        var params = PaperGenParams(featureTexels: paper.toothScale * texelsPerPixel,
                                    anisotropy: paper.fibreAnisotropy, seed: Self.paperSeed,
                                    fibreLayer: paper.fibreLayer, fibreTexels: Self.fibreLength * texelsPerPixel,
                                    fibreWidth: max(Self.fibreWidth * texelsPerPixel, 1.2),
                                    weaveTexels: paper.weave * texelsPerPixel)
        recorder.compute(.splats) { encoder in
            encoder.setComputePipelineState(pipelines.generate)
            encoder.setTexture(self.paper, index: 0)
            encoder.setTexture(self.fibres, index: 1)
            encoder.setBytes(&params, length: MemoryLayout<PaperGenParams>.stride, index: 0)
            dispatch(encoder, size: size)
        }
    }

    // MARK: - Passes

    func encodeWetSplats(_ splats: [Splat], encoder: any MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(pipelines.splatWet)
        encoder.setTexture(water.read, index: 0)
        encoder.setTexture(pigment.read, index: 1)
        encoder.setTexture(resist, index: 2)
        encoder.setTexture(damp.read, index: 3)
        encoder.setTexture(washFresh, index: 4)
        let step = UInt32(truncatingIfNeeded: stepCount)
        var washKernel = false
        for (index, original) in splats.enumerated() {
            var splat = original
            let centre = splat.position * SIMD2(Float(size.width), Float(size.height))
            // A drop on watercolour paper (negative depth, step P3) has its own kernel, and into a
            // wash it may spread wider; every other drop the kernel and reach it had.
            let wash = splat.value.w < 0
            if wash != washKernel {
                encoder.setComputePipelineState(wash ? pipelines.splatWetWash : pipelines.splatWet)
                washKernel = wash
            }
            let extent = wash ? Self.wetReach * Self.washDropSpread * splat.radius * Float(size.shortSide) + 1
                : Self.wetReach * splat.radius * Float(size.shortSide) + 1
            let minX = max(Int((centre.x - extent).rounded(.down)), 0)
            let minY = max(Int((centre.y - extent).rounded(.down)), 0)
            let maxX = min(Int((centre.x + extent).rounded(.up)), size.width)
            let maxY = min(Int((centre.y + extent).rounded(.up)), size.height)
            guard maxX > minX, maxY > minY else { continue }
            touch(minX, minY, maxX, maxY)
            var origin = SIMD2<UInt32>(UInt32(minX), UInt32(minY))
            // Each splat rounds with its own random numbers.
            var splatStep = step &+ UInt32(truncatingIfNeeded: index) &* 7919
            encoder.setBytes(&splat, length: MemoryLayout<Splat>.stride, index: 0)
            encoder.setBytes(&origin, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
            encoder.setBytes(&splatStep, length: MemoryLayout<UInt32>.stride, index: 2)
            dispatch(encoder, size: GridSize(width: maxX - minX, height: maxY - minY))
        }
    }

    /// Must match WashDropSpread in Surface.metal (step P3).
    static let washDropSpread: Float = 2.3

    /// Proximity beside a resist line in which drying dye pools, canvas px (step 3.39).
    static let resistReach: Float = 5

    /// Resist splats (step 3.39), one dispatch each over its disc and the proximity around it.
    func encodeResist(_ splats: [Splat], encoder: any MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(pipelines.resist)
        encoder.setTexture(resist, index: 0)
        let cellsPerPixel = Float(size.shortSide) / Float(canvas.shortSide)
        for original in splats {
            var splat = original
            splat.value.x = Self.resistReach * cellsPerPixel
            let centre = splat.position * SIMD2(Float(size.width), Float(size.height))
            let extent = splat.radius * Float(size.shortSide) + splat.value.x + 2
            let minX = max(Int((centre.x - extent).rounded(.down)), 0)
            let minY = max(Int((centre.y - extent).rounded(.down)), 0)
            let maxX = min(Int((centre.x + extent).rounded(.up)), size.width)
            let maxY = min(Int((centre.y + extent).rounded(.up)), size.height)
            guard maxX > minX, maxY > minY else { continue }
            touch(minX, minY, maxX, maxY)
            var origin = SIMD2<UInt32>(UInt32(minX), UInt32(minY))
            encoder.setBytes(&splat, length: MemoryLayout<Splat>.stride, index: 0)
            encoder.setBytes(&origin, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
            dispatch(encoder, size: GridSize(width: maxX - minX, height: maxY - minY))
        }
    }

    /// Brush stamps, one dispatch each over its square, in order.
    func encodeBrushStamps(_ stamps: [BrushStamp], encoder: any MTLComputeCommandEncoder) {
        func bindBrush() {
            encoder.setComputePipelineState(pipelines.brush)
            encoder.setTexture(water.read, index: 0)
            encoder.setTexture(pigment.read, index: 1)
            encoder.setTexture(paper, index: 2)
            encoder.setTexture(damp.read, index: 3)
            encoder.setTexture(deposit.read, index: 4)
            encoder.setTexture(fixedPigment.read, index: 5)
            var stains = staining
            encoder.setBytes(&stains, length: MemoryLayout<SIMD4<Float>>.stride, index: 5)
            encoder.setBuffer(brushTipBuffer, offset: 0, index: 0)
            encoder.setBuffer(brushLaidBuffer, offset: 0, index: 4)
            encoder.setTexture(resist, index: 6)
            encoder.setTexture(pen.read, index: 7)
        }
        bindBrush()
        let step = UInt32(truncatingIfNeeded: stepCount)
        var brushBound = true
        var graphiteBox: SIMD4<Int32>?
        for (index, original) in stamps.enumerated() {
            if original.slot == Int32(PenModel.inkSlot) {
                hasPen = true
            }
            // The pencil's and the finger's graphite stamps (step 3.48) have kernels of their own;
            // they change the committed graphite (the tails come after, step 3.51).
            if original.slot == PencilModel.slot || original.slot == SmudgeModel.slot {
                if let box = encodeGraphiteStamp(original, index: index, into: graphiteCommitted, encoder: encoder) {
                    graphiteBox = Self.union(graphiteBox, box)
                }
                brushBound = false
                continue
            }
            if original.slot == PencilModel.tailSlot {
                graphiteBox = Self.union(graphiteBox, graphiteSquare(original))
                continue
            }
            if original.slot == BlotModel.slot {
                encodeBlotStamp(original, encoder: encoder)
                brushBound = false
                continue
            }
            if !brushBound {
                bindBrush()
                brushBound = true
            }
            var stamp = original
            stamp.tipOffset += UInt32(brushTipBase)
            let reach = max(stamp.extent, stamp.bleedRadius)
            let minX = max(Int((stamp.position.x - reach).rounded(.down)), 0)
            let minY = max(Int((stamp.position.y - reach).rounded(.down)), 0)
            let maxX = min(Int((stamp.position.x + reach).rounded(.up)), size.width)
            let maxY = min(Int((stamp.position.y + reach).rounded(.up)), size.height)
            guard maxX > minX, maxY > minY else { continue }
            touch(minX, minY, maxX, maxY)
            var origin = SIMD2<UInt32>(UInt32(minX), UInt32(minY))
            var stampStep = step &* 4099 &+ UInt32(truncatingIfNeeded: index) &* 7919
            encoder.setBytes(&stamp, length: MemoryLayout<BrushStamp>.stride, index: 1)
            encoder.setBytes(&origin, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 2)
            encoder.setBytes(&stampStep, length: MemoryLayout<UInt32>.stride, index: 3)
            dispatch(encoder, size: GridSize(width: maxX - minX, height: maxY - minY))
        }
        if let graphiteBox {
            encodeGraphiteTails(stamps, changed: graphiteBox, encoder: encoder)
        }
    }

    static func union(_ a: SIMD4<Int32>?, _ b: SIMD4<Int32>?) -> SIMD4<Int32>? {
        guard let a else { return b }
        guard let b else { return a }
        return SIMD4(min(a.x, b.x), min(a.y, b.y), max(a.z, b.z), max(a.w, b.w))
    }

    /// A graphite stamp's square on the canvas (canvas px: x0, y0, x1, y1), nil if off it.
    private func graphiteSquare(_ stamp: BrushStamp) -> SIMD4<Int32>? {
        let reach = stamp.extent
        let minX = max(Int((stamp.position.x - reach).rounded(.down)), 0)
        let minY = max(Int((stamp.position.y - reach).rounded(.down)), 0)
        // Graphite stamps are in canvas px, on the canvas-sized graphite (step 3.49).
        let maxX = min(Int((stamp.position.x + reach).rounded(.up)), canvas.width)
        let maxY = min(Int((stamp.position.y + reach).rounded(.up)), canvas.height)
        guard maxX > minX, maxY > minY else { return nil }
        return SIMD4(Int32(minX), Int32(minY), Int32(maxX), Int32(maxY))
    }

    /// One step's press of the blotter (step 3.51), over its square of cells: it drinks the water
    /// and the pigment floating in it.
    private func encodeBlotStamp(_ original: BrushStamp, encoder: any MTLComputeCommandEncoder) {
        var stamp = original
        let reach = stamp.extent
        let minX = max(Int((stamp.position.x - reach).rounded(.down)), 0)
        let minY = max(Int((stamp.position.y - reach).rounded(.down)), 0)
        let maxX = min(Int((stamp.position.x + reach).rounded(.up)), size.width)
        let maxY = min(Int((stamp.position.y + reach).rounded(.up)), size.height)
        guard maxX > minX, maxY > minY else { return }
        touch(minX, minY, maxX, maxY)
        var origin = SIMD2<UInt32>(UInt32(minX), UInt32(minY))
        var stains = staining
        encoder.setComputePipelineState(pipelines.blot)
        encoder.setTexture(water.read, index: 0)
        encoder.setTexture(pigment.read, index: 1)
        encoder.setTexture(pen.read, index: 2)
        encoder.setTexture(damp.read, index: 3)
        encoder.setTexture(deposit.read, index: 4)
        encoder.setTexture(fixedPigment.read, index: 5)
        encoder.setBytes(&stamp, length: MemoryLayout<BrushStamp>.stride, index: 0)
        encoder.setBytes(&origin, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
        encoder.setBytes(&stains, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
        // Watercolour paper (step P3): the blotter lifts loose settled pigment too.
        var paperLift: Float = paperParams.brushDraw == 0 && paperParams.wicking <= 1 ? BlotModel.paperLift : 0
        encoder.setBytes(&paperLift, length: MemoryLayout<Float>.stride, index: 3)
        dispatch(encoder, size: GridSize(width: maxX - minX, height: maxY - minY))
    }

    /// Ages the surface dry at once over `box` (canvas px: x0, y0, x1, y1), as drying would leave
    /// it (step 3.51, for scenes): no water or dampness, the floating pigment settled.
    func encodeDryOut(into recorder: FrameRecorder, box: SIMD4<Float>) {
        let cells = Float(size.shortSide) / Float(canvas.shortSide)
        let minX = max(Int((box.x * cells).rounded(.down)), 0), minY = max(Int((box.y * cells).rounded(.down)), 0)
        let maxX = min(Int((box.z * cells).rounded(.up)), size.width), maxY = min(Int((box.w * cells).rounded(.up)), size.height)
        guard maxX > minX, maxY > minY else { return }
        touch(minX, minY, maxX, maxY)
        var origin = SIMD2<UInt32>(UInt32(minX), UInt32(minY))
        var stains = staining
        recorder.compute(.splats) { encoder in
            encoder.setComputePipelineState(pipelines.dryOut)
            for (index, texture) in [water.read, damp.read, velocity.read, pigment.read, deposit.read, fixedPigment.read, pen.read].enumerated() {
                encoder.setTexture(texture, index: index)
            }
            encoder.setBytes(&origin, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
            encoder.setBytes(&stains, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
            dispatch(encoder, size: GridSize(width: maxX - minX, height: maxY - minY))
        }
    }

    /// The step's graphite (step 3.51), after its pencil and smudge stamps changed the committed
    /// graphite over `changed`: the shown graphite is set back to the committed over that and over
    /// the tails drawn last, and the tails among `stamps` are drawn on it.
    private func encodeGraphiteTails(_ stamps: [BrushStamp], changed: SIMD4<Int32>, encoder: any MTLComputeCommandEncoder) {
        guard let box = Self.union(changed, tailBox) else { return }
        graphiteChanged = true
        hasGraphite = true
        var origin = SIMD2<UInt32>(UInt32(box.x), UInt32(box.y))
        encoder.setComputePipelineState(pipelines.graphiteRestore)
        encoder.setTexture(graphiteCommitted, index: 0)
        encoder.setTexture(graphite, index: 1)
        encoder.setBytes(&origin, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
        dispatch(encoder, size: GridSize(width: Int(box.z - box.x), height: Int(box.w - box.y)))
        var drawn: SIMD4<Int32>?
        for (index, stamp) in stamps.enumerated() where stamp.slot == PencilModel.tailSlot {
            var tail = stamp
            tail.slot = PencilModel.slot
            if let square = encodeGraphiteStamp(tail, index: index, into: graphite, encoder: encoder) {
                drawn = Self.union(drawn, square)
            }
        }
        tailBox = drawn
    }

    /// One pencil or smudge stamp (step 3.48), over its square, on `target` (step 3.51: the
    /// committed graphite, or the shown one for a tail). It changes the graphite only, so it does
    /// not widen the step's region (the water, dampness and pigment are as they were). Returns its square.
    @discardableResult
    private func encodeGraphiteStamp(_ original: BrushStamp, index: Int, into target: any MTLTexture,
                                     encoder: any MTLComputeCommandEncoder) -> SIMD4<Int32>? {
        var stamp = original
        guard let box = graphiteSquare(stamp) else { return nil }
        hasGraphite = true
        graphiteChanged = true
        let minX = Int(box.x), minY = Int(box.y), maxX = Int(box.z), maxY = Int(box.w)
        var origin = SIMD2<UInt32>(UInt32(minX), UInt32(minY))
        var stampStep = UInt32(truncatingIfNeeded: stepCount) &* 4099 &+ UInt32(truncatingIfNeeded: index) &* 7919
        let square = GridSize(width: maxX - minX, height: maxY - minY)
        if stamp.slot == PencilModel.slot {
            encoder.setComputePipelineState(pipelines.graphite)
            encoder.setTexture(target, index: 0)
            encoder.setTexture(paper, index: 1)
            encoder.setBytes(&stamp, length: MemoryLayout<BrushStamp>.stride, index: 0)
            encoder.setBytes(&origin, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
            encoder.setBytes(&stampStep, length: MemoryLayout<UInt32>.stride, index: 2)
            dispatch(encoder, size: square)
        } else {
            encoder.setComputePipelineState(pipelines.smudge)
            encoder.setTexture(target, index: 0)
            encoder.setTexture(graphiteScratch, index: 1)
            encoder.setBytes(&stamp, length: MemoryLayout<BrushStamp>.stride, index: 0)
            encoder.setBytes(&origin, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
            encoder.setBytes(&stampStep, length: MemoryLayout<UInt32>.stride, index: 2)
            dispatch(encoder, size: square)
            encoder.setComputePipelineState(pipelines.smudgeCopy)
            encoder.setTexture(graphiteScratch, index: 0)
            encoder.setTexture(target, index: 1)
            dispatch(encoder, size: square)
        }
        return box
    }

    /// The wet area at a quarter of the resolution, blurred.
    func encodeWetArea(params: inout SurfaceParams, encoder: any MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(pipelines.coarseMask)
        encoder.setTexture(water.read, index: 0)
        encoder.setTexture(damp.read, index: 1)
        encoder.setTexture(coarseMask, index: 2)
        encoder.setTexture(washFresh, index: 3)
        encoder.setBytes(&params, length: MemoryLayout<SurfaceParams>.stride, index: 0)
        encoder.setBuffer(regionBuffer, offset: 0, index: 1)
        var marks = washMarks.isEmpty ? [SIMD4<Float>(0, 0, 0, 0)] : washMarks
        marks.withUnsafeMutableBytes { bytes in
            encoder.setBytes(bytes.baseAddress!, length: bytes.count, index: 2)
        }
        var fresh = SIMD2<Float>(Float(washMarks.count), params.dt / Self.washHold)
        encoder.setBytes(&fresh, length: MemoryLayout<SIMD2<Float>>.stride, index: 3)
        dispatch(encoder, size: coarseSize)
        washMarks = []

        encoder.setComputePipelineState(pipelines.blur)
        for (input, output, axis) in [(coarseMask, coarseTemp, SIMD3<Int32>(1, 0, Int32(tuning.blurRadius))),
                                      (coarseTemp, coarseBlurred, SIMD3<Int32>(0, 1, Int32(tuning.blurRadius)))] {
            var axis = axis
            encoder.setTexture(input, index: 0)
            encoder.setTexture(output, index: 1)
            encoder.setBytes(&axis, length: MemoryLayout<SIMD3<Int32>>.stride, index: 0)
            dispatch(encoder, size: coarseSize)
        }

        encoder.setComputePipelineState(pipelines.tiles)
        var box = wholeGridRegion ? SIMD4(0, 0, Int32(size.width), Int32(size.height)) : touched ?? SIMD4<Int32>(0, 0, 0, 0)
        var extent = SIMD2<Int32>(Int32(size.width), Int32(size.height))
        touched = nil
        encoder.setBuffer(regionBuffer, offset: 0, index: 0)
        encoder.setBytes(&box, length: MemoryLayout<SIMD4<Int32>>.stride, index: 1)
        encoder.setBytes(&extent, length: MemoryLayout<SIMD2<Int32>>.stride, index: 2)
        encoder.dispatchThreads(MTLSize(width: regionTileCount, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: min(regionTileCount, 256), height: 1, depth: 1))
        encoder.setComputePipelineState(pipelines.tileArguments)
        encoder.setBuffer(regionBuffer, offset: 0, index: 0)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
    }

    /// Dispatches over this step's region (steps 3.27, 3.58): a threadgroup for each listed block,
    /// the block list at `index`.
    func dispatchRegion(_ encoder: any MTLComputeCommandEncoder, index: Int) {
        encoder.setBuffer(regionBuffer, offset: blockListOffset, index: index)
        encoder.dispatchThreadgroups(indirectBuffer: regionBuffer, indirectBufferOffset: Self.regionArgsOffset,
                                     threadsPerThreadgroup: Self.threadgroupSize)
    }

    func encodeFlow(params: inout SurfaceParams, forceOffset: Int, encoder: any MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(pipelines.flow)
        encoder.setTexture(water.read, index: 0)
        encoder.setTexture(damp.read, index: 1)
        encoder.setTexture(paper, index: 2)
        encoder.setTexture(coarseBlurred, index: 3)
        encoder.setTexture(velocity.read, index: 4)
        encoder.setTexture(velocity.write, index: 5)
        encoder.setBytes(&params, length: MemoryLayout<SurfaceParams>.stride, index: 0)
        encoder.setBuffer(forceBuffer, offset: forceOffset, index: 1)
        dispatchRegion(encoder, index: 2)
        velocity.swap()
    }

    func encodeTransport(params: inout SurfaceParams, encoder: any MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(wicks ? pipelines.transportWick[hasPen ? 1 : 0] : pipelines.transport[hasPen ? 1 : 0][hasResist ? 1 : 0])
        encoder.setTexture(water.read, index: 0)
        encoder.setTexture(damp.read, index: 1)
        encoder.setTexture(pigment.read, index: 2)
        encoder.setTexture(deposit.read, index: 3)
        encoder.setTexture(paper, index: 4)
        encoder.setTexture(coarseBlurred, index: 5)
        encoder.setTexture(velocity.read, index: 6)
        encoder.setTexture(water.write, index: 7)
        encoder.setTexture(damp.write, index: 8)
        encoder.setTexture(pigment.write, index: 9)
        encoder.setTexture(deposit.write, index: 10)
        encoder.setTexture(fixedPigment.read, index: 11)
        encoder.setTexture(fixedPigment.write, index: 12)
        encoder.setTexture(fibres, index: 13)
        encoder.setTexture(resist, index: 14)
        encoder.setTexture(pen.read, index: 15)
        encoder.setTexture(pen.write, index: 16)
        encoder.setTexture(wickUneven, index: 17)
        encoder.setBytes(&params, length: MemoryLayout<SurfaceParams>.stride, index: 0)
        var settle = PenModel.settle(absorbency: paperParams.absorbency)
        encoder.setBytes(&settle, length: MemoryLayout<Float>.stride, index: 2)
        dispatchRegion(encoder, index: 1)
        water.swap()
        damp.swap()
        pigment.swap()
        deposit.swap()
        fixedPigment.swap()
        pen.swap()
    }

    /// Pigment spreads through the wet area, in `diffusionPasses` explicit passes.
    func encodeDiffusion(params: inout SurfaceParams, encoder: any MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(pipelines.diffuse[hasPen ? 1 : 0])
        encoder.setTexture(water.read, index: 0)
        encoder.setTexture(damp.read, index: 1)
        encoder.setBytes(&params, length: MemoryLayout<SurfaceParams>.stride, index: 0)
        for pass in 0..<diffusionPasses {
            var index = UInt32(pass)
            encoder.setTexture(pigment.read, index: 2)
            encoder.setTexture(pigment.write, index: 3)
            encoder.setTexture(pen.read, index: 4)
            encoder.setTexture(pen.write, index: 5)
            encoder.setBytes(&index, length: MemoryLayout<UInt32>.stride, index: 1)
            dispatchRegion(encoder, index: 2)
            pigment.swap()
            pen.swap()
        }
    }

    private func dispatch(_ encoder: any MTLComputeCommandEncoder, size: GridSize) {
        encoder.dispatchThreads(MTLSize(width: size.width, height: size.height, depth: 1),
                                threadsPerThreadgroup: Self.threadgroupSize)
    }
}

/// The engine's constants of a surface: how water flows, soaks in and dries, and how pigment
/// settles. Not material fields: a material sets the paper (PaperParams), these set the physics.
/// Public so the preview tool can calibrate them (`--set tuning.key=value`).
public struct SurfaceTuning: Sendable, Equatable, Codable {
    /// At most this share of a cell's water leaves by one face in a step, so water never goes negative.
    static let maxCourant: Float = 0.25

    /// Acceleration per unit of surface height difference between neighbours, in cells/s². Waves move
    /// at most about 0.65 cells per step at full depth (sqrt(6000) / 120), inside the scheme's limit.
    public var gravity: Float = 6000
    /// Velocity damping per second: water creeps rather than sloshes. With gravity it sets how far a
    /// fresh dab spreads (calibrated: a 0.5 s dab to 1.3× its radius).
    public var damping: Float = 4
    /// Surface height per unit of the paper's broad height (its cockle), times toothStrength: standing
    /// water gathers in the paper's gentle hollows.
    public var paperSlope: Float = 0.15
    /// Surface height taken away at a wash's edge, times edgeDarkening: water and pigment drift outward.
    public var edgePush: Float = 0.08
    /// Extra evaporation at a wash's edge, times edgeDarkening (Curtis: the edge dries first).
    public var edgeEvaporation: Float = 5
    /// The wet area is blurred out to this many quarter-resolution cells to find a wash's edge.
    public var blurRadius: Int = 6
    /// Water the paper holds when saturated.
    public var capacity: Float = 0.1
    /// A wet edge moves on into dry paper while the water next to it is deeper than this.
    public var pinDepth: Float = 0.05
    /// Paper damper than this (0...1) counts as wet: water may flow into it.
    public var wetThreshold: Float = 0.25
    /// Dampness a dry cell gains per second per unit of water beside it (slight capillary spread).
    /// Silk's wicking (step 3.39): damp exchange between wet cells per second per unit of the
    /// material's wicking, and the neighbour damp that wets a dry cell.
    static let wickRate: Float = 4
    static let wickLevel: Float = 0.32
    public var capillary: Float = 0.6
    /// How unevenly a wet edge advances into dry paper (step 3.16): its pinning depth is pinDepth ×
    /// exp(frontRoughness × unevenness), the unevenness from the paper's height and a fixed noise.
    public var frontRoughness: Float = 0.7
    /// Size of the fixed unevenness of the wet edge, in canvas pixels.
    public var frontScale: Float = 24
    /// Settling is up to 1 + rimSettle times faster across a wash's edge zone, most at the edge
    /// (step 3.16), so pigment drawn outward settles over a soft band, not a one-cell crust.
    public var rimSettle: Float = 10
    /// Pigment in water settling per second (times 0.2 in deep water up to 1.2 in none, and lower on
    /// the tooth with granulation).
    public var depositRate: Float = 0.12
    /// Settled pigment lifting back per second in deep water.
    public var liftRate: Float = 0.05
    /// Pigment settles faster in water shallower than this.
    public var shallowDepth: Float = 0.3
    /// Settled pigment lifts back in water deeper than this.
    public var deepDepth: Float = 0.5
    /// How strongly long fibres (paper fibreLayer 1) wick (step 3.25): water beside a fibre wets it
    /// at exp(-fibreWick × (1 - fibreBase)) of the usual pinning depth, so ink feathers out along the fibres.
    public var fibreWick: Float = 6
    /// The fibre amount (0...1) at which the pinning depth is unchanged: the paper between the
    /// fibres holds the front back by exp(fibreWick × fibreBase).
    public var fibreBase: Float = 0.4

    public static let standard = SurfaceTuning()
}

// MARK: - State (step 3.57)

/// The upload slots (`beginFrame` sets them every frame) are not state.
extension SurfaceSimulation: StateCarrier {
    private struct CPUState: CustomReflectable {
        var time: Double
        var stepCount: Int
        var paperVersion: Int
        var water, damp, velocity, pigment, deposit, fixedPigment, pen: PingPongTexture
        var tailBox: SIMD4<Int32>?
        var touched: SIMD4<Int32>?
        var hasPen, hasResist, hasGraphite: Bool
        var paperKey: SIMD4<Float>?
        var granulates: SIMD4<Float>
        var staining: SIMD4<Float>
        /// Free colour (step C4c): the slots, the pick and the locked paint.
        var slots: PaperSlotAllocator.State

        // The state hash dumps the CPU state: with no free colour and nothing locked it dumps as it
        // did before step C4c, so paper and silk hashes painted with the palette are unchanged.
        var customMirror: Mirror {
            var children: [(String, Any)] = [
                ("time", time), ("stepCount", stepCount), ("paperVersion", paperVersion), ("water", water), ("damp", damp),
                ("velocity", velocity), ("pigment", pigment), ("deposit", deposit), ("fixedPigment", fixedPigment),
                ("pen", pen), ("tailBox", tailBox as Any), ("touched", touched as Any), ("hasPen", hasPen),
                ("hasResist", hasResist), ("hasGraphite", hasGraphite), ("paperKey", paperKey as Any),
                ("granulates", granulates), ("staining", staining),
            ]
            if !slots.isUnused { children.append(("slots", slots)) }
            return Mirror(self, children: children.map { (label: Optional($0.0), value: $0.1) }, displayStyle: .struct)
        }
    }

    var cpuState: Any {
        CPUState(time: time, stepCount: stepCount, paperVersion: paperVersion, water: water, damp: damp, velocity: velocity,
                 pigment: pigment, deposit: deposit, fixedPigment: fixedPigment, pen: pen, tailBox: tailBox, touched: touched,
                 hasPen: hasPen, hasResist: hasResist, hasGraphite: hasGraphite,
                 paperKey: paperKey,
                 granulates: granulates, staining: staining, slots: slots.state)
    }

    func restoreCPU(_ state: Any) {
        guard let s = state as? CPUState else { preconditionFailure("Not a surface state") }
        time = s.time
        stepCount = s.stepCount
        paperVersion = s.paperVersion
        water = s.water
        damp = s.damp
        velocity = s.velocity
        pigment = s.pigment
        deposit = s.deposit
        fixedPigment = s.fixedPigment
        pen = s.pen
        tailBox = s.tailBox
        touched = s.touched
        hasPen = s.hasPen
        hasResist = s.hasResist
        hasGraphite = s.hasGraphite
        paperKey = s.paperKey
        granulates = s.granulates
        staining = s.staining
        // Free colour (step C4c): the slots and locked layers as they were (the layers' bytes come
        // back through the layout; a layer made since is dropped).
        slots.restore(s.slots)
        lockedLayers = LockedLayers(paint: slots.locked, absorbance: slots.folded)
    }

    /// Made again from the paper key (the paper and its fibres, unchanged until the material
    /// changes, which clears the history) or from its own (silk's unevenness, step 3.59), or
    /// written before every read: the wet area's coarse fields, the step's region, the lean
    /// capture's tile list, the smudge's scratch and the upload buffers.
    var immutableResources: [AnyObject] { [paper, fibres, wickUneven] }

    var transientResources: [AnyObject] {
        [paper, fibres, wickUneven, graphiteScratch, coarseMask, coarseTemp, coarseBlurred, washFresh, regionBuffer, snapshotList, forceBuffer, brushTipBuffer]
    }

    /// The wash's freshness (step R1): it fades over 4 s and steers drying and drops into a wash,
    /// so a restore that left it as it was continued differently.
    var trailingResources: [(object: AnyObject, label: String)] { [(washFresh, "SurfaceSimulation.washFresh")] }
}

// MARK: - Lean undo captures (step 3.58)

extension SurfaceSimulation: LeanStateCarrier {
    /// The fields on the grid, changed only inside the tiles the steps run over or the touched box:
    /// copied tile by tile. The pen's ink and the resist lines while none has been laid are zero.
    private var tiledFields: [(label: String, laid: Bool)] {
        [("water.read", true), ("damp.read", true), ("velocity.read", true), ("pigment.read", true),
         ("deposit.read", true), ("fixedPigment.read", true), ("pen.read", hasPen), ("resist", hasResist)]
    }

    func encodeLeanCapture(layout: StateLayout, into staging: any MTLBuffer, sinceLast: Bool,
                           commandBuffer: any MTLCommandBuffer) -> LeanCapture {
        let prefix = "SurfaceSimulation."
        var byLabel: [String: StateResource] = [:]
        for resource in layout.resources where resource.label.hasPrefix(prefix) {
            byLabel[String(resource.label.dropFirst(prefix.count))] = resource
        }
        var handled: Set<String> = []
        var zero: [Range<Int>] = []
        var fields = SnapshotFields()
        var textures: [any MTLTexture] = []
        var perCell = 0
        for (index, field) in tiledFields.enumerated() {
            guard let resource = byLabel[field.label], case let .texture(texture, bytes) = resource.kind,
                  texture.width == size.width, texture.height == size.height else { continue }
            handled.insert(resource.label)
            withUnsafeMutableBytes(of: &fields.offset) { $0.storeBytes(of: UInt32(resource.offset), toByteOffset: 4 * index, as: UInt32.self) }
            withUnsafeMutableBytes(of: &fields.bytes) { $0.storeBytes(of: UInt32(bytes), toByteOffset: 4 * index, as: UInt32.self) }
            textures.append(texture)
            if field.laid {
                fields.mask |= 1 << UInt32(index)
                perCell += bytes
            } else {
                zero.append(resource.offset..<resource.offset + resource.length)
            }
        }
        while textures.count < 8, let first = textures.first { textures.append(first) }
        if textures.count == 8, let encoder = commandBuffer.makeComputeCommandEncoder() {
            encoder.label = "Undo Capture Tiles"
            encoder.setComputePipelineState(pipelines.snapshotReset)
            encoder.setBuffer(snapshotList, offset: 0, index: 0)
            encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            encoder.setComputePipelineState(pipelines.snapshotList)
            var box = touched ?? SIMD4<Int32>(0, 0, 0, 0)
            var extent = SIMD2<Int32>(Int32(size.width), Int32(size.height))
            var all: UInt32 = sinceLast ? 0 : 1
            encoder.setBuffer(regionBuffer, offset: 0, index: 0)
            encoder.setBuffer(snapshotList, offset: 0, index: 1)
            encoder.setBytes(&box, length: MemoryLayout<SIMD4<Int32>>.stride, index: 2)
            encoder.setBytes(&extent, length: MemoryLayout<SIMD2<Int32>>.stride, index: 3)
            encoder.setBytes(&all, length: MemoryLayout<UInt32>.stride, index: 4)
            encoder.dispatchThreads(MTLSize(width: regionTileCount, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: min(regionTileCount, 256), height: 1, depth: 1))
            if fields.mask != 0 {
                encoder.setComputePipelineState(pipelines.snapshotCopy)
                encoder.setTextures(textures, range: 0..<8)
                encoder.setBuffer(staging, offset: 0, index: 0)
                encoder.setBytes(&fields, length: MemoryLayout<SnapshotFields>.stride, index: 1)
                encoder.setBuffer(snapshotList, offset: 0, index: 2)
                encoder.dispatchThreadgroups(indirectBuffer: snapshotList, indirectBufferOffset: 0,
                                             threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            }
            encoder.endEncoding()
        }
        // The graphite, on the canvas: whole if it changed since the last capture, zero if none
        // has been laid.
        var whole = 0
        let graphiteFields = ["graphite", "graphiteCommitted"].compactMap { byLabel[$0] }
        if !hasGraphite {
            zero += graphiteFields.map { $0.offset..<$0.offset + $0.length }
        } else if graphiteChanged || !sinceLast, let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.label = "Undo Capture Graphite"
            let partial = StateLayout(resources: graphiteFields, pairs: [], length: layout.length)
            StateResources.encodeCapture(partial, into: staging, encoder: blit)
            blit.endEncoding()
            whole = graphiteFields.reduce(0) { $0 + $1.length }
        }
        handled.formUnion(graphiteFields.map(\.label))
        graphiteChanged = false
        // The locked layers (step C4c): whole when a lock or fold changed them since the last
        // capture, else as the base holds them.
        let lockedFields = byLabel.filter { $0.key.hasPrefix("lockedLayers.") }.map(\.value)
        if !lockedChanged && sinceLast { handled.formUnion(lockedFields.map(\.label)) }
        lockedChanged = false
        lastCapture = (perCell, whole)
        return LeanCapture(handled: handled, zero: zero)
    }

    func encodeRestored(commandBuffer: any MTLCommandBuffer) {
        graphiteChanged = false
        lockedChanged = false
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encodeRegionClear(encoder: encoder, changedOnly: true)
        encoder.endEncoding()
    }

    /// Bytes the last lean capture copied (its GPU work done): the tiles listed, the whole fields.
    var lastCaptureBytes: Int {
        let words = snapshotList.contents().bindMemory(to: UInt32.self, capacity: 4 + regionTileCount)
        var cells = 0
        for index in 0..<Int(words[0]) {
            let tile = Int(words[4 + index])
            let x = tile % regionTiles.x * Self.regionTile, y = tile / regionTiles.x * Self.regionTile
            cells += (min(x + Self.regionTile, size.width) - x) * (min(y + Self.regionTile, size.height) - y)
        }
        return cells * lastCapture.perCell + lastCapture.whole
    }

    /// Clears the tiles' flags (now, last and changed; or changed only).
    func encodeRegionClear(encoder: any MTLComputeCommandEncoder, changedOnly: Bool = false) {
        encoder.setComputePipelineState(pipelines.regionClear)
        var range = SIMD2<UInt32>(UInt32(16 + (changedOnly ? 2 : 0) * regionTileCount), UInt32(16 + 3 * regionTileCount))
        encoder.setBuffer(regionBuffer, offset: 0, index: 0)
        encoder.setBytes(&range, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
        encoder.dispatchThreads(MTLSize(width: 3 * regionTileCount, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
    }
}

/// Matches SnapshotFields in Surface.metal.
private struct SnapshotFields {
    var offset: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0, 0, 0, 0)
    var bytes: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0, 0, 0, 0)
    var mask: UInt32 = 0
}

// MARK: - File state (step 4.7)

/// The ping-pong fields keep this simulation's own sides: a layout names a pair's read side, so
/// the saved bytes land in it. The paper is made from the material (its key stays this one's).
extension SurfaceSimulation: FileStateCarrier {
    private struct FileState: Codable {
        var time: Double
        var stepCount: Int
        var paperVersion: Int
        var tailBox: SIMD4<Int32>?
        var touched: SIMD4<Int32>?
        var hasPen, hasResist, hasGraphite: Bool
        var granulates: SIMD4<Float>
        var staining: SIMD4<Float>
        /// Free colour (step C4c): the slots, the pick and which locked layers the bytes hold;
        /// absent in older files and while no colour is picked or locked (the base inks then).
        var slots: PaperSlotAllocator.FileState?
        /// The read side's label of each field: the sides are put the same way round before the
        /// layout is taken (the state hash reads the labels).
        var reads: [String]
    }

    private var readLabels: [String] {
        [water, damp, velocity, pigment, deposit, fixedPigment, pen].map { $0.read.label ?? "" }
    }

    func fileState(_ state: Any, places: StatePlaces) throws -> Data {
        guard let s = state as? CPUState else { throw ArtworkStateError.notAState }
        return try JSONEncoder().encode(FileState(time: s.time, stepCount: s.stepCount, paperVersion: s.paperVersion,
                                                  tailBox: s.tailBox, touched: s.touched, hasPen: s.hasPen,
                                                  hasResist: s.hasResist, hasGraphite: s.hasGraphite,
                                                  granulates: s.granulates, staining: s.staining,
                                                  slots: try PaperSlotAllocator.fileState(s.slots),
                                                  reads: [s.water, s.damp, s.velocity, s.pigment, s.deposit, s.fixedPigment, s.pen]
                                                      .map { $0.read.label ?? "" }))
    }

    func prepare(forFile data: Data) throws {
        let s = try JSONDecoder().decode(FileState.self, from: data)
        guard s.reads.count == 7 else { throw ArtworkStateError.layoutMismatch }
        // Free colour (step C4c): the file's locked layers made, so the layout takes them; a file
        // without slot state has its paint in the base inks' slots.
        if let file = s.slots {
            try slots.prepareLayers(locked: file.hasLocked, folded: file.hasFolded)
        } else {
            slots.opened()
        }
        openedWithSlots = s.slots != nil
        lockedLayers = LockedLayers(paint: slots.locked, absorbance: slots.folded)
        let current = readLabels
        if current[0] != s.reads[0] { water.swap() }
        if current[1] != s.reads[1] { damp.swap() }
        if current[2] != s.reads[2] { velocity.swap() }
        if current[3] != s.reads[3] { pigment.swap() }
        if current[4] != s.reads[4] { deposit.swap() }
        if current[5] != s.reads[5] { fixedPigment.swap() }
        if current[6] != s.reads[6] { pen.swap() }
        guard readLabels == s.reads else { throw ArtworkStateError.layoutMismatch }
    }

    func cpuState(fromFile data: Data, places: StatePlaces) throws -> Any {
        let s = try JSONDecoder().decode(FileState.self, from: data)
        return CPUState(time: s.time, stepCount: s.stepCount, paperVersion: s.paperVersion, water: water, damp: damp,
                        velocity: velocity, pigment: pigment, deposit: deposit, fixedPigment: fixedPigment, pen: pen,
                        tailBox: s.tailBox, touched: s.touched, hasPen: s.hasPen, hasResist: s.hasResist,
                        hasGraphite: s.hasGraphite, paperKey: paperKey, granulates: s.granulates, staining: s.staining,
                        slots: s.slots.map(slots.state(fromFile:)) ?? slots.state)
    }
}
