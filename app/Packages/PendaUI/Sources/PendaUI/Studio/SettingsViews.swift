import SwiftUI

private typealias T = PendaTokens
private typealias S = T.Settings

// MARK: - Settings

/// Settings' sections (step 4.9). The board's one list (Quality, Show performance, First steps)
/// is General; Input, Canvas, Export and Interface hold the rest. Hands (step 4.10) sits after Input.
public enum SettingsTab: String, CaseIterable, Sendable {
    case general
    case input
    case hands
    case canvas
    case export
    case interface

    public var title: String {
        switch self {
        case .general: "General"
        case .input: "Input"
        // Step RP1: hand control ships as experimental.
        case .hands: "Hands (experimental)"
        case .canvas: "Canvas"
        case .export: "Export"
        case .interface: "Interface"
        }
    }
}

/// A setting's control.
public enum SettingsControl {
    /// Segments (Quality).
    case segmented(ChoiceSpec)
    /// A switch.
    case toggle(isOn: Bool, set: (@MainActor (Bool) -> Void)?)
    /// A button ("Replay guide", "Change…").
    case button(title: String, icon: PendaIcon?, run: (@MainActor () -> Void)?)
    /// A menu button showing the choice (the board's Camera button): its options in a menu.
    case menu(ChoiceSpec)

    /// Whether the control does something.
    public var isWired: Bool {
        switch self {
        case let .segmented(choice), let .menu(choice): choice.select != nil
        case let .toggle(_, set): set != nil
        case let .button(_, _, run): run != nil
        }
    }
}

/// One row: a name, a line under it, its control.
public struct SettingsRow: Identifiable {
    public let id: String
    public let title: String
    public let detail: String?
    public let control: SettingsControl

    public init(id: String, title: String, detail: String? = nil, control: SettingsControl) {
        self.id = id
        self.title = title
        self.detail = detail
        self.control = control
    }
}

/// The Settings dialog (Settings board).
public struct SettingsSpec {
    public var tab: SettingsTab
    public var rows: [SettingsRow]
    public var selectTab: @MainActor (SettingsTab) -> Void
    public var close: @MainActor () -> Void

    public init(tab: SettingsTab, rows: [SettingsRow], selectTab: @escaping @MainActor (SettingsTab) -> Void = { _ in },
                close: @escaping @MainActor () -> Void = {}) {
        self.tab = tab
        self.rows = rows
        self.selectTab = selectTab
        self.close = close
    }
}

/// A dialog over a blurred screen: the scrim, the panel fill and soft stroke, centred.
struct DialogFrame<Content: View>: View {
    let width: CGFloat
    var padding = EdgeInsets()
    /// UP1 (rule d): by default the bottom padding plus the buttons' Control radius.
    var radius: CGFloat? = nil
    var dismiss: (@MainActor () -> Void)?
    let label: String
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius ?? T.Radius.concentric(inset: padding.bottom), style: .continuous)
        ZStack {
            T.Stroke.scrim.color
                .contentShape(Rectangle())
                .onTapGesture { dismiss?() }
                .accessibilityHidden(true)
            content
                .foregroundStyle(T.Neutral.text.color)
                .padding(padding)
                .frame(width: width)
                .background {
                    shape.fill(T.Surface.sheet.color)
                        .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
                }
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityLabel(label)
        }
    }
}

/// Settings: the title and Close, the sections, the section's rows.
public struct SettingsDialog: View {
    let spec: SettingsSpec

    public init(spec: SettingsSpec) {
        self.spec = spec
    }

    public var body: some View {
        DialogFrame(width: S.width, padding: EdgeInsets(top: S.padding, leading: S.padding, bottom: S.padding, trailing: S.padding),
                    dismiss: spec.close, label: "Settings") {
            VStack(alignment: .leading, spacing: S.rowGap) {
                HStack {
                    Text("Settings").pendaType(T.Typeface.title).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    IconButton(icon: .close, label: "Close") { spec.close() }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.bottom, S.titleGap)
                SegmentedChoice(spec: ChoiceSpec(label: "Section", style: .segmented,
                                                 options: SettingsTab.allCases.map { .init(id: $0.rawValue, title: $0.title) },
                                                 selected: spec.tab.rawValue) { id in
                    if let tab = SettingsTab(rawValue: id) { spec.selectTab(tab) }
                })
                ForEach(spec.rows) { row in
                    SettingsRowView(row: row)
                }
            }
        }
    }
}

struct SettingsRowView: View {
    let row: SettingsRow

