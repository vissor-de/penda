import SwiftUI

private typealias T = PendaTokens
private typealias C = PendaTokens.Colour

/// The Colour sheet (step C6: ColourField, ColourPigments, ColourSaved boards), above the dock: the
/// colour new marks lay, chosen on a tone field, from the material's pigments, or from saved
/// colours and collections.
public struct ColourSheetSpec {
    public enum Tab: String, CaseIterable, Sendable {
        case field = "Field"
        case pigments = "Pigments"
        case saved = "Saved"
    }

    /// One of the material's pigments (ColourPigments): its own colour, which its card's wash fades
    /// from into the ground, and up to two tags.
    public struct Pigment: Identifiable, Equatable {
        public var id: String
        public var name: String
        public var colour: UInt32
        public var tags: [String]
        public var isCurrent: Bool
        public init(id: String, name: String, colour: UInt32, tags: [String], isCurrent: Bool) {
            self.id = id
            self.name = name
            self.colour = colour
            self.tags = tags
            self.isCurrent = isCurrent
        }
    }

    /// A named collection of colours (ColourSaved).
    public struct Collection: Identifiable, Equatable {
        public var id: String
        public var name: String
        public var colours: [UInt32]
        public init(id: String, name: String, colours: [UInt32]) {
            self.id = id
            self.name = name
            self.colours = colours
        }
        public var countText: String { colours.count == 1 ? "1 colour" : "\(colours.count) colours" }
    }

    public struct Actions {
        public var selectTab: @MainActor (Tab) -> Void = { _ in }
        /// Pick from canvas: the next click on the canvas sets the colour (again: stops picking).
        public var pickFromCanvas: @MainActor () -> Void = {}
        /// Step HM2: the hand the sheet edits: 0 the right hand (primary), 1 the left (secondary).
        public var selectHand: @MainActor (Int) -> Void = { _ in }
        /// A colour chosen whole: a tone, a recent, a pigment, a saved colour, a strip's segment.
        public var setColour: @MainActor (UInt32) -> Void = { _ in }
        /// The tone square: saturation (left to right) and value (top to bottom), 0...1.
        public var setTone: @MainActor (Double, Double) -> Void = { _, _ in }
        /// The hue strip, 0..<360°.
        public var setHue: @MainActor (Double) -> Void = { _ in }
        public var beginHexEdit: @MainActor () -> Void = {}
        public var editHex: @MainActor (String) -> Void = { _ in }
        public var commitHex: @MainActor () -> Void = {}
        /// Save colour and the "+" of Saved colours.
        public var saveColour: @MainActor () -> Void = {}
        public var removeSaved: @MainActor (UInt32) -> Void = { _ in }
        public var newCollection: @MainActor () -> Void = {}
        public var beginRename: @MainActor (String) -> Void = { _ in }
        public var editName: @MainActor (String) -> Void = { _ in }
        public var commitRename: @MainActor () -> Void = {}
        public var deleteCollection: @MainActor (String) -> Void = { _ in }
        public var addToCollection: @MainActor (String) -> Void = { _ in }
        /// "Show all N": every collection, in place.
        public var showAllCollections: @MainActor () -> Void = {}
        /// A collection's "…": opens its popover (Rename, Delete, Add current colour); nil closes it.
        public var showCollectionMenu: @MainActor (String?) -> Void = { _ in }
        /// Step BC1: a base preset chosen (one undo step).
        public var setBase: @MainActor (UInt32) -> Void = { _ in }
        /// Step BC1: Custom, the Field edits the base instead of the paint colour (again: back to the paint).
        public var customBase: @MainActor () -> Void = {}
        /// Step HC1: the sheet's close button (as the dock's swatch closes it).
        public var close: @MainActor () -> Void = {}
        public init() {}
    }

    /// Step BC1: the canvas's base presets (sRGB), as the new canvas screen offers them too.
    public static let basePresets: [(name: String, hex: UInt32)] = T.CanvasBase.presets

