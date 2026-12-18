import SwiftUI

private typealias T = PendaTokens

// MARK: - The item menu

/// The artwork menu (GalleryMenu board), on right-click and the … button: Open, Rename,
/// Duplicate; Export Artwork File…, Show in Finder; Delete. The board's Export (an image) comes
/// with the Export step: until then the row writes the artwork file, as File > Export Artwork
/// File… does.
public enum GalleryMenu {
    public enum Item: String, CaseIterable, Sendable {
        case open, rename, duplicate, exportFile, showInFinder, delete

        public var title: String {
            switch self {
            case .open: "Open"
            case .rename: "Rename"
            case .duplicate: "Duplicate"
            case .exportFile: "Export Artwork File…"
            case .showInFinder: "Show in Finder"
            case .delete: "Delete"
            }
        }

        /// The shortcut the board shows: ⌘O, ↩, ⌘D, none, none, ⌘⌫.
        public var shortcut: String {
            switch self {
            case .open: "⌘O"
            case .rename: "↩"
            case .duplicate: "⌘D"
            case .exportFile, .showInFinder: ""
            case .delete: "⌘⌫"
            }
        }

        var keyboardShortcut: KeyboardShortcut? {
            switch self {
            case .open: KeyboardShortcut("o", modifiers: .command)
            case .rename: KeyboardShortcut(.return, modifiers: [])
            case .duplicate: KeyboardShortcut("d", modifiers: .command)
            case .exportFile, .showInFinder: nil
            case .delete: KeyboardShortcut(.delete, modifiers: .command)
            }
        }

        public var isDestructive: Bool { self == .delete }
    }

    /// The rows in groups, separated by a line.
    public static let groups: [[Item]] = [[.open, .rename, .duplicate], [.exportFile, .showInFinder], [.delete]]
}

/// The menu drawn as the board draws it (for snapshots: system menus do not render offscreen).
public struct GalleryMenuSheet: View {
    let highlighted: GalleryMenu.Item?

    public init(highlighted: GalleryMenu.Item? = .open) {
        self.highlighted = highlighted
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Menu.radius, style: .continuous)
        VStack(spacing: T.Menu.rowSpacing) {
            ForEach(Array(GalleryMenu.groups.enumerated()), id: \.offset) { index, group in
                if index > 0 {
                    T.Menu.separator.color
                        .frame(height: T.Menu.separatorHeight)
                        .padding(.vertical, T.Menu.separatorMargin.vertical)
                        .padding(.horizontal, T.Menu.separatorMargin.horizontal)
                }
                ForEach(group, id: \.self) { item in
                    MenuSheetRow(title: item.title, shortcut: item.shortcut, isHighlighted: item == highlighted,
                                 isDestructive: item.isDestructive)
                }
            }
        }
        .padding(T.Menu.padding)
        .frame(width: T.Menu.width)
        .background {
            shape.fill(T.Menu.fill.color)
                .overlay(shape.strokeBorder(T.Menu.stroke.color, lineWidth: T.Menu.strokeWidth))
        }
    }
}

/// A menu row as the boards draw one: the title, the shortcut at the end.
public struct MenuSheetRow: View {
    let title: String
    let shortcut: String
    let isHighlighted: Bool
    let isDestructive: Bool
    let isEnabled: Bool

    public init(title: String, shortcut: String, isHighlighted: Bool = false, isDestructive: Bool = false, isEnabled: Bool = true) {
        self.title = title
        self.shortcut = shortcut
        self.isHighlighted = isHighlighted
        self.isDestructive = isDestructive
        self.isEnabled = isEnabled
    }

    public var body: some View {
        HStack(spacing: T.Menu.rowGap) {
            Text(title)
                .foregroundStyle(isDestructive ? T.Accent.negative.color
                    : isEnabled ? T.Neutral.text.color : T.Neutral.textSecondary.color)
            Spacer(minLength: 0)
            Text(shortcut)
                .monospacedDigit()
                .foregroundStyle(isHighlighted ? T.Neutral.text.color : T.Neutral.textSecondary.color)
        }
        .pendaType(T.Typeface.value)
        .lineLimit(1)
        .padding(.horizontal, T.Menu.rowPadding)
        .frame(height: T.Menu.rowHeight)
        .background(isHighlighted ? T.Menu.selection.color : Color.clear,
                    in: RoundedRectangle(cornerRadius: T.Menu.rowRadius, style: .continuous))
    }
}

// MARK: - Spec

/// What the Gallery shows (Gallery, GalleryMany, GalleryEmpty, GalleryMenu, GalleryRename,
/// GalleryDelete boards).
public struct GallerySpec {
    public struct Item: Identifiable {
        public let id: String
        public let name: String
        /// "Water, Today".
        public let detail: String
        public let picture: CGImage?

        public init(id: String, name: String, detail: String, picture: CGImage?) {
            self.id = id
            self.name = name
            self.detail = detail
            self.picture = picture
        }
    }

