import AppKit
import Foundation
@testable import PendaStudio
@testable import PendaUI
import SwiftUI
import Testing

/// Step DK1: the dock sits at the top by default, beside the top bars when the window is wide
/// enough and under them when not; Settings keeps the bottom, which is the earlier layout.
@MainActor @Suite struct DockPositionTests {
    typealias T = PendaTokens

    static var state: StudioState {
        let tools = ["brush", "pen", "spray", "lift", "blend"].map { ToolItem(id: $0, name: $0, icon: .brush) }
        var state = StudioState(title: "Morning harbour", materialName: "Watercolour paper", dock: tools)
        state.dockPosition = .top
        return state
    }

    static func width<V: View>(_ view: V) -> CGFloat {
        PendaFont.register()
        return NSHostingView(rootView: view.fixedSize().environment(\.colorScheme, .dark)).fittingSize.width
    }

    /// The document bar, the action bar and the dock, measured as laid out.
    static var measured: (document: CGFloat, action: CGFloat, dock: CGFloat) {
        let state = Self.state, actions = StudioActions()
        return (width(DocumentBar(state: state, actions: actions)), width(ActionBar(state: state, actions: actions, zoom: 100)),
                width(ToolDock(state: state, actions: actions)))
    }

    static func row(_ window: CGSize, _ position: DockPosition = .top) -> DockRow {
        let bars = measured
        return StudioGeometry.dockRow(position, window: window, documentBar: bars.document, actionBar: bars.action, dock: bars.dock)
    }

    /// The gaps between the centred dock and the two bars on the top row.
    static func gaps(_ window: CGSize) -> (left: CGFloat, right: CGFloat) {
        let bars = measured, margin = T.Layout.windowMargin
        let dock = StudioGeometry.dockFrame(.topRow, width: bars.dock, window: window)
        return (dock.minX - (margin + bars.document), (window.width - margin - bars.action) - dock.maxX)
    }

    static let windows = [CGSize(width: 1148, height: 906), CGSize(width: 1440, height: 900), CGSize(width: 2056, height: 1214)]

