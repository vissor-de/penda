import AppKit
import os
import PendaEngine
import PendaStudio
import PendaUI

/// The Export sheet and the export under way (step 4.8).
struct ExportViewState {
    enum Phase: Equatable {
        case idle
        case running(fraction: Double, remaining: String, file: String)
        case done(URL)
        case failed(file: String, reason: String)
    }

    var isOpen = false
    var choices = ExportChoices()
    /// The canvas as it is, for the Image and Print previews.
    var picture: CGImage?
    /// The relief or the plot, for the Machine preview.
    var machinePicture: CGImage?
    var phase = Phase.idle
    /// The quit confirm is up (QuitExporting).
    var isQuitting = false
    /// The running export's title and line ("Exporting image"; its size).
    var runningTitle = ""
    var runningDetail = ""

    var isRunning: Bool { if case .running = phase { true } else { false } }
}

/// What an export needs from the Studio, taken on the main thread.
struct ExportSource: Sendable {
    let name: String
    let material: MaterialParams
    let inks: [InkSlot]
    let canvas: GridSize
    let exportInks: [ExportInk]
}

/// The Machine preview's fields, worked out once per opening of the sheet off the main thread.
final class MachinePreview: @unchecked Sendable {
    let fields: [InkField]
    let heights: (values: [Float], width: Int, height: Int)

    init(fields: [InkField], heights: (values: [Float], width: Int, height: Int)) {
        self.fields = fields
        self.heights = heights
    }
}

extension StudioModel {
    nonisolated static let exportLogger = Logger(subsystem: "pro.penda.app", category: "export")
    /// The Machine preview's field: 512 px on its long side.
    nonisolated static let machinePreviewLongSide = 512

    var isExporting: Bool { exportView.isRunning }

    /// The inks as exports name them: each slot's pigment and its swatch colour (on marbling the
    /// bath's palette entries).
    var exportInks: [ExportInk] {
        PigmentLibrary.resolved(currentPalette).map { pigment in
            ExportInk(name: pigment.name, colorHex: pigment.isClear ? 0xFFFFFF : (pigment.paint ?? pigment.swatchHex))
        }
    }

    var exportSource: ExportSource {
        ExportSource(name: artwork?.name ?? "Untitled", material: material, inks: inks,
                     canvas: canvasSize, exportInks: exportInks)
    }

    // MARK: The sheet

    /// File > Export… (⌘E), the top bar's Export: the sheet with the choices of last time.
    func openExport(tab: ExportTab? = nil) {
        guard flow.screen == .studio, renderer != nil, !isExporting else { return }
        panel = .none
        var choices = exportStore.choices
        if let tab { choices.tab = tab }
        exportView.choices = choices
        exportView.picture = navigatorPicture
        exportView.machinePicture = nil
        exportView.isOpen = true
        machinePreview = nil
        renderer?.capturePicture(longSide: 1024) { [weak self] result in
            guard case let .success(picture) = result,
                  let image = ArtworkImage.image(halfFloats: picture.halfFloats, width: picture.width, height: picture.height) else { return }
            let sendable = SendableImage(image: image)
            Task { @MainActor in self?.exportView.picture = sendable.image }
        }
        if choices.tab == .machine { refreshMachinePreview() }
    }

    func closeExport() {
        exportStore.choices = exportView.choices
        exportView.isOpen = false
        machinePreviewGeneration += 1
    }

    /// A change to the sheet's choices, kept for next time.
    func changeExport(_ edit: (inout ExportChoices) -> Void) {
        let before = exportView.choices
        edit(&exportView.choices)
        exportStore.choices = exportView.choices
        let after = exportView.choices
        if after.tab == .machine,
           before.tab != .machine || before.machine != after.machine || before.vectors != after.vectors || before.relief.invert != after.relief.invert {
            refreshMachinePreview()
        }
    }

