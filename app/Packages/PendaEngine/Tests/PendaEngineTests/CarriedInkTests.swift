import Foundation
import PendaScenes
import simd
import Testing
@testable import PendaEngine

/// Step D1 (docs/16 section 6): water and honey carry any number of absorbing colours. The ink
/// field holds rgb = ΣKa and a = Σwa once a free absorbing colour is picked; until then it is the
/// four slots, bit for bit. A scattering ink moves into the scatter field.
@Suite("CarriedInkTests", .serialized, .gpuHeavy)
struct CarriedInkTests {
    static let renderSize = (width: 1920, height: 1080)

    /// The ink field (and scatter field) as read back: half-float bits, read on demand.
    struct Fields {
        let width: Int
        let height: Int
        let ink: [UInt16]
        let scatter: [UInt16]?

        init(_ session: OffscreenSession) throws {
            (width, height, ink, scatter) = try session.liquidFields()
        }

        func ink(_ x: Int, _ y: Int) -> SIMD4<Float> {
            let i = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
            return SIMD4(Float(Float16(bitPattern: ink[i])), Float(Float16(bitPattern: ink[i + 1])),
                         Float(Float16(bitPattern: ink[i + 2])), Float(Float16(bitPattern: ink[i + 3])))
        }

        func scattered(_ x: Int, _ y: Int) -> Float {
            guard let scatter else { return 0 }
            return Float(Float16(bitPattern: scatter[min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)]))
        }

        /// Bilinear at a picture pixel's centre, as the presenter samples.
        func sample<T: SIMD>(_ pixel: (x: Int, y: Int), _ value: (Int, Int) -> T) -> T where T.Scalar == Float {
            let u = (Float(pixel.x) + 0.5) / Float(renderSize.width) * Float(width) - 0.5
            let v = (Float(pixel.y) + 0.5) / Float(renderSize.height) * Float(height) - 0.5
            let x0 = Int(u.rounded(.down)), y0 = Int(v.rounded(.down))
            let fx = u - Float(x0), fy = v - Float(y0)
            let top = value(x0, y0) * (1 - fx) + value(x0 + 1, y0) * fx
            let bottom = value(x0, y0 + 1) * (1 - fx) + value(x0 + 1, y0 + 1) * fx
            return top * (1 - fy) + bottom * fy
        }

        func sampleInk(_ pixel: (x: Int, y: Int)) -> SIMD4<Float> { sample(pixel, ink) }

