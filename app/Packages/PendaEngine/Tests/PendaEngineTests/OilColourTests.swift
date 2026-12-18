import Foundation
import PendaScenes
import simd
import Testing
@testable import PendaEngine

/// Step C5d (docs/16 section 4, option C): oil on water carries any number of colours. Its field
/// holds rgb = Σ K φ (each oil's absorbance times its amount) and a = φ once a colour that is not
/// one of its own oils is picked; until then it is the four slots, bit for bit.
@Suite("OilColourTests", .serialized, .gpuHeavy)
struct OilColourTests {
    static let definition = MaterialLibrary().material(id: "oil-on-water")
    typealias Picture = CarriedInkTests.Picture
    typealias Fields = CarriedInkTests.Fields
    static var renderSize: (width: Int, height: Int) { CarriedInkTests.renderSize }

    static func session() throws -> OffscreenSession {
        let session = try OffscreenSession(definition: definition)
        try session.run(until: 0.1)
        return session
    }

    static func pick(_ session: OffscreenSession, _ hex: UInt32) {
        session.setPaintColour(PaintColour(hex: hex, materialID: definition.id))
    }

    static func slots(_ session: OffscreenSession) throws -> LiquidSlotAllocator {
        try #require(session.liquidSlots)
    }

    /// One dropper drop of oil at `point` (canvas px), then `settle` seconds.
    static func drop(_ session: OffscreenSession, id: UInt64, at point: SIMD2<Float>, settle: Double = 0.3) throws {
        try LiquidColourTests.drop(session, id: id, at: point, settle: settle)
    }

    /// The sixteen colours around the hue circle (Scenes.oilColours, as the preview), none an
    /// oil's own.
    static func hueColours() -> [UInt32] {
        let own = Set(definition.inks.map { $0.colorHex & 0xFF_FFFF })
        return Scenes.oilColours.compactMap { UInt32($0.dropFirst(), radix: 16) }.filter { !own.contains($0) }
    }

    /// The point of drop `index` in a 4 × 4 grid (canvas px).
    static func gridPoint(_ index: Int, canvas: GridSize) -> SIMD2<Float> {
        SIMD2(Float(canvas.width) * (Float(index % 4) + 0.5) / 4, Float(canvas.height) * (Float(index / 4) + 0.5) / 4)
    }

    /// A render pixel's position for canvas point `point`.
    static func pixel(_ point: SIMD2<Float>, canvas: GridSize) -> (x: Int, y: Int) {
        (Int(point.x / Float(canvas.width) * Float(renderSize.width)), Int(point.y / Float(canvas.height) * Float(renderSize.height)))
    }

    // MARK: - The presenter's maths (Present.metal, oilFragment and trayBottom)

    static func latticeHash(_ x: Int32, _ y: Int32) -> Float {
        var h = UInt32(bitPattern: x) &* 0x8da6_b343 ^ UInt32(bitPattern: y) &* 0xd816_3841
        h ^= h >> 16; h = h &* 0x7feb_352d; h ^= h >> 15; h = h &* 0x846c_a68b; h ^= h >> 16
        return Float(h >> 8) * (1 / 16_777_216) * 2 - 1
    }

    static func valueNoise(_ p: SIMD2<Float>) -> Float {
        let i = p.rounded(.down), f = p - i
        let u = f * f * (3 - 2 * f)
        let c = SIMD2<Int32>(Int32(i.x), Int32(i.y))
        let top = simd_mix(latticeHash(c.x, c.y), latticeHash(c.x + 1, c.y), u.x)
        let bottom = simd_mix(latticeHash(c.x, c.y + 1), latticeHash(c.x + 1, c.y + 1), u.x)
        return simd_mix(top, bottom, u.y)
    }

