import Foundation
import Metal
import simd

/// Marbling (ebru, step 3.43): paint films floating on thickened water, moved by drops, a stylus and
/// a comb. Not a fluid: each operation is an exact, area-keeping map of the plane (Jaffer's
/// mathematical marbling; the maps and their inverses are explained in Marbling.metal). The picture
/// is found per canvas px by running the operations backwards over a baked picture, so colours never
/// mix, every colour keeps its area and edges stay sharp however many operations there are.
///
/// Operations are kept in a list. Once it holds more than `bakeAbove` (step MK3; step 3.44 baked
/// as soon as any were finished), the oldest finished ones (up to `bakeEvery` at a time) are
/// composed into the base, a colour-index texture at twice the dye resolution over the canvas and a
/// margin (indices, never blended: a bake never blurs), and dropped from the list. So the live picture runs over the operations still moving, not over the
/// gel-git lines and stones already laid. The live picture (one colour index per canvas px, two at edges with
/// the second's coverage, for antialiasing) is computed only when something changed.
///
/// Each operation animates in: a drop spreads to its full size over `spreadTime` (a held dropper
/// keeps growing it), and the stylus and comb act along the path the contact has travelled so far.
public final class MarblingSimulation {
    /// The most finished operations composed into the base at a time.
    public static let bakeEvery = 64
    /// A bake starts only once the list holds more than this many operations (step MK3): each bake
    /// re-samples every edge onto the base's texels, so the fewer the better (step MK2 counted 166
    /// bakes over m0-stone's 220 drops).
    public static let bakeAbove = 64
    static let bakeLeast = 32
    /// A bake is spread over this many frames, a strip of rows each, so it never stalls a frame;
    /// until its last strip the live picture still reads the old base and every operation.
    static let bakeStrips = 24
    /// Most operations and path points one pass reads (the unbaked list).
    static let maxOperations = 512
    static let maxPoints = 65_536
    /// Upload regions in the ring: a frame uses up to two (a bake and the live picture), and up to
    /// three frames are in flight.
    static let regions = 8
    /// Path points are kept at least this far apart, canvas px.
    static let pointSpacing: Float = 1
    /// A path is simplified as it grows: a point is dropped while every point since the last kept
    /// one lies this close (canvas px) to the line that skips it, so a straight drag is one segment.
    static let simplification: Float = 0.25
    /// Segments per chunk: the GPU skips chunks whose box is farther than the nearest found.
    static let chunkSegments = 16
    /// The shift of a path is cut off where it falls below this, canvas px.
    static let cutoff: Float = 0.02

    enum Shape {
        /// `radius` is the full size, after any hold; the drop spreads to it.
        case drop(centre: SIMD2<Float>, radius: Float, colour: Int)
        case path(Path)
    }

    /// A stylus or comb path: its kept points with their running length; `tines` side by side, each
    /// shifting by `shift`. `since` holds the raw points after the last point but one, which the
    /// last point may still replace.
    struct Path {
        var points: [SIMD2<Float>]
        var lengths: [Float]
        var tines: Int
        var shift: Float
        /// The falloff length across each tine, canvas px.
        var falloff: Float
        /// The rake's tine spacing when the path began (step 4.2: the Comb panel changes only new
        /// pulls), canvas px.
        var spacing: Float
        /// Neighbouring tines shift the paint in opposite directions (step 4.3, a gel-git pull).
        var alternate = false
        var since: [SIMD2<Float>] = []
    }

    struct Operation {
        var shape: Shape
        var start: Double
        /// When the contact lifted; nil while it is down.
        var released: Double?
        /// How long the dropper has been held, seconds (drops only).
        var heldTime: Float = 0
        /// A drop's radius when the live picture was last brought up to date, canvas px.
        var shownRadius: Float = 0
        /// Step MK1: a drop still growing when another operation lands is cut there, so its later
        /// growth pushes that operation too (as a poured drop does). The part before the cut keeps
        /// the r² it had (`share`, canvas px²) where it was; the growth after it is a new operation
        /// after the newcomer, at the same centre, showing the r² beyond `floor` (what the parts
        /// before it show). Drop maps at one centre compose by adding their r², so the whole drop's
        /// area is exactly what it was. `origin`: when the drop itself began (its spread runs from
        /// there); `start` is when the part began.
        var share: Float?
        var floor: Float?
        var origin: Double?
    }

    public private(set) var material: MaterialParams
    var params: MarblingParams

    // MARK: Colour table (step C3)

    /// Paint colour indices the table holds: 1...255 (0 is the bath).
    public static let tableCapacity = 255
    /// Colours added since the last clear beyond the palette (sRGB 0xRRGGBB): the table is the
    /// palette's entries, then these. Index n is entry n - 1. Part of the undo state and the file.
    private(set) var extraColours: [UInt32] = []
    /// The free colour new drops take (`PaintColour.marblingPaint`); nil: the slot's palette colour.
    public var freeColour: UInt32?
    /// Step HM2: sources dropping a colour other than `freeColour` (a hand's own), by source.
    public var sourceColours: [ContactSource: UInt32] = [:]
    /// The full table cannot take another colour: noticed once per artwork.
    private var tableFullNoticed = false
    /// The table as drawn: 256 entries, linear Display P3, index 0 unused (the bath).
    let tableBuffer: any MTLBuffer
    private var tableUploaded: [UInt32]?

    /// The colour table in index order: entry n - 1 is index n.
    public var colourTable: [UInt32] { params.palette + extraColours }

    /// The table entry (0-based) for `hex`: its own if it has one (the first), else a new one; with
    /// the table full, the nearest in OKLab (and one notice an artwork).
    func entry(for hex: UInt32) -> Int {
        let table = colourTable
        if let found = table.firstIndex(of: hex) { return found }
        if table.count < Self.tableCapacity {
            extraColours.append(hex)
            return table.count
        }
        if !tableFullNoticed {
            tableFullNoticed = true
            EngineLog.logger.notice("Marbling colour table full (\(Self.tableCapacity, privacy: .public) colours): new colours take the nearest")
        }
        let lab = OKLab.lab(fromSRGBHex: hex)
        var best = 0, bestDistance = Float.infinity
        for (index, entry) in table.enumerated() where entry != MarblingParams.clear {
            let d = OKLab.lab(fromSRGBHex: entry) - lab
            let distance = simd_dot(d, d)
            if distance < bestDistance { best = index; bestDistance = distance }
        }
        return best
    }

    /// The colour a new drop takes: the free colour's entry, else palette colour `colour`.
    private func dropColour(_ colour: Int, source: ContactSource? = nil) -> Int {
        if let source, let own = sourceColours[source] { return entry(for: own) }
        let slot = clampColour(colour)
        // Step MK1: the clear ink chosen (its slot, with its swatch as the colour, as Create's Ink
        // items and keys 1 to 6 choose an ink) is the clear drop, water that opens rings. Before,
        // its swatch went into the table as a grey paint. A colour picked freely is never clear.
        if freeColour == MarblingParams.clearSwatch, params.palette.indices.contains(slot),
           params.palette[slot] == MarblingParams.clear {
            return slot
        }
        return freeColour.map(entry(for:)) ?? slot
    }

    /// The table as the presenter reads it: linear Display P3, index 0 unused (white).
    func colourTableLinear() -> [SIMD4<Float>] {
        var colours = [SIMD4<Float>](repeating: SIMD4(1, 1, 1, 1), count: Self.tableCapacity + 1)
        for (index, hex) in colourTable.prefix(Self.tableCapacity).enumerated() {
            colours[index + 1] = SIMD4(LinearColor.linearDisplayP3(hex: hex), 1)
        }
        return colours
    }

