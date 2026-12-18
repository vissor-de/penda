import Foundation
import PendaEngine
import PendaUI

// MARK: - Poses

/// Which hand: the person's own left or right (Vision's chirality).
public enum Hand: String, Sendable, CaseIterable, Codable {
    case left
    case right

    public var source: ContactSource { self == .left ? .handLeft : .handRight }
}

/// One hand as Vision sees it in one camera frame (step 4.10): the joints the pipeline reads, in
/// Vision's normalised image coordinates (0...1, origin bottom left, the camera's own unmirrored
/// view). Built from `VNHumanHandPoseObservation` in the app, or from fixtures in tests.
public struct HandPose: Sendable, Equatable {
    public var hand: Hand?
    public var thumbTip: SIMD2<Double>
    public var indexTip: SIMD2<Double>
    /// The knuckles across the palm: index and little finger MCP joints (the palm's width).
    public var indexKnuckle: SIMD2<Double>
    public var littleKnuckle: SIMD2<Double>
    public var wrist: SIMD2<Double>
    /// Step HM1: the middle finger's tip (12) and knuckle (9); nil when Vision missed them.
    public var middleTip: SIMD2<Double>?
    public var middleKnuckle: SIMD2<Double>?

    public init(hand: Hand?, thumbTip: SIMD2<Double>, indexTip: SIMD2<Double>, indexKnuckle: SIMD2<Double>,
                littleKnuckle: SIMD2<Double>, wrist: SIMD2<Double>, middleTip: SIMD2<Double>? = nil,
                middleKnuckle: SIMD2<Double>? = nil) {
        self.hand = hand
        self.thumbTip = thumbTip
        self.indexTip = indexTip
        self.indexKnuckle = indexKnuckle
        self.littleKnuckle = littleKnuckle
        self.wrist = wrist
        self.middleTip = middleTip
        self.middleKnuckle = middleKnuckle
    }

    /// Steps HM1 and HD1: the hand's size in raw image units, wrist (0) to middle knuckle (9);
    /// without the middle knuckle, 1.6 × the palm's width (index to little knuckle).
    public var handSize: Double {
        if let middleKnuckle {
            let size = simd_distance_d(wrist, middleKnuckle)
            if size > 1e-6 { return size }
        }
        return HandDistanceSettings.palmToSize * palmWidth
    }

    /// Step HM1: wrist to middle knuckle, only when Vision saw the middle knuckle.
    private var measuredSize: Double? {
        guard let middleKnuckle else { return nil }
        let size = simd_distance_d(wrist, middleKnuckle)
        return size > 1e-6 ? size : nil
    }

    /// Step HM1: thumb tip to middle tip over the hand's size.
    public var middleRatio: Double? {
        guard let middleTip, let size = measuredSize else { return nil }
        return simd_distance_d(thumbTip, middleTip) / size
    }

    /// Step HM1: thumb tip to index tip over the hand's size.
    public var indexRatio: Double? {
        measuredSize.map { simd_distance_d(thumbTip, indexTip) / $0 }
    }

    /// The palm's width: index knuckle to little knuckle.
    public var palmWidth: Double { simd_distance_d(indexKnuckle, littleKnuckle) }

    /// Thumb tip to index tip over the palm's width: about 1 open, under 0.25 pinched.
    public var pinchRatio: Double {
        let palm = palmWidth
        return palm > 1e-6 ? simd_distance_d(thumbTip, indexTip) / palm : .infinity
    }

    /// A pose for fixtures: the index tip at `index`, a palm `palm` wide, the thumb `pinch` palm
    /// widths from the index tip.
    public static func make(_ hand: Hand?, index: SIMD2<Double>, palm: Double = 0.08, pinch: Double = 1) -> HandPose {
        let knuckle = index + SIMD2(0, -0.09)
        return HandPose(hand: hand, thumbTip: index + SIMD2(pinch * palm, 0), indexTip: index,
                        indexKnuckle: knuckle, littleKnuckle: knuckle + SIMD2(palm, 0), wrist: knuckle + SIMD2(palm / 2, -0.1))
    }
}

private func simd_distance_d(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
    let d = a - b
    return (d.x * d.x + d.y * d.y).squareRoot()
}

/// One camera frame's hands, at its capture time (seconds, host clock).
public struct HandFrame: Sendable, Equatable {
    public var time: TimeInterval
    public var poses: [HandPose]

    public init(time: TimeInterval, poses: [HandPose]) {
        self.time = time
        self.poses = poses
    }
}

// MARK: - Settings

/// Hand tracking's tunable values (step 4.10). Settings sets the active area and the pinch
/// sensitivity; the rest are fixed.
public struct HandTrackingSettings: Sendable, Equatable {
    /// The share of the camera frame (centred) that maps to the whole canvas (HS1: 0.85; MS2
    /// 0.8: a calmer pointer, the rails' capture zones mean the bars need not be reached exactly).
    public var activeArea = 0.85
    /// Scales the pinch thresholds: above 1 a looser pinch counts.
    public var pinchSensitivity = 1.0

    /// A pinch begins under this share of the palm's width, and ends above `pinchLeave`: the gap
    /// between them keeps it from flickering.
    public static let pinchEnter = 0.25
    public static let pinchLeave = 0.38
    /// Step HT1: "closing" (fingers approaching, focus frozen) has its own hysteresis: it starts
    /// under `closingEnter` and ends over `closingExit` or when the pinch starts, so a relaxed
    /// hand near `pinchLeave` does not flicker in and out of it.
    public static let closingEnter = 0.34
    public static let closingExit = 0.42
    /// A touching hand not seen this long has gone: its stroke ends (touch up).
    public static let lostAfter: TimeInterval = 0.150
    /// Step HZ1: any other hand unseen up to this long keeps its mode, pointer, focus and hold.
    public static let dropoutHold: TimeInterval = 0.250
    /// Step HP3's name for it: a hand holding a control is kept this long unseen.
    public static var holdLostAfter: TimeInterval { dropoutHold }

    /// Step HB1 (HM4's mapping, fitted vertically): the index tip's height maps onto the hand
    /// area from `bottom` (its bottom edge) to `top` (its top edge), raw image y. With a home
    /// (hu its size, homeY its knuckle's y): homeY − 0.49 hu to homeY + 0.49 hu, the bottom at
    /// least 0.12 and the top at most 0.92; with none, 0.12 to 0.66. Across, `activeArea`.
    /// (HB1 fitted ±0.45 hu to the 08:36 and 08:41 sessions; QL1 widened it to ±0.49; MS2 to
    /// ±0.60 for a calmer pointer, the top row's capture zone reaching 100 pt under it:
    /// HandSessionRealTests.reachCapture.)
    public static let homeBelow = 0.60
    public static let homeAbove = 0.60
    public static let defaultBottom = 0.12
    public static let defaultTop = 0.66
    public static let bottomFloor = 0.12
    public static let topCeiling = 0.92
    /// Step MS2: the span round home and the range with no home (the statics above; a replay
    /// compares other values).
    public var homeSpan = HandTrackingSettings.homeBelow
    public var noHomeRange = HandTrackingSettings.defaultBottom...HandTrackingSettings.defaultTop

