import Foundation
import PendaEngine
@testable import PendaStudio
@testable import PendaUI
import Testing

/// Step 4.6: the physics panel's specs (every control bound, a change named after it, heights
/// within the board's), presets applied, and the person's presets saved, renamed, moved, deleted.
@MainActor
@Suite struct PhysicsUITests {
    nonisolated static let materials = ["water", "honey", "milk-in-tea", "oil-on-water", "marbling", "suminagashi",
                            "watercolour-paper", "rice-paper", "silk", "canvas", "linen"]
    let library = MaterialLibrary()

    private func spec(_ id: String, tab: PhysicsSpec.Tab, material: MaterialParams? = nil,
                      actions: PhysicsSpecs.Actions = PhysicsSpecs.Actions()) -> PhysicsSpec {
        let bundled = library.material(id: id).params
        let weight: (value: Float, bundled: Float)? = ToolSettings.hasInkWeight(bundled) ? (1, 1) : nil
        return PhysicsSpecs.spec(materialID: id, materialName: bundled.name, material: material ?? bundled, tab: tab,
                                 slots: InkSpecs.slots(materialID: id, current: PaletteRules.pigments(of: PigmentLibrary.defaultPalette(for: id)), inUse: []),
                                 selectedSlot: 0, inkWeight: weight,
                                 ink: PigmentLibrary.inks(PigmentLibrary.defaultPalette(for: id)).first, actions: actions)
    }

