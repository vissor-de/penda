import CoreGraphics
import Foundation
import PendaEngine
import PendaUI

// MARK: - Steps HC1 and HC2: hands use Penda's own interface

/// The interface a hand can point at, in window points: the canvas as shown (where the hand's
/// canvas position lands), the chrome's regions (bars, dock, panels, the colour sheet, open menus)
/// and the targets inside them. The studio window's HandTargetRegistry builds it from the views.
public struct HandChrome: Sendable, Equatable {
    public struct Target: Sendable, Equatable {
        public var id: String
        public var kind: HandTargetKind
        public var frame: CGRect

        public init(id: String, kind: HandTargetKind = .tap, frame: CGRect) {
            self.id = id
            self.kind = kind
            self.frame = frame
        }

        public var centre: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

        /// From `point` to the nearest point of the frame: 0 inside it.
        public func distance(to point: CGPoint) -> CGFloat {
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            return hypot(dx, dy)
        }
    }

    /// An open menu or popover (HC2): its frame (a chrome region while open) and its items, first
    /// to last.
    public struct Menu: Sendable, Equatable {
        public var id: String
        public var frame: CGRect
        public var items: [String]

        public init(id: String, frame: CGRect, items: [String]) {
            self.id = id
            self.frame = frame
            self.items = items
        }
    }

    /// The canvas as shown (zoom and pan applied): where strokes land.
    public var canvas: CGRect
    /// Step HM4 (replacing HM3's fit): hand space, the window inset by its margin (the full-screen
    /// window in full screen). The camera maps onto it, so the bars, dock and panels are in reach
    /// at every zoom without leaving the camera's area. The canvas when not given.
    public var handArea: CGRect
    public var regions: [CGRect]
    public var targets: [Target]
    public var menus: [Menu]
    /// Step HM1: the canvas view as seen in the window (the quick menu stays inside it); the
    /// canvas when not given.
    public var view: CGRect

    public init(canvas: CGRect = .zero, handArea: CGRect? = nil, regions: [CGRect] = [], targets: [Target] = [],
                menus: [Menu] = [], view: CGRect? = nil) {
        self.canvas = canvas
        self.handArea = handArea ?? canvas
        self.regions = regions
        self.targets = targets
        self.menus = menus
        self.view = view ?? canvas
    }

    /// A share of the canvas (from its top left; outside 0...1 past its edges) in window points.
    public func windowPoint(_ share: SIMD2<Double>) -> CGPoint {
        CGPoint(x: canvas.minX + share.x * canvas.width, y: canvas.minY + share.y * canvas.height)
    }

    /// Step HM4: a hand-space share (of the hand area) in window points.
    public func handWindowPoint(_ hand: SIMD2<Double>) -> CGPoint {
        CGPoint(x: handArea.minX + hand.x * handArea.width, y: handArea.minY + hand.y * handArea.height)
    }

    /// Step HZ1: a window point as a hand-space share (of the hand area).
    public func handShare(_ point: CGPoint) -> SIMD2<Double> {
        guard handArea.width > 0, handArea.height > 0 else { return SIMD2(Double(point.x), Double(point.y)) }
        return SIMD2(Double((point.x - handArea.minX) / handArea.width), Double((point.y - handArea.minY) / handArea.height))
    }

    /// Steps HM3 and HM4: a hand-space share as a share of the canvas as shown, where it paints.
    /// When the hand area is the canvas it is the hand-space share itself.
    public func canvasShare(hand: SIMD2<Double>) -> SIMD2<Double> {
        guard handArea != canvas, canvas.width > 0, canvas.height > 0 else { return hand }
        let point = handWindowPoint(hand)
        return SIMD2((point.x - canvas.minX) / canvas.width, (point.y - canvas.minY) / canvas.height)
    }

}

/// What a hand does: paints (today's behaviour) or points at the interface.
public enum HandMode: Sendable, Equatable {
    case brush
    case pointer
}

/// One hand's pointer after a frame.
public struct HandPointerOutput: Sendable, Equatable {
    public var hand: Hand
    public var mode: HandMode
    /// The fingertip, window points.
    public var fingertip: CGPoint
    /// The target with this hand's focus (its highlight drawn behind it); nil off the chrome.
    public var focused: String?
    /// The target this hand's pinch holds (shown pressed), and whether it drags it.
    public var pressed: String?
    public var isDragging: Bool
    /// Step HS3: while another target on the rail dwells toward the focus, the highlight leans
    /// toward it (up to `HandPointerController.leanDistance` points).
    public var lean: CGVector

    public init(hand: Hand, mode: HandMode, fingertip: CGPoint, focused: String? = nil, pressed: String? = nil,
                isDragging: Bool = false, lean: CGVector = .zero) {
        self.hand = hand
        self.mode = mode
        self.fingertip = fingertip
        self.focused = focused
        self.pressed = pressed
        self.isDragging = isDragging
        self.lean = lean
    }
}

