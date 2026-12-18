import Foundation
import PendaEngine
import PendaStudio
import Testing

/// Step H1: with hands, the Finger did nothing. A 30 fps camera's frames are 33 ms apart, longer
/// than the velocity estimator's 24 ms window, so every hand contact's velocity was zero, and the
/// Finger pushes by velocity. Each material family replays a recorded hands fixture (pinch, move
/// 600 px across the canvas over 1 s, release) with the Finger, and the same path as a mouse drag
/// (the hand contacts' points, sampled at 1 kHz as a mouse is): the two must change the material
/// the same way. The Dropper and the round brush show hands still lay ink and paint.
@Suite("HandsFingerTests", .serialized)
struct HandsFingerTests {
    static let canvas = OffscreenSession.canvas
    /// The real camera's rate (the 4.10 fixtures ran at 60 fps, where two frames fit the 24 ms).
    static let cameraRate = 30.0
    /// Thumb 0.125 palm widths from the index tip: pinch depth 0.5, pressure 0.6, which scales
    /// the Finger's strength by exactly the mouse's 1.0.
    static let pinch = 0.125
    static let start = SIMD2<Double>(1620, 1080)
    static let travel = 600.0
    static let strokeStart = 1.4
    /// The engine checks determinism bit for bit, and so does this suite: the hand's path, filled
    /// in every millisecond, is the mouse drag's, so the two pictures are identical.
    static let tolerance = 0.0

    // MARK: Fixture

    /// The hand recorded at 30 fps: open over the start for 0.1 s, pinched still for 0.1 s,
    /// pinched moving 600 px to the right over 1 s, held 0.2 s, then opened.
    /// Step RP3: each frame's image point is the pipeline's own inverse (`imagePoint`) of the
    /// canvas point, with the vertical range the pipeline uses for that hand at that frame (a home
    /// it learns along the way included), so the path runs through `start` whatever the mapping.
    static func handFrames(pinch: Double = pinch) -> [HandFrame] {
        var pipeline = HandPipeline()
        let count = Int((1.7 * cameraRate).rounded())
        return (0..<count).map { frame in
            let t = Double(frame) / cameraRate
            let moved = min(max((t - 0.2) / 1.0, 0), 1)
            let point = start + SIMD2(travel * moved, 0)
            let share = point / SIMD2(Double(canvas.width), Double(canvas.height))
            let closed = t >= 0.1 && t < 1.4
            let image = pipeline.imagePoint(handShare: share, vertical: pipeline.vertical(of: .right))
            let handFrame = HandFrame(time: strokeStart + t,
                                      poses: [HandPose.make(.right, index: image, palm: 0.08, pinch: closed ? pinch : 1)])
            _ = pipeline.process(handFrame)
            return handFrame
        }
    }

    /// The fixture's contact events, as the camera sends them.
    static func handEvents(tool: Tool, pinch: Double = pinch) -> [ContactEvent] {
        var pipeline = HandPipeline()
        var tracker = ContactTracker()
        var events: [ContactEvent] = []
        for frame in handFrames(pinch: pinch) {
            let outputs = pipeline.process(frame)
            for event in HandContacts.events(outputs, canvas: canvas, tool: tool, at: frame.time, tracker: &tracker) {
                switch event {
                case let .update(contact):
                    events.append(.update(contact))
                case let .ended(id, timestamp):
                    events.append(.ended(id: id, timestamp: timestamp))
                }
            }
        }
        return events
    }

    /// The camera frames' times.
    static var frameTimes: Set<TimeInterval> { Set(handFrames().map(\.time)) }

