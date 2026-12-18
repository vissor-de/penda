import Foundation
import Testing
@testable import PendaEngine
import PendaScenes

/// Step 3.60: canvas determinism, the scene identity on every material, and the quality tiers.
@Suite("Quality tiers", .serialized, .gpuHeavy)
struct QualityTierTests {
    /// The 12 materials of the undo cases, each with its standard scene (the one the tiers are
    /// measured on): the definition, the scene and a short name.
    struct Standard: CustomStringConvertible, Sendable {
        let name: String
        let definition: MaterialDefinition
        let scene: String
        var description: String { name }
    }

    static let library = MaterialLibrary()
    static let standards: [Standard] = [
        Standard(name: "water", definition: library.material(id: "water"), scene: "drops"),
        Standard(name: "honey", definition: library.material(id: "honey"), scene: "fold"),
        Standard(name: "ink in water", definition: library.material(id: "water"), scene: "stir"),
        Standard(name: "milk in tea", definition: library.material(id: "milk-in-tea"), scene: "milk-in-tea"),
        Standard(name: "oil on water", definition: library.material(id: "oil-on-water"), scene: "oil"),
        Standard(name: "marbling", definition: library.material(id: "marbling"), scene: "marbling"),
        Standard(name: "suminagashi", definition: library.material(id: "suminagashi"), scene: "suminagashi"),
        Standard(name: "watercolour paper", definition: library.material(id: "watercolour-paper"), scene: "strokes"),
        Standard(name: "rice paper", definition: library.material(id: "rice-paper"), scene: "rice-strokes"),
        Standard(name: "silk", definition: library.material(id: "silk"), scene: "silk"),
        Standard(name: "canvas", definition: library.material(id: "canvas"), scene: "canvas-strokes"),
        Standard(name: "linen", definition: library.material(id: "linen"), scene: "linen"),
    ]

    /// The display's drawable on this Mac (as the paper frame bench draws).
    static let drawable = (width: 3024, height: 1964)

    /// A session of `definition` at `tier` with `scene` played to `seconds`.
    static func played(_ definition: MaterialDefinition, scene name: String, tier: QualityTier = .high,
                       seconds: Double) throws -> OffscreenSession {
        let scene = try #require(Scenes.scene(named: name))
        let session = try OffscreenSession(definition: definition)
        session.quality = tier
        try SceneMeasures.play(scene, on: session, times: [seconds]) { _, _ in }
        return session
    }

    // MARK: - Part 1: determinism

    /// Target 1: every canvas and linen scene and undo case gives the same full state hash on 3
    /// consecutive runs.
    @Test func canvasIsDeterministic() throws {
        var failures: [String] = []
        for name in Scenes.canvasNames + ["linen", "linen-drybrush"] {
            let scene = try #require(Scenes.scene(named: name))
            let end = min(scene.frameTimes.max() ?? 8, 8)
            let definition = Self.library.material(id: scene.materialID)
            let hashes = try (0..<3).map { _ in try Self.played(definition, scene: name, seconds: end).stateHash() }
            print("CANVAS-DETERMINISM \(name): \(hashes.map { $0.prefix(12) })")
            if Set(hashes).count != 1 { failures.append(name) }
        }
        for item in UndoTests.cases where ["canvas", "linen"].contains(item.name) {
            let hashes = try (0..<3).map { _ in
                let session = try OffscreenSession(definition: item.definition)
                try session.run(until: 0.25)
                try UndoTests.play(session, item.tools)
                return try session.stateHash()
            }
            print("CANVAS-DETERMINISM undo \(item.name): \(hashes.map { $0.prefix(12) })")
            if Set(hashes).count != 1 { failures.append("undo \(item.name)") }
        }
        #expect(failures.isEmpty, "differing between runs: \(failures)")
    }

    /// Each of the 12 materials' standard scene run twice ends in the same full state hash.
    @Test(arguments: standards)
    func sceneIdentityAllMaterials(_ item: Standard) throws {
        let scene = try #require(Scenes.scene(named: item.scene))
        let end = min(scene.frameTimes.max() ?? 8, 8)
        let first = try Self.played(item.definition, scene: item.scene, seconds: end).stateHash()
        let second = try Self.played(item.definition, scene: item.scene, seconds: end).stateHash()
        print("SCENE-TWICE \(item.name) (\(item.scene), \(end) s): \(first.prefix(16)) \(second.prefix(16))")
        #expect(first == second)
    }

