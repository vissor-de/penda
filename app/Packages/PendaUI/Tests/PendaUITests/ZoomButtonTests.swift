import CoreGraphics
@testable import PendaUI
import Testing

/// Step ZM1: the zoom percentage is a button: at the fit it goes to 100 %, otherwise it fits.
@MainActor
@Suite("ZoomButtonTests")
struct ZoomButtonTests {
    @Test func atTheFitItGoesToActualSize() {
        #expect(CanvasZoom().isFit)
        #expect(ZoomButtonSpec.action(isFit: CanvasZoom().isFit) == .actualSize)
        #expect(ZoomButtonSpec.help(isFit: true) == "Actual size ⌘1")
    }

    @Test func otherwiseItFitsTheWindow() {
        let zoomed = CanvasZoom(zoom: 2)
        #expect(!zoomed.isFit)
        #expect(ZoomButtonSpec.action(isFit: zoomed.isFit) == .fitToWindow)
        #expect(ZoomButtonSpec.help(isFit: false) == "Fit to window ⌘0")
        var panned = CanvasZoom()
        panned.pan = CGSize(width: 10, height: 0)
        #expect(ZoomButtonSpec.action(isFit: panned.isFit) == .fitToWindow)
    }

    @Test func handTargetID() {
        #expect(ZoomButtonSpec.handID == "toolbar.zoomFit")
    }

    /// The button runs the closures it is given (the menu's own, wired in the app).
    @Test func runsTheGivenClosures() {
        var ran: [String] = []
        var actions = StudioActions()
        actions.fitToWindow = { ran.append("fit") }
        actions.actualSize = { ran.append("actual") }
        for isFit in [true, false] {
            switch ZoomButtonSpec.action(isFit: isFit) {
            case .fitToWindow: actions.fitToWindow()
            case .actualSize: actions.actualSize()
            }
        }
        #expect(ran == ["actual", "fit"])
    }
}
