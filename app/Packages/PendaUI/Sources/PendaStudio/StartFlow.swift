import CoreGraphics
import PendaEngine

// MARK: - Materials

/// The v1 materials as the boards group them (NewCanvas, StudioMaterial): liquids, surfaces and
/// marbling, each preset right under the material it varies (milk in tea under water, linen under
/// canvas, suminagashi under the marbling bath).
public enum MaterialCatalog {
    public enum Group: String, CaseIterable, Sendable {
        case liquids, surfaces, marbling

        public var title: String {
            switch self {
            case .liquids: "Liquids"
            case .surfaces: "Surfaces"
            case .marbling: "Marbling"
            }
        }
    }

    public struct Entry: Sendable, Hashable, Identifiable {
        /// The bundled material's id (MaterialLibrary).
        public let id: String
        public let name: String
        public let group: Group
        /// The material a preset varies, nil for a material of its own.
        public let parent: String?
        /// New canvas's line under the card, and the picker's shorter one.
        public let card: String
        public let picker: String
    }

    public static let entries: [Entry] = [
        Entry(id: "water", name: "Water", group: .liquids, parent: nil,
              card: "Ink billows and sinks.", picker: "Clear and fast"),
        Entry(id: "milk-in-tea", name: "Milk in tea", group: .liquids, parent: "water",
              card: "Milk blooms in tea.", picker: "Blooms in warm tea"),
        Entry(id: "honey", name: "Honey", group: .liquids, parent: nil,
              card: "Ink folds in ribbons.", picker: "Thick and glossy"),
        Entry(id: "oil-on-water", name: "Oil on water", group: .liquids, parent: nil,
              card: "Drops bead, never mix.", picker: "Beads, never mixes"),
        Entry(id: "watercolour-paper", name: "Watercolour paper", group: .surfaces, parent: nil,
              card: "Washes soak in and dry with soft edges.", picker: "Soaks in and dries"),
        Entry(id: "rice-paper", name: "Rice paper", group: .surfaces, parent: nil,
              card: "Thin and thirsty. Ink feathers out.", picker: "Ink feathers out"),
        Entry(id: "canvas", name: "Canvas", group: .surfaces, parent: nil,
              card: "Paint sits on the weave.", picker: "Paint on the weave"),
        Entry(id: "linen", name: "Linen", group: .surfaces, parent: "canvas",
              card: "Coarse weave, earthy.", picker: "Coarse weave"),
        Entry(id: "silk", name: "Silk", group: .surfaces, parent: nil,
              card: "Dye runs along the threads.", picker: "Dye along the threads"),
        Entry(id: "marbling", name: "Marbling bath", group: .marbling, parent: nil,
              card: "Float paint, comb it, lift a print.", picker: "Comb and lift a print"),
        Entry(id: "suminagashi", name: "Suminagashi", group: .marbling, parent: "marbling",
              card: "Ink rings on still water.", picker: "Ink rings on water"),
    ]

    /// The entries a user can choose now (MaterialAvailability, step M0). `entries` keeps them all,
    /// so a saved artwork's material always has its name.
    public static var available: [Entry] { entries.filter { MaterialAvailability.isAvailable($0.id) } }
    /// A group's choosable entries, as New canvas and the picker list them.
    public static func entries(in group: Group) -> [Entry] { available.filter { $0.group == group } }
    public static func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }
    public static func name(_ id: String) -> String { entry(id)?.name ?? id }
    public static func group(of id: String) -> Group { entry(id)?.group ?? .liquids }
}

// MARK: - The start flow

/// Which screen the window shows (step 4.4): Loading while the engine starts, then the Gallery
/// once there is an artwork (step 4.7), else Welcome. Start creating or the Gallery's New canvas
/// open New canvas, Create or opening an artwork the Studio; Back goes to the Gallery (to Welcome
/// while there is none).
public enum StartScreen: Sendable, Equatable {
    case loading, welcome, gallery, newCanvas, studio
}

public struct StartFlow: Sendable, Equatable {
    public private(set) var screen: StartScreen = .loading

    public init(screen: StartScreen = .loading) {
        self.screen = screen
    }

    /// The engine is up: Loading gives way to the Gallery, or Welcome with no artworks.
    public mutating func finishLoading(hasArtworks: Bool = false) {
        if screen == .loading { screen = hasArtworks ? .gallery : .welcome }
    }

    public mutating func startCreating() {
        if screen == .welcome || screen == .gallery { screen = .newCanvas }
    }

    /// Create canvas, with a valid size.
    public mutating func create() {
        if screen == .newCanvas { screen = .studio }
    }

