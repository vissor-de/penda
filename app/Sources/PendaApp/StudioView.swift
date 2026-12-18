import AppKit
import PendaEngine
import PendaStudio
import PendaUI
import SwiftUI

private typealias T = PendaTokens

/// The window's screens (step 4.4): Loading while the engine starts, Welcome, New canvas, the
/// Studio.
struct RootView: View {
    let studio: StudioModel
    @Environment(\.accessibilityReduceMotion) private var systemReducesMotion

    var body: some View {
        let reduceMotion = studio.appSettings.reducesMotion(system: systemReducesMotion)
        let settings = studio.settingsSpec(systemReducesMotion: systemReducesMotion)
        let about = studio.aboutSpec
        Group {
            switch studio.flow.screen {
            case .loading:
                LoadingView(progress: studio.loadingProgress)
            case .welcome:
                WelcomeView { studio.startCreating() }
            case .gallery:
                GalleryView(spec: studio.gallerySpec)
            case .newCanvas:
                NewCanvasView(spec: StartSpecs.newCanvas(studio.form, update: { change in change(&studio.form) },
                                                          create: { studio.createCanvas() }, back: { studio.back() }))
            case .studio:
                StudioView(studio: studio)
            }
        }
        // Settings and About over any screen (step 4.9), the screen blurred under the scrim.
        .blur(radius: settings != nil || about != nil ? T.Stroke.scrimBlur : 0)
        .overlay {
            if let settings {
                SettingsDialog(spec: settings).transition(.opacity)
            } else if let about {
                AboutDialog(spec: about).transition(.opacity)
            }
        }
        // The window's buttons sit in the top-left bar; in full screen macOS hides them (fix-1).
        .environment(\.isWindowFullScreen, studio.isFullScreen)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            studio.isFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in
            studio.isFullScreen = false
        }
        .animation(T.Motion.panel, value: settings?.tab)
        .animation(T.Motion.panel, value: about == nil)
        // Reduce motion (Settings, or macOS's own): changes happen without animating.
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .task { await studio.load() }
        .ignoresSafeArea()
        .containerBackground(T.Surface.window.color, for: .window)
    }
}

/// The studio window (Studio board, steps 4.1, 4.2): the canvas inside the studio layout, which
/// fits it beside the open panel, with the debug overlay on top when enabled. Escape closes the
/// print sheet or the open panel.
struct StudioView: View {
    let studio: StudioModel

