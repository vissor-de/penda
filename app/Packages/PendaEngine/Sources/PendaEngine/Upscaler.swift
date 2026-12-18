import Metal

/// Balanced and Efficient (step 3.60) draw the final picture at a share of the target's
/// resolution, into a picture of their own, then scale it up smoothly (bilinear) into the target.
final class Upscaler {
    private let device: any MTLDevice
    private let pipeline: any MTLRenderPipelineState
    private let pixelFormat: MTLPixelFormat
    /// The reduced picture, kept while its size stays the same.
    private var picture: (any MTLTexture)?

    init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
        guard let vertex = library.makeFunction(name: "upscaleVertex") else {
            throw PendaEngineError.shaderFunctionMissing("upscaleVertex")
        }
        guard let fragment = library.makeFunction(name: "upscaleFragment") else {
            throw PendaEngineError.shaderFunctionMissing("upscaleFragment")
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Upscale"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        self.device = device
        self.pixelFormat = pixelFormat
    }

    /// The size the picture is drawn at for a `width` × `height` target at `scale`.
    static func size(width: Int, height: Int, scale: Double) -> (width: Int, height: Int) {
        (max(Int((Double(width) * scale).rounded()), 1), max(Int((Double(height) * scale).rounded()), 1))
    }

    /// A pass that draws into the reduced picture for a `width` × `height` target at `scale`,
    /// cleared to `clear`. Nil if the picture cannot be made.
    func reducedPass(width: Int, height: Int, scale: Double, clear: MTLClearColor) -> MTLRenderPassDescriptor? {
        let size = Self.size(width: width, height: height, scale: scale)
        if picture?.width != size.width || picture?.height != size.height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: size.width,
                                                                      height: size.height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            picture = device.makeTexture(descriptor: descriptor)
            picture?.label = "Reduced Picture"
        }
        guard let picture else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = picture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = clear
        return pass
    }

    /// Scales the reduced picture up into `pass`'s target.
    func encode(into recorder: FrameRecorder, pass: MTLRenderPassDescriptor) {
        guard let picture, let upscale = pass.copy() as? MTLRenderPassDescriptor else { return }
        // Every pixel is drawn: the target's old contents need not load (a copy: the view reuses its pass).
        upscale.colorAttachments[0].loadAction = .dontCare
        recorder.render(.render, descriptor: upscale) { encoder in
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(picture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }
}
