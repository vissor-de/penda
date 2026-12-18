import CryptoKit
import Accelerate
import Foundation
import Metal

/// The real engine without a window: the same simulation, input processing and final pass as the
/// app, stepped at a fixed 1/120 s and rendered into offscreen images. Used by previews.
///
/// Time starts at 0. Contacts pushed with `push` are consumed by the step whose time span holds
/// their timestamp, exactly as the app feeds a frame's events to its steps.
public final class OffscreenSession {
    /// The standard canvas, in pixels: the app's landscape 3840 × 2160, which the scenes use.
    public static let canvas = GridSize(width: PendaRenderer.canvasWidth, height: PendaRenderer.canvasHeight)
    /// This session's canvas, in pixels (step 4.4: any size `CanvasSize` allows; grids scale with it).
    public let canvasSize: GridSize
    /// One simulation step, in seconds.
    public static let timeStep = FluidSimulation.timeStep

    /// Simulation time in seconds.
    public var time: Double { marbling?.time ?? paint?.time ?? surface?.time ?? simulation.time }
    /// The material, including its light.
    public var material: MaterialParams { marbling?.material ?? paint?.material ?? surface?.material ?? simulation.material }
    /// True when the material is a surface (it has paper) and runs on SurfaceSimulation.
    public var isSurface: Bool { surface != nil }
    /// Whether advection holds each slot's total of ink; tests compare with it off.
    var inkBalanceEnabled: Bool {
        get { simulation.inkBalanceEnabled }
        set { simulation.inkBalanceEnabled = newValue }
    }
    /// How the pressure is solved; tests compare with the old Jacobi iterations.
    var pressureSolver: FluidSimulation.PressureSolver {
        get { simulation.pressureSolver }
        set { simulation.pressureSolver = newValue }
    }
    /// The most marbling passes a still image waits for (a whole still update takes four).
    static let stillPasses = 32
    /// The ink slot new dropper ink goes into (0...2 absorb, 3 scatter), as the app's selected ink.
    public var inkSlot = 0
    /// The quality tier (step 3.60): its step length, its steps a frame (timedFrame) and its final
    /// pass (scale and lighting). Each step takes its own input, as each of the app's steps does
    /// (ContactProcessor.processSteps). Set it before the first step.
    public var quality: QualityTier = .high {
        didSet {
            let seconds = stepping.stepSeconds
            simulation.stepSeconds = seconds
            surface?.stepSeconds = seconds
            paint?.stepSeconds = seconds
        }
    }
    /// The step length and steps a frame of the quality tier for this material (a material that
    /// needs substeps at Efficient runs two 1/120 s steps a frame).
    var stepping: (stepSeconds: Double, stepsPerFrame: Int) { quality.simulation(for: material) }
    /// The end of the span whose input the next step takes (step 3.60).
    public var inputEnd: Double { time + stepping.stepSeconds }
    private var upscaler: Upscaler?
    private var frameTarget: (any MTLTexture)?
    private var exportTarget: (any MTLTexture)?
    /// The slot the dropper lays for `inkSlot`: in a liquid, a slot repeating slot 4's scattering
    /// ink lays into slot 4 (MaterialDefinition.dropSlot, step 3.54).
    private var dropSlot: Int {
        // Paper and silk with a picked colour (step C4b): its slot, or the fallback's.
        if let slot = surface?.slots.strokeSlot { return slot }
        // Liquids (step C5b) likewise.
        if takesLiquidColour, let slot = simulation.colourSlots.strokeSlot { return slot }
        let slot = min(inkSlot, 3)
        return surface == nil && paint == nil && marbling == nil ? InkSlot.dropSlot(slot, in: simulation.inkSlots) : slot
    }

    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let simulation: FluidSimulation
    /// The surface, for a material with paper; nil for liquids.
    let surface: SurfaceSimulation?
    /// Paint on canvas, for a material with paint (step 3.28); nil otherwise.
    let paint: PaintSimulation?
    private let paintPresenter: PaintPresenter?
    /// Marbling (step 3.43); nil otherwise.
    public let marbling: MarblingSimulation?
    private var processor: ContactProcessor
    private let presenter: InkPresenter
    private let paperPresenter: PaperPresenter?
    private let uniforms: any MTLBuffer
    private var pending: [ContactEvent] = []
    private var stepIndex = 0
    /// Recent steps, so a splat buffer slot is never rewritten while the GPU still reads it.
    private var recent: [any MTLCommandBuffer] = []
    /// Undo (step 3.57): the active simulation's states before each gesture.
    private let undoMachine: UndoMachine
    private var gestures = GestureTracker()
    /// Whether gestures are captured for undo (tests switch it off to compare frame costs).
    var undoEnabled = true

    /// A session in `material` with `inks` as its four ink slots.
    public convenience init(definition: MaterialDefinition, canvas: GridSize = OffscreenSession.canvas) throws {
        try self.init(material: definition.params, inks: definition.inks, canvas: canvas)
    }

    /// The material as the session began, which physics changes read relative to (step 4.6).
    public private(set) var bundledMaterial: MaterialParams = .water

