import Foundation
import Metal
import MetalKit
import QuartzCore
import os

/// Errors raised while setting up the engine.
public enum PendaEngineError: Error, Sendable {
    case noMetalDevice
    case commandQueueUnavailable
    case shaderFunctionMissing(String)
    case resourceAllocationFailed(String)
    /// A command buffer did not complete: the GPU dropped or failed its work (offscreen only).
    case gpuWorkFailed(String)
}

/// Window and app state the host reads once per second for the frame line, to explain frame rates.
public struct HostState: Equatable, Sendable {
    public var appActive: Bool
    public var keyWindow: Bool
    /// True when the window's occlusion state lacks `.visible`.
    public var occluded: Bool
    /// Current refresh rate of the window's display mode, in Hz (0 when unknown).
    public var displayModeHz: Double

    public init(appActive: Bool, keyWindow: Bool, occluded: Bool, displayModeHz: Double) {
        self.appActive = appActive
        self.keyWindow = keyWindow
        self.occluded = occluded
        self.displayModeHz = displayModeHz
    }
}

/// Draws into an `MTKView`: steps the liquid at a fixed rate and draws it each frame.
///
/// The view does not drive itself. The host calls `view.draw()` from a display link and sets
/// `frameTargetTimestamp` first, so simulation time follows the frames that are presented.
@MainActor
public final class PendaRenderer: NSObject, MTKViewDelegate {
    /// The standard canvas size in pixels: landscape 3840 × 2160, the size at launch.
    public nonisolated static let canvasWidth = 3840
    public nonisolated static let canvasHeight = 2160
    static let canvas = GridSize(width: canvasWidth, height: canvasHeight)
    /// The canvas in use, in pixels (step 4.4: `newCanvas(size:materialID:)` changes it).
    public private(set) var canvas = PendaRenderer.canvas
    /// Highest frame rate the engine asks for.
    public static let preferredFramesPerSecond = 120
    /// A frame interval longer than this many target intervals is logged as a gap.
    static let gapFactor = 3.0
    /// Space between the canvas and the window edge, in points.
    public static let canvasMargin: Double = 48
    /// The GPU budget is this share of the frame: 6 ms at 120 Hz, 12 ms at 60 Hz.
    static let gpuBudgetShare = 0.72
    /// An "over_budget" line is logged when the GPU time over a window passes this share of the budget.
    static let overBudgetThreshold = 0.85
    static let budgetWindow: Double = 2

    private static let framesInFlight = 3
    nonisolated static let clearColorHex: UInt32 = 0x050506

    /// Step UP2: what the on-screen view clears to round the canvas (its margin), so the band
    /// matches the app's window surround. Only the view's own clear reads it (view.clearColor, used
    /// by the drawable's pass and the reduced pass); offscreen, snapshot and export renders keep
    /// `clearColorHex`. Defaults to `clearColorHex`: nothing changes unless the app sets it.
    public nonisolated static let defaultSurroundColorHex: UInt32 = clearColorHex
    public var surroundColorHex: UInt32 = PendaRenderer.defaultSurroundColorHex {
        didSet { surroundView?.clearColor = Self.metalColor(hex: surroundColorHex) }
    }
    private weak var surroundView: MTKView?

    private static func metalColor(hex: UInt32) -> MTLClearColor {
        let clear = LinearColor.linearDisplayP3(hex: hex)
        return MTLClearColor(red: Double(clear.x), green: Double(clear.y), blue: Double(clear.z), alpha: 1)
    }
    /// Hover ring: #16171A at 28% opacity, 1.5 points wide.
    private static let hoverColorHex: UInt32 = 0x16171A
    private static let hoverOpacity: Float = 0.28
    private static let hoverLineWidth: Double = 1.5

    /// Called once per second on the main actor with the latest stats.
    public var onStats: (@MainActor (FrameStats) -> Void)?

    /// The current display's maximum refresh rate in Hz, supplied by the host app.
    /// Used for the target frame interval and written to the log.
    public var displayMaxRefreshRate: Int = 0 {
        didSet { timer.targetInterval = Self.targetInterval(displayMaxRefreshRate: displayMaxRefreshRate) }
    }

    /// Name of the display the canvas is on, supplied by the host app, for the log.
    public var displayName: String = ""

    /// Drops ink on a fixed rhythm, for testing without input.
    public var isDemoEmitterEnabled = false

    /// Input pushes contacts here; the renderer drains them once per frame.
    public let contacts = ContactQueue()

    /// The active tool, for the log. Each contact carries its own tool. Choosing a brush type
    /// sets the Brush panel to that type's size.
    public var tool: Tool = .dropper {
        didSet {
            guard tool != oldValue else { return }
            if let type = tool.brushType, type != brush.type {
                var settings = BrushSettings.defaults(for: type)
                settings.water = brush.water
                settings.pigment = brush.pigment
                settings.wetOnWet = brush.wetOnWet
                brush = settings
            }
            logSelection()
        }
    }

    /// The Brush panel's values (step 3.17).
    public var brush = BrushSettings.defaults(for: .round) {
        didSet { contactProcessor.brush = brush }
    }

    /// The other tool panels' values (step 4.3): every default is the engine's old constant.
    public var options = ToolOptions() {
        didSet {
            contactProcessor.options = options
            marbling.pourRate = options.pourRate
            marbling.combAlternate = options.combAlternate
            paperPresenter.resistColour = options.resistColour.presentColour
        }
    }

    /// The weight of the ink the dropper lays from ink slot `slot` (0...3) on a liquid seen from the
    /// side (step 4.3): positive sinks, negative floats, times the material's gravity. In slots it is
    /// the slot's own value, so it moves all of that slot's ink in the liquid from then on; once the
    /// liquid carries colour (step D3) it acts on ink laid from then on, and on the picked colour's.
    public func inkWeight(slot: Int) -> Float {
        simulation.inkSlots[dropSlots[min(max(slot, 0), 3)]].weight
    }

    /// Sets the weight of ink slot `slot`'s ink (see `inkWeight(slot:)`). A material change puts
    /// the bundled inks back.
    /// Each change is an undo step of the control's value only (step D3; a drag within the join
    /// window is one step): undo and redo put the value back through `onInkWeightChange` and never
    /// rewrite the canvas.
    public func setInkWeight(_ weight: Float, slot: Int) {
        let index = dropSlots[min(max(slot, 0), 3)]
        let before = simulation.inkSlots[index].weight
        guard before != weight else { return }
        undoMachine.recordWeight(InkWeightStep(slot: slot, before: before, after: weight), window: PhysicsStep.joinWindow)
        simulation.setInkWeight(weight, slot: index)
        reportHistory()
    }

    /// Called on the main thread when undo or redo of an ink weight step puts a value back: the
    /// dropper slot and its weight, for the control to show.
    public var onInkWeightChange: (@MainActor (Int, Float) -> Void)?

    // MARK: Base colour (step BC1)

    /// The canvas's base colour (sRGB 0xRRGGBB) under the paint; nil: the material's own.
    public private(set) var baseColour: UInt32?
    /// The base as shown: the canvas's, else the active material's own.
    public var shownBaseColour: UInt32 { baseColour ?? BaseColour.materialDefault(material) }
    /// Called on the main thread when undo or redo puts a base colour back.
    public var onBaseColourChange: (@MainActor (UInt32?) -> Void)?

    /// Sets the base with no undo step (a new canvas, an opened artwork).
    public func setBaseColour(_ hex: UInt32?) {
        baseColour = hex.map { $0 & 0xFF_FFFF }
    }

    /// Changes the base as one undo step of the value only (the canvas is not rewritten).
    /// `joining`: a drag on the Field, joined into the newest base step while it goes on.
    public func changeBaseColour(_ hex: UInt32?, joining: Bool = false) {
        let after = hex.map { $0 & 0xFF_FFFF }
        guard after != baseColour else { return }
        undoMachine.recordBase(BaseColourStep(before: baseColour, after: after), window: joining ? PhysicsStep.joinWindow : 0)
        baseColour = after
        reportHistory()
    }

    /// Puts `inks` in the four ink slots (step 4.5: a palette). The final pass colours each slot's
    /// paint with its slot's ink, so a slot that already holds paint shows the new colour too: the
    /// app changes only slots not in `slotsInUse`. The same inks as now change nothing. Choosing a
    /// material puts its bundled inks back.
    public func setInks(_ inks: [InkSlot]) {
        precondition(inks.count == 4, "There are exactly four ink slots")
        guard inks != simulation.inkSlots else { return }
        simulation.setInkSlots(inks)
        surface.setInkSlots(inks)
        paint.setInkSlots(inks)
        if !isSurface && !isPaint { dropSlots = (0..<4).map { InkSlot.dropSlot($0, in: inks) } }
        log.append("inks " + inks.map { String(format: "%06X", $0.colorHex) }.joined(separator: " "))
    }

    // MARK: Free colour (step C2)

    /// The colour picked last; it holds on the material it was picked for.
    private var chosenColour: PaintColour?

    /// The colour new brush marks lay on canvas and linen: the one picked last on this material,
    /// else the material's default colour. Paint already on the canvas keeps its colour.
    public var paintColour: PaintColour {
        if let chosenColour, chosenColour.materialID == materialID { return chosenColour }
        return PaintColour.defaultColour(for: materialID)
    }

    /// What strokes on paper and silk paint with (step C4b): the picked colour, or while all four
    /// slots hold wet paint the live colour nearest it. Elsewhere always `.exact`.
    public var paintColourStatus: PaintColourStatus {
        isSurface ? surface.slots.status : takesLiquidColour ? simulation.colourSlots.status : .exact
    }

    /// Water, honey, ink in water and milk in tea (step C5b): free colour recycles the four ink
    /// slots; oil on water carries it (step C5d). Not marbling, paper or canvas.
    private var takesLiquidColour: Bool { !isSurface && !isPaint && !isMarbling }