    // MARK: - Part 2: tiers

    /// Balanced runs the same simulation as High: on each of the 12 materials, three gestures (the
    /// undo cases': brushes, knife, pen, pencil, blotter, resist, dropper, finger, comb) played as
    /// the app plays them, frames of two steps whose input is processed at once
    /// (ContactProcessor.processSteps) against frames of one step, end in the same full state hash.
    @Test(arguments: UndoTests.cases)
    func balancedMatchesHigh(_ item: UndoTests.Case) throws {
        func play(_ tier: QualityTier) throws -> String {
            let session = try OffscreenSession(definition: item.definition)
            session.quality = tier
            func run(until target: Double) throws {
                while session.time + OffscreenSession.timeStep / 2 < target { try session.stepFrame() }
            }
            try run(until: 0.25)
            let paths: [(SIMD2<Float>, SIMD2<Float>)] = [
                (SIMD2(1500, 900), SIMD2(2100, 1000)), (SIMD2(1800, 700), SIMD2(1900, 1400)), (SIMD2(1300, 1200), SIMD2(2300, 1250)),
            ]
            for (index, (tool, slot)) in item.tools.enumerated() {
                session.inkSlot = slot
                let (from, to) = paths[index]
                UndoTests.gesture(session, id: UInt64(index + 1), tool: tool, from: from, to: tool == .dropper ? from : to)
                try run(until: session.time + 0.6)
            }
            #expect(abs(session.time - 2.05) < 0.01)
            return try session.stateHash()
        }
        let high = try play(.high), balanced = try play(.balanced)
        print("BALANCED-IDENTITY \(item.name): High \(high.prefix(16)) Balanced \(balanced.prefix(16))")
        #expect(high == balanced)
    }

    /// One measure per material of what must be kept (ink, pigment, paint, colour areas), for
    /// comparing Efficient with High; and the canvas's pickup balance.
    static func kept(_ session: OffscreenSession) throws -> Double {
        if session.marbling != nil {
            return try session.marblingAreas(margin: 200).dropFirst().reduce(0, +)
        }
        if let fields = try session.surfaceFields() {
            return PaperMeasures.totalPigment(fields)
        }
        if let paint = try session.paintFields() {
            return paint.thickness.reduce(0) { $0 + Double($1) }
        }
        return try (0..<4).reduce(0) { $0 + (try session.inkCentre(slot: $1)?.total ?? 0) }
    }

    /// The conservation limit each material's own tests use (the canvas: its pickup balance).
    static func keptLimit(_ item: Standard) -> Double {
        switch item.name {
        case "honey", "oil on water", "suminagashi": 0.02
        case "canvas", "linen": 0.03
        default: 0.01
        }
    }

