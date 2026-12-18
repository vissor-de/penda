import Foundation
import os
import PendaEngine
import PendaStudio
import PendaUI

/// The physics panel's state and actions (step 4.6). Parameter changes go through the renderer,
/// which applies them at once and records each as one undo step ("Change Thickness"); undo and
/// redo hand the material back through `onMaterialChange`.
struct PhysicsViewState: Equatable {
    var tab: PhysicsSpec.Tab = .material
    var showsAllPresets = false {
        didSet { if !showsAllPresets { presetMenu = nil } }
    }
    /// The Save preset dialog: its name, what it includes, and the preset renamed if any.
    struct Saving: Equatable {
        var name: String
        var renaming: String?
        var includeInks = true
        var includeLight = true
    }
    var saving: Saving?
    /// The preset waiting on the delete confirm.
    var deleting: String?
    /// The person's preset applied last, lit in All presets.
    var selectedUser: String?
    /// The preset whose "…" popover is open in All presets.
    var presetMenu: String?
}

private let logger = Logger(subsystem: "pro.penda.app", category: "physics")

extension StudioModel {
    /// Applies `values` (parameter id → value) now, as one undo step named `name`. A drag of the
    /// same slider joins its step.
    func changePhysics(_ values: [String: Float], name: String) {
        guard let renderer else {
            material = PhysicsParameters.applying(values, to: material, bundled: defaults)
            return
        }
        // The tool panels' changes first, so the step's values before are the ones on screen.
        if renderer.material != material { renderer.material = material }
        renderer.changePhysics(values, name: name)
        if material != renderer.material { material = renderer.material }
    }

    /// Reset: the material's bundled values, one step.
    func resetPhysics() {
        changePhysics(PhysicsSpecs.values(materialID: materialID, material: defaults, bundled: defaults),
                      name: "Reset physics")
    }

    /// A built-in preset of `id`'s material: its values over the bundled ones, one step. A preset
    /// of another material switches to it first (after the confirm on a painted canvas).
    func choosePhysicsPreset(materialID id: String, preset presetID: String) {
        guard let preset = PhysicsCatalog.panel(for: id).presets.first(where: { $0.id == presetID }) else { return }
        let bundled = Self.library.material(id: id).params
        var values = PhysicsSpecs.values(materialID: id, material: bundled, bundled: bundled, includeLight: false)
        values.merge(PhysicsCatalog.values(of: preset, materialID: id)) { $1 }
        physicsView.selectedUser = nil
        apply(values, materialID: id, name: "Apply \(preset.name)")
    }

    /// One of the person's presets: its values, and its inks if it kept them.
    func chooseUserPreset(_ id: String) {
        guard let preset = physicsPresets.preset(id) else { return }
        physicsView.selectedUser = id
        apply(preset.values, materialID: preset.materialID, name: "Apply \(preset.name)") { model in
            if let pigments = preset.pigments {
                let palette = InkPalette(id: "preset", name: preset.name, materialID: preset.materialID, pigments: pigments)
                model.pigments = PaletteRules.apply(palette, over: model.pigments, inUse: model.slotsInUse)
            }
            if let weights = preset.inkWeights {
                let inks = model.paletteInks
                for (slot, weight) in weights.enumerated() where model.pigments.indices.contains(slot) {
                    let index = InkSlot.dropSlot(min(slot, 3), in: inks)
                    model.inkWeights[slot] = inks.indices.contains(index) && inks[index].weight == weight ? nil : weight
                }
            }
        }
    }

    /// `values` on `id`'s material: in place on the current one (one undo step); on another, the
    /// material switches (a fresh history) with them as its starting values.
    private func apply(_ values: [String: Float], materialID id: String, name: String,
                       then finish: @escaping @MainActor (StudioModel) -> Void = { _ in }) {
        if id == materialID {
            changePhysics(values, name: name)
            finish(self)
            return
        }
        pendingPhysics = { model in
            model.material = PhysicsParameters.applying(values, to: model.defaults, bundled: model.defaults)
            finish(model)
        }
        chooseMaterial(id)
        if pendingMaterial == nil { applyPendingPhysics() }
    }

    /// After a material switch the physics waiting on it apply.
    func applyPendingPhysics() {
        let pending = pendingPhysics
        pendingPhysics = nil
        pending?(self)
    }

    // MARK: Saving

    func beginSavePreset() {
        physicsView.saving = PhysicsViewState.Saving(name: "")
    }

    func beginRenamePreset(_ id: String) {
        guard let preset = physicsPresets.preset(id) else { return }
        physicsView.saving = PhysicsViewState.Saving(name: preset.name, renaming: id)
    }

    /// The dialog's Save: a new preset of the current values (and inks and light as chosen), or
    /// the renamed one.
    func savePreset() {
        guard let saving = physicsView.saving else { return }
        do {
            if let id = saving.renaming {
                try physicsPresets.rename(id, to: saving.name)
            } else {
                let values = PhysicsSpecs.values(materialID: materialID, material: material, bundled: defaults,
                                                 includeLight: saving.includeLight)
                let inks = paletteInks
                let weights = saving.includeInks ? pigments.indices.map { slot -> Float in
                    let index = InkSlot.dropSlot(min(slot, 3), in: inks)
                    return inkWeights[slot] ?? (inks.indices.contains(index) ? inks[index].weight : 0)
                } : nil
                let preset = try physicsPresets.save(name: saving.name, materialID: materialID, values: values,
                                                     pigments: saving.includeInks ? pigments : nil, inkWeights: weights,
                                                     includesLight: saving.includeLight)
                physicsView.selectedUser = preset.id
            }
            physicsView.saving = nil
            physicsVersion += 1
        } catch {
            logger.error("Preset not saved: \(String(describing: error), privacy: .public)")
        }
    }

