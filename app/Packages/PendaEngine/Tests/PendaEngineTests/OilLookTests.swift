import Foundation
@testable import PendaEngine
import PendaScenes
import simd
import Testing

/// Steps OL1 and OL2: oil looks like oil. Lone drops stay round, a drop of another colour inside a
/// body stays its own lens, the rim is brighter than the body, the seam between merged colours has
/// no line, small bodies have no dark band, the pearl's highlight reads, and with OL1 off every old
/// pin comes back.
@Suite("OilLookTests", .serialized, .gpuHeavy)
@MainActor
struct OilLookTests {
    static let library = MaterialLibrary()

    /// Plays `name` to its frame.
    static func played(_ name: String) throws -> OffscreenSession {
        let scene = try #require(Scenes.scene(named: name))
        let session = try OffscreenSession(definition: library.material(id: scene.materialID),
                                           canvas: scene.canvas ?? OffscreenSession.canvas)
        try SceneMeasures.play(scene, on: session, times: [scene.defaultSeconds]) { _, _ in }
        return session
    }

    // MARK: Roundness

    /// Each lone drop's edge (oil fraction ½) along 180 rays from its centroid: the largest
    /// deviation from the mean radius, over the mean radius, under 3% at 6 s.
    @Test func loneDropsStayRound() throws {
        // OL0: OL1 is off by default; these measure it, so they turn it on.
        OilLook.ol1 = true
        defer { OilLook.ol1 = false }
        let session = try Self.played("ol1-lone")
        let field = try session.inkTotal()
        for drop in Scenes.ol1Lone {
            let shape = OilShape.outOfRound(field: field, canvas: session.canvasSize, centre: drop.centre,
                                            searchRadius: drop.r * 1.6)
            print(String(format: "OL1 lone r %.0f: mean radius %.2f px, min %.2f, max %.2f, out-of-round %.2f%%",
                         drop.r, shape.mean, shape.min, shape.max, 100 * shape.outOfRound))
            #expect(abs(shape.mean - drop.r) < 0.05 * drop.r)
            #expect(shape.outOfRound < 0.03, "r \(drop.r)")
        }
    }

    // MARK: Drops inside drops

    /// The ice-blue drops inside the pearl body at 6 s: each centre is ice blue and a ring just
    /// outside it is pearl, with the change from one to the other within a few px of its edge.
    @Test func iceDropsStaySeparateLenses() throws {
        // OL0: OL1 is off by default; these measure it, so they turn it on.
        OilLook.ol1 = true
        defer { OilLook.ol1 = false }
        let session = try Self.played("ol1-oil-night")
        #expect(session.oilCarried)
        let fields = try session.liquidFields()
        let canvas = session.canvasSize
        func k(_ p: SIMD2<Float>) -> SIMD3<Float> {
            let x = min(max(Int(p.x * Float(fields.width) / Float(canvas.width)), 0), fields.width - 1)
            let y = min(max(Int(p.y * Float(fields.height) / Float(canvas.height)), 0), fields.height - 1)
            let i = (y * fields.width + x) * 4
            let v = (0..<4).map { Float(Float16(bitPattern: fields.ink[i + $0])) }
            return SIMD3(v[0], v[1], v[2]) / max(v[3], 1e-4)
        }
        func absorbance(_ hex: String) -> SIMD3<Float> {
            let colour = PaintColour(hexString: hex, materialID: "oil-on-water")!.linear
            return SIMD3(-log(max(colour.x, 0.02)), -log(max(colour.y, 0.02)), -log(max(colour.z, 0.02)))
        }
        let ice = absorbance(Scenes.bc1Ice), pearl = absorbance(Scenes.bc1Pearl)
        for drop in Scenes.ol1IceDrops {
            // The drop's centre now: the ice-coloured texels' centroid near where it fell.
            var sum = SIMD2<Float>(0, 0), count: Float = 0
            for dy in stride(from: -drop.r * 2, through: drop.r * 2, by: 2) {
                for dx in stride(from: -drop.r * 2, through: drop.r * 2, by: 2) {
                    let p = drop.centre + SIMD2(dx, dy)
                    if simd_length(k(p) - ice) < 0.25 * simd_length(ice - pearl) { sum += p; count += 1 }
                }
            }
            #expect(count > 0, "ice drop r \(drop.r) is there")
            let centre = count > 0 ? sum / count : drop.centre
            let inner = k(centre)
            let shares = (0..<16).map { index -> Float in
                let angle = Float(index) * .pi / 8
                let p = centre + (drop.r + 10) * SIMD2(cos(angle), sin(angle))
                return simd_length(k(p) - pearl) / simd_length(ice - pearl)
            }
            let iceShare = simd_length(inner - pearl) / simd_length(ice - pearl)
            print(String(format: "OL1 ice r %.0f at (%.0f, %.0f): ice share at centre %.2f, pearl ring max ice share %.2f",
                         drop.r, centre.x, centre.y, iceShare, shares.max() ?? 0))
            #expect(iceShare > 0.85, "ice r \(drop.r): its centre is ice blue")
            #expect((shares.max() ?? 1) < 0.15, "ice r \(drop.r): pearl just outside, not mixed")
        }
    }

