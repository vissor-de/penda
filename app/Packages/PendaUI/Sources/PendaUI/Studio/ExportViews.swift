import CoreGraphics
import SwiftUI

private typealias T = PendaTokens
private typealias E = T.Export

/// The Export sheet's sections (Export board's tabs). Video is cut from v1, so it is not shown.
public enum ExportTab: String, CaseIterable, Sendable, Codable {
    case image
    case print
    case machine

    public var title: String {
        switch self {
        case .image: "Image"
        case .print: "Print"
        case .machine: "Machine"
        }
    }
}

/// A group of the sheet's controls: a label over a control, or controls on their own (sliders and
/// switches carry their names).
public struct ExportGroup: Identifiable {
    public let id: String
    public let label: String?
    public let control: PanelControl

    public init(id: String, label: String? = nil, control: PanelControl) {
        self.id = id
        self.label = label
        self.control = control
    }
}

/// The Export sheet (Export, ExportPrint, ExportMachine boards).
public struct ExportSheetSpec {
    public enum Preview {
        /// The picture as it will be (Image), or a relief or plot (Machine).
        case picture(CGImage?)
        /// The print on its paper (ExportPrint): the paper's width over height, and the picture's
        /// rectangle on it in shares of the paper (0...1, top-left origin).
        case paper(CGImage?, aspect: CGFloat, picture: CGRect)
    }

    public var tab: ExportTab
    public var preview: Preview
    /// The file's name and what it will be ("3840 × 2160 px, about 24 MB").
    public var fileName: String
    public var detail: String
    /// Where it goes ("Pictures › Penda").
    public var folder: String
    public var groups: [ExportGroup]
    /// A line under the controls (ExportPrint's note), with its dot's colour.
    public var note: String?
    public var exportTitle: String
    public var canExport: Bool
    public var selectTab: @MainActor (ExportTab) -> Void
    public var changeFolder: @MainActor () -> Void
    public var close: @MainActor () -> Void
    public var export: @MainActor () -> Void

    public init(tab: ExportTab, preview: Preview, fileName: String, detail: String, folder: String, groups: [ExportGroup],
                note: String? = nil, exportTitle: String, canExport: Bool = true,
                selectTab: @escaping @MainActor (ExportTab) -> Void = { _ in },
                changeFolder: @escaping @MainActor () -> Void = {}, close: @escaping @MainActor () -> Void = {},
                export: @escaping @MainActor () -> Void = {}) {
        self.tab = tab
        self.preview = preview
        self.fileName = fileName
        self.detail = detail
        self.folder = folder
        self.groups = groups
        self.note = note
        self.exportTitle = exportTitle
        self.canExport = canExport
        self.selectTab = selectTab
        self.changeFolder = changeFolder
        self.close = close
        self.export = export
    }
}

/// An export's progress, result or the quit confirm (ExportProgress, ExportDone, ExportFailed,
/// QuitExporting boards).
public struct ExportStatusSpec {
    public enum Kind: Equatable {
        /// Running: the share done and the time left ("About 1 minute left").
        case progress(Double, remaining: String)
        case done
        case failed
        case quit
    }

    public struct Action {
        public let title: String
        public let icon: PendaIcon?
        public let run: @MainActor () -> Void

        public init(_ title: String, icon: PendaIcon? = nil, run: @escaping @MainActor () -> Void) {
            self.title = title
            self.icon = icon
            self.run = run
        }
    }

    public var kind: Kind
    public var picture: CGImage?
    public var title: String
    public var message: String
    /// The Control-filled action (Cancel export, Show in Finder, Close, Keep Penda open).
    public var secondary: Action?
    /// The Text-filled one (Done, Try again), or Negative for Quit anyway.
    public var primary: Action?

    public init(kind: Kind, picture: CGImage? = nil, title: String, message: String, secondary: Action? = nil,
                primary: Action? = nil) {
        self.kind = kind
        self.picture = picture
        self.title = title
        self.message = message
        self.secondary = secondary
        self.primary = primary
    }
}

