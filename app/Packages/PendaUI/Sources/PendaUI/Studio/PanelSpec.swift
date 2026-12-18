import SwiftUI

private typealias T = PendaTokens

/// A tool panel's content (step 4.2): a header and its controls, each bound to a setting or
/// shown unwired (no setter) where the engine has no parameter for it yet.
public struct PanelSpec: Identifiable {
    public let id: String
    public let title: String
    public let icon: PendaIcon
    public let controls: [PanelControl]

    public init(id: String, title: String, icon: PendaIcon, controls: [PanelControl]) {
        self.id = id
        self.title = title
        self.icon = icon
        self.controls = controls
    }

    /// The panel's height: padding and stroke, the header, each control and the gaps between.
    public var height: CGFloat {
        let content = controls.reduce(T.Typeface.heading.lineHeight) { $0 + T.Control.groupGap + $1.height }
        return content + 2 * (T.Panel.toolPadding + T.Layout.panelStroke)
    }
}

/// One group of a panel.
public enum PanelControl {
    /// Sliders stacked 12 px apart.
    case sliders([SliderSpec])
    case choice(ChoiceSpec)
    case toggle(ToggleSpec)

    /// Every control in the group, by label, and whether a setter is bound.
    public var bindings: [(label: String, isWired: Bool)] {
        switch self {
        case let .sliders(sliders): sliders.map { ($0.label, $0.set != nil) }
        case let .choice(choice): [(choice.label, choice.select != nil)]
        case let .toggle(toggle): [(toggle.label, toggle.set != nil)]
        }
    }

    var height: CGFloat {
        switch self {
        case let .sliders(sliders):
            CGFloat(sliders.count) * T.Control.sliderHeight + CGFloat(max(sliders.count - 1, 0)) * T.Control.stackGap
        case let .choice(choice):
            choice.height
        case .toggle:
            T.Control.toggleRowHeight
        }
    }
}

/// A slider: a name, a fill from 0 to 1, a value as text.
public struct SliderSpec: Identifiable {
    public var id: String { label }
    public let label: String
    /// 0...1.
    public let fraction: Double
    public let valueText: String
    /// Sets the setting from a new fraction; nil when the control is not wired yet.
    public let set: (@MainActor (Double) -> Void)?

    public init(label: String, fraction: Double, valueText: String, set: (@MainActor (Double) -> Void)?) {
        self.label = label
        self.fraction = min(max(fraction, 0), 1)
        self.valueText = valueText
        self.set = set
    }
}

/// One of several options: a segmented control or a grid of tiles.
public struct ChoiceSpec {
    public enum Style: Equatable {
        case segmented
        /// Tiles in `columns` columns; a label above them when the group has one.
        case tiles(columns: Int, showsLabel: Bool)
    }

    public struct Option: Identifiable {
        public enum Mark {
            case none
            case icon(PendaIcon)
            /// A wide glyph (brush types, patterns).
            case glyph(PendaIcon)
            case swatch(ColorToken)
        }

        public let id: String
        public let title: String
        public let mark: Mark

        public init(id: String, title: String, mark: Mark = .none) {
            self.id = id
            self.title = title
            self.mark = mark
        }
    }

    public let label: String
    public let style: Style
    public let options: [Option]
    /// The option lit, nil for none.
    public let selected: String?
    public let select: (@MainActor (String) -> Void)?

    public init(label: String, style: Style, options: [Option], selected: String?, select: (@MainActor (String) -> Void)?) {
        self.label = label
        self.style = style
        self.options = options
        self.selected = selected
        self.select = select
    }

    var height: CGFloat {
        switch style {
        case .segmented:
            return T.Control.segmentHeight + 2 * T.Control.segmentPadding
        case let .tiles(columns, showsLabel):
            let rows = (options.count + columns - 1) / max(columns, 1)
            let tiles = CGFloat(rows) * T.Control.tileHeight + CGFloat(max(rows - 1, 0)) * T.Control.tileGap
            return tiles + (showsLabel ? T.Typeface.note.lineHeight + T.Control.labelGap : 0)
        }
    }
}

/// A switch with its name.
public struct ToggleSpec {
    public let label: String
    public let isOn: Bool
    public let set: (@MainActor (Bool) -> Void)?

    public init(label: String, isOn: Bool, set: (@MainActor (Bool) -> Void)?) {
        self.label = label
        self.isOn = isOn
        self.set = set
    }
}

/// A tool as the dock and All tools show it.
public struct ToolItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let icon: PendaIcon
    /// The key that selects it, as shown in All tools ("A", "⇧2"); nil for none.
    public let key: String?

    public init(id: String, name: String, icon: PendaIcon, key: String? = nil) {
        self.id = id
        self.name = name
        self.icon = icon
        self.key = key
    }
}

/// The All tools sheet: the material's name and its tools in the board's groups.
public struct AllToolsSpec {
    public struct Group: Identifiable {
        public var id: String { title }
        public let title: String
        public let items: [ToolItem]
        public init(title: String, items: [ToolItem]) {
            self.title = title
            self.items = items
        }
    }

    public let material: String
    public let groups: [Group]

    public init(material: String, groups: [Group]) {
        self.material = material
        self.groups = groups.filter { !$0.items.isEmpty }
    }

    /// The sheet's height: padding and stroke, the header, each group (label and tile rows).
    public var height: CGFloat {
        let A = T.AllTools.self
        let groupHeights = groups.map { group -> CGFloat in
            let rows = (group.items.count + A.columns - 1) / A.columns
            return T.Typeface.label.lineHeight + A.groupGap + CGFloat(rows) * A.tileHeight
                + CGFloat(max(rows - 1, 0)) * A.tileGap
        }
        let content = groupHeights.reduce(T.Typeface.heading.lineHeight) { $0 + A.sectionGap + $1 }
        return content + 2 * (A.padding + T.Layout.panelStroke)
    }
}

/// The marbling print sheet's actions (StudioMarblingPrint board).
public struct PrintSpec {
    public var backToBath: @MainActor () -> Void = {}
    public var ghostPrint: @MainActor () -> Void = {}
    public var keepPrint: @MainActor () -> Void = {}
    public init() {}
}
