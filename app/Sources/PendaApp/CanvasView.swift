import AppKit
import MetalKit
import os
import PendaEngine
import PendaStudio
import SwiftUI

/// Hosts the canvas: the studio's Metal view and the renderer drawing into it (built at launch,
/// step 4.4), with the input that reaches it.
struct CanvasView: NSViewRepresentable {
    let studio: StudioModel
    let tool: Tool
    let brush: BrushSettings
    let inkSlot: Int
    let isDemoDropsEnabled: Bool
    let materialID: String
    /// The material's live params (the tool panels change some, step 4.2).
    let material: MaterialParams
    /// The other panels' settings (step 4.3).
    let options: ToolOptions
    /// The palette's four inks with the Dropper panel's weights (step 4.5), put in after the
    /// material's.
    let inks: [InkSlot]

    /// The canvas's size and generation: either changing starts a fresh canvas (step 4.4).
    let canvasSize: GridSize
    let canvasGeneration: Int
    /// Normal speed, slow motion or paused (step 4.7).
    let speed: SimulationClock.Speed
    /// Settings' Input (step 4.9): what two-finger scroll does; Force Touch pressure on or off.
    let scroll: ScrollGesture
    let trackpadPressure: Bool
    /// A sheet or dialog over the studio: the system arrow shows (fix-1).
    let cursorCover: CursorCover
    /// Step C6: Pick from canvas waits for a click (the cursor is a dropper over the canvas); the
    /// Colour sheet is open, so a click on the canvas closes it instead of painting.
    var isPicking = false
    var closesOnClick = false

    private static let logger = Logger(subsystem: "pro.penda.app", category: "engine")

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> CanvasInputView {
        let view = CanvasInputView(metalView: studio.metalView ?? MTKView(frame: .zero, device: nil))
        if let renderer = studio.renderer {
            renderer.displayMaxRefreshRate = NSScreen.main?.maximumFramesPerSecond ?? 0
            renderer.displayName = NSScreen.main?.localizedName ?? ""
            let hitches = renderer.hitches
            view.renderer = renderer
            view.onScreenChange = { [weak renderer] screen in
                renderer?.displayMaxRefreshRate = screen.maximumFramesPerSecond
                renderer?.displayName = screen.localizedName
            }
            // The quality tier (step 3.60) sets the display rate: 120 Hz at High, 60 Hz below it.
            // Auto stepping down a tier brings the slow-Mac notice once a launch (step 4.9).
            renderer.onQualityTierChange = { [weak view, weak studio] tier in
                view?.restartDisplayLink()
                studio?.qualityChanged(to: tier)
            }
            renderer.hostStateProvider = { [weak view] in
                view?.hostState() ?? HostState(appActive: false, keyWindow: false, occluded: true, displayModeHz: 0)
            }
            view.onSelectTool = { [weak studio] tool in
                hitches.interval("studio") { studio?.select(tool) }
            }
            view.onEscape = { [weak studio] in studio?.escape() }
            // Step 4.7: a gesture's end starts the autosave wait; pinch, Command-scroll, two-finger
            // scroll and space-drag zoom and move the canvas; a tap of Space is slow motion.
            view.onGestureBegin = { [weak studio] in studio?.gestureBegan() }
            view.onGestureEnd = { [weak studio] in studio?.gestureEnded() }
            view.onPointer = { [weak studio] point in studio?.pointerMoved(point) }
            view.onZoom = { [weak studio] factor, point in studio?.zoom(by: factor, around: point) }
            view.onPan = { [weak studio] delta in studio?.pan(by: delta) }
            view.isZoomedIn = { [weak studio] in (studio?.zoom.zoom ?? 1) > 1 }
            view.onSpaceTap = { [weak studio] in studio?.toggleSlowMotion() }
            view.onSelectInkSlot = { [weak studio] slot in
                hitches.interval("studio") { studio?.chooseInk(slot) }
            }
            view.onPick = { [weak studio] unit in studio?.pickColour(at: unit) }
            view.onCloseSheet = { [weak studio] in studio?.closeFloating() }
            renderer.onSlotsInUseChange = { [weak studio] slots in
                if studio?.slotsInUse != slots { studio?.slotsInUse = slots }
            }
            context.coordinator.renderer = renderer
        }
        apply(to: view, coordinator: context.coordinator, shownRect: context.environment.canvasShownRect)
        return view
    }

