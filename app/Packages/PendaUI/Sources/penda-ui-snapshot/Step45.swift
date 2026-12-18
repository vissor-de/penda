// Step 4.5: Welcome and New canvas again, the material picker with the new stills, and a contact
// sheet of the material stills. (The Inks panel and Palettes list it drew went in step C6.)

import AppKit
import Foundation
import ImageIO
import PendaEngine
import PendaStudio
import PendaUI
import SwiftUI

enum StartScreen45: String, CaseIterable {
    case welcome
    case newCanvas = "newcanvas"
    case newCanvasSurface = "newcanvas-surface"
    case newCanvasMarbling = "newcanvas-marbling"
    case newCanvasMinimum = "newcanvas-min"
    case studioMaterial = "studio-material"
    case previews = "previews-contact"
}

/// The Studio on `material` with `panel` open.
@MainActor
func studio45(canvas: CGImage, material: String, panel: StudioPanel) -> some View {
    let definition = MaterialLibrary().material(id: material)
    let size = CanvasSize.landscape
    var settings = ToolSettings(material: definition.params, canvasShortSide: Float(size.shortSide))
    settings.select(.dropper)
    let name = MaterialCatalog.name(material)
    let state = StudioState(title: boardTitle, materialName: name, canvasPixels: CGSize(width: size.width, height: size.height),
                            dock: ToolCatalog.dock(for: definition.params), activeTool: ToolCatalog.activeEntry(settings).rawValue,
                            colour: PaintColour.defaultColour(for: material).hex, panel: panel,
                            toolPanel: ToolPanels.panel(for: settings, defaults: definition.params) { _ in },
                            materialPicker: MaterialPickerSpec(columns: StartSpecs.pickerColumns, selected: material) { _ in })
    let image = Image(decorative: canvas, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
    return StudioLayout(state: state, canvas: { image })
}

/// The material stills side by side, each card's name under it: liquids, then surfaces, then
/// the bath, four to a row.
struct PreviewContactSheet: View {
    var body: some View {
        let entries = MaterialCatalog.available
        let columns = Array(repeating: GridItem(.fixed(440), spacing: 32), count: 4)
        LazyVGrid(columns: columns, alignment: .leading, spacing: 40) {
            ForEach(entries, id: \.id) { entry in
                VStack(alignment: .leading, spacing: 12) {
                    PreviewTile(id: entry.id)
                        .frame(width: 440, height: 248)
                        .clipShape(RoundedRectangle(cornerRadius: PendaTokens.Radius.inner, style: .continuous))
                    Text(entry.name)
                        .pendaType(PendaTokens.Typeface.item)
                        .foregroundStyle(PendaTokens.Neutral.text.color)
                }
            }
        }
        .padding(64)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PendaTokens.Neutral.base.color)
    }
}

/// A still, filling its frame.
struct PreviewTile: View {
    let id: String
    var body: some View {
        Rectangle().fill(PendaTokens.Neutral.surface.color).overlay {
            if let image = MaterialPreview.image(id) {
                image.resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            }
        }
        .clipped()
    }
}

@MainActor
func render45(_ screens: [StartScreen45], to output: URL) throws {
    var stills: [String: CGImage] = [:]
    func still(_ scene: String, _ material: String? = nil) throws -> CGImage {
        let key = "\(scene) \(material ?? "")"
        if let cached = stills[key] { return cached }
        let image = try canvasFrame(scene: scene, material: material)
        stills[key] = image
        return image
    }
    for screen in screens {
        let url = output.appendingPathComponent("\(screen.rawValue).png")
        switch screen {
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
        case .newCanvasMinimum:
            try write(newCanvas(NewCanvasForm(materialID: "watercolour-paper")),
                      size: StudioMetrics.minimumWindowSize(title: boardTitle), to: url)
        case .studioMaterial:
            try write(studio45(canvas: still("strokes"), material: "watercolour-paper", panel: .material),
                      size: boardWindow, to: url)
        case .previews:
            try write(PreviewContactSheet(), size: CGSize(width: 2016, height: 1120), to: url)
        }
    }
}
