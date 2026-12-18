import Foundation
import simd
import Testing
@testable import PendaEngine

/// Step C4b: free colour on watercolour paper, rice paper and silk (docs/15 section 3, option B).
/// A picked colour takes a slot holding it, else an empty slot, else a dry slot whose paint is
/// locked; with every slot wet, strokes paint with the nearest live colour until one dries.
@Suite("PaperColourTests", .serialized, .gpuHeavy)
struct PaperColourTests {
    static let materials: [MaterialDefinition] = [.watercolourPaper, .ricePaper, .silk]
    static let colours: [UInt32] = [0x3050AA, 0xB8263A, 0xE8B62A, 0x2E9E5B, 0x5B2A86, 0xD98A2B, 0x14325E, 0x8FC1B5, 0xC0315E]

    static func session(_ definition: MaterialDefinition) throws -> OffscreenSession {
        let session = try OffscreenSession(definition: definition)
        var brush = BrushSettings.defaults(for: .round)
        brush.size = 160
        session.brush = brush
        try session.run(until: 0.1)
        return session
    }

    /// A short broad stroke at `centre`, then `settle` seconds.
    static func stroke(_ session: OffscreenSession, id: UInt64, at centre: SIMD2<Float>, settle: Double = 0.4) throws {
        UndoTests.gesture(session, id: id, tool: .brush(.round), from: centre - SIMD2(160, 0), to: centre + SIMD2(160, 0),
                          seconds: 0.5)
        try session.run(until: session.time + 0.5 + settle)
    }

    /// Everything dry at once, then a few frames (the slot check runs and is read back).
    static func dry(_ session: OffscreenSession) throws {
        try session.dryOut(box: SIMD4(0, 0, Float(session.canvasSize.width), Float(session.canvasSize.height)))
        try session.run(until: session.time + 0.05)
    }

    static func pick(_ session: OffscreenSession, _ hex: UInt32, _ definition: MaterialDefinition) {
        session.setPaintColour(PaintColour(hex: hex, materialID: definition.id))
    }

    /// Where colour n is painted: apart, in a 4 × 3 grid.
    static func place(_ n: Int) -> SIMD2<Float> {
        SIMD2(620 + Float(n % 4) * 860, 450 + Float(n / 4) * 640)
    }

    /// The picture in sRGB steps, three per pixel.
    static func picture(_ session: OffscreenSession, width: Int, height: Int) throws -> [SIMD3<Int>] {
        var light = session.material.light
        light.grain = 0
        let pixels = try session.render(width: width, height: height, light: light)
        return (0..<(width * height)).map { p in
            CanvasColourTests.srgb(SIMD3(Float(halfBits: pixels[p * 4]), Float(halfBits: pixels[p * 4 + 1]),
                                         Float(halfBits: pixels[p * 4 + 2])))
        }
    }

    static func difference(_ a: [SIMD3<Int>], _ b: [SIMD3<Int>]) -> (max: Int, mean: Double) {
        var largest = 0, total = 0
        for (x, y) in zip(a, b) {
            let d = simd_abs(x &- y)
            largest = max(largest, simd_reduce_max(d))
            total += d.x + d.y + d.z
        }
        return (largest, Double(total) / Double(a.count * 3))
    }

    // MARK: - Bit-identical

