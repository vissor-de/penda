import Compression
import Foundation
import Metal

// Undo and redo (step 3.57): one gesture is one step. At a gesture's start the active
// simulation's whole state is copied by the GPU into a staging buffer, in the same command buffer
// as the frame, before the frame's own work; the copy is compressed (LZ4) on a background queue
// once the GPU is done. Undo puts a state back by decompressing it and copying it into the same
// textures and buffers in one frame, with the CPU state alongside. Snapshots, not replay: a
// restored state continues exactly as the original did.

/// The name of the gesture `tool` makes on `material`, as the Edit menu shows it.
public enum GestureName {
    public static func of(_ tool: Tool, material: MaterialParams) -> String {
        switch tool {
        case let .brush(type): type == .knife ? "Knife Stroke" : "Brush Stroke"
        case .pen: "Pen Stroke"
        case .pencil: "Pencil Stroke"
        case .blot: "Blot"
        case .resist: "Resist Line"
        case .dropper: material.oil != nil ? "Oil Drop" : "Drop"
        case .finger: material.marbling != nil ? "Stylus Pull" : "Finger Drag"
        case .comb: "Rake Pull"
        }
    }
}

/// Finds gestures starting: a contact that touches down.
struct GestureTracker {
    private var down: Set<UInt64> = []

    /// True while a contact is down: a gesture is under way (step 3.60: no tier change then).
    var isActive: Bool { !down.isEmpty }

    /// The first gesture that starts among `events`, by name, or nil.
    mutating func start(in events: [ContactEvent], material: MaterialParams) -> String? {
        var name: String?
        for event in events {
            switch event {
            case let .update(contact):
                if contact.touching {
                    if down.insert(contact.id).inserted, name == nil {
                        name = GestureName.of(contact.tool, material: material)
                    }
                } else {
                    down.remove(contact.id)
                }
            case let .ended(id, _):
                down.remove(id)
            }
        }
        return name
    }
}

/// A buffer handed to a completion handler (Metal buffers are thread-safe to pass on).
private final class HeldBuffer: @unchecked Sendable {
    let buffer: any MTLBuffer
    init(_ buffer: any MTLBuffer) { self.buffer = buffer }
}

/// Shared staging buffers, kept for reuse by length.
final class StagingPool: @unchecked Sendable {
    private let device: any MTLDevice
    private let lock = NSLock()
    private var free: [Int: [any MTLBuffer]] = [:]
    /// Free buffers kept per length: with the newest step's ready bytes, an undo has both the
    /// stagings it needs (the state now, for redo, and the one it restores) without new memory.
    static let keep = 1

    /// Writes warm buffers once on the GPU too, so its first copy into or out of one is not slowed
    /// by mapping it.
    private let warmQueue: (any MTLCommandQueue)?

    init(device: any MTLDevice) {
        self.device = device
        warmQueue = device.makeCommandQueue()
        warmQueue?.label = "Undo Warm-up"
    }

    func take(_ length: Int) -> (any MTLBuffer)? {
        lock.lock()
        let reused = free[length]?.popLast()
        lock.unlock()
        if let reused { return reused }
        let buffer = device.makeBuffer(length: max(length, 256), options: .storageModeShared)
        buffer?.label = "Undo Staging"
        return buffer
    }

    /// Makes free buffers of `length` until `count` are ready, each written once so its pages are
    /// in memory before an undo needs them.
    func warm(_ length: Int, count: Int) {
        while true {
            lock.lock()
            let ready = free[length, default: []].count
            lock.unlock()
            guard ready < count, let buffer = device.makeBuffer(length: max(length, 256), options: .storageModeShared) else { return }
            buffer.label = "Undo Staging"
            memset(buffer.contents(), 0, buffer.length)
            if let commands = warmQueue?.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() {
                blit.fill(buffer: buffer, range: 0..<buffer.length, value: 0)
                blit.endEncoding()
                commands.commit()
                commands.waitUntilCompleted()
            }
            give(buffer)
        }
    }

    var freeBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return free.values.joined().reduce(0) { $0 + $1.length }
    }

    func give(_ buffer: any MTLBuffer) {
        lock.lock()
        defer { lock.unlock() }
        if free[buffer.length, default: []].count < Self.keep {
            free[buffer.length, default: []].append(buffer)
        }
    }
}

