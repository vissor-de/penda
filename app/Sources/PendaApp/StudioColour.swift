import CoreGraphics
import Foundation
import os
import PendaEngine
import PendaStudio
import PendaUI

/// The engine takes the sheet's picks (step C5d: oil on water too).
extension PendaRenderer: @retroactive PaintColourTarget {}

/// The Colour sheet (step C6): one colour for the next mark, set on the engine at once. Paint
/// already on the canvas never changes.
extension StudioModel {
    nonisolated private static let colourLogger = Logger(subsystem: "pro.penda.app", category: "colours")

    /// Makes `hex` the colour new marks lay: on the engine at once, and in the dock. `hue` keeps
    /// the field's hue where the colour has none of its own (greys) or while the hue strip moves.
    func setColour(_ hex: UInt32, hue: Double? = nil) {
        // Every material takes the colour itself, oil on water too (step C5d).
        let colour = ColourPick.apply(hex, materialID: materialID, to: renderer)
        showColour(colour, hue: hue)
    }

    /// Shows `colour` as the active one (the engine has it already).
    func showColour(_ colour: PaintColour, hue: Double? = nil) {
        paintColour = colour
        // Renderer's primary moved: the left hand's colour follows the material (step HM2).
        applySecondaryColour()
        guard sheetRole == .primary else { return refreshColourStatus() }
        let hsv = ColourMaths.hsv(colour.hex)
        if let hue {
            colourView.hue = hue
        } else if hsv.saturation > 0.001, hsv.value > 0.001 {
            colourView.hue = hsv.hue
        }
        colourView.hexText = nil
        refreshColourStatus()
    }

    /// The tone square: saturation and value of the field's hue.
    func setTone(saturation: Double, value: Double) {
        let hue = colourView.hue
        changeColour(sheetRole, ColourMaths.hex(hue: hue, saturation: saturation, value: value), hue: hue, joining: true)
    }

    /// The hue strip: the colour's saturation and value at the new hue (a grey takes the hue at
    /// full strength, so the strip always shows).
    func setHue(_ hue: Double) {
        var hsv = ColourMaths.hsv(editedColour.hex)
        if hsv.saturation < 0.001 { hsv.saturation = 1 }
        if hsv.value < 0.001 { hsv.value = 1 }
        changeColour(sheetRole, ColourMaths.hex(hue: hue, saturation: hsv.saturation, value: hsv.value), hue: hue, joining: true)
    }

    /// Keys 1 to 4 (5 and 6 on marbling) and Create's Ink items: the slot's own pigment colour,
    /// so it paints exactly as that ink did.
    func chooseInk(_ slot: Int) {
        guard pigments.indices.contains(slot), let pigment = PigmentLibrary.pigment(pigments[slot], for: materialID) else { return }
        inkSlot = slot
        changeColour(.primary, pigment.ink.colorHex)
    }

    /// What the next mark paints with: the engine's answer. Read again as frames go by, since wet
    /// paint dries.
    func refreshColourStatus() {
        let status = renderer?.paintColourStatus ?? .exact
        if colourStatus != status { colourStatus = status }
    }

    // MARK: Hex

    func beginHexEdit() { colourView.hexText = editedColour.hexString }

    func editHex(_ text: String) { colourView.hexText = String(text.prefix(7)) }

    /// Return in the hex field: a valid colour is set; anything else puts the colour's hex back.
    func commitHex() {
        guard let text = colourView.hexText else { return }
        if let colour = PaintColour(hexString: text.trimmingCharacters(in: .whitespaces), materialID: materialID) {
            changeColour(sheetRole, colour.hex)
        }
        colourView.hexText = nil
    }

    // MARK: Saved colours and collections

    func saveColour() {
        if colourStore.save(editedColour) { colourVersion += 1 }
    }

    func removeSavedColour(_ hex: UInt32) {
        colourStore.removeSaved(hex, materialID: materialID)
        colourVersion += 1
    }