    /// Step HB1: the vertical range (bottom...top, raw image y) for a hand with this home.
    public func vertical(home: HandHome?) -> ClosedRange<Double> {
        guard let home, home.size > 0 else { return noHomeRange }
        let bottom = max(home.position.y - homeSpan * home.size, Self.bottomFloor)
        let top = min(home.position.y + homeSpan * home.size, Self.topCeiling)
        return bottom...max(top, bottom + 0.05)
    }
    /// Step HP3: a held control is let go once the pinch has looked open (over `leave`) this long.
    public static let releaseAfter: TimeInterval = 0.100
    /// A touch ends this far (a share of the canvas) past the active box's edge.
    public static let edgeMargin = 0.02
    /// The pointer's One Euro filter, run in pointer points (`pointerScale`): 1.0 Hz at rest,
    /// opening by 0.02 Hz per point a second, its speed smoothed at 1 Hz.
    public static let minCutoff = 1.0
    public static let beta = 0.02
    public static let derivativeCutoff = 1.0
    /// Step HS3: the brush-mode (free) pointer's filter, tuned on the recorded hovering
    /// (HandSessionRealTests.hoverFilterSweep; rest: the knuckle under 0.003 a frame for 5
    /// frames): rest jitter 6.8 pt and 0.4 frames of lag over 1500 pt/s, against 7.6 pt and 0.3
    /// frames at 1.0 / 0.02 (which the middle pinch's filter keeps). The 2 pt target needs a beta
    /// near 0.0005, and any beta under 0.008 breaks HandsTests.lagUnderTwoFrames (a slow move
    /// trails by over 2 frames; at 0.001, 6.6 frames): this is the calmest filter that keeps it.
    public static let brushMinCutoff = 0.3
    public static let brushBeta = 0.01
    /// Step PC1: the pointer-mode filter, tuned on the recorded sessions (HandSessionRealTests):
    /// rest jitter 3.0 pt and about one frame of lag over 1500 pt/s (HP3's 0.5 / 0.02: 4.3 pt and
    /// 0.24 frames). Brush mode keeps `minCutoff` and `beta`.
    public static let pointerMinCutoff = 0.3
    public static let pointerBeta = 0.002
    /// Step HS1: the stroke stabiliser, a one-euro filter of its own on the point that feeds a
    /// stroke while the hand touches (hover keeps `minCutoff` / `beta`), tuned on the recorded
    /// strokes (HandSessionRealTests.strokeFilterSweep): rest jitter mid-stroke 1.26 pt and about
    /// 1.2 frames of lag over 1500 pt/s (the brush filter alone: 2.62 pt and 0.3 frames).
    public static let strokeMinCutoff = 0.1
    public static let strokeBeta = 0.002
    /// Canvas shares are filtered as points on a canvas this wide (the Studio board's canvas,
    /// 2560 px, is 1280 pt).
    public static let pointerScale = 1280.0
    /// Pressure: 0.2 at the moment of the pinch, 1 when the fingers are pressed together: the
    /// Force Touch trackpad's range (strength 0.6× to 1.4×, step H1).
    public static let pressureRange: ClosedRange<Float> = 0.2...1
    /// Step HM1, Settings' "Hands can use controls": off, the hands never point at the
    /// interface (no chrome regions); they stay brushes everywhere.
    public var handsUseControls = true

    public var enter: Double { Self.pinchEnter * pinchSensitivity }
    public var leave: Double { Self.pinchLeave * pinchSensitivity }
    public var closingEnter: Double { Self.closingEnter * pinchSensitivity }
    public var closingExit: Double { Self.closingExit * pinchSensitivity }
    /// Step HS1: a held control (pointer mode, HP3) is let go once the ratio has stayed over this
    /// for `releaseAfter`, not `leave`: a natural, half-open release sits at 0.30 to 0.38 (the
    /// 10:14 session), while real holds stay at 0.09 to 0.26. A new grab still needs `enter`.
    public static let holdReleaseRatio = 0.30
    public var holdRelease: Double { Self.holdReleaseRatio * pinchSensitivity }

    public init(activeArea: Double = 0.85, pinchSensitivity: Double = 1) {
        self.activeArea = activeArea
        self.pinchSensitivity = pinchSensitivity
    }
}

// MARK: - Pipeline

/// What happens to a hand's contact this frame.
public enum HandContactEvent: Sendable, Equatable {
    /// Hovering: the pointer is shown, the material is not touched (no contact is sent; the
    /// pointer's ring is the Studio's hand marker).
    case hover
    /// Touch down (the pinch began) or a move while touching.
    case touch
    /// Touch up: the pinch opened, the hand left the active box, or the hand was lost.
    case up
}

/// Step HP1: a tracked hand as the debug HUD shows it.
public struct HandDebugState: Sendable, Equatable {
    public enum Pinch: String, Sendable { case open, closing, pinched }
    public var hand: Hand
    public var mode: HandMode
    public var focused: String?
    public var pinch: Pinch
    public var lastOutcome: HandPointerOutcome?

    public init(hand: Hand, mode: HandMode, focused: String?, pinch: Pinch, lastOutcome: HandPointerOutcome?) {
        self.hand = hand
        self.mode = mode
        self.focused = focused
        self.pinch = pinch
        self.lastOutcome = lastOutcome
    }

    /// One line, for example "Right · pointer · dock.tool.brush · closing · last: tap dock.tool.brush".
    public var line: String {
        let name = hand == .right ? "Right" : "Left"
        let last = lastOutcome.map { " · last: \($0)" } ?? ""
        return "\(name) · \(mode == .brush ? "brush" : "pointer") · \(focused ?? "none") · \(pinch.rawValue)\(last)"
    }
}

/// One hand's state after a frame.
public struct HandOutput: Sendable, Equatable {
    public var hand: Hand
    /// The contact's id: new for each time the hand is found again.
    public var contactID: UInt64
    /// The filtered pointer on the canvas, as a share of its width and height (top-left origin),
    /// kept to the canvas.
    public var position: SIMD2<Double>
    /// Inside the active box (outside: hover only).
    public var isInside: Bool
    public var isPinching: Bool
    /// 0...1 for the engine (`HandTrackingSettings.pressureRange` while touching).
    public var pressure: Float
    public var event: HandContactEvent
    /// Step HC1: the hand's pointer, when the pipeline knows the chrome.
    public var pointer: HandPointerOutput?
    /// Step HM2: the colour the hand paints with (kept for a stroke while it draws).
    public var role: PaintRole

    public init(hand: Hand, contactID: UInt64, position: SIMD2<Double>, isInside: Bool, isPinching: Bool, pressure: Float,
                event: HandContactEvent, pointer: HandPointerOutput? = nil, role: PaintRole? = nil) {
        self.pointer = pointer
        self.role = role ?? (hand == .right ? .primary : .secondary)
        self.hand = hand
        self.contactID = contactID
        self.position = position
        self.isInside = isInside
        self.isPinching = isPinching
        self.pressure = pressure
        self.event = event
    }
}

