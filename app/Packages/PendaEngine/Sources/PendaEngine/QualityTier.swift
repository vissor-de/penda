import Foundation

/// How much work a frame does (step 3.60). The canvas state's resolution never changes with it.
///
/// - High: 120 Hz display, 120 simulation steps a second, the picture at the display's resolution,
///   all lighting.
/// - Balanced: 60 Hz display, still 120 steps a second (two a frame, so the painting is exactly
///   High's), the picture drawn at 0.85 of the display's resolution and smoothly scaled up, all
///   lighting.
/// - Efficient: 60 Hz display, 60 steps a second (each 1/60 s, so the painting can differ from
///   High's), the picture at 0.7 scale, lighting without the extra relief and sheen samples.
public enum QualityTier: String, CaseIterable, Sendable, Comparable, CustomStringConvertible {
    case high
    case balanced
    case efficient

    public var description: String { rawValue }

    /// Frames a second the display link asks for.
    public var displayRate: Int { self == .high ? 120 : 60 }
    /// Simulation steps a second.
    public var stepsPerSecond: Int { self == .efficient ? 60 : 120 }
    /// The length of one simulation step, in seconds.
    public var stepSeconds: Double { self == .efficient ? 1.0 / 60.0 : FluidSimulation.timeStep }
    /// Simulation steps in one frame at the tier's display rate.
    public var stepsPerFrame: Int { stepsPerSecond / displayRate }
    /// The final pass's resolution, as a share of the display's.
    public var renderScale: Double {
        switch self {
        case .high: 1
        case .balanced: 0.85
        case .efficient: 0.7
        }
    }
    /// All lighting; Efficient leaves out the extra relief and sheen samples.
    public var fullLighting: Bool { self != .efficient }
    /// Materials whose simulation is not stable at Efficient's 1/60 s step (step 3.60): they run
    /// two steps of 1/120 s a frame there instead (substeps), as at Balanced.
    public static func needsSubsteps(_ material: MaterialParams) -> Bool {
        SubstepRule.applies(material)
    }

    /// The simulation's step length and steps a frame at this tier for `material`.
    public func simulation(for material: MaterialParams) -> (stepSeconds: Double, stepsPerFrame: Int) {
        if self == .efficient, Self.needsSubsteps(material) {
            return (FluidSimulation.timeStep, 2)
        }
        return (stepSeconds, stepsPerFrame)
    }

    /// One frame at the tier's display rate, in milliseconds.
    public var frameBudgetMs: Double { 1000 / Double(displayRate) }

    /// The next tier down (less work), nil at Efficient.
    public var lower: QualityTier? {
        switch self {
        case .high: .balanced
        case .balanced: .efficient
        case .efficient: nil
        }
    }

    /// The next tier up (more work), nil at High.
    public var higher: QualityTier? {
        switch self {
        case .high: nil
        case .balanced: .high
        case .efficient: .balanced
        }
    }

    private var rank: Int {
        switch self {
        case .high: 0
        case .balanced: 1
        case .efficient: 2
        }
    }

    /// Ordered by work: High < Balanced < Efficient.
    public static func < (lhs: QualityTier, rhs: QualityTier) -> Bool { lhs.rank < rhs.rank }
}

/// Chooses the quality tier from frame times (step 3.60), or holds a locked one.
///
/// Auto starts at High. When the frame time's 95th percentile over the last 2 s passes 7.5 ms at
/// High it steps down to Balanced. Step QL1: auto never selects Efficient (its 1/60 s steps
/// paint differently and its lighter lighting flattens oil); Balanced is its floor, and from a
/// held Efficient released to auto it goes straight to Balanced. Efficient is only ever a
/// locked choice. It steps up one tier
/// after 30 s in which that percentile stayed under half the current tier's frame budget. A change
/// it decides waits until no gesture is under way: never mid-stroke. In Low Power Mode auto never
/// goes above Balanced. A locked tier is held whatever the frame times; it too takes effect
/// between gestures.
public struct AutoQuality: Sendable {
    /// The frame-time percentile window, in seconds.
    public static let window: Double = 2
    /// How long the frames must stay quick before stepping up, in seconds.
    public static let stepUpHold: Double = 30
    /// Stepping up needs the percentile under this share of the current tier's frame budget.
    public static let stepUpShare: Double = 0.5
    /// Step QL1: the lowest tier auto selects.
    public static let autoFloor = QualityTier.balanced
    /// The 95th percentile over which auto steps down from a tier, in milliseconds; nil at the floor.
    public static func stepDownMs(_ tier: QualityTier) -> Double? {
        switch tier {
        case .high: 7.5
        case .balanced, .efficient: nil
        }
    }

