import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PendaUI

/// The bundled icons and font load (step 4.1); the studio layout's derived sizes hold.
@MainActor
@Suite struct AssetTests {
    @Test(arguments: PendaIcon.allCases)
    func iconLoads(_ icon: PendaIcon) throws {
        let image = try #require(icon.nsImage, "\(icon.name) is not in the asset catalog")
        #expect(image.size.width > 0 && image.size.height > 0)
        #expect(image.isTemplate, "\(icon.name) should render as a template")
    }

    /// The catalog holds exactly the icons the enum names.
    @Test func catalogMatchesEnum() throws {
        let catalog = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/PendaUI/Resources/Icons.xcassets")
        let sets = try FileManager.default.contentsOfDirectory(atPath: catalog.path)
            .filter { $0.hasSuffix(".imageset") }.map { String($0.dropLast(".imageset".count)) }
        #expect(Set(sets) == Set(PendaIcon.allCases.map(\.name)))
    }

    @Test func geistRegisters() throws {
        #expect(PendaFont.register())
        for name in PendaFont.faces.values {
            #expect(NSFont(name: name, size: 12) != nil, "\(name) did not load")
        }
        let licence = try String(contentsOf: try #require(PendaFont.licenceURL), encoding: .utf8)
        #expect(licence.contains("SIL OPEN FONT LICENSE"))
    }

    /// The board's window (1920 × 1080 pt at 2×) with no panel open: since FT1 the canvas fills
    /// the window inside its 24 pt margin (the bars float over it), 96 % (67 % before).
    @Test func boardZoom() {
        let pixels = CGSize(width: 3840, height: 2160)
        let rect = StudioGeometry.canvasRect(window: CGSize(width: 1920, height: 1080), canvasPixels: pixels)
        let width = 1032.0 * 16 / 9
        #expect(abs(rect.minX - (1920 - width) / 2) < 0.001 && rect.minY == 24 && abs(rect.width - width) < 0.001 && rect.height == 1032)
        #expect(StudioGeometry.zoomPercent(canvas: rect, canvasPixels: pixels, displayScale: 2) == 96)
    }

    /// The minimum window clears every bar and panel with the board's margins.
    @Test func minimumWindow() {
        PendaFont.register()
        let size = StudioMetrics.minimumWindowSize()
        let margin = PendaTokens.Layout.windowMargin, gap = PendaTokens.Layout.panelGap
        let band = margin + PendaTokens.Layout.barHeight + gap
        #expect(size.height >= 2 * band + PendaTokens.Panel.physicsHeight)
        #expect(size.height >= 2 * band + PendaTokens.Panel.toolHeightMax)
        #expect(size.width >= 2 * margin + PendaTokens.Panel.materialWidth)
        #expect(size.width >= StudioMetrics.dockWidth() + 2 * (margin + StudioMetrics.handsChipWidth() + gap))
        #expect(size.width <= 1920 && size.height <= 1080, "the board's own window must fit")
    }
}
