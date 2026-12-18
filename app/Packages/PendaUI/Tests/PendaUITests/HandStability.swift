import CoreGraphics
import Foundation
import PendaEngine
import PendaStudio

/// Step PC1: how steady and precise a replayed session's hand controls are, measured on the
/// replay's own frames (its modes, pointers and focus), hand by hand.
struct HandStability: CustomStringConvertible {
    /// Pointer-mode frames at rest (the raw knuckle moving under 0.002 image units a frame for
    /// 10 frames or more): the RMS of the pointer's frame-to-frame movement, points.
    var restSquares = 0.0
    var restSteps = 0
    /// Pointer-mode frames moving over 1500 pt/s (unfiltered): how far the filtered pointer trails
    /// the unfiltered one, in frames of that frame's travel.
    var lags: [Double] = []
    /// Modes held under 300 ms between two switches.
    var quickFlips = 0
    var switches = 0
    /// Focus changes between consecutive hovering frames (pointer mode, nothing pressed), and the
    /// hovering time, seconds.
    var focusChanges = 0
    var hoverSeconds = 0.0
    /// Consecutive pointer-mode frames whose pointer moved over 60 pt.
    var jumps = 0

    static let restStep = 0.002
    static let restFrames = 10
    static let fastSpeed = 1500.0

    var jitter: Double { restSteps > 0 ? (restSquares / Double(restSteps)).squareRoot() : 0 }
    var lagMedian: Double {
        guard !lags.isEmpty else { return 0 }
        let sorted = lags.sorted()
        return sorted[sorted.count / 2]
    }
    var lagMean: Double { lags.isEmpty ? 0 : lags.reduce(0, +) / Double(lags.count) }
    var focusRate: Double { hoverSeconds > 0 ? Double(focusChanges) / hoverSeconds : 0 }

    var description: String {
        String(format: "jitter %.2f pt (%d rest steps), lag median %.2f mean %.2f frames (%d fast), flips<300ms %d of %d, "
               + "focus %.3f/s (%d in %.1f s), jumps %d",
               jitter, restSteps, lagMedian, lagMean, lags.count, quickFlips, switches, focusRate, focusChanges, hoverSeconds, jumps)
    }

    static func + (a: HandStability, b: HandStability) -> HandStability {
        var c = a
        c.restSquares += b.restSquares
        c.restSteps += b.restSteps
        c.lags += b.lags
        c.quickFlips += b.quickFlips
        c.switches += b.switches
        c.focusChanges += b.focusChanges
        c.hoverSeconds += b.hoverSeconds
        c.jumps += b.jumps
        return c
    }

    /// Measures a replay's frames.
    static func measure(_ frames: [HandSessionReplay.Frame]) -> HandStability {
        var result = HandStability()
        for side in PendaStudio.Hand.allCases {
            // Each frame with this hand seen: time, record, raw window point, raw knuckle.
            var seen: [(t: Double, record: HandSession.HandRecord, raw: CGPoint?, knuckle: SIMD2<Double>?)] = []
            var lastSwitch: Double?
            var lastMode: HandMode?
            for frame in frames {
                guard let record = frame.records.first(where: { $0.hand == side }) else { continue }
                // Mode switches count on every frame the hand has a record (it keeps its mode unseen).
                if let lastMode, lastMode != record.mode {
                    result.switches += 1
                    if let lastSwitch, frame.t - lastSwitch < 0.3 { result.quickFlips += 1 }
                    lastSwitch = frame.t
                }
                lastMode = record.mode
                guard record.seen else { continue }
                let knuckle = frame.recorded.hands.first { $0.hand == side && $0.seen }?.pose?.indexKnuckle
                    ?? record.pose?.indexKnuckle
                seen.append((frame.t, record, frame.raw[side], knuckle))
            }
            guard seen.count > 1 else { continue }
            // Rest runs: consecutive seen frames whose knuckle steps are under 0.002.
            var run: [Int] = []
            func closeRun() {
                defer { run = [] }
                guard run.count >= restFrames else { return }
                for (a, b) in zip(run, run.dropFirst()) where seen[a].record.mode == .pointer && seen[b].record.mode == .pointer {
                    let d = hypot(seen[b].record.window.x - seen[a].record.window.x, seen[b].record.window.y - seen[a].record.window.y)
                    result.restSquares += Double(d * d)
                    result.restSteps += 1
                }
            }
            for i in 1..<seen.count {
                let a = seen[i - 1], b = seen[i]
                let consecutive = b.t - a.t < 0.1
                let still: Bool = {
                    guard consecutive, let ka = a.knuckle, let kb = b.knuckle else { return false }
                    return simd_length(kb - ka) < restStep
                }()
                if still {
                    if run.isEmpty { run = [i - 1] }
                    run.append(i)
                } else {
                    closeRun()
                }
                guard consecutive, a.record.mode == .pointer, b.record.mode == .pointer else { continue }
                // Jumps of the shown pointer.
                let moved = hypot(b.record.window.x - a.record.window.x, b.record.window.y - a.record.window.y)
                if moved > 60 { result.jumps += 1 }
                // Lag on fast moves: the filtered pointer's distance behind the unfiltered one.
                if let ra = a.raw, let rb = b.raw {
                    let travel = Double(hypot(rb.x - ra.x, rb.y - ra.y))
                    if travel / (b.t - a.t) > fastSpeed {
                        let behind = Double(hypot(rb.x - b.record.window.x, rb.y - b.record.window.y))
                        result.lags.append(behind / travel)
                    }
                }
                // Hovering: pointer mode with nothing pressed on both frames.
                if a.record.pressed == nil, b.record.pressed == nil {
                    result.hoverSeconds += b.t - a.t
                    if a.record.focused != b.record.focused { result.focusChanges += 1 }
                }
            }
            closeRun()
        }
        return result
    }
}

