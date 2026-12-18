// Step C6: the Colour sheet (Field, Pigments, Saved) over the Studio, the oil status line, and the
// dock with its one colour swatch.

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PendaEngine
import PendaStudio
import PendaUI
import SwiftUI
import UniformTypeIdentifiers

/// A store of its own in a temporary folder, so snapshots never read or write the real one.
@MainActor
private let snapshotColours: ColourStore = {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("penda-snapshot-colours-\(getpid()).json")
    try? FileManager.default.removeItem(at: url)
    return ColourStore(url: url)
}()

/// The sheet for `hex` on `material`, on `tab`.
@MainActor
func colourSheetC6(material: String, hex: UInt32, tab: ColourSheetSpec.Tab = .field,
                   status: PaintColourStatus = .exact, menuOnFirst: Bool = false) -> ColourSheetSpec {
    let colour = PaintColour(hex: hex, materialID: material)
    var view = ColourSpecs.View()
    view.tab = tab
    // The "…" popover open on the first listed (newest) collection.
    if menuOnFirst { view.collectionMenu = snapshotColours.shelf(for: material).collections.last?.id }
    view.hue = ColourMaths.hsv(hex).hue
    return ColourSpecs.spec(colour: colour, status: status, material: MaterialLibrary().material(id: material).params,
                            materialName: MaterialCatalog.name(material), view: view, store: snapshotColours,
                            actions: ColourSheetSpec.Actions())
}

/// Step C6-fix: the same sheets sized to their tabs, plus six collections on paper (four and
/// "Show all 6"); no dock crop.
@MainActor
func renderC6(to output: URL, fix: Bool = false, fix2: Bool = false) throws {
    defer { try? FileManager.default.removeItem(at: snapshotColours.url) }
    let window = PendaTokens.Layout.boardWindow
    func file(_ name: String) -> URL { output.appendingPathComponent("\(name).png") }

    // Recent colours on paper and water, as eleven marks would leave them; saved colours and two
    // collections of the person's own on water beside the seeded one.
    for hex: UInt32 in [0xD9A441, 0x7A2E4A, 0x4A5A86, 0xE9DCC4, 0xB85C38, 0x3D6B57, 0x6B4B3A, 0x1F2430, 0xC58B3C, 0x9B2F3A, 0x2F4C9A] {
        snapshotColours.recordUse(PaintColour(hex: hex, materialID: "watercolour-paper"))
        snapshotColours.recordUse(PaintColour(hex: hex, materialID: "water"))
    }
    for hex: UInt32 in [0x5B2A86, 0x7A3B1E, 0xD98A2B, 0x2B7DB8, 0xC0315E, 0x3D8F86, 0xE8B62A, 0x14325E] {
        snapshotColours.save(PaintColour(hex: hex, materialID: "water"))
    }
    let harbour = snapshotColours.createCollection(with: PaintColour(hex: 0x5B2A86, materialID: "water"))
    snapshotColours.rename(harbour.id, to: "Morning harbour", materialID: "water")
    for hex: UInt32 in [0x7A3B1E, 0xD98A2B, 0xF2C46B, 0x3B1F2E] {
        snapshotColours.add(PaintColour(hex: hex, materialID: "water"), to: harbour.id)
    }
    let sea = snapshotColours.createCollection(with: PaintColour(hex: 0x2B7DB8, materialID: "water"))
    snapshotColours.rename(sea.id, to: "Sea glass", materialID: "water")
    for hex: UInt32 in [0x3D8F86, 0x8FC1B5, 0xDCEBE5, 0x14325E] {
        snapshotColours.add(PaintColour(hex: hex, materialID: "water"), to: sea.id)
    }

    let paper = try canvasFrame(scene: "strokes")
    let water = try canvasFrame(scene: "drops", material: "water")
    let ultramarine = PaintColour(hex: 0x3050AA, materialID: "watercolour-paper").basePigment().ink.colorHex

    try write(studio(canvas: paper, panel: .colour, colourSheet: colourSheetC6(material: "watercolour-paper", hex: 0x3050AA)),
              size: window, to: file("field-paper"))
    try write(studio(canvas: paper, panel: .colour,
                     colourSheet: colourSheetC6(material: "watercolour-paper", hex: ultramarine, tab: .pigments)),
              size: window, to: file("pigments-paper"))
    try write(studio(canvas: water, panel: .colour, material: "water",
                     colourSheet: colourSheetC6(material: "water", hex: 0x3050AA, tab: .saved)),
              size: window, to: file("saved-water"))

    if fix2 {
        try addPaperCollections()
        try write(studio(canvas: paper, panel: .colour,
                         colourSheet: colourSheetC6(material: "watercolour-paper", hex: 0x3050AA, tab: .saved)),
                  size: window, to: file("saved-many"))
        try write(studio(canvas: paper, panel: .colour,
                         colourSheet: colourSheetC6(material: "watercolour-paper", hex: 0x3050AA, tab: .saved, menuOnFirst: true)),
                  size: window, to: file("saved-menu-open"))
        // The panel heights as drawn, through the studio's placement.
        let area = StudioGeometry.sheetArea(width: PendaTokens.Colour.width, window: window).size
        for (name, material, tab) in [("Field, paper", "watercolour-paper", ColourSheetSpec.Tab.field),
                                      ("Pigments, paper", "watercolour-paper", .pigments), ("Saved, water", "water", .saved),
                                      ("Saved, paper with 6", "watercolour-paper", .saved)] {
            let spec = colourSheetC6(material: material, hex: 0x3050AA, tab: tab)
            print("\(name): panel \(ColourSheetMetrics.panelHeight(spec, area: area) ?? 0) pt, content \(ColourSheetMetrics.contentHeight(spec) ?? 0) pt, room \(area.height) pt")
        }
        return
    }

    // Oil on water carries the colour itself (step C5d): no status line.
    let oil = PaintColour(hex: 0x3050AA, materialID: "oil-on-water")
    let status = PaintColourStatus.exact
    print("Oil status: \(ColourSpecs.statusLine(status, materialID: "oil-on-water") ?? "none")")
    let oilPicture = try canvasFrame(scene: "oil")
    try write(studio(canvas: oilPicture, panel: .colour, material: "oil-on-water",
                     colourSheet: colourSheetC6(material: "oil-on-water", hex: oil.hex, status: status)),
              size: window, to: file("status-oil"))

    if fix {
        try addPaperCollections()
        try write(studio(canvas: paper, panel: .colour,
                         colourSheet: colourSheetC6(material: "watercolour-paper", hex: 0x3050AA, tab: .saved)),
                  size: window, to: file("saved-many"))
        return
    }

    // The dock alone: the bottom band's middle, round the dock.
    let crop = CGRect(x: window.width / 2 - 480, y: window.height - PendaTokens.Layout.windowMargin - PendaTokens.Layout.barHeight - 12,
                      width: 960, height: PendaTokens.Layout.barHeight + 24)
    try writeCropped(studio(canvas: paper, panel: .none, colourSheet: colourSheetC6(material: "watercolour-paper", hex: 0x3050AA)),
                     size: window, crop: crop, to: file("dock"))
}

