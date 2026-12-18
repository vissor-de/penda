import Foundation
import Metal

/// Must match PaintParams in Surface.metal (144 bytes).
struct PaintGPUParams {
    /// x: canvas px per thread, y: irregularity, z: cells per canvas px, w: seed.
    var weave: SIMD4<Float>
    /// x: paint height (canvas px) per unit of stamp water × richness × tip load; y: skin depth
    /// (canvas px); z: wetness kept by a drying step.
    var paint: SIMD4<Float>
    var colour0: SIMD4<Float>
    var colour1: SIMD4<Float>
    var colour2: SIMD4<Float>
    var colour3: SIMD4<Float>
    /// x: ridge wander, in clump spacings; y: ridge variation 0...1; z: share of organic noise in
    /// where thin paint catches (step 3.30); w: cover depth, canvas px (step 3.32).
    var ridges: SIMD4<Float>
    /// Irregular threads (step 3.54): x: thickness spread, y: slub rise, z and w: where in the slub
    /// noise's range slubs begin and are full.
    var threads: SIMD4<Float>
    /// The soft weave catch (step 3.55): x: catch pixels, y: catch softness (PaintParams); z: the
    /// wet pickup rate, w: fresh paint's wetness (step 4.6).
    var catching: SIMD4<Float>
}

/// Thick, opaque paint on canvas (step 3.28), for materials with `paint` (kind "paint"), seen from
/// above. On the surface grid: the paint's height (canvas px of thickness) and its colour with a
/// wetness channel, over a generated canvas weave. Brush stamps lay paint tip by tip; the paint
/// dries slowly. Wet blending comes in step 3.29, the palette knife in 3.30.
final class PaintSimulation {
    /// The thinnest paint whose colour shows fully over older paint below it, in canvas px.
    static let skinDepth: Float = 0.3
    /// Paint dries once a second (its wetness falls over minutes; finer steps would only round).
    static let dryInterval = 120
    static let maxBrushTipsPerSlot = SurfaceSimulation.maxBrushTipsPerSlot
    static let threadgroupSize = FluidSimulation.threadgroupSize

    var material: MaterialParams {
        didSet {
            if material.paint != oldValue.paint { weaveVersion = nil }
        }
    }
    let canvas: GridSize
    /// The surface grid, as for paper.
    let size: GridSize
    private(set) var time: Double = 0
    private(set) var stepCount = 0

    /// The weave's height 0...1.
    let weave: any MTLTexture
    /// Paint thickness, canvas px.
    let height: any MTLTexture
    /// The paint's colour (linear Display P3) and its wetness 0...1 in alpha.
    let colour: any MTLTexture
    /// The stroke that last laid paint in each cell (step 3.35): a stroke picks up only others'.
    let owner: any MTLTexture
    /// Under paint the current stroke laid: the thickness and wetness of what earlier strokes left
    /// (step 3.35), the only paint it can pick up there.
    let under: any MTLTexture
    /// Strokes started since the clear; each stroke's first stamp (`fresh`) starts the next.
    private var strokeSerial: UInt32 = 0

    private let weavePipeline: any MTLComputePipelineState
    private let clearPipeline: any MTLComputePipelineState
    private let stampPipeline: any MTLComputePipelineState
    private let pickupPipeline: any MTLComputePipelineState
    private let knifePickupPipeline: any MTLComputePipelineState
    private let knifeStampPipeline: any MTLComputePipelineState
    private let dryPipeline: any MTLComputePipelineState
    private let brushTipBuffer: any MTLBuffer
    /// What each bristle tip carries of the paint it picked up (step 3.35): per tip, K and S, then
    /// residual and amount, all times the amount, then its footprint (see paintPickup).
    private let carryBuffer: any MTLBuffer
    /// Pickup accounting (step 3.35), px × cells: paint lifted, carried paint laid, paint the tips
    /// took up, carry emptied by new strokes. Each a 64-bit fixed-point sum in 2^-24 units, as two
    /// 32-bit words (low, high), so it is the same on every run (step 3.60; accountAdd in Surface.metal).
    let pickupAccount: any MTLBuffer
    static let maxCarryTips = 256
    /// Must match CarryRelease in Surface.metal: the share of its carry a tip lays each stamp.
    static let carryRelease: Float = 0.03
    /// The length of one step (step 3.60): 1/120 s, or 1/60 s in the Efficient quality tier.
    var stepSeconds: Double = FluidSimulation.timeStep
    /// Must match AccountScale in Surface.metal: the pickup account's fixed-point units per px × cell.
    static let accountScale: Double = 16_777_216
    private var brushTipBase = 0
    private var colours: [SIMD4<Float>] = Array(repeating: SIMD4(1, 1, 1, 1), count: 4)
    /// The free colour new brush marks lay (step C2), linear Display P3; nil: each mark its slot's
    /// colour, as before. Not part of the undo state: undo never changes the active colour.
    var freeColour: SIMD3<Float>?
    /// The paint the weave was made for; nil until it is made.
    private var weaveVersion: PaintParams?

