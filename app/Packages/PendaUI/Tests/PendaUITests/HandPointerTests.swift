import CoreGraphics
import Foundation
import PendaEngine
import PendaStudio
import PendaUI
import Testing

/// Steps HC1 and HC2: hands point at, tap and drag Penda's own interface. Pure logic: the pointer
/// controller and the pipeline fed frames with their times, no views.
@MainActor
@Suite("HandPointerTests")
struct HandPointerTests {
    typealias P = HandPointerController

    /// A dock at the bottom of a 1280 × 720 window: two buttons, a slider and a 2D area.
    static let dock = CGRect(x: 400, y: 620, width: 480, height: 80)
    static let a = HandChrome.Target(id: "a", frame: CGRect(x: 420, y: 630, width: 60, height: 60))
    static let b = HandChrome.Target(id: "b", frame: CGRect(x: 500, y: 630, width: 60, height: 60))
    static let slider = HandChrome.Target(id: "slider", kind: .slider(.horizontal), frame: CGRect(x: 600, y: 640, width: 200, height: 40))
    static let area = HandChrome.Target(id: "area", kind: .area2D, frame: CGRect(x: 820, y: 630, width: 50, height: 60))
    static let chrome = HandChrome(canvas: CGRect(x: 0, y: 0, width: 1280, height: 720), regions: [dock],
                                   targets: [a, b, slider, area])
    static let onA = CGPoint(x: 450, y: 660)
    static let onSlider = CGPoint(x: 700, y: 660)
    static let canvasMiddle = CGPoint(x: 640, y: 300)

    /// Frames every `step` seconds from `start` to `end`, each fed `at(t)`.
    @discardableResult
    private func run(_ c: inout P, _ hand: Hand = .right, from start: Double, to end: Double, step: Double = 1.0 / 60,
                     chrome: HandChrome = chrome, _ at: (Double) -> (CGPoint, Bool)) -> [HandPointerOutput] {
        var outputs: [HandPointerOutput] = []
        var frame = 0
        while start + Double(frame) * step <= end + 1e-9 {
            let t = start + Double(frame) * step
            let (point, pinch) = at(t)
            outputs.append(c.update(hand, fingertip: point, isPinching: pinch, isStroking: false, at: t, chrome: chrome))
            frame += 1
        }
        return outputs
    }

    // MARK: Mode (HC1, back in HB1)

    /// Over the dock (grown by 24 pt) a hand points and focuses at once; past 96 pt round it
    /// (PC2), it stays a pointer for 300 ms, then paints; a stroke never becomes a pointer; a held
    /// press keeps it.
    @Test func modeFollowsTheRegions() {
        var c = P()
        let onA = c.update(.right, fingertip: Self.onA, isPinching: false, isStroking: false, at: 0, chrome: Self.chrome)
        #expect(onA.mode == .pointer && onA.focused == "a")
        let edge = c.update(.right, fingertip: CGPoint(x: 450, y: 600), isPinching: false, isStroking: false, at: 0.02,
                            chrome: Self.chrome)
        #expect(edge.mode == .pointer, "24 pt round the dock still points")
        let off = c.update(.right, fingertip: Self.canvasMiddle, isPinching: false, isStroking: false, at: 0.05, chrome: Self.chrome)
        #expect(off.mode == .pointer)
        let soon = c.update(.right, fingertip: Self.canvasMiddle, isPinching: false, isStroking: false, at: 0.34, chrome: Self.chrome)
        #expect(soon.mode == .pointer)
        let later = c.update(.right, fingertip: Self.canvasMiddle, isPinching: false, isStroking: false, at: 0.36, chrome: Self.chrome)
        #expect(later.mode == .brush && c.focus(of: .right) == nil)
        #expect(P.leaveDelay == 0.3 && P.regionGrowth == 24 && P.regionLeave == 96)
        // A stroke drawn into the dock stays a brush.
        let stroke = c.update(.left, fingertip: Self.onA, isPinching: true, isStroking: true, at: 0.02, chrome: Self.chrome)
        #expect(stroke.mode == .brush && stroke.pressed == nil)
        #expect(c.mode(of: .left) == .brush)
        // A press held off the dock keeps pointing.
        var d = P()
        _ = d.update(.right, fingertip: Self.onA, isPinching: false, isStroking: false, at: 0, chrome: Self.chrome)
        _ = d.update(.right, fingertip: Self.onA, isPinching: true, isStroking: false, at: 0.02, chrome: Self.chrome)
        let held = d.update(.right, fingertip: Self.canvasMiddle, isPinching: true, isStroking: false, at: 0.5, chrome: Self.chrome)
        #expect(held.mode == .pointer && held.pressed == "a")
    }

