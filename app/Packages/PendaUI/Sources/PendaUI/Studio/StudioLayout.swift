import SwiftUI

private typealias T = PendaTokens

/// The panel open beside the canvas: one at a time (step 4.2: none until a tool is chosen).
public enum StudioPanel: Sendable, Hashable {
    case none
    /// The active tool's panel (tool panel boards), right of the canvas.
    case tool
    /// The material picker (StudioMaterial board), under the top-left bar.
    case material
    /// The Colour sheet (ColourField board, step C6), above the dock.
    case colour
    /// The physics panel (PhysicsWater board), under the top-right bar.
    case physics
    /// The All tools sheet (Tools board), above the dock. A transient sheet: it floats over the
    /// canvas and never moves it (step 4.3).
    case allTools

    /// Persistent panels sit beside the canvas, which fits round them; sheets float over it.
    public var isSheet: Bool { self == .allTools || self == .colour }
}

/// What the studio shows.
public struct StudioState {
    public var title: String
    public var materialName: String
    /// The canvas size in pixels, for the size chip, the canvas's shape and the zoom readout.
    public var canvasPixels: CGSize
    /// The dock's tools for the material (All tools follows them).
    public var dock: [ToolItem]
    /// The tool lit (dock and All tools), nil for none.
    public var activeTool: String?
    public var canUndo: Bool
    public var canRedo: Bool
    /// Each hand's state in the hands chip (step 4.10).
    public var hands: HandsChipSpec
    /// Hands' dialogs, notice, hint, guide target and markers (step 4.10).
    public var handsOverlay = HandsOverlaySpec()
    public var panel: StudioPanel
    /// The active tool's panel, shown when `panel` is `.tool`.
    public var toolPanel: PanelSpec?
    public var allTools: AllToolsSpec?
    /// The marbling print sheet, open when set.
    public var print: PrintSpec?
    /// The material panel's rows (StudioMaterial), shown when `panel` is `.material`.
    public var materialPicker: MaterialPickerSpec?
    /// A confirm over the studio (choosing a material on a painted canvas), shown when set.
    public var confirm: ConfirmSpec?
    /// The active colour (sRGB 0xRRGGBB), which the dock's swatch shows (step C6).
    public var colour: UInt32
    /// Step HM2: the left hand's colour, shown as a smaller swatch on the main one when it differs
    /// and "Two hands, two colours" is on; nil, none.
    public var secondaryColour: UInt32?
    /// The Colour sheet, shown when `panel` is `.colour`.
    public var colourSheet: ColourSheetSpec?
    /// The physics panel (step 4.6), shown when `panel` is `.physics`.
    public var physics: PhysicsSpec?
    /// The Save preset dialog over the studio, shown when set.
    public var physicsSave: PhysicsSaveSpec?
    /// The All presets sheet over the studio, shown when set.
    public var allPresets: AllPresetsSpec?
    /// Zoom and pan (step 4.7); the fit by default.
    public var zoom = CanvasZoom()
    /// Paused (StudioPaused: the status pill, Pause lit) and slow motion (Slow motion lit).
    public var isPaused = false
    public var isSlowMotion = false
    /// View > Hide interface (Tab): the bars and chips go, the canvas stays.
    public var isInterfaceHidden = false
    /// Step DK1: the dock at the top (beside or under the top bars) or at the bottom.
    public var dockPosition: DockPosition = .top
    /// The navigator's picture (StudioZoomIn), shown in place of the size chip while the canvas
    /// is larger than the window.
    public var navigator: CGImage?
    /// The Export sheet (step 4.8), and an export's progress or result over the studio.
    public var exportSheet: ExportSheetSpec?
    public var exportStatus: ExportStatusSpec?
    /// The slow-Mac notice under the top bars (step 4.9), shown when set.
    public var notice: NoticeSpec?
    /// The first-run guide's pill (step 4.9), shown when set.
    public var guide: GuideSpec?
    /// Full screen with the bars hiding (FullScreen, FullScreenNear boards): where the pointer is;
    /// nil in a window (or when Settings keeps the bars in full screen).
    public var fullScreen: FullScreenReveal?

    public init(title: String, materialName: String, canvasPixels: CGSize = CGSize(width: 3840, height: 2160),
                dock: [ToolItem] = [], activeTool: String? = nil, colour: UInt32 = PendaTokens.CanvasBase.defaultInk, canUndo: Bool = false,
                canRedo: Bool = false, leftHandSeen: Bool = false, rightHandSeen: Bool = false,
                panel: StudioPanel = .none, toolPanel: PanelSpec? = nil, allTools: AllToolsSpec? = nil,
                print: PrintSpec? = nil, materialPicker: MaterialPickerSpec? = nil, confirm: ConfirmSpec? = nil,
                colourSheet: ColourSheetSpec? = nil, physics: PhysicsSpec? = nil,
                physicsSave: PhysicsSaveSpec? = nil, allPresets: AllPresetsSpec? = nil) {
        self.title = title
        self.materialName = materialName
        self.canvasPixels = canvasPixels
        self.dock = dock
        self.activeTool = activeTool
        self.colour = colour
        self.canUndo = canUndo
        self.canRedo = canRedo
        hands = HandsChipSpec(left: leftHandSeen ? .seen : .off, right: rightHandSeen ? .seen : .off)
        self.panel = panel
        self.toolPanel = toolPanel
        self.allTools = allTools
        self.print = print
        self.materialPicker = materialPicker
        self.confirm = confirm
        self.colourSheet = colourSheet
        self.physics = physics
        self.physicsSave = physicsSave
        self.allPresets = allPresets
    }

