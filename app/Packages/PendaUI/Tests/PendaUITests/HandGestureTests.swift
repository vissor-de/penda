import CoreGraphics
import Foundation
import PendaEngine
import PendaStudio
import PendaUI
import Testing

/// Step HM1: the middle finger's tap (tool swap) and hold (quick menu), and Settings' "Hands can
/// use controls". Pure logic: the gesture controller and the pipeline fed frames with their times.
@MainActor
@Suite("HandGestureTests")
struct HandGestureTests {
    typealias G = HandGestureController

    static let view = CGRect(x: 0, y: 0, width: 1000, height: 700)
    static let middleOfView = CGPoint(x: 500, y: 350)

    /// A hand 0.1 across (wrist to middle knuckle): the middle tip `middle` hand sizes from the
    /// thumb tip, the index tip `index` hand sizes from it.
    static func pose(middle: Double, index: Double = 1, at point: SIMD2<Double> = SIMD2(0.5, 0.5)) -> HandPose {
        HandPose(hand: .right, thumbTip: point, indexTip: point + SIMD2(index * 0.1, 0),
                 indexKnuckle: point + SIMD2(-0.04, -0.1), littleKnuckle: point + SIMD2(0.04, -0.1),
                 wrist: point + SIMD2(0, -0.2), middleTip: point + SIMD2(0, middle * 0.1),
                 middleKnuckle: point + SIMD2(0, -0.1))
    }

    /// Frames every 1/60 s from `start` to `end`; `at(t)` gives the pose's middle and index
    /// ratios, the index pinch and the marker.
    private func run(_ g: inout G, from start: Double, to end: Double, isPointing: Bool = false,
                     _ at: (Double) -> (middle: Double, index: Double, indexPinching: Bool, marker: CGPoint))
        -> [(time: Double, events: [HandGestureEvent], closed: Bool)] {
        var log: [(Double, [HandGestureEvent], Bool)] = []
        var frame = 0
        while start + Double(frame) / 60 <= end + 1e-9 {
            let t = start + Double(frame) / 60
            let f = at(t)
            g.update(.right, pose: Self.pose(middle: f.middle, index: f.index), indexPinching: f.indexPinching,
                     isStroking: false, isPointing: isPointing, marker: f.marker, view: Self.view, at: t)
            log.append((t, g.takeEvents(), g.isMiddlePinching(.right)))
            frame += 1
        }
        return log
    }

    /// A middle pinch closed from `close` to `open` (seconds), the marker at `marker`.
    private func pinch(_ g: inout G, close: Double, open: Double, until end: Double, marker: (Double) -> CGPoint = { _ in middleOfView },
                       indexPinching: (Double) -> Bool = { _ in false }) -> [(time: Double, events: [HandGestureEvent], closed: Bool)] {
        run(&g, from: 0, to: end) { t in
            ((close...open).contains(t) && t < open ? 0.1 : 1.0, 1.0, indexPinching(t), marker(t))
        }
    }

    // MARK: Detection

    @Test func middlePinchHysteresisIs0_32And0_45() {
        var g = G()
        // Each ratio held 1.5 s, so the filter settles on it.
        let steps: [(ratio: Double, closed: Bool)] = [(1.0, false), (0.40, false), (0.33, false), (0.30, true),
                                                       (0.40, true), (0.44, true), (0.47, false), (0.35, false), (0.31, true)]
        for (index, step) in steps.enumerated() {
            let start = Double(index) * 1.5
            let log = run(&g, from: start, to: start + 1.5 - 1.0 / 60) { _ in (step.ratio, 1.0, false, Self.middleOfView) }
            #expect(log.last?.closed == step.closed, "at \(step.ratio)")
        }
    }

    @Test func noMiddlePinchWhileTheIndexIsPinchedOrNear() {
        var pinched = G()
        #expect(!run(&pinched, from: 0, to: 0.5) { _ in (0.1, 1.0, true, Self.middleOfView) }.contains { $0.closed })
        var near = G()
        #expect(!run(&near, from: 0, to: 0.5) { _ in (0.1, 0.5, false, Self.middleOfView) }.contains { $0.closed })
        var pointing = G()
        #expect(!run(&pointing, from: 0, to: 0.5, isPointing: true) { _ in (0.1, 1.0, false, Self.middleOfView) }.contains { $0.closed })
        var clear = G()
        #expect(run(&clear, from: 0, to: 0.5) { _ in (0.1, 0.6, false, Self.middleOfView) }.contains { $0.closed })
    }

    @Test func anIndexPinchDuringAPendingMiddlePinchCancelsIt() {
        // Released at 0.25 s: no swap.
        var tap = G()
        let tapped = pinch(&tap, close: 0.05, open: 0.25, until: 0.6, indexPinching: { (0.12...0.2).contains($0) })
        #expect(tapped.flatMap(\.events).isEmpty)
        // Held 1 s: no menu.
        var hold = G()
        let held = pinch(&hold, close: 0.05, open: 1.05, until: 1.3, indexPinching: { (0.12...0.2).contains($0) })
        #expect(held.flatMap(\.events).isEmpty)
    }

    // MARK: Tap and hold