/// Step PC1: a pointer filter run over every seen frame's unfiltered point (both modes), as the
/// pointer would show it in pointer mode: rest jitter and fast-move lag, with far more frames than
/// the replay spends pointing.
struct FilterMeasure: CustomStringConvertible {
    var restSquares = 0.0
    var restSteps = 0
    var lags: [Double] = []

    var jitter: Double { restSteps > 0 ? (restSquares / Double(restSteps)).squareRoot() : 0 }
    var lagMedian: Double { lags.isEmpty ? 0 : lags.sorted()[lags.count / 2] }
    var lagMean: Double { lags.isEmpty ? 0 : lags.reduce(0, +) / Double(lags.count) }
    var description: String {
        String(format: "rest jitter %.2f pt (%d steps), lag median %.2f mean %.2f frames (%d fast)", jitter, restSteps, lagMedian,
               lagMean, lags.count)
    }

    static func + (a: FilterMeasure, b: FilterMeasure) -> FilterMeasure {
        FilterMeasure(restSquares: a.restSquares + b.restSquares, restSteps: a.restSteps + b.restSteps, lags: a.lags + b.lags)
    }

    /// Step HS1: the replay's own marker point (`window`), counted where `only` accepts (the
    /// replay's strokes for the stabiliser): rest jitter and lag against the unfiltered point.
    static func measureShown(_ frames: [HandSessionReplay.Frame], restStep: Double = HandStability.restStep,
                             restFrames: Int = HandStability.restFrames,
                             only: (HandSessionReplay.Frame, PendaStudio.Hand) -> Bool) -> FilterMeasure {
        var result = FilterMeasure()
        for side in PendaStudio.Hand.allCases {
            var last: (t: Double, raw: CGPoint, shown: CGPoint, knuckle: SIMD2<Double>)?
            var run: [CGPoint] = []
            var still = 0
            func closeRun() {
                if still >= restFrames {
                    for (a, b) in zip(run, run.dropFirst()) {
                        let d = Double(hypot(b.x - a.x, b.y - a.y))
                        result.restSquares += d * d
                        result.restSteps += 1
                    }
                }
                run = []
                still = 0
            }
            for frame in frames {
                guard let raw = frame.raw[side], let record = frame.records.first(where: { $0.hand == side && $0.seen }),
                      let knuckle = frame.recorded.hands.first(where: { $0.hand == side && $0.seen })?.pose?.indexKnuckle
                        ?? record.pose?.indexKnuckle, only(frame, side) else {
                    closeRun()
                    last = nil
                    continue
                }
                let shown = record.window
                if let last, frame.t - last.t < 0.1 {
                    let step = ((knuckle.x - last.knuckle.x) * (knuckle.x - last.knuckle.x)
                                + (knuckle.y - last.knuckle.y) * (knuckle.y - last.knuckle.y)).squareRoot()
                    if step < restStep {
                        if run.isEmpty { run = [last.shown] }
                        run.append(shown)
                        still += 1
                    } else {
                        closeRun()
                    }
                    let travel = Double(hypot(raw.x - last.raw.x, raw.y - last.raw.y))
                    if travel / (frame.t - last.t) > HandStability.fastSpeed {
                        result.lags.append(Double(hypot(raw.x - shown.x, raw.y - shown.y)) / travel)
                    }
                } else {
                    closeRun()
                }
                last = (frame.t, raw, shown, knuckle)
            }
            closeRun()
        }
        return result
    }

