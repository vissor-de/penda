import CryptoKit
import Foundation
import Metal

/// A simulation's complete state (step 3.57): its GPU textures and buffers, found by walking its
/// stored properties, plus the CPU state it hands out and takes back. Undo captures it at each
/// gesture's start and restores it exactly.
protocol StateCarrier: AnyObject {
    /// Every CPU value the simulation carries from step to step (time, counters, ping-pong
    /// orientation, operation lists, pending tails...).
    var cpuState: Any { get }
    func restoreCPU(_ state: Any)
    /// Resources that carry nothing from one frame to the next (written before every read, or made
    /// again from values the CPU state holds), left out of snapshots.
    var transientResources: [AnyObject] { get }
    /// Resources made once with the canvas and never written again (step 3.58: the paper, its
    /// fibres, the canvas weave), left out of snapshots as transient; tests check they never change.
    var immutableResources: [AnyObject] { get }
    /// State resources laid out after every other carrier's (step R1), each also listed as
    /// transient so the walk passes it by: added late, they move no other resource's place, they
    /// are left out of the state hash (so no pin moves), and a file saved without them opens with
    /// them zero.
    var trailingResources: [(object: AnyObject, label: String)] { get }
}

extension StateCarrier {
    var immutableResources: [AnyObject] { [] }
    var trailingResources: [(object: AnyObject, label: String)] { [] }
}

/// A carrier that copies its own state at a capture (step 3.58): only what changed since the last
/// capture or restore, when `staging` already holds that one (`sinceLast`), else all of it.
protocol LeanStateCarrier: StateCarrier {
    func encodeLeanCapture(layout: StateLayout, into staging: any MTLBuffer, sinceLast: Bool,
                           commandBuffer: any MTLCommandBuffer) -> LeanCapture
    /// After a restore: what changed is counted again from the restored state.
    func encodeRestored(commandBuffer: any MTLCommandBuffer)
}

/// What a lean capture took care of: the resources (by label) it copied, left as they were or
/// left to be set to zero, and those staging ranges to set to zero.
struct LeanCapture {
    var handled: Set<String>
    var zero: [Range<Int>]
}

/// One GPU resource of a simulation's state, and where its bytes sit in a staging buffer.
struct StateResource {
    enum Kind {
        case texture(any MTLTexture, bytesPerPixel: Int)
        case buffer(any MTLBuffer)
    }
    let kind: Kind
    let label: String
    /// Bytes of the resource's contents, and its place in a staging buffer (256-aligned).
    let length: Int
    let offset: Int
    /// A trailing resource (step R1): not part of the state hash.
    var trailing = false
}

/// Where a state's resources sit in its staging buffer, and the ping-pong pairs whose write side
/// is made again from the read side on restore. Only a pair's read side is kept: a step reads the
/// read side and writes the write side over its whole region, and outside the region the step
/// changes nothing, so there the two sides hold the same values.
struct StateLayout {
    var resources: [StateResource]
    var pairs: [(read: any MTLTexture, write: any MTLTexture)]
    var length: Int
}

enum StateResources {
    /// Bytes per pixel of the formats the simulations use.
    static func bytesPerPixel(_ format: MTLPixelFormat) -> Int? {
        switch format {
        case .r8Unorm, .r8Uint, .r8Sint, .a8Unorm: 1
        case .r16Float, .r16Uint, .r16Unorm, .rg8Unorm, .rg8Uint: 2
        case .r32Float, .r32Uint, .r32Sint, .rg16Float, .rg16Uint, .rg16Unorm, .rgba8Unorm, .rgba8Uint, .bgra8Unorm,
             .rgba8Unorm_srgb, .rgb10a2Unorm, .rg11b10Float: 4
        case .rg32Float, .rg32Uint, .rgba16Float, .rgba16Uint, .rgba16Unorm: 8
        case .rgba32Float, .rgba32Uint: 16
        default: nil
        }
    }

    /// Every texture and buffer reachable from `carriers` through stored properties (structs,
    /// optionals, arrays, tuples and dictionaries; other objects are not entered), once each, less
    /// their transient ones, in a fixed order, laid out in one staging buffer. Of a ping-pong pair
    /// only the read side is kept.
    static func layout(_ carriers: [any StateCarrier]) -> StateLayout {
        var seen = Set(carriers.flatMap(\.transientResources).map(ObjectIdentifier.init))
        var found: [(AnyObject, String)] = []
        var pairs: [(read: any MTLTexture, write: any MTLTexture)] = []
        func walk(_ value: Any, path: String, depth: Int) {
            guard depth < 12 else { return }
            if let texture = value as? any MTLTexture {
                if seen.insert(ObjectIdentifier(texture)).inserted { found.append((texture, path)) }
                return
            }
            if let buffer = value as? any MTLBuffer {
                if seen.insert(ObjectIdentifier(buffer)).inserted { found.append((buffer, path)) }
                return
            }
            if let pair = value as? PingPongTexture {
                if seen.insert(ObjectIdentifier(pair.read)).inserted {
                    found.append((pair.read, path + ".read"))
                    if seen.insert(ObjectIdentifier(pair.write)).inserted { pairs.append((pair.read, pair.write)) }
                }
                return
            }
            let mirror = Mirror(reflecting: value)
            if depth > 0, mirror.displayStyle == .class { return }
            for (index, child) in mirror.children.enumerated() {
                walk(child.value, path: path + "." + (child.label ?? "\(index)"), depth: depth + 1)
            }
        }
        for carrier in carriers {
            walk(carrier, path: String(describing: type(of: carrier)), depth: 0)
        }
        let trailing = carriers.flatMap(\.trailingResources)
        var result = layout(found + trailing.map { ($0.object, $0.label) }, pairs: pairs)
        for index in result.resources.indices.suffix(trailing.count) { result.resources[index].trailing = true }
        return result
    }

