import SwiftUI

private typealias T = PendaTokens

/// A tool panel (tool panel boards): header, then each group 36 px apart.
struct ToolPanelView: View {
    let spec: PanelSpec

    var body: some View {
        VStack(alignment: .leading, spacing: T.Control.groupGap) {
            HStack(spacing: T.Control.headerGap) {
                spec.icon.image
                    .resizable()
                    .frame(width: T.Layout.icon, height: T.Layout.icon)
                Text(spec.title).pendaType(T.Typeface.heading)
            }
            .frame(height: T.Typeface.heading.lineHeight)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(Array(spec.controls.enumerated()), id: \.offset) { _, control in
                PanelControlView(control: control)
            }
        }
        .foregroundStyle(T.Neutral.text.color)
        .padding(T.Panel.toolPadding + T.Layout.panelStroke)
        .frame(width: T.Panel.toolWidth, height: spec.height, alignment: .top)
        .background(PanelBackground(radius: T.Radius.toolPanel))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spec.title)
        .handChromeRegion("panel.tool")
    }
}

struct PanelControlView: View {
    let control: PanelControl

    var body: some View {
        switch control {
        case let .sliders(sliders):
            VStack(spacing: T.Control.stackGap) {
                ForEach(sliders) { PanelSlider(spec: $0) }
            }
        case let .choice(choice):
            switch choice.style {
            case .segmented: SegmentedChoice(spec: choice)
            case let .tiles(columns, showsLabel): TileChoice(spec: choice, columns: columns, showsLabel: showsLabel)
            }
        case let .toggle(toggle):
            PanelToggle(spec: toggle)
        }
    }
}

/// A value slider (Components board): the name and value on a Base track filled with Control.
struct PanelSlider: View {
    let spec: SliderSpec
    /// Step HP2: the slider's border radius (its clip and stroke), and the hand outline's shape.
    static let radius = T.Radius.control
    static let handShape = HandTargetShape.rounded(radius)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(T.Surface.selected.color)
                    .frame(width: proxy.size.width * spec.fraction)
                HStack {
                    Text(spec.label).pendaType(T.Typeface.label)
                    Spacer(minLength: T.Control.stackGap)
                    Text(spec.valueText).pendaType(T.Typeface.value, monospacedDigits: true)
                }
                .lineLimit(1)
                .padding(.horizontal, T.Control.sliderInset)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(shape)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard let set = spec.set, proxy.size.width > 0 else { return }
                set(min(max(drag.location.x / proxy.size.width, 0), 1))
            })
        }
        .frame(height: T.Control.sliderHeight)
        .background(T.Surface.field.color)
        .clipShape(shape)
        .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
        // Step HC2: a hand drags it through the same setter, along its width. HP2: attached to the
        // finished slider, after its clip and border, with the outline on that border.
        .optionalHandSlider(id: "slider.\(spec.label)", value: spec.fraction, shape: Self.handShape, outline: .onBorder,
                            set: spec.set)
        .accessibilityElement()
        .accessibilityLabel(spec.label)
        .accessibilityValue(spec.valueText)
        .accessibilityAdjustableAction { direction in
            guard let set = spec.set else { return }
            let step = T.Control.sliderStep
            set(min(max(spec.fraction + (direction == .increment ? step : -step), 0), 1))
        }
    }
}

/// A segmented control (Components board): Base well, the chosen segment Control with the soft stroke.
struct SegmentedChoice: View {
    let spec: ChoiceSpec
    /// Step HC1: hands tap each segment as "<handID>.<option id>"; nil, no hand targets.
    var handID: String? = nil
    /// Step HP2: a segment's radius (its fill, stroke and button shape), and the hand outline's.
    static let segmentRadius = T.Radius.inner
    static let handShape = HandTargetShape.rounded(segmentRadius)

    var body: some View {
        HStack(spacing: T.Control.segmentPadding) {
            ForEach(spec.options) { option in
                let isOn = option.id == spec.selected
                let shape = RoundedRectangle(cornerRadius: Self.segmentRadius, style: .continuous)
                let select: @MainActor () -> Void = { spec.select?(option.id) }
                Button(action: select) {
                    Text(option.title)
                        .pendaType(T.Typeface.label)
                        .foregroundStyle(isOn ? T.Neutral.text.color : T.Neutral.textSecondary.color)
                        .frame(maxWidth: .infinity)
                        .frame(height: T.Control.segmentHeight)
                        .background {
                            if isOn {
                                shape.fill(T.Surface.selected.color)
                                    .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
                            }
                        }
                        .contentShape(shape)
                }
                .buttonStyle(PendaButtonStyle.rounded(Self.segmentRadius))
                .accessibilityAddTraits(isOn ? .isSelected : [])
                // HP2: the segment's own radius (was a capsule); the chosen one has a border.
                .optionalHandTarget(id: handID.map { "\($0).\(option.id)" }, shape: Self.handShape,
                                    outline: isOn ? .onBorder : .behind, action: select)
            }
        }
        .padding(T.Control.segmentPadding)
        .background(T.Surface.field.color, in: RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spec.label)
    }
}