/// What a hand did to the interface this frame, for the app to perform with the controls' own
/// closures.
public enum HandPointerEvent: Sendable, Equatable {
    /// A tap: the target's action, once.
    case tap(String)
    /// A drag began (HP3: the pinch closed on a drag-capable target).
    case dragBegan(String)
    /// A slider: the value moved by `offset` of the slider's whole range since the drag began.
    case slider(String, offset: Double)
    /// A 2D area: the point, as a share of the area's width and height, kept inside it.
    case area(String, point: CGPoint)
    /// A scrolling list: moved by `delta` points this frame.
    case scroll(String, delta: CGSize)
    /// The drag ended; `velocity` (points a second) for a list's momentum.
    case dragEnded(String, velocity: CGSize)
    /// A menu the hands left for 400 ms: close it as a click outside would.
    case closeMenu(String)
}

/// Steps HP1 and HP3: what a hand's last pinch on the interface came to, for the debug HUD.
public enum HandPointerOutcome: Sendable, Equatable, CustomStringConvertible {
    /// A tap target released: its action ran.
    case tap(String)
    /// A drag target held (the slider, area or list follows the hand).
    case grab(String)
    /// A drag target let go.
    case release(String)
    /// The hand was lost while it held the target; no action.
    case lost(String)
    /// The pinch closed with no target to hold.
    case noTarget

    public var description: String {
        switch self {
        case let .tap(id): "tap \(id)"
        case let .grab(id): "grab \(id)"
        case let .release(id): "release \(id)"
        case let .lost(id): "lost \(id)"
        case .noTarget: "no target"
        }
    }
}

/// Pointer mode, focus and the pinch, for each hand on its own (steps HC1 and HC2). Pure: frames
/// carry their time and the chrome is given, so tests drive it as the camera does.
///
/// Mode (HC1; sticky since PC1): a hand starts pointing when its fingertip is inside a chrome
/// region (a bar, the dock, a panel, an open menu) grown by `regionGrowth` (24 pt) and it is not
/// drawing a stroke; it paints again only once it has been outside every region grown by
/// `regionLeave` (96 pt since PC2) for `leaveDelay` (300 ms), never while it holds a control.
///
/// Focus (PC1, replacing HC2's distance ratio): on entering pointer mode, the target of the
/// region whose frame is nearest the fingertip. The focused target keeps the focus while the
/// fingertip is inside its frame grown by `keepMargin` (16 pt since PC2); another takes it when
/// the fingertip is inside that target's frame grown by `takeMargin` (0 pt: inside it). Between targets the
/// focus stays where it was. With none, a pinch does nothing ("no target").
///
/// Grab and release (HP3): when the pinch closes, the focused target is held at once (shown
/// pressed) and the focus stays on it for the whole hold. A tap target's action runs when the pinch
/// opens, however long it was held and wherever the fingertip went. A drag target (slider, 2D
/// area, list) is grabbed at once and follows the fingertip from the grab: a slider relative to
/// its value at the grab (fine control below 60 pt/s), an area absolutely, a list by the deltas.
/// Until the fingertip has moved 4 pt in all nothing changes, so a pinch and release in place
/// leaves the value as it was. The only cancel is the hand being lost (`lose`). The pipeline
/// decides when the pinch has opened: it holds a press through 100 ms of the pinch looking open
/// and 250 ms of the hand unseen. Two hands may focus one target; the first pinch has it until
/// it lets go.
///
/// Menus: when one opens, a pointing hand's focus moves to its first item; once a hand has been
/// in it, 400 ms with no hand in it closes it.
///
/// Step HP1: while the fingers close (`isClosing`) or pinch, the focus does not switch, so the
/// press lands on the target the hand was on.
///
/// Step MS1, magnetic rails (when the pipeline gives the hand's motion): the chrome's rails
/// (`HandRail.build`) replace the mode rules above. A hand is captured when its absolute pointer
/// enters a rail's capture zone (MS2: 100 pt under the top row, 60 pt round a second dock row,
/// 100 pt over a bottom dock, 60 pt beside a side panel, 24 pt round a sheet) and it is not
/// drawing a stroke; the pointer snaps to the nearest target (along the axis; across, on the
/// rail's line) and from then moves relatively: the raw knuckle's movement in hand units, 500 pt
/// a hand unit at 0.5 hu/s or slower rising to 2000 at 2.5 hu/s (MS2), kept to the rail and
/// smoothed by the PC1 pointer filter. Focus is the target under
/// the pointer with PC2's margins. Movement toward the canvas across the rail adds up as a pull
/// (decaying at 1 hu/s as the hand moves back); at 0.30 hu the hand is released to the brush, never
/// while closing, pinching or holding. A free rail (a sheet, a menu) releases when pushed 0.30 hu
/// past its edge. A released rail captures again only once the absolute pointer has left it; a
/// rail under the absolute pointer at release takes the hand at once (top row to side panel). A
/// grabbed horizontal slider in a vertical rail moves its whole range in 1.5 hu across, and the
/// rail holds still while a press is held there.
public struct HandPointerController: Sendable {
    /// A hand starts pointing this far round a region (and an open menu counts it as in it).
    public static let regionGrowth: CGFloat = 24
    /// Steps PC1, PC2: a pointing hand leaves only once outside every region grown this far...
    public static let regionLeave: CGFloat = 96
    /// ...for this long (HC1: 150 ms at 24 pt; PC1: 200 ms at 72 pt; PC2 from PC1's sweep).
    public static let leaveDelay: TimeInterval = 0.300
    /// Steps PC1, PC2: the focused target keeps the focus within this margin round its frame...
    public static let keepMargin: CGFloat = 16
    /// ...and another takes it within this margin round its own (PC2: 0, inside its frame).
    public static let takeMargin: CGFloat = 0