/// The Export sheet: title and close, the sections, the preview beside the controls, Cancel and
/// the export button.
struct ExportSheet: View {
    let spec: ExportSheetSpec

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.sheet, style: .continuous)
        ZStack {
            T.Stroke.scrim.color
                .contentShape(Rectangle())
                .onTapGesture { spec.close() }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: E.gap) {
                HStack {
                    Text("Export").pendaType(T.Typeface.title).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    IconButton(icon: .close, label: "Close") { spec.close() }
                        .keyboardShortcut(.cancelAction)
                }
                SegmentedChoice(spec: ChoiceSpec(label: "Export", style: .segmented,
                                                 options: ExportTab.allCases.map { .init(id: $0.rawValue, title: $0.title) },
                                                 selected: spec.tab.rawValue) { id in
                    if let tab = ExportTab(rawValue: id) { spec.selectTab(tab) }
                })
                HStack(alignment: .top, spacing: E.columnGap) {
                    VStack(alignment: .leading, spacing: E.infoGap) {
                        preview
                        HStack(alignment: .firstTextBaseline) {
                            Text(spec.fileName).pendaType(T.Typeface.section).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: T.Spacing.s12)
                            Text(spec.detail).pendaType(T.Typeface.note).foregroundStyle(T.Neutral.textSecondary.color)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, E.infoPadding)
                        HStack(alignment: .firstTextBaseline) {
                            Text("In \(spec.folder)").pendaType(T.Typeface.note).foregroundStyle(T.Neutral.textSecondary.color)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: T.Spacing.s12)
                            Button("Change…") { spec.changeFolder() }
                                .buttonStyle(PendaButtonStyle.link)
                                .pendaType(T.Typeface.note)
                                .foregroundStyle(T.Neutral.text.color)
                        }
                        .padding(.horizontal, E.infoPadding)
                    }
                    .frame(width: E.preview.width)
                    VStack(alignment: .leading, spacing: E.controlGap) {
                        ForEach(spec.groups) { group in
                            VStack(alignment: .leading, spacing: E.groupLabelGap) {
                                if let label = group.label {
                                    Text(label).pendaType(T.Typeface.note).foregroundStyle(T.Neutral.textSecondary.color)
                                }
                                PanelControlView(control: group.control)
                            }
                        }
                        if let note = spec.note {
                            HStack(spacing: E.noteGap) {
                                Circle().fill(T.Accent.yellow.color).frame(width: E.noteDot, height: E.noteDot)
                                Text(note).pendaType(T.Typeface.note).foregroundStyle(T.Neutral.textSecondary.color)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                HStack(spacing: T.Dialog.buttonGap) {
                    Spacer(minLength: 0)
                    ExportButton(action: ExportStatusSpec.Action("Cancel", run: spec.close), style: .secondary)
                    ExportButton(action: ExportStatusSpec.Action(spec.exportTitle, icon: .download, run: spec.export),
                                 style: .primary)
                        .disabled(!spec.canExport)
                        .opacity(spec.canExport ? 1 : 0.5)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .foregroundStyle(T.Neutral.text.color)
            .padding(E.padding)
            .frame(width: E.width)
            .background {
                shape.fill(T.Surface.sheet.color)
                    .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityLabel("Export")
        }
    }

    @ViewBuilder private var preview: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
        switch spec.preview {
        case let .picture(image):
            Color.clear
                .frame(width: E.preview.width, height: E.preview.height)
                .overlay {
                    if let image {
                        Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    }
                }
                .background(T.Surface.field.color)
                .clipShape(shape)
                .accessibilityLabel("Preview of \(spec.fileName)")
        case let .paper(image, aspect, picture):
            let paper = aspect >= E.paperMax.width / E.paperMax.height
                ? CGSize(width: E.paperMax.width, height: E.paperMax.width / aspect)
                : CGSize(width: E.paperMax.height * aspect, height: E.paperMax.height)
            ZStack(alignment: .topLeading) {
                E.paper.color
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.high)
                        .frame(width: paper.width * picture.width, height: paper.height * picture.height)
                        .offset(x: paper.width * picture.minX, y: paper.height * picture.minY)
                }
            }
            .frame(width: paper.width, height: paper.height)
            .clipped()
            .frame(width: E.preview.width, height: E.preview.height)
            .background(T.Surface.field.color, in: shape)
            .accessibilityLabel("Print preview of \(spec.fileName)")
        }
    }
}