    public var tab: Tab
    public var materialName: String
    /// The active colour, sRGB 0xRRGGBB, and where it sits on the field (hue 0..<360, the others
    /// 0...1; the hue holds through greys).
    public var colour: UInt32
    public var hue: Double
    public var saturation: Double
    public var value: Double
    /// The hex field's text while it is edited, else nil.
    public var hexText: String?
    public var paintsLike: String
    public var tags: [String]
    /// Light to dark: eleven tones, and the family they belong to ("Ultramarine family").
    public var tones: [UInt32]
    /// The tone nearest the colour in lightness, ringed.
    public var currentTone: Int?
    public var family: String
    /// The last colours used in a mark on this material, newest first (up to eleven).
    public var recents: [UInt32]
    /// What the next mark paints with, when it is not the colour itself; nil when it is.
    public var status: String?
    /// The material's ground, which a pigment's wash fades into.
    public var ground: UInt32
    public var pigmentsIntro: String
    public var pigments: [Pigment]
    public var saved: [UInt32]
    public var canSave: Bool
    /// Oldest first, as kept; the sheet lists them newest first.
    public var collections: [Collection]
    /// "Show all N" was used: every collection is listed, not only the most recent four.
    public var showsAllCollections: Bool
    /// The hue strip's 36 stops (OKLCH, sRGB 0xRRGGBB) and the ring's fill at the hue; the app
    /// gives them from the colour model, else the plain hue circle stands in.
    public var hueStops: [UInt32]
    public var hueFill: UInt32?
    /// The collection whose "…" popover is open.
    public var collectionMenu: String?
    /// The collection being renamed and its name field's text.
    public var renaming: String?
    public var nameText: String
    public var isPicking: Bool
    /// Step BC1: the canvas's base as shown (sRGB 0xRRGGBB), and whether the Field edits it.
    public var base: UInt32 = 0
    public var editsBase = false
    /// Step HM2: the hand whose colour the sheet edits (0 right, 1 left); nil, no hand choice
    /// ("Two hands, two colours" off).
    public var hand: Int?
    public var actions: Actions

    public init(tab: Tab = .field, materialName: String, colour: UInt32, hue: Double, saturation: Double, value: Double,
                hexText: String? = nil, paintsLike: String, tags: [String], tones: [UInt32], currentTone: Int? = nil, family: String,
                recents: [UInt32], status: String?, ground: UInt32, pigmentsIntro: String, pigments: [Pigment],
                saved: [UInt32], canSave: Bool, collections: [Collection], showsAllCollections: Bool = false,
                hueStops: [UInt32] = [], hueFill: UInt32? = nil, collectionMenu: String? = nil, renaming: String? = nil, nameText: String = "",
                isPicking: Bool = false, actions: Actions = Actions()) {
        self.tab = tab
        self.materialName = materialName
        self.colour = colour
        self.hue = hue
        self.saturation = saturation
        self.value = value
        self.hexText = hexText
        self.paintsLike = paintsLike
        self.tags = tags
        self.tones = tones
        self.currentTone = currentTone
        self.family = family
        self.recents = recents
        self.status = status
        self.ground = ground
        self.pigmentsIntro = pigmentsIntro
        self.pigments = pigments
        self.saved = saved
        self.canSave = canSave
        self.collections = collections
        self.showsAllCollections = showsAllCollections
        self.hueStops = hueStops
        self.hueFill = hueFill
        self.collectionMenu = collectionMenu
        self.renaming = renaming
        self.nameText = nameText
        self.isPicking = isPicking
        self.actions = actions
    }

    /// The collections the Saved tab lists, newest first: the four most recent until "Show all".
    public var listedCollections: [Collection] {
        let newest = Array(collections.reversed())
        return showsAllCollections ? newest : Array(newest.prefix(PendaTokens.Colour.collectionsShown))
    }

    /// "Show all 6", while some collections are not listed.
    public var showAllTitle: String? {
        listedCollections.count < collections.count ? "Show all \(collections.count)" : nil
    }

    /// "#3050AA".
    public static func hexString(_ hex: UInt32) -> String { String(format: "#%06X", hex & 0xFF_FFFF) }

    /// One control of the sheet and what using it does, for checking that none is dead: every
    /// control the three tabs draw, each with the action the view gives it.
    public struct Control {
        public let tab: Tab?
        public let name: String
        public let run: @MainActor () -> Void
    }

    /// Every control the sheet shows, in the order the views draw them (the header and tabs first).
    @MainActor public var controls: [Control] {
        let a = actions
        var list: [Control] = Self.basePresets.map { preset in Control(tab: nil, name: "Base \(preset.name)") { a.setBase(preset.hex) } }
        list.append(Control(tab: nil, name: "Custom base", run: a.customBase))
        list += Tab.allCases.map { tab in Control(tab: nil, name: tab.rawValue) { a.selectTab(tab) } }
        list.append(Control(tab: nil, name: "Pick from canvas", run: a.pickFromCanvas))
        list.append(Control(tab: .field, name: "Tone and strength") { a.setTone(0.25, 0.75) })
        list.append(Control(tab: .field, name: "Hue") { a.setHue(120) })
        list.append(Control(tab: .field, name: "Hex", run: a.beginHexEdit))
        list.append(Control(tab: .field, name: "Save colour", run: a.saveColour))
        list += tones.map { hex in Control(tab: .field, name: "Tone \(Self.hexString(hex))") { a.setColour(hex) } }
        list += recents.map { hex in Control(tab: .field, name: "Recent \(Self.hexString(hex))") { a.setColour(hex) } }
        list += pigments.map { pigment in Control(tab: .pigments, name: pigment.name) { a.setColour(pigment.colour) } }
        list += saved.map { hex in Control(tab: .saved, name: "Saved \(Self.hexString(hex))") { a.setColour(hex) } }
        list += saved.map { hex in Control(tab: .saved, name: "Remove \(Self.hexString(hex))") { a.removeSaved(hex) } }
        list.append(Control(tab: .saved, name: "Save current colour", run: a.saveColour))
        list.append(Control(tab: .saved, name: "New collection", run: a.newCollection))
        if let title = showAllTitle { list.append(Control(tab: .saved, name: title, run: a.showAllCollections)) }
        for collection in listedCollections {
            list += collection.colours.map { hex in
                Control(tab: .saved, name: "\(collection.name) \(Self.hexString(hex))") { a.setColour(hex) }
            }
            list.append(Control(tab: .saved, name: "More for \(collection.name)") { a.showCollectionMenu(collection.id) })
            list.append(Control(tab: .saved, name: "Rename \(collection.name)") { a.beginRename(collection.id) })
            list.append(Control(tab: .saved, name: "Delete \(collection.name)") { a.deleteCollection(collection.id) })
            list.append(Control(tab: .saved, name: "Add current colour to \(collection.name)") { a.addToCollection(collection.id) })
        }
        return list
    }
}

