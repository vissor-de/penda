import AppKit
import SwiftUI

private typealias T = PendaTokens

// MARK: - The mark

/// The colour mark (Loading, Welcome): the feather-P shape filled violet, with blurred colour
/// blobs inside it.
public struct PendaMark: View {
    public init() {}

    public var body: some View {
        let box = T.Mark.viewBox
        Canvas { context, size in
            let scale = min(size.width / box.width, size.height / box.height)
            context.scaleBy(x: scale, y: scale)
            context.clip(to: Self.shape)
            context.fill(Path(CGRect(x: -5, y: -5, width: 80, height: 83)), with: .color(T.Mark.fill.color))
            context.addFilter(.blur(radius: T.Mark.blur * scale))
            context.drawLayer { layer in
                for blob in T.Mark.blobs {
                    let rect = CGRect(x: blob.x - blob.radius, y: blob.y - blob.radius, width: 2 * blob.radius, height: 2 * blob.radius)
                    layer.fill(Path(ellipseIn: rect), with: .color(blob.colour.color))
                }
            }
        }
        .aspectRatio(box.width / box.height, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Penda")
    }

    /// The symbol's outline, in its own units (viewBox 69.63 × 72.4).
    static let shape: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 26.59, y: 48.46))
        p.addCurve(to: CGPoint(x: 63.44, y: 26.92), control1: CGPoint(x: 43.76, y: 46.4), control2: CGPoint(x: 55.2, y: 39.26))
        p.addCurve(to: CGPoint(x: 68.93, y: 0.14), control1: CGPoint(x: 67.24, y: 21.24), control2: CGPoint(x: 71.29, y: 10.33))
        p.addCurve(to: CGPoint(x: 39.57, y: 5.64), control1: CGPoint(x: 59.23, y: -0.65), control2: CGPoint(x: 48.42, y: 2))
        p.addCurve(to: CGPoint(x: 0.02, y: 72.4), control1: CGPoint(x: 11.75, y: 17.09), control2: CGPoint(x: -0.59, y: 42.42))
        p.addLine(to: CGPoint(x: 0.93, y: 72.38))
        p.addCurve(to: CGPoint(x: 26.59, y: 48.46), control1: CGPoint(x: 2.61, y: 61.16), control2: CGPoint(x: 11.39, y: 50.28))
        p.closeSubpath()
        return p
    }()
}

// MARK: - Material pictures