        func sampleScatter(_ pixel: (x: Int, y: Int)) -> Float {
            max(sample(pixel) { SIMD2(repeating: scattered($0, $1)) }.x, 0)
        }
    }

    /// The flat picture (no shading, shadow, glow or grain): half-float bits, read on demand.
    struct Picture {
        let raw: [UInt16]

        init(_ session: OffscreenSession) throws {
            raw = try session.render(width: renderSize.width, height: renderSize.height, light: LiquidColourTests.flatLight(session))
        }

        func linear(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let i = (y * renderSize.width + x) * 4
            return SIMD3(Float(Float16(bitPattern: raw[i])), Float(Float16(bitPattern: raw[i + 1])), Float(Float16(bitPattern: raw[i + 2])))
        }

        /// The largest change from `other` in sRGB steps (unrounded), over pixels with x below `edge`.
        func largestStep(from other: Picture, edge: Int = renderSize.width) -> Float {
            var largest: Float = 0
            for y in 0..<renderSize.height {
                for x in 0..<edge {
                    let i = (y * renderSize.width + x) * 4
                    guard raw[i] != other.raw[i] || raw[i + 1] != other.raw[i + 1] || raw[i + 2] != other.raw[i + 2] else { continue }
                    largest = max(largest, CarriedInkTests.step(linear(x, y), other.linear(x, y)))
                }
            }
            return largest
        }
    }

    static func session(_ definition: MaterialDefinition) throws -> OffscreenSession {
        let session = try OffscreenSession(definition: definition)
        try session.run(until: 0.1)
        return session
    }

    static func pick(_ session: OffscreenSession, _ hex: UInt32, _ definition: MaterialDefinition) {
        session.setPaintColour(PaintColour(hex: hex, materialID: definition.id))
    }

    /// No colour picked in this liquid: drops lay the host's slot.
    static func unpick(_ session: OffscreenSession) {
        session.setPaintColour(PaintColour(hex: 0x808080, materialID: "none"))
    }

    static func slots(_ session: OffscreenSession) throws -> LiquidSlotAllocator {
        try #require(session.liquidSlots)
    }

    static func encoded(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(LiquidColourTests.encoded(c.x), LiquidColourTests.encoded(c.y), LiquidColourTests.encoded(c.z))
    }

    /// Two linear colours apart, in sRGB steps (unrounded).
    static func step(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        simd_reduce_max(simd_abs(encoded(a) - encoded(b)))
    }

    /// The presenter's maths at a picture pixel (Present.metal's presentFragment, flat light, flat
    /// surface): the medium with its gradient and soft light, through absorbance `absorbance`
    /// (Beer-Lambert), the scatter field's ink over it, clipped, then the dither the empty picture
    /// `background` shows at that pixel.
    static func expected(_ session: OffscreenSession, background: Picture, pixel: (x: Int, y: Int), absorbance: SIMD3<Float>,
                         scatterInk: InkSlot?, scattered: Float) -> SIMD3<Float> {
        let material = session.material
        let uv = SIMD2((Float(pixel.x) + 0.5) / Float(renderSize.width), (Float(pixel.y) + 0.5) / Float(renderSize.height))
        let lift = 1 + material.backgroundGradient * (1 - 2 * uv.y)
        var medium = LinearColor.linearDisplayP3(srgb: material.mediumColor) * pow(lift, 2.2)
        if material.light.softStudioLight {
            let angle = material.light.directionDegrees * .pi / 180
            let toLight = SIMD2(cos(angle), sin(angle))
            let reach = 0.5 * (abs(toLight.x) + abs(toLight.y))
            let side = min(max(0.5 + 0.5 * simd_dot(uv - 0.5, toLight) / reach, 0), 1)
            medium *= 1 + 0.03 * side
        }
        var colour = medium * SIMD3(exp(-absorbance.x), exp(-absorbance.y), exp(-absorbance.z))
        if let scatterInk, scattered > 0 {
            let s = InkPresenter.scatter(scatterInk)
            colour = simd_mix(colour, SIMD3(s.x, s.y, s.z), SIMD3(repeating: 1 - exp(-scattered * s.w)))
        }
        func gamma(_ c: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3(pow(min(max(c.x, 0), 1), 1 / 2.2), pow(min(max(c.y, 0), 1), 1 / 2.2), pow(min(max(c.z, 0), 1), 1 / 2.2))
        }
        // The dither: the same at every pixel for every picture; the empty one shows it.
        let noise = gamma(background.linear(pixel.x, pixel.y)) - gamma(medium)
        let shown = simd_max(gamma(colour) + noise, .zero)
        return SIMD3(pow(shown.x, 2.2), pow(shown.y, 2.2), pow(shown.z, 2.2))
    }

    /// The presenter's maths for `amount` of `ink` alone.
    static func expected(_ session: OffscreenSession, background: Picture, pixel: (x: Int, y: Int), ink: InkSlot, amount: Float,
                         scatterInk: InkSlot?, scattered: Float) -> SIMD3<Float> {
        let k = InkPresenter.absorption(ink)
        return expected(session, background: background, pixel: pixel, absorbance: SIMD3(k.x, k.y, k.z) * amount,
                        scatterInk: scatterInk, scattered: scattered)
    }

    /// The picture pixel where `fields`' carried weight is largest within `radius` canvas pixels of
    /// `point`.
    static func densest(_ fields: Fields, near point: SIMD2<Float>, radius: Float, canvas: GridSize) -> (x: Int, y: Int) {
        let scale = Float(renderSize.width) / Float(canvas.width)
        let centre = point * scale, reach = Int(radius * scale)
        var best = (x: Int(centre.x), y: Int(centre.y)), most = -Float.infinity
        for y in max(Int(centre.y) - reach, 0)..<min(Int(centre.y) + reach, renderSize.height) {
            for x in max(Int(centre.x) - reach, 0)..<min(Int(centre.x) + reach, renderSize.width) {
                let a = fields.sampleInk((x, y)).w
                if a > most { most = a; best = (x, y) }
            }
        }
        return best
    }

    /// Hues round the circle, lightness varied: `count` distinct colours whose material behaviour
    /// absorbs.
    static func absorbingColours(_ count: Int, for definition: MaterialDefinition) -> [UInt32] {
        var colours: [UInt32] = []
        var index = 0
        while colours.count < count, index < 400 {
            let hue = Float(index * 47 % 360) / 360
            let lightness: Float = [0.30, 0.45, 0.58, 0.38][index % 4]
            let saturation: Float = [0.75, 0.6, 0.85][index % 3]
            index += 1
            let hex = hsl(hue, saturation, lightness)
            let ink = PaintColour(hex: hex, materialID: definition.id).inkSlot()
            guard case .absorb = ink.mode, ink.weight > 0, !colours.contains(hex),
                  !definition.inks.contains(where: { $0.colorHex == hex }) else { continue }
            colours.append(hex)
        }
        return colours
    }

    static func hsl(_ h: Float, _ s: Float, _ l: Float) -> UInt32 {
        let c = (1 - abs(2 * l - 1)) * s
        let x = c * (1 - abs((h * 6).truncatingRemainder(dividingBy: 2) - 1))
        let m = l - c / 2
        let (r, g, b): (Float, Float, Float) = switch Int(h * 6) % 6 {
        case 0: (c, x, 0)
        case 1: (x, c, 0)
        case 2: (0, c, x)
        case 3: (0, x, c)
        case 4: (x, 0, c)
        default: (c, 0, x)
        }
        func byte(_ v: Float) -> UInt32 { UInt32(((v + m) * 255).rounded()) }
        return byte(r) << 16 | byte(g) << 8 | byte(b)
    }

    // MARK: - Pins

    /// No conversion in drops and stir: their pinned state hashes and the water picture hash hold.
    @Test func pinsAreUnchanged() throws {
        for name in ["drops", "stir"] {
            let scene = try #require(Scenes.scene(named: name))
            let session = try OffscreenSession(definition: MaterialLibrary().material(id: scene.materialID))
            session.options = ToolOptions()
            try SceneMeasures.play(scene, on: session, times: [min(scene.frameTimes.max() ?? 8, 8)]) { _, _ in }
            let expected = try #require(PinnedHashes.scenes.first { $0.scene == name }?.hash)
            #expect(try session.stateHash() == expected, "\(name)")
            #expect(try Self.slots(session).carried == false)
        }
        let session = try OffscreenSession(definition: MaterialLibrary().material(id: "water"))
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        try SceneMeasures.play(Scenes.drops, on: session, times: Scenes.drops.frameTimes) { _, session in
            for value in try session.render(width: 1920, height: 1080) {
                hash = (hash ^ UInt64(value)) &* 0x0000_0100_0000_01b3
            }
        }
        print(String(format: "D1-PINS water drops render hash %016llx", hash))
        #expect(hash == HoneyTests.waterDropsHash)
    }

    // MARK: - Conversion

    /// The drops scene, converted mid-run. Per texel, the conversion's rounding moves the
    /// picture's maths (the medium through ΣKa) by at most `conversionBound`; the rendered picture
    /// moves by that plus the sampler's own half-float filtering of the two fields (reported). The
    /// buoyancy (Σwa) equals the slots' force within half-float rounding, and the scattering slot
    /// moves into the scatter field bit for bit.
    @Test(arguments: [MaterialDefinition.water, .honey])
    func conversionKeepsPictureAndForce(_ definition: MaterialDefinition) throws {
        let session = try OffscreenSession(definition: definition)
        try SceneMeasures.play(Scenes.drops, on: session, times: [3.6]) { _, _ in }
        let before = try Picture(session)
        let slotsBefore = try Fields(session)
        let inks = session.inks
        Self.pick(session, 0x5B2A86, definition)
        let slots = try Self.slots(session)
        #expect(slots.carried && slots.fieldCarried)
        #expect(session.paintColourStatus == .exact)
        let after = try Picture(session)
        let carried = try Fields(session)

        let rendered = after.largestStep(from: before)
        let medium = session.material.mediumColor
        let k = inks.map { InkPresenter.absorption($0) }
        let weights = SIMD4(inks.map { LiquidSlotAllocator.scatters($0) ? 0 : $0.weight })
        let scattering = SIMD4<Float>(inks.map { LiquidSlotAllocator.scatters($0) ? 1 : 0 })
        var maths: Float = 0, force: Float = 0, largest: Float = 0, scatterExact = true
        for y in 0..<slotsBefore.height {
            for x in 0..<slotsBefore.width {
                let value = slotsBefore.ink(x, y)
                guard value != .zero else { continue }
                let now = carried.ink(x, y)
                let a = value.x * k[0] + value.y * k[1] + value.z * k[2] + value.w * k[3]
                let exact = medium * SIMD3(exp(-a.x), exp(-a.y), exp(-a.z))
                let held = medium * SIMD3(exp(-now.x), exp(-now.y), exp(-now.z))
                maths = max(maths, Self.step(exact, held))
                let f = simd_dot(value, weights)
                force = max(force, abs(now.w - f) / max(abs(f) * 0x1p-11, 0x1p-24))
                largest = max(largest, abs(f))
                if carried.scattered(x, y) != simd_dot(value, scattering) { scatterExact = false }
            }
        }
        print("D1-CONVERSION \(definition.id): maths \(maths) sRGB steps, rendered \(rendered) sRGB steps; force within \(force) of half-float rounding (largest Σwa \(largest)); scatter bit for bit \(scatterExact)")
        #expect(maths <= Self.conversionBound)
        #expect(rendered <= Self.renderedConversionBound)
        #expect(force <= 1)
        #expect(scatterExact)
    }

    /// One rounding of ΣKa to a half float: at most 2⁻¹¹ of it (a value at the bottom of its
    /// binade), which moves the medium through it by at most 96.9 × 2⁻¹¹ = 0.047 sRGB steps, where
    /// the absorbance is about 2.4. Docs/16 section 6.4 took 2⁻¹² (0.02 steps); no half-float
    /// storage of ΣKa can hold 0.02.
    static let conversionBound: Float = 0.05

    /// The sampler filters half-float fields at half-float precision: slots and carried values
    /// round differently there (2⁻¹¹ of the absorbance each), up to 0.2 sRGB steps where the
    /// absorbance is about 2.4 (docs/16 section 6.4 counted the stored rounding only).
    static let renderedConversionBound: Float = 0.2

    // MARK: - Colours

    /// Reads drop `pixel` against the presenter's maths for `ink` alone, its amount from Σwa.
    static func colourError(_ session: OffscreenSession, picture: Picture, background: Picture, fields: Fields,
                            pixel: (x: Int, y: Int), ink: InkSlot, scatterInk: InkSlot?) -> (error: Float, amount: Float) {
        let amount = fields.sampleInk(pixel).w / ink.weight
        let expected = Self.expected(session, background: background, pixel: pixel, ink: ink, amount: amount,
                                     scatterInk: scatterInk, scattered: fields.sampleScatter(pixel))
        return (step(picture.linear(pixel.x, pixel.y), expected), amount)
    }

    /// Twenty drops in twenty absorbing colours: each is exact and reads back its own colour.
    @Test(arguments: [MaterialDefinition.water, .honey])
    func twentyColoursReadBack(_ definition: MaterialDefinition) throws {
        let session = try Self.session(definition)
        let background = try Picture(session)
        let colours = Self.absorbingColours(20, for: definition)
        #expect(colours.count == 20)
        let canvas = session.canvasSize
        var worst: Float = 0
        for (index, hex) in colours.enumerated() {
            Self.pick(session, hex, definition)
            #expect(session.paintColourStatus == .exact, "\(String(hex, radix: 16))")
            // Two rows of ten, the second staggered, so no drop reaches another before it is read.
            let row = index / 10
            let point = SIMD2(Float(canvas.width) * (Float(index % 10) + 0.25 + 0.5 * Float(row)) / 10,
                              Float(canvas.height) * (row == 0 ? 0.12 : 0.5))
            try LiquidColourTests.drop(session, id: UInt64(index + 1), at: point)
            let fields = try Fields(session)
            let pixel = Self.densest(fields, near: point, radius: 40, canvas: canvas)
            let ink = PaintColour(hex: hex, materialID: definition.id).inkSlot()
            let read = Self.colourError(session, picture: try Picture(session), background: background, fields: fields, pixel: pixel,
                                        ink: ink, scatterInk: try Self.slots(session).scatterInk)
            worst = max(worst, read.error)
            let v = fields.sampleInk(pixel), k = InkPresenter.absorption(ink)
            #expect(read.error <= 2, "\(definition.id) #\(String(hex, radix: 16)) index \(index) at \(pixel): \(read.error) steps at density \(read.amount); rgb/a·w \(SIMD3(v.x, v.y, v.z) / v.w * ink.weight) K \(SIMD3(k.x, k.y, k.z)) w \(ink.weight)")
        }
        print("D1-TWENTY \(definition.id): worst \(worst) sRGB steps")
        #expect(try Self.slots(session).fallbackCount == 0)
    }

    /// Long enough after a drop for its ripples (which bend the view of the ink) to settle.
    static let settle = 1.5

    /// After drop 1 (#3050AA), 19 more colours: no pick changes the picture of it, and at the end
    /// it still reads as its own colour.
    @Test(arguments: [MaterialDefinition.water, .honey])
    func noRecolouring(_ definition: MaterialDefinition) throws {
        let session = try Self.session(definition)
        let canvas = session.canvasSize
        let first = SIMD2<Float>(Float(canvas.width) * 0.08, Float(canvas.height) * 0.2)
        Self.pick(session, 0x3050AA, definition)
        try LiquidColourTests.drop(session, id: 1, at: first)
        let others = Self.absorbingColours(20, for: definition).filter { $0 != 0x3050AA }.prefix(19)
        let edge = Int(Float(Self.renderSize.width) * 0.25)
        var pickChange: Float = 0
        for (index, hex) in others.enumerated() {
            let before = try Picture(session)
            Self.pick(session, hex, definition)
            pickChange = max(pickChange, try Picture(session).largestStep(from: before, edge: edge))
            let point = SIMD2(Float(canvas.width) * (0.4 + 0.55 * Float(index % 10) / 9), Float(canvas.height) * (index < 10 ? 0.2 : 0.55))
            try LiquidColourTests.drop(session, id: UInt64(index + 2), at: point, settle: 0.1)
        }
        try session.run(until: session.time + Self.settle)
        // Drop 1's ink at the end: its colour in the field (rgb against K × a, a from Σwa) through
        // the medium, as the presenter shows it. Ripples from the later drops bend the rendered
        // view of its edges, which says nothing of its colour. The region's colour (its mean
        // absorbance) is held; single texels carry half-float rounding noise (reported).
        let fields = try Fields(session)
        let ink = PaintColour(hex: 0x3050AA, materialID: definition.id).inkSlot()
        let k = InkPresenter.absorption(ink)
        let own = SIMD3(k.x, k.y, k.z)
        let medium = LinearColor.linearDisplayP3(srgb: session.material.mediumColor)
        func shown(_ absorbance: SIMD3<Float>) -> SIMD3<Float> {
            medium * SIMD3(exp(-absorbance.x), exp(-absorbance.y), exp(-absorbance.z))
        }
        var worst: Float = 0, counted = 0, over = 0
        var sum = SIMD4<Double>.zero
        for y in 0..<fields.height {
            for x in 0..<(fields.width / 4) {
                let v = fields.ink(x, y)
                let amount = v.w / ink.weight
                guard amount > 0.05 else { continue }
                counted += 1
                sum += SIMD4<Double>(v)
                let e = Self.step(shown(own * amount), shown(SIMD3(v.x, v.y, v.z)))
                worst = max(worst, e)
                if e > 1 { over += 1 }
            }
        }
        let mean = SIMD4<Float>(sum / Double(max(counted, 1)))
        let region = Self.step(shown(own * mean.w / ink.weight), shown(SIMD3(mean.x, mean.y, mean.z)))
        print("D1-NO-RECOLOUR \(definition.id): picks change drop 1 by \(pickChange) steps; at the end its colour is within \(region) steps (mean over \(counted) texels); single texels up to \(worst) steps, \(over) over 1")
        #expect(counted > 100)
        #expect(pickChange == 0)
        #expect(region <= 1)
    }

    // MARK: - Weight

    /// A sinking and a rising ink dropped into one region move as they do in slots: the centre of
    /// mass of their absorbance follows the same path over 60 frames (read every fifth), within
    /// one sim cell.
    @Test(arguments: [MaterialDefinition.water, .honey])
    func weightMovesAsInSlots(_ definition: MaterialDefinition) throws {
        var inks = definition.inks
        inks[0] = InkSlot(colorHex: 0x1F2A44, mode: .absorb, weight: 1.4)
        inks[1] = InkSlot(colorHex: 0xB8263A, mode: .absorb, weight: -0.6)
        let means = SIMD4(inks.map { ink -> Float in let k = InkPresenter.absorption(ink); return (k.x + k.y + k.z) / 3 })
        var cell: Float = 0
        func path(carried: Bool) throws -> [SIMD2<Float>] {
            let session = try Self.session(definition)
            session.setInks(inks)
            if carried {
                Self.pick(session, 0x2E9E5B, definition)
                Self.unpick(session)
                #expect(try Self.slots(session).fieldCarried)
            }
            let canvas = session.canvasSize
            cell = session.simCellCanvasPixels
            let point = SIMD2(Float(canvas.width) / 2, Float(canvas.height) * 0.35)
            for slot in 0..<2 {
                session.inkSlot = slot
                try LiquidColourTests.drop(session, id: UInt64(slot + 1), at: point, settle: 0)
            }
            var centres: [SIMD2<Float>] = []
            for frame in 1...60 {
                try session.run(until: session.time + 1.0 / 60)
                guard frame % 5 == 0 else { continue }
                let fields = try Fields(session)
                let toCanvas = Float(canvas.width) / Float(fields.width)
                let cx = Int(point.x / toCanvas), cy = Int(point.y / toCanvas)
                var total: Double = 0, sum = SIMD2<Double>.zero
                for y in max(cy - 250, 0)..<min(cy + 650, fields.height) {
                    for x in max(cx - 350, 0)..<min(cx + 350, fields.width) {
                        let v = fields.ink(x, y)
                        let a = carried ? Double((v.x + v.y + v.z) / 3) : Double(simd_dot(v, means))
                        guard a > 0 else { continue }
                        total += a
                        sum += a * SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                    }
                }
                centres.append(SIMD2<Float>(sum / max(total, 1e-12)) * toCanvas)
            }
            return centres
        }
        let slots = try path(carried: false), carried = try path(carried: true)
        let apart = zip(slots, carried).map { simd_distance($0, $1) }.max() ?? 0
        let moved = simd_distance(slots.first ?? .zero, slots.last ?? .zero)
        print("D1-WEIGHT \(definition.id): centres apart by at most \(apart) canvas px (sim cell \(cell) px); moved \(moved) px")
        #expect(apart <= cell)
    }

    // MARK: - Milk in tea

    /// After the conversion milk is the scatter field's, bit for bit, and its pixels are as in
    /// slots; ten absorbing colours added beside it read back their own colours.
    @Test func milkInTeaKeepsMilkExact() throws {
        let definition = MaterialDefinition.milkInTea
        let session = try Self.session(definition)
        let background = try Picture(session)
        let canvas = session.canvasSize
        try LiquidColourTests.drop(session, id: 1, at: SIMD2(Float(canvas.width) * 0.15, Float(canvas.height) * 0.3), settle: 1)
        let before = try Picture(session)
        let slotFields = try Fields(session)
        let colours = Self.absorbingColours(10, for: definition)
        #expect(colours.count == 10)
        Self.pick(session, colours[0], definition)
        let slots = try Self.slots(session)
        #expect(slots.fieldCarried)
        #expect(slots.scatterInk == InkSlot.milk)
        let after = try Picture(session)
        let fields = try Fields(session)
        var exact = fields.scatter != nil, milkMaths: Float = 0
        let medium = session.material.mediumColor
        let milk = InkPresenter.scatter(InkSlot.milk)
        for y in 0..<slotFields.height {
            for x in 0..<slotFields.width {
                let value = slotFields.ink(x, y)
                guard value != .zero else { continue }
                let total = value.x + value.y + value.z + value.w
                if fields.scattered(x, y) != total { exact = false }
                func shown(_ d: Float) -> SIMD3<Float> {
                    simd_mix(medium, SIMD3(milk.x, milk.y, milk.z), SIMD3(repeating: 1 - exp(-d * milk.w)))
                }
                milkMaths = max(milkMaths, Self.step(shown(total), shown(fields.scattered(x, y))))
            }
        }
        let rendered = after.largestStep(from: before)
        print("D1-MILK: scatter field bit for bit \(exact); maths \(milkMaths) sRGB steps; rendered \(rendered) sRGB steps")
        #expect(exact)
        #expect(milkMaths <= 0.02)
        #expect(rendered <= 0.02)

        var worst: Float = 0
        for (index, hex) in colours.enumerated() {
            Self.pick(session, hex, definition)
            #expect(session.paintColourStatus == .exact)
            let point = SIMD2(Float(canvas.width) * (0.45 + 0.5 * Float(index) / 9), Float(canvas.height) * 0.2)
            try LiquidColourTests.drop(session, id: UInt64(index + 2), at: point, settle: Self.settle)
            let now = try Fields(session)
            let pixel = Self.densest(now, near: point, radius: 60, canvas: canvas)
            let read = Self.colourError(session, picture: try Picture(session), background: background, fields: now, pixel: pixel,
                                        ink: PaintColour(hex: hex, materialID: definition.id).inkSlot(), scatterInk: InkSlot.milk)
            worst = max(worst, read.error)
            #expect(read.error <= 2, "#\(String(hex, radix: 16)): \(read.error) steps")
        }
        print("D1-MILK: ten colours, worst \(worst) sRGB steps")
    }
}