// MARK: - Sheet

struct ColourSheet: View {
    let spec: ColourSheetSpec
    /// The room between the top bar and the dock; the sheet is as tall as its tab, never more.
    var maxHeight: CGFloat = .infinity

    var body: some View {
        // The panel wraps the content exactly: its own height plus the padding, never more than
        // the room between the bars (step C6-fix2). The background goes on after that sizing.
        HuggingHeight(maxHeight: maxHeight) {
            ColourSheetContent(spec: spec)
                .padding(C.padding + T.Layout.panelStroke)
        }
        .frame(width: C.width)
        .clipped()
        .background(PanelBackground(radius: T.Radius.colour))
        .animation(T.Motion.panel, value: spec.tab)
        .animation(T.Motion.panel, value: spec.showsAllCollections)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Colour")
        .handChromeRegion("colour")
    }
}

/// The sheet in the room between the bars, as the studio places it: standing on the gap above
/// the dock, as tall as its tab (step C6-fix2).
struct ColourSheetHost: View {
    let spec: ColourSheetSpec
    let area: CGSize
    /// Step DK1: under a top dock the sheet hangs from its top edge; above a bottom dock it stands
    /// on its bottom edge.
    var hangs = false

    var body: some View {
        ColourSheet(spec: spec, maxHeight: area.height)
            .frame(width: area.width, height: area.height, alignment: hangs ? .top : .bottom)
    }
}

/// Heights of the Colour sheet as it renders (offscreen, as the snapshot tool draws it), in points.
@MainActor
public enum ColourSheetMetrics {
    /// The sheet's content alone (header, tabs, the tab), at the sheet's content width.
    public static func contentHeight(_ spec: ColourSheetSpec) -> CGFloat? {
        let renderer = ImageRenderer(content: ColourSheetContent(spec: spec).frame(width: contentWidth).environment(\.colorScheme, .dark))
        renderer.scale = scale
        return renderer.cgImage.map { CGFloat($0.height) / scale }
    }

    /// The panel's drawn height when the studio places the sheet in `area` (the room between the
    /// bars): from its first drawn row to the area's bottom edge, down the middle.
    public static func panelHeight(_ spec: ColourSheetSpec, area: CGSize) -> CGFloat? {
        let renderer = ImageRenderer(content: ColourSheetHost(spec: spec, area: area).environment(\.colorScheme, .dark))
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // Rows from the top in the buffer; the first with any alpha down the middle is the panel's top.
        let column = width / 2
        guard let top = (0..<height).first(where: { pixels[($0 * width + column) * 4 + 3] > 0 }) else { return 0 }
        return CGFloat(height - top) / scale
    }

    /// Two pixels a point: heights to half a point.
    private static let scale: CGFloat = 2
}

/// The sheet's header, tabs and the current tab, without the panel.
struct ColourSheetContent: View {
    let spec: ColourSheetSpec

    var body: some View {
        VStack(alignment: .leading, spacing: C.gap) {
            if let hand = spec.hand {
                // Step HM2: whose colour the sheet edits.
                SegmentedChoice(spec: ChoiceSpec(label: "Hand", style: .segmented,
                                                 options: [.init(id: "0", title: "Right hand"), .init(id: "1", title: "Left hand")],
                                                 selected: String(hand)) { id in
                    if let index = Int(id) { spec.actions.selectHand(index) }
                }, handID: "colour.hand")
            }
            header
            BaseRow(spec: spec)
            SegmentedChoice(spec: ChoiceSpec(label: "Colour view", style: .segmented,
                                             options: ColourSheetSpec.Tab.allCases.map { .init(id: $0.rawValue, title: $0.rawValue) },
                                             selected: spec.tab.rawValue) { id in
                if let tab = ColourSheetSpec.Tab(rawValue: id) { spec.actions.selectTab(tab) }
            }, handID: "colour.tab")
            switch spec.tab {
            case .field: ColourFieldTab(spec: spec)
            case .pigments: ColourPigmentsTab(spec: spec)
            case .saved: ColourSavedTab(spec: spec)
            }
        }
        .foregroundStyle(T.Neutral.text.color)
    }