/// The hand-tracking pipeline (step 4.10): Vision's poses in, contacts out. Mirrors the image,
/// maps the central active box to the whole canvas, smooths each pointer with a One Euro filter,
/// turns the pinch into touch with hysteresis, and ends a lost hand's contact after 150 ms. Pure:
/// no camera, no Vision, no clock of its own (frames carry their time), so fixtures drive it in
/// tests exactly as the camera does in the app.
public struct HandPipeline: Sendable {
    public var settings: HandTrackingSettings

    /// Step PC1: the pointer-mode One Euro filter's minimum cutoff (Hz) and beta (Hz per pointer
    /// point a second); brush mode keeps `minCutoff` and `beta`.
    public struct PointerTuning: Sendable, Equatable {
        public var minCutoff: Double
        public var beta: Double

        public init(minCutoff: Double = HandTrackingSettings.pointerMinCutoff, beta: Double = HandTrackingSettings.pointerBeta) {
            self.minCutoff = minCutoff
            self.beta = beta
        }
    }

    /// Step PC1: the pointer-mode filter in use (tests replay sessions with others).
    public var pointerTuning = PointerTuning() {
        didSet { pointers.railTuning = (pointerTuning.minCutoff, pointerTuning.beta) }
    }
    /// Step HS3: the brush-mode (free pointer) filter in use (tests replay sessions with others).
    public var brushTuning = PointerTuning(minCutoff: HandTrackingSettings.brushMinCutoff, beta: HandTrackingSettings.brushBeta)
    /// Step HS1: the stroke stabiliser in use (nil: none, the brush filter feeds strokes as
    /// before; tests replay sessions with others).
    public var strokeTuning: PointerTuning? = PointerTuning(minCutoff: HandTrackingSettings.strokeMinCutoff, beta: HandTrackingSettings.strokeBeta)
    /// Step MS1: magnetic rails (off: PC2's absolute pointer everywhere; tests compare the two).
    public var railsEnabled = true
    /// Step PC1: the pointer's stickiness rules (tests replay sessions with others).
    public var pointerRules: HandPointerController.Rules {
        get { pointers.rules }
        set { pointers.rules = newValue }
    }

    struct Track: Sendable {
        var id: UInt64
        var filter: PointFilter
        var lastSeen: TimeInterval
        var position: SIMD2<Double>
        var isPinching = false
        var isTouching = false
        var pressure: Float = 0
        /// Step HM2: when the hand appeared, Vision's chirality last frame, and its colour role
        /// (held while it touches).
        var since: TimeInterval = 0
        var chirality: Hand?
        var role: PaintRole = .primary
        /// Step HP1: the fingers closing, the pinch not yet in.
        var isClosing = false
        /// Step HB1: this pinch closed in pointer mode (on a control or on nothing): it never
        /// paints, even when the hand leaves the chrome before it opens.
        var pointerPinch = false
        /// Step HP3: the pointer's own filter (half the minimum cutoff, steadier), used in pointer
        /// mode; `pointerSmoothing` says which filter is live. A switch seeds the other from where
        /// the pointer is, so it never jumps.
        var pointerFilter = PointFilter()
        var pointerSmoothing = false
        /// Step HP3: when the pinch ratio went over `leave` and has stayed there; the pinch the
        /// pointer sees (a held control is let go only after `releaseAfter` of that).
        var openSince: TimeInterval?
        var pointerPinching = false
        /// Step HD1: this pinch was closed while out of range: it does nothing until it opens.
        var pausedPinch = false
        /// Step HR1: the filtered point in hand space and the last pinch ratio, for recording.
        var handPoint = SIMD2<Double>(0, 0)
        /// Step PC1: the unfiltered point in hand space, for measuring the filter.
        var rawPoint = SIMD2<Double>(0, 0)
        var ratio: Double?
        /// Step KB1: this pinch closed a floating sheet: it paints nothing until it opens.
        var spentPinch = false
        /// Step HS1: the stroke stabiliser, live while the hand touches (seeded each other frame
        /// where the hover filter is, so a stroke starts where the marker is).
        var strokeFilter = PointFilter()
        /// Step HS2: the stroke ran onto the chrome and ended there: the pinch is spent until it
        /// opens past `holdRelease` for `releaseAfter` (timed by `chromeOpenSince`).
        var chromeSpent = false
        var chromeOpenSince: TimeInterval?
        /// Step HS1: a hold was let go at `holdRelease` while the pinch was still in: it presses
        /// nothing until the ratio is back under `enter` or the pinch opens.
        var holdLetGo = false
    }

    /// The pointer's filter: the tip's settings; in pointer mode (HP3, PC1) `pointerTuning`.
    func makeFilter(pointer: Bool = false) -> PointFilter {
        pointer ? PointFilter(minCutoff: pointerTuning.minCutoff, beta: pointerTuning.beta,
                              derivativeCutoff: HandTrackingSettings.derivativeCutoff)
            : PointFilter(minCutoff: brushTuning.minCutoff, beta: brushTuning.beta,
                          derivativeCutoff: HandTrackingSettings.derivativeCutoff)
    }

    private var tracks: [Hand: Track] = [:]
    /// Step HR1: while on, each `process` leaves its hands in `frameRecord` (off: nothing is built).
    public var recordsFrames = false
    public private(set) var frameRecord: [HandSession.HandRecord] = []
    /// Step HC1: the interface the hands can point at (window points); nil, hands only paint.
    public var chrome: HandChrome?
    /// Step KB1: a sheet or popover floats over the canvas. A brush-mode pinch on the canvas then
    /// closes it (`takeCloseFloating`) instead of painting, and that pinch ends there.
    public var floatingOpen = false
    private var closeFloating = false
    private var pointers = HandPointerController()
    /// Step HM1: each hand's middle pinch (tool swap, quick menu).
    private var gestures = HandGestureController()
    /// Step HD1: each hand's size, home and working distance.
    private var distance = HandDistanceTracker()
    private var nextID: [Hand: UInt64] = [.left: 0, .right: 0]
    private var lastFrame: TimeInterval?
    /// The camera's frame interval, from the last two frames (1/30 s until known).
    public private(set) var frameInterval: TimeInterval = 1.0 / 30

    public init(settings: HandTrackingSettings = HandTrackingSettings()) {
        self.settings = settings
    }

    /// The hands being tracked now (seen within 150 ms).
    public var trackedHands: Set<Hand> { Set(tracks.keys) }

    /// Step HD1: the homes saved from earlier sessions (AppSettings.handHomes), used until this
    /// session learns its own.
    public var savedHomes: [Hand: HandHome] {
        get { distance.saved }
        set { distance.saved = newValue }
    }