    func newCollection() {
        colourStore.createCollection(with: editedColour)
        colourVersion += 1
    }

    func beginRenameCollection(_ id: String) {
        colourView.collectionMenu = nil
        guard let collection = colourStore.shelf(for: materialID).collections.first(where: { $0.id == id }) else { return }
        colourView.renaming = id
        colourView.nameText = collection.name
    }

    /// Return in the name field: a name that is not empty renames the collection.
    func commitRenameCollection() {
        guard let id = colourView.renaming else { return }
        colourStore.rename(id, to: colourView.nameText, materialID: materialID)
        colourView.renaming = nil
        colourVersion += 1
    }

    func deleteCollection(_ id: String) {
        colourView.collectionMenu = nil
        colourStore.delete(id, materialID: materialID)
        if colourView.renaming == id { colourView.renaming = nil }
        colourVersion += 1
    }

    func addColour(toCollection id: String) {
        colourView.collectionMenu = nil
        if colourStore.add(editedColour, to: id) { colourVersion += 1 }
    }

    /// A mark ended: a tool that lays colour puts the colour first in Recent.
    func colourUsedInMark() {
        guard ColourSpecs.laysColour(tool), tool.works(on: material) else { return }
        colourStore.recordUse(paintColour)
        colourVersion += 1
    }

    // MARK: Pick from canvas

    /// Pick from canvas: the next click on the canvas sets the colour (again: stops waiting).
    func togglePickFromCanvas() {
        colourView.isPicking.toggle()
    }

    /// The click while picking, as a fraction of the canvas's width and height: the presented
    /// picture's colour there becomes the colour.
    func pickColour(at unit: CGPoint) {
        colourView.isPicking = false
        guard let renderer else { return }
        renderer.capturePicture(longSide: Self.pickLongSide) { [weak self] result in
            let hex: UInt32?
            switch result {
            case let .success(picture): hex = ColourMaths.colour(of: picture, at: unit)
            case let .failure(error):
                hex = nil
                Self.colourLogger.error("Pick from canvas failed: \(String(describing: error), privacy: .public)")
            }
            Task { @MainActor in
                if let hex, let self { self.changeColour(self.sheetRole, hex) }
            }
        }
    }

    /// The picture a pick reads, on its long side: enough to land on a single stroke.
    static let pickLongSide = 1920

    // MARK: Base (step BC1)

    /// The canvas's base as shown: its own, else the material's.
    var shownBase: UInt32 { renderer?.shownBaseColour ?? ColourSpecs.ground(material) }

    /// A base preset: one undo step; Custom closes.
    func setBase(_ hex: UInt32) {
        colourView.editsBase = false
        colourView.hexText = nil
        renderer?.changeBaseColour(hex)
        colourVersion += 1
    }

    /// Custom base: the Field edits the base (again: back to the paint colour).
    func toggleCustomBase() {
        colourView.editsBase.toggle()
        colourView.hexText = nil
        if colourView.editsBase {
            colourView.tab = .field
            let hsv = ColourMaths.hsv(shownBase)
            if hsv.saturation > 0.001, hsv.value > 0.001 { colourView.hue = hsv.hue }
        }
        colourVersion += 1
    }

    /// The Field on the base: a drag joins into one undo step.
    func editBase(_ hex: UInt32, hue: Double? = nil, joining: Bool = true) {
        renderer?.changeBaseColour(hex, joining: joining)
        if let hue {
            colourView.hue = hue
        } else {
            let hsv = ColourMaths.hsv(hex)
            if hsv.saturation > 0.001, hsv.value > 0.001 { colourView.hue = hsv.hue }
        }
        colourVersion += 1
    }

    /// The Field's actions, on the base while Custom base is open, else on the paint colour.
    private func fieldSetColour(_ hex: UInt32) {
        colourView.editsBase ? editBase(hex, joining: false) : changeColour(sheetRole, hex)
    }