    private var header: some View {
        HStack {
            HStack(alignment: .firstTextBaseline, spacing: C.titleGap) {
                Text("Colour").pendaType(T.Typeface.heading)
                Text(spec.materialName).pendaType(T.Typeface.note).foregroundStyle(T.Neutral.textSecondary.color)
            }
            Spacer(minLength: 0)
            PhysicsButton(title: "Pick from canvas", icon: .pickColour, isPrimary: spec.isPicking,
                          action: spec.actions.pickFromCanvas)
                .accessibilityAddTraits(spec.isPicking ? .isSelected : [])
            IconButton(icon: .close, label: "Close colours", handID: "colour.close", action: spec.actions.close)
        }
        .frame(height: T.Layout.iconButton)
    }
}

/// The content's width inside the sheet's padding and stroke.
private var contentWidth: CGFloat { C.width - 2 * (C.padding + T.Layout.panelStroke) }
/// Eleven circles across the content, the first and last at its edges.
private var rowSpacing: CGFloat {
    (contentWidth - CGFloat(C.rowCount) * C.swatch) / CGFloat(C.rowCount - 1)
}
/// A box inside the sheet: the panel's radius less the sheet's padding.
/// UP1 (rule d): Control, the panel being Control plus its inset.
private var innerRadius: CGFloat { T.Radius.control }

private func colour(_ hex: UInt32) -> Color { ColorToken(ColourSheetSpec.hexString(hex), hex).color }

// MARK: - Base (step BC1)

/// The canvas's base: the current base, five presets and Custom, which opens the Field on the base.
struct BaseRow: View {
    let spec: ColourSheetSpec

    private var isPreset: Bool { ColourSheetSpec.basePresets.contains { $0.hex == spec.base } }

    var body: some View {
        VStack(alignment: .leading, spacing: C.labelGap) {
            HStack {
                Text("Base")
                Spacer(minLength: 0)
                Text(ColourSheetSpec.hexString(spec.base)).monospacedDigit()
            }
            .pendaType(T.Typeface.note)
            .foregroundStyle(T.Neutral.textSecondary.color)
            HStack(spacing: rowSpacing) {
                Circle().fill(colour(spec.base))
                    .overlay(Circle().strokeBorder(T.Neutral.textSecondary.color, lineWidth: C.ringBorder))
                    .padding(C.swatchInset)
                    .frame(width: C.swatch, height: C.swatch)
                    .accessibilityElement()
                    .accessibilityLabel("Base \(ColourSheetSpec.hexString(spec.base))")
                ForEach(ColourSheetSpec.basePresets, id: \.hex) { preset in
                    SwatchButton(hex: preset.hex, label: "Base \(preset.name)",
                                 isSelected: !spec.editsBase && spec.base == preset.hex) {
                        spec.actions.setBase(preset.hex)
                    }
                }
                CustomBaseButton(isSelected: spec.editsBase || !isPreset, action: spec.actions.customBase)
                    .handTarget(id: "colour.base.custom", shape: .circle, action: spec.actions.customBase)
            }
            .frame(height: C.swatch, alignment: .leading)
        }
    }
}