    // MARK: Rim

    /// In ol1-oil-night, a rim pixel of the rose body (on its edge, away from the stir) is lighter
    /// than the body's centre.
    @Test func rimIsBrighterThanTheCentre() throws {
        // OL0: OL1 is off by default; these measure it, so they turn it on.
        OilLook.ol1 = true
        defer { OilLook.ol1 = false }
        let session = try Self.played("ol1-oil-night")
        let canvas = session.canvasSize
        let pixels = try session.render(width: canvas.width, height: canvas.height)
        let field = try session.inkTotal()
        let centre = Scenes.bc2Rose.centre
        // Along the ray toward the upper left: the last pixel with oil past ½ is the rim's.
        let direction = simd_normalize(SIMD2<Float>(-1, -1))
        var edge = centre
        for t in stride(from: Float(0), through: Scenes.bc2Rose.r * 1.5, by: 0.5) {
            let p = centre + t * direction
            let fx = min(Int(p.x * Float(field.width) / Float(canvas.width)), field.width - 1)
            let fy = min(Int(p.y * Float(field.height) / Float(canvas.height)), field.height - 1)
            if field.density[fy * field.width + fx] < 0.5 { break }
            edge = p
        }
        func luminance(_ p: SIMD2<Float>) -> Double { BaseColourTests.luminance(pixels, Int(p.y) * canvas.width + Int(p.x)) }
        // The brightest pixel within 3 px inside the edge, against the mean of the centre's 9 × 9.
        let rim = (0...6).map { luminance(edge - Float($0) * 0.5 * direction) }.max() ?? 0
        var centreSum = 0.0
        for dy in -4...4 { for dx in -4...4 { centreSum += luminance(centre + SIMD2(Float(dx), Float(dy))) } }
        let middle = centreSum / 81
        print(String(format: "OL1 rose rim luminance %.3f at (%.0f, %.0f); centre %.3f", rim, edge.x, edge.y, middle))
        #expect(rim > middle)
    }

    // MARK: Step OL2

    /// The scene played and rendered, with its oil field (rgb Σ K φ, a φ) for colour lookups.
    @MainActor struct Played {
        let session: OffscreenSession
        let pixels: [UInt16]
        let fields: (width: Int, height: Int, ink: [UInt16], scatter: [UInt16]?)

        var canvas: GridSize { session.canvasSize }

        func luminance(_ p: SIMD2<Float>) -> Double {
            let x = min(max(Int(p.x), 0), canvas.width - 1), y = min(max(Int(p.y), 0), canvas.height - 1)
            return BaseColourTests.luminance(pixels, y * canvas.width + x)
        }

        /// The oil fraction and colour (absorbance) per unit of oil at canvas px `p`.
        func oil(_ p: SIMD2<Float>) -> (phi: Float, k: SIMD3<Float>) {
            let x = min(max(Int(p.x * Float(fields.width) / Float(canvas.width)), 0), fields.width - 1)
            let y = min(max(Int(p.y * Float(fields.height) / Float(canvas.height)), 0), fields.height - 1)
            let i = (y * fields.width + x) * 4
            let v = (0..<4).map { Float(Float16(bitPattern: fields.ink[i + $0])) }
            return (v[3], SIMD3(v[0], v[1], v[2]) / max(v[3], 1e-4))
        }