    /// The tray's bottom at canvas px `px`, with the water's tint.
    static func water(_ session: OffscreenSession, px: SIMD2<Float>, toLight: SIMD2<Float>) -> SIMD3<Float> {
        let material = session.material
        let canvas = SIMD2(Float(session.canvasSize.width), Float(session.canvasSize.height))
        let uv = px / canvas
        var colour = LinearColor.linearDisplayP3(srgb: material.mediumColor) * pow(1 + material.backgroundGradient * (1 - 2 * uv.y), 2.2)
        let reach = 0.5 * (abs(toLight.x) + abs(toLight.y))
        colour *= 1 + 0.05 * min(max(0.5 + 0.5 * simd_dot(uv - 0.5, toLight) / reach, 0), 1)
        let mottle = 0.55 * valueNoise(px / 420) + 0.3 * valueNoise(px / 170 + 17.3) + 0.15 * valueNoise(px / 70 - 41.7)
        colour *= 1 + InkPresenter.trayMottling * mottle
        return colour * simd_mix(SIMD3<Float>(repeating: 1), SIMD3(0.93, 0.97, 1), SIMD3(repeating: InkPresenter.waterTint))
    }

    static func lamp(_ session: OffscreenSession, px: SIMD2<Float>) -> Float {
        let canvas = SIMD2(Float(session.canvasSize.width), Float(session.canvasSize.height))
        let lamp = (px - canvas * SIMD2(0.42, 0.3)) / Float(session.canvasSize.shortSide)
        return InkPresenter.trayReflection * exp(-simd_dot(lamp, lamp) * 1.2)
    }

    /// The field bilinear at `uv`, clamped to the edge, as the sampler reads it.
    static func sample(_ fields: Fields, _ uv: SIMD2<Float>) -> SIMD4<Float> {
        let u = uv.x * Float(fields.width) - 0.5, v = uv.y * Float(fields.height) - 0.5
        let x0 = Int(u.rounded(.down)), y0 = Int(v.rounded(.down))
        let fx = u - Float(x0), fy = v - Float(y0)
        let top = fields.ink(x0, y0) * (1 - fx) + fields.ink(x0 + 1, y0) * fx
        let bottom = fields.ink(x0, y0 + 1) * (1 - fx) + fields.ink(x0 + 1, y0 + 1) * fx
        return top * (1 - fy) + bottom * fy
    }

    /// The lens height's cubic B-spline sample at `uv` (smoothSample).
    static func smoothSample(_ lens: (width: Int, height: Int, heights: [Float]), _ uv: SIMD2<Float>) -> Float {
        func weights(_ v: Float) -> SIMD4<Float> {
            let n = SIMD4<Float>(1, 2, 3, 4) - v
            let s = n * n * n
            let x = s.x, y = s.y - 4 * s.x, z = s.z - 4 * s.y + 6 * s.x
            return SIMD4(x, y, z, 6 - x - y - z) / 6
        }
        let coord = uv * SIMD2(Float(lens.width), Float(lens.height)) - 0.5
        let base = coord.rounded(.down), f = coord - base
        let wx = weights(f.x), wy = weights(f.y)
        var sum: Float = 0
        for j in 0..<4 {
            for i in 0..<4 {
                let x = min(max(Int(base.x) + i - 1, 0), lens.width - 1), y = min(max(Int(base.y) + j - 1, 0), lens.height - 1)
                sum += wx[i] * wy[j] * lens.heights[y * lens.width + x]
            }
        }
        return sum
    }

    static func gamma(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(pow(min(max(c.x, 0), 1), 1 / 2.2), pow(min(max(c.y, 0), 1), 1 / 2.2), pow(min(max(c.z, 0), 1), 1 / 2.2))
    }

