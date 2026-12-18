import Foundation
import MetalKit
import Observation
import os
import PendaEngine
import PendaStudio
import PendaUI

/// State of the studio window shared between the scene, its views and its commands.
@MainActor
@Observable
final class StudioModel {
    /// Settings' Show performance and View > Performance (Shift-Command-D): the frame readout.
    var isDebugOverlayVisible: Bool {
        get { appSettings.showPerformance }
        set { changeSettings { $0.showPerformance = newValue } }
    }
    /// Off by default; the launch argument `-PendaDemoDrops YES` turns it on, for test runs.
    var isDemoDropsEnabled = UserDefaults.standard.bool(forKey: "PendaDemoDrops")
    var tool: Tool = .dropper {
        didSet { if tool != oldValue { recordToolUse() } }
    }
    /// Step HM1: the last two different dock tools used in this document (a middle tap swaps).
    @ObservationIgnored var toolHistory = ToolHistory()
    /// The Brush panel's values, applied to the renderer after the tool (step 4.2).
    var brush = BrushSettings.defaults(for: .round)
    /// Ink slot 0...3, shown to people as 1 to 4; on marbling 0...5 (step 3.43). Choosing another
    /// is the guide's Pick another ink.
    var inkSlot = 0 {
        didSet {
            guard inkSlot != oldValue, var flow = guide else { return }
            flow.inkChanged()
            setGuide(flow)
        }
    }
    /// Which screen the window shows (step 4.4): Loading, Welcome, New canvas or the Studio.
    var flow = StartFlow()
    /// Loading's bar: materials read, then the engine's pipelines built (step 4.4).
    var loadingProgress = 0.0
    /// New canvas's choices.
    var form = NewCanvasForm()
    /// The canvas's size; a new one (or `canvasGeneration` moving on) starts a fresh canvas.
    var canvasSize = CanvasSize.landscape
    var canvasGeneration = 0
    /// The material waiting on the picker's confirm (the canvas has painting).
    var pendingMaterial: String?

    /// The bundled material in use: New canvas or the material picker choose it. Choosing one
    /// resets its params to the bundled ones; a tool that does nothing on it gives way to the
    /// dock's first.
    var materialID = "water" {
        didSet {
            guard materialID != oldValue else { return }
            material = Self.library.material(id: materialID).params
            // The new material's bundled inks come back (the renderer resets them too): its
            // default palette, nothing in use.
            inkWeights = [:]
            pigments = PaletteRules.pigments(of: PigmentLibrary.defaultPalette(for: materialID))
            slotsInUse = []
            if inkSlot >= pigments.count { inkSlot = 0 }
            // A new material starts on its default colour, in the engine too (step C6).
            colourView = ColourSpecs.View()
            setColour(PaintColour.defaultColour(for: materialID).hex)
            // Step HM2: the left hand's colour starts afresh on the material too.
            resetSecondaryColour()
            pattern = .free
            isPrinting = false
            if !tool.works(on: material), let first = ToolCatalog.dock(for: material).first,
               let entry = ToolCatalog.Entry(rawValue: first.id) {
                update { ToolCatalog.choose(entry, in: &$0) }
            }
        }
    }
    /// The material's live params, as the tool panels change them (step 4.2).
    var material = StudioModel.library.material(id: "water").params
    /// The other tool panels' settings (step 4.3), applied to the renderer as they change.
    var options = ToolOptions()
    /// Ink weights changed in the Dropper panel, per ink slot (step 4.3); a slot not here keeps its
    /// bundled ink's weight.
    var inkWeights: [Int: Float] = [:]

    /// The Weight control moved (step D3): the renderer takes it as an undo step of the value only
    /// (on a carried liquid it acts on ink laid from then on), and the slot keeps it.
    func setInkWeight(_ weight: Float, slot: Int) {
        renderer?.setInkWeight(weight, slot: slot)
        inkWeights[slot] = weight
    }
    /// The marbling pattern lifted last, which the Comb panel lights (Free: none).
    var pattern = MarblingPattern.free
    /// The panel beside the canvas: none, the tool's, the picker, physics, or the All tools or
    /// Colour sheet.
    var panel: StudioPanel = .none {
        didSet {
            // The Colour sheet closed: Pick from canvas and its fields stop waiting (step C6).
            if oldValue == .colour, panel != .colour {
                colourView.isPicking = false
                colourView.hexText = nil
                colourView.renaming = nil
                colourView.collectionMenu = nil
            }
        }
    }