        /// Whether there is water within `radius` of `p` (16 directions).
        func waterNear(_ p: SIMD2<Float>, radius: Float) -> Bool {
            (0..<16).contains { index in
                let angle = Float(index) * .pi / 8
                return oil(p + radius * SIMD2(cos(angle), sin(angle))).phi < 0.5
            }
        }
    }

    static func playedWithPixels(_ name: String) throws -> Played {
        let session = try played(name)
        let canvas = session.canvasSize
        return Played(session: session, pixels: try session.render(width: canvas.width, height: canvas.height),
                      fields: try session.liquidFields())
    }

    static func absorbance(_ hex: String) -> SIMD3<Float> {
        let colour = PaintColour(hexString: hex, materialID: "oil-on-water")!.linear
        return SIMD3(-log(max(colour.x, 0.02)), -log(max(colour.y, 0.02)), -log(max(colour.z, 0.02)))
    }

    /// Across the gold and pearl junction in ol1-oil-night (away from the water), no pixel is
    /// darker than both body colours beside it (24 px each side) by more than 6%: no seam line.
    @Test func seamHasNoLine() throws {
        // OL0: OL1 is off by default; these measure it, so they turn it on.
        OilLook.ol1 = true
        defer { OilLook.ol1 = false }
        let played = try Self.playedWithPixels("ol1-oil-night")
        let gold = Self.absorbance(Scenes.bc1Gold), pearl = Self.absorbance(Scenes.bc1Pearl)
        func isGold(_ k: SIMD3<Float>) -> Bool { simd_length(k - gold) < simd_length(k - pearl) }
        // The line of centres, pearl to gold, and the first contact on it.
        let across = simd_normalize(Scenes.bc2Gold.centre - Scenes.bc2Pearl.centre)
        let along = SIMD2(-across.y, across.x)
        let contact = Scenes.bc2Pearl.centre + Scenes.bc2Pearl.r * across
        var checked = 0, worst = 0.0
        for offset in stride(from: Float(-140), through: 140, by: 6) {
            // Find where pearl turns gold, walking across the junction.
            var seam: SIMD2<Float>?
            var last: Bool?
            for t in stride(from: Float(-80), through: 80, by: 1) {
                let p = contact + offset * along + t * across
                let o = played.oil(p)
                guard o.phi >= 0.5 else { last = nil; continue }
                let here = isGold(o.k)
                if last == false, here { seam = p; break }
                last = here
            }
            guard let seam else { continue }
            let pearlSide = seam - 24 * across, goldSide = seam + 24 * across
            guard !played.waterNear(seam, radius: 40), !played.waterNear(pearlSide, radius: 24),
                  !played.waterNear(goldSide, radius: 24) else { continue }
            let floor = min(played.luminance(pearlSide), played.luminance(goldSide))
            for t in stride(from: Float(-20), through: 20, by: 1) {
                let dip = 1 - played.luminance(seam + t * across) / floor
                worst = max(worst, dip)
                #expect(dip <= 0.06, "seam at (\(Int(seam.x)), \(Int(seam.y))) + \(t): \(dip)")
            }
            checked += 1
        }
        print(String(format: "OL2 seam: %d crossings checked, darkest %.1f%% below both sides", checked, 100 * worst))
        #expect(checked >= 10)
    }

