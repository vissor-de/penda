// Step 4.8: Export. The sheet's three sections, an export's progress, result and failure, the
// quit confirm and the Gallery's aligned "…"; and real exports of the Gallery's artworks, timed,
// with their peak memory.

import AppKit
import Darwin
import Foundation
import PendaEngine
import PendaScenes
import PendaStudio
import PendaUI
import SwiftUI

private typealias T = PendaTokens

/// The process's memory footprint (what Activity Monitor shows), in bytes.
private func footprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
}

private final class Peak: @unchecked Sendable {
    let lock = NSLock()
    var value: UInt64 = 0
    var running = true
}

/// Samples the footprint every 10 ms while `body` runs: its time and the highest footprint.
private func measure<R>(_ body: () throws -> R) rethrows -> (result: R, seconds: Double, peak: UInt64, before: UInt64) {
    let peak = Peak()
    let before = footprint()
    peak.value = before
    let thread = Thread {
        while true {
            let now = footprint()
            peak.lock.lock()
            peak.value = max(peak.value, now)
            let running = peak.running
            peak.lock.unlock()
            if !running { break }
            usleep(10_000)
        }
    }
    thread.start()
    let start = Date()
    defer {
        peak.lock.lock()
        peak.running = false
        peak.lock.unlock()
    }
    let result = try body()
    let seconds = Date().timeIntervalSince(start)
    peak.lock.lock()
    let value = max(peak.value, footprint())
    peak.lock.unlock()
    return (result, seconds, value, before)
}

private func mb(_ bytes: UInt64) -> String { String(format: "%.0f MB", Double(bytes) / 1_048_576) }

private func fileSize(_ url: URL) -> Int {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
}

/// An artwork of the Gallery opened as the app opens it for export: its material (the preview
/// scene's), its palette's inks, its saved state.
private struct Opened {
    let name: String
    let session: OffscreenSession
    let inks: [ExportInk]
}

private func open(_ record: ArtworkRecord, store: ArtworkStore) throws -> Opened {
    let info = record.info
    guard let preview = PreviewScenes.preview(info.materialID) else { throw SnapshotError.render("No preview for \(info.materialID).") }
    var definition = MaterialLibrary().material(id: preview.materialID)
    preview.adjust?(&definition)
    let session = try OffscreenSession(definition: definition, canvas: info.canvas)
    try session.restoreArtwork(ArtworkSnapshot(data: Data(contentsOf: record.stateURL)))
    let palette = InkPalette(id: "artwork", name: info.name, materialID: info.materialID, pigments: info.pigments)
    let inks = PigmentLibrary.resolved(palette).map { pigment in
        ExportInk(name: pigment.name, colorHex: pigment.isClear ? 0xFFFFFF : (pigment.paint ?? pigment.swatchHex))
    }
    return Opened(name: info.name, session: session, inks: inks)
}

/// The Studio under the Export sheet or a dialog: Morning harbour, as in step 4.7.
@MainActor
private func studio48(picture: CGImage, _ configure: (inout StudioState) -> Void) -> some View {
    let definition = MaterialLibrary().material(id: "water")
    let size = CanvasSize.landscape
    var settings = ToolSettings(material: definition.params, canvasShortSide: Float(size.shortSide))
    settings.select(.dropper)
    var state = StudioState(title: boardTitle, materialName: "Water", canvasPixels: CGSize(width: size.width, height: size.height),
                            dock: ToolCatalog.dock(for: definition.params), activeTool: ToolCatalog.activeEntry(settings).rawValue,
                            colour: PaintColour.defaultColour(for: "water").hex, canUndo: true)
    configure(&state)
    return StudioLayout(state: state, canvas: { ZoomedPicture(picture: picture) })
}

@MainActor
private func sheet(_ choices: ExportChoices, preview: ExportSheetSpec.Preview, liquid: Bool = true) -> ExportSheetSpec {
    let request = choices.request
    let canvas = CanvasSize.landscape
    return ExportSheetSpec(tab: choices.tab, preview: preview, fileName: "\(boardTitle).\(request.fileExtension)",
                           detail: ExportSpecs.detail(request, canvas: canvas), folder: "Pictures › Penda",
                           groups: ExportSpecs.groups(choices, isLiquid: liquid) { _ in },
                           exportTitle: ExportSpecs.exportTitle(choices))
}