    init(device: any MTLDevice, library: any MTLLibrary, canvas: GridSize, material: MaterialParams) throws {
        self.material = material
        self.canvas = canvas
        let grid = FluidGrids.size(canvas: canvas, shortSide: FluidGrids.dyeShortSide(for: canvas))
        size = grid
        func make(_ name: String) throws -> any MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw PendaEngineError.shaderFunctionMissing(name) }
            return try device.makeComputePipelineState(function: function)
        }
        weavePipeline = try make("paintWeave")
        clearPipeline = try make("paintClear")
        stampPipeline = try make("paintStamp")
        pickupPipeline = try make("paintPickup")
        knifePickupPipeline = try make("paintKnifePickup")
        knifeStampPipeline = try make("paintKnifeStamp")
        dryPipeline = try make("paintDry")
        func texture(_ format: MTLPixelFormat, _ label: String) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: grid.width,
                                                                      height: grid.height, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw PendaEngineError.resourceAllocationFailed(label)
            }
            texture.label = label
            return texture
        }
        weave = try texture(.r16Float, "Canvas Weave")
        height = try texture(.r16Float, "Paint Height")
        colour = try texture(.rgba16Float, "Paint Colour")
        owner = try texture(.r32Uint, "Paint Stroke")
        under = try texture(.rg16Float, "Paint Under")
        let length = Self.maxBrushTipsPerSlot * SurfaceSimulation.splatSlots * MemoryLayout<BrushTip>.stride
        guard let tipBuffer = device.makeBuffer(length: length, options: .storageModeShared) else {
            throw PendaEngineError.resourceAllocationFailed("paint brush tips")
        }
        tipBuffer.label = "Paint Brush Tips"
        brushTipBuffer = tipBuffer
        guard let carry = device.makeBuffer(length: Self.maxCarryTips * 3 * MemoryLayout<SIMD4<Float>>.stride,
                                            options: .storageModeShared),
              let account = device.makeBuffer(length: 8 * MemoryLayout<UInt32>.stride, options: .storageModeShared) else {
            throw PendaEngineError.resourceAllocationFailed("paint carry")
        }
        carry.label = "Paint Carry"
        account.label = "Paint Pickup Account"
        memset(carry.contents(), 0, carry.length)
        memset(account.contents(), 0, account.length)
        carryBuffer = carry
        pickupAccount = account
    }

    /// Surface cells per canvas pixel.
    var cellsPerPixel: Float { Float(size.width) / Float(canvas.width) }

    /// The four slots' paint colours.
    func setInkSlots(_ inks: [InkSlot]) {
        colours = (0..<4).map { index in
            index < inks.count ? SIMD4(LinearColor.linearDisplayP3(hex: inks[index].colorHex), 1) : SIMD4(1, 1, 1, 1)
        }
    }

    func beginFrame(slot: Int) {
        brushTipBase = (slot % SurfaceSimulation.splatSlots) * Self.maxBrushTipsPerSlot
    }

    /// The frame's brush tips; false (drop the frame's stamps) if there are too many.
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

    private var paint: PaintParams { material.paint ?? MaterialParams.canvas.paint! }

    private func params(keep: Float = 1) -> PaintGPUParams {
        PaintGPUParams(weave: SIMD4(paint.weaveSize, paint.weaveIrregularity, cellsPerPixel, 0x3280),
                       paint: SIMD4(paint.thickness / BrushModel.fullDepth, Self.skinDepth, keep, paint.edgeWobble),
                       colour0: colours[0], colour1: colours[1], colour2: colours[2], colour3: colours[3],
                       ridges: SIMD4(paint.ridgeWander, paint.ridgeVariation, paint.thinBreakup, paint.coverDepth),
                       threads: SIMD4(paint.threadThickness, paint.slubRise, paint.slubFrom, paint.slubTo),
                       catching: SIMD4(paint.catchPixels, paint.catchSoftness, paint.pickupRate, paint.depositWetness))
    }

    /// Bare canvas: no paint. Makes the weave if the paint changed.
    func encodeClear(into recorder: FrameRecorder) {
        time = 0
        stepCount = 0
        memset(pickupAccount.contents(), 0, pickupAccount.length)
        strokeSerial = 0
        recorder.compute(.splats) { encoder in
            encodeWeaveIfNeeded(encoder)
            var canvasColour = SIMD4(LinearColor.linearDisplayP3(hex: paint.canvasColourHex), 0)
            encoder.setComputePipelineState(clearPipeline)
            encoder.setTexture(height, index: 0)
            encoder.setTexture(colour, index: 1)
            encoder.setTexture(owner, index: 2)
            encoder.setTexture(under, index: 3)
            encoder.setBytes(&canvasColour, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            dispatch(encoder)
        }
    }

    private func encodeWeaveIfNeeded(_ encoder: any MTLComputeCommandEncoder) {
        guard weaveVersion != paint else { return }
        weaveVersion = paint
        var values = params()
        encoder.setComputePipelineState(weavePipeline)
        encoder.setTexture(weave, index: 0)
        encoder.setBytes(&values, length: MemoryLayout<PaintGPUParams>.stride, index: 0)
        dispatch(encoder)
    }

    /// One step of 1/120 s: the brush stamps in order, then (once a second) drying. `forceDry`
    /// dries this step whatever its number (for measuring the slowest step).
    func encodeStep(into recorder: FrameRecorder, stamps: [BrushStamp], forceDry: Bool = false) {
        let dt = Float(stepSeconds)
        stepCount += 1
        time += Double(dt)
        let dries = forceDry || stepCount % Self.dryInterval == 0
        guard !stamps.isEmpty || dries || weaveVersion != paint else { return }
        recorder.compute(.splats) { encoder in
            encodeWeaveIfNeeded(encoder)
            encodeStamps(stamps, encoder: encoder)
            if dries {
                var values = params(keep: exp(-dt * Float(Self.dryInterval) / max(paint.dryingTime, 1)))
                encoder.setComputePipelineState(dryPipeline)
                encoder.setTexture(colour, index: 0)
                encoder.setBytes(&values, length: MemoryLayout<PaintGPUParams>.stride, index: 0)
                dispatch(encoder)
            }
        }
    }

    /// Ages the paint by `seconds` at once, as drying would (scenes that leave paint to dry).
    func encodeAge(into recorder: FrameRecorder, seconds: Double) {
        recorder.compute(.splats) { encoder in
            var values = params(keep: exp(-Float(seconds) / max(paint.dryingTime, 1)))
            encoder.setComputePipelineState(dryPipeline)
            encoder.setTexture(colour, index: 0)
            encoder.setBytes(&values, length: MemoryLayout<PaintGPUParams>.stride, index: 0)
            dispatch(encoder)
        }
    }

    /// Before each stamp its tips pick up wet paint (paintPickup, one thread a tip); then the stamp
    /// lifts that paint and lays the brush's own with what the tips carry (step 3.35).
    /// The pickup runs a simdgroup per tip.
    private func encodeStamps(_ stamps: [BrushStamp], encoder: any MTLComputeCommandEncoder) {
        guard !stamps.isEmpty else { return }
        var values = params()
        encoder.setTexture(height, index: 0)
        encoder.setTexture(colour, index: 1)
        encoder.setTexture(weave, index: 2)
        encoder.setTexture(owner, index: 3)
        encoder.setTexture(under, index: 4)
        encoder.setBuffer(brushTipBuffer, offset: 0, index: 0)
        for original in stamps where original.slot >= 0 {
            if original.fresh > 0 {
                strokeSerial = strokeSerial == UInt32.max ? 1 : strokeSerial + 1
            }
            var serial = max(strokeSerial, 1)
            var stamp = original
            stamp.tipOffset += UInt32(brushTipBase)
            // The mark's colour, from the colour active as it is laid (the knife keeps its slot's).
            // Step HM2: a stamp that came with its own colour (a hand's) keeps it.
            stamp.colour = original.colour.w > 0 ? original.colour
                : freeColour.map { SIMD4($0, 1) } ?? colours[min(Int(stamp.slot), 3)]
            let minX = max(Int((stamp.position.x - stamp.extent).rounded(.down)), 0)
            let minY = max(Int((stamp.position.y - stamp.extent).rounded(.down)), 0)
            let maxX = min(Int((stamp.position.x + stamp.extent).rounded(.up)), size.width)
            let maxY = min(Int((stamp.position.y + stamp.extent).rounded(.up)), size.height)
            guard maxX > minX, maxY > minY else { continue }
            var origin = SIMD2<UInt32>(UInt32(minX), UInt32(minY))
            if stamp.knife > 0 {
                // The palette knife (step 3.37): its blade is the carry's one tip.
                encoder.setComputePipelineState(knifePickupPipeline)
                encoder.setBytes(&stamp, length: MemoryLayout<BrushStamp>.stride, index: 1)
                encoder.setBuffer(carryBuffer, offset: 0, index: 2)
                encoder.setBuffer(pickupAccount, offset: 0, index: 3)
                encoder.setBytes(&serial, length: MemoryLayout<UInt32>.stride, index: 4)
                encoder.setBytes(&values, length: MemoryLayout<PaintGPUParams>.stride, index: 5)
                let lanes = knifePickupPipeline.threadExecutionWidth
                encoder.dispatchThreads(MTLSize(width: lanes, height: 1, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: lanes, height: 1, depth: 1))
                encoder.setComputePipelineState(knifeStampPipeline)
                encoder.setBytes(&origin, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 2)
                encoder.setBytes(&values, length: MemoryLayout<PaintGPUParams>.stride, index: 3)
                encoder.setBuffer(carryBuffer, offset: 0, index: 4)
                encoder.setBuffer(pickupAccount, offset: 0, index: 5)
                encoder.setBytes(&serial, length: MemoryLayout<UInt32>.stride, index: 6)
                encoder.dispatchThreads(MTLSize(width: maxX - minX, height: maxY - minY, depth: 1),
                                        threadsPerThreadgroup: Self.threadgroupSize)
                continue
            }
            encoder.setComputePipelineState(pickupPipeline)
            encoder.setBytes(&stamp, length: MemoryLayout<BrushStamp>.stride, index: 1)
            encoder.setBuffer(carryBuffer, offset: 0, index: 2)
            encoder.setBuffer(pickupAccount, offset: 0, index: 3)
            encoder.setBytes(&serial, length: MemoryLayout<UInt32>.stride, index: 4)
            encoder.setBytes(&values, length: MemoryLayout<PaintGPUParams>.stride, index: 5)
            let lanes = pickupPipeline.threadExecutionWidth
            encoder.dispatchThreads(MTLSize(width: Int(stamp.tipCount) * lanes, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 2 * lanes, height: 1, depth: 1))
            encoder.setComputePipelineState(stampPipeline)
            encoder.setBytes(&origin, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 2)
            encoder.setBytes(&values, length: MemoryLayout<PaintGPUParams>.stride, index: 3)
            encoder.setBuffer(carryBuffer, offset: 0, index: 4)
            encoder.setBuffer(pickupAccount, offset: 0, index: 5)
            encoder.setBytes(&serial, length: MemoryLayout<UInt32>.stride, index: 6)
            encoder.dispatchThreads(MTLSize(width: maxX - minX, height: maxY - minY, depth: 1),
                                    threadsPerThreadgroup: Self.threadgroupSize)
        }
    }

    /// The pickup accounting (read when the GPU is idle), px × cells: paint lifted from the canvas,
    /// carried paint laid back, carry emptied by new strokes, and what the tips still carry (net of
    /// the release their last stamp laid).
    var pickupTotals: (lifted: Float, laid: Float, emptied: Float, carried: Float) {
        let words = pickupAccount.contents().bindMemory(to: UInt32.self, capacity: 8)
        let account = (0..<4).map { Float(Double(Int64(bitPattern: UInt64(words[2 * $0 + 1]) << 32 | UInt64(words[2 * $0]))) / Self.accountScale) }
        let carry = carryBuffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: Self.maxCarryTips * 3)
        var carried: Float = 0
        // Net of each tip's last release (its share in carry[2].y: CarryRelease for a brush, the
        // knife's own for the knife, step 3.37).
        for i in 0..<Self.maxCarryTips { carried += carry[3 * i + 1].w * (1 - carry[3 * i + 2].y) }
        return (account[0], account[1], account[3], carried)
    }

    private func dispatch(_ encoder: any MTLComputeCommandEncoder) {
        encoder.dispatchThreads(MTLSize(width: size.width, height: size.height, depth: 1),
                                threadsPerThreadgroup: Self.threadgroupSize)
    }
}

