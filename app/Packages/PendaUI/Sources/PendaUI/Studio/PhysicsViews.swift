import SwiftUI

private typealias T = PendaTokens

// MARK: - Specs

/// The physics panel's content (step 4.6): the header, the Material / Inks / Light tabs, the
/// tab's sections, Reset and Save preset.
public struct PhysicsSpec {
    public enum Tab: String, CaseIterable, Sendable {
        case material = "Material", inks = "Inks", light = "Light"
    }

    public struct Preset: Identifiable {
        public let id: String
        public let name: String
        public let line: String
        public init(id: String, name: String, line: String) {
            self.id = id
            self.name = name
            self.line = line
        }
    }

    /// A row that shows a setting kept elsewhere and opens it (Milk weight opens the Inks tab's
    /// Weight; Behaviour and Spread open the Colour sheet's Pigments).
    public struct Link: Identifiable {
        public var id: String { label }
        public let label: String
        public let value: String
        public let open: (@MainActor () -> Void)?
        public init(label: String, value: String, open: (@MainActor () -> Void)?) {
            self.label = label
            self.value = value
            self.open = open
        }
    }

    /// A labelled group of sliders, then links, with an optional switch after them.
    public struct Section {
        public let title: String
        public let sliders: [SliderSpec]
        public let links: [Link]
        public let toggle: ToggleSpec?
        public init(title: String, sliders: [SliderSpec], links: [Link] = [], toggle: ToggleSpec? = nil) {
            self.title = title
            self.sliders = sliders
            self.links = links
            self.toggle = toggle
        }

        var height: CGFloat {
            let rows = sliders.count + links.count + (toggle == nil ? 0 : 1)
            let rowHeights = CGFloat(sliders.count + links.count) * T.Control.sliderHeight
                + (toggle == nil ? 0 : T.Control.toggleRowHeight)
            return T.Typeface.section.lineHeight + T.Physics.labelGap + rowHeights + CGFloat(max(rows - 1, 0)) * T.Control.stackGap
        }
    }

    /// The light's direction (PhysicsLight): degrees, its name, and the setter the dial drags.
    public struct Direction {
        public let degrees: Double
        public let name: String
        public let set: (@MainActor (Double) -> Void)?
        public init(degrees: Double, name: String, set: (@MainActor (Double) -> Void)?) {
            self.degrees = degrees
            self.name = name
            self.set = set
        }
    }

    public struct Actions {
        public var selectTab: @MainActor (Tab) -> Void = { _ in }
        public var choosePreset: @MainActor (String) -> Void = { _ in }
        public var showAllPresets: @MainActor () -> Void = {}
        public var selectSlot: @MainActor (Int) -> Void = { _ in }
        public var reset: @MainActor () -> Void = {}
        public var beginSave: @MainActor () -> Void = {}
        /// Opens the Colour sheet on Pigments (step C6), where the pigment, and so its behaviour and
        /// spread, is chosen.
        public var openColours: @MainActor () -> Void = {}
        public init() {}
    }

    public var materialName: String
    public var tab: Tab
    /// Material tab: the material's presets (two columns), the one whose values are current lit.
    public var presets: [Preset]
    public var selectedPreset: String?
    /// Inks tab: the slots, the one lit.
    public var slots: [InkSpec.Slot]
    public var selectedSlot: Int
    /// Light tab: the dial, when the material's render has a light direction.
    public var direction: Direction?
    public var sections: [Section]
    /// Whether anything differs from the material's bundled values (Reset lights).
    public var canReset: Bool
    public var actions: Actions

    public init(materialName: String, tab: Tab, presets: [Preset] = [], selectedPreset: String? = nil,
                slots: [InkSpec.Slot] = [], selectedSlot: Int = 0, direction: Direction? = nil,
                sections: [Section], canReset: Bool = true, actions: Actions = Actions()) {
        self.materialName = materialName
        self.tab = tab
        self.presets = presets
        self.selectedPreset = selectedPreset
        self.slots = slots
        self.selectedSlot = selectedSlot
        self.direction = direction
        self.sections = sections
        self.canReset = canReset
        self.actions = actions
    }

