// Step 4.4: the start screens, the material picker and portrait and square canvases in the
// Studio; and `previews`, the engine stills the cards, the picker and Welcome show.

import AppKit
import Foundation
import ImageIO
import PendaEngine
import PendaScenes
import PendaStudio
import PendaUI
import SwiftUI
import UniformTypeIdentifiers

enum StartScreen44: String, CaseIterable {
    case loading
    case welcome
    case newCanvas = "newcanvas"
    case newCanvasSurface = "newcanvas-surface"
    case newCanvasMarbling = "newcanvas-marbling"
    case newCanvasInvalid = "newcanvas-invalid"
    case studioMaterial = "studio-material"
    case studioMaterialConfirm = "studio-material-confirm"
    case studioPortrait = "studio-portrait"
    case studioSquare = "studio-square"
}

/// The material stills (step 4.5): each material's preview scene (PendaScenes.PreviewScenes)
/// played on a canvas of its card's shape and drawn at twice the card's size on a 2× display (the
/// card's `id.jpg`), a centre crop of that at twice the picker row's (`id-row.jpg`), and Welcome's
/// backdrop. Prints how much of each frame the paint covers and how far it reaches.
@MainActor
func writePreviews(to folder: URL, only: [String] = []) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let library = MaterialLibrary()
    for id in PreviewScenes.ids where only.isEmpty || only.contains(id) {
        guard let preview = PreviewScenes.preview(id) else { continue }
        var definition = library.material(id: preview.materialID)
        preview.adjust?(&definition)
        let wide = preview.canvas.width * 1000 / preview.canvas.height > 1900
        let output = id == "welcome" ? GridSize(width: 1920, height: 1080)
            : wide ? GridSize(width: 1192, height: 596) : GridSize(width: 882, height: 496)
        func render(_ scene: PendaScenes.Scene) throws -> [UInt16] {
            let session = try OffscreenSession(definition: definition, canvas: preview.canvas)
            try SceneMeasures.play(scene, on: session, times: [preview.time]) { _, _ in }
            return try session.render(width: output.width, height: output.height)
        }
        let pixels = try render(preview.scene)
        let blank = try render(PendaScenes.Scene(name: "blank", frameTimes: [preview.time]))
        let still = try image(pixels, width: output.width, height: output.height)
        try writeJPEG(still, to: folder.appendingPathComponent("\(id).jpg"))
        if id != "welcome" {
            let row = CGSize(width: 288, height: 176)
            let cropWidth = Int((Double(output.height) * row.width / row.height).rounded())
            if let cropped = still.cropping(to: CGRect(x: (output.width - cropWidth) / 2, y: 0, width: cropWidth, height: output.height)),
               let scaled = resized(cropped, to: row) {
                try writeJPEG(scaled, to: folder.appendingPathComponent("\(id)-row.jpg"))
            }
        }
        let cover = coverage(pixels, blank, width: output.width, height: output.height)
        print(String(format: "PREVIEW %@: %@ canvas, %.1f s · covers %.0f%% · reaches %.0f%% × %.0f%%", id, "\(preview.canvas)",
                     preview.time, cover.share * 100, cover.reach.x * 100, cover.reach.y * 100))
    }
}

/// The share of pixels the paint changed from the bare material (any channel by more than 10 of
/// 255), and the share of the width and height the changed columns and rows span (each counted
/// when at least 2 % of it changed).
func coverage(_ a: [UInt16], _ b: [UInt16], width: Int, height: Int) -> (share: Double, reach: SIMD2<Double>) {
    var changed = 0
    var columns = [Int](repeating: 0, count: width), rows = [Int](repeating: 0, count: height)
    for y in 0..<height {
        for x in 0..<width {
            let index = (y * width + x) * 4
            var differs = false
            for channel in 0..<3 where abs(Int(encodeTable[Int(a[index + channel])]) - Int(encodeTable[Int(b[index + channel])])) > 10 {
                differs = true
            }
            if differs {
                changed += 1
                columns[x] += 1
                rows[y] += 1
            }
        }
    }
    func span(_ counts: [Int], _ across: Int) -> Double {
        let hit = counts.indices.filter { Double(counts[$0]) >= 0.02 * Double(across) }
        guard let first = hit.first, let last = hit.last else { return 0 }
        return Double(last - first + 1) / Double(counts.count)
    }
    return (Double(changed) / Double(width * height), SIMD2(span(columns, height), span(rows, width)))
}