/// Five of the person's own collections on paper beside the seeded one: the four newest show.
@MainActor
private func addPaperCollections() throws {
    for (index, hex) in [0x2F4C9A, 0xB85C38, 0x3D6B57, 0xC58B3C, 0x7A2E4A].enumerated() {
        let made = snapshotColours.createCollection(with: PaintColour(hex: UInt32(hex), materialID: "watercolour-paper"))
        snapshotColours.rename(made.id, to: ["Harbour", "Terracotta", "Pine", "Ochre walls", "Plum"][index],
                               materialID: "watercolour-paper")
        for extra: UInt32 in [0xE9DCC4, 0x1F2430, 0xD9A441] {
            snapshotColours.add(PaintColour(hex: extra, materialID: "watercolour-paper"), to: made.id)
        }
    }
}

/// Renders `view` at `size` and writes the part inside `crop` (points).
@MainActor
private func writeCropped<V: View>(_ view: V, size: CGSize, crop: CGRect, to url: URL) throws {
    let content = view
        .frame(width: size.width, height: size.height)
        .environment(\.displayScale, scale)
        .environment(\.colorScheme, .dark)
        .environment(\.windowButtonsAsPicture, true)
    let renderer = ImageRenderer(content: content)
    renderer.scale = scale
    renderer.proposedSize = ProposedViewSize(size)
    let pixels = CGRect(x: crop.minX * scale, y: crop.minY * scale, width: crop.width * scale, height: crop.height * scale)
    guard let image = renderer.cgImage?.cropping(to: pixels) else {
        throw SnapshotError.render("ImageRenderer gave no image for \(url.lastPathComponent).")
    }
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw SnapshotError.render("Cannot write \(url.path).")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw SnapshotError.render("Cannot write \(url.path).") }
    print("\(url.path)  \(image.width) × \(image.height) px")
}
