import Metal

/// The liquid: grids, kernels and the fixed-step solver.
final class FluidSimulation {
    /// Fixed simulation time step.
    static let timeStep: Double = 1.0 / 120.0
    /// Pressure is kept between steps, scaled by this, as a warm start for the solve (prototype PRESSURE_KEEP).
    static let pressureKeep: Float = 0.8
    /// Jacobi iterations of the reference solver (prototype PRESSURE_ITERATIONS), kept for tests.
    static let pressureIterations = 25
    /// Red-black sweeps before and after each coarse correction, and on the coarsest level.
    static let multigridSmoothing = 2
    static let multigridCoarseSweeps = 30   // must match MultigridCoarseSweeps in Fluid.metal
    /// The coarsest level must fit one threadgroup (MultigridCoarseCells in Fluid.metal).
    static let multigridCoarseLimit = 1024
    /// Damping of each Jacobi iteration. 0.8 smooths the checkerboard error that plain Jacobi leaves.
    static let jacobiWeight: Float = 0.8
    /// Threadgroup size for every kernel.
    static let threadgroupSize = MTLSize(width: 16, height: 16, depth: 1)

    /// A demo drop is the prototype's dropper held for this long.
    static let demoDropHold: Float = 0.5
    /// Splats reach this many radii (must match SplatReach in Fluid.metal).
    static let splatReach: Float = 3.5
    /// Velocity splats per frame slot; more than enough for the fastest strokes.
    static let maxVelocitySplatsPerSlot = 8192
    static let splatSlots = 3
    /// Ink spread: red-black Gauss-Seidel iterations at half the dye resolution (one red and one
    /// black pass each), with over-relaxation.
    static let spreadIterations = 4   // must match SpreadIterations in Fluid.metal
    /// Half-resolution tile of one spreadInk threadgroup (must match SpreadTile in Fluid.metal).
    static let spreadTile = 24
    /// Threads per spreadInk threadgroup (must match SpreadThreads in Fluid.metal).
    static let spreadThreads = 441
    static let spreadOverRelaxation: Float = 1.5
    /// Matches the half-resolution solve to the width growth of the full-resolution solve it
    /// replaced (10 Jacobi iterations, prototype SPREAD_ITERATIONS).
    static let spreadCalibration: Float = 0.81
    /// Drift speed scale, in reference-grid texels per second, per unit of the material's
    /// driftStrength. Chosen so that Water A (strength 0.6) drifts without ink at about the speed
    /// its old drift force reached once vorticity confinement had amplified it (about 80 canvas
    /// px/s), but now in smooth swirls.
    static let driftSpeedPerStrength: Float = 50

    /// How ink moves with the liquid.
    enum InkAdvection {
        /// MacCormack with min/max clamp: keeps thin threads sharp. The default.
        case macCormack
        /// Plain semi-Lagrangian: softer; kept for comparison in tests.
        case semiLagrangian
    }