    // MARK: Physics (step 4.6)

    /// The physics panel's tab, dialogs and sheet.
    var physicsView = PhysicsViewState()
    /// The person's presets, in Application Support next to the colours.
    let physicsPresets = PhysicsPresetStore()
    /// Moves on when the preset store changes (it is not observed itself).
    var physicsVersion = 0
    /// Values waiting on a material switch (a preset of another material).
    @ObservationIgnored var pendingPhysics: (@MainActor (StudioModel) -> Void)?

    // MARK: Inks (step 4.5) and colour (step C6)

    /// The ink in each slot, by pigment id of the material's library (four; six on marbling): the
    /// default palette, or a physics preset's. Free colour (step C6) paints on top of them.
    var pigments = PaletteRules.pigments(of: PigmentLibrary.defaultPalette(for: "water")) {
        didSet {
            guard pigments != oldValue else { return }
            // A new pigment brings its own weight.
            for slot in pigments.indices where slot < oldValue.count && pigments[slot] != oldValue[slot] {
                inkWeights[slot] = nil
            }
            if let paints = PigmentLibrary.marblingPalette(currentPalette) { material.topView?.marbling?.palette = paints }
        }
    }
    /// The slots with paint on the canvas (the renderer's), whose ink stays.
    var slotsInUse: Set<Int> = []

    var currentPalette: InkPalette {
        InkPalette(id: "current", name: "Current", materialID: materialID, pigments: pigments)
    }
    /// The four engine ink slots of the current palette, before the Dropper panel's weights.
    var paletteInks: [InkSlot] { PigmentLibrary.inks(currentPalette) }
    /// The engine's four ink slots: the palette's, with the Dropper panel's weights on the slots
    /// their drops use.
    var inks: [InkSlot] {
        var inks = paletteInks
        let base = inks
        for (slot, weight) in inkWeights {
            let index = InkSlot.dropSlot(min(max(slot, 0), 3), in: base)
            if inks.indices.contains(index) { inks[index].weight = weight }
        }
        return inks
    }

    /// Recents, saved colours and collections per material, in Application Support.
    @ObservationIgnored let colourStore = ColourStore()
    /// Moves on when the colour store changes (it is not observed itself).
    var colourVersion = 0
    /// The colour new marks lay (the dock's swatch): the engine's, set through `setColour`.
    var paintColour = PaintColour.defaultColour(for: "water")
    /// Step HM2: the left hand's colour (sRGB), and which hand's colour the sheet edits.
    var secondaryColour: UInt32 = 0
    var sheetHand: PaintRole = .primary
    /// What the next mark paints with, when the engine cannot lay the colour itself.
    var colourStatus = PaintColourStatus.exact
    /// The Colour sheet's tab, field hue, hex and name fields, and Pick from canvas.
    var colourView = ColourSpecs.View()

    /// The marbling print sheet is up (step 4.2: UI only; printing comes with Export).
    var isPrinting = false
    var frameStats = FrameStats.zero
    var engineFailure: String?
    /// The gesture Undo would take back and the one Redo would put back ("Brush Stroke"), for the
    /// Edit menu (step 3.57); nil when there is none.
    var undoName: String?
    var redoName: String?
    /// The engine, built while Loading shows and kept for the window's life (Back to Welcome and a
    /// new canvas reuse it), and the Metal view it draws into.
    @ObservationIgnored private(set) var renderer: PendaRenderer?
    @ObservationIgnored private(set) var metalView: MTKView?

    // MARK: Artworks (step 4.7)

