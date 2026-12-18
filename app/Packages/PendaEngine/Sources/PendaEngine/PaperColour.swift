import Foundation
import Metal
import simd

/// What a stroke paints with on paper and silk once a colour is picked (step C4b).
public enum PaintColourStatus: Sendable, Equatable {
    /// The picked colour itself (or no colour picked).
    case exact
    /// All four slots hold wet paint: strokes paint with this, the live colour nearest the picked
    /// one in OKLab, until a slot is dry enough to lock.
    case nearestWhileWet(PaintColour)
}

/// Must match SlotFold in Surface.metal.
struct SlotFold {
    var absorption: SIMD4<Float>
    var saturation: SIMD4<Float>
    /// x: the locked channel, y: the colour's index in the folded table (1...).
    var which: SIMD4<Float>
}

/// A slot check's result (step C4b): bit j set where slot j may not be locked. Read once its
/// command buffer has completed.
private final class SlotCheck {
    let flags: any MTLBuffer
    let step: Int
    let commandBuffer: any MTLCommandBuffer

    init(flags: any MTLBuffer, step: Int, commandBuffer: any MTLCommandBuffer) {
        self.flags = flags
        self.step = step
        self.commandBuffer = commandBuffer
    }

    var result: UInt32? {
        guard commandBuffer.status == .completed else { return nil }
        return flags.contents().load(as: UInt32.self)
    }
}

/// The paper's four ink slots with free colour (step C4b, docs/15 section 3, option B): which ink
/// each slot holds, which slot a picked colour paints with, and the locked paint.
///
/// A class, so the state layout (StateResources.layout) does not walk into it: its CPU state goes
/// into the surface's (`state`, step C4c) and its locked layers are walked as the surface's own
/// (`SurfaceSimulation.lockedLayers`).
final class PaperSlotAllocator {
    static let channels = 4

    private let device: any MTLDevice
    private let checkPipeline: any MTLComputePipelineState
    private let lockPipeline: any MTLComputePipelineState
    private let foldPipeline: any MTLComputePipelineState
    private let zeroPipeline: any MTLComputePipelineState

    /// The material's (or the host's) inks: the slots' inks before any colour is picked.
    private(set) var baseInks: [InkSlot]
    /// The ink each slot holds now.
    private(set) var slotInks: [InkSlot]
    /// Slots given a free colour (their ink is no longer the base one).
    private(set) var allocated = [Bool](repeating: false, count: 4)
    /// Slots that have had paint laid since the last clear or lock.
    private var holdsPaint = [Bool](repeating: false, count: 4)
    /// The step each slot was last painted in.
    private var lastPaintStep = [Int](repeating: -1, count: 4)
    /// When each slot was last picked (0: never).
    private var lastPicked = [Int](repeating: 0, count: 4)
    private var pickCount = 0

    /// The picked colour, nil: none (strokes use the host's slot).
    private(set) var picked: PaintColour?
    private var pickedInk: InkSlot?
    /// The picked colour has its slot.
    private var resolved = true
    /// The slot strokes paint with while a colour is picked.
    private(set) var strokeSlot: Int?
    private(set) var status: PaintColourStatus = .exact
    /// A lock may happen while nothing touches the paper (step C4c): only after a pick, never
    /// after an undo, redo or opening, which put a state back without asking for a slot.
    private var mayLockWhileIdle = false

    private var checks: [SlotCheck] = []

    /// Locked Paint: four frozen channels (made at the first lock).
    private(set) var locked: (any MTLTexture)?
    private(set) var lockedInks = [InkSlot?](repeating: nil, count: 4)
    /// Locked channels, oldest first.
    private var lockOrder: [Int] = []
    /// Locked Absorbance (made at the first fold): rgb the folded colours' absorbance, a the
    /// dominant colour's index in `foldedInks` (1...).
    private(set) var folded: (any MTLTexture)?
    private(set) var foldedInks: [InkSlot] = []
    private(set) var lockCount = 0
    private(set) var foldCount = 0

    enum Operation {
        case zero(any MTLTexture)
        case lock(slot: Int, channel: Int)
        case fold(SlotFold)
    }
    /// GPU work waiting to be encoded (the host encodes it in the frame that resolved it).
    private var operations: [Operation] = []
    private let gridSize: GridSize

