import SwiftUI

/// Penda's design tokens (step 4.1), the one source of every colour, size and type style in the app.
///
/// Values come from the design boards (`design/boards/Tokens.dc.html`, with component metrics from
/// `Components.dc.html` and `Studio.dc.html`). The boards are drawn at 4K: 1 board pixel is half a
/// point, so every value here is the board's pixel value divided by two (`PendaTokens.points`).
public enum PendaTokens {
    /// Board pixels to points: the boards are 4K, the app works in points.
    public static func points(_ boardPixels: Double) -> CGFloat { CGFloat(boardPixels / 2) }

    // MARK: - Colour

    /// The neutral scale (Tokens board, Neutrals).
    public enum Neutral {
        public static let base = ColorToken("Base", 0x050506)
        public static let surface = ColorToken("Surface", 0x111215)
        public static let raised = ColorToken("Raised", 0x191A1E)
        public static let control = ColorToken("Control", 0x26282E)
        public static let border = ColorToken("Border", 0x363941)
        public static let textSecondary = ColorToken("Text secondary", 0x9EA3AD)
        public static let text = ColorToken("Text", 0xF5F5F7)
        public static let all = [base, surface, raised, control, border, textSecondary, text]
    }

    /// The brand gradient (Tokens board, Brand gradient), drawn left to right.
    public enum Brand {
        public static let gradient = GradientToken(name: "Brand gradient", angle: 90, stops: [
            .init(ColorToken("Cyan", 0x00C2D1), 0.00),
            .init(ColorToken("Blue", 0x2747FF), 0.22),
            .init(ColorToken("Violet", 0x7B2FF7), 0.44),
            .init(ColorToken("Pink", 0xFF2E7E), 0.66),
            .init(ColorToken("Orange", 0xFF7A1A), 0.84),
            .init(ColorToken("Yellow", 0xFFD21F), 1.00),
        ])
    }

    /// Accent colours (Tokens board, Accents).
    public enum Accent {
        public static let cyan = ColorToken("Cyan", 0x00C2D1)
        public static let blue = ColorToken("Blue", 0x2747FF)
        public static let violet = ColorToken("Violet", 0x7B2FF7)
        public static let pink = ColorToken("Pink", 0xFF2E7E)
        public static let orange = ColorToken("Orange", 0xFF7A1A)
        public static let yellow = ColorToken("Yellow", 0xFFD21F)
        /// Status: a hand is seen, an export finished.
        public static let positive = ColorToken("Positive", 0x7BD88F)
        public static let all = [cyan, blue, violet, pink, orange, yellow, positive]
        /// Errors: an invalid field, a failed export, delete (NewCanvasInvalid, ExportFailed,
        /// GalleryDelete; not on the Tokens board, so not in `all`).
        public static let negative = ColorToken("Negative", 0xFF5A4F)
    }

    /// Ink and material colours (Tokens board, Inks and materials).
    public enum Material {
        public static let inkBlue = ColorToken("Ink blue", 0x2747FF)
        public static let inkPink = ColorToken("Ink pink", 0xFF2E7E)
        public static let inkAmber = ColorToken("Ink amber", 0xFFA51F)
        public static let white = ColorToken("White", 0xF4F2ED)
        /// The board's label says #F4F2ED; its swatch is drawn #F4F2EE. The label is taken.
        public static let water = ColorToken("Water", 0xF4F2ED)
        public static let honey = ColorToken("Honey", 0xE09E42)
        public static let canvasSurround = ColorToken("Canvas surround", 0x050506)
        public static let all = [inkBlue, inkPink, inkAmber, white, water, honey, canvasSurround]
        /// The paper a marbling print is lifted on (StudioMarblingPrint board).
        public static let printPaper = ColorToken("Print paper", 0xF6F3EC)
        /// The resist line's colours (StudioSilk board): clear, gold, black.
        public static let resistClear = ColorToken("Clear", 0xF4F2ED)
        public static let resistGold = ColorToken("Gold", 0xD9B25A)
        public static let resistBlack = ColorToken("Black", 0x16171A)
    }

    // MARK: - Gradient strokes

    /// The two gradient strokes (Tokens board, Gradient strokes).
    public enum Stroke {
        /// Panels and controls: 2 px, white from 20 % through 4 % to 9 %, at 135°.
        public static let soft = StrokeToken(name: "Soft", width: points(2), gradient: GradientToken(
            name: "Soft stroke", angle: 135, stops: [
                .init(ColorToken("Soft 0", 0xFFFFFF, opacity: 0.20), 0.00),
                .init(ColorToken("Soft 45", 0xFFFFFF, opacity: 0.04), 0.45),
                .init(ColorToken("Soft 100", 0xFFFFFF, opacity: 0.09), 1.00),
            ]))
        /// Active and focus: 3 px, white from 95 % to 40 %, at 135°.
        public static let strong = StrokeToken(name: "Strong", width: points(3), gradient: GradientToken(
            name: "Strong stroke", angle: 135, stops: [
                .init(ColorToken("Strong 0", 0xFFFFFF, opacity: 0.95), 0.00),
                .init(ColorToken("Strong 100", 0xFFFFFF, opacity: 0.40), 1.00),
            ]))
        /// The fill a panel's soft stroke goes round: #151619 to #0E0F11, top to bottom.
        public static let panelFill = GradientToken(name: "Panel fill", angle: 180, stops: [
            .init(ColorToken("Panel top", 0x151619), 0.00),
            .init(ColorToken("Panel bottom", 0x0E0F11), 1.00),
        ])
        /// The strong stroke as the board's components draw it on a ring (ink slot): 4 px.
        public static let ringWidth = points(4)
        /// The ring round a colour swatch in a tile (StudioSilk): 2 px white at 20 %.
        public static let swatchRing = ColorToken("Swatch ring", 0xFFFFFF, opacity: 0.2)
        public static let swatchRingWidth = points(2)
        /// The scrim behind a sheet (StudioMarblingPrint): Base at 62 %, blurred 24 px.
        /// UP1: the window grey, not Base, so the scrim is no near-black surface.
        public static let scrim = ColorToken("Scrim", 0x1C1D21, opacity: 0.72)
        public static let scrimBlur = points(24)
    }

    // MARK: - Type

    /// The type scale, all Geist (Tokens board, Type).
    public enum Typeface {
        public static let display = TypeToken(name: "Display", weight: .semibold, size: points(96), lineHeight: points(104),
                                              tracking: -0.02)
        public static let title = TypeToken(name: "Title", weight: .semibold, size: points(56), lineHeight: points(64),
                                            tracking: -0.02)
        public static let heading = TypeToken(name: "Heading", weight: .semibold, size: points(40), lineHeight: points(48))
        public static let body = TypeToken(name: "Body", weight: .regular, size: points(32), lineHeight: points(44))
        public static let label = TypeToken(name: "Label", weight: .medium, size: points(30), lineHeight: points(40))
        public static let caption = TypeToken(name: "Caption", weight: .regular, size: points(26), lineHeight: points(34))
        public static let scale = [display, title, heading, body, label, caption]

