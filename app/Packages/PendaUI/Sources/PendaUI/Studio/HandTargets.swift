import Observation
import SwiftUI

private typealias T = PendaTokens

// MARK: - Steps HC1 and HC2: hand targets

/// A slider's direction.
public enum HandAxis: Sendable, Equatable {
    case horizontal
    case vertical
}

/// What a hand can do to a target: tap it (HC1), or drag it (HC2): a slider along its axis, a 2D
/// area, a scrolling list.
public enum HandTargetKind: Sendable, Equatable {
    case tap
    case slider(HandAxis)
    case area2D
    case scroll

    /// A pinch held 300 ms drags it.
    public var drags: Bool { self != .tap }
}

/// The focus highlight's shape, matching the control's (HC2).
public enum HandTargetShape: Sendable, Equatable {
    /// Buttons and tools: the control's own corner radius.
    case rounded(CGFloat)
    /// Swatches and round buttons.
    case circle
    /// The hue strip.
    case capsule
    /// Step HP2: a cell of a strip clipped as one rounded shape: only its outer ends round (the
    /// first cell's leading corners, the last's trailing; 0 for the cells between).
    case roundedEnds(leading: CGFloat, trailing: CGFloat)

    /// The corner radius (the larger end's, for `roundedEnds`).
    func cornerRadius(for size: CGSize) -> CGFloat {
        switch self {
        case let .rounded(radius): radius
        case .circle, .capsule: min(size.width, size.height) / 2
        case let .roundedEnds(leading, trailing): min(max(leading, trailing), min(size.width, size.height) / 2)
        }
    }

    /// Each corner's radius, for the outline and for a control clipped to the same shape.
    func cornerRadii(for size: CGSize) -> RectangleCornerRadii {
        switch self {
        case let .roundedEnds(leading, trailing):
            let limit = min(size.width, size.height) / 2
            let l = min(leading, limit), t = min(trailing, limit)
            return RectangleCornerRadii(topLeading: l, bottomLeading: l, bottomTrailing: t, topTrailing: t)
        default:
            let r = cornerRadius(for: size)
            return RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: r, topTrailing: r)
        }
    }
}

/// Step HP2: where a hand's focus outline goes.
public enum HandOutlinePlacement: Sendable, Equatable {
    /// Behind the control, fill and stroke (icon buttons, swatches, tools).
    case behind
    /// The fill behind, the 2 pt hand-colour stroke over the control on its exact frame, so it
    /// covers the control's own border line (sliders, bordered tiles and cards).
    case onBorder
}

/// How a drag reaches the control: through the closures its own gesture already calls.
public enum HandDragHandler {
    /// A slider: its value (0...1) as the drag begins, and its own setter.
    case slider(value: @MainActor () -> Double, set: @MainActor (Double) -> Void)
    /// A 2D area: its own setter, given the point as a share of its width and height.
    case area(set: @MainActor (CGPoint) -> Void)
    /// A list: scrolled by a delta (points), then flung with the release velocity.
    case scroll(by: @MainActor (CGSize) -> Void, fling: @MainActor (CGSize) -> Void)
}

/// The studio window's coordinate space: hand targets, chrome regions, the canvas and the hand
/// markers are all placed in it (window points).
public let handWindowSpace = "pendaStudioWindow"

/// A target as its view reports it: its id, kind, shape, frame in the window, and the closures
/// its control already runs (never a copy of their logic). Main actor only (unchecked Sendable:
/// preferences are read there).
public struct HandTargetEntry: @unchecked Sendable {
    public var id: String
    public var kind: HandTargetKind
    public var shape: HandTargetShape
    public var frame: CGRect
    public var action: (@MainActor () -> Void)?
    public var drag: HandDragHandler?
}

extension HandTargetEntry: Equatable {
    /// Never equal: every layout pass hands the registry the controls' current closures (a
    /// slider's value changes without its frame moving).
    public static func == (a: Self, b: Self) -> Bool { false }
}

/// An open menu or popover as its view reports it (HC2): its items (targets), first to last, and
/// what a click outside it does.
public struct HandMenuEntry: @unchecked Sendable, Equatable {
    public var id: String
    public var frame: CGRect
    public var items: [String]
    public var close: @MainActor () -> Void

    public static func == (a: Self, b: Self) -> Bool { false }
}

struct HandTargetsKey: PreferenceKey {
    static let defaultValue: [HandTargetEntry] = []
    static func reduce(value: inout [HandTargetEntry], nextValue: () -> [HandTargetEntry]) { value += nextValue() }
}

struct HandChromeKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

struct HandMenusKey: PreferenceKey {
    static let defaultValue: [HandMenuEntry] = []
    static func reduce(value: inout [HandMenuEntry], nextValue: () -> [HandMenuEntry]) { value += nextValue() }
}

