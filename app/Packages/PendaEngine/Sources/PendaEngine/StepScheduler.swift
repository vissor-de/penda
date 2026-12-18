import Foundation

/// Turns real frame time into fixed simulation steps, never more per frame than the display rate needs.
///
/// A 120 Hz frame runs at most 1 step and a 60 Hz frame at most 2 (in general, the frame duration
/// in steps, rounded up, at most 4). Time left over beyond that after a hiccup is dropped instead of
/// caught up, so the liquid slows for a moment rather than the frames stuttering.
public struct StepScheduler: Sendable {
    public struct Result: Equatable, Sendable {
        public var steps: Int
        /// Simulation time dropped this frame, in seconds.
        public var dropped: Double
    }

    public static let maxStepsPerFrame = 4
    /// Absorbs floating-point error, so an exact frame of one step is never counted as zero steps.
    private static let tolerance = 1e-6

    public let timeStep: Double
    /// Real time not yet simulated, always less than one step after `advance`.
    public private(set) var accumulator: Double = 0

    public init(timeStep: Double) {
        self.timeStep = timeStep
    }

    /// Most steps a frame lasting `frameDuration` seconds may run: 1 at 120 Hz, 2 at 60 Hz.
    public func maxSteps(frameDuration: Double) -> Int {
        guard frameDuration > 0 else { return 1 }
        let steps = Int((frameDuration / timeStep - Self.tolerance).rounded(.up))
        return min(max(steps, 1), Self.maxStepsPerFrame)
    }

    /// Adds `elapsed` seconds of real time and returns the steps to run now and the time dropped.
    public mutating func advance(by elapsed: Double, frameDuration: Double) -> Result {
        accumulator += max(elapsed, 0)
        let owed = Int(accumulator / timeStep + Self.tolerance)
        let steps = min(owed, maxSteps(frameDuration: frameDuration))
        accumulator = max(accumulator - Double(steps) * timeStep, 0)
        var dropped = 0.0
        if accumulator + Self.tolerance * timeStep >= timeStep {
            let kept = accumulator.truncatingRemainder(dividingBy: timeStep)
            dropped = accumulator - kept
            accumulator = kept
        }
        return Result(steps: steps, dropped: dropped)
    }
}