    @Test func aTapUnder350msSwapsAndSwapWithNoHistoryDoesNothing() {
        var g = G()
        let log = pinch(&g, close: 0.05, open: 0.34, until: 0.6)
        #expect(log.flatMap(\.events) == [.swapTools(.right)])
        // The tool history: none, one, then two tools.
        var history = ToolHistory()
        #expect(history.swapTarget == nil)
        history.use("dropper")
        #expect(history.swapTarget == nil)
        history.use("dropper")
        #expect(history.swapTarget == nil)
        history.use("brush")
        #expect(history.swapTarget == "dropper")
        history.use("dropper")
        #expect(history.swapTarget == "brush")
        history.use("finger")
        #expect(history.tools == ["finger", "dropper"])
    }

    @Test func holdingAt350msOpensTheMenu() {
        var g = G()
        let log = pinch(&g, close: 0.05, open: 1.0, until: 1.2)
        let closedAt = log.first { $0.closed }?.time ?? 0
        let opened = log.first { $0.events.contains { if case .menuOpened = $0 { true } else { false } } }
        #expect(opened.map { $0.time - closedAt >= 0.35 - 1e-9 && $0.time - closedAt < 0.35 + 1.0 / 60 } == true)
        #expect(log.filter { $0.time < (opened?.time ?? 0) }.allSatisfy { $0.events.isEmpty })
        // No swap on its release; the marker at the centre: cancelled.
        #expect(log.flatMap(\.events).filter { $0 == .swapTools(.right) }.isEmpty)
        #expect(log.last { !$0.events.isEmpty }?.events == [.menuCancelled(.right)])
    }

    // MARK: Menu

    @Test func sectorPickingForAllEightDirections() {
        let centre = CGPoint(x: 400, y: 300)
        for item in 0..<8 {
            for wobble in [-20.0, 0, 20] {
                let angle = (Double(item) * 45 + wobble) * .pi / 180
                let point = CGPoint(x: centre.x + 90 * sin(angle), y: centre.y - 90 * cos(angle))
                #expect(G.sector(of: point, from: centre) == item, "item \(item), \(wobble)°")
            }
            // The item drawn there is the one picked.
            let offset = G.itemOffset(item)
            #expect(G.sector(of: CGPoint(x: centre.x + offset.width, y: centre.y + offset.height), from: centre) == item)
        }
        #expect(G.sector(of: CGPoint(x: 430, y: 300), from: centre) == nil)
        // A whole gesture: held, moved right (item 2), released there.
        var g = G()
        let log = pinch(&g, close: 0.05, open: 1.0, until: 1.2) { t in
            CGPoint(x: 500 + (t > 0.5 ? 100 : 0), y: 350)
        }
        #expect(log.flatMap(\.events).last == .menuPicked(.right, item: 2))
    }

    @Test func releaseInTheDeadZoneCancels() {
        var g = G()
        // Out to an item, then back within 50 pt (30 pt off centre) and released.
        let log = pinch(&g, close: 0.05, open: 1.2, until: 1.4) { t in
            CGPoint(x: 500 + (t > 0.5 && t < 0.9 ? 100 : 30), y: 350)
        }
        #expect(log.flatMap(\.events).last == .menuCancelled(.right))
        #expect(!log.flatMap(\.events).contains { if case .menuPicked = $0 { true } else { false } })
    }

    @Test func theMenuIsClampedInsideTheViewAtAllFourCorners() {
        let view = CGRect(x: 40, y: 60, width: 1000, height: 700)
        let half = G.itemSize / 2
        for corner in [CGPoint(x: 45, y: 65), CGPoint(x: 1035, y: 65), CGPoint(x: 45, y: 755), CGPoint(x: 1035, y: 755)] {
            let centre = G.menuCentre(marker: corner, in: view)
            for item in 0..<8 {
                let offset = G.itemOffset(item)
                let frame = CGRect(x: centre.x + offset.width - half, y: centre.y + offset.height - half,
                                   width: G.itemSize, height: G.itemSize)
                #expect(view.contains(frame), "corner \(corner), item \(item)")
            }
        }
        // In the middle it stays on the marker.
        #expect(G.menuCentre(marker: CGPoint(x: 500, y: 400), in: view) == CGPoint(x: 500, y: 400))
    }

    // MARK: Setting

    @Test func withTheSettingOffPointerModeNeverActivates() {
        // The hand over a region (the whole canvas here): with controls on, it points.
        let canvas = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let chrome = HandChrome(canvas: canvas, regions: [canvas],
                                targets: [HandChrome.Target(id: "a", frame: CGRect(x: 600, y: 320, width: 80, height: 80))])
        func modes(controls: Bool) -> [HandMode] {
            var settings = HandTrackingSettings()
            settings.handsUseControls = controls
            var pipeline = HandPipeline(settings: settings)
            pipeline.chrome = chrome
            var modes: [HandMode] = []
            for frame in 0..<60 {
                let t = Double(frame) / 60
                let pose = HandPose.make(.right, index: SIMD2(0.5, 0.5), pinch: frame % 20 < 10 ? 0.1 : 1)
                let output = pipeline.process(HandFrame(time: 50 + t, poses: [pose]))[0]
                modes.append(output.pointer?.mode ?? .brush)
                #expect(controls || output.pointer == nil)
            }
            return modes
        }
        #expect(modes(controls: true).contains(.pointer))
        #expect(modes(controls: false).allSatisfy { $0 == .brush })
        #expect(AppSettings().handsUseControls)
        #expect(AppSettings().handTracking.handsUseControls)
    }
}
