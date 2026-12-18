import Foundation
import simd
import Testing
@testable import PendaEngine

/// Step C5b: free colour in water, honey, ink in water and milk in tea (docs/16 section 3, option
/// B). A picked colour takes a slot holding it, else a slot whose ink has faded, else a slot merged
/// invisibly into its nearest live colour; with none, drops lay the nearest live colour.
@Suite("LiquidColourTests", .serialized, .gpuHeavy)
struct LiquidColourTests {
    static func session(_ definition: MaterialDefinition) throws -> OffscreenSession {
        let session = try OffscreenSession(definition: definition)
        // C5b's slot rules (step D1 converts to carried colour instead; D2 reuses them for scatter).
        session.liquidSlots?.carriesColour = false
        try session.run(until: 0.1)
        return session
    }

    /// A dropper held at `point` for `seconds`, then `settle` seconds.
    static func drop(_ session: OffscreenSession, id: UInt64, at point: SIMD2<Float>, seconds: Double = 0.25,
                     settle: Double = 0.3) throws {
        UndoTests.gesture(session, id: id, tool: .dropper, from: point, to: point, seconds: seconds)
        try session.run(until: session.time + seconds + settle)
    }

    static func pick(_ session: OffscreenSession, _ hex: UInt32, _ definition: MaterialDefinition) {
        session.setPaintColour(PaintColour(hex: hex, materialID: definition.id))
    }

    static func slots(_ session: OffscreenSession) throws -> LiquidSlotAllocator {
        try #require(session.liquidSlots)
    }

    /// The light with nothing but the picture's own maths: no shading, shadow, glow or grain.
    static func flatLight(_ session: OffscreenSession) -> LightParams {
        var light = session.material.light
        light.shading = 0
        light.selfShadow = 0
        light.edgeGlow = 0
        light.grain = 0
        return light
    }

    /// sRGB encoding (0...255, unrounded) of a linear value.
    static func encoded(_ linear: Float) -> Float {
        let x = max(linear, 0)
        return 255 * (x <= 0.003_130_8 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055)
    }

    /// The picture, three encoded channels per pixel.
    static func picture(_ session: OffscreenSession, width: Int, height: Int) throws -> [Float] {
        let pixels = try session.render(width: width, height: height, light: flatLight(session))
        return (0..<(width * height)).flatMap { p in
            (0..<3).map { encoded(Float(Float16(bitPattern: pixels[p * 4 + $0]))) }
        }
    }

    static func nearestLive(_ hex: UInt32, in inks: [InkSlot]) -> Int {
        let lab = OKLab.lab(fromSRGBHex: hex)
        return (0..<4).min { a, b in
            (simd_length_squared(OKLab.lab(fromSRGBHex: inks[a].colorHex) - lab), a)
                < (simd_length_squared(OKLab.lab(fromSRGBHex: inks[b].colorHex) - lab), b)
        } ?? 0
    }

    // MARK: - Bit-identical

    /// Drops laid by slot and with each default ink's own colour picked give the same state.
    @Test(arguments: [MaterialDefinition.water, .honey, .milkInTea])
    func ownColoursAreBitIdentical(_ definition: MaterialDefinition) throws {
        for (slot, ink) in definition.inks.enumerated() where definition.inks.firstIndex(of: ink) == slot {
            func play(picking: Bool) throws -> String {
                let session = try Self.session(definition)
                session.inkSlot = slot
                if picking { Self.pick(session, ink.colorHex, definition) }
                try Self.drop(session, id: 1, at: SIMD2(1500, 700))
                try Self.drop(session, id: 2, at: SIMD2(2300, 900))
                if picking {
                    #expect(session.paintColourStatus == .exact)
                    #expect(try Self.slots(session).hasFreeColour == false)
                }
                return try session.stateHash()
            }
            let bySlot = try play(picking: false), byColour = try play(picking: true)
            print("C5B-IDENTITY \(definition.id) slot \(slot): \(bySlot.prefix(16)) \(byColour.prefix(16))")
            #expect(bySlot == byColour, "\(definition.id) slot \(slot)")
        }
    }

    // MARK: - Allocator

    /// Four new colours fill the four slots in turn; a colour already in a slot reuses it.
    @Test func coloursFillSlotsInOrder() throws {
        let definition = MaterialDefinition.water
        let session = try Self.session(definition)
        let colours: [UInt32] = [0x2E9E5B, 0x5B2A86, 0xD98A2B, 0x14325E]
        for (index, hex) in colours.enumerated() {
            Self.pick(session, hex, definition)
            let slots = try Self.slots(session)
            #expect(slots.strokeSlot == index && slots.slotInks[index].colorHex == hex)
            #expect(session.paintColourStatus == .exact)
            try Self.drop(session, id: UInt64(index + 1), at: SIMD2(700 + Float(index) * 800, 900))
        }
        #expect(session.inks.map(\.colorHex) == colours)
        Self.pick(session, 0x5B2A86, definition)
        #expect(try Self.slots(session).strokeSlot == 1)
        #expect(session.paintColourStatus == .exact)
        #expect(session.liquidColourCounts?.merges == 0)
    }

