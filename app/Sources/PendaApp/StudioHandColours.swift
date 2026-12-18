import Foundation
import PendaEngine
import PendaStudio
import PendaUI

/// Step HM2: two hands, two colours. The primary is the colour the engine and the sheet always
/// had (the right hand, the mouse, trackpad and Pencil); the secondary is the left hand's, given
/// to the engine as the left-hand contact source's own colour. Either change is one undo step.
extension StudioModel {
    /// Settings > Hands, "Two hands, two colours".
    var twoHandColours: Bool { appSettings.twoHandColours }

    /// The colour the sheet edits: the selected hand's while each hand has its own.
    var sheetRole: PaintRole { twoHandColours ? sheetHand : .primary }

    var editedColour: PaintColour {
        sheetRole == .primary ? paintColour : PaintColour(hex: secondaryColour, materialID: materialID)
    }

    func colour(of role: PaintRole) -> UInt32 {
        role == .primary ? paintColour.hex & 0xFF_FFFF : secondaryColour & 0xFF_FFFF
    }

    /// The dock's small swatch: the secondary while it differs and the setting is on.
    var dockSecondaryColour: UInt32? {
        twoHandColours && secondaryColour & 0xFF_FFFF != paintColour.hex & 0xFF_FFFF ? secondaryColour : nil
    }

    /// The colour a hand paints with (both the primary with the setting off).
    func handColour(_ role: PaintRole) -> UInt32 {
        HandColours.colour(for: role, primary: paintColour.hex & 0xFF_FFFF, secondary: secondaryColour & 0xFF_FFFF,
                           twoColours: twoHandColours)
    }

    /// A new document or material: the most recent colour other than the primary, else the
    /// palette's second ink.
    func resetSecondaryColour() {
        let palette = pigments.compactMap { PigmentLibrary.pigment($0, for: materialID)?.ink.colorHex }
        setSecondaryColour(HandColours.defaultSecondary(primary: paintColour.hex, recents: colourStore.shelf(for: materialID).recents,
                                                        palette: palette))
    }

    /// Sets the secondary with no undo step.
    func setSecondaryColour(_ hex: UInt32, hue: Double? = nil) {
        secondaryColour = hex & 0xFF_FFFF
        applySecondaryColour()
        if sheetRole == .secondary { showHue(of: secondaryColour, hue: hue) }
        colourVersion += 1
    }

    /// The engine: the left-hand source paints the secondary while the setting is on.
    func applySecondaryColour() {
        let own = twoHandColours ? PaintColour(hex: secondaryColour, materialID: materialID) : nil
        renderer?.setSourceColour(own, for: PaintRole.secondary.source)
        updateColourReservation()
    }

    /// Step FX1: while two hands are tracked and each has its own colour, the engine holds a live
    /// slot for both (paper, silk, liquids) before either starts a stroke; it gives back an unused
    /// one 2 s after the second hand is lost.
    func updateColourReservation() {
        let primary = paintColour.hex & 0xFF_FFFF, secondary = secondaryColour & 0xFF_FFFF
        let wanted = bothHandsTracked && twoHandColours && primary != secondary ? [primary, secondary] : nil
        guard wanted != reservedColours else { return }
        reservedColours = wanted
        renderer?.reserveColours(wanted?.map { PaintColour(hex: $0, materialID: materialID) })
    }

    /// A colour changed by the person (sheet, keys, quick menu, pick): one undo step; a drag on the
    /// Field joins into one.
    func changeColour(_ role: PaintRole, _ hex: UInt32, hue: Double? = nil, joining: Bool = false) {
        let before = colour(of: role)
        if role == .primary { setColour(hex, hue: hue) } else { setSecondaryColour(hex, hue: hue) }
        renderer?.recordPaintColourStep(PaintColourStep(which: role.rawValue, before: before, after: colour(of: role)),
                                        joining: joining)
    }

    /// Undo or redo put a colour back.
    func restoreColour(_ role: PaintRole, _ hex: UInt32) {
        if role == .primary { setColour(hex) } else { setSecondaryColour(hex) }
    }

    /// The sheet's Right hand and Left hand.
    func selectSheetHand(_ role: PaintRole) {
        sheetHand = role
        colourView.hexText = nil
        showHue(of: colour(of: sheetRole), hue: nil)
        colourVersion += 1
    }

    /// The dock's secondary swatch: the sheet, on the left hand's colour.
    func editSecondaryColour() {
        selectSheetHand(.secondary)
        panel = .colour
    }

    /// A quick menu colour: the colour of the hand that opened the menu.
    func pickQuickMenuColour(_ item: QuickMenuItem, role: PaintRole) {
        var pair = HandColourPair(primary: colour(of: .primary), secondary: colour(of: .secondary))
        guard let step = pair.pick(item, role: twoHandColours ? role : .primary) else { return }
        changeColour(PaintRole(rawValue: step.which) ?? .primary, step.after)
    }

    private func showHue(of hex: UInt32, hue: Double?) {
        if let hue {
            colourView.hue = hue
        } else {
            let hsv = ColourMaths.hsv(hex)
            if hsv.saturation > 0.001, hsv.value > 0.001 { colourView.hue = hsv.hue }
        }
    }
}
