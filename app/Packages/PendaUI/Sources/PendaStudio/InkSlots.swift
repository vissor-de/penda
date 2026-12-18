import Foundation
import PendaEngine
import PendaUI

/// The ink slots' rules (step 4.5): the engine colours a slot's paint when it is drawn, so a slot
/// that has paint on the canvas keeps its ink (it would recolour that paint); the others change
/// freely.
public enum PaletteRules {
    public static func canChange(slot: Int, inUse: Set<Int>) -> Bool { !inUse.contains(slot) }

    /// `current` with `pigment` in `slot`, if the slot is free and the library allows it there.
    public static func choose(_ pigment: String, slot: Int, in current: [String], materialID: String,
                              inUse: Set<Int>) -> [String]? {
        guard canChange(slot: slot, inUse: inUse), current.indices.contains(slot),
              let found = PigmentLibrary.pigment(pigment, for: materialID) else { return nil }
        var next = current
        next[slot] = pigment
        guard PigmentLibrary.allows(found, slot: slot, materialID: materialID, palette: next) else { return nil }
        return next
    }

    /// `palette` applied over `current`: free slots take the palette's pigments, slots in use keep
    /// theirs (each kept only if the result stays valid; else the slot keeps its ink and the
    /// palette's is skipped).
    public static func apply(_ palette: InkPalette, over current: [String], inUse: Set<Int>) -> [String] {
        let wanted = PigmentLibrary.resolved(palette).map(\.id)
        var next = current
        for slot in wanted.indices where canChange(slot: slot, inUse: inUse) && next.indices.contains(slot) {
            next[slot] = wanted[slot]
        }
        let material = palette.materialID
        for slot in next.indices {
            guard let found = PigmentLibrary.pigment(next[slot], for: material),
                  PigmentLibrary.allows(found, slot: slot, materialID: material, palette: next) else {
                next[slot] = current[slot]
                continue
            }
        }
        return next
    }

    /// The palette's pigment ids, resolved and in slot order.
    public static func pigments(of palette: InkPalette) -> [String] {
        PigmentLibrary.resolved(palette).map(\.id)
    }
}

/// The ink slots as the Physics panel's Inks tab shows them (step 4.6).
public enum InkSpecs {
    /// The swatches for the current pigments, locked where paint of the slot is on the canvas.
    public static func slots(materialID: String, current: [String], inUse: Set<Int>) -> [InkSpec.Slot] {
        current.indices.map { index in
            let pigment = PigmentLibrary.pigment(current[index], for: materialID)
            return InkSpec.Slot(swatch: InkSpec.Swatch(name: pigment?.name ?? current[index], hex: pigment?.swatchHex ?? 0),
                                isLocked: !PaletteRules.canChange(slot: index, inUse: inUse))
        }
    }
}
