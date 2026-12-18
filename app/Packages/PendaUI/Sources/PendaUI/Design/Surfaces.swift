import SwiftUI

private typealias T = PendaTokens

/// A bar's background: Raised, with the soft gradient stroke, bar radius (Studio board).
/// On glass in full screen (FullScreenNear board).
struct BarBackground: View {
    @Environment(\.barsOnGlass) private var onGlass

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.bar, style: .continuous)
        if onGlass {
            GlassBackground(shape: shape)
        } else {
            shape.fill(T.Surface.panel.color)
                .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
        }
    }
}

/// A panel's background: the panel surface with the soft stroke. UP1: its radius is the inset of
/// what hugs its edges plus that content's radius (rule d).
struct PanelBackground: View {
    var radius = T.Radius.panel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(T.Surface.panel.color)
            .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
    }
}

/// A bar: its items in a row, 12 px padding inside the 2 px stroke, 116 px tall.
struct Bar<Content: View>: View {
    var leading: CGFloat = T.Layout.barPadding
    var trailing: CGFloat = T.Layout.barPadding
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: T.Layout.barGap) { content }
            .padding(.leading, leading + T.Layout.panelStroke)
            .padding(.trailing, trailing + T.Layout.panelStroke)
            .frame(height: T.Layout.barHeight)
            .background(BarBackground())
            .fixedSize()
    }
}

/// The 2 px divider between groups in a bar.
struct BarDivider: View {
    var body: some View {
        Rectangle()
            .fill(T.Neutral.border.color)
            .frame(width: T.Layout.dividerWidth, height: T.Layout.dividerHeight)
            .padding(.horizontal, T.Layout.dividerMargin)
            .accessibilityHidden(true)
    }
}

/// An 88 px icon button: transparent with a Text icon, or Text-filled with a Base icon when active.
struct IconButton: View {
    let icon: PendaIcon
    let label: String
    var isActive = false
    var isEnabled = true
    /// Step HC1: the id a hand taps it by; nil, no hand target.
    var handID: String? = nil
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            icon.image
                .resizable()
                .frame(width: T.Layout.icon, height: T.Layout.icon)
                .foregroundStyle(isActive ? T.Neutral.base.color : T.Neutral.text.color)
                .frame(width: T.Layout.iconButton, height: T.Layout.iconButton)
                .background(
                    RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
                        .fill(isActive ? T.Neutral.text.color : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous))
        }
        .buttonStyle(PendaButtonStyle.control(onLight: isActive))
        .disabled(!isEnabled)
        .accessibilityLabel(label)
        .optionalHandTarget(id: handID, isEnabled: isEnabled, action: action)
    }
}

// MARK: - Control states (UP1, rule k)

/// One family of states for every control. The mouse gets a fill change in the control's own shape
/// (hover, then a stronger one pressed), never a scale; hands keep their HC1/HC2 scale; a disabled
/// control fades to `State.disabledOpacity`. On a white (primary) control the fill darkens instead.
/// `outset` lets a text link's fill reach past its text without moving it.
struct PendaButtonStyle<S: Shape>: ButtonStyle {
    let shape: S
    var onLight = false
    var outset: CGFloat = 0

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(ControlStateFill(shape: shape, onLight: onLight, outset: outset, isPressed: configuration.isPressed))
    }
}

extension PendaButtonStyle where S == RoundedRectangle {
    /// The Control-radius family most buttons use.
    static func control(onLight: Bool = false) -> Self {
        PendaButtonStyle(shape: RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous), onLight: onLight)
    }

    static func rounded(_ radius: CGFloat, onLight: Bool = false) -> Self {
        PendaButtonStyle(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), onLight: onLight)
    }
}

extension PendaButtonStyle where S == Capsule {
    /// A text link: the fill a capsule round the text, past its edges.
    static var link: Self { PendaButtonStyle(shape: Capsule(), outset: T.Spacing.s12) }
}

/// The hover and pressed fill and the disabled fade, shared by the button style and by menu
/// buttons (a system Menu keeps its own style; this adds the same hover on top).
struct ControlStateFill<S: Shape>: ViewModifier {
    let shape: S
    var onLight = false
    var outset: CGFloat = 0
    var isPressed = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .overlay {
                shape.fill(fill)
                    .padding(-outset)
                    .allowsHitTesting(false)
            }
            .opacity(isEnabled ? 1 : T.State.disabledOpacity)
            .onHover { isHovered = $0 }
            .animation(T.Motion.quick, value: isHovered)
            .animation(T.Motion.quick, value: isPressed)
    }

    private var fill: Color {
        guard isEnabled else { return .clear }
        if isPressed { return (onLight ? T.State.pressedOnLight : T.State.pressed).color }
        if isHovered { return (onLight ? T.State.hoverOnLight : T.State.hover).color }
        return .clear
    }
}

extension View {
    /// The controls' hover fill on a view that is not a plain Button (a system Menu's face).
    func hoverFill<S: Shape>(_ shape: S) -> some View {
        modifier(ControlStateFill(shape: shape))
    }
}
