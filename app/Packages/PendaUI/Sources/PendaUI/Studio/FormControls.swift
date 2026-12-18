import SwiftUI

private typealias T = PendaTokens

/// An ink as the Physics panel's Inks tab shows it (step 4.6; step 4.5's palette types, kept for it
/// in step C6): its name and colour, and whether paint of it is on the canvas.
public enum InkSpec {
    /// A colour shown for an ink: its name and its colour at full strength (sRGB 0xRRGGBB).
    public struct Swatch: Equatable, Sendable {
        public var name: String
        public var hex: UInt32
        public init(name: String, hex: UInt32) {
            self.name = name
            self.hex = hex
        }
        var color: Color { ColorToken(name, hex).color }
    }

    public struct Slot: Equatable, Sendable {
        public var swatch: Swatch
        /// Paint of this slot is on the canvas: its ink cannot change.
        public var isLocked: Bool
        public init(swatch: Swatch, isLocked: Bool = false) {
            self.swatch = swatch
            self.isLocked = isLocked
        }
    }
}

/// A text button 88 px tall: Control with the soft stroke, Surface with the strong one, or the
/// primary Text fill.
struct TextButton: View {
    enum Style { case control, surface, primary }
    let title: String
    let style: Style
    var isEnabled = true
    let action: @MainActor () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
        Button(action: action) {
            Text(title)
                .pendaType(T.Typeface.label)
                .foregroundStyle(style == .primary ? T.Neutral.base.color : T.Neutral.text.color)
                .padding(.horizontal, T.Form.buttonPadding)
                .frame(height: T.Form.field)
                .background {
                    switch style {
                    case .primary: shape.fill(T.Neutral.text.color)
                    case .control:
                        shape.fill(T.Surface.selected.color)
                            .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
                    case .surface:
                        shape.fill(T.Surface.field.color)
                            .overlay(shape.strokeBorder(T.Stroke.strong.gradient.linear, lineWidth: T.Stroke.strong.width))
                    }
                }
                .contentShape(shape)
                .fixedSize()
        }
        .buttonStyle(PendaButtonStyle.control(onLight: style == .primary))
        .disabled(!isEnabled)
    }
}

/// A one-line text field drawn in SwiftUI alone (so offscreen snapshots show its text): focus,
/// then type; Delete removes the last character, Return submits.
struct NameField: View {
    let text: String
    let placeholder: String
    let set: @MainActor (String) -> Void
    let submit: @MainActor () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
        Text(text.isEmpty ? placeholder : text)
            .pendaType(T.Typeface.label)
            .foregroundStyle(text.isEmpty ? T.Neutral.textSecondary.color : T.Neutral.text.color)
            .lineLimit(1)
            .padding(.horizontal, T.Form.fieldPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: T.Form.field)
            .background {
                shape.fill(T.Surface.field.color)
                    .overlay(shape.strokeBorder(T.Stroke.strong.gradient.linear, lineWidth: T.Stroke.strong.width))
            }
            .contentShape(shape)
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .onTapGesture { isFocused = true }
            .onAppear { isFocused = true }
            .onKeyPress(phases: .down) { press in
                switch press.key {
                case .delete:
                    set(String(text.dropLast()))
                    return .handled
                case .return:
                    submit()
                    return .handled
                default:
                    let typed = press.characters.filter { !$0.isNewline && ($0.isLetter || $0.isNumber || $0.isPunctuation
                        || $0.isSymbol || $0 == " ") }
                    guard !typed.isEmpty, text.count < T.Form.nameLimit else { return .ignored }
                    set(String((text + typed).prefix(T.Form.nameLimit)))
                    return .handled
                }
            }
            .accessibilityElement()
            .accessibilityLabel(placeholder)
            .accessibilityValue(text)
    }
}
