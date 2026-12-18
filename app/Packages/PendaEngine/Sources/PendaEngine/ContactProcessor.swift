import Foundation

/// Drop shapes and tool constants from prototype-web/src/main.ts.
enum DropShape {
    /// Ink density per second at the centre of a held drop (DROP_RATE).
    static let rate: Float = 3
    /// A held drop grows with the square root of hold time (DROP_GROWTH)...
    static let growth: Float = 1.2
    /// ...up to this many times its starting size (DROP_MAX).
    static let maxGrowth: Float = 4
    /// Each vortex of a landing drop's ring, as a fraction of the drop radius (SWIRL_VORTEX_RADIUS).
    static let swirlVortexRadius: Float = 0.8
    /// The ring's downward push, as a fraction of the swirl strength (SWIRL_PUSH).
    static let swirlPush: Float = 0.6
    /// A Gaussian exp(-d²/r²) holds π r² of ink per unit of peak density; the drop's disc
    /// (1 - smoothstep(0.75 r, r, d)) holds 0.76875 π r². Disc densities are scaled by the ratio,
    /// so a drop puts down the same ink as before.
    static let discDensityScale: Float = 1 / 0.768_75
    /// Dropper trail density per short side of movement (TRAIL_DENSITY).
    static let trailDensity: Float = 1.5
    /// Dropper trail radius, as a fraction of the drop size (TRAIL_RADIUS).
    static let trailRadius: Float = 0.5
    /// A landing drop dips the surface by rippleStrength × this.
    static let rippleDepth: Float = 1.0
    /// A thick liquid's sag push (MaterialParams.dropPush) is centred this many drop radii below
    /// the drop's centre...
    static let sagOffset: Float = 0.5
    /// ...and this many drop radii wide.
    static let sagRadius: Float = 0.5
    /// Dropper drags push with this fraction of the finger's force.
    static let dropperDragForce: Float = 0.1

    /// Drop radius (fraction of the short side) after `heldTime` seconds of holding. On a surface,
    /// a wet dab's, from the paper's dab size.
    static func radius(material: MaterialParams, heldTime: Float) -> Float {
        (material.paper?.dabSize ?? material.dropSize) * min(1 + growth * max(heldTime, 0).squareRoot(), maxGrowth)
    }

    /// The vortex ring a drop lands with: two opposite vortices a drop radius either side of it,
    /// rolling it downward like a drop entering water, and a gentle push down.
    /// `swirl` is in sim texels per second.
    static func ring(at position: SIMD2<Float>, material: MaterialParams, canvas: GridSize, swirl: Float) -> [Splat] {
        let vortexRadius = material.dropSize * swirlVortexRadius
        let offset = material.dropSize * Float(canvas.shortSide) / Float(canvas.width)
        return [
            Splat(kind: .vortex, position: position - SIMD2(offset, 0), radius: vortexRadius, value: SIMD4(-swirl, 0, 0, 0)),
            Splat(kind: .vortex, position: position + SIMD2(offset, 0), radius: vortexRadius, value: SIMD4(swirl, 0, 0, 0)),
            Splat(kind: .force, position: position, radius: material.dropSize, value: SIMD4(0, swirl * swirlPush, 0, 0)),
        ]
    }
}

/// Euclidean distance between two points.
func distance(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
    let d = b - a
    return (d * d).sum().squareRoot()
}

extension MaterialParams {
    /// A drop's radius, or on a surface a wet dab's, after `heldTime` seconds of holding, as a
    /// fraction of the canvas short side.
    public func dropRadius(heldTime: Float) -> Float {
        DropShape.radius(material: self, heldTime: heldTime)
    }
}

/// Wet dabs and strokes on a surface (step 3.15; temporary until the brush).
enum WetShape {
    /// The depth a dab's water fills toward: the water it adds shrinks as the water nears it, so a
    /// longer hold makes a wider dab rather than a deeper one.
    static let fullDepth: Float = 1
    /// A wet stroke's radius, as a fraction of the dab size.
    static let strokeRadius: Float = 0.6
    /// Water a wet stroke lays per stroke radius of movement, at its centre.
    static let strokeWater: Float = 0.8
}

/// Turns contact updates into splats for each simulation step of a frame.
///
/// Only touching contacts change the material. Hovering contacts only move the hover ring.
/// On a surface (a material with paper) the dropper makes wet dabs and strokes and the finger
/// pushes the water; on a liquid, drops and stirring as before.
struct ContactProcessor {
    /// Splats along a stroke are at most this many splat radii apart, so fast strokes leave no gaps.
    static let maxSpacing: Float = 0.35

    /// The soft ring drawn at the pointer.
    struct HoverRing: Equatable {
        /// Canvas pixels.
        var position: SIMD2<Float>
        /// Fraction of the canvas short side.
        var radius: Float
    }

    /// Step HM2: a contact source painting with a colour other than the active one (the left hand
    /// with its own colour while another source's stroke holds the active colour): the slot it lays
    /// (paper, silk, liquids: the slot already holding its colour) and its colour on canvas and
    /// linen (linear). Nil fields fall back to the frame's own. Set by the host each frame; not
    /// simulation state (left out of the state hash's mirror).
    struct SourceInk: Equatable {
        var slot: Int?
        var colour: SIMD3<Float>?
    }

    var sourceInks: [ContactSource: SourceInk] = [:]