    /// The artworks, one .penda package each in Application Support/Penda/Artworks.
    let artworks = ArtworkStore()
    /// Moves on when the store changes (it is not observed itself).
    var artworksVersion = 0
    /// The artwork open in the Studio: saved 2 s after a gesture ends, on leaving the Studio, when
    /// the app goes to the background and on quit.
    var artwork: ArtworkInfo? {
        didSet {
            // Step HM1: the tool history is the document's own.
            guard artwork?.id != oldValue?.id else { return }
            toolHistory = ToolHistory()
            recordToolUse()
        }
    }
    /// The Gallery's selection, inline rename and delete confirm.
    var gallery = GalleryViewState()
    /// Pictures read once from the packages.
    @ObservationIgnored var thumbnails: [UUID: CGImage] = [:]
    /// A saved state to put in place once the canvas view has started the artwork's canvas.
    @ObservationIgnored var pendingRestore: ArtworkSnapshot?
    /// Step BC1: the base New canvas chose, put on the fresh canvas when it starts (nil: the material's own).
    @ObservationIgnored var newCanvasBase: UInt32?
    /// Saves 2 s after the last gesture ends.
    @ObservationIgnored lazy var autosave = Autosave(delay: StudioModel.autosaveDelay) { [weak self] in self?.saveArtwork() }
    @ObservationIgnored var saving: [@MainActor @Sendable () -> Void]?
    /// Files opened before the engine was ready (Finder).
    @ObservationIgnored var filesToOpen: [URL] = []

    // MARK: View (step 4.7)

    /// Zoom and pan; the fit by default.
    var zoom = CanvasZoom()
    @ObservationIgnored var canvasGeometry: CanvasGeometry?
    var isPaused = false
    var isSlowMotion = false
    var isInterfaceHidden = false
    /// The navigator's picture: the artwork's last thumbnail.
    var navigatorPicture: CGImage?

    // MARK: Export (step 4.8)

    /// The Export sheet, the export under way, its result and the quit confirm.
    var exportView = ExportViewState()
    @ObservationIgnored let exportStore = ExportStore()
    @ObservationIgnored var exportControl: ExportControl?
    @ObservationIgnored var exportStarted: Date?
    @ObservationIgnored var exportFailedRequest: ExportRequest?
    @ObservationIgnored var quitReply: (@MainActor (Bool) -> Void)?
    @ObservationIgnored var machinePreview: MachinePreview?
    @ObservationIgnored var machinePreviewGeneration = 0

    // MARK: Settings, About, notice, guide, full screen (step 4.9)

    @ObservationIgnored let settingsStore = SettingsStore()
    /// The person's settings, kept in UserDefaults as they change (`changeSettings`).
    var appSettings = SettingsStore().settings
    /// Settings is open on this section, nil when closed.
    var settingsTab: SettingsTab?
    var isAboutOpen = false
    /// Moves on when Settings' export folder changes (the store is not observed).
    var exportFolderVersion = 0
    /// The tier the engine draws at (step 3.60).
    var qualityTier: QualityTier = .high
    /// Step QL1: the live view's render scale (QL2: the tier's own).
    var renderScale = 1.0
    var slowMac = SlowMacNotice()
    @ObservationIgnored var slowMacTimer: Task<Void, Never>?
    /// A stroke or press on the canvas is under way.
    @ObservationIgnored var isGestureActive = false
    /// The first-run guide, while it shows.
    var guide: GuideFlow?
    /// The window is in full screen, and where the pointer is in it.
    var isFullScreen = false
    var fullScreenReveal = FullScreenReveal.rest

    // MARK: Hands (step 4.10)