/// The studio window's hand targets: every target's frame, kind and closures, the chrome
/// regions, open menus and the canvas as shown, from the views' preferences; and each hand's
/// focus and the pressed targets, which the targets show. Frames and closures are kept without
/// observation (a layout pass writes them); focus and press are observed.
@MainActor @Observable
public final class HandTargetRegistry {
    @ObservationIgnored public private(set) var targets: [String: HandTargetEntry] = [:]
    @ObservationIgnored public private(set) var regions: [String: CGRect] = [:]
    @ObservationIgnored public private(set) var menus: [String: HandMenuEntry] = [:]
    @ObservationIgnored public private(set) var canvas: CGRect = .zero
    /// Step HM4: hand space, the window inset by its margin; zoom and pan never change it.
    @ObservationIgnored public private(set) var handArea: CGRect = .zero
    /// Step HM1: the canvas view as seen in the window (the quick menu stays inside it).
    @ObservationIgnored public private(set) var view: CGRect = .zero
    /// Called with the chrome whenever a frame, region, menu or the canvas moves (the hand
    /// camera's queue reads it).
    @ObservationIgnored public var onChromeChange: ((HandChromeLayout) -> Void)?
    @ObservationIgnored private var lastLayout: HandChromeLayout?
    /// A slider's value as its drag began.
    @ObservationIgnored private var sliderBase: [String: Double] = [:]

    /// Each hand's focused target ("left", "right" to its id).
    public var focused: [String: String] = [:]
    /// Step HM2: each hand's paint colour ("left", "right" to sRGB): its focus stroke.
    public var handColours: [String: UInt32] = [:]
    public var pressed: Set<String> = []
    /// Step HS3: each hand's highlight lean toward a target dwelling for its focus (points).
    public var leans: [String: CGVector] = [:]

    public init() {}

    /// The chrome as the pointer logic needs it.
    public struct HandChromeLayout: Sendable, Equatable {
        public var canvas: CGRect
        /// Step HM4: hand space, the window inset by its margin.
        public var handArea: CGRect
        public var regions: [CGRect]
        public var targets: [(id: String, kind: HandTargetKind, frame: CGRect)]
        public var menus: [(id: String, frame: CGRect, items: [String])]
        public var view: CGRect

        public static func == (a: Self, b: Self) -> Bool {
            a.canvas == b.canvas && a.handArea == b.handArea && a.view == b.view && a.regions == b.regions
                && a.targets.map(\.id) == b.targets.map(\.id) && a.targets.map(\.frame) == b.targets.map(\.frame)
                && a.targets.map(\.kind) == b.targets.map(\.kind)
                && a.menus.map(\.id) == b.menus.map(\.id) && a.menus.map(\.frame) == b.menus.map(\.frame)
                && a.menus.map(\.items) == b.menus.map(\.items)
        }
    }

    public var layout: HandChromeLayout {
        HandChromeLayout(canvas: canvas, handArea: handArea, regions: regions.keys.sorted().compactMap { regions[$0] },
                         targets: targets.keys.sorted().compactMap { id in targets[id].map { (id, $0.kind, $0.frame) } },
                         menus: menus.keys.sorted().compactMap { id in menus[id].map { (id, $0.frame, $0.items) } },
                         view: view)
    }

    func update(targets entries: [HandTargetEntry]) {
        targets = Dictionary(entries.map { ($0.id, $0) }) { _, newer in newer }
        // A target gone (a sheet closed) is no longer focused or pressed.
        let ids = Set(targets.keys)
        if focused.values.contains(where: { !ids.contains($0) }) { focused = focused.filter { ids.contains($0.value) } }
        if !pressed.isSubset(of: ids) { pressed.formIntersection(ids) }
        publish()
    }

    func update(regions: [String: CGRect]) {
        self.regions = regions
        publish()
    }

    func update(menus entries: [HandMenuEntry]) {
        menus = Dictionary(entries.map { ($0.id, $0) }) { _, newer in newer }
        publish()
    }

    func update(canvas: CGRect, handArea: CGRect, view: CGRect) {
        guard canvas != self.canvas || handArea != self.handArea || view != self.view else { return }
        self.canvas = canvas
        self.handArea = handArea
        self.view = view
        publish()
    }

    private func publish() {
        let layout = layout
        guard layout != lastLayout else { return }
        lastLayout = layout
        onChromeChange?(layout)
    }

    /// The hands' focus and press this frame. A change of focus moves the highlight with the
    /// caller's transaction (`focusMotion`).
    public func show(focused: [String: String], pressed: Set<String>, leans: [String: CGVector] = [:]) {
        if focused != self.focused { self.focused = focused }
        if pressed != self.pressed { self.pressed = pressed }
        if leans != self.leans { self.leans = leans }
    }