    /// The slot `source` lays, given the frame's `inkSlot`.
    private func slot(for source: ContactSource?, _ inkSlot: Int) -> Int {
        source.flatMap { sourceInks[$0]?.slot } ?? inkSlot
    }

    struct FrameOutput {
        var splatsPerStep: [[Splat]]
        /// On a surface: brush stamps per step (step 3.17); their tips are in `brushTips`.
        var stampsPerStep: [[BrushStamp]] = []
        var brushTips: [BrushTip] = []
        /// Timestamp of the newest touching sample consumed, for input latency.
        var newestTouchTimestamp: TimeInterval?
    }

    fileprivate struct ContactState {
        var contact: Contact
        /// Seconds the dropper has been held, scaled by pressure.
        var heldTime: Float = 0
        /// On a surface: the dropper has moved since it touched, so it lays a stroke, not a dab.
        var moved = false
        /// On a surface: the brush stroke this contact is laying.
        var brushStroke: BrushStroke?
        /// On paper: the pen stroke this contact is laying (step 3.46).
        var penStroke: PenStroke?
        /// On paper: the pencil stroke this contact is drawing (step 3.48).
        var pencilStroke: PencilStroke?
        /// On paper: the blotter's press (step 3.51), its seed fixed where it landed.
        var blotSeed: Float?
        /// Silk's resist line (step 4.3): where it began, its last (smoothed) point and its length.
        var resistStart: SIMD2<Float>?
        var resistPoint: SIMD2<Float>?
        var resistLength: Float = 0
    }

    let canvas: GridSize
    var material: MaterialParams
    /// Converts velocity-like material values to the sim grid (sim short side / 256).
    let gridScale: Float
    /// Sim texels per canvas pixel.
    let simTexelsPerCanvasPixel: Float
    /// Surface (dye grid) cells per canvas pixel.
    let surfaceTexelsPerCanvasPixel: Float

    private var states: [UInt64: ContactState] = [:]
    /// The Brush panel's values (step 3.17).
    var brush = BrushSettings.defaults(for: .round)
    /// The other tool panels' values (step 4.3).
    var options = ToolOptions()
    /// Where each brush stroke's tips start in this frame's tip list.
    private var frameTipOffsets: [UInt64: UInt32] = [:]
    /// Events that arrived in a frame with no simulation step; they run in the next step.
    private var pending: [ContactEvent] = []
    /// No contact down or waiting (step 4.7: an artwork's state is captured only then).
    var isIdle: Bool { states.values.allSatisfy { !$0.contact.touching } && pending.isEmpty }

    /// Step FX1: the sources drawing now, and those `events` start (their slots are found then).
    func drawingSources(with events: [ContactEvent]) -> Set<ContactSource> {
        var sources = Set(states.values.filter(\.contact.touching).map(\.contact.source))
        for event in events { if case let .update(contact) = event, contact.touching { sources.insert(contact.source) } }
        return sources
    }

    init(canvas: GridSize, simSize: GridSize, material: MaterialParams) {
        self.canvas = canvas
        self.material = material
        gridScale = Float(simSize.shortSide) / MaterialParams.referenceGridShortSide
        simTexelsPerCanvasPixel = Float(simSize.shortSide) / Float(canvas.shortSide)
        surfaceTexelsPerCanvasPixel = Float(FluidGrids.dyeShortSide(for: canvas)) / Float(canvas.shortSide)
    }

    /// Strength multiplier for drop growth and finger force. A mouse presses at exactly 1.0×;
    /// other sources map pressure 0.2...1.0 linearly to 0.6×...1.4×.
    static func pressureScale(_ pressure: Float, source: ContactSource) -> Float {
        guard source != .mouse else { return 1 }
        return 0.4 + min(max(pressure, 0.2), 1.0)
    }

    /// Points from `start` to `end`, both included, no more than `spacing` apart and evenly spread.
    static func interpolate(from start: SIMD2<Float>, to end: SIMD2<Float>, spacing: Float) -> [SIMD2<Float>] {
        let length = distance(start, end)
        let pieces = max(1, Int((length / max(spacing, .ulpOfOne)).rounded(.up)))
        return (0...pieces).map { index in
            index == pieces ? end : start + (end - start) * (Float(index) / Float(pieces))
        }
    }

    // MARK: - Frame

    /// A frame of `steps` steps whose input each step takes as a frame of its own would (step 3.60):
    /// the events up to the step's end, processed alone, so a 60 Hz frame of two steps paints
    /// exactly as two 120 Hz frames. The steps' brush tips are one list, each step's stamps
    /// pointing into it. With `stepSeconds`, each step ends one step after the last, added up as
    /// the simulation adds up its time (so the steps match High's exactly); without, the frame is
    /// split evenly.
    mutating func processSteps(_ events: [ContactEvent], steps: Int, frameStart: TimeInterval, frameEnd: TimeInterval,
                               stepSeconds: Double? = nil, inkSlot: Int, dt: Float) -> FrameOutput {
        guard steps > 1 else {
            return process(events, steps: steps, frameStart: frameStart, frameEnd: frameEnd, inkSlot: inkSlot, dt: dt)
        }
        var merged = FrameOutput(splatsPerStep: [], stampsPerStep: [], newestTouchTimestamp: nil)
        var rest = events
        let span = frameEnd - frameStart
        var start = frameStart
        for index in 0..<steps {
            let end = if let stepSeconds { start + stepSeconds } else {
                index == steps - 1 ? frameEnd : frameStart + span * Double(index + 1) / Double(steps)
            }
            defer { start = end }
            let due = index == steps - 1 ? rest : rest.filter { $0.timestamp <= end }
            if index < steps - 1 { rest.removeAll { $0.timestamp <= end } }
            let output = process(due, steps: 1, frameStart: start, frameEnd: end, inkSlot: inkSlot, dt: dt)
            let shift = UInt32(merged.brushTips.count)
            merged.splatsPerStep.append(output.splatsPerStep.first ?? [])
            merged.stampsPerStep.append((output.stampsPerStep.first ?? []).map { stamp in
                var shifted = stamp
                shifted.tipOffset += shift
                return shifted
            })
            merged.brushTips += output.brushTips
            if let touch = output.newestTouchTimestamp {
                merged.newestTouchTimestamp = max(merged.newestTouchTimestamp ?? touch, touch)
            }
        }
        return merged
    }