/// Custom: the hue circle as a swatch; it opens the Field on the base.
struct CustomBaseButton: View {
    let isSelected: Bool
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Circle().fill(AngularGradient(colors: stride(from: 0.0, through: 360, by: 30).map {
                Color(hue: min($0, 359.999) / 360, saturation: 0.55, brightness: 0.95)
            }, center: .center))
                .padding(C.swatchInset)
                .frame(width: C.swatch, height: C.swatch)
                .background {
                    if isSelected {
                        Circle().fill(T.Surface.field.color)
                            .overlay(Circle().strokeBorder(T.Stroke.strong.gradient.linear, lineWidth: T.Stroke.ringWidth))
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(PendaButtonStyle(shape: Circle()))
        .accessibilityLabel("Custom base")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Field

struct ColourFieldTab: View {
    let spec: ColourSheetSpec

    var body: some View {
        VStack(alignment: .leading, spacing: C.gap) {
            HStack(alignment: .top, spacing: C.columnGap) {
                ToneSquare(hue: spec.hue, saturation: spec.saturation, value: spec.value, colour: spec.colour,
                           set: spec.actions.setTone)
                    .frame(width: C.toneSquare.width, height: C.toneSquare.height)
                preview
                    .frame(height: C.toneSquare.height)
            }
            HueStrip(hue: spec.hue, stops: spec.hueStops, fill: spec.hueFill, set: spec.actions.setHue)
                .frame(height: C.hue)
            SwatchRow(label: "Light to dark", note: spec.family, colours: spec.tones, prefix: "Tone",
                      selected: spec.currentTone, set: spec.actions.setColour)
            SwatchRow(label: "Recent", note: nil, colours: spec.recents, prefix: "Recent", selected: nil,
                      set: spec.actions.setColour)
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: C.columnInside) {
            RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
                .fill(colour(spec.colour))
                .frame(maxHeight: .infinity)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: C.textGap) {
                if let text = spec.hexText {
                    NameField(text: text, placeholder: "Hex colour", set: spec.actions.editHex, submit: spec.actions.commitHex)
                } else {
                    Button(action: spec.actions.beginHexEdit) {
                        Text(ColourSheetSpec.hexString(spec.colour))
                            .pendaType(T.Typeface.heading)
                            .monospacedDigit()
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PendaButtonStyle.link)
                    .accessibilityLabel("Hex \(ColourSheetSpec.hexString(spec.colour)), edit")
                }
                Text(spec.paintsLike).pendaType(T.Typeface.note).foregroundStyle(T.Neutral.textSecondary.color)
            }
            if !spec.tags.isEmpty {
                HStack(spacing: C.tagGap) { ForEach(spec.tags, id: \.self) { TagChip(text: $0) } }
            }
            if let status = spec.status {
                Text(status)
                    .pendaType(T.Typeface.note)
                    .foregroundStyle(T.Neutral.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PhysicsButton(title: "Save colour", icon: .add, isPrimary: false, fillsWidth: true, isEnabled: spec.canSave,
                          action: spec.actions.saveColour)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A pigment's or colour's tag ("Granulates").
struct TagChip: View {
    let text: String

    var body: some View {
        Text(text)
            .pendaType(T.Typeface.small)
            .foregroundStyle(T.Neutral.textSecondary.color)
            .lineLimit(1)
            .padding(.horizontal, C.tagPadding.width)
            .padding(.vertical, C.tagPadding.height)
            .background(T.Surface.selected.color, in: Capsule())
            .fixedSize()
    }
}

/// Saturation left to right, value top to bottom, for the hue; a ring of the colour where it sits,
/// dragged to change it.
struct ToneSquare: View {
    let hue: Double
    let saturation: Double
    let value: Double
    let colour: UInt32
    let set: @MainActor (Double, Double) -> Void

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let shape = RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
            ZStack(alignment: .topLeading) {
                shape.fill(LinearGradient(colors: [.white, Color(hue: hue / 360, saturation: 1, brightness: 1)],
                                          startPoint: .leading, endPoint: .trailing))
                shape.fill(LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom))
                Ring(fill: ColourViewsColour.of(colour), size: C.squareRing)
                    .position(x: saturation * size.width, y: (1 - value) * size.height)
            }
            .contentShape(shape)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                set(min(max(drag.location.x / max(size.width, 1), 0), 1), min(max(1 - drag.location.y / max(size.height, 1), 0), 1))
            })
            // Step HC2: a hand drags the ring in 2D, kept to the square, through the same setter.
            .handTarget(id: "colour.tone", kind: .area2D, shape: .rounded(innerRadius), drag: .area { share in
                set(share.x, 1 - share.y)
            })
        }
        .accessibilityElement()
        .accessibilityLabel("Tone and strength")
        .accessibilityValue("\(Int((saturation * 100).rounded())) % strength, \(Int((value * 100).rounded())) % light")
        .accessibilityAdjustableAction { direction in
            let step = T.Control.sliderStep
            set(min(max(saturation + (direction == .increment ? step : -step), 0), 1), value)
        }
    }
}

/// The hues left to right in a capsule, at one perceived lightness (OKLCH stops from the app); a
/// ring of the colour at that hue where the colour's sits.
struct HueStrip: View {
    let hue: Double
    var stops: [UInt32] = []
    var fill: UInt32?
    let set: @MainActor (Double) -> Void

    private var gradient: [Color] {
        stops.count > 1 ? stops.map(colour) : stride(from: 0.0, through: 360, by: 30).map {
            Color(hue: min($0, 359.999) / 360, saturation: 1, brightness: 1)
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width, ring = C.hue
            let span = max(width - ring, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(LinearGradient(colors: gradient, startPoint: .leading, endPoint: .trailing))
                Ring(fill: fill.map(colour) ?? Color(hue: hue / 360, saturation: 1, brightness: 1), size: ring)
                    .position(x: ring / 2 + span * hue / 360, y: proxy.size.height / 2)
            }
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                set(Self.hue(at: drag.location.x, ring: ring, span: span))
            })
            // Step HC2: a hand drags it as a 2D area (the hue follows across it), the same mapping.
            .handTarget(id: "colour.hue", kind: .area2D, shape: .capsule, drag: .area { share in
                set(Self.hue(at: share.x * width, ring: ring, span: span))
            })
        }
        .accessibilityElement()
        .accessibilityLabel("Hue")
        .accessibilityValue("\(Int(hue.rounded()))°")
        .accessibilityAdjustableAction { direction in
            let next = hue + (direction == .increment ? 18 : -18)
            set((next + 360).truncatingRemainder(dividingBy: 360))
        }
    }
}

