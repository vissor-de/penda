import Metal

/// A grid or canvas size in texels.
public struct GridSize: Sendable, Equatable, CustomStringConvertible {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var shortSide: Int { min(width, height) }
    public var longSide: Int { max(width, height) }
    public var description: String { "\(width)×\(height)" }
}

/// Two textures used alternately: passes read `read` and write `write`, then swap.
struct PingPongTexture {
    private(set) var read: any MTLTexture
    private(set) var write: any MTLTexture

    mutating func swap() {
        (read, write) = (write, read)
    }
}

/// Every field of the liquid simulation, as private GPU textures.
///
/// Velocity is stored on a staggered (MAC) layout inside one RG16Float texture:
/// texel (i, j) holds the x velocity on the cell's left face and the y velocity on its top face.
/// Rows run top to bottom, so +y points down the screen. Velocity is in sim-grid texels per second.
struct FluidGrids {
    /// Default short side of the simulation grid (velocity, pressure, curl).
    static let simShortSide = 384
    /// Default short side of the dye grid (ink).
    static let dyeShortSide = 1536
    /// The canvas short side the default grids are sized for (the 3840 × 2160 canvas).
    static let referenceCanvasShortSide = 2160

    /// The grid short side for `canvas` with the cell size `base` has on the reference canvas
    /// (step 4.4): grids scale with the canvas, so a cell covers the same canvas px on every size.
    static func shortSide(_ base: Int, for canvas: GridSize) -> Int {
        guard canvas.shortSide != referenceCanvasShortSide else { return base }
        return max(Int((Double(base) * Double(canvas.shortSide) / Double(referenceCanvasShortSide)).rounded()), 1)
    }
    static func simShortSide(for canvas: GridSize) -> Int { shortSide(simShortSide, for: canvas) }
    static func dyeShortSide(for canvas: GridSize) -> Int { shortSide(dyeShortSide, for: canvas) }

    /// The multigrid coarsens until the short side is at most this (384 → ... → 12).
    static let multigridCoarsestShortSide = 12

    let simSize: GridSize
    let dyeSize: GridSize

    var velocity: PingPongTexture
    var pressure: PingPongTexture
    let divergence: any MTLTexture
    /// The multigrid pressure solve's levels below the finest: correction (x), right-hand side (b)
    /// and residual (r, unused on the coarsest), each half the size of the one above (rounded up),
    /// down to a short side of about 12. The finest level is pressure.read, divergence and `residual`.
    let multigrid: [MultigridLevel]
    /// The finest level's residual.
    let residual: any MTLTexture
    let curl: any MTLTexture
    /// The velocity that moves things: velocity plus drift, same staggered layout (see driftFlow).
    let flow: any MTLTexture
    /// The velocity before the viscosity solve: its right-hand side.
    let viscositySource: any MTLTexture
    var ink: PingPongTexture
    /// Surface height for ripples at half the sim grid: `read` is the current height, `write` the
    /// previous one (the wave step writes the next height over it, then swaps).
    var surface: PingPongTexture
    let surfaceSize: GridSize

    /// The grid that matches a canvas's aspect ratio with `shortSide` texels on its short side.
    static func size(canvas: GridSize, shortSide: Int) -> GridSize {
        let aspect = Double(canvas.width) / Double(canvas.height)
        if aspect >= 1 {
            return GridSize(width: Int((Double(shortSide) * aspect).rounded()), height: shortSide)
        } else {
            return GridSize(width: shortSide, height: Int((Double(shortSide) / aspect).rounded()))
        }
    }

    init(device: any MTLDevice, canvas: GridSize, simShortSide: Int? = nil, dyeShortSide: Int? = nil) throws {
        simSize = Self.size(canvas: canvas, shortSide: simShortSide ?? Self.simShortSide(for: canvas))
        dyeSize = Self.size(canvas: canvas, shortSide: dyeShortSide ?? Self.dyeShortSide(for: canvas))

        func texture(_ format: MTLPixelFormat, _ size: GridSize, _ label: String) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: size.width, height: size.height, mipmapped: false
            )
            descriptor.storageMode = .private
            descriptor.usage = [.shaderRead, .shaderWrite]
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw PendaEngineError.resourceAllocationFailed(label)
            }
            texture.label = label
            return texture
        }

        velocity = PingPongTexture(
            read: try texture(.rg16Float, simSize, "Velocity A"),
            write: try texture(.rg16Float, simSize, "Velocity B")
        )
        // 32-bit: the multigrid solve converges below what half floats can hold.
        pressure = PingPongTexture(
            read: try texture(.r32Float, simSize, "Pressure A"),
            write: try texture(.r32Float, simSize, "Pressure B")
        )
        divergence = try texture(.r32Float, simSize, "Divergence")
        residual = try texture(.r32Float, simSize, "Pressure Residual")
        var levels: [MultigridLevel] = []
        var size = simSize
        while min(size.width, size.height) > Self.multigridCoarsestShortSide {
            size = GridSize(width: (size.width + 1) / 2, height: (size.height + 1) / 2)
            let level = levels.count + 1
            levels.append(MultigridLevel(size: size,
                                         x: try texture(.r32Float, size, "Multigrid \(level) x"),
                                         b: try texture(.r32Float, size, "Multigrid \(level) b"),
                                         r: try texture(.r32Float, size, "Multigrid \(level) r")))
        }
        multigrid = levels
        curl = try texture(.r16Float, simSize, "Curl")
        flow = try texture(.rg16Float, simSize, "Flow")
        viscositySource = try texture(.rg16Float, simSize, "Viscosity Source")
        surfaceSize = GridSize(width: (simSize.width + 1) / 2, height: (simSize.height + 1) / 2)
        ink = PingPongTexture(
            read: try texture(.rgba16Float, dyeSize, "Ink A"),
            write: try texture(.rgba16Float, dyeSize, "Ink B")
        )
        surface = PingPongTexture(
            read: try texture(.r16Float, surfaceSize, "Surface Height A"),
            write: try texture(.r16Float, surfaceSize, "Surface Height B")
        )
    }

    /// Every texture, for clearing.
    var allTextures: [any MTLTexture] {
        [velocity.read, velocity.write, pressure.read, pressure.write, divergence, residual, curl, flow, ink.read, ink.write,
         surface.read, surface.write] + multigrid.flatMap { [$0.x, $0.b, $0.r] }
    }
}

/// One coarse level of the multigrid pressure solve.
struct MultigridLevel {
    let size: GridSize
    let x: any MTLTexture
    let b: any MTLTexture
    let r: any MTLTexture
}