    /// Consumes `events` for a frame of `steps` fixed steps covering real time `frameStart...frameEnd`.
    mutating func process(_ events: [ContactEvent], steps: Int, frameStart: TimeInterval, frameEnd: TimeInterval,
                          inkSlot: Int, dt: Float) -> FrameOutput {
        var queue = pending + events
        guard steps > 0 else {
            pending = queue
            return FrameOutput(splatsPerStep: [], newestTouchTimestamp: nil)
        }
        pending = []
        frameTipOffsets = [:]
        // Stable sort: samples from different devices interleave by time; equal times keep push order.
        queue = queue.enumerated().sorted { lhs, rhs in
            lhs.element.timestamp != rhs.element.timestamp
                ? lhs.element.timestamp < rhs.element.timestamp
                : lhs.offset < rhs.offset
        }.map(\.element)

        var output = FrameOutput(splatsPerStep: Array(repeating: [], count: steps),
                                 stampsPerStep: Array(repeating: [], count: steps), newestTouchTimestamp: nil)
        let span = max(frameEnd - frameStart, .ulpOfOne)
        func step(for time: TimeInterval) -> Int {
            min(max(Int(((time - frameStart) / span * Double(steps)).rounded(.down)), 0), steps - 1)
        }

        var next = 0
        for stepIndex in 0..<steps {
            let stepEnd = stepIndex == steps - 1 ? TimeInterval.infinity
                : frameStart + span * Double(stepIndex + 1) / Double(steps)
            while next < queue.count, queue[next].timestamp <= stepEnd {
                let event = queue[next]
                let source: ContactSource? = switch event {
                case let .update(contact): contact.source
                case let .ended(id, _): states[id]?.contact.source
                }
                let own = source.flatMap { sourceInks[$0] }
                let before = own?.colour == nil ? nil : output.stampsPerStep.map(\.count)
                apply(event, inkSlot: slot(for: source, inkSlot), output: &output, step: step(for:))
                // Step HM2: on canvas and linen the source's stamps carry its own colour.
                if let before, let colour = own?.colour {
                    for index in output.stampsPerStep.indices where output.stampsPerStep[index].count > before[index] {
                        for at in before[index]..<output.stampsPerStep[index].count {
                            output.stampsPerStep[index][at].colour = SIMD4(colour, 1)
                        }
                    }
                }
                next += 1
            }
            // A held blotter drinks for the whole step (step 3.51).
            for id in states.keys.sorted() {
                guard let state = states[id], state.contact.touching, state.contact.tool == .blot, let seed = state.blotSeed else { continue }
                output.stampsPerStep[stepIndex].append(BlotModel.stamp(at: state.contact.position, seed: seed,
                                                                       pressure: Self.brushPressure(state.contact), dt: dt,
                                                                       cellsPerPixel: surfaceTexelsPerCanvasPixel))
            }
            // A held dropper keeps releasing ink at its tip, and the drop grows.
            for id in states.keys.sorted() {
                guard var state = states[id], state.contact.touching, state.contact.tool == .dropper else { continue }
                let inkSlot = slot(for: state.contact.source, inkSlot)
                let scale = Self.pressureScale(state.contact.pressure, source: state.contact.source)
                if let paper = material.paper {
                    // A wet dab: water (with the current ink in it) while held still, growing like a drop.
                    guard !state.moved else { continue }
                    state.heldTime += dt * scale * options.pourRate
                    output.splatsPerStep[stepIndex].append(Splat(
                        kind: .wetDisc, position: canvasUV(state.contact.position),
                        radius: DropShape.radius(material: material, heldTime: state.heldTime),
                        value: Self.wetValue(water: paper.dabWater * dt * scale, inkSlot: inkSlot, paper: paper)
                    ))
                    states[id] = state
                    continue
                }
                guard (0..<4).contains(inkSlot) else { continue }
                state.heldTime += dt * scale * options.pourRate
                if material.oil != nil {
                    // Oil on water (step 3.41): a lens of the current colour that grows while held.
                    var oil = SIMD4<Float>(repeating: 0)
                    oil[inkSlot] = 1
                    output.splatsPerStep[stepIndex].append(Splat(
                        kind: .oilDisc, position: canvasUV(state.contact.position),
                        radius: DropShape.radius(material: material, heldTime: state.heldTime), value: oil
                    ))
                    states[id] = state
                    continue
                }
                var ink = SIMD4<Float>(repeating: 0)
                ink[inkSlot] = DropShape.rate * dt * scale * DropShape.discDensityScale
                output.splatsPerStep[stepIndex].append(Splat(
                    kind: .inkDisc, position: canvasUV(state.contact.position),
                    radius: DropShape.radius(material: material, heldTime: state.heldTime), value: ink
                ))
                states[id] = state
            }
        }
        // The pencil strokes still drawing show their tails (step 3.51), so the line reaches the
        // pencil: drawn again each frame, in its last step, after its committed graphite.
        for id in states.keys.sorted() {
            guard let state = states[id], state.contact.touching, let pencil = state.pencilStroke else { continue }
            output.stampsPerStep[steps - 1] += pencil.tail()
        }
        return output
    }