    func deletePreset() {
        guard let id = physicsView.deleting else { return }
        physicsView.deleting = nil
        do {
            try physicsPresets.delete(id)
            if physicsView.selectedUser == id { physicsView.selectedUser = nil }
            physicsVersion += 1
        } catch {
            logger.error("Preset not deleted: \(String(describing: error), privacy: .public)")
        }
    }

    func movePreset(_ id: String, to target: String) {
        do {
            try physicsPresets.move(id, to: target)
            physicsVersion += 1
        } catch {
            logger.error("Preset not moved: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: Specs

    /// The panel on its tab.
    var physicsSpec: PhysicsSpec {
        var actions = PhysicsSpecs.Actions()
        actions.change = { [weak self] values, name in self?.changePhysics(values, name: name) }
        actions.setInkWeight = { [weak self] slot, weight in self?.setInkWeight(weight, slot: slot) }
        actions.panel.selectTab = { [weak self] in self?.physicsView.tab = $0 }
        actions.panel.choosePreset = { [weak self] id in
            guard let self else { return }
            choosePhysicsPreset(materialID: materialID, preset: id)
        }
        actions.panel.showAllPresets = { [weak self] in self?.physicsView.showsAllPresets = true }
        actions.panel.selectSlot = { [weak self] in self?.inkSlot = $0 }
        actions.panel.reset = { [weak self] in self?.resetPhysics() }
        actions.panel.beginSave = { [weak self] in self?.beginSavePreset() }
        actions.panel.openColours = { [weak self] in
            self?.colourView.tab = .pigments
            self?.panel = .colour
        }
        let weight = settings.inkWeight.flatMap { value in settings.bundledInkWeight.map { (value: value, bundled: $0) } }
        return PhysicsSpecs.spec(materialID: materialID, materialName: materialName, material: material, tab: physicsView.tab,
                                 slots: InkSpecs.slots(materialID: materialID, current: pigments, inUse: slotsInUse),
                                 selectedSlot: inkSlot, inkWeight: weight,
                                 ink: pigments.indices.contains(inkSlot)
                                     ? PigmentLibrary.pigment(pigments[inkSlot], for: materialID)?.ink : nil,
                                 actions: actions)
    }

    var physicsSaveSpec: PhysicsSaveSpec? {
        guard let saving = physicsView.saving else { return nil }
        var actions = PhysicsSaveSpec.Actions()
        actions.editName = { [weak self] in self?.physicsView.saving?.name = $0 }
        actions.setIncludeInks = { [weak self] in self?.physicsView.saving?.includeInks = $0 }
        actions.setIncludeLight = { [weak self] in self?.physicsView.saving?.includeLight = $0 }
        actions.cancel = { [weak self] in self?.physicsView.saving = nil }
        actions.save = { [weak self] in self?.savePreset() }
        let renaming = saving.renaming.flatMap { physicsPresets.preset($0)?.name }
        return PhysicsSaveSpec(name: saving.name, renaming: renaming, includeInks: saving.includeInks,
                               includeLight: saving.includeLight, actions: actions)
    }

    var allPresetsSpec: AllPresetsSpec? {
        guard physicsView.showsAllPresets else { return nil }
        _ = physicsVersion
        var actions = AllPresetsSpec.Actions()
        actions.choose = { [weak self] material, preset in
            self?.physicsView.showsAllPresets = false
            self?.choosePhysicsPreset(materialID: material, preset: preset)
        }
        actions.chooseUser = { [weak self] id in
            self?.physicsView.showsAllPresets = false
            self?.chooseUserPreset(id)
        }
        actions.rename = { [weak self] in
            self?.physicsView.presetMenu = nil
            self?.beginRenamePreset($0)
        }
        actions.delete = { [weak self] in
            self?.physicsView.presetMenu = nil
            self?.physicsView.deleting = $0
        }
        actions.showMenu = { [weak self] in self?.physicsView.presetMenu = $0 }
        actions.move = { [weak self] id, target in self?.movePreset(id, to: target) }
        actions.close = { [weak self] in
            self?.physicsView.presetMenu = nil
            self?.physicsView.showsAllPresets = false
        }
        return PhysicsSpecs.allPresets(store: physicsPresets, materialID: materialID, material: material,
                                       selectedUser: physicsView.selectedUser, menuFor: physicsView.presetMenu,
                                       actions: actions)
    }

    /// The delete confirm for a preset, while one waits on it.
    var physicsConfirm: ConfirmSpec? {
        guard let id = physicsView.deleting, let preset = physicsPresets.preset(id) else { return nil }
        return PhysicsSpecs.confirmDelete(name: preset.name, cancel: { [weak self] in self?.physicsView.deleting = nil },
                                          confirm: { [weak self] in self?.deletePreset() })
    }
}
