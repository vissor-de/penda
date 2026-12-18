import Foundation
import os

/// What a contact does to the material.
public enum Tool: Sendable, Hashable {
    case dropper
    case finger
    /// The Brush, of one of its types (step 3.17).
    case brush(BrushType)
    /// Silk's resist line (gutta, step 3.39): draws a line water and dye never cross. Silk only.
    case resist
    /// Marbling's comb (step 3.43): a row of tines across the drag direction. Marbling only.
    case comb
    /// The ink pen (step 3.46): a flexible dip-pen nib. Paper and silk only.
    case pen
    /// The graphite pencil (step 3.48), HB. Watercolour and rice paper only.
    case pencil
    /// Blotting paper (step 3.51): pressed onto a wet wash, it lifts water and floating pigment.
    /// Watercolour paper, rice paper and silk only.
    case blot

    /// The name in the log: dropper, finger, brush-round...
    public var name: String {
        switch self {
        case .dropper: "dropper"
        case .finger: "finger"
        case let .brush(type): "brush-\(type.rawValue)"
        case .resist: "resist"
        case .comb: "comb"
        case .pen: "pen"
        case .pencil: "pencil"
        case .blot: "blot"
        }
    }

    /// The brush type, if this is the Brush.
    public var brushType: BrushType? {
        if case let .brush(type) = self { return type }
        return nil
    }
}

/// The device a contact comes from.
public enum ContactSource: String, Sendable {
    case mouse
    case trackpad
    case pencil
    case handLeft
    case handRight
}

/// One input point on the canvas: the same thing for every device.
///
/// The golden rule: a contact that is not touching never changes the material. It only shows the hover ring.
public struct Contact: Sendable, Equatable {
    public var id: UInt64
    /// Position in canvas pixels, origin top left.
    public var position: SIMD2<Float>
    /// Filtered velocity in canvas pixels per second.
    public var velocity: SIMD2<Float>
    /// True only while actually touching the material.
    public var touching: Bool
    /// 0...1. Mouse 0.5.
    public var pressure: Float
    public var tool: Tool
    public var source: ContactSource
    /// Event time, in seconds on the same clock as CACurrentMediaTime.
    public var timestamp: TimeInterval

    public init(id: UInt64, position: SIMD2<Float>, velocity: SIMD2<Float>, touching: Bool, pressure: Float,
                tool: Tool, source: ContactSource, timestamp: TimeInterval) {
        self.id = id
        self.position = position
        self.velocity = velocity
        self.touching = touching
        self.pressure = pressure
        self.tool = tool
        self.source = source
        self.timestamp = timestamp
    }
}

/// An update from an input device.
public enum ContactEvent: Sendable, Equatable {
    /// A new sample of a contact, touching or hovering.
    case update(Contact)
    /// The contact left the canvas or the device stopped tracking it.
    case ended(id: UInt64, timestamp: TimeInterval)

    var timestamp: TimeInterval {
        switch self {
        case let .update(contact): contact.timestamp
        case let .ended(_, timestamp): timestamp
        }
    }
}

/// Contact updates waiting for the next frame. Input pushes from any thread; the renderer drains once per frame.
public final class ContactQueue: Sendable {
    private let pending = OSAllocatedUnfairLock<[ContactEvent]>(initialState: [])

    public init() {}

    public func push(_ contact: Contact) {
        pending.withLock { $0.append(.update(contact)) }
    }

    public func end(id: UInt64, timestamp: TimeInterval) {
        pending.withLock { $0.append(.ended(id: id, timestamp: timestamp)) }
    }

    /// Everything pushed since the last drain, in push order.
    public func drain() -> [ContactEvent] {
        pending.withLock { events in
            defer { events.removeAll(keepingCapacity: true) }
            return events
        }
    }
}

// MARK: - Where each tool works (step 4.2)

public extension Tool {
    /// Whether the tool does anything on `material`, by the same rules the contact processor and
    /// the marbling simulation apply: on canvas only the brush and the palette knife paint; on
    /// marbling the dropper, the finger (its stylus) and, where there is a rake, the comb; the
    /// resist line on silk; the pen on paper; the pencil on watercolour and rice paper; blotting
    /// paper on paper; the dropper, finger and brush on liquids and paper.
    func works(on material: MaterialParams) -> Bool {
        if let marbling = material.marbling {
            switch self {
            case .dropper, .finger: return true
            case .comb: return marbling.hasRake
            default: return false
            }
        }
        switch self {
        case .dropper: return !material.isPaint
        // Silk's wicking moves all its water, so it has no flow step for the Finger to push
        // (step 3.59): there it does nothing, and is not offered (step Z1).
        case .finger: return !material.isPaint && (material.paper?.wicking ?? 1) <= 1
        case let .brush(type): return type == .knife ? material.isPaint : true
        case .resist: return material.paper?.resistLine == true
        case .comb: return false
        case .pen: return material.paper != nil
        case .pencil: return ContactProcessor.takesGraphite(material)
        case .blot: return BlotModel.works(on: material)
        }
    }
}

extension Tool {
    /// Whether a gesture with the tool lays ink from the current slot (step 4.5): the dropper, the
    /// brushes and the pen.
    public var laysInk: Bool {
        switch self {
        case .dropper, .brush, .pen: true
        case .finger, .resist, .comb, .pencil, .blot: false
        }
    }
}
