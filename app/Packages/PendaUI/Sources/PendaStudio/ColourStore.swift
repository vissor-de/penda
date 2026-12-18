import Foundation
import os
import PendaEngine
import PendaUI

/// The person's colours per material (step C6): the colours last used in a mark, saved colours
/// and named collections, kept as JSON at Application Support/Penda/Colours.json. A material's
/// shelf starts with one collection named after it, holding its default pigments.
@MainActor
public final class ColourStore {
    public struct Collection: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var colours: [UInt32]
    }

    /// One material's colours.
    public struct Shelf: Codable, Equatable, Sendable {
        /// Newest first, no repeats, at most `recentLimit`.
        public var recents: [UInt32] = []
        /// Oldest first, no repeats, at most `savedLimit`.
        public var saved: [UInt32] = []
        public var collections: [Collection] = []
    }

    struct File: Codable, Equatable {
        var materials: [String: Shelf] = [:]
    }

    public static let recentLimit = PendaTokens.Colour.rowCount
    public static let savedLimit = PendaTokens.Colour.rowCount - 1
    public static let collectionLimit = PendaTokens.Colour.collectionLimit

    public let url: URL
    private var file: File
    private static let logger = Logger(subsystem: "pro.penda.app", category: "colours")

    /// `~/Library/Application Support/Penda`, where the app keeps its own files.
    public static var folder: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Penda")
    }

    public static var defaultURL: URL { folder.appendingPathComponent("Colours.json") }

    /// Reads the file at `url`; a missing or unreadable file is a fresh store.
    public init(url: URL = ColourStore.defaultURL) {
        self.url = url
        file = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(File.self, from: $0) } ?? File()
    }

    /// The material's colours; a material never seen before has its seeded collection.
    public func shelf(for materialID: String) -> Shelf {
        file.materials[materialID] ?? Self.seeded(materialID)
    }

    /// A new material's shelf: one collection, named after the material, of its default pigments'
    /// own colours (a clear drop has none).
    static func seeded(_ materialID: String) -> Shelf {
        let colours = PigmentLibrary.resolved(PigmentLibrary.defaultPalette(for: materialID))
            .filter { !$0.isClear }.map(\.ink.colorHex)
        var unique: [UInt32] = []
        for colour in colours where !unique.contains(colour) { unique.append(colour) }
        return Shelf(collections: [Collection(id: "seed.\(materialID)", name: MaterialCatalog.name(materialID), colours: unique)])
    }

    /// A colour used in a mark: it moves to the front of the material's recents.
    public func recordUse(_ colour: PaintColour) {
        change(colour.materialID) { shelf in
            shelf.recents.removeAll { $0 == colour.hex }
            shelf.recents.insert(colour.hex, at: 0)
            shelf.recents = Array(shelf.recents.prefix(Self.recentLimit))
        }
    }

    /// Whether `save` would keep `colour`: it is not saved yet and there is room.
    public func canSave(_ colour: PaintColour) -> Bool {
        let saved = shelf(for: colour.materialID).saved
        return !saved.contains(colour.hex) && saved.count < Self.savedLimit
    }

    /// Saves a colour; false (and nothing changes) when it is already saved or ten are.
    @discardableResult
    public func save(_ colour: PaintColour) -> Bool {
        guard canSave(colour) else { return false }
        change(colour.materialID) { $0.saved.append(colour.hex) }
        return true
    }

    public func removeSaved(_ hex: UInt32, materialID: String) {
        change(materialID) { $0.saved.removeAll { $0 == hex } }
    }

    /// A new collection, "Collection N" (the first N no collection of the material uses), holding
    /// `colour`.
    @discardableResult
    public func createCollection(with colour: PaintColour) -> Collection {
        let names = Set(shelf(for: colour.materialID).collections.map(\.name))
        let number = (1...).first { !names.contains("Collection \($0)") } ?? 1
        let collection = Collection(id: "collection.\(UUID().uuidString.lowercased())", name: "Collection \(number)",
                                    colours: [colour.hex])
        change(colour.materialID) { $0.collections.append(collection) }
        return collection
    }

    /// Renames a collection; an empty name (after trimming) is refused.
    @discardableResult
    public func rename(_ id: String, to name: String, materialID: String) -> Bool {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(PendaTokens.Form.nameLimit))
        guard !trimmed.isEmpty, shelf(for: materialID).collections.contains(where: { $0.id == id }) else { return false }
        change(materialID) { shelf in
            if let index = shelf.collections.firstIndex(where: { $0.id == id }) { shelf.collections[index].name = trimmed }
        }
        return true
    }

    public func delete(_ id: String, materialID: String) {
        change(materialID) { $0.collections.removeAll { $0.id == id } }
    }

    /// Adds a colour to a collection; false when it is there already or the collection is full.
    @discardableResult
    public func add(_ colour: PaintColour, to id: String) -> Bool {
        guard let collection = shelf(for: colour.materialID).collections.first(where: { $0.id == id }),
              !collection.colours.contains(colour.hex), collection.colours.count < Self.collectionLimit else { return false }
        change(colour.materialID) { shelf in
            if let index = shelf.collections.firstIndex(where: { $0.id == id }) { shelf.collections[index].colours.append(colour.hex) }
        }
        return true
    }

    private func change(_ materialID: String, _ body: (inout Shelf) -> Void) {
        var shelf = shelf(for: materialID)
        body(&shelf)
        file.materials[materialID] = shelf
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(file).write(to: url, options: .atomic)
        } catch {
            Self.logger.error("Colours not saved: \(String(describing: error), privacy: .public)")
        }
    }
}