    private func fieldSetTone(saturation: Double, value: Double) {
        guard colourView.editsBase else { return setTone(saturation: saturation, value: value) }
        let hue = colourView.hue
        editBase(ColourMaths.hex(hue: hue, saturation: saturation, value: value), hue: hue)
    }

    private func fieldSetHue(_ hue: Double) {
        guard colourView.editsBase else { return setHue(hue) }
        var hsv = ColourMaths.hsv(shownBase)
        if hsv.saturation < 0.001 { hsv.saturation = 1 }
        if hsv.value < 0.001 { hsv.value = 1 }
        editBase(ColourMaths.hex(hue: hue, saturation: hsv.saturation, value: hsv.value), hue: hue)
    }

    private func fieldBeginHexEdit() {
        colourView.editsBase ? (colourView.hexText = BaseColour.hexString(shownBase)) : beginHexEdit()
    }

    private func fieldCommitHex() {
        guard colourView.editsBase else { return commitHex() }
        if let text = colourView.hexText, let hex = BaseColour.parse(text.trimmingCharacters(in: .whitespaces)) {
            editBase(hex, joining: false)
        }
        colourView.hexText = nil
    }

    // MARK: Sheet

    /// The Colour sheet for the current colour and material.
    var colourSheetSpec: ColourSheetSpec {
        _ = colourVersion
        var actions = ColourSheetSpec.Actions()
        // Step HC1: the sheet's close button does what the dock's swatch does.
        actions.close = { [weak self] in self?.togglePanel(.colour) }
        actions.selectHand = { [weak self] index in self?.selectSheetHand(PaintRole(rawValue: index) ?? .primary) }
        actions.selectTab = { [weak self] tab in
            self?.colourView.tab = tab
            self?.colourView.editsBase = false
            self?.colourView.hexText = nil
            self?.colourView.renaming = nil
            self?.colourView.collectionMenu = nil
        }
        actions.pickFromCanvas = { [weak self] in self?.togglePickFromCanvas() }
        actions.setColour = { [weak self] hex in self?.fieldSetColour(hex) }
        actions.setTone = { [weak self] saturation, value in self?.fieldSetTone(saturation: saturation, value: value) }
        actions.setHue = { [weak self] hue in self?.fieldSetHue(hue) }
        actions.beginHexEdit = { [weak self] in self?.fieldBeginHexEdit() }
        actions.editHex = { [weak self] text in self?.editHex(text) }
        actions.commitHex = { [weak self] in self?.fieldCommitHex() }
        actions.setBase = { [weak self] hex in self?.setBase(hex) }
        actions.customBase = { [weak self] in self?.toggleCustomBase() }
        actions.saveColour = { [weak self] in self?.saveColour() }
        actions.removeSaved = { [weak self] hex in self?.removeSavedColour(hex) }
        actions.newCollection = { [weak self] in self?.newCollection() }
        actions.beginRename = { [weak self] id in self?.beginRenameCollection(id) }
        actions.editName = { [weak self] text in self?.colourView.nameText = text }
        actions.commitRename = { [weak self] in self?.commitRenameCollection() }
        actions.deleteCollection = { [weak self] id in self?.deleteCollection(id) }
        actions.addToCollection = { [weak self] id in self?.addColour(toCollection: id) }
        actions.showAllCollections = { [weak self] in self?.colourView.showsAllCollections = true }
        actions.showCollectionMenu = { [weak self] id in self?.colourView.collectionMenu = id }
        var spec = ColourSpecs.spec(colour: editedColour, status: sheetRole == .primary ? colourStatus : renderer?.sourceColourStatus[PaintRole.secondary.source] ?? .exact,
                                    material: material, materialName: materialName, view: colourView, store: colourStore,
                                    actions: actions, base: shownBase)
        // Step HM2: whose colour the sheet edits, while each hand has its own.
        spec.hand = twoHandColours ? sheetHand.rawValue : nil
        return spec
    }
}
