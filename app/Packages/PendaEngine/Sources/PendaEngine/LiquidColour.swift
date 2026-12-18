import Foundation
import Metal
import simd

/// One step's largest density per slot (step C5b), written by reduceInkBalance. Read once its
/// command buffer has completed.
private final class PeakReading {
    let buffer: any MTLBuffer
    let step: Int
    let commandBuffer: any MTLCommandBuffer

    init(buffer: any MTLBuffer, step: Int, commandBuffer: any MTLCommandBuffer) {
        self.buffer = buffer
        self.step = step
        self.commandBuffer = commandBuffer
    }

    var result: SIMD4<Float>? {
        guard commandBuffer.status == .completed else { return nil }
        return buffer.contents().load(as: SIMD4<Float>.self)
    }
}

/// Free colour in water, honey, ink in water and milk in tea (step C5b; docs/16 section 3, option
/// B): the four ink slots recycled. Ink in a liquid never dries, so a slot is reused once its ink
/// has faded (its largest density below `emptyDensity`), or once it is merged into the live slot
/// nearest it in OKLab when the merge is invisible (`mergeBound`).
///
/// A class, so the state layout does not walk into it: the simulation's CPU state carries its
/// `state` for undo and files (step D3; oil on water, step C5e).
final class LiquidSlotAllocator {
    /// A slot whose largest density is below this holds no visible ink.
    static let emptyDensity: Float = 1e-4
    /// The most a merge may change a texel's absorbance (or scatter depth) in any channel: about
    /// 1.1 sRGB steps where the liquid is darkest (linear 0.2), 0.45 over the bright water.
    static let mergeBound: Float = 0.004

    private let device: any MTLDevice
    /// The material's (or the host's) inks: the slots' inks before any colour is picked.
    private(set) var baseInks: [InkSlot]
    /// The ink each slot holds now.
    private(set) var slotInks: [InkSlot]
    /// Slots given a free colour (their ink is not the base one).
    private(set) var allocated = [Bool](repeating: false, count: 4)
    /// Slots that have had ink laid since the last clear (true for all after an undo or opening).
    private var holdsInk = [Bool](repeating: false, count: 4)
    /// The step whose advection first carries each slot's latest ink.
    private var lastInkStep = [Int](repeating: -1, count: 4)
    /// When each slot was last picked (0: never).
    private var lastPicked = [Int](repeating: 0, count: 4)
    private var pickCount = 0

    /// The picked colour, nil: none (drops use the host's slot).
    private(set) var picked: PaintColour?
    private var pickedInk: InkSlot?
    /// The picked colour has its slot.
    private var resolved = true
    /// The slot drops and strokes lay while a colour is picked.
    private(set) var strokeSlot: Int?
    private(set) var status: PaintColourStatus = .exact
    /// A merge may happen while nothing touches the liquid: only after a pick.
    private var mayMergeWhileIdle = false

    private var readings: [PeakReading] = []
    private var spare: [any MTLBuffer] = []
    /// The latest completed reading.
    private var latest: (peak: SIMD4<Float>, step: Int)?

    /// Merges waiting to be encoded: slot `from` into slot `into`.
    struct Merge: Equatable {
        var from: Int
        var into: Int
    }
    private(set) var operations: [Merge] = []
    /// The step the next advection runs as (the simulation sets it before picking or resolving).
    var currentStep = 0
    private(set) var mergeCount = 0
    private(set) var fallbackCount = 0
    /// Slots taken because their ink had faded (not never-inked ones).
    private(set) var reuseCount = 0
    /// A conversion may happen while nothing touches the liquid: only after a pick (an undo or an
    /// opening puts a state back whose pick waits for the next stroke's start, step D3).
    private var mayConvertWhileIdle = false
    /// The ink weight control's value for the picked colour (step D3): its ink takes it, now and at
    /// later picks; nil: each colour its own pigment's weight. Not state: a control's value.
    private(set) var weightOverride: Float?

    /// Every distinct absorbing colour laid in carried mode, in the order laid, with its absorption
    /// and weight (step D3): the colours separations quantise to.
    struct TableEntry: Codable, Equatable {
        var ink: InkSlot
        var absorption: SIMD3<Float>
        var weight: Float

        init(_ ink: InkSlot) {
            self.ink = ink
            let k = InkPresenter.absorption(ink)
            absorption = SIMD3(k.x, k.y, k.z)
            weight = ink.weight
        }

        /// An oil's entry (step C5e): the absorbance carried oil holds per unit of oil
        /// (InkPresenter.oilAbsorbance), weight 1 (a counts the oil).
        init(oil ink: InkSlot) {
            self.ink = ink
            absorption = InkPresenter.oilAbsorbance(ink)
            weight = 1
        }

        var hex: UInt32 { ink.colorHex & 0xFF_FFFF }
    }
    private(set) var colourTable: [TableEntry] = []

    // MARK: Carried colour (step D1, docs/16 section 6)

    /// Whether a free absorbing colour converts the liquid to carried colour (the engine), or
    /// takes C5b's slot rules (tests of those rules).
    var carriesColour = true
    /// The liquid is oil on water (step C5d): every free colour absorbs, and converts the field
    /// (oil has no scatter field).
    var oil = false
    /// The ink field carries absorbance and weight (rgb = ΣKa, a = Σwa); the scattering ink is in
    /// the scatter field. Before: four slot densities.
    private(set) var carried = false
    /// The slots' inks when the field was converted (an undo to before the conversion takes them
    /// back).
    private(set) var conversionInks: [InkSlot]?
    /// A conversion the simulation has yet to encode: the slots' inks it converts.
    private var pendingConversion: [InkSlot]?
    /// The scatter field's ink: its one slot's, or slot 0's once it has four (step D2).
    private(set) var scatterInk: InkSlot?
    /// The scatter field has had ink laid since the conversion or the last clear (any of its slots).
    private(set) var scatterHoldsInk = false

