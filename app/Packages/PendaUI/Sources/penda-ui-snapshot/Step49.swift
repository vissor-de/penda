// Step 4.9: Settings (each section), About, the slow-Mac notice, the first-run guide's steps and
// its end, full screen at rest and with the pointer near the bottom edge.

import AppKit
import Foundation
import PendaEngine
import PendaStudio
import PendaUI
import SwiftUI

private typealias T = PendaTokens

/// The studio on Morning harbour (Water), with `tool` in the hand.
@MainActor
func studio49(picture: CGImage, title: String = boardTitle, tool: Tool = .dropper,
                      _ configure: (inout StudioState) -> Void = { _ in }) -> some View {
    let definition = MaterialLibrary().material(id: "water")
    let size = CanvasSize.landscape
    var settings = ToolSettings(material: definition.params, canvasShortSide: Float(size.shortSide))
    settings.select(tool)
    var state = StudioState(title: title, materialName: "Water", canvasPixels: CGSize(width: size.width, height: size.height),
                            dock: ToolCatalog.dock(for: definition.params), activeTool: ToolCatalog.activeEntry(settings).rawValue,
                            colour: PaintColour.defaultColour(for: "water").hex, canUndo: true,
                            allTools: ToolCatalog.allTools(for: definition.params, materialName: "Water"))
    configure(&state)
    return StudioLayout(state: state, canvas: { ZoomedPicture(picture: picture) })
}

/// A dialog over a screen, the screen blurred under it, as the app shows Settings and About.
@MainActor
func over<Screen: View, Dialog: View>(_ screen: Screen, _ dialog: Dialog) -> some View {
    ZStack {
        screen.blur(radius: T.Stroke.scrimBlur)
        dialog
    }
    .environment(\.menusAsLabels, true)
}

/// A fresh water canvas (Guide board: a new canvas, nothing dropped yet).
func blankWater() throws -> CGImage {
    let width = 1920, height = 1080
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        throw SnapshotError.render("No context for the blank canvas.")
    }
    let top = CGColor(srgbRed: 0xFC / 255, green: 0xFB / 255, blue: 0xF9 / 255, alpha: 1)
    let bottom = CGColor(srgbRed: 0xEF / 255, green: 0xEE / 255, blue: 0xEA / 255, alpha: 1)
    guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray,
                                    locations: [0, 1]) else { throw SnapshotError.render("No gradient.") }
    context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: .zero, options: [])
    guard let image = context.makeImage() else { throw SnapshotError.render("No blank canvas.") }
    return image
}

@MainActor
func render49(to output: URL) throws {
    let window = T.Layout.boardWindow
    let picture = try canvasFrame(scene: "strokes", material: "water")

    // Settings, each section, over the studio.
    final class Box { var settings = AppSettings() }
    let box = Box()
    for tab in SettingsTab.allCases {
        let rows = SettingsSpecs.rows(tab, settings: box.settings, tier: .balanced, exportFolder: "Pictures › Penda",
                                      systemReducesMotion: false, actions: SettingsSpecs.Actions())
        try write(over(studio49(picture: picture), SettingsDialog(spec: SettingsSpec(tab: tab, rows: rows))), size: window,
                  to: output.appendingPathComponent("settings-\(tab.rawValue).png"))
    }

    // About over the Gallery.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("penda-snapshot-about-\(getpid())")
    try? FileManager.default.removeItem(at: folder)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = ArtworkStore(directory: folder)
    let now = Date()
    for (offset, artwork) in galleryArtworks.enumerated() {
        let modified = (Calendar.current.date(byAdding: .day, value: -artwork.daysAgo, to: now) ?? now).addingTimeInterval(-Double(offset) * 60)
        _ = try makeArtwork(artwork.name, material: artwork.material, size: artwork.size, modified: modified, in: store)
    }
    let about = AboutSpec(version: AboutSpec.version(short: "1.0", build: "1"), lines: SettingsSpecs.aboutLines,
                          links: [("penda.pro", {}), ("Font licence", {})])
    try write(over(GalleryView(spec: gallerySpec(store, now: now)), AboutDialog(spec: about)), size: window,
              to: output.appendingPathComponent("about.png"))

    // The slow-Mac notice.
    try write(studio49(picture: picture) {
        $0.notice = NoticeSpec(icon: .quality, text: "Quality lowered to keep it smooth", action: .init("Settings") {})
    }, size: window, to: output.appendingPathComponent("slowmac.png"))

    // The guide: its four steps on Water, then done.
    var guide = GuideFlow(dropperWorks: true, fingerWorks: true)
    func spec() -> GuideSpec { SettingsSpecs.guide(guide, skip: {}, start: {}) }
    try write(studio49(picture: try blankWater(), title: "Untitled", tool: .dropper) { $0.guide = spec() }, size: window,
              to: output.appendingPathComponent("guide-1.png"))
    guide.gestureEnded(tool: .dropper)
    try write(studio49(picture: picture, tool: .finger) { $0.guide = spec() }, size: window,
              to: output.appendingPathComponent("guide-2.png"))
    guide.gestureEnded(tool: .finger)
    try write(studio49(picture: picture, tool: .dropper) { $0.guide = spec() }, size: window,
              to: output.appendingPathComponent("guide-3.png"))
    guide.inkChanged()
    try write(studio49(picture: picture, tool: .dropper) {
        $0.guide = spec()
        $0.isSlowMotion = true
    }, size: window, to: output.appendingPathComponent("guide-4.png"))
    guide.slowMotionChanged(isOn: true)
    try write(studio49(picture: picture, tool: .dropper) { $0.guide = spec() }, size: window,
              to: output.appendingPathComponent("guide-done.png"))

    // Full screen: at rest, and with the pointer near the bottom edge.
    try write(studio49(picture: picture) {
        $0.fullScreen = .rest
        $0.hands.left = .seen
        $0.hands.right = .seen
    }, size: window, to: output.appendingPathComponent("fullscreen.png"))
    try write(studio49(picture: picture) {
        $0.fullScreen = .bottom
        $0.hands.left = .seen
        $0.hands.right = .seen
    }, size: window, to: output.appendingPathComponent("fullscreen-near.png"))
}
