import Foundation
import simd

/// Step HD1: the hand's home and working distance. Everything the hands do is measured in the
/// camera's image, so a hand nearer the camera moves faster and reaches further. Penda measures
/// each hand's size (wrist to middle knuckle), learns where the hand sits at rest (its home: its
/// size and knuckle position), and keeps it within a working distance of that home size.
public enum HandDistanceSettings {
    /// Without the middle knuckle, the hand's size is this many palm widths.
    public static let palmToSize = 1.6
    /// The size is smoothed with an exponential filter of this time constant, seconds.
    public static let sizeSmoothing: TimeInterval = 0.5
    /// Home: the hand held this still (the knuckle within this many hand units) for this long.
    public static let calibrationTime: TimeInterval = 2.0
    public static let stillLimit = 0.15
    /// "Ready" shows this long once home is learned.
    public static let readyTime: TimeInterval = 1.0
    /// r = size / home size. Too close over `tooClose` (back under `closeBack`); too far under
    /// `tooFar` (back over `farBack`).
    public static let tooClose = 1.35
    public static let closeBack = 1.28
    public static let tooFar = 0.70
    public static let farBack = 0.75
    /// The distance pill shows after this long out of range.
    public static let pillDelay: TimeInterval = 0.3
    /// A gap this long in the samples breaks a still window.
    public static let sampleGap: TimeInterval = 0.25
}

/// A hand's home: its size and its index knuckle's position, in raw image units.
public struct HandHome: Sendable, Equatable, Codable {
    public var size: Double
    public var position: SIMD2<Double>

    public init(size: Double, position: SIMD2<Double>) {
        self.size = size
        self.position = position
    }
}

/// Where a hand is against its working distance.
public enum HandRange: String, Sendable, Equatable, CaseIterable {
    case close, good, far
}

/// The pill a hand's distance shows (HUD, top centre below the dock row).
public enum HandDistancePill: Sendable, Equatable {
    /// Learning home: the ring fills over 2 s.
    case calibrating(progress: Double)
    case ready
    case tooClose
    case tooFar

    public var text: String {
        switch self {
        case .calibrating: "Hold your hand where it feels natural"
        case .ready: "Ready"
        case .tooClose: "Move your hand a little back"
        case .tooFar: "Bring your hand a little closer"
        }
    }
}

/// What the distance did, for a recorded session.
public enum HandDistanceEvent: Sendable, Equatable, CustomStringConvertible {
    case calibrationStarted(Hand)
    case calibrated(Hand, HandHome)

    public var description: String {
        switch self {
        case let .calibrationStarted(hand): "calibration start \(hand.rawValue)"
        case let .calibrated(hand, home):
            String(format: "calibration end %@ size %.4f at %.4f,%.4f", hand.rawValue, home.size, home.position.x, home.position.y)
        }
    }
}

/// Each hand's size, home and range. Pure: frames carry their time, so tests drive it as the
/// camera does. A new one starts with every hands-on, so home is learned again each time.
public struct HandDistanceTracker: Sendable {
    /// A hand's distance now.
    public struct State: Sendable, Equatable {
        /// The smoothed size, raw image units per hand (`handUnit`).
        public var unit: Double
        /// The home in use: learned this session, else saved, else provisional; nil until any.
        public var home: HandHome?
        /// size / home size (1 without a home).
        public var ratio: Double
        public var range: HandRange
        /// Since when the hand has been out of range (nil in range).
        public var outSince: TimeInterval?
        /// Home learned this session.
        public var calibrated: Bool
        /// Calibration's progress, 0...1, while not yet calibrated.
        public var progress: Double
    }

    private struct Sample {
        var t: TimeInterval
        var knuckle: SIMD2<Double>
        var size: Double
    }

    private struct HandState {
        var unit: Double?
        var lastTime: TimeInterval?
        var samples: [Sample] = []
        var runStart: TimeInterval?
        var first: [Sample] = []
        var provisional: HandHome?
        var learned: HandHome?
        var started = false
        var range: HandRange = .good
        var outSince: TimeInterval?
        var readyUntil: TimeInterval?
    }

    /// Homes saved from earlier sessions (AppSettings.handHome).
    public var saved: [Hand: HandHome]
    private var hands: [Hand: HandState] = [:]
    private var events: [HandDistanceEvent] = []

    public init(saved: [Hand: HandHome] = [:]) {
        self.saved = saved
    }

