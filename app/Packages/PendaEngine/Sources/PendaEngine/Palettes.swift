import Foundation

/// One ink, paint or dye a material can hold (step 4.5): its name and the engine's ink for it. On
/// marbling the bath's paint (`paint`, which may be `MarblingParams.clear`) is what the palette
/// holds; `ink` is how a slot shows it.
public struct Pigment: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let ink: InkSlot
    /// Marbling and suminagashi: the bath's palette entry (clear for a clear drop).
    public let paint: UInt32?

    public init(id: String, name: String, ink: InkSlot, paint: UInt32? = nil) {
        self.id = id
        self.name = name
        self.ink = ink
        self.paint = paint
    }

    /// The colour a swatch shows: the ink at full strength (sRGB 0xRRGGBB): on paper its masstone,
    /// the deepest it lays; elsewhere its colour. A clear drop shows the water.
    public var swatchHex: UInt32 {
        if case .absorb = ink.mode, let masstone = ink.masstoneHex { return masstone }
        return ink.colorHex
    }

    public var isClear: Bool { paint == MarblingParams.clear }
    public var scatters: Bool { if case .scatter = ink.mode { true } else { false } }
}

/// A palette (step 4.5): one pigment per slot, by id, for one material. Built-in palettes come with
/// the app; custom ones are saved by the app.
public struct InkPalette: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var materialID: String
    public var pigments: [String]

    public init(id: String, name: String, materialID: String, pigments: [String]) {
        self.id = id
        self.name = name
        self.materialID = materialID
        self.pigments = pigments
    }
}

/// The pigments each material supports, its built-in palettes, and the rules for which pigment may
/// sit in which slot (step 4.5). Every default palette is the material's bundled inks exactly.
public enum PigmentLibrary {
    /// Slots in a palette: the four ink slots; the marbling bath, whose dock has six paints, six.
    public static func slotCount(for materialID: String) -> Int {
        family(materialID) == .marblingBath ? 6 : 4
    }

    /// The material's pigments, its default palette's first, in order.
    public static func pigments(for materialID: String) -> [Pigment] {
        switch materialID {
        case "water": water
        case "honey": honey
        case "milk-in-tea": milkInTea
        case "oil-on-water": oil
        case "marbling": marbling
        case "suminagashi": suminagashi
        case "watercolour-paper": watercolour
        case "rice-paper": rice
        case "silk": silk
        case "canvas", "linen": paints
        default: water
        }
    }

    public static func pigment(_ id: String, for materialID: String) -> Pigment? {
        pigments(for: materialID).first { $0.id == id }
    }

    /// The built-in palettes; the first is the default (the bundled inks).
    public static func palettes(for materialID: String) -> [InkPalette] {
        builtIn[materialID == "linen" ? "canvas" : materialID].map { list in
            list.map { InkPalette(id: "\(materialID).\($0.id)", name: $0.name, materialID: materialID, pigments: $0.pigments) }
        } ?? []
    }

    public static func defaultPalette(for materialID: String) -> InkPalette {
        palettes(for: materialID)[0]
    }

    /// Whether `pigment` may sit in `slot` on the material: on a liquid seen from the side, slots 1
    /// to 3 take absorbing inks (or repeat slot 4's, as milk in tea does) and slot 4 a scattering
    /// one; on paper and silk the same, without repeats; oil, marbling and paint take any.
    public static func allows(_ pigment: Pigment, slot: Int, materialID: String, palette: [String]) -> Bool {
        switch family(materialID) {
        case .sideLiquid:
            if slot == 3 { return pigment.scatters }
            return !pigment.scatters || (palette.count == 4 && palette[3] == pigment.id)
        case .surface:
            return pigment.scatters == (slot == 3)
        case .oil, .marblingBath, .suminagashi, .paint:
            return slot < slotCount(for: materialID)
        }
    }

    /// The engine's four ink slots for a palette (unknown pigments fall back to the default's).
    public static func inks(_ palette: InkPalette) -> [InkSlot] {
        let pigments = resolved(palette)
        return Array(pigments.prefix(4).map(\.ink))
    }