    /// A stroke drawn down into the dock stays a stroke (brush) up to the dock's edge, where it
    /// ends (HS2; before, it painted on under the dock to its end); opened over the dock the hand
    /// points, and a new pinch there presses a control and never touches.
    @Test func aStrokeNeverBecomesAPointer() {
        var pipeline = HandPipeline()
        pipeline.chrome = Self.chrome
        let rate = 60.0
        var outputs: [HandOutput] = []
        // Pinched on the canvas's middle, down onto A over 1 s, held 0.5 s.
        for frame in 0..<Int(1.5 * rate) {
            let t = Double(frame) / rate
            let y = Self.canvasMiddle.y + (Self.onA.y - Self.canvasMiddle.y) * min(t, 1)
            let x = Self.canvasMiddle.x + (Self.onA.x - Self.canvasMiddle.x) * min(t, 1)
            outputs += pipeline.process(HandFrame(time: 100 + t, poses: [TipHand.pose(at: CGPoint(x: x, y: y), chrome: Self.chrome,
                                                                                      pinch: 0.1)]))
        }
        let up = outputs.firstIndex { $0.event == .up }
        #expect(up != nil && outputs.filter { $0.event == .up }.count == 1)
        #expect(outputs.prefix(up ?? 0).allSatisfy { $0.event == .touch && $0.pointer?.mode == .brush })
        #expect(outputs.suffix(from: up ?? 0).dropFirst().allSatisfy { $0.event == .hover })
        // Opened there: it points at A; pinched again, A is pressed and nothing touches.
        var after: [HandOutput] = []
        for frame in 0..<30 {
            let t = 1.5 + Double(frame) / rate
            after += pipeline.process(HandFrame(time: 100 + t, poses: [TipHand.pose(at: Self.onA, chrome: Self.chrome,
                                                                                    pinch: frame < 10 ? 1 : 0.1)]))
        }
        #expect(!after.contains { $0.event == .touch || $0.event == .up })
        #expect(after.last?.pointer?.mode == .pointer && after.last?.pointer?.pressed == "a")
    }

    // MARK: Sticky mode and focus by frame (PC1)

