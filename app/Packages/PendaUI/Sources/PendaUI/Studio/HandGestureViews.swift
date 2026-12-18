import SwiftUI

private typealias T = PendaTokens

// MARK: - Step HM2: each hand's colour

/// A hand's glow and focus stroke in its paint colour, lifted to a minimum brightness so a dark
/// colour still shows on the canvas.
public enum HandGlow {
    /// The lowest HSV value the glow takes (0...1).
    public static let minimumValue = 0.6

    public static func hex(_ hex: UInt32) -> UInt32 {
        let r = Double((hex >> 16) & 0xFF) / 255, g = Double((hex >> 8) & 0xFF) / 255, b = Double(hex & 0xFF) / 255
        let value = max(r, g, b)
        guard value < minimumValue else { return hex & 0xFF_FFFF }
        // Grey to black: the minimum grey; else the same hue and saturation, brighter.
        guard value > 0.001 else {
            let level = UInt32((minimumValue * 255).rounded())
            return level << 16 | level << 8 | level
        }
        let scale = minimumValue / value
        func channel(_ c: Double) -> UInt32 { UInt32(min(max((c * scale * 255).rounded(), 0), 255)) }
        return channel(r) << 16 | channel(g) << 8 | channel(b)
    }

    static func colour(_ hex: UInt32?) -> Color? { hex.map { ColourViewsColour.of(Self.hex($0)) } }
}

// MARK: - Step HM1: the middle finger's badge and quick menu

/// The tool a middle tap swapped to, shown by the hand that tapped.
public struct HandBadge: Equatable, Sendable {
    /// "left" or "right".
    public var hand: String
    public var icon: PendaIcon
    public var name: String
    /// A new swap, even to the same tool, shows the badge again.
    public var serial: Int

    public init(hand: String, icon: PendaIcon, name: String, serial: Int) {
        self.hand = hand
        self.icon = icon
        self.name = name
        self.serial = serial
    }
}

/// A hand's open quick menu: its eight items clockwise from the top, where it is, and the
/// item the fingertip points at.
public struct HandQuickMenu: Equatable, Sendable, Identifiable {
    public struct Item: Equatable, Sendable {
        public enum Face: Equatable, Sendable {
            case icon(PendaIcon)
            case swatch(UInt32)
        }

        public var face: Face
        public var label: String
        public var isEnabled: Bool

        public init(face: Face, label: String, isEnabled: Bool = true) {
            self.face = face
            self.label = label
            self.isEnabled = isEnabled
        }
    }

    /// "left" or "right".
    public var id: String
    /// Window points.
    public var centre: CGPoint
    public var items: [Item]
    public var selected: Int?
    /// Step HM2: the hand's paint colour (its highlight's stroke).
    public var colour: UInt32?

    public init(id: String, centre: CGPoint, items: [Item], selected: Int?, colour: UInt32? = nil) {
        self.id = id
        self.centre = centre
        self.items = items
        self.selected = selected
        self.colour = colour
    }
}

enum QuickMenuMetrics {
    static let ringRadius = T.QuickMenu.ringRadius
    static let item = T.QuickMenu.item
    static let icon = T.QuickMenu.icon
    static let swatch = T.QuickMenu.swatch
    static let selectedScale = T.QuickMenu.selectedScale
    /// The badge: up and right of the marker; in, held, then out (T.QuickMenu).
    static let badgeOffset = T.QuickMenu.badgeOffset
    static let badgeIn = T.QuickMenu.badgeIn
    static let badgeHold = T.QuickMenu.badgeHold
    static let badgeOut = T.QuickMenu.badgeOut
    static let badgeIcon = T.QuickMenu.badgeIcon
    static let badgeHeight = T.QuickMenu.badgeHeight

    /// Item `index`'s centre from the menu's, clockwise from the top.
    static func offset(_ index: Int, count: Int) -> CGSize {
        let angle = CGFloat(index) * 2 * .pi / CGFloat(max(count, 1))
        return CGSize(width: ringRadius * sin(angle), height: -ringRadius * cos(angle))
    }
}

/// The quick menu round a hand: eight circles on the HUD glass; the picked one carries the
/// focus highlight (HC2) and grows to 1.08.
struct HandQuickMenuView: View {
    let menu: HandQuickMenu
    @Environment(\.handColour) private var colour
    @State private var isOpen = false

    var body: some View {
        let side = 2 * (QuickMenuMetrics.ringRadius + QuickMenuMetrics.item / 2)
        ZStack {
            ForEach(menu.items.indices, id: \.self) { index in
                let item = menu.items[index]
                let isSelected = menu.selected == index
                let offset = QuickMenuMetrics.offset(index, count: menu.items.count)
                face(item)
                    .frame(width: QuickMenuMetrics.item, height: QuickMenuMetrics.item)
                    .background(GlassBackground(shape: Circle()))
                    .overlay {
                        if isSelected { HandFocusHighlight(shape: .circle, colour: HandGlow.colour(menu.colour) ?? colour) }
                    }
                    .opacity(item.isEnabled ? 1 : T.State.disabledOpacity)
                    .scaleEffect(isSelected ? QuickMenuMetrics.selectedScale : 1)
                    .animation(T.Motion.focus, value: isSelected)
                    .offset(offset)
                    .accessibilityLabel(item.label)
            }
        }
        .frame(width: side, height: side)
        // Opens with a 150 ms spring from 0.85 and a fade.
        .scaleEffect(isOpen ? 1 : T.QuickMenu.openScale)
        .opacity(isOpen ? 1 : 0)
        .onAppear { withAnimation(T.Motion.quick) { isOpen = true } }
        .position(menu.centre)
        .allowsHitTesting(false)
    }

    @ViewBuilder private func face(_ item: HandQuickMenu.Item) -> some View {
        switch item.face {
        case let .icon(icon):
            icon.image.resizable()
                .frame(width: QuickMenuMetrics.icon, height: QuickMenuMetrics.icon)
                .foregroundStyle(T.Neutral.text.color)
        case let .swatch(hex):
            Circle().fill(ColourViewsColour.of(hex))
                .frame(width: QuickMenuMetrics.swatch, height: QuickMenuMetrics.swatch)
        }
    }
}

/// The tool a middle tap swapped to: a capsule on the HUD glass by the hand.
struct HandBadgeView: View {
    let badge: HandBadge
    @State private var opacity = 0.0

    var body: some View {
        HStack(spacing: T.QuickMenu.badgeGap) {
            badge.icon.image.resizable()
                .frame(width: QuickMenuMetrics.badgeIcon, height: QuickMenuMetrics.badgeIcon)
            Text(badge.name).pendaType(T.Typeface.item)
        }
        .foregroundStyle(T.Neutral.text.color)
        .padding(.horizontal, T.QuickMenu.badgePadding)
        .frame(height: QuickMenuMetrics.badgeHeight)
        .background(GlassBackground(shape: Capsule()))
        .fixedSize()
        .opacity(opacity)
        .task(id: badge.serial) {
            withAnimation(T.Motion.quick) { opacity = 1 }
            try? await Task.sleep(for: .seconds(QuickMenuMetrics.badgeIn + QuickMenuMetrics.badgeHold))
            guard !Task.isCancelled else { return }
            withAnimation(T.Motion.panel) { opacity = 0 }
        }
        .allowsHitTesting(false)
        .accessibilityLabel(badge.name)
    }
}