    /// The scatter field's four slots (step D2, docs/16 section 6.5): made when a second light
    /// colour is picked while the first is in the liquid; nil while the field has its one slot (an
    /// r16Float texture, exactly as in step D1).
    struct ScatterSlots: Codable, Equatable {
        /// Each slot's ink (nil: never used).
        var inks: [InkSlot?]
        /// Each slot has had ink laid since it was made, converted or cleared.
        var holds: [Bool]
        /// Each slot's pick order (the least recently picked empty slot is taken first).
        var lastPicked: [Int]
        /// The slot strokes in the picked light colour lay into.
        var channel: Int
    }
    private(set) var scatterSlots: ScatterSlots?
    /// The step each scatter slot was last inked (its readings count from then).
    private var scatterLastInk = [Int](repeating: -1, count: 4)
    /// The one-slot field waits to be widened to four (encoded with the pick's frame).
    private var pendingWiden = false
    /// A conversion straight into four scatter slots: per slot, the ink slots it takes.
    private var pendingChannels: [SIMD4<Float>]?
    /// Scatter slot merges waiting to be encoded.
    private(set) var scatterOperations: [Merge] = []

    /// The scatter field's slots' inks (one slot: the scatter ink alone).
    var scatterChannelInks: [InkSlot?] { scatterSlots?.inks ?? [scatterInk, nil, nil, nil] }
    /// Which scatter slots hold ink.
    var scatterChannelHolds: [Bool] { scatterSlots?.holds ?? [scatterHoldsInk, false, false, false] }
    /// The scatter slot the picked light colour lays into.
    var scatterChannel: Int { scatterSlots?.channel ?? 0 }
    /// Scatter slots in use (holding ink).
    var scatterSlotsInUse: Int { scatterChannelHolds.filter { $0 }.count }
    /// Each scatter slot's spread and weight (zero for a slot without ink).
    var scatterSpreads: SIMD4<Float> {
        let inks = scatterChannelInks, holds = scatterChannelHolds
        return SIMD4((0..<4).map { holds[$0] ? max(inks[$0]?.spread ?? 0, 0) : 0 })
    }
    var scatterWeights: SIMD4<Float> {
        let inks = scatterChannelInks, holds = scatterChannelHolds
        return SIMD4((0..<4).map { holds[$0] ? inks[$0]?.weight ?? 0 : 0 })
    }
    /// The carried field's one spread rate (docs/16 section 6.2): the largest of its inks'.
    private(set) var carriedSpread: Float = 0
    /// The slot index strokes in a picked absorbing colour lay in carried mode: its ink maps to
    /// (K × a, w × a) when the splat is encoded.
    static let carriedStrokeSlot = 0

    init(device: any MTLDevice, inks: [InkSlot]) {
        self.device = device
        baseInks = Self.four(inks)
        slotInks = baseInks
    }

    private static func four(_ inks: [InkSlot]) -> [InkSlot] {
        (0..<4).map { $0 < inks.count ? inks[$0] : InkSlot(colorHex: 0xFFFFFF, mode: .absorb, weight: 0) }
    }

    /// Whether any slot holds a free colour (or the field carries colour).
    var hasFreeColour: Bool { carried || allocated.contains(true) }

    /// The presenter's general path is needed: a free colour scatters in slots 1 to 3 or absorbs in
    /// slot 4 (the palette path draws only absorbing inks there and a scattering one in slot 4).
    var needsGeneral: Bool {
        !fieldCarried && (0..<4).contains { slot in
            guard allocated[slot] else { return false }
            return slot < 3 ? Self.scatters(slotInks[slot]) : !Self.scatters(slotInks[slot])
        }
    }

    static func scatters(_ ink: InkSlot) -> Bool {
        if case .scatter = ink.mode { return true }
        return false
    }

    // MARK: Changes from the host

    /// New base inks (a material or palette change): every slot takes its base ink again.
    func setBaseInks(_ inks: [InkSlot]) {
        let four = Self.four(inks)
        guard four != slotInks else { return }
        baseInks = four
        slotInks = four
        allocated = [Bool](repeating: false, count: 4)
        forgetOthers()
        if let picked { pick(picked) }
    }

    /// The ink weight control (step D3) sets slot `slot`'s weight: the base ink's, the slot's when
    /// it holds the base ink, and the picked colour's (its ink lays with it from now on). Ink already
    /// in a carried liquid keeps the weight it was laid with; in slots a slot's weight is all its ink's.
    func setWeight(_ weight: Float, slot: Int) {
        guard (0..<4).contains(slot) else { return }
        baseInks[slot].weight = weight
        if !allocated[slot], !(carried && picked != nil && strokeSlot == slot) { slotInks[slot].weight = weight }
        guard picked != nil, let ink = pickedInk else { return }
        weightOverride = weight
        pickedInk?.weight = weight
        for index in 0..<4 where slotInks[index].colorHex == ink.colorHex && (allocated[index] || (carried && strokeSlot == index)) {
            slotInks[index].weight = weight
        }
    }

    /// A new material: each colour lays with its pigment's weight again.
    func clearWeightOverride() {
        weightOverride = nil
    }

    /// The liquid was cleared: no slot holds ink.
    func cleared() {
        forgetOthers()
        if carried {
            // Nothing is in the liquid: slots and carried colour read the empty field alike, so it
            // goes back to slots, and a free colour picked converts it again.
            carried = false
            slotInks = baseInks
            allocated = [Bool](repeating: false, count: 4)
            scatterInk = nil
            carriedSpread = 0
            resolved = false
        }
        colourTable = []
        scatterHoldsInk = false
        scatterSlots = nil
        scatterLastInk = [Int](repeating: -1, count: 4)
        pendingWiden = false
        pendingChannels = nil
        scatterOperations = []
        pendingConversion = nil
        holdsInk = [Bool](repeating: false, count: 4)
        lastInkStep = [Int](repeating: -1, count: 4)
        dropReadings()
        operations = []
        if picked != nil {
            resolved = false
            resolve(atStrokeStart: false)
        }
    }