    /// `found`'s resources, labelled, laid out in one staging buffer.
    static func layout(_ found: [(AnyObject, String)], pairs: [(read: any MTLTexture, write: any MTLTexture)] = []) -> StateLayout {
        var resources: [StateResource] = []
        var offset = 0
        for (object, path) in found {
            if let texture = object as? any MTLTexture {
                guard let bytes = bytesPerPixel(texture.pixelFormat) else {
                    preconditionFailure("No size for pixel format \(texture.pixelFormat.rawValue) (\(path))")
                }
                let length = texture.width * texture.height * bytes
                resources.append(StateResource(kind: .texture(texture, bytesPerPixel: bytes), label: path, length: length, offset: offset))
                offset += (length + 255) & ~255
            } else if let buffer = object as? any MTLBuffer {
                resources.append(StateResource(kind: .buffer(buffer), label: path, length: buffer.length, offset: offset))
                offset += (buffer.length + 255) & ~255
            }
        }
        return StateLayout(resources: resources, pairs: pairs, length: offset)
    }

    /// Copies every resource of `layout` into `staging`.
    static func encodeCapture(_ layout: StateLayout, into staging: any MTLBuffer, encoder: any MTLBlitCommandEncoder,
                              skipping: Set<String> = []) {
        for resource in layout.resources where !skipping.contains(resource.label) {
            switch resource.kind {
            case let .texture(texture, bytes):
                encoder.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                             sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
                             to: staging, destinationOffset: resource.offset, destinationBytesPerRow: texture.width * bytes,
                             destinationBytesPerImage: resource.length)
            case let .buffer(buffer):
                encoder.copy(from: buffer, sourceOffset: 0, to: staging, destinationOffset: resource.offset, size: resource.length)
            }
        }
    }

    /// Copies `staging` back into every resource of `layout`, then each pair's read side into its
    /// write side.
    static func encodeRestore(_ layout: StateLayout, from staging: any MTLBuffer, encoder: any MTLBlitCommandEncoder) {
        for resource in layout.resources {
            switch resource.kind {
            case let .texture(texture, bytes):
                encoder.copy(from: staging, sourceOffset: resource.offset, sourceBytesPerRow: texture.width * bytes,
                             sourceBytesPerImage: resource.length,
                             sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
                             to: texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            case let .buffer(buffer):
                encoder.copy(from: staging, sourceOffset: resource.offset, to: buffer, destinationOffset: 0, size: resource.length)
            }
        }
        for pair in layout.pairs {
            encoder.copy(from: pair.read, to: pair.write)
        }
    }

    /// SHA-256 of the first `length` bytes of `staging` and of the CPU state's description, with
    /// every texture or buffer address in it replaced by the resource's place in `layout` (which
    /// object sits where, such as which side of a ping-pong pair is read, is state; the addresses
    /// themselves differ from run to run).
    /// Resources labelled in `skipping` are left out.
    static func hash(_ staging: any MTLBuffer, layout: StateLayout, cpu: [Any], skipping: Set<String> = []) -> String {
        var places: [UInt: String] = [:]
        func address(_ object: AnyObject) -> UInt { UInt(bitPattern: Unmanaged.passUnretained(object).toOpaque()) }
        for (index, resource) in layout.resources.enumerated() {
            switch resource.kind {
            case let .texture(texture, _): places[address(texture)] = "r\(index)"
            case let .buffer(buffer): places[address(buffer)] = "r\(index)"
            }
        }
        for (index, pair) in layout.pairs.enumerated() {
            places[address(pair.write)] = "w\(index)"
        }
        var hasher = SHA256()
        for resource in layout.resources where !skipping.contains(resource.label) && !resource.trailing {
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: staging.contents().advanced(by: resource.offset),
                                                                count: resource.length))
        }
        let pattern = /0x[0-9a-fA-F]+/
        for state in cpu {
            var text = ""
            dump(state, to: &text)
            text = text.replacing(pattern) { match in
                UInt(match.output.dropFirst(2), radix: 16).flatMap { places[$0] } ?? "unknown-object"
            }
            // A private type's name holds its load address ("unknown context at $1049f8234"), which
            // differs between processes (step 3.61: hashes now compare across runs and builds).
            text = text.replacing(/unknown context at \$[0-9a-fA-F]+/) { _ in "unknown context" }
            hasher.update(data: Data(text.utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
