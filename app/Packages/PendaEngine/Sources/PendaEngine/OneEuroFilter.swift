import Foundation

/// The One Euro filter (Casiez, Roussel and Vogel, CHI 2012): an adaptive low-pass filter that is
/// smooth when the signal moves slowly and responsive when it moves fast.
public struct OneEuroFilter: Sendable {
    public var minCutoff: Double
    public var beta: Double
    public var derivativeCutoff: Double

    private var value: Double?
    private var derivative: Double = 0
    private var lastTime: TimeInterval?

    public init(minCutoff: Double = 1.0, beta: Double = 0.007, derivativeCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.derivativeCutoff = derivativeCutoff
    }

    /// Filters a sample taken at `time` (seconds) and returns the filtered value.
    public mutating func filter(_ sample: Double, at time: TimeInterval) -> Double {
        guard let previous = value, let lastTime else {
            value = sample
            self.lastTime = time
            return sample
        }
        // Samples that are not newer carry no timing information.
        guard time > lastTime else { return previous }
        let dt = time - lastTime
        self.lastTime = time
        let rawDerivative = (sample - previous) / dt
        derivative += Self.alpha(cutoff: derivativeCutoff, dt: dt) * (rawDerivative - derivative)
        let cutoff = minCutoff + beta * abs(derivative)
        let filtered = previous + Self.alpha(cutoff: cutoff, dt: dt) * (sample - previous)
        value = filtered
        return filtered
    }

    public mutating func reset() {
        value = nil
        derivative = 0
        lastTime = nil
    }

    static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1 / (2 * Double.pi * cutoff)
        return 1 / (1 + tau / dt)
    }
}

/// Filters a 2D position and derives velocity from the filtered positions.
public struct PointFilter: Sendable {
    private var x: OneEuroFilter
    private var y: OneEuroFilter
    /// Smooths the velocity derived from consecutive filtered positions.
    private var vx: OneEuroFilter
    private var vy: OneEuroFilter
    private var lastPosition: SIMD2<Double>?
    private var lastTime: TimeInterval?

    public private(set) var position: SIMD2<Float> = .zero
    public private(set) var velocity: SIMD2<Float> = .zero

    public init(minCutoff: Double = 1.0, beta: Double = 0.007, derivativeCutoff: Double = 1.0) {
        x = OneEuroFilter(minCutoff: minCutoff, beta: beta, derivativeCutoff: derivativeCutoff)
        y = OneEuroFilter(minCutoff: minCutoff, beta: beta, derivativeCutoff: derivativeCutoff)
        // The velocity is smoothed at the derivative cutoff, like the filter's own derivative.
        vx = OneEuroFilter(minCutoff: derivativeCutoff, beta: 0, derivativeCutoff: derivativeCutoff)
        vy = OneEuroFilter(minCutoff: derivativeCutoff, beta: 0, derivativeCutoff: derivativeCutoff)
    }

    public mutating func update(_ sample: SIMD2<Float>, at time: TimeInterval) {
        let filtered = SIMD2(x.filter(Double(sample.x), at: time), y.filter(Double(sample.y), at: time))
        position = SIMD2(Float(filtered.x), Float(filtered.y))
        if let lastTime, time <= lastTime { return }
        if let lastPosition, let lastTime {
            let raw = (filtered - lastPosition) / (time - lastTime)
            velocity = SIMD2(Float(vx.filter(raw.x, at: time)), Float(vy.filter(raw.y, at: time)))
        }
        lastPosition = filtered
        lastTime = time
    }
}

/// Turns raw mouse and trackpad samples into contacts, one velocity estimator per contact id.
/// `PointFilter` (One Euro) is kept for hand tracking, which needs heavier smoothing.
public struct ContactTracker: Sendable {
    private var estimators: [UInt64: VelocityEstimator] = [:]
    /// Each contact's last sample (hands fill the path from it to the next camera frame, step H1).
    public private(set) var lastContacts: [UInt64: Contact] = [:]

    public init() {}

    /// A contact for a raw sample. `position` stays raw (no lag); `velocity` comes from `VelocityEstimator`.
    public mutating func contact(id: UInt64, position: SIMD2<Float>, timestamp: TimeInterval, touching: Bool,
                                 pressure: Float, tool: Tool, source: ContactSource) -> Contact {
        var estimator = estimators[id] ?? VelocityEstimator()
        estimator.update(position, at: timestamp)
        estimators[id] = estimator
        let contact = Contact(id: id, position: position, velocity: estimator.velocity, touching: touching,
                              pressure: pressure, tool: tool, source: source, timestamp: timestamp)
        lastContacts[id] = contact
        return contact
    }

    /// Forgets a contact's history, for example when it leaves the canvas.
    public mutating func end(id: UInt64) {
        estimators[id] = nil
        lastContacts[id] = nil
    }
}