    /// `tuning` nil: the unfiltered point itself.
    /// HS1: `only` limits what is counted (rest runs and fast moves) to the frames it accepts;
    /// the filter runs over every frame.
    /// HS3: `restStep` and `restFrames` define a hand at rest (PC1: 0.002 for 10 frames).
    static func measure(_ frames: [HandSessionReplay.Frame], chrome: HandChrome, tuning: HandPipeline.PointerTuning?,
                        restStep: Double = HandStability.restStep, restFrames: Int = HandStability.restFrames,
                        only: ((HandSessionReplay.Frame, PendaStudio.Hand) -> Bool)? = nil) -> FilterMeasure {
        var result = FilterMeasure()
        let scale = HandTrackingSettings.pointerScale
        for side in PendaStudio.Hand.allCases {
            var filter: PointFilter?
            var last: (t: Double, raw: CGPoint, shown: CGPoint, knuckle: SIMD2<Double>)?
            var run: [CGPoint] = []
            var still = 0
            func closeRun() {
                if still >= restFrames {
                    for (a, b) in zip(run, run.dropFirst()) {
                        let d = Double(hypot(b.x - a.x, b.y - a.y))
                        result.restSquares += d * d
                        result.restSteps += 1
                    }
                }
                run = []
                still = 0
            }
            for frame in frames {
                guard let raw = frame.raw[side],
                      let knuckle = frame.recorded.hands.first(where: { $0.hand == side && $0.seen })?.pose?.indexKnuckle
                        ?? frame.records.first(where: { $0.hand == side && $0.seen })?.pose?.indexKnuckle else {
                    closeRun()
                    filter = nil
                    last = nil
                    continue
                }
                let share = chrome.handShare(raw)
                let sample = SIMD2(Float(share.x * scale), Float(share.y * scale))
                var shown = raw
                if let tuning {
                    if filter == nil || (last.map { frame.t - $0.t >= 0.1 } ?? true) {
                        filter = PointFilter(minCutoff: tuning.minCutoff, beta: tuning.beta,
                                             derivativeCutoff: HandTrackingSettings.derivativeCutoff)
                    }
                    filter!.update(sample, at: 1000 + frame.t)
                    let out = SIMD2(Double(filter!.position.x), Double(filter!.position.y)) / scale
                    shown = chrome.handWindowPoint(out)
                }
                let counted = only?(frame, side) ?? true
                if let last, frame.t - last.t < 0.1 {
                    let step = ((knuckle.x - last.knuckle.x) * (knuckle.x - last.knuckle.x)
                                + (knuckle.y - last.knuckle.y) * (knuckle.y - last.knuckle.y)).squareRoot()
                    if counted, step < restStep {
                        if run.isEmpty { run = [last.shown] }
                        run.append(shown)
                        still += 1
                    } else {
                        closeRun()
                    }
                    let travel = Double(hypot(raw.x - last.raw.x, raw.y - last.raw.y))
                    if counted, travel / (frame.t - last.t) > HandStability.fastSpeed {
                        result.lags.append(Double(hypot(raw.x - shown.x, raw.y - shown.y)) / travel)
                    }
                } else {
                    closeRun()
                }
                last = (frame.t, raw, shown, knuckle)
            }
            closeRun()
        }
        return result
    }
}

private func simd_length(_ v: SIMD2<Double>) -> Double { (v.x * v.x + v.y * v.y).squareRoot() }