    /// An artwork opened (the Gallery, the File menu or Finder): the Studio.
    public mutating func open() {
        if screen != .loading { screen = .studio }
    }

    /// The Gallery (Back, File > Gallery): Welcome while there is no artwork.
    public mutating func back(hasArtworks: Bool = false) {
        guard screen != .loading else { return }
        screen = hasArtworks ? .gallery : .welcome
    }
}

// MARK: - New canvas

/// New canvas's choices (NewCanvas boards): a size from the tiles or typed, its orientation and
/// resolution, and the material. Sizes the engine cannot hold show why and disable Create.
public struct NewCanvasForm: Sendable, Equatable {
    public struct Preset: Sendable, Equatable, Identifiable {
        public let id: String
        public let title: String
        public let size: GridSize
        /// The paper it is for, in mm, nil for a screen size.
        public let paper: (width: Int, height: Int)?

        public static func == (a: Preset, b: Preset) -> Bool { a.id == b.id && a.size == b.size }

        /// What the tile says under its name: pixels, or paper and its resolution.
        public var detail: String {
            guard let paper else { return "\(size.width) × \(size.height) px" }
            return "\(paper.width) × \(paper.height) mm, \(dpi) dpi"
        }

        /// The resolution the size gives on its paper (72 for a screen size).
        public var dpi: Int {
            guard let paper else { return NewCanvasForm.screenDPI }
            return Int((Double(size.width) / (Double(paper.width) / 25.4)).rounded())
        }
    }

    public static let screenDPI = 72

    /// The NewCanvas board's tiles. Square is 2880 px (the largest square the 8.3 MP budget holds;
    /// the board says 2048). The board's A4 and A3 at 300 dpi are far past it, so each is the
    /// largest size of its paper's shape that fits, and its tile says the resolution that gives.
    public static let presets: [Preset] = {
        let a = CanvasSize.largest(aspect: 210, 297)
        return [
            Preset(id: "square", title: "Square", size: CanvasSize.square, paper: nil),
            Preset(id: "landscape", title: "Landscape", size: CanvasSize.landscape, paper: nil),
            Preset(id: "portrait", title: "Portrait", size: CanvasSize.portrait, paper: nil),
            Preset(id: "wallpaper", title: "Mac wallpaper", size: GridSize(width: 3456, height: 2234), paper: nil),
            Preset(id: "a4", title: "Print A4", size: a, paper: (210, 297)),
            Preset(id: "a3", title: "Print A3", size: a, paper: (297, 420)),
        ]
    }()

    public enum Field: Sendable { case width, height, resolution }

    public var widthText: String
    public var heightText: String
    public var resolutionText: String
    /// The tile lit: set by choosing one, cleared by typing a size of one's own.
    public private(set) var preset: String?
    public var materialID: String
    public var group: MaterialCatalog.Group

    /// A material not available now (MaterialAvailability) starts on Water.
    public init(materialID: String = "water") {
        let landscape = Self.presets[1]
        widthText = "\(landscape.size.width)"
        heightText = "\(landscape.size.height)"
        resolutionText = "\(landscape.dpi)"
        preset = landscape.id
        self.materialID = MaterialAvailability.isAvailable(materialID) ? materialID : "water"
        group = MaterialCatalog.group(of: self.materialID)
    }

    public mutating func choose(preset id: String) {
        guard let chosen = Self.presets.first(where: { $0.id == id }) else { return }
        preset = id
        widthText = "\(chosen.size.width)"
        heightText = "\(chosen.size.height)"
        resolutionText = "\(chosen.dpi)"
    }

    /// Typing into a field; the size no longer one tile's unless it still matches it.
    public mutating func set(_ field: Field, _ text: String) {
        let digits = String(text.filter(\.isNumber).prefix(6))
        switch field {
        case .width: widthText = digits
        case .height: heightText = digits
        case .resolution: resolutionText = digits
        }
        if field != .resolution, let current = preset, Self.presets.first(where: { $0.id == current })?.size != size {
            preset = nil
        }
    }

    /// Portrait: the longer side upright. Turning swaps the sides; a tile follows when one matches.
    public var isPortrait: Bool { (Int(heightText) ?? 0) > (Int(widthText) ?? 0) }

    public mutating func setPortrait(_ portrait: Bool) {
        guard portrait != isPortrait, widthText != heightText else { return }
        swap(&widthText, &heightText)
        let turned = size
        preset = Self.presets.first { $0.paper == nil && $0.size == turned }?.id
            ?? Self.presets.first { $0.id == preset && $0.size == turned }?.id
    }

    // MARK: Base (step BC1)