    /// Step PC1: the stickiness rules (the statics above; tests replay sessions with others).
    public struct Rules: Sendable, Equatable {
        public var regionLeave: CGFloat = HandPointerController.regionLeave
        public var leaveDelay: TimeInterval = HandPointerController.leaveDelay
        public var keepMargin: CGFloat = HandPointerController.keepMargin
        public var takeMargin: CGFloat = HandPointerController.takeMargin
        /// Step HS3: on a rail, another target takes the focus once the pointer is this deep in
        /// its zone for `focusDwell` (0 and 0: PC2's rule, the zone takes it at once).
        public var dwellDepth: CGFloat = HandPointerController.dwellDepth
        public var focusDwell: TimeInterval = HandPointerController.focusDwell
        /// Step HS3: vertical rails' speed, points a hand unit, slow and fast.
        public var sideGains: ClosedRange<Double> = HandPointerController.sideSlowGain...HandPointerController.sideFastGain

        public init(regionLeave: CGFloat = HandPointerController.regionLeave, leaveDelay: TimeInterval = HandPointerController.leaveDelay,
                    keepMargin: CGFloat = HandPointerController.keepMargin, takeMargin: CGFloat = HandPointerController.takeMargin,
                    dwellDepth: CGFloat = HandPointerController.dwellDepth, focusDwell: TimeInterval = HandPointerController.focusDwell) {
            self.regionLeave = regionLeave
            self.leaveDelay = leaveDelay
            self.keepMargin = keepMargin
            self.takeMargin = takeMargin
            self.dwellDepth = dwellDepth
            self.focusDwell = focusDwell
        }
    }

    /// Step HS3: a rail's focus moves only when the pointer is 8 pt into another target's zone for
    /// 80 ms (hand tremor moves a rail pointer about 15 pt: PC2's zone edge flickered); the
    /// highlight leans up to 6 pt toward the candidate meanwhile.
    public static let dwellDepth: CGFloat = 8
    public static let focusDwell: TimeInterval = 0.08
    public static let leanDistance: CGFloat = 6
    /// Step HS3: a scroll's fling velocity, smoothed over this time constant (it was 0.5 a frame:
    /// at 30 fps the same, at 60 fps it would have been twice as quick).
    public static let flingSmoothing: TimeInterval = (1.0 / 30) / log(2)

    public var rules = Rules()

    /// Steps MS1, MS2: the captured pointer's speed, points a hand unit: `railSlowGain` at or under
    /// `railSlowSpeed` hu/s, rising linearly to `railFastGain` at `railFastSpeed` and above. MS2:
    /// 500 to 2000 (MS1's 200 to 400 needed three image widths to cross a 1900 pt row): a 48 pt
    /// button is about 0.1 hu when slow, a flick of about 1 hu crosses the row.
    public static let railSlowGain: Double = 500
    public static let railFastGain: Double = 2000
    /// Step HS3: vertical rails (side panels, controls 50 pt apart) are slower: 300 to 1500.
    public static let sideSlowGain: Double = 300
    public static let sideFastGain: Double = 1500
    public static let railSlowSpeed: Double = 0.5
    public static let railFastSpeed: Double = 2.5
    /// Step MS1: a grabbed slider in a vertical rail reads its fine-control speed at this many
    /// points a hand unit (unchanged by MS2's faster rails).
    public static let railSliderPoints: Double = 200
    /// Step MS1: the pull toward the canvas that releases a captured hand, hand units, and how fast
    /// it decays as the hand moves back, hand units a second.
    public static let releasePull: Double = 0.30
    public static let pullDecay: Double = 1
    /// Step MS1: a grabbed horizontal slider in a vertical rail: its whole range across this many
    /// hand units.
    public static let railSliderSpan: Double = 1.5