    /// The camera's state (Camera, CameraDenied, NoCamera, CameraLost boards).
    var camera = CameraFlow()
    /// Hands should be on in the Studio (the chip, View > Hands; Settings: at launch).
    @ObservationIgnored lazy var handsWanted = appSettings.handsAtLaunch
    @ObservationIgnored lazy var handCamera = HandCamera()
    /// Each hand the camera sees, for the hands chip.
    var handStates: [Hand: HandState] = [:]
    /// Step HD1: each tracked hand's working distance (the chip's gauge) and its pill.
    var handDistances: [Hand: HandRange] = [:]
    var handDistancePills: [Hand: HandDistancePill] = [:]
    /// The hands on the canvas: observed by the markers alone.
    @ObservationIgnored let handPointers = HandPointers()
    /// Step HC1: the studio window's hand targets (frames and actions), and their hover and press.
    @ObservationIgnored let handTargets = HandTargetRegistry()
    /// Step HM1: each open quick menu's items, as built when it opened.
    @ObservationIgnored var quickMenuItems: [Hand: [QuickMenuItem]] = [:]
    /// Step HM2: each hand's colour role, as the last camera frame gave it.
    @ObservationIgnored var handRoles: [Hand: PaintRole] = [:]
    /// Step FX1: two hands are tracked; the colours the engine holds slots for.
    @ObservationIgnored var bothHandsTracked = false
    /// Step HP1: Show hand debug's lines, from the last hand frame.
    var handDebugLines: [String] = []
    @ObservationIgnored var reservedColours: [UInt32]?
    @ObservationIgnored var handPresence = HandPresence()
    /// No hand seen for 3 s (HandNotSeen).
    var isHandMissing = false
    /// The hands guide (GuideHands1–3), while it shows.
    var handsGuide: HandsGuideFlow?

    nonisolated static let library = MaterialLibrary()
    private static let logger = Logger(subsystem: "pro.penda.app", category: "studio")
    static let artworkLogger = Logger(subsystem: "pro.penda.app", category: "artworks")

    var materialName: String { MaterialCatalog.name(materialID) }

    // MARK: Start (step 4.4)

    /// Loading: the material library is read off the main thread, then the renderer builds its
    /// pipelines and warms up; Welcome follows as soon as it is ready.
    func load() async {
        guard flow.screen == .loading, renderer == nil else { return }
        await Task.detached(priority: .userInitiated) { _ = StudioModel.library.materials }.value
        loadingProgress = 0.4
        await Task.yield()
        let view = MTKView(frame: .zero, device: nil)
        do {
            let renderer = try PendaRenderer(view: view)
            // UP2: the canvas margin in the window's surface, not the engine's near-black.
            renderer.surroundColorHex = PendaTokens.Surface.canvasMargin.hex
            renderer.onStats = { [weak self, hitches = renderer.hitches] stats in
                hitches.interval("studio") {
                    self?.frameStats = stats
                    self?.qualityStatsChanged()
                    // Wet paint dries: what the next mark paints with can change (step C6).
                    self?.refreshColourStatus()
                }
            }
            // Undo and redo of a physics step hand its values back (step 4.6).
            renderer.onMaterialChange = { [weak self] material in
                if self?.material != material { self?.material = material }
            }
            // Undo and redo of an ink weight step hand the control's value back (step D3).
            renderer.onInkWeightChange = { [weak self] slot, weight in
                if self?.inkWeights[slot] != weight { self?.inkWeights[slot] = weight }
            }
            // Undo and redo of a base step, and an opened artwork's base (step BC1).
            renderer.onBaseColourChange = { [weak self] _ in self?.colourVersion += 1 }
            // Step HM2: undo and redo of a colour change put that colour back.
            renderer.onPaintColourStep = { [weak self] which, hex in
                self?.restoreColour(PaintRole(rawValue: which) ?? .primary, hex)
            }
            renderer.onHistoryChange = { [weak self] undoName, redoName in
                self?.undoName = undoName
                self?.redoName = redoName
            }
            // Settings' Quality: Auto, or a tier held (step 4.9).
            renderer.lockQuality(appSettings.quality.lockedTier)
            self.renderer = renderer
            metalView = view
        } catch {
            Self.logger.error("Engine failed to start: \(String(describing: error), privacy: .public)")
            engineFailure = "The canvas could not start on this Mac."
        }
        loadingProgress = 1
        flow.finishLoading(hasArtworks: !artworks.isEmpty)
        let waiting = filesToOpen
        filesToOpen = []
        for url in waiting { openFile(url) }
    }

    /// New canvas, on Settings' material and size.
    func startCreating() {
        form = appSettings.newCanvasForm()
        flow.startCreating()
    }