    init(device: any MTLDevice, library: any MTLLibrary, size: GridSize, inks: [InkSlot]) throws {
        func make(_ name: String) throws -> any MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw PendaEngineError.shaderFunctionMissing(name) }
            return try device.makeComputePipelineState(function: function)
        }
        self.device = device
        checkPipeline = try make("surfaceSlotCheck")
        lockPipeline = try make("surfaceLockSlot")
        foldPipeline = try make("surfaceFoldLocked")
        zeroPipeline = try make("surfaceZero")
        gridSize = size
        baseInks = Self.four(inks)
        slotInks = baseInks
    }

    private static func four(_ inks: [InkSlot]) -> [InkSlot] {
        (0..<4).map { $0 < inks.count ? inks[$0] : InkSlot(colorHex: 0xFFFFFF, mode: .absorb, weight: 0) }
    }

    var hasLocks: Bool { locked != nil }

    // MARK: State (step C4c)

    /// Everything here a step carries on, for undo (the surface's CPU state holds it). The textures
    /// are the locked layers as they are now: undo puts their bytes back through the layout.
    struct State {
        var slotInks: [InkSlot]
        var allocated: [Bool]
        var holdsPaint: [Bool]
        var lastPaintStep: [Int]
        var lastPicked: [Int]
        var pickCount: Int
        var picked: PaintColour?
        var pickedInk: InkSlot?
        var resolved: Bool
        var strokeSlot: Int?
        var status: PaintColourStatus
        var locked: (any MTLTexture)?
        var lockedInks: [InkSlot?]
        var lockOrder: [Int]
        var folded: (any MTLTexture)?
        var foldedInks: [InkSlot]
        var lockCount: Int
        var foldCount: Int
        var operations: [Operation]

        /// No free colour in any slot and nothing locked: the picture is drawn, and the state
        /// hashed, exactly as before step C4b (the state hash leaves this state out then).
        var isUnused: Bool { !allocated.contains(true) && locked == nil && folded == nil }
    }

    var state: State {
        State(slotInks: slotInks, allocated: allocated, holdsPaint: holdsPaint, lastPaintStep: lastPaintStep,
              lastPicked: lastPicked, pickCount: pickCount, picked: picked, pickedInk: pickedInk, resolved: resolved,
              strokeSlot: strokeSlot, status: status, locked: locked, lockedInks: lockedInks, lockOrder: lockOrder,
              folded: folded, foldedInks: foldedInks, lockCount: lockCount, foldCount: foldCount, operations: operations)
    }

    /// Puts `state` back (undo, redo, opening a file). Checks made before belong to another state,
    /// and a colour still waiting for a slot gets one at the next stroke's start, not while idle.
    func restore(_ state: State) {
        reserved = [:]
        slotInks = state.slotInks
        allocated = state.allocated
        holdsPaint = state.holdsPaint
        lastPaintStep = state.lastPaintStep
        lastPicked = state.lastPicked
        pickCount = state.pickCount
        picked = state.picked
        pickedInk = state.pickedInk
        resolved = state.resolved
        strokeSlot = state.strokeSlot
        status = state.status
        locked = state.locked
        lockedInks = state.lockedInks
        lockOrder = state.lockOrder
        folded = state.folded
        foldedInks = state.foldedInks
        lockCount = state.lockCount
        foldCount = state.foldCount
        operations = state.operations
        checks = []
        mayLockWhileIdle = false
    }

    /// The state in an artwork file (step C4c): the layers' bytes are saved with the surface's.
    struct FileState: Codable {
        var slotInks: [InkSlot]
        var allocated: [Bool]
        var holdsPaint: [Bool]
        var lastPaintStep: [Int]
        var lastPicked: [Int]
        var pickCount: Int
        var picked: PaintColour?
        var resolved: Bool
        var strokeSlot: Int?
        /// The live colour strokes paint with while every slot is wet; nil: the picked one.
        var nearest: PaintColour?
        var lockedInks: [InkSlot?]
        var lockOrder: [Int]
        var foldedInks: [InkSlot]
        var lockCount: Int
        var foldCount: Int
        var hasLocked: Bool
        var hasFolded: Bool
    }

    /// `state` for a file; nil while it is unused (the file is then as before step C4c). Locks and
    /// folds are encoded in the frame that makes them, so none waits when a state is saved.
    static func fileState(_ state: State) throws -> FileState? {
        guard !state.isUnused || state.picked != nil else { return nil }
        guard state.operations.isEmpty else { throw ArtworkStateError.busy }
        var nearest: PaintColour?
        if case let .nearestWhileWet(colour) = state.status { nearest = colour }
        return FileState(slotInks: state.slotInks, allocated: state.allocated, holdsPaint: state.holdsPaint,
                         lastPaintStep: state.lastPaintStep, lastPicked: state.lastPicked, pickCount: state.pickCount,
                         picked: state.picked, resolved: state.resolved, strokeSlot: state.strokeSlot, nearest: nearest,
                         lockedInks: state.lockedInks, lockOrder: state.lockOrder, foldedInks: state.foldedInks,
                         lockCount: state.lockCount, foldCount: state.foldCount, hasLocked: state.locked != nil,
                         hasFolded: state.folded != nil)
    }

    /// Before a file's layout is taken: its locked layers made (their bytes come from the file),
    /// or none.
    func prepareLayers(locked hasLocked: Bool, folded hasFolded: Bool) throws {
        func layer(_ wanted: Bool, _ current: (any MTLTexture)?, _ label: String) throws -> (any MTLTexture)? {
            guard wanted else { return nil }
            if let current { return current }
            guard let texture = makeLayer(label) else { throw ArtworkStateError.noStaging }
            return texture
        }
        locked = try layer(hasLocked, locked, "Locked Paint")
        folded = try layer(hasFolded, folded, "Locked Absorbance")
    }

    /// A file's state, with the layers `prepareLayers` made.
    func state(fromFile file: FileState) -> State {
        State(slotInks: file.slotInks, allocated: file.allocated, holdsPaint: file.holdsPaint,
              lastPaintStep: file.lastPaintStep, lastPicked: file.lastPicked, pickCount: file.pickCount, picked: file.picked,
              pickedInk: file.picked?.inkSlot(), resolved: file.resolved, strokeSlot: file.strokeSlot,
              status: file.nearest.map { .nearestWhileWet($0) } ?? .exact, locked: locked, lockedInks: file.lockedInks,
              lockOrder: file.lockOrder, folded: folded, foldedInks: file.foldedInks, lockCount: file.lockCount,
              foldCount: file.foldCount, operations: [])
    }

    // MARK: Inks and paint

    /// New base inks (a material or palette change): every slot takes its base ink again and the
    /// locked paint goes (the host clears or recolours the picture with it).
    func setBaseInks(_ inks: [InkSlot]) {
        baseInks = Self.four(inks)
        slotInks = baseInks
        allocated = [Bool](repeating: false, count: 4)
        reserved = [:]
        dropLocks()
        if let picked { pick(picked, step: 0) }
    }

    /// The picture was cleared: no slot holds paint, nothing is locked.
    func cleared() {
        reserved = [:]
        holdsPaint = [Bool](repeating: false, count: 4)
        lastPaintStep = [Int](repeating: -1, count: 4)
        dropLocks()
        if picked != nil {
            resolved = false
            resolve(atStrokeStart: false)
        }
    }

    /// A file saved without slot state was opened (before step C4c, or with no colour picked): its
    /// paint is in the base inks' slots, so every slot takes its base ink and is taken to hold
    /// paint; no colour is picked.
    func opened() {
        reserved = [:]
        slotInks = baseInks
        allocated = [Bool](repeating: false, count: 4)
        holdsPaint = [Bool](repeating: true, count: 4)
        lastPaintStep = [Int](repeating: -1, count: 4)
        lastPicked = [Int](repeating: 0, count: 4)
        pickCount = 0
        picked = nil
        pickedInk = nil
        resolved = true
        strokeSlot = nil
        status = .exact
        lockCount = 0
        foldCount = 0
        mayLockWhileIdle = false
        dropLocks()
    }

    private func dropLocks() {
        locked = nil
        folded = nil
        lockedInks = [InkSlot?](repeating: nil, count: 4)
        lockOrder = []
        foldedInks = []
        operations = []
        checks = []
    }

    /// Paint was laid in `slot` in `step`.
    func painted(slot: Int, step: Int) {
        guard (0..<4).contains(slot) else { return }
        reserved[slot] = nil
        holdsPaint[slot] = true
        lastPaintStep[slot] = step
    }

    // MARK: Picking

    /// Picks `colour` (nil: none, strokes use the host's slot): a slot holding that colour, else an
    /// empty slot, else a locked one (once a check shows one dry), else the fallback.
    func pick(_ colour: PaintColour?, step: Int) {
        picked = colour
        guard let colour else {
            pickedInk = nil
            resolved = true
            strokeSlot = nil
            status = .exact
            mayLockWhileIdle = false
            return
        }
        pickedInk = colour.inkSlot()
        resolved = false
        mayLockWhileIdle = true
        // Only checks made after this pick count (so the pick itself never locks).
        checks = []
        resolve(atStrokeStart: false)
    }

    // MARK: Step FX1: two hands at once

    /// Slots reserved for a colour another stroke owner paints (rules 1 and 2, as a first stroke
    /// takes one), with the ink and flag each had before; until paint is laid in one (it is then an
    /// ordinary slot) or the reservation is released. The picked colour's rule 2 never takes one.
    private(set) var reserved: [Int: (ink: InkSlot, allocated: Bool)] = [:]

    /// A slot for `colour` while another colour is the active one, as a first stroke would take
    /// it: the slot holding it (rule 1), else an empty one no stroke paints now (rule 2), held for
    /// it. Nil: every slot holds paint (the fallback; a lock is the picked colour's alone).
    func reserve(_ colour: PaintColour) -> Int? {
        let ink = colour.inkSlot()
        if let same = slotInks.firstIndex(where: { $0.colorHex == ink.colorHex }) { return same }
        guard let empty = leastRecentlyPicked((0..<4).filter { !holdsPaint[$0] && $0 != strokeSlot && reserved[$0] == nil })
        else { return nil }
        reserved[empty] = (slotInks[empty], allocated[empty])
        slotInks[empty] = ink
        allocated[empty] = ink != baseInks[empty]
        pickCount += 1
        lastPicked[empty] = pickCount
        return empty
    }

    /// Reservations no paint was laid in give their slots back (the picked colour's own stays).
    func releaseReservations() {
        for (slot, before) in reserved where slot != strokeSlot {
            slotInks[slot] = before.ink
            allocated[slot] = before.allocated
        }
        reserved = [:]
    }

    /// For a stroke owner with no slot: the live slot nearest its colour, and that colour.
    func nearestSlot(for colour: PaintColour) -> (slot: Int, hex: UInt32) {
        let lab = OKLab.lab(fromSRGBHex: colour.inkSlot().colorHex)
        let nearest = (0..<4).min { a, b in
            simd_length_squared(OKLab.lab(fromSRGBHex: slotInks[a].colorHex) - lab)
                < simd_length_squared(OKLab.lab(fromSRGBHex: slotInks[b].colorHex) - lab)
        } ?? 0
        return (nearest, slotInks[nearest].colorHex & 0xFF_FFFF)
    }

    /// Step HM2: the slot already holding `colour`'s ink (rule 1, read only), for a stroke that
    /// starts while another colour is the active one.
    func heldSlot(for colour: PaintColour) -> Int? {
        let ink = colour.inkSlot()
        return slotInks.firstIndex { $0.colorHex == ink.colorHex }
    }

    /// A slot check is wanted: a picked colour waits for a slot.
    var wantsCheck: Bool { !resolved && pickedInk != nil }

    /// Whether `resolve(atStrokeStart:)` would lock a slot now (the host then takes the state
    /// before, as an undo step of its own).
    func wouldLock(atStrokeStart: Bool) -> Bool {
        guard !resolved, let ink = pickedInk, atStrokeStart || mayLockWhileIdle,
              !slotInks.contains(where: { $0.colorHex == ink.colorHex }), !holdsPaint.contains(false) else { return false }
        return lockableSlot() != nil && channelAvailable
    }

    /// Applies the pick rule again: rules 1 and 2, then rule 3 with the latest completed check (at
    /// a stroke's start, or while idle after a pick), else the fallback.
    func resolve(atStrokeStart: Bool) {
        guard !resolved, let ink = pickedInk else { return }
        if let same = slotInks.firstIndex(where: { $0.colorHex == ink.colorHex }) {
            use(same)
            return
        }
        if let empty = leastRecentlyPicked((0..<4).filter { !holdsPaint[$0] && reserved[$0] == nil }) {
            assign(ink, to: empty)
            return
        }
        if atStrokeStart || mayLockWhileIdle, channelAvailable, let slot = lockableSlot(), let channel = channelForLock() {
            operations.append(.lock(slot: slot, channel: channel))
            lockedInks[channel] = slotInks[slot]
            lockOrder.append(channel)
            lockCount += 1
            holdsPaint[slot] = false
            assign(ink, to: slot)
            return
        }
        // The fallback: the live slot nearest in OKLab; existing paint is never recoloured.
        let lab = OKLab.lab(fromSRGBHex: ink.colorHex)
        let nearest = (0..<4).min { a, b in
            simd_length_squared(OKLab.lab(fromSRGBHex: slotInks[a].colorHex) - lab)
                < simd_length_squared(OKLab.lab(fromSRGBHex: slotInks[b].colorHex) - lab)
        } ?? 0
        strokeSlot = nearest
        status = .nearestWhileWet(PaintColour(hex: slotInks[nearest].colorHex & 0xFF_FFFF,
                                              materialID: picked?.materialID ?? ""))
    }

    /// The least recently picked slot the latest completed check shows dry, painted before it.
    private func lockableSlot() -> Int? {
        guard let check = checks.last(where: { $0.result != nil }), let flags = check.result else { return nil }
        checks.removeAll { $0.step < check.step }
        return leastRecentlyPicked((0..<4).filter {
            flags & (1 << UInt32($0)) == 0 && holdsPaint[$0] && lastPaintStep[$0] <= check.step
        })
    }

    /// A locked channel can be had: none made yet, one free, or an absorbing one to fold.
    private var channelAvailable: Bool {
        locked == nil || lockedInks.contains { $0 == nil } || lockOrder.contains { Self.absorbs(lockedInks[$0]) }
    }

    private static func absorbs(_ ink: InkSlot?) -> Bool {
        if case .absorb? = ink?.mode { return true }
        return false
    }

    private func leastRecentlyPicked(_ slots: [Int]) -> Int? {
        slots.min { (lastPicked[$0], $0) < (lastPicked[$1], $1) }
    }

    private func use(_ slot: Int) {
        pickCount += 1
        lastPicked[slot] = pickCount
        strokeSlot = slot
        resolved = true
        status = .exact
    }

    private func assign(_ ink: InkSlot, to slot: Int) {
        slotInks[slot] = ink
        allocated[slot] = ink != baseInks[slot]
        use(slot)
    }

    /// A free locked channel, or one freed by folding the oldest absorbing locked colour into the
    /// locked absorbance; nil if every locked channel holds a scattering colour (they are not
    /// folded: the absorbance cannot hold a scattering colour).
    private func channelForLock() -> Int? {
        if locked == nil, let texture = makeLayer("Locked Paint") {
            locked = texture
            operations.append(.zero(texture))
        }
        guard locked != nil else { return nil }
        if let free = (0..<Self.channels).first(where: { lockedInks[$0] == nil }) { return free }
        guard let oldest = lockOrder.first(where: { Self.absorbs(lockedInks[$0]) }), let ink = lockedInks[oldest] else { return nil }
        if folded == nil, let texture = makeLayer("Locked Absorbance") {
            folded = texture
            operations.append(.zero(texture))
        }
        guard folded != nil else { return nil }
        foldedInks.append(ink)
        operations.append(.fold(SlotFold(absorption: InkPresenter.absorption(ink), saturation: InkPresenter.saturation(ink),
                                         which: SIMD4(Float(oldest), Float(foldedInks.count), 0, 0))))
        foldCount += 1
        lockedInks[oldest] = nil
        lockOrder.removeAll { $0 == oldest }
        return oldest
    }

    private func makeLayer(_ label: String) -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: gridSize.width,
                                                                  height: gridSize.height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        let texture = device.makeTexture(descriptor: descriptor)
        texture?.label = label
        if texture == nil { EngineLog.logger.error("\(label, privacy: .public) could not be made: no lock") }
        return texture
    }

    // MARK: GPU

    /// The check over the active region (after the step's transport and spread, so it sees the
    /// step's result), when a picked colour waits for a slot.
    func encodeCheck(encoder: any MTLComputeCommandEncoder, water: any MTLTexture, damp: any MTLTexture,
                     pigment: any MTLTexture, deposit: any MTLTexture, step: Int, commandBuffer: any MTLCommandBuffer,
                     dispatchRegion: (any MTLComputeCommandEncoder, Int) -> Void) {
        guard wantsCheck, let flags = device.makeBuffer(length: 16, options: .storageModeShared) else { return }
        memset(flags.contents(), 0, 16)
        flags.label = "Slot Check"
        encoder.setComputePipelineState(checkPipeline)
        encoder.setTexture(water, index: 0)
        encoder.setTexture(damp, index: 1)
        encoder.setTexture(pigment, index: 2)
        encoder.setTexture(deposit, index: 3)
        encoder.setBuffer(flags, offset: 0, index: 0)
        dispatchRegion(encoder, 1)
        checks.append(SlotCheck(flags: flags, step: step, commandBuffer: commandBuffer))
        if checks.count > 8 { checks.removeFirst(checks.count - 8) }
    }

    /// Whether locks or folds wait to be encoded.
    var hasOperations: Bool { !operations.isEmpty }

    /// The waiting locks and folds, in order.
    func encodeOperations(encoder: any MTLComputeCommandEncoder, deposit: PingPongTexture, fixed: PingPongTexture) {
        let threads = MTLSize(width: 16, height: 16, depth: 1)
        let grid = MTLSize(width: gridSize.width, height: gridSize.height, depth: 1)
        for operation in operations {
            switch operation {
            case let .zero(texture):
                encoder.setComputePipelineState(zeroPipeline)
                encoder.setTexture(texture, index: 0)
                encoder.dispatchThreads(grid, threadsPerThreadgroup: threads)
            case let .fold(fold):
                guard let locked, let folded else { continue }
                var fold = fold
                encoder.setComputePipelineState(foldPipeline)
                encoder.setTexture(locked, index: 0)
                encoder.setTexture(folded, index: 1)
                encoder.setBytes(&fold, length: MemoryLayout<SlotFold>.stride, index: 0)
                encoder.dispatchThreads(grid, threadsPerThreadgroup: threads)
            case let .lock(slot, channel):
                guard let locked else { continue }
                var which = SIMD2<UInt32>(UInt32(slot), UInt32(channel))
                encoder.setComputePipelineState(lockPipeline)
                encoder.setTexture(deposit.read, index: 0)
                encoder.setTexture(deposit.write, index: 1)
                encoder.setTexture(fixed.read, index: 2)
                encoder.setTexture(fixed.write, index: 3)
                encoder.setTexture(locked, index: 4)
                encoder.setBytes(&which, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 0)
                encoder.dispatchThreads(grid, threadsPerThreadgroup: threads)
            }
        }
        operations = []
    }

    // MARK: Presenting

    /// The final pass's slot values (PaperSlots in Present.metal: absorption, saturation and scatter
    /// of the four live slots, then of the four locked channels, then which folded colours show)
    /// for the inks `view` shows, and whether the general slots are needed. A slot keeping its base
    /// ink is drawn exactly as before step C4b: slots 1 to 3 absorb only, slot 4 scatters only.
    ///
    /// Separations (step C4c): `.only(0...3)` a live slot, `.only(4...7)` a locked channel,
    /// `.only(8...)` the folded colour of index n − 7.
    func slotValues(_ view: InkView) -> (values: [SIMD4<Float>], general: Bool) {
        let live = view.slots(slotInks)
        var absorption = live.map(InkPresenter.absorption), saturation = live.map(InkPresenter.saturation)
        var scatter = live.map(InkPresenter.scatter)
        if !allocated[3] {
            absorption[3] = .zero
            saturation[3] = .zero
        }
        for slot in 0..<3 where !allocated[slot] { scatter[slot] = .zero }
        let general = (allocated[3] && absorption[3] != .zero) || (0..<3).contains { allocated[$0] && scatter[$0].w != 0 }
        func shown(_ channel: Int) -> Bool {
            if case let .only(kept) = view { return kept == 4 + channel }
            return view == .all
        }
        let lockedAbsorption = lockedInks.enumerated().map { m, ink in ink.map { shown(m) ? InkPresenter.absorption($0) : .zero } ?? .zero }
        let lockedSaturation = lockedInks.enumerated().map { m, ink in ink.map { shown(m) ? InkPresenter.saturation($0) : .zero } ?? .zero }
        let lockedScatter = lockedInks.enumerated().map { m, ink in ink.map { shown(m) ? InkPresenter.scatter($0) : .zero } ?? .zero }
        var foldedView = SIMD4<Float>.zero
        switch view {
        case .all: break
        case .none: foldedView = SIMD4(1, -1, 0, 0)
        case let .only(kept): foldedView = SIMD4(1, kept >= 8 ? Float(kept - 7) : -1, 0, 0)
        }
        return (absorption + saturation + scatter + lockedAbsorption + lockedSaturation + lockedScatter + [foldedView], general)
    }
}