/// One captured state: its layout, its CPU values, and its bytes, raw in a staging buffer until
/// they are compressed, then LZ4 chunks. The newest undo step also keeps its raw bytes ready (made
/// again in the background after an undo), so an undo copies them back without decompressing.
final class StateSnapshot: @unchecked Sendable {
    let layout: StateLayout
    let cpu: [Any]
    private let lock = NSLock()
    private var raw: (any MTLBuffer)?
    private var chunks: [Data] = []
    private var isDone = false
    /// Whether the raw bytes are kept ready, and whether they are being made.
    private var wantsRaw = false
    private var preparing = false
    /// Set when the compressed chunks are ready.
    let compressed = DispatchGroup()
    /// Bytes as a 4 MiB chunk is compressed.
    static let chunk = 4 << 20

    /// Staging ranges a lean capture left to the CPU to set to zero (empty channels, step 3.58),
    /// set once the GPU is done, before the bytes are first used.
    private var zero: [Range<Int>]

    init(layout: StateLayout, cpu: [Any], raw: any MTLBuffer, zero: [Range<Int>] = []) {
        self.layout = layout
        self.cpu = cpu
        self.raw = raw
        self.zero = zero
        compressed.enter()
    }

    /// Gives up its raw bytes to be the next capture's base (step 3.58), if they are compressed
    /// already (its history step no longer needs them); nil otherwise.
    func handOverRaw() -> (any MTLBuffer)? {
        lock.lock()
        defer { lock.unlock() }
        guard isDone, !preparing, let buffer = raw else { return nil }
        raw = nil
        wantsRaw = false
        return buffer
    }

    /// Sets the zero ranges (the GPU work done).
    func complete() {
        lock.lock()
        let ranges = zero
        zero = []
        let target = raw
        lock.unlock()
        guard let target, !ranges.isEmpty else { return }
        let address = Int(bitPattern: target.contents())
        DispatchQueue.concurrentPerform(iterations: ranges.count) { index in
            let range = ranges[index]
            memset(UnsafeMutableRawPointer(bitPattern: address)!.advanced(by: range.lowerBound), 0, range.count)
        }
    }

