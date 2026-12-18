import Observation
import SwiftUI

private typealias T = PendaTokens
private typealias H = T.Hands

/// A hand's state for the hands chip (step 4.10).
public enum HandState: Sendable, Equatable {
    /// Hands are off.
    case off
    /// On, but the camera does not see this hand.
    case notSeen
    case seen
    /// Seen and pinching (touching the canvas).
    case pinching

    public var isSeen: Bool { self == .seen || self == .pinching }
}

/// The hands on the canvas, updated with every camera frame. Its own observable object, so a
/// frame redraws the markers alone and not the studio.
@MainActor @Observable
public final class HandPointers {
    public struct Pointer: Identifiable, Equatable, Sendable {
        /// "left" or "right".
        public var id: String
        /// On the canvas, as a share of its width and height from the top left.
        public var position: CGPoint
        public var isPinching: Bool
        /// Step HC2: pointing at the interface: the fingertip (window points).
        public var fingertip: CGPoint?
        /// Step HC2: the hand's focus is on a target: its highlight stands in for the marker.
        public var isFocused: Bool
        /// Step HM2: the hand's paint colour (sRGB), its marker's glow; nil, no glow.
        public var colour: UInt32?
        public init(id: String, position: CGPoint, isPinching: Bool, fingertip: CGPoint? = nil, isFocused: Bool = false,
                    colour: UInt32? = nil) {
            self.id = id
            self.position = position
            self.isPinching = isPinching
            self.fingertip = fingertip
            self.isFocused = isFocused
            self.colour = colour
        }
    }

    public var pointers: [Pointer] = []
    /// Step HM1: the open quick menus, and the badge of the last tool swap.
    public var quickMenus: [HandQuickMenu] = []
    public var badge: HandBadge?

    public init(pointers: [Pointer] = []) {
        self.pointers = pointers
    }
}

