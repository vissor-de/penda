import Foundation
import Metal

/// The final picture: the background, the inks and their lighting, the hover ring and dither,
/// drawn from the ink field into a render target. Used by the renderer and, offscreen, by tests.
final class InkPresenter {
    /// Height per unit of ink thickness, in dye texels, for the shading normal: a typical ink edge
    /// (thickness 1 over about 10 texels) tilts by about 50°, a soft cloud by a few degrees.
    static let heightScale: Float = 12
    /// Surface tilt per unit of ripple height per surface cell: a landing drop's dip (height 0.5 over
    /// about 9 cells) tilts its rim by about 25°.
    static let surfaceSlopeScale: Float = 10
    /// Refraction offset at full strength, in canvas px per unit of tilt.
    static let refractionPixels: Float = 6
    /// Sheen intensity at full strength, in linear light.
    static let sheenIntensity: Float = 0.08
    /// Blinn-Phong exponent of the sheen: a broad lobe.
    static let sheenExponent: Float = 24
    /// Side of the grain texture, tiled over the picture.
    static let grainSize = 128

    let pipeline: any MTLRenderPipelineState
    /// Free colour in liquids (step C5b): every slot absorbs and scatters by its own values. Made on
    /// first use.
    private var generalPipeline: (any MTLRenderPipelineState)?
    private var generalThicknessPipeline: (any MTLComputePipelineState)?
    /// Carried colour's draw (step D1), made the first time a liquid carries colour.
    private var carriedPipeline: (any MTLRenderPipelineState)?
    private let library: any MTLLibrary
    private let pixelFormat: MTLPixelFormat
    /// Oil on water seen from above (step 3.41): its own fragment, with no side-view lighting.
    let oilPipeline: any MTLRenderPipelineState
    /// Marbling seen from above (step 3.43): its paint over the 3.42 tray.
    let marblingPipeline: any MTLRenderPipelineState
    /// The oil lens height (step 3.42): a four-level pyramid of the oil fraction and the height
    /// made from it, at 1/4 of the dye grid (see oilLensHeight in Present.metal). Made on first use.
    private let lensBase: any MTLComputePipelineState
    /// Carried oil's draw and lens base (step C5d), made the first time oil carries colour.
    private var carriedOilPipelines: (draw: any MTLRenderPipelineState, lensBase: any MTLComputePipelineState)?
    private let lensDown: any MTLComputePipelineState
    private let lensHeightPipeline: any MTLComputePipelineState
    private var lensLevels: [any MTLTexture] = []
    private(set) var lensHeight: (any MTLTexture)?
    private let device: any MTLDevice
    /// Lens relief: canvas px of height per unit of lens height, for the surface tilt.
    static let lensRelief: Float = 40
    /// Refraction offset at refraction 1, canvas px per unit of tilt (as for ripples).
    static let lensRefractionPixels: Float = 6
    /// Light gathered under a lens per unit of height.
    static let lensGlow: Float = 0.25
    /// Thickness at a lens's edge, as a share of its full thickness.
    static let lensFilm: Float = 0.08
    /// Tray mottling (relative brightness), the overhead reflection (linear light) and the water's tint.
    static let trayMottling: Float = 0.06
    static let trayReflection: Float = 0.035
    static let waterTint: Float = 0.6
    private let thicknessPipeline: any MTLComputePipelineState
    /// Ink thickness at dye resolution, written once per frame.
    let thickness: any MTLTexture
    /// Zero-mean grain, made once.
    let grain: any MTLTexture

