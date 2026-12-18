import Foundation
import PendaStudio
import PendaUI
import SwiftUI

/// Step M0: every snapshot that shows a list of materials, with silk hidden (MaterialAvailability):
/// Welcome, New canvas on Surfaces, the Studio's material picker and its confirm, the material
/// stills' contact sheet, All presets, and Settings' Canvas section.
@MainActor
func renderM0(to output: URL) throws {
    try render45([.welcome, .newCanvasSurface, .studioMaterial, .previews], to: output)
    try render44([.studioMaterialConfirm], to: output)
    try render46([.presets], to: output)
    let picture = try canvasFrame(scene: "strokes", material: "water")
    let rows = SettingsSpecs.rows(.canvas, settings: AppSettings(), tier: .balanced, exportFolder: "Pictures › Penda",
                                  systemReducesMotion: false, actions: SettingsSpecs.Actions())
    let url = output.appendingPathComponent("settings-canvas.png")
    try write(over(studio49(picture: picture), SettingsDialog(spec: SettingsSpec(tab: .canvas, rows: rows))),
              size: PendaTokens.Layout.boardWindow, to: url)
    print("Wrote \(url.path)")
}