/// Stills of each material from the engine (bundled, made by penda-ui-snapshot `previews`), for
/// the New canvas cards, the material picker and Welcome.
/// WCAG contrast (relative luminance of sRGB colours).
public enum PendaContrast {
    public static func channel(_ value: UInt8) -> Double {
        let c = Double(value) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    public static func linear(_ hex: UInt32) -> SIMD3<Double> {
        SIMD3(channel(UInt8((hex >> 16) & 0xFF)), channel(UInt8((hex >> 8) & 0xFF)), channel(UInt8(hex & 0xFF)))
    }

    public static func luminance(_ linear: SIMD3<Double>) -> Double {
        0.2126 * linear.x + 0.7152 * linear.y + 0.0722 * linear.z
    }

    public static func ratio(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

public enum MaterialPreview {
    /// Where the still for `id` is bundled, nil if it is not.
    public static func url(_ id: String) -> URL? {
        Bundle.module.url(forResource: id, withExtension: "jpg", subdirectory: "Previews")
    }

    /// The still for material `id` (or "welcome"), nil if none is bundled.
    @MainActor public static func image(_ id: String) -> Image? {
        if let cached = cache[id] { return cached }
        guard let url = url(id), let image = NSImage(contentsOf: url) else { return nil }
        let result = Image(nsImage: image)
        cache[id] = result
        return result
    }

    @MainActor private static var cache: [String: Image] = [:]
}

/// A still filling its frame (cover), Surface where there is none.
struct PreviewPicture: View {
    let id: String

    var body: some View {
        Rectangle()
            .fill(T.Surface.field.color)
            .overlay {
                if let image = MaterialPreview.image(id) {
                    image.resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

// MARK: - Board frame

/// Lays out `content` on the board's 1920 × 1080 pt window, centred in the real window; a smaller
/// window shows it scaled down to fit (the start screens keep the boards' composition).
struct BoardFrame<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { proxy in
            let board = T.Layout.boardWindow
            let scale = min(1, proxy.size.width / board.width, proxy.size.height / board.height)
            content
                .frame(width: board.width, height: board.height, alignment: .topLeading)
                .scaleEffect(scale, anchor: .center)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }
}

// MARK: - Loading

/// Loading (Loading board): the mark over a progress bar, on Base, while the engine starts.
public struct LoadingView: View {
    let progress: Double

    public init(progress: Double) {
        self.progress = progress
    }

    public var body: some View {
        VStack(spacing: T.Loading.gap) {
            PendaMark().frame(width: T.Loading.mark, height: T.Loading.mark)
            Capsule()
                .fill(T.Surface.selected.color)
                .frame(width: T.Loading.bar.width, height: T.Loading.bar.height)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(T.Neutral.text.color)
                        .frame(width: T.Loading.bar.width * min(max(progress, 0), 1), height: T.Loading.bar.height)
                }
                .accessibilityElement()
                .accessibilityLabel("Loading")
                .accessibilityValue("\(Int((progress * 100).rounded())) %")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(T.Surface.window.color)
    }
}

// MARK: - Welcome

/// Welcome (Welcome board): ink glowing in dark water down both sides (an engine still, step 4.5),
/// dimmed so the text keeps its contrast, and the middle left calm for the mark, the headline, a
/// line and Start creating. The board's line names smoke, which is not a v1 material: it names paint.
public struct WelcomeView: View {
    let start: @MainActor () -> Void

    public init(start: @escaping @MainActor () -> Void) {
        self.start = start
    }

    public static let headline = "Create with real ink"
    public static let line = "Water, honey and paint that move like the real thing. Use the mouse, the trackpad or your hands."
    public static let button = "Start creating"

    /// Where the mark, headline, line and button sit on the board (1920 × 1080 pt): the line's
    /// width, from the content's top to below the button. The backdrop keeps its ink out of it.
    public static let textArea = CGRect(x: (T.Layout.boardWindow.width - T.Welcome.leadWidth) / 2, y: T.Welcome.top,
                                        width: T.Welcome.leadWidth, height: T.Welcome.textHeight)

    /// The contrast of the line's colour over the brightest part of `still` (the backdrop, as
    /// sRGB 8-bit pixels at 1 px per board point) under `textArea`, after the dim: the WCAG ratio,
    /// with the backdrop averaged in 8 pt blocks (the text's strokes are wider than JPEG noise).
    public static func lineContrast(still: CGImage) -> Double {
        guard let data = still.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return 0 }
        let perPixel = still.bitsPerPixel / 8, perRow = still.bytesPerRow
        let scale = Double(still.width) / T.Layout.boardWindow.width
        let area = textArea.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        let block = max(1, Int(8 * scale))
        let dim = T.Welcome.dim
        let dimLinear = PendaContrast.linear(dim.hex)
        var brightest = 0.0
        var y = Int(area.minY)
        while y + block <= Int(area.maxY), y + block <= still.height {
            var x = Int(area.minX)
            while x + block <= Int(area.maxX), x + block <= still.width {
                var sum = SIMD3<Double>(repeating: 0)
                for by in y..<(y + block) {
                    for bx in x..<(x + block) {
                        let index = by * perRow + bx * perPixel
                        sum += SIMD3(PendaContrast.channel(bytes[index]), PendaContrast.channel(bytes[index + 1]),
                                     PendaContrast.channel(bytes[index + 2]))
                    }
                }
                let average = sum / Double(block * block)
                let shown = average * (1 - dim.opacity) + dimLinear * dim.opacity
                brightest = max(brightest, PendaContrast.luminance(shown))
                x += block
            }
            y += block
        }
        return PendaContrast.ratio(PendaContrast.luminance(PendaContrast.linear(T.Neutral.textSecondary.hex)), brightest)
    }

    public var body: some View {
        ZStack {
            PreviewPicture(id: "welcome")
            T.Welcome.dim.color
            BoardFrame {
                VStack(spacing: T.Welcome.gap) {
                    PendaMark().frame(width: T.Welcome.mark, height: T.Welcome.mark)
                    VStack(spacing: T.Welcome.textGap) {
                        Text(Self.headline)
                            .pendaType(T.Typeface.hero)
                            .foregroundStyle(T.Neutral.text.color)
                        Text(Self.line)
                            .pendaType(T.Typeface.lead)
                            .foregroundStyle(T.Neutral.textSecondary.color)
                            .frame(maxWidth: T.Welcome.leadWidth)
                    }
                    .multilineTextAlignment(.center)
                    Button(action: start) {
                        Text(Self.button)
                            .pendaType(T.Typeface.heroButton)
                            .foregroundStyle(T.Neutral.base.color)
                            .padding(.horizontal, T.Welcome.buttonPadding)
                            .frame(height: T.Welcome.buttonHeight)
                            .background(T.Neutral.text.color,
                                        in: RoundedRectangle(cornerRadius: T.Welcome.buttonRadius, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: T.Welcome.buttonRadius, style: .continuous))
                    }
                    .buttonStyle(PendaButtonStyle.rounded(T.Welcome.buttonRadius, onLight: true))
                    .keyboardShortcut(.defaultAction)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, T.Welcome.top)
            }
        }
        .background(T.Surface.window.color)
    }
}

// MARK: - New canvas

/// What New canvas shows (NewCanvas, NewCanvasSurface, NewCanvasMarbling, NewCanvasInvalid).
public struct NewCanvasSpec {
    /// A size tile: its name, its size in words and its shape (width : height).
    public struct SizeOption: Identifiable {
        public var id: String
        public var title: String
        public var detail: String
        public var shape: CGSize
        public init(id: String, title: String, detail: String, shape: CGSize) {
            self.id = id
            self.title = title
            self.detail = detail
            self.shape = shape
        }
    }

    /// A number field: its label, text, unit, width and the problem with it, if any.
    public struct Field {
        public var label: String
        public var text: String
        public var unit: String
        public var width: CGFloat
        public var message: String?
        public var set: @MainActor (String) -> Void
        public init(label: String, text: String, unit: String, width: CGFloat, message: String? = nil,
                    set: @escaping @MainActor (String) -> Void) {
            self.label = label
            self.text = text
            self.unit = unit
            self.width = width
            self.message = message
            self.set = set
        }
    }

    /// A material card: the still is the bundled one for `id`.
    public struct Card: Identifiable {
        public var id: String
        public var name: String
        public var note: String
        public init(id: String, name: String, note: String) {
            self.id = id
            self.name = name
            self.note = note
        }
    }

    public var sizes: [SizeOption]
    /// The size tile lit, nil for a custom size.
    public var selectedSize: String?
    public var selectSize: @MainActor (String) -> Void
    public var width: Field
    public var height: Field
    public var resolution: Field
    public var isPortrait: Bool
    public var setPortrait: @MainActor (Bool) -> Void
    public var groups: [(id: String, title: String)]
    public var group: String
    public var selectGroup: @MainActor (String) -> Void
    public var cards: [Card]
    /// Liquids show four smaller cards to a row; surfaces and marbling three larger ones.
    public var isWideGrid: Bool
    public var material: String
    public var selectMaterial: @MainActor (String) -> Void
    /// The Create bar: the size ("3840 × 2160 px", or "Custom size" while invalid) and material.
    public var sizeText: String
    public var materialName: String
    public var canCreate: Bool
    public var create: @MainActor () -> Void
    public var back: @MainActor () -> Void
    /// Step BC1: the base the canvas starts on (sRGB 0xRRGGBB), Custom's hex field text while it
    /// is open, and the row's actions.
    public var base: UInt32 = T.CanvasBase.paperWhite
    public var customBaseText: String?
    public var selectBase: @MainActor (UInt32) -> Void = { _ in }
    public var customBase: @MainActor () -> Void = {}
    public var editCustomBase: @MainActor (String) -> Void = { _ in }
    public var commitCustomBase: @MainActor () -> Void = {}

    public init(sizes: [SizeOption], selectedSize: String?, selectSize: @escaping @MainActor (String) -> Void,
                width: Field, height: Field, resolution: Field, isPortrait: Bool, setPortrait: @escaping @MainActor (Bool) -> Void,
                groups: [(id: String, title: String)], group: String, selectGroup: @escaping @MainActor (String) -> Void,
                cards: [Card], isWideGrid: Bool, material: String, selectMaterial: @escaping @MainActor (String) -> Void,
                sizeText: String, materialName: String, canCreate: Bool, create: @escaping @MainActor () -> Void,
                back: @escaping @MainActor () -> Void) {
        self.sizes = sizes
        self.selectedSize = selectedSize
        self.selectSize = selectSize
        self.width = width
        self.height = height
        self.resolution = resolution
        self.isPortrait = isPortrait
        self.setPortrait = setPortrait
        self.groups = groups
        self.group = group
        self.selectGroup = selectGroup
        self.cards = cards
        self.isWideGrid = isWideGrid
        self.material = material
        self.selectMaterial = selectMaterial
        self.sizeText = sizeText
        self.materialName = materialName
        self.canCreate = canCreate
        self.create = create
        self.back = back
    }
}

/// New canvas: the size on the left (tiles, then width, height, resolution and orientation), the
/// material on the right (a group, then its cards), Create bottom right.
public struct NewCanvasView: View {
    let spec: NewCanvasSpec
    /// UP1 (rule l): the block's own height, so it scales to fit the room between the bars too.
    @State private var blockHeight: CGFloat = 0

    public init(spec: NewCanvasSpec) {
        self.spec = spec
    }

    public var body: some View {
        GeometryReader { proxy in
            let window = proxy.size
            let margin = T.Layout.windowMargin
            let barSpace = margin + T.Layout.barHeight
            // The two columns at the board's size, scaled down only when the window is narrower than
            // they need, and centred between the bars (step 4.5).
            let room = max(window.height - 2 * barSpace, 0)
            let scale = min(1, (window.width - 2 * T.NewCanvas.sizeLeading) / T.NewCanvas.blockWidth,
                            blockHeight > 0 ? room / blockHeight : 1)
            ZStack(alignment: .topLeading) {
                block
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { blockHeight = $0 }
                    .scaleEffect(scale)
                    .frame(width: window.width, height: max(window.height - 2 * barSpace, 0))
                    .offset(y: barSpace)
                Bar(trailing: T.Layout.barPadding) {
                    WindowButtons()
                    IconButton(icon: .navBack, label: "Back", action: spec.back)
                    BarDivider()
                    Text("New canvas")
                        .pendaType(T.Typeface.screenTitle)
                        .foregroundStyle(T.Neutral.text.color)
                        .padding(.leading, T.NewCanvas.titlePadding.leading)
                        .padding(.trailing, T.NewCanvas.titlePadding.trailing)
                }
                .padding(margin)
                createBar
                    .padding(margin)
                    .frame(width: window.width, height: window.height, alignment: .bottomTrailing)
            }
        }
        .background(T.Surface.window.color)
    }

    /// Size and Material side by side, top-aligned; the cards keep the tallest group's height, so
    /// changing group never moves the block.
    private var block: some View {
        HStack(alignment: .top, spacing: T.NewCanvas.columnGap) {
            VStack(alignment: .leading, spacing: 0) {
                heading("Size")
                    .padding(.bottom, T.NewCanvas.headingGap)
                sizeTiles
                    .frame(width: T.NewCanvas.sizeWidth)
                    .padding(.bottom, T.NewCanvas.fieldsGap)
                fields
                    .frame(width: T.NewCanvas.sizeWidth, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 0) {
                heading("Material")
                    .padding(.bottom, T.NewCanvas.headingGap)
                SegmentedChoice(spec: ChoiceSpec(label: "Material group", style: .segmented,
                                                 options: spec.groups.map { .init(id: $0.id, title: $0.title) },
                                                 selected: spec.group, select: spec.selectGroup))
                    .frame(width: T.NewCanvas.materialWidth)
                    .padding(.bottom, T.NewCanvas.cardsGap)
                cards
                    .frame(width: T.NewCanvas.materialWidth, height: T.NewCanvas.cardsHeight, alignment: .top)
                    .padding(.bottom, T.NewCanvas.cardsGap)
                baseRow
                    .frame(width: T.NewCanvas.materialWidth, alignment: .leading)
            }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .pendaType(T.Typeface.heading)
            .foregroundStyle(T.Neutral.text.color)
            .accessibilityAddTraits(.isHeader)
    }

    // Size

    private var sizeTiles: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: T.NewCanvas.sizeGap), count: T.NewCanvas.sizeColumns)
        return LazyVGrid(columns: columns, spacing: T.NewCanvas.sizeGap) {
            ForEach(spec.sizes) { option in
                SizeTile(option: option, isSelected: option.id == spec.selectedSize) { spec.selectSize(option.id) }
            }
        }
    }

    private var fields: some View {
        let invalid = [spec.width, spec.height, spec.resolution].contains { $0.message != nil }
        return HStack(alignment: invalid ? .top : .bottom, spacing: T.NewCanvas.sizeGap) {
            NumberField(field: spec.width)
            NumberField(field: spec.height)
            NumberField(field: spec.resolution)
            VStack(alignment: .leading, spacing: T.NewCanvas.labelGap) {
                Text("Orientation")
                    .pendaType(T.Typeface.note)
                    .foregroundStyle(T.Neutral.textSecondary.color)
                HStack(spacing: T.Control.segmentPadding) {
                    orientation(.canvasLandscape, label: "Landscape", isOn: !spec.isPortrait) { spec.setPortrait(false) }
                    orientation(.canvasPortrait, label: "Portrait", isOn: spec.isPortrait) { spec.setPortrait(true) }
                }
                .padding(T.Control.segmentPadding)
                .background(T.Surface.field.color, in: RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func orientation(_ icon: PendaIcon, label: String, isOn: Bool, action: @escaping @MainActor () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.inner, style: .continuous)
        return Button(action: action) {
            icon.image
                .resizable()
                .frame(width: T.NewCanvas.orientationIcon, height: T.NewCanvas.orientationIcon)
                .foregroundStyle(isOn ? T.Neutral.text.color : T.Neutral.textSecondary.color)
                .frame(maxWidth: .infinity)
                .frame(height: T.Control.segmentHeight)
                .background {
                    if isOn {
                        shape.fill(T.Surface.selected.color)
                            .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(PendaButtonStyle.rounded(T.Radius.inner))
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // Material

    private var cards: some View {
        let wide = spec.isWideGrid
        let count = wide ? T.NewCanvas.liquidColumns : T.NewCanvas.otherColumns
        let gap = wide ? T.NewCanvas.liquidGap : T.NewCanvas.otherGap
        let columns = Array(repeating: GridItem(.flexible(), spacing: gap, alignment: .top), count: count)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: T.NewCanvas.cardRowGap) {
            ForEach(spec.cards) { card in
                MaterialCard(card: card, isSelected: card.id == spec.material,
                             pictureHeight: wide ? T.NewCanvas.liquidPicture : T.NewCanvas.otherPicture) {
                    spec.selectMaterial(card.id)
                }
            }
        }
    }

    // Base (step BC1)

    /// The six base presets: Paper white, Cream, Tea, Slate, Night and Custom (a hex field).
    private var baseRow: some View {
        let isPreset = ColourSheetSpec.basePresets.contains { $0.hex == spec.base }
        return VStack(alignment: .leading, spacing: T.NewCanvas.labelGap) {
            HStack(spacing: T.NewCanvas.labelGap) {
                Text("Base")
                Text(ColourSheetSpec.hexString(spec.base)).monospacedDigit()
            }
            .pendaType(T.Typeface.note)
            .foregroundStyle(T.Neutral.textSecondary.color)
            HStack(spacing: T.NewCanvas.sizeGap) {
                ForEach(ColourSheetSpec.basePresets, id: \.hex) { preset in
                    SwatchButton(hex: preset.hex, label: "Base \(preset.name)",
                                 isSelected: spec.customBaseText == nil && spec.base == preset.hex) {
                        spec.selectBase(preset.hex)
                    }
                }
                CustomBaseButton(isSelected: spec.customBaseText != nil || !isPreset, action: spec.customBase)
                if let text = spec.customBaseText {
                    NameField(text: text, placeholder: "Hex colour", set: spec.editCustomBase, submit: spec.commitCustomBase)
                        .frame(width: T.NewCanvas.fieldWidth)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Base")
    }

    // Create

    private var createBar: some View {
        Bar(leading: T.NewCanvas.createLeading) {
            HStack(spacing: T.NewCanvas.createIconGap) {
                (spec.isPortrait ? PendaIcon.canvasPortrait : PendaIcon.canvasLandscape).image
                    .resizable()
                    .frame(width: T.NewCanvas.createIcon, height: T.NewCanvas.createIcon)
                Text(spec.sizeText)
                    .pendaType(T.Typeface.value, monospacedDigits: true)
                Spacer().frame(width: T.NewCanvas.createInfoGap)
                PendaIcon.dropper.image
                    .resizable()
                    .frame(width: T.NewCanvas.createIcon, height: T.NewCanvas.createIcon)
                Text(spec.materialName)
                    .pendaType(T.Typeface.value)
            }
            .foregroundStyle(T.Neutral.textSecondary.color)
            .fixedSize()
            .accessibilityElement(children: .combine)
            Spacer().frame(width: T.NewCanvas.createGap - T.Layout.barGap)
            Button(action: spec.create) {
                Text("Create canvas")
                    .pendaType(T.Typeface.label)
                    .foregroundStyle(spec.canCreate ? T.Neutral.base.color : T.Neutral.textSecondary.color)
                    .padding(.horizontal, T.NewCanvas.createButtonPadding)
                    .frame(height: T.Layout.iconButton)
                    .background(spec.canCreate ? T.Neutral.text.color : T.Surface.selected.color,
                                in: RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous))
            }
            .buttonStyle(PendaButtonStyle.control(onLight: spec.canCreate))
            .disabled(!spec.canCreate)
            .keyboardShortcut(.defaultAction)
        }
    }
}

/// A size tile: its shape, name and size; lit with the strong stroke when chosen.
struct SizeTile: View {
    let option: NewCanvasSpec.SizeOption
    let isSelected: Bool
    let action: @MainActor () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.bar, style: .continuous)
        let stroke = isSelected ? T.Stroke.strong : T.Stroke.soft
        let side = T.NewCanvas.shapeSide
        let aspect = option.shape.width / max(option.shape.height, 1)
        let box = aspect >= 1 ? CGSize(width: side, height: side / aspect) : CGSize(width: side * aspect, height: side)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                RoundedRectangle(cornerRadius: T.NewCanvas.shapeRadius, style: .continuous)
                    .strokeBorder(isSelected ? T.Neutral.text.color : T.Neutral.textSecondary.color, lineWidth: T.NewCanvas.shapeLine)
                    .frame(width: box.width, height: box.height)
                    .frame(height: side, alignment: .bottom)
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: T.NewCanvas.tileTextGap) {
                    Text(option.title).pendaType(T.Typeface.item).foregroundStyle(T.Neutral.text.color)
                    Text(option.detail).pendaType(T.Typeface.caption, monospacedDigits: true)
                        .foregroundStyle(T.Neutral.textSecondary.color)
                }
            }
            .padding(T.NewCanvas.sizeTilePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: T.NewCanvas.sizeTileHeight)
            .background {
                shape.fill(T.Surface.panel.color)
                    .overlay(shape.strokeBorder(stroke.gradient.linear, lineWidth: stroke.width))
            }
            .contentShape(shape)
        }
        .buttonStyle(PendaButtonStyle.rounded(T.Radius.bar))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A number field: its label above, the value and unit inside a Base field with the soft stroke
/// (the strong one while typing); while invalid, a Negative stroke and the problem under it.
/// SwiftUI only (digits and Delete by key; the first digit after focusing replaces the value), so
/// it draws the same offscreen.
struct NumberField: View {
    let field: NewCanvasSpec.Field
    @FocusState private var isFocused: Bool
    @State private var replacesOnType = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
        let stroke = isFocused ? T.Stroke.strong : T.Stroke.soft
        VStack(alignment: .leading, spacing: T.NewCanvas.labelGap) {
            Text(field.label)
                .pendaType(T.Typeface.note)
                .foregroundStyle(T.Neutral.textSecondary.color)
            HStack(spacing: T.NewCanvas.fieldGap) {
                Text(field.text)
                    .pendaType(T.Typeface.value, monospacedDigits: true)
                    .foregroundStyle(T.Neutral.text.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(field.unit)
                    .pendaType(T.Typeface.value)
                    .foregroundStyle(T.Neutral.textSecondary.color)
            }
            .padding(.horizontal, T.NewCanvas.fieldPadding)
            .frame(height: T.NewCanvas.fieldHeight)
            .background {
                shape.fill(T.Surface.field.color)
                if field.message == nil {
                    shape.strokeBorder(stroke.gradient.linear, lineWidth: stroke.width)
                } else {
                    shape.strokeBorder(T.Accent.negative.color, lineWidth: T.Stroke.soft.width)
                }
            }
            .contentShape(shape)
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .onTapGesture { isFocused = true }
            .onChange(of: isFocused) { _, focused in replacesOnType = focused }
            .onKeyPress(phases: .down) { press in
                if press.key == .delete {
                    field.set(replacesOnType ? "" : String(field.text.dropLast()))
                    replacesOnType = false
                    return .handled
                }
                let digits = press.characters.filter(\.isNumber)
                guard !digits.isEmpty else { return .ignored }
                field.set((replacesOnType ? "" : field.text) + digits)
                replacesOnType = false
                return .handled
            }
            .accessibilityElement()
            .accessibilityLabel(field.label)
            .accessibilityValue("\(field.text) \(field.unit)")
            if let message = field.message {
                Text(message)
                    .pendaType(T.Typeface.caption)
                    .foregroundStyle(T.Accent.negative.color)
                    .fixedSize()
            }
        }
        .frame(width: field.width, alignment: .leading)
    }
}

/// A material card: its still (Surface with the soft stroke, the strong one when chosen), its name
/// and a line.
struct MaterialCard: View {
    let card: NewCanvasSpec.Card
    let isSelected: Bool
    let pictureHeight: CGFloat
    let action: @MainActor () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.bar, style: .continuous)
        let stroke = isSelected ? T.Stroke.strong : T.Stroke.soft
        Button(action: action) {
            VStack(alignment: .leading, spacing: T.NewCanvas.cardTextGap) {
                PreviewPicture(id: card.id)
                    .frame(height: pictureHeight)
                    .frame(maxWidth: .infinity)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(stroke.gradient.linear, lineWidth: stroke.width))
                VStack(alignment: .leading, spacing: T.NewCanvas.tileTextGap) {
                    Text(card.name).pendaType(T.Typeface.item).foregroundStyle(T.Neutral.text.color)
                    Text(card.note).pendaType(T.Typeface.caption).foregroundStyle(T.Neutral.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, T.NewCanvas.cardTextInset)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PendaButtonStyle.rounded(T.Radius.bar))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Material picker

/// The Studio's material panel (StudioMaterial board): Liquids in the first column, Surfaces then
/// Marbling in the second; each row a still, a name and a line; the current one Control with a check.
public struct MaterialPickerSpec {
    public struct Row: Identifiable {
        public var id: String
        public var name: String
        public var note: String
        public init(id: String, name: String, note: String) {
            self.id = id
            self.name = name
            self.note = note
        }
    }

    public struct Section: Identifiable {
        public var id: String { title }
        public var title: String
        public var rows: [Row]
        public init(title: String, rows: [Row]) {
            self.title = title
            self.rows = rows
        }
    }

    /// The columns, each a list of sections.
    public var columns: [[Section]]
    public var selected: String
    public var select: @MainActor (String) -> Void

    public init(columns: [[Section]], selected: String, select: @escaping @MainActor (String) -> Void) {
        self.columns = columns
        self.selected = selected
        self.select = select
    }
}

struct MaterialPickerView: View {
    let spec: MaterialPickerSpec

    var body: some View {
        HStack(alignment: .top, spacing: T.Picker.columnGap) {
            ForEach(spec.columns.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: T.Picker.rowGap) {
                    ForEach(spec.columns[index]) { section in
                        Text(section.title)
                            .pendaType(T.Typeface.section)
                            .foregroundStyle(T.Neutral.textSecondary.color)
                            .padding(.top, T.Picker.sectionPadding.top)
                            .padding(.horizontal, T.Picker.sectionPadding.horizontal)
                            .padding(.bottom, T.Picker.sectionPadding.bottom)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(section.rows) { row in
                            let select: @MainActor () -> Void = { spec.select(row.id) }
                            PickerRow(row: row, isSelected: row.id == spec.selected, action: select)
                                // HP2: the chosen row has a border; the outline lies on it.
                                .handTarget(id: "material.\(row.id)", shape: .rounded(T.Picker.rowRadius),
                                            outline: row.id == spec.selected ? .onBorder : .behind, action: select)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .padding(T.Panel.materialPadding + T.Layout.panelStroke)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PanelBackground(radius: T.Radius.material))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Material")
    }
}

struct PickerRow: View {
    let row: MaterialPickerSpec.Row
    let isSelected: Bool
    let action: @MainActor () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Picker.rowRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: T.Picker.rowGapInside) {
                PreviewPicture(id: row.id)
                    .frame(width: T.Picker.picture.width, height: T.Picker.picture.height)
                    .clipShape(RoundedRectangle(cornerRadius: T.Picker.pictureRadius, style: .continuous))
                VStack(alignment: .leading, spacing: T.Picker.textGap) {
                    Text(row.name).pendaType(T.Typeface.item).foregroundStyle(T.Neutral.text.color)
                    Text(row.note).pendaType(T.Typeface.caption).foregroundStyle(T.Neutral.textSecondary.color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isSelected {
                    PendaIcon.done.image
                        .resizable()
                        .frame(width: T.Picker.check, height: T.Picker.check)
                        .foregroundStyle(T.Neutral.text.color)
                }
            }
            .padding(.vertical, T.Picker.rowPadding.vertical)
            .padding(.leading, T.Picker.rowPadding.leading)
            .padding(.trailing, T.Picker.rowPadding.trailing)
            .background {
                if isSelected {
                    shape.fill(T.Surface.selected.color)
                        .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(PendaButtonStyle.rounded(T.Picker.rowRadius))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Confirm

/// A question before something that cannot be undone: a title, a line, Cancel and the action.
public struct ConfirmSpec {
    public var title: String
    public var message: String
    public var action: String
    /// A picture above the title (GalleryDelete: the artwork).
    public var picture: CGImage?
    /// The action in Negative (a delete), else Text-filled.
    public var isDestructive: Bool
    public var cancel: @MainActor () -> Void
    public var confirm: @MainActor () -> Void

    public init(title: String, message: String, action: String, picture: CGImage? = nil, isDestructive: Bool = false,
                cancel: @escaping @MainActor () -> Void, confirm: @escaping @MainActor () -> Void) {
        self.title = title
        self.message = message
        self.action = action
        self.picture = picture
        self.isDestructive = isDestructive
        self.cancel = cancel
        self.confirm = confirm
    }
}

/// The confirm, as the boards draw one (GalleryDelete): centred over the scrim, panel fill with the
/// soft stroke; Cancel on Control, the action Text-filled.
struct ConfirmDialog: View {
    let spec: ConfirmSpec

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.dialog, style: .continuous)
        let button = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
        ZStack {
            T.Stroke.scrim.color
                .contentShape(Rectangle())
                .onTapGesture { spec.cancel() }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: T.Dialog.gap) {
                if let picture = spec.picture {
                    Color.clear
                        .frame(height: T.Gallery.deletePicture)
                        .frame(maxWidth: .infinity)
                        .overlay {
                            Image(decorative: picture, scale: 1)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: T.Dialog.textGap) {
                    Text(spec.title)
                        .pendaType(T.Typeface.dialogTitle)
                        .foregroundStyle(T.Neutral.text.color)
                    Text(spec.message)
                        .pendaType(T.Typeface.dialogBody)
                        .foregroundStyle(T.Neutral.textSecondary.color)
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: T.Dialog.buttonGap) {
                    Spacer(minLength: 0)
                    Button(action: spec.cancel) {
                        Text("Cancel")
                            .pendaType(T.Typeface.label)
                            .foregroundStyle(T.Neutral.text.color)
                            .padding(.horizontal, T.Dialog.buttonPadding.secondary)
                            .frame(height: T.Layout.iconButton)
                            .background {
                                button.fill(T.Surface.selected.color)
                                    .overlay(button.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
                            }
                            .contentShape(button)
                    }
                    .buttonStyle(PendaButtonStyle.control())
                    .keyboardShortcut(.cancelAction)
                    Button(action: spec.confirm) {
                        Text(spec.action)
                            .pendaType(T.Typeface.label)
                            .foregroundStyle(T.Neutral.base.color)
                            .padding(.horizontal, T.Dialog.buttonPadding.primary)
                            .frame(height: T.Layout.iconButton)
                            .background(spec.isDestructive ? T.Accent.negative.color : T.Neutral.text.color, in: button)
                            .contentShape(button)
                    }
                    .buttonStyle(PendaButtonStyle.control(onLight: !spec.isDestructive))
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(T.Dialog.padding)
            .frame(width: T.Dialog.width)
            .background {
                shape.fill(T.Surface.sheet.color)
                    .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }
}