    /// The ring to draw for the most recent contact, if it is on the canvas and should show one.
    var hoverRing: HoverRing? {
        guard let state = states.values.max(by: { $0.contact.timestamp < $1.contact.timestamp }) else { return nil }
        let contact = state.contact
        let size = SIMD2(Float(canvas.width), Float(canvas.height))
        guard all(contact.position .>= .zero), all(contact.position .<= size) else { return nil }
        switch (contact.tool, contact.touching) {
        case (.dropper, _):
            return HoverRing(position: contact.position,
                             radius: DropShape.radius(material: material, heldTime: contact.touching ? state.heldTime : 0))
        case (.finger, false):
            return HoverRing(position: contact.position, radius: material.stirRadius)
        case (.finger, true):
            return nil
        case let (.brush(type), _):
            let size = material.isPaint ? brush.onPaint(type).size : brush.size(for: type)
            return HoverRing(position: contact.position, radius: size / 2 / Float(canvas.shortSide))
        case (.resist, _):
            return HoverRing(position: contact.position, radius: options.resistWidth / Float(canvas.shortSide))
        case (.pen, _):
            // The pen works on paper only (step 3.46): a ring as wide as its line.
            guard material.paper != nil else { return nil }
            let width = state.penStroke?.width ?? PenModel.width(pressure: Self.penPressure(contact), speed: 0, options: options)
            return HoverRing(position: contact.position, radius: max(width, 2) / 2 / Float(canvas.shortSide))
        case (.pencil, _):
            // The pencil works on watercolour and rice paper only (step 3.48): a ring its tip wide.
            guard Self.takesGraphite(material) else { return nil }
            let width = state.pencilStroke?.width ?? PencilModel.width(pressure: Self.penPressure(contact))
            return HoverRing(position: contact.position, radius: width / 2 / Float(canvas.shortSide))
        case (.blot, _):
            // The blotter works on paper (step 3.51): a ring around its pad.
            guard BlotModel.works(on: material) else { return nil }
            return HoverRing(position: contact.position, radius: BlotModel.ringRadius / Float(canvas.shortSide))
        case (.comb, _):
            // On marbling the rake spans the tray (step 3.44): a ring one tine spacing across marks
            // where its middle tine runs. Elsewhere it does nothing and shows nothing.
            guard let marbling = material.marbling else { return nil }
            return HoverRing(position: contact.position, radius: 0.5 * marbling.combSpacing / Float(canvas.shortSide))
        }
    }

    // MARK: - Events

    private mutating func apply(_ event: ContactEvent, inkSlot: Int, output: inout FrameOutput,
                                step: (TimeInterval) -> Int) {
        switch event {
        case let .ended(id, timestamp):
            if let state = states[id], state.contact.touching {
                closeResist(state, at: timestamp, output: &output, step: step)
                release(state, into: &output.splatsPerStep[step(timestamp)])
                liftBrush(state, at: timestamp, output: &output, step: step)
            }
            states[id] = nil

        case let .update(contact):
            let previous = states[contact.id]
            var state = ContactState(contact: contact)
            if contact.touching {
                if contact.tool == .resist {
                    // Silk's resist line (step 3.39); on other materials it does nothing.
                    if material.paper?.resistLine == true {
                        let continuing = previous?.contact.touching == true ? previous : nil
                        resistLine(from: continuing, to: contact, state: &state, output: &output, step: step)
                    }
                } else if contact.tool == .pen {
                    // The pen works on paper (watercolour, rice, silk) only (step 3.46); on canvas and
                    // liquids it does nothing.
                    if let paper = material.paper {
                        let continuing = previous?.contact.touching == true ? previous : nil
                        state.penStroke = penStamps(from: continuing?.contact, to: contact, stroke: continuing?.penStroke,
                                                    inkSlot: inkSlot, paper: paper, output: &output, step: step)
                    }
                } else if contact.tool == .pencil {
                    // The pencil works on watercolour and rice paper only (step 3.48); on silk,
                    // canvas and liquids it does nothing.
                    if Self.takesGraphite(material) {
                        let continuing = previous?.contact.touching == true ? previous : nil
                        state.pencilStroke = pencilStamps(from: continuing?.contact, to: contact,
                                                          stroke: continuing?.pencilStroke, output: &output, step: step)
                    }
                } else if contact.tool == .blot {
                    // Blotting paper (step 3.51) on paper only; it drinks while held (in `process`).
                    if BlotModel.works(on: material) {
                        let continuing = previous?.contact.touching == true ? previous : nil
                        state.blotSeed = continuing?.blotSeed ?? BlotModel.seed(at: contact.position)
                    }
                } else if contact.tool == .comb || material.marbling != nil {
                    // The comb works on marbling only (step 3.43), and marbling's own operations
                    // (MarblingSimulation) take every contact there: no splats.
                } else if contact.tool == .brush(.knife), !material.isPaint {
                    // The palette knife works on canvas only (step 3.37).
                } else if case let .brush(type) = contact.tool, let load = material.paper?.pigmentLoad ?? (material.isPaint ? 1 : nil) {
                    // On paper the brush lays water and pigment; on canvas (step 3.28) paint, by
                    // the same tips and load model.
                    let continuing = previous?.contact.touching == true ? previous : nil
                    state.brushStroke = brushStamps(type: type, from: continuing?.contact, to: contact,
                                                    stroke: continuing?.brushStroke, inkSlot: inkSlot, pigmentLoad: load,
                                                    draw: material.paper?.brushDraw ?? 0, output: &output, step: step)
                } else if material.isPaint {
                    // On canvas only the brush paints in this step (blending comes in 3.29).
                } else if let previous, previous.contact.touching {
                    state.heldTime = previous.heldTime
                    state.moved = previous.moved || (material.isSurface && contact.position != previous.contact.position)
                    stroke(from: previous.contact, to: contact, inkSlot: inkSlot, output: &output, step: step)
                }
                output.newestTouchTimestamp = max(output.newestTouchTimestamp ?? contact.timestamp, contact.timestamp)
            } else if let previous, previous.contact.touching {
                closeResist(previous, at: contact.timestamp, output: &output, step: step)
                release(previous, into: &output.splatsPerStep[step(contact.timestamp)])
                liftBrush(previous, at: contact.timestamp, output: &output, step: step)
            }
            states[contact.id] = state
        }
    }

