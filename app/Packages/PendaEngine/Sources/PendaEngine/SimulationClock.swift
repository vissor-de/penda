import Foundation

/// Simulation time against the wall clock (step 4.7): normal speed, slow motion (a quarter) or
/// paused. At normal speed with no pause yet, simulation time is the wall time exactly, so
/// nothing changes for a canvas that never paused; a pause or slow stretch leaves simulation time
/// behind the wall by what it did not run. A frame's input is placed in simulation time by the
/// same mapping, so the same gestures at the same simulation times give the same state.
public struct SimulationClock: Sendable, Equatable {
    public enum Speed: Sendable, Equatable {
        case normal
        case slow
        case paused

        public var rate: Double {
            switch self {
            case .normal: 1
            case .slow: SimulationClock.slowRate
            case .paused: 0
            }
        }
    }

    /// Slow motion's speed.
    public static let slowRate = 0.25

    /// The wall time minus the simulation time, at the last frame.
    public private(set) var lag: Double = 0

    public init() {}

    /// One frame's span, in simulation time.
    public struct Frame: Sendable, Equatable {
        /// Wall time the frame started (the last frame's end).
        public var wallStart: Double
        public var start: Double
        public var end: Double
        public var rate: Double

        public var elapsed: Double { end - start }

        /// A wall timestamp in this frame's simulation time.
        public func time(ofWall wall: Double) -> Double {
            rate == 1 ? wall - (wallStart - start) : start + (wall - wallStart) * rate
        }
    }

    /// Advances over a frame from `now - elapsed` to `now` (wall), at `speed`.
    public mutating func frame(now: Double, elapsed: Double, speed: Speed) -> Frame {
        let wallStart = now - elapsed
        let start = wallStart - lag
        let end = speed == .normal ? now - lag : start + elapsed * speed.rate
        lag = now - end
        return Frame(wallStart: wallStart, start: start, end: end, rate: speed.rate)
    }
}

extension ContactEvent {
    /// The event with its time `time` (simulation time, step 4.7).
    func retimed(_ time: TimeInterval) -> ContactEvent {
        switch self {
        case var .update(contact):
            contact.timestamp = time
            return .update(contact)
        case let .ended(id, _):
            return .ended(id: id, timestamp: time)
        }
    }

    /// True for a contact on the canvas (not a hover, not an end).
    var isTouch: Bool {
        if case let .update(contact) = self { return contact.touching }
        return false
    }
}
