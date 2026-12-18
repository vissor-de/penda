// Step 4.7: the Gallery (made of real artworks: engine scenes saved as .penda packages with their
// thumbnails), its menu, rename and delete; the Studio paused and zoomed; the menu bar's menus.

import AppKit
import Foundation
import PendaEngine
import PendaScenes
import PendaStudio
import PendaUI
import SwiftUI

private typealias T = PendaTokens

/// The artworks the Gallery board shows: name, material (its preview scene) and canvas size.
let galleryArtworks: [(name: String, material: String, size: GridSize, daysAgo: Int)] = [
    ("Morning harbour", "water", CanvasSize.landscape, 0),
    ("Quiet valley", "watercolour-paper", CanvasSize.landscape, 0),
    ("Feather silk", "silk", CanvasSize.portrait, 1),
    ("Enso", "rice-paper", CanvasSize.square, 3),
    ("Amber fold", "honey", GridSize(width: 3456, height: 2234), 8),
    ("Coastline", "canvas", CanvasSize.landscape, 9),
]

/// More names for the 40-artwork Gallery.
private let manyNames = ["Tide pool", "Ember", "Night garden", "Salt marsh", "Blue hour", "Driftwood", "Lantern", "Moss",
                         "Harbour fog", "Rain study", "Fold no. 2", "Low sun", "Inkwell", "Ripple", "Kelp", "Dusk",
                         "Cloud bank", "Quiet water", "Marble sea", "Copper"]

/// A preview scene moved onto a canvas of `size` (scaled to fit, centred).
private func scene(_ preview: PreviewScenes.Preview, on size: GridSize) -> PendaScenes.Scene {
    let k = min(Float(size.width) / Float(preview.canvas.width), Float(size.height) / Float(preview.canvas.height))
    let offset = SIMD2(Float(size.width) - Float(preview.canvas.width) * k, Float(size.height) - Float(preview.canvas.height) * k) / 2
    func place(_ point: SIMD2<Float>) -> SIMD2<Float> { point * k + offset }
    var scene = preview.scene
    scene.events = scene.events.map { event in
        var event = event
        let point = place(SIMD2(event.x, event.y))
        event.x = point.x
        event.y = point.y
        event.velocityX *= k
        event.velocityY *= k
        return event
    }
    scene.markers = scene.markers.map { marker in
        var marker = marker
        let point = place(SIMD2(marker.x, marker.y))
        marker.x = point.x
        marker.y = point.y
        marker.radius *= k
        return marker
    }
    scene.washes = scene.washes.map { ($0.time, place($0.centre), $0.radius * k, $0.water, $0.ink, $0.pigment) }
    scene.paperDrying = scene.paperDrying.map { item in
        let low = place(SIMD2(item.box.x, item.box.y)), high = place(SIMD2(item.box.z, item.box.w))
        return (item.time, SIMD4(low.x, low.y, high.x, high.y))
    }
    return scene
}

/// Plays a material's preview scene on a canvas of `size` and saves it into `store` as an
/// artwork, as the app does: the state file and a 512 px thumbnail.
@MainActor
func makeArtwork(_ name: String, material: String, size: GridSize, modified: Date,
                         in store: ArtworkStore) throws -> ArtworkRecord {
    guard let preview = PreviewScenes.preview(material) else { throw SnapshotError.render("No preview for \(material).") }
    var definition = MaterialLibrary().material(id: preview.materialID)
    preview.adjust?(&definition)
    let session = try OffscreenSession(definition: definition, canvas: size)
    try SceneMeasures.play(scene(preview, on: size), on: session, times: [preview.time]) { _, _ in }
    // Saved between gestures, as the app does: a scene still holding a contact plays on.
    var state: ArtworkSnapshot?
    for _ in 0..<60 where state == nil {
        do {
            state = try session.captureArtwork()
        } catch ArtworkStateError.busy {
            try session.run(until: session.time + 0.5)
        }
    }
    guard let state else { throw ArtworkStateError.busy }
    let thumbnail = try session.thumbnailPNG()
    let info = ArtworkInfo(name: name, materialID: material, canvas: size,
                           pigments: PaletteRules.pigments(of: PigmentLibrary.defaultPalette(for: material)),
                           material: definition.params, tool: "dropper", inkSlot: 0, brush: session.brush,
                           options: session.options, created: modified, modified: modified)
    return try store.write(info, state: state.data(), thumbnail: thumbnail)
}