    /// Every slider and switch, by label, and whether it is bound.
    public var bindings: [(label: String, isWired: Bool)] {
        sections.flatMap { section in
            section.sliders.map { ($0.label, $0.set != nil) } + section.links.map { ($0.label, $0.open != nil) }
                + (section.toggle.map { [($0.label, $0.set != nil)] } ?? [])
        } + (direction.map { [("Direction", $0.set != nil)] } ?? [])
    }

    var presetsHeight: CGFloat {
        guard !presets.isEmpty else { return 0 }
        let rows = (presets.count + 1) / 2
        return T.Typeface.section.lineHeight + T.Physics.presetsGap + CGFloat(rows) * T.Physics.presetHeight
            + CGFloat(rows - 1) * T.Physics.presetGap
    }

    /// The panel's height from its content: header, tabs, the tab's parts and the buttons,
    /// 36 px apart, with padding and stroke. At most `T.Panel.physicsHeight` (the Water board's).
    public var height: CGFloat {
        var parts: [CGFloat] = [T.Typeface.heading.lineHeight, T.Control.segmentHeight + 2 * T.Control.segmentPadding]
        if tab == .material, !presets.isEmpty { parts.append(presetsHeight) }
        if tab == .inks, !slots.isEmpty { parts.append(T.Typeface.section.lineHeight + T.Physics.labelGap + T.Physics.slotHeight) }
        if tab == .light, direction != nil { parts.append(T.Typeface.section.lineHeight + T.Physics.labelGap + T.Physics.dial) }
        parts += sections.map(\.height)
        parts.append(T.Physics.button)
        let content = parts.reduce(0, +) + CGFloat(parts.count - 1) * T.Physics.gap
        return content + 2 * (T.Panel.physicsPadding + T.Layout.panelStroke)
    }
}

/// The Save preset dialog (PhysicsSave), also used to rename one.
public struct PhysicsSaveSpec {
    public struct Actions {
        public var editName: @MainActor (String) -> Void = { _ in }
        public var setIncludeInks: @MainActor (Bool) -> Void = { _ in }
        public var setIncludeLight: @MainActor (Bool) -> Void = { _ in }
        public var cancel: @MainActor () -> Void = {}
        public var save: @MainActor () -> Void = {}
        public init() {}
    }

    public var name: String
    /// The preset being renamed; nil when saving a new one.
    public var renaming: String?
    public var includeInks: Bool
    public var includeLight: Bool
    public var actions: Actions

    public init(name: String, renaming: String? = nil, includeInks: Bool = true, includeLight: Bool = true,
                actions: Actions = Actions()) {
        self.name = name
        self.renaming = renaming
        self.includeInks = includeInks
        self.includeLight = includeLight
        self.actions = actions
    }

    public var canSave: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// The All presets sheet (PhysicsPresets): every material's presets in three columns, then the
/// person's own.
public struct AllPresetsSpec {
    public struct Chip: Identifiable {
        public let id: String
        public let name: String
        public let isSelected: Bool
        public init(id: String, name: String, isSelected: Bool = false) {
            self.id = id
            self.name = name
            self.isSelected = isSelected
        }
    }

    public struct Group: Identifiable {
        public var id: String { materialID }
        public let materialID: String
        public let material: String
        public let chips: [Chip]
        public init(materialID: String, material: String, chips: [Chip]) {
            self.materialID = materialID
            self.material = material
            self.chips = chips
        }
    }

    public struct Column: Identifiable {
        public var id: String { title }
        public let title: String
        public let groups: [Group]
        public init(title: String, groups: [Group]) {
            self.title = title
            self.groups = groups
        }
    }

    public struct UserPreset: Identifiable {
        public let id: String
        public let name: String
        public let material: String
        public let isSelected: Bool
        public init(id: String, name: String, material: String, isSelected: Bool = false) {
            self.id = id
            self.name = name
            self.material = material
            self.isSelected = isSelected
        }
    }

    public struct Actions {
        /// A built-in preset: material id, preset id.
        public var choose: @MainActor (String, String) -> Void = { _, _ in }
        public var chooseUser: @MainActor (String) -> Void = { _ in }
        public var rename: @MainActor (String) -> Void = { _ in }
        public var delete: @MainActor (String) -> Void = { _ in }
        /// A preset's "…": opens its popover (Rename…, Delete…); nil closes it (step C6-fix2).
        public var showMenu: @MainActor (String?) -> Void = { _ in }
        /// Moves the first preset to the place of the second.
        public var move: @MainActor (String, String) -> Void = { _, _ in }
        public var close: @MainActor () -> Void = {}
        public init() {}
    }