    /// A session in `material` with `inks`; a surface material uses `surfaceTuning`.
    public init(material: MaterialParams = .water, inks: [InkSlot] = InkSlot.defaultPalette,
                surfaceTuning: SurfaceTuning = .standard, canvas: GridSize = OffscreenSession.canvas) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw PendaEngineError.noMetalDevice }
        guard let queue = device.makeCommandQueue() else { throw PendaEngineError.commandQueueUnavailable }
        self.device = device
        self.queue = queue
        canvasSize = canvas
        queue.label = "Penda Offscreen Queue"
        let library = try EngineResources.makeLibrary(device: device)
        simulation = try FluidSimulation(device: device, library: library, canvas: canvasSize, material: material)
        simulation.setInkSlots(inks)
        if material.isSurface {
            surface = try SurfaceSimulation(device: device, library: library, canvas: canvasSize, material: material,
                                            tuning: surfaceTuning)
            surface?.setInkSlots(inks)
            paperPresenter = try PaperPresenter(device: device, library: library, pixelFormat: .rgba16Float)
        } else {
            surface = nil
            paperPresenter = nil
        }
        if material.isPaint {
            paint = try PaintSimulation(device: device, library: library, canvas: canvasSize, material: material)
            paint?.setInkSlots(inks)
            paintPresenter = try PaintPresenter(device: device, library: library, pixelFormat: .rgba16Float)
        } else {
            paint = nil
            paintPresenter = nil
        }
        if material.marbling != nil {
            marbling = try MarblingSimulation(device: device, library: library, canvas: canvasSize,
                                              dyeSize: simulation.grids.dyeSize, material: material)
        } else {
            marbling = nil
        }
        processor = ContactProcessor(canvas: canvasSize, simSize: simulation.grids.simSize, material: material)
        bundledMaterial = material
        undoMachine = UndoMachine(device: device)
        presenter = try InkPresenter(device: device, library: library, pixelFormat: .rgba16Float,
                                     dyeSize: simulation.grids.dyeSize)
        guard let uniforms = device.makeBuffer(length: MemoryLayout<RenderUniforms>.stride, options: .storageModeShared) else {
            throw PendaEngineError.resourceAllocationFailed("offscreen uniforms")
        }
        self.uniforms = uniforms
        try submit { recorder in
            if let marbling {
                marbling.encodeClear(into: recorder)
            } else if let paint {
                paint.encodeClear(into: recorder)
            } else if let surface {
                surface.encodeClear(into: recorder)
            } else {
                simulation.encodeClear(into: recorder)
            }
            // The base the first undo capture starts from (step 3.58).
            let pending = undoMachine.prepare(carriers, host: processor)
            recorder.copies { undoMachine.prime(pending, commandBuffer: $0) }
        }
        try finish()
    }

    // MARK: - Input and stepping

    /// Queues a contact event; its timestamp is in simulation seconds.
    public func push(_ event: ContactEvent) {
        pending.append(event)
    }

    /// Places ink directly, without any push on the water: a round splat of `density` in `slot`
    /// at `position` (canvas pixels), `radius` a fraction of the canvas short side. Applied now.
    /// On oil on water, a drop of oil of that radius.
    public func placeInk(at position: SIMD2<Float>, radius: Float, slot: Int, density: Float, landed: Bool = false) throws {
        if let marbling {
            // On marbling (step 3.43) the marker is a drop of paint `slot` (0-based in the palette),
            // spreading from now; the density is not used. `landed` (step FX1, scene files): at its
            // full size at once.
            marbling.addDrop(at: position, radius: radius * Float(canvasSize.shortSide), colour: slot, landed: landed)
            return
        }
        var value = SIMD4<Float>(repeating: 0)
        value[slot] = density
        let uv = position / SIMD2(Float(canvasSize.width), Float(canvasSize.height))
        // On oil on water (step 3.41) the marker is an oil drop: a disc of radius `radius`, filled
        // with oil of `slot` (the density is not used).
        let oil = material.oil != nil
        if oil {
            value = SIMD4(repeating: 0)
            value[slot] = 1
        }
        let splat = Splat(kind: oil ? .oilDisc : .ink, position: uv, radius: radius, value: value)
        try submit { recorder in simulation.encodeSplatsOnly(into: recorder, splats: [splat]) }
    }

    /// Step BC2: an oil or ink drop of a free colour, `radius` canvas px, placed now (as `placeInk`):
    /// the colour is picked first, so it takes its slot, carried or not, as a dropper drop would.
    public func placeDrop(at position: SIMD2<Float>, radius: Float, colour: PaintColour, density: Float = 1,
                          landed: Bool = false) throws {
        if colour != paintColour { setPaintColour(colour) }
        if takesLiquidColour { try resolveLiquidColour(atStrokeStart: true) }
        try placeInk(at: position, radius: radius / Float(canvasSize.shortSide), slot: dropSlot, density: density, landed: landed)
    }

    /// On a surface: lays water directly, `water` deep in a disc of `radius` (a fraction of the
    /// canvas short side) at `position` (canvas pixels), carrying `pigment` per unit of water in
    /// ink `slot` (negative: clear water). Applied now, without a step.
    public func placeWater(at position: SIMD2<Float>, radius: Float, water: Float, slot: Int, pigment: Float) throws {
        guard let surface else { return }
        let uv = position / SIMD2(Float(canvasSize.width), Float(canvasSize.height))
        let splat = Splat(kind: .wetDisc, position: uv, radius: radius,
                          value: SIMD4(water * 1e3, (0..<4).contains(slot) ? Float(slot) : -1, pigment, water))
        try submit { recorder in surface.encodeSplatsOnly(into: recorder, splats: [splat]) }
    }

    /// The Brush panel's values for brush contacts (step 3.17).
    public var brush = BrushSettings.defaults(for: .round)

    /// The other tool panels' values (step 4.3), as PendaRenderer.options.
    public var options = ToolOptions() {
        didSet {
            marbling?.pourRate = options.pourRate
            marbling?.combAlternate = options.combAlternate
            paperPresenter?.resistColour = options.resistColour.presentColour
        }
    }

    /// The weight of the ink the dropper lays from `inkSlot` on a liquid (step 4.3), as
    /// PendaRenderer.setInkWeight(_:slot:).
    public var inkWeight: Float {
        get { simulation.inkSlots[dropSlot].weight }
        set { simulation.setInkWeight(newValue, slot: dropSlot) }
    }

    /// The ink weight control moved (step D3), as PendaRenderer.setInkWeight(_:slot:): one undo step
    /// of the control's value only (a drag within the join window is one step). Once the liquid
    /// carries colour the weight acts on ink laid from then on; undo never rewrites the field.
    public func changeInkWeight(_ weight: Float, joinWindow: TimeInterval = PhysicsStep.joinWindow) {
        let slot = dropSlot
        let before = simulation.inkSlots[slot].weight
        guard weight != before else { return }
        if undoEnabled { undoMachine.recordWeight(InkWeightStep(slot: slot, before: before, after: weight), window: joinWindow) }
        simulation.setInkWeight(weight, slot: slot)
    }

    // MARK: Base colour (step BC1)

    /// The canvas's base colour (sRGB 0xRRGGBB) under the paint; nil: the material's own.
    public private(set) var baseColour: UInt32?
    /// The base as shown: the canvas's, else the material's own.
    public var shownBaseColour: UInt32 { baseColour ?? BaseColour.materialDefault(material) }

    /// Sets the base with no undo step (a new canvas, a scene).
    public func setBaseColour(_ hex: UInt32?) {
        baseColour = hex.map { $0 & 0xFF_FFFF }
    }

    /// Changes the base as one undo step of the value only (the canvas is not rewritten).
    /// `joining`: a drag on the Field, joined into the newest base step while it goes on.
    public func changeBaseColour(_ hex: UInt32?, joining: Bool = false) {
        let after = hex.map { $0 & 0xFF_FFFF }
        guard after != baseColour else { return }
        if undoEnabled { undoMachine.recordBase(BaseColourStep(before: baseColour, after: after), window: joining ? PhysicsStep.joinWindow : 0) }
        baseColour = after
    }

    // MARK: Free colour (step C2)

    /// The bundled material this session runs, by its params' name (canvas when none matches).
    public var materialID: String {
        let name = material.name
        return MaterialLibrary().materials.first { $0.params.name == name }?.id ?? (paint != nil ? "canvas" : "water")
    }

    private var chosenColour: PaintColour?

    /// As PendaRenderer.paintColour: the colour picked last on this material, else its default.
    public var paintColour: PaintColour {
        let id = materialID
        if let chosenColour, chosenColour.materialID == id { return chosenColour }
        return PaintColour.defaultColour(for: id)
    }

    /// As PendaRenderer.setPaintColour(_:): new brush marks on canvas and linen lay `colour`.
    public func setPaintColour(_ colour: PaintColour) {
        chosenColour = colour
        if activeSource == nil { applyColour(colour) }
    }

    // MARK: Two hands, two colours (step HM2), as PendaRenderer

    private var sourceColours: [ContactSource: PaintColour] = [:]
    private var activeSource: ContactSource?

    /// As PendaRenderer.setSourceColour(_:for:).
    public func setSourceColour(_ colour: PaintColour?, for source: ContactSource) {
        guard sourceColours[source] != colour else { return }
        sourceColours[source] = colour
        if activeSource == source {
            if colour == nil { activeSource = nil }
            if let active = activeColour { applyColour(active) }
        }
    }

    /// As PendaRenderer.recordPaintColourStep(_:joining:).
    public func recordPaintColourStep(_ step: PaintColourStep, joining: Bool = false) {
        guard undoEnabled, step.before != step.after else { return }
        undoMachine.recordPaintColour(step, window: joining ? PhysicsStep.joinWindow : 0)
    }

    /// Undo or redo of a paint colour step: which colour and its value then (the host puts it back).
    public private(set) var lastPaintColourStep: (which: Int, value: UInt32)?

    private var activeColour: PaintColour? { activeSource.flatMap { sourceColours[$0] } ?? chosenColour }

    /// The colour the material's colour path holds now (the active source's, else the picked one).
    public var activePaintColour: PaintColour? { activeColour }

    private func followStrokeSource(_ events: [ContactEvent]) {
        guard processor.isIdle, let source = PendaRenderer.touchingSource(events) else { return }
        let wanted: ContactSource? = sourceColours[source] == nil ? nil : source
        guard wanted != activeSource else { return }
        let before = activeColour
        activeSource = wanted
        if let after = activeColour, after != before { applyColour(after) }
    }

    private func applySourceInks(_ events: [ContactEvent]) {
        // Only the sources drawing now or starting: a colour takes a slot early only by
        // `reserveColours` (the second hand in view).
        let drawing = processor.drawingSources(with: events)
        let id = materialID
        let active = activeColour.flatMap { $0.materialID == id ? $0 : nil }
        var inks: [ContactSource: ContactProcessor.SourceInk] = [:]
        var drops: [ContactSource: UInt32] = [:]
        var statuses: [ContactSource: PaintColourStatus] = [:]
        // Step FX1: each other colour's slot: held, reserved, or (carried liquids) its owner's own.
        var found: [UInt32: (slot: Int?, status: PaintColourStatus)] = [:]
        if takesLiquidColour { simulation.clearSourceSlots() }
        for source in ColourReservation.sources where drawing.contains(source) {
            guard let own = sourceColours[source] ?? (activeSource != nil ? chosenColour : nil), own.materialID == id,
                  own != active else { continue }
            if found[own.hex] == nil {
                var slot: Int?
                var status = PaintColourStatus.exact
                if let surface {
                    slot = surface.sourceSlot(for: own)
                    if slot == nil {
                        let nearest = surface.slots.nearestSlot(for: own)
                        slot = nearest.slot
                        status = .nearestWhileWet(PaintColour(hex: nearest.hex, materialID: id))
                    }
                } else if takesLiquidColour {
                    slot = simulation.sourceSlot(for: own, owner: found.count)
                    if slot == nil {
                        let nearest = simulation.colourSlots.nearestSlot(for: own)
                        slot = nearest.slot
                        status = .nearestWhileWet(PaintColour(hex: nearest.hex, materialID: id))
                    }
                }
                found[own.hex] = (slot, status)
            }
            inks[source] = ContactProcessor.SourceInk(slot: found[own.hex]?.slot, colour: paint != nil ? own.linear : nil)
            statuses[source] = found[own.hex]?.status
            if marbling != nil { drops[source] = own.marblingPaint }
        }
        processor.sourceInks = inks
        marbling?.sourceColours = drops
        sourceColourStatus = statuses
    }

    // MARK: Step FX1

    private var reservation = ColourReservation()

    /// What each source painting another colour than the active one lays now: exact, or the
    /// nearest live colour while every slot is full.
    public private(set) var sourceColourStatus: [ContactSource: PaintColourStatus] = [:]

    /// As PendaRenderer.reserveColours(_:): the colours both hands paint with, while a second hand
    /// is tracked; nil when it is lost (unused slots are given back 2 s later).
    public func reserveColours(_ colours: [PaintColour]?) {
        reservation.set(colours?.filter { $0.materialID == materialID }, now: time)
        tickReservation()
    }

    private func tickReservation() {
        let due = reservation.tick(now: time)
        if due.release {
            surface?.releaseReservations()
            if takesLiquidColour { simulation.releaseReservations() }
        } else if !due.reserve.isEmpty {
            surface?.reserveColours(due.reserve)
            if takesLiquidColour { simulation.reserveColours(due.reserve) }
        }
    }

    private func applyColour(_ colour: PaintColour) {
        let matches = colour.materialID == materialID
        paint?.freeColour = matches ? colour.linear : nil
        marbling?.freeColour = matches ? colour.marblingPaint : nil
        // Paper and silk (step C4b): the colour gets a slot of its own. Offscreen the slot check
        // runs at once and is waited for (the renderer reads it back the next frame).
        surface?.pickColour(matches ? colour : nil)
        // Water, honey, ink in water and milk in tea (step C5b): likewise, from the largest
        // densities the steps so far read back (waited for here).
        if takesLiquidColour {
            do {
                try finish()
            } catch {
                EngineLog.logger.error("Waiting for the ink readings failed: \(error.localizedDescription, privacy: .public)")
            }
            // The pick waits for its resolve: a conversion to carried colour is its own undo step
            // (step D3), its state taken before it.
            simulation.pickColour(matches ? colour : nil, resolveNow: false)
            do {
                try resolveLiquidColour(atStrokeStart: false)
            } catch {
                EngineLog.logger.error("A liquid merge failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        if let surface, surface.slots.wantsCheck {
            do {
                try submit { recorder in surface.encodeSlotCheck(into: recorder) }
                try finish()
                try resolvePaperColour(atStrokeStart: false)
            } catch {
                EngineLog.logger.error("Slot check failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The name of the undo step a lock makes (step C4c).
    public static let lockStepName = "Lock Colour"

    /// Paper and silk: a picked colour waiting for a slot gets one (at a stroke's start, or while
    /// nothing touches after a pick). A lock is an undo step of its own (step C4c): the state
    /// before it is taken, then the lock is done at once, before anything else changes the paper.
    private func resolvePaperColour(atStrokeStart: Bool) throws {
        guard let surface else { return }
        let pending = undoEnabled && surface.slots.wouldLock(atStrokeStart: atStrokeStart)
            ? undoMachine.prepare(carriers, host: processor) : nil
        surface.resolveColour(atStrokeStart: atStrokeStart)
        guard surface.slots.hasOperations else { return }
        var captured: StateSnapshot?
        try submit { recorder in
            if let pending { recorder.copies { captured = undoMachine.encode(pending, commandBuffer: $0) } }
            surface.encodeSlotOperations(into: recorder)
        }
        if let captured { undoMachine.record(Self.lockStepName, state: captured) }
    }

    /// Paper and silk (step C4b): the locks and folds since the session began.
    public var paperColourCounts: (locks: Int, folds: Int)? {
        surface.map { ($0.slots.lockCount, $0.slots.foldCount) }
    }

    /// Paper and silk's slots, picked colours and locked paint (step C4b), for tests and previews.
    var paperSlots: PaperSlotAllocator? { surface?.slots }

    /// The locked absorbance per cell (step C4c: rgb absorbance, a the dominant folded colour's
    /// index), rows from the top; nil before a fold.
    func lockedAbsorbance() throws -> [Float]? {
        guard let folded = surface?.slots.folded else { return nil }
        return try readFloats(folded, components: 4)
    }

    /// The locked paint's four channels per cell (step C4b), rows from the top; nil before a lock.
    func lockedPaint() throws -> [Float]? {
        guard let locked = surface?.slots.locked else { return nil }
        return try readFloats(locked, components: 4)
    }

    /// As PendaRenderer.paintColourStatus: what strokes on paper, silk and the liquids paint with.
    /// Whether the liquid's ink field carries colour (step D1); false off liquids.
    public var liquidColourCarried: Bool { liquidSlots?.fieldCarried ?? false }

    public var paintColourStatus: PaintColourStatus {
        surface?.slots.status ?? (takesLiquidColour ? simulation.colourSlots.status : .exact)
    }

    /// Water, honey, ink in water and milk in tea (step C5b): free colour recycles the four ink
    /// slots; oil on water carries it (step C5d). Not marbling, paper or canvas.
    var takesLiquidColour: Bool { surface == nil && paint == nil && marbling == nil }

    /// The liquids' slots (step C5b), for tests and previews.
    var liquidSlots: LiquidSlotAllocator? { takesLiquidColour ? simulation.colourSlots : nil }

    /// The liquids' merges, faded slots reused and fallbacks since the session began (step C5b).
    /// The liquids' largest density per slot as last read back (step C5b), for previews.
    public var liquidPeaks: SIMD4<Float>? { liquidSlots?.latestReading?.peak }

    public var liquidColourCounts: (merges: Int, reused: Int, fallbacks: Int)? {
        liquidSlots.map { ($0.mergeCount, $0.reuseCount, $0.fallbackCount) }
    }

    /// The light colours the scatter field holds, by slot (step D2; one slot until a second).
    public var liquidScatterColours: [UInt32] {
        guard let slots = liquidSlots, slots.fieldCarried else { return [] }
        return zip(slots.scatterChannelInks, slots.scatterChannelHolds).compactMap { ink, holds in
            holds ? ink.map { $0.colorHex & 0xFF_FFFF } : nil
        }
    }

    /// The presenter's general slots for a liquid picture (step C5b): a separation of slots draws
    /// its own slots (InkView), one of carried colour its own fields (`separationFields`, step D3).
    private func liquidSlots(region: PictureRegion?, inkSlots: [InkSlot]) -> LiquidSlots? {
        guard takesLiquidColour else { return nil }
        if simulation.oilCarriedActive {
            // Carried oil (step C5e): a separation draws its own table colour (`separationFields`).
            return nil
        }
        if simulation.carriedActive {
            // Carried colour (step D3): a separation draws its own table colour and scatter layer
            // (`carriedSeparation`); a region otherwise draws the whole field.
            return simulation.liquidPresentSlots
        }
        guard simulation.colourSlots.needsGeneral else { return nil }
        return InkPresenter.liquidSlots(inkSlots)
    }

    /// A liquid's picked colour waiting for a slot gets one (at a stroke's start, or while nothing
    /// touches after a pick); a merge is done at once, before anything else changes the liquid.
    /// A conversion to carried colour is an undo step of its own (step D3): the state before it is
    /// taken, then the conversion is done at once.
    private func resolveLiquidColour(atStrokeStart: Bool) throws {
        guard takesLiquidColour else { return }
        let pending = undoEnabled && simulation.wouldConvert(atStrokeStart: atStrokeStart)
            ? undoMachine.prepare(carriers, host: processor) : nil
        simulation.resolveColour(atStrokeStart: atStrokeStart)
        guard simulation.colourSlots.hasPendingWork else { return }
        var captured: StateSnapshot?
        try submit { recorder in
            if let pending { recorder.copies { captured = undoMachine.encode(pending, commandBuffer: $0) } }
            simulation.encodeColourOperations(into: recorder)
        }
        if let captured { undoMachine.record(FluidSimulation.carryStepName, state: captured) }
    }

    /// The four ink slots' inks (step 4.5), as PendaRenderer.setInks(_:): the same inks as now
    /// change nothing.
    public var inks: [InkSlot] { simulation.inkSlots }

    public func setInks(_ inks: [InkSlot]) {
        precondition(inks.count == 4, "There are exactly four ink slots")
        guard inks != simulation.inkSlots else { return }
        simulation.setInkSlots(inks)
        surface?.setInkSlots(inks)
        paint?.setInkSlots(inks)
    }

    /// Lifts a marbling pattern now (step 4.3): its pulls as operations, one undo step.
    public func applyPattern(_ pattern: MarblingPattern) throws {
        guard let marbling, pattern != .free else { return }
        let pending = undoEnabled ? undoMachine.prepare(carriers, host: processor) : nil
        var captured: StateSnapshot?
        try submit { recorder in
            if let pending {
                recorder.copies { captured = undoMachine.encode(pending, commandBuffer: $0) }
            }
            marbling.apply(pattern)
            marbling.encode(into: recorder)
        }
        if let captured { undoMachine.record(pattern.gestureName, state: captured) }
    }

    /// On a surface: what brushes have laid since the session began or was cleared, as the GPU
    /// summed it (water depth × cells, pigment per slot). Read after the last step.
    public var brushLaid: (water: Double, pigment: SIMD4<Double>)? {
        for buffer in recent { buffer.waitUntilCompleted() }
        return surface?.brushLaid
    }

    /// One fixed step: the events up to its end time go through the contact processor, then the
    /// simulation advances by one step (1/120 s; Efficient 1/60 s, step 3.60).
    public func step() throws {
        let dt = stepping.stepSeconds
        let start = time
        let end = start + dt
        let due = pending.filter { $0.timestamp <= end }
        pending.removeAll { $0.timestamp <= end }
        // A gesture starting: its state before, taken before anything in this step changes it.
        // Paper and silk (step C4b): a picked colour waiting for a slot gets one at a stroke's start
        // or while nothing touches (never mid-stroke); a lock is its own undo step, before the stroke's.
        let starting = gestures.start(in: due, material: material)
        followStrokeSource(due)
        if surface != nil, processor.isIdle { try resolvePaperColour(atStrokeStart: starting != nil) }
        if takesLiquidColour, processor.isIdle { try resolveLiquidColour(atStrokeStart: starting != nil) }
        let gesture = starting.flatMap { undoEnabled ? $0 : nil }.map { ($0, undoMachine.prepare(carriers, host: processor)) }
        processor.brush = brush
        processor.options = options
        tickReservation()
        applySourceInks(due)
        let output = processor.process(due, steps: 1, frameStart: start, frameEnd: end,
                                       inkSlot: dropSlot, dt: Float(dt))
        var captured: StateSnapshot?
        defer {
            if let gesture, let captured { undoMachine.record(gesture.0, state: captured) }
        }
        func capture(_ recorder: FrameRecorder) {
            if let gesture {
                recorder.copies { captured = undoMachine.encode(gesture.1, commandBuffer: $0) }
            }
        }
        if let marbling {
            marbling.handle(due, colour: inkSlot)
            marbling.advance(by: dt)
            try submit { recorder in
                capture(recorder)
                marbling.encode(into: recorder)
            }
            return
        }
        try submit { recorder in
            capture(recorder)
            if let paint {
                let fit = paint.setBrushTips(output.brushTips)
                paint.encodeStep(into: recorder, stamps: fit ? output.stampsPerStep[0] : [])
            } else if let surface {
                let fit = surface.setBrushTips(output.brushTips)
                surface.encodeStep(into: recorder, splats: output.splatsPerStep[0], stamps: fit ? output.stampsPerStep[0] : [])
            } else {
                simulation.encodeStep(into: recorder, splats: output.splatsPerStep[0])
            }
        }
    }

    /// One frame of the quality tier as the app runs it (step 3.60): the frame's events processed
    /// at once (ContactProcessor.processSteps, each step its own input), then its steps; marbling
    /// takes each step's events and evaluates each step. At High and Efficient one step.
    public func stepFrame() throws {
        let frames = stepping.stepsPerFrame
        guard frames > 1 else { return try step() }
        let dt = stepping.stepSeconds
        let start = time
        let end = (0..<frames).reduce(start) { time, _ in time + dt }
        let due = pending.filter { $0.timestamp <= end }
        pending.removeAll { $0.timestamp <= end }
        // Paper and silk (step C4b): a picked colour waiting for a slot gets one at a stroke's start
        // or while nothing touches (never mid-stroke); a lock is its own undo step, before the stroke's.
        let starting = gestures.start(in: due, material: material)
        followStrokeSource(due)
        if surface != nil, processor.isIdle { try resolvePaperColour(atStrokeStart: starting != nil) }
        if takesLiquidColour, processor.isIdle { try resolveLiquidColour(atStrokeStart: starting != nil) }
        let gesture = starting.flatMap { undoEnabled ? $0 : nil }.map { ($0, undoMachine.prepare(carriers, host: processor)) }
        processor.brush = brush
        processor.options = options
        tickReservation()
        applySourceInks(due)
        let output = processor.processSteps(due, steps: frames, frameStart: start, frameEnd: end, stepSeconds: dt,
                                            inkSlot: dropSlot, dt: Float(dt))
        var captured: StateSnapshot?
        defer {
            if let gesture, let captured { undoMachine.record(gesture.0, state: captured) }
        }
        func capture(_ recorder: FrameRecorder) {
            if let gesture, captured == nil {
                recorder.copies { captured = undoMachine.encode(gesture.1, commandBuffer: $0) }
            }
        }
        if let marbling {
            // Each step's events, time and evaluation on their own, as at High (the renderer does
            // the same): marbling bakes its strokes as it evaluates them.
            var rest = due, stepEnd = start
            try submit { recorder in
                capture(recorder)
                for index in 0..<frames {
                    stepEnd += dt
                    let mine = index == frames - 1 ? rest : rest.filter { $0.timestamp <= stepEnd }
                    rest.removeAll { index == frames - 1 || $0.timestamp <= stepEnd }
                    marbling.handle(mine, colour: inkSlot)
                    marbling.advance(by: dt)
                    marbling.encode(into: recorder)
                }
            }
            return
        }
        // One command buffer for the frame, as the app encodes it.
        try submit { recorder in
            capture(recorder)
            let fit = paint?.setBrushTips(output.brushTips) ?? surface?.setBrushTips(output.brushTips) ?? true
            for index in 0..<frames {
                if let paint {
                    paint.encodeStep(into: recorder, stamps: fit ? output.stampsPerStep[index] : [])
                } else if let surface {
                    surface.encodeStep(into: recorder, splats: output.splatsPerStep[index], stamps: fit ? output.stampsPerStep[index] : [])
                } else {
                    simulation.encodeStep(into: recorder, splats: output.splatsPerStep[index])
                }
            }
        }
    }

    // MARK: - Undo (step 3.57)

    /// The simulation the material runs on: the one undo captures.
    private var carriers: [any StateCarrier] {
        if let marbling { return [marbling] }
        if let paint { return [paint] }
        if let surface { return [surface] }
        return [simulation]
    }

    /// The step undo would take back, and the one redo would put back, by name.
    public var undoName: String? { undoMachine.history.undoName }
    public var redoName: String? { undoMachine.history.redoName }
    /// Steps on each stack, and the bytes their states take now.
    public var undoCount: Int { undoMachine.history.undoStack.count }
    public var redoCount: Int { undoMachine.history.redoStack.count }
    public var undoBytes: Int { undoMachine.history.bytes }
    /// Bytes of the staging undo keeps besides: the free buffer and the newest step's ready bytes.
    public var undoStagingBytes: Int { undoMachine.stagingBytes }
    /// The history's limits (tests lower them).
    public var undoLimits: (steps: Int, bytes: Int) {
        get { (undoMachine.history.stepLimit, undoMachine.history.byteLimit) }
        set {
            undoMachine.history.stepLimit = newValue.steps
            undoMachine.history.byteLimit = newValue.bytes
        }
    }

    /// Bytes of GPU state one snapshot copies.
    public var stateLength: Int { StateResources.layout(carriers).length }

    /// Puts `material` in place on the active simulation (step 4.6; the same kind of material).
    public func setMaterial(_ material: MaterialParams) {
        if let marbling {
            marbling.setMaterial(material)
        } else if let paint {
            paint.material = material
        } else if let surface {
            surface.material = material
        } else {
            simulation.material = material
        }
        processor.material = material
    }

    /// Changes physics parameters now, as the renderer does (step 4.6): one undo step named
    /// `name` holding the canvas as it is now, or joined into the newest one when it is the same
    /// change within `joinWindow` seconds.
    public func changePhysics(_ values: [String: Float], name: String,
                              joinWindow: TimeInterval = PhysicsStep.joinWindow) throws {
        let ids = Array(values.keys)
        let before = PhysicsParameters.values(ids, in: material, bundled: bundledMaterial)
        let updated = PhysicsParameters.applying(values, to: material, bundled: bundledMaterial)
        let after = PhysicsParameters.values(ids, in: updated, bundled: bundledMaterial)
        guard after != before else { return }
        let step = PhysicsStep(before: before, after: after)
        if undoEnabled, !undoMachine.history.join(name, physics: step, window: joinWindow) {
            let pending = undoMachine.prepare(carriers, host: processor)
            var captured: StateSnapshot?
            try submit { recorder in
                recorder.copies { captured = undoMachine.encode(pending, commandBuffer: $0) }
            }
            if let captured { undoMachine.record(name, state: captured, physics: step) }
        }
        setMaterial(updated)
    }

    /// Undoes the last gesture: the state just before it began comes back, time included. Returns
    /// its name, nil if there is nothing to undo.
    @discardableResult
    public func undo() throws -> String? {
        guard let name = undoMachine.history.undoName else { return nil }
        // An ink weight step (step D3): the control's value only.
        if undoMachine.history.undoIsValueOnly {
            let entry = undoMachine.undoValue()
            if let step = entry?.inkWeight { simulation.setInkWeight(step.before, slot: step.slot) }
            if let step = entry?.baseColour { baseColour = step.before }
            if let step = entry?.paintColour { lastPaintColourStep = (step.which, step.before) }
            return name
        }
        let physics = undoMachine.history.undoStack.last?.physics?.before
        defer { if let physics { setMaterial(PhysicsParameters.applying(physics, to: material, bundled: bundledMaterial)) } }
        try submit { recorder in
            recorder.copies { buffer in
                if let host = undoMachine.undo(carriers, host: processor, commandBuffer: buffer) as? ContactProcessor {
                    processor = host
                }
            }
        }
        return name
    }

    /// Redoes the last undone gesture: the state current when undo was pressed comes back.
    @discardableResult
    public func redo() throws -> String? {
        guard let name = undoMachine.history.redoName else { return nil }
        if undoMachine.history.redoIsValueOnly {
            let entry = undoMachine.redoValue()
            if let step = entry?.inkWeight { simulation.setInkWeight(step.after, slot: step.slot) }
            if let step = entry?.baseColour { baseColour = step.after }
            if let step = entry?.paintColour { lastPaintColourStep = (step.which, step.after) }
            return name
        }
        let physics = undoMachine.history.redoStack.last?.entry.physics?.after
        defer { if let physics { setMaterial(PhysicsParameters.applying(physics, to: material, bundled: bundledMaterial)) } }
        try submit { recorder in
            recorder.copies { buffer in
                if let host = undoMachine.redo(carriers, commandBuffer: buffer) as? ContactProcessor {
                    processor = host
                }
            }
        }
        return name
    }

    /// Waits for the GPU work submitted so far.
    public func flush() throws {
        try finish()
    }

    /// Waits until every state in the history is compressed (and the background work after it is
    /// done), then trims the history to its limits.
    public func settleUndo() throws {
        try finish()
        for entry in undoMachine.history.undoStack { entry.state?.compressed.wait() }
        for (current, entry) in undoMachine.history.redoStack {
            current?.compressed.wait()
            entry.state?.compressed.wait()
        }
        undoMachine.drain()
        undoMachine.history.trim()
    }

    /// Each resource's SHA-256 prefix by label, and the CPU state's description (to find what
    /// differs between two states).
    func stateParts() throws -> (resources: [String: String], cpu: String) {
        try finish()
        let pending = undoMachine.prepare(carriers, host: processor)
        guard let buffer = queue.makeCommandBuffer(),
              let snapshot = undoMachine.encode(pending, commandBuffer: buffer, compress: false) else {
            throw PendaEngineError.resourceAllocationFailed("state parts")
        }
        buffer.commit()
        try Self.wait(for: buffer)
        var parts: [String: String] = [:]
        snapshot.withRaw { raw in
            for resource in pending.layout.resources {
                let bytes = UnsafeRawBufferPointer(start: raw.contents().advanced(by: resource.offset), count: resource.length)
                parts[resource.label] = SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined().prefix(12).description
            }
        }
        var text = ""
        for state in pending.cpu { dump(state, to: &text) }
        _ = snapshot.hashAndRelease(pool: undoMachine.pool)
        return (parts, text)
    }

    /// Values that are NaN or infinite in the state's float textures, by label (step 3.60: the
    /// Efficient tier's stability check). Empty when every value is finite.
    func nonFiniteValues() throws -> [String: Int] {
        try finish()
        let pending = undoMachine.prepare(carriers, host: processor)
        guard let buffer = queue.makeCommandBuffer(),
              let snapshot = undoMachine.encode(pending, commandBuffer: buffer, compress: false) else {
            throw PendaEngineError.resourceAllocationFailed("state check")
        }
        buffer.commit()
        try Self.wait(for: buffer)
        var counts: [String: Int] = [:]
        snapshot.withRaw { raw in
            for resource in pending.layout.resources {
                guard case let .texture(texture, _) = resource.kind else { continue }
                let start = raw.contents().advanced(by: resource.offset)
                var bad = 0
                switch texture.pixelFormat {
                case .r16Float, .rg16Float, .rgba16Float:
                    let values = start.bindMemory(to: UInt16.self, capacity: resource.length / 2)
                    for index in 0..<(resource.length / 2) where values[index] & 0x7C00 == 0x7C00 { bad += 1 }
                case .r32Float, .rg32Float, .rgba32Float:
                    let values = start.bindMemory(to: UInt32.self, capacity: resource.length / 4)
                    for index in 0..<(resource.length / 4) where values[index] & 0x7F80_0000 == 0x7F80_0000 { bad += 1 }
                default:
                    continue
                }
                if bad > 0 { counts[resource.label] = bad }
            }
        }
        _ = snapshot.hashAndRelease(pool: undoMachine.pool)
        return counts
    }

    /// A hash of each resource made once and never written again (step 3.58; tests).
    func immutableHashes() throws -> [String: String] {
        try finish()
        let objects = carriers.flatMap { carrier in
            carrier.immutableResources.map { ($0, "\(type(of: carrier)).\(($0 as? any MTLTexture)?.label ?? "buffer")") }
        }
        let layout = StateResources.layout(objects)
        guard layout.length > 0 else { return [:] }
        guard let staging = device.makeBuffer(length: layout.length, options: .storageModeShared),
              let buffer = queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() else {
            throw PendaEngineError.resourceAllocationFailed("immutable hashes")
        }
        StateResources.encodeCapture(layout, into: staging, encoder: blit)
        blit.endEncoding()
        buffer.commit()
        try Self.wait(for: buffer)
        var hashes: [String: String] = [:]
        for resource in layout.resources {
            let bytes = UnsafeRawBufferPointer(start: staging.contents().advanced(by: resource.offset), count: resource.length)
            hashes[resource.label] = SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
        }
        return hashes
    }

    /// Bytes the last undo capture copied, on a surface (step 3.58; tests).
    var lastCaptureBytes: Int? { surface?.lastCaptureBytes }

    /// Checks every lean undo capture against a full copy (tests).
    var verifyLeanCaptures: Bool {
        get { undoMachine.verifyLean }
        set { undoMachine.verifyLean = newValue }
    }
    var leanCaptureChecks: (captures: Int, mismatches: [String]) { (undoMachine.leanCaptures, undoMachine.leanMismatches) }

    /// One step, waited for; its GPU time in milliseconds (tests measure frame costs with it).
    func timedStep() throws -> Double {
        try step()
        guard let buffer = recent.last else { return 0 }
        try finish()
        return (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
    }

    /// SHA-256 of the active simulation's whole state: every texture and buffer undo keeps, and
    /// the CPU state (the simulation's and the contact processor's). Resources labelled in
    /// `skipping` (as `Type.property`) are left out.
    public func stateHash(skipping: Set<String> = []) throws -> String {
        try finish()
        let pending = undoMachine.prepare(carriers, host: processor)
        guard let buffer = queue.makeCommandBuffer(),
              let snapshot = undoMachine.encode(pending, commandBuffer: buffer, compress: false) else {
            throw PendaEngineError.resourceAllocationFailed("state hash")
        }
        buffer.commit()
        try Self.wait(for: buffer)
        return snapshot.hashAndRelease(pool: undoMachine.pool, skipping: skipping)
    }

    /// On a surface: ages it dry at once over `box` (canvas px: x0, y0, x1, y1), as drying would
    /// leave it (step 3.51): its water and dampness go and the pigment in the water settles. Time
    /// does not move.
    public func dryOut(box: SIMD4<Float>) throws {
        guard let surface else { return }
        try submit { recorder in surface.encodeDryOut(into: recorder, box: box) }
    }

    /// Canvas paint ages by `seconds` at once, as if left to dry that long (step 3.35); no-op on
    /// other materials. Simulation time does not move.
    public func agePaint(seconds: Double) throws {
        guard let paint else { return }
        try submit { recorder in paint.encodeAge(into: recorder, seconds: seconds) }
    }

    /// Steps until simulation time reaches `target` (to within half a step).
    public func run(until target: Double) throws {
        while time + stepping.stepSeconds / 2 < target {
            try step()
        }
    }

    // MARK: - Artwork (step 4.7)

    /// The active simulation's state for an artwork file, between gestures (undo history is not
    /// part of it).
    public func captureArtwork() throws -> ArtworkSnapshot {
        try finish()
        guard !gestures.isActive, processor.isIdle else { throw ArtworkStateError.busy }
        guard let carrier = carriers.first as? any FileStateCarrier else { throw ArtworkStateError.notAState }
        let pending = undoMachine.prepare(carriers, host: processor)
        let cpu = try ArtworkCapture.cpu(layout: pending.layout, cpu: pending.cpu, carrier: carrier,
                                         paintColour: paint != nil || marbling != nil ? paintColour : nil,
                                         baseColour: baseColour)
        guard let buffer = queue.makeCommandBuffer(),
              let snapshot = undoMachine.encode(pending, commandBuffer: buffer, compress: false) else {
            throw ArtworkStateError.noStaging
        }
        buffer.commit()
        try Self.wait(for: buffer)
        var result: ArtworkSnapshot?
        snapshot.withRaw { raw in
            result = ArtworkCapture.snapshot(cpu: cpu, raw: raw.contents(), canvas: canvasSize, time: time)
        }
        snapshot.releaseRaw(pool: undoMachine.pool)
        guard let result else { throw ArtworkStateError.noStaging }
        return result
    }

    /// Puts a saved artwork's state in place: the session must be in the artwork's material
    /// (its physics values set) and canvas size, with its inks. The history starts empty.
    public func restoreArtwork(_ snapshot: ArtworkSnapshot) throws {
        try finish()
        guard let carrier = carriers.first as? any FileStateCarrier else { throw ArtworkStateError.notAState }
        let (layout, cpu, host, staging) = try ArtworkCapture.staging(for: snapshot, carrier: carrier, canvas: canvasSize,
                                                                      pool: undoMachine.pool)
        var restored = true
        try submit { recorder in
            recorder.copies { buffer in
                restored = undoMachine.restoreFile(layout: layout, staging: staging, cpu: cpu, into: carrier, commandBuffer: buffer)
            }
        }
        try finish()
        guard restored else { throw ArtworkStateError.noStaging }
        // The artwork's colour; none saved (older files): the material's default.
        // (no colour picked: each mark its slot's colour, as before).
        activeSource = nil
        if let surface, surface.openedWithSlots {
            // Paper and silk with free colour (step C4c): the slots and the pick came back with the state.
            chosenColour = surface.slots.picked
        } else if takesLiquidColour, simulation.openedWithColour {
            // Water and honey with colour state (step D3): the slots, the pick and the mode came back.
            chosenColour = simulation.colourSlots.picked
        } else if let colour = host.paintColour {
            setPaintColour(colour)
        } else {
            chosenColour = nil
            paint?.freeColour = nil
            marbling?.freeColour = nil
            surface?.pickColour(nil)
        }
        baseColour = host.baseColour
        var fresh = ContactProcessor(canvas: canvasSize, simSize: simulation.grids.simSize, material: material)
        fresh.brush = host.brush
        fresh.options = host.options
        processor = fresh
        brush = host.brush
        options = host.options
        gestures = GestureTracker()
        pending = []
    }

    /// The picture as a PNG `longSide` px on its long side (an artwork's thumbnail, step 4.7).
    public func thumbnailPNG(longSide: Int = ArtworkImage.thumbnailLongSide) throws -> Data {
        let size = ArtworkImage.thumbnailSize(canvas: canvasSize, longSide: longSide)
        let pixels = try render(width: size.width, height: size.height)
        return try ArtworkImage.png(halfFloats: pixels, width: size.width, height: size.height)
    }

    // MARK: - Output

    /// The picture as the app draws it, without the hover ring, the canvas fitted into
    /// `width` × `height` pixels with no margin. Returns linear Display P3 RGBA half floats
    /// (the bit patterns), row by row from the top.
    /// Runs the surface and draws its picture with every channel, empty or not (step 3.58: for
    /// checking that leaving out the empty ones is exact).
    func useAllChannels(_ on: Bool) {
        surface?.allChannels = on
        paperPresenter?.allChannels = on
    }

    public func render(width: Int, height: Int, light: LightParams? = nil) throws -> [UInt16] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .private
        guard let target = device.makeTexture(descriptor: descriptor) else {
            throw PendaEngineError.resourceAllocationFailed("offscreen target")
        }
        // A still image of marbling: everything owed is done first (step 3.45). A drop still
        // spreading owes its box again at every pass, so at most `stillPasses` (step 3.54).
        if let marbling {
            var passes = 0
            while marbling.owesUpdate && passes < Self.stillPasses {
                try submit { recorder in marbling.encode(into: recorder) }
                passes += 1
            }
        }
        try prepareUpscaler()
        try submit { recorder in encodePicture(into: recorder, target: target, light: light) }
        return try read(target, components: 4)
    }

    /// The final pass for a region of a picture (step 4.8): the `width` × `height` pixels at
    /// `region.originX`, `originY` of an output, the canvas drawn at `region.canvasRect` in the
    /// output's pixels (it may reach past it), at full quality whatever the tier. Linear Display P3 RGBA half floats, row by row from the top.
    func renderRegion(width: Int, height: Int, region: PictureRegion) throws -> [UInt16] {
        // A carried liquid's separation or bare picture (step D3): fields made for the view.
        let separation = try separationFields(for: region.inks)
        if exportTarget?.width != width || exportTarget?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height,
                                                                      mipmapped: false)
            descriptor.usage = .renderTarget
            descriptor.storageMode = .private
            exportTarget = device.makeTexture(descriptor: descriptor)
        }
        guard let target = exportTarget else { throw PendaEngineError.resourceAllocationFailed("export target") }
        // Each band's command buffer and readback go when the band is done, not when the export
        // ends: an export runs on a thread whose autorelease pool would otherwise keep them all.
        return try autoreleasepool {
            try submit { recorder in
                recorder.viewport = MTLViewport(originX: -Double(region.originX), originY: -Double(region.originY),
                                                width: Double(region.outputWidth), height: Double(region.outputHeight), znear: 0, zfar: 1)
                encodePicture(into: recorder, target: target, light: nil, upscale: false, evaluate: false, region: region,
                              carriedFields: separation)
                recorder.viewport = nil
            }
            return try read(target, components: 4)
        }
    }

    /// Brings marbling up to date before a picture's regions are drawn (as `render` does).
    func prepareStill() throws {
        guard let marbling else { return }
        var passes = 0
        while marbling.owesUpdate && passes < Self.stillPasses {
            try submit { recorder in marbling.encode(into: recorder) }
            passes += 1
        }
    }

    /// Paint thickness per surface cell in canvas px (canvas and linen), with the grid's size; nil
    /// elsewhere.
    func paintHeight() throws -> (values: [Float], size: GridSize)? {
        guard let paint else { return nil }
        return (try readFloats(paint.height, components: 1), paint.size)
    }

    /// Whether the material is a liquid (not paper, paint or marbling).
    var isLiquid: Bool { surface == nil && paint == nil && marbling == nil }
    var isMarbling: Bool { marbling != nil }
    var isPaint: Bool { paint != nil }
    /// The marbling bath's colour table (step 4.8: its separations; step C3: every colour in it),
    /// empty elsewhere.
    var marblingPalette: [UInt32] { marbling?.colourTable ?? [] }

    /// The final pass into `target` at the quality tier (step 3.60): at High into it directly; at
    /// Balanced and Efficient at 0.85 or 0.7 of its size, scaled up into it, Efficient with its
    /// lighter lighting.
    private func prepareUpscaler() throws {
        if quality.renderScale < 1 && upscaler == nil {
            upscaler = try Upscaler(device: device, library: EngineResources.makeLibrary(device: device), pixelFormat: .rgba16Float)
        }
    }

    /// `upscale` false: `target` is already the reduced picture's size (the app's drawable at the
    /// tier's scale, which the window's compositor scales up), so it is drawn into directly.
    /// `evaluate` false: marbling is not brought up to date first (a timed frame's step did it, as
    /// in the app).
    private func encodePicture(into recorder: FrameRecorder, target: any MTLTexture, light: LightParams?, upscale: Bool = true,
                               evaluate: Bool = true, region: PictureRegion? = nil,
                               carriedFields: (ink: any MTLTexture, scatter: any MTLTexture)? = nil) {
        var material = self.material
        if let light { material.light = light }
        let mapping = if let region {
            CanvasMapping(viewWidth: Double(region.outputWidth), viewHeight: Double(region.outputHeight), scale: 1,
                          canvas: canvasSize, rect: region.canvasRect)
        } else {
            CanvasMapping(viewWidth: Double(target.width), viewHeight: Double(target.height), scale: 1,
                          canvas: canvasSize, margin: 0)
        }
        let inkSlots = region?.inks.slots(simulation.inkSlots) ?? simulation.inkSlots
        var values = if let paint {
            PaintPresenter.uniforms(material: material, inkSlots: inkSlots, canvas: canvasSize,
                                    paintSize: paint.size, rect: mapping.normalizedDeviceRect, hover: InkPresenter.Hover())
        } else if let surface {
            PaperPresenter.uniforms(material: material, inkSlots: inkSlots, canvas: canvasSize,
                                    surfaceSize: surface.size, rect: mapping.normalizedDeviceRect, hover: InkPresenter.Hover())
        } else {
            InkPresenter.uniforms(material: material, inkSlots: inkSlots, canvas: canvasSize,
                                  dyeSize: simulation.grids.dyeSize,
                                  surfaceSize: simulation.grids.surfaceSize, rect: mapping.normalizedDeviceRect,
                                  hover: InkPresenter.Hover())
        }
        values.applyBase(baseColour, oil: material.oil != nil)
        if !quality.fullLighting && region == nil { values.useLighterLighting() }
        if let region {
            // The band's place in the output, so grain and dither run on across bands.
            values.quality.z = Float(region.originX)
            values.quality.w = Float(region.originY)
        }
        withUnsafeBytes(of: &values) { uniforms.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }

        let full = MTLRenderPassDescriptor()
        full.colorAttachments[0].texture = target
        full.colorAttachments[0].loadAction = .clear
        full.colorAttachments[0].storeAction = .store
        let clear = LinearColor.linearDisplayP3(hex: PendaRenderer.clearColorHex)
        let clearColor = if let background = region?.background {
            MTLClearColor(red: Double(background.x), green: Double(background.y), blue: Double(background.z),
                          alpha: Double(background.w))
        } else {
            MTLClearColor(red: Double(clear.x), green: Double(clear.y), blue: Double(clear.z), alpha: 1)
        }
        full.colorAttachments[0].clearColor = clearColor
        var pass = full
        if upscale, region == nil, quality.renderScale < 1, let reduced = upscaler?.reducedPass(width: target.width, height: target.height,
                                                                        scale: quality.renderScale, clear: clearColor) {
            pass = reduced
        }
        if let marbling {
            if evaluate { marbling.encode(into: recorder) }
            var table: [SIMD4<Float>]?
            if let inks = region?.inks, inks != .all {
                var colours = marbling.colourTableLinear()
                inks.apply(to: &colours)
                table = colours
            }
            presenter.encodeMarbling(into: recorder, marbling: marbling, uniforms: uniforms, offset: 0, pass: pass, table: table)
        } else if let paint, let paintPresenter {
            paintPresenter.encode(into: recorder, paint: paint, uniforms: uniforms, offset: 0, pass: pass)
        } else if let surface, let paperPresenter {
            paperPresenter.encode(into: recorder, surface: surface, uniforms: uniforms, offset: 0,
                                  light: material.light, pass: pass, inks: region?.inks ?? .all)
        } else {
            presenter.encode(into: recorder, ink: carriedFields?.ink ?? simulation.grids.ink.read, surface: simulation.grids.surface.read,
                             uniforms: uniforms, offset: 0,
                             light: material.light, pass: pass,
                             oil: InkPresenter.oilRender(material: material, inkSlots: inkSlots, canvasShortSide: canvasSize.shortSide),
                             oilCarried: simulation.oilCarriedActive,
                             liquid: liquidSlots(region: region, inkSlots: inkSlots),
                             scatterField: takesLiquidColour ? carriedFields?.scatter ?? simulation.carriedScatterField : nil)
        }
        if pass !== full {
            upscaler?.encode(into: recorder, pass: full)
        }
    }

    /// One frame at the quality tier, as the app runs it (step 3.60): its steps, then the final
    /// pass for a `width` × `height` view, into the drawable at the tier's scale (the compositor
    /// scales it up). Returns its GPU time in milliseconds.
    /// The final pass alone at the tier into a `width` × `height` target, waited for; GPU ms (tests).
    func timedRender(width: Int, height: Int) throws -> Double {
        let target = try reducedTarget(width: width, height: height)
        try finish()
        try submit { recorder in encodePicture(into: recorder, target: target, light: nil, upscale: false) }
        guard let buffer = recent.last else { return 0 }
        try finish()
        return (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
    }

    /// The app's drawable for a `width` × `height` view at the tier's scale (step 3.60).
    private func reducedTarget(width: Int, height: Int) throws -> any MTLTexture {
        let size = Upscaler.size(width: width, height: height, scale: quality.renderScale)
        if frameTarget?.width != size.width || frameTarget?.height != size.height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: size.width,
                                                                      height: size.height, mipmapped: false)
            descriptor.usage = .renderTarget
            descriptor.storageMode = .private
            frameTarget = device.makeTexture(descriptor: descriptor)
        }
        guard let target = frameTarget else { throw PendaEngineError.resourceAllocationFailed("frame target") }
        return target
    }

    /// Times every pass group (step 3.61), as the app does each frame: set before timing, read
    /// with `takePassAverages()` (milliseconds a frame since the last read).
    var passTimer: PassTimer?

    func enablePassTiming() {
        if passTimer == nil { passTimer = PassTimer(device: device, slotCount: 1) }
    }

    func takePassAverages() -> [PassGroup: Double] {
        passTimer?.takeAveragesMs() ?? [:]
    }

    func timedFrame(width: Int, height: Int) throws -> Double {
        let target = try reducedTarget(width: width, height: height)
        var buffers: [any MTLCommandBuffer] = []
        let before = recent
        try stepFrame()
        buffers += recent.filter { buffer in !before.contains { $0 === buffer } }
        try submit { recorder in encodePicture(into: recorder, target: target, light: nil, upscale: false, evaluate: false) }
        if let last = recent.last { buffers.append(last) }
        try finish()
        passTimer?.collect(slot: 0)
        return Self.gpuMilliseconds(buffers)
    }

    /// The GPU time a frame's command buffers took together (step 3.61): the union of their
    /// [start, end] spans. A buffer queued behind another reports a start before the other ends, so
    /// summing each buffer's span counted the overlap twice (3.60's frame costs were too high).
    static func gpuMilliseconds(_ buffers: [any MTLCommandBuffer]) -> Double {
        let spans = buffers.map { ($0.gpuStartTime, $0.gpuEndTime) }.sorted { $0.0 < $1.0 }
        var total = 0.0
        var current: (start: Double, end: Double)?
        for span in spans {
            if let open = current, span.0 <= open.end {
                current = (open.start, max(open.end, span.1))
            } else {
                if let open = current { total += open.end - open.start }
                current = (span.0, span.1)
            }
        }
        if let open = current { total += open.end - open.start }
        return total * 1000
    }

    /// Marbling (step 3.43): the live picture, per canvas px its colour index (0 none, 1 the
    /// palette's first), at edges a second one, and that one's coverage 0...255; rows from the top.
    /// Brought up to date first.
    public func marblingPicture() throws -> (width: Int, height: Int, first: [UInt8], second: [UInt8], coverage: [UInt8])? {
        guard let marbling else { return nil }
        // A still image: everything owed (a large update is split over two frames) is done first.
        var passes = 0
        repeat {
            try submit { recorder in marbling.encode(into: recorder) }
            passes += 1
        } while marbling.owesUpdate && passes < Self.stillPasses
        let words = try read(marbling.live, components: 2)
        let count = marbling.live.width * marbling.live.height
        var first = [UInt8](repeating: 0, count: count), second = first, coverage = first
        for index in 0..<count {
            first[index] = UInt8(words[index * 2] & 0xFF)
            second[index] = UInt8(words[index * 2] >> 8)
            coverage[index] = UInt8(words[index * 2 + 1] & 0xFF)
        }
        return (marbling.live.width, marbling.live.height, first, second, coverage)
    }

    /// Tests (step RP2): a pinned scene's picture settled before its hash: on marbling, the due
    /// drift step, then one whole exact redraw done in one go, leaving no update owed (with step
    /// PF3 on or off). Nothing elsewhere. Whether nothing is owed after it.
    @discardableResult
    public func settleForPin() throws -> Bool {
        guard let marbling else { return true }
        try submit { recorder in marbling.encode(into: recorder) }
        marbling.prepareSettleForPin()
        try submit { recorder in marbling.encode(into: recorder) }
        return !marbling.owesUpdate
    }

    /// Marbling (step PF3, tests): the live picture's first colour per px as the last frame left it
    /// (no still update first): what a motion frame shows.
    func marblingShown() throws -> [UInt8]? {
        guard let marbling else { return nil }
        let words = try read(marbling.live, components: 2)
        return (0..<(marbling.live.width * marbling.live.height)).map { UInt8(words[$0 * 2] & 0xFF) }
    }

    /// Marbling (step 3.44): every colour's area (px², index 0 none, 1 the palette's first) over the
    /// canvas and `margin` px around it, from all operations over the base, sampled every px. Paint
    /// the stylus or rake carries past the canvas edge still counts there.
    public func marblingAreas(margin: Float) throws -> [Double] {
        guard let marbling else { return [] }
        let extent = SIMD2(Float(canvasSize.width), Float(canvasSize.height)) + 2 * margin
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Uint, width: Int(extent.x), height: Int(extent.y),
                                                                  mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let target = device.makeTexture(descriptor: descriptor) else {
            throw PendaEngineError.resourceAllocationFailed("marbling areas")
        }
        try submit { recorder in
            marbling.encode(into: recorder)
            marbling.encodeComposite(into: recorder, target: target, origin: SIMD2(repeating: -margin), extent: extent)
        }
        var areas = [Double](repeating: 0, count: 256)
        for index in try readBytes(target, bytesPerTexel: 1) {
            areas[Int(index)] += 1
        }
        return Array(areas.prefix(9))
    }

    /// Oil on water (step 3.42): the lens height of the last render (0...1, rows from the top, at 1/4
    /// of the dye grid), the colours the oils are drawn in (linear Display P3), and the refraction
    /// offset in canvas px per unit of lens slope (lens height per canvas px). Nil before a render or
    /// without oil.
    public func oilLens() throws -> (width: Int, height: Int, heights: [Float], colours: [SIMD3<Float>], offsetPerSlope: Float)? {
        guard let texture = presenter.lensHeight, material.oil != nil else { return nil }
        let heights = try read(texture, components: 1).map { Float(Float16(bitPattern: $0)) }
        let colours = simulation.inkSlots.map { LinearColor.linearDisplayP3(hex: $0.colorHex) }
        return (texture.width, texture.height, heights, colours,
                material.refraction * InkPresenter.lensRefractionPixels * InkPresenter.lensRelief)
    }

    /// Mean and largest speed over the canvas, in canvas pixels per second, of the flow that moves
    /// the ink (velocity plus drift) at cell centres, as of the last step.
    public func velocityStats() throws -> (mean: Float, max: Float) {
        let size = simulation.grids.simSize
        let velocity = try read(simulation.grids.flow, components: 2).map { Float(Float16(bitPattern: $0)) }
        let toCanvas = Float(canvasSize.shortSide) / Float(size.shortSide)
        var sum: Float = 0
        var largest: Float = 0
        var count = 0
        for j in 0..<(size.height - 1) {
            for i in 0..<(size.width - 1) {
                // Staggered grid: u on the left face (.x), v on the top face (.y).
                let index = (j * size.width + i) * 2
                let u = 0.5 * (velocity[index] + velocity[index + 2])
                let v = 0.5 * (velocity[index + 1] + velocity[index + size.width * 2 + 1])
                let speed = (u * u + v * v).squareRoot() * toCanvas
                sum += speed
                largest = max(largest, speed)
                count += 1
            }
        }
        return (sum / Float(max(count, 1)), largest)
    }

    /// Centre of mass of ink `slot` in canvas pixels, and its total (density × dye texels); nil
    /// if the slot is empty.
    public func inkCentre(slot: Int) throws -> (position: SIMD2<Float>, total: Double)? {
        let size = simulation.grids.dyeSize
        let ink = try read(simulation.grids.ink.read, components: 4)
        var total = 0.0, sumX = 0.0, sumY = 0.0
        for y in 0..<size.height {
            for x in 0..<size.width {
                let value = Double(Float(Float16(bitPattern: ink[(y * size.width + x) * 4 + slot])))
                guard value > 0 else { continue }
                total += value
                sumX += value * (Double(x) + 0.5)
                sumY += value * (Double(y) + 0.5)
            }
        }
        guard total > 0 else { return nil }
        let toCanvas = Double(canvasSize.width) / Double(size.width)
        return (SIMD2(Float(sumX / total * toCanvas), Float(sumY / total * toCanvas)), total)
    }

    /// Tests (step D1): canvas pixels per sim cell.
    var simCellCanvasPixels: Float { Float(canvasSize.shortSide) / Float(simulation.grids.simSize.shortSide) }

    /// Tests (step D1): the ink field's four channels per dye texel (slots, or carried ΣKa and
    /// Σwa) and the scatter field while the ink carries colour, as half-float bits, rows from the top.
    func liquidFields() throws -> (width: Int, height: Int, ink: [UInt16], scatter: [UInt16]?) {
        let size = simulation.grids.dyeSize
        let ink = try read(simulation.grids.ink.read, components: 4)
        // The scatter field: one value a cell, or four once it has four slots (step D2).
        let scatter = try simulation.carriedScatterField.map { try read($0, components: $0.pixelFormat == .rgba16Float ? 4 : 1) }
        return (size.width, size.height, ink, scatter)
    }

    // MARK: - Carried separations (step D3, docs/16 section 6.8)

    /// A carried liquid's cells sorted for separations: each cell's dominant colour of the table
    /// and its amount there (LiquidSlotAllocator.dominant), on the dye grid, rows from the top.
    struct CarriedSeparation {
        let width: Int
        let height: Int
        /// The scatter field, `scatterChannels` values a cell (one, or four from step D2).
        let scatter: [Float]?
        let scatterChannels: Int
        /// Each scatter slot's ink (step D2; one slot: the scatter ink).
        let scatterInks: [InkSlot?]
        let dominant: [Int32]
        let amount: [Float]
        /// Carried oil (step C5e): each cell's oil φ (its colour is rgb/φ); nil for water and honey.
        let phi: [Float]?
        let table: [LiquidSlotAllocator.TableEntry]
        let scatterInk: InkSlot?
        /// The table colours some cell shows, in table order.
        let used: [Int]
        /// `InkView.only` of the scatter field's layer (its slot 0's).
        var scatterLayer: Int { table.count }

        /// The layers, in order: each table colour some cell shows, then each scatter slot that
        /// holds ink (step D2: one per slot). Each named and drawn by its colour's hex.
        var layers: [(index: Int, hex: UInt32, scatter: Bool)] {
            used.map { ($0, table[$0].hex, false) } + (0..<scatterChannels).compactMap { channel in
                guard let ink = scatterInks[channel], let scatter else { return nil }
                var holds = false
                for p in stride(from: channel, to: scatter.count, by: scatterChannels) where scatter[p] > LiquidSlotAllocator.emptyDensity {
                    holds = true
                    break
                }
                return holds ? (scatterLayer + channel, ink.colorHex & 0xFF_FFFF, true) : nil
            }
        }
    }

    /// Sorted once per separation (inkFields), nil otherwise.
    private var heldSeparation: CarriedSeparation?
    private var separationTextures: (ink: any MTLTexture, scatter: any MTLTexture, wide: any MTLTexture)?

    /// A carried water, honey or oil picture's cells sorted for separations; nil off carried colour.
    /// Oil (step C5e): a cell's colour is its absorbance per unit of oil, rgb/φ, sorted the same
    /// way; cells with φ below `LiquidSlotAllocator.emptyDensity` hold no oil.
    func carriedSeparation() throws -> CarriedSeparation? {
        guard takesLiquidColour, simulation.carriedActive || simulation.oilCarriedActive else { return nil }
        let oil = simulation.oilCarriedActive
        if let heldSeparation { return heldSeparation }
        let size = simulation.grids.dyeSize
        let field = try readFloats(simulation.grids.ink.read, components: 4)
        let channels = simulation.carriedScatterField?.pixelFormat == .rgba16Float ? 4 : 1
        let scatter = try simulation.carriedScatterField.map { try readFloats($0, components: channels) }
        let table = simulation.colourSlots.colourTable
        let count = size.width * size.height
        var dominant = [Int32](repeating: -1, count: count)
        var amount = [Float](repeating: 0, count: count)
        dominant.withUnsafeMutableBufferPointer { dominantBuffer in
            amount.withUnsafeMutableBufferPointer { amountBuffer in
                let indices = SendablePointer(base: dominantBuffer.baseAddress!)
                let amounts = SendablePointer(base: amountBuffer.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: size.height) { y in
                    for x in 0..<size.width {
                        let p = y * size.width + x
                        var a = SIMD3(field[p * 4], field[p * 4 + 1], field[p * 4 + 2])
                        if oil {
                            let phi = field[p * 4 + 3]
                            guard phi >= LiquidSlotAllocator.emptyDensity else { continue }
                            a /= phi
                        }
                        if let best = LiquidSlotAllocator.dominant(a, in: table) {
                            indices.base[p] = Int32(best.index)
                            amounts.base[p] = best.amount
                        }
                    }
                }
            }
        }
        let shown = Set(dominant.filter { $0 >= 0 }.map(Int.init))
        let scatterInks = channels == 4 ? simulation.colourSlots.scatterChannelInks : [simulation.colourSlots.scatterInk]
        return CarriedSeparation(width: size.width, height: size.height, scatter: scatter, scatterChannels: channels,
                                 scatterInks: scatterInks, dominant: dominant, amount: amount,
                                 phi: oil ? (0..<count).map { field[$0 * 4 + 3] } : nil, table: table, scatterInk: simulation.colourSlots.scatterInk,
                                 used: table.indices.filter(shown.contains))
    }

    /// Sorts the cells once for the separations that follow (until `endCarriedSeparation`).
    func beginCarriedSeparation() throws -> CarriedSeparation? {
        heldSeparation = nil
        heldSeparation = try carriedSeparation()
        return heldSeparation
    }

    func endCarriedSeparation() {
        heldSeparation = nil
    }

    /// The ink and scatter fields a carried liquid's picture draws for `view` (oil, step C5e: its
    /// ink field only, (φ t K, φ) in a layer's cells): nil for the whole
    /// picture (the live fields); for `.none` both empty; for `.only(i)` the cells whose dominant
    /// colour is table entry i, each as that colour alone at its amount (rgb tK, a tw), or the
    /// scatter field alone (`scatterLayer`).
    private func separationFields(for view: InkView) throws -> (ink: any MTLTexture, scatter: any MTLTexture)? {
        let wide = simulation.carriedScatterField?.pixelFormat == .rgba16Float
        guard view != .all, takesLiquidColour, simulation.carriedActive || simulation.oilCarriedActive else { return nil }
        let size = simulation.grids.dyeSize
        if separationTextures == nil || separationTextures?.ink.width != size.width || separationTextures?.ink.height != size.height {
            func make(_ format: MTLPixelFormat, _ label: String) throws -> any MTLTexture {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.width, height: size.height,
                                                                          mipmapped: false)
                descriptor.usage = .shaderRead
                descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
                guard let texture = device.makeTexture(descriptor: descriptor) else {
                    throw PendaEngineError.resourceAllocationFailed(label)
                }
                texture.label = label
                return texture
            }
            separationTextures = (try make(.rgba16Float, "Separation Ink"), try make(.r16Float, "Separation Scatter"),
                                  try make(.rgba16Float, "Separation Scatter Wide"))
        }
        guard let textures = separationTextures else { return nil }
        let count = size.width * size.height
        let channels = wide ? 4 : 1
        var ink = [UInt16](repeating: 0, count: count * 4)
        var scatter = [UInt16](repeating: 0, count: count * channels)
        if case let .only(index) = view, let separation = try carriedSeparation() {
            let channel = index - separation.scatterLayer
            if (0..<separation.scatterChannels).contains(channel), let field = separation.scatter {
                // One scatter slot alone (step D2: its own channel, the others empty).
                for p in 0..<count {
                    scatter[p * channels + channel] = Float16(field[p * separation.scatterChannels + channel]).bitPattern
                }
            } else if separation.table.indices.contains(index) {
                let entry = separation.table[index]
                for p in 0..<count where separation.dominant[p] == Int32(index) {
                    if let phi = separation.phi {
                        // Oil (step C5e): the cell's oil in that colour alone, (φ t K, φ).
                        let t = separation.amount[p] * phi[p]
                        ink[p * 4] = Float16(t * entry.absorption.x).bitPattern
                        ink[p * 4 + 1] = Float16(t * entry.absorption.y).bitPattern
                        ink[p * 4 + 2] = Float16(t * entry.absorption.z).bitPattern
                        ink[p * 4 + 3] = Float16(phi[p]).bitPattern
                        continue
                    }
                    let t = separation.amount[p]
                    ink[p * 4] = Float16(t * entry.absorption.x).bitPattern
                    ink[p * 4 + 1] = Float16(t * entry.absorption.y).bitPattern
                    ink[p * 4 + 2] = Float16(t * entry.absorption.z).bitPattern
                    ink[p * 4 + 3] = Float16(t * entry.weight).bitPattern
                }
            }
        }
        let region = MTLRegionMake2D(0, 0, size.width, size.height)
        ink.withUnsafeBytes { textures.ink.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: size.width * 8) }
        let scatterTexture = wide ? textures.wide : textures.scatter
        scatter.withUnsafeBytes {
            scatterTexture.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: size.width * 2 * channels)
        }
        return (textures.ink, scatterTexture)
    }

    /// The ink balance's two buffers (each channel's totals; step C5e tests), the GPU done.
    func inkBalanceValues() throws -> [[Float]] {
        try finish()
        return simulation.inkBalanceValues
    }

    /// The density of ink `slot` on the dye grid, rows from the top.
    public func inkField(slot: Int) throws -> (width: Int, height: Int, density: [Float]) {
        let size = simulation.grids.dyeSize
        let ink = try read(simulation.grids.ink.read, components: 4)
        let density = (0..<(size.width * size.height)).map { Float(Float16(bitPattern: ink[$0 * 4 + slot])) }
        return (size.width, size.height, density)
    }

    /// The total density of every ink slot on the dye grid, rows from the top.
    public func inkTotal() throws -> (width: Int, height: Int, density: [Float]) {
        let size = simulation.grids.dyeSize
        let ink = try read(simulation.grids.ink.read, components: 4)
        // Carried oil (step C5d): the oil's amount is a.
        if simulation.oilCarriedActive {
            return (size.width, size.height, (0..<(size.width * size.height)).map { Float(Float16(bitPattern: ink[$0 * 4 + 3])) })
        }
        let density = (0..<(size.width * size.height)).map { index in
            (0..<4).reduce(Float(0)) { $0 + Float(Float16(bitPattern: ink[index * 4 + $1])) }
        }
        return (size.width, size.height, density)
    }

    /// Oil on water's field is carried colour (step C5d).
    var oilCarried: Bool { simulation.oilCarriedActive }

    /// The surface height of the ripples, rows from the top (0 is flat).
    public func surfaceField() throws -> (width: Int, height: Int, heights: [Float]) {
        let size = simulation.grids.surfaceSize
        let values = try read(simulation.grids.surface.read, components: 1).map { Float(Float16(bitPattern: $0)) }
        return (size.width, size.height, values)
    }

    // MARK: - Surface fields

    /// A surface's fields on the dye grid, rows from the top: standing water, the paper's dampness
    /// (0...1 of its capacity), pigment in the water and settled pigment (four slots interleaved).
    public struct SurfaceFields {
        public var width: Int
        public var height: Int
        public var water: [Float]
        public var damp: [Float]
        public var pigment: [Float]
        public var deposit: [Float]
        /// The pen's India ink (step 3.47): in the water and settled, two values a cell.
        public var pen: [Float] = []
        /// The pencil's graphite (step 3.48), density 0...1, one value per canvas px (step 3.49), rows from the top.
        public var graphite: [Float] = []
        /// Water the paper holds when saturated, for totals of water.
        public var capacity: Float
        /// Paper damper than this counts as wet.
        public var wetThreshold: Float

        /// True where the paper is wet: standing water, or damp enough for water to flow in.
        public func isWet(_ index: Int) -> Bool {
            water[index] > 0 || damp[index] >= wetThreshold
        }

        /// All water: standing plus soaked into the paper.
        public var totalWater: Double {
            var sum = 0.0
            for index in water.indices { sum += Double(water[index]) + Double(damp[index] * capacity) }
            return sum
        }

        /// Pigment per slot: in the water, and settled.
        public var pigmentTotals: (inWater: SIMD4<Double>, settled: SIMD4<Double>) {
            var inWater = SIMD4<Double>(repeating: 0), settled = SIMD4<Double>(repeating: 0)
            for index in 0..<(width * height) {
                for slot in 0..<4 {
                    inWater[slot] += Double(pigment[index * 4 + slot])
                    settled[slot] += Double(deposit[index * 4 + slot])
                }
            }
            return (inWater, settled)
        }
    }

    /// The surface's fields; nil for a liquid. `pigments` false skips the two pigment fields.
    public func surfaceFields(pigments: Bool = true) throws -> SurfaceFields? {
        guard let surface else { return nil }
        func floats(_ texture: any MTLTexture, _ components: Int) throws -> [Float] {
            try readFloats(texture, components: components)
        }
        return SurfaceFields(width: surface.size.width, height: surface.size.height,
                             water: try floats(surface.water.read, 1), damp: try floats(surface.damp.read, 1),
                             pigment: pigments ? try floats(surface.pigment.read, 4) : [],
                             deposit: pigments ? try floats(surface.deposit.read, 4) : [],
                             pen: pigments ? try floats(surface.pen.read, 2) : [],
                             graphite: pigments ? try floats(surface.graphite, 1) : [],
                             capacity: surface.tuning.capacity * surface.paperParams.holding, wetThreshold: surface.tuning.wetThreshold)
    }

    /// The paper's height 0...1, rows from the top; nil for a liquid.
    /// The paper's broad height, which standing water flows over (step 3.52); nil off paper.
    public func paperFlowHeight() throws -> (width: Int, height: Int, heights: [Float])? {
        guard let surface else { return nil }
        let both = try readFloats(surface.paper, components: 2)
        return (surface.size.width, surface.size.height, stride(from: 1, to: both.count, by: 2).map { both[$0] })
    }

    public func paperHeight() throws -> (width: Int, height: Int, heights: [Float])? {
        guard let surface else { return nil }
        // The paper holds its height and, in g, the broad height the water flows over.
        let both = try readFloats(surface.paper, components: 2)
        return (surface.size.width, surface.size.height, stride(from: 0, to: both.count, by: 2).map { both[$0] })
    }

    /// On canvas (step 3.28): the weave's height 0...1, the paint's thickness (canvas px) and its
    /// wetness, rows from the top; nil for other materials.
    public func paintFields() throws -> (width: Int, height: Int, weave: [Float], thickness: [Float], wetness: [Float])? {
        guard let paint else { return nil }
        let colour = try readFloats(paint.colour, components: 4)
        return (paint.size.width, paint.size.height, try readFloats(paint.weave, components: 1),
                try readFloats(paint.height, components: 1), stride(from: 3, to: colour.count, by: 4).map { colour[$0] })
    }

    /// On canvas (step 3.35): the paint's colour (linear Display P3) per cell, rows from the top.
    public func paintColours() throws -> [SIMD3<Float>]? {
        guard let paint else { return nil }
        let colour = try readFloats(paint.colour, components: 4)
        return stride(from: 0, to: colour.count, by: 4).map { SIMD3(colour[$0], colour[$0 + 1], colour[$0 + 2]) }
    }

    /// On canvas (step 3.35): paint lifted from the canvas by the brush, carried paint laid back,
    /// carry emptied by new strokes and still on the brush, all canvas px × cells.
    public func paintPickupTotals() throws -> (lifted: Float, laid: Float, emptied: Float, carried: Float)? {
        guard let paint else { return nil }
        try finish()
        return paint.pickupTotals
    }

    /// The paper's long fibres 0...1 (step 3.25), rows from the top; nil for a liquid.
    public func paperFibres() throws -> [Float]? {
        guard let surface else { return nil }
        return try readFloats(surface.fibres, components: 1)
    }

    // MARK: - GPU

    private func submit(_ encode: (FrameRecorder) -> Void) throws {
        // The splat buffer has three slots; wait for the step that last used this one.
        let slot = stepIndex % FluidSimulation.splatSlots
        if recent.count >= FluidSimulation.splatSlots {
            try Self.wait(for: recent.removeFirst())
        }
        guard let recorder = FrameRecorder(queue: queue, timer: passTimer, slot: 0) else {
            throw PendaEngineError.resourceAllocationFailed("offscreen command buffer")
        }
        simulation.beginFrame(slot: slot)
        surface?.beginFrame(slot: slot)
        paint?.beginFrame(slot: slot)
        encode(recorder)
        recorder.commit {}
        recent.append(recorder.commandBuffer)
        stepIndex += 1
    }

    /// Waits for all submitted work.
    private func finish() throws {
        let pending = recent
        recent.removeAll()
        for buffer in pending { try Self.wait(for: buffer) }
    }

    /// Waits for `buffer` and throws if it did not complete. A frame the GPU dropped (for example
    /// a victim of a GPU error or timeout elsewhere in the process) would otherwise go unseen and
    /// leave the results quietly wrong.
    private static func wait(for buffer: any MTLCommandBuffer) throws {
        buffer.waitUntilCompleted()
        guard buffer.status == .completed else {
            let reason = buffer.error.map { String(describing: $0) } ?? "status \(buffer.status.rawValue)"
            throw PendaEngineError.gpuWorkFailed("\(buffer.label ?? "command buffer"): \(reason)")
        }
    }

    /// Every texel of a half-float texture, as bit patterns, all channels interleaved.
    /// The last step's projection: mean |divergence| of the velocity before it (32-bit, as the
    /// solver saw it) and of the flow after it (the projected velocity plus the drift, which is
    /// divergence free by construction), in sim texels per second. Wall faces count as zero.
    func projectionResidual() throws -> (before: Double, after: Double) {
        let size = simulation.grids.simSize
        let before = try read(simulation.grids.divergence, components: 2)
        let flow = try read(simulation.grids.flow, components: 2)
        func half(_ bits: UInt16) -> Double { Double(Float(Float16(bitPattern: bits))) }
        func u(_ i: Int, _ j: Int) -> Double { i <= 0 || i >= size.width ? 0 : half(flow[(j * size.width + i) * 2]) }
        func v(_ i: Int, _ j: Int) -> Double { j <= 0 || j >= size.height ? 0 : half(flow[(j * size.width + i) * 2 + 1]) }
        var sumBefore = 0.0, sumAfter = 0.0
        for j in 0..<size.height {
            for i in 0..<size.width {
                let k = (j * size.width + i) * 2
                let bits = UInt32(before[k]) | UInt32(before[k + 1]) << 16
                sumBefore += abs(Double(Float(bitPattern: bits)))
                sumAfter += abs(u(i + 1, j) - u(i, j) + v(i, j + 1) - v(i, j))
            }
        }
        let count = Double(size.width * size.height)
        return (sumBefore / count, sumAfter / count)
    }

    /// Every texel of a half-float texture as Float, all channels interleaved (converted with vImage:
    /// fields of the paper hold tens of millions of values).
    private func readFloats(_ texture: any MTLTexture, components: Int) throws -> [Float] {
        var halves = try read(texture, components: components)
        var floats = [Float](repeating: 0, count: halves.count)
        halves.withUnsafeMutableBytes { source in
            floats.withUnsafeMutableBytes { destination in
                var from = vImage_Buffer(data: source.baseAddress, height: 1, width: vImagePixelCount(source.count / 2),
                                         rowBytes: source.count)
                var to = vImage_Buffer(data: destination.baseAddress, height: 1, width: vImagePixelCount(destination.count / 4),
                                       rowBytes: destination.count)
                _ = vImageConvert_Planar16FtoPlanarF(&from, &to, vImage_Flags(kvImageNoFlags))
            }
        }
        return floats
    }

    private func read(_ texture: any MTLTexture, components: Int) throws -> [UInt16] {
        let bytes = try readBytes(texture, bytesPerTexel: components * 2)
        return bytes.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
    }

    private func readBytes(_ texture: any MTLTexture, bytesPerTexel: Int) throws -> [UInt8] {
        let bytesPerRow = texture.width * bytesPerTexel
        guard let buffer = device.makeBuffer(length: bytesPerRow * texture.height, options: .storageModeShared),
              let commandBuffer = queue.makeCommandBuffer(),
              let blit = commandBuffer.makeBlitCommandEncoder() else {
            throw PendaEngineError.resourceAllocationFailed("offscreen readback")
        }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: bytesPerRow,
                  destinationBytesPerImage: bytesPerRow * texture.height)
        blit.endEncoding()
        commandBuffer.commit()
        // Earlier frames ran before this readback on the same queue; any of them may have failed.
        try finish()
        try Self.wait(for: commandBuffer)
        let count = bytesPerRow * texture.height
        let pointer = buffer.contents().bindMemory(to: UInt8.self, capacity: count)
        return Array(UnsafeBufferPointer(start: pointer, count: count))
    }
}