    /// A state was put back (undo, redo, opening): any slot may hold ink, and readings from before
    /// are stale. No merge until the next pick.
    func restored(step: Int, carried wasCarried: Bool = false) {
        if wasCarried != carried {
            if wasCarried {
                // A carried state put back while in slots (after a clear): the field is carried.
                carried = true
                slotInks = baseInks
                allocated = [Bool](repeating: false, count: 4)
            } else {
                // A state from before the conversion: slots again, with the inks they held then; a
                // free colour still picked converts it again at the next resolve.
                carried = false
                slotInks = conversionInks ?? baseInks
                allocated = (0..<4).map { slotInks[$0] != baseInks[$0] }
                scatterInk = nil
                scatterSlots = nil
                carriedSpread = 0
            }
            pendingConversion = nil
            pendingChannels = nil
            pendingWiden = false
            if picked != nil { resolved = false }
        }
        holdsInk = [Bool](repeating: true, count: 4)
        lastInkStep = [Int](repeating: step, count: 4)
        scatterLastInk = [Int](repeating: step, count: 4)
        dropReadings()
        operations = []
        scatterOperations = []
        mayMergeWhileIdle = false
    }

    // MARK: State (step D3)

    /// Everything here a step carries on, for undo and files (the simulation's CPU state holds it):
    /// the mode, the slots' inks, the pick, the scatter field's ink and the colour table. The base
    /// inks and the weight control are the host's settings, not state.
    struct State {
        var carried: Bool
        var conversionInks: [InkSlot]?
        var scatterInk: InkSlot?
        var scatterHoldsInk: Bool
        var carriedSpread: Float
        var picked: PaintColour?
        var pickedInk: InkSlot?
        var resolved: Bool
        var strokeSlot: Int?
        var status: PaintColourStatus
        var slotInks: [InkSlot]
        var allocated: [Bool]
        var holdsInk: [Bool]
        var lastInkStep: [Int]
        var lastPicked: [Int]
        var pickCount: Int
        var colourTable: [TableEntry]
        /// The scatter field's four slots (step D2); nil with one.
        var scatterSlots: ScatterSlots?

        /// No free colour in any slot, never converted: the picture is drawn, and the state hashed,
        /// exactly as before step C5b (the state hash leaves this state out then).
        var isUnused: Bool { !carried && !allocated.contains(true) && conversionInks == nil && colourTable.isEmpty }
    }

    var state: State {
        State(carried: carried, conversionInks: conversionInks, scatterInk: scatterInk, scatterHoldsInk: scatterHoldsInk,
              carriedSpread: carriedSpread, picked: picked, pickedInk: pickedInk, resolved: resolved, strokeSlot: strokeSlot,
              status: status, slotInks: slotInks, allocated: allocated, holdsInk: holdsInk, lastInkStep: lastInkStep,
              lastPicked: lastPicked, pickCount: pickCount, colourTable: colourTable, scatterSlots: scatterSlots)
    }

    /// Puts `state` back (undo, redo, opening). Readings from before belong to another state; a
    /// colour still waiting for its slot or its conversion gets it at the next stroke's start, not
    /// while idle. The base inks and the weight control stay as the host has them now.
    func restore(_ state: State) {
        forgetOthers()
        carried = state.carried
        conversionInks = state.conversionInks
        scatterInk = state.scatterInk
        scatterHoldsInk = state.scatterHoldsInk
        carriedSpread = state.carriedSpread
        picked = state.picked
        pickedInk = state.pickedInk
        resolved = state.resolved
        strokeSlot = state.strokeSlot
        status = state.status
        slotInks = state.slotInks
        allocated = state.allocated
        holdsInk = state.holdsInk
        lastInkStep = state.lastInkStep
        lastPicked = state.lastPicked
        pickCount = state.pickCount
        colourTable = state.colourTable
        scatterSlots = state.scatterSlots
        // Unknown since when the restored slots' ink is measured: a reading from now on counts.
        scatterLastInk = [Int](repeating: currentStep, count: 4)
        pendingConversion = nil
        pendingChannels = nil
        pendingWiden = false
        scatterOperations = []
        operations = []
        dropReadings()
        mayMergeWhileIdle = false
        mayConvertWhileIdle = false
        // The host's weights now: slots holding a base ink take its weight, the picked colour the
        // control's.
        for slot in 0..<4 where !allocated[slot] && slotInks[slot].colorHex == baseInks[slot].colorHex {
            slotInks[slot].weight = baseInks[slot].weight
        }
        if let weightOverride, let ink = pickedInk {
            pickedInk?.weight = weightOverride
            for slot in 0..<4 where slotInks[slot].colorHex == ink.colorHex && (allocated[slot] || (carried && strokeSlot == slot)) {
                slotInks[slot].weight = weightOverride
            }
        }
    }

    /// The state in an artwork file (step D3): the carried and scatter fields' bytes are saved with
    /// the simulation's.
    struct FileState: Codable {
        var carried: Bool
        var conversionInks: [InkSlot]?
        var scatterInk: InkSlot?
        var scatterHoldsInk: Bool
        var carriedSpread: Float
        var picked: PaintColour?
        /// The picked colour's ink, with the weight it lays with.
        var pickedInk: InkSlot?
        var resolved: Bool
        var strokeSlot: Int?
        /// The live colour strokes lay while every slot is wet; nil: the picked one.
        var nearest: PaintColour?
        var slotInks: [InkSlot]
        var allocated: [Bool]
        var holdsInk: [Bool]
        var lastInkStep: [Int]
        var lastPicked: [Int]
        var pickCount: Int
        /// Every distinct colour laid, in order, with its absorption and weight.
        var colourTable: [TableEntry]
        /// The scatter field's four slots and their colours (step D2); absent with one slot.
        var scatterSlots: ScatterSlots?
    }