    /// Whether a dialog or sheet covers the studio (it blurs under the scrim).
    public var isCovered: Bool {
        print != nil || confirm != nil || physicsSave != nil || allPresets != nil || exportSheet != nil || exportStatus != nil
            || handsOverlay.dialog != nil
    }

    /// The open panel's or sheet's place and size, nil when none is open.
    public var openPanel: (placement: StudioGeometry.Placement, size: CGSize)? {
        switch panel {
        case .none: nil
        case .tool: toolPanel.map { (.right, CGSize(width: T.Panel.toolWidth, height: $0.height)) }
        case .material: (.topLeft, CGSize(width: T.Panel.materialWidth, height: T.Panel.materialHeight))
        case .colour: (.bottom, CGSize(width: T.Colour.width, height: T.Colour.height))
        case .physics: (.topRight, CGSize(width: T.Panel.physicsWidth, height: physics?.height ?? T.Panel.physicsHeight))
        case .allTools: allTools.map { (.bottom, CGSize(width: T.AllTools.width, height: $0.height)) }
        }
    }
}

/// What the studio's controls do. Every action defaults to nothing.
public struct StudioActions {
    public var back: @MainActor () -> Void = {}
    public var undo: @MainActor () -> Void = {}
    public var redo: @MainActor () -> Void = {}
    public var zoomOut: @MainActor () -> Void = {}
    public var zoomIn: @MainActor () -> Void = {}
    /// Step ZM1: the zoom button: the menu's Fit to window (⌘0) and Actual size (⌘1).
    public var fitToWindow: @MainActor () -> Void = {}
    public var actualSize: @MainActor () -> Void = {}
    public var export: @MainActor () -> Void = {}
    /// A tool chosen in the dock or All tools, by its `ToolItem.id`.
    public var selectTool: @MainActor (String) -> Void = { _ in }
    public var slowMotion: @MainActor () -> Void = {}
    public var pause: @MainActor () -> Void = {}
    /// The fitted canvas rectangle, the window size and the display scale, as the layout changes
    /// (zoom works from them, step 4.7).
    public var canvasGeometry: @MainActor (CanvasGeometry) -> Void = { _ in }
    public var fullScreen: @MainActor () -> Void = {}
    /// Opens a panel, or closes it when it is already open.
    public var togglePanel: @MainActor (StudioPanel) -> Void = { _ in }
    /// The hands chip: hands on or off (step 4.10).
    public var toggleHands: @MainActor () -> Void = {}
    /// Step HM2: the dock's secondary swatch: the colour sheet, editing the left hand's colour.
    public var editSecondary: @MainActor () -> Void = {}

    public init() {}
}

/// The studio window (Studio board): the canvas, the document bar top left, the action bar top
/// right, the tool dock bottom centre, the canvas size and hands chips in the bottom corners, and
/// one panel. The canvas always fits the area the bars and the open panel leave free (step 4.2)
/// and moves there smoothly. Every bar and panel keeps the window margin.
public struct StudioLayout<Canvas: View, Print: View>: View {
    let state: StudioState
    let actions: StudioActions
    /// Space the canvas view keeps round the picture itself (the engine's canvas margin), so the
    /// picture lands on the canvas rectangle.
    let canvasMargin: CGFloat
    let canvas: Canvas
    let printImage: Print
    @Environment(\.displayScale) private var displayScale
    /// Step DK1: the bars' and the dock's widths as laid out, for the dock's row.
    @State private var widths = BarWidths()

    struct BarWidths: Equatable {
        var document: CGFloat = 0
        var action: CGFloat = 0
        var dock: CGFloat = 0
    }

    public init(state: StudioState, actions: StudioActions = StudioActions(), canvasMargin: CGFloat = 0,
                @ViewBuilder canvas: () -> Canvas, @ViewBuilder printImage: () -> Print) {
        self.state = state
        self.actions = actions
        self.canvasMargin = canvasMargin
        self.canvas = canvas()
        self.printImage = printImage()
    }