    /// Bytes the history holds for it: compressed size once compressed, else the raw staging.
    /// (Raw bytes kept ready are staging, counted apart.)
    var bytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return isDone ? chunks.reduce(0) { $0 + $1.count } : layout.length
    }

    var isCompressed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isDone
    }

    /// Whether its raw bytes are ready now (tests).
    var isReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        return raw != nil
    }

    func withRaw(_ body: (any MTLBuffer) -> Void) {
        complete()
        if let raw { body(raw) }
    }

    /// SHA-256 of the raw bytes (a capture made with `compress: false`, its GPU work done) and of
    /// the CPU state; the staging goes back to `pool`.
    func hashAndRelease(pool: StagingPool, skipping: Set<String> = []) -> String {
        complete()
        guard let raw else { preconditionFailure("No raw bytes to hash") }
        let digest = StateResources.hash(raw, layout: layout, cpu: cpu, skipping: skipping)
        self.raw = nil
        isDone = true
        pool.give(raw)
        compressed.leave()
        return digest
    }

    /// Gives the raw bytes back to `pool` once read (an artwork capture, step 4.7).
    func releaseRaw(pool: StagingPool) {
        complete()
        lock.lock()
        let buffer = raw
        raw = nil
        isDone = true
        lock.unlock()
        if let buffer { pool.give(buffer) }
        compressed.leave()
    }

    /// Compresses the raw bytes (the GPU has finished writing them); the staging goes back unless
    /// the raw bytes are kept ready.
    func compress(pool: StagingPool) {
        complete()
        lock.lock()
        let source = raw
        lock.unlock()
        guard let source else { return }
        let length = layout.length
        let count = (length + Self.chunk - 1) / Self.chunk
        // Addresses pass into the workers as integers (each writes only its own chunk and part).
        let sourceAddress = Int(bitPattern: source.contents())
        let parts = UnsafeMutableBufferPointer<Data>.allocate(capacity: count)
        parts.initialize(repeating: Data())
        let partsAddress = Int(bitPattern: parts.baseAddress)
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let source = UnsafeRawPointer(bitPattern: sourceAddress)!
            let parts = UnsafeMutablePointer<Data>(bitPattern: partsAddress)!
            let start = index * Self.chunk
            let size = min(Self.chunk, length - start)
            let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
            defer { scratch.deallocate() }
            let written = compression_encode_buffer(scratch, size, source.advanced(by: start).assumingMemoryBound(to: UInt8.self),
                                                    size, nil, COMPRESSION_LZ4)
            // 0: no smaller than the input, kept as it is (tagged by its length).
            parts[index] = written == 0 ? Data(bytes: source.advanced(by: start), count: size) : Data(bytes: scratch, count: written)
        }
        let result = Array(parts)
        _ = parts.deinitialize()
        parts.deallocate()
        lock.lock()
        chunks = result
        isDone = true
        let release = !wantsRaw && raw != nil
        if release { raw = nil }
        lock.unlock()
        if release { pool.give(source) }
        compressed.leave()
    }

    /// Keeps the raw bytes ready (the newest undo step), making them again on `queue` if they
    /// were let go; or lets them go.
    func keepReady(_ ready: Bool, pool: StagingPool, queue: DispatchQueue) {
        lock.lock()
        wantsRaw = ready
        if !ready {
            let release = isDone ? raw : nil
            if release != nil { raw = nil }
            lock.unlock()
            if let release { pool.give(release) }
            return
        }
        let start = isDone && raw == nil && !preparing
        if start { preparing = true }
        let chunks = self.chunks
        lock.unlock()
        guard start else { return }
        queue.async {
            let target = Self.decode(chunks, length: self.layout.length, pool: pool)
            self.lock.lock()
            self.preparing = false
            let keep = self.wantsRaw && self.raw == nil
            if keep { self.raw = target }
            self.lock.unlock()
            if !keep, let target { pool.give(target) }
        }
    }

    /// The bytes for a restore: the raw ones if ready (no longer kept), else decompressed now
    /// (waiting for the compression if it is still running). The caller gives the buffer back
    /// once the GPU has read it.
    func takeBytes(pool: StagingPool) -> (any MTLBuffer)? {
        compressed.wait()
        lock.lock()
        wantsRaw = false
        if let ready = raw {
            raw = nil
            lock.unlock()
            return ready
        }
        let chunks = self.chunks
        lock.unlock()
        return Self.decode(chunks, length: layout.length, pool: pool)
    }

    private static func decode(_ chunks: [Data], length: Int, pool: StagingPool) -> (any MTLBuffer)? {
        guard let target = pool.take(length) else { return nil }
        let baseAddress = Int(bitPattern: target.contents())
        DispatchQueue.concurrentPerform(iterations: chunks.count) { index in
            let base = UnsafeMutableRawPointer(bitPattern: baseAddress)!
            let start = index * chunk
            let size = min(chunk, length - start)
            let destination = base.advanced(by: start).assumingMemoryBound(to: UInt8.self)
            chunks[index].withUnsafeBytes { part in
                if part.count == size {
                    destination.update(from: part.bindMemory(to: UInt8.self).baseAddress!, count: size)
                } else {
                    _ = compression_decode_buffer(destination, size, part.bindMemory(to: UInt8.self).baseAddress!, part.count,
                                                  nil, COMPRESSION_LZ4)
                }
            }
        }
        return target
    }
}

/// A change of the ink weight control (step D3): undo puts `before` back on slot `slot`, redo
/// `after`. Only the control's value: the canvas is never rewritten (ink already in a carried
/// liquid keeps the weight it was laid with).
struct InkWeightStep: Equatable {
    var slot: Int
    var before: Float
    var after: Float
    /// The name its undo step takes.
    static let name = "Change Ink Weight"
}

/// Step HM2: a change of one of the two paint colours (0 primary, 1 secondary), a value-only step:
/// undo and redo put the colour back, the canvas as it is.
public struct PaintColourStep: Equatable, Sendable {
    public var which: Int
    public var before: UInt32
    public var after: UInt32
    /// The name its undo step takes.
    public static let name = "Change Colour"