        /// Component styles the boards set apart from the scale.
        /// The studio bar's document name (Studio board: 32/40, 600).
        public static let barTitle = TypeToken(name: "Bar title", weight: .semibold, size: points(32), lineHeight: points(40))
        /// A section label in a panel ("Liquids", "Presets"; panel boards: 28/36).
        public static let section = TypeToken(name: "Section", weight: .medium, size: points(28), lineHeight: points(36))
        /// A status chip's text ("3840 × 2160 px"; Studio board: 28, 500).
        public static let status = TypeToken(name: "Status", weight: .medium, size: points(28), lineHeight: points(36))
        /// A tile's name under its glyph (brush types, pen types, patterns; 24 px, 500).
        public static let tile = TypeToken(name: "Tile", weight: .medium, size: points(24), lineHeight: points(32))
        /// Small secondary text: a tool's key in All tools, the print bar's subtitle (24/32).
        public static let small = TypeToken(name: "Small", weight: .regular, size: points(24), lineHeight: points(32))
        /// A slider's value ("32 px"; tool panel boards: 30 px, 400).
        public static let value = TypeToken(name: "Value", weight: .regular, size: points(30), lineHeight: points(40))
        /// A plain secondary line in a panel ("Line" on StudioSilk, the material in All tools; 28/36, 400).
        public static let note = TypeToken(name: "Note", weight: .regular, size: points(28), lineHeight: points(36))
        /// A resist line colour's name (StudioSilk: 26 px, 500).
        public static let swatch = TypeToken(name: "Swatch", weight: .medium, size: points(26), lineHeight: points(34))
        /// A size or material's name on a tile or row (NewCanvas, StudioMaterial: 32/40, 500).
        public static let item = TypeToken(name: "Item", weight: .medium, size: points(32), lineHeight: points(40))
        /// A screen's name in its bar ("New canvas": 36 px, 600).
        public static let screenTitle = TypeToken(name: "Screen title", weight: .semibold, size: points(36), lineHeight: points(44))
        /// Welcome's headline (136/144, 600, −0.03em) and the line under it (40/56).
        public static let hero = TypeToken(name: "Hero", weight: .semibold, size: points(136), lineHeight: points(144),
                                           tracking: -0.03)
        public static let lead = TypeToken(name: "Lead", weight: .regular, size: points(40), lineHeight: points(56))
        /// Welcome's button (36 px, 500).
        public static let heroButton = TypeToken(name: "Hero button", weight: .medium, size: points(36), lineHeight: points(44))
        /// A confirm's title (48/56, 600, −0.01em) and line (30/42).
        public static let dialogTitle = TypeToken(name: "Dialog title", weight: .semibold, size: points(48), lineHeight: points(56),
                                                  tracking: -0.01)
        /// The Gallery's heading (72/88, semibold, −0.02em) and empty line (34/48), the tile name
        /// (34/44 medium) and the brand pill's "Penda" (36 semibold).
        public static let galleryTitle = TypeToken(name: "Gallery title", weight: .semibold, size: points(72), lineHeight: points(88),
                                                   tracking: -0.02)
        public static let galleryLine = TypeToken(name: "Gallery line", weight: .regular, size: points(34), lineHeight: points(48))
        public static let tileName = TypeToken(name: "Tile name", weight: .medium, size: points(34), lineHeight: points(44))
        public static let brand = TypeToken(name: "Brand", weight: .semibold, size: points(36), lineHeight: points(44))
        /// The export status dialogs' titles (ExportDone: 44 / 52 px).
        public static let statusTitle = TypeToken(name: "Status title", weight: .semibold, size: points(44), lineHeight: points(52))
        public static let dialogBody = TypeToken(name: "Dialog body", weight: .regular, size: points(30), lineHeight: points(42))
        /// About's name (72/80, 600, −0.02em), version (30/40), line (32/46) and fine print (26/36).
        public static let aboutName = TypeToken(name: "About name", weight: .semibold, size: points(72), lineHeight: points(80),
                                                tracking: -0.02)
        public static let aboutVersion = TypeToken(name: "About version", weight: .regular, size: points(30), lineHeight: points(40))
        public static let aboutLine = TypeToken(name: "About line", weight: .regular, size: points(32), lineHeight: points(46))
        public static let components = [barTitle, section, status, tile, small, value, note, swatch, item, screenTitle, hero, lead,
                                        heroButton, dialogTitle, dialogBody, galleryTitle, galleryLine, tileName, brand, statusTitle,
                                        aboutName, aboutVersion, aboutLine]
    }

    // MARK: - Radius

    /// Corner radii (Tokens board, Radius).
    public enum Radius {
        public static let inner = points(24)
        public static let control = points(30)
        public static let bar = points(44)
        public static let panel = points(56)
        /// Full: half the shorter side (a capsule or a circle); the board draws 110 on a 220 box.
        public static let full = CGFloat.infinity
        public static let all: [(name: String, value: CGFloat)] = [
            ("Inner", inner), ("Control", control), ("Bar", bar), ("Panel", panel), ("Full", full),
        ]
    }

    // MARK: - Spacing

    /// The spacing scale (Tokens board, Spacing): 8, 12, 20, 28, 40, 56, 64, 96, 160 px.
    public enum Spacing {
        public static let s8 = points(8)
        public static let s12 = points(12)
        public static let s20 = points(20)
        public static let s28 = points(28)
        public static let s40 = points(40)
        public static let s56 = points(56)
        public static let s64 = points(64)
        public static let s96 = points(96)
        public static let s160 = points(160)
        public static let scale = [s8, s12, s20, s28, s40, s56, s64, s96, s160]
    }

    // MARK: - Motion

    /// The boards define no motion; panels and the canvas move over 0.25 s, easing out (step 4.2).
    /// UP1 (rule m): every appear, disappear and state change is a spring. RootView drops them
    /// all when Reduce Motion is on (Settings or macOS).
    public enum Motion {
        public static let panelDuration: Double = 0.25
        /// Panels, sheets, HUDs and notices.
        public static var panel: Animation { .spring(response: 0.32, dampingFraction: 0.88) }
        /// Hover, press, focus and small HUDs.
        public static var quick: Animation { .spring(response: 0.18, dampingFraction: 0.86) }
        /// A hand's focus moving between targets.
        public static var focus: Animation { quick }
    }

    // MARK: - Surfaces (UP1)

    /// Lifted dark greys, each one step over the last, so window, panels, sheets and the HUD stand
    /// off each other (rule b). The board's Neutral tokens stay the text and icon colours.
    public enum Surface {
        public static let window = ColorToken("Window", 0x1C1D21)
        public static let panel = ColorToken("Panel", 0x25262B)
        public static let sheet = ColorToken("Sheet", 0x2D2F35)
        public static let hud = ColorToken("HUD", 0x36383E)
        /// Inactive wells and fields: a lift that reads on any surface.
        public static let field = ColorToken("Field", 0xFFFFFF, opacity: 0.05)
        /// Selected and secondary fills.
        public static let selected = ColorToken("Selected", 0xFFFFFF, opacity: 0.12)
        public static let ladder = [window, panel, sheet, hud]
        /// UP2: what the on-screen canvas view clears its margin to, so no band shows between the
        /// window surround and the canvas.
        public static var canvasMargin: ColorToken { window }
    }