    /// One frame of a seen hand: its pose, whether its knuckle is inside the active area, and
    /// whether it is busy (stroking or holding: calibration never counts those frames).
    public mutating func update(_ hand: Hand, pose: HandPose, inside: Bool, busy: Bool, at time: TimeInterval) {
        var state = hands[hand] ?? HandState()
        let size = pose.handSize
        // The size, smoothed over 0.5 s.
        if let unit = state.unit, let last = state.lastTime, time > last {
            let k = 1 - exp(-(time - last) / HandDistanceSettings.sizeSmoothing)
            state.unit = unit + k * (size - unit)
        } else if state.unit == nil {
            state.unit = size
        }
        state.lastTime = time
        let unit = state.unit ?? size
        let knuckle = pose.indexKnuckle
        // Provisional home: the median of the first 2 s the hand is seen.
        if state.provisional == nil {
            state.first.append(Sample(t: time, knuckle: knuckle, size: size))
            if let start = state.first.first?.t, time - start >= HandDistanceSettings.calibrationTime - 1e-9 {
                state.provisional = Self.median(state.first)
                state.first = []
            }
        }
        // Calibration: the first 2 s still, inside the active area, not busy.
        if state.learned == nil {
            if !state.started {
                state.started = true
                events.append(.calibrationStarted(hand))
            }
            if inside, !busy {
                if let last = state.samples.last, time - last.t > HandDistanceSettings.sampleGap { state.samples = [] }
                state.samples.append(Sample(t: time, knuckle: knuckle, size: size))
                state.samples.removeAll { time - $0.t > HandDistanceSettings.calibrationTime + 0.1 }
                // The still run: back from now while the knuckle's spread stays within 0.15 hand units.
                var low = knuckle, high = knuckle
                var start = time
                for sample in state.samples.reversed() {
                    low = simd_min(low, sample.knuckle)
                    high = simd_max(high, sample.knuckle)
                    if max(high.x - low.x, high.y - low.y) > HandDistanceSettings.stillLimit * unit { break }
                    start = sample.t
                }
                state.runStart = start
                if time - start >= HandDistanceSettings.calibrationTime - 1e-9 {
                    let window = state.samples.filter { $0.t >= start - 1e-9 }
                    let home = Self.median(window)
                    state.learned = home
                    state.samples = []
                    state.runStart = nil
                    state.readyUntil = time + HandDistanceSettings.readyTime
                    events.append(.calibrated(hand, home))
                }
            } else {
                state.samples = []
                state.runStart = nil
            }
        }
        // The range, with hysteresis.
        let home = state.learned ?? saved[hand] ?? state.provisional
        let ratio = home.map { unit / max($0.size, 1e-9) } ?? 1
        let range: HandRange
        switch state.range {
        case .good: range = ratio > HandDistanceSettings.tooClose ? .close : ratio < HandDistanceSettings.tooFar ? .far : .good
        case .close: range = ratio < HandDistanceSettings.tooFar ? .far : ratio < HandDistanceSettings.closeBack ? .good : .close
        case .far: range = ratio > HandDistanceSettings.tooClose ? .close : ratio > HandDistanceSettings.farBack ? .good : .far
        }
        if range == .good {
            state.outSince = nil
        } else if state.range != range || state.outSince == nil {
            state.outSince = time
        }
        state.range = range
        hands[hand] = state
    }

    /// A hand no longer tracked: its range and calibration window go (its size and homes stay).
    public mutating func lose(_ hand: Hand) {
        guard var state = hands[hand] else { return }
        state.range = .good
        state.outSince = nil
        state.samples = []
        state.runStart = nil
        state.first = []
        hands[hand] = state
    }

    public func state(of hand: Hand, at time: TimeInterval) -> State? {
        guard let state = hands[hand], let unit = state.unit else { return nil }
        let home = state.learned ?? saved[hand] ?? state.provisional
        let progress = state.learned != nil ? 1 : state.runStart.map { min(max((time - $0) / HandDistanceSettings.calibrationTime, 0), 1) } ?? 0
        return State(unit: unit, home: home, ratio: home.map { unit / max($0.size, 1e-9) } ?? 1, range: state.range,
                     outSince: state.outSince, calibrated: state.learned != nil, progress: progress)
    }

    /// The hand's pill now: out of range for 300 ms, else calibrating, else "Ready" for 1 s.
    public func pill(of hand: Hand, at time: TimeInterval) -> HandDistancePill? {
        guard let state = hands[hand] else { return nil }
        if let since = state.outSince, time - since >= HandDistanceSettings.pillDelay - 1e-9 {
            return state.range == .close ? .tooClose : .tooFar
        }
        if state.learned == nil {
            return .calibrating(progress: self.state(of: hand, at: time)?.progress ?? 0)
        }
        if let until = state.readyUntil, time < until { return .ready }
        return nil
    }

    /// Whether the hand's input pauses: out of range.
    public func isPaused(_ hand: Hand) -> Bool { (hands[hand]?.range ?? .good) != .good }

    /// The calibration events since the last call.
    public mutating func takeEvents() -> [HandDistanceEvent] {
        defer { events = [] }
        return events
    }

    /// Step HD2: the home the zone heights use: learned this session, else saved (never the
    /// provisional median); nil, the fixed heights.
    public func zoneHome(_ hand: Hand) -> HandHome? { hands[hand]?.learned ?? saved[hand] }

    /// The homes learned this session.
    public var learned: [Hand: HandHome] { hands.compactMapValues(\.learned) }

    private static func median(_ samples: [Sample]) -> HandHome {
        func mid(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return 0 }
            return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        }
        return HandHome(size: mid(samples.map(\.size)), position: SIMD2(mid(samples.map(\.knuckle.x)), mid(samples.map(\.knuckle.y))))
    }
}