    /// In ol2-small the drops under r 24 render exactly the same with the dark band switched off:
    /// they have none. The r 100 drop has one.
    @Test func smallBodiesHaveNoDarkBand() throws {
        // OL0: OL1 is off by default; these measure it, so they turn it on.
        OilLook.ol1 = true
        defer { OilLook.ol1 = false }
        let session = try Self.played("ol2-small")
        let canvas = session.canvasSize
        let with = try session.render(width: canvas.width, height: canvas.height)
        OilLook.darkBand = false
        defer { OilLook.darkBand = true }
        let without = try session.render(width: canvas.width, height: canvas.height)
        for drop in Scenes.ol2Small {
            var differing = 0, total = 0
            let reach = Int(drop.r + 6)
            for dy in -reach...reach {
                for dx in -reach...reach {
                    let x = Int(drop.centre.x) + dx, y = Int(drop.centre.y) + dy
                    let i = (y * canvas.width + x) * 4
                    total += 1
                    if (0..<3).contains(where: { with[i + $0] != without[i + $0] }) { differing += 1 }
                }
            }
            print("OL2 small r \(drop.r): \(differing) of \(total) px change without the dark band")
            if drop.r < 24 {
                #expect(differing == 0, "r \(drop.r) has a dark band")
            } else {
                #expect(differing > 100, "r \(drop.r) has its dark band")
            }
        }
    }

    /// The pearl body's middle is at least 0.04 darker (luminance) than its highlight.
    @Test func pearlHighlightReads() throws {
        // OL0: OL1 is off by default; these measure it, so they turn it on.
        OilLook.ol1 = true
        defer { OilLook.ol1 = false }
        let played = try Self.playedWithPixels("ol1-oil-night")
        let pearl = Self.absorbance(Scenes.bc1Pearl)
        let centre = Scenes.bc2Pearl.centre
        var middle = 0.0
        for dy in -4...4 { for dx in -4...4 { middle += played.luminance(centre + SIMD2(Float(dx), Float(dy))) } }
        middle /= 81
        // The brightest pearl pixel well inside the body (away from its rim and other colours).
        var highlight = 0.0, at = centre
        for y in stride(from: centre.y - 340, through: centre.y + 340, by: 2) {
            for x in stride(from: centre.x - 340, through: centre.x + 340, by: 2) {
                let p = SIMD2(x, y)
                guard simd_distance(p, centre) < 340 else { continue }
                let o = played.oil(p)
                guard o.phi > 0.5, simd_length(o.k - pearl) < 0.1 else { continue }
                let value = played.luminance(p)
                guard value > highlight, !played.waterNear(p, radius: 20) else { continue }
                let clear = (0..<16).allSatisfy { index -> Bool in
                    let angle = Float(index) * .pi / 8
                    let q = played.oil(p + 20 * SIMD2(cos(angle), sin(angle)))
                    return simd_length(q.k - pearl) < 0.1
                }
                if clear { highlight = value; at = p }
            }
        }
        print(String(format: "OL2 pearl: middle %.3f, highlight %.3f at (%.0f, %.0f)", middle, highlight, at.x, at.y))
        #expect(middle <= highlight - 0.04)
    }

    // MARK: Pins

    /// Step OL0: with the shipped default (OL1 off) the oil scene comes back to the pre-OL1 pin.
    @Test func oilPinWithTheDefault() throws {
        #expect(!OilLook.ol1)
        let scene = try #require(Scenes.scene(named: "oil"))
        let session = try OffscreenSession(definition: Self.library.material(id: scene.materialID))
        session.options = ToolOptions()
        try SceneMeasures.play(scene, on: session, times: [min(scene.frameTimes.max() ?? 8, 8)]) { _, _ in }
        #expect(try session.settleForPin())
        let hash = try session.stateHash()
        let expected = try #require(PinnedHashes.scenes.first { $0.scene == "oil" }?.hash)
        let before = try #require(PinnedHashes.beforeOL1.first { $0.scene == "oil" }?.hash)
        print("OL0 oil pin: \(hash) (pre-OL1 \(hash == before ? "match" : "MISMATCH"))")
        #expect(hash == expected && hash == before)
    }

    /// With OL1 off (shading, roundness and drops inside drops), every pinned scene's state comes
    /// back exactly as before OL1.
    @Test(arguments: PinnedHashes.scenes.map(\.scene))
    func oldPinsWithOL1Off(_ name: String) throws {
        OilLook.ol1 = false
        let scene = try #require(Scenes.scene(named: name))
        let end = min(scene.frameTimes.max() ?? 8, 8)
        let session = try OffscreenSession(definition: Self.library.material(id: scene.materialID))
        session.options = ToolOptions()
        try SceneMeasures.play(scene, on: session, times: [end]) { _, _ in }
        #expect(try session.settleForPin())
        let expected = try #require(PinnedHashes.beforeOL1.first { $0.scene == name }?.hash)
        let hash = try session.stateHash()
        print("OL1 off \(name): \(hash)")
        #expect(hash == expected, "\(name)")
    }
}

