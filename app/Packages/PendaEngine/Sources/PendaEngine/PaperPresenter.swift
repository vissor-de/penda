import Foundation
import Metal

/// The final picture of a surface material (step 3.15): the paper lit by its tooth, the pigment
/// settled on it and in the water, wet areas darker with a small sheen, then the grain, hover ring
/// and dither as for the liquids. Used by the renderer and, offscreen, by tests.
///
/// The tooth's lighting depends only on the paper and the light, so it is made into `shade` once
/// (again when either changes), not every frame.
final class PaperPresenter {
    /// Relief of the paper in the light: slope per unit of paper height difference per texel.
    static let relief: Float = 3
    /// Sheen intensity at full strength (LightParams.sheen 1), in linear light.
    static let sheenIntensity: Float = 0.04
    /// Water surface slope per unit of water depth difference per texel.
    static let waterSlope: Float = 6

    /// The picture's pipelines (step 3.58), made as needed: with or without the pen's ink, the
    /// graphite and the resist lines (bits 0, 1, 2 of the key); key 7 reads them all.
    private var pipelines: [Int: any MTLRenderPipelineState] = [:]
    private let descriptor: MTLRenderPipelineDescriptor
    private let library: any MTLLibrary
    /// Always read every channel (for checking that leaving out the empty ones is exact).
    var allChannels = false
    /// The resist line's colour (linear rgb, 1), zero for clear gutta (step 4.3).
    var resistColour = SIMD4<Float>.zero
    private let shadePipeline: any MTLComputePipelineState
    let grain: any MTLTexture
    /// The tooth's lighting at the paper's resolution, made when the paper or light changes.
    private var shade: (any MTLTexture)?
    /// The paper version, relief and light the shade was made for.
    private var shadeKey: SIMD4<Float>?
    private let device: any MTLDevice

    init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Paper"
        guard let vertexFunction = library.makeFunction(name: "presentVertex") else {
            throw PendaEngineError.shaderFunctionMissing("presentVertex")
        }
        guard let fragmentFunction = library.makeFunction(name: "paperFragment") else {
            throw PendaEngineError.shaderFunctionMissing("paperFragment")
        }
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        let constants = MTLFunctionConstantValues()
        var on = true
        for index in 10...12 { constants.setConstantValue(&on, type: .bool, index: index) }
        // No free-colour channels (step C4b): those variants are made as needed.
        var off = false
        for index in 13...15 { constants.setConstantValue(&off, type: .bool, index: index) }
        descriptor.fragmentFunction = try library.makeFunction(name: "paperFragment", constantValues: constants)
        self.descriptor = descriptor
        self.library = library
        pipelines[7] = try device.makeRenderPipelineState(descriptor: descriptor)
        guard let shadeFunction = library.makeFunction(name: "paperShade") else {
            throw PendaEngineError.shaderFunctionMissing("paperShade")
        }
        shadePipeline = try device.makeComputePipelineState(function: shadeFunction)
        self.device = device

