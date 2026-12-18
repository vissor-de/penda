import CoreGraphics
import Foundation
import PendaStudio
import Testing

/// Step MS1: magnetic rails. The pointer controller driven as the pipeline drives it: the
/// absolute pointer, and the hand's motion (raw knuckle, hand unit), frame by frame.
@MainActor
@Suite("HandRailTests")
struct HandRailTests {
    typealias P = HandPointerController

    /// A 1280 × 720 window: a top row of two bars (5 and 8 buttons), a side panel of four sliders
    /// on the right, and the canvas everywhere.
    static let leftBar = CGRect(x: 20, y: 10, width: 300, height: 60)
    static let rightBar = CGRect(x: 700, y: 10, width: 500, height: 60)
    static let panel = CGRect(x: 1100, y: 200, width: 160, height: 300)
    static let topTargets = (0..<5).map { HandChrome.Target(id: "l\($0)", frame: CGRect(x: 30 + 60 * $0, y: 18, width: 44, height: 44)) }
        + (0..<8).map { HandChrome.Target(id: "r\($0)", frame: CGRect(x: 720 + 60 * $0, y: 18, width: 44, height: 44)) }
    static let sliders = (0..<4).map {
        HandChrome.Target(id: "s\($0)", kind: .slider(.horizontal), frame: CGRect(x: 1110, y: 220 + 60 * $0, width: 140, height: 44))
    }
    static let chrome = HandChrome(canvas: CGRect(x: 0, y: 0, width: 1280, height: 720), regions: [leftBar, rightBar, panel],
                                   targets: topTargets + sliders)

    /// One hand: its absolute pointer and its knuckle (image units), moved in hand units in the
    /// window's directions (right, down).
    @MainActor
    struct Mover {
        var c = P()
        var t = 100.0
        var unit = 0.25
        var knuckle = SIMD2<Double>(0.5, 0.5)
        var absolute: CGPoint
        var chrome = HandRailTests.chrome
        var last: HandPointerOutput!
        /// HS3: frames a second.
        var rate = 60.0

        init(at absolute: CGPoint, unit: Double = 0.25, chrome: HandChrome = HandRailTests.chrome, rate: Double = 60) {
            self.absolute = absolute
            self.unit = unit
            self.chrome = chrome
            self.rate = rate
            step()
        }

        @discardableResult
        mutating func step(pinch: Bool = false, closing: Bool = false, stroking: Bool = false) -> HandPointerOutput {
            last = c.update(.right, fingertip: absolute, isPinching: pinch, isClosing: closing, isStroking: stroking, at: t,
                            chrome: chrome, motion: HandRailMotion(knuckle: knuckle, unit: unit))
            t += 1.0 / rate
            return last
        }

        /// Moves `dx`, `dy` hand units (window right and down) over `seconds`, at `rate` frames a second.
        mutating func move(_ dx: Double, _ dy: Double, over seconds: Double, pinch: Bool = false, closing: Bool = false) {
            let frames = max(Int((seconds * rate).rounded()), 1)
            for _ in 0..<frames {
                knuckle.x -= dx * unit / Double(frames)
                knuckle.y -= dy * unit / Double(frames)
                step(pinch: pinch, closing: closing)
            }
        }

        mutating func rest(_ seconds: Double = 0.5, pinch: Bool = false) {
            for _ in 0..<Int((seconds * rate).rounded()) { step(pinch: pinch) }
        }

        var rail: String? { c.rail(of: .right) }
    }

