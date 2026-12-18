import CoreGraphics
import Foundation
import PendaEngine
@testable import PendaStudio
@testable import PendaUI
import Testing

/// Step 4.7: the artwork store, autosave, the menu bar and zoom.
@Suite("Gallery and artworks", .serialized)
@MainActor
struct GalleryTests {
    /// A store in a folder of its own, never the real one.
    static func store() throws -> ArtworkStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("penda-artworks-\(UUID().uuidString)")
        return ArtworkStore(directory: directory)
    }

    static func info(_ name: String, material: String = "water", modified: Date = Date()) -> ArtworkInfo {
        let definition = MaterialLibrary().material(id: material)
        return ArtworkInfo(name: name, materialID: material, canvas: CanvasSize.landscape,
                           pigments: PaletteRules.pigments(of: PigmentLibrary.defaultPalette(for: material)),
                           material: definition.params, tool: "dropper", inkSlot: 0,
                           brush: .defaults(for: .round), options: ToolOptions(), modified: modified)
    }

    @Test func writeReadRenameAndReopenTheFolder() throws {
        let store = try Self.store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let older = try store.write(Self.info("Morning harbour", modified: Date(timeIntervalSinceNow: -3600)),
                                    state: Data([1, 2, 3]), thumbnail: Data([9]))
        let newer = try store.write(Self.info("Quiet valley", material: "watercolour-paper"), state: Data([4]), thumbnail: nil)
        #expect(store.artworks.map(\.info.name) == ["Quiet valley", "Morning harbour"], "newest change first")
        #expect(older.url.pathExtension == "penda")
        #expect(older.url.lastPathComponent == "\(older.id.uuidString).penda")
        try store.rename(older.id, to: "  Harbour at dawn ")
        #expect(throws: ArtworkStoreError.emptyName) { try store.rename(newer.id, to: "  ") }
        let reopened = ArtworkStore(directory: store.directory)
        #expect(reopened.artworks.count == 2)
        #expect(reopened.record(older.id)?.info.name == "Harbour at dawn")
        #expect(reopened.record(older.id)?.info == store.record(older.id)?.info, "everything round-trips")
        #expect(try Data(contentsOf: older.stateURL) == Data([1, 2, 3]))
        // A second write replaces the package whole, keeping the thumbnail when none is given.
        var changed = try #require(store.record(older.id)).info
        changed.modified = Date()
        try store.write(changed, state: Data([7]), thumbnail: nil)
        #expect(try Data(contentsOf: older.stateURL) == Data([7]))
        #expect(try Data(contentsOf: older.thumbnailURL) == Data([9]))
        #expect(store.artworks.first?.id == older.id, "the change moves it first")
        #expect(store.artworks.count == 2)
    }

    @Test func untitledNames() {
        #expect(ArtworkStore.nextUntitledName(after: []) == "Untitled 1")
        #expect(ArtworkStore.nextUntitledName(after: ["Untitled 1", "Enso", "Untitled 4"]) == "Untitled 5")
        #expect(ArtworkStore.nextUntitledName(after: ["Untitled", "Untitled x"]) == "Untitled 1")
    }

    /// Duplicate is independent: changing the copy leaves the original.
    @Test func duplicateIsIndependent() throws {
        let store = try Self.store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let original = try store.write(Self.info("Enso", material: "rice-paper"), state: Data([1, 1, 1]), thumbnail: Data([2]))
        let copy = try store.duplicate(original.id)
        #expect(copy.id != original.id)
        #expect(copy.info.name == "Enso copy")
        #expect(copy.url != original.url)
        #expect(try Data(contentsOf: copy.stateURL) == Data([1, 1, 1]))
        var changed = copy.info
        changed.name = "Enso again"
        try store.write(changed, state: Data([5]), thumbnail: nil)
        #expect(try Data(contentsOf: original.stateURL) == Data([1, 1, 1]), "the original's state is its own")
        #expect(store.record(original.id)?.info.name == "Enso")
        try store.delete(copy.id)
        #expect(FileManager.default.fileExists(atPath: original.url.path))
    }

    /// Delete moves the package to the Trash, where it can be put back from.
    @Test func deleteGoesToTheTrash() throws {
        let store = try Self.store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let record = try store.write(Self.info("Amber fold", material: "honey"), state: Data([3]), thumbnail: nil)
        let trashed = try #require(try store.delete(record.id))
        defer { try? FileManager.default.removeItem(at: trashed) }
        #expect(!FileManager.default.fileExists(atPath: record.url.path))
        #expect(FileManager.default.fileExists(atPath: trashed.path))
        #expect(trashed.pathComponents.contains(".Trash"))
        #expect(store.artworks.isEmpty)
    }

    /// Export writes a copy; opening a file from outside takes it in with an id of its own.
    @Test func exportAndOpenAFile() throws {
        let store = try Self.store()
        let other = try Self.store()
        defer {
            try? FileManager.default.removeItem(at: store.directory)
            try? FileManager.default.removeItem(at: other.directory)
        }
        let record = try store.write(Self.info("Coastline", material: "canvas"), state: Data([8, 8]), thumbnail: nil)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Coastline-\(UUID().uuidString).penda")
        defer { try? FileManager.default.removeItem(at: file) }
        try store.export(record.id, to: file)
        let opened = try other.open(fileAt: file)
        #expect(opened.info.name == "Coastline")
        #expect(opened.id != record.id)
        #expect(try Data(contentsOf: opened.stateURL) == Data([8, 8]))
        #expect(try store.open(fileAt: record.url).id == record.id, "the store's own file opens as itself")
    }

    @Test func gallerySayings() {
        #expect(GallerySpec.count(6) == "6 pieces")
        #expect(GallerySpec.count(1) == "1 piece")
        let calendar = Calendar(identifier: .gregorian)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func ago(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: now)! }
        #expect(ArtworkDates.relative(now, now: now, calendar: calendar) == "Today")
        #expect(ArtworkDates.relative(ago(1), now: now, calendar: calendar) == "Yesterday")
        #expect(ArtworkDates.relative(ago(3), now: now, calendar: calendar) == "3 days ago")
        #expect(ArtworkDates.relative(ago(8), now: now, calendar: calendar) == "Last week")
    }

    // MARK: Autosave

    @Test func autosaveWaitsForTheLastGesture() async throws {
        var saves = 0
        let autosave = Autosave(delay: .milliseconds(200)) { saves += 1 }
        autosave.gestureEnded()
        try await Task.sleep(for: .milliseconds(100))
        autosave.gestureEnded()
        try await Task.sleep(for: .milliseconds(120))
        #expect(saves == 0, "a new gesture's end starts the wait again")
        try await Task.sleep(for: .milliseconds(250))
        #expect(saves == 1)
        #expect(!autosave.isPending)
        autosave.gestureEnded()
        autosave.saveNow()
        #expect(saves == 2, "leaving the Studio saves at once")
        try await Task.sleep(for: .milliseconds(300))
        #expect(saves == 2, "and the waiting save is done by it")
    }

    // MARK: Menus

    /// Every item and shortcut as the boards show them; later steps' items hidden.
    @Test func menusMatchTheBoards() {
        func shown(_ menu: MenuBarSpec.Menu) -> [String] {
            menu.shownItems.map { item in item.shortcut.map { "\(item.title) \($0.display)" } ?? item.title }
        }
        #expect(MenuBarSpec.titles == ["Penda", "File", "Edit", "View", "Create", "Window", "Help"])
        #expect(shown(MenuBarSpec.penda) == ["About Penda", "Settings… ⌘,", "Hide Penda ⌘H", "Quit Penda ⌘Q"])
        #expect(shown(MenuBarSpec.help) == ["Show guide"])
        #expect(shown(MenuBarSpec.file) == ["New canvas ⌘N", "Gallery ⇧⌘G", "Duplicate ⌘D", "Rename", "Export… ⌘E",
                                             "Export again ⇧⌘E", "Export Artwork File…", "Close ⌘W"])
        #expect(shown(MenuBarSpec.edit) == ["Undo ⌘Z", "Redo ⇧⌘Z", "Clear canvas ⇧⌘⌫", "Copy image ⌘C"])
        #expect(shown(MenuBarSpec.view) == ["Full screen F", "Hide interface Tab", "Zoom in ⌘+", "Zoom out ⌘−",
                                             "Fit to window ⌘0", "Actual size ⌘1", "Hands H", "Performance ⇧⌘D"])
        #expect(shown(MenuBarSpec.create) == ["Dropper A", "Finger S", "Brush B", "Pen P", "Blotting paper L", "All tools T",
                                               "Ink 1 1", "Ink 2 2", "Ink 3 3", "Ink 4 4", "Colours I",
                                               "Slow motion Space", "Pause .", "Full screen F"])
        let later = MenuBarSpec.menus.flatMap { menu in
            menu.entries.compactMap { if case let .item(item) = $0, item.isLater { item.title } else { nil } }
        }
        #expect(later.isEmpty)
        // No line at either end or twice in a row once the later items are out.
        for menu in MenuBarSpec.menus {
            let entries = menu.shown
            #expect(entries.first != .separator && entries.last != .separator)
            #expect(!zip(entries, entries.dropFirst()).contains { $0 == .separator && $1 == .separator })
        }
        // No shortcut used twice, but Full screen's F (View and Create).
        let keys = MenuBarSpec.menus.flatMap(\.shownItems).compactMap { $0.shortcut?.display }
        #expect(Dictionary(grouping: keys, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted() == ["F"])
    }

    @Test func galleryMenuMatchesTheBoard() {
        #expect(GalleryMenu.groups.map { $0.map(\.title) } == [["Open", "Rename", "Duplicate"],
                                                               ["Export Artwork File…", "Show in Finder"], ["Delete"]])
        #expect(GalleryMenu.Item.allCases.map(\.shortcut) == ["⌘O", "↩", "⌘D", "", "", "⌘⌫"])
    }

    // MARK: Zoom

    /// The canvas point under the cursor stays under it.
    @Test func zoomKeepsTheCursorStill() {
        let fit = CGRect(x: 320, y: 180, width: 1280, height: 720)
        let window = CGSize(width: 1920, height: 1080)
        let canvas = CGSize(width: 3840, height: 2160)
        func canvasPoint(_ zoom: CanvasZoom, _ point: CGPoint) -> CGPoint {
            let rect = zoom.rect(fit: fit)
            return CGPoint(x: (point.x - rect.minX) / rect.width * canvas.width, y: (point.y - rect.minY) / rect.height * canvas.height)
        }
        var zoom = CanvasZoom()
        let cursor = CGPoint(x: 900, y: 500)
        let before = canvasPoint(zoom, cursor)
        zoom.zoom(to: 3, around: cursor, fit: fit, window: window)
        let after = canvasPoint(zoom, cursor)
        #expect(abs(before.x - after.x) < 1e-6 && abs(before.y - after.y) < 1e-6)
        zoom.zoom(to: 5, around: CGPoint(x: 1000, y: 600), fit: fit, window: window)
        let again = canvasPoint(zoom, CGPoint(x: 1000, y: 600))
        let expected = canvasPoint(CanvasZoom(zoom: 3, pan: zoom.pan), CGPoint(x: 1000, y: 600))
        #expect(again.x.isFinite && expected.x.isFinite)
        // Zoomed in, the canvas always covers the window.
        zoom.pan(by: CGSize(width: 100_000, height: -100_000), fit: fit, window: window)
        let rect = zoom.rect(fit: fit)
        #expect(rect.minX <= 0.0001 && rect.maxX >= window.width - 0.0001)
        #expect(rect.minY <= 0.0001 && rect.maxY >= window.height - 0.0001)
        // At or under the fit it stays centred.
        zoom.zoom(to: 0.5, around: CGPoint(x: 10, y: 10), fit: fit, window: window)
        #expect(zoom.pan == .zero)
        #expect(zoom.rect(fit: fit).midX == fit.midX)
    }

    @Test func zoomStopsAndPercent() {
        let fit = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let fitPercent = CanvasZoom.fitPercent(fit: fit, canvasPixels: CGSize(width: 3840, height: 2160), displayScale: 2)
        #expect(abs(fitPercent - 66.666) < 0.01, "the Studio board's 67%")
        var zoom = CanvasZoom()
        zoom.zoom = zoom.steppedZoom(in: 1, fitPercent: fitPercent)
        #expect(abs(zoom.percent(fitPercent: fitPercent) - 100) < 1e-9)
        zoom.zoom = zoom.steppedZoom(in: 1, fitPercent: fitPercent)
        #expect(abs(zoom.percent(fitPercent: fitPercent) - 150) < 1e-9)
        zoom.zoom = CanvasZoom.zoom(forPercent: 5000, fitPercent: fitPercent)
        #expect(abs(zoom.percent(fitPercent: fitPercent) - 800) < 1e-9)
        zoom.zoom = zoom.steppedZoom(in: -1, fitPercent: fitPercent)
        #expect(abs(zoom.percent(fitPercent: fitPercent) - 600) < 1e-9)
        zoom.zoom = CanvasZoom.zoom(forPercent: 1, fitPercent: fitPercent)
        #expect(abs(zoom.percent(fitPercent: fitPercent) - 25) < 1e-9, "StudioZoomOut's 25% is the least")
    }
}