    public init(which: Int, before: UInt32, after: UInt32) {
        self.which = which
        self.before = before
        self.after = after
    }
}

/// The undo and redo stacks of the active material.
final class UndoHistory {
    struct Entry {
        let name: String
        /// The state before the step; nil for a step that changes a control's value only (the ink
        /// weight, step D3), whose undo and redo leave the canvas as it is.
        let state: StateSnapshot?
        /// A physics change (step 4.6): undo puts `before` back, redo `after`.
        var physics: PhysicsStep?
        /// An ink weight change (step D3).
        var inkWeight: InkWeightStep?
        /// A base colour change (step BC1).
        var baseColour: BaseColourStep?
        /// A paint colour change (step HM2).
        var paintColour: PaintColourStep?
        /// When a physics step last changed, for joining a slider's drag into one step.
        var changed = Date()
    }

    /// At most this many steps, and this many bytes of compressed states; the oldest drop off.
    var stepLimit = 50
    var byteLimit = 1_500_000_000

    private(set) var undoStack: [Entry] = []
    /// What redo goes back to (the state current when undo was pressed) and the step to put back.
    private(set) var redoStack: [(current: StateSnapshot?, entry: Entry)] = []

    var undoName: String? { undoStack.last?.name }
    var redoName: String? { redoStack.last?.entry.name }

    /// Bytes every state held now takes (compressed, or raw until compressed).
    var bytes: Int {
        undoStack.reduce(0) { $0 + ($1.state?.bytes ?? 0) }
            + redoStack.reduce(0) { $0 + ($1.current?.bytes ?? 0) + ($1.entry.state?.bytes ?? 0) }
    }

    /// A new gesture: its state before, as the newest step; redo is gone.
    func record(_ name: String, state: StateSnapshot?, physics: PhysicsStep? = nil, inkWeight: InkWeightStep? = nil,
                baseColour: BaseColourStep? = nil, paintColour: PaintColourStep? = nil) {
        redoStack.removeAll()
        undoStack.append(Entry(name: name, state: state, physics: physics, inkWeight: inkWeight, baseColour: baseColour,
                               paintColour: paintColour))
        trim()
    }

    /// Joins an ink weight change into the newest step when it is the same slot's change still
    /// under way (within `window` seconds, nothing recorded or undone since). False when it cannot.
    func join(weight: InkWeightStep, window: TimeInterval) -> Bool {
        guard redoStack.isEmpty, var top = undoStack.last, let step = top.inkWeight, step.slot == weight.slot,
              Date().timeIntervalSince(top.changed) < window else { return false }
        top.inkWeight?.after = weight.after
        top.changed = Date()
        undoStack[undoStack.count - 1] = top
        return true
    }

    /// Joins a base colour change into the newest step while it is the same change still under way
    /// (a drag on the Field, step BC1), within `window` seconds of its last change.
    func join(base: BaseColourStep, window: TimeInterval) -> Bool {
        guard window > 0, redoStack.isEmpty, var top = undoStack.last, top.baseColour != nil,
              Date().timeIntervalSince(top.changed) < window else { return false }
        top.baseColour?.after = base.after
        top.changed = Date()
        undoStack[undoStack.count - 1] = top
        return true
    }

    /// Joins a paint colour change into the newest step while it is the same colour's change still
    /// under way (a drag on the Field, step HM2), within `window` seconds of its last change.
    func join(paint: PaintColourStep, window: TimeInterval) -> Bool {
        guard window > 0, redoStack.isEmpty, var top = undoStack.last, top.paintColour?.which == paint.which,
              Date().timeIntervalSince(top.changed) < window else { return false }
        top.paintColour?.after = paint.after
        top.changed = Date()
        undoStack[undoStack.count - 1] = top
        return true
    }

    /// The newest step changes a control's value only (undo), or the newest undone one does (redo).
    var undoIsValueOnly: Bool { undoStack.last.map { $0.state == nil } ?? false }
    var redoIsValueOnly: Bool { redoStack.last.map { $0.entry.state == nil } ?? false }