/// The final picture of a paint material (step 3.28): the canvas weave and the paint on it as one
/// lit relief, opaque paint covering by its thickness, a sheen on wet paint; then the grain, hover
/// ring and dither as for paper.
final class PaintPresenter {
    /// Sheen intensity at full strength (LightParams.sheen 1), in linear light.
    static let sheenIntensity: Float = 0.25
    /// The weave's height in canvas px at full weave strength (thread profiles of a 6 px weave).
    static let weaveHeight: Float = 2

    let pipeline: any MTLRenderPipelineState
    let grain: any MTLTexture

    init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Paint"
        guard let vertexFunction = library.makeFunction(name: "presentVertex") else {
            throw PendaEngineError.shaderFunctionMissing("presentVertex")
        }
        guard let fragmentFunction = library.makeFunction(name: "paintFragment") else {
            throw PendaEngineError.shaderFunctionMissing("paintFragment")
        }
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let presenter = try PaperPresenter(device: device, library: library, pixelFormat: pixelFormat)
        grain = presenter.grain
    }

    func encode(into recorder: FrameRecorder, paint: PaintSimulation, uniforms: any MTLBuffer, offset: Int,
                pass: MTLRenderPassDescriptor) {
        recorder.render(.render, descriptor: pass) { encoder in
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(uniforms, offset: offset, index: 0)
            encoder.setFragmentBuffer(uniforms, offset: offset, index: 0)
            encoder.setFragmentTexture(paint.weave, index: 0)
            encoder.setFragmentTexture(paint.height, index: 1)
            encoder.setFragmentTexture(paint.colour, index: 2)
            encoder.setFragmentTexture(grain, index: 3)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }

    /// The liquids' uniforms with the canvas colour, the relief and sheen, and the cell size.
    static func uniforms(material: MaterialParams, inkSlots: [InkSlot], canvas: GridSize, paintSize: GridSize,
                         rect: (min: SIMD2<Float>, max: SIMD2<Float>), hover: InkPresenter.Hover) -> RenderUniforms {
        var values = InkPresenter.uniforms(material: material, inkSlots: inkSlots, canvas: canvas, dyeSize: paintSize,
                                           surfaceSize: paintSize, rect: rect, hover: hover)
        let paint = material.paint ?? MaterialParams.canvas.paint!
        values.medium = SIMD4(LinearColor.linearDisplayP3(hex: paint.canvasColourHex), 0)
        values.surface = SIMD4(weaveHeight * paint.weaveStrength, max(material.light.sheen, 0) * sheenIntensity,
                               paint.relief, paint.coverDepth)
        values.surfaceTexel = SIMD4(1 / Float(paintSize.width), 1 / Float(paintSize.height),
                                    1 / Float(canvas.width), 1 / Float(canvas.height))
        values.lightExtra.y = Float(paintSize.width) / Float(canvas.width)
        return values
    }
}