    var body: some View {
        let state = self.state
        // Anything over the studio gives the pointer back its arrow (fix-1).
        let covered = state.isCovered || state.panel.isSheet || studio.settingsTab != nil || studio.isAboutOpen
        StudioLayout(state: state, actions: actions, canvasMargin: PendaRenderer.canvasMargin) {
            ZStack {
                CanvasView(studio: studio, tool: studio.tool, brush: studio.brush, inkSlot: studio.inkSlot,
                           isDemoDropsEnabled: studio.isDemoDropsEnabled, materialID: studio.materialID,
                           material: studio.material, options: studio.options, inks: studio.inks,
                           canvasSize: studio.canvasSize, canvasGeneration: studio.canvasGeneration, speed: studio.speed,
                           scroll: studio.appSettings.scroll, trackpadPressure: studio.appSettings.trackpadPressure,
                           cursorCover: covered ? .sheet : .none, isPicking: studio.colourView.isPicking,
                           closesOnClick: studio.floatingUI.canvasPress == .close)
                if let failure = studio.engineFailure {
                    Text(failure)
                        .pendaType(T.Typeface.body)
                        .foregroundStyle(T.Neutral.textSecondary.color)
                }
            }
        }
        .overlay(alignment: .top) {
            if studio.isDebugOverlayVisible {
                DebugOverlay(stats: studio.frameStats, hands: studio.handsTiming, tier: studio.qualityTier,
                             renderScale: studio.renderScale)
                    .padding(.top, T.Layout.windowMargin + T.Layout.barHeight + T.Layout.panelGap)
                    .allowsHitTesting(false)
            }
        }
        .onExitCommand { studio.escape() }
        // Full screen (step 4.9): the bars hide until the pointer nears an edge.
        .onContinuousHover(coordinateSpace: .global) { phase in
            switch phase {
            case let .active(point): studio.pointerMoved(point)
            case .ended: break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            studio.fullScreenReveal = .rest
            studio.isFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in
            studio.isFullScreen = false
        }
        // Hands (step 4.10): the camera runs while the Studio shows.
        .onAppear { studio.studioAppeared() }
        .onDisappear { studio.studioDisappeared() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            studio.appBecameActive()
        }
        .onAppear { studio.isFullScreen = NSApp.keyWindow?.styleMask.contains(.fullScreen) ?? false }
        .ignoresSafeArea()
        .containerBackground(T.Surface.window.color, for: .window)
    }

    private var state: StudioState {
        let settings = studio.settings
        let size = studio.canvasSize
        var state = StudioState(title: studio.artwork?.name ?? "Untitled", materialName: studio.materialName,
                           canvasPixels: CGSize(width: size.width, height: size.height),
                           dock: ToolCatalog.dock(for: settings.material),
                           activeTool: studio.isPrinting ? ToolCatalog.Entry.press.rawValue : ToolCatalog.activeEntry(settings).rawValue,
                           colour: studio.paintColour.hex, canUndo: studio.undoName != nil, canRedo: studio.redoName != nil,
                           panel: studio.panel,
                           toolPanel: ToolPanels.panel(for: settings, defaults: studio.defaults, actions: studio.panelActions) { change in
                               studio.update(change)
                           },
                           allTools: ToolCatalog.allTools(for: settings.material, materialName: studio.materialName),
                           print: studio.isPrinting ? studio.printActions : nil,
                           materialPicker: MaterialPickerSpec(columns: StartSpecs.pickerColumns, selected: studio.materialID) { id in
                               studio.chooseMaterial(id)
                           },
                           confirm: confirm,
                           colourSheet: studio.panel == .colour ? studio.colourSheetSpec : nil,
                           physics: studio.panel == .physics ? studio.physicsSpec : nil,
                           physicsSave: studio.physicsSaveSpec, allPresets: studio.allPresetsSpec)
        state.zoom = studio.zoom
        state.isPaused = studio.isPaused
        state.isSlowMotion = studio.isSlowMotion
        state.isInterfaceHidden = studio.isInterfaceHidden
        state.dockPosition = studio.appSettings.dockPosition
        state.navigator = studio.navigatorPicture
        state.exportSheet = exportSheet
        state.exportStatus = exportStatus
        state.notice = studio.noticeSpec
        state.guide = studio.studioGuideSpec
        state.hands = studio.handsChip
        state.handsOverlay = studio.handsOverlay
        state.secondaryColour = studio.dockSecondaryColour
        state.fullScreen = studio.fullScreenState
        return state
    }

    /// The Export sheet (step 4.8), while it is open.
    private var exportSheet: ExportSheetSpec? {
        let view = studio.exportView
        guard view.isOpen else { return nil }
        let choices = view.choices
        let request = choices.request
        let canvas = studio.canvasSize
        let folder = studio.exportStore.folder(for: request.formatKey)
        let name = studio.artwork?.name ?? "Untitled"
        let preview: ExportSheetSpec.Preview = switch choices.tab {
        case .image: .picture(view.picture)
        case .print:
            { let paper = ExportSpecs.paperPreview(choices.print, canvas: canvas)
              return .paper(view.picture, aspect: paper.aspect, picture: paper.picture) }()
        case .machine: .picture(view.machinePicture)
        }
        let material = studio.material
        let isLiquid = !material.isSurface && !material.isPaint && material.marbling == nil
        return ExportSheetSpec(
            tab: choices.tab, preview: preview,
            fileName: ExportFiles.uniqueURL(in: folder, name: name, fileExtension: request.fileExtension).lastPathComponent,
            detail: ExportSpecs.detail(request, canvas: canvas), folder: ExportStore.displayName(folder),
            groups: ExportSpecs.groups(choices, isLiquid: isLiquid) { edit in studio.changeExport(edit) },
            exportTitle: ExportSpecs.exportTitle(choices),
            selectTab: { tab in studio.changeExport { $0.tab = tab } },
            changeFolder: { studio.chooseExportFolder() }, close: { studio.closeExport() },
            export: { studio.startExport() })
    }

    /// The export's progress or result, or the quit confirm while one runs.
    private var exportStatus: ExportStatusSpec? {
        let view = studio.exportView
        let picture = view.picture ?? studio.navigatorPicture
        if view.isQuitting, case let .running(fraction, _, file) = view.phase {
            return ExportStatusSpec(kind: .quit, title: "An export is still running",
                                    message: "\(file) is \(Int(fraction * 100))% done. Quitting stops it. Your artwork is already saved.",
                                    secondary: .init("Keep Penda open") { studio.keepOpen() },
                                    primary: .init("Quit anyway") { studio.quitAnyway() })
        }
        switch view.phase {
        case .idle: return nil
        case let .running(fraction, remaining, file):
            return ExportStatusSpec(kind: .progress(fraction, remaining: remaining), picture: picture, title: view.runningTitle,
                                    message: "\(file), \(view.runningDetail).",
                                    secondary: .init("Cancel export") { studio.cancelExport() })
        case let .done(url):
            return ExportStatusSpec(kind: .done, picture: picture, title: "Exported",
                                    message: "\(url.lastPathComponent) is in \(ExportStore.displayName(url.deletingLastPathComponent(), separator: ", ")).",
                                    secondary: .init("Show in Finder") { studio.revealExport() },
                                    primary: .init("Done") { studio.dismissExportResult() })
        case let .failed(_, reason):
            return ExportStatusSpec(kind: .failed, picture: picture, title: "Export stopped",
                                    message: reason,
                                    secondary: .init("Close") { studio.dismissExportResult() },
                                    primary: .init("Try again") { studio.retryExport() })
        }
    }

    /// The picker's confirm, while a material waits on it.
    private var confirm: ConfirmSpec? {
        if let physics = studio.physicsConfirm { return physics }
        return studio.pendingMaterial.flatMap { id in
            StartSpecs.confirm(for: id, current: studio.materialID, isPainted: true,
                               cancel: { studio.cancelMaterial() }, confirm: { studio.confirmMaterial() })
        }
    }

    private var actions: StudioActions {
        var actions = StudioActions()
        actions.back = { studio.back() }
        actions.undo = { studio.undo() }
        actions.export = { studio.openExport() }
        actions.redo = { studio.redo() }
        actions.selectTool = { studio.choose($0) }
        actions.togglePanel = { studio.togglePanel($0) }
        actions.fullScreen = { NSApp.keyWindow?.toggleFullScreen(nil) }
        actions.zoomIn = { studio.zoomStep(1) }
        // Step ZM1: the zoom button runs the menu's own Fit to window and Actual size.
        actions.fitToWindow = { studio.fitToWindow() }
        actions.actualSize = { studio.actualSize() }
        actions.zoomOut = { studio.zoomStep(-1) }
        actions.pause = { studio.togglePause() }
        actions.slowMotion = { studio.toggleSlowMotion() }
        actions.canvasGeometry = { studio.geometryChanged($0) }
        actions.toggleHands = { studio.toggleHands() }
        actions.editSecondary = { studio.editSecondaryColour() }
        return actions
    }
}

/// Frame timing readout, toggled with Command-Shift-D.
private struct DebugOverlay: View {
    let stats: FrameStats
    /// Hands' latency (step 4.10): capture to Vision's result, then to the contact.
    let hands: HandCamera.Timing?
    /// Step QL1: the quality tier and the live view's render scale.
    let tier: QualityTier
    let renderScale: Double

    var body: some View {
        Text(lines)
            .font(.system(size: T.Typeface.caption.size, design: .monospaced))
            .foregroundStyle(T.Neutral.textSecondary.color)
            .padding(.horizontal, T.Spacing.s20)
            .padding(.vertical, T.Spacing.s12)
            .background(T.Surface.hud.color, in: RoundedRectangle(cornerRadius: T.Radius.inner, style: .continuous))
    }

    private var lines: String {
        var lines = [
            String(format: "fps       %6.1f", stats.fps),
            String(format: "gpu ms    %6.2f  max %6.2f", stats.gpuMsAverage, stats.gpuMsMax),
            String(format: "frame ms  %6.2f  max %6.2f", stats.intervalMsAverage, stats.intervalMsMax),
            String(format: "dropped   %6d", stats.droppedFrames),
            String(format: "quality   %@  scale %.2f", tier.rawValue, renderScale),
        ]
        if let hands {
            lines.append(String(format: "hands fps %6.1f", hands.framesPerSecond))
            lines.append(String(format: "vision ms %6.2f  contact ms %5.2f", hands.visionMs, hands.pipelineMs))
        }
        return lines.joined(separator: "\n")
    }
}