    /// A dropper lifting off: the drop lands with its swirl ring and dips the surface, in a bump
    /// as wide as the drop.
    private func release(_ state: ContactState, into splats: inout [Splat]) {
        let contact = state.contact
        // On a surface, lifting the dropper does nothing: the water is already down.
        // Oil (step 3.41) floats: it lands with no swirl and no dip.
        guard contact.tool == .dropper, !material.isSurface, !material.isPaint, material.oil == nil else { return }
        let position = canvasUV(contact.position)
        splats += DropShape.ring(at: position, material: material, canvas: canvas,
                                 swirl: material.dropSwirl * gridScale)
        if material.dropPush > 0 {
            // Centred half a drop radius below the drop, half a drop radius wide: the bottom sags.
            let radius = DropShape.radius(material: material, heldTime: state.heldTime)
            let below = position + SIMD2(0, DropShape.sagOffset * radius * Float(canvas.shortSide) / Float(canvas.height))
            splats.append(Splat(kind: .force, position: below, radius: DropShape.sagRadius * radius,
                                value: SIMD4(0, material.dropPush * simTexelsPerCanvasPixel, 0, 0)))
        }
        if material.rippleStrength > 0 {
            splats.append(Splat(kind: .ripple, position: position,
                                radius: DropShape.radius(material: material, heldTime: state.heldTime),
                                value: SIMD4(-material.rippleStrength * DropShape.rippleDepth, 0, 0, 0)))
        }
    }

    /// A finger dips the surface along its path by rippleStrength × fingerRippleDepth at
    /// fingerRippleSpeed, in proportion to its speed, at most maxFingerRipple.
    static let fingerRippleDepth: Float = 0.15
    static let fingerRippleSpeed: Float = 600
    static let maxFingerRipple: Float = 0.4
    /// Width of a finger's ripple, as a fraction of the canvas short side.
    static let fingerRippleRadius: Float = 0.02

    /// Depth of a finger's ripple at `speed` canvas px/s.
    static func fingerRipple(material: MaterialParams, speed: Float) -> Float {
        min(material.rippleStrength * fingerRippleDepth * speed / fingerRippleSpeed, maxFingerRipple)
    }

    /// A wet splat's value: `water` at the centre, the ink slot (negative: clear water), the paper's
    /// pigment per unit of water, and the depth the water fills toward.
    static func wetValue(water: Float, inkSlot: Int, paper: PaperParams) -> SIMD4<Float> {
        let slot: Float = (0..<4).contains(inkSlot) ? Float(inkSlot) : -1
        // Watercolour paper (step P2; not rice paper or silk): the depth is negative, which tells
        // the shader that on standing water the drop only rises a little above it and joins it.
        let wash = paper.brushDraw == 0 && paper.wicking <= 1
        return SIMD4(water, slot, paper.pigmentLoad, wash ? -WetShape.fullDepth : WetShape.fullDepth)
    }

    /// A brush's pressure: a mouse presses at 1.0.
    static func brushPressure(_ contact: Contact) -> Float {
        contact.source == .mouse ? 1 : min(max(contact.pressure, 0), 1)
    }