    /// Step MS1: points a hand unit at `speed` hand units a second.
    /// HS3: `axis` vertical, `sideSlowGain` to `sideFastGain`.
    public static func railGain(speed: Double, axis: HandRail.Axis = .horizontal,
                                sideGains: ClosedRange<Double> = sideSlowGain...sideFastGain) -> Double {
        let t = min(max((speed - railSlowSpeed) / (railFastSpeed - railSlowSpeed), 0), 1)
        let (slow, fast) = axis == .vertical ? (sideGains.lowerBound, sideGains.upperBound) : (railSlowGain, railFastGain)
        return slow + (fast - slow) * t
    }

    /// Step MS1: the rail position's filter (the pipeline's pointer tuning, PC1).
    public var railTuning = (minCutoff: HandTrackingSettings.pointerMinCutoff, beta: HandTrackingSettings.pointerBeta)
    /// A slider moved slower than this (points a second) moves 0.4 as far: fine control.
    public static let fineSpeed: CGFloat = 60
    public static let fineGain: CGFloat = 0.4
    /// A menu with no hand in it this long closes.
    public static let menuCloseDelay: TimeInterval = 0.400
    /// Step HP3: a drag changes nothing until the fingertip has moved this far in all, points.
    public static let dragDeadZone: CGFloat = 4

    struct Press: Sendable {
        var id: String
        var kind: HandTargetKind
        var start: TimeInterval
        var dragging = false
        var offset: Double = 0
        var velocity: CGSize = .zero
        /// HP3: how far the fingertip has moved since the grab (its path), and list movement not
        /// yet sent while inside the dead zone.
        var travel: CGFloat = 0
        var pendingScroll: CGSize = .zero
    }

    struct State: Sendable {
        var mode: HandMode = .brush
        var fingertip: CGPoint?
        var time: TimeInterval?
        var wasPinching = false
        var focused: String?
        /// Step PC1: the target under the fingertip when a menu opened (the one that opened it):
        /// it cannot take the focus from the menu's first item until the fingertip leaves it.
        var opener: String?
        var press: Press?
        var menus: Set<String> = []
        /// HC1: since when a pointing hand has been outside every grown region.
        var outsideSince: TimeInterval?
        /// Step MS1: rails are on for this hand (its motion has been given).
        var railsOn = false
        /// The captured rail, the pointer on it (before and after the filter), the pull toward
        /// the canvas (hand units), the knuckle last frame, a released rail not yet left, the rail
        /// a menu took the hand from, and when the hand was captured.
        var rail: String?
        var railPoint: CGPoint = .zero
        var railShown: CGPoint = .zero
        var railFilter = PointFilter()
        var railScale: Double = 1
        var pull: Double = 0
        var knuckle: SIMD2<Double>?
        var disarmed: String?
        var returnRail: String?
        /// Step HS3: the target dwelling toward the rail's focus, and since when.
        var candidate: String?
        var candidateSince: TimeInterval?
    }

    /// Step MS1: the rails of the chrome last seen.
    private var railCache: (chrome: HandChrome, rails: [HandRail])?

    private var states: [Hand: State] = [:]
    private var events: [HandPointerEvent] = []
    /// Each open menu: when a hand was last in it (nil: none has been yet), and whether it was closed.
    private var menuSeen: [String: TimeInterval] = [:]
    private var menuClosed: Set<String> = []
    /// Step HP1: each hand's last outcome (kept when the hand goes, for the debug HUD).
    private var outcomes: [Hand: HandPointerOutcome] = [:]
    /// Step HR1: the pinches that came to nothing ("no target") or were lost, since the last take.
    private var misses: [HandPointerOutcome] = []

    public init() {}

    /// Step HP1: what `hand`'s last pinch on the interface came to.
    public func lastOutcome(of hand: Hand) -> HandPointerOutcome? { outcomes[hand] }

    /// Step HR1: the "no target" and "lost" outcomes since the last call, for a recorded session.
    public mutating func takeMisses() -> [HandPointerOutcome] {
        defer { misses = [] }
        return misses
    }

    /// Step HP1: whether `hand` holds a press on a target.
    public func isPressing(_ hand: Hand) -> Bool { states[hand]?.press != nil }

    /// Step HR1: the target `hand` holds and whether it drags it.
    public func press(of hand: Hand) -> (id: String, dragging: Bool)? {
        states[hand]?.press.map { ($0.id, $0.dragging) }
    }

    public func mode(of hand: Hand) -> HandMode { states[hand]?.mode ?? .brush }

    /// Step MS1: the rail `hand` is captured by, and its pull toward the canvas (hand units).
    public func rail(of hand: Hand) -> String? { states[hand]?.rail }
    public func pull(of hand: Hand) -> Double? { states[hand]?.rail == nil ? nil : states[hand]?.pull }

    /// Step MS1: the rails of `chrome` (cached while the layout stays).
    mutating func rails(_ chrome: HandChrome) -> [HandRail] {
        if let railCache, railCache.chrome == chrome { return railCache.rails }
        let rails = HandRail.build(chrome)
        railCache = (chrome, rails)
        return rails
    }
    public func focus(of hand: Hand) -> String? { states[hand]?.focused }