    /// Liquids and Surfaces; the third column holds Marbling, then "Yours".
    public var columns: [Column]
    public var yours: [UserPreset]
    /// The preset whose "…" popover is open.
    public var menuFor: String?
    public var actions: Actions

    public init(columns: [Column], yours: [UserPreset], menuFor: String? = nil, actions: Actions = Actions()) {
        self.columns = columns
        self.yours = yours
        self.menuFor = menuFor
        self.actions = actions
    }

    /// The open preset's popover: Rename…; Delete….
    @MainActor var menu: PopoverMenu? {
        guard let id = menuFor else { return nil }
        let actions = actions
        return PopoverMenu(groups: [[PopoverMenuItem(title: "Rename…") { actions.rename(id) }],
                                    [PopoverMenuItem(title: "Delete…", isDestructive: true) { actions.delete(id) }]],
                           width: PendaTokens.Colour.menuWidth, label: "Preset actions")
    }
}

// MARK: - The panel

/// The physics panel (PhysicsWater and the other material boards, PhysicsInks, PhysicsLight).
struct PhysicsPanel: View {
    let spec: PhysicsSpec

    var body: some View {
        VStack(alignment: .leading, spacing: T.Physics.gap) {
            header
            SegmentedChoice(spec: ChoiceSpec(
                label: "Physics", style: .segmented,
                options: PhysicsSpec.Tab.allCases.map { ChoiceSpec.Option(id: $0.rawValue, title: $0.rawValue) },
                selected: spec.tab.rawValue,
                select: { id in PhysicsSpec.Tab(rawValue: id).map { spec.actions.selectTab($0) } }))
            switch spec.tab {
            case .material:
                if !spec.presets.isEmpty { presets }
            case .inks:
                if !spec.slots.isEmpty { slots }
            case .light:
                if let direction = spec.direction { dial(direction) }
            }
            ForEach(Array(spec.sections.enumerated()), id: \.offset) { _, section in
                sectionView(section)
            }
            Spacer(minLength: 0)
            buttons
        }
        .foregroundStyle(T.Neutral.text.color)
        .padding(T.Panel.physicsPadding + T.Layout.panelStroke)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PanelBackground(radius: T.Radius.physics))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Physics")
        .handChromeRegion("panel.physics")
    }