    /// The carried oil picture at a render pixel by the presenter's maths (flat light: no grain),
    /// from the field, the lens height and the dither the empty tray `background` shows there.
    static func expected(_ session: OffscreenSession, background: Picture, fields: Fields,
                         lens: (width: Int, height: Int, heights: [Float]), pixel: (x: Int, y: Int)) throws -> SIMD3<Float> {
        let oil = try #require(session.material.oil)
        let angle = session.material.light.directionDegrees * .pi / 180
        let toLight = SIMD2(cos(angle), sin(angle))
        let canvas = SIMD2(Float(session.canvasSize.width), Float(session.canvasSize.height))
        let uv = SIMD2((Float(pixel.x) + 0.5) / Float(renderSize.width), (Float(pixel.y) + 0.5) / Float(renderSize.height))
        let px = uv * canvas
        let texel = SIMD2(1 / Float(fields.width), 1 / Float(fields.height))

        let density = simd_max(sample(fields, uv), .zero)
        let phi = density.w
        let cover = min(max(phi, 0), 1)
        let step = SIMD2(2 / Float(lens.width), 2 / Float(lens.height))
        var h: Float = 0, slope = SIMD2<Float>.zero
        if cover > 0 {
            h = smoothSample(lens, uv)
            let hx = smoothSample(lens, uv + SIMD2(step.x, 0)) - smoothSample(lens, uv - SIMD2(step.x, 0))
            let hy = smoothSample(lens, uv + SIMD2(0, step.y)) - smoothSample(lens, uv - SIMD2(0, step.y))
            slope = SIMD2(hx, hy) / (2 * step * canvas)
        }
        let offset = session.material.refraction * InkPresenter.lensRefractionPixels * InkPresenter.lensRelief * slope * cover
        let water = Self.water(session, px: px + offset, toLight: toLight)
        var colour = water
        if cover > 1e-3 {
            let k = SIMD3(density.x, density.y, density.z) / max(phi, 1e-6)
            let tint = SIMD3(exp(-k.x), exp(-k.y), exp(-k.z))
            let absorbance = simd_min(k, SIMD3(repeating: 3.912_023))
            let thickness = InkPresenter.lensFilm + (1 - InkPresenter.lensFilm) * h
            let through = absorbance * (-oil.lensDepth * thickness)
            var lensColour = water * SIMD3(exp(through.x), exp(through.y), exp(through.z))
            lensColour = simd_mix(lensColour, tint * simd_dot(water, SIMD3(0.2126, 0.7152, 0.0722)),
                                  SIMD3(repeating: oil.lensBody * thickness))
            lensColour *= 1 + InkPresenter.lensGlow * h
            var around: Float = 0
            for n in 0..<8 {
                let a = Float(n) * .pi / 4
                around += min(max(sample(fields, uv + 3 * texel * SIMD2(cos(a), sin(a))).w, 0), 1)
            }
            let t = min(max((cover - 0.6) / 0.4, 0), 1)
            let ring = t * t * (3 - 2 * t) * min(max(1.6 * (1 - around / 8), 0), 1)
            lensColour *= 1 - oil.edgeDarkening * ring
            colour = simd_mix(water, lensColour, SIMD3(repeating: cover))
        }
        let r = sample(fields, uv + SIMD2(texel.x, 0)).w, l = sample(fields, uv - SIMD2(texel.x, 0)).w
        let d = sample(fields, uv + SIMD2(0, texel.y)).w, t = sample(fields, uv - SIMD2(0, texel.y)).w
        let grad = 0.5 * SIMD2(r - l, d - t)
        let steep = simd_length(grad)
        if steep > 1e-3 {
            let edge = pow(min(max(steep / 0.45, 0), 1), 2)
            let facing = min(max(simd_dot(-grad / steep, toLight), 0), 1)
            colour += oil.rimBrightness * edge * (0.15 + 0.85 * facing * facing)
        }
        colour += lamp(session, px: px)
        // The dither: the empty tray shows it (its own colour is the water and the lamp).
        let empty = Self.water(session, px: px, toLight: toLight) + lamp(session, px: px)
        let noise = gamma(background.linear(pixel.x, pixel.y)) - gamma(empty)
        let shown = simd_max(gamma(colour) + noise, .zero)
        return SIMD3(pow(shown.x, 2.2), pow(shown.y, 2.2), pow(shown.z, 2.2))
    }

    static func lens(_ session: OffscreenSession) throws -> (width: Int, height: Int, heights: [Float]) {
        let lens = try #require(try session.oilLens())
        return (lens.width, lens.height, lens.heights)
    }