    @Test func railsFromTheLayout() {
        let rails = HandRail.build(Self.chrome)
        #expect(rails.map(\.id).sorted() == ["side", "top"])
        let top = rails.first { $0.id == "top" }!
        #expect(top.axis == .horizontal && top.targets.count == 13 && top.line == 40 && top.canvasSide == 1)
        #expect(top.bounds.minX == 22 && top.bounds.maxX == 1184 + 8)
        let side = rails.first { $0.id == "side" }!
        #expect(side.axis == .vertical && side.line == 1180 && side.canvasSide == -1 && side.targets.map(\.id) == ["s0", "s1", "s2", "s3"])
        // A badge on a button (a secondary swatch) does not break the row, and keeps its own zone.
        var badged = Self.chrome
        badged.targets.append(HandChrome.Target(id: "badge", frame: CGRect(x: 268, y: 41, width: 23, height: 23)))
        let row = HandRail.build(badged).first { $0.id == "top" }!
        #expect(row.targets.count == 14 && row.zone(at: 275) == "badge" && row.zone(at: 300) == "l4")
        // An open menu is a free rail; a grid of controls is a sheet.
        var menu = Self.chrome
        menu.menus = [HandChrome.Menu(id: "m", frame: CGRect(x: 400, y: 200, width: 300, height: 300), items: [])]
        #expect(HandRail.build(menu).contains { $0.id == "sheet" && $0.axis == .free && $0.menuID == "m" })
    }

    /// Entering the top row (24 pt round it) captures the hand: the pointer snaps to the nearest
    /// button's centre along the row, on the row's line.
    @Test func captureSnapsToTheNearestTarget() {
        var hand = Mover(at: CGPoint(x: 100, y: 300))
        #expect(hand.last.mode == .brush && hand.rail == nil)
        hand.absolute = CGPoint(x: 100, y: 90)
        let captured = hand.step()
        #expect(captured.mode == .pointer && hand.rail == "top")
        #expect(captured.fingertip == CGPoint(x: 112, y: 40) && captured.focused == "l1")
        // Not while drawing a stroke.
        var stroke = Mover(at: CGPoint(x: 100, y: 300))
        stroke.absolute = CGPoint(x: 100, y: 90)
        #expect(stroke.step(stroking: true).mode == .brush)
    }