    public var body: some View {
        GeometryReader { proxy in
            let window = proxy.size
            let row = dockRow(window: window)
            let shift = StudioGeometry.hudShift(row)
            let open = state.openPanel.map { panel in
                (placement: panel.placement,
                 frame: StudioGeometry.panelFrame(panel.placement, size: panel.size, window: window, dock: row))
            }
            // FT2: every panel and sheet floats over the canvas; none moves it.
            let rect = state.fullScreen != nil
                ? StudioGeometry.immersiveRect(window: window, canvasPixels: state.canvasPixels)
                : StudioGeometry.canvasRect(window: window, canvasPixels: state.canvasPixels)
            let fitPercent = CanvasZoom.fitPercent(fit: rect, canvasPixels: state.canvasPixels, displayScale: displayScale)
            let zoom = Int(state.zoom.percent(fitPercent: fitPercent).rounded())
            let shown = state.zoom.rect(fit: rect)
            let geometry = CanvasGeometry(fit: rect, window: window, displayScale: displayScale)
            ZStack(alignment: .topLeading) {
                T.Surface.window.color
                // At the fit the canvas view hugs the canvas; zoomed, it covers the window and the
                // canvas is drawn at its rectangle inside it (step 4.7). One view in every case
                // (step Z1): two branches gave the fit and a zoom two view identities, so going in
                // or out of the fit built the canvas view again, which started a fresh canvas.
                let placement = StudioGeometry.canvasPlacement(zoom: state.zoom, fit: rect, window: window,
                                                               margin: canvasMargin)
                canvas
                    .environment(\.canvasShownRect, placement.shownRect)
                    .frame(width: placement.frame.width, height: placement.frame.height)
                    .position(placement.centre)
                if let pointers = state.handsOverlay.pointers {
                    HandMarkers(pointers: pointers, canvas: shown)
                }
                if state.handsOverlay.showTarget {
                    HandTarget()
                        .position(x: window.width / 2, y: T.Hands.targetCentre * window.height)
                        .transition(.opacity)
                }
                Group {
                    if let reveal = state.fullScreen {
                        fullScreenChrome(reveal: reveal, zoom: zoom, row: row)
                    } else {
                        if row.isTop {
                            topDockChrome(zoom: zoom, navigator: navigatorShare(shown: shown, window: window), row: row)
                        } else {
                            chrome(zoom: zoom, navigator: navigatorShare(shown: shown, window: window))
                        }
                    }
                }
                .opacity(state.isInterfaceHidden ? 0 : 1)
                .allowsHitTesting(!state.isInterfaceHidden)
                if let notice = state.notice, !state.isInterfaceHidden {
                    NoticePill(spec: notice)
                        .frame(width: window.width)
                        .offset(y: T.Notice.top + shift)
                        .transition(.opacity)
                }
                if let lines = state.handsOverlay.debug, !lines.isEmpty {
                    // Step HP1: top centre under the notice, kept inside the window margin.
                    HandDebugPill(lines: lines)
                        .frame(maxWidth: max(window.width - 2 * T.Layout.windowMargin, 0))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: window.width)
                        .offset(y: T.Hands.debugTop + shift)
                        .allowsHitTesting(false)
                }
                if let pill = state.handsOverlay.pill, state.guide == nil {
                    // Step QL1: one hand pill, top centre under the bars and the dock's row
                    // (never the middle of the window), inside the window margin.
                    let frame = StudioGeometry.handPillFrame(size: CGSize(width: window.width, height: T.Guide.height), window: window,
                                                             dock: row, notice: state.notice != nil && !state.isInterfaceHidden)
                    Group {
                        switch pill {
                        case let .distance(spec): HandDistancePill(spec: spec)
                        case let .hint(text, mirrored): HandHint(text: text, mirrored: mirrored)
                        }
                    }
                    .frame(maxWidth: frame.width)
                    .frame(width: window.width)
                    .offset(y: frame.minY)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }
                if let guide = state.guide {
                    let height = if case .done = guide.kind { T.Guide.doneHeight } else { T.Guide.height }
                    GuidePill(spec: guide, arrowsUp: row.isTop)
                        .frame(width: window.width)
                        .offset(y: GuidePill.top(guide.place, window: window.height, pillHeight: height, dock: row))
                        .transition(.opacity)
                }
                if let open {
                    panel(frame: state.panel == .colour
                              ? StudioGeometry.sheetArea(width: open.frame.width, window: window, dock: row) : open.frame,
                          hangs: row.isTop)
                        .transition(.opacity)
                }
            }
            .frame(width: window.width, height: window.height)
            .environment(\.handColour, ColourViewsColour.of(state.colour))
            .handTargetHost(state.handsOverlay.targets)
            .onChange(of: HandSpace(shown: shown, handArea: StudioGeometry.handArea(window: window)), initial: true) { _, space in
                // The canvas view as seen: the canvas as shown, within the window. HM4: hand space
                // is the window inside its margin, so zoom and pan never change a hand's reach.
                let view = space.shown.intersection(CGRect(origin: .zero, size: window))
                state.handsOverlay.targets?.update(canvas: space.shown, handArea: space.handArea,
                                                   view: view.isNull ? space.shown : view)
            }
            .onChange(of: geometry, initial: true) { _, geometry in actions.canvasGeometry(geometry) }
            .animation(T.Motion.panel, value: state.panel)
            .animation(T.Motion.panel, value: row)
            .animation(T.Motion.panel, value: state.isInterfaceHidden)
            .animation(T.Motion.panel, value: state.fullScreen)
            .animation(T.Motion.panel, value: state.notice == nil)
            .animation(T.Motion.panel, value: state.handsOverlay.hint?.text)
            .animation(T.Motion.panel, value: state.handsOverlay.showTarget)
            .animation(T.Motion.panel, value: state.handsOverlay.lost == nil)
            .animation(T.Motion.panel, value: guideKey)
            .animation(T.Motion.panel, value: state.toolPanel?.id)
            .blur(radius: state.isCovered ? T.Stroke.scrimBlur : 0)
            .overlay {
                if let print = state.print {
                    PrintSheet(spec: print, print: printImage, windowHeight: window.height)
                        .transition(.opacity)
                }
            }
            .animation(T.Motion.panel, value: state.print == nil)
            .overlay {
                if let allPresets = state.allPresets {
                    AllPresetsSheet(spec: allPresets)
                        .transition(.opacity)
                }
            }
            .animation(T.Motion.panel, value: state.allPresets == nil)
            .overlay {
                if let save = state.physicsSave {
                    PhysicsSaveDialog(spec: save)
                        .transition(.opacity)
                }
            }
            .animation(T.Motion.panel, value: state.physicsSave == nil)
            .overlay {
                if let confirm = state.confirm {
                    ConfirmDialog(spec: confirm)
                        .transition(.opacity)
                }
            }
            .animation(T.Motion.panel, value: state.confirm?.title)
            .overlay {
                if let sheet = state.exportSheet {
                    ExportSheet(spec: sheet)
                        .transition(.opacity)
                }
            }
            .animation(T.Motion.panel, value: state.exportSheet == nil)
            .overlay {
                if let status = state.exportStatus {
                    ExportStatusDialog(spec: status)
                        .transition(.opacity)
                }
            }
            .animation(T.Motion.panel, value: state.exportStatus?.title)
            .overlay {
                if let dialog = state.handsOverlay.dialog {
                    CameraDialog(spec: dialog)
                        .transition(.opacity)
                }
            }
            .animation(T.Motion.panel, value: state.handsOverlay.dialog?.title)
        }
    }

    /// The window's share of the canvas while the canvas is larger than the window, else nil.
    private func navigatorShare(shown: CGRect, window: CGSize) -> CGRect? {
        guard state.zoom.zoom > 1, shown.width > window.width || shown.height > window.height else { return nil }
        let share = CGRect(x: (0 - shown.minX) / shown.width, y: (0 - shown.minY) / shown.height,
                           width: window.width / shown.width, height: window.height / shown.height)
        return share.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    private func chrome(zoom: Int, navigator: CGRect?) -> some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                if let lost = state.handsOverlay.lost {
                    // CameraLost: the notice takes the top bars' place.
                    NoticePill(spec: lost).transition(.opacity)
                } else {
                    topBars(zoom: zoom)
                    statusPill
                }
            }
            .animation(T.Motion.panel, value: state.isPaused)
            .animation(T.Motion.panel, value: state.isSlowMotion)
            Spacer(minLength: 0)
            ZStack {
                HStack(alignment: .bottom, spacing: 0) {
                    if let navigator {
                        Navigator(picture: state.navigator, share: navigator, canvasPixels: state.canvasPixels)
                    } else {
                        CanvasSizeChip(pixels: state.canvasPixels)
                    }
                    Spacer(minLength: 0)
                    HandsChip(spec: state.hands, toggle: actions.toggleHands)
                }
                if state.print == nil {
                    measuredDock
                }
            }
        }
        .padding(T.Layout.windowMargin)
    }

    /// The document bar and the action bar, measured for the dock's row (DK1).
    private func topBars(zoom: Int) -> some View {
        HStack(alignment: .top, spacing: T.Layout.panelGap) {
            DocumentBar(state: state, actions: actions)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.document = $0 }
            Spacer(minLength: 0)
            ActionBar(state: state, actions: actions, zoom: zoom)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.action = $0 }
        }
    }

    private var measuredDock: some View {
        ToolDock(state: state, actions: actions)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.dock = $0 }
    }

    /// Step DK1: the dock's row from the measured widths (the metrics' widths until the first
    /// layout). Full screen follows the same setting (FT2).
    private func dockRow(window: CGSize) -> DockRow {
        let document = widths.document > 0 ? widths.document : StudioMetrics.documentBarWidth(title: state.title)
        let action = widths.action > 0 ? widths.action : StudioMetrics.actionBarWidth()
        let dock = widths.dock > 0 ? widths.dock : StudioMetrics.dockWidth(tools: state.dock.count)
        return StudioGeometry.dockRow(state.dockPosition, window: window, documentBar: document, actionBar: action, dock: dock)
    }

    /// Step DK1: the dock on top, centred, between the top bars or on a row under them; the status
    /// pill and a lost camera's notice under it; the chips stay in the bottom corners.
    private func topDockChrome(zoom: Int, navigator: CGRect?, row: DockRow) -> some View {
        let margin = T.Layout.windowMargin
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if state.handsOverlay.lost == nil {
                    topBars(zoom: zoom)
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 0) {
                    if let navigator {
                        Navigator(picture: state.navigator, share: navigator, canvasPixels: state.canvasPixels)
                    } else {
                        CanvasSizeChip(pixels: state.canvasPixels)
                    }
                    Spacer(minLength: 0)
                    HandsChip(spec: state.hands, toggle: actions.toggleHands)
                }
            }
            if state.print == nil {
                measuredDock
                    .padding(.top, StudioGeometry.dockTop(row, window: .zero) - margin)
            }
            statusPill
                .padding(.top, StudioGeometry.topBand(row) - margin)
            if let lost = state.handsOverlay.lost {
                // CameraLost: under the dock, where the notice goes.
                NoticePill(spec: lost)
                    .padding(.top, T.Notice.top + StudioGeometry.hudShift(row) - margin)
                    .transition(.opacity)
            }
        }
        .animation(T.Motion.panel, value: state.isPaused)
        .animation(T.Motion.panel, value: state.isSlowMotion)
        .padding(margin)
    }

    /// Paused (StudioPaused) or slow motion (Guide4): a status in the middle of the top.
    @ViewBuilder private var statusPill: some View {
        if state.isPaused {
            StatusPill(icon: .pause, text: "Paused").transition(.opacity)
        } else if state.isSlowMotion {
            StatusPill(icon: .slowMotion, text: "Slow motion").transition(.opacity)
        }
    }

    /// Changes when the guide moves to another step.
    private var guideKey: String {
        switch state.guide?.kind {
        case nil: ""
        case let .step(text, _, _, number, _, _)?: "\(number) \(text)"
        case .done?: "done"
        }
    }

    /// Full screen (FullScreen, FullScreenNear): at rest the dock and the hands as small glass
    /// pills; near the top the top bars, near the bottom the dock and the hands chip, on glass. An
    /// open panel brings every bar back. Step FT2: with the dock on top (DK1's rows) it comes back
    /// with the top bars and rests as the small dock at the top; the hands chip stays bottom right.
    private func fullScreenChrome(reveal: FullScreenReveal, zoom: Int, row: DockRow) -> some View {
        let all = state.panel != .none
        let margin = T.Layout.windowMargin
        return VStack(spacing: 0) {
            ZStack(alignment: .top) {
                if let lost = state.handsOverlay.lost, !row.isTop {
                    NoticePill(spec: lost).transition(.opacity)
                } else if reveal == .top || all {
                    topBars(zoom: zoom)
                        .transition(.opacity)
                }
                if row.isTop {
                    if reveal == .top || all {
                        measuredDock
                            .padding(.top, StudioGeometry.dockTop(row, window: .zero) - margin)
                            .transition(.opacity)
                    } else {
                        MiniDock(tool: activeToolIcon, ink: ColourViewsColour.of(state.colour))
                    }
                    statusPill
                        .padding(.top, StudioGeometry.topBand(row) - margin)
                    if let lost = state.handsOverlay.lost {
                        NoticePill(spec: lost)
                            .padding(.top, T.Notice.top + StudioGeometry.hudShift(row) - margin)
                            .transition(.opacity)
                    }
                } else {
                    statusPill
                }
            }
            .animation(T.Motion.panel, value: state.isPaused)
            .animation(T.Motion.panel, value: state.isSlowMotion)
            Spacer(minLength: 0)
            ZStack {
                if reveal == .bottom || all {
                    HStack(alignment: .bottom, spacing: 0) {
                        Spacer(minLength: 0)
                        HandsChip(spec: state.hands, toggle: actions.toggleHands)
                    }
                    .transition(.opacity)
                    if !row.isTop {
                        measuredDock.transition(.opacity)
                    }
                } else {
                    HStack(alignment: .bottom, spacing: 0) {
                        Spacer(minLength: 0)
                        MiniHands(spec: state.hands)
                    }
                    if !row.isTop {
                        MiniDock(tool: activeToolIcon, ink: ColourViewsColour.of(state.colour))
                    }
                }
            }
        }
        .environment(\.barsOnGlass, true)
        .padding(T.Layout.windowMargin)
    }

    /// The lit tool's icon, for the small dock.
    private var activeToolIcon: PendaIcon? {
        guard let active = state.activeTool else { return nil }
        return state.dock.first { active == $0.id || active.hasPrefix($0.id + ".") }?.icon
            ?? state.allTools?.groups.flatMap(\.items).first { $0.id == active }?.icon
    }

    @ViewBuilder private func panel(frame: CGRect, hangs: Bool = false) -> some View {
        Group {
            switch state.panel {
            case .none:
                EmptyView()
            case .tool:
                if let spec = state.toolPanel { ToolPanelView(spec: spec).id(spec.id) }
            case .material:
                if let picker = state.materialPicker {
                    // Step HC2: open, the picker is a menu for the hands; leaving it closes it.
                    MaterialPickerView(spec: picker)
                        .handMenu(id: "material", items: picker.columns.flatMap { $0.flatMap { $0.rows.map { "material.\($0.id)" } } }) {
                            actions.togglePanel(.material)
                        }
                } else {
                    PanelContainer(label: "Material", width: frame.width, height: frame.height)
                }
            case .colour:
                if let spec = state.colourSheet {
                    ColourSheetHost(spec: spec, area: frame.size, hangs: hangs)
                } else {
                    PanelContainer(label: "Colour", width: frame.width, height: frame.height)
                }
            case .physics:
                if let spec = state.physics {
                    PhysicsPanel(spec: spec)
                } else {
                    PanelContainer(label: "Physics", width: frame.width, height: frame.height)
                }
            case .allTools:
                if let spec = state.allTools {
                    AllToolsSheet(spec: spec, active: state.activeTool, select: actions.selectTool)
                }
            }
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX, y: frame.minY)
    }
}