    public var items: [Item]
    public var selected: String?
    /// The artwork being renamed and the field's text.
    public var renaming: (id: String, text: String)?
    /// The delete confirm, when one is up.
    public var confirm: ConfirmSpec?
    /// Draws the item menu open on an artwork at a point in its tile, where it was right-clicked
    /// (snapshots: the app's menu is the system's).
    public var menuShown: (id: String, at: CGPoint)?

    /// The grid in a scroll view (the app); false lays it out whole, for offscreen snapshots,
    /// which do not draw a scroll view's content.
    public var scrolls = true

    public var newCanvas: @MainActor () -> Void = {}
    public var select: @MainActor (String?) -> Void = { _ in }
    public var perform: @MainActor (GalleryMenu.Item, String) -> Void = { _, _ in }
    public var editName: @MainActor (String) -> Void = { _ in }
    public var commitRename: @MainActor () -> Void = {}
    public var cancelRename: @MainActor () -> Void = {}

    public init(items: [Item], selected: String? = nil) {
        self.items = items
        self.selected = selected
    }

    /// "6 pieces", "1 piece".
    public static func count(_ count: Int) -> String { count == 1 ? "1 piece" : "\(count) pieces" }
}

// MARK: - The Gallery

/// The Gallery: the brand pill and New canvas over the artworks, three to a row, newest first; or
/// GalleryEmpty's mark, line and New canvas when there are none. Click selects, double-click
/// opens; right-click or the … button open the item menu.
public struct GalleryView: View {
    let spec: GallerySpec
    @FocusState private var fieldFocused: Bool

    public init(spec: GallerySpec) {
        self.spec = spec
    }

    public var body: some View {
        ZStack(alignment: .top) {
            T.Surface.window.color
            if spec.items.isEmpty {
                empty
            } else {
                grid
            }
            bars
        }
        .overlay {
            if let confirm = spec.confirm {
                ConfirmDialog(spec: confirm)
                    .transition(.opacity)
            }
        }
        .animation(T.Motion.panel, value: spec.confirm?.title)
        .background(selectionKeys)
    }