func resized(_ image: CGImage, to size: CGSize) -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.displayP3),
          let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(origin: .zero, size: size))
    return context.makeImage()
}

func writeJPEG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        throw SnapshotError.render("Cannot write \(url.path).")
    }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw SnapshotError.render("Cannot write \(url.path).") }
    print("\(url.path)  \(image.width) × \(image.height) px")
}

@MainActor
func newCanvas(_ form: NewCanvasForm) -> some View {
    NewCanvasView(spec: StartSpecs.newCanvas(form, update: { _ in }, create: {}, back: {}))
}

/// The Studio on `material` with a painted canvas of `size`; the picker open, and its confirm.
@MainActor
func studio44(canvas: CGImage, size: GridSize, material: String, panel: StudioPanel, confirmFor: String? = nil) -> some View {
    let definition = MaterialLibrary().material(id: material)
    var settings = ToolSettings(material: definition.params, canvasShortSide: Float(size.shortSide))
    settings.select(.brush(.round))
    let name = MaterialCatalog.name(material)
    let state = StudioState(title: boardTitle, materialName: name, canvasPixels: CGSize(width: size.width, height: size.height),
                            dock: ToolCatalog.dock(for: definition.params), activeTool: ToolCatalog.activeEntry(settings).rawValue,
                            canUndo: true, panel: panel,
                            toolPanel: ToolPanels.panel(for: settings, defaults: definition.params) { _ in },
                            materialPicker: MaterialPickerSpec(columns: StartSpecs.pickerColumns, selected: material) { _ in },
                            confirm: confirmFor.flatMap {
                                StartSpecs.confirm(for: $0, current: material, isPainted: true, cancel: {}, confirm: {})
                            })
    let image = Image(decorative: canvas, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
    return StudioLayout(state: state, canvas: { image })
}

@MainActor
func render44(_ screens: [StartScreen44], to output: URL) throws {
    var stills: [String: CGImage] = [:]
    func still(_ scene: String, _ size: GridSize) throws -> CGImage {
        let key = "\(scene) \(size)"
        if let cached = stills[key] { return cached }
        let image = try canvasFrame(scene: scene, size: size)
        stills[key] = image
        return image
    }
    for screen in screens {
        let url = output.appendingPathComponent("\(screen.rawValue).png")
        switch screen {
        case .loading:
            try write(LoadingView(progress: 0.6), size: boardWindow, to: url)
        case .welcome:
            try write(WelcomeView {}, size: boardWindow, to: url)
        case .newCanvas:
            try write(newCanvas(NewCanvasForm(materialID: "water")), size: boardWindow, to: url)
        case .newCanvasSurface:
            try write(newCanvas(NewCanvasForm(materialID: "watercolour-paper")), size: boardWindow, to: url)
        case .newCanvasMarbling:
            var form = NewCanvasForm(materialID: "marbling")
            form.choose(preset: "square")
            try write(newCanvas(form), size: boardWindow, to: url)
        case .newCanvasInvalid:
            // The board's example: a portrait size typed past the limits, at 300 dpi.
            var form = NewCanvasForm(materialID: "water")
            form.set(.width, "6000")
            form.set(.height, "24000")
            form.set(.resolution, "300")
            try write(newCanvas(form), size: boardWindow, to: url)
        case .studioMaterial:
            try write(studio44(canvas: still("strokes", CanvasSize.landscape), size: CanvasSize.landscape,
                               material: "watercolour-paper", panel: .material), size: boardWindow, to: url)
        case .studioMaterialConfirm:
            try write(studio44(canvas: still("strokes", CanvasSize.landscape), size: CanvasSize.landscape,
                               material: "watercolour-paper", panel: .material, confirmFor: MaterialAvailability.isAvailable("silk") ? "silk" : "rice-paper"), size: boardWindow, to: url)
        case .studioPortrait:
            try write(studio44(canvas: still("strokes", CanvasSize.portrait), size: CanvasSize.portrait,
                               material: "watercolour-paper", panel: .none), size: boardWindow, to: url)
        case .studioSquare:
            try write(studio44(canvas: still("strokes", CanvasSize.square), size: CanvasSize.square,
                               material: "watercolour-paper", panel: .none), size: boardWindow, to: url)
        }
    }
}