    /// The marbling bath's palette for a palette (marbling and suminagashi), nil elsewhere.
    public static func marblingPalette(_ palette: InkPalette) -> [UInt32]? {
        let family = family(palette.materialID)
        guard family == .marblingBath || family == .suminagashi else { return nil }
        return resolved(palette).map { $0.paint ?? $0.ink.colorHex }
    }

    /// The palette's pigments, one per slot, each valid there; anything missing or not allowed is
    /// the default palette's pigment for that slot.
    public static func resolved(_ palette: InkPalette) -> [Pigment] {
        let material = palette.materialID
        let fallback = defaultPalette(for: material).pigments
        let count = slotCount(for: material)
        var ids = (0..<count).map { $0 < palette.pigments.count ? palette.pigments[$0] : fallback[$0] }
        for slot in 0..<count {
            if let found = pigment(ids[slot], for: material), allows(found, slot: slot, materialID: material, palette: ids) { continue }
            ids[slot] = fallback[slot]
        }
        return ids.compactMap { pigment($0, for: material) }
    }

    /// What a pigment's line in the picker says about it on its material.
    public static func describe(_ pigment: Pigment, materialID: String) -> String {
        if pigment.isClear { return "Clear water, opens rings" }
        switch family(materialID) {
        case .sideLiquid:
            if pigment.scatters { return pigment.ink.weight < 0.7 ? "Opaque, drifts slowly" : "Opaque, sinks" }
            return pigment.ink.weight > 1.15 ? "Heavy, sinks fast" : pigment.ink.weight < 0.85 ? "Light, lingers" : "Sinks"
        case .surface:
            if pigment.scatters { return "Opaque white" }
            var parts: [String] = []
            if pigment.ink.granulates { parts.append("Granulates") }
            parts.append(pigment.ink.staining >= 0.6 ? "Stains" : pigment.ink.staining >= 0.3 ? "Half lifts" : "Lifts")
            return parts.joined(separator: ", ")
        case .oil: return "Oil, beads on water"
        case .marblingBath, .suminagashi: return "Floats and spreads"
        case .paint: return "Opaque paint"
        }
    }

    // MARK: Families

    enum Family { case sideLiquid, surface, oil, marblingBath, suminagashi, paint }

    static func family(_ materialID: String) -> Family {
        switch materialID {
        case "oil-on-water": .oil
        case "marbling": .marblingBath
        case "suminagashi": .suminagashi
        case "watercolour-paper", "rice-paper", "silk": .surface
        case "canvas", "linen": .paint
        default: .sideLiquid
        }
    }

    // MARK: Libraries

    private static func absorbing(_ id: String, _ name: String, _ hex: UInt32, weight: Float = 1) -> Pigment {
        Pigment(id: id, name: name, ink: InkSlot(colorHex: hex, mode: .absorb, weight: weight))
    }

    private static func named(_ ink: InkSlot, _ id: String, _ name: String) -> Pigment {
        Pigment(id: id, name: name, ink: ink)
    }

    /// Water's inks: the default four (they sink alike), then heavier and lighter inks.
    static let water: [Pigment] = {
        let d = InkSlot.defaultPalette
        return [
            named(d[0], "blue", "Penda blue"), named(d[1], "pink", "Penda pink"), named(d[2], "amber", "Amber"),
            named(d[3], "white", "Pearl white"),
            absorbing("india", "India ink", 0x1A1A1C, weight: 1.4), absorbing("cyan", "Cyan", 0x00C2D1),
            absorbing("violet", "Violet", 0x7B2FF7), absorbing("orange", "Orange", 0xFF7A1A),
            absorbing("emerald", "Emerald", 0x12A36B), absorbing("crimson", "Crimson", 0xC8102E, weight: 1.2),
            absorbing("graphite", "Graphite", 0x101218, weight: 1.2), absorbing("slate", "Slate", 0x8A8F99, weight: 0.8),
            absorbing("mist", "Mist", 0xD9DCE2, weight: 0.6), absorbing("umber", "Umber", 0x3B2A1E, weight: 1.2),
            absorbing("rust", "Rust", 0xB5562B), absorbing("straw", "Straw", 0xE9C46A, weight: 0.8),
            named(InkSlot.milk, "milk", "Milk"),
        ]
    }()