    func updateNSView(_ nsView: CanvasInputView, context: Context) {
        apply(to: nsView, coordinator: context.coordinator, shownRect: context.environment.canvasShownRect)
    }

    private func apply(to view: CanvasInputView, coordinator: Coordinator, shownRect: CGRect?) {
        view.tool = tool
        view.scrollZooms = scroll == .zoom
        view.usesTrackpadPressure = trackpadPressure
        view.sheetCover = cursorCover
        view.isPicking = isPicking
        view.closesOnClick = closesOnClick
        view.toolPaints = tool.works(on: material)
        let rect = shownRect.map { CanvasMapping.Rect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
        view.canvasRect = rect
        guard let renderer = coordinator.renderer else { return }
        renderer.canvasRect = rect
        renderer.speed = speed
        // The tool first: a new brush type resets the brush, which the panel's values then replace.
        renderer.tool = tool
        if renderer.brush != brush { renderer.brush = brush }
        renderer.inkSlot = inkSlot
        renderer.isDemoEmitterEnabled = isDemoDropsEnabled
        // A new canvas (New canvas's Create, the picker's confirm) starts fresh at its size; else
        // switching material clears the canvas and selecting the current one does nothing. Then
        // the panels' changes to its params, if any. The generation is kept by the renderer, which
        // outlives this view (step Z1): a view built again never starts a fresh canvas.
        do {
            // A fresh canvas starts on New canvas's base, else the material's own (step BC1).
            if try renderer.startCanvas(size: canvasSize, materialID: materialID, generation: canvasGeneration) {
                renderer.setBaseColour(studio.newCanvasBase)
                studio.newCanvasBase = nil
            }
        } catch {
            Self.logger.error("New canvas failed: \(String(describing: error), privacy: .public)")
        }
        if renderer.material != material { renderer.material = material }
        if renderer.options != options { renderer.options = options }
        // After the material: choosing one puts its bundled inks back, then the palette's with the
        // Dropper panel's weights (the default palette at its own weights is those inks, and
        // changes nothing).
        renderer.setInks(inks)
        // An opened artwork's state, once its canvas, physics and inks are in place (step 4.7).
        if let snapshot = studio.pendingRestore {
            studio.pendingRestore = nil
            renderer.restoreArtwork(snapshot)
        }
    }

    @MainActor
    final class Coordinator {
        /// `MTKView.delegate` is weak, so the coordinator keeps the renderer alive.
        var renderer: PendaRenderer?
    }
}

/// The canvas view: hosts the Metal view and turns mouse and trackpad input into contacts.
///
/// Pressing on the canvas touches the material; moving without pressing only hovers.
final class CanvasInputView: NSView {
    /// The mouse or trackpad pointer is one contact.
    private static let pointerContactID: UInt64 = 1
    /// Mouse buttons have no pressure; the engine applies exactly 1.0× strength for the mouse.
    private static let mousePressure: Float = 0.5
    private static let preferFastScreenKey = "PendaPreferFastScreen"

    let metalView: MTKView
    weak var renderer: PendaRenderer?
    var tool: Tool = .dropper

    var onScreenChange: ((NSScreen) -> Void)?
    var onSelectTool: ((Tool) -> Void)?
    var onSelectInkSlot: ((Int) -> Void)?
    /// Escape closes the open panel or sheet (step 4.2).
    var onEscape: (() -> Void)?
    /// Step 4.7: a press ended; zoom by a factor round a window point; move by points; whether
    /// the canvas is zoomed in (space-drag moves it then); Space pressed and let go unmoved.
    var onGestureEnd: (() -> Void)?
    /// Step 4.9: a press began (the slow-Mac notice waits for its end); the pointer moved, in
    /// window points from the top left (full screen's bars), or left the view (nil).
    var onGestureBegin: (() -> Void)?
    var onPointer: ((CGPoint?) -> Void)?
    /// Settings' Input: two-finger scroll zooms (Command-scroll then moves); Force Touch pressure.
    var scrollZooms = false
    var usesTrackpadPressure = true
    var onZoom: ((CGFloat, CGPoint) -> Void)?
    var onPan: ((CGSize) -> Void)?
    var isZoomedIn: (() -> Bool)?
    var onSpaceTap: (() -> Void)?
    /// Where the canvas is drawn while zoomed (the view then covers the window), else nil.
    var canvasRect: CanvasMapping.Rect?
    private var spaceMonitor: Any?
    private var isSpaceDown = false
    private var spaceMoved = false
    private var lastDragPoint: NSPoint?