    /// One family of control states (rule k): the mouse gets a fill change, never a scale.
    public enum State {
        public static let hover = ColorToken("Hover", 0xFFFFFF, opacity: 0.06)
        public static let pressed = ColorToken("Pressed", 0xFFFFFF, opacity: 0.1)
        /// On a white (primary) control the fill darkens.
        public static let hoverOnLight = ColorToken("Hover on light", 0x1C1D21, opacity: 0.08)
        public static let pressedOnLight = ColorToken("Pressed on light", 0x1C1D21, opacity: 0.16)
        public static let disabledOpacity = 0.35
    }

    /// The window's own buttons, as macOS draws them.
    public enum Window {
        public static let close = ColorToken("Close", 0xFF5F57)
        public static let minimise = ColorToken("Minimise", 0xFEBC2E)
        public static let zoom = ColorToken("Zoom", 0x28C840)
        public static let all = [close, minimise, zoom]
        /// The window's first size.
        public static let defaultSize = CGSize(width: 1920, height: 1080)
        /// The drawn buttons' dots sit this much inside their slot.
        public static let dotInset: CGFloat = 2
    }

    /// The left hand's colour on the dock (HM2): a smaller swatch over the main one's lower left.
    public enum Swatch {
        /// The ring of bar colour between the two swatches.
        public static let secondaryGap: CGFloat = 2
        /// How far it reaches past the main swatch's lower left.
        public static let secondaryOverhang: CGFloat = 2
    }

    /// Canvas base colours (data, exempt from the surface rule) and the first ink.
    public enum CanvasBase {
        public static let paperWhite: UInt32 = 0xF7F5F0
        public static let presets: [(name: String, hex: UInt32)] = [
            ("Paper white", 0xF7F5F0), ("Cream", 0xEFE6D2), ("Tea", 0xC9A27A), ("Slate", 0x3A3F47), ("Night", 0x0B0D12),
        ]
        public static let defaultInk: UInt32 = 0x3050AA
    }

    /// The hand quick menu and the tool badge (HM1).
    public enum QuickMenu {
        public static let ringRadius: CGFloat = 120
        public static let item: CGFloat = 64
        public static let icon: CGFloat = 26
        public static let swatch: CGFloat = 40
        public static let selectedScale: CGFloat = 1.08
        public static let openScale: CGFloat = 0.85
        /// The badge: 48 pt up and right of the marker; in 120 ms, 700 ms held, out in 200 ms.
        public static let badgeOffset: CGFloat = 48
        public static let badgeIn = 0.12
        public static let badgeHold = 0.7
        public static let badgeOut = 0.2
        public static let badgeIcon: CGFloat = 18
        public static let badgeHeight: CGFloat = 36
        public static let badgeGap: CGFloat = 8
        public static let badgePadding: CGFloat = 14
    }

    // MARK: - Component metrics

    /// Sizes of the studio's bars, dock, chips and panels (Studio and Components boards).
    public enum Layout {
        /// The boards' window: 3840 × 2160 px.
        public static let boardWindow = CGSize(width: points(3840), height: points(2160))
        /// Space between the window edge and every bar and panel: 48 px.
        public static let windowMargin = points(48)
        /// Space between a bar and the panel below or above it: 24 px.
        public static let panelGap = points(24)

        // Bars (top bars, tool dock, status chips): 116 px tall, 12 px padding, 8 px gap.
        public static let barHeight = points(116)
        public static let barPadding = points(12)
        public static let barGap = points(8)
        public static let iconButton = points(88)
        public static let icon = points(44)
        public static let dividerWidth = points(2)
        public static let dividerHeight = points(56)
        public static let dividerMargin = points(12)

        // The window's own buttons (close, minimise, zoom) as the top-left bar's first element
        // (fix-1): macOS's standard metrics, 14 pt buttons 20 pt apart, so the group is 54 × 16 pt.
        public static let windowButtons = CGSize(width: points(108), height: points(32))
        public static let windowButton = points(28)
        public static let windowButtonSpacing = points(40)

        // The document block of the top-left bar.
        public static let logo = points(48)
        public static let logoLeading = points(12)
        public static let logoTrailing = points(8)
        public static let titleLeading = points(16)
        public static let titleTrailing = points(32)

        // The zoom readout and the Export button of the top-right bar.
        public static let zoomLabelWidth = points(104)
        public static let exportPadding = points(44)
        public static let exportIcon = points(40)
        public static let exportGap = points(16)

        // The colour swatch in the dock (step C6): an 88 px ring with 8 px padding and a 4 px border
        // round a 64 px circle of the active colour.
        public static let inkSwatch = points(64)
        public static let inkPadding = points(8)

        // Status chips.
        public static let statusLeading = points(36)
        public static let statusTrailing = points(44)
        public static let statusTextLeading = points(12)
        public static let handIcon = points(52)
        public static let handDot = points(16)
        public static let handDotInset = points(12)

        // Panels.
        public static let panelStroke = points(2)
    }

    /// Tool panel controls (tool panel boards and Components board).
    public enum Control {
        /// Space between a panel's header and its groups: 36 px.
        public static let groupGap = points(36)
        /// Space between sliders: 12 px.
        public static let stackGap = points(12)
        /// The header's icon to title: 16 px.
        public static let headerGap = points(16)
        /// A slider: 88 px tall, its name and value 32 px in from the ends.
        public static let sliderHeight = points(88)
        public static let sliderInset = points(32)
        /// How far one VoiceOver increment moves a slider: 5 % of its span.
        public static let sliderStep = 0.05
        /// A segmented control: 6 px padding and gap, 76 px segments.
        public static let segmentPadding = points(6)
        public static let segmentHeight = points(76)
        /// Tiles (brush types, pen types, patterns, line colours): 132 px tall, 10 px apart.
        public static let tileHeight = points(132)
        public static let tileGap = points(10)
        public static let tileGlyph = CGSize(width: points(72), height: points(50))
        public static let tileIcon = points(48)
        public static let tileSwatch = points(44)
        public static let tileContentGap = points(8)
        /// A label over a group of tiles ("Line"): 16 px above them.
        public static let labelGap = points(16)
        /// A switch row: at least 88 px; the switch 120 × 72 with a 56 px knob 8 px in.
        public static let toggleRowHeight = points(88)
        public static let switchSize = CGSize(width: points(120), height: points(72))
        public static let switchKnob = points(56)
        public static let switchInset = points(8)
    }

    /// The All tools sheet (Tools board).
    public enum AllTools {
        public static let width = points(2100)
        public static let padding = points(48)
        public static let sectionGap = points(40)
        public static let groupGap = points(20)
        public static let columns = 5
        public static let tileGap = points(16)
        public static let tileHeight = points(168)
        /// UP1 (rule e): the same padding on every side of a tile.
        public static let tilePadding = CGSize(width: points(24), height: points(24))
        /// The tile corner: 38 px on the board, between Control (30) and Bar (44).
        public static let tileRadius = points(38)
        public static let tileIcon = points(52)
    }