    /// Picks the colour new marks lay on canvas, linen, marbling, suminagashi, paper and silk. Not
    /// part of the undo history.
    public func setPaintColour(_ colour: PaintColour) {
        chosenColour = colour
        if activeSource == nil { applyPaintColour() }
    }

    // MARK: Two hands, two colours (step HM2)

    /// Sources that paint with a colour of their own (the app gives one hand the second colour);
    /// every other source paints with the picked colour.
    private var sourceColours: [ContactSource: PaintColour] = [:]
    /// Whose colour the material's colour path holds now: nil the picked colour, else a source's.
    /// It follows the source of each stroke that starts while nothing touches, through the
    /// material's own pick rules (slots, merges, locks, carried colour, fallback and status).
    private var activeSource: ContactSource?

    /// Gives `source` a colour of its own (nil: it paints with the picked colour).
    public func setSourceColour(_ colour: PaintColour?, for source: ContactSource) {
        guard sourceColours[source] != colour else { return }
        sourceColours[source] = colour
        if activeSource == source {
            if colour == nil { activeSource = nil }
            applyPaintColour()
        }
    }

    /// Called on the main thread when undo or redo puts a paint colour back (0 primary, 1 secondary).
    public var onPaintColourStep: (@MainActor (Int, UInt32) -> Void)?

    /// Records a change of one of the two paint colours as one undo step of the value only.
    /// `joining`: a drag on the Field, joined into the newest step for that colour while it goes on.
    public func recordPaintColourStep(_ step: PaintColourStep, joining: Bool = false) {
        guard step.before != step.after else { return }
        undoMachine.recordPaintColour(step, window: joining ? PhysicsStep.joinWindow : 0)
        reportHistory()
    }

    /// The colour the material's colour path holds: the active source's, else the picked one.
    private var activeColour: PaintColour? { activeSource.flatMap { sourceColours[$0] } ?? chosenColour }

    /// A stroke starting while nothing touches: the colour path takes its source's colour.
    private func followStrokeSource(_ events: [ContactEvent]) {
        guard contactProcessor.isIdle, let source = Self.touchingSource(events) else { return }
        let wanted: ContactSource? = sourceColours[source] == nil ? nil : source
        guard wanted != activeSource else { return }
        let before = activeColour
        activeSource = wanted
        if activeColour != before { applyPaintColour() }
    }

    /// The first touching sample's source.
    nonisolated static func touchingSource(_ events: [ContactEvent]) -> ContactSource? {
        for event in events { if case let .update(contact) = event, contact.touching { return contact.source } }
        return nil
    }

    /// Each source painting with a colour other than the active one: its own colour on canvas and
    /// linen, on marbling its table entry, on paper, silk and liquids the slot already holding it.
    private func sourceInks(_ events: [ContactEvent]) -> (inks: [ContactSource: ContactProcessor.SourceInk], marbling: [ContactSource: UInt32]) {
        // Only the sources drawing now or starting: a colour takes a slot early only by
        // `reserveColours` (the second hand in view).
        let drawing = contactProcessor.drawingSources(with: events)
        let active = activeColour.flatMap { $0.materialID == materialID ? $0 : nil }
        var inks: [ContactSource: ContactProcessor.SourceInk] = [:]
        var drops: [ContactSource: UInt32] = [:]
        var statuses: [ContactSource: PaintColourStatus] = [:]
        // Step FX1: each other colour's slot: held, reserved, or (carried liquids) its owner's own;
        // with every slot live, the nearest live colour (the fallback, with its status).
        var found: [UInt32: (slot: Int?, status: PaintColourStatus)] = [:]
        if takesLiquidColour { simulation.clearSourceSlots() }
        for source in ColourReservation.sources where drawing.contains(source) {
            guard let own = sourceColours[source] ?? (activeSource != nil ? chosenColour : nil), own.materialID == materialID,
                  own != active else { continue }
            if found[own.hex] == nil {
                var slot: Int?
                var status = PaintColourStatus.exact
                if isSurface {
                    slot = surface.sourceSlot(for: own)
                    if slot == nil {
                        let nearest = surface.slots.nearestSlot(for: own)
                        slot = nearest.slot
                        status = .nearestWhileWet(PaintColour(hex: nearest.hex, materialID: materialID))
                    }
                } else if takesLiquidColour {
                    slot = simulation.sourceSlot(for: own, owner: found.count)
                    if slot == nil {
                        let nearest = simulation.colourSlots.nearestSlot(for: own)
                        slot = nearest.slot
                        status = .nearestWhileWet(PaintColour(hex: nearest.hex, materialID: materialID))
                    }
                }
                found[own.hex] = (slot, status)
            }
            inks[source] = ContactProcessor.SourceInk(slot: found[own.hex]?.slot, colour: isPaint ? own.linear : nil)
            statuses[source] = found[own.hex]?.status
            if isMarbling { drops[source] = own.marblingPaint }
        }
        if sourceColourStatus != statuses { sourceColourStatus = statuses }
        return (inks, drops)
    }

    // MARK: Step FX1

    private var reservation = ColourReservation()

    /// What each source painting another colour than the active one lays now: exact, or the
    /// nearest live colour while every slot is full.
    public private(set) var sourceColourStatus: [ContactSource: PaintColourStatus] = [:]

    /// The colours both hands paint with, while a second hand is tracked ("Two hands, two colours"):
    /// on paper, silk and the liquids each gets a live slot before either hand starts a stroke, as a
    /// first stroke would take it. Nil: the second hand was lost; a slot no stroke used is given
    /// back 2 s later.
    public func reserveColours(_ colours: [PaintColour]?) {
        reservation.set(colours?.filter { $0.materialID == materialID }, now: CACurrentMediaTime())
    }

    private func tickReservation() {
        let due = reservation.tick(now: CACurrentMediaTime())
        if due.release {
            if isSurface { surface.releaseReservations() }
            if takesLiquidColour { simulation.releaseReservations() }
        } else if !due.reserve.isEmpty {
            if isSurface { surface.reserveColours(due.reserve) }
            if takesLiquidColour { simulation.reserveColours(due.reserve) }
        }
    }

    /// Until a colour is picked on this material, each mark lays its slot's colour as before.
    private func applyPaintColour() {
        let chosen = activeColour.flatMap { $0.materialID == materialID ? $0 : nil }
        paint.freeColour = chosen?.linear
        // Marbling and suminagashi (step C3): drops take the colour's table entry.
        marbling.freeColour = chosen?.marblingPaint
        // Paper and silk (step C4b): the colour gets a slot of its own.
        surface.pickColour(isSurface ? chosen : nil)
        // Liquids (step C5b): a slot from the largest densities the frames read back, resolved in
        // the next frame (a conversion to carried colour is its own undo step there, step D3).
        simulation.pickColour(takesLiquidColour ? chosen : nil, resolveNow: false)
    }

    /// The ink slots holding paint on this canvas (step 4.5): every slot a dropper, brush or pen
    /// gesture has laid since the canvas was cleared (on marbling, palette colours 0...5). Undo
    /// does not take a slot back out. Cleared with the canvas.
    public private(set) var slotsInUse: Set<Int> = [] {
        didSet { if slotsInUse != oldValue { onSlotsInUseChange?(slotsInUse) } }
    }
    /// Called on the main thread when `slotsInUse` changes.
    public var onSlotsInUseChange: (@MainActor (Set<Int>) -> Void)?

    /// Lifts a marbling pattern (step 4.3): its pulls are added in the next frame, as one undo step.
    /// Does nothing off marbling or for `.free`.
    public func applyPattern(_ pattern: MarblingPattern) {
        guard isMarbling, pattern != .free else { return }
        pendingPatterns.append(pattern)
    }

    private var pendingPatterns: [MarblingPattern] = []

    // MARK: Artworks (step 4.7)

    /// A capture waiting for the canvas to be idle (no contact down), and its answer.
    private var artworkCapture: (@Sendable (Result<ArtworkSnapshot, any Error>) -> Void)?
    /// A saved state to put in place on the next frame (after the canvas it needs is set up).
    private var artworkRestore: ArtworkSnapshot?
    private let artworkQueue = DispatchQueue(label: "pro.penda.artwork", qos: .utility)

    /// Captures the canvas's state for its artwork file at the start of the next frame with no
    /// gesture under way; `completion` gets it on a background queue once its bytes are copied
    /// and compressed (never on the render path). A second request replaces the first, whose
    /// completion gets `busy`.
    public func captureArtwork(_ completion: @escaping @Sendable (Result<ArtworkSnapshot, any Error>) -> Void) {
        artworkCapture?(.failure(ArtworkStateError.busy))
        artworkCapture = completion
    }

    /// Puts a saved state in place on the next frame. Call after `newCanvas` with the artwork's
    /// size and material and after its physics and inks are set; the history starts empty.
    public func restoreArtwork(_ snapshot: ArtworkSnapshot) {
        artworkRestore = snapshot
    }

    /// Called with an error when a restore fails (the canvas stays cleared).
    public var onArtworkError: ((any Error) -> Void)?