    /// Mean SSIM of two pictures' luminance (display-encoded), over 8×8 windows.
    static func ssim(_ a: [UInt16], _ b: [UInt16], width: Int, height: Int) -> Double {
        func luma(_ pixels: [UInt16]) -> [Double] {
            (0..<(width * height)).map { index in
                let rgb = (0..<3).map { min(max(Double(Float(Float16(bitPattern: pixels[index * 4 + $0]))), 0), 1) }
                return pow(0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2], 1 / 2.2)
            }
        }
        let x = luma(a), y = luma(b)
        let c1 = 0.01 * 0.01, c2 = 0.03 * 0.03
        var total = 0.0, count = 0
        for wy in stride(from: 0, to: height - 7, by: 8) {
            for wx in stride(from: 0, to: width - 7, by: 8) {
                var mx = 0.0, my = 0.0
                for j in 0..<8 { for i in 0..<8 { let k = (wy + j) * width + wx + i; mx += x[k]; my += y[k] } }
                mx /= 64; my /= 64
                var vx = 0.0, vy = 0.0, cxy = 0.0
                for j in 0..<8 {
                    for i in 0..<8 {
                        let k = (wy + j) * width + wx + i
                        vx += (x[k] - mx) * (x[k] - mx); vy += (y[k] - my) * (y[k] - my); cxy += (x[k] - mx) * (y[k] - my)
                    }
                }
                vx /= 63; vy /= 63; cxy /= 63
                total += ((2 * mx * my + c1) * (2 * cxy + c2)) / ((mx * mx + my * my + c1) * (vx + vy + c2))
                count += 1
            }
        }
        return total / Double(max(count, 1))
    }

    /// Open (14-progress.md), checked in the timing suite. 3.60 listed five liquids and canvas too;
    /// its frame times counted overlapping command buffers twice (corrected at 3.61), and measured
    /// correctly only marbling's Balanced frame is over 12 ms (its evaluation while it strokes) and
    /// oil on water's is at the limit (11.8 to 12.1 ms between runs); only marbling's (evaluation)
    /// and watercolour paper's (substeps) Efficient share is over 55%.
    static let openBalancedCost: Set<String> = ["oil on water", "marbling"]
    static let openEfficientShare: Set<String> = ["marbling", "watercolour paper"]

    /// The scene's last input (contact, timed marker or wash), seconds.
    static func lastInput(_ scene: Scene) -> Double {
        max(scene.events.map(\.time).max() ?? 0, scene.markers.compactMap(\.time).max() ?? 0, scene.washes.map(\.time).max() ?? 0)
    }

    /// Target 2, per material. Efficient: stable (no NaN or infinity at 5 s and at the end), what
    /// must be kept (ink, pigment, colour areas; on canvas the pickup balance) within the
    /// material's own limit over the 2 s after the scene's last input (honey: beyond its fade), its
    /// picture at 5 s within SSIM 0.9 of High's. The tiers' frame costs are measured in the timing
    /// suite (`TimingTests.tierCosts`, step 3.61).
    @Test(arguments: standards)
    func qualityTiers(_ item: Standard) throws {
        let scene = try #require(Scenes.scene(named: item.scene))
        let high = try Self.played(item.definition, scene: item.scene, tier: .high, seconds: 5)
        let efficient = try Self.played(item.definition, scene: item.scene, tier: .efficient, seconds: 5)
        var nonFinite = try efficient.nonFiniteValues()
        let size = (width: 1280, height: 720)
        let pictureHigh = try high.render(width: size.width, height: size.height)
        let pictureEfficient = try efficient.render(width: size.width, height: size.height)
        let similarity = Self.ssim(pictureHigh, pictureEfficient, width: size.width, height: size.height)

        // Conservation over the 2 s after the last input, at Efficient.
        let start = Self.lastInput(scene) + 0.5
        // The scene's later events are still queued in the session; running on plays them.
        var kept: [Double] = []
        for time in [max(start, 5), max(start, 5) + 2] {
            try efficient.run(until: time)
            kept.append(try Self.kept(efficient))
        }
        nonFinite.merge(try efficient.nonFiniteValues()) { $0 + $1 }
        var change = kept[1] / max(kept[0], 1e-9) - 1
        if item.name == "honey" {
            // Honey's ink fades by design: beyond the fade (at Efficient's step).
            let fade = pow(1 / (1 + Double(item.definition.params.inkFade) * QualityTier.efficient.stepSeconds),
                           2 / QualityTier.efficient.stepSeconds)
            change = (1 + change) / fade - 1
        }
        var balance: Double?
        if let totals = try efficient.paintPickupTotals() {
            let lifted = Double(totals.lifted)
            balance = lifted > 0 ? abs(lifted - Double(totals.laid) - Double(totals.emptied) - Double(totals.carried)) / lifted : 0
        }

        print(String(format: "TIERS %@ (%@): Efficient non-finite %d, kept %+.2f%% over %.1f-%.1f s (limit %.0f%%)%@, SSIM %.3f",
                     item.name, item.scene, nonFinite.values.reduce(0, +), change * 100, max(start, 5), max(start, 5) + 2,
                     Self.keptLimit(item) * 100, balance.map { String(format: ", pickup balance %.2f%%", $0 * 100) } ?? "",
                     similarity))
        #expect(nonFinite.isEmpty, "non-finite values: \(nonFinite)")
        #expect(abs(change) <= Self.keptLimit(item))
        if let balance { #expect(balance <= Self.keptLimit(item)) }
        #expect(similarity >= 0.9)
    }

    // MARK: - Auto stepping

    /// Frames of `ms` every 1/rate s from `start` for `seconds`; the tier after each change.
    static func feed(_ auto: inout AutoQuality, ms: Double, from start: Double, seconds: Double, gesture: Bool = false,
                     changes: inout [(Double, QualityTier)]) -> Double {
        var time = start
        let end = start + seconds
        while time < end {
            if let change = auto.record(frameMs: ms, at: time, gestureActive: gesture) { changes.append((time, change.tier)) }
            time += 1 / Double(auto.tier.displayRate)
        }
        return time
    }

    @Test func autoTierStepping() {
        var auto = AutoQuality()
        var changes: [(Double, QualityTier)] = []
        #expect(auto.tier == .high && auto.isAuto)
        // Quick frames: stays at High.
        var t = Self.feed(&auto, ms: 3, from: 0, seconds: 5, changes: &changes)
        #expect(auto.tier == .high && changes.isEmpty)
        // Slow frames (8 ms > 7.5): down to Balanced once the 2 s window is over the limit.
        t = Self.feed(&auto, ms: 8, from: t, seconds: 3, changes: &changes)
        #expect(auto.tier == .balanced && changes.count == 1)
        // QL1: slower (16 ms, once past Efficient's old 15 ms limit) stays at Balanced, auto's floor.
        t = Self.feed(&auto, ms: 16, from: t, seconds: 3, changes: &changes)
        #expect(auto.tier == .balanced && changes.count == 1)
        // Quick at Balanced (under half of 16.7 ms), but only 20 s: no step up yet (hysteresis).
        t = Self.feed(&auto, ms: 5, from: t, seconds: 20, changes: &changes)
        #expect(auto.tier == .balanced && changes.count == 1)
        // A slow spell restarts the 30 s.
        t = Self.feed(&auto, ms: 10, from: t, seconds: 3, changes: &changes)
        t = Self.feed(&auto, ms: 5, from: t, seconds: 29, changes: &changes)
        #expect(auto.tier == .balanced)
        // 30 s and more of quick frames (under half of 16.7 ms and of High's 8.3 ms): up to High.
        t = Self.feed(&auto, ms: 3, from: t, seconds: 35, changes: &changes)
        #expect(auto.tier == .high && changes.count == 2)
        // Mid-gesture: the frames are slow, but nothing changes until the gesture ends.
        t = Self.feed(&auto, ms: 9, from: t, seconds: 4, gesture: true, changes: &changes)
        #expect(auto.tier == .high && changes.count == 2 && auto.pending?.tier == .balanced)
        t = Self.feed(&auto, ms: 9, from: t, seconds: 0.1, changes: &changes)
        #expect(auto.tier == .balanced && changes.count == 3)
        // Low Power Mode: never up to High.
        auto.lowPower = true
        t = Self.feed(&auto, ms: 2, from: t, seconds: 80, changes: &changes)
        #expect(auto.tier == .balanced)
        // Low Power Mode on at High: down to Balanced (between gestures).
        var atHigh = AutoQuality()
        var highChanges: [(Double, QualityTier)] = []
        atHigh.lowPower = true
        _ = Self.feed(&atHigh, ms: 2, from: 0, seconds: 0.5, gesture: true, changes: &highChanges)
        #expect(atHigh.tier == .high)
        _ = Self.feed(&atHigh, ms: 2, from: 0.5, seconds: 0.1, changes: &highChanges)
        #expect(atHigh.tier == .balanced)
        // Low Power Mode off: back up to High after 30 s of quick frames.
        auto.lowPower = false
        t = Self.feed(&auto, ms: 2, from: t, seconds: 33, changes: &changes)
        #expect(auto.tier == .high)
        // A locked tier holds whatever the frames, applied between gestures; unlocking returns to
        // auto, which leaves Efficient for Balanced at once (QL1).
        auto.lock(.efficient)
        #expect(!auto.isAuto)
        t = Self.feed(&auto, ms: 1, from: t, seconds: 0.5, gesture: true, changes: &changes)
        #expect(auto.tier == .high)
        t = Self.feed(&auto, ms: 1, from: t, seconds: 60, changes: &changes)
        #expect(auto.tier == .efficient)
        auto.lock(nil)
        #expect(auto.isAuto)
        t = Self.feed(&auto, ms: 1, from: t, seconds: 0.1, changes: &changes)
        #expect(auto.tier == .balanced)
        // The tiers' settings.
        #expect(QualityTier.high.stepsPerFrame == 1 && QualityTier.balanced.stepsPerFrame == 2 && QualityTier.efficient.stepsPerFrame == 1)
        #expect(QualityTier.efficient.stepSeconds == 1.0 / 60 && QualityTier.balanced.stepSeconds == FluidSimulation.timeStep)
        print("AUTO-TIER changes: \(changes.map { String(format: "%.1f s → %@", $0.0, $0.1.rawValue) })")
    }
}