    /// Chooses the folder the current format exports to (remembered per format).
    func chooseExportFolder() {
        let format = exportView.choices.request.formatKey
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where .\(format) exports go."
        panel.directoryURL = exportStore.folder(for: format)
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                self?.exportStore.setFolder(url, for: format)
                self?.exportView.choices = self?.exportView.choices ?? ExportChoices()
            }
        }
    }

    /// The relief or plot for the Machine preview: the fields once, then shaded or traced.
    func refreshMachinePreview() {
        guard let renderer else { return }
        machinePreviewGeneration += 1
        let generation = machinePreviewGeneration
        let choices = exportView.choices
        if let preview = machinePreview {
            drawMachinePreview(preview, choices: choices, generation: generation)
            return
        }
        let source = exportSource
        renderer.captureArtwork { result in
            guard case let .success(snapshot) = result else { return }
            Task.detached(priority: .utility) {
                do {
                    let session = try OffscreenSession(material: source.material, inks: source.inks, canvas: source.canvas)
                    try session.restoreArtwork(snapshot)
                    let control = ExportControl()
                    let fields = try session.inkFields(longSide: StudioModel.machinePreviewLongSide, inks: source.exportInks,
                                                       control: control, progress: 0...0.5)
                    let heights = try session.reliefHeights(longSide: StudioModel.machinePreviewLongSide, inks: source.exportInks,
                                                            control: control, progress: 0.5...1)
                    let preview = MachinePreview(fields: fields, heights: heights)
                    await MainActor.run { [weak self] in
                        guard let self, self.exportView.isOpen else { return }
                        self.machinePreview = preview
                        self.drawMachinePreview(preview, choices: self.exportView.choices, generation: self.machinePreviewGeneration)
                    }
                } catch {
                    StudioModel.exportLogger.error("Machine preview failed: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    private func drawMachinePreview(_ preview: MachinePreview, choices: ExportChoices, generation: Int) {
        let canvas = canvasSize
        Task.detached(priority: .userInitiated) {
            let image: CGImage?
            switch choices.machine {
            case .relief:
                image = ExportPreview.relief(preview.heights.values, width: preview.heights.width, height: preview.heights.height,
                                             invert: choices.relief.invert)
            case .vectors:
                let settings = choices.vectors
                let height = settings.width * Double(canvas.height) / Double(canvas.width)
                let layers = (try? Vectoriser.layers(preview.fields, settings: settings)) ?? []
                image = ExportPreview.vectors(layers, pageWidth: settings.width, pageHeight: height, width: 1016,
                                              lineWidth: settings.lineWidth)
            }
            let sendable = image.map(SendableImage.init)
            await MainActor.run { [weak self] in
                guard let self, self.machinePreviewGeneration == generation else { return }
                self.exportView.machinePicture = sendable?.image
            }
        }
    }

    // MARK: Running

    /// The sheet's export button.
    func startExport() {
        let request = exportView.choices.request
        closeExport()
        runExport(request)
    }

    /// File > Export again (⇧⌘E): the last export, its settings and folder.
    func exportAgain() {
        guard let request = exportStore.last else {
            openExport()
            return
        }
        runExport(request)
    }

    /// Runs `request` off the render path: the canvas's state is copied at the start of a frame,
    /// then a session of its own renders and writes the file on a background thread.
    func runExport(_ request: ExportRequest) {
        guard flow.screen == .studio, let renderer, !isExporting else { return }
        exportStore.last = request
        exportFailedRequest = nil
        let source = exportSource
        let folder = exportStore.folder(for: request.formatKey)
        let file = ExportFiles.uniqueURL(in: folder, name: source.name, fileExtension: request.fileExtension).lastPathComponent
        exportView.runningTitle = switch request {
        case let .picture(settings): if case .paper = settings.size { "Exporting for print" } else { "Exporting image" }
        case .vectors: "Exporting vectors"
        case .relief: "Exporting model"
        }
        exportView.runningDetail = ExportSpecs.detail(request, canvas: source.canvas)
        exportView.phase = .running(fraction: 0, remaining: ExportSpecs.remaining(seconds: nil), file: file)
        let control = ExportControl { [weak self] fraction in
            Task { @MainActor in self?.exportProgressed(fraction) }
        }
        exportControl = control
        exportStarted = Date()
        renderer.captureArtwork { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case let .success(snapshot): self.export(snapshot, request: request, source: source, folder: folder, control: control)
                case let .failure(error): self.exportFinished(.failure(error), request: request, file: file)
                }
            }
        }
    }

    private func export(_ snapshot: ArtworkSnapshot, request: ExportRequest, source: ExportSource, folder: URL,
                        control: ExportControl) {
        guard !control.isCancelled else {
            exportFinished(.failure(CancellationError()), request: request, file: "")
            return
        }
        Task.detached(priority: .utility) {
            let result: Result<URL, any Error>
            let accessing = folder.startAccessingSecurityScopedResource()
            defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = ExportFiles.uniqueURL(in: folder, name: source.name, fileExtension: request.fileExtension)
                let session = try OffscreenSession(material: source.material, inks: source.inks, canvas: source.canvas)
                try session.restoreArtwork(snapshot)
                switch request {
                case let .picture(settings):
                    try session.exportPicture(settings, title: source.name, to: url, control: control)
                case let .vectors(settings):
                    _ = try session.exportVectors(settings, inks: source.exportInks, title: source.name, to: url, control: control)
                case let .relief(settings):
                    _ = try session.exportRelief(settings, inks: source.exportInks, title: source.name, to: url, control: control)
                }
                result = .success(url)
            } catch {
                result = .failure(error)
            }
            let file = ExportFiles.uniqueURL(in: folder, name: source.name, fileExtension: request.fileExtension).lastPathComponent
            await MainActor.run { [weak self] in self?.exportFinished(result, request: request, file: file) }
        }
    }

    private func exportProgressed(_ fraction: Double) {
        guard case let .running(_, _, file) = exportView.phase else { return }
        let elapsed = Date().timeIntervalSince(exportStarted ?? Date())
        let remaining: Double? = fraction > 0.03 && elapsed > 1 ? elapsed * (1 - fraction) / fraction : nil
        exportView.phase = .running(fraction: fraction, remaining: ExportSpecs.remaining(seconds: remaining), file: file)
    }

    private func exportFinished(_ result: Result<URL, any Error>, request: ExportRequest, file: String) {
        exportControl = nil
        exportStarted = nil
        switch result {
        case let .success(url):
            exportView.phase = .done(url)
            Self.exportLogger.info("Exported \(url.lastPathComponent, privacy: .public)")
        case let .failure(error) where error is CancellationError:
            exportView.phase = .idle
        case let .failure(error):
            exportFailedRequest = request
            exportView.phase = .failed(file: file, reason: Self.reason(error, file: file))
            Self.exportLogger.error("Export failed: \(String(describing: error), privacy: .public)")
        }
        if let reply = quitReply, !isExporting {
            // Quitting waited on this export: it has ended, so quit now.
            quitReply = nil
            exportView.isQuitting = false
            reply(true)
        }
    }

    /// Cancel export: stops it; nothing is left on disk.
    func cancelExport() {
        exportControl?.cancel()
    }

    func dismissExportResult() {
        exportView.phase = .idle
        exportFailedRequest = nil
    }

    func retryExport() {
        guard let request = exportFailedRequest else { return }
        exportView.phase = .idle
        runExport(request)
    }

    func revealExport() {
        guard case let .done(url) = exportView.phase else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        exportView.phase = .idle
    }

    /// The failure as the dialog says it: why, in words, from the error.
    static func reason(_ error: any Error, file: String) -> String {
        if error is ArtworkStateError { return "The canvas was busy and its state could not be copied. Try again." }
        let error = error as NSError
        switch (error.domain, error.code) {
        case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError), (NSPOSIXErrorDomain, Int(ENOSPC)):
            let free = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityKey]))?
                .volumeAvailableCapacity
            let freeText = free.map { ", and \(ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)) is free" } ?? ""
            return "Not enough space on this Mac for \(file)\(freeText). Free some space or choose another folder."
        case (NSCocoaErrorDomain, NSFileWriteNoPermissionError), (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError),
             (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)):
            return "Penda can’t write to that folder. Choose another folder and try again."
        case (NSCocoaErrorDomain, NSFileWriteFileExistsError):
            return "A file named \(file) appeared while exporting. Try again to export under a new name."
        default:
            return error.localizedFailureReason ?? error.localizedDescription
        }
    }

    // MARK: Quitting

    /// Quit while exporting: the confirm, `reply` once it is answered (or the export ends).
    func confirmQuit(_ reply: @escaping @MainActor (Bool) -> Void) {
        quitReply = reply
        exportView.isQuitting = true
    }

    func keepOpen() {
        exportView.isQuitting = false
        let reply = quitReply
        quitReply = nil
        reply?(false)
    }

    func quitAnyway() {
        exportView.isQuitting = false
        let reply = quitReply
        quitReply = nil
        exportControl?.cancel()
        reply?(true)
    }
}

/// A picture handed from a background thread to the main one (CGImage is immutable).
struct SendableImage: @unchecked Sendable {
    let image: CGImage
}