    private var tracker = ContactTracker()
    private var trackingArea: NSTrackingArea?
    private var isPressed = false
    private var pressure = CanvasInputView.mousePressure
    private var source = ContactSource.mouse
    private var isHoverShown = false
    /// The system cursor (fix-1): hidden only over the canvas itself, with a painting tool, while
    /// nothing covers the studio (`CursorPolicy`); every hide has its unhide (`CursorVisibility`).
    private var cursorVisibility = CursorVisibility()
    private var cursorRegion = CursorRegion.outside
    private var isMenuOpen = false
    private var isShowingDropper = false
    var sheetCover = CursorCover.none {
        didSet { if sheetCover != oldValue { applyCursor() } }
    }
    var toolPaints = true {
        didSet { if toolPaints != oldValue { applyCursor() } }
    }
    /// Step C6: the next click on the canvas picks its colour, at a fraction of the canvas's
    /// width and height from its top left; while the Colour sheet is open a click closes it.
    var isPicking = false {
        didSet { if isPicking != oldValue { applyCursor() } }
    }
    var closesOnClick = false
    var onPick: ((CGPoint) -> Void)?
    var onCloseSheet: (() -> Void)?
    /// The dropper shown over the canvas while picking: the Pick from canvas icon, its tip the
    /// hot spot.
    private static let pickCursor: NSCursor = {
        let side: CGFloat = 20
        guard let icon = PendaIcon.pickColour.nsImage else { return .crosshair }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            icon.draw(in: rect)
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 1, y: side - 1))
    }()
    private var hasPlacedWindow = false
    private var displayLink: CADisplayLink?

    init(metalView: MTKView) {
        self.metalView = metalView
        super.init(frame: .zero)
        addSubview(metalView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// The Metal view always fills the canvas view.
    override func layout() {
        super.layout()
        metalView.frame = bounds
    }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Every event over the canvas comes here, not to the Metal view inside.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    // MARK: - Window

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            cursorRegion = .outside
            applyCursor()
            stopDisplayLink()
            removeSpaceMonitor()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for name in [NSWindow.didChangeScreenNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didResignKeyNotification, NSApplication.didBecomeActiveNotification,
                     NSApplication.didResignActiveNotification, NSMenu.didBeginTrackingNotification,
                     NSMenu.didEndTrackingNotification] {
            center.removeObserver(self, name: name, object: nil)
        }
        guard let window else { return }
        // A menu open (the menu bar, a pop-up): the arrow, at once.
        center.addObserver(self, selector: #selector(menuTracking), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(menuTracking), name: NSMenu.didEndTrackingNotification, object: nil)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.addObserver(self, selector: #selector(activityDidChange), name: name, object: window)
        }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            center.addObserver(self, selector: #selector(activityDidChange), name: name, object: NSApp)
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidChangeScreen),
            name: NSWindow.didChangeScreenNotification,
            object: window
        )
        window.makeFirstResponder(self)
        installSpaceMonitor()
        reportScreen()
        startDisplayLink()
        placeOnFastestScreenIfRequested()
    }

    @objc private func windowDidChangeScreen(_ notification: Notification) {
        reportScreen()
        startDisplayLink()
    }

    // MARK: - Diagnostics

    /// App and window state for the engine log, read on the main thread.
    func hostState() -> HostState {
        var modeHz = 0.0
        if let number = window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
           let mode = CGDisplayCopyDisplayMode(CGDirectDisplayID(number.uint32Value)) {
            modeHz = mode.refreshRate
        }
        return HostState(
            appActive: NSApp.isActive,
            keyWindow: window?.isKeyWindow ?? false,
            occluded: !(window?.occlusionState.contains(.visible) ?? false),
            displayModeHz: modeHz
        )
    }

    @objc private func activityDidChange(_ notification: Notification) {
        renderer?.hostStateChanged(hostState())
        // Another window or app in front: the pointer is not on this canvas.
        if notification.name == NSWindow.didResignKeyNotification || notification.name == NSApplication.didResignActiveNotification {
            cursorRegion = .outside
            applyCursor()
        }
    }

    @objc private func menuTracking(_ notification: Notification) {
        isMenuOpen = notification.name == NSMenu.didBeginTrackingNotification
        applyCursor()
    }

    // MARK: - Frames

    /// Frames come from a display link at the screen's full rate, up to the quality tier's (step
    /// 3.60): 80...120 Hz, preferring 120, on a ProMotion or 120 Hz screen at High; exactly 60 Hz on
    /// a 60 Hz screen or at Balanced and Efficient.
    /// It is created again whenever the window moves to another screen or the tier changes.
    func restartDisplayLink() {
        guard displayLink != nil else { return }
        startDisplayLink()
    }

    private func startDisplayLink() {
        stopDisplayLink()
        guard let renderer, let screen = window?.screen else { return }
        let maximum = Float(min(screen.maximumFramesPerSecond, PendaRenderer.preferredFramesPerSecond, renderer.preferredDisplayRate))
        let range = maximum > 60
            ? CAFrameRateRange(minimum: min(80, maximum), maximum: maximum, preferred: maximum)
            : CAFrameRateRange(minimum: maximum, maximum: maximum, preferred: maximum)
        let link = displayLink(target: self, selector: #selector(displayLinkFired))
        link.preferredFrameRateRange = range
        link.add(to: .main, forMode: .common)
        displayLink = link
        renderer.logDisplayLink(screenName: screen.localizedName,
                                maximumFramesPerSecond: screen.maximumFramesPerSecond, range: range)
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func displayLinkFired(_ link: CADisplayLink) {
        guard let renderer else { return }
        renderer.frameTargetTimestamp = link.targetTimestamp
        renderer.frameDuration = link.targetTimestamp - link.timestamp
        metalView.draw()
    }

    private func reportScreen() {
        if let screen = window?.screen ?? NSScreen.main {
            onScreenChange?(screen)
        }
    }

    /// Test switch: with the launch argument `-PendaPreferFastScreen YES`, the window opens centred
    /// on the screen with the highest refresh rate.
    private func placeOnFastestScreenIfRequested() {
        guard !hasPlacedWindow, UserDefaults.standard.bool(forKey: Self.preferFastScreenKey) else { return }
        hasPlacedWindow = true
        // After SwiftUI has finished sizing and placing the window.
        Task { @MainActor [weak self] in
            guard let window = self?.window,
                  let screen = NSScreen.screens.max(by: { $0.maximumFramesPerSecond < $1.maximumFramesPerSecond }) else { return }
            let visible = screen.visibleFrame
            var frame = window.frame
            frame.size.width = min(frame.width, visible.width)
            frame.size.height = min(frame.height, visible.height)
            frame.origin.x = visible.midX - frame.width / 2
            frame.origin.y = visible.midY - frame.height / 2
            window.setFrame(frame, display: true)
        }
    }

    // MARK: - Tracking

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: - Mouse and trackpad

    override func mouseDown(with event: NSEvent) {
        if isSpaceDown {
            lastDragPoint = event.locationInWindow
            return
        }
        if (isPicking || closesOnClick), isTopmost(event) {
            window?.makeFirstResponder(self)
            if isPicking {
                let mapping = canvasMapping()
                let viewPoint = convert(event.locationInWindow, from: nil)
                let point = mapping.canvasPoint(fromView: SIMD2(Double(viewPoint.x), Double(viewPoint.y)))
                if mapping.contains(canvasPoint: point) {
                    let canvas = renderer?.canvas ?? CanvasSize.landscape
                    onPick?(CGPoint(x: point.x / Double(canvas.width), y: point.y / Double(canvas.height)))
                    return
                }
            }
            onCloseSheet?()
            return
        }
        handlingEvent {
            window?.makeFirstResponder(self)
            isPressed = true
            source = .mouse
            pressure = Self.mousePressure
            send(event, touching: true)
        }
        onGestureBegin?()
    }

    override func mouseDragged(with event: NSEvent) {
        if let last = lastDragPoint {
            let point = event.locationInWindow
            spaceMoved = true
            onPan?(CGSize(width: point.x - last.x, height: last.y - point.y))
            lastDragPoint = point
            return
        }
        onPointer?(windowPoint(event))
        guard isPressed else { return }
        handlingEvent { send(event, touching: true) }
    }

    override func mouseUp(with event: NSEvent) {
        if lastDragPoint != nil {
            lastDragPoint = nil
            return
        }
        guard isPressed else { return }
        handlingEvent {
            isPressed = false
            // The release point becomes a hover sample: the contact stops touching.
            send(event, touching: false)
        }
        onGestureEnd?()
    }

    // MARK: - Zoom and pan (step 4.7)

    /// The pointer in window points, top-left origin (the studio layout's space).
    private func windowPoint(_ event: NSEvent) -> CGPoint {
        let height = window?.contentView?.bounds.height ?? bounds.height
        return CGPoint(x: event.locationInWindow.x, y: height - event.locationInWindow.y)
    }

    /// Pinch zooms round the pointer.
    override func magnify(with event: NSEvent) {
        onZoom?(1 + event.magnification, windowPoint(event))
    }

    /// Command-scroll zooms round the pointer; two-finger scroll moves a zoomed canvas. Settings
    /// can swap them (step 4.9).
    override func scrollWheel(with event: NSEvent) {
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * Self.lineScroll
        if event.modifierFlags.contains(.command) != scrollZooms {
            onZoom?(exp(dy * Self.scrollZoomRate), windowPoint(event))
        } else {
            let dx = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : event.scrollingDeltaX * Self.lineScroll
            onPan?(CGSize(width: dx, height: dy))
        }
    }

    /// Points a mouse wheel's line moves; zoom per point of Command-scroll.
    private static let lineScroll: CGFloat = 10
    private static let scrollZoomRate: CGFloat = 0.01

    /// Space held while zoomed in: dragging moves the canvas (before the menu's Slow motion sees
    /// it); let go without moving, it is a tap and toggles slow motion.
    private func installSpaceMonitor() {
        guard spaceMonitor == nil else { return }
        spaceMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard event.keyCode == Self.spaceKey, KeyModifiers(event.modifierFlags).isEmpty else { return event }
            nonisolated(unsafe) let pressed = event
            let consumed = MainActor.assumeIsolated { self?.handleSpace(pressed) ?? false }
            return consumed ? nil : event
        }
    }

    /// True when the press is taken here.
    private func handleSpace(_ event: NSEvent) -> Bool {
        guard window?.isKeyWindow == true, window?.firstResponder === self else { return false }
        if event.type == .keyDown {
            if isSpaceDown { return true }
            guard isZoomedIn?() == true else { return false }
            isSpaceDown = true
            spaceMoved = false
            NSCursor.openHand.push()
            return true
        }
        guard isSpaceDown else { return false }
        isSpaceDown = false
        lastDragPoint = nil
        NSCursor.pop()
        if !spaceMoved { onSpaceTap?() }
        return true
    }

    private func removeSpaceMonitor() {
        if let spaceMonitor { NSEvent.removeMonitor(spaceMonitor) }
        spaceMonitor = nil
    }

    override func mouseMoved(with event: NSEvent) {
        onPointer?(windowPoint(event))
        handlingEvent { send(event, touching: false) }
    }

    override func mouseExited(with event: NSEvent) {
        onPointer?(windowPoint(event))
        handlingEvent {
            guard !isPressed else { return }
            endHover(at: event.timestamp)
            cursorRegion = .outside
            applyCursor()
        }
    }

    /// Force Touch trackpads report click pressure 0.2...1.0, which scales strength 0.6×...1.4×.
    override func pressureChange(with event: NSEvent) {
        handlingEvent {
            guard isPressed, event.stage >= 1, usesTrackpadPressure else { return }
            source = .trackpad
            pressure = event.stage >= 2 ? 1.0 : 0.2 + 0.8 * min(max(event.pressure, 0), 1)
            send(event, touching: true)
        }
    }

    /// Event handling is a named interval for the hitch monitor and Instruments.
    private func handlingEvent(_ body: () -> Void) {
        if let renderer {
            renderer.hitches.interval("event", body)
        } else {
            body()
        }
    }

    /// Mouse coalescing is turned off at launch, so every sample arrives as its own event.
    private func send(_ event: NSEvent, touching: Bool) {
        guard let renderer else { return }
        let mapping = canvasMapping()
        let viewPoint = convert(event.locationInWindow, from: nil)
        var canvasPoint = mapping.canvasPoint(fromView: SIMD2(Double(viewPoint.x), Double(viewPoint.y)))
        let inside = mapping.contains(canvasPoint: canvasPoint)
        cursorRegion = inside && isTopmost(event) ? .canvas : .interface
        applyCursor()

        if touching {
            canvasPoint = mapping.clamped(canvasPoint)
        } else if !inside {
            endHover(at: event.timestamp)
            return
        }

        let contact = tracker.contact(
            id: Self.pointerContactID,
            position: SIMD2(Float(canvasPoint.x), Float(canvasPoint.y)),
            timestamp: event.timestamp,
            touching: touching,
            pressure: touching ? pressure : Self.mousePressure,
            tool: tool,
            source: source
        )
        renderer.contacts.push(contact)
        isHoverShown = true
    }

    private func endHover(at timestamp: TimeInterval) {
        guard isHoverShown else { return }
        isHoverShown = false
        renderer?.contacts.end(id: Self.pointerContactID, timestamp: timestamp)
        tracker.end(id: Self.pointerContactID)
    }

    private func canvasMapping() -> CanvasMapping {
        if let canvasRect {
            return CanvasMapping(viewWidth: Double(bounds.width), viewHeight: Double(bounds.height),
                                 scale: Double(window?.backingScaleFactor ?? 2), canvas: renderer?.canvas ?? CanvasSize.landscape,
                                 rect: canvasRect)
        }
        return CanvasMapping(
            viewWidth: Double(bounds.width), viewHeight: Double(bounds.height),
            scale: Double(window?.backingScaleFactor ?? 2),
            canvas: renderer?.canvas ?? CanvasSize.landscape,
            margin: PendaRenderer.canvasMargin
        )
    }

    // MARK: - Cursor

    /// The system cursor hides over the canvas, where the hover ring takes its place; anywhere
    /// else, and whenever a sheet, dialog or menu is open, the arrow shows (`CursorPolicy`).
    private func applyCursor() {
        let cover: CursorCover = isMenuOpen ? .menu : sheetCover
        switch cursorVisibility.update(region: cursorRegion, cover: cover, tool: toolPaints ? .paints : .none) {
        case .hide?: NSCursor.hide()
        case .unhide?: NSCursor.unhide()
        case nil: break
        }
        // Picking: the dropper over the canvas until the click (the sheet keeps the cursor shown).
        let showsDropper = isPicking && cursorRegion == .canvas && !isMenuOpen
        if showsDropper {
            Self.pickCursor.set()
        } else if isShowingDropper {
            NSCursor.arrow.set()
        }
        isShowingDropper = showsDropper
    }

    /// The canvas is what the pointer is over: no bar, chip, panel or pill of the interface lies
    /// on top of it there.
    private func isTopmost(_ event: NSEvent) -> Bool {
        guard let content = window?.contentView, let frame = content.superview else { return true }
        let hit = content.hitTest(frame.convert(event.locationInWindow, from: nil))
        return hit === self || hit?.isDescendant(of: self) == true
    }

    // MARK: - Keyboard

    /// A = Dropper, S = Finger (the stylus on marbling), B = Brush, K = Palette knife, R = Resist line (silk), C = Comb
    /// (marbling), 1 to 4 = ink slot (5 and 6: marbling's fifth and sixth paints); with the Brush active, Shift-1 to
    /// Shift-5 choose its type (`KeyRouting`). Presses with Command, Option or Control are never
    /// handled here; Command shortcuts reach the menu bar through `MenuKeyRouter`.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == Self.escapeKey, KeyModifiers(event.modifierFlags).isEmpty, let onEscape {
            onEscape()
            return
        }
        guard let action = KeyRouting.action(for: event.charactersIgnoringModifiers ?? "",
                                             modifiers: KeyModifiers(event.modifierFlags),
                                             isRepeat: event.isARepeat,
                                             digit: Self.digitKeys[event.keyCode],
                                             brushActive: tool.brushType != nil) else {
            super.keyDown(with: event)
            return
        }
        handlingEvent {
            switch action {
            case .selectTool(let tool): onSelectTool?(tool)
            case .selectInkSlot(let slot): onSelectInkSlot?(slot)
            case .selectBrushType(let type): onSelectTool?(.brush(type))
            }
        }
    }

    /// The digit row's keys 1 to 5 by key code (the same place on every layout; Shift changes the
    /// character they type).
    private static let digitKeys: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5]
    /// The Escape and Space keys' codes.
    private static let escapeKey: UInt16 = 53
    private static let spaceKey: UInt16 = 49
}
