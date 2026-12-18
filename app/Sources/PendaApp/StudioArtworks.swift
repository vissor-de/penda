import AppKit
import PendaEngine
import PendaStudio
import PendaUI
import UniformTypeIdentifiers

/// The Gallery's own state (step 4.7).
struct GalleryViewState: Equatable {
    var selected: UUID?
    var renaming: UUID?
    var name = ""
    var deleting: UUID?
}

/// Saving and opening artworks, and the Gallery's actions (step 4.7).
extension StudioModel {
    /// The wait after a gesture ends before the artwork is saved.
    static let autosaveDelay: Duration = .seconds(2)
    /// The longest a save waits for the canvas (its frames stopped): then it goes on without it.
    static let saveTimeout: Duration = .seconds(2)

    // MARK: Saving

    /// A gesture (or undo, redo, a pattern, a clear) changed the canvas: saved 2 s after the last.
    func scheduleAutosave() {
        guard artwork != nil else { return }
        autosave.gestureEnded()
    }

    /// Saves the open artwork: the renderer copies its state at the start of a frame with no
    /// gesture under way and draws its thumbnail; both are compressed and written off the main
    /// thread. `then` runs on the main thread once it is written (or failed, or timed out).
    func saveArtwork(then: (@MainActor @Sendable () -> Void)? = nil) {
        autosave.cancel()
        guard var info = artwork, let renderer else {
            then?()
            return
        }
        if saving != nil {
            // One save at a time: this one's caller waits for the one under way, then saves again.
            saving?.append { [weak self] in self?.saveArtwork(then: then) }
            return
        }
        saving = []
        info.materialID = materialID
        info.width = canvasSize.width
        info.height = canvasSize.height
        info.pigments = pigments
        info.inkWeights = inkWeights
        info.material = material
        info.tool = ToolCatalog.activeEntry(settings).rawValue
        info.inkSlot = inkSlot
        info.brush = brush
        info.options = options
        info.pattern = pattern
        info.secondaryColour = secondaryColour
        info.modified = Date()
        artwork = info

        let job = SaveJob(info: info, store: artworks)
        job.onDone = { [weak self] result in
            Task { @MainActor in self?.finishSave(result, then: then) }
        }
        renderer.captureArtwork { result in job.state(result) }
        renderer.capturePicture(longSide: ArtworkImage.thumbnailLongSide) { result in job.picture(result) }
        Task { @MainActor in
            try? await Task.sleep(for: Self.saveTimeout)
            job.timeOut()
        }
    }

    private func finishSave(_ result: SaveJob.Result, then: (@MainActor @Sendable () -> Void)?) {
        switch result {
        case let .saved(record, picture):
            if let picture {
                thumbnails[record.id] = picture
                if artwork?.id == record.id { navigatorPicture = picture }
            }
            artworksVersion += 1
        case let .failed(error):
            Self.artworkLogger.error("Artwork not saved: \(String(describing: error), privacy: .public)")
        }
        let waiting = saving ?? []
        saving = nil
        then?()
        for next in waiting { next() }
    }

    // MARK: Opening

    /// Opens an artwork in the Studio: its material, size, palette, physics, light and tool
    /// settings, then its state, which resumes exactly where it was saved.
    func openArtwork(_ id: UUID) {
        guard renderer != nil, let record = artworks.record(id) else { return }
        let snapshot: ArtworkSnapshot
        do {
            snapshot = try artworks.state(of: id)
        } catch {
            Self.artworkLogger.error("Artwork not opened: \(String(describing: error), privacy: .public)")
            return
        }
        let info = record.info
        gallery = GalleryViewState(selected: id)
        panel = .none
        isPrinting = false
        pendingMaterial = nil
        materialID = info.materialID
        canvasSize = info.canvas
        pigments = info.pigments
        inkWeights = info.inkWeights
        material = info.material
        if let entry = ToolCatalog.Entry(rawValue: info.tool) { update { ToolCatalog.choose(entry, in: &$0) } }
        inkSlot = info.inkSlot
        brush = info.brush
        options = info.options
        pattern = info.pattern
        isPaused = false
        isSlowMotion = false
        resetView()
        artwork = info
        navigatorPicture = thumbnail(for: id)
        pendingRestore = snapshot
        // The engine takes the artwork's colour back with its state; the sheet and the dock show it.
        let saved = snapshot.paintColour.flatMap { $0.materialID == info.materialID ? $0 : nil }
        showColour(saved ?? PaintColour.defaultColour(for: info.materialID))
        // Step HM2: the left hand's colour as saved; older files start it as a new document does.
        if let secondary = info.secondaryColour { setSecondaryColour(secondary) } else { resetSecondaryColour() }
        canvasGeneration += 1
        flow.open()
    }

