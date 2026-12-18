import Foundation
import PendaEngine
import PendaUI

/// A preset the person saved (PhysicsSave, step 4.6): the material's physics values, and if they
/// chose, the ink colours (pigment ids) and the light.
public struct UserPhysicsPreset: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public let materialID: String
    /// Parameter id → value: the Material and Inks tabs' parameters, and the light's when included.
    public let values: [String: Float]
    /// Pigment ids per slot when the ink colours are included.
    public let pigments: [String]?
    /// Ink weights per slot (the Inks tab's Weight, step 4.3's setting) when the inks are included.
    public let inkWeights: [Float]?
    public let includesLight: Bool
}

/// The person's presets, kept as JSON in Application Support next to the colours.
@MainActor
public final class PhysicsPresetStore {
    struct File: Codable, Equatable {
        var presets: [UserPhysicsPreset] = []
    }

    public let url: URL
    /// In the person's order (All presets' "Yours", reordered by dragging).
    public private(set) var presets: [UserPhysicsPreset]

    /// `~/Library/Application Support/Penda/physics-presets.json`.
    public static var defaultURL: URL {
        ColourStore.folder.appendingPathComponent("physics-presets.json")
    }

    public init(url: URL = PhysicsPresetStore.defaultURL) {
        self.url = url
        presets = ((try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(File.self, from: $0) } ?? File()).presets
    }

    public func preset(_ id: String) -> UserPhysicsPreset? { presets.first { $0.id == id } }

    @discardableResult
    public func save(name: String, materialID: String, values: [String: Float], pigments: [String]?,
                     inkWeights: [Float]?, includesLight: Bool) throws -> UserPhysicsPreset {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PhysicsPresetStoreError.emptyName }
        let preset = UserPhysicsPreset(id: "user.\(UUID().uuidString.lowercased())", name: trimmed, materialID: materialID,
                                       values: values, pigments: pigments, inkWeights: inkWeights, includesLight: includesLight)
        presets.append(preset)
        try write()
        return preset
    }

    public func rename(_ id: String, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PhysicsPresetStoreError.emptyName }
        guard let index = presets.firstIndex(where: { $0.id == id }) else { throw PhysicsPresetStoreError.notCustom }
        presets[index].name = trimmed
        try write()
    }

    public func delete(_ id: String) throws {
        guard let index = presets.firstIndex(where: { $0.id == id }) else { throw PhysicsPresetStoreError.notCustom }
        presets.remove(at: index)
        try write()
    }

    /// Moves `id` to where `target` is.
    public func move(_ id: String, to target: String) throws {
        guard let from = presets.firstIndex(where: { $0.id == id }),
              let to = presets.firstIndex(where: { $0.id == target }), from != to else { return }
        let preset = presets.remove(at: from)
        presets.insert(preset, at: to)
        try write()
    }

    private func write() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(File(presets: presets)).write(to: url, options: .atomic)
    }
}

/// The physics panel's specs from the material (step 4.6).
public enum PhysicsSpecs {
    static let library = MaterialLibrary()

    /// What the panel's controls do; the app binds them to the renderer.
    public struct Actions {
        /// Parameter values to apply, and the undo step's name.
        public var change: @MainActor ([String: Float], String) -> Void = { _, _ in }
        /// The Inks tab's Weight for a slot (the Dropper's ink weight, 4.3), and its name.
        public var setInkWeight: @MainActor (Int, Float) -> Void = { _, _ in }
        public var panel = PhysicsSpec.Actions()
        public init() {}
    }

    /// The values the panel can change on `material`, by parameter id.
    public static func values(materialID: String, material: MaterialParams, bundled: MaterialParams,
                              includeLight: Bool = true) -> [String: Float] {
        let ids = PhysicsCatalog.parameterIDs(materialID: materialID, material: bundled)
            .filter { includeLight || !PhysicsCatalog.isLight($0) }
        return PhysicsParameters.values(ids, in: material, bundled: bundled)
    }

    /// The built-in preset whose values are all current, if any.
    public static func currentPreset(materialID: String, material: MaterialParams) -> String? {
        let bundled = library.material(id: materialID).params
        return PhysicsCatalog.panel(for: materialID).presets.first { preset in
            PhysicsCatalog.values(of: preset, materialID: materialID).allSatisfy { id, value in
                guard let current = PhysicsParameters.parameter(id)?.value(in: material, bundled: bundled) else { return false }
                return abs(current - value) <= max(abs(value) * 1e-4, 1e-5)
            }
        }?.id
    }