extension HueStrip {
    /// The hue at `x` along the strip (the ring's centre stays inside it).
    static func hue(at x: CGFloat, ring: CGFloat, span: CGFloat) -> Double {
        min(max((x - ring / 2) / span, 0), 1) * 359.999
    }
}

/// A drag handle: the colour inside a ring of Text.
struct Ring: View {
    let fill: Color
    let size: CGFloat

    var body: some View {
        Circle().fill(fill)
            .overlay(Circle().strokeBorder(T.Neutral.text.color, lineWidth: C.ringBorder))
            .frame(width: size, height: size)
            .allowsHitTesting(false)
    }
}

/// Colours as SwiftUI shows them.
enum ColourViewsColour {
    static func of(_ hex: UInt32) -> Color { colour(hex) }
}

/// A labelled row of colour circles, eleven across; the selected one ringed.
struct SwatchRow: View {
    let label: String
    let note: String?
    let colours: [UInt32]
    let prefix: String
    /// The index ringed, nil for none.
    let selected: Int?
    let set: @MainActor (UInt32) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: C.labelGap) {
            HStack {
                Text(label)
                Spacer(minLength: 0)
                if let note { Text(note) }
            }
            .pendaType(T.Typeface.note)
            .foregroundStyle(T.Neutral.textSecondary.color)
            HStack(spacing: rowSpacing) {
                ForEach(Array(colours.prefix(C.rowCount).enumerated()), id: \.offset) { index, hex in
                    SwatchButton(hex: hex, label: "\(prefix) \(ColourSheetSpec.hexString(hex))", isSelected: index == selected) {
                        set(hex)
                    }
                }
            }
            .frame(height: C.swatch, alignment: .leading)
        }
    }
}

/// A colour as a 104 px circle, 8 px inside the strong ring when it is the active colour.
struct SwatchButton: View {
    let hex: UInt32
    let label: String
    let isSelected: Bool
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Circle().fill(colour(hex))
                .padding(C.swatchInset)
                .frame(width: C.swatch, height: C.swatch)
                .background {
                    if isSelected {
                        Circle().fill(T.Surface.field.color)
                            .overlay(Circle().strokeBorder(T.Stroke.strong.gradient.linear, lineWidth: T.Stroke.ringWidth))
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(PendaButtonStyle(shape: Circle()))
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .handTarget(id: "colour.swatch.\(label)", shape: .circle, action: action)
    }
}

// MARK: - Pigments

struct ColourPigmentsTab: View {
    let spec: ColourSheetSpec

    var body: some View {
        VStack(alignment: .leading, spacing: C.gap) {
            Text(spec.pigmentsIntro).pendaType(T.Typeface.note).foregroundStyle(T.Neutral.textSecondary.color)
            // A plain grid, four across (at most three rows): no lazy container or scroll view, so
            // it draws offscreen too (step C6-fix).
            Grid(alignment: .topLeading, horizontalSpacing: C.pigmentGap, verticalSpacing: C.pigmentGap) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(0..<C.pigmentColumns, id: \.self) { column in
                            if column < row.count {
                                let pigment = row[column]
                                PigmentCard(pigment: pigment, ground: spec.ground) { spec.actions.setColour(pigment.colour) }
                            } else {
                                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            }
                        }
                    }
                }
            }
        }
    }

    private var rows: [[ColourSheetSpec.Pigment]] {
        stride(from: 0, to: spec.pigments.count, by: C.pigmentColumns).map {
            Array(spec.pigments[$0..<min($0 + C.pigmentColumns, spec.pigments.count)])
        }
    }
}

/// A pigment (ColourPigments): its wash fading into the material's ground, its name and two tags;
/// the active pigment in the strong stroke.
struct PigmentCard: View {
    let pigment: ColourSheetSpec.Pigment
    let ground: UInt32
    let action: @MainActor () -> Void
    /// Step HP2: the card's radius (its fill and stroke), and the hand outline's.
    static let radius = T.Radius.control
    static let handShape = HandTargetShape.rounded(radius)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        // The board's wash: the pigment's own colour, holding to a third, fading into the ground.
        let wash = colour(pigment.colour)
        Button(action: action) {
            VStack(alignment: .leading, spacing: C.cardInside) {
                RoundedRectangle(cornerRadius: T.Radius.control - C.cardPadding, style: .continuous)
                    .fill(colour(ground))
                    .overlay {
                        RoundedRectangle(cornerRadius: T.Radius.control - C.cardPadding, style: .continuous)
                            .fill(LinearGradient(stops: [.init(color: wash, location: 0), .init(color: wash, location: 0.34),
                                                         .init(color: wash.opacity(0.53), location: 0.72),
                                                         .init(color: wash.opacity(0.15), location: 1)],
                                                 startPoint: .leading, endPoint: .trailing))
                    }
                    .frame(height: C.wash)
                VStack(alignment: .leading, spacing: C.cardTextGap) {
                    Text(pigment.name).pendaType(T.Typeface.label).lineLimit(1)
                    HStack(spacing: C.cardTagGap) { ForEach(pigment.tags.prefix(2), id: \.self) { TagChip(text: $0) } }
                }
                .padding(.horizontal, C.cardTextInset)
                .padding(.bottom, C.cardTextInset)
            }
            .foregroundStyle(T.Neutral.text.color)
            .padding(C.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                shape.fill(T.Surface.field.color)
                    .overlay(shape.strokeBorder(pigment.isCurrent ? T.Stroke.strong.gradient.linear : T.Stroke.soft.gradient.linear,
                                                lineWidth: pigment.isCurrent ? T.Stroke.strong.width : T.Stroke.soft.width))
            }
            .contentShape(shape)
        }
        .buttonStyle(PendaButtonStyle.control())
        .accessibilityLabel(pigment.name)
        .accessibilityValue(pigment.tags.prefix(2).joined(separator: ", "))
        .accessibilityAddTraits(pigment.isCurrent ? .isSelected : [])
        // HP2: every card has a border; the outline lies on it.
        .handTarget(id: "colour.pigment.\(pigment.name)", shape: Self.handShape, outline: .onBorder, action: action)
    }
}