    // MARK: - Pins

    /// The `oil` pin holds, and picking oil's own colours never converts: drops laid after each
    /// pick are those of its slot, bit for bit.
    @Test func pinsAreUnchanged() throws {
        let scene = try #require(Scenes.scene(named: "oil"))
        let pinned = try OffscreenSession(definition: Self.definition)
        pinned.options = ToolOptions()
        try SceneMeasures.play(scene, on: pinned, times: [min(scene.frameTimes.max() ?? 8, 8)]) { _, _ in }
        let expected = try #require(PinnedHashes.scenes.first { $0.scene == "oil" }?.hash)
        let hash = try pinned.stateHash()
        print("C5D-PINS oil \(hash == expected ? "unchanged" : "CHANGED") \(hash)")
        #expect(hash == expected)
        #expect(try Self.slots(pinned).carried == false)

        func run(picking: Bool) throws -> (hash: String, carried: Bool, statuses: [PaintColourStatus]) {
            let session = try Self.session()
            var statuses: [PaintColourStatus] = []
            for (slot, ink) in Self.definition.inks.prefix(4).enumerated() {
                if picking {
                    Self.pick(session, ink.colorHex & 0xFF_FFFF)
                    statuses.append(session.paintColourStatus)
                } else {
                    session.inkSlot = slot
                }
                try Self.drop(session, id: UInt64(slot + 1), at: Self.gridPoint(slot * 5, canvas: session.canvasSize))
            }
            try session.run(until: session.time + 1)
            return (try session.stateHash(), try Self.slots(session).carried, statuses)
        }
        let plain = try run(picking: false), picked = try run(picking: true)
        print("C5D-PINS pigment picks: carried \(picked.carried), same state \(plain.hash == picked.hash)")
        #expect(!picked.carried)
        #expect(picked.statuses.allSatisfy { $0 == .exact })
        #expect(plain.hash == picked.hash)
    }

    // MARK: - Conversion

    /// The oil scene, converted mid-run: where a pixel's oil is one oil only, the picture moves by
    /// at most 0.2 sRGB steps (the half-float rounding of Σ K φ and the sampler's filtering).
    @Test func conversionKeepsSingleColourOil() throws {
        let scene = try #require(Scenes.scene(named: "oil"))
        let session = try OffscreenSession(definition: Self.definition)
        try SceneMeasures.play(scene, on: session, times: [3]) { _, _ in }
        let before = try Picture(session)
        let slotsBefore = try Fields(session)
        Self.pick(session, 0x5B2A86)
        let slots = try Self.slots(session)
        #expect(slots.carried && slots.fieldCarried && session.oilCarried)
        #expect(session.paintColourStatus == .exact)
        let after = try Picture(session)

        // Per dye texel: −1 no oil, the slot of a single oil (every other below 0.1% of φ), 4 mixed.
        let w = slotsBefore.width, hgt = slotsBefore.height
        var id = [Int](repeating: -1, count: w * hgt)
        for y in 0..<hgt {
            for x in 0..<w {
                let v = slotsBefore.ink(x, y)
                let phi = v.sum()
                guard phi > 1e-4 else { continue }
                let top = (0..<4).max { v[$0] < v[$1] } ?? 0
                id[y * w + x] = (0..<4).allSatisfy { $0 == top || v[$0] <= 1e-3 * phi } ? top : 4
            }
        }
        // A pixel counts as single-colour when every texel within 5 (the ring's and rim's reach and
        // the bilinear footprint) holds no oil or the same single oil.
        let reach = 5
        var low = [Int](repeating: 5, count: w * hgt), high = [Int](repeating: -1, count: w * hgt)
        for i in 0..<(w * hgt) where id[i] >= 0 { low[i] = id[i]; high[i] = id[i] }
        for pass in 0..<2 {
            var newLow = low, newHigh = high
            for y in 0..<hgt {
                for x in 0..<w {
                    var lo = 5, hi = -1
                    for o in -reach...reach {
                        let xx = pass == 0 ? min(max(x + o, 0), w - 1) : x, yy = pass == 1 ? min(max(y + o, 0), hgt - 1) : y
                        lo = min(lo, low[yy * w + xx]); hi = max(hi, high[yy * w + xx])
                    }
                    newLow[y * w + x] = lo; newHigh[y * w + x] = hi
                }
            }
            low = newLow; high = newHigh
        }
        var single: Float = 0, mixed: Float = 0, counted = 0
        for y in 0..<Self.renderSize.height {
            for x in 0..<Self.renderSize.width {
                let i = (y * Self.renderSize.width + x) * 4
                let tx = min(x * w / Self.renderSize.width, w - 1), ty = min(y * hgt / Self.renderSize.height, hgt - 1)
                let pure = high[ty * w + tx] < 4 && (high[ty * w + tx] < 0 || low[ty * w + tx] == high[ty * w + tx])
                if pure && high[ty * w + tx] >= 0 { counted += 1 }
                guard after.raw[i] != before.raw[i] || after.raw[i + 1] != before.raw[i + 1] || after.raw[i + 2] != before.raw[i + 2] else { continue }
                let e = CarriedInkTests.step(after.linear(x, y), before.linear(x, y))
                if pure { single = max(single, e) } else { mixed = max(mixed, e) }
            }
        }
        print("C5D-CONVERSION single-colour oil moves by at most \(single) sRGB steps over \(counted) oil pixels; where oils mix \(mixed) steps (linear mix of colours in slots, mean absorbance carried)")
        #expect(counted > 1000)
        #expect(single <= 0.2)
    }