    /// A .penda file opened from Finder: taken into the Gallery and opened.
    func openFile(_ url: URL) {
        guard renderer != nil else {
            filesToOpen.append(url)
            return
        }
        do {
            let record = try artworks.open(fileAt: url)
            artworksVersion += 1
            if flow.screen == .studio, artwork != nil {
                saveArtwork { [weak self] in self?.openArtwork(record.id) }
            } else {
                openArtwork(record.id)
            }
        } catch {
            Self.artworkLogger.error("File not opened: \(String(describing: error), privacy: .public)")
        }
    }

    func thumbnail(for id: UUID) -> CGImage? {
        if let picture = thumbnails[id] { return picture }
        let picture = artworks.thumbnail(of: id)
        thumbnails[id] = picture
        return picture
    }

    // MARK: Gallery actions

    /// The artwork a command acts on: the Studio's, else the Gallery's selection.
    var commandArtwork: UUID? {
        flow.screen == .studio ? artwork?.id : flow.screen == .gallery ? gallery.selected : nil
    }

    func perform(_ item: GalleryMenu.Item, on id: UUID) {
        switch item {
        case .open:
            openArtwork(id)
        case .rename:
            beginRename(id)
        case .duplicate:
            duplicate(id)
        case .exportFile:
            exportArtworkFile(id)
        case .showInFinder:
            if let url = artworks.record(id)?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case .delete:
            gallery.selected = id
            gallery.deleting = id
        }
    }

    func beginRename(_ id: UUID) {
        guard let record = artworks.record(id) else { return }
        if flow.screen == .studio {
            // From the Studio the Gallery is where names are edited: save, go there, rename.
            saveArtwork { [weak self] in
                self?.leaveStudio()
                self?.beginRename(id)
            }
            return
        }
        gallery.selected = id
        gallery.renaming = id
        gallery.name = record.info.name
    }

    func commitRename() {
        guard let id = gallery.renaming else { return }
        do {
            try artworks.rename(id, to: gallery.name)
            if artwork?.id == id { artwork?.name = artworks.record(id)?.info.name ?? gallery.name }
            artworksVersion += 1
        } catch {
            Self.artworkLogger.error("Artwork not renamed: \(String(describing: error), privacy: .public)")
        }
        gallery.renaming = nil
    }

    func cancelRename() {
        gallery.renaming = nil
    }

