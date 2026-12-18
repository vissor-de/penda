import SwiftUI

private typealias T = PendaTokens

/// A row of a popover menu: its title, what it does, red when it destroys something.
struct PopoverMenuItem {
    let title: String
    var isDestructive = false
    let action: @MainActor () -> Void
}

/// A "…" button's menu as a popover drawn in the view itself, in the item menu's style (GalleryMenu
/// board). A system popover or Menu is a window of its own and does not render offscreen; this
/// draws in snapshots too (step C6-fix2).
struct PopoverMenu: View {
    /// Groups of rows, a separator between groups.
    let groups: [[PopoverMenuItem]]
    let width: CGFloat
    var label = "Actions"

    /// The popover's fill (step C5d): the panels' solid fill, over its own last colour so that
    /// nothing behind it reaches the picture, even through the gradient's rounding.
    /// Step S0: the gradient drawn as solid 8-bit bands, a half point tall each (one pixel at 2×).
    /// SwiftUI's own gradient dithers its 7 levels (#151619 to #0E0F11) with fresh noise on every
    /// render, so the same popover never drew the same bytes twice; these bands draw the same
    /// bytes every time, from the first frame.
    /// UP1: the HUD surface, solid, one step over the sheets.
    static func fill(_ shape: RoundedRectangle) -> some View {
        shape.fill(T.Menu.fill.color)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Menu.radius, style: .continuous)
        VStack(spacing: T.Menu.rowSpacing) {
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                if index > 0 {
                    T.Menu.separator.color
                        .frame(height: T.Menu.separatorHeight)
                        .padding(.vertical, T.Menu.separatorMargin.vertical)
                        .padding(.horizontal, T.Menu.separatorMargin.horizontal)
                }
                ForEach(Array(group.enumerated()), id: \.offset) { _, item in
                    Button(action: item.action) {
                        MenuSheetRow(title: item.title, shortcut: "", isDestructive: item.isDestructive)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PendaButtonStyle.rounded(Self.rowRadius))
                    .accessibilityLabel(item.title)
                    // HP2: the row's own radius (was the control radius).
                    .handTarget(id: handID(item), shape: Self.handShape, action: item.action)
                }
            }
        }
        .padding(T.Menu.padding)
        .frame(width: width)
        .background {
            // Fully opaque (step C5d): the panel's solid fill, so nothing behind shows through.
            PopoverMenu.fill(shape)
                .overlay(shape.strokeBorder(T.Menu.stroke.color, lineWidth: T.Menu.strokeWidth))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

extension PopoverMenu {
    /// Step HP2: a row's radius (its button shape), and the hand outline's.
    static let rowRadius = T.Menu.rowRadius
    static let handShape = HandTargetShape.rounded(rowRadius)
    /// Step HC2: each row's hand target id, and the rows first to last.
    func handID(_ item: PopoverMenuItem) -> String { "menu.\(label).\(item.title)" }
    var handItems: [String] { groups.flatMap { $0.map(handID) } }
}

/// Where the open "…" button is.
struct PopoverMenuAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

extension View {
    /// Marks this button as the one whose popover is open.
    func popoverMenuAnchor(isOpen: Bool) -> some View {
        anchorPreference(key: PopoverMenuAnchor.self, value: .bounds) { isOpen ? $0 : nil }
    }

    /// Draws `menu` over this view, its trailing edge on the open button's and its bottom `gap`
    /// above it, over a catcher that closes it on a click elsewhere.
    func popoverMenuHost(_ menu: PopoverMenu?, gap: CGFloat, close: @escaping @MainActor () -> Void) -> some View {
        overlayPreferenceValue(PopoverMenuAnchor.self) { anchor in
            GeometryReader { proxy in
                if let anchor, let menu {
                    let button = proxy[anchor]
                    ZStack(alignment: .topLeading) {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { close() }
                        menu
                            .fixedSize()
                            // Step HC2: open, the popover is a menu for the hands.
                            .handMenu(id: "menu.\(menu.label)", items: menu.handItems, close: close)
                            .alignmentGuide(.leading) { $0[.trailing] - button.maxX }
                            .alignmentGuide(.top) { $0[.bottom] - (button.minY - gap) }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                }
            }
        }
    }
}