    /// On a surface: the brush's stamps from `start` (nil: it just touched) to `end`, into the steps
    /// they fall in. Returns the stroke, with its load used up by what it laid.
    private mutating func brushStamps(type: BrushType, from start: Contact?, to end: Contact, stroke: BrushStroke?,
                                      inkSlot: Int, pigmentLoad: Float, draw: Float, output: inout FrameOutput,
                                      step: (TimeInterval) -> Int) -> BrushStroke {
        // Each stroke's tips vary a little, fixed for the stroke (seeded by the contact and its start).
        var current = stroke ?? {
            // Every stroke starts a fresh brush, filled to the panel's Water (no load carries over).
            var fresh = BrushStroke(type: type, settings: material.isPaint ? brush.onPaint(type) : brush,
                                    seed: end.id &* 0x9E37_79B9 ^ UInt64(bitPattern: Int64((end.timestamp * 1000).rounded())))
            fresh.onPaper = material.paper != nil
            // Watercolour paper (step P2): neither rice paper's draw nor silk's wicking.
            fresh.wash = material.paper.map { $0.brushDraw == 0 && $0.wicking <= 1 } ?? false
            return fresh
        }()
        let from = start ?? end
        let startPressure = Self.brushPressure(from), endPressure = Self.brushPressure(end)
        let stamps = current.stamps(from: from.position, to: end.position, seconds: Float(end.timestamp - from.timestamp),
                                    pressure: { t in startPressure + (endPressure - startPressure) * t },
                                    inkSlot: inkSlot, pigmentLoad: pigmentLoad,
                                    cellsPerPixel: surfaceTexelsPerCanvasPixel, first: start == nil,
                                    draw: draw, options: options)
        emit(stamps.map { (from.timestamp + (end.timestamp - from.timestamp) * Double($0.t), $0.stamp) }, of: current,
             id: end.id, output: &output, step: step)
        return current
    }

    /// The brush lifts off the paper: its held end tapers out and its last water pools. The pen
    /// leaves a pool where it stops (step 3.46).
    private mutating func liftBrush(_ state: ContactState, at time: TimeInterval, output: inout FrameOutput,
                                    step: (TimeInterval) -> Int) {
        if var pen = state.penStroke {
            emit(pen.finish().map { (time, $0) }, tips: PenModel.tips,
                 id: state.contact.id, output: &output, step: step)
        }
        if var pencil = state.pencilStroke {
            // The rest of the pencil's path (step 3.49: every stamp covers the path since the last).
            emit(pencil.finish().map { (time, $0) }, tips: [], id: state.contact.id, output: &output, step: step)
        }
        guard var stroke = state.brushStroke else { return }
        emit(stroke.finish(options: options).map { (time, $0) }, of: stroke, id: state.contact.id, output: &output, step: step)
    }

    /// The pen's pressure: a mouse presses at mid pressure.
    static func penPressure(_ contact: Contact) -> Float {
        contact.source == .mouse ? 0.5 : min(max(contact.pressure, 0), 1)
    }

    /// Watercolour and rice paper take the pencil's graphite (step 3.48); silk, canvas and liquids do not.
    static func takesGraphite(_ material: MaterialParams) -> Bool {
        guard let paper = material.paper else { return false }
        return !paper.resistLine && !material.isPaint
    }

    /// On paper: the pencil's stamps from `start` (nil: it just touched) to `end` (step 3.48).
    private mutating func pencilStamps(from start: Contact?, to end: Contact, stroke: PencilStroke?,
                                       output: inout FrameOutput, step: (TimeInterval) -> Int) -> PencilStroke {
        guard var current = stroke, let start else {
            let fresh = PencilStroke(at: end.position, pressure: Self.penPressure(end))
            emit(fresh.land().map { (end.timestamp, $0) }, tips: [], id: end.id, output: &output, step: step)
            return fresh
        }
        let startPressure = Self.penPressure(start), endPressure = Self.penPressure(end)
        let stamps = current.stamps(to: end.position, pressure: { t in startPressure + (endPressure - startPressure) * t })
        emit(stamps.map { (start.timestamp + (end.timestamp - start.timestamp) * Double($0.t), $0.stamp) },
             tips: [], id: end.id, output: &output, step: step)
        return current
    }

    /// On paper: the pen's stamps from `start` (nil: it just touched, after a dip) to `end`.
    private mutating func penStamps(from start: Contact?, to end: Contact, stroke: PenStroke?, inkSlot: Int,
                                    paper: PaperParams, output: inout FrameOutput,
                                    step: (TimeInterval) -> Int) -> PenStroke {
        guard var current = stroke, let start else {
            var fresh = PenStroke(at: end.position, pressure: Self.penPressure(end), cellsPerPixel: surfaceTexelsPerCanvasPixel,
                                  pigmentLoad: paper.pigmentLoad, absorbency: paper.absorbency,
                                  draw: paper.brushDraw, options: options)
            emit(fresh.land().map { (end.timestamp, $0) }, tips: PenModel.tips, id: end.id, output: &output, step: step)
            return fresh
        }
        let startPressure = Self.penPressure(start), endPressure = Self.penPressure(end)
        let stamps = current.stamps(to: end.position, seconds: Float(end.timestamp - start.timestamp),
                                    pressure: { t in startPressure + (endPressure - startPressure) * t })
        emit(stamps.map { (start.timestamp + (end.timestamp - start.timestamp) * Double($0.t), $0.stamp) },
             tips: PenModel.tips, id: end.id, output: &output, step: step)
        return current
    }

    /// Puts a stroke's stamps into the steps they fall in, with its tips in the frame's tip list.
    private mutating func emit(_ stamps: [(time: TimeInterval, stamp: BrushStamp)], of stroke: BrushStroke, id: UInt64,
                               output: inout FrameOutput, step: (TimeInterval) -> Int) {
        emit(stamps, tips: stroke.tips, id: id, output: &output, step: step)
    }