/// Tiles (StudioPaper, StudioPen, StudioSilk, StudioMarbling): the chosen one Control with the
/// strong stroke, the others Base with the soft stroke.
struct TileChoice: View {
    let spec: ChoiceSpec
    let columns: Int
    let showsLabel: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: T.Control.labelGap) {
            if showsLabel {
                Text(spec.label)
                    .pendaType(T.Typeface.note)
                    .foregroundStyle(T.Neutral.textSecondary.color)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: T.Control.tileGap), count: columns),
                      spacing: T.Control.tileGap) {
                ForEach(spec.options) { option in
                    Tile(option: option, isOn: option.id == spec.selected) { spec.select?(option.id) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spec.label)
    }

    struct Tile: View {
        let option: ChoiceSpec.Option
        let isOn: Bool
        let action: @MainActor () -> Void

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
            let tint = isOn ? T.Neutral.text.color : T.Neutral.textSecondary.color
            Button(action: action) {
                VStack(spacing: T.Control.tileContentGap) {
                    mark.foregroundStyle(tint)
                    Text(option.title)
                        .pendaType(isSwatch ? T.Typeface.swatch : T.Typeface.tile)
                        .foregroundStyle(tint)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .frame(height: T.Control.tileHeight)
                .background {
                    if isOn {
                        shape.fill(T.Surface.selected.color)
                            .overlay(shape.strokeBorder(T.Stroke.strong.gradient.linear, lineWidth: T.Stroke.strong.width))
                    } else {
                        shape.fill(T.Surface.field.color)
                            .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
                    }
                }
                .contentShape(shape)
            }
            .buttonStyle(PendaButtonStyle.control())
            .accessibilityLabel(option.title)
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }

        private var isSwatch: Bool {
            if case .swatch = option.mark { return true }
            return false
        }

        @ViewBuilder private var mark: some View {
            switch option.mark {
            case .none:
                EmptyView()
            case let .icon(icon):
                icon.image.resizable().frame(width: T.Control.tileIcon, height: T.Control.tileIcon)
            case let .glyph(icon):
                icon.image.resizable().frame(width: T.Control.tileGlyph.width, height: T.Control.tileGlyph.height)
            case let .swatch(color):
                Circle()
                    .fill(color.color)
                    .overlay(Circle().strokeBorder(T.Stroke.swatchRing.color, lineWidth: T.Stroke.swatchRingWidth))
                    .frame(width: T.Control.tileSwatch, height: T.Control.tileSwatch)
            }
        }
    }
}

/// A switch row (Components board, Toggle).
struct PanelToggle: View {
    let spec: ToggleSpec