    private var header: some View {
        HStack(spacing: T.Control.headerGap) {
            PendaIcon.physics.image
                .resizable()
                .frame(width: T.Layout.icon, height: T.Layout.icon)
            Text("Physics").pendaType(T.Typeface.heading)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: T.Physics.headerGap)
            Text(spec.materialName)
                .pendaType(T.Typeface.section)
                .foregroundStyle(T.Neutral.textSecondary.color)
                .lineLimit(1)
        }
        .frame(height: T.Typeface.heading.lineHeight)
    }

    private var presets: some View {
        VStack(alignment: .leading, spacing: T.Physics.presetsGap) {
            HStack {
                Text("Presets")
                    .pendaType(T.Typeface.section)
                    .foregroundStyle(T.Neutral.textSecondary.color)
                Spacer(minLength: 0)
                Button(action: spec.actions.showAllPresets) {
                    Text("All presets").pendaType(T.Typeface.swatch)
                }
                .buttonStyle(PendaButtonStyle.link)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: T.Physics.presetGap), count: 2),
                      spacing: T.Physics.presetGap) {
                ForEach(spec.presets) { preset in
                    PresetButton(preset: preset, isOn: preset.id == spec.selectedPreset) { spec.actions.choosePreset(preset.id) }
                }
            }
        }
    }

    private var slots: some View {
        VStack(alignment: .leading, spacing: T.Physics.labelGap) {
            Text("Ink")
                .pendaType(T.Typeface.section)
                .foregroundStyle(T.Neutral.textSecondary.color)
            HStack(spacing: T.Physics.slotGap) {
                ForEach(spec.slots.indices, id: \.self) { index in
                    let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
                    let isOn = index == spec.selectedSlot
                    Button { spec.actions.selectSlot(index) } label: {
                        VStack(spacing: T.Control.tileContentGap) {
                            Circle()
                                .fill(spec.slots[index].swatch.color)
                                .overlay(Circle().strokeBorder(T.Stroke.swatchRing.color, lineWidth: T.Stroke.swatchRingWidth))
                                .frame(width: T.Physics.slotSwatch, height: T.Physics.slotSwatch)
                            Text("\(index + 1)")
                                .pendaType(T.Typeface.swatch)
                                .foregroundStyle(isOn ? T.Neutral.text.color : T.Neutral.textSecondary.color)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: T.Physics.slotHeight)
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
                    .accessibilityLabel("Ink \(index + 1), \(spec.slots[index].swatch.name)")
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
    }

    private func dial(_ direction: PhysicsSpec.Direction) -> some View {
        VStack(alignment: .leading, spacing: T.Physics.labelGap) {
            Text("Direction")
                .pendaType(T.Typeface.section)
                .foregroundStyle(T.Neutral.textSecondary.color)
            HStack(spacing: T.Physics.dialTextGap) {
                LightDial(direction: direction)
                VStack(alignment: .leading, spacing: T.Physics.dialLineGap) {
                    Text(direction.name).pendaType(T.Typeface.item)
                    Text("Drag the sun to move the light")
                        .pendaType(T.Typeface.caption)
                        .foregroundStyle(T.Neutral.textSecondary.color)
                }
            }
        }
    }

    private func sectionView(_ section: PhysicsSpec.Section) -> some View {
        VStack(alignment: .leading, spacing: T.Physics.labelGap) {
            Text(section.title)
                .pendaType(T.Typeface.section)
                .foregroundStyle(T.Neutral.textSecondary.color)
                .frame(height: T.Typeface.section.lineHeight)
            VStack(spacing: T.Control.stackGap) {
                ForEach(section.sliders) { PanelSlider(spec: $0) }
                ForEach(section.links) { PhysicsLinkRow(link: $0) }
                if let toggle = section.toggle { PanelToggle(spec: toggle) }
            }
        }
    }

    private var buttons: some View {
        HStack {
            PhysicsButton(title: "Reset", icon: .reset, isPrimary: false, isEnabled: spec.canReset, action: spec.actions.reset)
            Spacer(minLength: 0)
            PhysicsButton(title: "Save preset", icon: .save, isPrimary: true, action: spec.actions.beginSave)
        }
    }
}

/// A setting kept elsewhere, on the slider's Base row: its name, its value and a chevron; a
/// click opens where it lives.
struct PhysicsLinkRow: View {
    let link: PhysicsSpec.Link

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
        Button { link.open?() } label: {
            HStack(spacing: T.Control.stackGap) {
                Text(link.label).pendaType(T.Typeface.label)
                Spacer(minLength: T.Control.stackGap)
                Text(link.value)
                    .pendaType(T.Typeface.value)
                    .foregroundStyle(T.Neutral.textSecondary.color)
                PendaIcon.chevronDown.image.resizable()
                    .frame(width: T.Physics.buttonIcon, height: T.Physics.buttonIcon)
                    .rotationEffect(.degrees(-90))
                    .foregroundStyle(T.Neutral.textSecondary.color)
            }
            .lineLimit(1)
            .padding(.horizontal, T.Control.sliderInset)
            .frame(height: T.Control.sliderHeight)
            .background {
                shape.fill(T.Surface.field.color)
                    .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
            }
            .contentShape(shape)
        }
        .buttonStyle(PendaButtonStyle.control())
        .accessibilityLabel(link.label)
        .accessibilityValue(link.value)
        .accessibilityHint("Opens where it is set")
    }
}

/// A preset in the panel's grid: its name over its line; the one current lit.
struct PresetButton: View {
    let preset: PhysicsSpec.Preset
    let isOn: Bool
    let action: @MainActor () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                Text(preset.name).pendaType(T.Typeface.section).foregroundStyle(T.Neutral.text.color)
                Text(preset.line).pendaType(T.Typeface.small).foregroundStyle(T.Neutral.textSecondary.color)
            }
            .lineLimit(1)
            .padding(.horizontal, T.Physics.presetPadding.width)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: T.Physics.presetHeight)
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
        .accessibilityLabel("Preset \(preset.name)")
        .accessibilityValue(preset.line)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Reset (Control, soft stroke) and Save preset (Text-filled), each with its icon.
struct PhysicsButton: View {
    let title: String
    let icon: PendaIcon
    let isPrimary: Bool
    /// As wide as its column (the Colour sheet's Save colour), its icon and words centred.
    var fillsWidth = false
    var isEnabled = true
    let action: @MainActor () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.control, style: .continuous)
        Button(action: action) {
            HStack(spacing: T.Physics.buttonIconGap) {
                icon.image.resizable().frame(width: T.Physics.buttonIcon, height: T.Physics.buttonIcon)
                Text(title).pendaType(T.Typeface.label).lineLimit(1)
            }
            .foregroundStyle(isPrimary ? T.Neutral.base.color : T.Neutral.text.color)
            .padding(.horizontal, T.Physics.buttonPadding)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: T.Physics.button)
            .background {
                if isPrimary {
                    shape.fill(T.Neutral.text.color)
                } else {
                    shape.fill(T.Surface.selected.color)
                        .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
                }
            }
            .contentShape(shape)
            .fixedSize(horizontal: !fillsWidth, vertical: true)
        }
        .buttonStyle(PendaButtonStyle.control(onLight: isPrimary))
        .disabled(!isEnabled)
    }
}