/// Each hand where it points (GuideHands2, GuideHands3): a glass circle with a dot, or a pill
/// with two dots while it pinches.
struct HandMarkers: View {
    let pointers: HandPointers
    /// The canvas as shown, in the window.
    let canvas: CGRect
    @Environment(\.handFocusSpace) private var space

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Step HC2: while a hand's focus is on a target its highlight, behind the target,
            // stands in for the marker; the two morph into each other (matched geometry, with the
            // focus spring).
            ForEach(pointers.pointers.filter { !$0.isFocused }) { pointer in
                marker(pointer)
                    .position(place(pointer))
            }
            // Step HM1: a hand's quick menu opens with a 150 ms spring from 0.85 and closes in a
            // 120 ms fade; the swap badge sits 48 pt up and right of its hand.
            ForEach(pointers.quickMenus) { menu in
                HandQuickMenuView(menu: menu)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(T.Motion.quick)))
            }
            if let badge = pointers.badge, let pointer = pointers.pointers.first(where: { $0.id == badge.hand }) {
                let point = place(pointer)
                HandBadgeView(badge: badge)
                    .position(x: point.x + QuickMenuMetrics.badgeOffset, y: point.y - QuickMenuMetrics.badgeOffset)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension HandMarkers {
    private func place(_ pointer: HandPointers.Pointer) -> CGPoint {
        pointer.fingertip ?? CGPoint(x: canvas.minX + pointer.position.x * canvas.width,
                                     y: canvas.minY + pointer.position.y * canvas.height)
    }

    @ViewBuilder private func marker(_ pointer: HandPointers.Pointer) -> some View {
        if let space {
            HandMarker(isPinching: pointer.isPinching, glow: HandGlow.colour(pointer.colour))
                .matchedGeometryEffect(id: "hand-focus-\(pointer.id)", in: space)
        } else {
            HandMarker(isPinching: pointer.isPinching, glow: HandGlow.colour(pointer.colour))
        }
    }
}

struct HandMarker: View {
    let isPinching: Bool
    /// Step HM2: a glow in the hand's paint colour.
    var glow: Color? = nil

    var body: some View {
        HStack(spacing: -H.dotOverlap) {
            dot
            if isPinching { dot }
        }
        .frame(width: isPinching ? H.pinchWidth : H.marker, height: H.marker)
        .background {
            Capsule().fill(.ultraThinMaterial)
                .overlay(Capsule().fill(H.markerFill.color))
                .overlay(Capsule().strokeBorder(glow ?? H.markerStroke.color, lineWidth: T.Glass.strokeWidth))
                .environment(\.colorScheme, .dark)
        }
        // UP1 (rule c): the glow is a blurred ring in the hand's colour, not a shadow.
        .overlay {
            if let glow {
                Capsule().stroke(glow.opacity(H.glowOpacity), lineWidth: H.glowWidth)
                    .blur(radius: H.glowBlur)
                    .allowsHitTesting(false)
            }
        }
    }

    private var dot: some View {
        Circle().fill(T.Neutral.text.color).frame(width: H.markerDot, height: H.markerDot)
    }
}

/// GuideHands1's target: where to show the hand.
struct HandTarget: View {
    var body: some View {
        PendaIcon.hand.image.resizable()
            .frame(width: H.targetIcon, height: H.targetIcon)
            .foregroundStyle(T.Neutral.text.color)
            .frame(width: H.target, height: H.target)
            .background {
                Circle().fill(.ultraThinMaterial)
                    .overlay(Circle().fill(H.markerFill.color))
                    .overlay(Circle().strokeBorder(H.markerStroke.color, lineWidth: T.Glass.strokeWidth))
                    .environment(\.colorScheme, .dark)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Chip

/// What the hands chip shows and does.
public struct HandsChipSpec: Equatable {
    public var left: HandState
    public var right: HandState
    /// Left-handed: the left hand at the outer end (the primary hand sits by the corner).
    public var leftHanded: Bool
    /// Step HD1: each tracked hand's distance (its gauge) and colour; nil, no gauge.
    public var leftDistance: HandDistanceDot?
    public var rightDistance: HandDistanceDot?
    public var leftColour: UInt32?
    public var rightColour: UInt32?

    public init(left: HandState = .off, right: HandState = .off, leftHanded: Bool = false,
                leftDistance: HandDistanceDot? = nil, rightDistance: HandDistanceDot? = nil,
                leftColour: UInt32? = nil, rightColour: UInt32? = nil) {
        self.left = left
        self.right = right
        self.leftHanded = leftHanded
        self.leftDistance = leftDistance
        self.rightDistance = rightDistance
        self.leftColour = leftColour
        self.rightColour = rightColour
    }

    /// The hands in the chip's order: the primary hand last, by the window's corner.
    public var order: [(hand: String, state: HandState, mirrored: Bool, distance: HandDistanceDot?, colour: UInt32?)] {
        let left = (hand: "Left hand", state: self.left, mirrored: true, distance: leftDistance, colour: leftColour)
        let right = (hand: "Right hand", state: self.right, mirrored: false, distance: rightDistance, colour: rightColour)
        return leftHanded ? [right, left] : [left, right]
    }

    public static func == (a: HandsChipSpec, b: HandsChipSpec) -> Bool {
        a.left == b.left && a.right == b.right && a.leftHanded == b.leftHanded
            && a.leftDistance == b.leftDistance && a.rightDistance == b.rightDistance
            && a.leftColour == b.leftColour && a.rightColour == b.rightColour
    }
}

/// Step HD1: where a hand is against its working distance, as the chip's gauge shows it.
public enum HandDistanceDot: String, Sendable, Equatable, CaseIterable {
    case close, good, far

    public var label: String {
        switch self {
        case .close: "too close"
        case .good: "good distance"
        case .far: "too far"
        }
    }
}

/// Step HD1: the distance pill (top centre below the dock row, where the other hand pills sit):
/// its words, the hand (mirrored for the left), and calibration's progress (a ring, 0...1).
public struct HandDistancePillSpec: Equatable, Sendable {
    public var text: String
    public var mirrored: Bool
    public var progress: Double?

    public init(text: String, mirrored: Bool, progress: Double? = nil) {
        self.text = text
        self.mirrored = mirrored
        self.progress = progress
    }
}

/// Bottom right (Studio, HandNotSeen): each hand's state; a click turns hands on or off.
struct HandsChip: View {
    let spec: HandsChipSpec
    let toggle: @MainActor () -> Void

    var body: some View {
        Button(action: toggle) {
            Bar {
                ForEach(spec.order, id: \.hand) { item in
                    hand(item.state, mirrored: item.mirrored, label: item.hand)
                        .overlay(alignment: .bottom) {
                            if let distance = item.distance { gauge(distance, colour: item.colour) }
                        }
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: T.Radius.bar, style: .continuous))
        }
        .buttonStyle(PendaButtonStyle.rounded(T.Radius.bar))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spec.left == .off ? "Hands off" : "Hands")
        // Step RP1: hand control is experimental.
        .accessibilityHint(spec.left == .off ? "Turns on hands. Experimental" : "Turns off hands. Experimental")
        .help(spec.left == .off ? "Turn on hands. Experimental" : "Turn off hands. Experimental")
    }

    private func hand(_ state: HandState, mirrored: Bool, label: String) -> some View {
        PendaIcon.hand.image
            .resizable()
            .frame(width: T.Layout.handIcon, height: T.Layout.handIcon)
            .scaleEffect(x: mirrored ? -1 : 1, y: 1)
            .foregroundStyle(HandsChip.colour(state))
            .frame(width: T.Layout.iconButton, height: T.Layout.iconButton)
            .overlay(alignment: .topTrailing) {
                if state.isSeen {
                    Circle()
                        .fill(T.Accent.positive.color)
                        .frame(width: T.Layout.handDot, height: T.Layout.handDot)
                        .padding(T.Layout.handDotInset)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(HandsChip.label(label, state))
    }

    /// Step HD1: three dots, close, good and far; the hand's own filled in its colour.
    private func gauge(_ distance: HandDistanceDot, colour: UInt32?) -> some View {
        HStack(spacing: H.gaugeGap) {
            ForEach(HandDistanceDot.allCases, id: \.self) { dot in
                Circle()
                    .fill(dot == distance ? (HandGlow.colour(colour) ?? T.Neutral.text.color) : T.Neutral.border.color)
                    .frame(width: H.gaugeDot, height: H.gaugeDot)
            }
        }
        .padding(.bottom, H.gaugeInset)
        .accessibilityLabel(distance.label)
    }

    /// Text when seen, Positive while pinching, Border when not seen or off (HandNotSeen).
    static func colour(_ state: HandState) -> Color {
        switch state {
        case .seen: T.Neutral.text.color
        case .pinching: T.Accent.positive.color
        case .notSeen, .off: T.Neutral.border.color
        }
    }

    static func label(_ hand: String, _ state: HandState) -> String {
        switch state {
        case .off: "\(hand) off"
        case .notSeen: "\(hand) not seen"
        case .seen: "\(hand) seen"
        case .pinching: "\(hand) pinching"
        }
    }
}

// MARK: - Camera dialogs

/// The camera's dialogs (Camera, CameraDenied, NoCamera boards).
public struct CameraDialogSpec {
    public enum Art: Sendable, Equatable {
        /// Two hands (Camera).
        case hands
        /// The camera crossed out (CameraDenied, NoCamera).
        case cameraOff
    }

    public var art: Art
    public var title: String
    public var message: String
    public var secondary: ExportStatusSpec.Action
    public var primary: ExportStatusSpec.Action

    public init(art: Art, title: String, message: String, secondary: ExportStatusSpec.Action,
                primary: ExportStatusSpec.Action) {
        self.art = art
        self.title = title
        self.message = message
        self.secondary = secondary
        self.primary = primary
    }
}

struct CameraDialog: View {
    let spec: CameraDialogSpec
    private typealias C = T.Camera

    var body: some View {
        DialogFrame(width: C.width, padding: EdgeInsets(top: C.padding, leading: C.padding, bottom: C.padding, trailing: C.padding),
                    label: spec.title) {
            VStack(spacing: C.gap) {
                HStack(spacing: C.tileGap) {
                    switch spec.art {
                    case .hands:
                        tile(.hand, mirrored: true)
                        tile(.hand, mirrored: false)
                    case .cameraOff:
                        tile(.camera, mirrored: false)
                    }
                }
                .accessibilityHidden(true)
                VStack(spacing: C.textGap) {
                    Text(spec.title).pendaType(T.Typeface.galleryTitle).accessibilityAddTraits(.isHeader)
                    Text(spec.message).pendaType(T.Typeface.galleryLine).foregroundStyle(T.Neutral.textSecondary.color)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: T.Dialog.buttonGap) {
                    ExportButton(action: spec.secondary, style: .secondary).keyboardShortcut(.cancelAction)
                    ExportButton(action: spec.primary, style: .primary).keyboardShortcut(.defaultAction)
                }
                .fixedSize()
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func tile(_ icon: PendaIcon, mirrored: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: T.Radius.bar, style: .continuous)
        return icon.image.resizable()
            .frame(width: C.tileIcon, height: C.tileIcon)
            .scaleEffect(x: mirrored ? -1 : 1, y: 1)
            .frame(width: C.tile, height: C.tile)
            .background {
                shape.fill(T.Surface.selected.color)
                    .overlay(shape.strokeBorder(T.Stroke.soft.gradient.linear, lineWidth: T.Stroke.soft.width))
            }
    }
}

// MARK: - Hint

/// HandNotSeen's pill: a HUD capsule (QL1; glass before), a hand and its words.
struct HandHint: View {
    let text: String
    /// The left hand's icon is the hand mirrored.
    let mirrored: Bool

    var body: some View {
        HStack(spacing: T.Guide.iconGap) {
            PendaIcon.hand.image.resizable()
                .frame(width: T.Notice.icon, height: T.Notice.icon)
                .scaleEffect(x: mirrored ? -1 : 1, y: 1)
            Text(text).pendaType(T.Typeface.tileName).lineLimit(1)
        }
        .foregroundStyle(T.Neutral.text.color)
        .padding(.horizontal, H.hintPadding)
        .frame(height: T.Guide.height)
        .background(Capsule().fill(T.Surface.hud.color))
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// Step HD1: the distance pill, HandHint's glass and type: while home is learned, a ring round
/// the hand fills over 2 s.
struct HandDistancePill: View {
    let spec: HandDistancePillSpec

    var body: some View {
        HStack(spacing: T.Guide.iconGap) {
            ZStack {
                if let progress = spec.progress {
                    Circle().stroke(T.Neutral.border.color, lineWidth: H.ringWidth)
                    Circle().trim(from: 0, to: progress)
                        .stroke(T.Neutral.text.color, style: StrokeStyle(lineWidth: H.ringWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                PendaIcon.hand.image.resizable()
                    .frame(width: T.Notice.icon, height: T.Notice.icon)
                    .scaleEffect(x: spec.mirrored ? -1 : 1, y: 1)
            }
            .frame(width: H.ringSize, height: H.ringSize)
            Text(spec.text).pendaType(T.Typeface.tileName).lineLimit(1)
        }
        .foregroundStyle(T.Neutral.text.color)
        .padding(.horizontal, H.hintPadding)
        .frame(height: T.Guide.height)
        .background(Capsule().fill(T.Surface.hud.color))
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// Step HP1: Show hand debug's HUD: a line a tracked hand, on the HUD surface.
struct HandDebugPill: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: T.Hands.debugLineGap) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).pendaType(T.Typeface.item).lineLimit(1)
            }
        }
        .foregroundStyle(T.Neutral.text.color)
        .padding(T.Hands.debugPadding)
        .background(RoundedRectangle(cornerRadius: T.Radius.bar, style: .continuous).fill(T.Surface.hud.color))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// Step QL1: the hand pill in the top slot: one at a time.
public enum HandPillSpec: Equatable {
    case distance(HandDistancePillSpec)
    case hint(text: String, mirrored: Bool)
}

/// What hands put over the studio: a camera dialog, the camera-lost notice, the hint that no
/// hand is seen, the hands guide's target, and the hands on the canvas.
public struct HandsOverlaySpec {
    public var dialog: CameraDialogSpec?
    /// CameraLost: a notice with Try again and Use mouse.
    public var lost: NoticeSpec?
    /// HandNotSeen: its words and whether the hand is the left (mirrored).
    public var hint: (text: String, mirrored: Bool)?
    /// GuideHands1's target in the middle of the window.
    public var showTarget: Bool
    public var pointers: HandPointers?
    /// Step HC1: the studio window's hand targets.
    public var targets: HandTargetRegistry?
    /// Step HP1: Show hand debug's lines, one a tracked hand; nil, the HUD is hidden.
    public var debug: [String]?
    /// Step HD1: the distance pill (calibrating, Ready, too close, too far); nil, none.
    public var distance: HandDistancePillSpec?

    /// Step QL1: the one hand pill shown (top centre): the distance pill first, then the hint
    /// that the hand is missing; nil, none.
    public var pill: HandPillSpec? {
        if let distance { return .distance(distance) }
        if let hint { return .hint(text: hint.text, mirrored: hint.mirrored) }
        return nil
    }

    public init(dialog: CameraDialogSpec? = nil, lost: NoticeSpec? = nil, hint: (text: String, mirrored: Bool)? = nil,
                showTarget: Bool = false, pointers: HandPointers? = nil, targets: HandTargetRegistry? = nil,
                debug: [String]? = nil, distance: HandDistancePillSpec? = nil) {
        self.debug = debug
        self.distance = distance
        self.targets = targets
        self.dialog = dialog
        self.lost = lost
        self.hint = hint
        self.showTarget = showTarget
        self.pointers = pointers
    }
}