    /// What the hands did since the last call, in order.
    public mutating func takeEvents() -> [HandPointerEvent] {
        defer { events = [] }
        return events
    }

    /// The tapped targets among `takeEvents`, for callers that only tap.
    public static func taps(_ events: [HandPointerEvent]) -> [String] {
        events.compactMap { if case let .tap(id) = $0 { id } else { nil } }
    }

    private func pressedByOther(_ id: String, than hand: Hand) -> Bool {
        states.contains { $0.key != hand && $0.value.press?.id == id }
    }

    private static func grown(_ rect: CGRect, by margin: CGFloat = regionGrowth) -> CGRect { rect.insetBy(dx: -margin, dy: -margin) }

    /// The regions (bars, dock, panels and open menus) grown by `margin` that the point is inside.
    static func regions(at point: CGPoint, in chrome: HandChrome, growth margin: CGFloat = regionGrowth) -> [CGRect] {
        (chrome.regions + chrome.menus.map(\.frame)).map { grown($0, by: margin) }.filter { $0.contains(point) }
    }

    /// Step PC1: the target of the regions `over` whose frame is nearest `point`.
    static func nearest(to point: CGPoint, over: [CGRect], in chrome: HandChrome) -> HandChrome.Target? {
        chrome.targets.filter { target in over.contains { $0.intersects(target.frame) } }
            .min { $0.distance(to: point) < $1.distance(to: point) }
    }