// MARK: - State (step 3.57)

/// The upload slot (`beginFrame` sets it every frame) is not state.
extension PaintSimulation: StateCarrier {
    private struct CPUState {
        var time: Double
        var stepCount: Int
        var strokeSerial: UInt32
        var colours: [SIMD4<Float>]
        var weaveVersion: PaintParams?
    }

    var cpuState: Any {
        CPUState(time: time, stepCount: stepCount, strokeSerial: strokeSerial, colours: colours,
                 weaveVersion: weaveVersion)
    }

    func restoreCPU(_ state: Any) {
        guard let s = state as? CPUState else { preconditionFailure("Not a paint state") }
        time = s.time
        stepCount = s.stepCount
        strokeSerial = s.strokeSerial
        colours = s.colours
        weaveVersion = s.weaveVersion
    }

    /// The weave is made again from the material (unchanged until the material changes, which
    /// clears the history); the brush tips are uploaded before every stamp.
    var immutableResources: [AnyObject] { [weave] }

    var transientResources: [AnyObject] { [weave, brushTipBuffer] }
}

// MARK: - File state (step 4.7)

extension PaintSimulation: FileStateCarrier {
    private struct FileState: Codable {
        var time: Double
        var stepCount: Int
        var strokeSerial: UInt32
        var colours: [SIMD4<Float>]
    }

    func fileState(_ state: Any, places: StatePlaces) throws -> Data {
        guard let s = state as? CPUState else { throw ArtworkStateError.notAState }
        return try JSONEncoder().encode(FileState(time: s.time, stepCount: s.stepCount, strokeSerial: s.strokeSerial, colours: s.colours))
    }

    func prepare(forFile data: Data) throws {}

    /// The weave is made from the material, which the artwork sets before it opens: its version
    /// stays this simulation's own.
    func cpuState(fromFile data: Data, places: StatePlaces) throws -> Any {
        let s = try JSONDecoder().decode(FileState.self, from: data)
        return CPUState(time: s.time, stepCount: s.stepCount, strokeSerial: s.strokeSerial, colours: s.colours,
                        weaveVersion: weaveVersion)
    }
}