/// Colour maths for the sheet (step C6): HSV for the tone field and reading a colour off a captured
/// picture.
public enum ColourMaths {
    /// sRGB 0xRRGGBB as hue (0..<360), saturation and value (0...1).
    public static func hsv(_ hex: UInt32) -> (hue: Double, saturation: Double, value: Double) {
        let r = Double((hex >> 16) & 0xFF) / 255, g = Double((hex >> 8) & 0xFF) / 255, b = Double(hex & 0xFF) / 255
        let high = max(r, g, b), low = min(r, g, b), range = high - low
        var hue = 0.0
        if range > 0 {
            switch high {
            case r: hue = 60 * ((g - b) / range).truncatingRemainder(dividingBy: 6)
            case g: hue = 60 * ((b - r) / range + 2)
            default: hue = 60 * ((r - g) / range + 4)
            }
        }
        if hue < 0 { hue += 360 }
        return (hue, high > 0 ? range / high : 0, high)
    }

    /// Hue (degrees), saturation and value (0...1) as sRGB 0xRRGGBB.
    public static func hex(hue: Double, saturation: Double, value: Double) -> UInt32 {
        let h = ((hue.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360) / 60
        let s = min(max(saturation, 0), 1), v = min(max(value, 0), 1)
        let c = v * s, x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)), m = v - c
        let (r, g, b): (Double, Double, Double) = switch Int(h) {
        case 0: (c, x, 0)
        case 1: (x, c, 0)
        case 2: (0, c, x)
        case 3: (0, x, c)
        case 4: (x, 0, c)
        default: (c, 0, x)
        }
        func byte(_ value: Double) -> UInt32 { UInt32(min(max(((value + m) * 255).rounded(), 0), 255)) }
        return byte(r) << 16 | byte(g) << 8 | byte(b)
    }

    /// The colour of a captured picture (linear Display P3 half floats, rows from the top) at a
    /// point given as a fraction of its width and height: the mean of the 3 × 3 pixels round it,
    /// as sRGB 0xRRGGBB.
    public static func colour(of picture: ArtworkPicture, at unit: CGPoint) -> UInt32? {
        let width = picture.width, height = picture.height
        guard width > 0, height > 0, picture.halfFloats.count >= width * height * 4,
              (0...1).contains(unit.x), (0...1).contains(unit.y) else { return nil }
        let cx = min(Int(unit.x * Double(width)), width - 1), cy = min(Int(unit.y * Double(height)), height - 1)
        var sum = SIMD3<Float>(repeating: 0)
        var count: Float = 0
        for y in max(cy - 1, 0)...min(cy + 1, height - 1) {
            for x in max(cx - 1, 0)...min(cx + 1, width - 1) {
                let index = (y * width + x) * 4
                sum += SIMD3(Float(Float16(bitPattern: picture.halfFloats[index])),
                             Float(Float16(bitPattern: picture.halfFloats[index + 1])),
                             Float(Float16(bitPattern: picture.halfFloats[index + 2])))
                count += 1
            }
        }
        return srgbHex(linearDisplayP3: sum / count)
    }

    /// Linear Display P3 as sRGB 0xRRGGBB (clipped to sRGB).
    public static func srgbHex(linearDisplayP3 p3: SIMD3<Float>) -> UInt32 {
        let linear = SIMD3<Float>(1.2249 * p3.x - 0.2247 * p3.y,
                                  -0.0420 * p3.x + 1.0419 * p3.y,
                                  -0.0197 * p3.x - 0.0786 * p3.y + 1.0979 * p3.z)
        func byte(_ value: Float) -> UInt32 {
            let v = min(max(value, 0), 1)
            let encoded = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
            return UInt32((encoded * 255).rounded())
        }
        return byte(linear.x) << 16 | byte(linear.y) << 8 | byte(linear.z)
    }

    /// The hue strip's colour at an HSV hue (degrees; the axis the tone square and ring use):
    /// OKLCH at the strip's lightness with that hue's OKLab angle, at the most chroma sRGB holds
    /// there (C1's gamut mapping), so every hue reads equally light (step C6-fix).
    public static func hueStripColour(hue: Double) -> UInt32 {
        let pure = OKLab.lab(fromSRGBHex: hex(hue: hue, saturation: 1, value: 1))
        return OKLab.hex(fromOKLCH: PendaTokens.Colour.hueLightness, c: chromaCeiling, h: atan2(pure.z, pure.y))
    }

    /// The strip's stops, evenly over the hues, the last back at red.
    public static var hueStops: [UInt32] {
        let count = PendaTokens.Colour.hueStops
        return (0..<count).map { hueStripColour(hue: 360 * Double($0) / Double(count - 1)) }
    }

    /// More chroma than sRGB holds at any hue: the gamut mapping brings it to the edge.
    static let chromaCeiling: Float = 0.4
}