    /// A frame for `hand`: its fingertip (window points), its pinch (with the pipeline's
    /// hysteresis), whether it is drawing a stroke, the time and the chrome. `isClosing` (HP1):
    /// the fingers are closing but the pinch is not in yet.
    public mutating func update(_ hand: Hand, fingertip absolute: CGPoint, isPinching: Bool, isClosing: Bool = false,
                                isStroking: Bool, at time: TimeInterval, chrome: HandChrome,
                                motion: HandRailMotion? = nil, isLettingGo: Bool = false) -> HandPointerOutput {
        var state = states[hand] ?? State()
        var fingertip = absolute
        let dt = state.time.map { max(time - $0, 0) } ?? 0
        let previous = state.fingertip ?? fingertip
        // HC1 and PC1: in at 24 pt round a region, out only past 72 pt for 200 ms.
        let over = Self.regions(at: fingertip, in: chrome)
        var entered = false
        // MS1: with the hand's motion, the rails decide the mode and where the pointer is.
        if motion != nil { state.railsOn = true }
        var railMove: CGVector?
        if state.railsOn {
            railMove = railStep(&state, absolute: absolute, motion: motion, isPinching: isPinching, isClosing: isClosing,
                                isStroking: isStroking, isLettingGo: isLettingGo, dt: dt, at: time, chrome: chrome)
            if state.rail != nil {
                state.mode = .pointer
                fingertip = state.railShown
            } else {
                state.mode = .brush
                state.focused = nil
            }
        } else {
        switch state.mode {
        case .brush:
            if !over.isEmpty, !isStroking {
                state.mode = .pointer
                state.focused = nil
                state.outsideSince = nil
                entered = true
            }
        case .pointer:
            if !Self.regions(at: fingertip, in: chrome, growth: rules.regionLeave).isEmpty || state.press != nil {
                state.outsideSince = nil
            } else {
                let since = state.outsideSince ?? time
                state.outsideSince = since
                if time - since >= rules.leaveDelay - 1e-9 {
                    state.mode = .brush
                    state.focused = nil
                    state.outsideSince = nil
                }
            }
        }
        }

        guard state.mode == .pointer else {
            state.press = nil
            state.menus = Set(chrome.menus.map(\.id))
            state.fingertip = fingertip
            state.wasPinching = isPinching
            state.time = time
            states[hand] = state
            updateMenus(chrome, at: time)
            return HandPointerOutput(hand: hand, mode: .brush, fingertip: fingertip)
        }

        // A menu just opened: the focus moves onto its first item.
        let open = Set(chrome.menus.map(\.id))
        for menu in chrome.menus where !state.menus.contains(menu.id) {
            if state.press == nil, let first = menu.items.first, chrome.targets.contains(where: { $0.id == first }) {
                state.opener = state.focused
                state.focused = first
            }
        }
        state.menus = open

        // Focus: locked while the pinch holds a target; else snapped to a target.
        if state.press == nil {
            let current = state.focused.flatMap { id in chrome.targets.first { $0.id == id } }
            if current == nil { state.focused = nil }
            if let opener = state.opener,
               !(chrome.targets.first { $0.id == opener }.map { Self.grown($0.frame, by: rules.keepMargin).contains(fingertip) } ?? false) {
                state.opener = nil
            }
            // HP1: no switch while the fingers close or pinch.
            let railed = state.rail.flatMap { id in rails(chrome).first { $0.id == id } }
            if isClosing || isPinching || railed == nil || railed?.axis == .free {
                state.candidate = nil
                state.candidateSince = nil
            }
            if !isClosing, !isPinching, let railed, railed.axis != .free {
                // MS1: along a row or column, the target whose zone holds the pointer; in gaps the
                // focus stays. HS3: another target takes it once the pointer is `dwellDepth` into
                // its zone for `focusDwell`; short of that (a tremor across the edge) the focus
                // stays while the pointer is within its zone plus `keepMargin`, and beyond that too
                // until a target qualifies.
                let along = railed.axis == .horizontal ? fingertip.x : fingertip.y
                let focusedSpan = state.focused.flatMap { railed.zone(of: $0) }
                var deepIn: String?
                if let id = railed.zone(at: along), id != state.focused, let span = railed.zone(of: id),
                   along >= span.lowerBound + rules.dwellDepth, along <= span.upperBound - rules.dwellDepth {
                    deepIn = id
                }
                if let deepIn {
                    if state.candidate != deepIn {
                        state.candidate = deepIn
                        state.candidateSince = time
                    }
                    if let since = state.candidateSince, time - since >= rules.focusDwell - 1e-9 {
                        state.focused = deepIn
                        state.candidate = nil
                        state.candidateSince = nil
                    }
                } else {
                    state.candidate = nil
                    state.candidateSince = nil
                    if focusedSpan == nil, let id = railed.zone(at: along) { state.focused = id }
                }
            } else if !isClosing, !isPinching {
                if let current, Self.grown(current.frame, by: rules.keepMargin).contains(fingertip) {
                    // PC1: kept within 10 pt of its frame.
                } else if let under = chrome.targets.filter({ $0.id != state.opener && Self.grown($0.frame, by: rules.takeMargin).contains(fingertip) })
                    .min(by: { $0.distance(to: fingertip) < $1.distance(to: fingertip) }) {
                    // PC1: the target under the fingertip (within 4 pt) takes it.
                    state.focused = under.id
                } else if current == nil || entered, let nearest = Self.nearest(to: fingertip, over: over, in: chrome) {
                    // On entry (or with none yet, over a region): the nearest frame of the region.
                    state.focused = nearest.id
                }
                // Otherwise, between targets: the focus stays where it was.
            }
        }

        // The pinch (HP3): held at once; a tap fires on release; a drag grabs at once.
        let focusedTarget = state.focused.flatMap { id in chrome.targets.first { $0.id == id } }
        if isPinching && !state.wasPinching {
            if let target = focusedTarget, !pressedByOther(target.id, than: hand) {
                var press = Press(id: target.id, kind: target.kind, start: time)
                if target.kind.drags {
                    press.dragging = true
                    events.append(.dragBegan(target.id))
                    outcomes[hand] = .grab(target.id)
                }
                state.press = press
            } else {
                outcomes[hand] = .noTarget
                misses.append(outcomes[hand]!)
            }
        } else if !isPinching && state.wasPinching {
            if let press = state.press {
                if press.dragging {
                    events.append(.dragEnded(press.id, velocity: press.travel >= Self.dragDeadZone ? press.velocity : .zero))
                    outcomes[hand] = .release(press.id)
                } else {
                    events.append(.tap(press.id))
                    outcomes[hand] = .tap(press.id)
                }
            }
            state.press = nil
        } else if isLettingGo, state.press?.dragging == true {
            // HS1: the fingers are opening past `holdRelease` (the release grace is running): the
            // dragged control holds still, so a release does not move it.
        } else if var press = state.press, press.dragging, let move = railMove, case .slider(.horizontal) = press.kind,
                  let rail = state.rail.flatMap({ id in rails(chrome).first { $0.id == id } }), rail.axis == .vertical {
            // MS1: a horizontal slider in a vertical rail: its whole range in 1.5 hu across (fine
            // control below the 60 pt/s of HP3, at 200 pt a hand unit).
            let along = Double(move.dx)
            let speed = dt > 0 ? abs(along) * Self.railSliderPoints / dt : 0
            let gain = speed < Double(Self.fineSpeed) ? Double(Self.fineGain) : 1
            let wasLive = press.travel >= Self.dragDeadZone
            press.travel += CGFloat(abs(along) * Self.railSliderPoints)
            press.offset += gain * along / Self.railSliderSpan
            if press.travel >= Self.dragDeadZone, along != 0 || !wasLive { events.append(.slider(press.id, offset: press.offset)) }
            state.press = press
        } else if var press = state.press, press.dragging, let target = chrome.targets.first(where: { $0.id == press.id }) {
            let delta = CGSize(width: fingertip.x - previous.x, height: fingertip.y - previous.y)
            let wasLive = press.travel >= Self.dragDeadZone
            press.travel += hypot(delta.width, delta.height)
            let live = press.travel >= Self.dragDeadZone
            switch press.kind {
            case let .slider(axis):
                let along = axis == .horizontal ? delta.width : delta.height
                let length = axis == .horizontal ? target.frame.width : target.frame.height
                let speed = dt > 0 ? abs(along) / CGFloat(dt) : 0
                let gain = speed < Self.fineSpeed ? Self.fineGain : 1
                if length > 0, along != 0 { press.offset += Double(gain * along / length) }
                if live, along != 0 || !wasLive { events.append(.slider(press.id, offset: press.offset)) }
            case .area2D:
                if live { events.append(.area(press.id, point: Self.share(fingertip, in: target.frame))) }
            case .scroll:
                press.pendingScroll.width += delta.width
                press.pendingScroll.height += delta.height
                if live, press.pendingScroll != .zero {
                    events.append(.scroll(press.id, delta: press.pendingScroll))
                    press.pendingScroll = .zero
                }
                if dt > 0 {
                    // HS3: by time, not per frame (0.5 a frame at 30 fps, as before).
                    let k = 1 - exp(-dt / Self.flingSmoothing)
                    press.velocity = CGSize(width: press.velocity.width * (1 - k) + delta.width / dt * k,
                                            height: press.velocity.height * (1 - k) + delta.height / dt * k)
                }
            case .tap:
                break
            }
            state.press = press
        }

        state.fingertip = fingertip
        state.wasPinching = isPinching
        state.time = time
        states[hand] = state
        updateMenus(chrome, at: time)
        if state.press != nil {
            state.candidate = nil
            state.candidateSince = nil
            states[hand] = state
        }
        // HS3: the highlight leans toward a dwelling candidate, more as the dwell runs.
        var lean = CGVector.zero
        if let candidate = state.candidate, let since = state.candidateSince,
           let from = state.focused.flatMap({ id in chrome.targets.first { $0.id == id } }),
           let to = chrome.targets.first(where: { $0.id == candidate }) {
            let dx = to.centre.x - from.centre.x, dy = to.centre.y - from.centre.y
            let length = hypot(dx, dy)
            let progress = rules.focusDwell > 0 ? min(max((time - since) / rules.focusDwell, 0), 1) : 1
            if length > 0 {
                let size = Self.leanDistance * CGFloat(progress)
                lean = CGVector(dx: dx / length * size, dy: dy / length * size)
            }
        }
        return HandPointerOutput(hand: hand, mode: .pointer, fingertip: fingertip, focused: state.focused,
                                 pressed: state.press?.id, isDragging: state.press?.dragging ?? false, lean: lean)
    }