    /// The marbling print sheet (StudioMarblingPrint board).
    public enum Print {
        /// The paper: 1840 × 1340 px with 64 px margins, 240 px from the top of a 2160 px window.
        public static let paper = CGSize(width: points(1840), height: points(1340))
        public static let paperTop = points(240)
        public static let paperPadding = points(64)
        /// The bar in place of the dock: 44 px in at the start, 28 px between its parts.
        public static let barLeading = points(44)
        public static let barGap = points(28)
        public static let textTrailing = points(12)
        public static let buttonPadding = points(44)
        public static let buttonIcon = points(40)
        public static let buttonGap = points(16)
    }

    /// The colour mark (the feather-P symbol on Loading and Welcome): violet, with nine blurred
    /// colour blobs inside it (symbol units, viewBox 69.63 × 72.4; blur 6.5).
    public enum Mark {
        public static let viewBox = CGSize(width: 69.63, height: 72.4)
        public static let fill = ColorToken("Mark violet", 0x6A2CF0)
        public static let blur: CGFloat = 6.5
        public static let blobs: [(x: CGFloat, y: CGFloat, radius: CGFloat, colour: ColorToken)] = [
            (4, 66, 16, ColorToken("Mark cyan", 0x00C2D1)), (8, 44, 15, ColorToken("Mark blue", 0x2747FF)),
            (22, 26, 15, ColorToken("Mark violet light", 0x7B2FF7)), (30, 44, 12, ColorToken("Mark magenta", 0xC026D3)),
            (44, 30, 14, ColorToken("Mark pink", 0xFF2E7E)), (40, 10, 13, ColorToken("Mark periwinkle", 0x5B5BFF)),
            (58, 22, 12, ColorToken("Mark orange", 0xFF7A1A)), (66, 4, 11, ColorToken("Mark yellow", 0xFFD21F)),
            (54, 6, 8, ColorToken("Mark rose", 0xFF4FA3)),
        ]
    }

    /// Loading (Loading board): the mark and a progress bar, centred, on Base.
    public enum Loading {
        public static let mark = points(240)
        public static let gap = points(96)
        public static let bar = CGSize(width: points(320), height: points(8))
    }

    /// Welcome (Welcome board): a still of the material behind a Base gradient, the mark, headline,
    /// line and button centred from 520 px down.
    public enum Welcome {
        public static let top = points(520)
        public static let gap = points(56)
        public static let textGap = points(20)
        public static let mark = points(240)
        public static let leadWidth = points(1400)
        public static let buttonHeight = points(112)
        public static let buttonPadding = points(72)
        public static let buttonRadius = points(38)
        /// The content's height: mark 240, 56, headline 144, 20, two lines of the lead 2 × 56, 56,
        /// button 112, plus 40 px of air.
        public static let textHeight = points(240 + 56 + 144 + 20 + 112 + 56 + 112 + 40)
        /// Base over the still, evenly (step 4.5; the still is dark water already).
        public static let dim = ColorToken("Welcome dim", 0x050506, opacity: 0.35)
    }

    /// New canvas (NewCanvas boards): the Size column from 160 px, the Material column from 1820 px,
    /// both headed 500 px down; the Create bar bottom right.
    public enum NewCanvas {
        public static let titlePadding = (leading: points(12), trailing: points(36))
        public static let sizeLeading = points(160)
        public static let materialLeading = points(1820)
        public static let headingTop = points(500)
        public static let contentTop = points(588)
        /// Stacked (step 4.5): heading to its content (588 − 500 − the 48 px heading), the tiles to
        /// the fields (1328 − 588 − two 320 px rows and their gap), the group tabs to the cards
        /// (712 − 588 − the 88 px tabs), and the space between the columns (1820 − 160 − 1500).
        public static let headingGap = points(40)
        public static let fieldsGap = points(64)
        public static let cardsGap = points(36)
        public static let columnGap = points(160)
        /// Both columns and the gap; the cards' height is the tallest group's (two rows of 300 px
        /// pictures with their names and lines).
        public static var blockWidth: CGFloat { sizeWidth + columnGap + materialWidth }
        public static let cardsHeight = points(2 * (300 + 24 + 40 + 8 + 68) + 48)
        public static let sizeWidth = points(1500)
        public static let materialWidth = points(1860)
        public static let sizeColumns = 3
        public static let sizeGap = points(36)
        public static let sizeTileHeight = points(320)
        public static let sizeTilePadding = points(40)
        /// The shape drawn on a size tile: its long side 132 px, a 3 px line, 10 px corners.
        public static let shapeSide = points(132)
        public static let shapeLine = points(3)
        public static let shapeRadius = points(10)
        public static let tileTextGap = points(4)
        public static let fieldsTop = points(1328)
        public static let fieldWidth = points(330)
        public static let resolutionWidth = points(260)
        public static let fieldHeight = points(88)
        public static let fieldPadding = points(32)
        public static let fieldGap = points(12)
        public static let labelGap = points(16)
        public static let orientationIcon = points(44)
        public static let materialTop = points(712)
        /// Material cards: liquids four to a row (32 px apart, 248 px pictures), surfaces and
        /// marbling three (36 px apart, 300 px), rows 48 px apart.
        public static let liquidColumns = 4
        public static let liquidGap = points(32)
        public static let liquidPicture = points(248)
        public static let otherColumns = 3
        public static let otherGap = points(36)
        public static let otherPicture = points(300)
        public static let cardRowGap = points(48)
        public static let cardTextGap = points(24)
        public static let cardTextInset = points(12)
        /// The Create bar: 44 px in at the start, 40 px between its parts; the size and material
        /// 16 px from their 40 px icons, 24 px apart; the button 88 px tall, 48 px in.
        public static let createLeading = points(44)
        public static let createGap = points(40)
        public static let createIcon = points(40)
        public static let createIconGap = points(16)
        public static let createInfoGap = points(24)
        public static let createButtonPadding = points(48)
    }

    /// The Gallery (Gallery, GalleryMany, GalleryEmpty, GalleryRename boards, step 4.7): the bars
    /// at the window margin, the heading 268 px down and the grid from 428 px, 160 px in from both
    /// sides; three columns 56 px apart, rows 72 px apart; tiles 16:9 (639 px on the board).
    public enum Gallery {
        public static let sideMargin = points(160)
        public static let headerTop = points(268)
        public static let gridTop = points(428)
        public static let headerGap = points(28)
        public static let columns = 3
        public static let columnGap = points(56)
        public static let rowGap = points(72)
        public static let tileAspect: CGFloat = 16.0 / 9.0
        public static let tileRadius = points(44)
        public static let captionGap = points(24)
        public static let captionPadding = points(12)
        /// The selected tile's stroke (GalleryRename): 4 px, the strong gradient.
        public static let selectedStroke = points(4)
        /// The brand pill: the 48 px mark 28 px in, "Penda" with 16 px before and 36 px after.
        public static let brandLeading = points(28)
        public static let brandTextPadding = (leading: points(16), trailing: points(36))
        /// The white button (New canvas): 44 px padding, a 40 px icon 16 px from its label.
        public static let buttonPadding = points(44)
        public static let buttonIcon = points(40)
        public static let buttonGap = points(16)
        /// Renaming: the caption row's field 72 px tall, 24 px in, 20 px from the line; the tile
        /// 16 px above it.
        public static let fieldHeight = points(72)
        public static let fieldPadding = points(24)
        public static let fieldGap = points(20)
        public static let renamingCaptionGap = points(16)
        /// GalleryEmpty: the mark 120 px, 760 px down, 44 px between parts, 12 px between lines.
        public static let emptyTop = points(760)
        public static let emptyMark = points(120)
        public static let emptyGap = points(44)
        public static let emptyTextGap = points(12)
        /// GalleryDelete: the picture in the confirm, 400 px tall.
        public static let deletePicture = points(400)
    }