@MainActor
func gallerySpec(_ store: ArtworkStore, now: Date) -> GallerySpec {
    var spec = GallerySpec(items: store.artworks.map { record in
        GallerySpec.Item(id: record.id.uuidString, name: record.info.name,
                         detail: "\(MaterialCatalog.name(record.info.materialID)), \(ArtworkDates.relative(record.info.modified, now: now))",
                         picture: store.thumbnail(of: record.id))
    })
    spec.scrolls = false
    return spec
}

/// The canvas picture drawn where the zoomed studio puts it (the canvas view covers the window).
struct ZoomedPicture: View {
    let picture: CGImage
    @Environment(\.canvasShownRect) private var shown

    var body: some View {
        if let shown {
            Color.clear
                .overlay(alignment: .topLeading) {
                    Image(decorative: picture, scale: 1).resizable().interpolation(.high)
                        .frame(width: shown.width, height: shown.height)
                        .offset(x: shown.minX, y: shown.minY)
                }
                .clipped()
        } else {
            Image(decorative: picture, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        }
    }
}

@MainActor
private func studio47(picture: CGImage, zoomPercent: CGFloat?, paused: Bool, navigator: CGImage?) -> some View {
    let definition = MaterialLibrary().material(id: "water")
    let size = CanvasSize.landscape
    var settings = ToolSettings(material: definition.params, canvasShortSide: Float(size.shortSide))
    settings.select(.dropper)
    var state = StudioState(title: boardTitle, materialName: "Water", canvasPixels: CGSize(width: size.width, height: size.height),
                            dock: ToolCatalog.dock(for: definition.params), activeTool: ToolCatalog.activeEntry(settings).rawValue,
                            colour: PaintColour.defaultColour(for: "water").hex, canUndo: true)
    state.isPaused = paused
    state.navigator = navigator
    if let zoomPercent {
        let window = T.Layout.boardWindow
        let fit = StudioGeometry.canvasRect(window: window, canvasPixels: state.canvasPixels)
        let fitPercent = CanvasZoom.fitPercent(fit: fit, canvasPixels: state.canvasPixels, displayScale: scale)
        var zoom = CanvasZoom(zoom: CanvasZoom.zoom(forPercent: zoomPercent, fitPercent: fitPercent))
        // StudioZoomIn looks into the ink: the strokes' darkest part (71%, 54% of the canvas) in
        // the middle of the window.
        let shown = zoom.rect(fit: fit)
        zoom.pan(by: CGSize(width: -(0.71 - 0.5) * shown.width, height: -(0.54 - 0.5) * shown.height), fit: fit, window: window)
        state.zoom = zoom
    }
    return StudioLayout(state: state, canvas: { ZoomedPicture(picture: picture) })
}

/// A menu of the bar drawn as the menu boards draw it: the bar's titles along the top, the menu
/// open under its title.
@MainActor
private func menuSheet(_ menu: MenuBarSpec.Menu) -> some View {
    let titles = MenuBarSpec.titles
    let index = titles.firstIndex(of: menu.title) ?? 0
    return VStack(alignment: .leading, spacing: T.Spacing.s8) {
        HStack(spacing: T.Spacing.s28) {
            ForEach(Array(titles.enumerated()), id: \.offset) { position, title in
                Text(title)
                    .pendaType(position == 0 ? T.Typeface.barTitle : T.Typeface.value)
                    .foregroundStyle(T.Neutral.text.color)
                    .padding(.horizontal, T.Spacing.s12)
                    .padding(.vertical, T.Spacing.s8)
                    .background(position == index ? T.Menu.selection.color : Color.clear,
                                in: RoundedRectangle(cornerRadius: T.Menu.rowRadius, style: .continuous))
            }
        }
        .padding(.horizontal, T.Spacing.s20)
        .padding(.vertical, T.Spacing.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(T.Neutral.raised.color)
        let shape = RoundedRectangle(cornerRadius: T.Menu.radius, style: .continuous)
        VStack(spacing: 0) {
            ForEach(Array(menu.shown.enumerated()), id: \.offset) { _, entry in
                switch entry {
                case let .item(item):
                    MenuSheetRow(title: item.title, shortcut: item.shortcut?.display ?? "")
                case .separator:
                    T.Menu.separator.color
                        .frame(height: T.Menu.separatorHeight)
                        .padding(.vertical, T.Menu.separatorMargin.vertical)
                        .padding(.horizontal, T.Menu.separatorMargin.horizontal)
                }
            }
        }
        .padding(T.Menu.padding)
        .frame(width: T.Menu.width)
        .background {
            shape.fill(T.Menu.fill.color)
                .overlay(shape.strokeBorder(T.Menu.stroke.color, lineWidth: T.Menu.strokeWidth))
        }
        .padding(.leading, T.Spacing.s20 + CGFloat(index) * T.Spacing.s96)
        Spacer(minLength: 0)
    }
    .padding(.bottom, T.Spacing.s40)
    .background(T.Neutral.base.color)
}

@MainActor
func render47(to output: URL) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("penda-snapshot-artworks-\(getpid())")
    try? FileManager.default.removeItem(at: folder)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = ArtworkStore(directory: folder.appendingPathComponent("gallery"))
    let window = T.Layout.boardWindow
    let now = Date()
    func ago(_ days: Int) -> Date { Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now }

    // The Gallery board's six, newest first.
    var records: [String: ArtworkRecord] = [:]
    for (offset, artwork) in galleryArtworks.enumerated() {
        let record = try makeArtwork(artwork.name, material: artwork.material, size: artwork.size,
                                     modified: ago(artwork.daysAgo).addingTimeInterval(-Double(offset) * 60), in: store)
        records[artwork.name] = record
        print("ARTWORK \(artwork.name) · \(artwork.material) · \(artwork.size) · \(store.size(of: record.id)) bytes")
    }

    // A typical artwork per material on the landscape canvas: its file size.
    let sizes = ArtworkStore(directory: folder.appendingPathComponent("sizes"))
    for material in PreviewScenes.ids where material != "welcome" {
        let record = try makeArtwork(MaterialCatalog.name(material), material: material, size: CanvasSize.landscape, modified: now,
                                     in: sizes)
        let state = (try? FileManager.default.attributesOfItem(atPath: record.stateURL.path)[.size] as? Int) ?? 0
        let thumbnail = (try? FileManager.default.attributesOfItem(atPath: record.thumbnailURL.path)[.size] as? Int) ?? 0
        print("FILESIZE \(material): \(sizes.size(of: record.id)) bytes (state \(state), thumbnail \(thumbnail))")
    }

    try write(WelcomeView {}, size: window, to: output.appendingPathComponent("gallery-empty.png"))
    try write(GalleryView(spec: GallerySpec(items: [])), size: window, to: output.appendingPathComponent("gallery-empty-state.png"))
    let gallery = gallerySpec(store, now: now)
    try write(GalleryView(spec: gallery), size: window, to: output.appendingPathComponent("gallery.png"))

    let valley = records["Quiet valley"]?.id.uuidString ?? ""
    var menu = gallery
    // Where GalleryMenu opens it: 608 × 332 px into the second tile.
    menu.menuShown = (valley, CGPoint(x: T.points(608), y: T.points(332)))
    try write(GalleryView(spec: menu), size: window, to: output.appendingPathComponent("gallery-menu.png"))

    var rename = gallery
    rename.selected = valley
    rename.renaming = (valley, "Quiet valley")
    try write(GalleryView(spec: rename), size: window, to: output.appendingPathComponent("gallery-rename.png"))

    var delete = gallery
    delete.selected = valley
    delete.confirm = ConfirmSpec(title: "Delete Quiet valley?", message: "The artwork moves to the Trash. You can put it back from there.",
                                 action: "Delete", picture: records["Quiet valley"].flatMap { store.thumbnail(of: $0.id) },
                                 isDestructive: true, cancel: {}, confirm: {})
    try write(GalleryView(spec: delete), size: window, to: output.appendingPathComponent("gallery-delete.png"))

    // Forty: the six and the other materials' artworks, duplicated and named.
    let many = ArtworkStore(directory: folder.appendingPathComponent("many"))
    var sources = store.artworks.map(\.url) + sizes.artworks.map(\.url)
    sources = Array(sources.prefix(17))
    for index in 0..<40 {
        let source = sources[index % sources.count]
        var record = try many.open(fileAt: source, now: ago(index / 3))
        let name = index < 6 ? galleryArtworks[index].name : manyNames[(index - 6) % manyNames.count]
            + (index - 6 >= manyNames.count ? " II" : "")
        record = try many.rename(record.id, to: name)
        var info = record.info
        info.modified = ago(index / 3).addingTimeInterval(-Double(index) * 60)
        try many.write(info, state: Data(contentsOf: record.stateURL), thumbnail: nil)
    }
    try write(GalleryView(spec: gallerySpec(many, now: now)), size: window, to: output.appendingPathComponent("gallery-many.png"))
    // The whole grid, every row (the window shows the first two and scrolls).
    let rows = (40 + T.Gallery.columns - 1) / T.Gallery.columns
    let tileWidth = (window.width - 2 * T.Gallery.sideMargin - CGFloat(T.Gallery.columns - 1) * T.Gallery.columnGap)
        / CGFloat(T.Gallery.columns)
    let rowHeight = tileWidth / T.Gallery.tileAspect + T.Gallery.captionGap + T.Typeface.tileName.lineHeight + T.Gallery.rowGap
    let tall = CGSize(width: window.width, height: T.Gallery.gridTop + CGFloat(rows) * rowHeight + T.Gallery.sideMargin)
    try write(GalleryView(spec: gallerySpec(many, now: now)), size: tall, to: output.appendingPathComponent("gallery-many-all.png"))

    // The Studio: Morning harbour paused, then at 400% and at 25%.
    guard let harbour = records["Morning harbour"] else { throw SnapshotError.render("No harbour.") }
    let picture = try canvasFrame(scene: "strokes", material: "water")
    let thumbnail = store.thumbnail(of: harbour.id)
    try write(studio47(picture: picture, zoomPercent: nil, paused: true, navigator: nil), size: window,
              to: output.appendingPathComponent("studio-paused.png"))
    try write(studio47(picture: picture, zoomPercent: 400, paused: false, navigator: thumbnail ?? picture), size: window,
              to: output.appendingPathComponent("studio-zoomin.png"))
    try write(studio47(picture: picture, zoomPercent: 25, paused: false, navigator: thumbnail), size: window,
              to: output.appendingPathComponent("studio-zoomout.png"))

    // The menus, as sheets (menus do not render offscreen).
    let names = ["Penda": "menu-penda", "File": "menu-file", "Edit": "menu-edit", "View": "menu-view", "Create": "menu-create"]
    for menu in MenuBarSpec.menus {
        try write(menuSheet(menu), size: CGSize(width: T.points(1800), height: T.points(1500)),
                  to: output.appendingPathComponent("\(names[menu.title] ?? menu.title).png"))
    }
}
