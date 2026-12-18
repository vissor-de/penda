import CoreGraphics
import Foundation
import PendaEngine

// MARK: - Step HM1: middle-finger gestures

/// What a hand's middle pinch did this frame.
public enum HandGestureEvent: Sendable, Equatable {
    /// A tap (under 350 ms): swap to the other of the last two tools.
    case swapTools(Hand)
    /// A hold (350 ms): the quick menu opens, centred at `centre` (window points, inside the view).
    case menuOpened(Hand, centre: CGPoint)
    /// Released on an item (0...7, clockwise from the top).
    case menuPicked(Hand, item: Int)
    /// Released in the dead zone, or the hand went: nothing runs.
    case menuCancelled(Hand)
}

/// A hand's quick menu while it is open: where, and the item under the fingertip's direction
/// (nil in the 50 pt dead zone).
public struct HandQuickMenuState: Sendable, Equatable {
    public var centre: CGPoint
    public var selected: Int?

    public init(centre: CGPoint, selected: Int?) {
        self.centre = centre
        self.selected = selected
    }
}

/// The middle pinch (thumb tip to middle tip) of each hand: a tap swaps tools, a hold opens the
/// quick menu, whose item follows the fingertip's direction from its centre while the pinch holds.
/// Pure: frames carry their time.
///
/// Hand size is wrist to middle knuckle. Closed below 0.32 of it, open again above 0.45, the
/// ratio smoothed by the same One Euro filter (constants and scale) as the index fingertip. A
/// middle pinch only begins in brush mode, with no index stroke, the index pinch open and the
/// index tip over 0.55 of hand size from the thumb; an index pinch (or the index coming near)
/// before it is held 350 ms cancels it.
public struct HandGestureController: Sendable {
    public static let closeBelow = 0.32
    public static let openAbove = 0.45
    public static let indexClearance = 0.55
    public static let holdAfter: TimeInterval = 0.350
    /// The quick menu: its ring's radius and an item's size (points), and the dead zone.
    public static let ringRadius: CGFloat = 120
    public static let itemSize: CGFloat = 64
    public static let deadZone: CGFloat = 50
    public static let itemCount = 8

    struct State: Sendable {
        var filter = OneEuroFilter(minCutoff: HandTrackingSettings.minCutoff, beta: HandTrackingSettings.beta,
                                   derivativeCutoff: HandTrackingSettings.derivativeCutoff)
        var isClosed = false
        var closedAt: TimeInterval = 0
        var cancelled = false
        var menu: HandQuickMenuState?
        var ratio: Double = .infinity
    }

    private var states: [Hand: State] = [:]
    private var events: [HandGestureEvent] = []

    public init() {}

    /// The hand's open quick menu, if any (that hand never paints while it is open).
    public func menu(of hand: Hand) -> HandQuickMenuState? { states[hand]?.menu }
    /// Whether the hand's middle pinch is closed (pending or holding the menu).
    public func isMiddlePinching(_ hand: Hand) -> Bool { states[hand]?.isClosed ?? false }
    /// The filtered middle ratio, for tests.
    public func middleRatio(of hand: Hand) -> Double? { states[hand]?.ratio }

    public mutating func takeEvents() -> [HandGestureEvent] {
        defer { events = [] }
        return events
    }

    /// A frame for `hand`. `indexPinching`: the index pinch (with its own hysteresis);
    /// `isStroking`: an index stroke is drawing; `isPointing`: the hand is in pointer mode;
    /// `marker`: the hand's marker (window points); `view`: the canvas view (window points).
    public mutating func update(_ hand: Hand, pose: HandPose, indexPinching: Bool, isStroking: Bool, isPointing: Bool,
                                marker: CGPoint, view: CGRect, at time: TimeInterval) {
        var state = states[hand] ?? State()
        defer { states[hand] = state }
        guard let raw = pose.middleRatio, let index = pose.indexRatio else { return }
        let scale = HandTrackingSettings.pointerScale
        let ratio = state.filter.filter(raw * scale, at: time) / scale
        state.ratio = ratio

        guard state.isClosed else {
            if ratio < Self.closeBelow, index > Self.indexClearance, !indexPinching, !isStroking, !isPointing {
                state.isClosed = true
                state.closedAt = time
                state.cancelled = false
            }
            return
        }

        // Pending: an index pinch, the index near, a stroke or pointer mode cancels it.
        if state.menu == nil, indexPinching || index <= Self.indexClearance || isStroking || isPointing {
            state.cancelled = true
        }
        if ratio > Self.openAbove {
            state.isClosed = false
            if let menu = state.menu {
                events.append(menu.selected.map { .menuPicked(hand, item: $0) } ?? .menuCancelled(hand))
                state.menu = nil
            } else if !state.cancelled, time - state.closedAt < Self.holdAfter {
                events.append(.swapTools(hand))
            }
            return
        }
        if state.menu == nil, !state.cancelled, time - state.closedAt >= Self.holdAfter - 1e-9 {
            let centre = Self.menuCentre(marker: marker, in: view)
            state.menu = HandQuickMenuState(centre: centre, selected: Self.sector(of: marker, from: centre))
            events.append(.menuOpened(hand, centre: centre))
        } else if var menu = state.menu {
            menu.selected = Self.sector(of: marker, from: menu.centre)
            state.menu = menu
        }
    }