    /// The item menu (GalleryMenu board): 640 px wide, 14 px padding, 28 px radius, Raised-like
    /// glass at 90% with a 40 px blur and a 12% white stroke; rows 72 px tall, 28 px in, 18 px
    /// radius, the highlighted row Selection blue; separators 2 px of 10% white, 8 × 28 px margin.
    public enum Menu {
        public static let width = points(640)
        public static let padding = points(14)
        /// UP1 (rule d): the row's radius plus the padding round it.
        public static var radius: CGFloat { rowRadius + padding }
        /// UP1 (rule b): menus sit one step over the sheets.
        public static let fill = Surface.hud
        /// UP1 (rule g): a hovered row never touches a focused one.
        public static let rowSpacing = points(4)
        public static let blur = points(40)
        public static let stroke = ColorToken("Menu stroke", 0xFFFFFF, opacity: 0.12)
        public static let strokeWidth = points(2)
        public static let rowHeight = points(72)
        public static let rowPadding = points(28)
        public static let rowRadius = points(18)
        public static let rowGap = points(64)
        public static let selection = ColorToken("Selection", 0x2D63F5)
        public static let separator = ColorToken("Separator", 0xFFFFFF, opacity: 0.1)
        public static let separatorHeight = points(2)
        public static let separatorMargin = (vertical: points(8), horizontal: points(28))
    }

    /// The studio's status pill (StudioPaused): 116 px tall, 48 px each side, a 40 px icon 18 px
    /// from its label; and the navigator (StudioZoomIn): a 384 × 216 px picture, 32 px radius,
    /// inside a bar's 12 px padding, its viewport a 3 px Base border, 10 px radius.
    public enum Status {
        public static let pillPadding = points(48)
        public static let pillIcon = points(40)
        public static let pillGap = points(18)
        public static let navigator = CGSize(width: points(384), height: points(216))
        /// UP1 (rule d): the chip's radius less the 14 px it sits in from the chip's edge.
        public static var navigatorRadius: CGFloat { Radius.bar - (Layout.barPadding + Layout.panelStroke) }
        public static let viewportBorder = points(3)
        public static let viewportRadius = points(10)
    }

    /// The Export sheet (Export, ExportPrint, ExportMachine boards): 2200 px wide, 56 px padding,
    /// the panel radius, 48 px between its parts; the preview 1016 × 572 px beside the controls,
    /// 56 px apart; the controls 36 px apart, a group's label 16 px over it. The status dialogs
    /// (ExportProgress, ExportDone, ExportFailed): 1120 px wide, a 504 px picture, a 112 px badge
    /// with a 56 px icon 32 px from the text; QuitExporting 1240 px.
    public enum Export {
        public static let width = points(2200)
        public static let padding = points(56)
        public static let gap = points(48)
        public static let columnGap = points(56)
        public static let preview = CGSize(width: points(1016), height: points(572))
        public static let infoGap = points(20)
        public static let infoPadding = points(8)
        public static let controlGap = points(36)
        public static let groupLabelGap = points(16)
        public static let toggleGap = points(8)
        /// The note under the controls: a 16 px dot 16 px from its text.
        public static let noteDot = points(16)
        public static let noteGap = points(16)
        /// The print preview's sheet of paper (ExportPrint): its colour, at most 720 × 509 px.
        public static let paper = ColorToken("Preview paper", 0xFBFAF7)
        public static let paperMax = CGSize(width: points(720), height: points(509))
        /// The button's icon: 40 px, 16 px from its label.
        public static let buttonIcon = points(40)
        public static let buttonGap = points(16)
        public static let statusWidth = points(1120)
        public static let quitWidth = points(1240)
        public static let statusPicture = points(504)
        public static let badge = points(112)
        public static let badgeIcon = points(56)
        public static let badgeGap = points(32)
        public static let textGap = points(8)
        /// The progress bar: 16 px tall, its text 14 px under it.
        public static let progressHeight = points(16)
        public static let progressGap = points(14)
    }

    /// A confirm (GalleryDelete board's dialog): 1040 px wide, 64 px padding, the panel radius,
    /// title and line 12 px apart, buttons 20 px apart, 40 px between its parts; over the scrim.
    /// Settings (Settings board, step 4.9): 1700 px wide, 56 px padding, the panel radius; rows
    /// 28 px apart and at least 88 px tall, the name 48 px from its control, its line 2 px under
    /// it; the title 12 px over the rows; Quality's segments 900 px wide; a menu button 640 px,
    /// 32 px in and 28 px at the chevron; a button 44 px in, its 40 px icon 16 px from the word.
    public enum Settings {
        public static let width = points(1700)
        public static let padding = points(56)
        public static let rowGap = points(28)
        public static let titleGap = points(12)
        public static let rowHeight = points(88)
        public static let controlGap = points(48)
        public static let textGap = points(2)
        public static let segmentedWidth = points(900)
        public static let menuWidth = points(640)
        public static let menuPadding = (leading: points(32), trailing: points(28))
        public static let menuIcon = points(40)
        public static let buttonPadding = points(44)
        public static let buttonIcon = points(40)
        public static let buttonGap = points(16)
    }

    /// About Penda (About board): 1040 px wide, 80 px padding on top and 72 px elsewhere, 40 px
    /// between parts; a 200 px mark (PendaMark); the name 10 px over the version; the line at
    /// most 760 px; the fine print #6B707A.
    public enum About {
        public static let width = points(1040)
        public static let padding = (top: points(80), sides: points(72), bottom: points(72))
        public static let gap = points(40)
        public static let mark = points(200)
        public static let nameGap = points(10)
        public static let lineWidth = points(760)
        public static let fine = ColorToken("Fine print", 0x6B707A)
    }

    /// A notice under the top bars (SlowMac board): its top 188 px down, a bar 116 px tall with
    /// 40 px before the 44 px icon, 18 px from the words, 28 px to the button.
    public enum Notice {
        public static let top = points(188)
        public static let leading = points(40)
        public static let icon = points(44)
        public static let iconGap = points(18)
        public static let gap = points(28)
        /// Between two buttons (CameraLost).
        public static let buttonGap = points(12)
    }