    static let honey: [Pigment] = {
        let d = InkSlot.honeyPalette
        return [
            named(d[0], "chocolate", "Deep chocolate"), named(d[1], "red", "Deep red"), named(d[2], "gold", "Warm gold"),
            named(d[3], "cream", "Cream"),
            absorbing("plum", "Plum", 0x4A1942), absorbing("raspberry", "Raspberry", 0xC2185B),
            absorbing("caramel", "Caramel", 0x9A5418), absorbing("olive", "Olive", 0x5E5A1C),
            Pigment(id: "milk", name: "Milk", ink: InkSlot(colorHex: 0xFBF8F1, mode: .scatter(strength: 2.1))),
        ]
    }()

    static let milkInTea: [Pigment] = [
        named(InkSlot.milk, "milk", "Milk"),
        Pigment(id: "cream", name: "Cream", ink: InkSlot(colorHex: 0xF6E7C9, mode: .scatter(strength: 2.8), weight: 0.6, spread: 4)),
        absorbing("cinnamon", "Cinnamon", 0x7A3B1A, weight: 0.8), absorbing("honey", "Honey", 0xCC8F0E, weight: 1.2),
        absorbing("cocoa", "Cocoa", 0x4A2A18, weight: 1.1), absorbing("matcha", "Matcha", 0x6E8B2A, weight: 0.9),
    ]

    static let oil: [Pigment] = {
        let d = InkSlot.oilPalette
        return [
            named(d[0], "amber", "Amber"), named(d[1], "teal", "Teal"), named(d[2], "rose", "Rose"), named(d[3], "violet", "Violet"),
            Pigment(id: "emerald", name: "Emerald", ink: InkSlot(colorHex: 0x2E9E5B, mode: .absorb, weight: 0)),
            Pigment(id: "cobalt", name: "Cobalt", ink: InkSlot(colorHex: 0x2B59C3, mode: .absorb, weight: 0)),
            Pigment(id: "gold", name: "Gold", ink: InkSlot(colorHex: 0xE8C547, mode: .absorb, weight: 0)),
            Pigment(id: "crimson", name: "Crimson", ink: InkSlot(colorHex: 0xB8263A, mode: .absorb, weight: 0)),
        ]
    }()

    private static func paint(_ id: String, _ name: String, _ hex: UInt32, shown: UInt32? = nil) -> Pigment {
        Pigment(id: id, name: name, ink: InkSlot(colorHex: shown ?? hex, mode: .absorb, weight: 0), paint: hex)
    }

    /// The bath's paints: the traditional six (the default), then more; a clear drop.
    static let marbling: [Pigment] = {
        let t = MarblingParams.traditionalPalette
        return [
            paint("indigo", "Indigo", t[0]), paint("red", "Turkey red", t[1]), paint("ochre", "Ochre", t[2]),
            paint("white", "Chalk white", t[3]), paint("black", "Lamp black", t[4]), paint("olive", "Olive", t[5]),
            paint("ultramarine", "Ultramarine", 0x2B3F9C), paint("turquoise", "Turquoise", 0x2A8C8C),
            paint("rose", "Rose", 0xC8687A), paint("saffron", "Saffron", 0xE0A526),
            paint("clear", "Clear", MarblingParams.clear, shown: MarblingParams.clearSwatch),
        ]
    }()

    static let suminagashi: [Pigment] = {
        let c = InkSlot.suminagashiColours
        return [
            paint("sumi", "Sumi", c[0]), paint("indigo", "Indigo", c[1]), paint("bengara", "Iron red", c[2]),
            paint("clear", "Clear", c[3], shown: MarblingParams.clearSwatch),
            paint("grey", "Light sumi", 0x5A5A5E), paint("benibana", "Safflower", 0xC0435A),
            paint("ai", "Pale indigo", 0x5C7AA8),
        ]
    }()