    private mutating func emit(_ stamps: [(time: TimeInterval, stamp: BrushStamp)], tips: [BrushTip], id: UInt64,
                               output: inout FrameOutput, step: (TimeInterval) -> Int) {
        guard !stamps.isEmpty else { return }
        let offset: UInt32
        if let known = frameTipOffsets[id] {
            offset = known
        } else {
            offset = UInt32(output.brushTips.count)
            output.brushTips += tips
            frameTipOffsets[id] = offset
        }
        for (time, original) in stamps {
            var stamp = original
            stamp.tipOffset += offset
            output.stampsPerStep[step(time)].append(stamp)
        }
    }

    /// Splats along the path between two touching samples of the same contact.
    private mutating func stroke(from start: Contact, to end: Contact, inkSlot: Int, output: inout FrameOutput,
                        step: (TimeInterval) -> Int) {
        let canvasShort = Float(canvas.shortSide)
        let length = distance(start.position, end.position)
        guard length > 0 else { return }   // force comes from movement only
        if let paper = material.paper {
            surfaceStroke(from: start, to: end, inkSlot: inkSlot, paper: paper, output: &output, step: step)
            if end.tool == .finger, Self.takesGraphite(material) {
                // The finger smudges the pencil's graphite (step 3.48); without graphite it changes nothing.
                let stamps = SmudgeModel.stamps(from: start.position, to: end.position)
                emit(stamps.map { (start.timestamp + (end.timestamp - start.timestamp) * Double($0.t), $0.stamp) },
                     tips: [], id: end.id, output: &output, step: step)
            }
            return
        }

        let brushType = end.tool.brushType
        // The brush on a liquid lays a soft trail of ink as wide as its mark (step 3.17).
        // Its softness (step 4.3) widens the trail's falloff; the ink laid stays the same.
        let brushRadius = brushType.map { brush.size(for: $0) / 2 / canvasShort * BrushModel.pressureWidth(Self.brushPressure(end))
            * options.brushSoftness }
        let trailRadius = brushRadius ?? material.dropSize * DropShape.trailRadius
        let splatRadius = end.tool == .finger ? material.stirRadius : trailRadius
        let points = Self.interpolate(from: start.position, to: end.position,
                                      spacing: Self.maxSpacing * splatRadius * canvasShort)
        let pieces = points.count - 1
        let pieceDuration = Float(max(end.timestamp - start.timestamp, 0)) / Float(pieces)
        let pieceLength = length / Float(pieces)
        var strength = material.stirStrength * Self.pressureScale(end.pressure, source: end.source)
        if end.tool != .finger {
            strength *= DropShape.dropperDragForce
        }
        let trailDensity = DropShape.trailDensity * (brushType == nil ? 1 : brush.pigment / BrushModel.defaultPigment)

        for index in 1...pieces {
            let t = Float(index) / Float(pieces)
            let time = start.timestamp + (end.timestamp - start.timestamp) * Double(t)
            let position = canvasUV(points[index])
            // Velocity in sim texels per second, times this splat's share of the time.
            let velocity = (start.velocity + (end.velocity - start.velocity) * t) * simTexelsPerCanvasPixel
            let impulse = velocity * pieceDuration * strength
            var splats = [Splat(kind: .force, position: position, radius: material.stirRadius,
                                value: SIMD4(impulse.x, impulse.y, 0, 0))]
            if end.tool == .finger, material.stirDrag > 0 {
                splats.append(Splat(kind: .drag, position: position, radius: material.stirRadius,
                                    value: SIMD4(velocity.x, velocity.y, material.stirDrag, 0)))
            }
            if end.tool != .finger, (0..<4).contains(inkSlot), material.oil != nil {
                // A moving dropper on oil on water leaves a line of oil (step 3.41).
                var oil = SIMD4<Float>(repeating: 0)
                oil[inkSlot] = 1
                splats.append(Splat(kind: .oilDisc, position: position, radius: trailRadius, value: oil))
            } else if end.tool != .finger, (0..<4).contains(inkSlot) {
                var ink = SIMD4<Float>(repeating: 0)
                ink[inkSlot] = trailDensity * (pieceLength / canvasShort) / trailRadius
                splats.append(Splat(kind: .ink, position: position, radius: trailRadius, value: ink))
            } else if brushType == nil, material.rippleStrength > 0 {
                // Each piece's bump holds its share of the path, so the trough along the path is about
                // the full depth however finely the path is cut (a bump of radius r integrates to r).
                let speed = distance(.zero, start.velocity + (end.velocity - start.velocity) * t)
                let radius = Self.fingerRippleRadius * canvasShort
                let depth = Self.fingerRipple(material: material, speed: speed) * min(pieceLength / radius, 1)
                splats.append(Splat(kind: .ripple, position: position, radius: Self.fingerRippleRadius,
                                    value: SIMD4(-depth, 0, 0, 0)))
            }
            output.splatsPerStep[step(time)] += splats
        }
    }

    /// Half the resist line's width, canvas px (a line about 3 px wide, step 3.39).
    static let resistHalfWidth: Float = 1.5

    /// Silk's resist line from `start` (nil: it just touched) to `end`: discs every half pixel,
    /// `options.resistWidth` wide, along the input smoothed by `options.resistSmoothing` (step 4.3).
    private func resistLine(from start: ContactState?, to end: Contact, state: inout ContactState, output: inout FrameOutput,
                            step: (TimeInterval) -> Int) {
        let smoothing = min(max(options.resistSmoothing, 0), ToolOptions.maxSmoothing)
        let last = start?.resistPoint ?? end.position
        let point = start != nil && smoothing > 0 ? last + (end.position - last) * (1 - smoothing) : end.position
        state.resistStart = start?.resistStart ?? point
        state.resistPoint = point
        state.resistLength = (start?.resistLength ?? 0) + distance(last, point)
        resistSegment(from: start == nil ? nil : last, to: point, startTime: start?.contact.timestamp ?? end.timestamp,
                      endTime: end.timestamp, output: &output, step: step)
    }

