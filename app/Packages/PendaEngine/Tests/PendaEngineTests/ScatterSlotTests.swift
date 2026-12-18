import Foundation
import simd
import Testing
@testable import PendaEngine

/// Step D2 (docs/16 section 6, step 2): water and honey hold four light-scattering colours at once.
/// The scatter field keeps its one r16Float slot until a second light colour is picked while the
/// first is in the liquid; then it widens to four slots (rgba16Float) under C5b's rules (an exact
/// slot, an empty one, a merge, else the nearest light colour), each slot with its own colour,
/// strength, weight and spread, drawn one after another in slot order.
@Suite("ScatterSlotTests", .serialized, .gpuHeavy)
struct ScatterSlotTests {
    typealias Picture = CarriedInkTests.Picture

    /// Milk and cream, and two free light colours.
    static let lights: [UInt32] = [0xFBF8F1, 0xFDF5E9, 0xF4E3C1, 0xE8F0F7]

    /// The ink and scatter fields, the scatter field with one value a cell or four.
    struct Fields {
        let width: Int
        let height: Int
        let ink: [UInt16]
        let scatter: [UInt16]?
        let channels: Int

        init(_ session: OffscreenSession) throws {
            let fields = try session.liquidFields()
            (width, height, ink, scatter) = fields
            channels = fields.scatter.map { $0.count / (fields.width * fields.height) } ?? 0
        }

        private func clamped(_ x: Int, _ y: Int) -> Int { min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1) }

        func ink(_ x: Int, _ y: Int) -> SIMD4<Float> {
            let i = clamped(x, y) * 4
            return SIMD4(Float(Float16(bitPattern: ink[i])), Float(Float16(bitPattern: ink[i + 1])),
                         Float(Float16(bitPattern: ink[i + 2])), Float(Float16(bitPattern: ink[i + 3])))
        }

        func scattered(_ x: Int, _ y: Int) -> SIMD4<Float> {
            guard let scatter, channels > 0 else { return .zero }
            let i = clamped(x, y) * channels
            var value = SIMD4<Float>.zero
            for c in 0..<channels { value[c] = Float(Float16(bitPattern: scatter[i + c])) }
            return value
        }