    /// The focus highlight's spring: response 0.18 s, damping 0.86.
    public static var focusMotion: Animation { T.Motion.focus }

    /// A hand tapped `id`: its control's own action runs, once. False if there is no such target.
    @discardableResult
    public func tap(_ id: String) -> Bool {
        guard let action = targets[id]?.action else { return false }
        action()
        return true
    }

    /// A drag began on `id`: a slider's value is noted.
    public func dragBegan(_ id: String) {
        if case let .slider(value, _)? = targets[id]?.drag { sliderBase[id] = value() }
    }

    /// A slider moved `offset` of its range since its drag began.
    public func slider(_ id: String, offset: Double) {
        guard case let .slider(value, set)? = targets[id]?.drag else { return }
        let base = sliderBase[id] ?? value()
        set(min(max(base + offset, 0), 1))
    }

    /// A 2D area's point, as a share of it.
    public func area(_ id: String, point: CGPoint) {
        if case let .area(set)? = targets[id]?.drag { set(point) }
    }

    public func scroll(_ id: String, by delta: CGSize) {
        if case let .scroll(by, _)? = targets[id]?.drag { by(delta) }
    }

    public func dragEnded(_ id: String, velocity: CGSize) {
        sliderBase[id] = nil
        if case let .scroll(_, fling)? = targets[id]?.drag { fling(velocity) }
    }

    /// The hands left an open menu: it closes as a click outside it would.
    public func closeMenu(_ id: String) {
        menus[id]?.close()
    }
}

public extension EnvironmentValues {
    /// The studio window's hand targets; nil outside the studio (snapshots, other windows).
    @Entry var handTargets: HandTargetRegistry?
    /// The focus highlight's matched-geometry namespace (the highlight and the hand's marker).
    @Entry var handFocusSpace: Namespace.ID?
    /// The hands' colour (the focus highlight's stroke).
    @Entry var handColour: Color = .white
}

/// A hand's focus highlight (HC2): white at 12% with a 2 pt stroke in the hand's colour, the
/// control's shape.
struct HandFocusHighlight: View {
    let shape: HandTargetShape
    let colour: Color
    /// Step HP2: the fill, the stroke, or both.
    var fill = true
    var stroke = true

    var body: some View {
        GeometryReader { proxy in
            let rect = UnevenRoundedRectangle(cornerRadii: shape.cornerRadii(for: proxy.size), style: .continuous)
            ZStack {
                if fill { rect.fill(Color.white.opacity(T.Hands.focusFill)) }
                if stroke { rect.strokeBorder(colour, lineWidth: T.Hands.focusStroke) }
            }
        }
    }
}

struct HandTargetModifier: ViewModifier {
    let id: String
    let kind: HandTargetKind
    let shape: HandTargetShape
    var outline: HandOutlinePlacement = .behind
    let isEnabled: Bool
    let action: (@MainActor () -> Void)?
    let drag: HandDragHandler?
    @Environment(\.handTargets) private var registry
    @Environment(\.handFocusSpace) private var space
    @Environment(\.handColour) private var colour