    /// A slot whose ink has faded below 1e-4 is taken by a new colour. The pick alone changes the
    /// picture by far less than a step while a trace is left (the trace takes the new colour), and
    /// not at all once the ink is gone.
    @Test func fadedSlotIsReused() throws {
        let definition = MaterialDefinition.water
        /// Water with three dense drops and a faint one in slot 3, fading (the app's Water never
        /// fades: here its ink fade parameter is raised), run until slot 3's largest density is below
        /// 1e-4. Gone: slot 3's ink fades right out (a dithered fade has a long tail) before the
        /// other drops are laid.
        func faded(toZero: Bool) throws -> (session: OffscreenSession, peak: SIMD4<Float>) {
            let session = try Self.session(definition)
            let own = session.material
            func fade(_ rate: Float) {
                var material = own
                material.inkFade = rate
                session.setMaterial(material)
            }
            if toZero {
                try session.placeInk(at: SIMD2(1300, 1500), radius: 0.03, slot: 2, density: 0.02)
                fade(100)
                try session.run(until: session.time + 1)
                fade(own.inkFade)
            }
            for (index, slot) in [0, 1, 3].enumerated() {
                session.inkSlot = slot
                try Self.drop(session, id: UInt64(index + 1), at: SIMD2(700 + Float(index) * 1200, 800))
            }
            var reading: SIMD4<Float> = .zero
            if toZero {
                try session.flush()
                reading = try #require(Self.slots(session).latestReading).peak
            } else {
                try session.placeInk(at: SIMD2(1300, 1500), radius: 0.03, slot: 2, density: 0.02)
                fade(2)
                for _ in 0..<80 {
                    try session.run(until: session.time + 0.25)
                    try session.flush()
                    reading = try #require(Self.slots(session).latestReading).peak
                    if reading[2] < LiquidSlotAllocator.emptyDensity { break }
                }
            }
            print("C5B-FADED \(toZero ? "gone" : "trace") peaks \(reading) at \(session.time) s")
            return (session, reading)
        }
        for toZero in [false, true] {
            let (session, peak) = try faded(toZero: toZero)
            #expect(toZero ? peak[2] == 0 : peak[2] < LiquidSlotAllocator.emptyDensity)
            #expect(peak[0] >= LiquidSlotAllocator.emptyDensity && peak[1] >= LiquidSlotAllocator.emptyDensity
                    && peak[3] >= LiquidSlotAllocator.emptyDensity)
            let before = try session.render(width: 1280, height: 720)
            let beforeSteps = try Self.picture(session, width: 1280, height: 720)
            Self.pick(session, 0x2E9E5B, definition)
            let slots = try Self.slots(session)
            #expect(slots.strokeSlot == 2 && slots.slotInks[2].colorHex == 0x2E9E5B)
            #expect(session.liquidColourCounts?.merges == 0)
            let after = try session.render(width: 1280, height: 720)
            let worst = zip(beforeSteps, try Self.picture(session, width: 1280, height: 720)).map { abs($0 - $1) }.max() ?? 0
            print("C5B-FADED \(toZero ? "gone" : "trace"): pick changed the picture by \(worst) sRGB steps")
            if toZero {
                #expect(before == after)
            } else {
                #expect(worst <= 0.1)
            }
        }
    }

    /// A merge happens only within its bound: the picture moves by at most 1.1 sRGB steps and the
    /// total of ink stays, to float16 rounding.
    @Test func mergeStaysWithinItsBound() throws {
        let definition = MaterialDefinition.water
        let session = try Self.session(definition)
        // Slot 2 holds a faint near twin of slot 1's colour: mergeable.
        let colours: [UInt32] = [0x3050AA, 0x3151AB, 0xE8B62A, 0xB8263A]
        for (index, hex) in colours.enumerated() {
            Self.pick(session, hex, definition)
            let point = SIMD2<Float>(700 + Float(index) * 800, 900)
            if index == 1 {
                try session.placeInk(at: point, radius: 0.04, slot: try #require(Self.slots(session).strokeSlot), density: 0.05)
            } else {
                try Self.drop(session, id: UInt64(index + 1), at: point)
            }
        }
        try session.run(until: session.time + 0.5)
        try session.flush()
        let peak = try #require(Self.slots(session).latestReading).peak
        let change = peak[1] * LiquidSlotAllocator.difference(session.inks[1], session.inks[0])
        print("C5B-MERGE peaks \(peak), slot 2's change per merge \(change)")
        let (width, height) = (1280, 720)
        let before = try Self.picture(session, width: width, height: height)
        let totalBefore = try session.inkTotal().density.reduce(0.0) { $0 + Double($1) }
        Self.pick(session, 0x2E9E5B, definition)
        let slots = try Self.slots(session)
        #expect(session.liquidColourCounts?.merges == 1)
        #expect(slots.strokeSlot == 1 && slots.slotInks[1].colorHex == 0x2E9E5B)
        #expect(session.paintColourStatus == .exact)
        let after = try Self.picture(session, width: width, height: height)
        let worst = zip(before, after).map { abs($0 - $1) }.max() ?? 0
        let fields = try session.inkTotal()
        let totalAfter = fields.density.reduce(0.0) { $0 + Double($1) }
        // Each merged texel's sum is rounded once to half: at most 2^-11 of it.
        let rounding = totalBefore * pow(2, -11)
        print("C5B-MERGE worst \(worst) sRGB steps; total \(totalBefore) -> \(totalAfter) (rounding bound \(rounding))")
        #expect(worst <= 1.1)
        #expect(abs(totalAfter - totalBefore) <= rounding)
        let merged = try session.inkField(slot: 1).density.max() ?? 1
        #expect(merged == 0)
    }

    /// Honey with four colours live: a fifth paints with the nearest one, and ink already in the
    /// honey is never recoloured.
    @Test func fallbackNeverRecolours() throws {
        let definition = MaterialDefinition.honey
        let colours: [UInt32] = [0x3050AA, 0xB8263A, 0xE8B62A, 0xF1EEE6]
        let corners: [SIMD2<Float>] = [SIMD2(500, 400), SIMD2(3340, 400), SIMD2(500, 1760), SIMD2(3340, 1760)]
        func prepared() throws -> OffscreenSession {
            let session = try Self.session(definition)
            for (index, hex) in colours.enumerated() {
                Self.pick(session, hex, definition)
                try Self.drop(session, id: UInt64(index + 1), at: corners[index], seconds: 0.4)
            }
            Self.pick(session, 0x2E9E5B, definition)
            return session
        }
        let session = try prepared(), control = try prepared()
        let inks = session.inks
        let nearest = Self.nearestLive(0x2E9E5B, in: inks)
        #expect(session.paintColourStatus == .nearestWhileWet(PaintColour(hex: inks[nearest].colorHex, materialID: definition.id)))
        #expect(try Self.slots(session).strokeSlot == InkSlot.dropSlot(nearest, in: inks))
        #expect(session.liquidColourCounts?.merges == 0)
        try Self.drop(session, id: 9, at: SIMD2(1920, 1080), seconds: 0.4)
        // The same drop laid by slot, with no colour picked: the fallback is exactly a drop of the
        // nearest live colour, so no other ink is touched or recoloured.
        control.setPaintColour(PaintColour(hex: inks[nearest].colorHex, materialID: definition.id))
        #expect(control.paintColourStatus == .exact)
        try Self.drop(control, id: 9, at: SIMD2(1920, 1080), seconds: 0.4)
        #expect(session.inks == inks && control.inks == inks)
        // Every GPU resource alike (the CPU state differs only in the colour state, step D3: the
        // pick, a free colour falling back, against the nearest colour picked).
        #expect(try session.stateParts().resources == control.stateParts().resources)
        // The new ink went into that slot only: the other slots' totals are as before the drop
        // moved them (advection keeps each slot's total).
        let slot = InkSlot.dropSlot(nearest, in: inks)
        let totals = try (0..<4).map { try session.inkField(slot: $0).density.reduce(0.0) { $0 + Double($1) } }
        print("C5B-FALLBACK nearest slot \(slot), totals \(totals)")
        #expect(totals[slot] > 1)
    }

    /// Milk in tea: milk is in all four slots, so three new colours take three slots without
    /// merging; a fourth follows the rule.
    @Test func milkInTeaHasThreeFreeSlots() throws {
        let definition = MaterialDefinition.milkInTea
        let session = try Self.session(definition)
        #expect(definition.inks.allSatisfy { $0 == InkSlot.milk })
        try Self.drop(session, id: 1, at: SIMD2(1920, 600))
        let colours: [UInt32] = [0x7A3B1A, 0xCC8F0E, 0x6E8B2A]
        for (index, hex) in colours.enumerated() {
            Self.pick(session, hex, definition)
            #expect(try Self.slots(session).strokeSlot == index)
            #expect(session.paintColourStatus == .exact)
            try Self.drop(session, id: UInt64(index + 2), at: SIMD2(800 + Float(index) * 1100, 1200))
        }
        #expect(session.liquidColourCounts?.merges == 0)
        let inks = session.inks
        #expect(Array(inks.prefix(3).map(\.colorHex)) == colours && inks[3] == InkSlot.milk)
        try session.flush()
        let peak = try #require(Self.slots(session).latestReading).peak
        Self.pick(session, 0x4A2A18, definition)
        // Every slot holds ink well above the merge bound: the nearest live colour paints.
        print("C5B-MILK peaks \(peak) status \(session.paintColourStatus)")
        let nearest = Self.nearestLive(0x4A2A18, in: inks)
        #expect(session.paintColourStatus == .nearestWhileWet(PaintColour(hex: inks[nearest].colorHex, materialID: definition.id)))
        #expect(session.liquidColourCounts?.merges == 0)
    }

    // MARK: - General path

    /// A scattering free colour in slot 1 and an absorbing one in slot 4 draw as the presenter's
    /// maths says: Beer-Lambert over the background, then the blend toward the scatter colour.
    @Test func generalPathDrawsEverySlotsOwnInk() throws {
        let definition = MaterialDefinition.water
        let session = try Self.session(definition)
        let colours: [UInt32] = [InkSlot.milk.colorHex, 0x2E9E5B, 0x5B2A86, 0xB8263A]
        for hex in colours { Self.pick(session, hex, definition) }
        let slots = try Self.slots(session)
        #expect(session.inks.map(\.colorHex) == colours)
        #expect(slots.needsGeneral)
        let fields = try session.inkField(slot: 0)
        let (width, height) = (fields.width, fields.height)
        let background = try Self.picture(session, width: width, height: height)
        let points: [SIMD2<Float>] = [SIMD2(1200, 1000), SIMD2(2700, 1000)]
        try session.placeInk(at: points[0], radius: 0.03, slot: 0, density: 0.6)
        try session.placeInk(at: points[1], radius: 0.03, slot: 3, density: 0.8)
        let picture = try Self.picture(session, width: width, height: height)
        let density = try (0..<4).map { try session.inkField(slot: $0).density }
        let inks = session.inks
        let absorption = inks.map(InkPresenter.absorption)
        let scatter = inks.map(InkPresenter.scatter)
        var worst: Float = 0
        for point in points {
            for dy in -20...20 {
                for dx in -20...20 where (dx * dx + dy * dy) % 7 == 0 {
                    let x = Int(point.x / 3840 * Float(width)) + dx, y = Int(point.y / 2160 * Float(height)) + dy
                    let index = y * width + x
                    let d = SIMD4((0..<4).map { max(density[$0][index], 0) })
                    // The background, decoded from its sRGB steps.
                    var colour = SIMD3<Float>((0..<3).map { c in
                        let e = background[index * 3 + c] / 255
                        return e <= 0.040_45 ? e / 12.92 : pow((e + 0.055) / 1.055, 2.4)
                    })
                    var a = SIMD3<Float>.zero
                    for slot in 0..<4 { a += d[slot] * SIMD3(absorption[slot].x, absorption[slot].y, absorption[slot].z) }
                    colour *= SIMD3(exp(-a.x), exp(-a.y), exp(-a.z))
                    var tau: Float = 0, tint = SIMD3<Float>.zero
                    for slot in 0..<4 where scatter[slot].w > 0 {
                        tau += d[slot] * scatter[slot].w
                        tint += d[slot] * scatter[slot].w * SIMD3(scatter[slot].x, scatter[slot].y, scatter[slot].z)
                    }
                    if tau > 0 { colour = simd_mix(colour, tint / tau, SIMD3(repeating: 1 - exp(-tau))) }
                    for c in 0..<3 { worst = max(worst, abs(Self.encoded(colour[c]) - picture[index * 3 + c])) }
                }
            }
        }
        print("C5B-GENERAL worst difference from the presenter's maths: \(worst) sRGB steps")
        // Each picture carries its own dither of about one step.
        #expect(worst <= 2.5)
        // The scatter ink shows lighter than the water, the absorbing one darker.
        let centre = points.map { Int($0.y / 2160 * Float(height)) * width + Int($0.x / 3840 * Float(width)) }
        #expect(picture[centre[1] * 3] < background[centre[1] * 3] - 20)
        #expect(density[0][centre[0]] > 0.3)
    }
}
