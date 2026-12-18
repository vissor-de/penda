import Compression
import Foundation
import Metal

// Step 4.7: a saved artwork's simulation state, as undo captures it (step 3.57): the active
// simulation's GPU resources, copied into a staging buffer, and its CPU state. A file keeps the
// bytes as LZFSE chunks (undo's 4 MiB chunks, compressed in parallel) and the CPU state as JSON,
// with each GPU resource it points at named by its place in the state's layout. Undo history is
// not saved.

/// A saved simulation state: written into an artwork's package as `State.bin`.
public struct ArtworkSnapshot: Sendable {
    /// One GPU resource of the state: its layout label and byte count. A state reopens only into
    /// a simulation whose layout matches.
    public struct Resource: Codable, Sendable, Equatable {
        public let label: String
        public let length: Int
    }

    struct Header: Codable {
        var version: Int
        var width: Int
        var height: Int
        var time: Double
        var resources: [Resource]
        /// The staging length (resources 256-aligned).
        var length: Int
        /// Each chunk's size in the file; a chunk stored raw has its full size.
        var chunks: [Int]
        /// The carrier's CPU state and the contact processor's settings, as JSON.
        var carrier: Data
        var host: Data
    }

    public static let formatVersion = 1
    static let magic: [UInt8] = Array("PNDS".utf8)

    let header: Header
    let bytes: Data

    /// The canvas size the state belongs to.
    public var canvas: GridSize { GridSize(width: header.width, height: header.height) }
    /// Simulation time when it was saved, seconds.
    public var time: Double { header.time }
    /// The brush and tool settings saved with it.
    public var toolSettings: (brush: BrushSettings, options: ToolOptions)? {
        (try? JSONDecoder().decode(HostFileState.self, from: header.host)).map { ($0.brush, $0.options) }
    }
    /// The active colour saved with it (canvas and linen, step C2); nil in older files.
    public var paintColour: PaintColour? {
        (try? JSONDecoder().decode(HostFileState.self, from: header.host))?.paintColour
    }
    /// The canvas's base colour saved with it (step BC1); nil: the material's own (older files too).
    public var baseColour: UInt32? {
        (try? JSONDecoder().decode(HostFileState.self, from: header.host))?.baseColour
    }
    /// Bytes of the GPU state before compression.
    public var rawLength: Int { header.length }
    /// The GPU state's stored bytes (compressed chunks), for comparing two captures (step Z1).
    public var stateBytes: Data { bytes }

    /// The file's bytes: magic, version, header length, header (JSON), the chunks.
    public func data() throws -> Data {
        let json = try JSONEncoder().encode(header)
        var data = Data(Self.magic)
        withUnsafeBytes(of: UInt32(Self.formatVersion).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt64(json.count).littleEndian) { data.append(contentsOf: $0) }
        data.append(json)
        data.append(bytes)
        return data
    }