    /// The base chosen here; nil: the material's own (Paper white on paper materials).
    public private(set) var baseChoice: UInt32?
    /// Custom's hex field text while it is open.
    public var customBaseText: String?

    /// Surfaces: New canvas starts them on Paper white.
    public static func startsOnPaperWhite(_ materialID: String) -> Bool { MaterialCatalog.group(of: materialID) == .surfaces }

    /// The base the new canvas gets: nil for the material's own.
    public var base: UInt32? { baseChoice ?? (Self.startsOnPaperWhite(materialID) ? BaseColour.paperWhite : nil) }

    public mutating func choose(base hex: UInt32) {
        baseChoice = hex & 0xFF_FFFF
        customBaseText = nil
    }

    /// Custom: the hex field opens on the base shown (again: it closes).
    public mutating func toggleCustomBase(shown: UInt32) {
        customBaseText = customBaseText == nil ? BaseColour.hexString(shown) : nil
    }

    public mutating func editCustomBase(_ text: String) { customBaseText = String(text.prefix(7)) }

    /// Return in the hex field: a valid colour becomes the base; anything else leaves it.
    public mutating func commitCustomBase() {
        if let text = customBaseText, let hex = BaseColour.parse(text.trimmingCharacters(in: .whitespaces)) {
            baseChoice = hex
        }
        customBaseText = nil
    }

    public mutating func choose(material id: String) {
        // Only a material a user can choose now (step M0).
        guard MaterialAvailability.isAvailable(id) else { return }
        materialID = id
        group = MaterialCatalog.group(of: id)
    }

    /// Showing a group's cards keeps the material until one of them is chosen.
    public mutating func show(_ group: MaterialCatalog.Group) {
        self.group = group
    }

    // Validation

    public static let minimumDPI = 1
    public static let maximumDPI = 1200

    /// What is wrong with a field, nil when nothing is. The area limit shows under Height.
    public func message(_ field: Field) -> String? {
        switch field {
        case .width, .height:
            let text = field == .width ? widthText : heightText
            guard let side = Int(text) else { return "Enter a size in px" }
            switch CanvasSize.problem(side: side) {
            case .tooShort: return "At least \(Self.grouped(CanvasSize.minimumSide)) px"
            case .tooLong: return "Up to \(Self.grouped(CanvasSize.maximumSide)) px"
            case nil: break
            }
            if field == .height, let width = Int(widthText), CanvasSize.problem(side: width) == nil,
               !CanvasSize.hasAllowedArea(width: width, height: side) {
                return String(format: "Up to %.1f megapixels", Double(CanvasSize.maximumPixels) / 1_000_000)
            }
            return nil
        case .resolution:
            guard let dpi = Int(resolutionText), (Self.minimumDPI...Self.maximumDPI).contains(dpi) else {
                return "\(Self.minimumDPI) to \(Self.grouped(Self.maximumDPI)) dpi"
            }
            return nil
        }
    }

    /// The size to create, nil while it is not one the engine holds.
    public var size: GridSize? {
        guard let width = Int(widthText), let height = Int(heightText),
              CanvasSize.isValid(width: width, height: height) else { return nil }
        return GridSize(width: width, height: height)
    }

    public var resolution: Int? {
        message(.resolution) == nil ? Int(resolutionText) : nil
    }

    public var canCreate: Bool {
        size != nil && resolution != nil && MaterialCatalog.entry(materialID) != nil && MaterialAvailability.isAvailable(materialID)
    }

    /// The Create bar's size: "3840 × 2160 px", or "Custom size" while it is not valid.
    public var sizeText: String {
        guard let size else { return "Custom size" }
        return "\(size.width) × \(size.height) px"
    }

    /// Thousands with a space, as the boards write them ("4 096").
    static func grouped(_ value: Int) -> String {
        let digits = Array(String(value))
        var out = ""
        for (index, digit) in digits.enumerated() {
            if index > 0, (digits.count - index) % 3 == 0 { out.append(" ") }
            out.append(digit)
        }
        return out
    }
}

// MARK: - Material picker

/// What choosing a material in the Studio's picker does (StudioMaterial, step 4.4).
public enum MaterialChoice: Sendable, Equatable {
    /// The material in use: nothing.
    case none
    /// The canvas is empty: the material changes in place.
    case switchInPlace
    /// The canvas has painting: ask first, as starting over clears it.
    case confirm(title: String, message: String, action: String)

    public static func choose(_ id: String, current: String, isPainted: Bool) -> MaterialChoice {
        guard id != current else { return .none }
        guard isPainted else { return .switchInPlace }
        return .confirm(title: "Start a new canvas with \(MaterialCatalog.name(id))?",
                        message: "This painting will be cleared.", action: "New canvas")
    }
}