public extension StudioLayout where Print == EmptyView {
    init(state: StudioState, actions: StudioActions = StudioActions(), canvasMargin: CGFloat = 0,
         @ViewBuilder canvas: () -> Canvas) {
        self.init(state: state, actions: actions, canvasMargin: canvasMargin, canvas: canvas) { EmptyView() }
    }
}

// MARK: - Minimum window size

public enum StudioMetrics {
    /// The most tools the dock holds (step 4.2: the five most relevant for the material), before
    /// All tools.
    public static let dockToolsMax = 5

    /// The smallest window the studio fits in without anything overlapping, clipping or touching
    /// the window edge: the bottom row (the fullest dock centred between the two chips, a panel gap
    /// from each), the widest panel or sheet, and the tallest panel between the bars.
    @MainActor
    public static func minimumWindowSize(title: String = "Morning harbour",
                                         canvasPixels: CGSize = CGSize(width: 3840, height: 2160)) -> CGSize {
        let margin = T.Layout.windowMargin, gap = T.Layout.panelGap
        let top = 2 * margin + documentBarWidth(title: title) + gap + actionBarWidth()
        let sideChip = max(canvasSizeChipWidth(pixels: canvasPixels), handsChipWidth())
        let bottom = dockWidth() + 2 * (margin + sideChip + gap)
        let panels = 2 * margin + max(T.Panel.materialWidth, T.Colour.width, T.Panel.physicsWidth,
                                      T.Panel.toolWidth, T.AllTools.width)
        // UP1 (rule l): the widest sheet or dialog too, a margin each side (MinimumSizeTests checks
        // every sheet's fitted size, heights included).
        let sheets = 2 * margin + max(T.Export.width, T.Export.statusWidth, T.Export.quitWidth, T.Settings.width,
                                      T.About.width, T.Dialog.width, T.Camera.width)
        let width = max(top, bottom, panels, sheets)

        let band = StudioGeometry.band
        // A tool panel is centred: it needs a band's clearance above and below.
        let tool = 2 * band + T.Panel.toolHeightMax
        // The others hang from (or stand on) a band and must clear the other band's bars.
        let hanging = 2 * band + max(T.Panel.materialHeight, T.Colour.height, T.Panel.physicsHeight,
                                     allToolsHeightMax)
        let height = max(tool, hanging)
        return CGSize(width: ceil(width), height: ceil(height))
    }