    /// Step HD1: a hand's size, raw image units per hand (smoothed over 0.5 s), for later steps.
    public func handUnit(of hand: Hand) -> Double? { distance.state(of: hand, at: lastFrame ?? 0)?.unit }

    /// Step HD1: a hand's distance now (size, home, r, range, calibration).
    public func distanceState(of hand: Hand) -> HandDistanceTracker.State? { distance.state(of: hand, at: lastFrame ?? 0) }

    /// Step HD1: the pill a hand's distance shows now (calibrating, Ready, too close, too far).
    public func distancePill(of hand: Hand) -> HandDistancePill? { distance.pill(of: hand, at: lastFrame ?? 0) }

    /// Step HD1: the homes learned this session (the app saves them).
    public var learnedHomes: [Hand: HandHome] { distance.learned }
    /// Step HZ3: whether a hand holds a control now.
    public func isPressing(_ hand: Hand) -> Bool { pointers.isPressing(hand) }

    /// A point of the camera image (Vision's coordinates) on the canvas, as a share of its width
    /// and height from the top left, mirrored (the screen acts as a mirror), before clamping.
    public func canvasPoint(_ image: SIMD2<Double>) -> SIMD2<Double> {
        let area = min(max(settings.activeArea, 0.2), 1)
        let low = (1 - area) / 2
        let mirrored = SIMD2(1 - image.x, image.y)
        return SIMD2((mirrored.x - low) / area, 1 - (mirrored.y - low) / area)
    }

    /// Processes one frame: each hand seen updates its pointer and touch; a hand unseen for 150 ms
    /// ends (an `.up` if it was touching, then it is dropped).
    public mutating func process(_ frame: HandFrame) -> [HandOutput] {
        if let lastFrame, frame.time > lastFrame { frameInterval = min(frame.time - lastFrame, 0.1) }
        lastFrame = frame.time
        var outputs: [HandOutput] = []
        let assigned = assign(frame.poses)
        // Step HM2: each hand's colour role, from chirality, else which appeared first.
        let roles = HandColours.roles(assigned.map { hand, pose in
            HandColours.Seen(hand: hand, chirality: pose.hand, since: tracks[hand]?.since ?? frame.time)
        })
        for (hand, pose) in assigned {
            outputs.append(update(hand, pose: pose, at: frame.time, role: roles[hand] ?? .primary))
        }
        if recordsFrames { record(assigned, outputs) }
        let seen = Set(outputs.map(\.hand))
        for hand in Hand.allCases where !seen.contains(hand) {
            guard var track = tracks[hand] else { continue }
            // Step HZ3: a pinch last seen open keeps its release grace running while the hand is
            // unseen: once it completes, the hold is let go as a normal release (a tap fires, a
            // drag ends). A pinch last seen closed stays held (frozen) through the dropout. HS1:
            // "open" for a hold is over `holdRelease`, the pinch possibly still in.
            if track.pointerPinching, pointers.isPressing(hand), let since = track.openSince,
               frame.time - since >= HandTrackingSettings.releaseAfter - 1e-9, let chrome, settings.handsUseControls {
                track.pointerPinching = false
                if track.isPinching { track.holdLetGo = true }
                _ = pointers.update(hand, fingertip: chrome.handWindowPoint(track.handPoint), isPinching: false, isClosing: false,
                                    isStroking: track.isTouching, at: frame.time, chrome: chrome)
                tracks[hand] = track
            }
            // Ended on the last frame before the hand has been gone 150 ms, so the touch never
            // outlasts it.
            // HZ1: a stroke ends after 150 ms; any other hand keeps its mode, pointer, focus and
            // hold through a dropout of up to 250 ms.
            let lostAfter = track.isTouching ? HandTrackingSettings.lostAfter : HandTrackingSettings.dropoutHold
            if frame.time - track.lastSeen + frameInterval >= lostAfter - 1e-9 {
                tracks[hand] = nil
                distance.lose(hand)
                pointers.lose(hand)
                gestures.lose(hand)
                // A touching hand ends with a touch up; a hovering one just goes.
                guard track.isTouching else { continue }
                outputs.append(HandOutput(hand: hand, contactID: track.id, position: track.position, isInside: false,
                                          isPinching: false, pressure: 0, event: .up, role: track.role))
            }
        }
        return outputs.sorted { $0.hand.rawValue < $1.hand.rawValue }
    }

    /// The current hands, for the chip and the markers.
    public var states: [Hand: (position: SIMD2<Double>, isPinching: Bool, isTouching: Bool)] {
        tracks.mapValues { ($0.position, $0.isPinching, $0.isTouching) }
    }

    /// Ends every hand at once (hands turned off, the camera lost).
    public mutating func endAll() -> [HandOutput] {
        let ended = tracks.filter(\.value.isTouching).map { hand, track in
            HandOutput(hand: hand, contactID: track.id, position: track.position, isInside: false, isPinching: false,
                       pressure: 0, event: .up, role: track.role)
        }
        tracks = [:]
        pointers.loseAll()
        gestures.loseAll()
        for hand in Hand.allCases { distance.lose(hand) }
        return ended.sorted { $0.hand.rawValue < $1.hand.rawValue }
    }

    /// Step HC1: each hand's mode now (brush when the pipeline has no chrome).
    public func mode(of hand: Hand) -> HandMode { pointers.mode(of: hand) }

    /// Steps HC1 and HC2: what the hands did to the interface since the last call (taps, drags,
    /// menus to close), in order; the app performs them with the controls' own closures.
    public mutating func takePointerEvents() -> [HandPointerEvent] { pointers.takeEvents() }

    /// Step KB1: whether a pinch on the canvas asked to close the floating sheet since last asked.
    public mutating func takeCloseFloating() -> Bool {
        defer { closeFloating = false }
        return closeFloating
    }

    /// Step HR1: pinches that found nothing and holds that were lost, as a session's events
    /// write them ("no target", "lost toolbar.undo").
    /// Step HD1: and calibration's start and end ("calibration start right").
    /// Step HS2: and strokes ended at the chrome ("stroke ended at chrome side").
    public mutating func takeMisses() -> [String] {
        defer { chromeNotes = [] }
        return pointers.takeMisses().map(\.description) + distance.takeEvents().map(\.description) + chromeNotes
    }
    private var chromeNotes: [String] = []

    /// Step HM2: each tracked hand's colour role.
    public var roles: [Hand: PaintRole] { tracks.mapValues(\.role) }

    /// Step HM1: what the middle pinches did since the last call, in order.
    public mutating func takeGestureEvents() -> [HandGestureEvent] { gestures.takeEvents() }

    /// Step HM1: a hand's open quick menu.
    public func quickMenu(of hand: Hand) -> HandQuickMenuState? { gestures.menu(of: hand) }

    /// Step HC2: the pointer controller's focus for a hand.
    public func focus(of hand: Hand) -> String? { pointers.focus(of: hand) }

    /// Step MS1: the rail a hand is captured by, and its pull toward the canvas.
    public func rail(of hand: Hand) -> String? { pointers.rail(of: hand) }
    public func pull(of hand: Hand) -> Double? { pointers.pull(of: hand) }