    /// Glass (Guide and FullScreen boards): #16171B at 52 %, blurred 48 px, a 2 px white stroke at 14 %.
    public enum Glass {
        /// UP1 (rule b): the HUD grey, translucent over the blur.
        public static let fill = ColorToken("Glass", 0x36383E, opacity: 0.78)
        public static let blur = points(48)
        public static let stroke = ColorToken("Glass stroke", 0xFFFFFF, opacity: 0.14)
        public static let strokeWidth = points(2)
    }

    /// The first-run guide's pill (Guide to GuideDone boards): 104 px tall, round, 40 px in and
    /// 20 px at Skip, 32 px between parts (36 on the first step); the step dots 14 px, the
    /// current one 44 px wide, 8 px apart, the others white at 28 %; Skip 64 px tall, 28 px in,
    /// white at 12 %; a key 64 px tall, at least 160 px wide, 18 px radius, white at 14 % with a
    /// 2 px stroke at 20 %; a 40 px icon 18 px from the words. Its top on a 2160 px window: 1110,
    /// 1360, 1800 (just over the dock, pointing at the inks), 1500 and 1500 (done). The done pill:
    /// 116 px tall, 36 px in, 12 px at the button, 28 px gaps, a 44 px check, its line white at
    /// 70 %, Start creating 88 px tall, 44 px in, Text-filled.
    public enum Guide {
        public static let height = points(104)
        /// Step RP1: above and below a pill with a second line (the hands guide's first step).
        public static let notePadding = points(16)
        public static let padding = (leading: points(40), trailing: points(20))
        public static let gap = points(32)
        public static let firstGap = points(36)
        public static let dot = points(14)
        public static let dotCurrent = points(44)
        public static let dotGap = points(8)
        public static let dotOff = ColorToken("Step", 0xFFFFFF, opacity: 0.28)
        public static let skipHeight = points(64)
        public static let skipPadding = points(28)
        public static let skipFill = ColorToken("Skip", 0xFFFFFF, opacity: 0.12)
        public static let keyHeight = points(64)
        public static let keyMinWidth = points(160)
        public static let keyPadding = points(20)
        public static let keyRadius = points(18)
        public static let keyFill = ColorToken("Key", 0xFFFFFF, opacity: 0.14)
        public static let keyStroke = ColorToken("Key stroke", 0xFFFFFF, opacity: 0.2)
        public static let keyTrailing = points(4)
        public static let icon = points(40)
        public static let iconGap = points(18)
        /// Each step's top on the boards' 2160 px window, as a share of its height.
        public static let tops: [String: CGFloat] = ["drop": 1110 / 2160, "stir": 1360 / 2160, "slowMotion": 1500 / 2160,
                                                     "done": 1500 / 2160]
        /// The ink step sits this far over the dock (1996 − 1904 px).
        public static let overDock = points(92)
        public static let doneHeight = points(116)
        public static let donePadding = (leading: points(36), trailing: points(12))
        public static let doneGap = points(28)
        public static let doneIcon = points(44)
        public static let doneLine = ColorToken("Done line", 0xF5F5F7, opacity: 0.7)
        public static let doneButtonPadding = points(44)
    }

    /// Full screen (FullScreen, FullScreenNear boards): the canvas fills the screen; at rest the
    /// dock and hands shrink to glass pills 72 px tall with 8 px padding, 52 px items (a 30 px
    /// tool icon on a Text circle, the ink a 36 px circle with a 3 px Text ring; 32 px hands, 4 px
    /// apart). Near an edge the full bars come back on glass. The pointer is near an edge within
    /// a bar's band of it.
    public enum FullScreen {
        public static let miniHeight = points(72)
        public static let miniPadding = points(8)
        public static let miniGap = points(8)
        public static let miniHandsGap = points(4)
        public static let miniItem = points(52)
        public static let miniToolIcon = points(30)
        public static let miniInk = points(36)
        public static let miniInkRing = points(3)
        public static let miniHand = points(32)
    }

    /// Hands (step 4.10). On the canvas (GuideHands2, GuideHands3): a hand is a 96 px glass
    /// circle (#16171B at 62 %, a 2 px white stroke at 16 %, blurred 40 px) with a 32 px Text dot;
    /// pinching, a 152 px pill with two dots overlapping 6 px. GuideHands1's target: a 360 px
    /// circle, its centre 900 px down a 2160 px window, a 168 px hand. The guide's pill tops: 1520,
    /// 1520, 1620 px; HandNotSeen's 920 px, 44 px in. The hands chip dims an unseen hand to
    /// Border (HandNotSeen) and lights a pinching one Positive.
    public enum Hands {
        /// Step HP1: the debug HUD sits under the notice's place, a gap below a bar's height.
        public static var debugTop: CGFloat { Notice.top + Layout.barHeight + debugGap }
        public static let debugGap = points(24)
        /// Step HD1: the hands chip's distance gauge, three dots (close, good, far) under each
        /// hand's icon: the dot for where the hand is filled in the hand's colour, the others Border.
        public static let gaugeDot = points(10)
        public static let gaugeGap = points(6)
        public static let gaugeInset = points(4)
        /// Step HD1: the distance pill's calibration ring round the hand icon (Border track, Text
        /// fill), filling over 2 s.
        public static let ringSize = points(52)
        public static let ringWidth = points(4)
        public static let debugPadding = points(28)
        public static let debugLineGap = points(8)
        public static let marker = points(96)
        public static let markerDot = points(32)
        public static let pinchWidth = points(152)
        public static let dotOverlap = points(6)
        public static let markerFill = ColorToken("Hand", 0x36383E, opacity: 0.72)
        /// UP1 (rule c): the marker's glow in the hand's colour, a blurred ring, no shadow.
        public static let glowWidth = points(6)
        public static let glowBlur = points(12)
        public static let glowOpacity = 0.85
        public static let markerStroke = ColorToken("Hand stroke", 0xFFFFFF, opacity: 0.16)
        public static let target = points(360)
        public static let targetIcon = points(168)
        public static let targetCentre: CGFloat = 900 / 2160
        public static let tops: [String: CGFloat] = ["show": 1520 / 2160, "pinch": 1520 / 2160, "stroke": 1620 / 2160,
                                                     "notSeen": 920 / 2160]
        public static let hintPadding = points(44)
        /// Steps HC1 and HC2, in points: the focus highlight behind a pointing hand's target (white
        /// at 12%, a 2 pt stroke in the hand's colour), and a focused or pressed target.
        public static let focusFill = 0.12
        public static let focusStroke: CGFloat = 2
        public static let hoverScale: CGFloat = 1.06
        public static let pressedScale: CGFloat = 0.96
        public static let pressedOpacity = 0.8
        public static var hoverMotion: Animation { Motion.quick }
    }

    /// The camera dialogs (Camera, CameraDenied, NoCamera boards): 1500 px wide, 72 px padding,
    /// the panel radius, 48 px between parts; 168 px icon tiles (Control, the soft stroke, the bar
    /// radius, an 88 px icon) 16 px apart; the title (Gallery title) 16 px over its line (Gallery
    /// line, Text secondary); the buttons 20 px apart. CameraLost is a notice with two buttons.
    public enum Camera {
        public static let width = points(1500)
        public static let padding = points(72)
        public static let gap = points(48)
        public static let tile = points(168)
        public static let tileIcon = points(88)
        public static let tileGap = points(16)
        public static let textGap = points(16)
    }