    /// Create canvas: a fresh canvas of the form's size and material, then the Studio. It is an
    /// artwork from now, named "Untitled N" (step 4.7).
    func createCanvas() {
        guard form.canCreate, let size = form.size else { return }
        canvasSize = size
        materialID = form.materialID
        newCanvasBase = form.base
        colourView.editsBase = false
        canvasGeneration += 1
        panel = .none
        isPrinting = false
        resetView()
        resetSecondaryColour()
        artwork = ArtworkInfo(name: artworks.nextUntitledName(), materialID: materialID, canvas: size,
                              pigments: pigments, material: material, tool: ToolCatalog.activeEntry(settings).rawValue,
                              inkSlot: inkSlot, brush: brush, options: options)
        navigatorPicture = nil
        flow.create()
        // The first canvas ever brings the guide, until it is finished or skipped (step 4.9).
        if !appSettings.guideDone { startGuide() }
    }

    /// Back, from New canvas or the Studio: the Gallery (Welcome while there is no artwork). The
    /// Studio's artwork is saved first.
    func back() {
        panel = .none
        isPrinting = false
        pendingMaterial = nil
        if flow.screen == .studio, artwork != nil {
            saveArtwork { [weak self] in self?.leaveStudio() }
        } else {
            flow.back(hasArtworks: !artworks.isEmpty)
        }
    }

    func leaveStudio() {
        guide = nil
        studioDisappeared()
        artwork = nil
        isPaused = false
        isSlowMotion = false
        resetView()
        flow.back(hasArtworks: !artworks.isEmpty)
    }

    /// The material picker: in place on an empty canvas, after a confirm on a painted one.
    func chooseMaterial(_ id: String) {
        switch MaterialChoice.choose(id, current: materialID, isPainted: undoName != nil) {
        case .none: break
        case .switchInPlace:
            materialID = id
            applyPendingPhysics()
        case .confirm: pendingMaterial = id
        }
    }

    /// The confirm's New canvas: the painting is cleared (the Gallery will keep it, 4.7).
    func confirmMaterial() {
        guard let id = pendingMaterial else { return }
        pendingMaterial = nil
        // The painting stays in the Gallery (step 4.7); the new canvas is an artwork of its own.
        saveArtwork { [weak self] in
            guard let self else { return }
            materialID = id
            canvasGeneration += 1
            applyPendingPhysics()
            resetView()
            artwork = ArtworkInfo(name: artworks.nextUntitledName(), materialID: materialID, canvas: canvasSize,
                                  pigments: pigments, material: material, tool: ToolCatalog.activeEntry(settings).rawValue,
                                  inkSlot: inkSlot, brush: brush, options: options)
            navigatorPicture = nil
        }
    }

    /// The material confirm's Cancel: the material and any preset waiting on it stay as they were.
    func cancelMaterial() {
        pendingMaterial = nil
        pendingPhysics = nil
    }

    func undo() {
        renderer?.undo()
        scheduleAutosave()
    }

    func redo() {
        renderer?.redo()
        scheduleAutosave()
    }

    /// Closes the open panel (a click on the canvas closes the Colour sheet, step C6).
    func closePanel() {
        panel = .none
    }

    /// Step KB1: the sheets and popovers floating over the canvas.
    var floatingUI: FloatingUI {
        FloatingUI(panel: panel, popover: physicsView.presetMenu != nil || colourView.collectionMenu != nil)
    }

    /// Step KB1: a click or pinch on the canvas closes what floats (a side panel stays).
    func closeFloating() {
        let closed = floatingUI.closed()
        if physicsView.presetMenu != nil { physicsView.presetMenu = nil }
        if colourView.collectionMenu != nil { colourView.collectionMenu = nil }
        if panel != closed.panel { panel = closed.panel }
    }

    /// Opens a panel, or closes it when it is the open one.
    func togglePanel(_ requested: StudioPanel) {
        // Step HM2: the sheet opened from the main swatch edits the right hand's colour.
        if requested == .colour, panel != .colour { selectSheetHand(.primary) }
        panel = panel == requested ? .none : requested
    }

    // MARK: Tools (step 4.2)