    /// Joins a physics change into the newest step when it is the same change still under way
    /// (the same name and parameters, within `window` seconds of its last change, nothing
    /// recorded or undone since): its `after` takes the new values. Returns false when it cannot.
    func join(_ name: String, physics: PhysicsStep, window: TimeInterval) -> Bool {
        guard redoStack.isEmpty, var top = undoStack.last, let step = top.physics, top.name == name,
              Set(step.after.keys) == Set(physics.after.keys), Date().timeIntervalSince(top.changed) < window else { return false }
        top.physics?.after = physics.after
        top.changed = Date()
        undoStack[undoStack.count - 1] = top
        return true
    }

    func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
    }

    /// Drops the oldest steps while over either limit (states still being compressed count as 0
    /// until they are, so a step never drops for its transient raw copy).
    func trim() {
        while undoStack.count > stepLimit { undoStack.removeFirst() }
        func stored() -> Int {
            func held(_ state: StateSnapshot?) -> Int { state.map { $0.isCompressed ? $0.bytes : 0 } ?? 0 }
            return undoStack.reduce(0) { $0 + held($1.state) }
                + redoStack.reduce(0) { $0 + held($1.current) + held($1.entry.state) }
        }
        while stored() > byteLimit, !undoStack.isEmpty { undoStack.removeFirst() }
        while stored() > byteLimit, !redoStack.isEmpty { redoStack.removeFirst() }
    }

    /// Undo: the step to restore; `current` goes on the redo stack.
    func popUndo(current: StateSnapshot?) -> Entry? {
        guard let entry = undoStack.popLast() else { return nil }
        redoStack.append((current, entry))
        return entry
    }

    /// Redo: the state to restore; its step goes back on the undo stack.
    func popRedo() -> StateSnapshot? {
        guard let (current, entry) = redoStack.popLast() else { return nil }
        undoStack.append(entry)
        return current
    }

    /// Undo of a value-only step (step D3): no state is captured or restored.
    func popUndoValue() -> Entry? {
        guard undoIsValueOnly else { return nil }
        return popUndo(current: nil)
    }

    /// Redo of a value-only step.
    func popRedoValue() -> Entry? {
        guard redoIsValueOnly, let (_, entry) = redoStack.popLast() else { return nil }
        undoStack.append(entry)
        return entry
    }
}

/// Captures and restores the active simulation's state for undo, in either host (the renderer or
/// an offscreen session).
final class UndoMachine: @unchecked Sendable {
    let pool: StagingPool
    let history = UndoHistory()
    private let compression = DispatchQueue(label: "pro.penda.undo.compress", qos: .utility, attributes: .concurrent)

    init(device: any MTLDevice) {
        pool = StagingPool(device: device)
    }

    /// Waits for the background work queued so far (compression and warm-up).
    func drain() {
        compression.sync(flags: .barrier) {}
    }

    /// What a capture keeps, taken now: the layout and the CPU state (before the frame changes
    /// it). `host` is extra CPU state (the contact processor's).
    struct Pending {
        let layout: StateLayout
        let cpu: [Any]
        let carriers: [any StateCarrier]
    }

    func prepare(_ carriers: [any StateCarrier], host: Any) -> Pending {
        Pending(layout: StateResources.layout(carriers), cpu: carriers.map(\.cpuState) + [host], carriers: carriers)
    }

    // Lean captures (step 3.58). A carrier that copies its own state (LeanStateCarrier) copies
    // only what changed since the last capture, into a staging that already holds that capture:
    // the last capture's own staging, once compressed (its step, about to be the second newest,
    // no longer keeps its bytes ready), or `primed`: a restore's bytes, or a priming capture's.
    // Either is valid only while no other capture or restore has come since (`serial`).
    private let primeLock = NSLock()
    private var serial = 0
    private var primed: (buffer: any MTLBuffer, layout: [String], serial: Int)?
    private var lastCapture: (snapshot: StateSnapshot, layout: [String], serial: Int)?
    /// Checks each lean capture against a full copy (tests): the labels of resources that differed.
    var verifyLean = false
    private(set) var leanCaptures = 0
    private(set) var leanMismatches: [String] = []

    private static func signature(_ layout: StateLayout) -> [String] {
        layout.resources.map { "\($0.label):\($0.offset):\($0.length)" }
    }