    init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat, dyeSize: GridSize) throws {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Present"
        guard let vertexFunction = library.makeFunction(name: "presentVertex") else {
            throw PendaEngineError.shaderFunctionMissing("presentVertex")
        }
        // The palette path (step C5b): the general slots compiled out.
        let fragmentFunction = try Self.presentFunction(library: library, general: false)
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        self.library = library
        self.pixelFormat = pixelFormat
        descriptor.label = "Present Oil"
        descriptor.fragmentFunction = try Self.oilFunction("oilFragment", carried: false, library: library)
        oilPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        guard let marblingFunction = library.makeFunction(name: "marblingFragment") else {
            throw PendaEngineError.shaderFunctionMissing("marblingFragment")
        }
        descriptor.label = "Present Marbling"
        descriptor.fragmentFunction = marblingFunction
        marblingPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        func kernel(_ name: String) throws -> any MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw PendaEngineError.shaderFunctionMissing(name) }
            return try device.makeComputePipelineState(function: function)
        }
        lensBase = try device.makeComputePipelineState(function: Self.oilFunction("oilLensBase", carried: false, library: library))
        lensDown = try kernel("oilLensDown")
        lensHeightPipeline = try kernel("oilLensHeight")
        self.device = device

        guard let thicknessFunction = library.makeFunction(name: "inkThickness") else {
            throw PendaEngineError.shaderFunctionMissing("inkThickness")
        }
        thicknessPipeline = try device.makeComputePipelineState(function: thicknessFunction)

        let thicknessDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float, width: dyeSize.width, height: dyeSize.height, mipmapped: false)
        thicknessDescriptor.usage = [.shaderRead, .shaderWrite]
        thicknessDescriptor.storageMode = .private
        guard let thickness = device.makeTexture(descriptor: thicknessDescriptor) else {
            throw PendaEngineError.resourceAllocationFailed("ink thickness field")
        }
        thickness.label = "Ink Thickness"
        self.thickness = thickness

        let size = Self.grainSize
        let grainDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float, width: size, height: size, mipmapped: false)
        grainDescriptor.usage = .shaderRead
        grainDescriptor.storageMode = .shared
        guard let grain = device.makeTexture(descriptor: grainDescriptor) else {
            throw PendaEngineError.resourceAllocationFailed("grain texture")
        }
        let values = Self.makeGrain(seed: 0x9E3779B9).map { Float16($0) }
        values.withUnsafeBytes { bytes in
            grain.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0,
                          withBytes: bytes.baseAddress!, bytesPerRow: size * MemoryLayout<Float16>.stride)
        }
        grain.label = "Grain"
        self.grain = grain
    }

    /// Writes the thickness field from `ink`, then draws the picture into `pass`.
    /// The thickness pass only runs when shading, self shadow or edge glow is on.
    /// With `oil`, draws oil on water seen from above instead (step 3.41).
    /// Marbling's final pass (step 3.43): the live picture of `marbling` over the tray.
    func encodeMarbling(into recorder: FrameRecorder, marbling: MarblingSimulation, uniforms: any MTLBuffer, offset: Int,
                        pass: MTLRenderPassDescriptor, look: MarblingRender? = nil, table: [SIMD4<Float>]? = nil) {
        // The colour table (step C3): the bath's own, or one made for this picture (a separation).
        marbling.uploadTable()
        let tableBuffer = table.flatMap { colours in
            colours.withUnsafeBytes { marbling.tableBuffer.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count,
                                                                             options: .storageModeShared) }
        } ?? marbling.tableBuffer
        recorder.render(.render, descriptor: pass) { encoder in
            var look = look ?? marbling.render()
            encoder.setRenderPipelineState(marblingPipeline)
            encoder.setVertexBuffer(uniforms, offset: offset, index: 0)
            encoder.setFragmentBuffer(uniforms, offset: offset, index: 0)
            encoder.setFragmentBytes(&look, length: MemoryLayout<MarblingRender>.stride, index: 1)
            encoder.setFragmentBuffer(tableBuffer, offset: 0, index: 2)
            encoder.setFragmentTexture(marbling.live, index: 0)
            encoder.setFragmentTexture(grain, index: 2)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }

    private static func presentFunction(library: any MTLLibrary, general: Bool, carried: Bool = false) throws -> any MTLFunction {
        let constants = MTLFunctionConstantValues()
        var on = general
        constants.setConstantValue(&on, type: .bool, index: 16)
        var carriedOn = carried
        constants.setConstantValue(&carriedOn, type: .bool, index: 17)
        return try library.makeFunction(name: "presentFragment", constantValues: constants)
    }

    /// The general path's pipelines (step C5b), made the first time a free colour needs them; nil
    /// (and logged) if they cannot be made, and the palette path draws instead.
    private func generalPipelines() -> (draw: any MTLRenderPipelineState, thickness: any MTLComputePipelineState)? {
        if let generalPipeline, let generalThicknessPipeline { return (generalPipeline, generalThicknessPipeline) }
        do {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = "Present General"
            descriptor.vertexFunction = library.makeFunction(name: "presentVertex")
            descriptor.fragmentFunction = try Self.presentFunction(library: library, general: true)
            descriptor.colorAttachments[0].pixelFormat = pixelFormat
            let draw = try device.makeRenderPipelineState(descriptor: descriptor)
            guard let function = library.makeFunction(name: "inkThicknessGeneral") else {
                throw PendaEngineError.shaderFunctionMissing("inkThicknessGeneral")
            }
            let thickness = try device.makeComputePipelineState(function: function)
            generalPipeline = draw
            generalThicknessPipeline = thickness
            return (draw, thickness)
        } catch {
            EngineLog.logger.error("The liquids' general present path could not be made: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// An oil function with carried oil's constant (OilColourCarried in Present.metal, step C5d).
    private static func oilFunction(_ name: String, carried: Bool, library: any MTLLibrary) throws -> any MTLFunction {
        let constants = MTLFunctionConstantValues()
        var on = carried
        constants.setConstantValue(&on, type: .bool, index: 18)
        return try library.makeFunction(name: name, constantValues: constants)
    }

    /// Carried oil's draw and lens base (step C5d); nil (and logged) if they cannot be made.
    private func carriedOil() -> (draw: any MTLRenderPipelineState, lensBase: any MTLComputePipelineState)? {
        if let carriedOilPipelines { return carriedOilPipelines }
        do {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = "Present Oil Carried"
            descriptor.vertexFunction = library.makeFunction(name: "presentVertex")
            descriptor.fragmentFunction = try Self.oilFunction("oilFragment", carried: true, library: library)
            descriptor.colorAttachments[0].pixelFormat = pixelFormat
            let draw = try device.makeRenderPipelineState(descriptor: descriptor)
            let base = try device.makeComputePipelineState(function: Self.oilFunction("oilLensBase", carried: true, library: library))
            carriedOilPipelines = (draw, base)
            return (draw, base)
        } catch {
            EngineLog.logger.error("Carried oil's present path could not be made: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Carried colour's draw and thickness pipelines (step D1); nil (and logged) if they cannot be
    /// made.
    private func carriedPipelines() -> (draw: any MTLRenderPipelineState, thickness: any MTLComputePipelineState)? {
        guard let general = generalPipelines() else { return nil }
        if let carriedPipeline { return (carriedPipeline, general.thickness) }
        do {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = "Present Carried"
            descriptor.vertexFunction = library.makeFunction(name: "presentVertex")
            descriptor.fragmentFunction = try Self.presentFunction(library: library, general: false, carried: true)
            descriptor.colorAttachments[0].pixelFormat = pixelFormat
            let draw = try device.makeRenderPipelineState(descriptor: descriptor)
            carriedPipeline = draw
            return (draw, general.thickness)
        } catch {
            EngineLog.logger.error("The liquids' carried present path could not be made: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The thickness weights of a carried field: its absorbance's mean.
    static let carriedThicknessWeights = SIMD4<Float>(1.0 / 3, 1.0 / 3, 1.0 / 3, 0)

    /// `liquid`: a liquid's slots when a free colour needs the general path (step C5b); nil draws
    /// the palette path, exactly as before. With `scatterField` the ink carries colour (step D1):
    /// rgb is the total absorbance, and `liquid`'s first scatter is the scatter field's ink.
    func encode(into recorder: FrameRecorder, ink: any MTLTexture, surface: any MTLTexture, uniforms: any MTLBuffer,
                offset: Int, light: LightParams, pass: MTLRenderPassDescriptor, oil: OilRender? = nil,
                oilCarried: Bool = false, liquid: LiquidSlots? = nil, scatterField: (any MTLTexture)? = nil) {
        if let oil {
            // Carried oil (step C5d): rgb is Σ K φ, a is φ.
            let carried = oilCarried ? carriedOil() : nil
            recorder.compute(.inkThickness) { encoder in
                encodeLens(ink: ink, base: carried?.lensBase ?? lensBase, encoder: encoder)
            }
            guard let lensHeight else { return }
            recorder.render(.render, descriptor: pass) { encoder in
                var oil = oil
                encoder.setRenderPipelineState(carried?.draw ?? oilPipeline)
                encoder.setVertexBuffer(uniforms, offset: offset, index: 0)
                encoder.setFragmentBuffer(uniforms, offset: offset, index: 0)
                encoder.setFragmentBytes(&oil, length: MemoryLayout<OilRender>.stride, index: 1)
                encoder.setFragmentTexture(ink, index: 0)
                encoder.setFragmentTexture(grain, index: 2)
                encoder.setFragmentTexture(lensHeight, index: 4)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            return
        }
        let carried = scatterField != nil
        let general = liquid.flatMap { slots in (carried ? carriedPipelines() : generalPipelines()).map { (slots, $0) } }
        if light.shading > 0 || light.selfShadow > 0 || light.edgeGlow > 0 {
            recorder.compute(.inkThickness) { encoder in
                if let (slots, pipelines) = general {
                    var weights = carried ? Self.carriedThicknessWeights : slots.thicknessWeights
                    encoder.setComputePipelineState(pipelines.thickness)
                    encoder.setTexture(ink, index: 0)
                    encoder.setTexture(thickness, index: 1)
                    encoder.setBytes(&weights, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
                    encoder.dispatchThreads(MTLSize(width: thickness.width, height: thickness.height, depth: 1),
                                            threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
                } else {
                    encodeThickness(ink: ink, uniforms: uniforms, offset: offset, encoder: encoder)
                }
            }
        }
        recorder.render(.render, descriptor: pass) { encoder in
            encodeDraw(ink: ink, surface: surface, uniforms: uniforms, offset: offset, encoder: encoder,
                       general: general.map { ($0.1.draw, $0.0) }, scatterField: general == nil ? nil : scatterField)
        }
    }

    func encodeThickness(ink: any MTLTexture, uniforms: any MTLBuffer, offset: Int,
                         encoder: any MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(thicknessPipeline)
        encoder.setTexture(ink, index: 0)
        encoder.setTexture(thickness, index: 1)
        encoder.setBuffer(uniforms, offset: offset, index: 0)
        encoder.dispatchThreads(MTLSize(width: thickness.width, height: thickness.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
    }

    func encodeDraw(ink: any MTLTexture, surface: any MTLTexture, uniforms: any MTLBuffer, offset: Int,
                    encoder: any MTLRenderCommandEncoder,
                    general: (pipeline: any MTLRenderPipelineState, slots: LiquidSlots)? = nil,
                    scatterField: (any MTLTexture)? = nil) {
        var slots = general?.slots ?? LiquidSlots()
        encoder.setRenderPipelineState(general?.pipeline ?? pipeline)
        encoder.setVertexBuffer(uniforms, offset: offset, index: 0)
        encoder.setFragmentBuffer(uniforms, offset: offset, index: 0)
        encoder.setFragmentBytes(&slots, length: MemoryLayout<LiquidSlots>.stride, index: 1)
        encoder.setFragmentTexture(ink, index: 0)
        encoder.setFragmentTexture(thickness, index: 1)
        encoder.setFragmentTexture(grain, index: 2)
        encoder.setFragmentTexture(surface, index: 3)
        // Read only by carried colour's draw (step D1).
        encoder.setFragmentTexture(scatterField ?? ink, index: 4)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    /// The lens height from the oil in `ink`: the pyramid's base at 1/4 of the dye grid, three
    /// levels each half the last, and the height from all four.
    func encodeLens(ink: any MTLTexture, base: (any MTLComputePipelineState)? = nil, encoder: any MTLComputeCommandEncoder) {
        if lensLevels.isEmpty || lensLevels[0].width != (ink.width + 3) / 4 {
            var width = (ink.width + 3) / 4, height = (ink.height + 3) / 4
            lensLevels = []
            for level in 0..<4 {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: width, height: height, mipmapped: false)
                descriptor.usage = [.shaderRead, .shaderWrite]
                descriptor.storageMode = .private
                guard let texture = device.makeTexture(descriptor: descriptor) else { return }
                texture.label = "Oil Lens \(level)"
                lensLevels.append(texture)
                width = (width + 1) / 2
                height = (height + 1) / 2
            }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: lensLevels[0].width,
                                                                      height: lensLevels[0].height, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            lensHeight = device.makeTexture(descriptor: descriptor)
            lensHeight?.label = "Oil Lens Height"
        }
        guard let lensHeight else { return }
        func dispatch(_ texture: any MTLTexture) {
            encoder.dispatchThreads(MTLSize(width: texture.width, height: texture.height, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        }
        encoder.setComputePipelineState(base ?? lensBase)
        encoder.setTexture(ink, index: 0)
        encoder.setTexture(lensLevels[0], index: 1)
        dispatch(lensLevels[0])
        encoder.setComputePipelineState(lensDown)
        for level in 1..<4 {
            encoder.setTexture(lensLevels[level - 1], index: 0)
            encoder.setTexture(lensLevels[level], index: 1)
            dispatch(lensLevels[level])
        }
        encoder.setComputePipelineState(lensHeightPipeline)
        for (index, level) in lensLevels.enumerated() {
            encoder.setTexture(level, index: index)
        }
        encoder.setTexture(lensHeight, index: 4)
        dispatch(lensHeight)
    }

    /// Carried oil's absorbance of an oil (step C5d): −ln of its colour, held at 1e-5 so its tint,
    /// exp(−K), is its colour; the lens's absorbance holds it at the slot path's 0.02 (oilFragment).
    static func oilAbsorbance(_ ink: InkSlot) -> SIMD3<Float> {
        let colour = LinearColor.linearDisplayP3(hex: ink.colorHex)
        return SIMD3(-Foundation.log(max(colour.x, oilColourFloor)), -Foundation.log(max(colour.y, oilColourFloor)),
                     -Foundation.log(max(colour.z, oilColourFloor)))
    }

    /// The least colour channel carried oil keeps (step C5d).
    static let oilColourFloor: Float = 1e-5

    /// How a top-view material's oil is drawn, from its oils' colours; nil when it has no oil.
    static func oilRender(material: MaterialParams, inkSlots: [InkSlot], canvasShortSide: Int = 2160) -> OilRender? {
        guard let oil = material.oil, inkSlots.count == 4 else { return nil }
        let colours = inkSlots.map { SIMD4<Float>(LinearColor.linearDisplayP3(hex: $0.colorHex), 0) }
        let absorbances = colours.map { colour in
            SIMD4<Float>(-Foundation.log(max(colour.x, 0.02)), -Foundation.log(max(colour.y, 0.02)),
                         -Foundation.log(max(colour.z, 0.02)), 0)
        }
        return OilRender(colour: (colours[0], colours[1], colours[2], colours[3]),
                         absorbance: (absorbances[0], absorbances[1], absorbances[2], absorbances[3]),
                         look: SIMD4(oil.lensDepth, oil.lensBody, oil.rimBrightness, oil.edgeDarkening),
                         lens: SIMD4(material.refraction * lensRefractionPixels, lensRelief, lensGlow, lensFilm),
                         tray: SIMD4(trayMottling, trayReflection, waterTint, 1 / Float(canvasShortSide)),
                         ol1: SIMD4(OilLook.ol1 ? 1 : 0, OilLook.darkBand ? 1 : 0, 0, 0))
    }

    /// The hover ring as the shader draws it: centre and radius in canvas pixels and opacity (ring),
    /// half line width and one screen pixel in canvas pixels (lineWidth), display-encoded colour.
    /// The default draws no ring.
    struct Hover {
        var ring: SIMD4<Float> = .zero
        var lineWidth: SIMD2<Float> = .zero
        var color: SIMD3<Float> = .zero
    }

    /// An absorbing ink's absorption per channel: density 1 shows the ink's own colour over white.
    /// Zero for a scattering ink.
    static func absorption(_ slot: InkSlot) -> SIMD4<Float> {
        guard case .absorb = slot.mode else { return .zero }
        let colour = LinearColor.linearDisplayP3(hex: slot.colorHex)
        let k = SIMD3<Float>(-Foundation.log(max(colour.x, 0.02)), -Foundation.log(max(colour.y, 0.02)),
                             -Foundation.log(max(colour.z, 0.02)))
        return SIMD4(k, 0)
    }

    /// The masstone's absorbance per channel: the limit the slot's absorbance bends toward on paper
    /// (step 3.21). Zero: none.
    static func saturation(_ slot: InkSlot) -> SIMD4<Float> {
        guard case .absorb = slot.mode, let masstone = slot.masstoneHex else { return .zero }
        let colour = LinearColor.linearDisplayP3(hex: masstone)
        return SIMD4(-Foundation.log(max(colour.x, 1e-4)), -Foundation.log(max(colour.y, 1e-4)),
                     -Foundation.log(max(colour.z, 1e-4)), 0)
    }

    /// A slot's scatter: its colour, and its strength (0 for an absorbing ink).
    static func scatter(_ slot: InkSlot) -> SIMD4<Float> {
        var scatter = SIMD4<Float>(LinearColor.linearDisplayP3(hex: slot.colorHex), 0)
        if case let .scatter(strength) = slot.mode {
            scatter.w = strength
        }
        return scatter
    }

    /// The general path's slots (step C5b) for `inkSlots`: each slot's own absorption and scatter.
    static func liquidSlots(_ inkSlots: [InkSlot]) -> LiquidSlots {
        let absorptions = inkSlots.map(Self.absorption)
        let scatters = inkSlots.map(Self.scatter).map { scatter in
            scatter.w > 0 ? scatter : SIMD4<Float>.zero
        }
        return LiquidSlots(absorption: (absorptions[0], absorptions[1], absorptions[2], absorptions[3]),
                           scatter: (scatters[0], scatters[1], scatters[2], scatters[3]))
    }

    /// Uniforms of one frame. The light direction is turned into a vector here, once per frame.
    static func uniforms(material: MaterialParams, inkSlots: [InkSlot], canvas: GridSize, dyeSize: GridSize,
                         surfaceSize: GridSize, rect: (min: SIMD2<Float>, max: SIMD2<Float>),
                         hover: Hover) -> RenderUniforms {
        let medium = LinearColor.linearDisplayP3(srgb: material.mediumColor)

        let absorptions = inkSlots.prefix(3).map(Self.absorption)
        let saturations = inkSlots.prefix(3).map(Self.saturation)
        let scatter = Self.scatter(inkSlots[3])

        let light = material.light
        let angle = light.directionDegrees * .pi / 180
        let elevation = light.elevationDegrees * .pi / 180
        let meanAbsorption = absorptions.map { ($0.x + $0.y + $0.z) / 3 }

        // The surface is on when ripples are and they show (refraction or sheen).
        let sheen = max(light.sheen, 0)
        let surfaceOn = material.rippleStrength > 0 && (material.refraction > 0 || sheen > 0)
        let toLight = SIMD3<Float>(cos(angle) * cos(elevation), sin(angle) * cos(elevation), sin(elevation))
        let sum = toLight + SIMD3(0, 0, 1)
        let halfVector = sum / (sum * sum).sum().squareRoot()

        return RenderUniforms(
            absorption0: absorptions[0],
            absorption1: absorptions[1],
            absorption2: absorptions[2],
            scatter: scatter,
            medium: SIMD4(medium, material.backgroundGradient),
            rectMin: rect.min,
            rectMax: rect.max,
            hover: hover.ring,
            hoverStyle: SIMD4(lowHalf: hover.lineWidth, highHalf: SIMD2(Float(canvas.width), Float(canvas.height))),
            hoverColor: SIMD4(hover.color, 0),
            lightDirection: SIMD4(cos(angle), sin(angle), cos(elevation), sin(elevation)),
            lightAmounts: SIMD4(light.shading, light.selfShadow, light.edgeGlow, light.grain)
                .clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 1)),
            lightExtra: SIMD4(light.softStudioLight ? 1 : 0, Self.heightScale,
                              1 / Float(dyeSize.width), 1 / Float(dyeSize.height)),
            thicknessWeights: SIMD4(meanAbsorption[0], meanAbsorption[1], meanAbsorption[2], 0),
            surface: SIMD4(max(material.refraction, 0) * Self.refractionPixels, sheen * Self.sheenIntensity,
                           Self.surfaceSlopeScale, surfaceOn ? 1 : 0),
            surfaceTexel: SIMD4(1 / Float(surfaceSize.width), 1 / Float(surfaceSize.height),
                                1 / Float(canvas.width), 1 / Float(canvas.height)),
            surfaceLight: SIMD4(halfVector, Foundation.pow(halfVector.z, Self.sheenExponent)),
            saturation0: saturations[0],
            saturation1: saturations[1],
            saturation2: saturations[2]
        )
    }

    /// Blue-noise style grain, `grainSize` square, tiling: seeded white noise with its low
    /// frequencies removed twice (minus a wrapped 3×3 box blur), then shifted to zero mean and
    /// scaled to a peak of 1.
    static func makeGrain(seed: UInt64) -> [Float] {
        let size = grainSize
        var random = SeededRandom(seed: seed)
        var values = (0..<(size * size)).map { _ in random.nextFloat(in: -1...1) }
        for _ in 0..<2 {
            var blurred = [Float](repeating: 0, count: values.count)
            for y in 0..<size {
                for x in 0..<size {
                    var sum: Float = 0
                    for dy in -1...1 {
                        for dx in -1...1 {
                            sum += values[((y + dy + size) % size) * size + (x + dx + size) % size]
                        }
                    }
                    blurred[y * size + x] = sum / 9
                }
            }
            values = zip(values, blurred).map { $0 - $1 }
        }
        let mean = values.reduce(0, +) / Float(values.count)
        values = values.map { $0 - mean }
        let peak = values.map(abs).max() ?? 1
        return values.map { $0 / peak }
    }
}

/// Must match LiquidSlots in Present.metal (step C5b): per slot its absorption and its scatter
/// colour and strength.
struct LiquidSlots {
    var absorption: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
    var scatter: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)

    /// The thickness weights: each slot's mean absorption (zero for a scattering ink).
    var thicknessWeights: SIMD4<Float> {
        let mean = { (k: SIMD4<Float>) in (k.x + k.y + k.z) / 3 }
        return SIMD4(mean(absorption.0), mean(absorption.1), mean(absorption.2), mean(absorption.3))
    }
}