    private func carryOutArtworkRequests(_ recorder: FrameRecorder) {
        if let snapshot = artworkRestore {
            artworkRestore = nil
            do {
                guard let carrier = stateCarriers.first as? any FileStateCarrier else { throw ArtworkStateError.notAState }
                let (layout, cpu, host, staging) = try ArtworkCapture.staging(for: snapshot, carrier: carrier, canvas: canvas,
                                                                              pool: undoMachine.pool)
                let machine = undoMachine
                recorder.copies { buffer in
                    _ = machine.restoreFile(layout: layout, staging: staging, cpu: cpu, into: carrier, commandBuffer: buffer)
                }
                // The artwork's colour; none saved (older files): the material's default.
                // (no colour picked: each mark its slot's colour, as before).
                activeSource = nil
                if isSurface, surface.openedWithSlots {
                    // Paper and silk with free colour (step C4c): the slots and the pick came back
                    // with the state.
                    chosenColour = surface.slots.picked
                } else if takesLiquidColour, simulation.openedWithColour {
                    // Water and honey with colour state (step D3): the slots, the pick and the mode
                    // came back with the state.
                    chosenColour = simulation.colourSlots.picked
                } else {
                    chosenColour = host.paintColour
                    applyPaintColour()
                }
                baseColour = host.baseColour
                onBaseColourChange?(host.baseColour)
                var fresh = ContactProcessor(canvas: canvas, simSize: simulation.grids.simSize, material: material)
                fresh.brush = host.brush
                fresh.options = host.options
                contactProcessor = fresh
                brush = host.brush
                options = host.options
                gestures = GestureTracker()
                historyRequest = nil
                reportHistory()
            } catch {
                onArtworkError?(error)
            }
        }
        guard let completion = artworkCapture, !gestures.isActive, contactProcessor.isIdle else { return }
        artworkCapture = nil
        do {
            guard let carrier = stateCarriers.first as? any FileStateCarrier else { throw ArtworkStateError.notAState }
            let pending = undoMachine.prepare(stateCarriers, host: contactProcessor)
            let cpu = try ArtworkCapture.cpu(layout: pending.layout, cpu: pending.cpu, carrier: carrier,
                                             paintColour: isPaint || isMarbling ? paintColour : nil,
                                             baseColour: baseColour)
            let canvas = canvas
            let time = material.marbling != nil ? marbling.time : isPaint ? paint.time : isSurface ? surface.time : simulation.time
            var encoded = false
            recorder.copies { buffer in
                encoded = undoMachine.encodeFile(pending, commandBuffer: buffer, queue: artworkQueue) { raw in
                    completion(.success(ArtworkCapture.snapshot(cpu: cpu, raw: raw, canvas: canvas, time: time)))
                }
            }
            if !encoded { completion(.failure(ArtworkStateError.noStaging)) }
        } catch {
            completion(.failure(error))
        }
    }

    /// Pictures asked for: drawn after the next frame's steps (step 4.7: thumbnails, Copy image).
    private var pictureRequests: [(size: GridSize, completion: @Sendable (Result<ArtworkPicture, any Error>) -> Void)] = []

    /// The canvas as a picture `longSide` px on its long side (nil: the canvas's own size), drawn
    /// after the next frame's steps; `completion` gets it on a background queue.
    public func capturePicture(longSide: Int?, _ completion: @escaping @Sendable (Result<ArtworkPicture, any Error>) -> Void) {
        let size = longSide.map { ArtworkImage.thumbnailSize(canvas: canvas, longSide: $0) } ?? canvas
        pictureRequests.append((size, completion))
    }