/// Step PC2: recorded painting strokes the replay would begin in pointer mode (and so not paint).
struct StrokeLoss: CustomStringConvertible {
    var strokes = 0
    var lost = 0
    var where_: [String] = []

    var share: Double { strokes > 0 ? Double(lost) / Double(strokes) : 0 }
    var description: String {
        String(format: "%d of %d recorded strokes start in pointer mode (%.1f %%)", lost, strokes, share * 100)
    }

    static func + (a: StrokeLoss, b: StrokeLoss) -> StrokeLoss {
        StrokeLoss(strokes: a.strokes + b.strokes, lost: a.lost + b.lost, where_: a.where_ + b.where_)
    }

    /// A recorded stroke starts where the recording's hand begins touching the canvas (HD1 on);
    /// in older sessions, where it closes a pinch in brush mode.
    static func measure(_ frames: [HandSessionReplay.Frame]) -> StrokeLoss {
        var result = StrokeLoss()
        let hasTouching = frames.contains { $0.recorded.hands.contains { $0.touching != nil } }
        for side in PendaStudio.Hand.allCases {
            var wasStroking = false
            for frame in frames {
                guard let recorded = frame.recorded.hands.first(where: { $0.hand == side }) else {
                    wasStroking = false
                    continue
                }
                let stroking = hasTouching ? (recorded.touching ?? false)
                    : (recorded.seen && recorded.mode == .brush && recorded.pinch == .pinched)
                if stroking, !wasStroking {
                    result.strokes += 1
                    if let replayed = frame.records.first(where: { $0.hand == side }), replayed.mode == .pointer {
                        result.lost += 1
                        result.where_.append(String(format: "%@ %.2f", side.rawValue, frame.t))
                    }
                }
                wasStroking = stroking
            }
        }
        return result
    }
}

/// Step MS1: captures by the rails in a replay (or PC2's pointer-mode spells, with the rails off).
struct RailReport: CustomStringConvertible {
    /// Seconds captured (pointer mode), captures (entries, and hand-overs between rails), releases,
    /// releases under 300 ms after their capture, and the time in each rail.
    var seconds = 0.0
    var captures = 0
    var releases = 0
    var quickReleases = 0
    var perRail: [String: Double] = [:]
    var focus = HandStability()

    var description: String {
        let rails = perRail.sorted { $0.key < $1.key }.map { String(format: "%@ %.1f s", $0.key, $0.value) }.joined(separator: ", ")
        return String(format: "captured %.1f s, %d captures, %d releases, %d under 300 ms, focus %.3f/s (%d in %.1f s)",
                      seconds, captures, releases, quickReleases, focus.focusRate, focus.focusChanges, focus.hoverSeconds)
            + (rails.isEmpty ? "" : " [\(rails)]")
    }

    static func + (a: RailReport, b: RailReport) -> RailReport {
        var c = a
        c.seconds += b.seconds
        c.captures += b.captures
        c.releases += b.releases
        c.quickReleases += b.quickReleases
        c.perRail.merge(b.perRail, uniquingKeysWith: +)
        c.focus = c.focus + b.focus
        return c
    }

    static func measure(_ frames: [HandSessionReplay.Frame]) -> RailReport {
        var result = RailReport()
        result.focus = HandStability.measure(frames)
        for side in PendaStudio.Hand.allCases {
            var last: (t: Double, record: HandSession.HandRecord)?
            var capturedAt: Double?
            for frame in frames {
                guard let record = frame.records.first(where: { $0.hand == side }) else {
                    last = nil
                    capturedAt = nil
                    continue
                }
                let pointing = record.mode == .pointer
                if let last {
                    let wasPointing = last.record.mode == .pointer
                    if wasPointing {
                        result.seconds += frame.t - last.t
                        result.perRail[last.record.rail ?? "pointer", default: 0] += frame.t - last.t
                    }
                    if pointing, !wasPointing || record.rail != last.record.rail {
                        result.captures += 1
                        capturedAt = frame.t
                    } else if !pointing, wasPointing {
                        result.releases += 1
                        if let capturedAt, frame.t - capturedAt < 0.3 { result.quickReleases += 1 }
                    }
                } else if pointing {
                    result.captures += 1
                    capturedAt = frame.t
                }
                last = (frame.t, record)
            }
        }
        return result
    }
}