    /// The hand has gone: an open menu cancels, a pending pinch ends with nothing.
    public mutating func lose(_ hand: Hand) {
        if states[hand]?.menu != nil { events.append(.menuCancelled(hand)) }
        states[hand] = nil
    }

    public mutating func loseAll() {
        for hand in Array(states.keys) { lose(hand) }
    }

    /// The menu's centre: the marker, kept so the whole menu (ring and items) is inside `view`;
    /// in a view too small for it, its middle.
    public static func menuCentre(marker: CGPoint, in view: CGRect) -> CGPoint {
        let reach = ringRadius + itemSize / 2
        func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            low > high ? (low + high) / 2 : min(max(value, low), high)
        }
        return CGPoint(x: clamp(marker.x, view.minX + reach, view.maxX - reach),
                       y: clamp(marker.y, view.minY + reach, view.maxY - reach))
    }

    /// The item (0...7, clockwise from the top) in the direction of `point` from `centre`; nil
    /// within the dead zone.
    public static func sector(of point: CGPoint, from centre: CGPoint) -> Int? {
        let dx = point.x - centre.x, dy = point.y - centre.y
        guard hypot(dx, dy) > deadZone else { return nil }
        // Clockwise from up, window points (y down).
        var angle = atan2(dx, -dy)
        if angle < 0 { angle += 2 * .pi }
        return Int((angle / (2 * .pi / CGFloat(itemCount))).rounded()) % itemCount
    }

    /// Item `index`'s centre, from the menu's centre.
    public static func itemOffset(_ index: Int) -> CGSize {
        let angle = CGFloat(index) * 2 * .pi / CGFloat(itemCount)
        return CGSize(width: ringRadius * sin(angle), height: -ringRadius * cos(angle))
    }
}

/// Step HM1: the last two different dock tools used in a document; a middle tap swaps between them.
public struct ToolHistory: Sendable, Equatable {
    /// Most recent first, at most two, never the same twice.
    public private(set) var tools: [String] = []

    public init() {}

    /// A dock tool came into use.
    public mutating func use(_ id: String) {
        guard tools.first != id else { return }
        tools.removeAll { $0 == id }
        tools.insert(id, at: 0)
        tools = Array(tools.prefix(2))
    }

    /// The tool a swap goes to: the other of the two; nil with no history.
    public var swapTarget: String? { tools.count == 2 ? tools[1] : nil }

    /// The dock tool an engine tool is: brush types are the dock's brush, the knife its own.
    public static func dockEntry(_ tool: Tool) -> ToolCatalog.Entry {
        switch tool {
        case .dropper: .dropper
        case .finger: .finger
        case .comb: .comb
        case .pen: .pen
        case .pencil: .pencil
        case .resist: .resist
        case .blot: .blot
        case let .brush(type): type == .knife ? .knife : .brush
        }
    }
}

/// Step HM1: the quick menu's eight items, clockwise from the top: Undo, four recent colours
/// (topped up from the palette), the material's main tool, Finger, Redo.
public struct QuickMenuItem: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case undo
        case colour(UInt32)
        case tool(String)
        case redo
    }

    public var kind: Kind
    public var label: String
    public var isEnabled: Bool

    public init(kind: Kind, label: String, isEnabled: Bool = true) {
        self.kind = kind
        self.label = label
        self.isEnabled = isEnabled
    }

    /// The eight items for a material: `recents` most recent first, `palette` its inks' colours.
    public static func items(recents: [UInt32], palette: [UInt32], material: MaterialParams) -> [QuickMenuItem] {
        var colours: [UInt32] = []
        for hex in recents + palette where !colours.contains(hex) && colours.count < 4 { colours.append(hex) }
        // The material's main tool: the dock's first that is not the Finger.
        let finger = ToolCatalog.Entry.finger
        let main = ToolCatalog.dock(for: material).first { $0.id != finger.rawValue }
            .flatMap { ToolCatalog.Entry(rawValue: $0.id) } ?? .brush
        var items = [QuickMenuItem(kind: .undo, label: "Undo")]
        items += colours.map { QuickMenuItem(kind: .colour($0), label: String(format: "#%06X", $0)) }
        while items.count < 5 { items.append(QuickMenuItem(kind: .colour(0), label: "No colour", isEnabled: false)) }
        items.append(QuickMenuItem(kind: .tool(main.rawValue), label: main.item(on: material).name))
        items.append(QuickMenuItem(kind: .tool(finger.rawValue), label: finger.item(on: material).name,
                                   isEnabled: finger.works(on: material)))
        items.append(QuickMenuItem(kind: .redo, label: "Redo"))
        return items
    }
}
