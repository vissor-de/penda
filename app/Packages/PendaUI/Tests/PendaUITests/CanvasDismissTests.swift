import PendaStudio
import PendaUI
import Testing

/// Step KB1: a click or pinch on the canvas closes a floating sheet or popover and paints
/// nothing; a side panel stays open and the canvas paints.
struct CanvasDismissTests {
    // MARK: Mouse (CanvasInputView asks FloatingUI.canvasPress)

    @Test func sheetsCloseFromTheCanvas() {
        for panel in [StudioPanel.colour, .allTools, .material] {
            let open = FloatingUI(panel: panel)
            #expect(open.canvasPress == .close, "\(panel)")
            #expect(open.closed() == FloatingUI(panel: .none))
        }
    }

    @Test func sidePanelsStayAndThePressPaints() {
        for panel in [StudioPanel.none, .tool, .physics] {
            #expect(FloatingUI(panel: panel).canvasPress == .paint, "\(panel)")
        }
    }

    @Test func aPopoverClosesAndItsPanelStays() {
        let open = FloatingUI(panel: .physics, popover: true)
        #expect(open.canvasPress == .close)
        #expect(open.closed() == FloatingUI(panel: .physics))
        #expect(open.closed().canvasPress == .paint)
        #expect(FloatingUI(panel: .colour, popover: true).closed() == FloatingUI(panel: .none))
    }

    // MARK: Hands

    struct Pinches {
        var pipeline = HandPipeline()
        var t = 0.0
        var touched = false

        /// A frame with the right index on the middle of the canvas, pinched or open.
        mutating func step(pinch: Bool) {
            let pose = HandPose.make(.right, index: SIMD2(0.5, 0.5), palm: 0.08, pinch: pinch ? 0.1 : 1)
            let outputs = pipeline.process(HandFrame(time: 100 + t, poses: [pose]))
            if outputs.contains(where: { $0.event == .touch }) { touched = true }
            t += 1.0 / 60
        }
    }

    @Test func aPinchOnTheCanvasClosesTheSheetAndPaintsNothing() {
        var hand = Pinches()
        hand.pipeline.floatingOpen = true
        for _ in 0..<10 { hand.step(pinch: false) }
        hand.step(pinch: true)
        let first = hand.pipeline.takeCloseFloating(), second = hand.pipeline.takeCloseFloating()
        #expect(first && !second)
        // The sheet is gone; the same pinch, still held, never paints.
        hand.pipeline.floatingOpen = false
        for _ in 0..<20 { hand.step(pinch: true) }
        #expect(!hand.touched)
        // Open, then the next pinch paints.
        for _ in 0..<10 { hand.step(pinch: false) }
        for _ in 0..<5 { hand.step(pinch: true) }
        #expect(hand.touched)
        let closes = hand.pipeline.takeCloseFloating()
        #expect(!closes)
    }

    @Test func withNothingFloatingAPinchPaints() {
        var hand = Pinches()
        for _ in 0..<10 { hand.step(pinch: false) }
        for _ in 0..<5 { hand.step(pinch: true) }
        #expect(hand.touched)
        let closes = hand.pipeline.takeCloseFloating()
        #expect(!closes)
    }

    /// A stroke already under way when a sheet opens goes on: only a new pinch closes it.
    @Test func aStrokeUnderWayGoesOn() {
        var hand = Pinches()
        for _ in 0..<10 { hand.step(pinch: false) }
        for _ in 0..<5 { hand.step(pinch: true) }
        hand.pipeline.floatingOpen = true
        hand.touched = false
        for _ in 0..<5 { hand.step(pinch: true) }
        #expect(hand.touched)
        let closes = hand.pipeline.takeCloseFloating()
        #expect(!closes)
    }
}
