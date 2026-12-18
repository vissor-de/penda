import CoreGraphics
import Foundation
import PendaEngine
import PendaStudio
import PendaUI
import Testing

/// Steps HM4 and HB1: one mapping puts the hand over the window inside its margin (hand space),
/// so the bars, dock and panels are in reach at every zoom; over them it points; over the shown
/// canvas it paints, under the marker. Synthetic frames, no camera, no rendering.
@MainActor
@Suite("HandReachTests")
struct HandReachTests {
    /// A 1280 × 720 window and its hand area.
    static let window = CGSize(width: 1280, height: 720)
    static let handArea = StudioGeometry.handArea(window: window)
    /// The canvas's fit, centred; with the right panel open, the fit left of it.
    static let fit = CGRect(x: 240, y: 135, width: 800, height: 450)
    static let fitBesidePanel = CGRect(x: 100, y: 135, width: 800, height: 450)

    /// The action bar (top right), the dock (bottom centre) and the right panel, each a region,
    /// with a target inside.
    static let actionBar = CGRect(x: 840, y: 24, width: 416, height: 60)
    static let dock = CGRect(x: 420, y: 636, width: 440, height: 60)
    static let panel = CGRect(x: 940, y: 110, width: 316, height: 500)
    static let undo = HandChrome.Target(id: "toolbar.undo", frame: CGRect(x: 852, y: 32, width: 44, height: 44))
    static let zoomFit = HandChrome.Target(id: ZoomButtonSpec.handID, frame: CGRect(x: 1000, y: 32, width: 52, height: 44))
    static let tool = HandChrome.Target(id: "dock.tool.brush", frame: CGRect(x: 432, y: 644, width: 44, height: 44))
    static let slider = HandChrome.Target(id: "slider.Size", kind: .slider(.horizontal),
                                          frame: CGRect(x: 960, y: 300, width: 276, height: 40))

    /// The canvas shown at `scale` of `fit`, centred on it, moved by `pan`.
    static func shown(_ scale: CGFloat, fit: CGRect = HandReachTests.fit, pan: CGSize = .zero) -> CGRect {
        let size = CGSize(width: fit.width * scale, height: fit.height * scale)
        return CGRect(x: fit.midX - size.width / 2 + pan.width, y: fit.midY - size.height / 2 + pan.height,
                      width: size.width, height: size.height)
    }

    static func chrome(_ canvas: CGRect, panelOpen: Bool = false) -> HandChrome {
        HandChrome(canvas: canvas, handArea: handArea,
                   regions: [actionBar, dock] + (panelOpen ? [panel] : []),
                   targets: [undo, zoomFit, tool] + (panelOpen ? [slider] : []))
    }

    static let zooms: [(name: String, scale: CGFloat, pan: CGSize)] = [
        ("50%", 0.5, .zero), ("fit", 1, .zero), ("200%", 2, .zero), ("200% panned", 2, CGSize(width: -260, height: 140)),
    ]

    /// A hand held still at `share` of the canvas as shown, open or pinching; the last output.
    static func hold(_ chrome: HandChrome, at share: SIMD2<Double>, pinch: Bool = false) -> HandOutput {
        var pipeline = HandPipeline()
        pipeline.chrome = chrome
        var output: HandOutput?
        for frame in 0..<4 {
            output = pipeline.process(HandFrame(time: 100 + Double(frame) / 30,
                                                poses: [TipHand.pose(at: chrome.windowPoint(share), chrome: chrome,
                                                                     pinch: pinch ? 0.1 : 1)]))[0]
        }
        return output!
    }

    /// A hand held 1 s pointing at window point `point`; the last output.
    static func point(_ chrome: HandChrome, to point: CGPoint) -> HandOutput {
        var pipeline = HandPipeline()
        pipeline.chrome = chrome
        var output: HandOutput?
        for frame in 0...60 {
            output = pipeline.process(HandFrame(time: 100 + Double(frame) / 60, poses: [TipHand.pose(at: point, chrome: chrome)]))[0]
        }
        return output!
    }

    /// HM4: the same hand position reaches each control at every zoom, at the same window point
    /// (the mapping is to the window, never to the canvas), and points there.
    @Test func reachSameAtEveryZoom() {
        for (target, panelOpen) in [(Self.undo, false), (Self.zoomFit, false), (Self.tool, false), (Self.slider, true)] {
            var points: [CGPoint] = []
            for zoom in Self.zooms {
                let canvas = Self.shown(zoom.scale, pan: zoom.pan)
                let output = Self.point(Self.chrome(canvas, panelOpen: panelOpen), to: target.centre)
                #expect(output.pointer?.mode == .pointer, "\(target.id) at \(zoom.name)")
                #expect(output.pointer?.focused == target.id, "\(target.id) at \(zoom.name)")
                #expect(output.event == .hover)
                if let point = output.pointer?.fingertip { points.append(point) }
            }
            #expect(points.count == Self.zooms.count && Set(points.map { "\($0)" }).count == 1, "\(target.id)")
        }
    }

    /// HM4: a pinch paints only on the shown canvas: its middle at 50 %; beside it (inside the
    /// hand area, off the canvas) it hovers and never paints.
    @Test func paintsOnlyOnCanvas() {
        let chrome = Self.chrome(Self.shown(0.5))
        let centre = Self.hold(chrome, at: SIMD2(0.5, 0.5), pinch: true)
        #expect(centre.event == .touch)
        #expect(abs(centre.position.x - 0.5) < 1e-5 && abs(centre.position.y - 0.5) < 1e-5)
        #expect(centre.pointer?.mode == .brush && centre.pointer?.focused == nil)
        let edge = Self.hold(chrome, at: SIMD2(-0.1, 0.5), pinch: true)
        #expect(edge.isPinching && !edge.isInside)
        #expect(edge.event == .hover)
    }

    @Test func markerMatchesStroke() {
        let grid = GridSize(width: 1600, height: 900)
        for canvas in [Self.shown(0.5), Self.shown(2, pan: CGSize(width: 80, height: -40))] {
            let chrome = Self.chrome(canvas)
            let output = Self.hold(chrome, at: SIMD2(0.45, 0.55), pinch: true)
            #expect(output.event == .touch)
            var tracker = ContactTracker()
            let events = HandContacts.events([output], canvas: grid, tool: .dropper, at: 100, tracker: &tracker)
            guard case let .update(contact)? = events.last else {
                Issue.record("no contact")
                continue
            }
            let stroke = SIMD2(Double(contact.position.x) / Double(grid.width), Double(contact.position.y) / Double(grid.height))
            #expect(abs(stroke.x - output.position.x) < 1e-6 && abs(stroke.y - output.position.y) < 1e-6)
            // The marker is drawn at the canvas share it paints at, under the hand's paint point.
            var pipeline = HandPipeline()
            pipeline.chrome = chrome
            let marker = chrome.windowPoint(output.position)
            let tip = TipHand.tip(chrome.windowPoint(SIMD2(0.45, 0.55)), chrome: chrome)
            let hand = chrome.handWindowPoint(pipeline.handPoint(tip))
            #expect(abs(marker.x - hand.x) < 0.05 && abs(marker.y - hand.y) < 0.05)
        }
    }

    @Test func strokeUnderMarkerAtFit() {
        let output = Self.hold(Self.chrome(Self.fit), at: SIMD2(0.5, 0.5), pinch: true)
        #expect(output.event == .touch)
        #expect(abs(output.position.x - 0.5) < 1e-5 && abs(output.position.y - 0.5) < 1e-5)
    }
}