    var body: some View {
        Button { spec.set?(!spec.isOn) } label: {
            HStack {
                Text(spec.label).pendaType(T.Typeface.label)
                Spacer(minLength: T.Control.stackGap)
                ZStack(alignment: spec.isOn ? .trailing : .leading) {
                    Capsule().fill(spec.isOn ? T.Neutral.text.color : T.Surface.selected.color)
                    Circle()
                        .fill(spec.isOn ? T.Neutral.base.color : T.Neutral.text.color)
                        .frame(width: T.Control.switchKnob, height: T.Control.switchKnob)
                        .padding(T.Control.switchInset)
                }
                .frame(width: T.Control.switchSize.width, height: T.Control.switchSize.height)
            }
            .frame(minHeight: T.Control.toggleRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(PendaButtonStyle.control())
        .accessibilityLabel(spec.label)
        .accessibilityValue(spec.isOn ? "On" : "Off")
    }
}

// MARK: - All tools

/// The All tools sheet (Tools board): each group's tools as tiles, five to a row, with their keys.
struct AllToolsSheet: View {
    let spec: AllToolsSpec
    let active: String?
    let select: @MainActor (String) -> Void

    private typealias A = T.AllTools

    var body: some View {
        VStack(alignment: .leading, spacing: A.sectionGap) {
            HStack {
                Text("All tools").pendaType(T.Typeface.heading)
                Spacer()
                Text(spec.material).pendaType(T.Typeface.note).foregroundStyle(T.Neutral.textSecondary.color)
            }
            .frame(height: T.Typeface.heading.lineHeight)
            ForEach(spec.groups) { group in
                VStack(alignment: .leading, spacing: A.groupGap) {
                    Text(group.title)
                        .pendaType(T.Typeface.label)
                        .foregroundStyle(T.Neutral.textSecondary.color)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: A.tileGap), count: A.columns),
                              alignment: .leading, spacing: A.tileGap) {
                        ForEach(group.items) { item in
                            ToolTile(item: item, isOn: item.id == active) { select(item.id) }
                        }
                    }
                }
            }
        }
        .foregroundStyle(T.Neutral.text.color)
        .padding(A.padding + T.Layout.panelStroke)
        .frame(width: A.width, height: spec.height, alignment: .top)
        .background(PanelBackground(radius: T.Radius.allTools))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("All tools")
        .accessibilityAddTraits(.isModal)
    }

    struct ToolTile: View {
        let item: ToolItem
        let isOn: Bool
        let action: @MainActor () -> Void

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: A.tileRadius, style: .continuous)
            Button(action: action) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        item.icon.image.resizable().frame(width: A.tileIcon, height: A.tileIcon)
                        Spacer(minLength: 0)
                        if let key = item.key {
                            Text(key).pendaType(T.Typeface.small).foregroundStyle(T.Neutral.textSecondary.color)
                        }
                    }
                    Spacer(minLength: 0)
                    Text(item.name).pendaType(T.Typeface.section).lineLimit(1)
                }
                .foregroundStyle(T.Neutral.text.color)
                .padding(.horizontal, A.tilePadding.width)
                .padding(.vertical, A.tilePadding.height)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: A.tileHeight)
                .background {
                    if isOn {
                        shape.fill(T.Surface.selected.color)
                            .overlay(shape.strokeBorder(T.Stroke.strong.gradient.linear, lineWidth: T.Stroke.strong.width))
                    } else {
                        shape.fill(T.Surface.field.color)
                            .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
                    }
                }
                .contentShape(shape)
            }
            .buttonStyle(PendaButtonStyle.rounded(A.tileRadius))
            .accessibilityLabel(item.key.map { "\(item.name), key \($0)" } ?? item.name)
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }
}

// MARK: - Marbling print

/// The lifted print (StudioMarblingPrint board): a scrim over the studio, the print on its paper,
/// and a bar in place of the dock.
struct PrintSheet<Print: View>: View {
    let spec: PrintSpec
    let print: Print
    let windowHeight: CGFloat

    private typealias P = T.Print

    var body: some View {
        // The board's paper sits 240 of 2160 px down; it scales with the window and keeps its shape.
        let scale = min(1, windowHeight / T.Layout.boardWindow.height)
        ZStack {
            T.Stroke.scrim.color.ignoresSafeArea()
            VStack(spacing: 0) {
                print
                    .padding(P.paperPadding * scale)
                    .frame(width: P.paper.width * scale, height: P.paper.height * scale)
                    .background(T.Material.printPaper.color)
                    .padding(.top, P.paperTop * scale)
                    .accessibilityLabel("Lifted marbling print on paper")
                Spacer(minLength: 0)
                bar.padding(.bottom, T.Layout.windowMargin)
            }
        }
    }

    private var bar: some View {
        Bar(leading: P.barLeading - T.Layout.barPadding) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Print lifted").pendaType(T.Typeface.label)
                Text("The bath keeps a ghost of the pattern")
                    .pendaType(T.Typeface.small)
                    .foregroundStyle(T.Neutral.textSecondary.color)
            }
            .padding(.trailing, P.textTrailing + P.barGap - T.Layout.barGap)
            .lineLimit(1)
            button("Back to bath", primary: false, action: spec.backToBath)
                .padding(.trailing, P.barGap - T.Layout.barGap)
            button("Pull a ghost print", primary: false, action: spec.ghostPrint)
                .padding(.trailing, P.barGap - T.Layout.barGap)
            button("Keep print", icon: .done, primary: true, action: spec.keepPrint)
        }
        .foregroundStyle(T.Neutral.text.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Print lifted")
    }

    private func button(_ title: String, icon: PendaIcon? = nil, primary: Bool,
                        action: @escaping @MainActor () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
        return Button(action: action) {
            HStack(spacing: P.buttonGap) {
                if let icon {
                    icon.image.resizable().frame(width: P.buttonIcon, height: P.buttonIcon)
                }
                Text(title).pendaType(T.Typeface.label)
            }
            .foregroundStyle(primary ? T.Neutral.base.color : T.Neutral.text.color)
            .padding(.horizontal, P.buttonPadding)
            .frame(height: T.Layout.iconButton)
            .background {
                if primary {
                    shape.fill(T.Neutral.text.color)
                } else {
                    shape.fill(T.Surface.selected.color)
                        .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(PendaButtonStyle.control(onLight: primary))
    }
}