    // MARK: - Colours

    /// Sixteen drops in sixteen colours around the hue circle: every pick is exact, and each drop's
    /// centre reads back the presenter's maths for its field within 2 sRGB steps.
    @Test func sixteenColoursReadBack() throws {
        let session = try Self.session()
        let background = try Picture(session)
        let colours = Self.hueColours()
        #expect(Set(colours).count == 16)
        let canvas = session.canvasSize
        for (index, hex) in colours.enumerated() {
            Self.pick(session, hex)
            #expect(session.paintColourStatus == .exact, "\(String(hex, radix: 16))")
            try Self.drop(session, id: UInt64(index + 1), at: Self.gridPoint(index, canvas: canvas))
        }
        #expect(session.oilCarried)
        try session.run(until: session.time + 2)
        let picture = try Picture(session)
        let fields = try Fields(session)
        let lens = try Self.lens(session)
        var worst: Float = 0
        for (index, hex) in colours.enumerated() {
            let pixel = Self.pixel(Self.gridPoint(index, canvas: canvas), canvas: canvas)
            let expected = try Self.expected(session, background: background, fields: fields, lens: lens, pixel: pixel)
            let error = CarriedInkTests.step(picture.linear(pixel.x, pixel.y), expected)
            let v = fields.sampleInk(pixel)
            let k = InkPresenter.oilAbsorbance(PaintColour(hex: hex, materialID: Self.definition.id).inkSlot())
            worst = max(worst, error)
            #expect(v.w > 0.9, "drop \(index) φ \(v.w)")
            #expect(simd_reduce_max(simd_abs(SIMD3(v.x, v.y, v.z) / v.w - k)) <= 0.01 * max(simd_reduce_max(k), 1),
                    "drop \(index) K \(SIMD3(v.x, v.y, v.z) / v.w) of \(k)")
            #expect(error <= 2, "#\(String(hex, radix: 16)) drop \(index) at \(pixel): \(error) steps")
        }
        print("C5D-SIXTEEN worst \(worst) sRGB steps against the presenter's maths")
    }

    /// After drop 1, fifteen more colours and 120 frames: drop 1's own region (its inner 60% of
    /// radius, away from the others) stays within 1 sRGB step.
    @Test func noRecolouring() throws {
        let session = try Self.session()
        let canvas = session.canvasSize
        let colours = Self.hueColours()
        Self.pick(session, colours[0])
        try Self.drop(session, id: 1, at: Self.gridPoint(0, canvas: canvas), settle: 3)
        let before = try Picture(session)
        let fieldsBefore = try Fields(session)
        for index in 1..<16 {
            Self.pick(session, colours[index])
            try Self.drop(session, id: UInt64(index + 1), at: Self.gridPoint(index, canvas: canvas), settle: 0.1)
        }
        for _ in 0..<120 { try session.stepFrame() }
        let after = try Picture(session)
        let centre = Self.pixel(Self.gridPoint(0, canvas: canvas), canvas: canvas)
        // Drop 1's own region: its inner 60% of radius (the rim, ring and edge move with its size,
        // which the oil's balance changes a little as the later drops settle; its colour does not).
        var inside = 0
        for y in max(centre.y - 120, 0)..<(centre.y + 120) {
            for x in max(centre.x - 120, 0)..<(centre.x + 120) where fieldsBefore.sampleInk((x, y)).w >= 0.5 { inside += 1 }
        }
        let radius = (Float(inside) / .pi).squareRoot()
        var worst: Float = 0, counted = 0
        for y in max(centre.y - 120, 0)..<(centre.y + 120) {
            for x in max(centre.x - 120, 0)..<(centre.x + 120) {
                let dx = Float(x - centre.x), dy = Float(y - centre.y)
                guard (dx * dx + dy * dy).squareRoot() <= 0.6 * radius else { continue }
                counted += 1
                worst = max(worst, CarriedInkTests.step(after.linear(x, y), before.linear(x, y)))
            }
        }
        print("C5D-NO-RECOLOUR drop 1 (radius \(radius) px) moves by at most \(worst) sRGB steps over \(counted) pixels of its inner 60% after 15 drops and 120 frames")
        #expect(counted > 200)
        #expect(worst <= 1)
    }

    /// One drop left alone for 20 s: its overall colour (Σ rgb / Σ a) within 0.1% of where it began,
    /// and its worst texel (oil at half and more) within 2 sRGB steps of its own colour.
    @Test func hueHoldsForTwentySeconds() throws {
        let session = try Self.session()
        let hex: UInt32 = 0x2E9E5B
        Self.pick(session, hex)
        let point = SIMD2(Float(session.canvasSize.width) / 2, Float(session.canvasSize.height) / 2)
        try Self.drop(session, id: 1, at: point, settle: 0.5)
        let k = InkPresenter.oilAbsorbance(PaintColour(hex: hex, materialID: Self.definition.id).inkSlot())
        func overall() throws -> (colour: SIMD3<Double>, worst: Float, counted: Int) {
            let fields = try Fields(session)
            var sum = SIMD4<Double>.zero, worst: Float = 0, counted = 0
            let own = SIMD3(exp(-k.x), exp(-k.y), exp(-k.z))
            for y in 0..<fields.height {
                for x in 0..<fields.width {
                    let v = fields.ink(x, y)
                    guard v.w > 0 else { continue }
                    sum += SIMD4<Double>(v)
                    guard v.w >= 0.5 else { continue }
                    counted += 1
                    let c = SIMD3(v.x, v.y, v.z) / v.w
                    worst = max(worst, CarriedInkTests.step(SIMD3(exp(-c.x), exp(-c.y), exp(-c.z)), own))
                }
            }
            return (SIMD3(sum.x, sum.y, sum.z) / sum.w, worst, counted)
        }
        let start = try overall()
        try session.run(until: session.time + 20)
        let end = try overall()
        let drift = simd_reduce_max(simd_abs(end.colour - start.colour) / simd_max(simd_abs(start.colour), SIMD3(repeating: 1e-6)))
        print("C5D-HUE overall colour moved \(drift * 100)% in 20 s; worst texel \(end.worst) sRGB steps of \(end.counted) (at start \(start.worst))")
        #expect(end.counted > 100)
        #expect(drift <= 0.001)
        #expect(end.worst <= 2)
    }
}