/// The light's dial (PhysicsLight): a Base disc with a centre dot; the sun sits on its rim where
/// the light comes from (0° from the right, counter-clockwise, as the engine reads it) and drags
/// round it.
struct LightDial: View {
    let direction: PhysicsSpec.Direction

    var body: some View {
        let size = T.Physics.dial
        let radius = (size - T.Physics.sun) / 2
        let angle = direction.degrees * .pi / 180
        ZStack {
            Circle()
                .fill(T.Surface.field.color)
                .overlay(Circle().strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
            Circle()
                .fill(T.Neutral.textSecondary.color)
                .frame(width: T.Physics.dialDot, height: T.Physics.dialDot)
            Circle()
                .fill(T.Neutral.text.color)
                .frame(width: T.Physics.sun, height: T.Physics.sun)
                .overlay {
                    PendaIcon.sun.image.resizable()
                        .frame(width: T.Physics.sunIcon, height: T.Physics.sunIcon)
                        .foregroundStyle(T.Neutral.base.color)
                }
                .offset(x: radius * cos(angle), y: -radius * sin(angle))
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            guard let set = direction.set, let degrees = Self.degrees(at: drag.location, size: size) else { return }
            set(degrees)
        })
        .modifier(OptionalLightDialHand(set: direction.set, size: size))
        .accessibilityElement()
        .accessibilityLabel("Light direction")
        .accessibilityValue(direction.name)
        .accessibilityAdjustableAction { change in
            guard let set = direction.set else { return }
            set((direction.degrees + (change == .increment ? 15 : 345)).truncatingRemainder(dividingBy: 360))
        }
    }
}

extension LightDial {
    /// The light's direction for a point on the dial (0° from the right, counter-clockwise); nil
    /// at its centre.
    static func degrees(at point: CGPoint, size: CGFloat) -> Double? {
        let x = point.x - size / 2, y = size / 2 - point.y
        guard x * x + y * y > 1 else { return nil }
        var degrees = atan2(y, x) * 180 / .pi
        if degrees < 0 { degrees += 360 }
        return degrees
    }
}

/// Step HC2: a hand drags the light's dial as a 2D area, through the dial's own mapping.
private struct OptionalLightDialHand: ViewModifier {
    let set: (@MainActor (Double) -> Void)?
    let size: CGFloat

    func body(content: Content) -> some View {
        if let set {
            // HP2: the dial has its own border; the outline lies on it.
            content.handTarget(id: "physics.light", kind: .area2D, shape: .circle, outline: .onBorder, drag: .area { share in
                if let degrees = LightDial.degrees(at: CGPoint(x: share.x * size, y: share.y * size), size: size) { set(degrees) }
            })
        } else {
            content
        }
    }
}

// MARK: - Save preset