/// Where a picked colour goes: the engine (PendaRenderer), or a test's recorder.
@MainActor public protocol PaintColourTarget: AnyObject {
    func setPaintColour(_ colour: PaintColour)
}

/// A pick on the Colour sheet (step C6; step C5d for oil on water).
public enum ColourPick {
    /// The colour `hex` on `materialID`, set on `target` as it is: every material takes the colour
    /// itself, oil on water too (step C5d: its field carries any colour; no slot is chosen here).
    @MainActor @discardableResult
    public static func apply(_ hex: UInt32, materialID: String, to target: (any PaintColourTarget)?) -> PaintColour {
        let colour = PaintColour(hex: hex, materialID: materialID)
        target?.setPaintColour(colour)
        return colour
    }
}

/// What the Colour sheet says under its preview, and the parts of it that depend on the material.
public enum ColourSpecs {
    /// Materials where free colour holds four wet colours at once (step C4b).
    static let wetSurfaces: Set<String> = ["watercolour-paper", "rice-paper", "silk"]
    /// Liquids seen from the side, which hold four light-scattering colours at once (step D2).
    static let sideLiquids: Set<String> = ["water", "honey", "milk-in-tea"]

    /// The line under the preview: nil while the next mark paints with the colour itself.
    public static func statusLine(_ status: PaintColourStatus, materialID: String) -> String? {
        guard case let .nearestWhileWet(colour) = status else { return nil }
        if wetSurfaces.contains(materialID) {
            return "4 colours wet. Painting with \(colour.hexString) until one dries."
        }
        if sideLiquids.contains(materialID) {
            return "4 light colours in use. Painting with \(colour.hexString) until one fades."
        }
        return "Painting with \(colour.hexString)."
    }

    /// The line over the Pigments grid.
    public static func pigmentsIntro(_ materialID: String) -> String {
        switch materialID {
        case "watercolour-paper", "rice-paper": "Real watercolour pigments. Each one keeps how it behaves on paper."
        case "silk": "Real silk dyes. Each one keeps how it behaves on silk."
        case "canvas", "linen": "Real oil paints. Each one keeps its body on the canvas."
        case "marbling", "suminagashi": "Real marbling colours. Each one keeps how it spreads on the bath."
        case "oil-on-water": "Real oil inks. Each one keeps how it floats on the water."
        default: "Real inks. Each one keeps how it sinks, floats and spreads."
        }
    }