    private func encodePictures(_ recorder: FrameRecorder) {
        let requests = pictureRequests
        pictureRequests = []
        for request in requests {
            let size = request.size
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: size.width,
                                                                      height: size.height, mipmapped: false)
            descriptor.usage = .renderTarget
            descriptor.storageMode = .private
            let rowBytes = size.width * 8
            guard let target = device.makeTexture(descriptor: descriptor),
                  let readback = device.makeBuffer(length: rowBytes * size.height, options: .storageModeShared),
                  let uniforms = device.makeBuffer(length: MemoryLayout<RenderUniforms>.stride, options: .storageModeShared) else {
                request.completion(.failure(ArtworkStateError.noStaging))
                continue
            }
            let mapping = CanvasMapping(viewWidth: Double(size.width), viewHeight: Double(size.height), scale: 1, canvas: canvas,
                                        margin: 0)
            var values = makeUniforms(mapping: mapping, hover: nil)
            withUnsafeBytes(of: &values) { uniforms.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = metalClearColor
            if isMarbling {
                presenter.encodeMarbling(into: recorder, marbling: marbling, uniforms: uniforms, offset: 0, pass: pass)
            } else if isPaint {
                paintPresenter.encode(into: recorder, paint: paint, uniforms: uniforms, offset: 0, pass: pass)
            } else if isSurface {
                paperPresenter.encode(into: recorder, surface: surface, uniforms: uniforms, offset: 0,
                                      light: surface.material.light, pass: pass)
            } else {
                presenter.encode(into: recorder, ink: simulation.grids.ink.read, surface: simulation.grids.surface.read,
                                 uniforms: uniforms, offset: 0, light: simulation.material.light, pass: pass,
                                 oil: InkPresenter.oilRender(material: simulation.material, inkSlots: simulation.inkSlots,
                                                             canvasShortSide: canvas.shortSide),
                                 oilCarried: simulation.oilCarriedActive,
                                 liquid: takesLiquidColour ? simulation.liquidPresentSlots : nil,
                                 scatterField: takesLiquidColour ? simulation.carriedScatterField : nil)
            }
            let held = PictureReadback(buffer: readback, uniforms: uniforms)
            let queue = artworkQueue
            let completion = request.completion
            recorder.copies { buffer in
                guard let blit = buffer.makeBlitCommandEncoder() else { return }
                blit.label = "Picture Readback"
                blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                          sourceSize: MTLSize(width: size.width, height: size.height, depth: 1), to: readback,
                          destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * size.height)
                blit.endEncoding()
                buffer.addCompletedHandler { _ in
                    queue.async {
                        let count = size.width * size.height * 4
                        let pixels = Array(UnsafeBufferPointer(start: held.buffer.contents().assumingMemoryBound(to: UInt16.self),
                                                               count: count))
                        _ = held.uniforms
                        completion(.success(ArtworkPicture(width: size.width, height: size.height, halfFloats: pixels)))
                    }
                }
            }
        }
    }

    private var metalClearColor: MTLClearColor {
        let clear = LinearColor.linearDisplayP3(hex: Self.clearColorHex)
        return MTLClearColor(red: Double(clear.x), green: Double(clear.y), blue: Double(clear.z), alpha: 1)
    }

    /// Normal speed, slow motion or paused (step 4.7).
    public var speed: SimulationClock.Speed = .normal
    private var clock = SimulationClock()

    /// A frame's input on simulation time. While paused, contacts on the canvas wait (they would
    /// pile up with no step to take them): hovers and ends still pass.
    nonisolated static func simulationEvents(_ events: [ContactEvent], frame: SimulationClock.Frame,
                                 speed: SimulationClock.Speed) -> [ContactEvent] {
        guard frame.rate != 1 || frame.start != frame.wallStart else { return events }
        return events.compactMap { event in
            if speed == .paused, event.isTouch { return nil }
            return event.retimed(frame.time(ofWall: event.timestamp))
        }
    }

    /// The ink slot the dropper uses: 0...3, or on marbling (step 3.43) one of its palette's
    /// colours, 0...5; other materials use slot 4 at most.
    public var inkSlot: Int = 0 {
        didSet {
            inkSlot = min(max(inkSlot, 0), 5)
            if inkSlot != oldValue { logSelection() }
        }
    }

    /// The display link's target timestamp for the frame about to be drawn (CACurrentMediaTime clock).
    /// The host sets it before each `view.draw()`; without it the frame uses the current time.
    public var frameTargetTimestamp: CFTimeInterval?

    /// The display link's current frame duration (targetTimestamp - timestamp), set by the host.
    /// It sets how many simulation steps a frame may run and the GPU budget.
    public var frameDuration: CFTimeInterval?

    /// The material: how it moves and how it is lit. Read every frame, so changes apply at once.
    /// A surface material (one with paper) runs on the surface simulation, a liquid on the fluid one.
    public var material: MaterialParams {
        get { isMarbling ? marbling.material : isPaint ? paint.material : isSurface ? surface.material : simulation.material }
        set {
            isSurface = newValue.isSurface
            isPaint = newValue.isPaint
            isMarbling = newValue.marbling != nil
            if isMarbling {
                marbling.setMaterial(newValue)
            } else if isPaint {
                paint.material = newValue
            } else if isSurface {
                surface.material = newValue
            } else {
                simulation.material = newValue
            }
            contactProcessor.material = newValue
            applyStepping()
        }
    }

    /// True while the material is a surface seen from above (paper): the surface simulation and the
    /// paper's final pass run instead of the liquid's.
    public private(set) var isSurface = false
    /// True while the material is paint on canvas (step 3.28): the paint simulation and its final
    /// pass run instead.
    public private(set) var isPaint = false
    /// True while the material is marbling (step 3.43): its operations and final pass run instead.
    public private(set) var isMarbling = false

    /// Switches to the bundled material `id` (its params and its four inks) and clears the canvas
    /// on the next frame. Unknown ids fall back to Water. Liquids run on the fluid simulation (seen
    /// from the side, or from above for oil on water), paper on the surface simulation and paint on
    /// the paint simulation. Marbling runs on its own operations (MarblingSimulation).
    public func selectMaterial(id: String) {
        let definition = materials.material(id: id)
        guard definition.id != materialID else { return }
        material = definition.params
        dropSlots = (0..<4).map(definition.dropSlot)
        simulation.colourSlots.clearWeightOverride()
        simulation.setInkSlots(definition.inks)
        surface.setInkSlots(definition.inks)
        paint.setInkSlots(definition.inks)
        materialID = definition.id
        applyPaintColour()
        clearRequested = true
        slotsInUse = []
        pendingPhysics = []
        // History is per material for now (document history comes in Phase 4).
        undoMachine.clear()
        historyRequest = nil
        log.append("material id=\(definition.id)")
    }

    /// Starts a new, empty canvas of `size` px in material `id` (step 4.4). A size other than the
    /// current one builds every simulation again for it (grids scale with the canvas, at the same
    /// canvas px per cell); either way the canvas is cleared and undo history goes. `size` must be
    /// one `CanvasSize` allows.
    public func newCanvas(size: GridSize, materialID id: String) throws {
        precondition(CanvasSize.isValid(width: size.width, height: size.height), "Unsupported canvas \(size)")
        if size != canvas {
            let definition = materials.material(id: id)
            let fluid = try FluidSimulation(device: device, library: library, canvas: size, material: MaterialParams.water)
            let newPresenter = try InkPresenter(device: device, library: library, pixelFormat: pixelFormat,
                                                dyeSize: fluid.grids.dyeSize)
            let newSurface = try SurfaceSimulation(device: device, library: library, canvas: size,
                                                   material: MaterialDefinition.watercolourPaper.params)
            newSurface.setInkSlots(MaterialDefinition.watercolourPaper.inks)
            let newPaint = try PaintSimulation(device: device, library: library, canvas: size,
                                               material: MaterialDefinition.canvas.params)
            newPaint.setInkSlots(MaterialDefinition.canvas.inks)
            let newMarbling = try MarblingSimulation(device: device, library: library, canvas: size,
                                                     dyeSize: fluid.grids.dyeSize, material: MaterialDefinition.marbling.params)
            var processor = ContactProcessor(canvas: size, simSize: fluid.grids.simSize, material: definition.params)
            processor.brush = brush
            processor.options = options
            simulation = fluid
            presenter = newPresenter
            surface = newSurface
            paint = newPaint
            marbling = newMarbling
            contactProcessor = processor
            canvas = size
            simulationBuilds += 1
            applyStepping()
            log.append("canvas \(size) · sim grid \(fluid.grids.simSize) · dye grid \(fluid.grids.dyeSize)")
        }
        // Select the material afresh, so the canvas clears even when it stays the same.
        materialID = ""
        selectMaterial(id: id)
        pendingPatterns = []
        gestures = GestureTracker()
    }

    // MARK: - Quality tiers (step 3.60)

    /// The quality tier in use: High, Balanced or Efficient (QualityTier).
    public var qualityTier: QualityTier { quality.tier }
    /// True while the tier follows the frame times (auto, the default); false while one is locked.
    public var isAutoQuality: Bool { quality.isAuto }
    /// The tier held instead of auto's choice, nil in auto.
    public var lockedQualityTier: QualityTier? { quality.locked }
    /// Step QL2: the live view's render scale in the last frame: the tier's own (QL1's cap by the
    /// canvas grid was removed: the grid is far coarser than the display, and the oil's lens
    /// shading, relief and sheen are drawn at display resolution from it).
    public private(set) var liveRenderScale: Double = 1

    /// Step QL2: the live view's render scale for a canvas of `canvas` pixels drawn over
    /// `drawnPixels` device pixels: always the tier's `renderScale`, whatever the canvas or its fit.
    public nonisolated static func liveRenderScale(tier: QualityTier, canvas: GridSize, drawnPixels: SIMD2<Double>) -> Double {
        tier.renderScale
    }
    /// The frames a second the host's display link should ask for: the tier's display rate.
    public var preferredDisplayRate: Int { quality.tier.displayRate }
    /// Called on the main thread when the tier changes, so the host can set its display link's
    /// rate to `preferredDisplayRate`.
    public var onQualityTierChange: (@MainActor (QualityTier) -> Void)?

    /// Holds `tier` whatever the frame times; nil goes back to auto. Like auto's changes it takes
    /// effect between gestures, never mid-stroke.
    public func lockQuality(_ tier: QualityTier?) {
        quality.lock(tier)
        log.append("quality lock=\(tier?.rawValue ?? "auto") tier=\(quality.tier.rawValue)")
    }

    /// The step length at the tier for the material: 1/120 s, or Efficient's 1/60 s unless the
    /// material needs substeps there (QualityTier.simulation).
    private var stepSeconds: Double { quality.tier.simulation(for: material).stepSeconds }

    /// Sets every simulation's step and the frame pacing for the tier and the material.
    private func applyStepping() {
        let seconds = stepSeconds
        simulation.stepSeconds = seconds
        surface.stepSeconds = seconds
        paint.stepSeconds = seconds
        if scheduler.timeStep != seconds { scheduler = StepScheduler(timeStep: seconds) }
    }

    /// Switches every simulation and the frame pacing to `change.tier` and logs it.
    private func applyQuality(_ change: (tier: QualityTier, reason: AutoQuality.Reason), from previous: QualityTier, p95: Double?) {
        let tier = change.tier
        applyStepping()
        let date = Date.now
        let auto = quality.isAuto
        log.append {
            String(format: "%@ quality tier=%@ from=%@ reason=%@ auto=%@ p95_ms=%@", EngineLog.timestamp(date), tier.rawValue,
                   previous.rawValue, change.reason.rawValue, "\(auto)", p95.map { String(format: "%.2f", $0) } ?? "none")
        }
        onQualityTierChange?(tier)
    }

    // MARK: - Undo (step 3.57)

    /// The step Undo would take back and the one Redo would put back, by name ("Brush Stroke"),
    /// nil when there is none.
    /// Called on the main thread when either name changes.
    public var onHistoryChange: (@MainActor (_ undoName: String?, _ redoName: String?) -> Void)?
    private var reportedHistory: (undo: String?, redo: String?) = (nil, nil)

    private func reportHistory() {
        let names = (undoActionName, redoActionName)
        guard names != reportedHistory else { return }
        reportedHistory = names
        onHistoryChange?(names.0, names.1)
    }

    public var undoActionName: String? { historyRequest == nil ? undoMachine.history.undoName : nil }
    public var redoActionName: String? { historyRequest == nil ? undoMachine.history.redoName : nil }

    /// Undoes the last gesture on the next frame: the active material's state from just before it
    /// began comes back, time included.
    public func undo() {
        if undoMachine.history.undoName != nil { historyRequest = .undo }
    }

    /// Redoes the last undone gesture on the next frame: the state current when Undo was pressed.
    public func redo() {
        if undoMachine.history.redoName != nil { historyRequest = .redo }
    }

    // MARK: Physics (step 4.6)

    /// Called on the main thread when undo or redo of a physics step changes the material.
    public var onMaterialChange: (@MainActor (MaterialParams) -> Void)?
    private var pendingPhysics: [(name: String, step: PhysicsStep)] = []

    /// Changes physics parameters now (ids of `PhysicsParameters`), as one undo step named `name`
    /// ("Change Thickness"; a preset "Apply Stormy"): the canvas as it is now and the values
    /// before come back on undo. Changes of the same parameters under the same name in quick
    /// succession (a slider's drag) are one step.
    public func changePhysics(_ values: [String: Float], name: String) {
        let bundled = materials.material(id: materialID).params
        let ids = Array(values.keys)
        let before = PhysicsParameters.values(ids, in: material, bundled: bundled)
        let updated = PhysicsParameters.applying(values, to: material, bundled: bundled)
        let after = PhysicsParameters.values(ids, in: updated, bundled: bundled)
        guard after != before else { return }
        material = updated
        if let index = pendingPhysics.lastIndex(where: { $0.name == name && Set($0.step.after.keys) == Set(after.keys) }) {
            pendingPhysics[index].step.after = after
        } else {
            pendingPhysics.append((name, PhysicsStep(before: before, after: after)))
        }
        log.append("physics \(name) " + after.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
    }

    /// Records the physics changes since the last frame: each joins the newest step, or becomes
    /// one with the canvas as it is now.
    private func recordPhysics(_ recorder: FrameRecorder) {
        guard !pendingPhysics.isEmpty else { return }
        for change in pendingPhysics where !undoMachine.history.join(change.name, physics: change.step, window: PhysicsStep.joinWindow) {
            let pending = undoMachine.prepare(stateCarriers, host: contactProcessor)
            recorder.copies { buffer in
                if let snapshot = undoMachine.encode(pending, commandBuffer: buffer) {
                    undoMachine.record(change.name, state: snapshot, physics: change.step)
                }
            }
        }
        pendingPhysics = []
    }

    /// After an undo or redo of a physics step: its values before (undo) or after (redo).
    private func restorePhysics(_ values: [String: Float]) {
        material = PhysicsParameters.applying(values, to: material, bundled: materials.material(id: materialID).params)
        onMaterialChange?(material)
    }

    /// The simulation the material runs on: the one undo captures.
    private var stateCarriers: [any StateCarrier] {
        isMarbling ? [marbling] : isPaint ? [paint] : isSurface ? [surface] : [simulation]
    }

    private func carryOutHistoryRequest(_ recorder: FrameRecorder) {
        guard let request = historyRequest else { return }
        historyRequest = nil
        // An ink weight step (step D3): the control's value only, the canvas as it is.
        if request == .undo ? undoMachine.history.undoIsValueOnly : undoMachine.history.redoIsValueOnly {
            let entry = request == .undo ? undoMachine.undoValue() : undoMachine.redoValue()
            if let step = entry?.inkWeight {
                let value = request == .undo ? step.before : step.after
                simulation.setInkWeight(value, slot: dropSlots[min(max(step.slot, 0), 3)])
                onInkWeightChange?(step.slot, value)
            }
            if let step = entry?.baseColour {
                let value = request == .undo ? step.before : step.after
                baseColour = value
                onBaseColourChange?(value)
            }
            if let step = entry?.paintColour {
                onPaintColourStep?(step.which, request == .undo ? step.before : step.after)
            }
            reportHistory()
            return
        }
        // A physics step's values go back with it (step 4.6).
        let physics = request == .undo ? undoMachine.history.undoStack.last?.physics.map(\.before)
            : undoMachine.history.redoStack.last?.entry.physics.map(\.after)
        defer { if let physics { restorePhysics(physics) } }
        let carriers = stateCarriers
        let hitchName: StaticString = request == .undo ? "undo" : "redo"
        hitches.interval(hitchName) {
            recorder.copies { buffer in
                let restored = switch request {
                case .undo: undoMachine.undo(carriers, host: contactProcessor, commandBuffer: buffer)
                case .redo: undoMachine.redo(carriers, commandBuffer: buffer)
                }
                if var processor = restored as? ContactProcessor {
                    // The panel's current brush and material stay as they are now.
                    processor.brush = brush
                    processor.material = material
                    processor.options = options
                    contactProcessor = processor
                }
            }
        }
        log.append("\(request == .undo ? "undo" : "redo") steps=\(undoMachine.history.undoStack.count) redo=\(undoMachine.history.redoStack.count) bytes=\(undoMachine.history.bytes)")
    }

    /// Read once per second, on the main thread, for the frame line.
    public var hostStateProvider: (@MainActor () -> HostState)?

    /// Names main-thread work and reports hitches; the host wraps its own main-thread work in it too.
    public let hitches: HitchMonitor

    /// How long the warm-up frame took at init, in milliseconds.
    public private(set) var warmUpMs: Double = 0

    /// Absolute location of the engine log file.
    public var logFileURL: URL { log.fileURL }

    private let commandQueue: any MTLCommandQueue
    private var presenter: InkPresenter
    private let uniformRing: any MTLBuffer
    private let uniformStride: Int
    private var simulation: FluidSimulation
    /// Surfaces seen from above (paper); stepped only while the material is one.
    private var surface: SurfaceSimulation
    private let paperPresenter: PaperPresenter
    /// Paint on canvas (step 3.28); stepped only while the material is one.
    private var paint: PaintSimulation
    private let paintPresenter: PaintPresenter
    /// Marbling (step 3.43); encoded only while the material is it.
    private var marbling: MarblingSimulation
    private let passTimer: PassTimer
    /// The quality tier (step 3.60) and the pass that scales a reduced picture up.
    private var quality = AutoQuality()
    private let upscaler: Upscaler
    /// Kept to build a canvas of another size (step 4.4).
    private let device: any MTLDevice
    private let library: any MTLLibrary
    private let pixelFormat: MTLPixelFormat
    /// The bundled materials (Materials/*.json).
    public let materials = MaterialLibrary()
    /// The current material's id; Water at start.
    public private(set) var materialID: String
    /// The slot each ink slot's dropper lays (MaterialDefinition.dropSlot; step 3.54).
    private var dropSlots = [0, 1, 2, 3]
    /// Set by `selectMaterial`; the next frame clears every field before it steps.
    private var clearRequested = false

    // MARK: - Canvas lifetime (step Z1)

    /// The host's canvas generation this canvas was started for. It lives here, with the canvas,
    /// not in a view: a view built again (zoom, resize, full screen, another display) asks with
    /// the same generation and the canvas is left alone.
    public private(set) var canvasGeneration = 0
    /// Test hook (step Z1): simulations built (at launch, and for a new canvas size).
    public private(set) var simulationBuilds = 0
    /// Test hook (step Z1): canvases cleared (a new canvas, a material, Clear canvas).
    public private(set) var canvasClears = 0

    /// Starts a new canvas of `size` in `materialID` only when the size or the host's generation
    /// changed (New canvas's Create, the picker's confirm, an artwork opened); otherwise switches
    /// to `materialID` (nothing when it is the current one). True when a new canvas was started.
    @discardableResult
    public func startCanvas(size: GridSize, materialID id: String, generation: Int) throws -> Bool {
        guard size != canvas || generation != canvasGeneration else {
            selectMaterial(id: id)
            return false
        }
        canvasGeneration = generation
        try newCanvas(size: size, materialID: id)
        return true
    }
    private var clearIsUndoable = false

    /// Edit > Clear canvas (step 4.7): the canvas cleared on the next frame, as one undoable step.
    public func clearCanvas() {
        clearRequested = true
        clearIsUndoable = true
    }
    /// Undo (step 3.57): the active simulation's state before each gesture, and the request the
    /// next frame carries out.
    private let undoMachine: UndoMachine
    private var gestures = GestureTracker()
    private enum HistoryRequest { case undo, redo }
    private var historyRequest: HistoryRequest?
    private var contactProcessor: ContactProcessor
    /// Input latency samples (ms) from scheduled handlers, drained once per second.
    private let latencySamples = OSAllocatedUnfairLock<[Double]>(initialState: [])

    private let inFlight = DispatchSemaphore(value: framesInFlight)
    /// Command buffers committed and not yet completed, for gap reports.
    private let inFlightCount = OSAllocatedUnfairLock(initialState: 0)
    private let log: EngineLog

    private var frameIndex = 0
    private var slotCommandBuffers: [[any MTLCommandBuffer]]
    private var timer: FrameTimer
    private var emitter = DemoEmitter(seed: 7)
    private var scheduler = StepScheduler(timeStep: FluidSimulation.timeStep)
    /// Simulation time dropped since the last report, in seconds.
    private var droppedSimTime: Double = 0
    /// GPU time over the current budget window, and the slowest pass seen in it.
    private var budgetWindowStart: Double?
    private var budgetGPUTotal: Double = 0
    private var budgetGPUFrames = 0
    private var budgetSlowestPass: (name: String, ms: Double)?
    private var lastDrawTime: Double?
    private var lastReportTime = CACurrentMediaTime()
    private var lastLoggedActivity: (appActive: Bool, keyWindow: Bool)?

    public init(view: MTKView) throws {
        let log = EngineLog()
        self.log = log
        hitches = HitchMonitor(log: log)
        guard let device = MTLCreateSystemDefaultDevice() else { throw PendaEngineError.noMetalDevice }
        guard let commandQueue = device.makeCommandQueue() else { throw PendaEngineError.commandQueueUnavailable }
        self.commandQueue = commandQueue
        commandQueue.label = "Penda Frame Queue"

        // View
        view.device = device
        view.colorPixelFormat = .rgba16Float
        view.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        // The host's display link drives frames; the view never draws on its own.
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.framebufferOnly = true
        let clear = LinearColor.linearDisplayP3(hex: Self.clearColorHex)
        view.clearColor = MTLClearColor(red: Double(clear.x), green: Double(clear.y), blue: Double(clear.z), alpha: 1)

        // Shaders
        let library = try EngineResources.makeLibrary(device: device)
        self.device = device
        self.library = library
        pixelFormat = view.colorPixelFormat

        // Simulation
        let canvas = Self.canvas
        let initial = materials.material(id: "water")
        materialID = initial.id
        simulation = try FluidSimulation(device: device, library: library, canvas: canvas, material: initial.params)
        simulationBuilds += 1
        simulation.setInkSlots(initial.inks)
        presenter = try InkPresenter(device: device, library: library, pixelFormat: view.colorPixelFormat,
                                     dyeSize: simulation.grids.dyeSize)
        surface = try SurfaceSimulation(device: device, library: library, canvas: canvas,
                                        material: MaterialDefinition.watercolourPaper.params)
        surface.setInkSlots(initial.params.isSurface ? initial.inks : MaterialDefinition.watercolourPaper.inks)
        paperPresenter = try PaperPresenter(device: device, library: library, pixelFormat: view.colorPixelFormat)
        paperPresenter.prepareVariants()
        paint = try PaintSimulation(device: device, library: library, canvas: canvas, material: MaterialDefinition.canvas.params)
        paint.setInkSlots(MaterialDefinition.canvas.inks)
        paintPresenter = try PaintPresenter(device: device, library: library, pixelFormat: view.colorPixelFormat)
        marbling = try MarblingSimulation(device: device, library: library, canvas: canvas, dyeSize: simulation.grids.dyeSize,
                                          material: MaterialDefinition.marbling.params)
        contactProcessor = ContactProcessor(canvas: canvas, simSize: simulation.grids.simSize, material: initial.params)
        undoMachine = UndoMachine(device: device)
        upscaler = try Upscaler(device: device, library: library, pixelFormat: view.colorPixelFormat)

        // Uniform ring: one 256-byte aligned slot per frame in flight.
        uniformStride = (MemoryLayout<RenderUniforms>.stride + 255) & ~255
        guard let uniformRing = device.makeBuffer(length: uniformStride * Self.framesInFlight, options: .storageModeShared) else {
            throw PendaEngineError.resourceAllocationFailed("uniform ring")
        }
        uniformRing.label = "Render Uniforms"
        self.uniformRing = uniformRing

        passTimer = PassTimer(device: device, slotCount: Self.framesInFlight)
        slotCommandBuffers = Array(repeating: [], count: Self.framesInFlight)
        timer = FrameTimer(targetInterval: Self.targetInterval(displayMaxRefreshRate: 0))

        super.init()
        surroundView = view
        view.clearColor = Self.metalColor(hex: surroundColorHex)

        // Every pipeline exists already; one warm-up frame runs each of them once, then the water is cleared.
        try warmUp(device: device, pixelFormat: view.colorPixelFormat)

        let grids = simulation.grids
        log.append(
            "# \(EngineLog.timestamp()) Penda engine started · GPU \(device.name) · canvas \(canvas)"
            + " · sim grid \(grids.simSize) · dye grid \(grids.dyeSize) · material \(simulation.material.name)"
            + " · pass timing: \(passTimer.method.rawValue)"
            + String(format: " · warm-up %.1f ms", warmUpMs)
        )
        view.delegate = self
    }

    // MARK: - MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // The canvas rectangle is computed from the drawable size every frame.
    }

    public func draw(in view: MTKView) {
        hitches.interval("frame") { drawFrame(in: view) }
    }

    private func drawFrame(in view: MTKView) {
        // Simulation time is the time this frame will be shown.
        let now = frameTargetTimestamp ?? CACurrentMediaTime()
        frameTargetTimestamp = nil
        timer.recordDraw(at: now)
        let elapsed = lastDrawTime.map { now - $0 } ?? 0
        lastDrawTime = now
        if elapsed > Self.gapFactor * timer.targetInterval {
            reportGap(interval: elapsed)
        }
        if now - lastReportTime >= 1 {
            lastReportTime = now
            report()
        }

        // Waits only if the GPU is three frames behind; after it, this slot's last frame has completed.
        hitches.interval("frame_slot_wait") { inFlight.wait() }
        let slot = frameIndex % Self.framesInFlight
        frameIndex += 1
        collectResults(slot: slot, at: now)

        guard let recorder = FrameRecorder(queue: commandQueue, timer: passTimer, slot: slot) else {
            inFlight.signal()
            return
        }
        simulation.beginFrame(slot: slot)
        surface.beginFrame(slot: slot)
        paint.beginFrame(slot: slot)
        if clearRequested {
            // Edit > Clear canvas (step 4.7) is a step undo takes back: the state before it first.
            if clearIsUndoable {
                clearIsUndoable = false
                let pending = undoMachine.prepare(stateCarriers, host: contactProcessor)
                recorder.copies { buffer in
                    if let snapshot = undoMachine.encode(pending, commandBuffer: buffer) {
                        undoMachine.record("Clear Canvas", state: snapshot)
                    }
                }
            }
            if isMarbling {
                marbling.encodeClear(into: recorder)
            } else if isPaint {
                paint.encodeClear(into: recorder)
            } else if isSurface {
                surface.encodeClear(into: recorder)
            } else {
                simulation.encodeClear(into: recorder)
            }
            clearRequested = false
            canvasClears += 1
            // The base the first undo capture starts from (step 3.58).
            let pending = undoMachine.prepare(stateCarriers, host: contactProcessor)
            recorder.copies { buffer in undoMachine.prime(pending, commandBuffer: buffer) }
        }

        // Fixed steps: identical behaviour on 60 Hz and 120 Hz displays, never more per frame than
        // the display rate needs; time beyond that after a hiccup is dropped.
        // Pause and slow motion (step 4.7) run the steps on simulation time; at normal speed it is
        // the wall time unless the canvas has paused or slowed.
        let span = clock.frame(now: now, elapsed: elapsed, speed: speed)
        let schedule = scheduler.advance(by: span.elapsed, frameDuration: currentFrameDuration)
        let steps = schedule.steps
        droppedSimTime += schedule.dropped

        recordPhysics(recorder)
        carryOutHistoryRequest(recorder)
        carryOutArtworkRequests(recorder)

        // Input since the last frame, spread over this frame's steps by event time.
        let events = Self.simulationEvents(contacts.drain(), frame: span, speed: speed)
        // A gesture starting: the state before it, copied before this frame changes anything.
        let starting = gestures.start(in: events, material: material)
        // Step HM2: a stroke starting while nothing touches takes its source's colour first.
        followStrokeSource(events)
        // Paper and silk (step C4b): a picked colour waiting for a slot gets one at a stroke's start
        // or while nothing touches (never mid-stroke). A lock is an undo step of its own (step
        // C4c): the state before it, then the lock, before the stroke's own step.
        if isSurface, contactProcessor.isIdle {
            let locking = surface.slots.wouldLock(atStrokeStart: starting != nil)
            let pending = locking ? undoMachine.prepare(stateCarriers, host: contactProcessor) : nil
            surface.resolveColour(atStrokeStart: starting != nil)
            if surface.slots.hasOperations {
                if let pending {
                    recorder.copies { buffer in
                        if let snapshot = undoMachine.encode(pending, commandBuffer: buffer) {
                            undoMachine.record(OffscreenSession.lockStepName, state: snapshot)
                        }
                    }
                }
                surface.encodeSlotOperations(into: recorder)
            }
        }
        // Liquids (step C5b): likewise, a merge done at once, before the stroke; a conversion to
        // carried colour is an undo step of its own (step D3), the state before it first.
        if takesLiquidColour, contactProcessor.isIdle {
            let converting = simulation.wouldConvert(atStrokeStart: starting != nil)
            let pending = converting ? undoMachine.prepare(stateCarriers, host: contactProcessor) : nil
            simulation.resolveColour(atStrokeStart: starting != nil)
            if let pending, simulation.colourSlots.hasPendingWork {
                recorder.copies { buffer in
                    if let snapshot = undoMachine.encode(pending, commandBuffer: buffer) {
                        undoMachine.record(FluidSimulation.carryStepName, state: snapshot)
                    }
                }
            }
            simulation.encodeColourOperations(into: recorder)
        }
        let strokeSlot = isSurface ? surface.slots.strokeSlot : takesLiquidColour ? simulation.colourSlots.strokeSlot : nil
        if let name = starting {
            if tool.laysInk {
                let slot = strokeSlot ?? (isMarbling ? inkSlot : min(inkSlot, 3))
                slotsInUse.formUnion(isMarbling ? [slot] : [slot, dropSlots[slot]])
            }
            let pending = undoMachine.prepare(stateCarriers, host: contactProcessor)
            recorder.copies { buffer in
                if let snapshot = undoMachine.encode(pending, commandBuffer: buffer) {
                    undoMachine.record(name, state: snapshot)
                }
            }
        }
        // Step FX1: the colours held for both hands; then (step HM2) the sources painting with
        // another colour than the active one.
        tickReservation()
        let own = sourceInks(events)
        contactProcessor.sourceInks = own.inks
        marbling.sourceColours = own.marbling
        // Each step takes its own input, so a 60 Hz frame paints as two 120 Hz ones (step 3.60).
        let input = contactProcessor.processSteps(
            events, steps: steps, frameStart: span.start, frameEnd: span.end,
            inkSlot: strokeSlot ?? dropSlots[min(inkSlot, 3)], dt: Float(stepSeconds)
        )
        if isMarbling, !pendingPatterns.isEmpty {
            // Pattern presets (step 4.3): each one undo step, its pulls ordinary operations.
            for pattern in pendingPatterns {
                let pending = undoMachine.prepare(stateCarriers, host: contactProcessor)
                recorder.copies { buffer in
                    if let snapshot = undoMachine.encode(pending, commandBuffer: buffer) {
                        undoMachine.record(pattern.gestureName, state: snapshot)
                    }
                }
                marbling.apply(pattern)
            }
            pendingPatterns = []
        }
        if isMarbling {
            // Marbling's operations take the contacts; its time follows the steps. Each step takes
            // its own events and evaluates (step 3.60): marbling bakes its strokes as it evaluates,
            // so a 60 Hz frame of two steps paints exactly as two 120 Hz frames.
            if steps <= 1 {
                marbling.handle(events, colour: inkSlot)
                marbling.advance(by: Double(steps) * stepSeconds)
                marbling.encode(into: recorder)
            } else {
                let start = span.start, length = span.elapsed
                var rest = events
                for index in 0..<steps {
                    let end = start + length * Double(index + 1) / Double(steps)
                    let mine = index == steps - 1 ? rest : rest.filter { $0.timestamp <= end }
                    rest.removeAll { index == steps - 1 || $0.timestamp <= end }
                    marbling.handle(mine, colour: inkSlot)
                    marbling.advance(by: stepSeconds)
                    marbling.encode(into: recorder)
                }
            }
        }
        let stampsFit = isPaint ? paint.setBrushTips(input.brushTips) : !isSurface || surface.setBrushTips(input.brushTips)
        for step in 0..<(isMarbling ? 0 : steps) {
            var splats = input.splatsPerStep[step]
            if isPaint {
                paint.encodeStep(into: recorder, stamps: stampsFit ? input.stampsPerStep[step] : [])
                continue
            }
            if isSurface {
                // The demo drops are liquid drops; on paper they are off.
                surface.encodeStep(into: recorder, splats: splats, stamps: stampsFit ? input.stampsPerStep[step] : [])
                continue
            }
            if isDemoEmitterEnabled {
                for drop in emitter.advance(by: stepSeconds) {
                    splats += simulation.dropSplats(drop)
                }
            }
            simulation.encodeStep(into: recorder, splats: splats)
        }

        // Input latency: newest touching event to the moment the GPU schedules this frame.
        // (Its timestamp is on simulation time; the wall time it came at is lag later.)
        if let newestTouch = input.newestTouchTimestamp.map({ $0 + clock.lag }) {
            let samples = latencySamples
            recorder.commandBuffer.addScheduledHandler { _ in
                let latency = (CACurrentMediaTime() - newestTouch) * 1000
                samples.withLock { $0.append(latency) }
            }
        }

        let uniformOffset = slot * uniformStride
        let tier = quality.tier
        // QL2: the tier's own scale (QL1's cap by the canvas grid is gone).
        let renderScale = tier.renderScale
        liveRenderScale = renderScale
        var uniforms = makeUniforms(mapping: canvasMapping(for: view, renderScale: renderScale), hover: contactProcessor.hoverRing)
        if !tier.fullLighting { uniforms.useLighterLighting() }
        withUnsafeBytes(of: &uniforms) { bytes in
            uniformRing.contents().advanced(by: uniformOffset).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }

        // Getting a drawable can block when the compositor holds them all; it is named for the hitch log.
        let target = hitches.interval("next_drawable") { () -> (MTLRenderPassDescriptor, any CAMetalDrawable)? in
            guard let passDescriptor = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return nil }
            return (passDescriptor, drawable)
        }
        if let (drawablePass, drawable) = target {
            // Balanced and Efficient (step 3.60) draw at a share of the drawable's size, scaled up.
            var passDescriptor = drawablePass
            let size = view.drawableSize
            if renderScale < 1,
               let reduced = upscaler.reducedPass(width: Int(size.width), height: Int(size.height), scale: renderScale,
                                                  clear: view.clearColor) {
                passDescriptor = reduced
            }
            if isMarbling {
                presenter.encodeMarbling(into: recorder, marbling: marbling, uniforms: uniformRing, offset: uniformOffset,
                                         pass: passDescriptor)
            } else if isPaint {
                paintPresenter.encode(into: recorder, paint: paint, uniforms: uniformRing, offset: uniformOffset,
                                      pass: passDescriptor)
            } else if isSurface {
                paperPresenter.encode(into: recorder, surface: surface, uniforms: uniformRing, offset: uniformOffset,
                                      light: surface.material.light, pass: passDescriptor)
            } else {
                presenter.encode(into: recorder, ink: simulation.grids.ink.read, surface: simulation.grids.surface.read, uniforms: uniformRing,
                                 offset: uniformOffset, light: simulation.material.light, pass: passDescriptor,
                                 oil: InkPresenter.oilRender(material: simulation.material, inkSlots: simulation.inkSlots, canvasShortSide: canvas.shortSide),
                                 oilCarried: simulation.oilCarriedActive,
                                 liquid: takesLiquidColour ? simulation.liquidPresentSlots : nil,
                                 scatterField: takesLiquidColour ? simulation.carriedScatterField : nil)
            }
            if passDescriptor !== drawablePass {
                upscaler.encode(into: recorder, pass: drawablePass)
            }
            recorder.commandBuffer.present(drawable)
        }

        if !pictureRequests.isEmpty { encodePictures(recorder) }

        let semaphore = inFlight
        let inFlightCount = inFlightCount
        inFlightCount.withLock { $0 += 1 }
        recorder.commit {
            inFlightCount.withLock { $0 -= 1 }
            semaphore.signal()
        }
        slotCommandBuffers[slot] = recorder.commandBuffers
        reportHistory()
    }

    /// Reads the GPU times of the frame that last used `slot`, which has completed.
    private func collectResults(slot: Int, at now: Double) {
        let buffers = slotCommandBuffers[slot]
        if let first = buffers.first, let last = buffers.last, last.status == .completed {
            let gpuTime = last.gpuEndTime - first.gpuStartTime
            if gpuTime > 0 {
                timer.recordGPUTime(gpuTime)
                budgetGPUTotal += gpuTime
                budgetGPUFrames += 1
                // The quality tier (step 3.60) follows the frame times, never mid-gesture.
                let previous = quality.tier
                let p95 = quality.percentile95(at: now)
                if let change = quality.record(frameMs: gpuTime * 1000, at: now, gestureActive: gestures.isActive) {
                    applyQuality(change, from: previous, p95: p95)
                }
            }
        }
        slotCommandBuffers[slot] = []
        passTimer.collect(slot: slot)
    }

    // MARK: - Uniforms

    private func makeUniforms(mapping: CanvasMapping, hover hoverRing: ContactProcessor.HoverRing?) -> RenderUniforms {
        let canvasPixelsPerPoint = Float(mapping.canvasPixelsPerPoint)
        let canvasShort = Float(canvas.shortSide)
        var hover = InkPresenter.Hover()
        if let ring = hoverRing {
            hover.ring = SIMD4(ring.position.x, ring.position.y, ring.radius * canvasShort, Self.hoverOpacity)
        }
        hover.lineWidth = SIMD2(Float(Self.hoverLineWidth / 2) * canvasPixelsPerPoint,
                                canvasPixelsPerPoint / Float(mapping.scale))
        let ringLinear = LinearColor.linearDisplayP3(hex: Self.hoverColorHex)
        hover.color = SIMD3(pow(ringLinear.x, 1 / 2.2), pow(ringLinear.y, 1 / 2.2), pow(ringLinear.z, 1 / 2.2))
        var values: RenderUniforms
        if isPaint {
            values = PaintPresenter.uniforms(material: paint.material, inkSlots: simulation.inkSlots, canvas: canvas,
                                             paintSize: paint.size, rect: mapping.normalizedDeviceRect, hover: hover)
        } else if isSurface {
            values = PaperPresenter.uniforms(material: surface.material, inkSlots: simulation.inkSlots, canvas: canvas,
                                             surfaceSize: surface.size, rect: mapping.normalizedDeviceRect, hover: hover)
        } else {
            values = InkPresenter.uniforms(material: simulation.material, inkSlots: simulation.inkSlots, canvas: canvas,
                                           dyeSize: simulation.grids.dyeSize,
                                           surfaceSize: simulation.grids.surfaceSize, rect: mapping.normalizedDeviceRect, hover: hover)
        }
        // Step BC1: the canvas's base under the paint.
        values.applyBase(baseColour, oil: !isPaint && !isSurface && !isMarbling && simulation.material.oil != nil)
        return values
    }

    /// Where the canvas sits in the view, the same mapping the input uses.
    /// `renderScale`: the share of the drawable's resolution the picture is drawn at (step 3.60).
    private func canvasMapping(for view: MTKView, renderScale: Double = 1) -> CanvasMapping {
        let points = view.bounds.size
        let pixels = view.drawableSize
        let scale = (points.width > 0 && pixels.width > 0 ? pixels.width / points.width : 1) * renderScale
        if let canvasRect {
            return CanvasMapping(viewWidth: max(points.width, 1), viewHeight: max(points.height, 1), scale: scale,
                                 canvas: canvas, rect: canvasRect)
        }
        return CanvasMapping(viewWidth: max(points.width, 1), viewHeight: max(points.height, 1), scale: scale,
                             canvas: canvas, margin: Self.canvasMargin)
    }

    /// Where the canvas is drawn in the view while zoomed (step 4.7), in view points; nil fits it
    /// inside the canvas margin.
    public var canvasRect: CanvasMapping.Rect?

    // MARK: - Reporting

    /// Writes the per-second lines. Values are captured here; the text is built on the log queue.
    private func report() {
        let stats = timer.stats
        let dropped = timer.takeDroppedSinceLastReport()
        let displayLabel = displayName.isEmpty ? "unknown" : displayName
        let maxRate = displayMaxRefreshRate
        let date = Date.now
        let passes = passTimer.takeAveragesMs()
        let droppedMs = droppedSimTime * 1000
        droppedSimTime = 0
        checkBudget(passes: passes)
        let latencies = latencySamples.withLock { samples in
            defer { samples.removeAll(keepingCapacity: true) }
            return samples
        }
        let host = hostStateProvider?()
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        quality.lowPower = lowPower
        let tierName = quality.tier.rawValue
        let thermal = Self.thermalName(ProcessInfo.processInfo.thermalState)
        log.append {
            var lines = String(
                format: "%@ display=\"%@\" max=%dHz fps=%.1f gpu_ms_avg=%.3f gpu_ms_max=%.3f interval_ms_avg=%.3f interval_ms_max=%.3f dropped=%d",
                EngineLog.timestamp(date), displayLabel, maxRate, stats.fps, stats.gpuMsAverage, stats.gpuMsMax,
                stats.intervalMsAverage, stats.intervalMsMax, dropped
            )
            if let host {
                lines += String(format: " app_active=%@ key_window=%@ occluded=%@ display_mode_hz=%.0f",
                                "\(host.appActive)", "\(host.keyWindow)", "\(host.occluded)", host.displayModeHz)
            }
            lines += " low_power=\(lowPower) thermal=\(thermal) quality=\(tierName)"
            lines += String(format: " dropped_sim_ms=%.1f", droppedMs)
            if let passes {
                let fields = PassGroup.allCases.map { String(format: "%@=%.3f", $0.logKey, passes[$0] ?? 0) }
                lines += "\npasses " + fields.joined(separator: " ")
            }
            let average = latencies.isEmpty ? 0 : latencies.reduce(0, +) / Double(latencies.count)
            lines += String(format: "\ninput samples=%d avg_ms=%.2f max_ms=%.2f", latencies.count, average, latencies.max() ?? 0)
            return lines
        }
        onStats?(stats)
    }

    /// The frame duration the display link reports, or one refresh at the display's maximum rate.
    private var currentFrameDuration: Double {
        if let frameDuration, frameDuration > 0 { return frameDuration }
        return Self.targetInterval(displayMaxRefreshRate: displayMaxRefreshRate)
    }

    /// Quality guard, logging only: once per `budgetWindow`, logs "over_budget" when the average GPU
    /// time per frame passed 85% of the budget (6 ms at 120 Hz, 12 ms at 60 Hz).
    private func checkBudget(passes: [PassGroup: Double]?) {
        let now = CACurrentMediaTime()
        if let slowest = passes?.max(by: { $0.value < $1.value }),
           slowest.value > (budgetSlowestPass?.ms ?? -1) {
            budgetSlowestPass = (slowest.key.logKey, slowest.value)
        }
        guard let start = budgetWindowStart else {
            budgetWindowStart = now
            return
        }
        guard now - start >= Self.budgetWindow else { return }
        let averageMs = budgetGPUFrames > 0 ? budgetGPUTotal / Double(budgetGPUFrames) * 1000 : 0
        let budgetMs = currentFrameDuration * Self.gpuBudgetShare * 1000
        let slowest = budgetSlowestPass
        let limitMs = budgetMs * Self.overBudgetThreshold
        budgetWindowStart = now
        budgetGPUTotal = 0
        budgetGPUFrames = 0
        budgetSlowestPass = nil
        guard averageMs > limitMs else { return }
        let date = Date.now
        log.append {
            String(format: "%@ over_budget gpu_ms_avg=%.3f budget_ms=%.2f limit_ms=%.2f slowest=%@(%.3fms)",
                   EngineLog.timestamp(date), averageMs, budgetMs, limitMs,
                   slowest?.name ?? "unknown", slowest?.ms ?? 0)
        }
    }

    /// Called by the host when the app becomes active or inactive, or the window gains or loses key status.
    /// Logs a line when either value changed.
    public func hostStateChanged(_ state: HostState) {
        guard lastLoggedActivity.map({ $0.appActive != state.appActive || $0.keyWindow != state.keyWindow }) ?? true else {
            return
        }
        lastLoggedActivity = (state.appActive, state.keyWindow)
        let date = Date.now
        log.append {
            "\(EngineLog.timestamp(date)) activity app_active=\(state.appActive) key_window=\(state.keyWindow) occluded=\(state.occluded)"
        }
    }

    private static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    /// A frame came more than `gapFactor` target intervals after the one before.
    private func reportGap(interval: Double) {
        let previousSlot = (frameIndex + Self.framesInFlight - 1) % Self.framesInFlight
        let buffers = slotCommandBuffers[previousSlot]
        let previousGPUMs: Double? = if let first = buffers.first, let last = buffers.last, last.status == .completed {
            (last.gpuEndTime - first.gpuStartTime) * 1000
        } else {
            nil
        }
        let inFlightNow = inFlightCount.withLock { $0 }
        let target = timer.targetInterval
        let date = Date.now
        log.append {
            String(format: "%@ gap interval_ms=%.2f target_ms=%.2f prev_gpu_ms=%@ in_flight=%d",
                   EngineLog.timestamp(date), interval * 1000, target * 1000,
                   previousGPUMs.map { String(format: "%.3f", $0) } ?? "pending", inFlightNow)
        }
    }

    private func logSelection() {
        let date = Date.now
        let toolName = tool.name
        let slot = inkSlot + 1
        let brush = tool.brushType == nil ? "" : String(format: " brush_size=%.0f water=%.2f pigment=%.2f wet_on_wet=%@",
                                                       self.brush.size, self.brush.water, self.brush.pigment,
                                                       self.brush.wetOnWet ? "on" : "off")
        hitches.interval("log") {
            log.append { "\(EngineLog.timestamp(date)) tool=\(toolName) ink_slot=\(slot)\(brush)" }
        }
    }

    /// Logged by the host when its display link starts or moves to another screen.
    public func logDisplayLink(screenName: String, maximumFramesPerSecond: Int, range: CAFrameRateRange) {
        let date = Date.now
        log.append {
            String(format: "%@ display_link screen=\"%@\" max_fps=%d range_min=%.0f range_max=%.0f preferred=%.0f",
                   EngineLog.timestamp(date), screenName, maximumFramesPerSecond,
                   range.minimum, range.maximum, range.preferred ?? range.maximum)
        }
    }

    // MARK: - Warm-up

    /// Runs every kernel and the present pass once, offscreen, and waits for the GPU, the paper's too.
    /// Includes splats from both tools (dropper press, drag and release; finger stroke), a demo drop,
    /// drift and buoyancy, MacCormack ink advection, ink spread and the hover ring. Ends by clearing the water.
    private func warmUp(device: any MTLDevice, pixelFormat: MTLPixelFormat) throws {
        let start = CACurrentMediaTime()
        guard let recorder = FrameRecorder(queue: commandQueue, timer: nil, slot: 0) else {
            throw PendaEngineError.resourceAllocationFailed("warm-up command buffer")
        }
        simulation.beginFrame(slot: 0)

        var processor = ContactProcessor(canvas: Self.canvas, simSize: simulation.grids.simSize, material: .water)
        func contact(_ id: UInt64, _ x: Float, _ y: Float, _ time: Double, touching: Bool, tool: Tool) -> ContactEvent {
            .update(Contact(id: id, position: SIMD2(x, y), velocity: SIMD2(400, 120), touching: touching,
                            pressure: 0.5, tool: tool, source: .mouse, timestamp: time))
        }
        let events: [ContactEvent] = [
            contact(1, 1000, 800, 0.000, touching: true, tool: .dropper),
            contact(1, 1100, 830, 0.004, touching: true, tool: .dropper),
            contact(1, 1100, 830, 0.008, touching: false, tool: .dropper),
            contact(2, 2400, 1000, 0.000, touching: true, tool: .finger),
            contact(2, 2600, 1060, 0.008, touching: true, tool: .finger),
        ]
        let output = processor.process(events, steps: 1, frameStart: 0, frameEnd: 0.008, inkSlot: 0,
                                       dt: Float(FluidSimulation.timeStep))
        let splats = output.splatsPerStep[0] + simulation.dropSplats(InkDrop(position: SIMD2(0.5, 0.5), slot: 1))
        simulation.encodeStep(into: recorder, splats: splats)
        // Water never spreads, so the spread kernels run here once on their own (spread 0 leaves the ink as it is).
        recorder.compute(.inkSpread) { encoder in
            simulation.encodeSpread(.zero, encoder: encoder)
        }

        // The present pass, into a small offscreen target, with the hover ring on.
        let targetDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: 512, height: 320,
                                                                        mipmapped: false)
        targetDescriptor.usage = .renderTarget
        targetDescriptor.storageMode = .private
        guard let target = device.makeTexture(descriptor: targetDescriptor) else {
            throw PendaEngineError.resourceAllocationFailed("warm-up target")
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .dontCare
        let mapping = CanvasMapping(viewWidth: 256, viewHeight: 160, scale: 2,
                                    canvas: Self.canvas, margin: Self.canvasMargin)
        var uniforms = makeUniforms(mapping: mapping, hover: ContactProcessor.HoverRing(position: SIMD2(1920, 1080), radius: 0.04))
        withUnsafeBytes(of: &uniforms) { bytes in
            uniformRing.contents().copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
        // Every lighting effect on, so the thickness pass runs too.
        presenter.encode(into: recorder, ink: simulation.grids.ink.read, surface: simulation.grids.surface.read, uniforms: uniformRing, offset: 0,
                         light: LightParams(), pass: pass)

        // The paper: makes it, then a wet dab, a wet stroke and a finger push in one step, and its final pass.
        surface.beginFrame(slot: 0)
        var paperProcessor = ContactProcessor(canvas: Self.canvas, simSize: simulation.grids.simSize,
                                              material: surface.material)
        let paperOutput = paperProcessor.process(events, steps: 1, frameStart: 0, frameEnd: 0.008, inkSlot: 0,
                                                 dt: Float(FluidSimulation.timeStep))
        surface.setBrushTips([BrushTip(offset: .zero, radius: 0.5, flow: 1)])
        surface.encodeStep(into: recorder, splats: paperOutput.splatsPerStep[0] + [
            Splat(kind: .wet, position: SIMD2(0.6, 0.5), radius: 0.02, value: SIMD4(0.5, 1, 0.8, 1)),
            Splat(kind: .force, position: SIMD2(0.3, 0.6), radius: 0.03, value: SIMD4(5, 2, 0, 0)),
        ], stamps: [BrushStamp(position: SIMD2(800, 600), axis: SIMD2(1, 0), radius: 14, water: 0.05, concentration: 0.6,
                               dryThreshold: -1, slot: 0, tipOffset: 0, tipCount: 1, extent: 10, acrossScale: 1)])
        var paperUniforms = PaperPresenter.uniforms(material: surface.material, inkSlots: simulation.inkSlots, canvas: Self.canvas,
                                                    surfaceSize: surface.size, rect: mapping.normalizedDeviceRect,
                                                    hover: InkPresenter.Hover())
        withUnsafeBytes(of: &paperUniforms) { bytes in
            uniformRing.contents().advanced(by: uniformStride).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
        paperPresenter.encode(into: recorder, surface: surface, uniforms: uniformRing, offset: uniformStride,
                              light: surface.material.light, pass: pass)
        surface.encodeClear(into: recorder)

        // Paint on canvas: the weave, one stamp and its final pass.
        paint.beginFrame(slot: 0)
        paint.encodeClear(into: recorder)
        paint.setBrushTips([BrushTip(offset: .zero, radius: 0.5, flow: 1)])
        paint.encodeStep(into: recorder, stamps: [BrushStamp(position: SIMD2(800, 600), axis: SIMD2(1, 0), radius: 14, water: 0.05,
                                                             concentration: 0.6, dryThreshold: -1, slot: 0, tipOffset: 0,
                                                             tipCount: 1, extent: 10, acrossScale: 1)])
        var paintUniforms = PaintPresenter.uniforms(material: paint.material, inkSlots: simulation.inkSlots, canvas: Self.canvas,
                                                    paintSize: paint.size, rect: mapping.normalizedDeviceRect,
                                                    hover: InkPresenter.Hover())
        withUnsafeBytes(of: &paintUniforms) { bytes in
            uniformRing.contents().advanced(by: 2 * uniformStride).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
        paintPresenter.encode(into: recorder, paint: paint, uniforms: uniformRing, offset: 2 * uniformStride, pass: pass)
        paint.encodeClear(into: recorder)

        // Marbling (step 3.43): a drop and a comb stroke evaluated, then its final pass.
        marbling.encodeClear(into: recorder)
        marbling.addDrop(at: SIMD2(1200, 800), radius: 60, colour: 0)
        marbling.addPath([SIMD2(1000, 800), SIMD2(1400, 820)], comb: true)
        marbling.encode(into: recorder)
        presenter.encodeMarbling(into: recorder, marbling: marbling, uniforms: uniformRing, offset: 0, pass: pass)
        marbling.encodeClear(into: recorder)

        // The upscale of a reduced picture (step 3.60).
        if let reduced = upscaler.reducedPass(width: 512, height: 320, scale: QualityTier.efficient.renderScale,
                                              clear: MTLClearColor()) {
            recorder.render(.render, descriptor: reduced) { _ in }
            upscaler.encode(into: recorder, pass: pass)
        }

        // Start from still, clear water.
        simulation.encodeClear(into: recorder)
        recorder.commit {}
        recorder.commandBuffers.last?.waitUntilCompleted()
        warmUpMs = (CACurrentMediaTime() - start) * 1000
    }

    private static func targetInterval(displayMaxRefreshRate: Int) -> Double {
        let rate = displayMaxRefreshRate > 0 ? min(displayMaxRefreshRate, preferredFramesPerSecond) : preferredFramesPerSecond
        return 1 / Double(rate)
    }
}