// MARK: - Saved

struct ColourSavedTab: View {
    let spec: ColourSheetSpec

    var body: some View {
        savedContent
            // The open "…" popover, drawn in the sheet itself (step C6-fix2).
            .popoverMenuHost(Self.menu(spec), gap: C.menuGap) { spec.actions.showCollectionMenu(nil) }
    }

    /// The open collection's popover: Rename, Add current colour; Delete.
    static func menu(_ spec: ColourSheetSpec) -> PopoverMenu? {
        guard let id = spec.collectionMenu else { return nil }
        let actions = spec.actions
        return PopoverMenu(groups: [[PopoverMenuItem(title: "Rename") { actions.beginRename(id) },
                                     PopoverMenuItem(title: "Add current colour") { actions.addToCollection(id) }],
                                    [PopoverMenuItem(title: "Delete", isDestructive: true) { actions.deleteCollection(id) }]],
                           width: C.menuWidth, label: "Collection actions")
    }

    private var savedContent: some View {
        VStack(alignment: .leading, spacing: C.gap) {
            VStack(alignment: .leading, spacing: C.labelGap) {
                Text("Saved colours").pendaType(T.Typeface.note).foregroundStyle(T.Neutral.textSecondary.color)
                HStack(spacing: rowSpacing) {
                    ForEach(Array(spec.saved.enumerated()), id: \.offset) { _, hex in
                        SwatchButton(hex: hex, label: "Saved \(ColourSheetSpec.hexString(hex))", isSelected: hex == spec.colour) {
                            spec.actions.setColour(hex)
                        }
                        .contextMenu { Button("Remove") { spec.actions.removeSaved(hex) } }
                    }
                    addButton
                }
                .frame(height: C.swatch)
            }
            VStack(alignment: .leading, spacing: C.labelGap) {
                HStack {
                    Text("Collections").pendaType(T.Typeface.note).foregroundStyle(T.Neutral.textSecondary.color)
                    Spacer(minLength: 0)
                    PhysicsButton(title: "New collection", icon: .add, isPrimary: false, action: spec.actions.newCollection)
                }
                // A plain stack, newest first: four, then "Show all N" grows the sheet in place.
                VStack(spacing: C.rowGap) {
                    ForEach(spec.listedCollections) { collection in
                        CollectionRow(collection: collection, isRenaming: collection.id == spec.renaming,
                                      isMenuOpen: collection.id == spec.collectionMenu, nameText: spec.nameText,
                                      actions: spec.actions)
                    }
                }
                if let title = spec.showAllTitle {
                    TextButton(title: title, style: .control, action: spec.actions.showAllCollections)
                }
            }
        }
    }

    /// Saves the current colour: a dashed circle with a plus.
    private var addButton: some View {
        Button(action: spec.actions.saveColour) {
            PendaIcon.add.image.resizable()
                .frame(width: C.pickIcon, height: C.pickIcon)
                .foregroundStyle(T.Neutral.textSecondary.color)
                .frame(width: C.swatch, height: C.swatch)
                .background(Circle().strokeBorder(T.Neutral.border.color,
                                                  style: StrokeStyle(lineWidth: T.Layout.panelStroke, dash: [4, 4])))
                .contentShape(Circle())
        }
        .buttonStyle(PendaButtonStyle(shape: Circle()))
        .disabled(!spec.canSave)
        .accessibilityLabel("Save current colour")
    }
}

/// A collection (ColourSaved): its name and count, its colours as a strip to choose from, and its
/// More menu (Rename, Delete, Add current colour).
struct CollectionRow: View {
    let collection: ColourSheetSpec.Collection
    let isRenaming: Bool
    var isMenuOpen = false
    let nameText: String
    let actions: ColourSheetSpec.Actions

    /// Step HP2: the strip's corner radius (concentric inside the row).
    static var stripRadius: CGFloat { T.Radius.control - C.rowPadding.other }