    /// Step MS1: capture, movement, pull and release for one frame; the hand's movement this
    /// frame in hand units (window directions), nil with no motion.
    private mutating func railStep(_ state: inout State, absolute: CGPoint, motion: HandRailMotion?, isPinching: Bool,
                                   isClosing: Bool, isStroking: Bool, isLettingGo: Bool, dt: TimeInterval, at time: TimeInterval,
                                   chrome: HandChrome) -> CGVector? {
        let rails = rails(chrome)
        func rail(_ id: String?) -> HandRail? { id.flatMap { id in rails.first { $0.id == id } } }
        var move: CGVector?
        if let motion, motion.unit > 0 {
            if let last = state.knuckle {
                // Mirrored across (the screen is a mirror); image y runs up, the window's down.
                move = CGVector(dx: -(motion.knuckle.x - last.x) / motion.unit, dy: -(motion.knuckle.y - last.y) / motion.unit)
            }
            state.knuckle = motion.knuckle
        }
        let step = move ?? .zero
        let scale = HandTrackingSettings.pointerScale / max(Double(chrome.handArea.width), 1)

        func capture(_ target: HandRail, at point: CGPoint, exact: Bool = false) {
            let snapped = target.snap(point)
            let start = exact ? target.clamp(point) : snapped.point
            state.rail = target.id
            state.railPoint = start
            state.railShown = start
            state.railScale = scale
            state.railFilter = PointFilter(minCutoff: railTuning.minCutoff, beta: railTuning.beta,
                                           derivativeCutoff: HandTrackingSettings.derivativeCutoff)
            state.railFilter.update(SIMD2(Float(Double(start.x) * scale), Float(Double(start.y) * scale)), at: time)
            state.pull = 0
            state.disarmed = nil
            if !exact { state.focused = snapped.target?.id }
        }

        // The captured rail went (a menu or sheet closed): back to the rail the menu took the hand
        // from, else a rail under the absolute pointer, else the brush.
        if state.rail != nil, rail(state.rail) == nil {
            state.rail = nil
            if let back = rail(state.returnRail) {
                capture(back, at: state.railPoint)
            } else if state.press == nil, !isStroking, let under = HandRail.capturing(absolute, in: rails) {
                capture(under, at: absolute)
            }
            state.returnRail = nil
        }
        // A menu just opened from a captured hand: the menu's rail takes it, on the first item.
        if let current = state.rail, state.press == nil {
            for menu in chrome.menus where !state.menus.contains(menu.id) {
                if let menuRail = rails.first(where: { $0.menuID == menu.id }), let first = menu.items.first,
                   let item = chrome.targets.first(where: { $0.id == first }) {
                    state.returnRail = current
                    capture(menuRail, at: item.centre, exact: true)
                    return move
                }
            }
        }
        // Free: captured on entering a rail (not one just released and not yet left).
        guard let current = rail(state.rail) else {
            if let disarmed = rail(state.disarmed), disarmed.captures(absolute) {} else { state.disarmed = nil }
            if !isStroking, state.press == nil,
               let target = HandRail.capturing(absolute, in: rails.filter { $0.id != state.disarmed }) {
                capture(target, at: absolute)
            }
            return move
        }

        // Captured: the pointer moves along the rail, held still while a press is held on a
        // vertical rail or on a tap target.
        let speed = dt > 0 ? Double(hypot(step.dx, step.dy)) / dt : 0
        let gain = Self.railGain(speed: speed, axis: current.axis, sideGains: rules.sideGains)
        let frozen = state.press.map { current.axis == .vertical || $0.kind == .tap || isLettingGo } ?? false
        var overshoot: Double = 0
        if !frozen {
            var point = state.railPoint
            point.x += CGFloat(gain) * step.dx
            point.y += CGFloat(gain) * step.dy
            let kept = current.clamp(point)
            if current.axis == .free { overshoot = Double(hypot(point.x - kept.x, point.y - kept.y)) / gain }
            state.railPoint = kept
        } else {
            state.railPoint = current.clamp(state.railPoint)
        }
        state.railFilter.update(SIMD2(Float(Double(state.railPoint.x) * state.railScale),
                                      Float(Double(state.railPoint.y) * state.railScale)), at: time)
        let shown = state.railFilter.position
        state.railShown = current.clamp(CGPoint(x: Double(shown.x) / state.railScale, y: Double(shown.y) / state.railScale))

        // The pull: across toward the canvas (a free rail: past its edge) adds; moving back decays
        // it at 1 hu/s; away from the canvas never releases.
        let mayRelease = state.press == nil && !isPinching && !isClosing
        let toward: Double
        switch current.axis {
        case .horizontal: toward = Double(step.dy * current.canvasSide)
        case .vertical: toward = Double(step.dx * current.canvasSide)
        case .free: toward = overshoot > 0 ? overshoot : (step == .zero ? 0 : -1)
        }
        if toward > 0, mayRelease {
            state.pull += toward
        } else if toward < 0 {
            state.pull = max(state.pull - Self.pullDecay * dt, 0)
        }
        if mayRelease, state.pull >= Self.releasePull - 1e-9 {
            state.rail = nil
            state.pull = 0
            state.disarmed = current.id
            state.returnRail = nil
            // MS1 6: a rail under the absolute pointer takes the hand at once (top row to side panel).
            if !isStroking, let next = HandRail.capturing(absolute, in: rails.filter { $0.id != current.id }) {
                capture(next, at: absolute)
            }
        }
        return move
    }