/// How round an oil body is, from an oil amount field.
enum OilShape {
    /// The edge radius (φ = ½) along 180 rays from the body's centroid within
    /// `searchRadius` of `centre`; out-of-round is the largest deviation from the mean radius over
    /// the mean radius.
    static func outOfRound(field: (width: Int, height: Int, density: [Float]), canvas: GridSize, centre: SIMD2<Float>,
                           searchRadius: Float) -> (mean: Float, min: Float, max: Float, outOfRound: Float, centre: SIMD2<Float>) {
        let sx = Float(field.width) / Float(canvas.width), sy = Float(field.height) / Float(canvas.height)
        // The sharpened edge is a tanh profile about a texel wide: atanh(2φ − 1) is linear in the
        // distance across it, so interpolating that (not φ) places the edge (its zero) to a
        // fraction of a texel, where interpolating φ itself steps with the grid.
        func level(_ v: Float) -> Float { atanh(min(max(2 * v - 1, -0.995), 0.995)) }
        func distance(_ p: SIMD2<Float>) -> Float {
            let x = p.x * sx - 0.5, y = p.y * sy - 0.5
            let x0 = max(min(Int(floor(x)), field.width - 2), 0), y0 = max(min(Int(floor(y)), field.height - 2), 0)
            let fx = min(max(x - Float(x0), 0), 1), fy = min(max(y - Float(y0), 0), 1)
            let a = level(field.density[y0 * field.width + x0]), b = level(field.density[y0 * field.width + x0 + 1])
            let c = level(field.density[(y0 + 1) * field.width + x0]), d = level(field.density[(y0 + 1) * field.width + x0 + 1])
            return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
        }
        func value(_ p: SIMD2<Float>) -> Float {
            let x = p.x * sx - 0.5, y = p.y * sy - 0.5
            let x0 = max(min(Int(floor(x)), field.width - 2), 0), y0 = max(min(Int(floor(y)), field.height - 2), 0)
            let fx = min(max(x - Float(x0), 0), 1), fy = min(max(y - Float(y0), 0), 1)
            let a = field.density[y0 * field.width + x0], b = field.density[y0 * field.width + x0 + 1]
            let c = field.density[(y0 + 1) * field.width + x0], d = field.density[(y0 + 1) * field.width + x0 + 1]
            return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
        }
        // The centre: the centroid of the body itself (φ ≥ ½), whose edge is measured; a faint
        // trail of oil (φ under ½) does not pull it.
        var sum = SIMD2<Float>(0, 0), weight: Float = 0
        for y in stride(from: centre.y - searchRadius, through: centre.y + searchRadius, by: 0.5) {
            for x in stride(from: centre.x - searchRadius, through: centre.x + searchRadius, by: 0.5) {
                let p = SIMD2(x, y)
                guard simd_distance(p, centre) <= searchRadius, value(p) >= 0.5 else { continue }
                sum += p
                weight += 1
            }
        }
        let middle = weight > 0 ? sum / weight : centre
        let radii = (0..<180).map { index -> Float in
            let angle = Float(index) * 2 * .pi / 180
            let direction = SIMD2(cos(angle), sin(angle))
            var last = distance(middle)
            var t: Float = 0.25
            while t <= searchRadius {
                let v = distance(middle + t * direction)
                if last >= 0 && v < 0 { return t - 0.25 * (0 - v) / max(last - v, 1e-6) }
                last = v
                t += 0.25
            }
            return searchRadius
        }
        let mean = radii.reduce(0, +) / Float(radii.count)
        let low = radii.min() ?? 0, high = radii.max() ?? 0
        return (mean, low, high, max(high - mean, mean - low) / max(mean, 1e-6), middle)
    }
}