    /// MS2: at 0.5 hu/s a 0.1 hu move steps about one button (48 pt ± 5); across, the pointer
    /// stays on the line.
    @Test func slowStepIsOneButton() {
        var hand = Mover(at: CGPoint(x: 100, y: 90))
        #expect(hand.last.fingertip.x == 112)
        hand.move(0.1, 0.02, over: 0.2)
        hand.rest()
        #expect(abs(hand.last.fingertip.x - 112 - 48) <= 5, "\(hand.last.fingertip)")
        #expect(hand.last.fingertip.y == 40 && hand.last.focused == "l2")
        #expect(P.railGain(speed: 0.2) == 500 && P.railGain(speed: 0.5) == 500 && P.railGain(speed: 1.5) == 1250
                && P.railGain(speed: 2.5) == 2000 && P.railGain(speed: 6) == 2000)
    }

    /// MS2: a 1 hu flick at 2.5 hu/s moves 2000 pt along a long row.
    @Test func flickCrossesTheRow() {
        let bar = CGRect(x: 0, y: 10, width: 3000, height: 60)
        let targets = (0..<50).map { HandChrome.Target(id: "t\($0)", frame: CGRect(x: 10 + 60 * $0, y: 18, width: 44, height: 44)) }
        let long = HandChrome(canvas: CGRect(x: 0, y: 0, width: 3000, height: 720), regions: [bar], targets: targets)
        var hand = Mover(at: CGPoint(x: 40, y: 90), chrome: long)
        #expect(hand.last.fingertip.x == 32)
        hand.move(1, 0, over: 0.4)
        hand.rest()
        #expect(abs(hand.last.fingertip.x - 2032) < 3, "\(hand.last.fingertip)")
    }

    /// The same move in hand units moves the pointer the same at any distance from the camera.
    @Test func handUnitsNotImageUnits() {
        var near = Mover(at: CGPoint(x: 100, y: 90), unit: 0.3)
        var far = Mover(at: CGPoint(x: 100, y: 90), unit: 0.2)
        near.move(0.2, 0, over: 0.4)
        far.move(0.2, 0, over: 0.4)
        near.rest()
        far.rest()
        // 0.06 and 0.04 image units: 0.2 hand units each, 100 pt at 500 pt a hand unit.
        #expect(abs(near.knuckle.x - (0.5 - 0.06)) < 1e-9 && abs(far.knuckle.x - (0.5 - 0.04)) < 1e-9)
        #expect(abs(near.last.fingertip.x - far.last.fingertip.x) < 0.5)
        #expect(abs(near.last.fingertip.x - 212) < 2)
    }

    /// MS2: each kind of rail's capture zone.
    @Test func captureZones() {
        let second = CGRect(x: 400, y: 100, width: 300, height: 50)
        let bottom = CGRect(x: 400, y: 640, width: 300, height: 60)
        var chrome = Self.chrome
        chrome.regions += [second, bottom]
        chrome.targets += [HandChrome.Target(id: "d0", frame: CGRect(x: 410, y: 103, width: 44, height: 44)),
                           HandChrome.Target(id: "b0", frame: CGRect(x: 410, y: 648, width: 44, height: 44))]
        chrome.menus = [HandChrome.Menu(id: "m", frame: CGRect(x: 200, y: 300, width: 200, height: 200), items: [])]
        chrome.targets.append(HandChrome.Target(id: "m0", frame: CGRect(x: 220, y: 320, width: 160, height: 40)))
        let rails = HandRail.build(chrome)
        func rail(_ id: String) -> HandRail { rails.first { $0.id == id }! }
        #expect(rails.map(\.id).sorted() == ["dock2", "dock3", "sheet", "side", "top"])
        // Top: to 100 pt under the row's bottom edge (70), anywhere above.
        #expect(rail("top").captures(CGPoint(x: 100, y: 169)) && !rail("top").captures(CGPoint(x: 100, y: 171)))
        #expect(rail("top").captures(CGPoint(x: 600, y: -300)))
        // A second dock row (100...150): 60 pt above and below.
        #expect(rail("dock2").captures(CGPoint(x: 500, y: 209)) && !rail("dock2").captures(CGPoint(x: 500, y: 211)))
        #expect(rail("dock2").captures(CGPoint(x: 500, y: 41)))
        // A bottom dock (640...700): to 100 pt over its top edge, anywhere below.
        #expect(rail("dock3").captures(CGPoint(x: 500, y: 541)) && !rail("dock3").captures(CGPoint(x: 500, y: 539)))
        #expect(rail("dock3").captures(CGPoint(x: 500, y: 900)))
        // A side panel on the right (from x 1100): to 60 pt out, anywhere over it.
        #expect(rail("side").captures(CGPoint(x: 1041, y: 300)) && !rail("side").captures(CGPoint(x: 1039, y: 300)))
        #expect(rail("side").captures(CGPoint(x: 1270, y: 300)))
        // A sheet: 24 pt round it.
        #expect(rail("sheet").captures(CGPoint(x: 177, y: 400)) && !rail("sheet").captures(CGPoint(x: 175, y: 400)))
        // Where zones meet, the nearest rail: under the top row at y 120, the second row.
        #expect(HandRail.capturing(CGPoint(x: 500, y: 120), in: rails)?.id == "dock2")
        #expect(HandRail.capturing(CGPoint(x: 100, y: 120), in: rails)?.id == "top")
    }

    /// MS2: after a release, no capture again until the absolute pointer has left the larger zone.
    @Test func noRecaptureUntilTheZoneIsLeft() {
        var hand = Mover(at: CGPoint(x: 100, y: 150))
        #expect(hand.rail == "top")
        hand.move(0, 0.35, over: 0.35)
        #expect(hand.rail == nil)
        // Still inside the zone (150 is past MS1's 24 pt growth, inside MS2's 100 pt): no capture.
        hand.rest()
        #expect(hand.rail == nil)
        hand.absolute = CGPoint(x: 100, y: 160)
        #expect(hand.step().mode == .brush)
        // Out of the zone (below 170), then back in: captured.
        hand.absolute = CGPoint(x: 100, y: 200)
        hand.step()
        hand.absolute = CGPoint(x: 100, y: 150)
        #expect(hand.step().mode == .pointer && hand.rail == "top")
    }

    /// A 0.2 hu wobble across the row does not release; a 0.30 hu pull toward the canvas does,
    /// back to the brush; the row captures again only once the absolute pointer has left it.
    @Test func pullTowardTheCanvasReleases() {
        var hand = Mover(at: CGPoint(x: 100, y: 90))
        for _ in 0..<3 {
            hand.move(0, 0.2, over: 0.3)
            hand.move(0, -0.2, over: 0.3)
        }
        #expect(hand.rail == "top" && hand.last.fingertip.y == 40)
        hand.move(0, 0.25, over: 0.25)
        #expect(hand.rail == "top")
        hand.move(0, 0.05, over: 0.05)
        #expect(hand.rail == nil && hand.last.mode == .brush && hand.last.focused == nil)
        hand.rest()
        #expect(hand.rail == nil, "released inside the row: not captured again until it leaves")
        hand.absolute = CGPoint(x: 100, y: 300)
        hand.step()
        hand.absolute = CGPoint(x: 100, y: 90)
        #expect(hand.step().mode == .pointer && hand.rail == "top")
    }

    /// Up, away from the canvas above the top row, never releases.
    @Test func upwardPullNeverReleases() {
        var hand = Mover(at: CGPoint(x: 100, y: 90))
        hand.move(0, -2, over: 1)
        hand.rest()
        #expect(hand.rail == "top" && hand.last.fingertip.y == 40)
        #expect((hand.c.pull(of: .right) ?? 1) == 0)
    }

    /// No release while the fingers close or pinch (or a press is held).
    @Test func noReleaseWhilePinched() {
        var hand = Mover(at: CGPoint(x: 100, y: 90))
        hand.move(0, 0.5, over: 0.5, closing: true)
        #expect(hand.rail == "top")
        hand.move(0, 0.5, over: 0.5, pinch: true)
        #expect(hand.rail == "top" && hand.last.pressed == "l1")
        // The press held still on its tap target; on release it taps.
        #expect(hand.last.fingertip == CGPoint(x: 112, y: 40))
        hand.step()
        #expect(P.taps(hand.c.takeEvents()) == ["l1"])
        #expect(hand.rail == "top")
    }

    /// A pull down from the top row while the absolute pointer is over the side panel hands the
    /// hand straight to the panel's rail.
    @Test func topRowHandsOverToTheSidePanel() {
        var hand = Mover(at: CGPoint(x: 1150, y: 90))
        #expect(hand.rail == "top")
        hand.absolute = CGPoint(x: 1180, y: 300)
        hand.step()
        #expect(hand.rail == "top", "captured: the absolute pointer does not move it")
        hand.move(0, 0.35, over: 0.35)
        #expect(hand.rail == "side" && hand.last.mode == .pointer)
        #expect(hand.last.fingertip.x == 1180 && hand.last.focused == "s1")
    }

    /// A grabbed slider in the side panel: 1.5 hu across is its whole range; the rail holds still.
    @Test func sliderGrabSpansOneAndAHalfHandUnits() {
        var hand = Mover(at: CGPoint(x: 1180, y: 242))
        #expect(hand.rail == "side" && hand.last.focused == "s0")
        let start = hand.last.fingertip
        hand.step(pinch: true)
        hand.move(1.5, 0, over: 0.5, pinch: true)
        #expect(hand.last.fingertip == start && hand.last.isDragging)
        let offsets = hand.c.takeEvents().compactMap { if case let .slider("s0", offset) = $0 { offset } else { nil } }
        #expect(abs((offsets.last ?? 0) - 1) < 1e-6, "\(offsets.last ?? 0)")
        // Moving toward the canvas while holding never releases.
        hand.move(-1, 0, over: 0.5, pinch: true)
        #expect(hand.rail == "side")
        #expect(P.railSliderSpan == 1.5)
    }

    /// A free rail (an open menu) moves in both axes and releases 0.30 hu past its edge.
    @Test func freeRailReleasesPastItsEdge() {
        var menuChrome = Self.chrome
        let frame = CGRect(x: 400, y: 200, width: 300, height: 300)
        menuChrome.menus = [HandChrome.Menu(id: "m", frame: frame, items: ["m0", "m1"])]
        menuChrome.targets += [HandChrome.Target(id: "m0", frame: CGRect(x: 420, y: 220, width: 260, height: 40)),
                               HandChrome.Target(id: "m1", frame: CGRect(x: 420, y: 270, width: 260, height: 40))]
        var hand = Mover(at: CGPoint(x: 550, y: 600), chrome: menuChrome)
        hand.absolute = CGPoint(x: 550, y: 280)
        hand.step()
        #expect(hand.rail == "sheet" && hand.last.fingertip == CGPoint(x: 550, y: 290) && hand.last.focused == "m1")
        // At 0.5 hu/s (500 pt a hand unit): right 0.3 hu reaches the edge (x 700); 0.15 hu past
        // it holds; 0.30 hu past releases.
        hand.move(0.45, 0, over: 0.9)
        #expect(hand.rail == "sheet" && hand.last.fingertip.x <= 700)
        hand.move(0.16, 0, over: 0.32)
        #expect(hand.rail == nil && hand.last.mode == .brush)
    }

    // MARK: Strokes that run onto the chrome (HS2)

    /// The whole pipeline over this chrome: the right hand's fingertip at window points, every
    /// 1/60 s, with a pinch ratio.
    @MainActor
    struct Painter {
        var pipeline = HandPipeline()
        var t = 0.0
        var point: CGPoint
        var outputs: [HandOutput] = []
        var events: [HandPointerEvent] = []
        var notes: [String] = []
        /// HS3: frames a second.
        var rate = 60.0

        init(at point: CGPoint, rate: Double = 60) {
            self.point = point
            self.rate = rate
            pipeline.chrome = HandRailTests.chrome
            for _ in 0..<30 { step(ratio: 1) }
        }

        @discardableResult
        mutating func step(ratio: Double, to target: CGPoint? = nil) -> HandOutput? {
            if let target { point = target }
            let pose = TipHand.pose(at: point, chrome: HandRailTests.chrome, pinch: ratio)
            let out = pipeline.process(HandFrame(time: 100 + t, poses: [pose]))
            outputs += out
            events += pipeline.takePointerEvents()
            notes += pipeline.takeMisses()
            t += 1.0 / rate
            return out.first { $0.hand == .right }
        }

        /// Pinched, moving in a straight line to `target` over `frames` frames.
        mutating func stroke(to target: CGPoint, frames: Int, ratio: Double = 0.1) {
            let start = point
            for index in 1...frames {
                let f = CGFloat(index) / CGFloat(frames)
                step(ratio: ratio, to: CGPoint(x: start.x + (target.x - start.x) * f, y: start.y + (target.y - start.y) * f))
            }
        }

        var grabs: Int { events.filter { if case .dragBegan = $0 { true } else { false } }.count }
        var presses: Int { grabs + events.filter { if case .tap = $0 { true } else { false } }.count }
        var ups: [HandOutput] { outputs.filter { $0.event == .up } }
    }

    /// A stroke dragged onto the side panel ends at its edge (the last point outside, never
    /// under the panel); the side rail captures the hand; the pinch, still closed, grabs nothing;
    /// once it opens and closes again, it grabs the slider.
    @Test func aStrokeOntoTheSidePanelEndsAndIsCaptured() {
        var painter = Painter(at: CGPoint(x: 900, y: 330))
        for _ in 0..<6 { painter.step(ratio: 0.1) }
        #expect(painter.outputs.last?.event == .touch)
        painter.stroke(to: CGPoint(x: 1180, y: 330), frames: 30)
        #expect(painter.ups.count == 1)
        let edge = HandRailTests.panel.minX / 1280
        #expect(painter.outputs.filter { $0.event == .touch }.allSatisfy { $0.position.x < edge }, "painted under the panel")
        #expect(painter.ups.first.map { $0.position.x < edge } == true)
        #expect(painter.notes.contains("stroke ended at chrome side"), "\(painter.notes)")
        #expect(painter.pipeline.rail(of: .right) == "side")
        // Still pinched: nothing grabbed, nothing painted.
        for _ in 0..<30 { painter.step(ratio: 0.1) }
        #expect(painter.presses == 0)
        #expect(painter.outputs.suffix(30).allSatisfy { $0.event == .hover })
        // A 66 ms opening is not enough; 120 ms is.
        for _ in 0..<4 { painter.step(ratio: 0.5) }
        for _ in 0..<4 { painter.step(ratio: 0.1) }
        #expect(painter.presses == 0)
        for _ in 0..<8 { painter.step(ratio: 0.5) }
        for _ in 0..<4 { painter.step(ratio: 0.1) }
        #expect(painter.grabs == 1, "\(painter.events)")
    }

    /// The same for the top row: the stroke ends at the bar's edge, the top rail captures the hand,
    /// and the next pinch after opening presses a button.
    @Test func aStrokeOntoTheTopRowEndsAndIsCaptured() {
        var painter = Painter(at: CGPoint(x: 500, y: 300))
        for _ in 0..<6 { painter.step(ratio: 0.1) }
        painter.stroke(to: CGPoint(x: 800, y: 40), frames: 30)
        #expect(painter.ups.count == 1)
        let edge = HandRailTests.rightBar.maxY / 720
        #expect(painter.outputs.filter { $0.event == .touch }.allSatisfy { $0.position.y > edge }, "painted under the bar")
        #expect(painter.notes.contains("stroke ended at chrome top"), "\(painter.notes)")
        #expect(painter.pipeline.rail(of: .right) == "top")
        for _ in 0..<20 { painter.step(ratio: 0.1) }
        #expect(painter.presses == 0)
        for _ in 0..<8 { painter.step(ratio: 0.5) }
        for _ in 0..<4 { painter.step(ratio: 0.1) }
        // A tap fires on release (HP3: after the 100 ms grace).
        for _ in 0..<10 { painter.step(ratio: 0.5) }
        #expect(painter.presses == 1, "\(painter.events)")
    }

    /// A stroke that runs near a panel (inside its capture zone, not over it) keeps painting.
    @Test func aStrokeNearAPanelKeepsPainting() {
        var painter = Painter(at: CGPoint(x: 800, y: 330))
        for _ in 0..<6 { painter.step(ratio: 0.1) }
        painter.stroke(to: CGPoint(x: 1080, y: 330), frames: 30)
        painter.stroke(to: CGPoint(x: 1080, y: 450), frames: 20)
        #expect(painter.ups.isEmpty)
        #expect(painter.outputs.last?.event == .touch)
        #expect(painter.pipeline.rail(of: .right) == nil)
        #expect(painter.notes.allSatisfy { !$0.hasPrefix("stroke ended") })
    }

    // MARK: Focus dwell and side speed (HS3)

    /// Captured by the side rail on s1 (its zone is its own extent, 280 to 324 pt down; s2's
    /// starts at 340).
    private func onS1(rate: Double = 60) -> Mover {
        var hand = Mover(at: CGPoint(x: 1150, y: 302), rate: rate)
        hand.rest(0.2)
        return hand
    }

    /// HS3: vertical rails run 300 to 1500 pt a hand unit; rows keep 500 to 2000.
    @Test func sideRailSpeedCurve() {
        #expect(P.railGain(speed: 0.2, axis: .vertical) == 300 && P.railGain(speed: 0.5, axis: .vertical) == 300
                && P.railGain(speed: 1.5, axis: .vertical) == 900 && P.railGain(speed: 2.5, axis: .vertical) == 1500
                && P.railGain(speed: 6, axis: .vertical) == 1500)
        #expect(P.railGain(speed: 0.5) == 500 && P.railGain(speed: 2.5) == 2000)
        // 0.1 hu slowly down the side panel: about 30 pt.
        var hand = onS1()
        let start = hand.last.fingertip.y
        hand.move(0, 0.1, over: 0.25)
        hand.rest()
        #expect(abs(hand.last.fingertip.y - start - 30) <= 4, "\(hand.last.fingertip)")
    }

    /// HS3: a 15 pt wobble across the zone edge (from 7.5 pt short of s2's zone to 7.5 pt into
    /// it, slow enough that the rail pointer follows it), held there for seconds, never moves the
    /// focus: it never gets 8 pt in.
    @Test func wobbleAcrossAZoneEdgeKeepsTheFocus() {
        var hand = onS1()
        #expect(hand.last.focused == "s1" && hand.rail == "side")
        // Down into the gap before s2's zone (its edge at 340), slowly, to about 332.5.
        hand.move(0, 0.1, over: 0.25)
        hand.rest()
        let start = hand.last.fingertip.y
        hand.move(0, Double(332.5 - start) / 300, over: 0.2)
        hand.rest()
        var ys: [CGFloat] = []
        for _ in 0..<6 {
            for direction in [1.0, -1.0] {
                for _ in 0..<Int(0.4 * hand.rate) {
                    hand.move(0, direction * 0.05 / (0.4 * hand.rate), over: 1 / hand.rate)
                    ys.append(hand.last.fingertip.y)
                    #expect(hand.last.focused == "s1", "switched at y \(hand.last.fingertip.y)")
                }
                hand.rest(0.2)
            }
        }
        print(String(format: "rails: wobble %.1f to %.1f pt", ys.min() ?? 0, ys.max() ?? 0))
        #expect((ys.max() ?? 0) > 340 && (ys.min() ?? 0) < 340, "the wobble never crossed the edge")
        #expect((ys.max() ?? 0) < 348, "the wobble went 8 pt in: \(ys.max() ?? 0)")
    }

    /// HS3: 8 pt or more into the next zone, held 80 ms, moves the focus; the highlight leans
    /// toward it meanwhile. Timed from the first frame the rail pointer is 8 pt in.
    @Test func deliberateMoveSwitchesAfterTheDwell() {
        for rate in [30.0, 60.0] {
            var hand = onS1(rate: rate)
            var deep: Double?, switched: Double?, leaned = false
            let frames = Int(0.4 * rate)
            for index in 0..<Int(0.9 * rate) {
                let out = index < frames ? { hand.move(0, 0.2 / Double(frames), over: 1 / rate); return hand.last! }() : hand.step()
                let t = hand.t - 1 / rate
                if deep == nil, out.fingertip.y >= 348 { deep = t }
                if out.lean.dy > 0, out.focused == "s1" { leaned = true }
                if switched == nil, out.focused == "s2" { switched = t }
            }
            guard let deep, let switched else {
                Issue.record("at \(rate) fps: deep \(String(describing: deep)), switched \(String(describing: switched))")
                continue
            }
            let delay = switched - deep
            print(String(format: "rails: focus moved %.0f ms after the pointer was 8 pt in at %.0f fps", delay * 1000, rate))
            #expect(delay >= P.focusDwell - 1e-9 && delay <= P.focusDwell + 1 / rate + 1e-9)
            #expect(leaned)
        }
    }

    /// HS3: timing is in seconds: the focus dwell and the release grace come out the same at 30
    /// and 60 frames a second (within a frame).
    @Test func dwellAndReleaseAreTheSameAt30And60fps() {
        func releaseDelay(rate: Double) -> Double? {
            var painter = Painter(at: CGPoint(x: 1150, y: 302), rate: rate)
            for _ in 0..<Int(0.3 * rate) { painter.step(ratio: 1) }
            for _ in 0..<Int(0.3 * rate) { painter.step(ratio: 0.1) }
            guard painter.grabs == 1 else { return nil }
            let opened = painter.t
            for _ in 0..<Int(0.5 * rate) {
                painter.step(ratio: 0.5)
                if painter.events.contains(where: { if case .dragEnded = $0 { true } else { false } }) { return painter.t - 1 / rate - opened }
            }
            return nil
        }
        let slow = releaseDelay(rate: 30), fast = releaseDelay(rate: 60)
        print("rails: release after \(slow.map { Int($0 * 1000) } ?? -1) ms at 30 fps, \(fast.map { Int($0 * 1000) } ?? -1) ms at 60 fps")
        #expect(slow != nil && fast != nil)
        if let slow, let fast {
            #expect(abs(slow - HandTrackingSettings.releaseAfter) <= 1.0 / 30 + 1e-9)
            #expect(abs(fast - HandTrackingSettings.releaseAfter) <= 1.0 / 60 + 1e-9)
        }
    }
}