    /// All tools at its tallest: every board group, each a full row.
    static var allToolsHeightMax: CGFloat {
        let row = (0..<T.AllTools.columns).map { ToolItem(id: "\($0)", name: "", icon: .brush) }
        let groups = ["Liquid", "Paint", "Draw", "Lift"].map { AllToolsSpec.Group(title: $0, items: row) }
        return AllToolsSpec(material: "", groups: groups).height
    }

    static let barInset = T.Layout.barPadding + T.Layout.panelStroke
    static let dividerSpan = T.Layout.dividerWidth + 2 * T.Layout.dividerMargin

    static func gaps(_ items: Int) -> CGFloat { CGFloat(max(items - 1, 0)) * T.Layout.barGap }

    @MainActor static func documentBarWidth(title: String) -> CGFloat {
        let titleWidth = max(PendaFont.width(of: title, in: T.Typeface.barTitle),
                             PendaFont.width(of: "Watercolour paper", in: T.Typeface.caption))
        let block = T.Layout.titleLeading + titleWidth + T.Layout.titleTrailing
        let logo = T.Layout.logoLeading + T.Layout.logo + T.Layout.logoTrailing
        return 2 * barInset + windowButtonsWidth + T.Layout.iconButton + dividerSpan + logo + block + gaps(4)
    }