    public init(data: Data) throws {
        let prefix = Self.magic.count + 4 + 8
        guard data.count >= prefix, Array(data.prefix(Self.magic.count)) == Self.magic else {
            throw ArtworkStateError.notAState
        }
        let version = data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: Self.magic.count, as: UInt32.self)) }
        guard version == Self.formatVersion else { throw ArtworkStateError.unsupportedVersion(Int(version)) }
        let length = data.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: Self.magic.count + 4, as: UInt64.self)) }
        let start = data.startIndex + prefix
        guard Int(length) <= data.count - prefix else { throw ArtworkStateError.notAState }
        header = try JSONDecoder().decode(Header.self, from: data[start..<start + Int(length)])
        bytes = Data(data[(start + Int(length))...])
        guard header.chunks.reduce(0, +) == bytes.count else { throw ArtworkStateError.notAState }
    }

    init(header: Header, bytes: Data) {
        self.header = header
        self.bytes = bytes
    }

    // MARK: Chunks

    /// LZFSE chunks of `length` bytes at `address`, compressed in parallel; a chunk that does not
    /// shrink is kept raw.
    static func compress(_ address: UnsafeRawPointer, length: Int) -> (sizes: [Int], bytes: Data) {
        let chunk = StateSnapshot.chunk
        let count = (length + chunk - 1) / chunk
        let parts = UnsafeMutableBufferPointer<Data>.allocate(capacity: count)
        parts.initialize(repeating: Data())
        defer { parts.deallocate() }
        let sourceAddress = Int(bitPattern: address)
        let partsAddress = Int(bitPattern: parts.baseAddress)
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let source = UnsafeRawPointer(bitPattern: sourceAddress)!.advanced(by: index * chunk)
            let parts = UnsafeMutablePointer<Data>(bitPattern: partsAddress)!
            let size = min(chunk, length - index * chunk)
            let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
            defer { destination.deallocate() }
            let written = compression_encode_buffer(destination, size, source.assumingMemoryBound(to: UInt8.self), size,
                                                    nil, COMPRESSION_LZFSE)
            parts[index] = written > 0 && written < size ? Data(bytes: destination, count: written) : Data(bytes: source, count: size)
        }
        var bytes = Data()
        bytes.reserveCapacity(parts.reduce(0) { $0 + $1.count })
        for part in parts { bytes.append(part) }
        return (parts.map(\.count), bytes)
    }

    /// Decompresses the chunks into `target` (at least `header.length` bytes).
    func decompress(into target: UnsafeMutableRawPointer) throws {
        let chunk = StateSnapshot.chunk
        let length = header.length
        var running = 0
        let offsets = header.chunks.map { size in
            defer { running += size }
            return running
        }
        let targetAddress = Int(bitPattern: target)
        let failed = OSAllocatedUnfairLockBox(false)
        bytes.withUnsafeBytes { all in
            let base = Int(bitPattern: all.baseAddress)
            let sizes = header.chunks
            DispatchQueue.concurrentPerform(iterations: sizes.count) { index in
                let size = min(chunk, length - index * chunk)
                let destination = UnsafeMutableRawPointer(bitPattern: targetAddress)!.advanced(by: index * chunk)
                let source = UnsafeRawPointer(bitPattern: base)!.advanced(by: offsets[index])
                if sizes[index] == size {
                    destination.copyMemory(from: source, byteCount: size)
                } else {
                    let read = compression_decode_buffer(destination.assumingMemoryBound(to: UInt8.self), size,
                                                         source.assumingMemoryBound(to: UInt8.self), sizes[index],
                                                         nil, COMPRESSION_LZFSE)
                    if read != size { failed.set(true) }
                }
            }
        }
        if failed.value { throw ArtworkStateError.corrupt }
    }
}

/// A Bool shared by parallel workers.
final class OSAllocatedUnfairLockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    func set(_ value: Bool) { lock.lock(); stored = value; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return stored }
}

public enum ArtworkStateError: Error, Equatable, CustomStringConvertible {
    case notAState
    case unsupportedVersion(Int)
    case corrupt
    /// The saved state's canvas or resources differ from the simulation it is opened into.
    case layoutMismatch
    /// A gesture is under way: the state is captured once it ends.
    case busy
    case noStaging

    public var description: String {
        switch self {
        case .notAState: "The file holds no Penda state."
        case let .unsupportedVersion(version): "The state's format \(version) is newer than this Penda."
        case .corrupt: "The state's bytes are damaged."
        case .layoutMismatch: "The state belongs to another canvas or material."
        case .busy: "A gesture is under way."
        case .noStaging: "No memory for the state."
        }
    }
}

// MARK: - Places

/// The state's GPU resources by place, as the state hash names them (step 3.61): "r<i>" for the
/// layout's i-th resource, "w<i>" for the write side of its i-th ping-pong pair. A CPU state's
/// reference to a resource is saved as its place and opens as the resource at that place.
struct StatePlaces {
    private var byObject: [ObjectIdentifier: String] = [:]
    private var byPlace: [String: AnyObject] = [:]

    init(_ layout: StateLayout) {
        for (index, resource) in layout.resources.enumerated() {
            let object: AnyObject = switch resource.kind {
            case let .texture(texture, _): texture
            case let .buffer(buffer): buffer
            }
            byObject[ObjectIdentifier(object)] = "r\(index)"
            byPlace["r\(index)"] = object
        }
        for (index, pair) in layout.pairs.enumerated() {
            byObject[ObjectIdentifier(pair.write)] = "w\(index)"
            byPlace["w\(index)"] = pair.write
        }
    }

    func place(of object: AnyObject) throws -> String {
        guard let place = byObject[ObjectIdentifier(object)] else { throw ArtworkStateError.layoutMismatch }
        return place
    }

    func texture(at place: String) throws -> any MTLTexture {
        guard let texture = byPlace[place] as? any MTLTexture else { throw ArtworkStateError.layoutMismatch }
        return texture
    }
}

/// A simulation whose state can go into a file (step 4.7).
protocol FileStateCarrier: StateCarrier {
    /// `state` (from `cpuState`) as JSON, its resources by place.
    func fileState(_ state: Any, places: StatePlaces) throws -> Data
    /// Makes what a saved state holds that the simulation makes on first use, before the layout
    /// is taken (oil's smoothing fields).
    func prepare(forFile data: Data) throws
    /// The CPU state for `restoreCPU`, from a file.
    func cpuState(fromFile data: Data, places: StatePlaces) throws -> Any
}

