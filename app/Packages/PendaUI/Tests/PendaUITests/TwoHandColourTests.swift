import CoreGraphics
import Foundation
@testable import PendaEngine
import PendaStudio
import PendaUI
import simd
import Testing

/// Step HM2: two hands, two colours. The rules (roles, the default secondary, the file, the quick
/// menu, the setting) as pure logic; each hand's colour on canvas, paper, water and marbling in
/// short offscreen sessions (no pinned scene changes).
@MainActor
@Suite("TwoHandColourTests", .serialized)
struct TwoHandColourTests {
    static let red: UInt32 = 0xB8263A
    static let blue: UInt32 = 0x3050AA

    // MARK: Roles

    @Test func chiralityMapsRightToPrimaryAndLeftToSecondary() {
        typealias S = HandColours.Seen
        // Known and different: by chirality, whichever appeared first.
        #expect(HandColours.roles([S(hand: .left, chirality: .right, since: 2), S(hand: .right, chirality: .left, since: 1)])
            == [.left: .primary, .right: .secondary])
        #expect(HandColours.roles([S(hand: .right, chirality: .right, since: 5)]) == [.right: .primary])
        #expect(HandColours.roles([S(hand: .left, chirality: .left, since: 5)]) == [.left: .secondary])
        // Unknown: the hand that appeared first gets primary.
        #expect(HandColours.roles([S(hand: .left, chirality: nil, since: 1), S(hand: .right, chirality: .right, since: 2)])
            == [.left: .primary, .right: .secondary])
        #expect(HandColours.roles([S(hand: .left, chirality: nil, since: 3)]) == [.left: .primary])
        // Both the same side: first appeared gets primary.
        #expect(HandColours.roles([S(hand: .right, chirality: .left, since: 4), S(hand: .left, chirality: .left, since: 1)])
            == [.left: .primary, .right: .secondary])
        #expect(HandColours.roles([S(hand: .right, chirality: .right, since: 1), S(hand: .left, chirality: .right, since: 9)])
            == [.right: .primary, .left: .secondary])
        // The engine sources: primary paints as the right hand's source, secondary the left's.
        #expect(PaintRole.primary.source == .handRight && PaintRole.secondary.source == .handLeft)
    }

    @Test func thePipelineSendsEachHandAsItsRoleAndHoldsItWhileTouching() {
        var pipeline = HandPipeline()
        let right = HandPose.make(.right, index: SIMD2(0.3, 0.5), pinch: 0.1)
        let left = HandPose.make(.left, index: SIMD2(0.7, 0.5), pinch: 1)
        var outputs: [HandOutput] = []
        for frame in 0..<10 { outputs = pipeline.process(HandFrame(time: Double(frame) / 30, poses: [right, left])) }
        let byHand = Dictionary(uniqueKeysWithValues: outputs.map { ($0.hand, $0) })
        #expect(byHand[.right]?.role == .primary && byHand[.left]?.role == .secondary)
        var tracker = ContactTracker()
        let events = HandContacts.events(outputs, canvas: GridSize(width: 3840, height: 2160), tool: .brush(.round), at: 1,
                                         tracker: &tracker)
        let sources = events.compactMap { event -> ContactSource? in
            if case let .update(contact) = event { return contact.source }
            return nil
        }
        #expect(sources.contains(.handRight))
        // The latch: hand A, chirality unknown, alone and touching, is primary. Then Vision calls
        // it left and a new hand B right: by the rules A is now secondary, yet its stroke keeps
        // primary until it ends; its next stroke takes the new role.
        func pose(_ x: Double, _ chirality: Hand?, pinch: Double) -> HandPose {
            let base = HandPose.make(.right, index: SIMD2(x, 0.5), pinch: pinch)
            return HandPose(hand: chirality, thumbTip: base.thumbTip, indexTip: base.indexTip, indexKnuckle: base.indexKnuckle,
                            littleKnuckle: base.littleKnuckle, wrist: base.wrist)
        }
        var latch = HandPipeline()
        var ax = 0.3
        for x in [0.3, 0.7] {
            latch = HandPipeline()
            ax = x
            var first: [HandOutput] = []
            for frame in 0..<10 { first = latch.process(HandFrame(time: Double(frame) / 30, poses: [pose(x, nil, pinch: 0.1)])) }
            if first.first?.hand == .left {
                #expect(first.first?.event == .touch && first.first?.role == .primary)
                break
            }
        }
        let bx = ax < 0.5 ? 0.9 : 0.1
        var during: [HandOutput] = []
        for frame in 0..<5 {
            during = latch.process(HandFrame(time: 0.34 + Double(frame) / 30,
                                             poses: [pose(ax, .left, pinch: 0.1), pose(bx, .right, pinch: 1)]))
        }
        print("HM2-PIPELINE during \(during.map { "\($0.hand) \($0.event) \($0.role)" })")
        #expect(during.first { $0.hand == .left }?.event == .touch)
        #expect(during.first { $0.hand == .left }?.role == .primary, "A keeps its colour for the stroke")
        // A lifts, then pinches again: its new stroke paints with secondary.
        for frame in 0..<8 {
            during = latch.process(HandFrame(time: 0.6 + Double(frame) / 30,
                                             poses: [pose(ax, .left, pinch: frame < 4 ? 1 : 0.1), pose(bx, .right, pinch: 1)]))
        }
        print("HM2-PIPELINE after \(during.map { "\($0.hand) \($0.event) \($0.role)" })")
        #expect(during.first { $0.hand == .left }?.event == .touch)
        #expect(during.first { $0.hand == .left }?.role == .secondary)
        #expect(during.first { $0.hand == .right }?.role == .primary)
    }

    // MARK: Default secondary, file, quick menu, setting

    @Test func secondaryDefaultsFromHistoryThenThePalette() {
        #expect(HandColours.defaultSecondary(primary: Self.red, recents: [Self.red, 0x112233, Self.blue], palette: [1, 2]) == 0x112233)
        #expect(HandColours.defaultSecondary(primary: Self.red, recents: [Self.red], palette: [0xAAAAAA, 0xBBBBBB, 0xCCCCCC]) == 0xBBBBBB)
        #expect(HandColours.defaultSecondary(primary: Self.red, recents: [], palette: [0xAAAAAA, 0xBBBBBB]) == 0xBBBBBB)
        #expect(HandColours.defaultSecondary(primary: Self.red, recents: [], palette: [0xAAAAAA]) == 0xAAAAAA)
    }

    @Test func bothColoursRoundTripTheFile() throws {
        var info = ArtworkInfo(name: "Two", materialID: "canvas", canvas: GridSize(width: 3840, height: 2160), pigments: [],
                               material: .canvas, tool: "brush", inkSlot: 0, brush: BrushSettings.defaults(for: .round),
                               options: ToolOptions())
        info.secondaryColour = Self.blue
        let data = try JSONEncoder().encode(info)
        let back = try JSONDecoder().decode(ArtworkInfo.self, from: data)
        #expect(back.secondaryColour == Self.blue)
        #expect(back == info)
        // An older file has none: the app starts it as a new document does.
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["secondaryColour"] = nil
        let old = try JSONDecoder().decode(ArtworkInfo.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.secondaryColour == nil)
        // The primary is the engine state's own (HostFileState.paintColour), saved as before.
    }

    @Test func aQuickMenuColourAppliesToTheOpeningHandOnly() {
        let items = QuickMenuItem.items(recents: [0x112233, 0x445566], palette: [0x778899], material: .canvas)
        var pair = HandColourPair(primary: Self.red, secondary: Self.blue)
        let step = pair.pick(items[1], role: .secondary)
        #expect(pair == HandColourPair(primary: Self.red, secondary: 0x112233))
        #expect(step == PaintColourStep(which: 1, before: Self.blue, after: 0x112233))
        #expect(pair.pick(items[2], role: .primary) == PaintColourStep(which: 0, before: Self.red, after: 0x445566))
        #expect(pair.secondary == 0x112233)
        // Undo, Redo and tools change no colour.
        #expect(pair.pick(items[0], role: .primary) == nil && pair.pick(items[5], role: .secondary) == nil)
    }

    @Test func settingOffBothHandsUsePrimary() throws {
        #expect(AppSettings().twoHandColours)
        for role in [PaintRole.primary, .secondary] {
            #expect(HandColours.colour(for: role, primary: Self.red, secondary: Self.blue, twoColours: false) == Self.red)
        }
        #expect(HandColours.colour(for: .secondary, primary: Self.red, secondary: Self.blue, twoColours: true) == Self.blue)
        // The engine with no source colour (the app's "off"): the left hand paints the primary.
        let session = try Self.twoColours(.watercolourPaper)
        session.setSourceColour(nil, for: .handLeft)
        var brush = BrushSettings.defaults(for: .round)
        brush.size = 160
        session.brush = brush
        try session.run(until: 0.1)
        Self.strokes(session, tool: .brush(.round), [(.handLeft, SIMD2(700, 1000), SIMD2(1300, 1000))], id: 80)
        try session.run(until: session.time + 0.7)
        let colour = try Self.picture(session, at: [SIMD2(1000, 1000)])[0]
        print("HM2-COLOUR setting off, left hand: \(colour)")
        #expect(colour.x > colour.z + 20, "with no source colour the left hand paints the primary")
    }

    // MARK: Undo

    @Test func undoOfASecondaryChange() throws {
        let session = try OffscreenSession(definition: .canvas)
        session.recordPaintColourStep(PaintColourStep(which: 1, before: Self.blue, after: 0x2E9E5B))
        // A drag on the Field joins into the same step.
        session.recordPaintColourStep(PaintColourStep(which: 1, before: 0x2E9E5B, after: 0x14325E), joining: true)
        session.recordPaintColourStep(PaintColourStep(which: 1, before: 0x14325E, after: 0x5B2A86), joining: true)
        #expect(try session.undo() == PaintColourStep.name)
        #expect(session.lastPaintColourStep?.which == 1 && session.lastPaintColourStep?.value == Self.blue)
        #expect(try session.undo() == nil)
        #expect(try session.redo() == PaintColourStep.name)
        #expect(session.lastPaintColourStep?.value == 0x5B2A86)
    }

    // MARK: Painting

    typealias Line = (source: ContactSource, from: SIMD2<Float>, to: SIMD2<Float>)

    /// Strokes from each line's source pushed together, sample by sample; line n starts
    /// `n × stagger` seconds after the first.
    static func strokes(_ session: OffscreenSession, tool: Tool, _ lines: [Line], id: UInt64, seconds: Double = 0.4,
                        stagger: Double = 0) {
        let samples = max(1, Int(seconds * 120))
        let delay = Int(stagger * 120)
        let start = session.time + OffscreenSession.timeStep / 2
        for index in 0...(samples + delay * (lines.count - 1)) {
            for (n, line) in lines.enumerated() {
                let local = index - n * delay
                guard (0...samples).contains(local) else { continue }
                let share = Float(local) / Float(samples)
                session.push(.update(Contact(id: id + UInt64(n), position: line.from + (line.to - line.from) * share,
                                             velocity: (line.to - line.from) / Float(seconds), touching: true, pressure: 0.8,
                                             tool: tool, source: line.source, timestamp: start + Double(index) / 120)))
            }
        }
        let end = start + Double(samples + delay * (lines.count - 1)) / 120 + 1.0 / 240
        for (n, line) in lines.enumerated() {
            session.push(.update(Contact(id: id + UInt64(n), position: line.to, velocity: .zero, touching: false, pressure: 0,
                                         tool: tool, source: line.source, timestamp: end)))
            session.push(.ended(id: id + UInt64(n), timestamp: end))
        }
    }

    static func srgb(_ linear: SIMD3<Float>) -> SIMD3<Double> {
        let hex = LinearColor.srgbHex(linearDisplayP3: linear)
        return SIMD3(Double(hex >> 16 & 0xFF), Double(hex >> 8 & 0xFF), Double(hex & 0xFF))
    }

    /// The rendered picture's mean sRGB in a small box round each canvas point.
    static func picture(_ session: OffscreenSession, at points: [SIMD2<Float>]) throws -> [SIMD3<Double>] {
        let width = 384, height = 216
        var light = session.material.light
        light.grain = 0
        let pixels = try session.render(width: width, height: height, light: light)
        return points.map { p in
            let cx = Int(p.x / Float(session.canvasSize.width) * Float(width))
            let cy = Int(p.y / Float(session.canvasSize.height) * Float(height))
            var sum = SIMD3<Double>.zero
            var count = 0.0
            for y in (cy - 3)...(cy + 3) {
                for x in (cx - 3)...(cx + 3) {
                    let i = (y * width + x) * 4
                    sum += srgb(SIMD3(Float(halfBits: pixels[i]), Float(halfBits: pixels[i + 1]), Float(halfBits: pixels[i + 2])))
                    count += 1
                }
            }
            return sum / count
        }
    }

    /// Canvas: the paint's own colour where it lies, averaged over the painted cells of a 9 × 9 patch.
    static func paint(_ session: OffscreenSession, at points: [SIMD2<Float>]) throws -> [SIMD3<Double>] {
        let colours = try #require(try session.paintColours())
        let fields = try #require(try session.paintFields())
        let scale = Float(fields.width) / Float(session.canvasSize.width)
        return points.map { p in
            let cx = Int(p.x * scale), cy = Int(p.y * scale)
            var sum = SIMD3<Float>.zero
            var count: Float = 0
            for y in (cy - 4)...(cy + 4) {
                for x in (cx - 4)...(cx + 4) where fields.thickness[y * fields.width + x] > 0 {
                    sum += colours[y * fields.width + x]
                    count += 1
                }
            }
            return srgb(sum / max(count, 1))
        }
    }

    /// Red (primary) where the right hand painted, blue (secondary) where the left did.
    static func expectRedThenBlue(_ colours: [SIMD3<Double>], _ material: String) {
        print("HM2-COLOUR \(material): right hand \(colours[0]) left hand \(colours[1])")
        #expect(colours[0].x > colours[0].z + 20, "\(material): the right hand's mark is red")
        #expect(colours[1].z > colours[1].x + 20, "\(material): the left hand's mark is blue")
    }

    /// The session with primary red and the left hand's colour blue.
    static func twoColours(_ definition: MaterialDefinition) throws -> OffscreenSession {
        let session = try OffscreenSession(definition: definition)
        session.setPaintColour(PaintColour(hex: red, materialID: definition.id))
        session.setSourceColour(PaintColour(hex: blue, materialID: definition.id), for: .handLeft)
        return session
    }

    @Test func canvasEachHandAtOnce() throws {
        let session = try Self.twoColours(.canvas)
        var brush = BrushSettings.defaults(for: .flat)
        brush.size = 120
        session.brush = brush
        // Both hands at once, the left beginning a little later.
        Self.strokes(session, tool: .brush(.flat), [(.handRight, SIMD2(900, 700), SIMD2(2600, 700)),
                                                    (.handLeft, SIMD2(900, 1400), SIMD2(2600, 1400))], id: 10, stagger: 0.1)
        try session.run(until: session.time + 0.8)
        Self.expectRedThenBlue(try Self.paint(session, at: [SIMD2(1750, 700), SIMD2(1750, 1400)]), "canvas")
        print("HM2-STATUS canvas \(session.paintColourStatus)")
    }

    @Test func paperEachHandInTurnThenAtOnce() throws {
        let session = try Self.twoColours(.watercolourPaper)
        var brush = BrushSettings.defaults(for: .round)
        brush.size = 160
        session.brush = brush
        try session.run(until: 0.1)
        Self.strokes(session, tool: .brush(.round), [(.handRight, SIMD2(700, 500), SIMD2(1300, 500))], id: 20)
        try session.run(until: session.time + 0.7)
        Self.strokes(session, tool: .brush(.round), [(.handLeft, SIMD2(700, 1500), SIMD2(1300, 1500))], id: 30)
        try session.run(until: session.time + 0.7)
        // Both colours hold slots now: together, each keeps its own.
        Self.strokes(session, tool: .brush(.round), [(.handRight, SIMD2(2300, 500), SIMD2(2900, 500)),
                                                     (.handLeft, SIMD2(2300, 1500), SIMD2(2900, 1500))], id: 40, stagger: 0.1)
        try session.run(until: session.time + 0.8)
        let colours = try Self.picture(session, at: [SIMD2(1000, 500), SIMD2(1000, 1500), SIMD2(2600, 500), SIMD2(2600, 1500)])
        Self.expectRedThenBlue(Array(colours[0...1]), "watercolour-paper in turn")
        Self.expectRedThenBlue(Array(colours[2...3]), "watercolour-paper at once")
        print("HM2-STATUS watercolour-paper \(session.paintColourStatus)")
    }

    @Test func waterEachHandInTurn() throws {
        let session = try Self.twoColours(.water)
        try session.run(until: 0.1)
        Self.strokes(session, tool: .dropper, [(.handRight, SIMD2(1100, 900), SIMD2(1100, 900))], id: 50, seconds: 0.3)
        try session.run(until: session.time + 0.4)
        Self.strokes(session, tool: .dropper, [(.handLeft, SIMD2(2700, 900), SIMD2(2700, 900))], id: 60, seconds: 0.3)
        try session.run(until: session.time + 0.4)
        Self.expectRedThenBlue(try Self.picture(session, at: [SIMD2(1100, 1000), SIMD2(2700, 1000)]), "water")
        print("HM2-STATUS water \(session.paintColourStatus)")
    }

    @Test func marblingEachHandAtOnce() throws {
        let session = try Self.twoColours(.marbling)
        let points: [SIMD2<Float>] = [SIMD2(1100, 1080), SIMD2(2700, 1080)]
        Self.strokes(session, tool: .dropper, [(.handRight, points[0], points[0]), (.handLeft, points[1], points[1])], id: 70,
                     seconds: 0.3, stagger: 0.05)
        try session.run(until: session.time + 1)
        let picture = try #require(try session.marblingPicture())
        let table = try #require(session.marbling).colourTable
        let scale = Float(picture.width) / Float(session.canvasSize.width)
        let hexes = points.map { p -> UInt32? in
            let index = Int(picture.first[Int(p.y * scale) * picture.width + Int(p.x * scale)])
            return index > 0 && index <= table.count ? table[index - 1] : nil
        }
        print("HM2-COLOUR marbling: right hand \(hexes[0].map { String(format: "%06X", $0) } ?? "-") left hand \(hexes[1].map { String(format: "%06X", $0) } ?? "-")")
        #expect(hexes[0] == PaintColour(hex: Self.red, materialID: "marbling").marblingPaint)
        #expect(hexes[1] == PaintColour(hex: Self.blue, materialID: "marbling").marblingPaint)
        print("HM2-STATUS marbling \(session.paintColourStatus)")
    }

    // MARK: Step FX1: both hands at once, from their first stroke

    static let green: UInt32 = 0x2E9E5B

    /// Primary green picked; the right hand red and the left blue, neither with a slot yet.
    static func handsWithoutSlots(_ definition: MaterialDefinition) throws -> OffscreenSession {
        let session = try OffscreenSession(definition: definition)
        session.setPaintColour(PaintColour(hex: green, materialID: definition.id))
        session.setSourceColour(PaintColour(hex: red, materialID: definition.id), for: .handRight)
        session.setSourceColour(PaintColour(hex: blue, materialID: definition.id), for: .handLeft)
        return session
    }

    @Test(arguments: [MaterialDefinition.watercolourPaper, .silk])
    func paperBothHandsInTheSameFrame(_ definition: MaterialDefinition) throws {
        let session = try Self.handsWithoutSlots(definition)
        var brush = BrushSettings.defaults(for: .round)
        brush.size = 160
        session.brush = brush
        try session.run(until: 0.1)
        let slots = try #require(session.surface).slots
        #expect(!slots.slotInks.contains { $0.colorHex & 0xFF_FFFF == Self.red || $0.colorHex & 0xFF_FFFF == Self.blue })
        Self.strokes(session, tool: .brush(.round), [(.handRight, SIMD2(1300, 600), SIMD2(2500, 600)),
                                                     (.handLeft, SIMD2(1300, 1500), SIMD2(2500, 1500))], id: 100)
        // Mid-stroke: the left hand has a slot of its own (no fallback).
        try session.run(until: session.time + 0.2)
        print("HM2-STATUS \(definition.id) same frame: left hand \(session.sourceColourStatus[.handLeft].map { "\($0)" } ?? "-")")
        #expect(session.sourceColourStatus[.handLeft] == .exact)
        try session.run(until: session.time + 0.6)
        Self.expectRedThenBlue(try Self.picture(session, at: [SIMD2(1900, 600), SIMD2(1900, 1500)]), "\(definition.id) same frame")
    }

    @Test func waterBothHandsInTheSameFrameAndCrossing() throws {
        let session = try Self.handsWithoutSlots(.water)
        try session.run(until: 0.1)
        // Moving droppers (pours) that cross at (1900, 1080).
        Self.strokes(session, tool: .dropper, [(.handRight, SIMD2(1100, 1080), SIMD2(2700, 1080)),
                                               (.handLeft, SIMD2(1900, 420), SIMD2(1900, 1740))], id: 110, seconds: 0.5)
        try session.run(until: session.time + 0.2)
        print("HM2-STATUS water same frame: left hand \(session.sourceColourStatus[.handLeft].map { "\($0)" } ?? "-")")
        #expect(session.sourceColourStatus[.handLeft] == .exact)
        try session.run(until: session.time + 0.2)
        let colours = try Self.picture(session, at: [SIMD2(1300, 1080), SIMD2(1900, 560), SIMD2(1900, 1080)])
        Self.expectRedThenBlue(Array(colours[0...1]), "water same frame")
        print("HM2-COLOUR water crossing: \(colours[2])")
        // Both inks at the crossing: the blue takes red away (as on the left hand's arm), the red
        // takes blue away (as on the right hand's).
        #expect(colours[2].x < colours[0].x - 15, "the left hand's blue is at the crossing")
        #expect(colours[2].z < colours[1].z - 15, "the right hand's red is at the crossing")
    }

    @Test func reservationIsReleasedTwoSecondsAfterTheSecondHandIsLost() throws {
        let session = try OffscreenSession(definition: .watercolourPaper)
        session.setPaintColour(PaintColour(hex: Self.red, materialID: "watercolour-paper"))
        try session.run(until: 0.1)
        let slots = try #require(session.surface).slots
        func holdsBlue() -> Bool { slots.slotInks.contains { $0.colorHex & 0xFF_FFFF == Self.blue } }
        #expect(!holdsBlue())
        // The second hand appears: both colours hold slots before any stroke.
        session.reserveColours([PaintColour(hex: Self.red, materialID: "watercolour-paper"),
                                PaintColour(hex: Self.blue, materialID: "watercolour-paper")])
        #expect(holdsBlue())
        try session.run(until: session.time + 1)
        #expect(holdsBlue())
        // It is lost: 2 s later the slot no stroke used is given back.
        let lost = session.time
        session.reserveColours(nil)
        try session.run(until: lost + 1.9)
        #expect(holdsBlue(), "still held 1.9 s after the hand is lost")
        try session.run(until: lost + 2.1)
        #expect(!holdsBlue(), "given back 2 s after the hand is lost")
        // A reservation a stroke used stays a slot.
        session.reserveColours([PaintColour(hex: Self.blue, materialID: "watercolour-paper")])
        session.setSourceColour(PaintColour(hex: Self.blue, materialID: "watercolour-paper"), for: .handLeft)
        Self.strokes(session, tool: .brush(.round), [(.handLeft, SIMD2(1300, 1000), SIMD2(2500, 1000))], id: 120)
        try session.run(until: session.time + 0.6)
        let used = session.time
        session.reserveColours(nil)
        try session.run(until: used + 2.2)
        #expect(holdsBlue(), "a slot a stroke painted in is kept")
    }
}