    public enum Dialog {
        public static let width = points(1040)
        public static let padding = points(64)
        public static let gap = points(40)
        public static let textGap = points(12)
        public static let buttonGap = points(20)
        public static let buttonPadding = (secondary: points(44), primary: points(48))
    }

    /// The material picker's rows (StudioMaterial board).
    public enum Picker {
        public static let columnGap = points(24)
        public static let rowGap = points(6)
        public static let sectionPadding = (top: points(20), horizontal: points(20), bottom: points(4))
        public static let rowPadding = (vertical: points(12), leading: points(12), trailing: points(28))
        public static let rowRadius = points(38)
        public static let rowGapInside = points(28)
        public static let picture = CGSize(width: points(144), height: points(88))
        /// UP1 (rule d): the row's radius less the picture's inset.
        public static var pictureRadius: CGFloat { rowRadius - rowPadding.leading }
        public static let textGap = points(2)
        public static let check = points(44)
    }

    /// Name fields and their buttons (the Save preset dialog; step 4.5's palette panel, whose
    /// controls these were): 88 px tall, buttons 0 44 padding, the field 28 px inside, a 32
    /// character name; a control that cannot be used now at 35 %.
    public enum Form {
        public static let field = points(88)
        public static let buttonPadding = points(44)
        public static let fieldPadding = points(28)
        public static let nameLimit = 32
        public static let disabledOpacity = State.disabledOpacity
    }

    /// The Colour sheet (ColourField, ColourPigments, ColourSaved boards; step C6): centred above
    /// the dock (bottom 188 px), 1560 px wide, 40 px padding, 32 px between its parts.
    public enum Colour {
        public static let width = points(1560)
        public static let padding = points(40)
        public static let gap = points(32)
        /// The header: "Colour" and the material 20 px apart on their baseline; Pick from canvas
        /// 88 px tall, 24 px in at its 40 px icon, 16 px to its words, 32 px after them.
        public static let titleGap = points(20)
        public static let pickPadding = (leading: points(24), trailing: points(32))
        public static let pickIcon = points(40)
        public static let pickGap = points(16)
        /// Field: the tone square 940 × 620 px, 40 px from the preview column, whose parts are
        /// 24 px apart; the hex over its "Paints like" line 6 px apart; tags 10 px apart, 4 × 16 px
        /// inside; Save colour's 36 px icon 12 px from its words.
        public static let toneSquare = CGSize(width: points(940), height: points(620))
        public static let columnGap = points(40)
        public static let columnInside = points(24)
        public static let textGap = points(6)
        public static let tagGap = points(10)
        public static let tagPadding = CGSize(width: points(16), height: points(4))
        public static let saveIcon = points(36)
        public static let saveGap = points(12)
        /// The rings on the square (72 px) and on the 64 px hue strip (64 px): 6 px of Text.
        public static let squareRing = points(72)
        public static let hue = points(64)
        public static let ringBorder = points(6)
        /// A row of colours (Light to dark, Recent, Saved colours): eleven 104 px circles, 8 px
        /// inside a 4 px ring; 16 px under their label.
        public static let swatch = points(104)
        public static let swatchInset = points(8)
        public static let labelGap = points(16)
        public static let rowCount = 11
        /// Pigments: four columns 20 px apart; a card 16 px inside a 3 px stroke, its 120 px wash
        /// 16 px over the name and tags (10 px apart, 8 px in, tags 8 px apart).
        public static let pigmentColumns = 4
        public static let pigmentGap = points(20)
        public static let cardPadding = points(16)
        public static let wash = points(120)
        public static let cardInside = points(16)
        public static let cardTextGap = points(10)
        public static let cardTextInset = points(8)
        public static let cardTagGap = points(8)
        /// Saved: the New collection button 72 px tall, 20 px in at its 32 px icon, 28 px after;
        /// collection rows 12 px apart, 20 × 32 px inside, 24 px between the 360 px name, the
        /// 88 px strip and the More button.
        public static let newHeight = points(72)
        public static let newPadding = (leading: points(20), trailing: points(28))
        public static let newIcon = points(32)
        public static let rowGap = points(12)
        public static let rowPadding = (leading: points(32), other: points(20))
        public static let rowInside = points(24)
        public static let nameWidth = points(360)
        public static let nameGap = points(4)
        public static let strip = points(88)
        /// The most colours a collection holds: its strip stays wide enough to click.
        public static let collectionLimit = 12
        /// A collection's "…" popover: the item menu's style, narrower (three short rows), and its
        /// gap above the button.
        public static let menuWidth = points(480)
        public static let menuGap = points(8)
        /// Collections listed before "Show all N" (the most recent).
        public static let collectionsShown = 4
        /// The hue strip (step C6-fix): OKLCH at this lightness, the most chroma sRGB holds at
        /// each hue, sampled at this many stops.
        public static let hueLightness: Float = 0.70
        public static let hueStops = 36

        /// The Field tab's height: its content (header 88, tabs 88, the square 620, hue 64, two
        /// rows of colours 156 each, five 32 px gaps) inside the padding and stroke. The sheet
        /// sizes to its tab's content (step C6-fix); this sizes the smallest window.
        public static var height: CGFloat {
            points(88 + 88 + 620 + 64 + 2 * 156 + 5 * 32) + 2 * padding + 2 * Layout.panelStroke
        }
    }

    /// The physics panel (PhysicsWater … PhysicsLinen, PhysicsInks, PhysicsLight; step 4.6), the
    /// Save preset dialog (PhysicsSave) and the All presets sheet (PhysicsPresets).
    public enum Physics {
        /// Between the panel's parts.
        public static let gap = points(36)
        /// The header: the material's name on the right, 28 px.
        public static let headerGap = points(16)
        /// The presets: "Presets" and "All presets", 18 px over a two-column grid 10 px apart;
        /// a preset 22 × 26 px padding, its name 28/36 over its line 24/32.
        public static let presetsGap = points(18)
        public static let presetGap = points(10)
        /// UP1 (rule e): the same padding on every side of a preset card.
        public static let presetPadding = CGSize(width: points(22), height: points(22))
        public static var presetHeight: CGFloat { 2 * presetPadding.height + Typeface.section.lineHeight + Typeface.small.lineHeight }
        /// A section's label to its sliders.
        public static let labelGap = points(16)
        /// The Inks tab's slot buttons: 112 px, 10 px apart, a 44 px swatch.
        public static let slotHeight = points(112)
        public static let slotGap = points(10)
        public static let slotSwatch = points(44)
        public static let slotInside = points(16)
        /// The light's dial: 220 px, its centre dot 12, the sun 52 with a 28 px icon; the text
        /// 32 px beside it, its two lines 4 apart.
        public static let dial = points(220)
        public static let dialDot = points(12)
        public static let sun = points(52)
        public static let sunIcon = points(28)
        public static let dialTextGap = points(32)
        public static let dialLineGap = points(4)
        /// Reset and Save preset: 88 px tall, 44 px in, 36 px icons 16 px from the words.
        public static let button = points(88)
        public static let buttonPadding = points(44)
        public static let buttonIcon = points(36)
        public static let buttonIconGap = points(16)
        /// The Save preset dialog: a 96 px name field, 32 px in; the two toggles 8 px apart.
        public static let nameField = points(96)
        public static let nameFieldPadding = points(32)
        public static let toggleGap = points(8)
        /// All presets: 160 px in from the window's sides, 188 from the top, 56 px padding,
        /// 48 between header and columns; three columns 72 apart, each 36 px between its parts.
        public static let sheetInset = points(160)
        public static let sheetTop = points(188)
        public static let sheetPadding = points(56)
        public static let sheetGap = points(48)
        public static let columnGap = points(72)
        public static let columnInside = points(36)
        /// A material's name 16 px over its chips: 64 px tall, 26 px in, 10 apart.
        public static let groupGap = points(16)
        public static let chipHeight = points(64)
        public static let chipPadding = points(26)
        public static let chipGap = points(10)
        /// "Yours": 88 px rows, 12 px in at the handle, 20 at the end, 16 between parts, 10 apart.
        public static let userRow = points(88)
        public static let userRowPadding = (leading: points(12), trailing: points(20))
        public static let userRowInside = points(16)
        public static let userRowGap = points(10)
        public static let userIcon = points(36)
    }