    /// The same path as a mouse drag: the points the hand reached at each camera frame, joined by
    /// straight lines and sampled every millisecond (the mouse's rate), with the mouse's pressure
    /// and its velocity estimator.
    static func mouseEvents(along hand: [ContactEvent], tool: Tool) -> [ContactEvent] {
        let frames = frameTimes
        let points = hand.compactMap { event -> Contact? in
            if case let .update(contact) = event, contact.touching, frames.contains(contact.timestamp) { return contact }
            return nil
        }
        guard let first = points.first, let up = hand.compactMap({ event -> Contact? in
            if case let .update(contact) = event, !contact.touching { return contact }
            return nil
        }).last else { return [] }
        var tracker = ContactTracker()
        func sample(_ position: SIMD2<Float>, _ time: TimeInterval, touching: Bool = true) -> ContactEvent {
            .update(tracker.contact(id: 1, position: position, timestamp: time, touching: touching, pressure: 0.5,
                                    tool: tool, source: .mouse))
        }
        var events = [sample(first.position, first.timestamp)]
        for (a, b) in zip(points, points.dropFirst()) {
            let span = b.timestamp - a.timestamp
            var step = 1
            while a.timestamp + Double(step) * 0.001 < b.timestamp {
                let time = a.timestamp + Double(step) * 0.001
                events.append(sample(a.position + (b.position - a.position) * Float((time - a.timestamp) / span), time))
                step += 1
            }
            events.append(sample(b.position, b.timestamp))
        }
        events.append(sample(up.position, up.timestamp, touching: false))
        events.append(.ended(id: 1, timestamp: up.timestamp))
        return events
    }

    // MARK: Runs

    /// Three drops (or wet dabs) along the path from 0.1 s, made the same way in every run, so the
    /// Finger has something to move; then `stroke` from 1.4 s; the picture at 3.6 s.
    static func picture(_ materialID: String, stroke: [ContactEvent]) throws -> [Float] {
        let session = try OffscreenSession(definition: MaterialLibrary().material(id: materialID))
        var tracker = ContactTracker()
        for (index, offset) in [150.0, 300.0, 450.0].enumerated() {
            let point = SIMD2(Float(start.x + offset), Float(start.y))
            let id = UInt64(100 + index)
            let from = 0.1 + 0.4 * Double(index)
            for step in 0...20 {
                let time = from + 0.01 * Double(step)
                session.push(.update(tracker.contact(id: id, position: point, timestamp: time, touching: true, pressure: 0.5,
                                                     tool: .dropper, source: .mouse)))
            }
            session.push(.update(tracker.contact(id: id, position: point, timestamp: from + 0.21, touching: false, pressure: 0.5,
                                                 tool: .dropper, source: .mouse)))
            session.push(.ended(id: id, timestamp: from + 0.21))
        }
        stroke.forEach(session.push)
        try session.run(until: 3.6)
        return try session.render(width: 960, height: 540).map { Float(Float16(bitPattern: $0)) }
    }

    static func difference(_ a: [Float], _ b: [Float]) -> Double {
        zip(a, b).reduce(0) { $0 + Double(abs($1.0 - $1.1)) }
    }

    // MARK: Tests

    /// A hand contact moving 600 px/s at 30 fps has a real velocity (it was zero before H1).
    @Test func handVelocityIsReal() {
        let touches = Self.handEvents(tool: .finger).compactMap { event -> Contact? in
            if case let .update(contact) = event, contact.touching { return contact }
            return nil
        }
        let middle = touches.filter { $0.timestamp > Self.strokeStart + 0.6 && $0.timestamp < Self.strokeStart + 1.0 }
        let speeds = middle.map { Double($0.velocity.x) }
        print("H1-VELOCITY hands at 30 fps mid-stroke: \(speeds.map { String(format: "%.0f", $0) }.joined(separator: " ")) px/s")
        #expect(!middle.isEmpty)
        #expect(middle.allSatisfy { abs(Double($0.velocity.x) - Self.travel) < 0.2 * Self.travel && abs($0.velocity.y) < 30 })
        // The camera's frames alone (as sent before H1): 33 ms apart, longer than the estimator's
        // 24 ms window, so the velocity stays zero. That was the cause.
        var estimator = VelocityEstimator()
        for contact in middle where Self.frameTimes.contains(contact.timestamp) {
            estimator.update(contact.position, at: contact.timestamp)
        }
        #expect(estimator.velocity == .zero)
        // Every millisecond along the path, as the mouse.
        let gaps = zip(touches, touches.dropFirst()).map { $1.timestamp - $0.timestamp }
        #expect(gaps.allSatisfy { $0 > 0 && $0 <= HandContacts.sampleInterval + 1e-9 })
        // The pinch's pressure is the trackpad's range: 0.6 here, strength 1.0 like the mouse.
        #expect(touches.allSatisfy { abs($0.pressure - 0.6) < 1e-5 })
    }