    /// The window's buttons, the gap after them and their divider (fix-1).
    static var windowButtonsWidth: CGFloat { T.Layout.windowButtons.width + T.Layout.barGap + dividerSpan + T.Layout.barGap }

    @MainActor static func actionBarWidth() -> CGFloat {
        let export = 2 * T.Layout.exportPadding + T.Layout.exportIcon + T.Layout.exportGap
            + PendaFont.width(of: "Export", in: T.Typeface.label)
        return 2 * barInset + 5 * T.Layout.iconButton + 2 * dividerSpan + T.Layout.zoomLabelWidth + export + gaps(9)
    }

    /// The dock with `tools` tools, All tools, the colour, slow motion, pause and full screen.
    static func dockWidth(tools: Int = dockToolsMax) -> CGFloat {
        let buttons = CGFloat(tools + 1 + 1 + 2 + 1)
        let items = tools + 1 + 1 + 2 + 1 + 3
        return 2 * barInset + buttons * T.Layout.iconButton + 3 * dividerSpan + gaps(items)
    }

    @MainActor static func canvasSizeChipWidth(pixels: CGSize) -> CGFloat {
        T.Layout.statusLeading + T.Layout.icon + T.Layout.barGap + T.Layout.statusTextLeading
            + PendaFont.width(of: CanvasSizeChip.text(pixels), in: T.Typeface.status, monospacedDigits: true)
            + T.Layout.statusTrailing + 2 * T.Layout.panelStroke
    }

    static func handsChipWidth() -> CGFloat {
        2 * barInset + 2 * T.Layout.iconButton + gaps(2)
    }
}

// MARK: - Bars

/// Top left: the window's buttons, back to the gallery, the Penda mark, the document's name and material.
struct DocumentBar: View {
    let state: StudioState
    let actions: StudioActions

