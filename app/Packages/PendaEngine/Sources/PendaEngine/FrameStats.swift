import Foundation

/// Frame timing over a rolling window of the most recent frames.
public struct FrameStats: Sendable, Equatable {
    /// Frames per second, from the average frame interval.
    public var fps: Double
    /// Average GPU time per frame, in milliseconds.
    public var gpuMsAverage: Double
    /// Longest GPU time per frame, in milliseconds.
    public var gpuMsMax: Double
    /// Average time between draw calls, in milliseconds.
    public var intervalMsAverage: Double
    /// Longest time between draw calls, in milliseconds.
    public var intervalMsMax: Double
    /// Frames in the window whose interval exceeded 1.5 × the target interval.
    public var droppedFrames: Int

    public static let zero = FrameStats(
        fps: 0, gpuMsAverage: 0, gpuMsMax: 0,
        intervalMsAverage: 0, intervalMsMax: 0, droppedFrames: 0
    )
}

/// Fixed-capacity ring of recent samples.
struct SampleRing<Value> {
    private var storage: [Value] = []
    private var next = 0
    let capacity: Int

    init(capacity: Int) {
        self.capacity = capacity
        storage.reserveCapacity(capacity)
    }

    var values: [Value] { storage }

    mutating func append(_ value: Value) {
        if storage.count < capacity {
            storage.append(value)
        } else {
            storage[next] = value
        }
        next = (next + 1) % capacity
    }
}

/// Collects frame intervals and GPU times and summarises them.
struct FrameTimer {
    static let windowSize = 120
    /// A frame counts as dropped when its interval is longer than this multiple of the target.
    static let droppedThreshold = 1.5

    /// The interval the display link aims for, in seconds.
    var targetInterval: Double

    private var intervals = SampleRing<Double>(capacity: windowSize)
    private var gpuTimes = SampleRing<Double>(capacity: windowSize)
    private var dropped = SampleRing<Bool>(capacity: windowSize)
    private var lastDrawTime: Double?
    private(set) var droppedSinceLastReport = 0

    init(targetInterval: Double) {
        self.targetInterval = targetInterval
    }

    /// Records a draw call at `time` (seconds, CACurrentMediaTime).
    mutating func recordDraw(at time: Double) {
        defer { lastDrawTime = time }
        guard let last = lastDrawTime else { return }
        let interval = time - last
        let isDropped = interval > Self.droppedThreshold * targetInterval
        intervals.append(interval)
        dropped.append(isDropped)
        if isDropped { droppedSinceLastReport += 1 }
    }

    /// Records the GPU time of one completed frame, in seconds.
    mutating func recordGPUTime(_ seconds: Double) {
        gpuTimes.append(seconds)
    }

    /// Returns the dropped frame count since the previous call and resets it.
    mutating func takeDroppedSinceLastReport() -> Int {
        defer { droppedSinceLastReport = 0 }
        return droppedSinceLastReport
    }

    var stats: FrameStats {
        let intervalValues = intervals.values
        let gpuValues = gpuTimes.values
        let intervalAverage = Self.average(intervalValues)
        return FrameStats(
            fps: intervalAverage > 0 ? 1 / intervalAverage : 0,
            gpuMsAverage: Self.average(gpuValues) * 1000,
            gpuMsMax: (gpuValues.max() ?? 0) * 1000,
            intervalMsAverage: intervalAverage * 1000,
            intervalMsMax: (intervalValues.max() ?? 0) * 1000,
            droppedFrames: dropped.values.lazy.filter { $0 }.count
        )
    }

    private static func average(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }
}