    /// A point as a share of `frame`, kept inside it.
    static func share(_ point: CGPoint, in frame: CGRect) -> CGPoint {
        CGPoint(x: min(max((point.x - frame.minX) / max(frame.width, 1), 0), 1),
                y: min(max((point.y - frame.minY) / max(frame.height, 1), 0), 1))
    }

    /// Menus: a hand in one keeps it; once one has been, 400 ms with none closes it.
    private mutating func updateMenus(_ chrome: HandChrome, at time: TimeInterval) {
        let open = Set(chrome.menus.map(\.id))
        menuSeen = menuSeen.filter { open.contains($0.key) }
        menuClosed.formIntersection(open)
        for menu in chrome.menus where !menuClosed.contains(menu.id) {
            let inside = states.values.contains { state in
                state.mode == .pointer && state.fingertip.map { Self.grown(menu.frame).contains($0) } == true
            }
            if inside {
                menuSeen[menu.id] = time
            } else if let seen = menuSeen[menu.id], time - seen >= Self.menuCloseDelay - 1e-9 {
                events.append(.closeMenu(menu.id))
                menuClosed.insert(menu.id)
            }
        }
    }

    /// The hand has gone: its pointer and any press end, with no action (a drag ends where it is).
    public mutating func lose(_ hand: Hand) {
        if let press = states[hand]?.press {
            if press.dragging { events.append(.dragEnded(press.id, velocity: .zero)) }
            outcomes[hand] = .lost(press.id)
            misses.append(outcomes[hand]!)
        }
        states[hand] = nil
    }

    public mutating func loseAll() {
        for hand in Array(states.keys) { lose(hand) }
    }

    /// Step HD1: a hand's focus clears (its input paused; any hold already let go).
    public mutating func clearFocus(_ hand: Hand) {
        states[hand]?.focused = nil
    }
}