    private var bars: some View {
        HStack(alignment: .top) {
            Bar {
                WindowButtons()
                PendaIcon.brandPenda.image
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: T.Layout.logo, height: T.Layout.logo)
                    .foregroundStyle(T.Neutral.text.color)
                    .padding(.leading, T.Gallery.brandLeading - T.Layout.barPadding)
                    .accessibilityHidden(true)
                Text("Penda")
                    .pendaType(T.Typeface.brand)
                    .foregroundStyle(T.Neutral.text.color)
                    .padding(.leading, T.Gallery.brandTextPadding.leading)
                    .padding(.trailing, T.Gallery.brandTextPadding.trailing)
            }
            Spacer(minLength: 0)
            Bar {
                // The board's Search and Settings come with their steps (hidden until then).
                NewCanvasButton(action: spec.newCanvas)
            }
        }
        .padding(T.Layout.windowMargin)
    }

    private var empty: some View {
        VStack(spacing: T.Gallery.emptyGap) {
            PendaMark().frame(width: T.Gallery.emptyMark, height: T.Gallery.emptyMark)
            VStack(spacing: T.Gallery.emptyTextGap) {
                Text("No artworks yet")
                    .pendaType(T.Typeface.galleryTitle)
                    .foregroundStyle(T.Neutral.text.color)
                Text("Your pieces will live here. Start with a first canvas.")
                    .pendaType(T.Typeface.galleryLine)
                    .foregroundStyle(T.Neutral.textSecondary.color)
            }
            .multilineTextAlignment(.center)
            NewCanvasButton(action: spec.newCanvas)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, T.Gallery.emptyTop)
    }

    @ViewBuilder private var grid: some View {
        if spec.scrolls {
            ScrollView(.vertical) { gridContent }
                .scrollIndicators(.automatic)
                .contentShape(Rectangle())
                .onTapGesture { spec.select(nil) }
        } else {
            Color.clear
                .overlay(alignment: .top) { gridContent.fixedSize(horizontal: false, vertical: true) }
                .clipped()
        }
    }

    private var gridContent: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: T.Gallery.headerGap) {
                    Text("Your artworks")
                        .pendaType(T.Typeface.galleryTitle)
                        .foregroundStyle(T.Neutral.text.color)
                    Text(GallerySpec.count(spec.items.count))
                        .pendaType(T.Typeface.body)
                        .foregroundStyle(T.Neutral.textSecondary.color)
                }
                .padding(.top, T.Gallery.headerTop)
                .frame(height: T.Gallery.gridTop, alignment: .top)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: T.Gallery.columnGap, alignment: .top),
                                         count: T.Gallery.columns),
                          alignment: .leading, spacing: T.Gallery.rowGap) {
                    ForEach(spec.items) { item in
                        tile(item)
                            .zIndex(spec.menuShown?.id == item.id ? 1 : 0)
                    }
                }
                .padding(.bottom, T.Gallery.sideMargin)
            }
            .padding(.horizontal, T.Gallery.sideMargin)
    }

    private func tile(_ item: GallerySpec.Item) -> some View {
        let isSelected = spec.selected == item.id
        let renaming = spec.renaming?.id == item.id ? spec.renaming : nil
        let shape = RoundedRectangle(cornerRadius: T.Gallery.tileRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: renaming == nil ? T.Gallery.captionGap : T.Gallery.renamingCaptionGap) {
            Color.clear
                .aspectRatio(T.Gallery.tileAspect, contentMode: .fit)
                .overlay {
                    if let picture = item.picture {
                        Image(decorative: picture, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    }
                }
                .background(T.Surface.field.color)
                .clipShape(shape)
                .overlay {
                    if isSelected {
                        shape.strokeBorder(T.Stroke.strong.gradient.linear, lineWidth: T.Gallery.selectedStroke)
                    } else {
                        shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let menu = spec.menuShown, menu.id == item.id {
                        GalleryMenuSheet()
                            .fixedSize()
                            .offset(x: menu.at.x, y: menu.at.y)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(shape)
                .onTapGesture(count: 2) { spec.perform(.open, item.id) }
                .onTapGesture { spec.select(item.id) }
                .contextMenu { menuItems(for: item.id) }
                .accessibilityElement()
                .accessibilityLabel("\(item.name), \(item.detail)")
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            if let renaming {
                HStack(spacing: T.Gallery.fieldGap) {
                    TextField("Artwork name", text: Binding(get: { renaming.text }, set: { spec.editName($0) }))
                        .textFieldStyle(.plain)
                        .pendaType(T.Typeface.item)
                        .foregroundStyle(T.Neutral.text.color)
                        .focused($fieldFocused)
                        .onSubmit { spec.commitRename() }
                        .onExitCommand { spec.cancelRename() }
                        .padding(.horizontal, T.Gallery.fieldPadding)
                        .frame(height: T.Gallery.fieldHeight)
                        .background {
                            let field = RoundedRectangle(cornerRadius: T.Radius.inner, style: .continuous)
                            field.fill(T.Surface.field.color)
                                .overlay(field.strokeBorder(T.Stroke.strong.gradient.linear, lineWidth: T.Stroke.soft.width))
                        }
                        .onAppear { fieldFocused = true }
                    Text(item.detail)
                        .pendaType(T.Typeface.note)
                        .foregroundStyle(T.Neutral.textSecondary.color)
                        .lineLimit(1)
                        .fixedSize()
                }
            } else {
                // The name and line share a baseline; the … button is centred on that line (step
                // 4.8: on the baseline by its bottom edge it rode higher than the text).
                HStack(alignment: .center) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.name)
                            .pendaType(T.Typeface.tileName)
                            .foregroundStyle(T.Neutral.text.color)
                            .lineLimit(1)
                        Spacer(minLength: T.Gallery.captionGap)
                        Text(item.detail)
                            .pendaType(T.Typeface.note)
                            .foregroundStyle(T.Neutral.textSecondary.color)
                            .lineLimit(1)
                    }
                    Menu {
                        menuItems(for: item.id)
                    } label: {
                        PendaIcon.more.image
                            .resizable()
                            .frame(width: T.Layout.icon, height: T.Layout.icon)
                            .foregroundStyle(T.Neutral.textSecondary.color)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .hoverFill(Circle())
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("\(item.name) actions")
                }
                .padding(.horizontal, T.Gallery.captionPadding)
            }
        }
    }

    @ViewBuilder private func menuItems(for id: String) -> some View {
        ForEach(Array(GalleryMenu.groups.enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            ForEach(group, id: \.self) { item in
                Button(item.title, role: item.isDestructive ? .destructive : nil) { spec.perform(item, id) }
                    .keyboardShortcut(item.keyboardShortcut)
            }
        }
    }

    /// The menu's shortcuts on the selected artwork (no rename's Return while a name is edited).
    private var selectionKeys: some View {
        ZStack {
            if let id = spec.selected, spec.renaming == nil, spec.confirm == nil {
                ForEach(GalleryMenu.Item.allCases, id: \.self) { item in
                    if let shortcut = item.keyboardShortcut {
                        Button(item.title) { spec.perform(item, id) }
                            .keyboardShortcut(shortcut)
                    }
                }
            }
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}

/// The white New canvas button (Gallery, GalleryEmpty): the plus and its label in Base.
struct NewCanvasButton: View {
    let action: @MainActor () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
        Button(action: action) {
            HStack(spacing: T.Gallery.buttonGap) {
                PendaIcon.add.image
                    .resizable()
                    .frame(width: T.Gallery.buttonIcon, height: T.Gallery.buttonIcon)
                Text("New canvas")
                    .pendaType(T.Typeface.label)
                    .lineLimit(1)
            }
            .foregroundStyle(T.Neutral.base.color)
            .padding(.horizontal, T.Gallery.buttonPadding)
            .frame(height: T.Layout.iconButton)
            .background(T.Neutral.text.color, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(PendaButtonStyle.control(onLight: true))
    }
}