    /// Step HR1: this frame's hands as the session records them: every tracked hand, seen or not.
    private mutating func record(_ assigned: [(Hand, HandPose)], _ outputs: [HandOutput]) {
        frameRecord = tracks.sorted { $0.key.rawValue < $1.key.rawValue }.map { hand, track in
            let pose = assigned.first { $0.0 == hand }?.1
            let window = outputs.first { $0.hand == hand }?.pointer?.fingertip ?? chrome?.handWindowPoint(track.handPoint)
                ?? CGPoint(x: track.handPoint.x, y: track.handPoint.y)
            return HandSession.HandRecord(hand: hand, seen: pose != nil, pose: pose, pinchRatio: pose == nil ? nil : track.ratio,
                                          pinch: track.isPinching ? .pinched : track.isClosing ? .closing : .open,
                                          held: track.pointerPinching && pointers.mode(of: hand) == .pointer,
                                          mode: pointers.mode(of: hand), window: window,
                                          canvas: track.position, focused: pointers.focus(of: hand),
                                          pressed: pointers.press(of: hand)?.id,
                                          dragging: pointers.press(of: hand)?.dragging ?? false,
                                          size: distance.state(of: hand, at: lastFrame ?? 0)?.unit,
                                          ratio: distance.state(of: hand, at: lastFrame ?? 0)?.ratio,
                                          range: distance.state(of: hand, at: lastFrame ?? 0)?.range,
                                          touching: track.isTouching,
                                          rail: pointers.rail(of: hand), pull: pointers.pull(of: hand))
        }
    }

    /// Step HP3: what a hand's last pinch on the interface came to (kept after the hand goes).
    public func lastOutcome(of hand: Hand) -> HandPointerOutcome? { pointers.lastOutcome(of: hand) }

    /// Step HP1: each tracked hand for the debug HUD, left first.
    public var debug: [HandDebugState] {
        tracks.sorted { $0.key.rawValue < $1.key.rawValue }.map { hand, track in
            HandDebugState(hand: hand, mode: pointers.mode(of: hand), focused: pointers.focus(of: hand),
                           pinch: track.isPinching ? .pinched : track.isClosing ? .closing : .open,
                           lastOutcome: pointers.lastOutcome(of: hand))
        }
    }

    /// Each pose to a hand: Vision's chirality, else by side (in the mirror, a hand on the left of
    /// the screen is the left hand); at most one pose a hand.
    private func assign(_ poses: [HandPose]) -> [(Hand, HandPose)] {
        var result: [Hand: HandPose] = [:]
        let sorted = poses.sorted { canvasPoint($0.indexTip).x < canvasPoint($1.indexTip).x }
        for pose in sorted where pose.hand != nil {
            if let hand = pose.hand, result[hand] == nil { result[hand] = pose }
        }
        for pose in sorted where pose.hand == nil || !result.values.contains(pose) {
            let preferred: Hand = canvasPoint(pose.indexTip).x < 0.5 ? .left : .right
            let other: Hand = preferred == .left ? .right : .left
            if result[preferred] == nil { result[preferred] = pose } else if result[other] == nil { result[other] = pose }
        }
        return result.sorted { $0.key.rawValue < $1.key.rawValue }.map { ($0.key, $0.value) }
    }

    /// Step HB1: the home the mapping uses: learned this session, else saved; nil, none.
    /// Step PC1: `hand`'s last unfiltered point in the window (nil: not tracked or no chrome).
    public func rawWindowPoint(of hand: Hand) -> CGPoint? {
        guard let chrome, let track = tracks[hand] else { return nil }
        return chrome.handWindowPoint(track.rawPoint)
    }

    public func vertical(of hand: Hand) -> ClosedRange<Double> { settings.vertical(home: distance.zoneHome(hand)) }

    /// Steps HM4 and HB1: where a point of the camera image lands in hand space (shares of the
    /// hand area, the window inset by its margin): across, the active area (mirrored); up, the
    /// hand's vertical range. Not clamped.
    public func handPoint(_ image: SIMD2<Double>, vertical: ClosedRange<Double>? = nil) -> SIMD2<Double> {
        let range = vertical ?? settings.vertical(home: nil)
        let span = max(range.upperBound - range.lowerBound, 1e-6)
        return SIMD2(canvasPoint(image).x, (range.upperBound - image.y) / span)
    }

    /// Step RP3: the inverse of `handPoint`: the camera image point (Vision's coordinates) that
    /// lands at `share` of the hand area, with the same vertical range. Tests build synthetic hand
    /// paths with it, so a mapping change moves the path and its inverse together.
    public func imagePoint(handShare share: SIMD2<Double>, vertical: ClosedRange<Double>? = nil) -> SIMD2<Double> {
        let range = vertical ?? settings.vertical(home: nil)
        let span = max(range.upperBound - range.lowerBound, 1e-6)
        let area = min(max(settings.activeArea, 0.2), 1)
        let low = (1 - area) / 2
        return SIMD2(1 - (low + share.x * area), range.upperBound - share.y * span)
    }