    var body: some View {
        Bar {
            WindowButtons()
            IconButton(icon: .navBack, label: "Back to gallery", handID: "toolbar.back", action: actions.back)
            BarDivider()
            PendaIcon.brandPenda.image
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: T.Layout.logo, height: T.Layout.logo)
                .foregroundStyle(T.Neutral.text.color)
                .padding(.leading, T.Layout.logoLeading)
                .padding(.trailing, T.Layout.logoTrailing)
                .accessibilityLabel("Penda")
            let toggleMaterial: @MainActor () -> Void = { actions.togglePanel(.material) }
            Button(action: toggleMaterial) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(state.title)
                        .pendaType(T.Typeface.barTitle)
                        .foregroundStyle(T.Neutral.text.color)
                    Text(state.materialName)
                        .pendaType(T.Typeface.caption)
                        .foregroundStyle(T.Neutral.textSecondary.color)
                }
                .lineLimit(1)
                .padding(.leading, T.Layout.titleLeading)
                .padding(.trailing, T.Layout.titleTrailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(PendaButtonStyle.control())
            .accessibilityLabel("\(state.title), \(state.materialName). Material")
            .handTarget(id: "toolbar.material", action: toggleMaterial)
        }
        .handChromeRegion("toolbar.document")
    }
}

/// Top right: undo and redo, zoom, physics, Export.
struct ActionBar: View {
    let state: StudioState
    let actions: StudioActions
    let zoom: Int

    var body: some View {
        Bar {
            IconButton(icon: .undo, label: "Undo", isEnabled: state.canUndo, handID: "toolbar.undo", action: actions.undo)
            IconButton(icon: .redo, label: "Redo", isEnabled: state.canRedo, handID: "toolbar.redo", action: actions.redo)
            BarDivider()
            IconButton(icon: .zoomOut, label: "Zoom out", handID: "toolbar.zoomOut", action: actions.zoomOut)
            ZoomButton(zoom: zoom, isFit: state.zoom.isFit, actions: actions)
            IconButton(icon: .zoomIn, label: "Zoom in", handID: "toolbar.zoomIn", action: actions.zoomIn)
            BarDivider()
            IconButton(icon: .physics, label: "Physics", isActive: state.panel == .physics, handID: "toolbar.physics") {
                actions.togglePanel(.physics)
            }
            Button(action: actions.export) {
                HStack(spacing: T.Layout.exportGap) {
                    PendaIcon.export.image
                        .resizable()
                        .frame(width: T.Layout.exportIcon, height: T.Layout.exportIcon)
                    Text("Export").pendaType(T.Typeface.label)
                }
                .foregroundStyle(T.Neutral.base.color)
                .padding(.horizontal, T.Layout.exportPadding)
                .frame(height: T.Layout.iconButton)
                .background(RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
                    .fill(T.Neutral.text.color))
                .contentShape(RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous))
            }
            .buttonStyle(PendaButtonStyle.control(onLight: true))
            .handTarget(id: "toolbar.export", action: actions.export)
        }
        .handChromeRegion("toolbar.actions")
    }
}

/// Steps HM3 and HM4: the canvas as shown and the hand area, watched together for the hands.
private struct HandSpace: Equatable {
    let shown: CGRect
    let handArea: CGRect
}

/// Step ZM1: what the zoom percentage does when clicked or tapped by a hand.
public enum ZoomButtonSpec {
    public static let handID = "toolbar.zoomFit"

    public enum Action: Sendable, Equatable {
        case fitToWindow
        case actualSize
    }

    /// At the fit it goes to 100 %; otherwise it fits the window.
    public static func action(isFit: Bool) -> Action { isFit ? .actualSize : .fitToWindow }

    public static func help(isFit: Bool) -> String {
        switch action(isFit: isFit) {
        case .fitToWindow: "Fit to window ⌘0"
        case .actualSize: "Actual size ⌘1"
        }
    }
}

/// Step ZM1: the zoom percentage as a button between Zoom out and Zoom in: Fit to window, or
/// Actual size at the fit, through the menu's own closures.
struct ZoomButton: View {
    let zoom: Int
    let isFit: Bool
    let actions: StudioActions

    private var run: @MainActor () -> Void {
        switch ZoomButtonSpec.action(isFit: isFit) {
        case .fitToWindow: actions.fitToWindow
        case .actualSize: actions.actualSize
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
        let run = run
        Button(action: run) {
            Text("\(zoom)%")
                .pendaType(T.Typeface.label, monospacedDigits: true)
                .foregroundStyle(T.Neutral.text.color)
                // The same width as the plain readout: the bar never jumps as the digits change.
                .frame(width: T.Layout.zoomLabelWidth, height: T.Layout.iconButton)
                .contentShape(shape)
        }
        .buttonStyle(PendaButtonStyle.control())
        .help(ZoomButtonSpec.help(isFit: isFit))
        .accessibilityLabel("Zoom")
        .accessibilityValue("\(zoom) percent")
        .accessibilityHint(ZoomButtonSpec.help(isFit: isFit))
        .handTarget(id: ZoomButtonSpec.handID, shape: .rounded(T.Radius.control), outline: .behind, action: run)
    }
}

/// Bottom centre: the material's tools and All tools, the colour, slow motion and pause, full screen.
struct ToolDock: View {
    let state: StudioState
    let actions: StudioActions