    /// Writes the table into `tableBuffer` when it changed.
    func uploadTable() {
        let table = colourTable
        guard table != tableUploaded else { return }
        tableUploaded = table
        let colours = colourTableLinear()
        colours.withUnsafeBytes { tableBuffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    }
    /// Seconds since the last clear.
    public private(set) var time: Double = 0
    /// Operations not yet baked, oldest first.
    private(set) var operations: [Operation] = []
    /// Every operation since the last clear, and the bakes made.
    public private(set) var operationCount = 0
    public private(set) var bakeCount = 0

    /// Contacts down on the surface, and the operation each drives (an index into `operations`
    /// counted from the first ever, so bakes do not move it).
    private var contacts: [UInt64: Int] = [:]
    private var bakedOperations = 0
    /// What the live picture owes, for each half of its px (a checkerboard, step 3.45): the whole
    /// picture (a clear, a new material, drops just settled), a box of it (canvas px), and the
    /// active drag's first segment changed since (every px nearer to it or a later one, or within
    /// two shifts of that, is redone). A large update is done half by half on alternate frames, so
    /// no frame carries it all; a small one is done at once.
    private struct Owed {
        var whole = false
        var box: (low: SIMD2<Float>, high: SIMD2<Float>)?
        var drag: Int?
        /// Owed to something moving (drops spreading, a drag): done with 2 antialiasing samples.
        var motion = false
        var isEmpty: Bool { !whole && box == nil && drag == nil }

        mutating func add(_ other: Owed) {
            whole = whole || other.whole
            if let b = other.box {
                box = box.map { (simd_min($0.low, b.low), simd_max($0.high, b.high)) } ?? b
            }
            if let d = other.drag {
                drag = min(drag ?? d, d)
            }
            motion = motion || other.motion
        }
    }
    /// Owed for each quarter of the px (q = (x & 1) + 2 (y & 1)). Halves of the checkerboard:
    /// (x + y) even is quarters 0 and 3, odd 1 and 2.
    private var owed = [Owed](repeating: Owed(whole: true), count: 4)
    private static let halves = [[0, 3], [1, 2]]
    /// Which half, and which quarter, the next split update does.
    private var parity = 0
    private var quarter = 0
    /// For each quarter: some of its px were last done with 2 antialiasing samples (while things
    /// moved).
    private var coarse = [Bool](repeating: false, count: 4)
    private var spreadLastTime = false
    /// How far px outside the spreading drops' boxes may have moved since they were last redone,
    /// canvas px (step MK1), and the most it may reach.
    private var stale: Float = 0
    static let staleLimit: Float = 1
    /// Antialiasing samples at an edge px (step MK1): 8 for a still picture, 4 while things move,
    /// over a 1.25 px footprint; and the base read smoothly (by its texels' bilinear weights,
    /// keeping every colour's area as nearest lookup does: Marbling.metal, neutralRead) rather than
    /// nearest. Variables only so a test can time the step-3.45 way.
    nonisolated(unsafe) static var stillSamples: UInt32 = 8
    nonisolated(unsafe) static var movingSamples: UInt32 = 4
    nonisolated(unsafe) static var combMovingSamples: UInt32 = 2
    /// A comb is being dragged (its path not yet released).
    private var combMoving: Bool {
        operations.contains { operation in
            guard operation.released == nil, case let .path(path) = operation.shape else { return false }
            return path.tines > 1
        }
    }
    nonisolated(unsafe) static var smoothBase = true
    /// Step MK3: edge px where the inverse map stretches the base sample it along the stretch
    /// (Marbling.metal, marblingResolve). A variable only so a test can time it.
    nonisolated(unsafe) static var stretchSampling = true
    /// Step MK3: where two colours meet, the base is read by a B-spline over 4×4 texels (bakes and
    /// still pictures; Marbling.metal, baseRead). A variable only so a test can compare.
    nonisolated(unsafe) static var splineBase = true
    /// Bake every finished operation, however short the list (tests and benches that measure the base).
    var bakesEverything = false
    /// Whether the live picture still owes an update (a still image should be taken after it).
    public var owesUpdate: Bool {
        owed.contains { !$0.isEmpty } || coarse.contains(true) || stylusTouched != nil || (Self.settleExactly && settleOwed)
    }

    private let device: any MTLDevice
    private let bake: any MTLComputePipelineState
    private let evaluate: any MTLComputePipelineState
    private let resolve: any MTLComputePipelineState
    private let clear: any MTLComputePipelineState
    /// Step PF1: a tool's drag frames (Marbling.metal, dragMarble). While a stylus or comb moves,
    /// a frame that redoes the whole picture undoes only the live path and reads the picture as
    /// the drag began (`dragCache`) rather than composing every operation under it. Each such
    /// frame's evaluation is kept (`replays`: its step, and its list copied to `replayOperations`
    /// and `replayPoints`) and redone exactly, as the frame would have done it, before the next
    /// frame that is not a drag frame: so every frame after the drag, and the still picture, is
    /// the same, bit for bit. Drag frames run only with nothing else moving, no drift and no bake.
    private let dragCapture: any MTLComputePipelineState
    private let dragEvaluate: any MTLComputePipelineState
    private let dragResolve: any MTLComputePipelineState
    private let dragCache: any MTLTexture
    private let replayOperations: any MTLBuffer
    private let replayPoints: any MTLBuffer
    /// The drag the cache was taken for: the operation's number, and the count of operations then.
    private struct DragKey: Equatable {
        var number: Int
        var operationCount: Int
    }
    private var dragKey: DragKey?
    /// The last drag seen (its operation's number): the cache is taken as a drag is first seen.
    private var dragSeen: Int?
    /// A drag frame's evaluation, to redo: its step (split and origin set) and its list's slot.
    private struct Replay {
        var step: MarblingStepParams
        var slot: Int
        var points: Int
    }
    private var replays: [Replay] = []
    private var replaySlot = 0
    private var uploadedPoints = 0
    static let replaySlots = 8
    /// Step PF1: a stylus's still updates. Its box (the last piece ± everything the path can reach)
    /// is redone a quarter of its px a frame, at the still picture's quality, and those px are
    /// kept: they must be exactly what they were. But a px keeps its value unless something that
    /// reaches it changed since it was last drawn: here, only pieces of the stylus's path (while
    /// nothing else moves, the base is the same and no operation comes or goes). So the box is cut
    /// into tiles, and only the runs of tiles a changed piece can reach are drawn, by the same
    /// kernels: every px drawn is the same, and every px left is what it would be drawn as.
    /// A tile's stamp (each quarter): the update it was last brought up to date in (`encodes`
    /// counts updates); `invalidated`: the update since which no stamp holds (a bake swapped
    /// the base, something else changed); `marks`: the path at each update (its point count and
    /// last point; only the last point is ever replaced).
    static let tile = 64
    private var encodes = 0
    private var invalidated = 1
    private var tileStamps: [Int] = []
    private struct PathMark {
        var number: Int
        var count: Int
        var last: SIMD2<Float>
    }
    private var marks: [Int: PathMark] = [:]
    private struct PrefixKey: Equatable {
        var baked: Int
        var count: Int
        var number: Int
        var base: ObjectIdentifier
    }
    private var prefixKey: PrefixKey?
    /// A px drawn at update u reads its neighbours, which their own quarters bring up to date
    /// within 4 updates of a change (Marbling.metal, marblingResolve): changes since u − 4 count.
    static let neighbourLag = 4
    /// How far past a tile a change counts (px): the antialiasing samples and neighbours.
    static let tileMargin: Float = 3
    nonisolated(unsafe) static var stillTiles = true
    /// Step PF2: the stylus drags as the comb does. While it moves, its frames are drag frames
    /// (motion: half its box a frame, the drag cache, no antialiasing samples); the box each draws
    /// is kept (`stylusTouched`). Once it stops (lifted, or still for `stylusIdle` seconds, or a
    /// still image is taken), that region is redrawn exactly: evaluated in bands, then resolved in
    /// bands, so every px resolves against neighbours already exact, as a whole evaluation does.
    /// Off: step PF1's still updates (a variable only so a test can compare).
    nonisolated(unsafe) static var stylusMotion = true
    static let stylusIdle = 0.1
    /// The redraw's bands: evaluating (one composition a px) and resolving (edge px sample 8
    /// times and along a stretch), each band a frame (measured on the 400-drop scene, whole canvas:
    /// a resolve band of an eighth 29–43 ms).
    static let redoEvaluateBands = 4
    static let redoResolveBands = 24
    private var stylusTouched: (low: SIMD2<Int>, high: SIMD2<Int>)?
    private var stylusLastMove: Double = -1
    private var stylusRedo = 0
    /// Step PF3 (with `settleExactly`): the redraw under way's bands (evaluating, resolving), set as
    /// it starts: more than the stylus's where its region and the operations over the base make a
    /// band of those over a frame's share (measured on busy marbling, 145 operations: a whole canvas's resolve 0.58 ms
    /// and evaluation 0.063 ms per million px per operation; a band is kept near 6 ms).
    private var redoBands = (evaluate: redoEvaluateBands, resolve: redoResolveBands)
    /// Step PF3: after a bake the picture is redrawn whole, exactly, band by band (its px read the
    /// new base, as a whole evaluation does). Off: step PF2's (a variable only so a test can compare).
    nonisolated(unsafe) static var redrawAfterBake = true
    /// Step PF3: once nothing more is owed, a picture any update drew other than exactly (motion
    /// frames, a quarter or half at a time, a drag's still updates, a whole redraw left unfinished)
    /// is redrawn whole, exactly, band by band; a whole redraw under way is left when new work
    /// comes (and done again after it), never finished in one frame. Off: step PF2's (a variable
    /// only so a test can compare).
    nonisolated(unsafe) static var settleExactly = true
    private var settleOwed = false
    /// Every step PF3 switch at once (tests).
    static var pf3: Bool {
        get { busyFrames && exactDrift && redrawAfterBake && settleExactly }
        set { busyFrames = newValue; exactDrift = newValue; redrawAfterBake = newValue; settleExactly = newValue }
    }
    private var lastEncodeTime: Double = -1
    /// Drag frames on (a variable only so a test can compare).
    nonisolated(unsafe) static var dragFrames = true
    /// Step PF3: busy motion frames. While a tool drags and drops spread over it, or the bath
    /// drifts (where step PF1's drag frames do not run), the list is B | C | M | G: B the
    /// operations under the live path C, all finished as the drag began (the drag cache holds their
    /// picture), M the finished ones over C (`busyMaps`: for each canvas px, where its paint was
    /// under M, or its colour; brought up to date as M grows, by composing only what joined it over
    /// the old map), G the rest (from the first still growing), composed exactly. A frame draws its
    /// box (half of it while large) at no antialiasing; the region is kept (`stylusTouched`) and
    /// redrawn exactly once nothing moves (no drop grows, the tool still for `stylusIdle`), as the
    /// stylus's is (step PF2). Off: every operation composed (a variable only so a test can compare).
    nonisolated(unsafe) static var busyFrames = true
    /// Step PF3: on a drifting bath with nothing else moving or owed, each drift step's whole picture
    /// is redrawn exactly in bands (as the stylus's redraw), not a quarter at a time (whose px
    /// resolve against neighbours of the drift step before). A variable only so a test can compare.
    nonisolated(unsafe) static var exactDrift = true
    private let busyFrameKernel: any MTLComputePipelineState
    private let busyMapKernel: any MTLComputePipelineState
    /// The position maps (rg32Float, the canvas's px), made when first needed; `busyMapSide` the one
    /// holding M.
    private var busyMaps: [any MTLTexture] = []
    private var busyMapSide = 0
    /// The live path the drag cache was taken under (its number), if every operation under it was
    /// finished then; the drift time the cache shows; M's top (its number) the map holds.
    private var busyNumber: Int?
    private var busyCacheTime: Double = 0
    private var busyMapTop: Int?
    /// When a path last moved (seconds).
    private var pathLastMove: Double = -1
    nonisolated(unsafe) static var dragCombSamples: UInt32 = 0
    /// Step 3.45's field of a curved drag's nearest segments. Step MK2 sums every piece of a path
    /// (none is chosen as the nearest), so it is no longer built; the texture stays bound (and its
    /// key in saved states) so old files and the kernels' bindings are unchanged.
    private let field: any MTLTexture
    static let fieldTexel: Float = 8
    /// What the field was built for: the operation (its number), its points and head.
    private struct FieldKey: Equatable {
        var number: Int
        var count: Int
        var last: SIMD2<Float>
        var head: Float
    }
    private var fieldKey: FieldKey?
    private(set) var base: any MTLTexture
    private var baked: any MTLTexture
    /// One colour index per canvas px, and the antialiased picture: first, second, coverage × 255.
    private let index: any MTLTexture
    public let live: any MTLTexture
    private let operationBuffer: any MTLBuffer
    private let pointBuffer: any MTLBuffer
    private var region = 0
    /// The bake in progress: strips done so far, nil for none; and how many operations it composes.
    private(set) var bakeStrip: Int?
    private var bakeSize = 0
    private var scratchPoints: [SIMD4<Float>] = []
    let canvas: GridSize

    /// The base's size: the canvas and `margin` around it, at twice the dye grid's density.
    public var baseSize: GridSize { GridSize(width: base.width, height: base.height) }
    /// The base covers the canvas and this much around it (canvas px), so paint the stylus or the
    /// rake moves in from beyond the canvas edge (step 3.44) is kept through bakes.
    public static let margin: Float = 512
    /// The base's area: its top left corner and size, canvas px.
    var baseOrigin: SIMD2<Float> { SIMD2(repeating: -Self.margin) }
    var baseExtent: SIMD2<Float> { SIMD2(Float(canvas.width), Float(canvas.height)) + 2 * Self.margin }

    public init(device: any MTLDevice, library: any MTLLibrary, canvas: GridSize, dyeSize: GridSize,
                material: MaterialParams) throws {
        self.device = device
        self.canvas = canvas
        self.material = material
        params = material.marbling ?? MaterialParams.marbling.marbling!
        func kernel(_ name: String) throws -> any MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw PendaEngineError.shaderFunctionMissing(name) }
            return try device.makeComputePipelineState(function: function)
        }
        bake = try kernel("marblingBake")
        evaluate = try kernel("marblingEvaluate")
        resolve = try kernel("marblingResolve")
        clear = try kernel("marblingClear")
        dragCapture = try kernel("marblingDragCapture")
        dragEvaluate = try kernel("marblingDragEvaluate")
        dragResolve = try kernel("marblingDragResolve")
        busyFrameKernel = try kernel("marblingBusyFrame")
        busyMapKernel = try kernel("marblingBusyMap")
        func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int, _ label: String) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height,
                                                                      mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw PendaEngineError.resourceAllocationFailed(label)
            }
            texture.label = label
            return texture
        }
        // Twice the dye grid's texels per canvas px, over the canvas and its margin.
        let density = Float(dyeSize.height * 2) / Float(canvas.height)
        let baseWidth = Int(((Float(canvas.width) + 2 * Self.margin) * density).rounded())
        let baseHeight = Int(((Float(canvas.height) + 2 * Self.margin) * density).rounded())
        base = try texture(.r8Uint, baseWidth, baseHeight, "Marbling Base A")
        baked = try texture(.r8Uint, baseWidth, baseHeight, "Marbling Base B")
        index = try texture(.r8Uint, canvas.width, canvas.height, "Marbling Index")
        dragCache = try texture(.r8Uint, canvas.width, canvas.height, "Marbling Drag Cache")
        let fieldWidth = Int(((Float(canvas.width) + 2 * Self.margin) / Self.fieldTexel).rounded(.up))
        let fieldHeight = Int(((Float(canvas.height) + 2 * Self.margin) / Self.fieldTexel).rounded(.up))
        let fieldDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Uint, width: fieldWidth, height: fieldHeight,
                                                                       mipmapped: false)
        fieldDescriptor.usage = [.shaderRead, .shaderWrite]
        fieldDescriptor.storageMode = .private
        guard let fieldTexture = device.makeTexture(descriptor: fieldDescriptor) else {
            throw PendaEngineError.resourceAllocationFailed("Marbling Field")
        }
        fieldTexture.label = "Marbling Field"
        field = fieldTexture
        live = try texture(.rgba8Uint, canvas.width, canvas.height, "Marbling Live")
        guard let operationBuffer = device.makeBuffer(length: MemoryLayout<MarblingOpData>.stride * Self.maxOperations * Self.regions,
                                                      options: .storageModeShared),
              let pointBuffer = device.makeBuffer(length: MemoryLayout<SIMD4<Float>>.stride * Self.maxPoints * Self.regions,
                                                  options: .storageModeShared) else {
            throw PendaEngineError.resourceAllocationFailed("marbling operations")
        }
        guard let tableBuffer = device.makeBuffer(length: MemoryLayout<SIMD4<Float>>.stride * (Self.tableCapacity + 1),
                                                  options: .storageModeShared) else {
            throw PendaEngineError.resourceAllocationFailed("marbling colour table")
        }
        tableBuffer.label = "Marbling Colour Table"
        guard let replayOperations = device.makeBuffer(length: MemoryLayout<MarblingOpData>.stride * Self.maxOperations * Self.replaySlots,
                                                       options: .storageModeShared),
              let replayPoints = device.makeBuffer(length: MemoryLayout<SIMD4<Float>>.stride * Self.maxPoints * Self.replaySlots,
                                                   options: .storageModeShared) else {
            throw PendaEngineError.resourceAllocationFailed("marbling drag replays")
        }
        replayOperations.label = "Marbling Drag Replay Operations"
        replayPoints.label = "Marbling Drag Replay Points"
        self.replayOperations = replayOperations
        self.replayPoints = replayPoints
        self.tableBuffer = tableBuffer
        operationBuffer.label = "Marbling Operations"
        pointBuffer.label = "Marbling Points"
        self.operationBuffer = operationBuffer
        self.pointBuffer = pointBuffer
    }

    /// A new material's values (the next operations use them).
    public func setMaterial(_ material: MaterialParams) {
        self.material = material
        if let marbling = material.marbling {
            params = marbling
        }
        invalidated = encodes + 1
        markWhole()
    }

    // MARK: - Operations

    /// The drop's full radius after `heldTime` seconds of holding, canvas px: on plain water
    /// (suminagashi, step 3.54) `spread` times wider than on size.
    func dropRadius(heldTime: Float) -> Float {
        DropShape.radius(material: material, heldTime: heldTime) * Float(canvas.shortSide) * params.spread
    }

    // MARK: - Drift (steps 3.54, 3.55)

    /// The ambient drift (suminagashi): the water breathes in a few slow, uneven swirls of different
    /// sizes, centres and speeds (step 3.55; 3.54 had one). Each swirl is a differential rotation
    /// about its centre, turning a point at distance r by ω · e^(−r² / 2R²) per second (speed
    /// fastest at r = R and slower inward and outward), so it keeps every area. The water's motion
    /// is the swirls composed at the time: D(t) = S₀(t) ∘ S₁(t) ∘ S₂(t) ∘ S₃(t), each turned by its
    /// angle at t. The motion from t₀ to t₁ is D(t₁) ∘ D(t₀)⁻¹, so it composes exactly over any split
    /// of time (a bake's base and the gaps between operations agree), keeps every area and inverts
    /// exactly; the swirls do not commute, so the rings bend unevenly as the time grows. Between
    /// operations the GPU undoes it point by point as it runs the operations backwards
    /// (Marbling.metal, unswirl); a drop still lands round, as it lands in the water of its time.
    /// Each swirl: centre (shares of the canvas width and height), R (share of the short side) and
    /// its peak speed (signed: + turns counter-clockwise on screen, y down), relative.
    static let swirls: [(centre: SIMD2<Float>, radius: Float, speed: Float)] = [
        (SIMD2(0.43, 0.50), 0.32, 1.0),
        (SIMD2(0.58, 0.68), 0.17, -0.9),
        (SIMD2(0.31, 0.30), 0.20, 0.8),
        (SIMD2(0.52, 0.47), 0.50, -0.45),
    ]
    /// The live picture is redone when the drift has moved things this far since (canvas px).
    static let driftStep: Float = 0.5
    /// Whether this material's water drifts.
    var drifts: Bool { params.drift > 0 }
    /// The time the live picture shows the drift at (it is redone each `driftStep` of motion).
    private var driftShown: Double = 0
    /// The time the base holds the picture at (a bake composes the drift up to its own time).
    private var baseTime: Double = 0
    /// The bake in progress's time.
    private var bakeTime: Double = 0
    /// The swirls for the GPU, and the drift speed and canvas they were made for.
    private var swirlCache: (drift: Float, canvas: GridSize, data: [SIMD4<Float>])?

    /// The swirls as the GPU reads them, four: centre xy, angular speed at the centre (rad/s),
    /// 1 / (2 R²); none (zeros) when the water does not drift. Scaled so that the fastest point of
    /// the combined flow moves at `drift` px/s.
    var swirlData: [SIMD4<Float>] {
        guard drifts else { return [SIMD4<Float>](repeating: .zero, count: 4) }
        if let cache = swirlCache, cache.drift == params.drift, cache.canvas == canvas { return cache.data }
        let size = SIMD2(Float(canvas.width), Float(canvas.height)), short = Float(canvas.shortSide)
        var data = Self.swirls.map { swirl -> SIMD4<Float> in
            let radius = swirl.radius * short
            return SIMD4(swirl.centre.x * size.x, swirl.centre.y * size.y, swirl.speed / radius * exp(0.5),
                         1 / (2 * radius * radius))
        }
        // The combined flow's top speed now (at t = 0 the velocities add), sampled every 16 px.
        var top: Float = 0
        for y in stride(from: Float(0), through: size.y, by: 16) {
            for x in stride(from: Float(0), through: size.x, by: 16) {
                top = max(top, simd_length(Self.velocity(at: SIMD2(x, y), swirls: data)))
            }
        }
        let scale = params.drift / max(top, 1e-9)
        for index in data.indices { data[index].z *= scale }
        swirlCache = (params.drift, canvas, data)
        return data
    }

    private static func velocity(at point: SIMD2<Float>, swirls: [SIMD4<Float>]) -> SIMD2<Float> {
        swirls.reduce(SIMD2<Float>.zero) { sum, s in
            let v = point - SIMD2(s.x, s.y)
            return sum + s.z * exp(-simd_dot(v, v) * s.w) * SIMD2(-v.y, v.x)
        }
    }

    private static func turn(_ p: SIMD2<Float>, _ s: SIMD4<Float>, seconds: Float) -> SIMD2<Float> {
        let v = p - SIMD2(s.x, s.y)
        let angle = s.z * exp(-simd_dot(v, v) * s.w) * seconds
        return SIMD2(s.x, s.y) + SIMD2(cos(angle) * v.x - sin(angle) * v.y, sin(angle) * v.x + cos(angle) * v.y)
    }

    /// Where the water at `point` at time 0 is at time `t`: D(t) (for measures).
    public func drifted(_ point: SIMD2<Float>, at t: Double) -> SIMD2<Float> {
        swirlData.reversed().reduce(point) { p, s in Self.turn(p, s, seconds: Float(t)) }
    }

    /// Where the water at `point` at time `t` was at time 0: D(t)⁻¹ (for measures).
    public func undrifted(_ point: SIMD2<Float>, at t: Double) -> SIMD2<Float> {
        swirlData.reduce(point) { p, s in Self.turn(p, s, seconds: -Float(t)) }
    }

    /// The drift's speed at `point` at time `t`, canvas px per second (for measures).
    public func driftVelocity(at point: SIMD2<Float>, time t: Double = 0) -> SIMD2<Float> {
        let h = 0.05
        return (drifted(undrifted(point, at: t), at: t + h) - point) / Float(h)
    }

    // MARK: - Drop jitter (step 3.55)

    /// Drops laid since the last clear (each one's jitter is fixed by its count).
    private var dropsLaid: UInt64 = 0

    /// Where the next drop placed at `point` lands: `jitter` px at most off it, 3/8 of that at least.
    private func landing(_ point: SIMD2<Float>) -> SIMD2<Float> {
        defer { dropsLaid += 1 }
        guard params.jitter > 0 else { return point }
        func mix(_ x: UInt64) -> UInt64 {
            var z = x &+ 0x9E37_79B9_7F4A_7C15
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        let bits = mix(dropsLaid &+ 0x3550)
        let angle = Float(bits >> 40) / Float(1 << 24) * 2 * .pi
        let amount = params.jitter * (0.375 + 0.625 * Float((bits >> 16) & 0xFFFFFF) / Float(1 << 24))
        return point + amount * SIMD2(cos(angle), sin(angle))
    }

    /// Adds a drop of palette colour `colour` (0-based) at `centre` with full radius `radius` (canvas
    /// px), spreading from now; it is not held.
    public func addDrop(at centre: SIMD2<Float>, radius: Float, colour: Int, landed: Bool = false) {
        var operation = Operation(shape: .drop(centre: landing(centre), radius: radius, colour: dropColour(colour)), start: time,
                                  released: time)
        guard landed else {
            // It starts at radius 0: nothing moves until it spreads (encode marks where it does).
            append(operation, changes: false)
            return
        }
        // Step FX1: a drop placed from a scene file lands at its full size, as a dropper drop that
        // has finished spreading: finished at once (a fixed r², as a cut part keeps), so drops a
        // file places milliseconds apart never cut each other while growing. (Each new drop cuts
        // every one still growing; 180 drops in half a second made some 3,900 operations, past the
        // 512 a frame draws, and the earliest drops fell out of the picture.)
        operation.share = radius * radius
        operation.shownRadius = radius
        append(operation, changes: true)
    }

    /// Adds a pattern's pulls (step 4.3), each an ordinary path operation.
    public func apply(_ pattern: MarblingPattern) {
        let size = SIMD2(Float(canvas.width), Float(canvas.height))
        for pull in pattern.pulls(canvas: size, spacing: params.combSpacing) where pull.points.count >= 2 {
            addPath(pull.points, comb: pull.comb, spacing: pull.spacing, alternate: pull.alternate)
        }
    }

    /// How fast a held drop grows (ToolOptions.pourRate, step 4.3).
    public var pourRate: Float = 1
    /// The rake's neighbouring tines alternate (ToolOptions.combAlternate, step 4.3).
    public var combAlternate = false

    /// Adds a finished path along `points` (canvas px): the stylus with `tines` 1, else the comb;
    /// a comb with its own tine `spacing` (canvas px) and `alternate` when given (step 4.3).
    /// `simplify` false keeps every point, even in line (step MK2's tests: a path sampled finer).
    public func addPath(_ points: [SIMD2<Float>], comb: Bool, spacing: Float? = nil, alternate: Bool? = nil, simplify: Bool = true) {
        guard var operation = pathOperation(start: points[0], comb: comb, spacing: spacing, alternate: alternate) else { return }
        for point in points.dropFirst() {
            extend(&operation, to: point, force: true, simplify: simplify)
        }
        operation.released = time
        append(operation)
    }

    private func clampColour(_ colour: Int) -> Int {
        min(max(colour, 0), max(params.palette.count - 1, 0))
    }

    /// The rake's tines (step 3.44): one every `combSpacing` across the drag, as many as span the
    /// whole tray from wherever the drag runs (the canvas diagonal each side), odd so one runs on
    /// the drag's own line.
    public var rakeTines: Int { rakeTines(spacing: params.combSpacing) }

    func rakeTines(spacing: Float) -> Int {
        let diagonal = (Float(canvas.width * canvas.width + canvas.height * canvas.height)).squareRoot() + 2 * Self.margin
        return 2 * Int((diagonal / spacing).rounded(.up)) + 1
    }

    private func pathOperation(start: SIMD2<Float>, comb: Bool, spacing: Float? = nil, alternate: Bool? = nil) -> Operation? {
        let spacing = spacing ?? params.combSpacing
        return Operation(shape: .path(Path(points: [start], lengths: [0], tines: comb ? rakeTines(spacing: spacing) : 1,
                                           shift: comb ? params.combShift : params.stylusShift,
                                           falloff: comb ? combFalloff(spacing: spacing) : params.falloffLength,
                                           spacing: spacing, alternate: comb && (alternate ?? combAlternate))), start: time)
    }

    private func extend(_ operation: inout Operation, to point: SIMD2<Float>, force: Bool, simplify: Bool = true) {
        guard case .path(var path) = operation.shape else { return }
        let step = simd_distance(point, path.points[path.points.count - 1])
        guard step >= (force ? 0.01 : Self.pointSpacing) else { return }
        let n = path.points.count
        if n >= 2 && simplify {
            // Can the last point go? Only if every raw point since the one before it stays on the
            // straight line to the new point, in order.
            let anchor = path.points[n - 2]
            let span = point - anchor
            let length = simd_length(span)
            let direction = span / max(length, 1e-6)
            let straight = (path.since + [point]).allSatisfy { raw in
                let r = raw - anchor
                let along = simd_dot(r, direction)
                return abs(direction.x * r.y - direction.y * r.x) <= Self.simplification && along >= 0 && along <= length + 1e-3
            }
            if straight {
                path.points[n - 1] = point
                path.lengths[n - 1] = path.lengths[n - 2] + length
                path.since.append(point)
                operation.shape = .path(path)
                return
            }
        }
        path.points.append(point)
        path.lengths.append(path.lengths[n - 1] + step)
        path.since = [point]
        operation.shape = .path(path)
    }

    /// `changes`: false for a path just begun or a drop not yet spread, which move nothing yet.
    /// Drops still growing that began before now are cut (step MK1), so they push it as they grow.
    /// Returns the new operation's number.
    @discardableResult
    private func append(_ operation: Operation, changes: Bool = true) -> Int {
        let growing = operations.indices.filter { index in
            guard case .drop = operations[index].shape else { return false }
            return !isFinished(operations[index]) && operations[index].start < time
        }
        operations.append(operation)
        operationCount += 1
        let number = bakedOperations + operations.count - 1
        for index in growing {
            cut(index)
        }
        if changes {
            markWhole()
        }
        return number
    }

    /// Contacts: a dropper lays a drop of palette colour `colour` (0-based) that grows while held,
    /// the finger is the stylus and the comb the comb; other tools do nothing here.
    public func handle(_ events: [ContactEvent], colour: Int) {
        for event in events {
            switch event {
            case let .ended(id, _):
                release(id)
            case let .update(contact):
                guard contact.touching else {
                    release(contact.id)
                    continue
                }
                if let number = contacts[contact.id] {
                    let at = number - bakedOperations
                    guard operations.indices.contains(at) else { continue }
                    if case let .path(before) = operations[at].shape {
                        extend(&operations[at], to: contact.position, force: false)
                        if case let .path(after) = operations[at].shape, after.points != before.points {
                            markChanged(before: before, after: after)
                        }
                    }
                    continue
                }
                let number: Int
                switch contact.tool {
                case .dropper:
                    number = append(Operation(shape: .drop(centre: landing(contact.position), radius: dropRadius(heldTime: 0),
                                                           colour: dropColour(colour, source: contact.source)), start: time),
                                    changes: false)
                case .comb where !params.hasRake:
                    // No rake on suminagashi (step 3.54): it does nothing.
                    continue
                case .finger, .comb:
                    guard let operation = pathOperation(start: contact.position, comb: contact.tool == .comb) else { continue }
                    number = append(operation, changes: false)
                default:
                    continue
                }
                contacts[contact.id] = number
            }
        }
    }

    private func release(_ id: UInt64) {
        guard let number = contacts.removeValue(forKey: id) else { return }
        let at = number - bakedOperations
        guard operations.indices.contains(at) else { return }
        operations[at].released = time
        // A path's shift is already its whole length; a drop keeps spreading (see encode).
    }

    private func markBox(low: SIMD2<Float>, high: SIMD2<Float>, motion: Bool = false) {
        for k in 0..<4 {
            owed[k].add(Owed(box: (low, high), motion: motion))
        }
    }

    private func markWhole() {
        for k in 0..<4 {
            owed[k].whole = true
        }
    }

    /// Step MK3, the comb: Jaffer's line deformation with z its own travel. A pull of L shifts the
    /// paint along its tines' lines by L·T(y)/|T(0)|: L on a tine, `combMidway` of that midway
    /// between two (Marbling.metal, segmentInverse). Step MK3b: 0.03 (MK3: 0.3), so the paint
    /// between tines barely moves and a long pull does not carry the whole field sideways.
    public static let combMidway: Float = 0.03
    /// A comb's tine is rounded within this of its line, canvas px (Marbling.metal, COMB_ROUND), so
    /// the px on a tine shows the full shift rather than its mean over the cusp.
    public static let combRound: Float = 1
    /// How far along its path a comb moves anything: all along its tines' lines (Jaffer's lines are
    /// unbounded; this only has to reach past the base).
    static let combReachAlong: Float = 1_000_000

    /// The comb's profile at `d` px from its middle tine, T(d) = Σ_k σ_k u^(ρ(d − k·s)/λ) over its
    /// neighbours (ρ(d) = √(d² + ε²) − ε, the rounded tine; σ alternating for a gel-git rake).
    public func combProfile(_ d: Float, spacing: Float, falloff: Float, alternate: Bool = false) -> Float {
        let e = Self.combRound
        return (-8...8).map { k -> Float in
            let x = d - Float(k) * spacing
            let sign: Float = alternate && k % 2 != 0 ? -1 : 1
            return sign * pow(params.falloffBase, ((x * x + e * e).squareRoot() - e) / falloff)
        }.reduce(0, +)
    }

    /// The comb's λ for tines `spacing` apart (step MK3): the one that makes the shift midway
    /// between two tines `combMidway` of a tine's, neighbours summed (step MK3b, for 0.03).
    public func combFalloff(spacing: Float) -> Float {
        var low: Float = 0.01 * spacing, high = 2 * spacing
        for _ in 0..<40 {
            let mid = 0.5 * (low + high)
            let ratio = combProfile(0.5 * spacing, spacing: spacing, falloff: mid) / combProfile(0, spacing: spacing, falloff: mid)
            if ratio < Self.combMidway { low = mid } else { high = mid }
        }
        return 0.5 * (low + high)
    }

    /// The comb's profile on its middle tine, |T(0)|.
    func combPeak(_ path: Path) -> Float {
        abs(combProfile(0, spacing: path.spacing, falloff: path.falloff, alternate: path.alternate))
    }

    /// The most the tines' shifts add up to, over the shift (step MK2: Jaffer's falloff
    /// u^(|d|/λ)): 1 for the stylus; for the rake, its own tine and the next ones either side.
    func peakSum(_ path: Path) -> Float {
        guard path.tines > 1 else { return 1 }
        var sum: Float = 1
        for k in 1...Int(max(tineWindow(path), 1)) {
            sum += 2 * pow(params.falloffBase, Float(k) * path.spacing / path.falloff)
        }
        return sum
    }

    /// The tine's drag window along its path (step MK2), canvas px: the paint within R of the tine
    /// along it moves with it, at A·E/(1 + A·E) of its speed (A the shift, E the window's density,
    /// at most 15/(16 R)). R = max(λ, 2·z·peak) keeps A·E under ½, so the map stays one to one for
    /// a rake whose tines alternate (A < 0), and the paint piled ahead of the head or thinned
    /// behind the start changes its area by at most that.
    func window(_ path: Path) -> Float {
        max(path.falloff, 2 * path.shift * peakSum(path))
    }

    /// How far across a tine its shift reaches until it is below the cutoff:
    /// z · peak · u^(d/λ) = cutoff. Canvas px.
    private func tineReach(_ path: Path) -> Float {
        if path.tines > 1 {
            // Step MK3: the comb's shift is its travel times u^(d/λ); beyond 10⁻⁵ of it, cut off.
            return path.falloff * log2(1e5) / -log2(params.falloffBase)
        }
        let peak: Float = 1
        return path.falloff * log2(max(path.shift * peak, Self.cutoff) / Self.cutoff) / -log2(params.falloffBase)
    }

    /// The tines summed either side of the nearest one (beyond them a tine's shift is below the
    /// cutoff).
    func tineWindow(_ path: Path) -> Float {
        guard path.tines > 1 else { return 0 }
        return (tineReach(path) / path.spacing).rounded(.up)
    }

    /// How far past a piece's ends a path moves anything: its window.
    func reachAlong(_ path: Path) -> Float {
        path.tines > 1 ? Self.combReachAlong : max(window(path), Self.windowSpread * reachAcross(path))
    }

    /// The window along widens with the distance across: R(y) = max(R, spread · |y|)
    /// (Marbling.metal, WINDOW_SPREAD).
    static let windowSpread: Float = 3

    /// How far across its path a path moves anything: its tines' half width and one tine's reach.
    func reachAcross(_ path: Path) -> Float {
        tineReach(path) + 0.5 * Float(path.tines - 1) * path.spacing
    }

    /// How far from a piece a path moves anything (across and past its ends).
    func reach(_ path: Path) -> Float {
        (reachAcross(path) * reachAcross(path) + reachAlong(path) * reachAlong(path)).squareRoot()
    }

    /// Marks where a growing path changed its map (step MK2): its last piece, from the point before
    /// it, through the old head and the new one (the piece may have turned a little as raw points
    /// were merged into it, or a new piece began at the old head), as far as the path reaches.
    private func markChanged(before: Path, after: Path) {
        let n = after.points.count
        let corners = [after.points[n - 2], after.points[n - 1], before.points[before.points.count - 1]]
        let reach = reach(after)
        // Step MK3: a comb moves every px of the tray as it goes, so its drag is drawn as motion (half
        // the px a frame, the cheaper sampling, the still picture once it stops).
        markBox(low: corners.reduce(corners[0], simd_min) - reach, high: corners.reduce(corners[0], simd_max) + reach,
                motion: after.tines > 1 || Self.stylusMotion)
        if after.tines == 1 && Self.stylusMotion {
            stylusLastMove = time
        }
        pathLastMove = time
    }

    /// Time moves on by `dt`: held drops grow.
    public func advance(by dt: Double) {
        time += dt
        for index in operations.indices where operations[index].released == nil {
            guard case let .drop(centre, _, colour) = operations[index].shape else { continue }
            operations[index].heldTime += Float(dt) * pourRate
            operations[index].shape = .drop(centre: centre, radius: dropRadius(heldTime: operations[index].heldTime), colour: colour)
        }
    }

    /// Done moving: released, and a drop fully spread.
    func isFinished(_ operation: Operation) -> Bool {
        if operation.share != nil { return true }
        guard let released = operation.released else { return false }
        if case .drop = operation.shape {
            return time >= max(released, (operation.origin ?? operation.start) + Double(params.spreadTime))
        }
        return true
    }

    /// A drop's r² now, all its parts together: eased out (fast at first, settling calmly), its area
    /// growing with the eased progress.
    private func dropArea(_ operation: Operation, radius: Float) -> Float {
        radius * radius * eased(operation)
    }

    private func eased(_ operation: Operation) -> Float {
        let progress = min(max((time - (operation.origin ?? operation.start)) / Double(params.spreadTime), 0), 1)
        return Float(1 - pow(1 - progress, 3))
    }

    /// The radius a drop (or its part, step MK1) shows now, canvas px.
    private func shownRadius(_ operation: Operation, radius: Float) -> Float {
        if let share = operation.share { return share.squareRoot() }
        guard let floor = operation.floor else { return radius * eased(operation).squareRoot() }
        return max(dropArea(operation, radius: radius) - floor, 0).squareRoot()
    }

    /// Step MK1: the drop at `index`, still growing, is cut now; its growth from here on is a new
    /// operation at the end of the list.
    private func cut(_ index: Int) {
        let operation = operations[index]
        guard case let .drop(_, radius, _) = operation.shape else { return }
        let total = dropArea(operation, radius: radius)
        var before = operation
        before.share = max(total - (operation.floor ?? 0), 0)
        before.released = operation.released ?? time
        var after = operation
        after.floor = total
        after.origin = operation.origin ?? operation.start
        after.start = time
        after.shownRadius = 0
        operations[index] = before
        operations.append(after)
        let old = bakedOperations + index, new = bakedOperations + operations.count - 1
        for (id, number) in contacts where number == old {
            contacts[id] = new
        }
    }

    /// The operation as the GPU reads it, now; its path points are appended to `points`.
    func data(_ operation: Operation, points: inout [SIMD4<Float>]) -> MarblingOpData {
        switch operation.shape {
        case let .drop(centre, radius, colour):
            // A clear drop (step 3.54) is water: colour 0.
            let table = colourTable
            let index = table.indices.contains(colour) && table[colour] == MarblingParams.clear ? 0 : colour + 1
            return MarblingOpData(kind: 0, colour: UInt32(index), pointStart: 0, pointCount: 0,
                                  a: SIMD4(centre.x, centre.y, shownRadius(operation, radius: radius), 0), b: .zero, box: .zero,
                                  c: SIMD4(0, 0, 0, Float(operation.start)))
        case let .path(path):
            let pathPoints = path.points, lengths = path.lengths, tines = path.tines, shift = path.shift
            let falloff = path.falloff
            let start = points.count
            var low = pathPoints[0], high = pathPoints[0]
            for (point, length) in zip(pathPoints, lengths) {
                points.append(SIMD4(point.x, point.y, length, 0))
                low = simd_min(low, point)
                high = simd_max(high, point)
            }
            // Chunk boxes after the points: chunk j holds segments 16j ..< 16j + 16.
            let chunkStart = points.count
            let segments = max(pathPoints.count - 1, 0)
            for first in stride(from: 0, to: segments, by: Self.chunkSegments) {
                let chunk = pathPoints[first...min(first + Self.chunkSegments, pathPoints.count - 1)]
                let a = chunk.reduce(chunk.first!, simd_min), b = chunk.reduce(chunk.first!, simd_max)
                points.append(SIMD4(a.x, a.y, b.x, b.y))
            }
            let log2Base = log2(params.falloffBase)
            // Beyond this from a piece the shift is below the cutoff (step MK2).
            let reach = reach(path)
            return MarblingOpData(kind: path.alternate ? 2 : 1, colour: UInt32(tines), pointStart: UInt32(start), pointCount: UInt32(pathPoints.count),
                                  a: SIMD4(shift, 1 / falloff, log2Base, path.spacing),
                                  b: SIMD4(lengths[lengths.count - 1], Float(chunkStart), Float(points.count - chunkStart), reach),
                                  box: SIMD4(low.x - reach, low.y - reach, high.x + reach, high.y + reach),
                                  c: SIMD4(window(path), tineWindow(path), reachAcross(path), Float(operation.start)),
                                  d: tines > 1 ? SIMD4(0, 1 / combPeak(path), 0, 0) : .zero)
        }
    }

    // MARK: - GPU

    /// Step PF1: the runs to evaluate and to resolve. The whole box and its one px wider ring, or
    /// for a stylus's still update, the runs of tiles (each row's tiles side by side) that a piece
    /// of the path changed since the tile was last drawn can reach.
    private func stillRuns(work: Owed, split: UInt32, low: SIMD2<Int>, high: SIMD2<Int>, wideLow: SIMD2<Int>, wideHigh: SIMD2<Int>,
                           dragFrame: Bool) -> (evaluate: [(low: SIMD2<Int>, high: SIMD2<Int>)], resolve: [(low: SIMD2<Int>, high: SIMD2<Int>)]) {
        let whole = (evaluate: [(low: low, high: high)], resolve: [(low: wideLow, high: wideHigh)])
        let size = Self.tile
        let columns = (live.width + size - 1) / size, rows = (live.height + size - 1) / size
        if tileStamps.count != columns * rows * 4 {
            tileStamps = [Int](repeating: 0, count: columns * rows * 4)
        }
        // The path now, for this update's mark.
        var number: Int?
        var path: Path?
        if let n = dragNumber, case let .path(p)? = operations.last?.shape, p.tines == 1 {
            number = n
            path = p
            marks[encodes] = PathMark(number: n, count: p.points.count, last: p.points[p.points.count - 1])
        }
        if marks.count > 320 {
            marks = marks.filter { $0.key > encodes - 256 }
        }
        guard Self.stillTiles, !dragFrame, !work.motion, split == 0 || split >= 3, let number, let path else {
            // Anything else drawn: no stamp holds after it unless it drew the exact still picture.
            if work.motion || dragFrame || work.whole {
                invalidated = encodes + 1
            }
            return whole
        }
        let key = PrefixKey(baked: bakedOperations, count: operations.count, number: number, base: ObjectIdentifier(base))
        if key != prefixKey || work.whole {
            prefixKey = key
            invalidated = encodes
        }
        let quarters = split == 0 ? [0, 1, 2, 3] : [Int(split) - 3]
        let across = reachAcross(path), window = window(path)
        let points = path.points
        // The pieces changed since update `since` (every version of the last one): ends and length.
        var cache: [Int: [(a: SIMD2<Float>, b: SIMD2<Float>)]?] = [:]
        func changed(since: Int) -> [(a: SIMD2<Float>, b: SIMD2<Float>)]? {
            if let found = cache[since] { return found }
            var least = points.count
            var pieces: [(a: SIMD2<Float>, b: SIMD2<Float>)] = []
            var result: [(a: SIMD2<Float>, b: SIMD2<Float>)]? = nil
            var complete = true
            for update in since...encodes {
                guard let mark = marks[update], mark.number == number, mark.count <= points.count else {
                    complete = false
                    break
                }
                least = min(least, mark.count)
                if mark.count >= 2 {
                    pieces.append((points[mark.count - 2], mark.last))
                }
            }
            if complete {
                for i in max(least - 2, 0)..<max(points.count - 1, 0) {
                    pieces.append((points[i], points[i + 1]))
                }
                result = pieces
            }
            cache[since] = result
            return result
        }
        // Can piece a–b move anything in the rectangle (Marbling.metal, segmentInverse: nothing
        // beyond `across` across it, nor beyond R = max(window, 3|y|) past its ends)?
        func reaches(_ piece: (a: SIMD2<Float>, b: SIMD2<Float>), _ lo: SIMD2<Float>, _ hi: SIMD2<Float>) -> Bool {
            let span = piece.b - piece.a
            let length = simd_length(span)
            guard length > 0 else { return false }
            let m = span / length
            var yLow = Float.infinity, yHigh = -Float.infinity, xLow = Float.infinity, xHigh = -Float.infinity
            for corner in [lo, SIMD2(hi.x, lo.y), SIMD2(lo.x, hi.y), hi] {
                let r = corner - piece.a
                let y = m.x * r.y - m.y * r.x, x = simd_dot(r, m)
                yLow = min(yLow, y); yHigh = max(yHigh, y); xLow = min(xLow, x); xHigh = max(xHigh, x)
            }
            let nearest = yLow <= 0 && yHigh >= 0 ? 0 : min(abs(yLow), abs(yHigh))
            guard nearest <= across * 1.001 + 1 else { return false }
            let farthest = min(max(abs(yLow), abs(yHigh)), across * 1.001 + 1)
            let R = max(window, Self.windowSpread * farthest) * 1.001 + 1
            return xHigh >= -R && xLow <= length + R
        }
        var evaluate: [(low: SIMD2<Int>, high: SIMD2<Int>)] = []
        var resolve: [(low: SIMD2<Int>, high: SIMD2<Int>)] = []
        let first = SIMD2(wideLow.x / size, wideLow.y / size)
        let last = SIMD2((wideHigh.x - 1) / size, (wideHigh.y - 1) / size)
        guard all(last .>= first) else { return whole }
        for row in first.y...last.y {
            var runStart: Int?
            func close(_ end: Int) {
                guard let start = runStart else { return }
                runStart = nil
                let lo = SIMD2(start * size, row * size), hi = SIMD2(end * size, row * size + size)
                let e = (low: simd_max(lo, low), high: simd_min(hi, high))
                if all(e.high .> e.low) { evaluate.append(e) }
                let r = (low: simd_max(lo, wideLow), high: simd_min(hi, wideHigh))
                if all(r.high .> r.low) { resolve.append(r) }
            }
            for column in first.x...last.x {
                let tile = (row * columns + column) * 4
                let stamp = quarters.map { tileStamps[tile + $0] }.min()!
                var needed = true
                if stamp >= invalidated, let pieces = changed(since: max(stamp - Self.neighbourLag, 1)) {
                    let lo = SIMD2(Float(column * size), Float(row * size)) - Self.tileMargin
                    let hi = SIMD2(Float(column * size + size), Float(row * size + size)) + Self.tileMargin
                    needed = pieces.contains { reaches($0, lo, hi) }
                }
                if needed {
                    if runStart == nil { runStart = column }
                } else {
                    close(column)
                }
                // Drawn (or left as it would be drawn): the tile is up to date, if all its px are in the box.
                if column * size >= low.x, row * size >= low.y, min(column * size + size, live.width) <= high.x,
                   min(row * size + size, live.height) <= high.y {
                    for q in quarters { tileStamps[tile + q] = encodes }
                }
            }
            close(last.x + 1)
        }
        return (evaluate, resolve)
    }

    /// Step PF2, for tests: the whole picture redrawn as the stylus's redraw does (evaluated, then
    /// resolved, at the still picture's quality) at the next update: a whole evaluation from the
    /// operations as they are.
    func redrawWholeExactly() {
        stylusTouched = (.zero, SIMD2(live.width, live.height))
        stylusRedo = 0
    }

    /// Tests (step RP2): before a pin's hash, the picture settled: the drift step that is due taken,
    /// then everything owed dropped for one whole exact redraw, done in one go by the next still
    /// encode (OffscreenSession.settleForPin), leaving no update owed.
    func prepareSettleForPin() {
        if drifts, Float(time - driftShown) * params.drift >= Self.driftStep {
            driftShown = time
        }
        owed = [Owed](repeating: Owed(), count: 4)
        coarse = [Bool](repeating: false, count: 4)
        settleOwed = false
        stylusTouched = (.zero, SIMD2(live.width, live.height))
        stylusRedo = 0
    }

    /// Tests (step PF3): the drift shown is held (no drift step) while this is true, so a whole
    /// redraw shows the same drift time as the picture before it.
    var holdsDrift = false

    /// Step PF2: the next band of the stylus's exact redraw (or all that is left): the region its
    /// drag frames drew, evaluated band by band, then resolved band by band, at the still
    /// picture's quality.
    private func encodeStylusRedo(into recorder: FrameRecorder, all rest: Bool) {
        guard let touched = stylusTouched else { return }
        if stylusRedo == 0 {
            redoBands = (Self.redoEvaluateBands, Self.redoResolveBands)
            if Self.settleExactly {
                let area = Double((touched.high.x - touched.low.x) * (touched.high.y - touched.low.y)) / 1e6
                let work = area * Double(max(operations.count, 1))
                redoBands = (max(Self.redoEvaluateBands, min(Int((work * 0.063 / 6).rounded(.up)), 256)),
                             max(Self.redoResolveBands, min(Int((work * 0.58 / 6).rounded(.up)), 512)))
            }
        }
        let evaluating = redoBands.evaluate, phases = redoBands.evaluate + redoBands.resolve
        repeat {
            let phase = stylusRedo
            let resolving = phase >= evaluating
            let bands = resolving ? redoBands.resolve : evaluating
            let band = resolving ? phase - evaluating : phase
            let rows = (touched.high.y - touched.low.y + bands - 1) / bands
            let low = SIMD2(touched.low.x, touched.low.y + band * rows)
            let high = SIMD2(touched.high.x, min(touched.low.y + band * rows + rows, touched.high.y))
            if all(high .> low) {
                var (step, offsets) = upload(operations.suffix(Self.maxOperations), target: GridSize(width: live.width, height: live.height))
                step.split = 0
                step.samples = Self.stillSamples
                step.origin = SIMD2(UInt32(low.x), UInt32(low.y))
                recorder.compute(.marbling) { encoder in
                    encoder.setBytes(&step, length: MemoryLayout<MarblingStepParams>.stride, index: 0)
                    encoder.setBuffer(operationBuffer, offset: offsets.operations, index: 1)
                    encoder.setBuffer(pointBuffer, offset: offsets.points, index: 2)
                    encoder.setTexture(base, index: 0)
                    encoder.setTexture(index, index: 1)
                    if resolving {
                        encoder.setComputePipelineState(resolve)
                        encoder.setTexture(live, index: 2)
                        encoder.setTexture(field, index: 3)
                    } else {
                        encoder.setComputePipelineState(evaluate)
                        encoder.setTexture(field, index: 2)
                    }
                    encoder.dispatchThreads(MTLSize(width: high.x - low.x, height: high.y - low.y, depth: 1),
                                            threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
                }
            }
            stylusRedo += 1
            if stylusRedo >= phases {
                stylusTouched = nil
                stylusRedo = 0
                return
            }
        } while rest
    }

    /// Step PF1: the drag under way, if only a tool moves: the newest operation an unreleased path
    /// and every other finished (its number, counted from the first ever).
    private var dragNumber: Int? {
        guard !drifts, let last = operations.last, last.released == nil, case .path = last.shape,
              operations.dropLast().allSatisfy(isFinished) else { return nil }
        return bakedOperations + operations.count - 1
    }

    /// Clears the tray: no paint, no operations.
    func encodeClear(into recorder: FrameRecorder) {
        operations.removeAll()
        fieldKey = nil
        contacts.removeAll()
        operationCount = 0
        bakeCount = 0
        bakedOperations = 0
        bakeStrip = nil
        time = 0
        driftShown = 0
        baseTime = 0
        bakeTime = 0
        dropsLaid = 0
        stale = 0
        extraColours = []
        tableFullNoticed = false
        dragKey = nil
        replays.removeAll()
        invalidated = encodes + 1
        stylusTouched = nil
        stylusRedo = 0
        busyNumber = nil
        busyMapTop = nil
        settleOwed = false
        markWhole()
        recorder.compute(.marbling) { encoder in
            encoder.setComputePipelineState(clear)
            for texture in [base, baked, index, live] {
                encoder.setTexture(texture, index: 0)
                encoder.dispatchThreads(MTLSize(width: texture.width, height: texture.height, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            }
        }
    }

    /// Bakes what is due and brings the live picture up to date (only if something changed).
    func encode(into recorder: FrameRecorder) {
        encodes += 1
        if drifts, !holdsDrift, Float(time - driftShown) * params.drift >= Self.driftStep {
            let pure = Self.exactDrift && operations.allSatisfy(isFinished) && owed.allSatisfy(\.isEmpty) && !coarse.contains(true)
            let wholeRedo = stylusTouched.map { $0.low == .zero && $0.high == SIMD2(live.width, live.height) } ?? false
            if pure {
                // Step PF3: nothing else moves: the whole picture redrawn exactly, a band a frame (a
                // whole redraw under way finishes first, at the drift time it began).
                if !(wholeRedo && stylusRedo > 0) {
                    driftShown = time
                    stylusTouched = (.zero, SIMD2(live.width, live.height))
                    stylusRedo = 0
                }
            } else {
                // The swirl moved things half a px: the whole picture, a quarter each frame.
                driftShown = time
                markWhole()
            }
        }
        if bakeStrip == nil {
            // Step MK3: only once the list is long, and then a batch of at least `bakeLeast`
            // (bakes of a few drops at a time, as the oldest finish one by one, add up as fast).
            let finished = operations.prefix(Self.bakeEvery).prefix(while: isFinished).count
            let due = bakesEverything || (operations.count > Self.bakeAbove && finished >= Self.bakeLeast)
                || operations.count >= Self.maxOperations / 2
            bakeSize = due ? finished : 0
            // The new base holds the picture when the first operation left out starts (or now).
            bakeTime = bakeSize < operations.count ? operations[bakeSize].start : driftShown
        }
        if bakeStrip != nil || bakeSize > 0 {
            encodeBakeStrip(into: recorder)
        }
        var newest: Int?
        if let last = operations.last, last.released == nil, case .path = last.shape {
            newest = bakedOperations + operations.count - 1
        }
        if dragKey != nil && (newest != dragKey?.number || operationCount != dragKey?.operationCount) {
            dragKey = nil
        }
        // Step PF3: the newest live path, wherever it is (drops cut as it came follow it).
        var newestPath: Int?
        if let at = operations.lastIndex(where: { operation in
            guard operation.released == nil, case .path = operation.shape else { return false }
            return true
        }) {
            newestPath = bakedOperations + at
        }
        let seen = dragSeen
        dragSeen = newestPath ?? dragSeen
        if Self.dragFrames, let number = newestPath, number != seen {
            // A drag begins (the first frame since its operation came, before the frame draws it):
            // the cache, the picture under it.
            dragKey = number == newest ? DragKey(number: number, operationCount: operationCount) : nil
            // Step PF3: the cache serves busy frames too, if everything under the path is finished.
            busyNumber = operations.prefix(number - bakedOperations).allSatisfy(isFinished) ? number : nil
            busyCacheTime = driftShown
            busyMapTop = nil
            recorder.compute(.marbling) { encoder in
                encoder.setComputePipelineState(dragCapture)
                encoder.setTexture(index, index: 0)
                encoder.setTexture(dragCache, index: 1)
                encoder.dispatchThreads(MTLSize(width: index.width, height: index.height, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            }
        }
        // A spreading or held drop pushes paint everywhere, but its push falls off as 1/distance:
        // the box where this frame's growth moves paint by 0.1 px or more (Δ(r²)/2d ≥ 0.1), and the
        // whole picture once, the frame after every drop has settled, for what was left out. While
        // drops keep growing (a long pour, step MK1), the whole picture too whenever what was left
        // out could have moved by a px (`stale`: the most any px outside the boxes moved since).
        var spreading = false
        for index in operations.indices {
            guard case let .drop(centre, _, _) = operations[index].shape, !isFinished(operations[index]) else { continue }
            spreading = true
            let radius = data(operations[index], points: &scratchPoints).a.z
            let growth = radius * radius - operations[index].shownRadius * operations[index].shownRadius
            let extent = max(radius + 2, 5 * growth)
            markBox(low: centre - extent, high: centre + extent, motion: true)
            operations[index].shownRadius = radius
            stale += max(growth, 0) / (2 * extent)
        }
        if spreadLastTime && !spreading {
            markWhole()
            stale = 0
        } else if stale >= Self.staleLimit {
            for k in 0..<4 {
                owed[k].add(Owed(whole: true, motion: true))
            }
            stale = 0
        }
        spreadLastTime = spreading
        let list = operations.suffix(Self.maxOperations)
        func union(_ quarters: [Int]) -> Owed {
            var all = Owed()
            for k in quarters { all.add(owed[k]) }
            return all
        }
        var merged = union([0, 1, 2, 3])
        // Step PF3: busy frames' operations (places in the list): C, M's top, G's first.
        var busy: (c: Int, mapTop: Int, gStart: Int)?
        if Self.busyFrames, let number = busyNumber, operations.count <= Self.maxOperations,
           !(dragNumber == number && !drifts) {
            let c = number - bakedOperations
            if operations.indices.contains(c), operations[c].released == nil, case .path = operations[c].shape,
               operations.prefix(c).allSatisfy(isFinished) {
                var g = c + 1
                while g < operations.count && isFinished(operations[g]) { g += 1 }
                busy = (c, g - 1, g)
            }
        }
        let busyMoving = busy != nil && time != lastEncodeTime && (spreading || time - pathLastMove < Self.stylusIdle)
        // Step PF2: the stylus stopped: its region redrawn exactly, band by band (all of it at once
        // if anything else is owed, so nothing is drawn against its moving frames' px). A still
        // picture owed after other motion (`coarse`) is taken into it, as the whole picture: redone
        // a quarter at a time, its px would resolve against neighbours not yet redone.
        let still = time == lastEncodeTime
        lastEncodeTime = time
        if stylusTouched != nil {
            var moving = false
            if !still, dragNumber != nil, case let .path(path)? = operations.last?.shape, path.tines == 1,
               time - stylusLastMove < Self.stylusIdle {
                moving = true
            }
            moving = moving || busyMoving
            let whole = stylusTouched.map { $0.low == .zero && $0.high == SIMD2(live.width, live.height) } ?? false
            if !moving, Self.settleExactly, whole, stylusRedo > 0, owed.contains(where: { !$0.isEmpty }) || coarse.contains(true) {
                // Step PF3: new work while a whole redraw is under way: it is left, and done again
                // once nothing more is owed.
                stylusTouched = nil
                stylusRedo = 0
                settleOwed = true
            } else if !moving {
                // What its moving frames still owe (the other half's last box) is in the redraw too.
                for k in 0..<4 where owed[k].motion && !owed[k].whole && owed[k].drag == nil {
                    if let box = owed[k].box, let t = stylusTouched {
                        let size = SIMD2(live.width, live.height)
                        let low = simd_clamp(SIMD2<Int>(Int(floor(box.low.x)) - 2, Int(floor(box.low.y)) - 2), .zero, size)
                        let high = simd_clamp(SIMD2<Int>(Int(ceil(box.high.x)) + 3, Int(ceil(box.high.y)) + 3), .zero, size)
                        if all(high .> low) && (any(low .< t.low) || any(high .> t.high)) {
                            stylusTouched = (simd_min(t.low, low), simd_max(t.high, high))
                            stylusRedo = 0
                        }
                    }
                    owed[k] = Owed()
                }
                if let t = stylusTouched, t.low == .zero, t.high == SIMD2(live.width, live.height) {
                    // Step PF3: the whole picture is redrawn: nothing else is owed.
                    owed = [Owed](repeating: Owed(), count: 4)
                }
                merged = union([0, 1, 2, 3])
                if coarse.contains(true) {
                    if stylusTouched.map({ $0.low != .zero || $0.high != SIMD2(live.width, live.height) }) ?? true {
                        stylusTouched = (.zero, SIMD2(live.width, live.height))
                        stylusRedo = 0
                    }
                    coarse = [Bool](repeating: false, count: 4)
                }
                encodeStylusRedo(into: recorder, all: !merged.isEmpty || still)
            }
        }
        if merged.isEmpty && coarse.contains(true) {
            // Things stopped moving: the still picture, with all four antialiasing samples.
            for k in 0..<4 where coarse[k] {
                owed[k].whole = true
            }
            merged = union([0, 1, 2, 3])
        }
        guard !merged.isEmpty else {
            if Self.settleExactly, settleOwed, stylusTouched == nil, !busyMoving {
                // Step PF3: nothing more is owed: the picture redrawn whole, exactly.
                settleOwed = false
                stylusTouched = (.zero, SIMD2(live.width, live.height))
                stylusRedo = 0
                encodeStylusRedo(into: recorder, all: still)
            }
            return
        }
        let canvasArea = Float(canvas.width * canvas.height)
        func area(_ o: Owed) -> Float {
            if o.whole || o.drag != nil { return canvasArea }
            guard let box = o.box else { return 0 }
            let size = simd_clamp(box.high, .zero, SIMD2(Float(canvas.width), Float(canvas.height)))
                - simd_clamp(box.low, .zero, SIMD2(Float(canvas.width), Float(canvas.height)))
            return max(size.x, 0) * max(size.y, 0)
        }
        // A large update is split: while things move, half the px (a checkerboard) each frame, so
        // every px follows within a frame; a still one a quarter (2×2) each frame.
        var work = merged
        var split: UInt32 = 0
        var done = [0, 1, 2, 3]
        if area(merged) > canvasArea / 4 {
            if merged.motion {
                if union(Self.halves[parity]).isEmpty {
                    parity ^= 1
                }
                done = Self.halves[parity]
                split = UInt32(parity + 1)
                parity ^= 1
            } else {
                while owed[quarter].isEmpty {
                    quarter = (quarter + 1) % 4
                }
                done = [quarter]
                split = UInt32(3 + quarter)
                quarter = (quarter + 1) % 4
            }
            work = union(done)
        }
        for k in done {
            owed[k] = Owed()
        }
        var low = SIMD2<Int>(0, 0), high = SIMD2<Int>(live.width, live.height)
        if !work.whole && work.drag == nil, let box = work.box {
            // The box, and one px more for the antialiasing's neighbours.
            low = simd_clamp(SIMD2<Int>(Int(floor(box.low.x)) - 1, Int(floor(box.low.y)) - 1), .zero, high)
            high = simd_clamp(SIMD2<Int>(Int(ceil(box.high.x)) + 2, Int(ceil(box.high.y)) + 2), .zero, high)
        }
        guard all(high .> low) else { return }
        var (step, offsets) = upload(list, target: GridSize(width: live.width, height: live.height))
        step.split = split
        step.samples = Self.stillSamples
        if work.motion {
            // Step MK3: a comb moves every px of the tray each frame and shears it into streaks
            // that make nearly every px an edge px: 2 samples while it moves.
            step.samples = combMoving ? Self.combMovingSamples : Self.movingSamples
            // Step MK3: while things move, the base's plain 4-texel read and no samples along a
            // stretch (redone when they stop, with the still picture's 8 samples).
            step.smoothBase &= 1
        } else if work.whole {
            for k in done { coarse[k] = false }
        }
        if split >= 3 {
            // Quarters count from even px.
            low = low & ~1
        }
        // Step PF1: a drag frame (the whole picture, or half of it, while only the drag moves).
        let dragCandidate = dragKey != nil && dragNumber == dragKey?.number && work.motion && split <= 2 && bakeStrip == nil && bakeSize == 0 && !drifts
        // Step PF2: the stylus's drag frames cover its box; the comb's the whole picture.
        let stylusFrame = dragCandidate && Self.stylusMotion && !combMoving
        let dragFrame = stylusFrame || (dragCandidate && low == .zero && high == SIMD2(live.width, live.height))
        // Step PF3: a busy motion frame.
        let busyFrame = !dragCandidate && busy != nil && work.motion && split <= 2
        if work.motion && !stylusFrame && !busyFrame {
            for k in done { coarse[k] = true }
        }
        if !stylusFrame && !busyFrame {
            settleOwed = true
        }
        if busyFrame {
            stylusRedo = 0
            let wide = (low: simd_max(low &- 1, .zero), high: simd_min(high &+ 1, SIMD2(live.width, live.height)))
            stylusTouched = stylusTouched.map { (simd_min($0.low, wide.low), simd_max($0.high, wide.high)) } ?? wide
        }
        if stylusFrame {
            step.samples = 0
            stylusRedo = 0
            let wide = (low: simd_max(low &- 1, .zero), high: simd_min(high &+ 1, SIMD2(live.width, live.height)))
            stylusTouched = stylusTouched.map { (simd_min($0.low, wide.low), simd_max($0.high, wide.high)) } ?? wide
        }
        let redo = dragFrame && !stylusFrame ? [] : replays
        if dragFrame && combMoving {
            // A comb's drag frame: no antialiasing samples (each composes the whole comb); the
            // still picture, once it stops, has all of them.
            step.samples = Self.dragCombSamples
        }
        if dragFrame && !stylusFrame {
            let slot = replaySlot
            replaySlot = (replaySlot + 1) % Self.replaySlots
            let opStride = MemoryLayout<MarblingOpData>.stride
            replayOperations.contents().advanced(by: slot * Self.maxOperations * opStride)
                .copyMemory(from: operationBuffer.contents().advanced(by: offsets.operations), byteCount: Int(step.opCount) * opStride)
            let pointStride = MemoryLayout<SIMD4<Float>>.stride
            replayPoints.contents().advanced(by: slot * Self.maxPoints * pointStride)
                .copyMemory(from: pointBuffer.contents().advanced(by: offsets.points), byteCount: uploadedPoints * pointStride)
            var kept = step
            kept.origin = SIMD2(UInt32(low.x), UInt32(low.y))
            // Only the latest evaluation of each px is redone.
            if split == 0 {
                replays.removeAll()
            } else {
                replays.removeAll { $0.step.split == split }
                if replays.contains(where: { $0.step.split == 1 }) || split == 1,
                   replays.contains(where: { $0.step.split == 2 }) || split == 2 {
                    replays.removeAll { $0.step.split == 0 }
                }
            }
            replays.append(Replay(step: kept, slot: slot, points: uploadedPoints))
        } else {
            replays.removeAll()
        }
        var wideLow = simd_max(low &- 1, .zero)
        let wideHigh = simd_min(high &+ 1, SIMD2(live.width, live.height))
        if split >= 3 {
            wideLow = wideLow & ~1
        }
        let runs = stillRuns(work: work, split: split, low: low, high: high, wideLow: wideLow, wideHigh: wideHigh, dragFrame: dragFrame)
        recorder.compute(.marbling) { encoder in
            if !redo.isEmpty {
                // The drag frames' evaluations, exactly as those frames would have done them.
                encoder.setComputePipelineState(evaluate)
                encoder.setTexture(base, index: 0)
                encoder.setTexture(index, index: 1)
                encoder.setTexture(field, index: 2)
                for replay in redo {
                    var kept = replay.step
                    encoder.setBytes(&kept, length: MemoryLayout<MarblingStepParams>.stride, index: 0)
                    encoder.setBuffer(replayOperations, offset: replay.slot * Self.maxOperations * MemoryLayout<MarblingOpData>.stride, index: 1)
                    encoder.setBuffer(replayPoints, offset: replay.slot * Self.maxPoints * MemoryLayout<SIMD4<Float>>.stride, index: 2)
                    let width = live.width, height = live.height
                    let size = kept.split == 0 ? MTLSize(width: width, height: height, depth: 1)
                        : MTLSize(width: (width + 1) / 2, height: height, depth: 1)
                    encoder.dispatchThreads(size, threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
                }
            }
            encoder.setBuffer(operationBuffer, offset: offsets.operations, index: 1)
            encoder.setBuffer(pointBuffer, offset: offsets.points, index: 2)
            encoder.setTexture(base, index: 0)
            let group = MTLSize(width: 16, height: 16, depth: 1)
            if busyFrame, let busy {
                encodeBusy(encoder: encoder, step: step, busy: busy, low: low, high: high)
                return
            }
            // Evaluate the box; resolve it one px wider, since a px's antialiasing reads its neighbours.
            // (Step PF1: a stylus's still update, only the runs of tiles it can change.)
            encoder.setComputePipelineState(dragFrame ? dragEvaluate : evaluate)
            encoder.setTexture(index, index: 1)
            encoder.setTexture(dragFrame ? dragCache : field, index: 2)
            // A split update: every other px of each row (a half), or of every other row (a quarter).
            func size(_ low: SIMD2<Int>, _ high: SIMD2<Int>) -> MTLSize {
                let width = high.x - low.x, height = high.y - low.y
                switch split {
                case 0: return MTLSize(width: width, height: height, depth: 1)
                case 1, 2: return MTLSize(width: (width + 1) / 2, height: height, depth: 1)
                default: return MTLSize(width: (width + 1) / 2, height: (height + 1) / 2, depth: 1)
                }
            }
            for run in runs.evaluate {
                step.origin = SIMD2(UInt32(run.low.x), UInt32(run.low.y))
                encoder.setBytes(&step, length: MemoryLayout<MarblingStepParams>.stride, index: 0)
                encoder.dispatchThreads(size(run.low, run.high), threadsPerThreadgroup: group)
            }
            encoder.setComputePipelineState(dragFrame ? dragResolve : resolve)
            encoder.setTexture(index, index: 1)
            encoder.setTexture(live, index: 2)
            encoder.setTexture(dragFrame ? dragCache : field, index: 3)
            for run in runs.resolve {
                step.origin = SIMD2(UInt32(run.low.x), UInt32(run.low.y))
                encoder.setBytes(&step, length: MemoryLayout<MarblingStepParams>.stride, index: 0)
                encoder.dispatchThreads(size(run.low, run.high), threadsPerThreadgroup: group)
            }
        }
    }

    /// Step PF3: a busy frame's box (`step` set for it): first the map brought up to M's top, then
    /// the frame.
    private func encodeBusy(encoder: any MTLComputeCommandEncoder, step: MarblingStepParams, busy: (c: Int, mapTop: Int, gStart: Int),
                            low: SIMD2<Int>, high: SIMD2<Int>) {
        if busyMaps.isEmpty {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg32Float, width: live.width, height: live.height,
                                                                      mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            busyMaps = (0..<2).compactMap { side in
                let texture = device.makeTexture(descriptor: descriptor)
                texture?.label = "Marbling Busy Map \(side)"
                return texture
            }
            guard busyMaps.count == 2 else { busyMaps = []; return }
        }
        var params = MarblingBusyParams(c: UInt32(busy.c), mapTop: UInt32(busy.c), gStart: UInt32(busy.gStart), oldTop: UInt32(busy.c),
                                        cacheTime: Float(busyCacheTime))
        let held = busyMapTop.map { $0 - bakedOperations }
        let mapStep = step
        var whole = mapStep
        whole.split = 0
        whole.origin = .zero
        if busy.mapTop > busy.c {
            if let held, held > busy.c, held <= busy.mapTop {
                params.oldTop = UInt32(held)
            }
            if held != busy.mapTop {
                params.mapTop = UInt32(busy.mapTop)
                encoder.setComputePipelineState(busyMapKernel)
                encoder.setBytes(&whole, length: MemoryLayout<MarblingStepParams>.stride, index: 0)
                encoder.setBytes(&params, length: MemoryLayout<MarblingBusyParams>.stride, index: 3)
                encoder.setTexture(busyMaps[busyMapSide], index: 0)
                encoder.setTexture(busyMaps[1 - busyMapSide], index: 1)
                encoder.dispatchThreads(MTLSize(width: live.width, height: live.height, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
                busyMapSide = 1 - busyMapSide
                busyMapTop = bakedOperations + busy.mapTop
            }
            params.mapTop = UInt32(busy.mapTop)
        }
        var frame = step
        frame.origin = SIMD2(UInt32(low.x), UInt32(low.y))
        encoder.setComputePipelineState(busyFrameKernel)
        encoder.setBytes(&frame, length: MemoryLayout<MarblingStepParams>.stride, index: 0)
        encoder.setBytes(&params, length: MemoryLayout<MarblingBusyParams>.stride, index: 3)
        encoder.setTexture(base, index: 0)
        encoder.setTexture(index, index: 1)
        encoder.setTexture(live, index: 2)
        encoder.setTexture(dragCache, index: 3)
        encoder.setTexture(busyMaps[busyMapSide], index: 4)
        let width = high.x - low.x, height = high.y - low.y
        let size = step.split == 0 ? MTLSize(width: width, height: height, depth: 1)
            : MTLSize(width: (width + 1) / 2, height: height, depth: 1)
        encoder.dispatchThreads(size, threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
    }

    /// The next strip of the bake in progress (starting one if none is): the oldest `bakeSize`
    /// operations composed into the new base. After the last strip the bases swap and those
    /// operations leave the list. The live picture is not redone: it already shows them, and the new
    /// base differs from the old base plus them only by the bake's sampling, under a px.
    private func encodeBakeStrip(into recorder: FrameRecorder) {
        let strip = bakeStrip ?? 0
        let rows = (baked.height + Self.bakeStrips - 1) / Self.bakeStrips
        let first = strip * rows, count = min(rows, baked.height - first)
        var (step, offsets) = upload(operations.prefix(bakeSize), target: baseSize, now: bakeTime)
        step.origin = SIMD2(0, UInt32(first))
        let source = base, target = baked
        recorder.compute(.marbling) { encoder in
            encoder.setComputePipelineState(bake)
            encoder.setBytes(&step, length: MemoryLayout<MarblingStepParams>.stride, index: 0)
            encoder.setBuffer(operationBuffer, offset: offsets.operations, index: 1)
            encoder.setBuffer(pointBuffer, offset: offsets.points, index: 2)
            encoder.setTexture(source, index: 0)
            encoder.setTexture(target, index: 1)
            encoder.setTexture(field, index: 2)
            encoder.dispatchThreads(MTLSize(width: target.width, height: count, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        }
        guard strip + 1 >= Self.bakeStrips else {
            bakeStrip = strip + 1
            return
        }
        bakeStrip = nil
        baseTime = bakeTime
        swap(&base, &baked)
        invalidated = encodes
        if Self.redrawAfterBake {
            stylusTouched = (.zero, SIMD2(live.width, live.height))
            stylusRedo = 0
        }
        operations.removeFirst(bakeSize)
        bakedOperations += bakeSize
        bakeSize = 0
        bakeCount += 1
    }


    /// Writes `list` into the next region of the ring.
    private func upload(_ list: ArraySlice<Operation>, target: GridSize, now: Double? = nil) -> (MarblingStepParams, (operations: Int, points: Int)) {
        let at = region
        region = (region + 1) % Self.regions
        var points: [SIMD4<Float>] = []
        var items: [MarblingOpData] = []
        for operation in list {
            let before = points.count
            var item = data(operation, points: &points)
            if item.kind != 0, points.count > Self.maxPoints {
                // Out of room: this path is left out (only an extremely long unbaked history gets here).
                points.removeLast(points.count - before)
                item.pointCount = 0
            }
            items.append(item)
        }
        uploadedPoints = points.count
        let operationOffset = at * Self.maxOperations * MemoryLayout<MarblingOpData>.stride
        let pointOffset = at * Self.maxPoints * MemoryLayout<SIMD4<Float>>.stride
        items.withUnsafeBytes { operationBuffer.contents().advanced(by: operationOffset).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        if !points.isEmpty {
            points.withUnsafeBytes { pointBuffer.contents().advanced(by: pointOffset).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        }
        // The live picture covers the canvas, a bake the base's area.
        let isBase = target == baseSize
        let data = swirlData
        let swirls = (data[0], data[1], data[2], data[3])
        var step = MarblingStepParams(opCount: UInt32(items.count),
                                      targetOrigin: isBase ? baseOrigin : .zero,
                                      targetExtent: isBase ? baseExtent : SIMD2(Float(canvas.width), Float(canvas.height)),
                                      targetSize: SIMD2(Float(target.width), Float(target.height)),
                                      baseOrigin: baseOrigin, baseExtent: baseExtent,
                                      baseSize: SIMD2(Float(base.width), Float(base.height)),
                                      fieldOp: 0, fieldTexel: Self.fieldTexel,
                                      drift: swirls.0, drift1: swirls.1, drift2: swirls.2, drift3: swirls.3, times: SIMD4(Float(now ?? driftShown), Float(baseTime), 0, 0))
        step.smoothBase = (Self.smoothBase ? 1 : 0) | (Self.stretchSampling ? 2 : 0) | (Self.smoothBase && Self.splineBase ? 4 : 0)
        return (step, (operationOffset, pointOffset))
    }

    /// Every operation over the base composed onto `target` (r8Uint), which covers `extent` canvas px
    /// from `origin`, at its texel centres; for measures (the live picture covers only the canvas).
    func encodeComposite(into recorder: FrameRecorder, target: any MTLTexture, origin: SIMD2<Float>, extent: SIMD2<Float>) {
        var (step, offsets) = upload(operations.suffix(Self.maxOperations), target: GridSize(width: target.width, height: target.height))
        step.targetOrigin = origin
        step.targetExtent = extent
        let source = base
        recorder.compute(.marbling) { encoder in
            encoder.setComputePipelineState(bake)
            encoder.setBytes(&step, length: MemoryLayout<MarblingStepParams>.stride, index: 0)
            encoder.setBuffer(operationBuffer, offset: offsets.operations, index: 1)
            encoder.setBuffer(pointBuffer, offset: offsets.points, index: 2)
            encoder.setTexture(source, index: 0)
            encoder.setTexture(target, index: 1)
            encoder.setTexture(field, index: 2)
            encoder.dispatchThreads(MTLSize(width: target.width, height: target.height, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        }
    }

    /// How marbling is drawn: the tray and the paint's look (the colours are the table, step C3).
    func render() -> MarblingRender {
        MarblingRender(tray: SIMD4(InkPresenter.trayMottling, InkPresenter.trayReflection, InkPresenter.waterTint,
                                          1 / Float(canvas.shortSide)),
                              look: SIMD4(params.sheen, 0, 0, 0))
    }
}

// MARK: - State (step 3.57)

extension MarblingSimulation: StateCarrier {
    private struct CPUState: CustomReflectable {
        var material: MaterialParams
        var params: MarblingParams
        var time: Double
        var operations: [Operation]
        var operationCount: Int
        var bakeCount: Int
        var contacts: [UInt64: Int]
        var bakedOperations: Int
        var owed: [Owed]
        var parity: Int
        var quarter: Int
        var coarse: [Bool]
        var spreadLastTime: Bool
        var stale: Float
        var fieldKey: FieldKey?
        var base: any MTLTexture
        var baked: any MTLTexture
        var region: Int
        var bakeStrip: Int?
        var bakeSize: Int
        var driftShown: Double
        var baseTime: Double
        var bakeTime: Double
        var dropsLaid: UInt64
        var extraColours: [UInt32]
        var tableFullNoticed: Bool

        // The state hash dumps the CPU state: with no colour beyond the palette (step C3) it dumps
        // as it did before, so marbling hashes painted with the palette's colours are unchanged.
        // Step RP2: only canonical state (what a future frame draws from); the redraw's scheduling,
        // there only for speed (what is owed, the checkerboard and quarter turns, the coarse and
        // stale marks, the upload ring's place), is left out, as are the drag cache and the busy
        // maps (transient).
        var customMirror: Mirror {
            var children: [(String, Any)] = [
                ("material", material), ("params", params), ("time", time), ("operations", operations),
                ("operationCount", operationCount), ("bakeCount", bakeCount), ("contacts", contacts),
                ("bakedOperations", bakedOperations), ("fieldKey", fieldKey as Any), ("base", base),
                ("baked", baked), ("bakeStrip", bakeStrip as Any), ("bakeSize", bakeSize),
                ("driftShown", driftShown), ("baseTime", baseTime), ("bakeTime", bakeTime), ("dropsLaid", dropsLaid),
            ]
            if !extraColours.isEmpty { children.append(("extraColours", extraColours)) }
            return Mirror(self, children: children.map { (label: Optional($0.0), value: $0.1) }, displayStyle: .struct)
        }
    }

    var cpuState: Any {
        CPUState(material: material, params: params, time: time, operations: operations, operationCount: operationCount,
                 bakeCount: bakeCount, contacts: contacts, bakedOperations: bakedOperations, owed: owed, parity: parity,
                 quarter: quarter, coarse: coarse, spreadLastTime: spreadLastTime, stale: stale, fieldKey: fieldKey, base: base, baked: baked,
                 region: region, bakeStrip: bakeStrip, bakeSize: bakeSize, driftShown: driftShown, baseTime: baseTime,
                 bakeTime: bakeTime, dropsLaid: dropsLaid, extraColours: extraColours, tableFullNoticed: tableFullNoticed)
    }

    func restoreCPU(_ state: Any) {
        guard let s = state as? CPUState else { preconditionFailure("Not a marbling state") }
        material = s.material
        params = s.params
        time = s.time
        operations = s.operations
        operationCount = s.operationCount
        bakeCount = s.bakeCount
        contacts = s.contacts
        bakedOperations = s.bakedOperations
        owed = s.owed
        parity = s.parity
        quarter = s.quarter
        coarse = s.coarse
        spreadLastTime = s.spreadLastTime
        stale = s.stale
        fieldKey = s.fieldKey
        base = s.base
        baked = s.baked
        region = s.region
        bakeStrip = s.bakeStrip
        bakeSize = s.bakeSize
        driftShown = s.driftShown
        baseTime = s.baseTime
        bakeTime = s.bakeTime
        dropsLaid = s.dropsLaid
        extraColours = s.extraColours
        tableFullNoticed = s.tableFullNoticed
        // Step PF1: the textures are the snapshot's; a drag's frames before it are not redone.
        dragKey = nil
        replays.removeAll()
        invalidated = encodes + 1
        stylusTouched = nil
        stylusRedo = 0
        busyNumber = nil
        busyMapTop = nil
        settleOwed = false
    }

    /// The upload rings, written before every pass that reads them, and the colour table as drawn
    /// (written from `extraColours` before it is read).
    /// Step PF1: the drag cache and the replays' lists, used only within a drag.
    /// Step PF3: the busy frames' position maps, used only within a drag.
    var transientResources: [AnyObject] { [operationBuffer, pointBuffer, tableBuffer, dragCache, replayOperations, replayPoints] + busyMaps }
}

// The state hash dumps every operation: a pull that does not alternate dumps as it did before
// step 4.3, so marbling hashes with default settings are unchanged.
extension MarblingSimulation.Path: CustomReflectable {
    var customMirror: Mirror {
        var children: [(String, Any)] = [("points", points), ("lengths", lengths), ("tines", tines), ("shift", shift),
                                         ("falloff", falloff), ("spacing", spacing)]
        if alternate { children.append(("alternate", alternate)) }
        children.append(("since", since))
        return Mirror(self, children: children.map { (label: Optional($0.0), value: $0.1) }, displayStyle: .struct)
    }
}

// MARK: - File state (step 4.7)

extension MarblingSimulation.Shape: Codable {}
extension MarblingSimulation.Path: Codable {}
extension MarblingSimulation.Operation: Codable {}

extension MarblingSimulation: FileStateCarrier {
    private struct FileOwed: Codable {
        var whole: Bool
        var low: SIMD2<Float>?
        var high: SIMD2<Float>?
        var drag: Int?
        var motion: Bool
    }

    private struct FileKey: Codable {
        var number: Int
        var count: Int
        var last: SIMD2<Float>
        var head: Float
    }

    private struct FileState: Codable {
        var material: MaterialParams
        var params: MarblingParams
        var time: Double
        var operations: [Operation]
        var operationCount: Int
        var bakeCount: Int
        var contacts: [UInt64: Int]
        var bakedOperations: Int
        var owed: [FileOwed]
        var parity: Int
        var quarter: Int
        var coarse: [Bool]
        var spreadLastTime: Bool
        /// Step MK1; absent in older files: 0.
        var stale: Float?
        var fieldKey: FileKey?
        var base: String
        var baked: String
        var region: Int
        var bakeStrip: Int?
        var bakeSize: Int
        var driftShown: Double
        var baseTime: Double
        var bakeTime: Double
        var dropsLaid: UInt64
        /// The colour table in index order, sRGB hexes (step C3); absent in older files: the
        /// palette only.
        var colourTable: [UInt32]?
        /// The base's label: base and baked are put the same way round before the layout is
        /// taken (the state hash reads the labels).
        var baseLabel: String
    }

    func fileState(_ state: Any, places: StatePlaces) throws -> Data {
        guard let s = state as? CPUState else { throw ArtworkStateError.notAState }
        let owed = s.owed.map { FileOwed(whole: $0.whole, low: $0.box?.low, high: $0.box?.high, drag: $0.drag, motion: $0.motion) }
        let key = s.fieldKey.map { FileKey(number: $0.number, count: $0.count, last: $0.last, head: $0.head) }
        let file = FileState(material: s.material, params: s.params, time: s.time, operations: s.operations,
                             operationCount: s.operationCount, bakeCount: s.bakeCount, contacts: s.contacts,
                             bakedOperations: s.bakedOperations, owed: owed, parity: s.parity, quarter: s.quarter,
                             coarse: s.coarse, spreadLastTime: s.spreadLastTime, stale: s.stale, fieldKey: key,
                             base: try places.place(of: s.base), baked: try places.place(of: s.baked), region: s.region,
                             bakeStrip: s.bakeStrip, bakeSize: s.bakeSize, driftShown: s.driftShown, baseTime: s.baseTime,
                             bakeTime: s.bakeTime, dropsLaid: s.dropsLaid, colourTable: s.params.palette + s.extraColours,
                             baseLabel: s.base.label ?? "")
        return try JSONEncoder().encode(file)
    }

    func prepare(forFile data: Data) throws {
        let s = try JSONDecoder().decode(FileState.self, from: data)
        if base.label != s.baseLabel { (base, baked) = (baked, base) }
        guard base.label == s.baseLabel else { throw ArtworkStateError.layoutMismatch }
    }

    func cpuState(fromFile data: Data, places: StatePlaces) throws -> Any {
        let s = try JSONDecoder().decode(FileState.self, from: data)
        let owed = s.owed.map { o in
            Owed(whole: o.whole, box: o.low.flatMap { low in o.high.map { (low: low, high: $0) } }, drag: o.drag, motion: o.motion)
        }
        let key = s.fieldKey.map { FieldKey(number: $0.number, count: $0.count, last: $0.last, head: $0.head) }
        return CPUState(material: s.material, params: s.params, time: s.time, operations: s.operations,
                        operationCount: s.operationCount, bakeCount: s.bakeCount, contacts: s.contacts,
                        bakedOperations: s.bakedOperations, owed: owed, parity: s.parity, quarter: s.quarter,
                        coarse: s.coarse, spreadLastTime: s.spreadLastTime, stale: s.stale ?? 0, fieldKey: key,
                        base: try places.texture(at: s.base), baked: try places.texture(at: s.baked), region: s.region,
                        bakeStrip: s.bakeStrip, bakeSize: s.bakeSize, driftShown: s.driftShown, baseTime: s.baseTime,
                        bakeTime: s.bakeTime, dropsLaid: s.dropsLaid,
                        extraColours: Array((s.colourTable ?? s.params.palette).dropFirst(s.params.palette.count)),
                        tableFullNoticed: false)
    }
}
