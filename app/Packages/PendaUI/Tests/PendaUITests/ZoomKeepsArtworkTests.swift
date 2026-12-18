import CoreGraphics
import CryptoKit
import Foundation
import MetalKit
import PendaEngine
import PendaStudio
import PendaUI
import Testing

/// Step Z1: zoom, window resize, full screen and a display's scale never touch the artwork. Each
/// material's scripted scene is painted offscreen, restored into the app's renderer on a Metal
/// view with no window, paused, and then taken through every presentation change the Studio
/// makes, as the Studio makes it: the layout's canvas placement, the view's frame and drawable,
/// the renderer's canvas rectangle, and the canvas view asking for its canvas again (as a view
/// built again would). The state, the creation counters and the picture must not move.
@Suite("ZoomKeepsArtworkTests", .serialized)
struct ZoomKeepsArtworkTests {
    static let canvas = OffscreenSession.canvas
    static let canvasPixels = CGSize(width: canvas.width, height: canvas.height)
    static let window = CGSize(width: 1512, height: 945)
    static let generation = 1

    /// A Metal view with no window and the app's renderer on it.
    @MainActor
    final class Host {
        let view: MTKView
        let renderer: PendaRenderer
        var window = ZoomKeepsArtworkTests.window
        var scale: CGFloat = 2
        var zoom = CanvasZoom()
        var fullScreen = false

        init(materialID: String) throws {
            view = MTKView(frame: CGRect(origin: .zero, size: ZoomKeepsArtworkTests.window), device: nil)
            view.autoResizeDrawable = false
            renderer = try PendaRenderer(view: view)
            view.delegate = renderer
            renderer.canvasRect = nil
            try renderer.startCanvas(size: ZoomKeepsArtworkTests.canvas, materialID: materialID,
                                     generation: ZoomKeepsArtworkTests.generation)
            present()
        }

        /// What the Studio does on a change: StudioLayout places the canvas view, the view takes
        /// that frame and its drawable follows at the display's scale, and the canvas view's update
        /// sets the shown rectangle and asks for its canvas (CanvasView.apply).
        func present() {
            let fit = fullScreen
                ? StudioGeometry.immersiveRect(window: window, canvasPixels: ZoomKeepsArtworkTests.canvasPixels)
                : StudioGeometry.canvasRect(window: window, canvasPixels: ZoomKeepsArtworkTests.canvasPixels)
            let placement = StudioGeometry.canvasPlacement(zoom: zoom, fit: fit, window: window,
                                                           margin: CGFloat(PendaRenderer.canvasMargin))
            view.frame = CGRect(origin: .zero, size: placement.frame)
            let drawable = CGSize(width: (placement.frame.width * scale).rounded(), height: (placement.frame.height * scale).rounded())
            if view.drawableSize != drawable {
                view.drawableSize = drawable
                renderer.mtkView(view, drawableSizeWillChange: drawable)
            }
            renderer.canvasRect = placement.shownRect.map {
                CanvasMapping.Rect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height)
            }
            _ = try? renderer.startCanvas(size: ZoomKeepsArtworkTests.canvas, materialID: renderer.materialID,
                                      generation: ZoomKeepsArtworkTests.generation)
            frames(3)
        }

        func zoom(percent: CGFloat) {
            let fit = StudioGeometry.canvasRect(window: window, canvasPixels: ZoomKeepsArtworkTests.canvasPixels)
            let fitPercent = CanvasZoom.fitPercent(fit: fit, canvasPixels: ZoomKeepsArtworkTests.canvasPixels, displayScale: scale)
            var next = zoom
            next.zoom(to: CanvasZoom.zoom(forPercent: percent, fitPercent: fitPercent),
                      around: CGPoint(x: window.width / 2, y: window.height / 2), fit: fit, window: window)
            if abs(next.zoom - 1) < 0.001, next.pan == .zero { next = CanvasZoom() }
            zoom = next
            present()
        }

        func frames(_ count: Int) {
            for _ in 0..<count {
                renderer.draw(in: view)
                Thread.sleep(forTimeInterval: 0.004)
            }
        }