        let size = InkPresenter.grainSize
        let grainDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: size, height: size,
                                                                       mipmapped: false)
        grainDescriptor.usage = .shaderRead
        grainDescriptor.storageMode = .shared
        guard let grain = device.makeTexture(descriptor: grainDescriptor) else {
            throw PendaEngineError.resourceAllocationFailed("paper grain texture")
        }
        let values = InkPresenter.makeGrain(seed: 0x9E3779B9).map { Float16($0) }
        values.withUnsafeBytes { bytes in
            grain.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0,
                          withBytes: bytes.baseAddress!, bytesPerRow: size * MemoryLayout<Float16>.stride)
        }
        grain.label = "Paper Grain"
        self.grain = grain
    }

    /// Draws the surface into `pass`; first makes the tooth's lighting if the paper or light changed.
    /// `light` must be the one in `uniforms`.
    func encode(into recorder: FrameRecorder, surface: SurfaceSimulation, uniforms: any MTLBuffer, offset: Int,
                light: LightParams, pass: MTLRenderPassDescriptor, inks: InkView = .all) {
        let relief = Self.relief * (surface.material.paper?.toothStrength ?? 0)
        let key = SIMD4(Float(surface.paperVersion), relief, light.directionDegrees + 1000 * light.elevationDegrees,
                        Float(surface.size.width))
        if shade == nil || shadeKey != key {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: surface.size.width,
                                                                      height: surface.size.height, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            if shade?.width != surface.size.width || shade?.height != surface.size.height {
                shade = device.makeTexture(descriptor: descriptor)
                shade?.label = "Paper Shade"
            }
            if let shade {
                shadeKey = key
                recorder.compute(.inkThickness) { encoder in
                    encoder.setComputePipelineState(shadePipeline)
                    encoder.setTexture(surface.paper, index: 0)
                    encoder.setTexture(shade, index: 1)
                    encoder.setTexture(surface.fibres, index: 2)
                    encoder.setBuffer(uniforms, offset: offset, index: 0)
                    encoder.dispatchThreads(MTLSize(width: shade.width, height: shade.height, depth: 1),
                                            threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
                }
            }
        }
        // The slots (step C4b): general slots, the locked paint and the folded absorbance only when
        // a free colour needs them, so the picture is drawn exactly as before until then.
        let slots = surface.slots
        var (slotValues, general) = slots.slotValues(inks)
        precondition(slotValues.count == 25, "PaperSlots holds 25 float4s")
        let colourBits = (general ? 8 : 0) | (slots.locked != nil ? 16 : 0) | (slots.folded != nil ? 32 : 0)
        let channels = (allChannels ? 7 : (surface.hasPen ? 1 : 0) | (surface.hasGraphite ? 2 : 0) | (surface.hasResist ? 4 : 0))
            | colourBits
        let pipeline = pipeline(channels)
        recorder.render(.render, descriptor: pass) { encoder in
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(uniforms, offset: offset, index: 0)
            encoder.setFragmentBuffer(uniforms, offset: offset, index: 0)
            encoder.setFragmentTexture(shade ?? surface.paper, index: 0)
            encoder.setFragmentTexture(surface.water.read, index: 1)
            encoder.setFragmentTexture(surface.damp.read, index: 2)
            encoder.setFragmentTexture(surface.pigment.read, index: 3)
            encoder.setFragmentTexture(surface.deposit.read, index: 4)
            encoder.setFragmentTexture(grain, index: 5)
            encoder.setFragmentTexture(surface.resist, index: 6)
            encoder.setFragmentTexture(surface.pen.read, index: 7)
            encoder.setFragmentTexture(surface.graphite, index: 8)
            var resistColour = resistColour
            encoder.setFragmentBytes(&resistColour, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            encoder.setFragmentBytes(&slotValues, length: MemoryLayout<SIMD4<Float>>.stride * slotValues.count, index: 2)
            if let locked = slots.locked { encoder.setFragmentTexture(locked, index: 9) }
            if let folded = slots.folded { encoder.setFragmentTexture(folded, index: 10) }
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }

    /// Makes every variant now, so none is made mid-stroke (the renderer calls it once).
    func prepareVariants() {
        for key in 0..<8 { _ = pipeline(key) }
    }

    /// The picture's pipeline for `key` (bits: pen, graphite, resist; step C4b: general slots,
    /// locked paint, folded absorbance), made the first time; the one reading every channel if it
    /// cannot be made.
    private func pipeline(_ key: Int) -> any MTLRenderPipelineState {
        if let made = pipelines[key] { return made }
        let constants = MTLFunctionConstantValues()
        for bit in 0..<6 {
            var on = key & (1 << bit) != 0
            constants.setConstantValue(&on, type: .bool, index: 10 + bit)
        }
        do {
            let variant = descriptor.copy() as! MTLRenderPipelineDescriptor
            variant.fragmentFunction = try library.makeFunction(name: "paperFragment", constantValues: constants)
            let made = try device.makeRenderPipelineState(descriptor: variant)
            pipelines[key] = made
            return made
        } catch {
            EngineLog.logger.error("Paper picture variant \(key, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return pipelines[7]!
        }
    }

    /// The liquids' uniforms with the paper's colour, relief, sheen and texel size.
    static func uniforms(material: MaterialParams, inkSlots: [InkSlot], canvas: GridSize, surfaceSize: GridSize,
                         rect: (min: SIMD2<Float>, max: SIMD2<Float>), hover: InkPresenter.Hover) -> RenderUniforms {
        var values = InkPresenter.uniforms(material: material, inkSlots: inkSlots, canvas: canvas, dyeSize: surfaceSize,
                                           surfaceSize: surfaceSize, rect: rect, hover: hover)
        let paper = material.paper ?? MaterialParams.watercolourPaper.paper!
        values.medium = SIMD4(LinearColor.linearDisplayP3(hex: paper.paperColourHex), 0)
        values.surface = SIMD4(relief * paper.toothStrength, max(material.light.sheen, 0) * sheenIntensity, waterSlope, 1)
        values.surfaceTexel = SIMD4(1 / Float(surfaceSize.width), 1 / Float(surfaceSize.height),
                                    1 / Float(canvas.width), 1 / Float(canvas.height))
        return values
    }
}