    /// The Finger with hands changes each material as the same mouse drag does.
    @Test(arguments: ["water", "honey", "oil-on-water", "marbling", "suminagashi", "watercolour-paper", "rice-paper", "silk",
                      "canvas", "linen"])
    func fingerMatchesTheMouse(_ materialID: String) throws {
        let hand = Self.handEvents(tool: .finger)
        let mouse = Self.mouseEvents(along: hand, tool: .finger)
        let still = try Self.picture(materialID, stroke: [])
        let byHand = try Self.picture(materialID, stroke: hand)
        let byMouse = try Self.picture(materialID, stroke: mouse)
        let mouseChange = Self.difference(byMouse, still)
        let handChange = Self.difference(byHand, still)
        let apart = Self.difference(byHand, byMouse)
        let share = mouseChange > 0 ? apart / mouseChange : (apart == 0 ? 0 : .infinity)
        print("H1-FINGER \(materialID): mouse change \(String(format: "%.1f", mouseChange)), hands change "
            + "\(String(format: "%.1f", handChange)), apart \(String(format: "%.1f", apart)) (\(String(format: "%.4f", share)) of the mouse's)")
        if mouseChange > 0 {
            #expect(handChange > 0)
            #expect(share <= Self.tolerance)
            #expect(byHand == byMouse)
        } else {
            // Where the mouse's Finger changes nothing (canvas and linen, where it is not a tool,
            // and silk, whose water has no flow pass to push), hands change nothing either.
            #expect(handChange == 0)
        }
        // Wherever the Finger is a tool on a material that moves, it moves it.
        if Tool.finger.works(on: MaterialLibrary().material(id: materialID).params), materialID != "silk" {
            #expect(mouseChange > 0)
        }
    }

    /// Step RP2: on paper the Finger smudges wet paint. A round-brush stroke is laid (as
    /// `inkLayingToolsStillWork` lays it), runs 1 s, then the Finger drags across it with the mouse;
    /// the picture must differ from the same scene without the Finger.
    /// (Watercolour paper only. Rice paper takes the brush's water in at once, so the Finger has
    /// nothing to push there: `ricePaperTakesBrushWaterAtOnce`, step RP3.)
    @Test(arguments: ["watercolour-paper"])
    func fingerSmudgesPaintOnPaper(_ materialID: String) throws {
        let brush = Self.handEvents(tool: .brush(.round)).compactMap { event -> Contact? in
            if case let .update(contact) = event { return contact }
            return nil
        }
        let fingerStart = (brush.map(\.timestamp).max() ?? Self.strokeStart + 1.7) + 1.0
        // The Finger crosses the stroke where the brush laid it (the hand's path, not `start`: the
        // hands' mapping places it), down the middle of its length, 300 px tall, over 0.5 s.
        let laid = brush.filter(\.touching).map(\.position)
        let middle = laid.reduce(SIMD2<Float>.zero, +) / Float(max(laid.count, 1))
        var tracker = ContactTracker()
        let x = middle.x, top = middle.y - 150
        var finger: [ContactEvent] = (0...500).map { ms in
            .update(tracker.contact(id: 7, position: SIMD2(x, top + 300 * Float(ms) / 500), timestamp: fingerStart + Double(ms) * 0.001,
                                    touching: true, pressure: 0.5, tool: .finger, source: .mouse))
        }
        finger.append(.update(tracker.contact(id: 7, position: SIMD2(x, top + 300), timestamp: fingerStart + 0.501, touching: false,
                                              pressure: 0.5, tool: .finger, source: .mouse)))
        finger.append(.ended(id: 7, timestamp: fingerStart + 0.501))
        func scene(_ extra: [ContactEvent]) throws -> (picture: [Float], water: Double) {
            let session = try OffscreenSession(definition: MaterialLibrary().material(id: materialID))
            Self.handEvents(tool: .brush(.round)).forEach(session.push)
            try session.run(until: fingerStart)
            let water = try session.surfaceFields(pigments: false)?.totalWater ?? 0
            extra.forEach(session.push)
            try session.run(until: fingerStart + 2.0)
            return (try session.render(width: 960, height: 540).map { Float(Float16(bitPattern: $0)) }, water)
        }
        let without = try scene([]), with = try scene(finger)
        let change = Self.difference(with.picture, without.picture)
        print("RP2-SMUDGE \(materialID): stroke centre \(middle), water when the Finger lands \(String(format: "%.1f", with.water)), "
            + "change \(String(format: "%.1f", change))")
        #expect(change > 0)
    }