    private static func pigmentInk(_ id: String, _ name: String, _ hex: UInt32, masstone: UInt32? = nil, granulates: Bool = false,
                                   staining: Float) -> Pigment {
        Pigment(id: id, name: name, ink: InkSlot(colorHex: hex, mode: .absorb, weight: 0, masstoneHex: masstone,
                                                 granulates: granulates, staining: staining))
    }

    static let watercolour: [Pigment] = {
        let d = InkSlot.watercolourPalette
        return [
            named(d[0], "ultramarine", "Ultramarine"), named(d[1], "alizarin", "Alizarin crimson"),
            named(d[2], "raw-sienna", "Raw sienna"), named(d[3], "chinese-white", "Chinese white"),
            pigmentInk("burnt-sienna", "Burnt sienna", 0x8A3B1F, masstone: 0x4A1D0E, granulates: true, staining: 0.4),
            pigmentInk("cerulean", "Cerulean", 0x2A7AB8, masstone: 0x164E7A, granulates: true, staining: 0.1),
            pigmentInk("phthalo", "Phthalo blue", 0x0F4C81, masstone: 0x082440, staining: 0.9),
            pigmentInk("sap-green", "Sap green", 0x4E7A2A, masstone: 0x253D12, staining: 0.5),
            pigmentInk("quinacridone", "Quinacridone rose", 0xC2185B, masstone: 0x6A0A30, staining: 0.8),
            pigmentInk("cadmium-yellow", "Cadmium yellow", 0xE8B21C, masstone: 0xA86A08, staining: 0.3),
            pigmentInk("paynes-grey", "Payne's grey", 0x3E4A57, masstone: 0x1A2028, staining: 0.4),
            Pigment(id: "titanium-white", name: "Titanium white",
                    ink: InkSlot(colorHex: 0xFFFFFF, mode: .scatter(strength: 2.0), weight: 0)),
        ]
    }()

    static let rice: [Pigment] = {
        let d = InkSlot.ricePalette
        return [
            named(d[0], "sumi", "Sumi black"), named(d[1], "indigo", "Indigo"), named(d[2], "vermilion", "Vermilion"),
            named(d[3], "white", "Shell white"),
            pigmentInk("light-sumi", "Light sumi", 0x4A4A4E, staining: 0.7),
            pigmentInk("umber", "Burnt umber", 0x4A2E1F, staining: 0.7),
            pigmentInk("gamboge", "Gamboge", 0xD9A21B, staining: 0.7),
            pigmentInk("malachite", "Malachite", 0x2F8F6A, granulates: true, staining: 0.6),
        ]
    }()

    static let silk: [Pigment] = {
        let d = InkSlot.silkPalette
        return [
            named(d[0], "crimson", "Crimson"), named(d[1], "cobalt", "Cobalt blue"), named(d[2], "golden", "Golden yellow"),
            named(d[3], "white", "White"),
            pigmentInk("turquoise", "Turquoise", 0x1AA6B7, staining: 1), pigmentInk("magenta", "Magenta", 0xC2187A, staining: 1),
            pigmentInk("emerald", "Emerald", 0x1E9E5A, staining: 1), pigmentInk("violet", "Violet", 0x5B2C9E, staining: 1),
            pigmentInk("black", "Black", 0x1C1C1E, staining: 1),
        ]
    }()

    private static func oilPaint(_ id: String, _ name: String, _ hex: UInt32) -> Pigment {
        Pigment(id: id, name: name, ink: InkSlot(colorHex: hex, mode: .absorb, weight: 0))
    }