    /// A slider for `control` on `material`; its drag is one "Change <label>" step.
    @MainActor
    static func slider(_ control: PhysicsCatalog.Control, material: MaterialParams, bundled: MaterialParams,
                       change: @escaping @MainActor ([String: Float], String) -> Void) -> SliderSpec? {
        guard let parameter = PhysicsParameters.parameter(control.parameter),
              let value = parameter.value(in: material, bundled: bundled) else { return nil }
        let raw = parameter.fraction(of: value)
        let fraction = control.inverted ? 1 - raw : raw
        return SliderSpec(label: control.label, fraction: fraction, valueText: readout(control.readout, fraction: fraction)) { new in
            let position = control.inverted ? 1 - new : new
            change([control.parameter: parameter.value(at: position)], "Change \(control.label)")
        }
    }

    static func readout(_ readout: PhysicsCatalog.Readout, fraction: Double) -> String {
        switch readout {
        case .percent:
            return "\(Int((fraction * 100).rounded()))%"
        case let .words(words):
            guard !words.isEmpty else { return "" }
            return words[min(Int((fraction * Double(words.count - 1)).rounded()), words.count - 1)]
        }
    }

    /// Where the light comes from, in words ("Top left").
    public static func directionName(_ degrees: Float) -> String {
        let names = ["Right", "Top right", "Top", "Top left", "Left", "Bottom left", "Bottom", "Bottom right"]
        let index = Int(((degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 45).rounded()) % 8
        return names[index]
    }

    /// The panel for `materialID` on `tab`.
    @MainActor
    public static func spec(materialID: String, materialName: String, material: MaterialParams, tab: PhysicsSpec.Tab,
                            slots: [InkSpec.Slot], selectedSlot: Int,
                            inkWeight: (value: Float, bundled: Float)?, ink: InkSlot? = nil,
                            actions: Actions) -> PhysicsSpec {
        let bundled = library.material(id: materialID).params
        let catalog = PhysicsCatalog.panel(for: materialID)
        let canReset = values(materialID: materialID, material: material, bundled: bundled)
            != values(materialID: materialID, material: bundled, bundled: bundled)
        func sliders(_ section: PhysicsCatalog.Section) -> [SliderSpec] {
            section.controls.compactMap { slider($0, material: material, bundled: bundled, change: actions.change) }
        }
        var sections: [PhysicsSpec.Section] = []
        var direction: PhysicsSpec.Direction?
        switch tab {
        case .material:
            // Settings kept elsewhere open there (milk in tea's Milk weight is the Inks tab's Weight).
            let links = catalog.links.compactMap { link -> PhysicsSpec.Link? in
                switch link.target {
                case .inkWeight:
                    guard let inkWeight else { return nil }
                    return PhysicsSpec.Link(label: link.label, value: inkWeight.value < 0 ? "Floats" : "Sinks") {
                        actions.panel.selectTab(.inks)
                    }
                }
            }
            sections = [PhysicsSpec.Section(title: catalog.material.title, sliders: sliders(catalog.material), links: links)]
        case .inks:
            var motion: [SliderSpec] = []
            if let inkWeight {
                // The Dropper's ink weight and Sinks/Floats (4.3), the same setting on one slider:
                // the left half floats, the right half sinks, each from light at the middle to
                // heavy at its end, over the Dropper's range.
                let range = ParamRange.around(abs(inkWeight.bundled) > 0 ? abs(inkWeight.bundled) : 1)
                let floats = inkWeight.value < 0
                let heaviness = range.fraction(max(abs(inkWeight.value), range.value(0)))
                let fraction = floats ? 0.5 - heaviness / 2 : 0.5 + heaviness / 2
                motion.append(SliderSpec(label: "Weight", fraction: fraction, valueText: floats ? "Floats" : "Sinks") { new in
                    let sinks = new >= 0.5
                    let size = range.value(sinks ? (new - 0.5) * 2 : (0.5 - new) * 2)
                    actions.setInkWeight(selectedSlot, sinks ? size : -size)
                })
            }
            // A parameter the Material tab already shows (milk in tea's Bloom is the drop swirl)
            // stays there only.
            let shown = Set(catalog.material.controls.map(\.parameter))
            let inks = PhysicsCatalog.inks(for: bundled)
            motion += sliders(PhysicsCatalog.Section(title: inks.title, controls: inks.controls.filter { !shown.contains($0.parameter) }))
            if !motion.isEmpty { sections.append(PhysicsSpec.Section(title: "Motion", sliders: motion)) }
            // The pigment's own behaviour and spread, read only: they change with the pigment,
            // which the Colour sheet's pigment chooses.
            if let ink {
                sections.append(PhysicsSpec.Section(title: "Pigment", sliders: [], links: [
                    PhysicsSpec.Link(label: "Behaviour", value: PhysicsCatalog.behaviour(of: ink), open: actions.panel.openColours),
                    PhysicsSpec.Link(label: "Spread", value: PhysicsCatalog.spread(of: ink), open: actions.panel.openColours),
                ]))
            }
        case .light:
            if PhysicsCatalog.hasLightDirection(bundled) {
                let degrees = material.light.directionDegrees
                direction = PhysicsSpec.Direction(degrees: Double(degrees), name: directionName(degrees)) { new in
                    actions.change(["light.directionDegrees": Float(new)], "Change Light direction")
                }
            }
            var look = sliders(PhysicsCatalog.light(for: bundled))
            if PhysicsCatalog.hasLightDirection(bundled),
               let elevation = slider(PhysicsCatalog.Control("Elevation", "light.elevationDegrees"), material: material,
                                      bundled: bundled, change: actions.change) {
                look.insert(SliderSpec(label: elevation.label, fraction: elevation.fraction,
                                       valueText: "\(Int(material.light.elevationDegrees.rounded()))°", set: elevation.set), at: 0)
            }
            let toggle = PhysicsCatalog.hasSoftLight(bundled) ? ToggleSpec(label: "Soft studio light", isOn: material.light.softStudioLight) { on in
                actions.change(["light.softStudioLight": on ? 1 : 0], "Change Soft studio light")
            } : nil
            sections = [PhysicsSpec.Section(title: "Look", sliders: look, toggle: toggle)]
        }
        return PhysicsSpec(
            materialName: materialName, tab: tab,
            presets: catalog.presets.map { PhysicsSpec.Preset(id: $0.id, name: $0.name, line: $0.line) },
            selectedPreset: currentPreset(materialID: materialID, material: material),
            slots: slots, selectedSlot: selectedSlot, direction: direction, sections: sections,
            canReset: canReset, actions: actions.panel)
    }

    /// The material ids in All presets' columns (PhysicsPresets; cut materials left out, and
    /// those MaterialAvailability hides, step M0).
    public static var columns: [(title: String, materials: [String])] {
        [
            ("Liquids", ["water", "honey", "milk-in-tea", "oil-on-water"]),
            ("Surfaces", ["watercolour-paper", "rice-paper", "canvas", "silk", "linen"]),
            ("Marbling", ["marbling", "suminagashi"]),
        ].map { column in (column.0, column.1.filter(MaterialAvailability.isAvailable)) }
    }

    /// The All presets sheet; the current material's current preset lit.
    @MainActor
    public static func allPresets(store: PhysicsPresetStore, materialID: String, material: MaterialParams,
                                  selectedUser: String?, menuFor: String? = nil,
                                  actions: AllPresetsSpec.Actions) -> AllPresetsSpec {
        let current = currentPreset(materialID: materialID, material: material)
        let columns = Self.columns.map { column in
            AllPresetsSpec.Column(title: column.title, groups: column.materials.map { id in
                AllPresetsSpec.Group(materialID: id, material: library.material(id: id).params.name,
                                     chips: PhysicsCatalog.panel(for: id).presets.map {
                                         AllPresetsSpec.Chip(id: $0.id, name: $0.name, isSelected: id == materialID && $0.id == current)
                                     })
            })
        }
        let yours = store.presets.map { preset in
            AllPresetsSpec.UserPreset(id: preset.id, name: preset.name, material: library.material(id: preset.materialID).params.name,
                                      isSelected: preset.id == selectedUser)
        }
        return AllPresetsSpec(columns: columns, yours: yours, menuFor: menuFor, actions: actions)
    }

    /// The delete confirm for a preset, in the existing dialog style.
    public static func confirmDelete(name: String, cancel: @escaping @MainActor () -> Void,
                                     confirm: @escaping @MainActor () -> Void) -> ConfirmSpec {
        ConfirmSpec(title: "Delete “\(name)”?", message: "The preset is removed from Yours. This can’t be undone.",
                    action: "Delete", cancel: cancel, confirm: confirm)
    }
}

public enum PhysicsPresetStoreError: Error, Equatable {
    case emptyName
    case notCustom
}