    /// Strokes painted by slot and with each default ink's own colour picked give the same state.
    @Test(arguments: materials)
    func ownColoursAreBitIdentical(_ definition: MaterialDefinition) throws {
        for (slot, ink) in definition.inks.enumerated() where definition.inks.firstIndex(of: ink) == slot {
            func play(picking: Bool) throws -> String {
                let session = try Self.session(definition)
                session.inkSlot = slot
                if picking { Self.pick(session, ink.colorHex, definition) }
                try Self.stroke(session, id: 1, at: SIMD2(1500, 900))
                try Self.stroke(session, id: 2, at: SIMD2(1900, 1100))
                if picking { #expect(session.paintColourStatus == .exact) }
                return try session.stateHash()
            }
            let bySlot = try play(picking: false), byColour = try play(picking: true)
            print("C4-HASH \(definition.id) slot \(slot): slots \(bySlot) · colour \(byColour)")
            #expect(bySlot == byColour, "\(definition.id) slot \(slot)")
        }
    }

    // MARK: - Allocator

    @Test(arguments: materials)
    func picksFillEmptySlotsThenLock(_ definition: MaterialDefinition) throws {
        let session = try Self.session(definition)
        let slots = try #require(session.paperSlots)
        for n in 0..<4 {
            Self.pick(session, Self.colours[n], definition)
            #expect(slots.strokeSlot == n)
            #expect(slots.slotInks[n].colorHex == Self.colours[n])
            try Self.stroke(session, id: UInt64(n + 1), at: Self.place(n))
            try Self.dry(session)
        }
        #expect(slots.lockCount == 0)
        Self.pick(session, Self.colours[4], definition)
        try session.run(until: session.time + 0.05)
        print("C4-ALLOC \(definition.id): locks \(slots.lockCount), slot \(String(describing: slots.strokeSlot)), status \(session.paintColourStatus)")
        #expect(slots.lockCount == 1)
        #expect(slots.strokeSlot == 0)
        #expect(slots.lockedInks[0]?.colorHex == Self.colours[0])
        #expect(slots.slotInks[0].colorHex == Self.colours[4])
        #expect(session.paintColourStatus == .exact)
        // A colour already in a slot: that slot again, nothing locked.
        Self.pick(session, Self.colours[2], definition)
        #expect(slots.strokeSlot == 2)
        #expect(slots.lockCount == 1)
    }

    // MARK: - Lock is invisible, no recolouring

    @Test(arguments: materials)
    func lockingChangesNoPixel(_ definition: MaterialDefinition) throws {
        let session = try Self.session(definition)
        for n in 0..<4 {
            Self.pick(session, Self.colours[n], definition)
            try Self.stroke(session, id: UInt64(n + 1), at: Self.place(n))
            try Self.dry(session)
        }
        let width = session.canvasSize.width / 2, height = session.canvasSize.height / 2
        let before = try Self.picture(session, width: width, height: height)
        Self.pick(session, Self.colours[4], definition)
        try session.run(until: session.time + 0.05)
        #expect(session.paperSlots?.lockCount == 1)
        let after = try Self.picture(session, width: width, height: height)
        let change = Self.difference(before, after)
        print("C4-LOCK \(definition.id): largest \(change.max) steps, mean \(change.mean)")
        #expect(change.max <= 1)
        #expect(change.mean < 0.01)
    }

    @Test(arguments: materials)
    func lockedPaintKeepsItsColour(_ definition: MaterialDefinition) throws {
        let session = try Self.session(definition)
        Self.pick(session, 0x3050AA, definition)
        try Self.stroke(session, id: 1, at: Self.place(0))
        try Self.dry(session)
        let width = session.canvasSize.width / 4, height = session.canvasSize.height / 4
        let before = try Self.picture(session, width: width, height: height)
        for n in 1...4 {
            Self.pick(session, Self.colours[n], definition)
            try Self.stroke(session, id: UInt64(n + 1), at: Self.place(n + 2))
            try Self.dry(session)
        }
        let slots = try #require(session.paperSlots)
        #expect(slots.lockedInks.contains { $0?.colorHex == 0x3050AA })
        let after = try Self.picture(session, width: width, height: height)
        // The blue stroke's area: 400 × 240 canvas px about its centre.
        let centre = Self.place(0) / 4
        var largest = 0
        for y in Int(centre.y) - 30..<Int(centre.y) + 30 {
            for x in Int(centre.x) - 50..<Int(centre.x) + 50 {
                largest = max(largest, simd_reduce_max(simd_abs(before[y * width + x] &- after[y * width + x])))
            }
        }
        print("C4-KEEP \(definition.id): #3050AA area moved at most \(largest) steps; locks \(slots.lockCount)")
        #expect(largest <= 1)
    }

    // MARK: - Fallback

    @Test(arguments: materials)
    func aFifthColourWhileWetPaintsTheNearest(_ definition: MaterialDefinition) throws {
        let session = try Self.session(definition)
        let slots = try #require(session.paperSlots)
        for n in 0..<4 {
            Self.pick(session, Self.colours[n], definition)
            try Self.stroke(session, id: UInt64(n + 1), at: Self.place(n), settle: 0.05)
        }
        let fifth: UInt32 = 0x14325E
        Self.pick(session, fifth, definition)
        try session.run(until: session.time + 0.05)
        let lab = OKLab.lab(fromSRGBHex: fifth)
        let nearest = (0..<4).min {
            simd_length_squared(OKLab.lab(fromSRGBHex: Self.colours[$0]) - lab) < simd_length_squared(OKLab.lab(fromSRGBHex: Self.colours[$1]) - lab)
        }!
        print("C4-FALLBACK \(definition.id): \(session.paintColourStatus), nearest slot \(nearest)")
        #expect(session.paintColourStatus == .nearestWhileWet(PaintColour(hex: Self.colours[nearest], materialID: definition.id)))
        let laidBefore = try #require(session.brushLaid).pigment
        try Self.stroke(session, id: 10, at: Self.place(5), settle: 0.05)
        let laid = try #require(session.brushLaid).pigment - laidBefore
        #expect(laid[nearest] > 0)
        #expect((0..<4).filter { $0 != nearest }.allSatisfy { laid[$0] == 0 })
        #expect(slots.lockCount == 0)

        // Dry: the next stroke's start gives the picked colour its slot.
        try Self.dry(session)
        let laidDry = try #require(session.brushLaid).pigment
        try Self.stroke(session, id: 11, at: Self.place(6))
        #expect(session.paintColourStatus == .exact)
        let slot = try #require(slots.strokeSlot)
        #expect(slots.slotInks[slot].colorHex == fifth)
        #expect(slots.lockCount == 1)
        let laidNew = try #require(session.brushLaid).pigment - laidDry
        #expect(laidNew[slot] > 0)
    }

    // MARK: - Ninth colour

    /// Nine colours, each dried before the next: the ninth folds the oldest locked colour into the
    /// locked absorbance, which reads the same at the cells' centres.
    @Test func theNinthColourFolds() throws {
        let definition = MaterialDefinition.watercolourPaper
        let session = try Self.session(definition)
        let slots = try #require(session.paperSlots)
        for n in 0..<8 {
            Self.pick(session, Self.colours[n], definition)
            try Self.stroke(session, id: UInt64(n + 1), at: Self.place(n))
            try Self.dry(session)
        }
        #expect(slots.lockCount == 4)
        #expect(slots.folded == nil)
        let grid = try #require(try session.surfaceFields(pigments: false))
        let before = try Self.picture(session, width: grid.width, height: grid.height)
        Self.pick(session, Self.colours[8], definition)
        try session.run(until: session.time + 0.05)
        #expect(slots.foldCount == 1)
        #expect(slots.folded != nil)
        #expect(slots.foldedInks.first?.colorHex == Self.colours[0])
        let after = try Self.picture(session, width: grid.width, height: grid.height)
        // The first colour's stroke, in cells.
        let cells = Float(grid.height) / Float(session.canvasSize.height)
        let centre = Self.place(0) * cells
        var largest = 0
        for y in Int(centre.y) - 40..<Int(centre.y) + 40 {
            for x in Int(centre.x) - 110..<Int(centre.x) + 110 {
                largest = max(largest, simd_reduce_max(simd_abs(before[y * grid.width + x] &- after[y * grid.width + x])))
            }
        }
        print("C4-FOLD: \(slots.lockCount) locks, \(slots.foldCount) fold; folded colour moved at most \(largest) steps at cell centres")
        #expect(largest <= 1)
    }

    // MARK: - Lift

    @Test(arguments: materials)
    func lockedPaintCannotBeLifted(_ definition: MaterialDefinition) throws {
        let session = try Self.session(definition)
        for n in 0..<4 {
            Self.pick(session, Self.colours[n], definition)
            try Self.stroke(session, id: UInt64(n + 1), at: Self.place(n))
            try Self.dry(session)
        }
        Self.pick(session, Self.colours[4], definition)
        try session.run(until: session.time + 0.05)
        let lockedBefore = try #require(try session.lockedPaint())
        // Clear water over the locked colour (slot 0's, now locked) and over a live one (slot 1's),
        // then the blotter on each.
        for (index, n) in [0, 1].enumerated() {
            try session.placeWater(at: Self.place(n), radius: 0.12, water: 0.6, slot: -1, pigment: 0)
            try session.run(until: session.time + 0.1)
            UndoTests.gesture(session, id: UInt64(20 + index), tool: .blot, from: Self.place(n), to: Self.place(n), seconds: 0.6)
            try session.run(until: session.time + 0.8)
        }
        let lockedAfter = try #require(try session.lockedPaint())
        #expect(lockedAfter == lockedBefore)
        // The live colour lost pigment to the blotter: compare with the same script unblotted.
        let fields = try #require(try session.surfaceFields())
        let twin = try Self.session(definition)
        for n in 0..<4 {
            Self.pick(twin, Self.colours[n], definition)
            try Self.stroke(twin, id: UInt64(n + 1), at: Self.place(n))
            try Self.dry(twin)
        }
        Self.pick(twin, Self.colours[4], definition)
        try twin.run(until: twin.time + 0.05)
        for n in [0, 1] {
            try twin.placeWater(at: Self.place(n), radius: 0.12, water: 0.6, slot: -1, pigment: 0)
            try twin.run(until: twin.time + 0.1 + 1.4)
        }
        let unblotted = try #require(try twin.surfaceFields())
        func slot1(_ f: OffscreenSession.SurfaceFields) -> Double {
            (0..<(f.width * f.height)).reduce(0) { $0 + Double(f.pigment[$1 * 4 + 1] + f.deposit[$1 * 4 + 1]) }
        }
        print("C4-LIFT \(definition.id): live slot 1 \(slot1(unblotted)) unblotted, \(slot1(fields)) blotted; locked unchanged \(lockedAfter == lockedBefore)")
        #expect(slot1(fields) < slot1(unblotted))
    }
}