    private mutating func update(_ hand: Hand, pose: HandPose, at time: TimeInterval, role: PaintRole) -> HandOutput {
        // Steps HM4 and HB1: the index tip, mapped onto the hand area (the window inset by its
        // margin): across by the active area, up by the hand's vertical range around its home.
        // One mapping paints and points; `rawCanvas` and `filteredCanvas` are shares of the
        // canvas as shown.
        var track = tracks[hand] ?? newTrack(hand, at: time)
        track.chirality = pose.hand
        if !track.isTouching { track.role = role }
        let scale = HandTrackingSettings.pointerScale
        let raw = handPoint(pose.indexTip, vertical: vertical(of: hand))
        let sample = SIMD2(Float(raw.x * scale), Float(raw.y * scale))
        // HP3: in pointer mode (as the last frame left it) the steadier filter; a switch seeds the
        // new filter where the pointer is, so it never jumps.
        let pointing = chrome != nil && settings.handsUseControls && pointers.mode(of: hand) == .pointer
        if pointing != track.pointerSmoothing {
            var fresh = makeFilter(pointer: pointing)
            let current = track.pointerSmoothing ? track.pointerFilter.position : track.filter.position
            fresh.update(current, at: min(track.lastSeen, time - 0.001))
            if pointing { track.pointerFilter = fresh } else { track.filter = fresh }
            track.pointerSmoothing = pointing
        }
        if pointing { track.pointerFilter.update(sample, at: time) } else { track.filter.update(sample, at: time) }
        var live = pointing ? track.pointerFilter.position : track.filter.position
        // Step HS1: while the hand touches (a stroke), its point goes through the stabiliser; the
        // marker shows the same point, so the stroke lands under it. Otherwise the stabiliser
        // waits where the hover filter is.
        if strokeTuning != nil, !pointing, track.isTouching {
            track.strokeFilter.update(sample, at: time)
            live = track.strokeFilter.position
        } else if let strokeTuning {
            track.strokeFilter = PointFilter(minCutoff: strokeTuning.minCutoff, beta: strokeTuning.beta,
                                             derivativeCutoff: HandTrackingSettings.derivativeCutoff)
            track.strokeFilter.update(live, at: time)
        }
        let filtered = SIMD2(Double(live.x), Double(live.y)) / scale
        track.handPoint = filtered
        track.rawPoint = raw
        track.ratio = pose.pinchRatio
        let rawCanvas = chrome?.canvasShare(hand: raw) ?? raw
        let filteredCanvas = chrome?.canvasShare(hand: filtered) ?? filtered
        let previousPosition = track.position
        track.position = SIMD2(min(max(filteredCanvas.x, 0), 1), min(max(filteredCanvas.y, 0), 1))
        track.lastSeen = time
        // Step HD1: the hand's size and distance; its home is learned only while it is not over
        // the chrome (HB1). Out of range, its input pauses: a stroke ends, a hold is let go as a
        // normal release, focus clears; a pinch still closed then does nothing until it opens.
        let active = canvasPoint(pose.indexKnuckle)
        distance.update(hand, pose: pose, inside: (0...1).contains(active.x) && (0...1).contains(active.y),
                        busy: track.isTouching || pointers.isPressing(hand) || pointing, at: time)
        let paused = distance.isPaused(hand)
        // A touch paints only on the shown canvas (HM4): inside the canvas and the hand area; a
        // touch holds on until a little past its edge, so a hand on the edge never flickers.
        let margin = track.isTouching ? HandTrackingSettings.edgeMargin : 0
        let onCanvas = (-margin...1 + margin).contains(rawCanvas.x) && (-margin...1 + margin).contains(rawCanvas.y)
        let inArea = chrome == nil || ((-margin...1 + margin).contains(raw.x) && (-margin...1 + margin).contains(raw.y))
        let inside = onCanvas && inArea

        // The pinch, with hysteresis: in under `enter`, out over `leave`.
        let ratio = pose.pinchRatio
        let wasPinching = track.isPinching
        if track.isPinching {
            if ratio > settings.leave { track.isPinching = false }
        } else if ratio < settings.enter {
            track.isPinching = true
        }
        // Step HP1: the fingers approaching, the pinch not in yet. HT1: with its own hysteresis.
        if track.isPinching {
            track.isClosing = false
        } else if track.isClosing {
            if ratio > settings.closingExit { track.isClosing = false }
        } else if ratio < settings.closingEnter {
            track.isClosing = true
        }
        // Step HP3: the pinch as the pointer sees it. A held control is let go only once the
        // ratio has stayed over its release level for `releaseAfter`; a frame or two of noise
        // keeps it. HS1: while a control is held the level is `holdRelease` (0.30), not `leave`;
        // once let go that way, the pinch (still in by its own hysteresis) presses nothing until
        // the ratio comes back under `enter` (a new grab) or the pinch opens.
        let holding = pointers.isPressing(hand)
        track.openSince = ratio > (holding ? settings.holdRelease : settings.leave) ? (track.openSince ?? time) : nil
        if track.holdLetGo, ratio < settings.enter || !track.isPinching { track.holdLetGo = false }
        if track.holdLetGo {
            track.pointerPinching = false
        } else if track.isPinching {
            track.pointerPinching = true
            if holding, let since = track.openSince, time - since >= HandTrackingSettings.releaseAfter - 1e-9 {
                track.pointerPinching = false
                track.holdLetGo = true
            }
        } else if track.pointerPinching, pointers.isPressing(hand), let since = track.openSince,
                  time - since < HandTrackingSettings.releaseAfter - 1e-9 {
            track.pointerPinching = true
        } else if track.pointerPinching, pointers.isPressing(hand), track.openSince == nil {
            track.pointerPinching = true
        } else {
            track.pointerPinching = false
        }
        // Step HS2: a stroke whose pointer runs onto a bar, the dock, a panel or a sheet ends there,
        // at its last point outside; the pinch is spent (no press, grab or paint) until it opens
        // (over `holdRelease` for `releaseAfter`), and the rail can capture the hand this frame.
        var strokeHitChrome = false
        if track.isTouching, let chrome, settings.handsUseControls,
           chrome.regions.contains(where: { $0.contains(chrome.handWindowPoint(filtered)) }) {
            strokeHitChrome = true
            track.chromeSpent = true
            track.chromeOpenSince = nil
            track.position = previousPosition
        }
        if track.chromeSpent {
            track.chromeOpenSince = ratio > settings.holdRelease ? (track.chromeOpenSince ?? time) : nil
            if let since = track.chromeOpenSince, time - since >= HandTrackingSettings.releaseAfter - 1e-9 {
                track.chromeSpent = false
                // Still in by the pinch's hysteresis: a new pinch needs `enter`, as after a hold.
                if track.isPinching { track.holdLetGo = true }
                track.pointerPinching = false
            }
        }
        if track.chromeSpent { track.pointerPinching = false }
        if paused { track.pointerPinching = false }
        if paused, track.isPinching { track.pausedPinch = true }
        if !track.isPinching { track.pausedPinch = false }
        // Depth: 0 as the pinch begins, 1 with the fingers together.
        let depth = Float(min(max((settings.enter - ratio) / settings.enter, 0), 1))
        let range = HandTrackingSettings.pressureRange
        let pressure = range.lowerBound + (range.upperBound - range.lowerBound) * depth

        // Step HM1: the middle pinch, in brush mode only (the mode as the last frame left it).
        let view = chrome?.view ?? .zero
        // HM4: the quick menu opens where the hand points in the window (kept to the view there).
        let marker = chrome?.handWindowPoint(filtered) ?? .zero
        if paused {
            gestures.lose(hand)
        } else {
            gestures.update(hand, pose: pose, indexPinching: track.isPinching, isStroking: track.isTouching,
                            isPointing: pointing, marker: marker, view: view, at: time)
        }
        let menuOpen = gestures.menu(of: hand) != nil

        // Step HC1: over a bar, the dock, a panel or an open menu (grown by 24 pt) a hand points;
        // it paints again 150 ms after leaving them, never while it holds a control or draws a
        // stroke. Off in Settings (HM1) the hands only paint.
        var pointer: HandPointerOutput?
        if paused {
            // Step HD1: a hold is let go as a normal release (a tap fires, a drag ends); focus clears.
            if let chrome, settings.handsUseControls, pointers.isPressing(hand) {
                _ = pointers.update(hand, fingertip: chrome.handWindowPoint(filtered), isPinching: false, isClosing: false,
                                    isStroking: false, at: time, chrome: chrome)
            }
            pointers.clearFocus(hand)
        } else if let chrome, settings.handsUseControls {
            // MS1: the raw knuckle and the hand's size move a hand captured by a rail.
            let motion = railsEnabled ? distance.state(of: hand, at: time).map { HandRailMotion(knuckle: pose.indexKnuckle, unit: $0.unit) }
                : nil
            pointer = pointers.update(hand, fingertip: chrome.handWindowPoint(filtered), isPinching: track.pointerPinching,
                                      isClosing: track.isClosing, isStroking: track.isTouching && !strokeHitChrome, at: time,
                                      chrome: chrome, motion: motion,
                                      isLettingGo: track.pointerPinching && holding && track.openSince != nil)
        } else {
            pointers.lose(hand)
        }
        let pointerMode = pointer?.mode == .pointer
        // HB1: a pinch that closes in pointer mode is the pointer's, to its end.
        if track.isPinching, !wasPinching, pointerMode { track.pointerPinch = true }
        if !track.isPinching { track.pointerPinch = false }
        // A hand with its quick menu open never paints.
        var touching = track.isPinching && inside && !pointerMode && !track.pointerPinch && (!menuOpen || track.isTouching)
            && !paused && !track.pausedPinch
        // Step KB1: a new touch while a sheet floats closes it instead, and the pinch is spent.
        if !track.isPinching { track.spentPinch = false }
        if touching, !track.isTouching, floatingOpen {
            track.spentPinch = true
            closeFloating = true
        }
        if track.spentPinch { touching = false }
        // HS2: spent at the chrome; HS1: a half-open pinch let go from a hold paints nothing either.
        if track.chromeSpent || track.holdLetGo { touching = false }
        if strokeHitChrome {
            let at = pointers.rail(of: hand) ?? "region"
            chromeNotes.append("stroke ended at chrome \(at)")
        }
        let event: HandContactEvent
        if touching {
            event = .touch
        } else if track.isTouching {
            event = .up
        } else {
            event = .hover
        }
        track.isTouching = touching
        track.pressure = touching ? pressure : 0
        if event == .up {
            // A touch that ends starts a fresh contact: the next pinch is a new stroke.
            let ended = track.id
            tracks[hand] = newTrack(hand, at: time, keeping: track)
            return HandOutput(hand: hand, contactID: ended, position: track.position, isInside: inside,
                              isPinching: track.isPinching, pressure: 0, event: .up, pointer: pointer, role: track.role)
        }
        tracks[hand] = track
        return HandOutput(hand: hand, contactID: track.id, position: track.position, isInside: inside,
                          isPinching: track.isPinching, pressure: track.pressure, event: event, pointer: pointer, role: track.role)
    }