    /// The settings the tool panels read and change.
    var settings: ToolSettings {
        get {
            let bundled = bundledInkWeight
            return ToolSettings(tool: tool, brush: brush, inkSlot: inkSlot, material: material, options: options,
                                inkWeight: bundled.map { inkWeights[inkSlot] ?? $0 }, bundledInkWeight: bundled,
                                pattern: pattern, canvasShortSide: Float(canvasSize.shortSide))
        }
        set {
            if tool != newValue.tool { tool = newValue.tool }
            if brush != newValue.brush { brush = newValue.brush }
            if material != newValue.material { material = newValue.material }
            if options != newValue.options { options = newValue.options }
            if pattern != newValue.pattern { pattern = newValue.pattern }
            // The weight belongs to the slot it was set on, before any slot change.
            if let weight = newValue.inkWeight, weight != settings.inkWeight { setInkWeight(weight, slot: inkSlot) }
            if inkSlot != newValue.inkSlot { inkSlot = newValue.inkSlot }
        }
    }

    /// The current ink slot's bundled weight, where ink sinks or floats; nil elsewhere.
    private var bundledInkWeight: Float? {
        guard ToolSettings.hasInkWeight(material) else { return nil }
        // The palette's ink in the slot (step 4.5), where its drops land.
        let inks = paletteInks
        let index = InkSlot.dropSlot(min(inkSlot, 3), in: inks)
        return inks.indices.contains(index) ? inks[index].weight : nil
    }

    /// The Comb panel's patterns (step 4.3): the renderer adds the pulls as one undoable step.
    var panelActions: ToolPanels.Actions {
        ToolPanels.Actions { [weak self] pattern in self?.renderer?.applyPattern(pattern) }
    }

    /// The material's bundled params, round which the panels' ranges sit.
    var defaults: MaterialParams { Self.library.material(id: materialID).params }

    func update(_ change: (inout ToolSettings) -> Void) {
        var copy = settings
        change(&copy)
        settings = copy
    }

    /// A tool chosen with a key: the tool only; the open panel follows it.
    func select(_ tool: Tool) {
        // A tool not offered on this material (the Finger on silk, canvas and linen) is not
        // taken from its key either (step Z1).
        guard tool.works(on: material) else { return }
        update { $0.select(tool) }
    }

    /// A tool chosen in the dock or All tools (`ToolItem.id`): selects it and opens its panel, or
    /// for the paper press lifts a print.
    func choose(_ id: String) {
        guard let entry = ToolCatalog.Entry(rawValue: id) else { return }
        if entry == .press {
            panel = .none
            isPrinting = true
            return
        }
        update { ToolCatalog.choose(entry, in: &$0) }
        panel = .tool
    }

    /// Escape: the confirm's Cancel, else closes the print sheet, else the open panel.
    func escape() {
        if pendingMaterial != nil {
            cancelMaterial()
        } else if physicsView.presetMenu != nil {
            physicsView.presetMenu = nil
        } else if physicsView.deleting != nil {
            physicsView.deleting = nil
        } else if physicsView.saving != nil {
            physicsView.saving = nil
        } else if physicsView.showsAllPresets {
            physicsView.showsAllPresets = false
        } else if colourView.collectionMenu != nil {
            colourView.collectionMenu = nil
        } else if colourView.isPicking {
            colourView.isPicking = false
        } else if colourView.hexText != nil {
            colourView.hexText = nil
        } else if colourView.renaming != nil {
            colourView.renaming = nil
        } else if [.asking, .denied, .noCamera].contains(camera.state) {
            useMouse()
        } else if settingsTab != nil {
            closeSettings()
        } else if isAboutOpen {
            isAboutOpen = false
        } else if exportView.isOpen {
            closeExport()
        } else if isPrinting {
            isPrinting = false
        } else {
            panel = .none
        }
    }

    /// The print sheet's actions: Keep print opens Export's Print section (step 4.8); a ghost print
    /// is not built.
    var printActions: PrintSpec {
        var spec = PrintSpec()
        spec.backToBath = { [weak self] in self?.isPrinting = false }
        spec.ghostPrint = { Self.logger.info("Print: pull a ghost print (stub; printing comes with Export)") }
        spec.keepPrint = { [weak self] in
            // Keeping the print exports it for print (step 4.8).
            self?.isPrinting = false
            self?.openExport(tab: .print)
        }
        return spec
    }
}
