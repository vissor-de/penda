import Foundation
import PendaUI

/// The camera's dialogs and notice from its state (Camera, CameraDenied, NoCamera, CameraLost
/// boards; step 4.10), in the boards' words.
public enum HandsSpecs {
    public struct Actions {
        /// Camera: Use my hands.
        public var useHands: @MainActor () -> Void
        /// Every board's mouse button: hands off.
        public var useMouse: @MainActor () -> Void
        /// CameraDenied: Open System Settings.
        public var openSettings: @MainActor () -> Void
        /// NoCamera: Check again; CameraLost: Try again.
        public var retry: @MainActor () -> Void

        public init(useHands: @escaping @MainActor () -> Void = {}, useMouse: @escaping @MainActor () -> Void = {},
                    openSettings: @escaping @MainActor () -> Void = {}, retry: @escaping @MainActor () -> Void = {}) {
            self.useHands = useHands
            self.useMouse = useMouse
            self.openSettings = openSettings
            self.retry = retry
        }
    }

    /// The privacy line: what the camera is for, and that video stays on the Mac.
    public static let privacyLine = "Penda uses the camera only to see your hands. Nothing leaves this Mac."

    /// The dialog for `state`, nil when none shows.
    @MainActor
    public static func dialog(_ state: CameraState, actions: Actions) -> CameraDialogSpec? {
        typealias Action = ExportStatusSpec.Action
        switch state {
        case .asking:
            return CameraDialogSpec(art: .hands, title: "Create with your hands", message: privacyLine,
                                    secondary: Action("Mouse and trackpad only", run: actions.useMouse),
                                    primary: Action("Use my hands", run: actions.useHands))
        case .denied:
            return CameraDialogSpec(art: .cameraOff, title: "Camera access is off",
                                    message: "Turn on Penda in System Settings, Privacy and Security.",
                                    secondary: Action("Use mouse and trackpad", run: actions.useMouse),
                                    primary: Action("Open System Settings", run: actions.openSettings))
        case .noCamera:
            return CameraDialogSpec(art: .cameraOff, title: "No camera found",
                                    message: "Connect a camera to create with your hands. Mouse and trackpad work as usual.",
                                    secondary: Action("Check again", run: actions.retry),
                                    primary: Action("Continue with mouse", run: actions.useMouse))
        case .off, .requesting, .starting, .running, .lost:
            return nil
        }
    }

    /// CameraLost's notice, nil in any other state.
    @MainActor
    public static func lost(_ state: CameraState, actions: Actions) -> NoticeSpec? {
        guard state == .lost else { return nil }
        return NoticeSpec(icon: .camera, text: "Camera not available",
                          action: ExportStatusSpec.Action("Try again", run: actions.retry),
                          primary: ExportStatusSpec.Action("Use mouse", run: actions.useMouse))
    }

    /// The hands chip for the camera's state and the hands seen; HD1: each tracked hand's
    /// distance gauge, in its colour.
    public static func chip(_ state: CameraState, left: HandState?, right: HandState?, leftHanded: Bool,
                            distances: [Hand: HandRange] = [:], colours: [Hand: UInt32] = [:]) -> HandsChipSpec {
        guard state == .running else {
            let shown: HandState = state == .off ? .off : .notSeen
            return HandsChipSpec(left: shown, right: shown, leftHanded: leftHanded)
        }
        func dot(_ hand: Hand, _ seen: HandState?) -> HandDistanceDot? {
            guard seen?.isSeen == true, let range = distances[hand] else { return nil }
            return HandDistanceDot(rawValue: range.rawValue)
        }
        return HandsChipSpec(left: left ?? .notSeen, right: right ?? .notSeen, leftHanded: leftHanded,
                             leftDistance: dot(.left, left), rightDistance: dot(.right, right),
                             leftColour: colours[.left], rightColour: colours[.right])
    }

    /// Step HD1: the one distance pill to show: a hand out of range first, then one learning its
    /// home, then "Ready"; the primary hand (right, or left when left-handed) first.
    public static func distancePill(_ pills: [Hand: HandDistancePill], leftHanded: Bool) -> HandDistancePillSpec? {
        let order: [Hand] = leftHanded ? [.left, .right] : [.right, .left]
        func rank(_ pill: HandDistancePill) -> Int {
            switch pill {
            case .tooClose, .tooFar: 0
            case .calibrating: 1
            case .ready: 2
            }
        }
        guard let hand = order.filter({ pills[$0] != nil }).min(by: { rank(pills[$0]!) < rank(pills[$1]!) }),
              let pill = pills[hand] else { return nil }
        let progress: Double? = if case let .calibrating(value) = pill { value } else { nil }
        return HandDistancePillSpec(text: pill.text, mirrored: hand == .left, progress: progress)
    }
}