    private mutating func newTrack(_ hand: Hand, at time: TimeInterval, keeping old: Track? = nil) -> Track {
        let serial = (nextID[hand] ?? 0) + 1
        nextID[hand] = serial
        // Ids 0x4841_4E44_xx (HAND): left even, right odd; clear of the mouse's 1.
        let id = 0x4841_4E44_0000 + serial * 2 + (hand == .right ? 1 : 0)
        var track = Track(id: id, filter: old?.filter ?? makeFilter(),
                          lastSeen: time, position: old?.position ?? .zero)
        track.isPinching = old?.isPinching ?? false
        track.since = old?.since ?? time
        track.chirality = old?.chirality
        track.role = old?.role ?? .primary
        track.isClosing = old?.isClosing ?? false
        track.pointerFilter = makeFilter(pointer: true)
        if let old {
            track.pointerFilter = old.pointerFilter
            track.pointerSmoothing = old.pointerSmoothing
            track.openSince = old.openSince
            track.pointerPinch = old.pointerPinch
            track.pausedPinch = old.pausedPinch
            track.pointerPinching = old.pointerPinching
            track.handPoint = old.handPoint
            track.rawPoint = old.rawPoint
            track.ratio = old.ratio
            track.spentPinch = old.spentPinch
            track.holdLetGo = old.holdLetGo
            track.chromeSpent = old.chromeSpent
            track.chromeOpenSince = old.chromeOpenSince
            track.strokeFilter = old.strokeFilter
        }
        return track
    }
}

/// Contacts for the engine from the pipeline's outputs: canvas pixels, the tool in hand, the
/// hand as the source. Hover sends nothing (the Studio draws the hand's marker); touch sends the
/// contact; up sends a last sample that does not touch, then ends it.
public enum HandContacts {
    public enum Event: Sendable, Equatable {
        case update(Contact)
        case ended(id: UInt64, timestamp: TimeInterval)
    }

    /// A touching hand's path between camera frames is sampled this often, as the mouse's is
    /// (step H1). A 30 fps camera's frames are 33 ms apart, longer than the velocity estimator's
    /// 24 ms window: sent alone, every hand contact's velocity stayed zero and the Finger, which
    /// pushes by velocity, did nothing; and the engine's drag and force splats follow the samples.
    /// Filled in, the filtered fingertip's path reaches every tool as a mouse drag along it would.
    public static let sampleInterval: TimeInterval = 0.001

    public static func events(_ outputs: [HandOutput], canvas: GridSize, tool: Tool, at time: TimeInterval,
                              tracker: inout ContactTracker) -> [Event] {
        var events: [Event] = []
        for output in outputs {
            let point = SIMD2(Float(output.position.x * Double(canvas.width)), Float(output.position.y * Double(canvas.height)))
            switch output.event {
            case .hover:
                continue
            case .touch:
                // The path since the contact's last frame, straight, every millisecond.
                if let last = tracker.lastContacts[output.contactID], last.touching, last.timestamp < time {
                    let span = time - last.timestamp
                    let count = Int((span / sampleInterval).rounded(.up))
                    for step in 1..<max(count, 1) {
                        let sampleTime = last.timestamp + Double(step) * sampleInterval
                        guard sampleTime < time else { break }
                        let s = Float((sampleTime - last.timestamp) / span)
                        events.append(.update(tracker.contact(id: output.contactID,
                                                              position: last.position + (point - last.position) * s,
                                                              timestamp: sampleTime, touching: true,
                                                              pressure: last.pressure + (output.pressure - last.pressure) * s,
                                                              tool: tool, source: output.role.source)))
                    }
                }
                events.append(.update(tracker.contact(id: output.contactID, position: point, timestamp: time, touching: true,
                                                      pressure: output.pressure, tool: tool, source: output.role.source)))
            case .up:
                events.append(.update(tracker.contact(id: output.contactID, position: point, timestamp: time, touching: false,
                                                      pressure: 0, tool: tool, source: output.role.source)))
                events.append(.ended(id: output.contactID, timestamp: time))
                tracker.end(id: output.contactID)
            }
        }
        return events
    }
}

// MARK: - Presence

/// Whether any hand was seen lately: HandNotSeen shows after 1.5 s with none (QL1; 3 s
/// before), and goes the moment a hand is seen.
public struct HandPresence: Sendable, Equatable {
    public static let notSeenAfter: TimeInterval = 1.5
    private var lastSeen: TimeInterval?
    private var since: TimeInterval?

    public init() {}

    /// A frame at `time` with `count` hands.
    public mutating func frame(at time: TimeInterval, hands count: Int) {
        if since == nil { since = time }
        if count > 0 { lastSeen = time }
    }