    /// A copy beside the original; from the Studio the open artwork is saved first.
    func duplicate(_ id: UUID) {
        let copy: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            do {
                let record = try artworks.duplicate(id)
                thumbnails[record.id] = thumbnails[id]
                gallery.selected = record.id
                artworksVersion += 1
            } catch {
                Self.artworkLogger.error("Artwork not duplicated: \(String(describing: error), privacy: .public)")
            }
        }
        if flow.screen == .studio, artwork?.id == id {
            saveArtwork(then: copy)
        } else {
            copy()
        }
    }

    /// The delete confirm's Delete: to the Trash, from where it can be put back.
    func confirmDelete() {
        guard let id = gallery.deleting else { return }
        gallery.deleting = nil
        do {
            try artworks.delete(id)
            thumbnails[id] = nil
            if gallery.selected == id { gallery.selected = nil }
            artworksVersion += 1
            if artworks.isEmpty, flow.screen == .gallery { flow.back(hasArtworks: false) }
        } catch {
            Self.artworkLogger.error("Artwork not deleted: \(String(describing: error), privacy: .public)")
        }
    }

    /// File > Export Artwork File…: a copy of the .penda file anywhere (backup, sharing).
    func exportArtworkFile(_ id: UUID) {
        let export: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, let record = artworks.record(id) else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [UTType(exportedAs: ArtworkStore.typeIdentifier)]
            panel.nameFieldStringValue = "\(record.info.name).\(ArtworkStore.fileExtension)"
            panel.canCreateDirectories = true
            let window = NSApp.keyWindow
            let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                do {
                    try self?.artworks.export(id, to: url)
                } catch {
                    Self.artworkLogger.error("Artwork file not exported: \(String(describing: error), privacy: .public)")
                }
            }
            if let window {
                panel.beginSheetModal(for: window, completionHandler: finish)
            } else {
                finish(panel.runModal())
            }
        }
        if flow.screen == .studio, artwork?.id == id {
            saveArtwork(then: export)
        } else {
            export()
        }
    }

    /// The Gallery as the view shows it.
    var gallerySpec: GallerySpec {
        _ = artworksVersion
        let now = Date()
        var spec = GallerySpec(items: artworks.artworks.map { record in
            GallerySpec.Item(id: record.id.uuidString, name: record.info.name,
                             detail: "\(MaterialCatalog.name(record.info.materialID)), \(ArtworkDates.relative(record.info.modified, now: now))",
                             picture: thumbnail(for: record.id))
        }, selected: gallery.selected?.uuidString)
        if let id = gallery.renaming { spec.renaming = (id.uuidString, gallery.name) }
        if let id = gallery.deleting, let record = artworks.record(id) {
            spec.confirm = ConfirmSpec(title: "Delete \(record.info.name)?",
                                       message: "The artwork moves to the Trash. You can put it back from there.",
                                       action: "Delete", picture: thumbnail(for: id), isDestructive: true,
                                       cancel: { [weak self] in self?.gallery.deleting = nil },
                                       confirm: { [weak self] in self?.confirmDelete() })
        }
        spec.newCanvas = { [weak self] in self?.startCreating() }
        spec.select = { [weak self] id in
            self?.gallery.selected = id.flatMap(UUID.init(uuidString:))
            if self?.gallery.renaming != nil { self?.commitRename() }
        }
        spec.perform = { [weak self] item, id in
            guard let uuid = UUID(uuidString: id) else { return }
            self?.perform(item, on: uuid)
        }
        spec.editName = { [weak self] name in self?.gallery.name = name }
        spec.commitRename = { [weak self] in self?.commitRename() }
        spec.cancelRename = { [weak self] in self?.cancelRename() }
        return spec
    }

    // MARK: View

    /// The fit, normal speed's view: for a new or opened canvas.
    func resetView() {
        zoom = CanvasZoom()
        isInterfaceHidden = false
    }

    private var fitPercent: CGFloat {
        guard let geometry = canvasGeometry else { return 100 }
        return CanvasZoom.fitPercent(fit: geometry.fit, canvasPixels: CGSize(width: canvasSize.width, height: canvasSize.height),
                                     displayScale: geometry.displayScale)
    }

    /// Step HR1: the zoom as the zoom button shows it, for recorded sessions.
    var shownZoomPercent: CGFloat { zoom.percent(fitPercent: fitPercent) }

    private var windowCentre: CGPoint {
        guard let window = canvasGeometry?.window else { return .zero }
        return CGPoint(x: window.width / 2, y: window.height / 2)
    }

    func zoomStep(_ direction: Int) {
        zoom(to: zoom.steppedZoom(in: direction, fitPercent: fitPercent), around: windowCentre)
    }

    func fitToWindow() { zoom = CanvasZoom() }

    func actualSize() {
        zoom(to: CanvasZoom.zoom(forPercent: 100, fitPercent: fitPercent), around: windowCentre)
    }

    /// Pinch and Command-scroll: by `factor`, around a window point.
    func zoom(by factor: CGFloat, around point: CGPoint) {
        let percent = zoom.percent(fitPercent: fitPercent) * factor
        zoom(to: CanvasZoom.zoom(forPercent: percent, fitPercent: fitPercent), around: point)
    }

    private func zoom(to value: CGFloat, around point: CGPoint) {
        guard let geometry = canvasGeometry else { return }
        var next = zoom
        next.zoom(to: value, around: point, fit: geometry.fit, window: geometry.window)
        if abs(next.zoom - 1) < 0.001, next.pan == .zero { next = CanvasZoom() }
        if next != zoom { zoom = next }
    }

    /// Two-finger scroll and space-drag move a zoomed canvas.
    func pan(by delta: CGSize) {
        guard let geometry = canvasGeometry, zoom.zoom > 1 else { return }
        var next = zoom
        next.pan(by: delta, fit: geometry.fit, window: geometry.window)
        if next != zoom { zoom = next }
    }

    /// The layout changed (window, panel): the pan stays in bounds.
    func geometryChanged(_ geometry: CanvasGeometry) {
        canvasGeometry = geometry
        var next = zoom
        next.clamp(fit: geometry.fit, window: geometry.window)
        if next != zoom { zoom = next }
    }

    var speed: SimulationClock.Speed { isPaused ? .paused : isSlowMotion ? .slow : .normal }

    func togglePause() { isPaused.toggle() }
    func toggleSlowMotion() {
        isSlowMotion.toggle()
        // The guide's last step teaches it (step 4.9).
        if var flow = guide {
            flow.slowMotionChanged(isOn: isSlowMotion)
            setGuide(flow)
        }
    }

    /// Edit > Copy image: the canvas at its own size, on the pasteboard as PNG.
    func copyImage() {
        renderer?.capturePicture(longSide: nil) { result in
            guard case let .success(picture) = result, let png = try? picture.png() else { return }
            Task { @MainActor in
                let board = NSPasteboard.general
                board.clearContents()
                board.setData(png, forType: .png)
            }
        }
    }

    func clearCanvas() {
        renderer?.clearCanvas()
        scheduleAutosave()
    }
}