    let device: any MTLDevice
    let canvas: GridSize
    private(set) var grids: FluidGrids
    var material: MaterialParams
    /// Behaviour of the four ink slots: weight and spread.
    private(set) var inkSlots: [InkSlot]
    var inkAdvection = InkAdvection.macCormack
    /// The length of one step (step 3.60): 1/120 s, or 1/60 s in the Efficient quality tier.
    var stepSeconds: Double = FluidSimulation.timeStep
    /// Simulation time in seconds, advanced by `stepSeconds` per step; drives the drift.
    private(set) var time: Double = 0
    /// Steps encoded since the start.
    private(set) var stepCount = 0
    /// Third ink field: MacCormack's forward result.
    private let inkScratch: any MTLTexture
    /// Each slot's ink before and after a step's advection and the scale it used (12 floats), one
    /// buffer for this step and one for the last, used in turn (see InkBalanceParams in Fluid.metal).
    private let inkBalance: [any MTLBuffer]
    /// Each threadgroup's ink before and after, and its largest density, in the final advection
    /// pass (3 float4 a group).
    private let inkBalancePartials: any MTLBuffer
    private let inkBalanceSlots: Int
    /// Whether advection holds each slot's total of ink (on in the engine; tests can switch it off).
    var inkBalanceEnabled = true
    /// Both balance buffers' values (each channel's totals and scale, step C5e tests): read once
    /// the GPU is done.
    var inkBalanceValues: [[Float]] {
        inkBalance.map { buffer in
            Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: Float.self),
                                      count: buffer.length / MemoryLayout<Float>.stride))
        }
    }
    /// Free colour in liquids (step C5b): which ink each slot holds, read back from each step's
    /// largest densities. A class: its `state` goes into the CPU state for undo and files (step D3).
    let colourSlots: LiquidSlotAllocator
    /// Where reduceInkBalance writes the largest densities when no reading is wanted.
    private let peakScratch: PeakScratch

    private let pipelines: Pipelines
    private let library: any MTLLibrary
    /// Carried colour (step D1): its scatter field, balance and pipelines, made at the first
    /// conversion. A class, so the state layout does not walk into it: slot-mode state is as before.
    private var carriedInk: CarriedInk?
    /// Carried oil's kernels (step C5d), made at oil's first conversion.
    private var carriedOil: CarriedOil?
    /// The scatter field and its balance while water or honey carries colour (step D3), else nil:
    /// stored here so undo and files take them (the layout walks this struct, not CarriedInk), and
    /// only then, so slot-mode state is laid out and hashed as before.
    private struct CarriedFields {
        var scatter: PingPongTexture
        let balance: [any MTLBuffer]
    }
    private var carriedFields: CarriedFields?
    /// The last file opened kept water or honey's colour state (step D3): its pick is in place.
    private(set) var openedWithColour = false

    /// Shows the scatter field to undo and files while the liquid carries colour (oil has none: its
    /// carried field is the ink field itself, already in the layout, step C5e).
    private func syncCarriedFields() {
        if colourSlots.carried, !colourSlots.oil, let carriedInk {
            carriedFields = CarriedFields(scatter: carriedInk.scatter, balance: carriedInk.balance)
        } else {
            carriedFields = nil
        }
    }

    /// Swaps the scatter field's sides, and the stored view of them.
    private func swapScatter(_ carried: CarriedInk) {
        carried.scatter.swap()
        if carriedFields != nil { carriedFields?.scatter = carried.scatter }
    }
    /// Oil on water (step 3.41): the smoothed oil fraction (r) and curvature (g) at sim resolution,
    /// for surface tension.
    /// Written every step from the ink before it is read, so it is never cleared.
    private let oilFraction: any MTLTexture
    /// Oil on water, on the dye grid, made the first time they are needed: the smoothed oil fraction
    /// (for normals) and the curvature with its weight.
    private var oilSmooth: (any MTLTexture)?
    private var oilCurvature: (any MTLTexture)?
    /// The sharpening's tiles (see oilSharpenTwice in Oil.metal): the scratch field, a flag per
    /// tile, the indirect dispatch's arguments and the list of tiles.
    private struct OilTiles {
        let scratch: any MTLTexture
        let flags: any MTLBuffer
        let arguments: any MTLBuffer
        let list: any MTLBuffer
        let count: SIMD2<UInt32>
    }
    private var oilTiles: OilTiles?
    /// 1 for each listed tile (step 3.61), for the pairs that read the scratch field back: written
    /// before it is read every step, so not state (and outside OilTiles, whose shape the state
    /// hash records).
    private var oilListed: (any MTLBuffer)?
    static let oilTile = 32

    private func dyeTexture(_ format: MTLPixelFormat, _ label: String) -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: grids.dyeSize.width, height: grids.dyeSize.height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        let texture = device.makeTexture(descriptor: descriptor)
        texture?.label = label
        return texture
    }

    private func encodeOilSmooth(into smooth: any MTLTexture, encoder: any MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(oilKernels.smooth)
        encoder.setTexture(grids.ink.read, index: 0)
        encoder.setTexture(smooth, index: 1)
        dispatch(encoder, size: grids.dyeSize)
    }
    /// Velocity splats for the frames in flight, one region per frame slot.
    private let splatBuffer: any MTLBuffer
    private var splatCursor = 0
    private var splatSlotStart = 0

    private struct Pipelines {
        let clear: any MTLComputePipelineState
        let splatVelocity: any MTLComputePipelineState
        let splatInk: any MTLComputePipelineState
        let splatRipple: any MTLComputePipelineState
        let copyVelocity: any MTLComputePipelineState
        let viscositySweep: any MTLComputePipelineState
        let viscosityTile: any MTLComputePipelineState
        let waveStep: any MTLComputePipelineState
        let curl: any MTLComputePipelineState
        let vorticity: any MTLComputePipelineState
        let divergence: any MTLComputePipelineState
        let jacobi: any MTLComputePipelineState
        let subtractGradient: any MTLComputePipelineState
        let advectVelocity: any MTLComputePipelineState
        let advectInk: any MTLComputePipelineState
        let correctInkMacCormack: any MTLComputePipelineState
        let reduceInkBalance: any MTLComputePipelineState
        let mergeInkSlots: any MTLComputePipelineState
        let mergeInkBalance: any MTLComputePipelineState
        let bodyForces: any MTLComputePipelineState
        let driftFlow: any MTLComputePipelineState
        let spreadInk: any MTLComputePipelineState
        let mgScale: any MTLComputePipelineState
        let mgSmooth: any MTLComputePipelineState
        let mgResidual: any MTLComputePipelineState
        let mgRestrict: any MTLComputePipelineState
        let mgProlong: any MTLComputePipelineState
        let mgCoarseSolve: any MTLComputePipelineState
        let splatVelocityDrag: any MTLComputePipelineState
        let oilSharpen: any MTLComputePipelineState
        let oilSmooth: any MTLComputePipelineState
        let oilSharpenTwice: any MTLComputePipelineState
        let oilTileFlags: any MTLComputePipelineState
        let oilTileReset: any MTLComputePipelineState
        let oilTileList: any MTLComputePipelineState
        let oilTileCommit: any MTLComputePipelineState
        let oilCurvature: any MTLComputePipelineState
        let oilCurvatureRound: any MTLComputePipelineState
        let oilFraction: any MTLComputePipelineState
        let oilSurfaceTension: any MTLComputePipelineState

        init(device: any MTLDevice, library: any MTLLibrary) throws {
            func make(_ name: String) throws -> any MTLComputePipelineState {
                // The ink kernels with carried colour's constant (step D1) take it as off.
                if CarriedInk.kernels.contains(name) || CarriedOil.kernels.contains(name) {
                    return try CarriedInk.pipeline(name, carried: false, device: device, library: library)
                }
                guard let function = library.makeFunction(name: name) else {
                    throw PendaEngineError.shaderFunctionMissing(name)
                }
                return try device.makeComputePipelineState(function: function)
            }
            clear = try make("clearField")
            splatVelocity = try make("splatVelocity")
            splatInk = try make("splatInk")
            splatRipple = try make("splatRipple")
            copyVelocity = try make("copyVelocity")
            viscositySweep = try make("viscositySweep")
            viscosityTile = try make("viscosityTile")
            waveStep = try make("waveStep")
            curl = try make("computeCurl")
            vorticity = try make("vorticity")
            divergence = try make("computeDivergence")
            jacobi = try make("jacobi")
            subtractGradient = try make("subtractGradient")
            advectVelocity = try make("advectVelocity")
            advectInk = try make("advectInk")
            correctInkMacCormack = try make("correctInkMacCormack")
            reduceInkBalance = try make("reduceInkBalance")
            mergeInkSlots = try make("mergeInkSlots")
            mergeInkBalance = try make("mergeInkBalance")
            bodyForces = try make("bodyForces")
            driftFlow = try make("driftFlow")
            spreadInk = try make("spreadInk")
            mgScale = try make("mgScale")
            mgSmooth = try make("mgSmooth")
            mgResidual = try make("mgResidual")
            mgRestrict = try make("mgRestrict")
            mgProlong = try make("mgProlong")
            mgCoarseSolve = try make("mgCoarseSolve")
            splatVelocityDrag = try make("splatVelocityDrag")
            oilSharpen = try make("oilSharpen")
            oilSmooth = try make("oilSmooth")
            oilSharpenTwice = try make("oilSharpenTwice")
            oilTileFlags = try make("oilTileFlags")
            oilTileReset = try make("oilTileReset")
            oilTileList = try make("oilTileList")
            oilTileCommit = try make("oilTileCommit")
            oilCurvature = try make("oilCurvature")
            oilCurvatureRound = try make("oilCurvatureRound")
            oilFraction = try make("oilFraction")
            oilSurfaceTension = try make("oilSurfaceTension")
        }
    }

    init(device: any MTLDevice, library: any MTLLibrary, canvas: GridSize, material: MaterialParams,
         inkSlots: [InkSlot] = InkSlot.defaultPalette, simShortSide: Int? = nil, dyeShortSide: Int? = nil) throws {
        ShaderTypes.validateLayouts()
        self.device = device
        self.canvas = canvas
        self.material = material
        self.inkSlots = inkSlots
        colourSlots = LiquidSlotAllocator(device: device, inks: inkSlots)
        guard let scratch = device.makeBuffer(length: MemoryLayout<SIMD4<Float>>.stride, options: .storageModePrivate) else {
            throw PendaEngineError.resourceAllocationFailed("ink peak")
        }
        scratch.label = "Ink Peak Scratch"
        peakScratch = PeakScratch(buffer: scratch)
        pipelines = try Pipelines(device: device, library: library)
        self.library = library
        grids = try FluidGrids(device: device, canvas: canvas, simShortSide: simShortSide, dyeShortSide: dyeShortSide)
        if let coarsest = grids.multigrid.last {
            precondition(coarsest.size.width * coarsest.size.height <= Self.multigridCoarseLimit,
                         "The coarsest multigrid level must fit one threadgroup")
        }
        let length = Self.maxVelocitySplatsPerSlot * Self.splatSlots * MemoryLayout<Splat>.stride
        guard let splatBuffer = device.makeBuffer(length: length, options: .storageModeShared) else {
            throw PendaEngineError.resourceAllocationFailed("splat buffer")
        }
        splatBuffer.label = "Splats"
        self.splatBuffer = splatBuffer

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: grids.ink.read.pixelFormat, width: grids.dyeSize.width, height: grids.dyeSize.height,
            mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let inkScratch = device.makeTexture(descriptor: descriptor) else {
            throw PendaEngineError.resourceAllocationFailed("ink scratch field")
        }
        inkScratch.label = "Ink Scratch"
        self.inkScratch = inkScratch
        inkBalance = try (0..<2).map { index in
            // Zeroed: the first step finds no totals and scales by 1.
            guard let buffer = device.makeBuffer(length: 12 * MemoryLayout<Float>.stride, options: .storageModeShared) else {
                throw PendaEngineError.resourceAllocationFailed("ink balance")
            }
            memset(buffer.contents(), 0, buffer.length)
            buffer.label = "Ink Balance \(index)"
            return buffer
        }
        let groups = (width: (grids.dyeSize.width + Self.threadgroupSize.width - 1) / Self.threadgroupSize.width,
                      height: (grids.dyeSize.height + Self.threadgroupSize.height - 1) / Self.threadgroupSize.height)
        inkBalanceSlots = groups.width * groups.height
        guard let partials = device.makeBuffer(length: inkBalanceSlots * 3 * MemoryLayout<SIMD4<Float>>.stride,
                                               options: .storageModePrivate) else {
            throw PendaEngineError.resourceAllocationFailed("ink balance partials")
        }
        partials.label = "Ink Balance Partials"
        inkBalancePartials = partials

        let oilDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Float, width: grids.simSize.width, height: grids.simSize.height, mipmapped: false)
        oilDescriptor.usage = [.shaderRead, .shaderWrite]
        oilDescriptor.storageMode = .private
        guard let oilFraction = device.makeTexture(descriptor: oilDescriptor) else {
            throw PendaEngineError.resourceAllocationFailed("oil fraction")
        }
        oilFraction.label = "Oil Fraction"
        self.oilFraction = oilFraction

        setInkSlots(inkSlots)
    }

    /// Changes the four slots' behaviour (weight and spread).
    func setInkSlots(_ slots: [InkSlot]) {
        precondition(slots.count == 4, "There are exactly four ink slots")
        colourSlots.setBaseInks(slots)
        inkSlots = colourSlots.slotInks
    }

    // MARK: - Free colour (step C5b)

    /// Picks the colour drops and strokes lay in a liquid (nil: none, the host's slot).
    func pickColour(_ colour: PaintColour?, resolveNow: Bool = true) {
        colourSlots.oil = material.oil != nil
        colourSlots.currentStep = stepCount
        colourSlots.pick(colour, resolveNow: resolveNow)
        inkSlots = colourSlots.slotInks
        syncCarriedFields()
    }

    /// The ink weight control (step D3): the slot's weight and the picked colour's, for ink laid
    /// from now on (see LiquidSlotAllocator.setWeight).
    func setInkWeight(_ weight: Float, slot: Int) {
        colourSlots.setWeight(weight, slot: slot)
        inkSlots = colourSlots.slotInks
    }

    // MARK: Step FX1: two hands at once

    /// Each frame before the sources' slots are found: the owners' carried inks are set again.
    func clearSourceSlots() {
        guard !colourSlots.ownerInks.isEmpty else { return }
        colourSlots.clearOwners()
        inkSlots = colourSlots.slotInks
    }

    /// The slot a stroke owner other than the active one lays `colour` in (owner `owner`, 0 or 1):
    /// the slot holding it, else a slot reserved for it, else in carried colour its own carried
    /// ink; nil: none (the fallback).
    func sourceSlot(for colour: PaintColour, owner: Int) -> Int? {
        colourSlots.oil = material.oil != nil
        colourSlots.currentStep = stepCount
        let slots = LiquidSlotAllocator.ownerSlots
        let slot = colourSlots.heldSlot(for: colour) ?? colourSlots.reserve(colour)
            ?? (owner < slots.count ? colourSlots.carry(colour, owner: slots[owner]) : nil)
        inkSlots = colourSlots.slotInks
        syncCarriedFields()
        return slot
    }

    /// Slots held for colours before any stroke lays them (the second hand appeared).
    func reserveColours(_ colours: [PaintColour]) {
        colourSlots.oil = material.oil != nil
        colourSlots.currentStep = stepCount
        for colour in colours { _ = colourSlots.reserve(colour) }
        inkSlots = colourSlots.slotInks
    }

    func releaseReservations() {
        colourSlots.releaseReservations()
        inkSlots = colourSlots.slotInks
    }

    /// A picked colour waiting for a slot gets one (at a stroke's start, or while idle after a
    /// pick); a merge it needs waits in `colourSlots.operations`.
    func resolveColour(atStrokeStart: Bool) {
        colourSlots.oil = material.oil != nil
        colourSlots.currentStep = stepCount
        colourSlots.resolve(atStrokeStart: atStrokeStart)
        inkSlots = colourSlots.slotInks
        syncCarriedFields()
    }

    /// The next resolve converts water or honey to carried colour (its "Carry Colour" undo step,
    /// step D3; oil's too, step C5e).
    func wouldConvert(atStrokeStart: Bool) -> Bool {
        colourSlots.oil = material.oil != nil
        return colourSlots.wouldConvert(atStrokeStart: atStrokeStart)
    }

    /// The name of the undo step a conversion to carried colour makes (step D3).
    static let carryStepName = "Carry Colour"

    /// The merges the last resolve made: each slot's ink added into the other's, every texel, and
    /// the ink balance's totals with it.
    func encodeColourOperations(into recorder: FrameRecorder) {
        if let inks = colourSlots.takeConversion() {
            let channels = colourSlots.takeConversionChannels()
            if material.oil != nil {
                encodeOilConversion(inks, into: recorder)
            } else {
                encodeConversion(inks, channels: channels, into: recorder)
            }
            syncCarriedFields()
        }
        // Step D2: the scatter field widens to four slots (its ink in slot 0, bit for bit), and its
        // slots merge as the ink slots do.
        if colourSlots.takeWiden(), let carried = makeCarriedInk(), !carried.isWide, let wide = try? carried.wide() {
            recorder.compute(.splats) { encoder in
                encoder.setComputePipelineState(carried.widen)
                encoder.setTexture(carried.scatter.read, index: 0)
                encoder.setTexture(wide.write, index: 1)
                dispatch(encoder, size: grids.dyeSize)
                carried.scatter = PingPongTexture(read: wide.write, write: wide.read)
                // The one-slot balance read every channel of the r16Float field (1 beyond x): only
                // slot 0's totals carry on.
                for index in 0..<2 {
                    for channel in 1..<4 {
                        var which = SIMD2<Int32>(Int32(channel), -1)
                        encoder.setComputePipelineState(pipelines.mergeInkBalance)
                        encoder.setBuffer(carried.balance[index], offset: 0, index: 0)
                        encoder.setBytes(&which, length: MemoryLayout<SIMD2<Int32>>.stride, index: 1)
                        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
                    }
                }
            }
            syncCarriedFields()
        }
        let scatterMerges = colourSlots.takeScatterOperations()
        if !scatterMerges.isEmpty, let carried = carriedInk, carried.isWide {
            recorder.compute(.splats) { encoder in
                for merge in scatterMerges {
                    var which = SIMD2<Int32>(Int32(merge.from), Int32(merge.into))
                    encoder.setComputePipelineState(pipelines.mergeInkSlots)
                    encoder.setTexture(carried.scatter.read, index: 0)
                    encoder.setTexture(carried.scatter.write, index: 1)
                    encoder.setBytes(&which, length: MemoryLayout<SIMD2<Int32>>.stride, index: 0)
                    dispatch(encoder, size: grids.dyeSize)
                    swapScatter(carried)
                    encoder.setComputePipelineState(pipelines.mergeInkBalance)
                    encoder.setBuffer(carried.balance[(stepCount + 1) % 2], offset: 0, index: 0)
                    encoder.setBytes(&which, length: MemoryLayout<SIMD2<Int32>>.stride, index: 1)
                    encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
                }
            }
        }
        let merges = colourSlots.takeOperations()
        guard !merges.isEmpty else { return }
        recorder.compute(.splats) { encoder in
            for merge in merges {
                var which = SIMD2<Int32>(Int32(merge.from), Int32(merge.into))
                encoder.setComputePipelineState(pipelines.mergeInkSlots)
                encoder.setTexture(grids.ink.read, index: 0)
                encoder.setTexture(grids.ink.write, index: 1)
                encoder.setBytes(&which, length: MemoryLayout<SIMD2<Int32>>.stride, index: 0)
                dispatch(encoder, size: grids.dyeSize)
                grids.ink.swap()
                // The balance the next step reads as the last one's.
                encoder.setComputePipelineState(pipelines.mergeInkBalance)
                encoder.setBuffer(inkBalance[(stepCount + 1) % 2], offset: 0, index: 0)
                encoder.setBytes(&which, length: MemoryLayout<SIMD2<Int32>>.stride, index: 1)
                encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            }
        }
    }

    /// The presenter's general slots when a free colour needs them, else nil (the palette path).
    /// Carried colour: slot 1's scatter is the scatter field's ink.
    var liquidPresentSlots: LiquidSlots? {
        if carriedActive {
            var slots = LiquidSlots()
            if let ink = colourSlots.scatterInk { slots.scatter.0 = InkPresenter.scatter(ink) }
            if colourSlots.scatterSlots != nil {
                // Step D2: each scatter slot its own colour and strength (none for a slot without ink).
                let inks = colourSlots.scatterChannelInks
                let scatter = (0..<4).map { inks[$0].map(InkPresenter.scatter) ?? .zero }
                slots.scatter = (scatter[0], scatter[1], scatter[2], scatter[3])
            }
            return slots
        }
        return colourSlots.needsGeneral ? InkPresenter.liquidSlots(inkSlots) : nil
    }

    /// The ink field carries colour (step D1): converted, and in a liquid seen from the side (oil on
    /// water keeps its own ink; a material change clears the field on the next frame).
    var carriedActive: Bool { colourSlots.fieldCarried && material.oil == nil && !material.isTopViewLiquid }

    /// Oil on water's field carries colour (step C5d, docs/16 section 4 option C): rgb = Σ K φ (the
    /// oils' absorbance times their amount), a = φ.
    var oilCarriedActive: Bool { colourSlots.fieldCarried && material.oil != nil && carriedOil != nil }

    /// The oil kernels for the field as it is: slots, or carried colour (step C5d).
    private var oilKernels: CarriedOil.Kernels {
        oilCarriedActive ? (OilLook.ol1 ? carriedOil!.lensKernels : carriedOil!.kernels)
            : CarriedOil.Kernels(smooth: pipelines.oilSmooth, sharpen: pipelines.oilSharpen, sharpenTwice: pipelines.oilSharpenTwice,
                                 tileFlags: pipelines.oilTileFlags, fraction: pipelines.oilFraction)
    }

    /// The scatter field while the ink field carries colour (step D1), else nil.
    var carriedScatterField: (any MTLTexture)? {
        carriedActive ? carriedInk?.scatter.read : nil
    }

    // MARK: - Carried colour (step D1, docs/16 section 6)

    /// The carried field's one (K, w) per slot index, for splats: the absorbing inks' absorption
    /// and weight; a scattering ink adds to the scatter field instead.
    private func carriedVector(_ ink: InkSlot) -> SIMD4<Float> {
        guard !LiquidSlotAllocator.scatters(ink) else { return .zero }
        let k = InkPresenter.absorption(ink)
        return SIMD4(k.x, k.y, k.z, ink.weight)
    }

    private func makeCarriedInk() -> CarriedInk? {
        if let carriedInk { return carriedInk }
        do {
            carriedInk = try CarriedInk(device: device, library: library, dyeSize: grids.dyeSize)
        } catch {
            EngineLog.logger.error("Carried colour could not be made: \(error.localizedDescription, privacy: .public)")
        }
        return carriedInk
    }

    /// One pass over the dye grid: each texel's slot densities become (ΣKa, Σwa), the scattering
    /// slots' density moves into the scatter field bit for bit, and the balance follows.
    /// Step D2: with `channels` (two or more light colours in the slots), each into its own slot of
    /// the four-slot scatter field.
    private func encodeConversion(_ inks: [InkSlot], channels: [SIMD4<Float>]?, into recorder: FrameRecorder) {
        guard let carried = makeCarriedInk() else { return }
        if let channels {
            guard let wide = try? carried.wide() else { return }
            carried.scatter = wide
            var conversion = CarriedConversion()
            let absorptions = inks.map { LiquidSlotAllocator.scatters($0) ? SIMD4<Float>.zero : InkPresenter.absorption($0) }
            conversion.absorption = (absorptions[0], absorptions[1], absorptions[2], absorptions[3])
            conversion.weights = SIMD4(inks.map { LiquidSlotAllocator.scatters($0) ? 0 : $0.weight })
            conversion.scatters = SIMD4(inks.map { LiquidSlotAllocator.scatters($0) ? 1 : 0 })
            conversion.channels = (channels[0], channels[1], channels[2], channels[3])
            var masks = channels
            recorder.compute(.splats) { encoder in
                encoder.setComputePipelineState(carried.convert)
                encoder.setTexture(grids.ink.read, index: 0)
                encoder.setTexture(grids.ink.write, index: 1)
                encoder.setTexture(carried.scatter.write, index: 2)
                encoder.setBytes(&conversion, length: MemoryLayout<CarriedConversion>.stride, index: 0)
                dispatch(encoder, size: grids.dyeSize)
                grids.ink.swap()
                swapScatter(carried)
                for index in 0..<2 {
                    encoder.setComputePipelineState(carried.convertBalanceWide)
                    encoder.setBuffer(inkBalance[index], offset: 0, index: 0)
                    encoder.setBuffer(carried.balance[index], offset: 0, index: 1)
                    encoder.setBytes(&masks, length: MemoryLayout<SIMD4<Float>>.stride * 4, index: 2)
                    encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
                }
            }
            return
        }
        // One scatter slot: the one-slot field, exactly as in step D1.
        if carried.isWide { carried.scatter = carried.narrow }
        var conversion = CarriedConversion()
        let absorptions = inks.map { LiquidSlotAllocator.scatters($0) ? SIMD4<Float>.zero : InkPresenter.absorption($0) }
        conversion.absorption = (absorptions[0], absorptions[1], absorptions[2], absorptions[3])
        conversion.weights = SIMD4(inks.map { LiquidSlotAllocator.scatters($0) ? 0 : $0.weight })
        conversion.scatters = SIMD4(inks.map { LiquidSlotAllocator.scatters($0) ? 1 : 0 })
        // The scattering slots' totals go on as the scatter field's.
        var source = conversion.scatters
        recorder.compute(.splats) { encoder in
            encoder.setComputePipelineState(carried.convert)
            encoder.setTexture(grids.ink.read, index: 0)
            encoder.setTexture(grids.ink.write, index: 1)
            encoder.setTexture(carried.scatter.write, index: 2)
            encoder.setBytes(&conversion, length: MemoryLayout<CarriedConversion>.stride, index: 0)
            dispatch(encoder, size: grids.dyeSize)
            grids.ink.swap()
            swapScatter(carried)
            // Both buffers: the next step reads one as the last step's, the other gets its totals.
            for index in 0..<2 {
                encoder.setComputePipelineState(carried.convertBalance)
                encoder.setBuffer(inkBalance[index], offset: 0, index: 0)
                encoder.setBuffer(carried.balance[index], offset: 0, index: 1)
                encoder.setBytes(&source, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
                encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            }
        }
    }

    /// Oil's carried vector for an ink (step C5d): its absorbance and 1 (a counts the oil).
    private func oilVector(_ ink: InkSlot) -> SIMD4<Float> {
        let k = InkPresenter.oilAbsorbance(ink)
        return SIMD4(k.x, k.y, k.z, 1)
    }

    private func makeCarriedOil() -> CarriedOil? {
        if let carriedOil { return carriedOil }
        do {
            carriedOil = try CarriedOil(device: device, library: library)
        } catch {
            EngineLog.logger.error("Carried oil could not be made: \(error.localizedDescription, privacy: .public)")
        }
        return carriedOil
    }

    /// Oil on water to carried colour (step C5d), one pass over the dye grid: each texel's slot
    /// amounts become (Σ Kᵢ φᵢ, Σ φᵢ). The balance starts over (its totals were the slots').
    private func encodeOilConversion(_ inks: [InkSlot], into recorder: FrameRecorder) {
        guard makeCarriedOil() != nil, let carried = makeCarriedInk() else { return }
        var conversion = CarriedConversion()
        let absorptions = inks.map(oilVector)
        conversion.absorption = (absorptions[0], absorptions[1], absorptions[2], absorptions[3])
        conversion.weights = SIMD4(repeating: 1)
        var none = SIMD4<Float>.zero
        recorder.compute(.splats) { encoder in
            encoder.setComputePipelineState(carried.convert)
            encoder.setTexture(grids.ink.read, index: 0)
            encoder.setTexture(grids.ink.write, index: 1)
            encoder.setTexture(carried.scatter.write, index: 2)
            encoder.setBytes(&conversion, length: MemoryLayout<CarriedConversion>.stride, index: 0)
            dispatch(encoder, size: grids.dyeSize)
            grids.ink.swap()
            for index in 0..<2 {
                encoder.setComputePipelineState(carried.convertBalance)
                encoder.setBuffer(inkBalance[index], offset: 0, index: 0)
                encoder.setBuffer(carried.balance[index], offset: 0, index: 1)
                encoder.setBytes(&none, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
                encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            }
        }
    }

    /// Starts a frame that uses `slot`; its splat region is free once that slot's previous frame completed.
    func beginFrame(slot: Int) {
        splatSlotStart = (slot % Self.splatSlots) * Self.maxVelocitySplatsPerSlot
        splatCursor = splatSlotStart
    }

    /// Velocity-like material values are in prototype grid texels; this scales them to the sim grid.
    private var gridScale: Float {
        Float(grids.simSize.shortSide) / MaterialParams.referenceGridShortSide
    }

    // MARK: - Splats

    /// The splats for a demo drop: the prototype's dropper held for `demoDropHold` seconds, then released.
    func dropSplats(_ drop: InkDrop) -> [Splat] {
        let held = Self.demoDropHold
        var density = SIMD4<Float>(repeating: 0)
        density[drop.slot] = DropShape.rate * held * DropShape.discDensityScale
        let ink = Splat(kind: .inkDisc, position: drop.position,
                        radius: DropShape.radius(material: material, heldTime: held), value: density)
        return [ink] + DropShape.ring(at: drop.position, material: material, canvas: canvas,
                                      swirl: material.dropSwirl * gridScale)
    }

    // MARK: - Step

    func stepParams(splatCount: Int = 0) -> SimParams {
        SimParams(
            dt: Float(stepSeconds),
            vorticity: material.vorticity * gridScale,
            // Top view (step 3.41): the surface's light drag joins the liquid's own fade.
            velocityFade: material.velocityFade + (material.topView?.surfaceDrag ?? 0),
            inkFade: material.inkFade,
            jacobiWeight: Self.jacobiWeight,
            pressureScale: 1,
            splatCount: UInt32(splatCount),
            step: UInt32(truncatingIfNeeded: stepCount)
        )
    }

    /// Encodes one fixed time step.
    func encodeStep(into recorder: FrameRecorder, splats: [Splat]) {
        let params = stepParams(splatCount: splats.count)
        if !splats.isEmpty {
            recorder.compute(.splats) { encoder in
                encodeSplats(splats, params: params, encoder: encoder)
            }
        }
        let forces = forceParams()
        if forces.flags & 2 != 0 {
            recorder.compute(.driftBuoyancy) { encoder in
                encodeBodyForces(forces, encoder: encoder)
            }
        }
        if let oil = material.oil, oil.surfaceTension > 0 {
            recorder.compute(.driftBuoyancy) { encoder in
                encodeOilSurfaceTension(oil, encoder: encoder)
            }
        }
        recorder.compute(.curlVorticity) { encoder in
            encodeCurlAndVorticity(params: params, encoder: encoder)
        }
        // Viscosity after confinement and before the pressure solve, as in the frame order.
        if viscosityEnabled, material.viscosity > 0, material.viscosityIterations > 0 {
            recorder.compute(.viscosity) { encoder in
                encodeViscosity(encoder: encoder)
            }
        }
        recorder.compute(.divergence) { encoder in
            encodeDivergence(encoder: encoder)
        }
        recorder.compute(.pressure) { encoder in
            switch pressureSolver {
            case .multigrid:
                encodeMultigrid(cycles: material.pressureCycles, keep: Self.pressureKeep, encoder: encoder)
            case let .jacobi(iterations):
                encodePressure(params: params, iterations: iterations, keep: Self.pressureKeep, encoder: encoder)
            }
        }
        recorder.compute(.gradient) { encoder in
            encodeSubtractGradient(encoder: encoder)
        }
        // After confinement and projection: the drift joins the velocity only to move things.
        recorder.compute(.driftBuoyancy) { encoder in
            encodeDriftFlow(forces, encoder: encoder)
        }
        recorder.compute(.advectVelocity) { encoder in
            encodeAdvectVelocity(params: params, encoder: encoder)
        }
        recorder.compute(.advectInk) { encoder in
            encodeAdvectInk(params: params, encoder: encoder, commandBuffer: recorder.commandBuffer)
        }
        if carriedActive, let carried = carriedInk {
            // One rate for the carried field (every library absorbing ink: 0, no pass); the
            // scatter field's ink spreads at its own.
            let rate = colourSlots.carriedSpread
            if rate > 0 {
                recorder.compute(.inkSpread) { encoder in
                    encodeSpread(SIMD4(repeating: rate), encoder: encoder)
                }
            }
            // Step D2: each scatter slot at its own rate (one slot: as before).
            let scatterRates = colourSlots.scatterSlots != nil && carried.isWide ? colourSlots.scatterSpreads
                : SIMD4(max(colourSlots.scatterInk?.spread ?? 0, 0), 0, 0, 0)
            if scatterRates != .zero, colourSlots.scatterHoldsInk {
                recorder.compute(.inkSpread) { encoder in
                    encodeSpread(scatterRates, field: carried.scatter.read, into: carried.scatter.write,
                                 encoder: encoder)
                    swapScatter(carried)
                }
            }
        } else if oilCarriedActive {
            // Carried oil (step C5d): one rate, the largest of its oils'.
            let rate = colourSlots.carriedSpread
            if rate > 0 {
                recorder.compute(.inkSpread) { encoder in
                    encodeSpread(SIMD4(repeating: rate), encoder: encoder)
                }
            }
        } else {
            let spread = SIMD4(inkSlots.map { max($0.spread, 0) })
            if spread != .zero {
                recorder.compute(.inkSpread) { encoder in
                    encodeSpread(spread, encoder: encoder)
                }
            }
        }
        if let oil = material.oil, oil.sharpeningPasses > 0, oil.sharpening > 0 {
            recorder.compute(.inkSpread) { encoder in
                encodeOilSharpen(oil, encoder: encoder)
                if oilCarriedActive, inkBalanceEnabled, let carried = carriedOil {
                    encodeBalanceAfterSharpening(carried, encoder: encoder)
                }
            }
        }
        // Last, as in the frame order: the surface ripples.
        recorder.compute(.ripples) { encoder in
            encodeWaveStep(encoder: encoder)
        }
        time += stepSeconds
        stepCount += 1
    }

    // MARK: - Viscosity

    /// Tests turn the viscosity pass off to compare against a run without it.
    var viscosityEnabled = true

    /// How the viscosity solve runs: fused tiles (the default) or one dispatch per half sweep over
    /// the whole grid (the reference, for tests).
    enum ViscositySolver {
        case tiled
        case global
    }
    var viscositySolver = ViscositySolver.tiled

    /// Side of a viscosity tile, full sweeps per tiled dispatch, threads per threadgroup.
    static let viscosityTile = 24
    static let viscosityTileIterations = 4
    static let viscosityThreads = 441

    /// Implicit diffusion of the velocity: viscosityIterations red-black Gauss-Seidel sweeps of
    /// (1 - ν dt ∇²) v = v_before, ν in sim texels squared per second (the material's value is on
    /// the reference grid, so it scales with gridScale²).
    func encodeViscosity(encoder: any MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(pipelines.copyVelocity)
        encoder.setTexture(grids.velocity.read, index: 0)
        encoder.setTexture(grids.viscositySource, index: 1)
        dispatch(encoder, size: grids.simSize)

        let alpha = material.viscosity * gridScale * gridScale * Float(stepSeconds)
        let iterations = material.viscosityIterations
        encoder.setTexture(grids.viscositySource, index: 1)
        switch viscositySolver {
        case .tiled:
            encoder.setComputePipelineState(pipelines.viscosityTile)
            let size = grids.simSize
            let tile = Self.viscosityTile
            var done = 0
            while done < iterations {
                let sweeps = min(Self.viscosityTileIterations, iterations - done)
                var params = ViscosityParams(alpha: alpha, parity: UInt32(sweeps))
                encoder.setTexture(grids.velocity.read, index: 0)
                encoder.setTexture(grids.velocity.write, index: 2)
                encoder.setBytes(&params, length: MemoryLayout<ViscosityParams>.stride, index: 0)
                encoder.dispatchThreadgroups(
                    MTLSize(width: (size.width + tile - 1) / tile, height: (size.height + tile - 1) / tile, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: Self.viscosityThreads, height: 1, depth: 1))
                grids.velocity.swap()
                done += sweeps
            }
        case .global:
            var params = ViscosityParams(alpha: alpha, parity: 0)
            encoder.setComputePipelineState(pipelines.viscositySweep)
            for _ in 0..<iterations {
                for parity: UInt32 in [0, 1] {
                    params.parity = parity
                    encoder.setTexture(grids.velocity.read, index: 0)
                    encoder.setTexture(grids.velocity.write, index: 2)
                    encoder.setBytes(&params, length: MemoryLayout<ViscosityParams>.stride, index: 0)
                    dispatch(encoder, size: grids.simSize)
                    grids.velocity.swap()
                }
            }
        }
    }

    // MARK: - Ripples

    /// Squared wave speed in surface cells per step: half a cell per step, well inside the limit of 0.5.
    static let waveSpeedSquared: Float = 0.25
    /// Width of the absorbing border, in surface cells.
    static let spongeCells: Float = 6
    /// Extra damping per step at the very edge, ramping in quadratically over the border.
    static let spongeStrength: Float = 0.14

    func encodeWaveStep(encoder: any MTLComputeCommandEncoder) {
        var params = SIMD4<Float>(Self.waveSpeedSquared, material.rippleDamping, Self.spongeStrength, Self.spongeCells)
        encoder.setComputePipelineState(pipelines.waveStep)
        encoder.setTexture(grids.surface.read, index: 0)
        encoder.setTexture(grids.surface.write, index: 1)
        encoder.setBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        dispatch(encoder, size: grids.surfaceSize)
        grids.surface.swap()
    }

    /// Drift and buoyancy for the step that starts at `time`.
    ///
    /// The drift is a velocity, not a force: its speed scale is driftStrength × driftSpeedPerStrength
    /// reference-grid texels per second, converted to the sim grid.
    func forceParams() -> ForceParams {
        let dt = Float(stepSeconds)
        // Seen from above (step 3.41) nothing sinks and nothing drifts.
        let topView = material.isTopViewLiquid
        let scale = material.gravityScale * dt * gridScale
        var weights = topView ? .zero : SIMD4(inkSlots.map(\.weight)) * scale
        if carriedActive {
            // Carried (step D1): the field's a is Σwa; the scatter field's ink adds its own weight.
            let scatterWeight = colourSlots.scatterHoldsInk ? (colourSlots.scatterInk?.weight ?? 0) : 0
            weights = topView ? .zero : SIMD4(0, 0, scatterWeight * scale, scale)
        }
        let driftOn = !topView && material.driftStrength != 0
        let buoyancyOn = weights != .zero
        return ForceParams(
            weights: weights,
            driftTime: Float(time * Double(material.driftSpeed)),
            driftStrength: material.driftStrength * Self.driftSpeedPerStrength * gridScale,
            driftFrequency: material.driftScale,
            flags: (driftOn ? 1 : 0) | (buoyancyOn ? 2 : 0)
        )
    }

    /// Writes the flow: velocity plus drift.
    func encodeDriftFlow(_ forces: ForceParams, encoder: any MTLComputeCommandEncoder) {
        var forces = forces
        encoder.setComputePipelineState(pipelines.driftFlow)
        encoder.setTexture(grids.velocity.read, index: 0)
        encoder.setTexture(grids.flow, index: 1)
        encoder.setBytes(&forces, length: MemoryLayout<ForceParams>.stride, index: 0)
        dispatch(encoder, size: grids.simSize)
    }

    func encodeBodyForces(_ forces: ForceParams, encoder: any MTLComputeCommandEncoder) {
        var forces = forces
        // Carried (step D1): weights is (0, 0, scatter, 1) × scale; the kernel reads z as the
        // scatter field's weight and the rest as before.
        var scatterWeights = SIMD4<Float>.zero
        let carried = carriedActive ? carriedInk : nil
        if let carried {
            // Step D2: each of four scatter slots its own weight, at the same scale.
            scatterWeights = colourSlots.scatterSlots != nil && carried.isWide
                ? colourSlots.scatterWeights * forces.weights.w : SIMD4(forces.weights.z, 0, 0, 0)
            forces.weights.z = 0
        }
        encoder.setComputePipelineState(carried?.bodyForces ?? pipelines.bodyForces)
        encoder.setTexture(grids.velocity.read, index: 0)
        encoder.setTexture(grids.ink.read, index: 1)
        encoder.setTexture(grids.velocity.write, index: 2)
        encoder.setTexture(carried?.scatter.read ?? grids.ink.read, index: 3)
        encoder.setBytes(&scatterWeights, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        encoder.setBytes(&forces, length: MemoryLayout<ForceParams>.stride, index: 0)
        dispatch(encoder, size: grids.simSize)
        grids.velocity.swap()
    }

    // MARK: - Oil (step 3.41, see Oil.metal)

    /// Canvas pixels per sim texel.
    private var canvasPixelsPerSimTexel: Float {
        Float(canvas.shortSide) / Float(grids.simSize.shortSide)
    }

    /// Surface tension: the smoothed oil fraction at sim resolution, then σ κ ∇φ on the velocity.
    /// σ is in canvas px³/s²; on the sim grid it is σ / h³ (h canvas px per sim texel).
    func encodeOilSurfaceTension(_ oil: OilParams, encoder: any MTLComputeCommandEncoder) {
        if oilSmooth == nil { oilSmooth = dyeTexture(.r16Float, "Oil Smooth") }
        if oilCurvature == nil { oilCurvature = dyeTexture(.rg16Float, "Oil Curvature") }
        guard let smooth = oilSmooth, let curvature = oilCurvature else { return }
        encodeOilSmooth(into: smooth, encoder: encoder)
        // Step OL1: the rounder normals.
        encoder.setComputePipelineState(OilLook.ol1 ? pipelines.oilCurvatureRound : pipelines.oilCurvature)
        encoder.setTexture(smooth, index: 0)
        encoder.setTexture(curvature, index: 1)
        dispatch(encoder, size: grids.dyeSize)

        encoder.setComputePipelineState(oilKernels.fraction)
        encoder.setTexture(grids.ink.read, index: 0)
        encoder.setTexture(curvature, index: 1)
        encoder.setTexture(oilFraction, index: 2)
        dispatch(encoder, size: grids.simSize)

        let h = canvasPixelsPerSimTexel
        var params = OilForceParams(strength: oil.surfaceTension / (h * h * h) * Float(stepSeconds))
        encoder.setComputePipelineState(pipelines.oilSurfaceTension)
        encoder.setTexture(grids.velocity.read, index: 0)
        encoder.setTexture(oilFraction, index: 1)
        encoder.setTexture(grids.velocity.write, index: 2)
        encoder.setBytes(&params, length: MemoryLayout<OilForceParams>.stride, index: 0)
        dispatch(encoder, size: grids.simSize)
        grids.velocity.swap()
    }

    /// Oil's sharpening tiles, made on first use.
    private func makeOilTiles() {
        guard oilTiles == nil else { return }
        let tile = Self.oilTile
        let count = SIMD2(UInt32((grids.dyeSize.width + tile - 1) / tile), UInt32((grids.dyeSize.height + tile - 1) / tile))
        let tiles = Int(count.x * count.y)
        if let scratch = dyeTexture(.rgba16Float, "Oil Scratch"),
           let flags = device.makeBuffer(length: tiles, options: .storageModePrivate),
           let arguments = device.makeBuffer(length: 3 * MemoryLayout<UInt32>.stride, options: .storageModePrivate),
           let list = device.makeBuffer(length: tiles * MemoryLayout<SIMD2<UInt32>>.stride, options: .storageModePrivate) {
            oilTiles = OilTiles(scratch: scratch, flags: flags, arguments: arguments, list: list, count: count)
        }
    }

    /// Keeps the oil's interface sharp: `sharpeningPasses` passes of the conservative phase field.
    func encodeOilSharpen(_ oil: OilParams, encoder: any MTLComputeCommandEncoder) {
        if oilSmooth == nil { oilSmooth = dyeTexture(.r16Float, "Oil Smooth") }
        guard let smooth = oilSmooth else { return }
        var params = OilSharpenParams(epsilon: oil.interfaceWidth, dtau: oil.sharpening)
        if oil.sharpeningPasses >= 2 { makeOilTiles() }
        if oil.sharpeningPasses >= 2, let tiles = oilTiles, oilListed == nil {
            oilListed = device.makeBuffer(length: Int(tiles.count.x * tiles.count.y), options: .storageModePrivate)
        }
        // Two passes at a time, on the tiles with oil (oilSharpenTwice); an odd last pass on its own.
        if oil.sharpeningPasses >= 2, let tiles = oilTiles, let listed = oilListed {
            encoder.setComputePipelineState(oilKernels.tileFlags)
            encoder.setTexture(grids.ink.read, index: 0)
            encoder.setBuffer(tiles.flags, offset: 0, index: 0)
            encoder.dispatchThreadgroups(MTLSize(width: Int(tiles.count.x), height: Int(tiles.count.y), depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            encoder.setComputePipelineState(pipelines.oilTileReset)
            encoder.setBuffer(tiles.arguments, offset: 0, index: 0)
            encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            var count = tiles.count
            encoder.setComputePipelineState(pipelines.oilTileList)
            encoder.setBuffer(tiles.flags, offset: 0, index: 0)
            encoder.setBuffer(tiles.arguments, offset: 0, index: 1)
            encoder.setBuffer(tiles.list, offset: 0, index: 2)
            encoder.setBytes(&count, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 3)
            encoder.setBuffer(listed, offset: 0, index: 4)
            encoder.dispatchThreads(MTLSize(width: Int(count.x), height: Int(count.y), depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            // The pairs alternate between the ink and the scratch field (step 3.61; see
            // oilSharpenTwice): only an odd number of pairs copies the last one's tiles back.
            let pairs = oil.sharpeningPasses / 2
            for pair in 0..<pairs {
                let back = pair % 2 == 1
                params.seed = UInt32(truncatingIfNeeded: stepCount &* 8 &+ 2 * pair)
                var source = SIMD2<UInt32>(back ? 1 : 0, count.x)
                encoder.setComputePipelineState(oilKernels.sharpenTwice)
                encoder.setBytes(&params, length: MemoryLayout<OilSharpenParams>.stride, index: 0)
                encoder.setBuffer(tiles.list, offset: 0, index: 1)
                encoder.setBuffer(listed, offset: 0, index: 2)
                encoder.setBytes(&source, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 3)
                encoder.setTexture(back ? tiles.scratch : grids.ink.read, index: 0)
                encoder.setTexture(back ? grids.ink.read : tiles.scratch, index: 1)
                encoder.dispatchThreadgroups(indirectBuffer: tiles.arguments, indirectBufferOffset: 0,
                                             threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            }
            if pairs % 2 == 1 {
                encoder.setComputePipelineState(pipelines.oilTileCommit)
                encoder.setTexture(tiles.scratch, index: 0)
                encoder.setTexture(grids.ink.read, index: 1)
                encoder.setBuffer(tiles.list, offset: 0, index: 0)
                encoder.dispatchThreadgroups(indirectBuffer: tiles.arguments, indirectBufferOffset: 0,
                                             threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            }
        }
        let paired = oilTiles == nil || oilListed == nil ? 0 : oil.sharpeningPasses / 2 * 2
        for pass in paired..<oil.sharpeningPasses {
            encodeOilSmooth(into: smooth, encoder: encoder)

            params.seed = UInt32(truncatingIfNeeded: stepCount &* 8 &+ pass)
            encoder.setComputePipelineState(oilKernels.sharpen)
            encoder.setBytes(&params, length: MemoryLayout<OilSharpenParams>.stride, index: 0)
            encoder.setTexture(grids.ink.read, index: 0)
            encoder.setTexture(grids.ink.write, index: 1)
            encoder.setTexture(smooth, index: 2)
            dispatch(encoder, size: grids.dyeSize)
            grids.ink.swap()
        }
    }

    /// Carried oil (step C5d): the field's totals after the sharpening become this step's "after"
    /// totals, so the next step's scale holds each channel across the sharpening's rounding too.
    private func encodeBalanceAfterSharpening(_ carried: CarriedOil, encoder: any MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(carried.fieldPartials)
        encoder.setTexture(grids.ink.read, index: 0)
        encoder.setBuffer(inkBalancePartials, offset: 0, index: 0)
        dispatch(encoder, size: grids.dyeSize)
        var slots = UInt32(inkBalanceSlots)
        encoder.setComputePipelineState(carried.fieldAfter)
        encoder.setBuffer(inkBalancePartials, offset: 0, index: 0)
        encoder.setBuffer(inkBalance[stepCount % 2], offset: 0, index: 1)
        encoder.setBytes(&slots, length: MemoryLayout<UInt32>.stride, index: 2)
        encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1024, height: 1, depth: 1))
    }

    /// The half-resolution grid of the spread solve.
    static func spreadGridSize(dye: GridSize) -> GridSize {
        GridSize(width: (dye.width + 1) / 2, height: (dye.height + 1) / 2)
    }

    /// One step of ink spread for slots spreading at `spread` (dye texels squared per second each):
    /// in one dispatch, each threadgroup downsamples its tile of the ink, runs `spreadIterations`
    /// red-black Gauss-Seidel iterations in threadgroup memory and adds the upsampled change, writing
    /// the other ink texture (see spreadInk in Fluid.metal).
    func encodeSpread(_ spread: SIMD4<Float>, encoder: any MTLComputeCommandEncoder) {
        encodeSpread(spread, field: grids.ink.read, into: grids.ink.write, encoder: encoder)
        grids.ink.swap()
    }

    /// `field` spread into `result` (the caller swaps its pair).
    private func encodeSpread(_ spread: SIMD4<Float>, field: any MTLTexture, into result: any MTLTexture,
                              encoder: any MTLComputeCommandEncoder) {
        // Half-resolution texels are twice as wide, so alpha in their units is a quarter.
        let alpha = spread * Float(stepSeconds) / 4 * Self.spreadCalibration
        var params = SpreadParams(alpha: alpha, omega: Self.spreadOverRelaxation)
        encoder.setBytes(&params, length: MemoryLayout<SpreadParams>.stride, index: 0)
        let half = Self.spreadGridSize(dye: grids.dyeSize)

        // One dispatch: one half-resolution tile per threadgroup, solved in threadgroup memory.
        encoder.setComputePipelineState(pipelines.spreadInk)
        encoder.setTexture(field, index: 0)
        encoder.setTexture(result, index: 1)
        let tile = Self.spreadTile
        encoder.dispatchThreadgroups(
            MTLSize(width: (half.width + tile - 1) / tile, height: (half.height + tile - 1) / tile, depth: 1),
            threadsPerThreadgroup: MTLSize(width: Self.spreadThreads, height: 1, depth: 1))
    }

    /// Applies splats without advancing time, for setting up a scene before the first step.
    func encodeSplatsOnly(into recorder: FrameRecorder, splats: [Splat]) {
        guard !splats.isEmpty else { return }
        let params = stepParams(splatCount: splats.count)
        recorder.compute(.splats) { encoder in
            encodeSplats(splats, params: params, encoder: encoder)
        }
    }

    /// Zeroes every field.
    func encodeClear(into recorder: FrameRecorder) {
        colourSlots.cleared()
        // The field is in slots again: a conversion starts from the one-slot scatter field.
        if let carriedInk, carriedInk.isWide { carriedInk.scatter = carriedInk.narrow }
        inkSlots = colourSlots.slotInks
        syncCarriedFields()
        recorder.compute(.splats) { encoder in
            encoder.setComputePipelineState(pipelines.clear)
            for texture in grids.allTextures + (carriedInk?.allScatterTextures ?? []) {
                encoder.setTexture(texture, index: 0)
                dispatch(encoder, size: GridSize(width: texture.width, height: texture.height))
            }
            if let carried = carriedInk {
                var none = SIMD4<Float>.zero
                encoder.setComputePipelineState(carried.convertBalance)
                for buffer in carried.balance {
                    encoder.setBuffer(buffer, offset: 0, index: 0)
                    encoder.setBuffer(buffer, offset: 0, index: 1)
                    encoder.setBytes(&none, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
                    encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
                }
            }
        }
    }

    // MARK: - Passes

    func encodeSplats(_ splats: [Splat], params: SimParams, encoder: any MTLComputeCommandEncoder) {
        let velocitySplats = splats.filter(\.isVelocity)
        var inkSplats = splats.filter(\.isInk)
        if OilLook.ol1 {
            // Step OL1: oil drops replace the colour under them (drops inside drops).
            inkSplats = inkSplats.map { splat in
                var splat = splat
                if splat.kind == Splat.Kind.oilDisc.rawValue { splat.kind = Splat.Kind.oilLens.rawValue }
                return splat
            }
        }
        for splat in inkSplats { colourSlots.inked(splat.value, step: stepCount) }
        // Carried (step D1): each splat adds (K × a, w × a) of its slot's ink, and a scattering
        // ink's density to the scatter field.
        var scatterSplats: [Splat] = []
        if carriedActive, carriedInk != nil {
            let vectors = inkSlots.map(carriedVector)
            let scatters = SIMD4<Float>(inkSlots.map { LiquidSlotAllocator.scatters($0) ? 1 : 0 })
            // The picked light colour's scatter slot (step D2; one slot: 0).
            let wide = carriedInk?.isWide == true
            let channel = wide ? colourSlots.scatterChannel : 0
            // Step FX1: another stroke owner's light ink lays into its own scatter slot.
            let owners = wide ? colourSlots.ownerChannels : [:]
            scatterSplats = inkSplats.compactMap { splat in
                var value = SIMD4<Float>.zero
                if owners.isEmpty {
                    let amount = (splat.value * scatters).sum()
                    guard amount > 0 else { return nil }
                    value[channel] = amount
                } else {
                    for slot in 0..<4 where scatters[slot] > 0 && splat.value[slot] > 0 {
                        value[owners[slot] ?? channel] += splat.value[slot]
                    }
                    guard value.sum() > 0 else { return nil }
                }
                var scattered = splat
                scattered.value = value
                return scattered
            }
            inkSplats = inkSplats.compactMap { splat in
                var value = SIMD4<Float>.zero
                for slot in 0..<4 where splat.value[slot] != 0 { value += splat.value[slot] * vectors[slot] }
                guard value != .zero else { return nil }
                var carried = splat
                carried.value = value
                return carried
            }
        }
        if oilCarriedActive {
            // Carried oil (step C5d): each splat adds (K × φ, φ) of its slot's oil.
            let vectors = inkSlots.map(oilVector)
            inkSplats = inkSplats.compactMap { splat in
                var value = SIMD4<Float>.zero
                for slot in 0..<4 where splat.value[slot] != 0 { value += splat.value[slot] * vectors[slot] }
                guard value != .zero else { return nil }
                var carried = splat
                carried.value = value
                return carried
            }
        }
        let rippleSplats = splats.filter(\.isRipple)

        if !velocitySplats.isEmpty {
            let available = splatSlotStart + Self.maxVelocitySplatsPerSlot - splatCursor
            let count = min(velocitySplats.count, available)
            if count < velocitySplats.count {
                EngineLog.logger.error("Velocity splats over the frame limit: \(velocitySplats.count - count, privacy: .public) skipped")
            }
            if count > 0 {
                let offset = splatCursor * MemoryLayout<Splat>.stride
                velocitySplats.withUnsafeBytes { bytes in
                    splatBuffer.contents().advanced(by: offset)
                        .copyMemory(from: bytes.baseAddress!, byteCount: count * MemoryLayout<Splat>.stride)
                }
                splatCursor += count
                var velocityParams = params
                velocityParams.splatCount = UInt32(count)
                let drags = velocitySplats.prefix(count).contains { $0.kind == Splat.Kind.drag.rawValue }
                encoder.setComputePipelineState(drags ? pipelines.splatVelocityDrag : pipelines.splatVelocity)
                encoder.setTexture(grids.velocity.read, index: 0)
                encoder.setTexture(grids.velocity.write, index: 1)
                encoder.setBuffer(splatBuffer, offset: offset, index: 0)
                encoder.setBytes(&velocityParams, length: MemoryLayout<SimParams>.stride, index: 1)
                dispatch(encoder, size: grids.simSize)
                grids.velocity.swap()
            }
        }

        // Ink: each splat updates only its own neighbourhood, in place.
        let carried = carriedActive ? carriedInk : nil
        let oilSplat = oilCarriedActive ? carriedOil?.splatInk : nil
        encodeInkSplats(inkSplats, into: grids.ink.read, pipeline: oilSplat ?? carried?.splatInk ?? pipelines.splatInk, encoder: encoder)
        if let scatter = carried?.scatter.read, !scatterSplats.isEmpty {
            encodeInkSplats(scatterSplats, into: scatter, pipeline: pipelines.splatInk, encoder: encoder)
        }

        // Ripples: each bump updates only its own neighbourhood of the surface, in place.
        if !rippleSplats.isEmpty {
            encoder.setComputePipelineState(pipelines.splatRipple)
            encoder.setTexture(grids.surface.read, index: 0)
            encoder.setTexture(grids.surface.write, index: 1)
            let size = grids.surfaceSize
            for var splat in rippleSplats {
                let centre = splat.position * SIMD2(Float(size.width), Float(size.height))
                let extent = splat.radius * Float(size.shortSide) + 1
                let minX = max(Int((centre.x - extent).rounded(.down)), 0)
                let minY = max(Int((centre.y - extent).rounded(.down)), 0)
                let maxX = min(Int((centre.x + extent).rounded(.up)), size.width)
                let maxY = min(Int((centre.y + extent).rounded(.up)), size.height)
                guard maxX > minX, maxY > minY else { continue }
                var origin = SIMD2<UInt32>(UInt32(minX), UInt32(minY))
                encoder.setBytes(&splat, length: MemoryLayout<Splat>.stride, index: 0)
                encoder.setBytes(&origin, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
                dispatch(encoder, size: GridSize(width: maxX - minX, height: maxY - minY))
            }
        }
    }

    /// Ink splats into `field`, in place: each updates only its own neighbourhood.
    private func encodeInkSplats(_ inkSplats: [Splat], into field: any MTLTexture, pipeline: any MTLComputePipelineState,
                                 encoder: any MTLComputeCommandEncoder) {
        guard !inkSplats.isEmpty else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(field, index: 0)
        let size = grids.dyeSize
        let reach = Self.splatReach * Float(size.shortSide)
        for (index, var splat) in inkSplats.enumerated() {
            // Carried colour's dither (step D1): a new seed for every splat of every step.
            var seed = UInt32(truncatingIfNeeded: stepCount &* 64 &+ index)
            encoder.setBytes(&seed, length: MemoryLayout<UInt32>.stride, index: 2)
            let centre = splat.position * SIMD2(Float(size.width), Float(size.height))
            let extent = reach * splat.radius + 1
            let minX = max(Int((centre.x - extent).rounded(.down)), 0)
            let minY = max(Int((centre.y - extent).rounded(.down)), 0)
            let maxX = min(Int((centre.x + extent).rounded(.up)), size.width)
            let maxY = min(Int((centre.y + extent).rounded(.up)), size.height)
            guard maxX > minX, maxY > minY else { continue }
            var origin = SIMD2<UInt32>(UInt32(minX), UInt32(minY))
            encoder.setBytes(&splat, length: MemoryLayout<Splat>.stride, index: 0)
            encoder.setBytes(&origin, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
            dispatch(encoder, size: GridSize(width: maxX - minX, height: maxY - minY))
        }
    }

    func encodeCurlAndVorticity(params: SimParams, encoder: any MTLComputeCommandEncoder) {
        var params = params
        encoder.setComputePipelineState(pipelines.curl)
        encoder.setTexture(grids.velocity.read, index: 0)
        encoder.setTexture(grids.curl, index: 1)
        dispatch(encoder, size: grids.simSize)

        encoder.setComputePipelineState(pipelines.vorticity)
        encoder.setTexture(grids.velocity.read, index: 0)
        encoder.setTexture(grids.curl, index: 1)
        encoder.setTexture(grids.velocity.write, index: 2)
        encoder.setBytes(&params, length: MemoryLayout<SimParams>.stride, index: 0)
        dispatch(encoder, size: grids.simSize)
        grids.velocity.swap()
    }

    func encodeDivergence(encoder: any MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(pipelines.divergence)
        encoder.setTexture(grids.velocity.read, index: 0)
        encoder.setTexture(grids.divergence, index: 1)
        dispatch(encoder, size: grids.simSize)
    }

    /// Damped Jacobi iterations; the first one scales the previous pressure by `keep`.
    func encodePressure(params: SimParams, iterations: Int, keep: Float, encoder: any MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(pipelines.jacobi)
        encoder.setTexture(grids.divergence, index: 1)
        for iteration in 0..<iterations {
            var iterationParams = params
            iterationParams.pressureScale = iteration == 0 ? keep : 1
            encoder.setTexture(grids.pressure.read, index: 0)
            encoder.setTexture(grids.pressure.write, index: 2)
            encoder.setBytes(&iterationParams, length: MemoryLayout<SimParams>.stride, index: 0)
            dispatch(encoder, size: grids.simSize)
            grids.pressure.swap()
        }
    }

    /// How the pressure is solved: multigrid V-cycles (the engine's), or the old Jacobi iterations,
    /// kept as a reference for tests.
    enum PressureSolver {
        case multigrid
        case jacobi(iterations: Int)
    }
    var pressureSolver = PressureSolver.multigrid

    /// `cycles` multigrid V-cycles on pressure.read, warm-started from the last step's pressure × keep.
    /// Each cycle: 2 red-black Gauss-Seidel sweeps, the residual restricted by full weighting to the
    /// next level, the same there (recursively), the coarsest level solved by 30 sweeps in one
    /// threadgroup, each correction brought back by bilinear interpolation, then 2 more sweeps.
    func encodeMultigrid(cycles: Int, keep: Float, encoder: any MTLComputeCommandEncoder) {
        var params = MultigridParams(scale: keep)
        encoder.setComputePipelineState(pipelines.mgScale)
        encoder.setTexture(grids.pressure.read, index: 0)
        encoder.setBytes(&params, length: MemoryLayout<MultigridParams>.stride, index: 0)
        dispatch(encoder, size: grids.simSize)

        // Level 0 is the sim grid; level k > 0 is grids.multigrid[k - 1].
        let x = [grids.pressure.read] + grids.multigrid.map(\.x)
        let b = [grids.divergence] + grids.multigrid.map(\.b)
        let r = [grids.residual] + grids.multigrid.map(\.r)
        let sizes = [grids.simSize] + grids.multigrid.map(\.size)
        let coarsest = sizes.count - 1

        func smooth(_ level: Int) {
            encoder.setComputePipelineState(pipelines.mgSmooth)
            encoder.setTexture(x[level], index: 0)
            encoder.setTexture(b[level], index: 1)
            for _ in 0..<Self.multigridSmoothing {
                for parity: UInt32 in [0, 1] {
                    var sweep = MultigridParams(parity: parity)
                    encoder.setBytes(&sweep, length: MemoryLayout<MultigridParams>.stride, index: 0)
                    dispatch(encoder, size: sizes[level])
                }
            }
        }
        func cycle(_ level: Int) {
            if level == coarsest {
                encoder.setComputePipelineState(pipelines.mgCoarseSolve)
                encoder.setTexture(b[level], index: 0)
                encoder.setTexture(x[level], index: 1)
                let cells = sizes[level].width * sizes[level].height
                encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1),
                                             threadsPerThreadgroup: MTLSize(width: cells, height: 1, depth: 1))
                return
            }
            smooth(level)
            encoder.setComputePipelineState(pipelines.mgResidual)
            encoder.setTexture(x[level], index: 0)
            encoder.setTexture(b[level], index: 1)
            encoder.setTexture(r[level], index: 2)
            dispatch(encoder, size: sizes[level])
            encoder.setComputePipelineState(pipelines.mgRestrict)
            encoder.setTexture(r[level], index: 0)
            encoder.setTexture(b[level + 1], index: 1)
            dispatch(encoder, size: sizes[level + 1])
            if level + 1 < coarsest {
                // The coarse correction starts from zero (the coarsest solve writes every cell itself).
                encoder.setComputePipelineState(pipelines.clear)
                encoder.setTexture(x[level + 1], index: 0)
                dispatch(encoder, size: sizes[level + 1])
            }
            cycle(level + 1)
            encoder.setComputePipelineState(pipelines.mgProlong)
            encoder.setTexture(x[level + 1], index: 0)
            encoder.setTexture(x[level], index: 1)
            dispatch(encoder, size: sizes[level])
            smooth(level)
        }
        for _ in 0..<cycles {
            cycle(0)
        }
    }

    func encodeSubtractGradient(encoder: any MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(pipelines.subtractGradient)
        encoder.setTexture(grids.pressure.read, index: 0)
        encoder.setTexture(grids.velocity.read, index: 1)
        encoder.setTexture(grids.velocity.write, index: 2)
        dispatch(encoder, size: grids.simSize)
        grids.velocity.swap()
    }

    func encodeAdvectVelocity(params: SimParams, encoder: any MTLComputeCommandEncoder) {
        var params = params
        encoder.setComputePipelineState(pipelines.advectVelocity)
        encoder.setTexture(grids.velocity.read, index: 0)
        encoder.setTexture(grids.velocity.write, index: 1)
        encoder.setTexture(grids.flow, index: 2)
        encoder.setBytes(&params, length: MemoryLayout<SimParams>.stride, index: 0)
        dispatch(encoder, size: grids.simSize)
        grids.velocity.swap()
    }

    /// Semi-Lagrangian, or MacCormack: the semi-Lagrangian forward step into the scratch field
    /// (without fading), then the fused backward step, correction, clamp and fade.
    func encodeAdvectInk(params: SimParams, encoder: any MTLComputeCommandEncoder, commandBuffer: (any MTLCommandBuffer)? = nil) {
        let carried = carriedActive ? carriedInk : nil
        // Each slot's largest density (step C5b), read back for the liquid's free colour; carried
        // colour has no slots to free.
        let peak = carried == nil ? commandBuffer.flatMap { colourSlots.peakBuffer(step: stepCount, commandBuffer: $0) } : nil
        let oil = oilCarriedActive ? carriedOil : nil
        encodeAdvect(field: grids.ink.read, into: grids.ink.write, balance: inkBalance,
                     kernels: oil?.advectKernels ?? carried?.advectKernels
                        ?? (pipelines.advectInk, pipelines.correctInkMacCormack, pipelines.reduceInkBalance),
                     peak: oil == nil ? peak ?? peakScratch.buffer : peakScratch.buffer, params: params, encoder: encoder)
        grids.ink.swap()
        // The scatter field (step D1): the slot kernels, its own balance, so its ink moves as the
        // scattering slot's did.
        // Its largest density per slot is read back for the scatter slots (step D2).
        if let carried, colourSlots.scatterHoldsInk {
            let scatterPeak = commandBuffer.flatMap { colourSlots.peakBuffer(step: stepCount, commandBuffer: $0) }
            encodeAdvect(field: carried.scatter.read, into: carried.scatter.write, balance: carried.balance,
                         kernels: (pipelines.advectInk, pipelines.correctInkMacCormack, pipelines.reduceInkBalance),
                         peak: scatterPeak ?? peakScratch.buffer, params: params, encoder: encoder)
            swapScatter(carried)
        }
    }

    private func encodeAdvect(field: any MTLTexture, into result: any MTLTexture, balance balanceBuffers: [any MTLBuffer],
                              kernels: (advect: any MTLComputePipelineState, correct: any MTLComputePipelineState,
                                        reduce: any MTLComputePipelineState),
                              peak: any MTLBuffer, params: SimParams, encoder: any MTLComputeCommandEncoder) {
        var params = params
        // The last step's balance sets this step's scale; this step's totals go into the other buffer.
        let current = balanceBuffers[stepCount % 2], previous = balanceBuffers[(stepCount + 1) % 2]
        var balance = InkBalanceParams(enabled: inkBalanceEnabled ? 1 : 0,
                                       fadeFactor: 1 / (1 + params.inkFade * params.dt))
        var forwardOnly = InkBalanceParams(enabled: 0, fadeFactor: 1)

        encoder.setComputePipelineState(kernels.advect)
        encoder.setTexture(field, index: 0)
        encoder.setTexture(grids.flow, index: 1)
        encoder.setBuffer(previous, offset: 0, index: 2)
        encoder.setBuffer(inkBalancePartials, offset: 0, index: 3)
        switch inkAdvection {
        case .semiLagrangian:
            // With the balance off this pass skips the sums too: nothing reads them.
            encoder.setTexture(result, index: 2)
            encoder.setBytes(&params, length: MemoryLayout<SimParams>.stride, index: 0)
            encoder.setBytes(&balance, length: MemoryLayout<InkBalanceParams>.stride, index: 1)
            dispatch(encoder, size: grids.dyeSize)
        case .macCormack:
            var forwardParams = params
            forwardParams.inkFade = 0
            encoder.setTexture(inkScratch, index: 2)
            encoder.setBytes(&forwardParams, length: MemoryLayout<SimParams>.stride, index: 0)
            encoder.setBytes(&forwardOnly, length: MemoryLayout<InkBalanceParams>.stride, index: 1)
            dispatch(encoder, size: grids.dyeSize)

            encoder.setComputePipelineState(kernels.correct)
            encoder.setTexture(field, index: 0)
            encoder.setTexture(inkScratch, index: 1)
            encoder.setTexture(grids.flow, index: 2)
            encoder.setTexture(result, index: 3)
            encoder.setBytes(&params, length: MemoryLayout<SimParams>.stride, index: 0)
            encoder.setBytes(&balance, length: MemoryLayout<InkBalanceParams>.stride, index: 1)
            dispatch(encoder, size: grids.dyeSize)
        }
        if inkBalanceEnabled {
            var slots = UInt32(inkBalanceSlots)
            encoder.setComputePipelineState(kernels.reduce)
            encoder.setBuffer(inkBalancePartials, offset: 0, index: 0)
            encoder.setBuffer(previous, offset: 0, index: 1)
            encoder.setBuffer(current, offset: 0, index: 2)
            encoder.setBytes(&balance, length: MemoryLayout<InkBalanceParams>.stride, index: 3)
            encoder.setBytes(&slots, length: MemoryLayout<UInt32>.stride, index: 4)
            encoder.setBuffer(peak, offset: 0, index: 5)
            encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 1024, height: 1, depth: 1))
        }
    }

    private func dispatch(_ encoder: any MTLComputeCommandEncoder, size: GridSize) {
        encoder.dispatchThreads(MTLSize(width: size.width, height: size.height, depth: 1),
                                threadsPerThreadgroup: Self.threadgroupSize)
    }
}

// MARK: - State (step 3.57)

/// The upload slots (`beginFrame` sets them every frame) are not state.
extension FluidSimulation: StateCarrier {
    private struct CPUState: CustomReflectable {
        var grids: FluidGrids
        var time: Double
        var stepCount: Int
        var oilSmooth: (any MTLTexture)?
        var oilCurvature: (any MTLTexture)?
        var oilTiles: OilTiles?
        /// The ink field carries colour (step D1). Left out of the mirror (see below).
        var carried = false
        /// The liquid's colour state (water and honey step D3, oil on water step C5e): the mode,
        /// slots, pick, scatter ink and colour table.
        var colour: LiquidSlotAllocator.State?
        /// The scatter field's sides while the field carries colour.
        var scatter: PingPongTexture?

        /// The state hash dumps the CPU state: the mirror holds the fields from before step D1, and
        /// the colour state only once it is used (a free colour in a slot, or carried colour), so the
        /// hash of a slot-mode state painted with the palette (every pin) is as it was.
        var customMirror: Mirror {
            var children: [(String, Any)] = [("grids", grids), ("time", time), ("stepCount", stepCount),
                                             ("oilSmooth", oilSmooth as Any), ("oilCurvature", oilCurvature as Any),
                                             ("oilTiles", oilTiles as Any)]
            if let colour, !colour.isUnused {
                children.append(("colour", colour))
                children.append(("scatter", scatter as Any))
            }
            return Mirror(self, children: children.map { (label: Optional($0.0), value: $0.1) }, displayStyle: .struct)
        }
    }

    var cpuState: Any {
        CPUState(grids: grids, time: time, stepCount: stepCount, oilSmooth: oilSmooth, oilCurvature: oilCurvature,
                 oilTiles: oilTiles, carried: carriedActive || oilCarriedActive,
                 colour: colourSlots.state, scatter: carriedFields?.scatter)
    }

    func restoreCPU(_ state: Any) {
        guard let state = state as? CPUState else { preconditionFailure("Not a fluid state") }
        grids = state.grids
        time = state.time
        stepCount = state.stepCount
        oilSmooth = state.oilSmooth
        oilCurvature = state.oilCurvature
        oilTiles = state.oilTiles
        colourSlots.oil = material.oil != nil
        if let colour = state.colour {
            // The colour state as it was (step D3; oil, step C5e): the carried and scatter fields'
            // bytes and oil's balance totals came back through the layout, the scatter field's sides
            // with the state. Carried oil's kernels are made if this state needs them (a file).
            if colour.carried, material.oil != nil { _ = makeCarriedOil() }
            colourSlots.restore(colour)
            if colour.carried, let scatter = state.scatter { carriedInk?.scatter = scatter }
            inkSlots = colourSlots.slotInks
        } else {
            // Files from before step D3 (water, honey) or C5e (oil): the field as it is, in slots.
            colourSlots.restored(step: stepCount, carried: state.carried && carriedInk != nil
                                    && (material.oil == nil || carriedOil != nil))
        }
        syncCarriedFields()
    }

    /// Scratch fields every step writes before it reads them: the projection's divergence, residual
    /// and multigrid levels, curl, flow, the viscosity source, MacCormack's forward ink, the smoothed
    /// oil fraction, the splat upload ring and the balance's per-group partials.
    var transientResources: [AnyObject] {
        // Oil's sharpening tiles (step 3.58): flagged, listed and written before they are read,
        // every step.
        let oil: [AnyObject] = (oilTiles.map { [$0.scratch, $0.flags, $0.arguments, $0.list] } ?? []) + (oilListed.map { [$0] } ?? [])
        return [grids.divergence, grids.residual, grids.curl, grids.flow, grids.viscositySource, inkScratch, oilFraction,
                splatBuffer, inkBalancePartials] + grids.multigrid.flatMap { [$0.x, $0.b, $0.r] as [AnyObject] } + oil
    }
}

// MARK: - File state (step 4.7)

/// The grids keep this simulation's own sides (a layout names a pair's read side, so the saved
/// bytes land in it); oil's fields made on first use are made before the layout is taken.
extension FluidSimulation: FileStateCarrier {
    private struct FileState: Codable {
        var time: Double
        var stepCount: Int
        var oilSmooth: Bool
        var oilCurvature: Bool
        var oilTiles: Bool
        /// The read side's label of velocity, pressure, ink and surface: the sides are put the
        /// same way round before the layout is taken (the state hash reads the labels).
        var reads: [String]
        /// Water and honey's colour state (step D3): the mode, slots, pick, scatter ink and colour
        /// table; absent in older files and while unused (the file is then as before).
        var colour: LiquidSlotAllocator.FileState?
        /// The scatter field's read side while the field carries colour (its bytes are in the layout).
        var scatterRead: String?
    }

    private var readLabels: [String] {
        [grids.velocity, grids.pressure, grids.ink, grids.surface].map { $0.read.label ?? "" }
    }

    func fileState(_ state: Any, places: StatePlaces) throws -> Data {
        guard let s = state as? CPUState else { throw ArtworkStateError.notAState }
        let colour = try s.colour.flatMap(LiquidSlotAllocator.fileState)
        return try JSONEncoder().encode(FileState(time: s.time, stepCount: s.stepCount, oilSmooth: s.oilSmooth != nil,
                                                  oilCurvature: s.oilCurvature != nil, oilTiles: s.oilTiles != nil,
                                                  reads: [s.grids.velocity, s.grids.pressure, s.grids.ink, s.grids.surface]
                                                      .map { $0.read.label ?? "" },
                                                  colour: colour,
                                                  scatterRead: colour?.carried == true ? s.scatter?.read.label : nil))
    }

    func prepare(forFile data: Data) throws {
        let s = try JSONDecoder().decode(FileState.self, from: data)
        if s.oilSmooth, oilSmooth == nil { oilSmooth = dyeTexture(.r16Float, "Oil Smooth") }
        if s.oilCurvature, oilCurvature == nil { oilCurvature = dyeTexture(.rg16Float, "Oil Curvature") }
        if s.oilTiles { makeOilTiles() }
        guard s.reads.count == 4 else { throw ArtworkStateError.layoutMismatch }
        let current = readLabels
        if current[0] != s.reads[0] { grids.velocity.swap() }
        if current[1] != s.reads[1] { grids.pressure.swap() }
        if current[2] != s.reads[2] { grids.ink.swap() }
        if current[3] != s.reads[3] { grids.surface.swap() }
        guard readLabels == s.reads else { throw ArtworkStateError.layoutMismatch }
        guard (oilSmooth != nil) == s.oilSmooth, (oilCurvature != nil) == s.oilCurvature, (oilTiles != nil) == s.oilTiles else {
            throw ArtworkStateError.layoutMismatch
        }
        openedWithColour = s.colour != nil
        colourSlots.oil = material.oil != nil
        // Carried oil (step C5e): its kernels, before the state is put back.
        if s.colour?.carried == true, material.oil != nil {
            guard makeCarriedOil() != nil, makeCarriedInk() != nil else { throw ArtworkStateError.noStaging }
        }
        // Carried colour (step D3): the scatter field made and in the layout, its sides as saved; a
        // file in slots has none in its layout.
        if s.colour?.carried == true, material.oil == nil {
            guard let carried = makeCarriedInk() else { throw ArtworkStateError.noStaging }
            // Step D2: a file with four scatter slots has the four-slot field in its layout.
            if s.scatterRead?.hasPrefix(CarriedInk.wideLabel) == true {
                carried.scatter = try carried.wide()
            } else if carried.isWide {
                carried.scatter = carried.narrow
            }
            if let read = s.scatterRead, carried.scatter.read.label != read { carried.scatter.swap() }
            guard s.scatterRead == nil || carried.scatter.read.label == s.scatterRead else { throw ArtworkStateError.layoutMismatch }
            carriedFields = CarriedFields(scatter: carried.scatter, balance: carried.balance)
        } else {
            carriedFields = nil
        }
    }

    func cpuState(fromFile data: Data, places: StatePlaces) throws -> Any {
        let s = try JSONDecoder().decode(FileState.self, from: data)
        // The colour state the file keeps (step D3; oil, step C5e); files without it (older ones)
        // open in slots, as before.
        let colour = s.colour.map(LiquidSlotAllocator.state(fromFile:))
        return CPUState(grids: grids, time: s.time, stepCount: s.stepCount, oilSmooth: oilSmooth, oilCurvature: oilCurvature,
                        oilTiles: oilTiles, carried: colour?.carried ?? false, colour: colour,
                        scatter: colour?.carried == true ? carriedFields?.scatter : nil)
    }
}

/// The buffer reduceInkBalance writes its largest densities to when nothing reads them (a class:
/// not state).
private final class PeakScratch {
    let buffer: any MTLBuffer
    init(buffer: any MTLBuffer) { self.buffer = buffer }
}

/// Must match CarriedConversion in Fluid.metal: per slot its absorption (zero for a scattering
/// ink), its weight and 1 where it scatters.
struct CarriedConversion {
    var absorption: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
    var weights = SIMD4<Float>.zero
    var scatters = SIMD4<Float>.zero
    /// Step D2: per scatter slot, the ink slots it takes (all zero: one scatter slot).
    var channels: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
}

/// Carried colour's own resources (step D1): the scatter field (one scattering ink, r16Float, on
/// the dye grid), its ink balance, and the carried variants of the ink kernels. A class, so the
/// state layout does not walk into it: the simulation shows the scatter field and its balance to
/// undo and files through `carriedFields` while the liquid carries colour (step D3).
final class CarriedInk {
    /// The kernels that read carried colour's function constant.
    static let kernels: Set<String> = ["splatInk", "advectInk", "correctInkMacCormack", "reduceInkBalance", "bodyForces"]
    static let constantIndex = 20

    static func pipeline(_ name: String, carried: Bool, oil: Bool = false, lensFlux: Bool = false, device: any MTLDevice,
                         library: any MTLLibrary) throws -> any MTLComputePipelineState {
        let constants = MTLFunctionConstantValues()
        var on = carried
        constants.setConstantValue(&on, type: .bool, index: constantIndex)
        var oilOn = oil
        constants.setConstantValue(&oilOn, type: .bool, index: CarriedOil.constantIndex)
        if lensFlux {
            var lens = true
            constants.setConstantValue(&lens, type: .bool, index: CarriedOil.lensFluxIndex)
        }
        let function = try library.makeFunction(name: name, constantValues: constants)
        return try device.makeComputePipelineState(function: function)
    }

    /// The scatter field in use: the one-slot pair (r16Float), or the four-slot one (rgba16Float,
    /// step D2) once a second light colour is picked.
    var scatter: PingPongTexture
    /// The one-slot pair, kept: undo to before the widening, a clear and a conversion go back to it.
    let narrow: PingPongTexture
    private var widePair: PingPongTexture?
    let balance: [any MTLBuffer]
    let advectKernels: (advect: any MTLComputePipelineState, correct: any MTLComputePipelineState,
                        reduce: any MTLComputePipelineState)
    let bodyForces: any MTLComputePipelineState
    let splatInk: any MTLComputePipelineState
    let convert: any MTLComputePipelineState
    let convertBalance: any MTLComputePipelineState
    let convertBalanceWide: any MTLComputePipelineState
    let widen: any MTLComputePipelineState
    private let device: any MTLDevice
    private let dyeSize: GridSize

    static let wideLabel = "Scatter Wide"

    /// The scatter field has four slots.
    var isWide: Bool { scatter.read.pixelFormat == .rgba16Float }

    /// The four-slot pair (made the first time).
    func wide() throws -> PingPongTexture {
        if let widePair { return widePair }
        let pair = PingPongTexture(read: try Self.texture("\(Self.wideLabel) A", format: .rgba16Float, size: dyeSize, device: device),
                                   write: try Self.texture("\(Self.wideLabel) B", format: .rgba16Float, size: dyeSize, device: device))
        widePair = pair
        return pair
    }

    /// Every scatter texture made so far (a clear zeroes them all).
    var allScatterTextures: [any MTLTexture] {
        [narrow.read, narrow.write] + (widePair.map { [$0.read, $0.write] } ?? [])
    }

    private static func texture(_ label: String, format: MTLPixelFormat, size: GridSize, device: any MTLDevice) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.width, height: size.height,
                                                                  mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw PendaEngineError.resourceAllocationFailed(label)
        }
        texture.label = label
        return texture
    }

    init(device: any MTLDevice, library: any MTLLibrary, dyeSize: GridSize) throws {
        self.device = device
        self.dyeSize = dyeSize
        func texture(_ label: String) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r16Float, width: dyeSize.width, height: dyeSize.height, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw PendaEngineError.resourceAllocationFailed(label)
            }
            texture.label = label
            return texture
        }
        func make(_ name: String) throws -> any MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw PendaEngineError.shaderFunctionMissing(name) }
            return try device.makeComputePipelineState(function: function)
        }
        scatter = PingPongTexture(read: try texture("Scatter A"), write: try texture("Scatter B"))
        narrow = scatter
        balance = try (0..<2).map { index in
            guard let buffer = device.makeBuffer(length: 12 * MemoryLayout<Float>.stride, options: .storageModeShared) else {
                throw PendaEngineError.resourceAllocationFailed("scatter balance")
            }
            memset(buffer.contents(), 0, buffer.length)
            buffer.label = "Scatter Balance \(index)"
            return buffer
        }
        advectKernels = (try Self.pipeline("advectInk", carried: true, device: device, library: library),
                         try Self.pipeline("correctInkMacCormack", carried: true, device: device, library: library),
                         try Self.pipeline("reduceInkBalance", carried: true, device: device, library: library))
        bodyForces = try Self.pipeline("bodyForces", carried: true, device: device, library: library)
        splatInk = try Self.pipeline("splatInk", carried: true, device: device, library: library)
        convert = try make("convertInkToCarried")
        convertBalance = try make("convertInkBalance")
        convertBalanceWide = try make("convertInkBalanceWide")
        widen = try make("widenScatterField")
    }
}