    /// Step RP3: rice paper takes a brush stroke's water in at once (intended, true to the
    /// material), so a Finger cannot push it. 1 s after the same round-brush stroke its standing
    /// water is under 15% of watercolour paper's (RP3 measured 258.5 against 2669.3, 9.7%). The
    /// Finger still moves rice paper's standing water where there is some: a drag through the
    /// dropper's wet dabs changes the picture.
    @Test func ricePaperTakesBrushWaterAtOnce() throws {
        let brush = Self.handEvents(tool: .brush(.round))
        let after = (brush.compactMap { event -> Double? in
            if case let .update(contact) = event { return contact.timestamp }
            return nil
        }.max() ?? Self.strokeStart + 1.7) + 1.0
        func standing(_ materialID: String) throws -> Double {
            let session = try OffscreenSession(definition: MaterialLibrary().material(id: materialID))
            brush.forEach(session.push)
            try session.run(until: after)
            return try session.surfaceFields(pigments: false)?.totalWater ?? 0
        }
        let rice = try standing("rice-paper"), watercolour = try standing("watercolour-paper")
        let share = rice / max(watercolour, .ulpOfOne)
        let finger = Self.mouseEvents(along: Self.handEvents(tool: .finger), tool: .finger)
        let change = Self.difference(try Self.picture("rice-paper", stroke: finger), try Self.picture("rice-paper", stroke: []))
        print("RP3-RICE standing water 1 s after the brush: rice \(String(format: "%.1f", rice)), watercolour "
            + "\(String(format: "%.1f", watercolour)) (\(String(format: "%.1f", 100 * share)) %); Finger through the dabs changes "
            + "\(String(format: "%.1f", change))")
        #expect(watercolour > 0)
        #expect(share < 0.15)
        #expect(change > 0)
    }

    /// The Dropper with hands still drops ink (water) and the round brush still lays paint
    /// (watercolour paper).
    @Test(arguments: [("water", Tool.dropper), ("watercolour-paper", Tool.brush(.round))])
    func inkLayingToolsStillWork(_ materialID: String, _ tool: Tool) throws {
        let empty = try OffscreenSession(definition: MaterialLibrary().material(id: materialID))
        try empty.run(until: 3.6)
        let session = try OffscreenSession(definition: MaterialLibrary().material(id: materialID))
        Self.handEvents(tool: tool).forEach(session.push)
        try session.run(until: 3.6)
        let laid: Double
        if let fields = try session.surfaceFields(), let before = try empty.surfaceFields() {
            let pigment = fields.pigmentTotals, base = before.pigmentTotals
            laid = (pigment.inWater + pigment.settled - base.inWater - base.settled).sum()
        } else {
            laid = try session.inkTotal().density.reduce(0) { $0 + Double($1) }
                - (try empty.inkTotal().density.reduce(0) { $0 + Double($1) })
        }
        print("H1-\(tool.name) \(materialID): laid \(String(format: "%.1f", laid))")
        #expect(laid > 0)
    }
}