    /// The panels later steps fill, at the sizes the boards give them.
    public enum Panel {
        /// A tool's panel, right of the canvas and centred in the window (Studio board: right 48,
        /// 496 px wide, 40 px padding). Height per tool from the tool boards (they are centred:
        /// height = 2160 − 2 × top): Dropper 580, Finger 640, Brush and Knife 760, Silk 840,
        /// Pen 880, Marbling 960, Paper 1040 px.
        public static let toolWidth = points(496)
        public static let toolPadding = points(40)
        public static let toolHeights: [String: CGFloat] = [
            "dropper": points(580), "finger": points(640), "brush": points(760), "knife": points(760),
            "silk": points(840), "pen": points(880), "marbling": points(960), "paper": points(1040),
        ]
        public static var toolHeightMax: CGFloat { toolHeights.values.max() ?? 0 }

        /// The material picker, under the top-left bar (StudioMaterial board: left 48, top 188,
        /// 1680 px wide, 24 px padding). Height from its in-scope content: the Surfaces column, a
        /// section label (60) and 5 rows (112), a label and 2 rows, 6 px apart = 952, plus padding
        /// and stroke = 1004 px.
        public static let materialWidth = points(1680)
        public static let materialHeight = points(1004)
        public static let materialPadding = points(24)

        /// The physics panel, under the top-right bar (PhysicsWater board: right 48, top 188,
        /// 760 px wide, 44 px padding). Height from its content: header 48, tabs 88, presets 434,
        /// liquid 542, buttons 88, four 36 px gaps, padding and stroke = 1436 px.
        public static let physicsWidth = points(760)
        public static let physicsHeight = points(1436)
        public static let physicsPadding = points(44)
    }
}

// MARK: - Token types

/// An sRGB colour, as the boards give it (hex, with an opacity for the strokes).
public struct ColorToken: Sendable, Hashable {
    public let name: String
    public let hex: UInt32
    public let opacity: Double

    public init(_ name: String, _ hex: UInt32, opacity: Double = 1) {
        self.name = name
        self.hex = hex
        self.opacity = opacity
    }

    public var color: Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }

    /// "#2747FF".
    public var hexString: String { String(format: "#%06X", hex) }
}

/// A linear gradient at a CSS angle (0° up, 90° right, 135° to the bottom right, 180° down).
public struct GradientToken: Sendable, Hashable {
    public struct Stop: Sendable, Hashable {
        public let color: ColorToken
        public let location: Double
        public init(_ color: ColorToken, _ location: Double) {
            self.color = color
            self.location = location
        }
    }

    public let name: String
    public let angle: Double
    public let stops: [Stop]

    public var linear: LinearGradient {
        // CSS: the gradient line runs through the centre at the angle, long enough that the
        // 0 % and 100 % lines touch opposite corners (in the unit square of the box).
        let radians = angle * .pi / 180
        let length = abs(sin(radians)) + abs(cos(radians))
        let dx = sin(radians) * length / 2, dy = -cos(radians) * length / 2
        return LinearGradient(stops: stops.map { Gradient.Stop(color: $0.color.color, location: $0.location) },
                              startPoint: UnitPoint(x: 0.5 - dx, y: 0.5 - dy),
                              endPoint: UnitPoint(x: 0.5 + dx, y: 0.5 + dy))
    }
}

/// A gradient border of a given width.
public struct StrokeToken: Sendable, Hashable {
    public let name: String
    public let width: CGFloat
    public let gradient: GradientToken
}

/// A type style: Geist at a weight, size and line height, in points.
public struct TypeToken: Sendable, Hashable {
    public enum Weight: Int, Sendable, Hashable {
        case regular = 400
        case medium = 500
        case semibold = 600
    }

    public let name: String
    public let weight: Weight
    public let size: CGFloat
    public let lineHeight: CGFloat
    /// Letter spacing in em (the board's −0.02em on Display and Title).
    public let tracking: CGFloat

    public init(name: String, weight: Weight, size: CGFloat, lineHeight: CGFloat, tracking: CGFloat = 0) {
        self.name = name
        self.weight = weight
        self.size = size
        self.lineHeight = lineHeight
        self.tracking = tracking
    }
}

// MARK: - Concentric radii (UP1, rule d)

/// A container's radius is the inset of what hugs its edges plus that content's own radius, so a
/// box inside a card keeps one distance to every edge and its corner radius is the outer radius
/// less that distance. Controls keep the Control radius everywhere (rule k).
public extension PendaTokens.Radius {
    static func concentric(inset: CGFloat, inner: CGFloat = control) -> CGFloat { inset + inner }
    static var toolPanel: CGFloat { concentric(inset: PendaTokens.Panel.toolPadding + PendaTokens.Layout.panelStroke) }
    static var allTools: CGFloat {
        concentric(inset: PendaTokens.AllTools.padding + PendaTokens.Layout.panelStroke, inner: PendaTokens.AllTools.tileRadius)
    }
    static var colour: CGFloat { concentric(inset: PendaTokens.Colour.padding + PendaTokens.Layout.panelStroke) }
    static var physics: CGFloat { concentric(inset: PendaTokens.Panel.physicsPadding + PendaTokens.Layout.panelStroke) }
    static var material: CGFloat {
        concentric(inset: PendaTokens.Panel.materialPadding + PendaTokens.Layout.panelStroke, inner: PendaTokens.Picker.rowRadius)
    }
    /// Dialogs: buttons in the corners, a Dialog padding in.
    static var dialog: CGFloat { concentric(inset: PendaTokens.Dialog.padding) }
    /// Export, Settings and All presets: controls a 56 px padding in.
    static var sheet: CGFloat { concentric(inset: PendaTokens.Export.padding) }
}