@MainActor
func render48(to output: URL, samples: URL) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("penda-snapshot-export-\(getpid())")
    try? FileManager.default.removeItem(at: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
    let store = ArtworkStore(directory: folder.appendingPathComponent("gallery"))
    let window = T.Layout.boardWindow
    let now = Date()
    func ago(_ days: Int) -> Date { Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now }

    var records: [String: ArtworkRecord] = [:]
    for (offset, artwork) in galleryArtworks.enumerated() {
        records[artwork.name] = try makeArtwork(artwork.name, material: artwork.material, size: artwork.size,
                                                modified: ago(artwork.daysAgo).addingTimeInterval(-Double(offset) * 60), in: store)
    }
    func record(_ name: String) throws -> ArtworkRecord {
        guard let record = records[name] else { throw SnapshotError.render("No \(name).") }
        return record
    }

    // The Gallery with its "…" on the caption's line.
    try write(GalleryView(spec: gallerySpec(store, now: now)), size: window, to: output.appendingPathComponent("gallery.png"))

    // Real exports into export-samples/4.8, each timed with its peak footprint.
    func report(_ label: String, _ url: URL, _ m: (seconds: Double, peak: UInt64, before: UInt64)) {
        print(String(format: "EXPORT %@: %.2f s, peak footprint %@ (%@ before, +%@), %@ (%d bytes)", label, m.seconds, mb(m.peak),
                     mb(m.before), mb(m.peak > m.before ? m.peak - m.before : 0), url.lastPathComponent, fileSize(url)))
    }
    func fresh(_ url: URL) -> URL {
        try? FileManager.default.removeItem(at: url)
        return url
    }
    let control = ExportControl()

    let valley = try open(record("Quiet valley"), store: store)
    var a3 = PictureSettings()
    a3.size = .paper(.a3)
    a3.dpi = 300
    a3.format = .tiff
    let a3URL = fresh(samples.appendingPathComponent("Quiet valley A3 300 dpi.tiff"))
    let a3Run = try measure { try valley.session.exportPicture(a3, title: valley.name, to: a3URL, control: control) }
    let a3Layout = a3.layout(canvas: valley.session.canvasSize)
    print("BANDS A3: \(a3Layout.pixelWidth) × \(a3Layout.pixelHeight) px")
    report("A3 300 dpi TIFF 16-bit (Quiet valley)", a3URL, (a3Run.seconds, a3Run.peak, a3Run.before))

    var a2 = a3
    a2.size = .paper(.a2)
    let a2URL = fresh(folder.appendingPathComponent("Quiet valley A2.tiff"))
    let a2Run = try measure { try valley.session.exportPicture(a2, title: valley.name, to: a2URL, control: control) }
    report("A2 300 dpi TIFF 16-bit (Quiet valley, not kept)", a2URL, (a2Run.seconds, a2Run.peak, a2Run.before))
    let a2Layout = a2.layout(canvas: valley.session.canvasSize)
    print("BANDS A2: \(a2Layout.pixelWidth) × \(a2Layout.pixelHeight) px")
    try? FileManager.default.removeItem(at: a2URL)

    var a2pdf = a2
    a2pdf.format = .pdf
    let a2PDF = fresh(folder.appendingPathComponent("Quiet valley A2.pdf"))
    let a2PDFRun = try measure { try valley.session.exportPicture(a2pdf, title: valley.name, to: a2PDF, control: control) }
    report("A2 300 dpi PDF (Quiet valley, not kept)", a2PDF, (a2PDFRun.seconds, a2PDFRun.peak, a2PDFRun.before))
    try? FileManager.default.removeItem(at: a2PDF)

    var pdf = PictureSettings()
    pdf.size = .paper(.a4)
    pdf.dpi = 300
    pdf.format = .pdf
    pdf.bleed = true
    let pdfURL = fresh(samples.appendingPathComponent("Quiet valley A4 bleed.pdf"))
    let pdfRun = try measure { try valley.session.exportPicture(pdf, title: valley.name, to: pdfURL, control: control) }
    report("A4 300 dpi PDF with bleed and crop marks (Quiet valley)", pdfURL, (pdfRun.seconds, pdfRun.peak, pdfRun.before))

    let harbour = try open(record("Morning harbour"), store: store)
    let pngURL = fresh(samples.appendingPathComponent("Morning harbour.png"))
    let pngRun = try measure { try harbour.session.exportPicture(PictureSettings(), title: harbour.name, to: pngURL, control: control) }
    report("PNG at canvas size (Morning harbour)", pngURL, (pngRun.seconds, pngRun.peak, pngRun.before))

    let enso = try open(record("Enso"), store: store)
    var outline = VectorSettings()
    outline.width = 300
    let outlineURL = fresh(samples.appendingPathComponent("Enso outline.svg"))
    let outlineRun = try measure {
        try enso.session.exportVectors(outline, inks: enso.inks, title: enso.name, to: outlineURL, control: control)
    }
    print("SVG outline layers \(outlineRun.result.count), paths \(outlineRun.result.flatMap(\.levels).joined().count)")
    report("SVG Outline (Enso)", outlineURL, (outlineRun.seconds, outlineRun.peak, outlineRun.before))
    var hatch = outline
    hatch.mode = .hatch
    let hatchURL = fresh(samples.appendingPathComponent("Enso hatch.svg"))
    let hatchRun = try measure {
        try enso.session.exportVectors(hatch, inks: enso.inks, title: enso.name, to: hatchURL, control: control)
    }
    print("SVG hatch layers \(hatchRun.result.count), paths \(hatchRun.result.flatMap(\.levels).joined().count)")
    report("SVG Hatch (Enso)", hatchURL, (hatchRun.seconds, hatchRun.peak, hatchRun.before))

    let coastline = try open(record("Coastline"), store: store)
    let busyURL = fresh(folder.appendingPathComponent("Coastline outline.svg"))
    var busy = VectorSettings()
    busy.levels = 6
    busy.minimumArea = 0.5
    busy.smoothing = 0.2
    let busyRun = try measure {
        try coastline.session.exportVectors(busy, inks: coastline.inks, title: coastline.name, to: busyURL, control: control)
    }
    let busyNodes = busyRun.result.flatMap(\.levels).joined().reduce(0) { $0 + $1.points.count }
    print("SVG busy layers \(busyRun.result.count), paths \(busyRun.result.flatMap(\.levels).joined().count), nodes \(busyNodes)")
    report("SVG Outline of a busy artwork (Coastline, 6 levels, not kept)", busyURL, (busyRun.seconds, busyRun.peak, busyRun.before))
    try? FileManager.default.removeItem(at: busyURL)

    let stlURL = fresh(samples.appendingPathComponent("Coastline relief.stl"))
    let stlRun = try measure {
        try coastline.session.exportRelief(ReliefSettings(), inks: coastline.inks, title: coastline.name, to: stlURL, control: control)
    }
    print("STL triangles \(stlRun.result.triangleCount)")
    report("STL relief 1M triangles (Coastline)", stlURL, (stlRun.seconds, stlRun.peak, stlRun.before))

    // The sheet and dialogs over Morning harbour.
    let picture = try canvasFrame(scene: "strokes", material: "water")
    let control48 = ExportControl()
    let fields = try harbour.session.inkFields(longSide: 512, inks: harbour.inks, control: control48, progress: 0...1)
    let heights = try harbour.session.reliefHeights(longSide: 512, inks: harbour.inks, control: control48, progress: 0...1)

    var choices = ExportChoices()
    try write(studio48(picture: picture) { $0.exportSheet = sheet(choices, preview: .picture(picture)) }, size: window,
              to: output.appendingPathComponent("export.png"))
    choices.tab = .print
    let paper = ExportSpecs.paperPreview(choices.print, canvas: CanvasSize.landscape)
    try write(studio48(picture: picture) {
        $0.exportSheet = sheet(choices, preview: .paper(picture, aspect: paper.aspect, picture: paper.picture))
    }, size: window, to: output.appendingPathComponent("export-print.png"))
    choices.tab = .machine
    choices.machine = .vectors
    let layers = try Vectoriser.layers(fields, settings: choices.vectors)
    let height = choices.vectors.width * Double(CanvasSize.landscape.height) / Double(CanvasSize.landscape.width)
    let plot = ExportPreview.vectors(layers, pageWidth: choices.vectors.width, pageHeight: height, width: 1016,
                                     lineWidth: choices.vectors.lineWidth)
    try write(studio48(picture: picture) { $0.exportSheet = sheet(choices, preview: .picture(plot)) }, size: window,
              to: output.appendingPathComponent("export-machine-svg.png"))
    choices.machine = .relief
    let relief = ExportPreview.relief(heights.values, width: heights.width, height: heights.height)
    try write(studio48(picture: picture) { $0.exportSheet = sheet(choices, preview: .picture(relief)) }, size: window,
              to: output.appendingPathComponent("export-machine-stl.png"))

    let detail = ExportSpecs.detail(.picture(PictureSettings()), canvas: CanvasSize.landscape)
    try write(studio48(picture: picture) {
        $0.exportStatus = ExportStatusSpec(kind: .progress(0.42, remaining: "About 1 minute left"), picture: picture,
                                           title: "Exporting image", message: "\(boardTitle).png, \(detail).",
                                           secondary: .init("Cancel export") {})
    }, size: window, to: output.appendingPathComponent("export-progress.png"))
    try write(studio48(picture: picture) {
        $0.exportStatus = ExportStatusSpec(kind: .done, picture: picture, title: "Exported",
                                           message: "\(boardTitle).png is in Pictures, Penda.",
                                           secondary: .init("Show in Finder") {}, primary: .init("Done") {})
    }, size: window, to: output.appendingPathComponent("export-done.png"))
    try write(studio48(picture: picture) {
        $0.exportStatus = ExportStatusSpec(kind: .failed, picture: picture, title: "Export stopped",
                                           message: "Not enough space on this Mac for \(boardTitle) A2.tiff, and 1.2 GB is free. "
                                               + "Free some space or choose another folder.",
                                           secondary: .init("Close") {}, primary: .init("Try again") {})
    }, size: window, to: output.appendingPathComponent("export-failed.png"))
    try write(studio48(picture: picture) {
        $0.exportStatus = ExportStatusSpec(kind: .quit, title: "An export is still running",
                                           message: "\(boardTitle).png is 42% done. Quitting stops it. Your artwork is already saved.",
                                           secondary: .init("Keep Penda open") {}, primary: .init("Quit anyway") {})
    }, size: window, to: output.appendingPathComponent("quit-exporting.png"))
}