    /// `state` for a file; nil while it is unused and nothing is picked (the file is then as
    /// before step D3). Merges are encoded in the frame that makes them, so none waits.
    static func fileState(_ state: State) throws -> FileState? {
        guard !state.isUnused || state.picked != nil else { return nil }
        var nearest: PaintColour?
        if case let .nearestWhileWet(colour) = state.status { nearest = colour }
        return FileState(carried: state.carried, conversionInks: state.conversionInks, scatterInk: state.scatterInk,
                         scatterHoldsInk: state.scatterHoldsInk, carriedSpread: state.carriedSpread, picked: state.picked,
                         pickedInk: state.pickedInk, resolved: state.resolved, strokeSlot: state.strokeSlot, nearest: nearest, slotInks: state.slotInks,
                         allocated: state.allocated, holdsInk: state.holdsInk, lastInkStep: state.lastInkStep,
                         lastPicked: state.lastPicked, pickCount: state.pickCount, colourTable: state.colourTable,
                         scatterSlots: state.scatterSlots)
    }

    static func state(fromFile file: FileState) -> State {
        State(carried: file.carried, conversionInks: file.conversionInks, scatterInk: file.scatterInk,
              scatterHoldsInk: file.scatterHoldsInk, carriedSpread: file.carriedSpread, picked: file.picked,
              pickedInk: file.pickedInk ?? file.picked?.inkSlot(), resolved: file.resolved, strokeSlot: file.strokeSlot,
              status: file.nearest.map { .nearestWhileWet($0) } ?? .exact, slotInks: file.slotInks, allocated: file.allocated,
              holdsInk: file.holdsInk, lastInkStep: file.lastInkStep, lastPicked: file.lastPicked, pickCount: file.pickCount,
              colourTable: file.colourTable, scatterSlots: file.scatterSlots)
    }

    /// Ink was laid (`value`: per slot) for the advection of `step`.
    func inked(_ value: SIMD4<Float>, step: Int) {
        for slot in 0..<4 where value[slot] > 0 {
            reserved[slot] = nil
            if carried, !oil, Self.scatters(slotInks[slot]) {
                scatterHoldsInk = true
                let channel = ownerChannels[slot] ?? scatterChannel
                scatterSlots?.holds[channel] = true
                scatterLastInk[channel] = max(scatterLastInk[channel], step)
            }
            if carried, oil || !Self.scatters(slotInks[slot]) { addToTable(slotInks[slot]) }
            holdsInk[slot] = true
            lastInkStep[slot] = max(lastInkStep[slot], step)
        }
    }

    // MARK: Picking

    /// Picks `colour` (nil: none): a slot holding that colour, else an empty slot, else a merge
    /// (at a stroke's start or while idle), else the nearest live colour.
    func pick(_ colour: PaintColour?, resolveNow: Bool = true) {
        picked = colour
        guard let colour else {
            if carried { slotInks = baseInks }
            pickedInk = nil
            resolved = true
            strokeSlot = nil
            status = .exact
            mayMergeWhileIdle = false
            return
        }
        pickedInk = colour.inkSlot()
        if let weightOverride { pickedInk?.weight = weightOverride }
        resolved = false
        mayMergeWhileIdle = true
        mayConvertWhileIdle = true
        if resolveNow { resolve(atStrokeStart: false) }
    }

    // MARK: Step FX1: two hands at once

    /// Slots reserved for a colour another stroke owner lays (rules 1 and 2, as a first stroke
    /// takes one), with the ink and flag each had before; until ink is laid in one (it is then an
    /// ordinary slot) or the reservation is released. Never taken by the picked colour's rule 2
    /// nor merged away.
    private(set) var reserved: [Int: (ink: InkSlot, allocated: Bool)] = [:]
    /// In carried colour, the inks other stroke owners lay at the same time as the active one, by
    /// the slot index their splats carry (1 and 2: the active stroke's is 0, the scatter slot 3).
    /// Each maps to its own (K × a, w × a) in the one carried field, so inks still meet and mix.
    private(set) var ownerInks: [Int: InkSlot] = [:]
    /// The scatter slot an owner's light ink lays into (owner slot → scatter slot).
    private(set) var ownerChannels: [Int: Int] = [:]
    /// The slots owners lay in, in order (no more than two others draw with the active one).
    static let ownerSlots = [1, 2]

    /// A slot for `colour` while another colour is the active one, as a first stroke would take
    /// it: the slot holding it (rule 1), else an empty one that no stroke lays now (rule 2), held
    /// for it. Nil: carried colour (owners carry their own, `carry`), an absorbing colour no slot
    /// holds (its stroke converts the field, step D1), or every slot live: the fallback.
    func reserve(_ colour: PaintColour) -> Int? {
        guard !carried else { return nil }
        let ink = colour.inkSlot()
        if let same = slotInks.firstIndex(where: { $0.colorHex == ink.colorHex }) { return InkSlot.dropSlot(same, in: slotInks) }
        if carriesColour, oil || !Self.scatters(ink) { return nil }
        let peak = latestPeak()
        guard let empty = leastRecentlyPicked((0..<4).filter { isEmpty($0, peak: peak) && $0 != strokeSlot && reserved[$0] == nil })
        else { return nil }
        if holdsInk[empty] { reuseCount += 1 }
        reserved[empty] = (slotInks[empty], allocated[empty])
        slotInks[empty] = ink
        allocated[empty] = ink != baseInks[empty]
        pickCount += 1
        lastPicked[empty] = pickCount
        return InkSlot.dropSlot(empty, in: slotInks)
    }

    /// Reservations no ink was laid in give their slots back (the picked colour's own slot stays).
    func releaseReservations() {
        for (slot, before) in reserved where slot != strokeSlot {
            slotInks[slot] = before.ink
            allocated[slot] = before.allocated
        }
        reserved = [:]
    }