/// A dialog's button: Control with the soft stroke, Text-filled, or Negative.
struct ExportButton: View {
    enum Style { case secondary, primary, destructive }
    let action: ExportStatusSpec.Action
    let style: Style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
        Button(action: action.run) {
            HStack(spacing: E.buttonGap) {
                if let icon = action.icon {
                    icon.image.resizable().frame(width: E.buttonIcon, height: E.buttonIcon)
                }
                Text(action.title).pendaType(T.Typeface.label)
            }
            .foregroundStyle(style == .secondary ? T.Neutral.text.color : T.Neutral.base.color)
            .padding(.horizontal, style == .destructive ? T.Dialog.buttonPadding.primary : T.Dialog.buttonPadding.secondary)
            .frame(height: T.Layout.iconButton)
            .background {
                switch style {
                case .secondary:
                    shape.fill(T.Surface.selected.color)
                        .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
                case .primary: shape.fill(T.Neutral.text.color)
                case .destructive: shape.fill(T.Accent.negative.color)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(PendaButtonStyle.control(onLight: style == .primary))
    }
}

/// An export's progress, its result, or the quit confirm.
struct ExportStatusDialog: View {
    let spec: ExportStatusSpec

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.dialog, style: .continuous)
        ZStack {
            T.Stroke.scrim.color.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: T.Dialog.gap) {
                if let picture = spec.picture, spec.kind != .quit {
                    Color.clear
                        .frame(height: E.statusPicture)
                        .frame(maxWidth: .infinity)
                        .overlay {
                            Image(decorative: picture, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous))
                        .accessibilityHidden(true)
                }
                HStack(spacing: E.badgeGap) {
                    if let icon = badge {
                        let badgeShape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
                        icon.image.resizable().frame(width: E.badgeIcon, height: E.badgeIcon)
                            .frame(width: E.badge, height: E.badge)
                            .background {
                                badgeShape.fill(T.Surface.selected.color)
                                    .overlay(badgeShape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
                            }
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: E.textGap) {
                        Text(spec.title).pendaType(T.Typeface.statusTitle).accessibilityAddTraits(.isHeader)
                        Text(spec.message).pendaType(T.Typeface.dialogBody).foregroundStyle(T.Neutral.textSecondary.color)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if case let .progress(fraction, remaining) = spec.kind {
                    VStack(spacing: E.progressGap) {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(T.Surface.selected.color)
                                Capsule().fill(T.Neutral.text.color)
                                    .frame(width: proxy.size.width * min(max(fraction, 0), 1))
                            }
                        }
                        .frame(height: E.progressHeight)
                        HStack {
                            Text("\(Int((fraction * 100).rounded(.down)))%").monospacedDigit()
                            Spacer(minLength: 0)
                            Text(remaining)
                        }
                        .pendaType(T.Typeface.caption)
                        .foregroundStyle(T.Neutral.textSecondary.color)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Export progress")
                    .accessibilityValue("\(Int(fraction * 100)) percent, \(remaining)")
                }
                HStack(spacing: T.Dialog.buttonGap) {
                    Spacer(minLength: 0)
                    if let secondary = spec.secondary {
                        ExportButton(action: secondary, style: .secondary).keyboardShortcut(.cancelAction)
                    }
                    if let primary = spec.primary {
                        ExportButton(action: primary, style: spec.kind == .quit ? .destructive : .primary)
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .foregroundStyle(T.Neutral.text.color)
            .padding(T.Dialog.padding)
            .frame(width: spec.kind == .quit ? E.quitWidth : E.statusWidth)
            .background {
                shape.fill(T.Surface.sheet.color)
                    .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }

    private var badge: PendaIcon? {
        switch spec.kind {
        case .progress: nil
        case .done: .done
        case .failed, .quit: .error
        }
    }
}
