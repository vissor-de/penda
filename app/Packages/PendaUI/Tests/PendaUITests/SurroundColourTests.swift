@testable import PendaEngine
import PendaUI
import Testing

/// Step UP2: the on-screen canvas view clears its margin to the window surface; the engine's own
/// clear (offscreen, snapshot, export, pins) stays #050506. No frames are rendered here.
@Suite struct SurroundColourTests {
    @Test func rendererDefaultIsTheEngineClear() {
        #expect(PendaRenderer.defaultSurroundColorHex == 0x050506)
    }

    @Test func appSetsTheWindowSurface() {
        #expect(PendaTokens.Surface.canvasMargin.hex == PendaTokens.Surface.window.hex)
        #expect(PendaTokens.Surface.canvasMargin.hex == 0x1C1D21)
    }

    @Test func engineClearIsUnchanged() {
        #expect(PendaRenderer.clearColorHex == 0x050506)
    }
}