    /// The material's ground: the paper, the canvas, or the liquid's own colour.
    public static func ground(_ material: MaterialParams) -> UInt32 {
        if let paper = material.paper?.paperColourHex { return paper }
        if let paint = material.paint?.canvasColourHex { return paint }
        let c = material.mediumColor
        func byte(_ value: Float) -> UInt32 { UInt32((min(max(value, 0), 1) * 255).rounded()) }
        return byte(c.x) << 16 | byte(c.y) << 8 | byte(c.z)
    }

    /// The tool lays colour in a mark (so the colour goes into Recent when the mark ends).
    public static func laysColour(_ tool: Tool) -> Bool {
        switch tool {
        case .dropper, .brush, .pen, .pencil: true
        case .finger, .resist, .comb, .blot: false
        }
    }

    /// The sheet's view state the app keeps.
    public struct View: Equatable {
        public var tab: ColourSheetSpec.Tab = .field
        /// The hue the field shows: it holds through greys, where the colour has none.
        public var hue: Double = 226
        public var hexText: String?
        public var renaming: String?
        public var nameText = ""
        public var isPicking = false
        /// "Show all N" collections was used.
        public var showsAllCollections = false
        /// The collection whose "…" popover is open.
        public var collectionMenu: String?
        /// Step BC1: Custom base is open, the Field edits the canvas's base.
        public var editsBase = false
        public init() {}
    }

    /// The tone (of `PaintColour.tones()`) nearest the colour in OKLab lightness.
    public static func currentTone(_ colour: PaintColour) -> Int {
        let lightness = OKLab.lab(fromSRGBHex: colour.hex).x
        let tones = PaintColour.toneLightness
        return tones.indices.min { abs(tones[$0] - lightness) < abs(tones[$1] - lightness) } ?? 0
    }

    /// The sheet for `colour` on the material.
    @MainActor
    public static func spec(colour: PaintColour, status: PaintColourStatus, material: MaterialParams, materialName: String,
                            view: View, store: ColourStore, actions: ColourSheetSpec.Actions, base canvasBase: UInt32 = 0) -> ColourSheetSpec {
        let materialID = colour.materialID
        let hsv = ColourMaths.hsv(colour.hex)
        let shelf = store.shelf(for: materialID)
        let base = colour.basePigment()
        let pigments = PigmentLibrary.pigments(for: materialID).filter { !$0.isClear }.map { pigment in
            let own = PaintColour(hex: pigment.ink.colorHex, materialID: materialID)
            return ColourSheetSpec.Pigment(id: pigment.id, name: pigment.name, colour: pigment.ink.colorHex,
                                           tags: Array(own.tags().prefix(2)), isCurrent: pigment.ink.colorHex == colour.hex)
        }
        var spec = ColourSheetSpec(tab: view.tab, materialName: materialName, colour: colour.hex, hue: view.hue,
                               saturation: hsv.saturation, value: hsv.value, hexText: view.hexText,
                               paintsLike: colour.paintsLike(), tags: colour.tags(), tones: colour.tones().map(\.hex),
                               currentTone: currentTone(colour), family: "\(base.name) family", recents: shelf.recents,
                               status: statusLine(status, materialID: materialID), ground: ground(material),
                               pigmentsIntro: pigmentsIntro(materialID), pigments: pigments, saved: shelf.saved,
                               canSave: store.canSave(colour),
                               collections: shelf.collections.map { .init(id: $0.id, name: $0.name, colours: $0.colours) },
                               showsAllCollections: view.showsAllCollections, hueStops: ColourMaths.hueStops,
                               hueFill: ColourMaths.hueStripColour(hue: view.hue), collectionMenu: view.collectionMenu,
                               renaming: view.renaming, nameText: view.nameText, isPicking: view.isPicking, actions: actions)
        spec.base = canvasBase
        spec.editsBase = view.editsBase
        if view.editsBase {
            // Custom base (step BC1): the Field shows and edits the base, not the paint colour.
            let tone = ColourMaths.hsv(canvasBase)
            spec.tab = .field
            spec.colour = canvasBase
            spec.saturation = tone.saturation
            spec.value = tone.value
            spec.paintsLike = "The base under the paint"
            spec.tags = []
            spec.tones = []
            spec.currentTone = nil
            spec.family = ""
            spec.status = nil
            spec.canSave = false
        }
        return spec
    }
}