    static let paints: [Pigment] = {
        let d = InkSlot.canvasPalette
        return [
            named(d[0], "titanium-white", "Titanium white"), named(d[1], "ultramarine", "Ultramarine"),
            named(d[2], "cadmium-red", "Cadmium red"), named(d[3], "yellow-ochre", "Yellow ochre"),
            oilPaint("burnt-umber", "Burnt umber", 0x5A3A22), oilPaint("cadmium-yellow", "Cadmium yellow", 0xF2C21B),
            oilPaint("viridian", "Viridian", 0x1E7A60), oilPaint("ivory-black", "Ivory black", 0x1E1D1B),
            oilPaint("cerulean", "Cerulean", 0x3A82C4), oilPaint("alizarin", "Alizarin", 0x9E1F2E),
        ]
    }()

    // MARK: Built-in palettes

    private struct Entry { let id: String; let name: String; let pigments: [String] }

    private static let builtIn: [String: [Entry]] = [
        "water": [
            Entry(id: "penda", name: "Penda", pigments: ["blue", "pink", "amber", "white"]),
            Entry(id: "lagoon", name: "Lagoon", pigments: ["cyan", "violet", "orange", "white"]),
            Entry(id: "mono", name: "Mono", pigments: ["graphite", "slate", "mist", "white"]),
            Entry(id: "earth", name: "Earth", pigments: ["umber", "rust", "straw", "white"]),
        ],
        "honey": [
            Entry(id: "honey", name: "Honeycomb", pigments: ["chocolate", "red", "gold", "cream"]),
            Entry(id: "orchard", name: "Orchard", pigments: ["plum", "raspberry", "caramel", "cream"]),
        ],
        "milk-in-tea": [
            Entry(id: "milk", name: "Milk", pigments: ["milk", "milk", "milk", "milk"]),
            Entry(id: "chai", name: "Chai", pigments: ["cinnamon", "honey", "cocoa", "milk"]),
        ],
        "oil-on-water": [
            Entry(id: "oil", name: "Lamp oil", pigments: ["amber", "teal", "rose", "violet"]),
            Entry(id: "jewel", name: "Jewel", pigments: ["emerald", "cobalt", "gold", "crimson"]),
        ],
        "marbling": [
            Entry(id: "traditional", name: "Traditional", pigments: ["indigo", "red", "ochre", "white", "black", "olive"]),
            Entry(id: "ebru", name: "Ebru", pigments: ["ultramarine", "rose", "saffron", "white", "turquoise", "clear"]),
        ],
        "suminagashi": [
            Entry(id: "sumi", name: "Sumi", pigments: ["sumi", "indigo", "bengara", "clear"]),
            Entry(id: "ai", name: "Ai", pigments: ["indigo", "ai", "grey", "clear"]),
        ],
        "watercolour-paper": [
            Entry(id: "watercolour", name: "Classic", pigments: ["ultramarine", "alizarin", "raw-sienna", "chinese-white"]),
            Entry(id: "landscape", name: "Landscape", pigments: ["cerulean", "sap-green", "burnt-sienna", "chinese-white"]),
            Entry(id: "botanical", name: "Botanical", pigments: ["quinacridone", "sap-green", "cadmium-yellow", "chinese-white"]),
        ],
        "rice-paper": [
            Entry(id: "sumi", name: "Sumi", pigments: ["sumi", "indigo", "vermilion", "white"]),
            Entry(id: "gongbi", name: "Gongbi", pigments: ["vermilion", "malachite", "gamboge", "white"]),
        ],
        "silk": [
            Entry(id: "silk", name: "Silk", pigments: ["crimson", "cobalt", "golden", "white"]),
            Entry(id: "peacock", name: "Peacock", pigments: ["turquoise", "emerald", "violet", "white"]),
        ],
        "canvas": [
            Entry(id: "studio", name: "Studio", pigments: ["titanium-white", "ultramarine", "cadmium-red", "yellow-ochre"]),
            Entry(id: "earth", name: "Earth", pigments: ["titanium-white", "burnt-umber", "yellow-ochre", "ivory-black"]),
            Entry(id: "seascape", name: "Seascape", pigments: ["titanium-white", "cerulean", "viridian", "cadmium-yellow"]),
        ],
    ]
}
