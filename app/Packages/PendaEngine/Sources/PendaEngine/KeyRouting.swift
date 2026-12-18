import Foundation

/// Modifier keys held with a key press, independent of AppKit and UIKit.
public struct KeyModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let shift = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let control = KeyModifiers(rawValue: 1 << 3)
}

/// What the canvas does with a key press.
public enum KeyAction: Equatable, Sendable {
    case selectTool(Tool)
    /// Ink slot 0...3, shown to people as 1 to 4; 4 and 5 (keys 5 and 6) are marbling's fifth and sixth paints.
    case selectInkSlot(Int)
    /// With the Brush active, Shift-1 to Shift-5: round, flat, mop, rigger, fan.
    case selectBrushType(BrushType)
}

/// Decides which key presses the canvas handles. Everything else goes to the menu bar or the system.
public enum KeyRouting {
    /// The canvas's own action for a key press, or nil when the canvas must not handle it.
    ///
    /// A = Dropper, S = Finger, B = Brush (round), K = Palette knife (step 3.37), R = Resist line (step 3.39), C = Comb (step 3.43), P = Pen (step 3.46), G = Pencil (step 3.48), L = Blotting paper (step 3.51), 1 to 4 = ink slot, with no modifiers except
    /// Shift (Caps Lock and Shift do not change the meaning). With the Brush active, Shift and the
    /// digit keys 1 to 5 (`digit`, from the key's position, since Shift changes the character it
    /// types) choose its type. Any press with Command, Option or Control is never handled here:
    /// Command shortcuts belong to the menu bar.
    public static func action(for characters: String, modifiers: KeyModifiers, isRepeat: Bool = false,
                              digit: Int? = nil, brushActive: Bool = false) -> KeyAction? {
        guard modifiers.isDisjoint(with: [.command, .option, .control]), !isRepeat else { return nil }
        if brushActive, modifiers.contains(.shift), let digit, (1...BrushType.brushes.count).contains(digit) {
            return .selectBrushType(BrushType.brushes[digit - 1])
        }
        switch characters.lowercased() {
        case "a": return .selectTool(.dropper)
        case "s": return .selectTool(.finger)
        case "b": return .selectTool(.brush(.round))
        case "k": return .selectTool(.brush(.knife))
        case "r": return .selectTool(.resist)
        case "c": return .selectTool(.comb)
        case "p": return .selectTool(.pen)
        case "g": return .selectTool(.pencil)
        case "l": return .selectTool(.blot)
        case "1": return .selectInkSlot(0)
        case "2": return .selectInkSlot(1)
        case "3": return .selectInkSlot(2)
        case "4": return .selectInkSlot(3)
        case "5": return .selectInkSlot(4)
        case "6": return .selectInkSlot(5)
        default: return nil
        }
    }

    /// Key presses with Command go to the menu bar first, before any view can take them.
    public static func routesToMenu(modifiers: KeyModifiers) -> Bool {
        modifiers.contains(.command)
    }
}