        func sample(_ pixel: (x: Int, y: Int), _ value: (Int, Int) -> SIMD4<Float>) -> SIMD4<Float> {
            let size = CarriedInkTests.renderSize
            let u = (Float(pixel.x) + 0.5) / Float(size.width) * Float(width) - 0.5
            let v = (Float(pixel.y) + 0.5) / Float(size.height) * Float(height) - 0.5
            let x0 = Int(u.rounded(.down)), y0 = Int(v.rounded(.down))
            let fx = u - Float(x0), fy = v - Float(y0)
            let top = value(x0, y0) * (1 - fx) + value(x0 + 1, y0) * fx
            let bottom = value(x0, y0 + 1) * (1 - fx) + value(x0 + 1, y0 + 1) * fx
            return top * (1 - fy) + bottom * fy
        }
    }

    static func session(_ definition: MaterialDefinition) throws -> OffscreenSession {
        try CarriedInkTests.session(definition)
    }

    static func pick(_ session: OffscreenSession, _ hex: UInt32, _ definition: MaterialDefinition) {
        session.setPaintColour(PaintColour(hex: hex, materialID: definition.id))
    }

    static func point(_ session: OffscreenSession, _ index: Int, columns: Int, rows: Int) -> SIMD2<Float> {
        let canvas = session.canvasSize
        return SIMD2(Float(canvas.width) * (Float(index % columns) + 0.5) / Float(columns),
                     Float(canvas.height) * (Float(index / columns % rows) + 0.5) / Float(rows))
    }

    /// The presenter's maths at a picture pixel (presentFragment, flat light): the medium through
    /// absorbance `absorbance`, then each scatter slot in slot order (`inks[c]` at density
    /// `scattered[c]`), then the dither the empty picture shows there.
    static func expected(_ session: OffscreenSession, background: Picture, pixel: (x: Int, y: Int), absorbance: SIMD3<Float>,
                         inks: [InkSlot?], scattered: SIMD4<Float>) -> SIMD3<Float> {
        let material = session.material
        let size = CarriedInkTests.renderSize
        let uv = SIMD2((Float(pixel.x) + 0.5) / Float(size.width), (Float(pixel.y) + 0.5) / Float(size.height))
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
        for (c, ink) in inks.enumerated() where c < 4 {
            guard let ink, scattered[c] > 0 else { continue }
            let s = InkPresenter.scatter(ink)
            colour = simd_mix(colour, SIMD3(s.x, s.y, s.z), SIMD3(repeating: 1 - exp(-scattered[c] * s.w)))
        }
        func gamma(_ c: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3(pow(min(max(c.x, 0), 1), 1 / 2.2), pow(min(max(c.y, 0), 1), 1 / 2.2), pow(min(max(c.z, 0), 1), 1 / 2.2))
        }
        let noise = gamma(background.linear(pixel.x, pixel.y)) - gamma(medium)
        let shown = simd_max(gamma(colour) + noise, .zero)
        return SIMD3(pow(shown.x, 2.2), pow(shown.y, 2.2), pow(shown.z, 2.2))
    }

    /// The picture pixel near `point` where scatter slot `channel` is densest.
    static func densest(_ fields: Fields, channel: Int, near point: SIMD2<Float>, radius: Float, canvas: GridSize) -> (x: Int, y: Int) {
        let size = CarriedInkTests.renderSize
        let scale = Float(size.width) / Float(canvas.width)
        let centre = point * scale, reach = Int(radius * scale)
        var best = (x: Int(centre.x), y: Int(centre.y)), most = -Float.infinity
        for y in max(Int(centre.y) - reach, 0)..<min(Int(centre.y) + reach, size.height) {
            for x in max(Int(centre.x) - reach, 0)..<min(Int(centre.x) + reach, size.width) {
                let d = fields.sample((x, y), fields.scattered)[channel]
                if d > most { most = d; best = (x, y) }
            }
        }
        return best
    }

    /// A light colour's drop read back: at its slot's densest pixel, the picture against the
    /// presenter's maths with that slot in the picked colour (the field's absorbance and every
    /// slot's density as they are).
    static func lightError(_ session: OffscreenSession, materialID: String, background: Picture, picture: Picture, fields: Fields, hex: UInt32,
                           near point: SIMD2<Float>) throws -> Float {
        let slots = try CarriedInkTests.slots(session)
        let channel = try #require(slots.scatterChannelInks.firstIndex { $0.map { $0.colorHex & 0xFF_FFFF } == hex })
        var inks = slots.scatterChannelInks
        inks[channel] = PaintColour(hex: hex, materialID: materialID).inkSlot()
        let pixel = densest(fields, channel: channel, near: point, radius: 50, canvas: session.canvasSize)
        let a = fields.sample(pixel, fields.ink)
        let want = expected(session, background: background, pixel: pixel, absorbance: SIMD3(a.x, a.y, a.z), inks: inks,
                            scattered: simd_max(fields.sample(pixel, fields.scattered), .zero))
        return CarriedInkTests.step(picture.linear(pixel.x, pixel.y), want)
    }

    /// An absorbing colour's drop read back: its amount from Σwa, redrawn in its own K, against the
    /// picture (D1's read-back, with every scatter slot).
    static func absorbingError(_ session: OffscreenSession, materialID: String, background: Picture, picture: Picture, fields: Fields, hex: UInt32,
                               near point: SIMD2<Float>) throws -> Float {
        let slots = try CarriedInkTests.slots(session)
        let ink = PaintColour(hex: hex, materialID: materialID).inkSlot()
        let size = CarriedInkTests.renderSize
        let scale = Float(size.width) / Float(session.canvasSize.width)
        let centre = point * scale, reach = Int(40 * scale)
        var pixel = (x: Int(centre.x), y: Int(centre.y)), most = -Float.infinity
        for y in max(Int(centre.y) - reach, 0)..<min(Int(centre.y) + reach, size.height) {
            for x in max(Int(centre.x) - reach, 0)..<min(Int(centre.x) + reach, size.width) {
                let w = fields.sample((x, y), fields.ink).w
                if w > most { most = w; pixel = (x, y) }
            }
        }
        let amount = fields.sample(pixel, fields.ink).w / ink.weight
        let k = InkPresenter.absorption(ink)
        let want = expected(session, background: background, pixel: pixel, absorbance: SIMD3(k.x, k.y, k.z) * amount,
                            inks: slots.scatterChannelInks, scattered: simd_max(fields.sample(pixel, fields.scattered), .zero))
        return CarriedInkTests.step(picture.linear(pixel.x, pixel.y), want)
    }

    /// Converts the field with a free absorbing colour dropped in a corner.
    static func carry(_ session: OffscreenSession, _ definition: MaterialDefinition) throws {
        pick(session, CarriedInkTests.absorbingColours(1, for: definition)[0], definition)
        let canvas = session.canvasSize
        try LiquidColourTests.drop(session, id: 90, at: SIMD2(Float(canvas.width) * 0.06, Float(canvas.height) * 0.9), settle: 0.3)
        #expect(try CarriedInkTests.slots(session).fieldCarried)
    }

    // MARK: - One slot

    static func fnv(_ bytes: [UInt8]) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in bytes { hash = (hash ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return hash
    }

    /// The three one-light-colour scenes the pre-D2 engine was measured on: milk in tea in slots,
    /// milk in tea carried, honey's cream carried.
    static func oneLightScene(_ kind: Int) throws -> OffscreenSession {
        let definition: MaterialDefinition = kind == 2 ? .honey : .milkInTea
        let session = try OffscreenSession(definition: definition)
        try session.run(until: 0.1)
        let scattering = try #require(session.inks.firstIndex(where: LiquidSlotAllocator.scatters))
        let light = session.inks[scattering].colorHex & 0xFF_FFFF
        let canvas = session.canvasSize
        func at(_ x: Float, _ y: Float) -> SIMD2<Float> { SIMD2(Float(canvas.width) * x, Float(canvas.height) * y) }
        session.inkSlot = scattering
        try LiquidColourTests.drop(session, id: 1, at: at(0.25, 0.3), settle: 0.5)
        if kind == 0 {
            try LiquidColourTests.drop(session, id: 2, at: at(0.7, 0.6), settle: 1)
            return session
        }
        let colour = CarriedInkTests.absorbingColours(1, for: definition)[0]
        session.setPaintColour(PaintColour(hex: colour, materialID: definition.id))
        try LiquidColourTests.drop(session, id: 2, at: at(0.6, 0.4), settle: 0.5)
        session.setPaintColour(PaintColour(hex: light, materialID: definition.id))
        try LiquidColourTests.drop(session, id: 3, at: at(0.45, 0.7), settle: 1)
        return session
    }

    /// Recorded with the engine as it was before step D2 (the same scenes, the same code): picture
    /// hash, state hash, and the file's state (its carrier JSON with sorted keys, and its bytes).
    static let beforeD2: [(picture: UInt64, state: String, file: UInt64)] = [
        (0xe27b_62a0_407b_4af8, "2410618d1c0577e5973bfd209db468f6dcc57e5f8cc60414d777111616156d6f", 0xeb1a_f55c_cb4a_dfbd),
        (0x3c84_8a8a_d286_3d12, "a533cab683e437e78dbf66c5add9cb2dfd17706ba59af5761e4828c79d269a1f", 0x6df3_1ffa_4daa_e610),
        (0x8ce5_b188_ae9f_42aa, "426584ef230559264e972baf44e5ec698fb3c2886fb1fb2eda860e32a95e2491", 0xa7e3_fa95_1602_f785),
    ]

    /// One light colour: picture, state hash and file exactly as before step D2, the scatter field
    /// still its one r16Float slot.
    @Test(arguments: [0, 1, 2])
    func oneSlotUnchanged(_ kind: Int) throws {
        let session = try Self.oneLightScene(kind)
        let picture = try CarriedInkStateTests.pictureHash(session)
        let state = try session.stateHash()
        let snapshot = try session.captureArtwork()
        let carrier = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: snapshot.header.carrier),
                                                 options: [.sortedKeys])
        let file = Self.fnv([UInt8](carrier) + [UInt8](snapshot.bytes))
        let fields = try Fields(session)
        let slots = try CarriedInkTests.slots(session)
        print(String(format: "D2-ONE %d picture %016llx state %@ file %016llx; scatter channels %d", kind, picture, state, file,
                     fields.channels))
        #expect(slots.scatterSlots == nil)
        #expect(fields.channels == (kind == 0 ? 0 : 1))
        #expect(picture == Self.beforeD2[kind].picture)
        #expect(state == Self.beforeD2[kind].state)
        #expect(file == Self.beforeD2[kind].file)
    }

    // MARK: - Four light colours

    /// Four light colours dropped apart in carried colour (milk, cream, #F4E3C1, #E8F0F7): each is
    /// exact, each has a scatter slot of its own, and each reads back within 2 sRGB steps of the
    /// presenter's maths.
    static func fourLights(_ session: OffscreenSession, _ definition: MaterialDefinition) throws -> [SIMD2<Float>] {
        try carry(session, definition)
        var points: [SIMD2<Float>] = []
        for (index, hex) in lights.enumerated() {
            pick(session, hex, definition)
            #expect(session.paintColourStatus == .exact, "#\(String(hex, radix: 16))")
            let point = Self.point(session, index, columns: 4, rows: 2)
            try LiquidColourTests.drop(session, id: UInt64(index + 1), at: point, settle: 0.6)
            points.append(point)
        }
        return points
    }

    @Test(arguments: [MaterialDefinition.water, .honey])
    func fourLightColours(_ definition: MaterialDefinition) throws {
        for hex in Self.lights.dropFirst(2) {
            #expect(LiquidSlotAllocator.scatters(PaintColour(hex: hex, materialID: definition.id).inkSlot()),
                    "#\(String(hex, radix: 16)) takes a scatter base pigment")
        }
        for hex in Self.lights {
            #expect(LiquidSlotAllocator.scatters(PaintColour(hex: hex, materialID: definition.id).inkSlot()))
        }
        let session = try Self.session(definition)
        let background = try Picture(session)
        let points = try Self.fourLights(session, definition)
        let slots = try CarriedInkTests.slots(session)
        let fields = try Fields(session)
        #expect(fields.channels == 4)
        #expect(slots.scatterSlotsInUse == 4)
        #expect(Set(slots.scatterChannelInks.compactMap { $0.map { $0.colorHex & 0xFF_FFFF } }) == Set(Self.lights))
        let picture = try Picture(session)
        var errors: [Float] = []
        for (hex, point) in zip(Self.lights, points) {
            errors.append(try Self.lightError(session, materialID: definition.id, background: background, picture: picture, fields: fields, hex: hex, near: point))
        }
        print("D2-FOUR \(definition.id): read-back \(errors.map { String(format: "%.3f", $0) }) sRGB steps; fallbacks \(slots.fallbackCount)")
        #expect(errors.allSatisfy { $0 <= 2 })
        #expect(slots.fallbackCount == 0)
    }

    /// A fifth light colour with four in the liquid: the nearest light colour in OKLab, while wet;
    /// no slot takes another colour, and the four still read back.
    @Test(arguments: [MaterialDefinition.water, .honey])
    func fifthLightColour(_ definition: MaterialDefinition) throws {
        let candidates: [UInt32] = [0xF6E7D8, 0xEAF2EE, 0xF3EEF6, 0xFFF4DA, 0xEFEAE0]
        let fifth = try #require(candidates.first {
            LiquidSlotAllocator.scatters(PaintColour(hex: $0, materialID: definition.id).inkSlot()) && !Self.lights.contains($0)
        })
        let session = try Self.session(definition)
        let background = try Picture(session)
        let points = try Self.fourLights(session, definition)
        let slots = try CarriedInkTests.slots(session)
        let before = slots.scatterChannelInks
        Self.pick(session, fifth, definition)
        let lab = OKLab.lab(fromSRGBHex: fifth)
        let nearest = try #require(Self.lights.min {
            simd_length_squared(OKLab.lab(fromSRGBHex: $0) - lab) < simd_length_squared(OKLab.lab(fromSRGBHex: $1) - lab)
        })
        let nearestInk = try #require(before.compactMap { $0 }.first { $0.colorHex & 0xFF_FFFF == nearest })
        #expect(session.paintColourStatus == .nearestWhileWet(PaintColour(hex: nearestInk.colorHex & 0xFF_FFFF, materialID: definition.id)))
        let point = Self.point(session, 6, columns: 4, rows: 2)
        try LiquidColourTests.drop(session, id: 20, at: point, settle: 0.6)
        #expect(slots.scatterChannelInks == before, "no scatter slot recoloured")
        #expect(slots.mergeCount == 0)
        let fields = try Fields(session), picture = try Picture(session)
        var errors: [Float] = []
        for (hex, point) in zip(Self.lights, points) {
            errors.append(try Self.lightError(session, materialID: definition.id, background: background, picture: picture, fields: fields, hex: hex, near: point))
        }
        // The fifth drop shows as its nearest light colour.
        errors.append(try Self.lightError(session, materialID: definition.id, background: background, picture: picture, fields: fields,
                                          hex: nearestInk.colorHex & 0xFF_FFFF, near: point))
        print(String(format: "D2-FIFTH %@: #%06X lays #%06X; read-back %@ sRGB steps", definition.id, fifth, nearest,
                     errors.map { String(format: "%.3f", $0) }.joined(separator: " ")))
        #expect(errors.allSatisfy { $0 <= 2 })
    }

    /// Ten absorbing colours and four light ones in one water scene: all fourteen read back; the
    /// outline separations have one layer per colour, the light ones by their slots, named by hex.
    @Test func mixedColours() throws {
        let definition = MaterialDefinition.water
        let session = try Self.session(definition)
        let background = try Picture(session)
        let absorbing = CarriedInkTests.absorbingColours(10, for: definition)
        let colours = absorbing.prefix(5) + Self.lights + absorbing.suffix(5)
        var points: [SIMD2<Float>] = []
        for (index, hex) in colours.enumerated() {
            Self.pick(session, hex, definition)
            #expect(session.paintColourStatus == .exact, "#\(String(hex, radix: 16))")
            let point = Self.point(session, index + 1, columns: 5, rows: 3)
            try LiquidColourTests.drop(session, id: UInt64(index + 1), at: point, settle: 0.5)
            points.append(point)
        }
        let fields = try Fields(session), picture = try Picture(session)
        #expect(fields.channels == 4)
        var errors: [Float] = []
        for (hex, point) in zip(colours, points) {
            errors.append(Self.lights.contains(hex)
                ? try Self.lightError(session, materialID: definition.id, background: background, picture: picture, fields: fields, hex: hex, near: point)
                : try Self.absorbingError(session, materialID: definition.id, background: background, picture: picture, fields: fields, hex: hex, near: point))
        }
        print("D2-MIXED read-back \(errors.map { String(format: "%.3f", $0) }) sRGB steps; worst \(errors.max() ?? 0)")
        #expect(errors.count == 14)
        #expect(errors.allSatisfy { $0 <= 2 })

        // Separations: a layer for each light colour's slot, named by its hex.
        var vector = VectorSettings()
        vector.mode = .outline
        vector.width = 200
        let svg = ExportFiles.uniqueURL(in: ExportTests.folder, name: "scatter layers", fileExtension: "svg")
        let layers = try session.exportVectors(vector, inks: [], title: "scatter", to: svg, control: ExportControl())
        defer { try? FileManager.default.removeItem(at: svg) }
        let names = layers.map(\.name)
        print("D2-SVG \(layers.count) layers: \(names.joined(separator: " "))")
        for hex in Self.lights { #expect(names.contains(String(format: "#%06X", hex)), "#\(String(hex, radix: 16)) layer") }
        #expect(Set(names).count == names.count)
    }

    // MARK: - Undo and files

    /// Milk carried in the one-slot field, then cream: the widening is part of that pick's undo
    /// step ("Carry Colour"). Undo to the start and redo to the end give byte-identical pictures,
    /// the one-slot field comes back exactly; saved and reopened, the four-slot artwork renders and
    /// hashes as saved, and the next drop matches an unsaved run.
    @Test(arguments: [MaterialDefinition.water, .honey])
    func undoAndReopen(_ definition: MaterialDefinition) throws {
        let session = try Self.session(definition)
        try Self.carry(session, definition)
        Self.pick(session, Self.lights[0], definition)
        try LiquidColourTests.drop(session, id: 1, at: Self.point(session, 0, columns: 4, rows: 2), settle: 0.5)
        let slots = try CarriedInkTests.slots(session)
        var pictures = [try CarriedInkStateTests.pictureHash(session)]
        let narrow = try Fields(session)
        #expect(narrow.channels == 1)
        var names: [String] = []
        for (index, hex) in Self.lights.dropFirst().enumerated() {
            Self.pick(session, hex, definition)
            if index == 0 {
                #expect(session.undoName == FluidSimulation.carryStepName, "the widening is the pick's undo step")
                #expect(try Fields(session).channels == 4)
                pictures.append(try CarriedInkStateTests.pictureHash(session))
                names.append(session.undoName ?? "")
            }
            try LiquidColourTests.drop(session, id: UInt64(index + 2), at: Self.point(session, index + 1, columns: 4, rows: 2),
                                       settle: 0.5)
            pictures.append(try CarriedInkStateTests.pictureHash(session))
            names.append(session.undoName ?? "")
        }
        #expect(slots.scatterSlotsInUse == 4)
        let steps = names.count
        var back = 0
        for step in stride(from: steps - 1, through: 0, by: -1) {
            #expect(try session.undo() == names[step])
            if try CarriedInkStateTests.pictureHash(session) == pictures[step] { back += 1 }
        }
        let undone = try Fields(session)
        #expect(undone.channels == 1)
        #expect(undone.scatter == narrow.scatter, "the one-slot field exactly")
        #expect(slots.scatterSlots == nil)
        var forward = 0
        for step in 1...steps {
            _ = try session.redo()
            if try CarriedInkStateTests.pictureHash(session) == pictures[step] { forward += 1 }
        }
        print("D2-UNDO \(definition.id): \(back) of \(steps) back, \(forward) of \(steps) forward identical; steps \(names)")
        #expect(back == steps)
        #expect(forward == steps)

        // Save and reopen.
        let hash = try session.stateHash(), picture = try CarriedInkStateTests.pictureHash(session)
        let file = try session.captureArtwork().data()
        let reopened = try OffscreenSession(definition: definition)
        try reopened.restoreArtwork(try ArtworkSnapshot(data: file))
        #expect(try Fields(reopened).channels == 4)
        #expect(try CarriedInkTests.slots(reopened).scatterSlots == slots.scatterSlots)
        #expect(try reopened.stateHash() == hash)
        #expect(try CarriedInkStateTests.pictureHash(reopened) == picture)
        for s in [session, reopened] {
            try LiquidColourTests.drop(s, id: 40, at: Self.point(s, 6, columns: 4, rows: 2), settle: 1)
        }
        let same = try session.stateHash() == reopened.stateHash()
        let samePicture = try CarriedInkStateTests.pictureHash(session) == CarriedInkStateTests.pictureHash(reopened)
        print("D2-FILE \(definition.id): \(file.count) bytes; reopened identical; next drop state same \(same), picture same \(samePicture)")
        #expect(same)
        #expect(samePicture)
    }

    // MARK: - Milk in tea

    /// Milk in tea: three more light colours with the milk give four slots in use, each exact;
    /// the first absorbing colour then converts the field straight into four scatter slots, and the
    /// four light colours read back.
    @Test func milkInTeaHoldsFourLights() throws {
        let definition = MaterialDefinition.milkInTea
        let session = try Self.session(definition)
        let background = try Picture(session)
        session.inkSlot = 3
        let milkPoint = Self.point(session, 0, columns: 4, rows: 2)
        try LiquidColourTests.drop(session, id: 1, at: milkPoint, settle: 0.5)
        let extra = Array(Self.lights.dropFirst())
        var points = [milkPoint]
        for (index, hex) in extra.enumerated() {
            Self.pick(session, hex, definition)
            #expect(session.paintColourStatus == .exact)
            let point = Self.point(session, index + 1, columns: 4, rows: 2)
            try LiquidColourTests.drop(session, id: UInt64(index + 2), at: point, settle: 0.5)
            points.append(point)
        }
        Self.pick(session, 0x3050AA, definition)
        try LiquidColourTests.drop(session, id: 9, at: Self.point(session, 6, columns: 4, rows: 2), settle: 0.5)
        let slots = try CarriedInkTests.slots(session)
        let fields = try Fields(session), picture = try Picture(session)
        #expect(slots.fieldCarried)
        #expect(fields.channels == 4)
        #expect(slots.scatterSlotsInUse == 4)
        var errors: [Float] = []
        for (hex, point) in zip([InkSlot.milk.colorHex & 0xFF_FFFF] + extra, points) {
            errors.append(try Self.lightError(session, materialID: definition.id, background: background, picture: picture, fields: fields, hex: hex, near: point))
        }
        print("D2-MILK slots in use \(slots.scatterSlotsInUse); read-back \(errors.map { String(format: "%.3f", $0) }) sRGB steps")
        #expect(errors.allSatisfy { $0 <= 2 })
    }
}