    /// In carried colour, owner slot `slot` lays `colour` with the active stroke: an absorbing
    /// colour exactly; a light one in the scatter slot holding it, or an empty one no stroke lays
    /// (one slot: only its own colour, or the field's first). Nil: the fallback.
    func carry(_ colour: PaintColour, owner slot: Int) -> Int? {
        guard carried, Self.ownerSlots.contains(slot) else { return nil }
        let ink = colour.inkSlot()
        if oil || !Self.scatters(ink) {
            ownerInks[slot] = ink
            slotInks[slot] = ink
            carriedSpread = max(carriedSpread, max(ink.spread, 0))
            return slot
        }
        let channel: Int?
        if let wide = scatterSlots {
            let peak = latestPeak()
            let taken = Set(ownerChannels.filter { $0.key != slot }.values).union([wide.channel])
            if let same = (0..<4).first(where: { wide.inks[$0]?.colorHex == ink.colorHex }) {
                channel = same
            } else if let empty = (0..<4).filter({ scatterEmpty($0, peak: peak) && !taken.contains($0) })
                .min(by: { (wide.lastPicked[$0], $0) < (wide.lastPicked[$1], $1) }) {
                pickCount += 1
                scatterSlots?.inks[empty] = ink
                scatterSlots?.lastPicked[empty] = pickCount
                channel = empty
            } else {
                channel = nil
            }
        } else if scatterInk?.colorHex == ink.colorHex {
            channel = 0
        } else if !scatterHoldsInk, strokeSlot == Self.carriedStrokeSlot {
            scatterInk = ink
            channel = 0
        } else {
            channel = nil
        }
        guard let channel else { return nil }
        ownerInks[slot] = ink
        ownerChannels[slot] = channel
        slotInks[slot] = ink
        return slot
    }

    /// The owners' inks are set again each frame: back to the base inks first.
    func clearOwners() {
        guard !ownerInks.isEmpty else { return }
        for slot in ownerInks.keys where slot != strokeSlot { slotInks[slot] = baseInks[slot] }
        ownerInks = [:]
        ownerChannels = [:]
    }

    /// For a stroke owner with no slot: the live slot nearest its colour, and that colour.
    func nearestSlot(for colour: PaintColour) -> (slot: Int, hex: UInt32) {
        let nearest = Self.nearest(to: colour.inkSlot(), among: Array(0..<4), in: slotInks) ?? 0
        return (InkSlot.dropSlot(nearest, in: slotInks), slotInks[nearest].colorHex & 0xFF_FFFF)
    }

    private func overlayOwners() {
        for (slot, ink) in ownerInks { slotInks[slot] = ink }
    }

    private func forgetOthers() {
        reserved = [:]
        ownerInks = [:]
        ownerChannels = [:]
    }

    /// Step HM2: the slot already holding `colour`'s ink (rule 1, read only), for a stroke that
    /// starts while another colour is the active one; nil in carried colour (one carried slot).
    func heldSlot(for colour: PaintColour) -> Int? {
        guard !carried else { return nil }
        let ink = colour.inkSlot()
        return slotInks.firstIndex { $0.colorHex == ink.colorHex }.map { InkSlot.dropSlot($0, in: slotInks) }
    }

    /// The next resolve converts the field to carried colour (step D3: the host takes the state
    /// before it as the "Carry Colour" undo step).
    /// Step D2: also when it widens the scatter field to four slots, or converts the field for a
    /// light colour no slot can take (both part of that pick's undo step).
    func wouldConvert(atStrokeStart: Bool) -> Bool {
        guard !resolved, carriesColour, let ink = pickedInk, atStrokeStart || mayConvertWhileIdle else { return false }
        if carried {
            return !oil && Self.scatters(ink) && scatterSlots == nil && wouldWiden(ink, peak: latestPeak())
        }
        if slotInks.contains(where: { $0.colorHex == ink.colorHex }) { return false }
        if oil || !Self.scatters(ink) { return true }
        return lightConverts(peak: latestPeak())
    }

    /// The one-slot scatter field must widen for light colour `ink`: its slot holds another colour.
    private func wouldWiden(_ ink: InkSlot, peak: (peak: SIMD4<Float>, step: Int)?) -> Bool {
        guard let held = scatterInk, scatterHoldsInk, held.colorHex != ink.colorHex else { return false }
        return !scatterEmpty(0, peak: peak)
    }

    /// In slots, a light colour no slot holds and no slot is free for converts the field (step D2):
    /// the scatter field then takes it in a slot of its own.
    private func lightConverts(peak: (peak: SIMD4<Float>, step: Int)?) -> Bool {
        !oil && carriesColour && !(0..<4).contains { isEmpty($0, peak: peak) }
    }

    private func scatterEmpty(_ channel: Int, peak: (peak: SIMD4<Float>, step: Int)?) -> Bool {
        if !scatterChannelHolds[channel] { return true }
        guard let peak, peak.step >= scatterLastInk[channel] else { return false }
        return peak.peak[channel] < Self.emptyDensity
    }

    /// Applies the pick rule again (at a stroke's start, or while idle after a pick): rules 1 and
    /// 2, then rule 3 (merge), else the fallback.
    func resolve(atStrokeStart: Bool) {
        guard !resolved, let ink = pickedInk else { return }
        if carried {
            resolveCarried(ink, atStrokeStart: atStrokeStart)
            return
        }
        // 1. A slot holding that colour (a scattering ink repeated from slot 4 lays into slot 4).
        if let same = slotInks.firstIndex(where: { $0.colorHex == ink.colorHex }) {
            use(InkSlot.dropSlot(same, in: slotInks))
            return
        }
        // Step D1: an absorbing colour no slot holds converts the field to carried colour (after an
        // undo or an opening, at the next stroke's start: step D3).
        if carriesColour, oil || !Self.scatters(ink) {
            guard atStrokeStart || mayConvertWhileIdle else { return }
            convert()
            resolveCarried(ink, atStrokeStart: atStrokeStart)
            return
        }
        let peak = latestPeak()
        // 2. An empty slot: never inked since the clear, or its ink faded below `emptyDensity`.
        if let empty = leastRecentlyPicked((0..<4).filter { isEmpty($0, peak: peak) && reserved[$0] == nil }) {
            if holdsInk[empty] { reuseCount += 1 }
            assign(ink, to: empty)
            return
        }
        // Step D2: a light colour with no slot free converts the field; the scatter field takes it.
        if lightConverts(peak: peak) {
            guard atStrokeStart || mayConvertWhileIdle else { return }
            convert()
            resolveCarried(ink, atStrokeStart: atStrokeStart)
            return
        }
        // 3. A merge, never mid-stroke.
        if atStrokeStart || mayMergeWhileIdle, let peak, let merge = mergeable(peak: peak) {
            operations.append(merge)
            mergeCount += 1
            // The merged-into slot's largest density is no longer known.
            lastInkStep[merge.into] = currentStep
            holdsInk[merge.from] = false
            assign(ink, to: merge.from)
            return
        }
        // 4. The fallback: the live colour nearest in OKLab; ink in the liquid is never recoloured.
        let nearest = Self.nearest(to: ink, among: Array(0..<4), in: slotInks) ?? 0
        let slot = InkSlot.dropSlot(nearest, in: slotInks)
        if strokeSlot != slot || status == .exact { fallbackCount += 1 }
        strokeSlot = slot
        status = .nearestWhileWet(PaintColour(hex: slotInks[nearest].colorHex & 0xFF_FFFF,
                                              materialID: picked?.materialID ?? ""))
    }