/// The Save preset dialog (PhysicsSave): centred over the scrim; the name, what it includes,
/// Cancel and Save. Renaming shows the name alone.
struct PhysicsSaveDialog: View {
    let spec: PhysicsSaveSpec

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.dialog, style: .continuous)
        ZStack {
            T.Stroke.scrim.color
                .contentShape(Rectangle())
                .onTapGesture { spec.actions.cancel() }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: T.Dialog.gap) {
                VStack(alignment: .leading, spacing: T.Dialog.textGap) {
                    Text(spec.renaming == nil ? "Save preset" : "Rename preset")
                        .pendaType(T.Typeface.dialogTitle)
                    Text(spec.renaming == nil ? "Saves the material, ink and light settings of this artwork."
                         : "A new name for “\(spec.renaming ?? "")”.")
                        .pendaType(T.Typeface.dialogBody)
                        .foregroundStyle(T.Neutral.textSecondary.color)
                }
                .fixedSize(horizontal: false, vertical: true)
                NameField(text: spec.name, placeholder: "Preset name", set: spec.actions.editName, submit: save)
                    .frame(height: T.Physics.nameField)
                if spec.renaming == nil {
                    VStack(spacing: T.Physics.toggleGap) {
                        PanelToggle(spec: ToggleSpec(label: "Include ink colours", isOn: spec.includeInks, set: spec.actions.setIncludeInks))
                        PanelToggle(spec: ToggleSpec(label: "Include light", isOn: spec.includeLight, set: spec.actions.setIncludeLight))
                    }
                }
                HStack(spacing: T.Dialog.buttonGap) {
                    Spacer(minLength: 0)
                    TextButton(title: "Cancel", style: .control, action: spec.actions.cancel)
                        .keyboardShortcut(.cancelAction)
                    TextButton(title: spec.renaming == nil ? "Save" : "Rename", style: .primary,
                                      isEnabled: spec.canSave, action: save)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .foregroundStyle(T.Neutral.text.color)
            .padding(T.Dialog.padding)
            .frame(width: T.Dialog.width)
            .background {
                shape.fill(T.Surface.sheet.color)
                    .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }

    private func save() {
        if spec.canSave { spec.actions.save() }
    }
}

// MARK: - All presets

/// The All presets sheet (PhysicsPresets): a scrim over the studio, the sheet 160 px in from the
/// sides; the materials' presets as chips in three columns, the person's own under "Yours".
struct AllPresetsSheet: View {
    let spec: AllPresetsSpec

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.sheet, style: .continuous)
        ZStack(alignment: .top) {
            T.Stroke.scrim.color
                .contentShape(Rectangle())
                .onTapGesture { spec.actions.close() }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: T.Physics.sheetGap) {
                HStack {
                    Text("All presets").pendaType(T.Typeface.dialogTitle).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    IconButton(icon: .close, label: "Close") { spec.actions.close() }
                        .keyboardShortcut(.cancelAction)
                }
                // The columns as they are when they fit (they do in the board's window); scrolling
                // only in a shorter one.
                ViewThatFits(in: .vertical) {
                    columns
                    ScrollView(.vertical) { columns }
                        .scrollIndicators(.never)
                }
            }
            .foregroundStyle(T.Neutral.text.color)
            .padding(T.Physics.sheetPadding)
            .background {
                shape.fill(T.Surface.sheet.color)
                    .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
            }
            .padding(.horizontal, T.Physics.sheetInset)
            .padding(.top, T.Physics.sheetTop)
            .padding(.bottom, T.Physics.sheetTop)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityLabel("All presets")
            // A preset's "…" popover, drawn in the sheet (step C6-fix2).
            .popoverMenuHost(spec.menu, gap: PendaTokens.Colour.menuGap) { spec.actions.showMenu(nil) }
        }
    }

    private var columns: some View {
        HStack(alignment: .top, spacing: T.Physics.columnGap) {
            ForEach(Array(spec.columns.enumerated()), id: \.offset) { index, column in
                VStack(alignment: .leading, spacing: T.Physics.columnInside) {
                    columnView(column)
                    if index == spec.columns.count - 1 { yours }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private func columnView(_ column: AllPresetsSpec.Column) -> some View {
        Text(column.title)
            .pendaType(T.Typeface.item)
            .foregroundStyle(T.Neutral.textSecondary.color)
            .accessibilityAddTraits(.isHeader)
        ForEach(column.groups) { group in
            VStack(alignment: .leading, spacing: T.Physics.groupGap) {
                Text(group.material).pendaType(T.Typeface.section)
                FlowLayout(spacing: T.Physics.chipGap) {
                    ForEach(group.chips) { chip in
                        PresetChip(chip: chip) { spec.actions.choose(group.materialID, chip.id) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var yours: some View {
        Text("Yours")
            .pendaType(T.Typeface.item)
            .foregroundStyle(T.Neutral.textSecondary.color)
            .accessibilityAddTraits(.isHeader)
        if spec.yours.isEmpty {
            Text("Presets you save appear here.")
                .pendaType(T.Typeface.caption)
                .foregroundStyle(T.Neutral.textSecondary.color)
        } else {
            VStack(spacing: T.Physics.userRowGap) {
                ForEach(spec.yours) { preset in
                    UserPresetRow(preset: preset, isMenuOpen: preset.id == spec.menuFor, actions: spec.actions)
                }
            }
        }
    }
}

/// A preset chip in All presets: 64 px, the current one lit.
struct PresetChip: View {
    let chip: AllPresetsSpec.Chip
    let action: @MainActor () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.inner, style: .continuous)
        Button(action: action) {
            Text(chip.name)
                .pendaType(T.Typeface.swatch)
                .foregroundStyle(chip.isSelected ? T.Neutral.text.color : T.Neutral.textSecondary.color)
                .lineLimit(1)
                .padding(.horizontal, T.Physics.chipPadding)
                .frame(height: T.Physics.chipHeight)
                .background {
                    if chip.isSelected {
                        shape.fill(T.Surface.selected.color)
                            .overlay(shape.strokeBorder(T.Stroke.strong.gradient.linear, lineWidth: T.Stroke.strong.width))
                    } else {
                        shape.fill(T.Surface.field.color)
                            .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
                    }
                }
                .contentShape(shape)
                .fixedSize()
        }
        .buttonStyle(PendaButtonStyle.rounded(T.Radius.inner))
        .accessibilityLabel(chip.name)
        .accessibilityAddTraits(chip.isSelected ? .isSelected : [])
    }
}

/// One of the person's presets: the handle (drag to reorder), its name, its material and the more
/// menu (Rename…, Delete…), also on right-click.
struct UserPresetRow: View {
    let preset: AllPresetsSpec.UserPreset
    var isMenuOpen = false
    let actions: AllPresetsSpec.Actions

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.inner, style: .continuous)
        HStack(spacing: T.Physics.userRowInside) {
            PendaIcon.reorder.image.resizable()
                .frame(width: T.Physics.userIcon, height: T.Physics.userIcon)
                .foregroundStyle(T.Neutral.textSecondary.color)
                .accessibilityHidden(true)
            Button { actions.chooseUser(preset.id) } label: {
                HStack(spacing: T.Physics.userRowInside) {
                    Text(preset.name)
                        .pendaType(T.Typeface.section)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(preset.material)
                        .pendaType(T.Typeface.small)
                        .foregroundStyle(T.Neutral.textSecondary.color)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PendaButtonStyle.rounded(T.Radius.inner))
            // A plain icon button and a popover drawn in the sheet: the system Menu here drew as
            // ImageRenderer's placeholder offscreen (step C6-fix2).
            IconButton(icon: .more, label: "More for \(preset.name)", isActive: isMenuOpen) {
                actions.showMenu(isMenuOpen ? nil : preset.id)
            }
            .popoverMenuAnchor(isOpen: isMenuOpen)
        }
        .padding(.leading, T.Physics.userRowPadding.leading)
        .padding(.trailing, T.Physics.userRowPadding.trailing)
        .frame(height: T.Physics.userRow)
        .background {
            if preset.isSelected {
                shape.fill(T.Surface.selected.color)
                    .overlay(shape.strokeBorder(T.Stroke.strong.gradient.linear, lineWidth: T.Stroke.strong.width))
            } else {
                shape.fill(T.Surface.field.color)
                    .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
            }
        }
        .contentShape(shape)
        .contextMenu { menuItems }
        .draggable(preset.id)
        .dropDestination(for: String.self) { items, _ in
            guard let moved = items.first, moved != preset.id else { return false }
            actions.move(moved, preset.id)
            return true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(preset.name), \(preset.material)")
    }

    @ViewBuilder private var menuItems: some View {
        Button("Rename…") { actions.rename(preset.id) }
        Button("Delete…", role: .destructive) { actions.delete(preset.id) }
    }
}

/// Wraps its children into rows, `spacing` apart both ways.
struct FlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + CGFloat(max(rows.count - 1, 0)) * spacing
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
