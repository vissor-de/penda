import Foundation
import Testing
@testable import PendaEngine
import PendaScenes

/// Step 4.5: pigment libraries and palettes. Every default palette is the bundled inks exactly,
/// applying it changes no state, and a new palette colours new paint only.
@Suite("Palettes", .serialized, .gpuHeavy)
struct PaletteTests {
    static let library = MaterialLibrary()
    static let ids = ["water", "honey", "milk-in-tea", "oil-on-water", "marbling", "suminagashi", "watercolour-paper",
                      "rice-paper", "silk", "canvas", "linen"]

    @Test(arguments: ids)
    func defaultPaletteIsTodaysInks(_ id: String) throws {
        let definition = Self.library.material(id: id)
        let palette = PigmentLibrary.defaultPalette(for: id)
        #expect(PigmentLibrary.inks(palette) == definition.inks, "\(id)")
        if let marbling = definition.params.marbling {
            #expect(PigmentLibrary.marblingPalette(palette) == marbling.palette, "\(id)")
        } else {
            #expect(PigmentLibrary.marblingPalette(palette) == nil)
        }
        // Nothing was replaced on the way: each slot is the palette's own pigment.
        #expect(PigmentLibrary.resolved(palette).map(\.id) == palette.pigments)
    }

    /// Every built-in palette is valid on its material (the material file's own rules) and names
    /// only pigments of its library; ids are unique.
    @Test(arguments: ids)
    func builtInPalettesAreValid(_ id: String) {
        let definition = Self.library.material(id: id)
        let palettes = PigmentLibrary.palettes(for: id)
        #expect(palettes.count >= 2)
        #expect(Set(palettes.map(\.id)).count == palettes.count)
        let pigments = PigmentLibrary.pigments(for: id)
        #expect(Set(pigments.map(\.id)).count == pigments.count)
        for palette in palettes {
            #expect(palette.pigments.count == PigmentLibrary.slotCount(for: id))
            #expect(PigmentLibrary.resolved(palette).map(\.id) == palette.pigments, "\(palette.name) on \(id)")
            var check = definition
            check.inks = PigmentLibrary.inks(palette)
            if let colours = PigmentLibrary.marblingPalette(palette) { check.params.topView?.marbling?.palette = colours }
            #expect(check.validationErrors().isEmpty, "\(palette.name) on \(id): \(check.validationErrors())")
        }
    }

    @Test func slotRules() throws {
        let water = PigmentLibrary.pigments(for: "water")
        let white = try #require(water.first { $0.id == "white" }), cyan = try #require(water.first { $0.id == "cyan" })
        let base = ["blue", "pink", "amber", "white"]
        #expect(PigmentLibrary.allows(cyan, slot: 0, materialID: "water", palette: base))
        #expect(!PigmentLibrary.allows(cyan, slot: 3, materialID: "water", palette: base), "slot 4 scatters")
        #expect(!PigmentLibrary.allows(white, slot: 1, materialID: "water", palette: ["blue", "pink", "amber", "milk"]))
        let milk = try #require(PigmentLibrary.pigment("milk", for: "milk-in-tea"))
        #expect(PigmentLibrary.allows(milk, slot: 0, materialID: "milk-in-tea", palette: ["milk", "milk", "milk", "milk"]),
                "milk in tea repeats slot 4's milk")
        let paper = PigmentLibrary.pigments(for: "watercolour-paper")
        let chineseWhite = try #require(paper.first { $0.id == "chinese-white" })
        #expect(!PigmentLibrary.allows(chineseWhite, slot: 0, materialID: "watercolour-paper", palette: []))
        // An invalid saved palette falls back slot by slot to the default.
        let broken = InkPalette(id: "x", name: "x", materialID: "water", pigments: ["cyan", "nope", "white", "cyan"])
        #expect(PigmentLibrary.resolved(broken).map(\.id) == ["cyan", "pink", "white", "white"].enumerated().map { index, id in
            index == 2 ? "amber" : id
        })
        #expect(PigmentLibrary.slotCount(for: "marbling") == 6 && PigmentLibrary.slotCount(for: "suminagashi") == 4)
    }

    /// Applying the default palette before a scene leaves every pinned hash as it was.
    @Test(arguments: PinnedHashes.scenes.map(\.scene))
    func defaultPaletteKeepsHashes(_ name: String) throws {
        let scene = try #require(Scenes.scene(named: name))
        let end = min(scene.frameTimes.max() ?? 8, 8)
        let session = try OffscreenSession(definition: Self.library.material(id: scene.materialID))
        session.setInks(PigmentLibrary.inks(PigmentLibrary.defaultPalette(for: scene.materialID)))
        try SceneMeasures.play(scene, on: session, times: [end]) { _, _ in }
        // Step RP2: a pinned scene's picture settled before its hash (only marbling owes any).
        #expect(try session.settleForPin())
        let expected = try #require(PinnedHashes.scenes.first { $0.scene == name }?.hash)
        #expect(try session.stateHash() == expected, "\(name)")
    }

    /// A new ink in a slot with no paint colours only what is laid after it: paint in the other
    /// slots renders as before.
    @Test func newInkColoursOnlyItsSlot() throws {
        let session = try OffscreenSession(definition: Self.library.material(id: "water"))
        session.inkSlot = 0
        UndoTests.gesture(session, id: 1, tool: .dropper, from: SIMD2(1900, 900), to: SIMD2(1900, 900))
        try session.run(until: 1)
        let before = try session.render(width: 480, height: 270)
        var inks = session.inks
        inks[1] = try #require(PigmentLibrary.pigment("cyan", for: "water")).ink
        session.setInks(inks)
        #expect(try session.render(width: 480, height: 270) == before, "slot 2 holds no paint, so nothing changes")
        inks[0] = try #require(PigmentLibrary.pigment("crimson", for: "water")).ink
        session.setInks(inks)
        #expect(try session.render(width: 480, height: 270) != before, "slot 1 holds paint: it would change, so the app locks it")
    }
}