    @Test func theDefaultIsTop() throws {
        #expect(AppSettings().dockPosition == .top)
        let empty = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(empty.dockPosition == .top)
        let older = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"hideInterfaceKey":"tab","guideDone":true}"#.utf8))
        #expect(older.dockPosition == .top && older.guideDone)
        var bottom = AppSettings()
        bottom.dockPosition = .bottom
        let again = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(bottom))
        #expect(again.dockPosition == .bottom)
        #expect(StudioState(title: "", materialName: "").dockPosition == .top)
    }

    @Test func theRowAtEachWindow() {
        let bars = Self.measured
        print("DK1 measured: document \(bars.document), action \(bars.action), dock \(bars.dock)")
        for window in Self.windows {
            let gaps = Self.gaps(window), row = Self.row(window)
            print("DK1 \(Int(window.width))×\(Int(window.height)): gaps \(gaps.left), \(gaps.right) → \(row)")
            let fits = gaps.left >= T.Layout.panelGap && gaps.right >= T.Layout.panelGap
            #expect(row == (fits ? .topRow : .secondRow), "\(window)")
        }
        // 2056 × 1214 shares the top row with a panel gap or more each side.
        let wide = Self.gaps(CGSize(width: 2056, height: 1214))
        #expect(Self.row(CGSize(width: 2056, height: 1214)) == .topRow)
        #expect(wide.left >= T.Layout.panelGap && wide.right >= T.Layout.panelGap)
        // 1148 × 906 (the smallest window): measured, too narrow to share; the second row.
        let small = Self.gaps(CGSize(width: 1148, height: 906))
        #expect(small.left < T.Layout.panelGap || small.right < T.Layout.panelGap)
        #expect(Self.row(CGSize(width: 1148, height: 906)) == .secondRow)
        // The second row sits a panel gap under the top bars.
        let second = StudioGeometry.dockFrame(.secondRow, width: bars.dock, window: CGSize(width: 1148, height: 906))
        #expect(second.minY == T.Layout.windowMargin + T.Layout.barHeight + T.Layout.panelGap)
        #expect(StudioGeometry.dockFrame(.topRow, width: bars.dock, window: CGSize(width: 2056, height: 1214)).minY == T.Layout.windowMargin)
    }

    /// Bottom: the earlier layout, frame for frame.
    @Test func bottomIsTodaysLayout() {
        let margin = T.Layout.windowMargin, band = StudioGeometry.band, bars = Self.measured
        for window in Self.windows + [CGSize(width: 1028, height: 1214)] {
            #expect(Self.row(window, .bottom) == .bottom)
            let dock = StudioGeometry.dockFrame(.bottom, width: bars.dock, window: window)
            #expect(dock == CGRect(x: (window.width - bars.dock) / 2, y: window.height - margin - T.Layout.barHeight,
                                   width: bars.dock, height: T.Layout.barHeight))
            let sizes = [CGSize(width: 248, height: 600), CGSize(width: 840, height: 502), CGSize(width: 380, height: 718)]
            for size in sizes {
                #expect(StudioGeometry.panelFrame(.right, size: size, window: window, dock: .bottom)
                        == CGRect(x: window.width - margin - size.width, y: (window.height - size.height) / 2, width: size.width, height: size.height))
                #expect(StudioGeometry.panelFrame(.topRight, size: size, window: window, dock: .bottom)
                        == CGRect(x: window.width - margin - size.width, y: band, width: size.width, height: size.height))
                #expect(StudioGeometry.panelFrame(.topLeft, size: size, window: window, dock: .bottom)
                        == CGRect(x: margin, y: band, width: size.width, height: size.height))
                #expect(StudioGeometry.panelFrame(.bottom, size: size, window: window, dock: .bottom)
                        == CGRect(x: (window.width - size.width) / 2, y: window.height - band - size.height, width: size.width, height: size.height))
            }
            #expect(StudioGeometry.sheetArea(width: 320, window: window, dock: .bottom)
                    == CGRect(x: (window.width - 320) / 2, y: band, width: 320, height: window.height - 2 * band))
            #expect(StudioGeometry.hudShift(.bottom) == 0)
            for place in [GuideSpec.Place.top(0.1), .top(0.4), .top(0.95), .overDock] {
                let dockTop = window.height - margin - T.Layout.barHeight
                let old: CGFloat = switch place {
                case .overDock: dockTop - T.Guide.overDock - T.Guide.height
                case let .top(share): max(band, min(share * window.height, dockTop - T.Layout.panelGap - T.Guide.height))
                }
                #expect(GuidePill.top(place, window: window.height, pillHeight: T.Guide.height, dock: .bottom) == old)
            }
        }
    }

    /// Top: All tools and the palette (Colour) open under the dock, a panel gap clear, and fit
    /// with the window margin below, on both rows at every size down to the smallest window.
    @Test func sheetsOpenBelowTheDock() {
        let margin = T.Layout.windowMargin, gap = T.Layout.panelGap, bars = Self.measured
        let minimum = StudioMetrics.minimumWindowSize()
        let sheets = [("All tools", CGSize(width: T.AllTools.width, height: StudioMetrics.allToolsHeightMax)),
                      ("Colour", CGSize(width: T.Colour.width, height: T.Colour.height))]
        for window in Self.windows + [minimum] {
            for row in [DockRow.topRow, .secondRow] {
                let dock = StudioGeometry.dockFrame(row, width: bars.dock, window: window)
                for (name, size) in sheets {
                    let frame = StudioGeometry.panelFrame(.bottom, size: size, window: window, dock: row)
                    #expect(frame.minY == dock.maxY + gap, "\(name) \(row) \(window)")
                    #expect(frame.maxY <= window.height - margin + 0.001, "\(name) \(row) \(window): \(frame)")
                    #expect(frame.minX >= margin && frame.maxX <= window.width - margin, "\(name) \(row) \(window)")
                }
                // The Colour sheet hangs from the top of its room, under the dock, inside the margins.
                let area = StudioGeometry.sheetArea(width: T.Colour.width, window: window, dock: row)
                #expect(area.minY == dock.maxY + gap)
                #expect(area.maxY == window.height - margin)
                #expect(area.minX >= margin && area.maxX <= window.width - margin)
                #expect(T.Colour.height <= area.height, "Colour \(row) \(window)")
            }
        }
    }

    /// Top: the status, notice, debug, hint and guide pills sit under the dock's row.
    @Test func topPillsSitBelowTheDock() {
        let gap = T.Layout.panelGap, bars = Self.measured
        for window in Self.windows {
            for row in [DockRow.topRow, .secondRow] {
                let dock = StudioGeometry.dockFrame(row, width: bars.dock, window: window)
                let shift = StudioGeometry.hudShift(row)
                let status = StudioGeometry.topBand(row)
                #expect(status >= dock.maxY + gap)
                // The notice and the debug pill under the status pill's row.
                #expect(T.Notice.top + shift >= status + T.Layout.barHeight + gap)
                #expect(T.Hands.debugTop + shift > T.Notice.top + shift)
                for place in [GuideSpec.Place.top(0), .top(0.4), .overDock] {
                    #expect(GuidePill.top(place, window: window.height, pillHeight: T.Guide.height, dock: row) >= dock.maxY + gap,
                            "\(place) \(row) \(window)")
                }
            }
        }
    }

    /// The dock's hand region in the studio laid out at `window`, or nil.
    static func dockRegion(_ state: StudioState, window: CGSize) -> CGRect? {
        let registry = HandTargetRegistry()
        var state = state
        state.handsOverlay = HandsOverlaySpec(targets: registry)
        let host = NSHostingView(rootView: StudioLayout(state: state) { Color.clear }.environment(\.colorScheme, .dark))
        host.frame = CGRect(origin: .zero, size: window)
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        return registry.regions["dock"]
    }

    static func close(_ a: CGRect?, _ b: CGRect) -> Bool {
        guard let a else { return false }
        return abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
    }

    /// FT2: in full screen the dock follows the setting. Top: it comes back with the top bars, on
    /// DK1's row by measured width, and its hand region is there; Bottom: today's full-screen
    /// dock, bottom centre, revealed from the bottom edge.
    @Test func fullScreenFollowsTheSetting() {
        let bars = Self.measured
        for window in [CGSize(width: 2056, height: 1214), CGSize(width: 1440, height: 900)] {
            var top = Self.state
            top.fullScreen = .top
            let row = Self.row(window)
            let region = Self.dockRegion(top, window: window)
            print("FT2 full screen top \(window): \(row) \(String(describing: region))")
            #expect(Self.close(region, StudioGeometry.dockFrame(row, width: bars.dock, window: window)), "\(window)")
            #expect(row == (window.width == 2056 ? .topRow : .secondRow))
            // Revealed from the bottom edge, the top dock stays at rest (the small dock).
            top.fullScreen = .bottom
            #expect(Self.dockRegion(top, window: window) == nil)

            var bottom = Self.state
            bottom.dockPosition = .bottom
            bottom.fullScreen = .bottom
            let today = CGRect(x: (window.width - bars.dock) / 2, y: window.height - PendaTokens.Layout.windowMargin - PendaTokens.Layout.barHeight,
                               width: bars.dock, height: PendaTokens.Layout.barHeight)
            #expect(Self.close(Self.dockRegion(bottom, window: window), today), "\(window)")
            bottom.fullScreen = .top
            #expect(Self.dockRegion(bottom, window: window) == nil)
        }
        // The top edge's band reaches under the dock's second row; Bottom keeps today's band.
        let window = CGSize(width: 1440, height: 900)
        let onDock = CGPoint(x: 720, y: StudioGeometry.dockFrame(.secondRow, width: bars.dock, window: window).midY)
        #expect(FullScreenReveal.reveal(pointer: onDock, window: window, dock: .top) == .top)
        #expect(FullScreenReveal.reveal(pointer: onDock, window: window, dock: .bottom) == .rest)
        #expect(FullScreenReveal.reveal(pointer: CGPoint(x: 720, y: 880), window: window, dock: .top) == .bottom)
    }

    /// The dock's hand region is reported where the dock is drawn: top centre with the dock on
    /// top, bottom centre with it at the bottom.
    @Test func theDockRegionFollowsTheDock() {
        PendaFont.register()
        for (position, window) in [(DockPosition.top, CGSize(width: 2056, height: 1214)), (.top, CGSize(width: 1148, height: 906)),
                                   (.bottom, CGSize(width: 1440, height: 900))] {
            let registry = HandTargetRegistry()
            var state = Self.state
            state.dockPosition = position
            state.handsOverlay = HandsOverlaySpec(targets: registry)
            let host = NSHostingView(rootView: StudioLayout(state: state) { Color.clear }.environment(\.colorScheme, .dark))
            host.frame = CGRect(origin: .zero, size: window)
            for _ in 0..<5 {
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            let region = registry.regions["dock"]
            let expected = StudioGeometry.dockFrame(Self.row(window, position), width: Self.measured.dock, window: window)
            print("DK1 dock region \(position) \(window): \(String(describing: region)) expected \(expected)")
            #expect(region != nil)
            if let region {
                #expect(abs(region.minX - expected.minX) < 1 && abs(region.minY - expected.minY) < 1
                        && abs(region.width - expected.width) < 1 && abs(region.height - expected.height) < 1, "\(position) \(window)")
            }
        }
    }
}