    /// Converts to carried colour: the slots' inks now are the ones the conversion pass reads.
    private func convert() {
        forgetOthers()
        conversionInks = slotInks
        pendingConversion = slotInks
        carried = true
        // The scatter field takes the first scattering slot that holds ink (the palette's slot 4
        // for every library material), else the first scattering slot.
        let scattering = oil ? [] : (0..<4).filter { Self.scatters(slotInks[$0]) }
        let source = scattering.first { holdsInk[$0] } ?? scattering.first
        scatterInk = source.map { slotInks[$0] }
        scatterHoldsInk = scattering.contains { holdsInk[$0] }
        scatterSlots = nil
        pendingChannels = nil
        scatterLastInk = [Int](repeating: -1, count: 4)
        // Step D2: two or more light colours in the liquid: each its own scatter slot (one colour
        // in several slots, as milk in tea's, is one scatter slot).
        var colours: [InkSlot] = []
        for slot in scattering where holdsInk[slot] && !colours.contains(where: { $0.colorHex == slotInks[slot].colorHex }) {
            colours.append(slotInks[slot])
        }
        if colours.count > 1 {
            var channels = [SIMD4<Float>](repeating: .zero, count: 4)
            for slot in scattering where holdsInk[slot] {
                if let c = colours.firstIndex(where: { $0.colorHex == slotInks[slot].colorHex }) { channels[c][slot] = 1 }
            }
            pendingChannels = channels
            scatterSlots = ScatterSlots(inks: (0..<4).map { $0 < colours.count ? colours[$0] : nil },
                                        holds: (0..<4).map { $0 < colours.count }, lastPicked: [Int](repeating: 0, count: 4),
                                        channel: 0)
            scatterInk = colours[0]
        }
        if scatterHoldsInk { scatterLastInk = [Int](repeating: currentStep, count: 4) }
        dropReadings()
        carriedSpread = slotInks.filter { oil || !Self.scatters($0) }.map { max($0.spread, 0) }.max() ?? 0
        // The colour table starts with the absorbing colours the slots hold.
        colourTable = []
        for slot in 0..<4 where holdsInk[slot] && (oil || !Self.scatters(slotInks[slot])) { addToTable(slotInks[slot]) }
        slotInks = baseInks
        allocated = [Bool](repeating: false, count: 4)
    }

    /// A pick in carried mode: an absorbing colour is always exact; a light (scattering) one goes
    /// through C5b's rules on the scatter field's slots (step D2): the slot holding that colour, an
    /// empty slot, a merge (at a stroke's start or while idle), else the nearest light colour. The
    /// one-slot field widens to four for a second light colour.
    private func resolveCarried(_ ink: InkSlot, atStrokeStart: Bool = false) {
        if oil || !Self.scatters(ink) {
            let slot = Self.carriedStrokeSlot
            slotInks = baseInks
            overlayOwners()
            slotInks[slot] = ink
            carriedSpread = max(carriedSpread, max(ink.spread, 0))
            pickCount += 1
            strokeSlot = slot
            resolved = true
            status = .exact
            return
        }
        let slot = baseInks.lastIndex(where: Self.scatters) ?? 3
        slotInks = baseInks
        overlayOwners()
        let peak = latestPeak()
        guard var wide = scatterSlots else {
            // One slot: free, or holding that colour.
            if scatterInk == nil || !wouldWiden(ink, peak: peak) {
                scatterInk = ink
                layScatter(ink, channel: 0, slot: slot)
                return
            }
            // A second light colour: the field widens to four slots (once per pick's undo step).
            if atStrokeStart || mayConvertWhileIdle {
                scatterSlots = ScatterSlots(inks: [scatterInk, ink, nil, nil], holds: [scatterHoldsInk, false, false, false],
                                            lastPicked: [pickCount, 0, 0, 0], channel: 1)
                pendingWiden = true
                dropReadings()
                layScatter(ink, channel: 1, slot: slot)
                return
            }
            fallBack(to: 0, slot: slot)
            return
        }
        // 1. The slot holding that colour.
        if let same = (0..<4).first(where: { wide.inks[$0]?.colorHex == ink.colorHex }) {
            layScatter(ink, channel: same, slot: slot)
            return
        }
        // 2. An empty slot (step FX1: not one another stroke owner lays now).
        let owned = Set(ownerChannels.values)
        let empty = (0..<4).filter { scatterEmpty($0, peak: peak) && !owned.contains($0) }
        if let channel = empty.min(by: { (wide.lastPicked[$0], $0) < (wide.lastPicked[$1], $1) }) {
            if wide.holds[channel] { reuseCount += 1 }
            layScatter(ink, channel: channel, slot: slot)
            return
        }
        // 3. A merge, never mid-stroke.
        if atStrokeStart || mayMergeWhileIdle, let peak, let merge = scatterMergeable(peak: peak, slots: wide) {
            scatterOperations.append(merge)
            mergeCount += 1
            scatterLastInk[merge.into] = currentStep
            wide.holds[merge.from] = false
            scatterSlots = wide
            layScatter(ink, channel: merge.from, slot: slot)
            return
        }
        // 4. The fallback: the light colour nearest in OKLab; no slot is recoloured.
        let live = (0..<4).filter { wide.inks[$0] != nil }
        let lab = OKLab.lab(fromSRGBHex: ink.colorHex & 0xFF_FFFF)
        let nearest = live.min { a, b in
            (simd_length_squared(OKLab.lab(fromSRGBHex: wide.inks[a]!.colorHex & 0xFF_FFFF) - lab), a)
                < (simd_length_squared(OKLab.lab(fromSRGBHex: wide.inks[b]!.colorHex & 0xFF_FFFF) - lab), b)
        } ?? 0
        fallBack(to: nearest, slot: slot)
    }