/// Oil on water's carried colour (step C5d, docs/16 section 4 option C): the oil kernels and the ink
/// kernels oil uses, with carried oil's function constant on. The ink field itself is converted in
/// place; the conversion pass is carried colour's (CarriedInk).
final class CarriedOil {
    /// The oil kernels that read carried oil's function constant (OilCarried in Oil.metal).
    static let kernels: Set<String> = ["oilSmooth", "oilSharpen", "oilSharpenTwice", "oilTileFlags", "oilFraction"]
    static let constantIndex = 21
    /// Step OL1's sharpening (OilLensFlux in Oil.metal).
    static let lensFluxIndex = 22

    struct Kernels {
        let smooth: any MTLComputePipelineState
        let sharpen: any MTLComputePipelineState
        let sharpenTwice: any MTLComputePipelineState
        let tileFlags: any MTLComputePipelineState
        let fraction: any MTLComputePipelineState
    }

    let kernels: Kernels
    /// As `kernels`, with step OL1's sharpening (drops inside drops stay apart).
    let lensKernels: Kernels
    let advectKernels: (advect: any MTLComputePipelineState, correct: any MTLComputePipelineState,
                        reduce: any MTLComputePipelineState)
    let splatInk: any MTLComputePipelineState
    /// The field's totals after the sharpening (inkFieldPartials, reduceInkFieldAfter).
    let fieldPartials: any MTLComputePipelineState
    let fieldAfter: any MTLComputePipelineState

    init(device: any MTLDevice, library: any MTLLibrary) throws {
        func make(_ name: String) throws -> any MTLComputePipelineState {
            try CarriedInk.pipeline(name, carried: true, oil: true, device: device, library: library)
        }
        fieldPartials = try make("inkFieldPartials")
        fieldAfter = try make("reduceInkFieldAfter")
        kernels = Kernels(smooth: try make("oilSmooth"), sharpen: try make("oilSharpen"), sharpenTwice: try make("oilSharpenTwice"),
                          tileFlags: try make("oilTileFlags"), fraction: try make("oilFraction"))
        func lens(_ name: String) throws -> any MTLComputePipelineState {
            try CarriedInk.pipeline(name, carried: true, oil: true, lensFlux: true, device: device, library: library)
        }
        lensKernels = Kernels(smooth: kernels.smooth, sharpen: try lens("oilSharpen"), sharpenTwice: try lens("oilSharpenTwice"),
                              tileFlags: kernels.tileFlags, fraction: kernels.fraction)
        advectKernels = (try make("advectInk"), try make("correctInkMacCormack"), try make("reduceInkBalance"))
        splatInk = try make("splatInk")
    }
}