    /// Starts a new capture or restore: what was primed for the last one no longer applies.
    private func nextSerial() -> (serial: Int, primed: (any MTLBuffer)?, layout: [String]?) {
        primeLock.lock()
        defer { primeLock.unlock() }
        serial += 1
        let last = primed
        primed = nil
        let captured = lastCapture
        lastCapture = nil
        if let last, last.serial == serial - 1 {
            return (serial, last.buffer, last.layout)
        }
        if let captured, captured.serial == serial - 1, let raw = captured.snapshot.handOverRaw() {
            return (serial, raw, captured.layout)
        }
        return (serial, nil, nil)
    }

    /// Keeps `buffer` (the state when capture or restore `serial` was done) as the base for the
    /// next capture, if none has come since; else gives it back.
    private func keepPrimed(_ buffer: any MTLBuffer, layout: [String], serial: Int) {
        primeLock.lock()
        let keep = serial == self.serial
        if keep { primed = (buffer, layout, serial) }
        primeLock.unlock()
        if !keep { pool.give(buffer) }
    }

    /// Bytes of a primed base held (staging, counted with the pool's).
    private var primedBytes: Int {
        primeLock.lock()
        defer { primeLock.unlock() }
        return primed?.buffer.length ?? 0
    }

    /// Copies the state into a staging: lean carriers what changed since the last capture (all if
    /// there is no base), the rest whole. Returns the staging and the ranges to set to zero.
    private func encodeCapture(_ pending: Pending, commandBuffer: any MTLCommandBuffer)
        -> (staging: any MTLBuffer, zero: [Range<Int>], serial: Int, lean: Bool)? {
        let layout = Self.signature(pending.layout)
        let (serial, base, baseLayout) = nextSerial()
        let usable = base != nil && baseLayout == layout
        if let base, !usable { pool.give(base) }
        guard let staging = usable ? base : pool.take(pending.layout.length) else { return nil }
        var handled: Set<String> = []
        var zero: [Range<Int>] = []
        var lean = false
        for carrier in pending.carriers {
            guard let carrier = carrier as? any LeanStateCarrier else { continue }
            let capture = carrier.encodeLeanCapture(layout: pending.layout, into: staging, sinceLast: usable,
                                                    commandBuffer: commandBuffer)
            handled.formUnion(capture.handled)
            zero += capture.zero
            lean = lean || usable
        }
        guard let blit = commandBuffer.makeBlitCommandEncoder() else { return nil }
        blit.label = "Undo Capture"
        StateResources.encodeCapture(pending.layout, into: staging, encoder: blit, skipping: handled)
        blit.endEncoding()
        return (staging, zero, serial, lean)
    }

    /// A capture that is not a history step (step 3.58): it only makes the base the next capture
    /// starts from, after the canvas is cleared or the material changes.
    func prime(_ pending: Pending, commandBuffer: any MTLCommandBuffer) {
        guard let (staging, zero, serial, _) = encodeCapture(pending, commandBuffer: commandBuffer) else { return }
        let snapshot = StateSnapshot(layout: pending.layout, cpu: pending.cpu, raw: staging, zero: zero)
        let layout = Self.signature(pending.layout)
        let queue = compression
        let held = HeldBuffer(staging)
        let machine = self
        commandBuffer.addCompletedHandler { _ in
            queue.async {
                snapshot.complete()
                machine.keepPrimed(held.buffer, layout: layout, serial: serial)
            }
        }
    }

    /// Step 4.7: a capture for an artwork file. Once the GPU is done, `body` reads the bytes on
    /// `queue` (off the render path); then they stay the next capture's base, as a primed capture's.
    func encodeFile(_ pending: Pending, commandBuffer: any MTLCommandBuffer, queue: DispatchQueue,
                    body: @escaping @Sendable (UnsafeRawPointer) -> Void) -> Bool {
        guard let (staging, zero, serial, _) = encodeCapture(pending, commandBuffer: commandBuffer) else { return false }
        let layout = Self.signature(pending.layout)
        let held = HeldBuffer(staging)
        let machine = self
        commandBuffer.addCompletedHandler { _ in
            queue.async {
                let address = held.buffer.contents()
                for range in zero { memset(address.advanced(by: range.lowerBound), 0, range.count) }
                body(UnsafeRawPointer(address))
                machine.keepPrimed(held.buffer, layout: layout, serial: serial)
            }
        }
        return true
    }