    /// Strokes lay `ink` in scatter slot `channel` (ink slot `slot` carries it to the splat).
    private func layScatter(_ ink: InkSlot, channel: Int, slot: Int) {
        pickCount += 1
        if scatterSlots != nil {
            scatterSlots?.inks[channel] = ink
            scatterSlots?.lastPicked[channel] = pickCount
            scatterSlots?.channel = channel
            if channel == 0 { scatterInk = ink }
        }
        slotInks[slot] = ink
        strokeSlot = slot
        resolved = true
        status = .exact
    }

    /// Strokes lay scatter slot `channel`'s own colour while the picked one waits (re-checked at
    /// each stroke's start).
    private func fallBack(to channel: Int, slot: Int) {
        let held = scatterChannelInks[channel] ?? scatterInk ?? pickedInk!
        slotInks[slot] = held
        scatterSlots?.channel = channel
        if strokeSlot != slot || status == .exact { fallbackCount += 1 }
        strokeSlot = slot
        status = .nearestWhileWet(PaintColour(hex: held.colorHex & 0xFF_FFFF, materialID: picked?.materialID ?? ""))
    }

    /// The scatter slot merge that changes the picture least within `mergeBound` (docs/16 section 3:
    /// scatter colour × strength), into the live slot nearest in OKLab.
    private func scatterMergeable(peak: (peak: SIMD4<Float>, step: Int), slots wide: ScatterSlots) -> Merge? {
        var best: (merge: Merge, change: Float)?
        let live = (0..<4).filter { wide.holds[$0] && wide.inks[$0] != nil }
        let inks = live.reduce(into: [InkSlot](repeating: InkSlot.milk, count: 4)) { $0[$1] = wide.inks[$1]! }
        for from in live where peak.step >= scatterLastInk[from] {
            guard let into = Self.nearest(to: inks[from], among: live.filter { $0 != from }, in: inks) else { continue }
            let change = peak.peak[from] * Self.difference(inks[from], inks[into])
            guard change <= Self.mergeBound else { continue }
            if best == nil || change < best!.change
                || (change == best!.change && wide.lastPicked[from] < wide.lastPicked[best!.merge.from]) {
                best = (Merge(from: from, into: into), change)
            }
        }
        return best?.merge
    }

    /// Separations of carried colour (step D3, docs/16 section 6.8): the table colour a cell of
    /// absorbance `a` (rgb, ΣKa) goes to whole, and its amount there. Each entry i redraws the cell
    /// as exp(−tᵢKᵢ), tᵢ = a·Kᵢ/|Kᵢ|² (the amount of it nearest the cell's absorbance); the cell takes
    /// the entry whose redrawn colour is nearest its own, exp(−a), in OKLab. Nil where it holds none.
    static func dominant(_ a: SIMD3<Float>, in table: [TableEntry]) -> (index: Int, amount: Float)? {
        guard simd_reduce_max(a) > Self.emptyDensity, !table.isEmpty else { return nil }
        func transmitted(_ absorbance: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3(Foundation.exp(-absorbance.x), Foundation.exp(-absorbance.y), Foundation.exp(-absorbance.z))
        }
        let target = OKLab.lab(fromLinearDisplayP3: transmitted(a))
        var best: (index: Int, amount: Float, distance: Float)?
        for (index, entry) in table.enumerated() {
            let k = entry.absorption
            let length = simd_length_squared(k)
            guard length > 1e-8 else { continue }
            let amount = max(simd_dot(a, k) / length, 0)
            let distance = simd_distance_squared(OKLab.lab(fromLinearDisplayP3: transmitted(amount * k)), target)
            if best == nil || distance < best!.distance { best = (index, amount, distance) }
        }
        return best.map { ($0.index, $0.amount) }
    }

    private func addToTable(_ ink: InkSlot) {
        let hex = ink.colorHex & 0xFF_FFFF
        guard !colourTable.contains(where: { $0.hex == hex }) else { return }
        colourTable.append(oil ? TableEntry(oil: ink) : TableEntry(ink))
    }

    /// The ink field holds carried values now: converted, and the conversion encoded.
    var fieldCarried: Bool { carried && pendingConversion == nil }

    /// A conversion or merges wait to be encoded.
    var hasPendingWork: Bool { pendingConversion != nil || !operations.isEmpty || pendingWiden || !scatterOperations.isEmpty }

    /// The conversion waiting to be encoded, if any: the slots' inks it converts.
    func takeConversion() -> [InkSlot]? {
        defer { pendingConversion = nil }
        return pendingConversion
    }

    /// The conversion's scatter slots (step D2): per slot, the ink slots it takes; nil: one slot.
    func takeConversionChannels() -> [SIMD4<Float>]? {
        defer { pendingChannels = nil }
        return pendingChannels
    }

    /// The scatter field is to widen to four slots (step D2).
    func takeWiden() -> Bool {
        defer { pendingWiden = false }
        return pendingWiden
    }

