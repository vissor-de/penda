// Step 4.6: the physics panel on each material (Material tab), the Light tab on paper, the Inks tab
// on water, the All presets sheet and the Save preset dialog.

import AppKit
import Foundation
import PendaEngine
import PendaStudio
import PendaUI
import SwiftUI

enum Screen46: Hashable {
    case material(String)
    case light
    case inks
    case presets
    case save

    static let materials = ["water", "honey", "milk-in-tea", "oil-on-water", "marbling", "suminagashi",
                            "watercolour-paper", "rice-paper", "silk", "canvas", "linen"]
    static var all: [Screen46] { materials.map { .material($0) } + [.light, .inks, .presets, .save] }

    var file: String {
        switch self {
        case let .material(id): "studio-physics-\(id)"
        case .light: "studio-physics-light"
        case .inks: "studio-physics-inks"
        case .presets: "studio-physics-presets"
        case .save: "studio-physics-save"
        }
    }
}

/// The Studio on `material` (its still as the canvas) with the physics panel on `tab`, and the
/// sheet or dialog when asked.
@MainActor
func studio46(material: String, tab: PhysicsSpec.Tab, presets: AllPresetsSpec? = nil,
              save: PhysicsSaveSpec? = nil) -> some View {
    let definition = MaterialLibrary().material(id: material)
    let size = CanvasSize.landscape
    var settings = ToolSettings(material: definition.params, canvasShortSide: Float(size.shortSide))
    settings.select(.dropper)
    let pigments = PaletteRules.pigments(of: PigmentLibrary.defaultPalette(for: material))
    let slots = InkSpecs.slots(materialID: material, current: pigments, inUse: [])
    let weight: (value: Float, bundled: Float)? = ToolSettings.hasInkWeight(definition.params)
        ? PigmentLibrary.inks(PigmentLibrary.defaultPalette(for: material)).first.map { ($0.weight, $0.weight) } : nil
    // The Water board's selected preset (Ink bloom) on water; elsewhere the bundled values.
    var params = definition.params
    if material == "water", let bloom = PhysicsCatalog.panel(for: material).presets.first(where: { $0.id == "bloom" }) {
        params = PhysicsParameters.applying(PhysicsCatalog.values(of: bloom, materialID: material), to: params,
                                            bundled: definition.params)
    }
    let physics = PhysicsSpecs.spec(materialID: material, materialName: MaterialCatalog.name(material), material: params,
                                    tab: tab, slots: slots, selectedSlot: 0, inkWeight: weight,
                                    ink: PigmentLibrary.pigment(pigments[0], for: material)?.ink,
                                    actions: PhysicsSpecs.Actions())
    let state = StudioState(title: boardTitle, materialName: MaterialCatalog.name(material),
                            canvasPixels: CGSize(width: size.width, height: size.height),
                            dock: ToolCatalog.dock(for: definition.params), activeTool: ToolCatalog.activeEntry(settings).rawValue,
                            colour: PaintColour.defaultColour(for: material).hex, canUndo: true, panel: .physics, physics: physics,
                            physicsSave: save, allPresets: presets)
    return StudioLayout(state: state, canvas: {
        PreviewTile(id: material).aspectRatio(CGSize(width: size.width, height: size.height), contentMode: .fit)
    })
}

@MainActor
func render46(_ screens: [Screen46], to output: URL) throws {
    // A store of its own, so the snapshots never read or write the real one.
    let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent("penda-snapshot-physics-\(getpid()).json")
    try? FileManager.default.removeItem(at: storeURL)
    defer { try? FileManager.default.removeItem(at: storeURL) }
    let store = PhysicsPresetStore(url: storeURL)
    try store.save(name: "Evening harbour", materialID: "water", values: ["vorticity": 4], pigments: nil, inkWeights: nil,
                   includesLight: true)
    try store.save(name: "Slow amber", materialID: "honey", values: ["viscosity": 90], pigments: nil, inkWeights: nil,
                   includesLight: false)
    try store.save(name: "Blue hour wash", materialID: "watercolour-paper", values: ["paper.dabWater": 14], pigments: nil,
                   inkWeights: nil, includesLight: true)
    let library = MaterialLibrary()

    for screen in screens {
        let url = output.appendingPathComponent("\(screen.file).png")
        switch screen {
        case let .material(id):
            try write(studio46(material: id, tab: .material), size: boardWindow, to: url)
        case .light:
            try write(studio46(material: "watercolour-paper", tab: .light), size: boardWindow, to: url)
        case .inks:
            try write(studio46(material: "water", tab: .inks), size: boardWindow, to: url)
        case .presets:
            let water = library.material(id: "water").params
            let bloom = PhysicsCatalog.panel(for: "water").presets.first { $0.id == "bloom" }!
            let current = PhysicsParameters.applying(PhysicsCatalog.values(of: bloom, materialID: "water"), to: water, bundled: water)
            let sheet = PhysicsSpecs.allPresets(store: store, materialID: "water", material: current, selectedUser: nil,
                                                actions: AllPresetsSpec.Actions())
            try write(studio46(material: "water", tab: .material, presets: sheet), size: boardWindow, to: url)
        case .save:
            try write(studio46(material: "water", tab: .material, save: PhysicsSaveSpec(name: "Evening harbour")),
                      size: boardWindow, to: url)
        }
        print("Wrote \(url.path)")
    }
}
