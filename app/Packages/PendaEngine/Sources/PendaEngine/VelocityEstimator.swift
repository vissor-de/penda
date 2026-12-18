import Foundation

/// Estimates a pointer's velocity with little lag, for mouse and trackpad strokes.
///
/// The raw velocity is the least-squares slope of position over the samples from the last 24 ms.
/// With fewer than two samples in that window the last raw velocity decays with a 30 ms time
/// constant. The result is then smoothed exponentially with a 12 ms time constant.
public struct VelocityEstimator: Sendable {
    public static let window: TimeInterval = 0.024
    public static let decayTimeConstant: TimeInterval = 0.030
    public static let smoothingTimeConstant: TimeInterval = 0.012

    private struct Sample: Sendable {
        var time: TimeInterval
        var position: SIMD2<Double>
    }

    /// Samples inside the window, oldest first. At 1 kHz input this holds about 25 samples.
    private var samples: [Sample] = []
    private var raw = SIMD2<Double>.zero
    private var smoothed = SIMD2<Double>.zero
    private var lastTime: TimeInterval?

    /// The smoothed velocity in position units per second.
    public var velocity: SIMD2<Float> { SIMD2(Float(smoothed.x), Float(smoothed.y)) }

    public init() {
        samples.reserveCapacity(32)
    }

    /// Adds a sample. Samples that are not newer than the last one are ignored.
    public mutating func update(_ position: SIMD2<Float>, at time: TimeInterval) {
        if let lastTime, time <= lastTime { return }
        let dt = lastTime.map { time - $0 } ?? 0

        samples.append(Sample(time: time, position: SIMD2(Double(position.x), Double(position.y))))
        // A small tolerance keeps a sample that sits exactly on the window edge.
        let oldest = time - Self.window - 1e-9
        if let firstInside = samples.firstIndex(where: { $0.time >= oldest }), firstInside > 0 {
            samples.removeFirst(firstInside)
        }

        if samples.count >= 2 {
            raw = Self.leastSquaresSlope(samples)
        } else if lastTime != nil {
            raw *= exp(-dt / Self.decayTimeConstant)
        }

        if lastTime == nil {
            smoothed = raw
        } else {
            smoothed += (raw - smoothed) * (1 - exp(-dt / Self.smoothingTimeConstant))
        }
        lastTime = time
    }

    private static func leastSquaresSlope(_ samples: [Sample]) -> SIMD2<Double> {
        let count = Double(samples.count)
        var meanTime = 0.0
        var meanPosition = SIMD2<Double>.zero
        for sample in samples {
            meanTime += sample.time
            meanPosition += sample.position
        }
        meanTime /= count
        meanPosition /= count

        var covariance = SIMD2<Double>.zero
        var variance = 0.0
        for sample in samples {
            let t = sample.time - meanTime
            covariance += t * (sample.position - meanPosition)
            variance += t * t
        }
        return variance > 0 ? covariance / variance : .zero
    }
}