    /// Encodes the GPU copy of `pending`'s resources into `commandBuffer` (before the frame's own
    /// work), compressed once it completes unless `compress` is false. Nil if no staging could be made.
    func encode(_ pending: Pending, commandBuffer: any MTLCommandBuffer, compress: Bool = true) -> StateSnapshot? {
        guard let (staging, zero, serial, lean) = encodeCapture(pending, commandBuffer: commandBuffer) else { return nil }
        let snapshot = StateSnapshot(layout: pending.layout, cpu: pending.cpu, raw: staging, zero: zero)
        if lean, verifyLean, let full = pool.take(pending.layout.length), let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.label = "Undo Check"
            StateResources.encodeCapture(pending.layout, into: full, encoder: blit)
            blit.endEncoding()
            let held = HeldBuffer(full)
            let pool = pool
            let checks = pending.layout.resources.map { (label: $0.label, offset: $0.offset, length: $0.length) }
            let machine = self
            commandBuffer.addCompletedHandler { _ in
                snapshot.complete()
                var differing: [String] = []
                snapshot.withRaw { raw in
                    for resource in checks
                    where memcmp(raw.contents().advanced(by: resource.offset),
                                 held.buffer.contents().advanced(by: resource.offset), resource.length) != 0 {
                        differing.append(resource.label)
                    }
                }
                pool.give(held.buffer)
                machine.recordCheck(differing)
            }
        }
        if compress {
            let pool = pool
            let queue = compression
            let length = pending.layout.length
            // Its bytes are the next capture's base once compressed, if no other capture or
            // restore comes first.
            primeLock.lock()
            if serial == self.serial { lastCapture = (snapshot, Self.signature(pending.layout), serial) }
            primeLock.unlock()
            commandBuffer.addCompletedHandler { _ in
                queue.async {
                    snapshot.compress(pool: pool)
                    // Keep a free staging, its pages touched, so the next capture or undo never
                    // waits on new memory.
                    pool.warm(length, count: StagingPool.keep)
                }
            }
        }
        return snapshot
    }

    private func recordCheck(_ differing: [String]) {
        primeLock.lock()
        leanCaptures += 1
        leanMismatches += differing
        primeLock.unlock()
    }

    /// The snapshot whose raw bytes are kept ready (the newest undo step).
    private var ready: StateSnapshot?

    /// Staging held now outside the history: free buffers and the ready raw bytes.
    var stagingBytes: Int {
        pool.freeBytes + primedBytes + ((ready?.isReady ?? false) ? ready?.layout.length ?? 0 : 0)
    }

    /// Keeps the newest undo step's bytes ready and lets the one before go.
    private func refreshReady() {
        let top = history.undoStack.last { $0.state != nil }?.state
        guard top !== ready else { return }
        ready?.keepReady(false, pool: pool, queue: compression)
        top?.keepReady(true, pool: pool, queue: compression)
        ready = top
    }

    /// A gesture began: its state before, as the newest step.
    func record(_ name: String, state: StateSnapshot?, physics: PhysicsStep? = nil, inkWeight: InkWeightStep? = nil) {
        history.record(name, state: state, physics: physics, inkWeight: inkWeight)
        refreshReady()
    }

    /// Records a base colour change as a value-only step (step BC1), or joins it into the newest
    /// one within `window` seconds (0: never).
    func recordBase(_ step: BaseColourStep, window: TimeInterval = 0) {
        guard !history.join(base: step, window: window) else { return }
        history.record(BaseColourStep.name, state: nil, baseColour: step)
        refreshReady()
    }

    /// Records a paint colour change as a value-only step (step HM2), or joins it into the newest
    /// one within `window` seconds (0: never).
    func recordPaintColour(_ step: PaintColourStep, window: TimeInterval = 0) {
        guard !history.join(paint: step, window: window) else { return }
        history.record(PaintColourStep.name, state: nil, paintColour: step)
        refreshReady()
    }

    /// Records an ink weight change as a value-only step, or joins it into the newest one.
    func recordWeight(_ step: InkWeightStep, window: TimeInterval) {
        guard !history.join(weight: step, window: window) else { return }
        record(InkWeightStep.name, state: nil, inkWeight: step)
    }

    /// Undo of a value-only step: the step, its value for the host to put back; nothing on the GPU.
    func undoValue() -> UndoHistory.Entry? {
        let entry = history.popUndoValue()
        refreshReady()
        return entry
    }

    func redoValue() -> UndoHistory.Entry? {
        let entry = history.popRedoValue()
        refreshReady()
        return entry
    }

    func clear() {
        history.clear()
        refreshReady()
        let (_, base, _) = nextSerial()
        if let base { pool.give(base) }
    }

    /// Encodes an undo into `commandBuffer`: the state now goes on the redo stack, the newest
    /// step's state comes back. Returns the restored host state, nil if nothing was undone.
    func undo(_ carriers: [any StateCarrier], host: Any, commandBuffer: any MTLCommandBuffer) -> Any? {
        guard !history.undoStack.isEmpty, !history.undoIsValueOnly,
              let current = encode(prepare(carriers, host: host), commandBuffer: commandBuffer),
              let entry = history.popUndo(current: current), let state = entry.state else { return nil }
        let restored = restore(state, into: carriers, commandBuffer: commandBuffer)
        history.trim()
        refreshReady()
        return restored
    }

    /// Encodes a redo: the state current when undo was pressed comes back.
    func redo(_ carriers: [any StateCarrier], commandBuffer: any MTLCommandBuffer) -> Any? {
        guard !history.redoIsValueOnly, let state = history.popRedo() else { return nil }
        let restored = restore(state, into: carriers, commandBuffer: commandBuffer)
        refreshReady()
        return restored
    }

    /// Step 4.7: puts a saved artwork's state back: its bytes (in `staging`, from the pool) into
    /// the carrier's resources and its CPU state into the carrier, now (the commands after it in
    /// the queue see it). The history starts empty; the bytes are the next capture's base.
    func restoreFile(layout: StateLayout, staging: any MTLBuffer, cpu: Any, into carrier: any StateCarrier,
                     commandBuffer: any MTLCommandBuffer) -> Bool {
        history.clear()
        refreshReady()
        guard let blit = commandBuffer.makeBlitCommandEncoder() else {
            pool.give(staging)
            return false
        }
        blit.label = "Artwork Restore"
        StateResources.encodeRestore(layout, from: staging, encoder: blit)
        blit.endEncoding()
        let (serial, base, _) = nextSerial()
        if let base { pool.give(base) }
        (carrier as? any LeanStateCarrier)?.encodeRestored(commandBuffer: commandBuffer)
        let signature = Self.signature(layout)
        let held = HeldBuffer(staging)
        let queue = compression
        let machine = self
        commandBuffer.addCompletedHandler { _ in
            queue.async { machine.keepPrimed(held.buffer, layout: signature, serial: serial) }
        }
        carrier.restoreCPU(cpu)
        return true
    }

    /// Encodes `snapshot`'s bytes back into its resources, and restores the carriers' CPU state
    /// now (the commands that follow in the queue see the restored state). Returns the host state.
    private func restore(_ snapshot: StateSnapshot, into carriers: [any StateCarrier], commandBuffer: any MTLCommandBuffer) -> Any? {
        guard let staging = snapshot.takeBytes(pool: pool), let blit = commandBuffer.makeBlitCommandEncoder() else { return nil }
        blit.label = "Undo Restore"
        StateResources.encodeRestore(snapshot.layout, from: staging, encoder: blit)
        blit.endEncoding()
        // The restored bytes are the base the next capture starts from (step 3.58).
        let (serial, base, _) = nextSerial()
        if let base { pool.give(base) }
        for carrier in carriers {
            (carrier as? any LeanStateCarrier)?.encodeRestored(commandBuffer: commandBuffer)
        }
        let layout = Self.signature(snapshot.layout)
        let held = HeldBuffer(staging)
        let queue = compression
        let machine = self
        commandBuffer.addCompletedHandler { _ in
            queue.async { machine.keepPrimed(held.buffer, layout: layout, serial: serial) }
        }
        for (carrier, state) in zip(carriers, snapshot.cpu) {
            carrier.restoreCPU(state)
        }
        return snapshot.cpu.last
    }
}