    /// Entered at 24 pt round the dock, a pointing hand stays a pointer anywhere within 96 pt of
    /// it (PC2), however long; past 96 pt it paints after 300 ms; a held press never leaves.
    @Test func stickyLeave() {
        var c = P()
        _ = c.update(.right, fingertip: Self.onA, isPinching: false, isStroking: false, at: 0, chrome: Self.chrome)
        // 90 pt above the dock (outside the 24 pt entry band, inside 96 pt): 1 s, still pointing.
        let near = run(&c, from: 0.02, to: 1.0) { _ in (CGPoint(x: 450, y: 530), false) }
        #expect(near.allSatisfy { $0.mode == .pointer && $0.focused == "a" })
        // And 96 pt is not entry: a hand coming from the canvas to 90 pt above paints on.
        var fresh = P()
        #expect(fresh.update(.right, fingertip: CGPoint(x: 450, y: 530), isPinching: false, isStroking: false, at: 0,
                             chrome: Self.chrome).mode == .brush)
        // 100 pt above: 300 ms later it paints, not before.
        let far = run(&c, from: 1.0, to: 1.4) { _ in (CGPoint(x: 450, y: 520), false) }
        #expect(far.filter { $0.mode == .pointer }.count >= 17)
        #expect(far.filter { $0.mode == .pointer }.count <= 19)
        #expect(far.last?.mode == .brush)
        // A press held out there keeps pointing.
        var held = P()
        _ = held.update(.right, fingertip: Self.onA, isPinching: false, isStroking: false, at: 0, chrome: Self.chrome)
        _ = held.update(.right, fingertip: Self.onA, isPinching: true, isStroking: false, at: 0.02, chrome: Self.chrome)
        let away = run(&held, from: 0.04, to: 1.0) { _ in (Self.canvasMiddle, true) }
        #expect(away.allSatisfy { $0.mode == .pointer && $0.pressed == "a" })
    }

    /// The focused target keeps the focus within 16 pt of its frame, and in the gap between two
    /// buttons; another takes it only once the fingertip is inside its own frame (PC2).
    @Test func focusKeptInTheMarginAndTheGap() {
        var c = P()
        #expect(c.update(.right, fingertip: Self.onA, isPinching: false, isStroking: false, at: 0, chrome: Self.chrome).focused == "a")
        // A ends at x 480, B begins at 500: 16 pt past A's edge (495) and up to B's edge (499).
        for (i, x) in [485.0, 490, 495, 498, 499, 492, 486].enumerated() {
            let output = c.update(.right, fingertip: CGPoint(x: x, y: 660), isPinching: false, isStroking: false,
                                  at: Double(i + 1) / 60, chrome: Self.chrome)
            #expect(output.focused == "a", "x \(x)")
        }
        // Above the dock (inside the region, over no button): still A.
        #expect(c.update(.right, fingertip: CGPoint(x: 590, y: 624), isPinching: false, isStroking: false, at: 0.2,
                         chrome: Self.chrome).focused == "a")
        #expect(P.keepMargin == 16 && P.takeMargin == 0)
    }

    @Test func switchOnEnteringTheNextFrame() {
        var c = P()
        _ = c.update(.right, fingertip: Self.onA, isPinching: false, isStroking: false, at: 0, chrome: Self.chrome)
        // 1 pt short of B's frame (499): A; on its edge (500): B.
        #expect(c.update(.right, fingertip: CGPoint(x: 499, y: 660), isPinching: false, isStroking: false, at: 0.02,
                         chrome: Self.chrome).focused == "a")
        #expect(c.update(.right, fingertip: CGPoint(x: 500, y: 660), isPinching: false, isStroking: false, at: 0.04,
                         chrome: Self.chrome).focused == "b")
        // Back toward A: B keeps it to 484 (16 pt) and across the gap; A takes it inside its frame (479).
        #expect(c.update(.right, fingertip: CGPoint(x: 490, y: 660), isPinching: false, isStroking: false, at: 0.06,
                         chrome: Self.chrome).focused == "b")
        #expect(c.update(.right, fingertip: CGPoint(x: 481, y: 660), isPinching: false, isStroking: false, at: 0.08,
                         chrome: Self.chrome).focused == "b")
        #expect(c.update(.right, fingertip: CGPoint(x: 479, y: 660), isPinching: false, isStroking: false, at: 0.10,
                         chrome: Self.chrome).focused == "a")
    }

    /// Entering pointer mode over no button, the button whose frame is nearest takes the focus.
    @Test func nearestFrameFocusOnEntry() {
        var c = P()
        // 22 pt above the dock: B's frame is 32 pt away, A's corner further.
        #expect(c.update(.right, fingertip: CGPoint(x: 530, y: 598), isPinching: false, isStroking: false, at: 0,
                         chrome: Self.chrome).focused == "b")
        var d = P()
        // In the dock between B and the slider (x 585): the slider's frame is nearer (15 pt vs 25).
        #expect(d.update(.right, fingertip: CGPoint(x: 585, y: 645), isPinching: false, isStroking: false, at: 0,
                         chrome: Self.chrome).focused == "slider")
    }

    // MARK: Focus (HC2)

    @Test func focusPicksTheNearestTargetOnEntry() {
        var c = P()
        // 30 pt above B (A's nearest corner is 39 pt away): B, at once.
        #expect(c.update(.right, fingertip: CGPoint(x: 505, y: 600), isPinching: false, isStroking: false, at: 0,
                         chrome: Self.chrome).focused == "b")
        var d = P()
        #expect(d.update(.right, fingertip: CGPoint(x: 470, y: 660), isPinching: false, isStroking: false, at: 0,
                         chrome: Self.chrome).focused == "a")
        // Inside a region there is always a focus.
        let outputs = run(&d, from: 0.1, to: 1) { t in (CGPoint(x: 410 + 450 * t, y: 650), false) }
        #expect(outputs.allSatisfy { $0.focused != nil })
    }

    @Test func hysteresisStopsFlickerMidwayBetweenTwoTargets() {
        var c = P()
        _ = c.update(.right, fingertip: Self.onA, isPinching: false, isStroking: false, at: 0, chrome: Self.chrome)
        // Hovering midway between A and B (x 490), wobbling ±4 pt at 9 Hz for 2 s.
        let outputs = run(&c, from: 0.02, to: 2) { t in (CGPoint(x: 490 + 4 * sin(2 * .pi * 9 * t), y: 660), false) }
        var switches = 0
        for (x, y) in zip(outputs, outputs.dropFirst()) where x.focused != y.focused { switches += 1 }
        #expect(switches <= 1, "focus switched \(switches) times")
        // Moving on, it does switch.
        let later = run(&c, from: 2.1, to: 2.5) { t in (CGPoint(x: 490 + 200 * (t - 2.1), y: 660), false) }
        #expect(later.last?.focused == "b")
    }

    @Test func aPinchHitsTheFocusedTargetWhereverTheFingertipIs() {
        var c = P()
        // Focus A, then sit 14 pt above it, off it but in the dock's region.
        _ = c.update(.right, fingertip: Self.onA, isPinching: false, isStroking: false, at: 0, chrome: Self.chrome)
        let off = CGPoint(x: 440, y: 616)
        #expect(!Self.a.frame.contains(off))
        run(&c, from: 0.05, to: 0.5) { t in (off, t >= 0.2 && t < 0.35) }
        #expect(P.taps(c.takeEvents()) == ["a"])
    }

    /// The slider's offset at the end of a drag moving `speed` pt/s for `seconds` after it began.
    private func sliderOffset(speed: Double, seconds: Double) -> Double {
        var c = P()
        _ = c.update(.right, fingertip: Self.onSlider, isPinching: false, isStroking: false, at: 0, chrome: Self.chrome)
        run(&c, from: 0.01, to: 0.4 + seconds) { t in
            let x = t < 0.4 ? 700 : 700 + speed * (t - 0.4)
            return (CGPoint(x: x, y: 660), t >= 0.05)
        }
        let offsets = c.takeEvents().compactMap { if case let .slider(_, offset) = $0 { offset } else { nil } }
        return offsets.last ?? 0
    }

    @Test func sliderFineModeIs0_4Below60PointsASecond() {
        // 30 pt/s for 1 s: 30 pt of a 200 pt slider at 0.4.
        #expect(abs(sliderOffset(speed: 30, seconds: 1) - 0.4 * 30 / 200) < 0.004)
        // 300 pt/s for 0.2 s: 60 pt at 1:1 (to a frame: 5 pt), where fine control would give 24 pt.
        #expect(abs(sliderOffset(speed: 300, seconds: 0.2) - 60.0 / 200) < 5.0 / 200 + 1e-6)
    }

    @Test func area2DClamps() {
        var c = P()
        let start = CGPoint(x: 845, y: 660)
        _ = c.update(.right, fingertip: start, isPinching: false, isStroking: false, at: 0, chrome: Self.chrome)
        // Dragged far right and up, out of the area and the region.
        run(&c, from: 0.01, to: 1.2) { t in
            let p = t < 0.4 ? start : CGPoint(x: 845 + 400 * (t - 0.4), y: 660 - 300 * (t - 0.4))
            return (p, t >= 0.05)
        }
        let points = c.takeEvents().compactMap { if case let .area(_, point) = $0 { point } else { nil } }
        #expect(!points.isEmpty)
        #expect(points.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })
        #expect(points.last == CGPoint(x: 1, y: 0))
    }

    @Test func aDragKeepsFocusOutsideTheRegion() {
        var c = P()
        _ = c.update(.right, fingertip: Self.onSlider, isPinching: false, isStroking: false, at: 0, chrome: Self.chrome)
        // Dragging, the fingertip goes up over the canvas for 0.6 s.
        let outputs = run(&c, from: 0.01, to: 1.4) { t in
            (CGPoint(x: 700, y: t < 0.4 ? 660 : 300), t >= 0.05 && t < 1.0)
        }
        let held = outputs.filter { $0.isDragging }
        #expect(!held.isEmpty)
        #expect(held.allSatisfy { $0.mode == .pointer && $0.focused == "slider" && $0.pressed == "slider" })
        #expect(c.takeEvents().contains { if case .dragEnded("slider", _) = $0 { true } else { false } })
        // Released out there: 300 ms later it paints (PC2).
        #expect(outputs.last?.mode == .brush)
    }

    @Test func twoHandsTheFirstPinchWins() {
        var c = P()
        var left: [HandPointerOutput] = []
        var t = 0.0
        while t <= 0.8 {
            let right = c.update(.right, fingertip: Self.onA, isPinching: t >= 0.1 && t < 0.25, isStroking: false, at: t,
                                 chrome: Self.chrome)
            left.append(c.update(.left, fingertip: CGPoint(x: 452, y: 662), isPinching: t >= 0.15 && t < 0.3, isStroking: false,
                                 at: t, chrome: Self.chrome))
            #expect(right.focused == "a")
            t += 1.0 / 60
        }
        // Both focus A; only the first pinch acts.
        #expect(left.allSatisfy { $0.focused == "a" && $0.pressed == nil })
        #expect(P.taps(c.takeEvents()) == ["a"])
    }

    // MARK: Menus (HC2)

    @Test func menuFocusEntersOnTheFirstItemAndClosesAfter400msOutside() {
        let m1 = HandChrome.Target(id: "m1", frame: CGRect(x: 430, y: 410, width: 180, height: 40))
        let m2 = HandChrome.Target(id: "m2", frame: CGRect(x: 430, y: 460, width: 180, height: 40))
        var open = Self.chrome
        open.targets += [m1, m2]
        open.menus = [HandChrome.Menu(id: "menu", frame: CGRect(x: 420, y: 400, width: 200, height: 110), items: ["m1", "m2"])]
        var c = P()
        _ = c.update(.right, fingertip: Self.onA, isPinching: false, isStroking: false, at: 0, chrome: Self.chrome)
        // The menu opens (A tapped): the focus is on its first item, though the fingertip is on A.
        #expect(c.update(.right, fingertip: Self.onA, isPinching: false, isStroking: false, at: 0.02, chrome: open).focused == "m1")
        // Into the menu, a while; never closed while a hand is in it.
        run(&c, from: 0.05, to: 1.0, chrome: open) { t in (CGPoint(x: 500, y: 660 - 200 * min(t, 1)), false) }
        #expect(c.takeEvents().isEmpty)
        // Out over the canvas: closed once, 400 ms after leaving the grown menu.
        var closedAt: Double?
        var t = 1.0
        while t <= 2.0 {
            _ = c.update(.right, fingertip: Self.canvasMiddle.applying(.init(translationX: 300, y: 0)), isPinching: false,
                         isStroking: false, at: t, chrome: open)
            if c.takeEvents().contains(.closeMenu("menu")) {
                #expect(closedAt == nil)
                closedAt = t
            }
            t += 1.0 / 60
        }
        #expect(closedAt.map { abs($0 - 1.4) < 0.02 } == true, "closed at \(closedAt ?? -1)")
    }

    // MARK: Pinch taps on controls (HP1)

    /// One frame with the closing state given.
    private func frame(_ c: inout P, _ p: CGPoint, pinch: Bool = false, closing: Bool = false, _ t: Double) -> HandPointerOutput {
        c.update(.right, fingertip: p, isPinching: pinch, isClosing: closing, isStroking: false, at: t, chrome: Self.chrome)
    }

    /// Without the closing state, the same 20 pt slide toward B switches the focus to it.
    @Test func openHandStillSwitchesFocus() {
        var c = P()
        #expect(frame(&c, CGPoint(x: 485, y: 660), 0).focused == "a")
        for i in 1...10 { _ = frame(&c, CGPoint(x: 485 + 2 * Double(i), y: 660), Double(i) / 60) }
        #expect(c.focus(of: .right) == "b")
    }

    @Test func closingDoesNotSwitchFocus() {
        var c = P()
        #expect(frame(&c, CGPoint(x: 485, y: 660), 0).focused == "a")
        // The fingers close while the fingertip slides 20 pt onto B, which would win were the hand open.
        for i in 1...10 { _ = frame(&c, CGPoint(x: 485 + 2 * Double(i), y: 660), closing: true, Double(i) / 60) }
        #expect(c.focus(of: .right) == "a")
        let start = 11.0 / 60
        #expect(frame(&c, CGPoint(x: 505, y: 660), pinch: true, start).pressed == "a")
        var t = start
        while t < start + 0.45 - 1e-9 {
            t += 1.0 / 60
            _ = frame(&c, CGPoint(x: 505, y: 660), pinch: true, t)
        }
        _ = frame(&c, CGPoint(x: 505, y: 660), t + 1.0 / 60)
        #expect(P.taps(c.takeEvents()) == ["a"])
        #expect(c.lastOutcome(of: .right) == .tap("a"))
    }

    /// Pinched on A, the fingertip slips to 40 pt above it: out of every region, inside A's 48 pt.
    @Test func aSlipWithin48PointsStillTaps() {
        var c = P()
        _ = frame(&c, Self.onA, 0)
        _ = frame(&c, Self.onA, pinch: true, 0.02)
        let slipped = CGPoint(x: 450, y: 590)
        #expect(!Self.dock.insetBy(dx: -P.regionGrowth, dy: -P.regionGrowth).contains(slipped))
        var t = 0.02
        while t < 0.4 { t += 1.0 / 60; #expect(frame(&c, slipped, pinch: true, t).pressed == "a") }
        _ = frame(&c, slipped, t + 1.0 / 60)
        #expect(P.taps(c.takeEvents()) == ["a"])
    }

    /// HB1 (HP1's rule): as the fingers close, the index tip curls 0.45 palm widths toward the
    /// thumb, over 40 pt on screen. MS1: the dock's rail holds the pointer (it moves with the
    /// knuckle, which stays), and the focus is frozen while the fingers close and pinch, so A
    /// keeps it, is pressed and taps on release.
    @Test func focusHoldsWhileTheFingersClose() {
        var pipeline = HandPipeline()
        pipeline.chrome = Self.chrome
        let palm = 0.08
        let rest = TipHand.tip(Self.onA, chrome: Self.chrome)
        let thumb = rest + SIMD2(0.5 * palm, 0)
        func pose(_ ratio: Double) -> HandPose {
            // The tip moves along the line to the thumb: `ratio` palm widths from it.
            let tip = thumb + SIMD2(-ratio * palm, 0)
            let knuckle = rest + SIMD2(0, -0.09)
            return HandPose(hand: .right, thumbTip: thumb, indexTip: tip, indexKnuckle: knuckle,
                            littleKnuckle: knuckle + SIMD2(palm, 0), wrist: knuckle + SIMD2(palm / 2, -0.1))
        }
        var t = 0.0
        var outputs: [HandOutput] = []
        func step(_ ratio: Double) {
            outputs.append(pipeline.process(HandFrame(time: 100 + t, poses: [pose(ratio)]))[0])
            t += 1.0 / 60
        }
        // On A, half open (ratio 0.5), then the fingers close over 0.25 s.
        for _ in 0..<30 { step(0.5) }
        #expect(outputs.last?.pointer?.focused == "a")
        let open = outputs.last!.pointer!.fingertip
        for i in 1...15 { step(0.5 - 0.45 * Double(i) / 15) }
        for _ in 0..<12 { step(0.05) }
        let pinched = outputs.last!.pointer!
        #expect(hypot(pinched.fingertip.x - open.x, pinched.fingertip.y - open.y) < 2, "the tip curls; the rail holds")
        #expect(pipeline.rail(of: .right) != nil)
        #expect(outputs.dropFirst(30).allSatisfy { $0.pointer?.focused == "a" })
        #expect(pinched.focused == "a" && pinched.pressed == "a")
        #expect(pipeline.debug.first?.line.hasPrefix("Right · pointer · a · pinched") == true)
        #expect(!outputs.contains { $0.event == .touch })
        // HP3: let go once the pinch has looked open for 100 ms.
        for _ in 0..<30 { step(0.5) }
        #expect(P.taps(pipeline.takePointerEvents()) == ["a"])
        #expect(pipeline.debug.first?.line == "Right · pointer · a · open · last: tap a")
    }

    /// HT1: closing starts under 0.34 and ends over 0.42 (or when the pinch starts): a relaxed hand
    /// wavering round `leave` (0.38) is never closing.
    @Test func closingHasItsOwnHysteresis() {
        var pipeline = HandPipeline()
        pipeline.chrome = Self.chrome
        var t = 0.0
        func step(_ ratio: Double) -> HandDebugState.Pinch {
            _ = pipeline.process(HandFrame(time: 100 + t, poses: [TipHand.pose(SIMD2(0.5, 0.5), pinch: ratio)]))
            t += 1.0 / 60
            return pipeline.debug.first?.pinch ?? .open
        }
        for _ in 0..<10 { _ = step(0.6) }
        #expect([0.37, 0.39, 0.36, 0.40, 0.35, 0.41].map(step).allSatisfy { $0 == .open })
        #expect(step(0.33) == .closing)
        #expect([0.38, 0.41, 0.36, 0.42].map(step).allSatisfy { $0 == .closing })
        #expect(step(0.43) == .open)
        #expect(step(0.33) == .closing)
        #expect(step(0.2) == .pinched)
        #expect(step(0.36) == .pinched)
        #expect(step(0.40) == .open)
        #expect(HandTrackingSettings.closingEnter == 0.34 && HandTrackingSettings.closingExit == 0.42)
    }

    // MARK: Grab and release (HP3)

    @Test func longPressStillTaps() {
        var c = P()
        _ = frame(&c, Self.onA, 0)
        #expect(frame(&c, Self.onA, pinch: true, 0.02).pressed == "a")
        var t = 0.02
        while t < 2.02 { t += 1.0 / 60; _ = frame(&c, Self.onA, pinch: true, t) }
        #expect(c.takeEvents().isEmpty)
        _ = frame(&c, Self.onA, t + 1.0 / 60)
        #expect(c.takeEvents() == [.tap("a")])
        #expect(c.lastOutcome(of: .right) == .tap("a"))
    }

    @Test func movedPressStillTaps() {
        var c = P()
        _ = frame(&c, Self.onA, 0)
        _ = frame(&c, Self.onA, pinch: true, 0.02)
        // 120 pt to the right, over B and past it, while held: the press stays on A.
        var t = 0.02
        for i in 1...30 {
            t += 1.0 / 60
            let output = frame(&c, CGPoint(x: 450 + 4 * Double(i), y: 660), pinch: true, t)
            #expect(output.pressed == "a" && output.focused == "a")
        }
        _ = frame(&c, CGPoint(x: 570, y: 660), t + 1.0 / 60)
        #expect(P.taps(c.takeEvents()) == ["a"])
    }

    @Test func sliderGrabsImmediately() {
        var c = P()
        _ = frame(&c, Self.onSlider, 0)
        let grab = frame(&c, Self.onSlider, pinch: true, 0.02)
        #expect(grab.pressed == "slider" && grab.isDragging)
        #expect(c.takeEvents() == [.dragBegan("slider")])
        #expect(c.lastOutcome(of: .right) == .grab("slider"))
        // 40 pt in 0.1 s (400 pt/s, 1:1), long before 300 ms.
        for i in 1...6 { _ = frame(&c, CGPoint(x: 700 + 40 * Double(i) / 6, y: 660), pinch: true, 0.02 + Double(i) / 60) }
        let offsets = c.takeEvents().compactMap { if case let .slider(_, offset) = $0 { offset } else { nil } }
        #expect(abs((offsets.last ?? 0) - 40.0 / 200) < 1e-9)
        _ = frame(&c, CGPoint(x: 740, y: 660), 0.2)
        #expect(c.takeEvents().contains { if case .dragEnded("slider", _) = $0 { true } else { false } })
        #expect(c.lastOutcome(of: .right) == .release("slider"))
    }

    @Test func tinyMoveNoChange() {
        var c = P()
        _ = frame(&c, Self.onSlider, 0)
        _ = frame(&c, Self.onSlider, pinch: true, 0.02)
        _ = frame(&c, CGPoint(x: 701, y: 660), pinch: true, 0.05)
        _ = frame(&c, CGPoint(x: 702, y: 660), pinch: true, 0.08)
        _ = frame(&c, CGPoint(x: 702, y: 660), 0.11)
        let events = c.takeEvents()
        #expect(events == [.dragBegan("slider"), .dragEnded("slider", velocity: .zero)])
    }

    /// A pipeline over the dock chrome, the hand dragging the slider. Frames every 1/60 s.
    @MainActor private struct SliderDrag {
        var pipeline = HandPipeline()
        var t = 0.0
        var x = 700.0
        var events: [HandPointerEvent] = []
        var outputs: [HandOutput] = []

        init() { pipeline.chrome = HandPointerTests.chrome }

        /// One frame: the hand's pointer at `x` with the pinch `ratio`, or unseen.
        mutating func step(ratio: Double?, move: Double = 0) {
            x += move
            let tip = TipHand.tip(CGPoint(x: x, y: 660), chrome: HandPointerTests.chrome)
            let poses = ratio.map { [TipHand.pose(tip, pinch: $0)] } ?? []
            outputs.append(contentsOf: pipeline.process(HandFrame(time: 100 + t, poses: poses)))
            events += pipeline.takePointerEvents()
            t += 1.0 / 60
        }

        /// Hover 0.3 s on the slider, pinch, then drag 30 pt.
        mutating func grabAndDrag() {
            for _ in 0..<19 { step(ratio: 1) }
            for _ in 0..<12 { step(ratio: 0.1, move: 2.5) }
        }

        var sliderOffsets: [Double] { events.compactMap { if case let .slider(_, offset) = $0 { offset } else { nil } } }
        var ended: Bool { events.contains { if case .dragEnded = $0 { true } else { false } } }
    }

    @Test func flickerDoesNotRelease() {
        var drag = SliderDrag()
        drag.grabAndDrag()
        #expect(drag.events.first == .dragBegan("slider"))
        // Two frames (33 ms) open past `leave`, then pinched again, still moving.
        drag.step(ratio: 0.5, move: 2.5)
        drag.step(ratio: 0.5, move: 2.5)
        let before = drag.sliderOffsets.last ?? 0
        for _ in 0..<12 { drag.step(ratio: 0.1, move: 2.5) }
        #expect(!drag.ended)
        #expect(drag.outputs.suffix(14).allSatisfy { $0.pointer?.pressed == "slider" })
        #expect((drag.sliderOffsets.last ?? 0) > before)
    }

    @Test func realReleaseEnds() {
        var drag = SliderDrag()
        drag.grabAndDrag()
        // Open for 4 frames (about 67 ms): still held.
        for _ in 0..<4 { drag.step(ratio: 0.5) }
        #expect(!drag.ended)
        // Open past 100 ms in all (120 ms): let go.
        for _ in 0..<4 { drag.step(ratio: 0.5) }
        #expect(drag.ended)
        #expect(drag.pipeline.lastOutcome(of: .right) == .release("slider"))
    }

    /// Step HS1: a held slider lets go once the ratio sits over `holdRelease` (0.30) for 100 ms:
    /// at 0.33 (a natural half-open release, under `leave`) it ends, and the slider holds still
    /// while the fingers open.
    @Test func heldSliderReleasesAtTheNaturalRelease() {
        var drag = SliderDrag()
        drag.grabAndDrag()
        let before = drag.sliderOffsets.count
        // 0.33 for 4 frames (50 ms): still held.
        for _ in 0..<4 { drag.step(ratio: 0.33, move: 2.5) }
        #expect(!drag.ended)
        // 0.33 past 100 ms: let go, as a release.
        for _ in 0..<4 { drag.step(ratio: 0.33, move: 2.5) }
        #expect(drag.ended)
        #expect(drag.pipeline.lastOutcome(of: .right) == .release("slider"))
        #expect(drag.sliderOffsets.count == before, "the slider moved while the fingers opened")
        // The pinch, still in by its own hysteresis, grabs nothing until it closes again.
        func grabs() -> Int { drag.events.filter { if case .dragBegan = $0 { true } else { false } }.count }
        let began = grabs()
        for _ in 0..<10 { drag.step(ratio: 0.28) }
        #expect(grabs() == began)
        for _ in 0..<4 { drag.step(ratio: 0.1) }
        #expect(grabs() == began + 1)
    }

    /// Step HS1: a 66 ms spike to 0.33 keeps the hold.
    @Test func aSpikeTo0_33KeepsTheHold() {
        var drag = SliderDrag()
        drag.grabAndDrag()
        for _ in 0..<4 { drag.step(ratio: 0.33, move: 2.5) }
        let before = drag.sliderOffsets.last ?? 0
        for _ in 0..<12 { drag.step(ratio: 0.15, move: 2.5) }
        #expect(!drag.ended)
        #expect(drag.outputs.last?.pointer?.pressed == "slider")
        #expect((drag.sliderOffsets.last ?? 0) > before)
    }

    /// Step HS1: a hold anywhere in 0.10 to 0.26 (the real holds of the 10:14 session) is kept.
    @Test func aHoldFrom0_10To0_26IsKept() {
        var drag = SliderDrag()
        drag.grabAndDrag()
        let ratios = [0.10, 0.14, 0.18, 0.22, 0.26, 0.24, 0.2, 0.16, 0.12]
        for index in 0..<90 { drag.step(ratio: ratios[index % ratios.count], move: index % 2 == 0 ? 1 : 0) }
        #expect(!drag.ended)
        #expect(drag.outputs.last?.pointer?.pressed == "slider")
    }

    /// Step HS1: a new grab still needs the ratio under `enter` (0.25).
    @Test func aNewGrabStillNeedsEnter() {
        var drag = SliderDrag()
        for _ in 0..<19 { drag.step(ratio: 1) }
        for _ in 0..<20 { drag.step(ratio: 0.27) }
        #expect(!drag.events.contains(.dragBegan("slider")))
        for _ in 0..<4 { drag.step(ratio: 0.24) }
        #expect(drag.events.contains(.dragBegan("slider")))
    }

    @Test func shortDropoutKeepsHold() {
        var drag = SliderDrag()
        drag.grabAndDrag()
        // Unseen 200 ms (12 frames), then back, pinched and moving: the hold survives.
        for _ in 0..<12 { drag.step(ratio: nil) }
        #expect(!drag.ended)
        let before = drag.sliderOffsets.last ?? 0
        for _ in 0..<6 { drag.step(ratio: 0.1, move: 2.5) }
        #expect(!drag.ended)
        #expect(drag.outputs.last?.pointer?.pressed == "slider")
        #expect((drag.sliderOffsets.last ?? 0) > before)
        // Unseen 400 ms: the hold ends, lost.
        for _ in 0..<24 { drag.step(ratio: nil) }
        #expect(drag.ended)
        #expect(drag.pipeline.lastOutcome(of: .right) == .lost("slider"))
    }
}
