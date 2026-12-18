import CoreGraphics
import Foundation
import PendaEngine
@testable import PendaStudio
@testable import PendaUI
import Testing

/// Step M0: silk is hidden for v1 by one switch, MaterialAvailability. Silk's engine is untouched;
/// a silk artwork already made still opens on silk.
@Suite struct MaterialAvailabilityTests {
    /// Every id a user is offered: New canvas's cards (every group), the picker, Settings' New
    /// canvas material and All presets' columns.
    @MainActor static func offered() -> [String: [String]] {
        let form = NewCanvasForm()
        let cards = MaterialCatalog.Group.allCases.flatMap { group -> [String] in
            var shown = form
            shown.show(group)
            return StartSpecs.newCanvas(shown, update: { _ in }, create: {}, back: {}).cards.map(\.id)
        }
        let picker = StartSpecs.pickerColumns.flatMap { $0.flatMap { $0.rows.map(\.id) } }
        let settings = SettingsSpecs.rows(.canvas, settings: AppSettings(), tier: .balanced, exportFolder: "Pictures",
                                          systemReducesMotion: false, actions: SettingsSpecs.Actions())
        let menu = settings.first { $0.id == "material" }.flatMap { row -> [String]? in
            if case let .menu(choice) = row.control { return choice.options.map(\.id) }
            return nil
        } ?? []
        let presets = PhysicsSpecs.columns.flatMap(\.materials)
        return ["New canvas": cards, "picker": picker, "Settings": menu, "All presets": presets]
    }

    @Test func silkIsOffTheOtherMaterialsOn() {
        #expect(!MaterialAvailability.isAvailable("silk"))
        for entry in MaterialCatalog.entries where entry.id != "silk" {
            #expect(MaterialAvailability.isAvailable(entry.id), "\(entry.id)")
        }
    }

    /// Silk is in none of the lists, and Welcome names no material it hides; New canvas cannot
    /// be set to it, and a kept New canvas material of silk starts on Water.
    @MainActor @Test func silkIsAbsentEverywhereAUserChooses() {
        for (place, ids) in Self.offered() {
            #expect(!ids.isEmpty, "\(place)")
            #expect(!ids.contains("silk"), "\(place) lists silk")
        }
        for text in [WelcomeView.headline, WelcomeView.line, WelcomeView.button] {
            #expect(!text.lowercased().contains("silk"))
        }
        var form = NewCanvasForm(materialID: "silk")
        #expect(form.materialID == "water")
        form.choose(material: "silk")
        #expect(form.materialID == "water")
        var settings = AppSettings()
        settings.newCanvasMaterial = "silk"
        #expect(settings.newCanvasForm().materialID == "water")
        // Every other material is still offered in New canvas and the picker.
        let offered = Self.offered()
        for entry in MaterialCatalog.entries where entry.id != "silk" {
            #expect(offered["New canvas"]?.contains(entry.id) == true, "\(entry.id)")
            #expect(offered["picker"]?.contains(entry.id) == true, "\(entry.id)")
        }
    }

    /// The switch on brings silk back in every list, and New canvas can create on it.
    @MainActor @Test func theSwitchBringsSilkBack() {
        MaterialAvailability.$silk.withValue(true) {
            #expect(MaterialAvailability.isAvailable("silk"))
            for (place, ids) in Self.offered() {
                #expect(ids.contains("silk"), "\(place) leaves silk out")
            }
            var form = NewCanvasForm(materialID: "silk")
            #expect(form.materialID == "silk" && form.canCreate)
            form.choose(material: "water")
            form.choose(material: "silk")
            #expect(form.materialID == "silk")
        }
        // Off again outside it.
        #expect(!MaterialAvailability.isAvailable("silk"))
    }

    /// A silk artwork made before (painted on the silk engine and saved) still opens: the store
    /// lists and reopens it on silk, by its name, from its folder and as a file, and its state
    /// restores bit for bit into a silk simulation.
    @MainActor @Test func aSavedSilkArtworkStillOpens() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("penda-silk-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let definition = MaterialLibrary().material(id: "silk")
        let painted = try OffscreenSession(definition: definition)
        try painted.placeInk(at: SIMD2(400, 300), radius: 120, slot: 0, density: 1)
        try painted.placeInk(at: SIMD2(700, 420), radius: 90, slot: 1, density: 0.8)
        let hash = try painted.stateHash()
        let info = ArtworkInfo(name: "Feather silk", materialID: "silk", canvas: OffscreenSession.canvas,
                               pigments: PaletteRules.pigments(of: PigmentLibrary.defaultPalette(for: "silk")),
                               material: definition.params, tool: "resist", inkSlot: 0,
                               brush: .defaults(for: .round), options: ToolOptions(), modified: Date())
        let store = ArtworkStore(directory: directory)
        let saved = try store.write(info, state: try painted.captureArtwork().data(), thumbnail: nil)

        let reopened = ArtworkStore(directory: directory)
        let record = try #require(reopened.record(saved.id) as ArtworkRecord?)
        #expect(record.info.materialID == "silk")
        #expect(MaterialCatalog.name(record.info.materialID) == "Silk")
        let opened = try OffscreenSession(definition: MaterialLibrary().material(id: record.info.materialID),
                                          canvas: record.info.canvas)
        try opened.restoreArtwork(try reopened.state(of: record.id))
        #expect(try opened.stateHash() == hash)
        var flow = StartFlow()
        flow.finishLoading(hasArtworks: true)
        flow.open()
        #expect(flow.screen == .studio)

        // Opened as a file (Finder, File > Open) into another store: still silk.
        let other = ArtworkStore(directory: directory.appendingPathComponent("other"))
        let copy = try other.open(fileAt: record.url)
        #expect(copy.info.materialID == "silk")
    }
}