    var body: some View {
        HStack(spacing: S.controlGap) {
            VStack(alignment: .leading, spacing: S.textGap) {
                Text(row.title).pendaType(T.Typeface.item)
                if let detail = row.detail {
                    Text(detail).pendaType(T.Typeface.caption).foregroundStyle(T.Neutral.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .frame(minHeight: S.rowHeight)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var control: some View {
        switch row.control {
        case let .segmented(choice):
            SegmentedChoice(spec: choice).frame(width: S.segmentedWidth)
        case let .toggle(isOn, set):
            SettingsSwitch(label: row.title, isOn: isOn, set: set)
        case let .button(title, icon, run):
            SettingsButton(title: title, icon: icon) { run?() }
        case let .menu(choice):
            SettingsMenu(choice: choice)
        }
    }
}

/// The board's switch: 120 × 72 px, a 56 px knob 8 px in; Text when on, Control when off.
struct SettingsSwitch: View {
    let label: String
    let isOn: Bool
    let set: (@MainActor (Bool) -> Void)?

    var body: some View {
        Button { set?(!isOn) } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? T.Neutral.text.color : T.Surface.selected.color)
                Circle()
                    .fill(isOn ? T.Neutral.base.color : T.Neutral.text.color)
                    .frame(width: T.Control.switchKnob, height: T.Control.switchKnob)
                    .padding(T.Control.switchInset)
            }
            .frame(width: T.Control.switchSize.width, height: T.Control.switchSize.height)
            .contentShape(Capsule())
        }
        .buttonStyle(PendaButtonStyle(shape: Capsule(), onLight: isOn))
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// The board's Replay guide button: Control with the soft stroke, an icon before the word.
struct SettingsButton: View {
    let title: String
    let icon: PendaIcon?
    let run: @MainActor () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
        Button(action: run) {
            HStack(spacing: S.buttonGap) {
                if let icon {
                    icon.image.resizable().frame(width: S.buttonIcon, height: S.buttonIcon)
                }
                Text(title).pendaType(T.Typeface.label).lineLimit(1)
            }
            .foregroundStyle(T.Neutral.text.color)
            .padding(.horizontal, S.buttonPadding)
            .frame(height: T.Layout.iconButton)
            .background {
                shape.fill(T.Surface.selected.color)
                    .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
            }
            .contentShape(shape)
        }
        .buttonStyle(PendaButtonStyle.control())
        .fixedSize()
    }
}

/// The board's Camera button: Base with the soft stroke, the choice and a chevron; its options in
/// a menu.
struct SettingsMenu: View {
    let choice: ChoiceSpec
    @Environment(\.menusAsLabels) private var asLabel

    var body: some View {
        if asLabel {
            SettingsMenuLabel(title: choice.options.first { $0.id == choice.selected }?.title ?? "")
        } else {
            menu
        }
    }

    private var menu: some View {
        Menu {
            ForEach(choice.options) { option in
                Button { choice.select?(option.id) } label: {
                    if option.id == choice.selected {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            SettingsMenuLabel(title: choice.options.first { $0.id == choice.selected }?.title ?? "")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .hoverFill(RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous))
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(choice.label)
    }
}

/// A menu button's face (also drawn on its own for snapshots: system menus do not render
/// offscreen).
public struct SettingsMenuLabel: View {
    let title: String

    public init(title: String) {
        self.title = title
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
        HStack {
            Text(title).pendaType(T.Typeface.label).lineLimit(1)
            Spacer(minLength: T.Spacing.s12)
            PendaIcon.chevronDown.image.resizable().frame(width: S.menuIcon, height: S.menuIcon)
                .foregroundStyle(T.Neutral.textSecondary.color)
        }
        .foregroundStyle(T.Neutral.text.color)
        .padding(.leading, S.menuPadding.leading)
        .padding(.trailing, S.menuPadding.trailing)
        .frame(width: S.menuWidth, height: T.Layout.iconButton)
        .background {
            shape.fill(T.Surface.field.color)
                .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
        }
        .contentShape(shape)
    }
}

// MARK: - About

/// About Penda (About board): the mark, name and version, the line, credits and the font's
/// licence, the site, Close.
public struct AboutSpec {
    public var version: String
    public var lines: [String]
    public var links: [(title: String, open: @MainActor () -> Void)]
    public var close: @MainActor () -> Void

    public init(version: String, lines: [String], links: [(title: String, open: @MainActor () -> Void)] = [],
                close: @escaping @MainActor () -> Void = {}) {
        self.version = version
        self.lines = lines
        self.links = links
        self.close = close
    }

    /// "Version 1.0 (1)".
    public static func version(short: String?, build: String?) -> String {
        "Version \(short ?? "1.0") (\(build ?? "1"))"
    }
}

public struct AboutDialog: View {
    let spec: AboutSpec
    private typealias A = T.About

    public init(spec: AboutSpec) {
        self.spec = spec
    }

    public var body: some View {
        DialogFrame(width: A.width, padding: EdgeInsets(top: A.padding.top, leading: A.padding.sides, bottom: A.padding.bottom,
                                                        trailing: A.padding.sides),
                    radius: T.Radius.panel, dismiss: spec.close, label: "About Penda") {
            VStack(spacing: A.gap) {
                PendaMark().frame(width: A.mark, height: A.mark).accessibilityLabel("Penda")
                VStack(spacing: A.nameGap) {
                    Text("Penda").pendaType(T.Typeface.aboutName).accessibilityAddTraits(.isHeader)
                    Text(spec.version).pendaType(T.Typeface.aboutVersion, monospacedDigits: true)
                        .foregroundStyle(T.Neutral.textSecondary.color)
                }
                Text("Paint with real liquids, inks, paper and fabric.")
                    .pendaType(T.Typeface.aboutLine)
                    .foregroundStyle(T.Neutral.textSecondary.color)
                    .frame(maxWidth: A.lineWidth)
                VStack(spacing: T.Spacing.s12) {
                    ForEach(spec.lines, id: \.self) { line in
                        Text(line).pendaType(T.Typeface.caption).foregroundStyle(A.fine.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !spec.links.isEmpty {
                        HStack(spacing: T.Spacing.s28) {
                            ForEach(Array(spec.links.enumerated()), id: \.offset) { _, link in
                                Button(link.title) { link.open() }
                                    .buttonStyle(PendaButtonStyle.link)
                                    .pendaType(T.Typeface.caption)
                                    .foregroundStyle(T.Neutral.text.color)
                                    .underline()
                            }
                        }
                    }
                }
                .frame(maxWidth: A.lineWidth)
                SettingsButton(title: "Close", icon: nil) { spec.close() }
                    .keyboardShortcut(.defaultAction)
            }
            .multilineTextAlignment(.center)
        }
    }
}

// MARK: - Notice

/// A notice under the top bars (SlowMac board): an icon, its words, one action.
public struct NoticeSpec {
    public var icon: PendaIcon
    public var text: String
    public var action: ExportStatusSpec.Action
    /// A second, Text-filled button after it (CameraLost's Use mouse).
    public var primary: ExportStatusSpec.Action?

    public init(icon: PendaIcon, text: String, action: ExportStatusSpec.Action, primary: ExportStatusSpec.Action? = nil) {
        self.icon = icon
        self.text = text
        self.action = action
        self.primary = primary
    }
}

struct NoticePill: View {
    let spec: NoticeSpec
    private typealias N = T.Notice

    var body: some View {
        Bar(leading: N.leading - T.Layout.barPadding) {
            HStack(spacing: N.gap) {
                HStack(spacing: N.iconGap) {
                    spec.icon.image.resizable().frame(width: N.icon, height: N.icon)
                    Text(spec.text).pendaType(T.Typeface.item).lineLimit(1)
                }
                HStack(spacing: N.buttonGap) {
                    SettingsButton(title: spec.action.title, icon: nil, run: spec.action.run)
                    if let primary = spec.primary {
                        ExportButton(action: primary, style: .primary).fixedSize()
                    }
                }
            }
            .foregroundStyle(T.Neutral.text.color)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

// MARK: - Glass

/// Glass (Guide, FullScreen): the fill over the blurred canvas, a thin white stroke.
struct GlassBackground<S: InsettableShape>: View {
    let shape: S

    var body: some View {
        shape.fill(.ultraThinMaterial)
            .overlay(shape.fill(T.Glass.fill.color))
            .overlay(shape.strokeBorder(T.Glass.stroke.color, lineWidth: T.Glass.strokeWidth))
            .environment(\.colorScheme, .dark)
    }
}

public extension EnvironmentValues {
    /// Menu buttons drawn as their face alone (snapshots: system menus do not render offscreen).
    @Entry var menusAsLabels = false
}

extension EnvironmentValues {
    /// Bars drawn on glass (full screen, FullScreenNear) instead of Raised.
    @Entry var barsOnGlass = false
}

// MARK: - Guide

/// The first-run guide's pill (Guide to GuideDone boards).
public struct GuideSpec {
    public enum Place: Sendable, Equatable {
        /// Its top at this share of the window's height.
        case top(CGFloat)
        /// Just over the dock (Pick another ink, pointing at the inks).
        case overDock
    }

    public enum Kind {
        /// A step: its words, a key before them or an icon, the step and how many, Skip.
        case step(text: String, key: String?, icon: PendaIcon?, number: Int, count: Int, skip: @MainActor () -> Void)
        /// You are all set, with Start creating.
        case done(start: @MainActor () -> Void)
    }

    public var kind: Kind
    public var place: Place
    /// Step RP1: a second, quieter line under a step's words (the hands guide's first step).
    public var note: String?

    public init(kind: Kind, place: Place, note: String? = nil) {
        self.kind = kind
        self.place = place
        self.note = note
    }
}

struct GuidePill: View {
    let spec: GuideSpec
    /// Step DK1: the dock is above the pill, so a down arrow (to the dock) points up.
    var arrowsUp = false
    private typealias G = T.Guide

    var body: some View {
        switch spec.kind {
        case let .step(text, key, icon, number, count, skip):
            HStack(spacing: key == nil && icon == nil && number == 1 ? G.firstGap : G.gap) {
                HStack(spacing: G.iconGap) {
                    if let key {
                        Text(key)
                            .pendaType(T.Typeface.status)
                            .padding(.horizontal, G.keyPadding)
                            .frame(minWidth: G.keyMinWidth, minHeight: G.keyHeight)
                            .background {
                                let shape = RoundedRectangle(cornerRadius: G.keyRadius, style: .continuous)
                                shape.fill(G.keyFill.color)
                                    .overlay(shape.strokeBorder(G.keyStroke.color, lineWidth: T.Glass.strokeWidth))
                            }
                            .padding(.trailing, G.keyTrailing)
                    }
                    if let icon {
                        icon.image.resizable().frame(width: G.icon, height: G.icon)
                            .rotationEffect(arrowsUp && icon == .arrowDown ? .degrees(180) : .zero)
                    }
                    if let note = spec.note {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(text).pendaType(T.Typeface.tileName).lineLimit(1)
                            Text(note).pendaType(T.Typeface.note).foregroundStyle(G.doneLine.color).lineLimit(1)
                        }
                    } else {
                        Text(text).pendaType(T.Typeface.tileName).lineLimit(1)
                    }
                }
                HStack(spacing: G.dotGap) {
                    ForEach(1...max(count, 1), id: \.self) { index in
                        Capsule()
                            .fill(index == number ? T.Neutral.text.color : G.dotOff.color)
                            .frame(width: index == number ? G.dotCurrent : G.dot, height: G.dot)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("Step \(number) of \(count)")
                Button(action: skip) {
                    Text("Skip").pendaType(T.Typeface.swatch)
                        .padding(.horizontal, G.skipPadding)
                        .frame(height: G.skipHeight)
                        .background(Capsule().fill(G.skipFill.color))
                        .contentShape(Capsule())
                }
                .buttonStyle(PendaButtonStyle(shape: Capsule()))
            }
            .foregroundStyle(T.Neutral.text.color)
            .padding(.leading, G.padding.leading)
            .padding(.trailing, G.padding.trailing)
            .padding(.vertical, spec.note == nil ? 0 : G.notePadding)
            .frame(minHeight: G.height)
            .background(GlassBackground(shape: Capsule()))
            .fixedSize()
            .accessibilityElement(children: .contain)
        case let .done(start):
            HStack(spacing: G.doneGap) {
                HStack(spacing: G.iconGap) {
                    PendaIcon.done.image.resizable().frame(width: G.doneIcon, height: G.doneIcon)
                    Text("You are all set").pendaType(T.Typeface.tileName)
                }
                Text("Replay the guide any time in Settings").pendaType(T.Typeface.note).foregroundStyle(G.doneLine.color)
                Button(action: start) {
                    Text("Start creating").pendaType(T.Typeface.label)
                        .foregroundStyle(T.Neutral.base.color)
                        .padding(.horizontal, G.doneButtonPadding)
                        .frame(height: T.Layout.iconButton)
                        .background(Capsule().fill(T.Neutral.text.color))
                        .contentShape(Capsule())
                }
                .buttonStyle(PendaButtonStyle(shape: Capsule(), onLight: true))
                .keyboardShortcut(.defaultAction)
            }
            .lineLimit(1)
            .foregroundStyle(T.Neutral.text.color)
            .padding(.leading, G.donePadding.leading)
            .padding(.trailing, G.donePadding.trailing)
            .frame(height: G.doneHeight)
            .background(GlassBackground(shape: Capsule()))
            .fixedSize()
            .accessibilityElement(children: .contain)
        }
    }

    /// The pill's top in a window `height` tall, kept clear of the dock. Step DK1: with the dock on
    /// top, over the dock means just under it, and a pill at the top stays under the dock's row
    /// and the status pill's.
    static func top(_ place: GuideSpec.Place, window height: CGFloat, pillHeight: CGFloat, dock: DockRow = .bottom) -> CGFloat {
        if dock.isTop {
            switch place {
            case .overDock:
                return StudioGeometry.dockTop(dock, window: .zero) + T.Layout.barHeight + G.overDock
            case let .top(share):
                let highest = StudioGeometry.band + StudioGeometry.hudShift(dock)
                return max(highest, min(share * height, height - T.Layout.windowMargin - pillHeight))
            }
        }
        let dockTop = height - T.Layout.windowMargin - T.Layout.barHeight
        switch place {
        case .overDock:
            return dockTop - G.overDock - pillHeight
        case let .top(share):
            return max(StudioGeometry.band, min(share * height, dockTop - T.Layout.panelGap - pillHeight))
        }
    }
}

// MARK: - Full screen

/// Where the pointer is in full screen (FullScreen, FullScreenNear boards).
public enum FullScreenReveal: Sendable, Equatable {
    /// Away from the edges: the canvas alone, the dock and hands as small pills.
    case rest
    /// Near the top edge: the top bars come back.
    case top
    /// Near the bottom edge: the dock and the hands chip come back.
    case bottom

    /// The reveal for the pointer at `point` in a window `window` in size: within a bar's band
    /// (margin, bar, gap) of the top or bottom edge; nil pointer (outside the window): at rest.
    /// Step FT2: with the dock on top the top edge's band reaches under the dock's second row, so
    /// the dock stays while the pointer is on it.
    public static func reveal(pointer point: CGPoint?, window: CGSize, dock: DockPosition = .bottom) -> FullScreenReveal {
        guard let point else { return .rest }
        let top = dock == .top ? StudioGeometry.topBand(.secondRow) : StudioGeometry.band
        if point.y <= top { return .top }
        if point.y >= window.height - StudioGeometry.band { return .bottom }
        return .rest
    }
}

/// The dock at rest in full screen: the tool and the ink, small, on glass.
struct MiniDock: View {
    let tool: PendaIcon?
    let ink: Color
    private typealias F = T.FullScreen

    var body: some View {
        HStack(spacing: F.miniGap) {
            if let tool {
                tool.image.resizable().frame(width: F.miniToolIcon, height: F.miniToolIcon)
                    .foregroundStyle(T.Neutral.base.color)
                    .frame(width: F.miniItem, height: F.miniItem)
                    .background(Circle().fill(T.Neutral.text.color))
            }
            Circle().fill(ink)
                .overlay(Circle().strokeBorder(T.Neutral.text.color, lineWidth: F.miniInkRing))
                .frame(width: F.miniInk, height: F.miniInk)
                .frame(width: F.miniItem, height: F.miniItem)
        }
        .padding(F.miniPadding)
        .frame(height: F.miniHeight)
        .background(GlassBackground(shape: Capsule()))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tools, minimised")
    }
}

/// The hands chip at rest in full screen (FullScreen, HandNotSeen): a hand not seen dims.
struct MiniHands: View {
    let spec: HandsChipSpec
    private typealias F = T.FullScreen

    var body: some View {
        HStack(spacing: F.miniHandsGap) {
            ForEach(spec.order, id: \.hand) { item in
                hand(item.state, mirrored: item.mirrored, label: item.hand)
            }
        }
        .padding(F.miniPadding)
        .frame(height: F.miniHeight)
        .background(GlassBackground(shape: Capsule()))
        .fixedSize()
    }

    private func hand(_ state: HandState, mirrored: Bool, label: String) -> some View {
        PendaIcon.hand.image.resizable()
            .frame(width: F.miniHand, height: F.miniHand)
            .scaleEffect(x: mirrored ? -1 : 1, y: 1)
            .foregroundStyle(HandsChip.colour(state))
            .frame(width: F.miniItem, height: F.miniItem)
            .accessibilityElement()
            .accessibilityLabel(HandsChip.label(label, state))
    }
}
