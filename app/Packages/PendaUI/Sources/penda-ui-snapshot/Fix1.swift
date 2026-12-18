// Fix-1: the window's buttons inside the top-left bar of the Studio, the Gallery and New canvas.

import AppKit
import Foundation
import PendaStudio
import PendaUI
import SwiftUI

@MainActor
func renderFix1(to output: URL) throws {
    let window = PendaTokens.Layout.boardWindow
    func file(_ name: String) -> URL { output.appendingPathComponent("\(name).png") }

    try write(studio49(picture: try canvasFrame(scene: "strokes", material: "water")) { _ in }, size: window, to: file("studio"))
    try renderGallery(to: file("gallery"))
    try write(newCanvas(NewCanvasForm(materialID: "watercolour-paper")), size: window, to: file("newcanvas"))
}

/// The Gallery board's six artworks in the Gallery (fix-1; step C1: the divider after the window's
/// buttons).
@MainActor
func renderGallery(to url: URL) throws {
    let window = PendaTokens.Layout.boardWindow
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("penda-snapshot-gallery-\(getpid())")
    try? FileManager.default.removeItem(at: folder)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = ArtworkStore(directory: folder.appendingPathComponent("gallery"))
    let now = Date()
    for (offset, artwork) in galleryArtworks.enumerated() {
        let modified = (Calendar.current.date(byAdding: .day, value: -artwork.daysAgo, to: now) ?? now)
            .addingTimeInterval(-Double(offset) * 60)
        _ = try makeArtwork(artwork.name, material: artwork.material, size: artwork.size, modified: modified, in: store)
    }
    try write(GalleryView(spec: gallerySpec(store, now: now)), size: window, to: url)
}