    /// Discs every half pixel from `from` (nil: a single touch) to `to`.
    private func resistSegment(from: SIMD2<Float>?, to: SIMD2<Float>, startTime: TimeInterval, endTime: TimeInterval,
                               output: inout FrameOutput, step: (TimeInterval) -> Int) {
        let points = Self.interpolate(from: from ?? to, to: to, spacing: 0.5)
        let radius = options.resistWidth / 2 / Float(canvas.shortSide)
        for (index, point) in points.enumerated() where from == nil || index > 0 {
            let t = points.count > 1 ? Double(index) / Double(points.count - 1) : 1
            let time = startTime + (endTime - startTime) * t
            output.splatsPerStep[step(time)].append(Splat(kind: .resist, position: canvasUV(point), radius: radius, value: .zero))
        }
    }

    /// Closed shapes (step 4.3): a resist line lifting within the close distance of its start,
    /// long enough to be a shape, is joined to its start exactly.
    private func closeResist(_ state: ContactState, at time: TimeInterval, output: inout FrameOutput,
                             step: (TimeInterval) -> Int) {
        guard options.closesResistShapes, state.contact.tool == .resist, let start = state.resistStart,
              let point = state.resistPoint,
              state.resistLength > ToolOptions.closeMinimumLength * ToolOptions.closeDistance,
              distance(point, start) <= ToolOptions.closeDistance else { return }
        resistSegment(from: point, to: start, startTime: time, endTime: time, output: &output, step: step)
    }

    /// On a surface: the dropper lays a wet stroke of water with the current ink in it; the finger
    /// pushes the water (the surface lets it move only where the paper is wet).
    private func surfaceStroke(from start: Contact, to end: Contact, inkSlot: Int, paper: PaperParams,
                               output: inout FrameOutput, step: (TimeInterval) -> Int) {
        let canvasShort = Float(canvas.shortSide)
        let length = distance(start.position, end.position)
        let radius = end.tool == .dropper ? paper.dabSize * WetShape.strokeRadius : material.stirRadius
        let points = Self.interpolate(from: start.position, to: end.position,
                                      spacing: Self.maxSpacing * radius * canvasShort)
        let pieces = points.count - 1
        let pieceDuration = Float(max(end.timestamp - start.timestamp, 0)) / Float(pieces)
        let pieceLength = length / Float(pieces)
        let strength = material.stirStrength * Self.pressureScale(end.pressure, source: end.source)
        for index in 1...pieces {
            let t = Float(index) / Float(pieces)
            let time = start.timestamp + (end.timestamp - start.timestamp) * Double(t)
            let position = canvasUV(points[index])
            let splat: Splat
            if end.tool == .dropper {
                let water = WetShape.strokeWater * pieceLength / (radius * canvasShort)
                splat = Splat(kind: .wet, position: position, radius: radius,
                              value: Self.wetValue(water: water, inkSlot: inkSlot, paper: paper))
            } else {
                // Surface cells per second, times this piece's share of the time.
                let velocity = (start.velocity + (end.velocity - start.velocity) * t) * surfaceTexelsPerCanvasPixel
                let impulse = velocity * pieceDuration * strength
                splat = Splat(kind: .force, position: position, radius: radius, value: SIMD4(impulse.x, impulse.y, 0, 0))
            }
            output.splatsPerStep[step(time)].append(splat)
        }
    }

    private func canvasUV(_ position: SIMD2<Float>) -> SIMD2<Float> {
        position / SIMD2(Float(canvas.width), Float(canvas.height))
    }
}

// Tool settings are not simulation state (step 4.3). The state hash dumps the processor
// (`StateResources.hash`), so these mirrors list exactly the fields the processor and a contact had
// before 4.3, in the same order: the settings stay out, a resist line's progress shows only while
// one is drawn, and every hash taken with default settings is the one 4.2 gave.
extension ContactProcessor: CustomReflectable {
    var customMirror: Mirror {
        let children: [(String, Any)] = [("canvas", canvas), ("material", material), ("gridScale", gridScale),
                                         ("simTexelsPerCanvasPixel", simTexelsPerCanvasPixel),
                                         ("surfaceTexelsPerCanvasPixel", surfaceTexelsPerCanvasPixel), ("states", states),
                                         ("brush", brush), ("frameTipOffsets", frameTipOffsets), ("pending", pending)]
        return Mirror(self, children: children.map { (label: Optional($0.0), value: $0.1) }, displayStyle: .struct)
    }
}

extension ContactProcessor.ContactState: CustomReflectable {
    var customMirror: Mirror {
        var children: [(String, Any)] = [("contact", contact), ("heldTime", heldTime), ("moved", moved),
                                          ("brushStroke", brushStroke as Any), ("penStroke", penStroke as Any),
                                          ("pencilStroke", pencilStroke as Any), ("blotSeed", blotSeed as Any)]
        if resistStart != nil {
            children += [("resistStart", resistStart as Any), ("resistPoint", resistPoint as Any), ("resistLength", resistLength)]
        }
        return Mirror(self, children: children.map { (label: Optional($0.0), value: $0.1) }, displayStyle: .struct)
    }
}