/// The contact processor's part of a saved state: the brush and tool settings (contacts and
/// pending input are empty between gestures, when a state is captured).
struct HostFileState: Codable {
    var brush: BrushSettings
    var options: ToolOptions
    /// Canvas and linen (step C2): the active colour; absent in older files and other materials.
    var paintColour: PaintColour?
    /// Step BC1: the canvas's base colour (sRGB 0xRRGGBB); absent in older files and when the
    /// material's own is used.
    var baseColour: UInt32?
}

extension StateLayout {
    var fileResources: [ArtworkSnapshot.Resource] {
        resources.map { ArtworkSnapshot.Resource(label: $0.label, length: $0.length) }
    }
}

enum ArtworkCapture {
    /// The CPU parts of a capture, taken when it is (the carrier's state as JSON, the brush and
    /// tool settings).
    struct CPU: Sendable {
        let carrier: Data
        let host: Data
        let layout: [ArtworkSnapshot.Resource]
        let length: Int
    }

    static func cpu(layout: StateLayout, cpu: [Any], carrier: any FileStateCarrier, paintColour: PaintColour? = nil,
                    baseColour: UInt32? = nil) throws -> CPU {
        let places = StatePlaces(layout)
        let carrierData = try carrier.fileState(cpu[0], places: places)
        guard let host = cpu.last as? ContactProcessor else { throw ArtworkStateError.notAState }
        let hostData = try JSONEncoder().encode(HostFileState(brush: host.brush, options: host.options,
                                                                 paintColour: paintColour, baseColour: baseColour))
        return CPU(carrier: carrierData, host: hostData, layout: layout.fileResources, length: layout.length)
    }

    /// The file form of a capture whose bytes are at `raw` (its GPU work done); compresses them.
    static func snapshot(cpu: CPU, raw: UnsafeRawPointer, canvas: GridSize, time: Double) -> ArtworkSnapshot {
        let (sizes, bytes) = ArtworkSnapshot.compress(raw, length: cpu.length)
        let header = ArtworkSnapshot.Header(version: ArtworkSnapshot.formatVersion, width: canvas.width, height: canvas.height,
                                            time: time, resources: cpu.layout, length: cpu.length,
                                            chunks: sizes, carrier: cpu.carrier, host: cpu.host)
        return ArtworkSnapshot(header: header, bytes: bytes)
    }

    /// Checks `snapshot` fits `carrier` (after `prepare`), and returns its layout, places and the
    /// staging holding its bytes.
    static func staging(for snapshot: ArtworkSnapshot, carrier: any FileStateCarrier, canvas: GridSize,
                        pool: StagingPool) throws -> (layout: StateLayout, cpu: Any, host: HostFileState, staging: any MTLBuffer) {
        guard snapshot.canvas == canvas else { throw ArtworkStateError.layoutMismatch }
        do {
            try carrier.prepare(forFile: snapshot.header.carrier)
        } catch is DecodingError {
            throw ArtworkStateError.layoutMismatch
        }
        let layout = StateResources.layout([carrier])
        // A file saved before a trailing resource was added (step R1) holds every other one in the
        // same places: it opens with the trailing ones zero.
        let saved = snapshot.header.resources
        let trailing = layout.resources.filter(\.trailing).count
        let kept = layout.resources.count - saved.count
        guard (0...trailing).contains(kept), Array(layout.fileResources.prefix(saved.count)) == saved,
              snapshot.header.length == (kept == 0 ? layout.length : layout.resources[saved.count].offset) else {
            throw ArtworkStateError.layoutMismatch
        }
        let places = StatePlaces(layout)
        let cpu: Any
        let host: HostFileState
        do {
            cpu = try carrier.cpuState(fromFile: snapshot.header.carrier, places: places)
            host = try JSONDecoder().decode(HostFileState.self, from: snapshot.header.host)
        } catch is DecodingError {
            throw ArtworkStateError.corrupt
        }
        guard let staging = pool.take(layout.length) else { throw ArtworkStateError.noStaging }
        do {
            try snapshot.decompress(into: staging.contents())
            if snapshot.header.length < layout.length {
                memset(staging.contents().advanced(by: snapshot.header.length), 0, layout.length - snapshot.header.length)
            }
        } catch {
            pool.give(staging)
            throw error
        }
        return (layout, cpu, host, staging)
    }
}