    /// No hand for 1.5 s (counted from tracking's start when none was ever seen).
    public func isMissing(at time: TimeInterval) -> Bool {
        guard let start = lastSeen ?? since else { return false }
        return time - start >= Self.notSeenAfter
    }

    public mutating func reset() {
        lastSeen = nil
        since = nil
    }
}

// MARK: - Camera states

/// macOS's camera permission for Penda, as AVFoundation reports it.
public enum CameraAuthorization: Sendable, Equatable {
    case notDetermined
    case authorized
    case denied
    case restricted
}

/// The camera's state (Camera, CameraDenied, NoCamera, CameraLost boards; step 4.10).
public enum CameraState: Sendable, Equatable {
    /// Hands off: mouse and trackpad only.
    case off
    /// Penda's own question before macOS asks (Camera board).
    case asking
    /// macOS's permission prompt is up.
    case requesting
    /// Permission is off (CameraDenied board).
    case denied
    /// No camera (NoCamera board).
    case noCamera
    /// The camera is starting.
    case starting
    /// Tracking.
    case running
    /// The camera went away mid-session (CameraLost board).
    case lost
}

/// The camera's state machine: what turning hands on leads to for each permission and device
/// situation, and what each board's buttons do. The app supplies the authorisation and whether
/// a camera is there (mocked in tests) and performs `CameraFlow.Effect`s.
public struct CameraFlow: Sendable, Equatable {
    /// What the app does after a step.
    public enum Effect: Sendable, Equatable {
        case none
        /// Ask macOS (AVCaptureDevice.requestAccess).
        case requestAccess
        /// Start the capture session.
        case startCamera
        /// Stop it (and end every hand's contact).
        case stopCamera
        /// System Settings, Privacy and Security, Camera.
        case openPrivacySettings
    }

    public private(set) var state: CameraState = .off

    public init() {}

    /// Hands are wanted: on, or on their way.
    public var isOn: Bool { state != .off }

    /// Hands turned on (the chip, View > Hands, Settings, launch).
    public mutating func turnOn(authorization: CameraAuthorization, hasCamera: Bool) -> Effect {
        switch authorization {
        case .notDetermined:
            state = hasCamera ? .asking : .noCamera
            return .none
        case .denied, .restricted:
            state = .denied
            return .none
        case .authorized:
            guard hasCamera else {
                state = .noCamera
                return .none
            }
            state = .starting
            return .startCamera
        }
    }

    /// Hands turned off, or a board's mouse button (Mouse and trackpad only, Use mouse and
    /// trackpad, Continue with mouse, Use mouse).
    public mutating func turnOff() -> Effect {
        let wasRunning = state == .running || state == .starting || state == .lost
        state = .off
        return wasRunning ? .stopCamera : .none
    }

    /// Camera board: Use my hands.
    public mutating func useHands() -> Effect {
        guard state == .asking else { return .none }
        state = .requesting
        return .requestAccess
    }

    /// macOS answered its prompt.
    public mutating func accessAnswered(granted: Bool, hasCamera: Bool) -> Effect {
        guard state == .requesting else { return .none }
        if !granted {
            state = .denied
            return .none
        }
        return turnOn(authorization: .authorized, hasCamera: hasCamera)
    }

    /// CameraDenied: Open System Settings (the board stays until hands work or are turned off).
    public mutating func openSettings() -> Effect {
        state == .denied ? .openPrivacySettings : .none
    }

    /// Penda came back to the front (from System Settings): try again if permission changed.
    public mutating func becameActive(authorization: CameraAuthorization, hasCamera: Bool) -> Effect {
        guard state == .denied, authorization == .authorized else { return .none }
        return turnOn(authorization: authorization, hasCamera: hasCamera)
    }

    /// NoCamera: Check again; CameraLost: Try again.
    public mutating func retry(authorization: CameraAuthorization, hasCamera: Bool) -> Effect {
        guard state == .noCamera || state == .lost else { return .none }
        return turnOn(authorization: authorization, hasCamera: hasCamera)
    }

    /// The session is running.
    public mutating func started() {
        if state == .starting { state = .running }
    }

    /// The session failed to start, or its camera disconnected or stopped.
    public mutating func cameraLost() -> Effect {
        guard state == .running || state == .starting else { return .none }
        state = .lost
        return .stopCamera
    }
}

// MARK: - Hands guide

/// The hands guide (GuideHands1–3, step 4.10): shown the first time hands work; each step
/// advances on the real action, never on a timer.
public struct HandsGuideFlow: Sendable, Equatable {
    public enum Step: Int, Sendable, CaseIterable {
        /// Show your hand to the camera: a hand seen.
        case show = 1
        /// Pinch to drop ink: a pinch made (touch down).
        case pinch
        /// Pinch and move to stir: a stroke drawn with a new pinch (moved a tenth of the canvas,
        /// then let go).
        case stroke
    }

    public private(set) var step: Step = .show
    public private(set) var isFinished = false
    public let dropperWorks: Bool
    public let fingerWorks: Bool
    /// The pinch that finished the pinch step: the stroke step waits for a new one.
    private var pinchID: UInt64?
    private var travelled: [UInt64: Double] = [:]
    private var last: [UInt64: SIMD2<Double>] = [:]

    /// A stroke counts once it moved this far (a tenth of the canvas).
    public static let strokeLength = 0.1

    public init(dropperWorks: Bool, fingerWorks: Bool) {
        self.dropperWorks = dropperWorks
        self.fingerWorks = fingerWorks
    }

    public var number: Int { step.rawValue }
    public var count: Int { Step.allCases.count }

    /// The tool the step puts in the hand (the Dropper to drop ink, the Finger to stir), nil to
    /// leave it.
    public var tool: Tool? {
        switch step {
        case .show: nil
        case .pinch: dropperWorks ? .dropper : nil
        // Where the Finger does nothing (silk), the stroke step uses the Dropper (step Z1).
        case .stroke: fingerWorks ? .finger : dropperWorks ? .dropper : nil
        }
    }

    /// A frame's outputs.
    public mutating func frame(_ outputs: [HandOutput]) {
        guard !isFinished else { return }
        switch step {
        case .show:
            if outputs.contains(where: { $0.event != .up }) { step = .pinch }
        case .pinch:
            if let touch = outputs.first(where: { $0.event == .touch }) {
                pinchID = touch.contactID
                step = .stroke
            }
        case .stroke:
            for output in outputs where output.contactID != pinchID {
                switch output.event {
                case .touch:
                    if let previous = last[output.contactID] {
                        let d = output.position - previous
                        travelled[output.contactID, default: 0] += (d.x * d.x + d.y * d.y).squareRoot()
                    }
                    last[output.contactID] = output.position
                case .up:
                    if travelled[output.contactID, default: 0] >= Self.strokeLength {
                        isFinished = true
                        return
                    }
                    travelled[output.contactID] = nil
                    last[output.contactID] = nil
                case .hover:
                    break
                }
            }
        }
    }

    public mutating func skip() {
        isFinished = true
    }
}