    /// Step HP2: cell `index` of `count`: the strip's rounded ends on the first and last cells,
    /// square between. Each cell clips to it and the hand outline uses it, so the outline is no
    /// longer cut by a clip on the whole strip.
    static func cellShape(_ index: Int, of count: Int) -> HandTargetShape {
        .roundedEnds(leading: index == 0 ? stripRadius : 0, trailing: index == count - 1 ? stripRadius : 0)
    }

    /// The cell's clip: the same corners as `cellShape`.
    static func cellRadii(_ index: Int, of count: Int) -> RectangleCornerRadii {
        let l: CGFloat = index == 0 ? stripRadius : 0, t: CGFloat = index == count - 1 ? stripRadius : 0
        return RectangleCornerRadii(topLeading: l, bottomLeading: l, bottomTrailing: t, topTrailing: t)
    }

    var body: some View {
        let padding = C.rowPadding.other
        HStack(spacing: C.rowInside) {
            Group {
                if isRenaming {
                    NameField(text: nameText, placeholder: "Collection name", set: actions.editName, submit: actions.commitRename)
                } else {
                    VStack(alignment: .leading, spacing: C.nameGap) {
                        Text(collection.name).pendaType(T.Typeface.label).lineLimit(1)
                        Text(collection.countText).pendaType(T.Typeface.caption).foregroundStyle(T.Neutral.textSecondary.color)
                    }
                }
            }
            .frame(width: C.nameWidth, alignment: .leading)
            HStack(spacing: 0) {
                let count = collection.colours.count
                ForEach(Array(collection.colours.enumerated()), id: \.offset) { index, hex in
                    let choose: @MainActor () -> Void = { actions.setColour(hex) }
                    let cell = Self.cellShape(index, of: count)
                    let clip = UnevenRoundedRectangle(cornerRadii: Self.cellRadii(index, of: count), style: .continuous)
                    Button(action: choose) {
                        Rectangle().fill(colour(hex)).contentShape(Rectangle())
                    }
                    .buttonStyle(PendaButtonStyle(shape: Rectangle()))
                    .clipShape(clip)
                    .accessibilityLabel("\(collection.name), \(ColourSheetSpec.hexString(hex))")
                    .handTarget(id: "colour.collection.\(collection.id).\(index)", shape: cell, action: choose)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: C.strip)
            IconButton(icon: .more, label: "More for \(collection.name)", isActive: isMenuOpen,
                       handID: "colour.collection.\(collection.id).more") {
                actions.showCollectionMenu(isMenuOpen ? nil : collection.id)
            }
            .popoverMenuAnchor(isOpen: isMenuOpen)
        }
        .padding(.leading, C.rowPadding.leading)
        .padding(.vertical, padding)
        .padding(.trailing, padding)
        .background(T.Surface.field.color, in: RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(collection.name), \(collection.countText)")
    }
}

/// Lays its one view out at the view's own height, at most `maxHeight`, so whatever is drawn
/// round it (the panel) wraps the content exactly (step C6-fix2).
struct HuggingHeight: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let own = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? own.width, height: min(own.height, maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        let own = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        view.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: own.height))
    }
}

// MARK: - Dock

/// The dock's colour (ColourField board): a 64 px circle of the active colour inside the strong
/// ring; it opens and closes the Colour sheet.
/// Step HM2: the left hand's colour on the dock: 60% of the main swatch, a 2 pt ring in the
/// dock's colour between them.
struct SecondarySwatchButton: View {
    let colour: UInt32
    let action: @MainActor () -> Void

    static let size = T.Layout.inkSwatch * 0.6
    static let gap = T.Swatch.secondaryGap
    /// How far it reaches past the main swatch's lower left.
    static let overhang = T.Swatch.secondaryOverhang

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(ColourViewsColour.of(colour))
                .frame(width: Self.size, height: Self.size)
                .padding(Self.gap)
                .background(Circle().fill(T.Surface.panel.color))
                .contentShape(Circle())
        }
        .buttonStyle(PendaButtonStyle(shape: Circle()))
        .accessibilityLabel("Left hand colour, \(ColourSheetSpec.hexString(colour)). Open colours")
    }
}

struct ColourSwatchButton: View {
    let colour: UInt32
    let isOpen: Bool
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(ColourViewsColour.of(colour))
                .frame(width: T.Layout.inkSwatch, height: T.Layout.inkSwatch)
                .frame(width: T.Layout.iconButton, height: T.Layout.iconButton)
                .background {
                    Circle()
                        .fill(T.Surface.field.color)
                        .overlay(Circle().strokeBorder(T.Stroke.strong.gradient.linear, lineWidth: T.Stroke.ringWidth))
                }
                .contentShape(Circle())
        }
        .buttonStyle(PendaButtonStyle(shape: Circle()))
        .accessibilityLabel("Colour, \(ColourSheetSpec.hexString(colour)). \(isOpen ? "Close" : "Open") colours")
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}