    /// The scatter slot merges to encode (step D2).
    func takeScatterOperations() -> [Merge] {
        defer { scatterOperations = [] }
        return scatterOperations
    }

    /// The encoded merges are taken.
    func takeOperations() -> [Merge] {
        defer { operations = [] }
        return operations
    }

    private func isEmpty(_ slot: Int, peak: (peak: SIMD4<Float>, step: Int)?) -> Bool {
        if !holdsInk[slot] { return true }
        guard let peak, peak.step >= lastInkStep[slot] else { return false }
        return peak.peak[slot] < Self.emptyDensity
    }

    /// The merge that changes the picture least, if any is within `mergeBound`: a slot whose ink
    /// is measured since it was last laid, into the live slot of its kind nearest it in OKLab.
    private func mergeable(peak: (peak: SIMD4<Float>, step: Int)) -> Merge? {
        var best: (merge: Merge, change: Float)?
        for from in 0..<4 where holdsInk[from] && peak.step >= lastInkStep[from] && reserved[from] == nil
            && ownerInks[from] == nil {
            let kind = Self.scatters(slotInks[from])
            let others = (0..<4).filter { $0 != from && holdsInk[$0] && Self.scatters(slotInks[$0]) == kind }
            guard let into = Self.nearest(to: slotInks[from], among: others, in: slotInks) else { continue }
            let change = peak.peak[from] * Self.difference(slotInks[from], slotInks[into])
            guard change <= Self.mergeBound else { continue }
            if best == nil || change < best!.change
                || (change == best!.change && lastPicked[from] < lastPicked[best!.merge.from]) {
                best = (Merge(from: from, into: into), change)
            }
        }
        return best?.merge
    }

    /// Per unit of density, the most a channel changes when ink `a` is shown as ink `b`: their
    /// absorbance, or their scatter colour × strength.
    static func difference(_ a: InkSlot, _ b: InkSlot) -> Float {
        if scatters(a) {
            let sa = InkPresenter.scatter(a), sb = InkPresenter.scatter(b)
            let ca = SIMD3(sa.x, sa.y, sa.z) * sa.w, cb = SIMD3(sb.x, sb.y, sb.z) * sb.w
            return simd_reduce_max(simd_abs(ca - cb))
        }
        let ka = InkPresenter.absorption(a), kb = InkPresenter.absorption(b)
        return simd_reduce_max(simd_abs(SIMD3(ka.x, ka.y, ka.z) - SIMD3(kb.x, kb.y, kb.z)))
    }

    private static func nearest(to ink: InkSlot, among slots: [Int], in inks: [InkSlot]) -> Int? {
        let lab = OKLab.lab(fromSRGBHex: ink.colorHex & 0xFF_FFFF)
        return slots.min { a, b in
            (simd_length_squared(OKLab.lab(fromSRGBHex: inks[a].colorHex & 0xFF_FFFF) - lab), a)
                < (simd_length_squared(OKLab.lab(fromSRGBHex: inks[b].colorHex & 0xFF_FFFF) - lab), b)
        }
    }

    private func leastRecentlyPicked(_ slots: [Int]) -> Int? {
        slots.min { (lastPicked[$0], $0) < (lastPicked[$1], $1) }
    }

    private func use(_ slot: Int) {
        pickCount += 1
        lastPicked[slot] = pickCount
        strokeSlot = slot
        resolved = true
        status = .exact
    }

    private func assign(_ ink: InkSlot, to slot: Int) {
        slotInks[slot] = ink
        allocated[slot] = ink != baseInks[slot]
        use(slot)
    }

    // MARK: Readings

    /// The buffer this step's largest densities go into (reduceInkBalance's buffer 5).
    func peakBuffer(step: Int, commandBuffer: any MTLCommandBuffer) -> (any MTLBuffer)? {
        collect()
        let buffer = spare.popLast() ?? device.makeBuffer(length: MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
        guard let buffer else { return nil }
        buffer.label = "Ink Peak"
        readings.append(PeakReading(buffer: buffer, step: step, commandBuffer: commandBuffer))
        // At most a few frames in flight; older pending ones are dropped (the command buffer keeps
        // its buffer alive).
        if readings.count > 8 { readings.removeFirst(readings.count - 8) }
        return buffer
    }

    /// The latest completed reading, its buffer and every older one given back.
    private func collect() {
        guard let index = readings.lastIndex(where: { $0.result != nil }), let peak = readings[index].result else { return }
        latest = (peak, readings[index].step)
        spare.append(contentsOf: readings[...index].map(\.buffer))
        readings.removeFirst(index + 1)
        if spare.count > 4 { spare.removeFirst(spare.count - 4) }
    }

    private func latestPeak() -> (peak: SIMD4<Float>, step: Int)? {
        collect()
        return latest
    }

    private func dropReadings() {
        readings = []
        latest = nil
    }

    /// The latest largest density per slot and its step (tests).
    var latestReading: (peak: SIMD4<Float>, step: Int)? { latestPeak() }
}

/// The state hash dumps this state: the scatter field's four slots appear only once there are four
/// (step D2), so a state with one scatter slot hashes exactly as before.
extension LiquidSlotAllocator.State: CustomReflectable {
    var customMirror: Mirror {
        var children: [(label: String?, value: Any)] = [
            ("carried", carried), ("conversionInks", conversionInks as Any), ("scatterInk", scatterInk as Any),
            ("scatterHoldsInk", scatterHoldsInk), ("carriedSpread", carriedSpread), ("picked", picked as Any),
            ("pickedInk", pickedInk as Any), ("resolved", resolved), ("strokeSlot", strokeSlot as Any), ("status", status),
            ("slotInks", slotInks), ("allocated", allocated), ("holdsInk", holdsInk), ("lastInkStep", lastInkStep),
            ("lastPicked", lastPicked), ("pickCount", pickCount), ("colourTable", colourTable),
        ]
        if let scatterSlots { children.append(("scatterSlots", scatterSlots)) }
        return Mirror(self, children: children, displayStyle: .struct)
    }
}