    /// Why the tier changed, for the log.
    public enum Reason: String, Sendable {
        case slow = "slow_frames"
        case quick = "quick_frames"
        case lowPower = "low_power"
        case locked
        case auto
    }

    /// The tier in use.
    public private(set) var tier: QualityTier = .high
    /// The tier held instead of auto's choice, nil in auto.
    public private(set) var locked: QualityTier?
    /// True while auto chooses the tier.
    public var isAuto: Bool { locked == nil }
    /// macOS Low Power Mode: auto stays at Balanced or below.
    public var lowPower = false
    /// The change decided and waiting for the gesture under way to end.
    public private(set) var pending: (tier: QualityTier, reason: Reason)?

    private var samples: [(time: Double, ms: Double)] = []
    /// When the samples began counting for this tier (the window must be full to step down).
    private var since: Double?
    /// Since when every full window's percentile was under the step-up limit.
    private var quickSince: Double?

    public init(locked: QualityTier? = nil) {
        if let locked {
            self.locked = locked
            tier = locked
        }
    }

    /// Holds `tier` (nil: back to auto). Takes effect at the next frame between gestures.
    public mutating func lock(_ tier: QualityTier?) {
        locked = tier
        if let tier {
            pending = tier == self.tier ? nil : (tier, .locked)
        } else {
            pending = nil
            resetWindow()
        }
    }

    /// The 95th percentile of the frame times in the window, nil before it holds a full window.
    public func percentile95(at time: Double) -> Double? {
        guard let since, time - since >= Self.window else { return nil }
        let values = samples.filter { time - $0.time <= Self.window }.map(\.ms).sorted()
        guard !values.isEmpty else { return nil }
        let rank = Int((0.95 * Double(values.count)).rounded(.up)) - 1
        return values[min(max(rank, 0), values.count - 1)]
    }

    /// Records one frame's time (`ms`) at `time` (seconds) and returns the tier to switch to now,
    /// with its reason, or nil. `gestureActive`: a stroke or other gesture is under way, so no
    /// change happens now (a decided one waits).
    public mutating func record(frameMs ms: Double, at time: Double, gestureActive: Bool) -> (tier: QualityTier, reason: Reason)? {
        if since == nil { since = time }
        samples.append((time, ms))
        samples.removeAll { time - $0.time > Self.window }
        if pending == nil {
            pending = decide(at: time)
        }
        guard !gestureActive, let change = pending else { return nil }
        pending = nil
        guard change.tier != tier else { return nil }
        tier = change.tier
        resetWindow()
        return change
    }

    private mutating func resetWindow() {
        samples.removeAll()
        since = nil
        quickSince = nil
    }

    private mutating func decide(at time: Double) -> (tier: QualityTier, reason: Reason)? {
        if let locked { return locked == tier ? nil : (locked, .locked) }
        // QL1: auto is never below its floor (an Efficient held, then released).
        if tier > Self.autoFloor { return (Self.autoFloor, .auto) }
        // Low Power Mode: never above Balanced.
        if lowPower, tier == .high { return (.balanced, .lowPower) }
        guard let p95 = percentile95(at: time) else { return nil }
        if let limit = Self.stepDownMs(tier), p95 > limit, let lower = tier.lower {
            quickSince = nil
            return (lower, .slow)
        }
        guard p95 < Self.stepUpShare * tier.frameBudgetMs else {
            quickSince = nil
            return nil
        }
        let start = quickSince ?? time
        quickSince = start
        guard time - start >= Self.stepUpHold, let higher = tier.higher, !(lowPower && higher == .high) else { return nil }
        return (higher, .quick)
    }
}

/// Which materials need substeps at Efficient (step 3.60), from the stability check: every scene
/// of every material run at 1/60 s, scanned for NaN and infinity every 2 s. Watercolour paper's
/// water went non-finite in 8 of its scenes (wash, wet-on-wet, strokes, glaze, granulation,
/// backrun, backrun-control, dab) within 2 to 6 s; rice paper, silk and the other nine materials
/// stayed finite.
enum SubstepRule {
    static func applies(_ material: MaterialParams) -> Bool {
        material.isSurface && material.name == MaterialParams.watercolourPaper.name
    }
}