    /// Every slider and switch on every tab is bound, and the panel fits the board's height.
    @Test(arguments: materials)
    func everyControlIsBound(_ id: String) {
        for tab in PhysicsSpec.Tab.allCases {
            let panel = spec(id, tab: tab)
            for binding in panel.bindings { #expect(binding.isWired, "\(id) \(tab) \(binding.label)") }
            #expect(panel.height <= T.Panel.physicsHeight + 0.5, "\(id) \(tab): \(panel.height)")
        }
        #expect(!spec(id, tab: .material).sections.flatMap(\.sliders).isEmpty)
        #expect(spec(id, tab: .material).presets.count == 6)
        #expect(!spec(id, tab: .material).canReset, "untouched: nothing to reset")
    }

    /// A slider sends its parameter, in range, as one "Change <label>" step; inverted controls run
    /// against the value.
    @Test func slidersSendNamedChanges() throws {
        var sent: [([String: Float], String)] = []
        var actions = PhysicsSpecs.Actions()
        actions.change = { sent.append(($0, $1)) }
        let water = spec("water", tab: .material, actions: actions)
        let thickness = try #require(water.sections.first?.sliders.first { $0.label == "Thickness" })
        thickness.set?(1)
        #expect(sent.last?.1 == "Change Thickness")
        #expect(sent.last?.0["viscosity"] == PhysicsParameters.parameter("viscosity")?.range.upperBound)
        let canvas = spec("canvas", tab: .material, actions: actions)
        let drying = try #require(canvas.sections.first?.sliders.first { $0.label == "Drying speed" })
        drying.set?(1)
        let shortest = try #require(PhysicsParameters.parameter("paint.dryingTime")?.range.lowerBound)
        #expect(abs((sent.last?.0["paint.dryingTime"] ?? 0) - shortest) < 1e-3, "fastest drying is the shortest drying time")
    }

    /// The Light tab: the dial where the render has a direction, elevation and the board's look
    /// sliders; marbling has none of the relief light, only its sheen-free look.
    @Test func lightTab() throws {
        let paper = spec("watercolour-paper", tab: .light)
        #expect(paper.direction?.name == PhysicsSpecs.directionName(paper.direction.map { Float($0.degrees) } ?? 0))
        #expect(paper.sections.first?.sliders.map(\.label) == ["Elevation", "Shading", "Sheen", "Grain"])
        #expect(paper.sections.first?.toggle?.label == "Soft studio light")
        let water = spec("water", tab: .light)
        #expect(water.direction != nil)
        #expect(water.sections.first?.sliders.map(\.label) == ["Elevation", "Shading", "Self shadow", "Edge glow", "Grain"])
        #expect(water.sections.first?.toggle?.label == "Soft studio light")
        let marbling = spec("marbling", tab: .light)
        #expect(marbling.direction == nil && marbling.sections.first?.sliders.map(\.label) == ["Grain"])
        #expect(spec("oil-on-water", tab: .light).sections.first?.toggle == nil)
        #expect(PhysicsSpecs.directionName(135) == "Top left")
    }

    /// The Inks tab's Weight is the Dropper's setting (4.3): the sign is sinks or floats.
    @Test func inkWeightIsTheDroppersSetting() throws {
        var set: [(Int, Float)] = []
        var actions = PhysicsSpecs.Actions()
        actions.setInkWeight = { set.append(($0, $1)) }
        let inks = spec("water", tab: .inks, actions: actions)
        let weight = try #require(inks.sections.first?.sliders.first { $0.label == "Weight" })
        #expect(weight.valueText == "Sinks")
        weight.set?(0)
        #expect((set.last?.1 ?? 0) < 0, "the left end floats")
        weight.set?(1)
        #expect((set.last?.1 ?? 0) > 0)
        #expect(spec("canvas", tab: .inks).sections.flatMap(\.sliders).allSatisfy { $0.label != "Weight" })
    }

    /// No dead controls (step 4.6): the board controls without an engine parameter were removed,
    /// linked to where their setting lives, or wired; the links open their place.
    @Test func noDeadControls() throws {
        for id in Self.materials { #expect(PhysicsCatalog.panel(for: id).unwired.isEmpty, "\(id)") }
        #expect(PhysicsCatalog.inksUnwired.isEmpty)
        var opened: [String] = []
        var actions = PhysicsSpecs.Actions()
        actions.panel.selectTab = { opened.append($0.rawValue) }
        actions.panel.openColours = { opened.append("colours") }
        let milk = spec("milk-in-tea", tab: .material, actions: actions)
        let weight = try #require(milk.sections.first?.links.first)
        #expect(weight.label == "Milk weight")
        weight.open?()
        #expect(opened == ["Inks"])
        let inks = spec("water", tab: .inks, actions: actions)
        let pigment = try #require(inks.sections.first { $0.title == "Pigment" })
        #expect(pigment.links.map(\.label) == ["Behaviour", "Spread"])
        #expect(pigment.links.first?.value == "Absorbs")
        pigment.links.forEach { $0.open?() }
        #expect(opened == ["Inks", "colours", "colours"])
        // Canvas: Wetness and Blending wired to the paint's deposit wetness and pickup rate.
        let canvas = spec("canvas", tab: .material).sections.first?.sliders.map(\.label)
        #expect(canvas == ["Paint thickness", "Wetness", "Blending", "Drying speed", "Weave"])
        #expect(spec("linen", tab: .material).sections.first?.sliders.map(\.label) == ["Weave", "Drying speed"])
        #expect(spec("suminagashi", tab: .material).sections.first?.links.isEmpty == true)
        #expect(spec("water", tab: .light).sections.first?.sliders.contains { $0.label == "Sheen" } == false)
    }

    /// A preset lights when its values are current.
    @Test func presetLightsWhenCurrent() throws {
        let bundled = library.material(id: "honey").params
        let preset = try #require(PhysicsCatalog.panel(for: "honey").presets.first { $0.id == "syrup" })
        let applied = PhysicsParameters.applying(PhysicsCatalog.values(of: preset, materialID: "honey"), to: bundled, bundled: bundled)
        #expect(spec("honey", tab: .material, material: applied).selectedPreset == "syrup")
        #expect(spec("honey", tab: .material, material: applied).canReset)
    }

    @Test func storeSavesRenamesMovesAndDeletes() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("penda-physics-\(UUID().uuidString)/physics-presets.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PhysicsPresetStore(url: url)
        #expect(PhysicsPresetStore.defaultURL.deletingLastPathComponent() == ColourStore.defaultURL.deletingLastPathComponent())
        let first = try store.save(name: " Evening harbour ", materialID: "water", values: ["viscosity": 20],
                                   pigments: ["cyan", "violet", "india", "white"], inkWeights: [1, 1, 1, 1], includesLight: false)
        #expect(first.name == "Evening harbour")
        let second = try store.save(name: "Slow amber", materialID: "honey", values: ["viscosity": 90, "light.sheen": 0.5],
                                    pigments: nil, inkWeights: nil, includesLight: true)
        #expect(throws: PhysicsPresetStoreError.emptyName) {
            try store.save(name: " ", materialID: "water", values: [:], pigments: nil, inkWeights: nil, includesLight: false)
        }
        #expect(PhysicsPresetStore(url: url).presets == [first, second])
        try store.rename(first.id, to: "Night harbour")
        #expect(PhysicsPresetStore(url: url).presets.first?.name == "Night harbour")
        try store.move(second.id, to: first.id)
        #expect(PhysicsPresetStore(url: url).presets.map(\.id) == [second.id, first.id])
        try store.delete(first.id)
        #expect(PhysicsPresetStore(url: url).presets.map(\.id) == [second.id])
        #expect(throws: PhysicsPresetStoreError.notCustom) { try store.delete("water.still") }

        // All presets: three columns of the ten v1 materials (silk hidden, step M0; eleven with the
        // switch on), then Yours.
        let sheet = PhysicsSpecs.allPresets(store: store, materialID: "water", material: library.material(id: "water").params,
                                            selectedUser: nil, actions: AllPresetsSpec.Actions())
        #expect(sheet.columns.flatMap(\.groups).count == 10)
        MaterialAvailability.$silk.withValue(true) {
            #expect(PhysicsSpecs.allPresets(store: store, materialID: "water", material: library.material(id: "water").params,
                                            selectedUser: nil, actions: AllPresetsSpec.Actions()).columns.flatMap(\.groups).count == 11)
        }
        #expect(sheet.yours.map(\.name) == ["Slow amber"])
        #expect(sheet.yours.first?.material == "Honey")
        #expect(sheet.menu == nil)

        // A preset's "…" opens a popover drawn in the sheet (step C6-fix2): Rename…, Delete….
        var calls: [String] = []
        var actions = AllPresetsSpec.Actions()
        actions.rename = { calls.append("rename \($0)") }
        actions.delete = { calls.append("delete \($0)") }
        let open = PhysicsSpecs.allPresets(store: store, materialID: "water", material: library.material(id: "water").params,
                                           selectedUser: nil, menuFor: second.id, actions: actions)
        let menu = try #require(open.menu)
        #expect(menu.groups.flatMap { $0 }.map(\.title) == ["Rename…", "Delete…"])
        menu.groups.flatMap { $0 }.forEach { $0.action() }
        #expect(calls == ["rename \(second.id)", "delete \(second.id)"])
        let confirm = PhysicsSpecs.confirmDelete(name: "Slow amber", cancel: {}, confirm: {})
        #expect(confirm.title == "Delete “Slow amber”?" && confirm.action == "Delete")
    }
}

private typealias T = PendaTokens