    var body: some View {
        Bar {
            ForEach(state.dock) { tool in
                IconButton(icon: tool.icon, label: tool.name, isActive: isActive(tool), handID: "dock.tool.\(tool.id)") {
                    actions.selectTool(tool.id)
                }
            }
            IconButton(icon: .allTools, label: "All tools", isActive: state.panel == .allTools, handID: "dock.allTools") {
                actions.togglePanel(.allTools)
            }
            BarDivider()
            let toggleColour: @MainActor () -> Void = { actions.togglePanel(.colour) }
            ColourSwatchButton(colour: state.colour, isOpen: state.panel == .colour, action: toggleColour)
                .handTarget(id: "dock.swatch", shape: .circle, action: toggleColour)
                .overlay(alignment: .bottomLeading) {
                    // Step HM2: the left hand's colour, overlapping the swatch's lower left.
                    if let secondary = state.secondaryColour, secondary != state.colour {
                        SecondarySwatchButton(colour: secondary, action: actions.editSecondary)
                            .handTarget(id: "dock.swatch.secondary", shape: .circle, action: actions.editSecondary)
                            .offset(x: -SecondarySwatchButton.overhang, y: SecondarySwatchButton.overhang)
                    }
                }
            BarDivider()
            IconButton(icon: .slowMotion, label: "Slow motion", isActive: state.isSlowMotion, handID: "dock.slowMotion",
                       action: actions.slowMotion)
            IconButton(icon: .pause, label: state.isPaused ? "Resume" : "Pause", isActive: state.isPaused, handID: "dock.pause",
                       action: actions.pause)
            BarDivider()
            IconButton(icon: .fullScreen, label: "Full screen", handID: "dock.fullScreen", action: actions.fullScreen)
        }
        .handChromeRegion("dock")
    }

    /// A dock tool is lit for itself and for its kinds (the dock's brush for any brush type).
    private func isActive(_ tool: ToolItem) -> Bool {
        guard let active = state.activeTool else { return false }
        return active == tool.id || active.hasPrefix(tool.id + ".")
    }
}

/// Bottom left: the canvas size.
/// The fitted canvas and the window, for zooming (step 4.7).
public struct CanvasGeometry: Sendable, Equatable {
    public var fit: CGRect
    public var window: CGSize
    public var displayScale: CGFloat

    public init(fit: CGRect, window: CGSize, displayScale: CGFloat) {
        self.fit = fit
        self.window = window
        self.displayScale = displayScale
    }
}

public extension EnvironmentValues {
    /// Where the canvas is drawn in the canvas view while zoomed (the view then covers the
    /// window); nil at the fit, where the view hugs the canvas (step 4.7).
    @Entry var canvasShownRect: CGRect?
}

/// A status in the middle of the top (StudioPaused): a bar with an icon and its word.
struct StatusPill: View {
    let icon: PendaIcon
    let text: String

    var body: some View {
        Bar(leading: T.Status.pillPadding - T.Layout.barPadding, trailing: T.Status.pillPadding - T.Layout.barPadding) {
            HStack(spacing: T.Status.pillGap) {
                icon.image
                    .resizable()
                    .frame(width: T.Status.pillIcon, height: T.Status.pillIcon)
                Text(text)
                    .pendaType(T.Typeface.item)
            }
            .foregroundStyle(T.Neutral.text.color)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// The navigator (StudioZoomIn): the whole canvas small, with the part the window shows framed.
struct Navigator: View {
    let picture: CGImage?
    /// The window's view as a share of the canvas.
    let share: CGRect
    let canvasPixels: CGSize

    var body: some View {
        let size = T.Status.navigator
        let shape = RoundedRectangle(cornerRadius: T.Status.navigatorRadius, style: .continuous)
        ZStack(alignment: .topLeading) {
            Group {
                if let picture {
                    Image(decorative: picture, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    T.Surface.field.color
                }
            }
            .frame(width: size.width, height: size.height)
            RoundedRectangle(cornerRadius: T.Status.viewportRadius, style: .continuous)
                .strokeBorder(T.Neutral.base.color, lineWidth: T.Status.viewportBorder)
                .frame(width: max(share.width * size.width, 2 * T.Status.viewportRadius),
                       height: max(share.height * size.height, 2 * T.Status.viewportRadius))
                .offset(x: share.minX * size.width, y: share.minY * size.height)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipShape(shape)
        .padding(T.Layout.barPadding + T.Layout.panelStroke)
        .background(BarBackground())
        .accessibilityElement()
        .accessibilityLabel("Navigator")
    }
}

struct CanvasSizeChip: View {
    let pixels: CGSize

    static func text(_ pixels: CGSize) -> String { "\(Int(pixels.width)) × \(Int(pixels.height)) px" }

    var body: some View {
        Bar(leading: T.Layout.statusLeading - T.Layout.barPadding, trailing: T.Layout.statusTrailing - T.Layout.barPadding) {
            PendaIcon.canvasLandscape.image
                .resizable()
                .frame(width: T.Layout.icon, height: T.Layout.icon)
                .foregroundStyle(T.Neutral.textSecondary.color)
            Text(Self.text(pixels))
                .pendaType(T.Typeface.status, monospacedDigits: true)
                .foregroundStyle(T.Neutral.text.color)
                .padding(.leading, T.Layout.statusTextLeading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// An empty panel at its board size, filled by later steps.
struct PanelContainer: View {
    let label: String
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        PanelBackground()
            .frame(width: width, height: height)
            .accessibilityElement()
            .accessibilityLabel(label)
    }
}