/// One save: waits for the state and the thumbnail (each from a frame, on background queues),
/// then writes the package off the main thread.
final class SaveJob: @unchecked Sendable {
    enum Result {
        case saved(ArtworkRecord, CGImage?)
        case failed(any Error)
    }

    private let lock = NSLock()
    private let info: ArtworkInfo
    private let store: ArtworkStore
    private var stateResult: Swift.Result<ArtworkSnapshot, any Error>?
    private var pictureResult: Swift.Result<ArtworkPicture, any Error>?
    private var finished = false
    var onDone: (@Sendable (Result) -> Void)?

    init(info: ArtworkInfo, store: ArtworkStore) {
        self.info = info
        self.store = store
    }

    func state(_ result: Swift.Result<ArtworkSnapshot, any Error>) {
        lock.lock()
        stateResult = result
        lock.unlock()
        writeIfReady()
    }

    func picture(_ result: Swift.Result<ArtworkPicture, any Error>) {
        lock.lock()
        pictureResult = result
        lock.unlock()
        writeIfReady()
    }

    /// The canvas drew no frame in time: the save is given up (the last one stays).
    func timeOut() {
        lock.lock()
        let done = finished
        finished = true
        lock.unlock()
        if !done { onDone?(.failed(ArtworkStateError.busy)) }
    }

    private func writeIfReady() {
        lock.lock()
        guard !finished, let stateResult, let pictureResult else {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [self] in
            do {
                let state = try stateResult.get()
                let picture = try? pictureResult.get()
                let png = try picture?.png()
                let record = try store.write(info, state: state.data(), thumbnail: png)
                onDone?(.saved(record, picture?.image))
            } catch {
                onDone?(.failed(error))
            }
        }
    }
}