        /// Draws frames until `result` holds a value (the renderer answers on a background queue).
        func wait<T: Sendable>(_ ask: (@escaping @Sendable (T) -> Void) -> Void) throws -> T {
            let box = Box<T>()
            ask { value in box.set(value) }
            for _ in 0..<2000 {
                if let value = box.value { return value }
                renderer.draw(in: view)
                Thread.sleep(forTimeInterval: 0.005)
            }
            throw CancellationError()
        }

        func state() throws -> Data {
            let result: Result<ArtworkSnapshot, any Error> = try wait { done in renderer.captureArtwork { done($0) } }
            return try result.get().stateBytes
        }

        func picture() throws -> [UInt16] {
            let result: Result<ArtworkPicture, any Error> = try wait { done in renderer.capturePicture(longSide: nil) { done($0) } }
            return try result.get().halfFloats
        }

        var counters: [Int] { [renderer.simulationBuilds, renderer.canvasClears] }
    }

    final class Box<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: T?
        var value: T? { lock.withLock { stored } }
        func set(_ value: T) { lock.withLock { stored = value } }
    }

    // MARK: Scenes

    /// A scripted scene painted offscreen: drops of three colours (liquids and marbling) or
    /// three brush strokes (paper and canvas), played to 2 s.
    static func scene(_ materialID: String) throws -> ArtworkSnapshot {
        let session = try OffscreenSession(definition: MaterialLibrary().material(id: materialID))
        let painted = materialID == "canvas" || materialID == "watercolour-paper"
        var tracker = ContactTracker()
        for index in 0..<3 {
            session.inkSlot = index
            let id = UInt64(10 + index)
            let from = 0.1 + 0.5 * Double(index)
            let start = SIMD2<Float>(1200 + 700 * Float(index), 900)
            for step in 0...30 {
                let time = from + 0.01 * Double(step)
                let point = painted ? start + SIMD2(Float(step) * 20, Float(step) * 8) : start
                session.push(.update(tracker.contact(id: id, position: point, timestamp: time, touching: true, pressure: 0.5,
                                                     tool: painted ? .brush(.round) : .dropper, source: .mouse)))
            }
            session.push(.update(tracker.contact(id: id, position: start, timestamp: from + 0.31, touching: false, pressure: 0.5,
                                                 tool: painted ? .brush(.round) : .dropper, source: .mouse)))
            session.push(.ended(id: id, timestamp: from + 0.31))
        }
        try session.run(until: 2)
        return try session.captureArtwork()
    }

    /// A renderer showing `materialID`'s scene, paused.
    @MainActor
    static func host(_ materialID: String) throws -> Host {
        let snapshot = try scene(materialID)
        let host = try Host(materialID: materialID)
        host.renderer.speed = .paused
        host.renderer.restoreArtwork(snapshot)
        host.frames(3)
        return host
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Tests

    static let materials = ["water", "watercolour-paper", "oil-on-water", "marbling", "canvas"]

    /// Zoom, resize, full screen and the backing scale: the state hash after each is the one at
    /// 100%, nothing is built or cleared again, and back at 100% and the original size the
    /// picture is byte-identical.
    @Test(arguments: materials)
    @MainActor
    func presentationNeverTouchesTheArtwork(_ materialID: String) throws {
        let host = try Self.host(materialID)
        host.zoom(percent: 100)
        let state = try host.state()
        let picture = try host.picture()
        let counters = host.counters
        #expect(!state.isEmpty && picture.contains { $0 != 0 })
        var checked: [String] = []
        func check(_ name: String) throws {
            let now = try host.state()
            #expect(now == state, "\(materialID): state changed after \(name)")
            #expect(host.counters == counters, "\(materialID): \(name) built or cleared (\(host.counters) from \(counters))")
            checked.append(name)
        }
        for percent: CGFloat in [25, 50, 200, 400, 100] {
            host.zoom(percent: percent)
            try check("zoom \(Int(percent))%")
        }
        host.window = CGSize(width: 900, height: 600)
        host.present()
        try check("window smaller")
        host.window = CGSize(width: 2400, height: 1400)
        host.present()
        try check("window larger")
        host.window = Self.window
        host.present()
        host.fullScreen = true
        host.window = CGSize(width: 1728, height: 1117)
        host.present()
        try check("full screen")
        host.fullScreen = false
        host.window = Self.window
        host.present()
        try check("full screen left")
        host.scale = 1
        host.present()
        try check("scale 1")
        host.scale = 2
        host.present()
        try check("scale 2")
        // A view built again (SwiftUI): it asks for its canvas with the same generation.
        try host.renderer.startCanvas(size: Self.canvas, materialID: materialID, generation: Self.generation)
        host.frames(3)
        try check("canvas view built again")
        host.zoom(percent: 100)
        let after = try host.picture()
        #expect(after == picture, "\(materialID): the picture changed")
        // The hook does see a fresh canvas: a new generation (New canvas's Create) clears it. Before
        // Z1 a canvas view built again kept its generation in the view, started from 0, and did this.
        #expect(try host.renderer.startCanvas(size: Self.canvas, materialID: materialID, generation: Self.generation + 1))
        host.frames(3)
        #expect(host.counters[1] == counters[1] + 1)
        print("Z1 \(materialID): state \(Self.digest(state)) kept through \(checked.joined(separator: ", ")); "
            + "builds \(counters[0]), clears \(counters[1]); picture same \(after == picture)")
    }

    /// Undo after zooming takes back the step before it.
    @Test @MainActor func undoSurvivesZoom() throws {
        let host = try Self.host("water")
        let before = try host.state()
        host.renderer.speed = .normal
        var tracker = ContactTracker()
        let now = CACurrentMediaTime()
        for step in 0...20 {
            host.renderer.contacts.push(tracker.contact(id: 7, position: SIMD2(1900, 1000), timestamp: now + 0.01 * Double(step),
                                                        touching: true, pressure: 0.5, tool: .dropper, source: .mouse))
        }
        host.renderer.contacts.push(tracker.contact(id: 7, position: SIMD2(1900, 1000), timestamp: now + 0.21, touching: false,
                                                    pressure: 0.5, tool: .dropper, source: .mouse))
        host.renderer.contacts.end(id: 7, timestamp: now + 0.21)
        let deadline = Date().addingTimeInterval(0.5)
        while Date() < deadline { host.frames(1) }
        host.renderer.speed = .paused
        host.frames(3)
        let painted = try host.state()
        #expect(painted != before)
        host.zoom(percent: 200)
        host.zoom(percent: 50)
        host.renderer.undo()
        host.frames(3)
        let undone = try host.state()
        print("Z1 undo after zoom: before \(Self.digest(before)), painted \(Self.digest(painted)), undone \(Self.digest(undone))")
        #expect(undone == before)
    }

    /// The Finger is offered where it does something: not on silk (no flow step), canvas or
    /// linen (not a tool there); on water it is.
    @Test func fingerOnlyWhereItWorks() {
        let library = MaterialLibrary()
        for id in ["water", "silk", "canvas", "linen", "honey", "watercolour-paper", "marbling"] {
            let params = library.material(id: id).params
            let dock = ToolCatalog.dock(for: params).map(\.id)
            let all = ToolCatalog.allTools(for: params, materialName: id).groups.flatMap(\.items).map(\.id)
            let finger = ToolCatalog.Entry.finger.rawValue
            let offered = !["silk", "canvas", "linen"].contains(id)
            #expect(dock.contains(finger) == offered, "\(id) dock")
            #expect(all.contains(finger) == offered, "\(id) All tools")
            #expect(Tool.finger.works(on: params) == offered, "\(id)")
        }
        // The hands guide's stroke step takes the Dropper where the Finger is not offered.
        var flow = HandsGuideFlow(dropperWorks: true, fingerWorks: false)
        flow.frame([HandOutput(hand: .left, contactID: 1, position: .zero, isInside: true, isPinching: false, pressure: 0, event: .hover)])
        flow.frame([HandOutput(hand: .left, contactID: 1, position: .zero, isInside: true, isPinching: true, pressure: 1, event: .touch)])
        #expect(flow.step == .stroke && flow.tool == .dropper)
    }
}