    func body(content: Content) -> some View {
        let hands = registry.map { registry in registry.focused.filter { $0.value == id }.keys.sorted() } ?? []
        let isPressed = registry?.pressed.contains(id) == true
        let isFocused = !hands.isEmpty
        content
            .background {
                // The highlight behind the control, one per hand focused on it.
                ZStack {
                    ForEach(hands, id: \.self) { hand in
                        if let space {
                            HandFocusHighlight(shape: shape, colour: handColour(hand), stroke: outline == .behind)
                                .matchedGeometryEffect(id: "hand-focus-\(hand)", in: space)
                                // HS3: leaning toward a target dwelling for the focus.
                                .offset(x: registry?.leans[hand]?.dx ?? 0, y: registry?.leans[hand]?.dy ?? 0)
                        }
                    }
                }
            }
            .overlay {
                // Step HP2: a bordered control's outline lies on its own border, over it.
                if outline == .onBorder {
                    ZStack {
                        ForEach(hands, id: \.self) { hand in
                            HandFocusHighlight(shape: shape, colour: handColour(hand), fill: false)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            // The whole finished control scales, its border and outline included (HP2).
            .scaleEffect(isPressed ? T.Hands.pressedScale : isFocused ? T.Hands.hoverScale : 1)
            .opacity(isPressed ? T.Hands.pressedOpacity : 1)
            .animation(T.Hands.hoverMotion, value: isFocused)
            .animation(T.Hands.hoverMotion, value: isPressed)
            .background {
                if isEnabled {
                    GeometryReader { proxy in
                        Color.clear.preference(key: HandTargetsKey.self,
                                               value: [HandTargetEntry(id: id, kind: kind, shape: shape,
                                                                       frame: proxy.frame(in: .named(handWindowSpace)),
                                                                       action: action, drag: drag)])
                    }
                }
            }
    }

    private func handColour(_ hand: String) -> Color {
        HandGlow.colour(registry?.handColours[hand]) ?? colour
    }
}

struct HandChromeRegionModifier: ViewModifier {
    let id: String

    func body(content: Content) -> some View {
        content.background {
            GeometryReader { proxy in
                Color.clear.preference(key: HandChromeKey.self, value: [id: proxy.frame(in: .named(handWindowSpace))])
            }
        }
    }
}

struct HandMenuModifier: ViewModifier {
    let id: String
    let items: [String]
    let close: @MainActor () -> Void

    func body(content: Content) -> some View {
        content.background {
            GeometryReader { proxy in
                Color.clear.preference(key: HandMenusKey.self,
                                       value: [HandMenuEntry(id: id, frame: proxy.frame(in: .named(handWindowSpace)),
                                                             items: items, close: close)])
            }
        }
    }
}

struct HandTargetHost: ViewModifier {
    let registry: HandTargetRegistry?
    @Namespace private var space

    func body(content: Content) -> some View {
        content
            .coordinateSpace(.named(handWindowSpace))
            .environment(\.handTargets, registry)
            .environment(\.handFocusSpace, space)
            .onPreferenceChange(HandTargetsKey.self) { entries in
                MainActor.assumeIsolated { registry?.update(targets: entries) }
            }
            .onPreferenceChange(HandChromeKey.self) { regions in
                MainActor.assumeIsolated { registry?.update(regions: regions) }
            }
            .onPreferenceChange(HandMenusKey.self) { menus in
                MainActor.assumeIsolated { registry?.update(menus: menus) }
            }
    }
}

public extension View {
    /// A hand can tap this control (HC1). `action` is the closure the control already runs on a
    /// click. A disabled control is no target.
    func handTarget(id: String, shape: HandTargetShape = .rounded(PendaTokens.Radius.control),
                    outline: HandOutlinePlacement = .behind, isEnabled: Bool = true,
                    action: @escaping @MainActor () -> Void) -> some View {
        modifier(HandTargetModifier(id: id, kind: .tap, shape: shape, outline: outline, isEnabled: isEnabled, action: action,
                                    drag: nil))
    }

    /// A hand can drag this control (HC2): `drag` reaches the closures its own gesture calls.
    func handTarget(id: String, kind: HandTargetKind, shape: HandTargetShape = .rounded(PendaTokens.Radius.control),
                    outline: HandOutlinePlacement = .behind, isEnabled: Bool = true, drag: HandDragHandler) -> some View {
        modifier(HandTargetModifier(id: id, kind: kind, shape: shape, outline: outline, isEnabled: isEnabled, action: nil,
                                    drag: drag))
    }

    /// A hand target when `id` is given, else the view as it is.
    @ViewBuilder func optionalHandTarget(id: String?, shape: HandTargetShape = .rounded(PendaTokens.Radius.control),
                                         outline: HandOutlinePlacement = .behind, isEnabled: Bool = true,
                                         action: @escaping @MainActor () -> Void) -> some View {
        if let id { handTarget(id: id, shape: shape, outline: outline, isEnabled: isEnabled, action: action) } else { self }
    }

    /// Step HC2: a slider a hand drags along its width, through its own `set` (0...1); nothing
    /// when it is not wired.
    @ViewBuilder func optionalHandSlider(id: String, value: Double, shape: HandTargetShape = .rounded(PendaTokens.Radius.control),
                                         outline: HandOutlinePlacement = .behind,
                                         set: (@MainActor (Double) -> Void)?) -> some View {
        if let set {
            handTarget(id: id, kind: .slider(.horizontal), shape: shape, outline: outline,
                       drag: .slider(value: { value }, set: set))
        } else {
            self
        }
    }

    /// This container's whole frame is chrome (pointer mode starts near it).
    func handChromeRegion(_ id: String) -> some View {
        modifier(HandChromeRegionModifier(id: id))
    }

    /// An open menu or popover (HC2): a chrome region while open, its `items` (targets, first to
    /// last) take the focus when it opens, and `close` is what a click outside it does.
    func handMenu(id: String, items: [String], close: @escaping @MainActor () -> Void) -> some View {
        modifier(HandMenuModifier(id: id, items: items, close: close))
    }

    /// The studio window: collects its hand targets, chrome regions and menus into `registry`.
    func handTargetHost(_ registry: HandTargetRegistry?) -> some View {
        modifier(HandTargetHost(registry: registry))
    }
}
