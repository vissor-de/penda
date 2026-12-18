import Foundation
import PendaEngine
import PendaUI

/// Quality in Settings (step 4.9): Auto follows the frame times (step 3.60, the default); a tier
/// chosen here is locked whatever the frame times.
public enum QualityChoice: String, Sendable, Codable, CaseIterable {
    case auto
    case high
    case balanced
    case efficient

    public var title: String {
        switch self {
        case .auto: "Auto"
        case .high: "High"
        case .balanced: "Balanced"
        case .efficient: "Efficient"
        }
    }

    /// The tier the engine holds: nil in auto.
    public var lockedTier: QualityTier? {
        switch self {
        case .auto: nil
        case .high: .high
        case .balanced: .balanced
        case .efficient: .efficient
        }
    }

    public init(locked tier: QualityTier?) {
        switch tier {
        case nil: self = .auto
        case .high?: self = .high
        case .balanced?: self = .balanced
        case .efficient?: self = .efficient
        }
    }
}

/// What a two-finger scroll on a trackpad (or a mouse wheel) does on the canvas.
public enum ScrollGesture: String, Sendable, Codable, CaseIterable {
    /// Moves a zoomed canvas; Command-scroll zooms (step 4.7's behaviour).
    case move
    /// Zooms round the pointer; Command-scroll moves.
    case zoom

    public var title: String { self == .move ? "Move canvas" : "Zoom" }
}

/// The key that hides and shows the interface (View > Hide interface).
public enum HideInterfaceKey: String, Sendable, Codable, CaseIterable {
    case tab
    /// Shift-Command-H: works while a name field has the keyboard, where Tab moves between fields.
    case shiftCommandH

    public var shortcut: MenuBarSpec.Shortcut {
        switch self {
        case .tab: MenuBarSpec.Shortcut(key: .tab)
        case .shiftCommandH: .command("h", shift: true)
        }
    }

    public var title: String { shortcut.display }
}

/// How firm a pinch must be to touch (Settings > Hands, step 4.10): scales the pinch thresholds.
public enum PinchSensitivity: String, Sendable, Codable, CaseIterable {
    /// A firm pinch: fingers nearly together.
    case low
    case medium
    /// A light pinch counts.
    case high

    public var title: String {
        switch self {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }

    /// The scale on the pinch's thresholds (0.25 in, 0.38 out at Medium).
    public var scale: Double {
        switch self {
        case .low: 0.8
        case .medium: 1
        case .high: 1.25
        }
    }
}

/// The person's settings (step 4.9), kept in UserDefaults. Every one changes something real.
public struct AppSettings: Sendable, Equatable, Codable {
    // General
    public var quality: QualityChoice = .auto
    /// The frame rate and GPU time readout in the corner (View > Performance).
    public var showPerformance = false

    // Input
    public var scroll: ScrollGesture = .move
    /// Force Touch trackpads: a firmer click presses harder (0.6× to 1.4× strength); off, every
    /// click is the mouse's 1.0×.
    public var trackpadPressure = true

    // Hands (step 4.10)
    /// Hands turn on when Penda opens.
    public var handsAtLaunch = false
    /// The left hand leads: the hands chip and the hands guide put it first.
    public var leftHanded = false
    /// The camera's unique id; empty for the Mac's default camera.
    public var cameraID = ""
    /// The share of the camera's view (centred) that covers the canvas (HS1: 0.85 by default;
    /// MS2 0.8, 0.7 before).
    public var activeArea = 0.85
    /// Steps MS2 and HS1: the hand mapping these settings were saved under; before 2, an active
    /// area left at the old 0.7 default reads as the new default; before 3, likewise MS2's 0.8.
    public var handMapping = 3
    public var pinchSensitivity: PinchSensitivity = .medium
    /// The hands guide was finished or skipped.
    public var handsGuideDone = false
    /// Step HM1: the hands point at, tap and drag the interface (HC1, HC2); off, they only paint.
    public var handsUseControls = true
    /// Step HM2: each hand paints with its own colour; off, both paint with the primary.
    public var twoHandColours = true
    /// Step HP1: the studio shows each hand's pointer state in a small HUD.
    public var handsDebug = false
    /// Step HD1: each hand's last learned home (size and knuckle position), by hand ("left",
    /// "right"): used when hands turn on until the hand is held still for 2 s.
    public var handHomes: [String: HandHome] = [:]

    /// Step HD1: the saved homes by hand.
    public var homes: [Hand: HandHome] {
        get { Dictionary(uniqueKeysWithValues: handHomes.compactMap { key, home in Hand(rawValue: key).map { ($0, home) } }) }
        set { handHomes = Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.rawValue, $0.value) }) }
    }

    /// Active area's choices.
    public static let activeAreas = [0.5, 0.6, 0.7, 0.8, 0.85, 0.9]

    /// The pipeline's settings from these.
    public var handTracking: HandTrackingSettings {
        var settings = HandTrackingSettings(activeArea: activeArea, pinchSensitivity: pinchSensitivity.scale)
        settings.handsUseControls = handsUseControls
        return settings
    }

    // Canvas
    /// New canvas starts on this material and size (NewCanvasForm.presets' id).
    public var newCanvasMaterial = "water"
    public var newCanvasSize = "landscape"

    // Export
    /// The colour new exports start with (Image and Print); the folder is ExportStore's.
    public var exportColour: ExportColour = .displayP3

    // Interface
    public var hideInterfaceKey: HideInterfaceKey = .tab
    /// Step DK1: the dock at the top (where the camera sees a hand best) or the bottom.
    public var dockPosition: DockPosition = .top
    /// Motion is reduced when this is on or when macOS reduces motion.
    public var reduceMotion = false
    /// In full screen the bars hide until the pointer nears an edge (FullScreen boards).
    public var hideBarsInFullScreen = true

    // First steps
    /// The first-run guide was finished or skipped.
    public var guideDone = false

    public init() {}

    public init(from decoder: Decoder) throws {
        // Settings added later read as their defaults.
        let fallback = AppSettings()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func value<V: Decodable>(_ key: CodingKeys, _ standard: V) -> V { (try? values.decode(V.self, forKey: key)) ?? standard }
        quality = value(.quality, fallback.quality)
        showPerformance = value(.showPerformance, fallback.showPerformance)
        scroll = value(.scroll, fallback.scroll)
        trackpadPressure = value(.trackpadPressure, fallback.trackpadPressure)
        newCanvasMaterial = value(.newCanvasMaterial, fallback.newCanvasMaterial)
        newCanvasSize = value(.newCanvasSize, fallback.newCanvasSize)
        exportColour = value(.exportColour, fallback.exportColour)
        hideInterfaceKey = value(.hideInterfaceKey, fallback.hideInterfaceKey)
        dockPosition = value(.dockPosition, fallback.dockPosition)
        reduceMotion = value(.reduceMotion, fallback.reduceMotion)
        hideBarsInFullScreen = value(.hideBarsInFullScreen, fallback.hideBarsInFullScreen)
        guideDone = value(.guideDone, fallback.guideDone)
        handsAtLaunch = value(.handsAtLaunch, fallback.handsAtLaunch)
        leftHanded = value(.leftHanded, fallback.leftHanded)
        cameraID = value(.cameraID, fallback.cameraID)
        activeArea = value(.activeArea, fallback.activeArea)
        let mapping = value(.handMapping, 0)
        if mapping < 2, activeArea == 0.7 { activeArea = 0.85 }
        if mapping < 3, activeArea == 0.8 { activeArea = 0.85 }
        pinchSensitivity = value(.pinchSensitivity, fallback.pinchSensitivity)
        handsGuideDone = value(.handsGuideDone, fallback.handsGuideDone)
        handsUseControls = value(.handsUseControls, fallback.handsUseControls)
        twoHandColours = value(.twoHandColours, fallback.twoHandColours)
        handsDebug = value(.handsDebug, fallback.handsDebug)
        handHomes = value(.handHomes, fallback.handHomes)
    }

    /// Whether motion is reduced: this setting or the system's.
    public func reducesMotion(system: Bool) -> Bool { reduceMotion || system }

    /// New canvas's form as these settings start it: the material and size chosen here.
    public func newCanvasForm() -> NewCanvasForm {
        let material = MaterialCatalog.available.contains { $0.id == newCanvasMaterial } ? newCanvasMaterial : "water"
        var form = NewCanvasForm(materialID: material)
        if NewCanvasForm.presets.contains(where: { $0.id == newCanvasSize }) { form.choose(preset: newCanvasSize) }
        return form
    }

    /// Puts the export colour into the Export sheet's kept choices (Image and Print).
    public func applyExportDefaults(to store: ExportStore) {
        var choices = store.choices
        choices.image.colour = exportColour
        choices.print.colour = exportColour
        store.choices = choices
    }
}

/// Settings in UserDefaults.
public final class SettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "settings") {
        self.defaults = defaults
        self.key = key
    }

    public var settings: AppSettings {
        get {
            guard let data = defaults.data(forKey: key) else { return AppSettings() }
            return (try? JSONDecoder().decode(AppSettings.self, from: data)) ?? AppSettings()
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: key) }
        }
    }
}

// MARK: - Slow-Mac notice

/// The slow-Mac notice (SlowMac board, step 4.9): shown once a launch, when auto quality steps
/// down a tier. Never while a gesture is under way: a step-down during one waits for it to end.
public struct SlowMacNotice: Sendable, Equatable {
    /// The notice is on screen.
    public private(set) var isShown = false
    /// Shown already this launch.
    public private(set) var wasShown = false
    /// A step-down waiting for the gesture to end.
    public private(set) var isWaiting = false

    public init() {}

    /// The tier changed from `previous` to `tier`. `isAuto`: auto chose it (a locked tier never
    /// brings the notice).
    public mutating func tierChanged(from previous: QualityTier, to tier: QualityTier, isAuto: Bool, gestureActive: Bool) {
        guard isAuto, tier > previous, !wasShown else { return }
        if gestureActive {
            isWaiting = true
        } else {
            show()
        }
    }

    /// The gesture under way ended: a waiting notice shows now.
    public mutating func gestureEnded() {
        guard isWaiting else { return }
        show()
    }

    /// Settings opened from it, or it was let go.
    public mutating func dismiss() {
        isShown = false
        isWaiting = false
    }

    private mutating func show() {
        isWaiting = false
        guard !wasShown else { return }
        wasShown = true
        isShown = true
    }

    /// How long the notice stays, in seconds.
    public static let duration: Double = 8
}

// MARK: - First-run guide

/// The first-run guide (Guide, Guide2, Guide3, Guide4, GuideDone boards, step 4.9): each step
/// advances when the person does what it teaches; Skip ends it at any step.
public struct GuideFlow: Sendable, Equatable {
    public enum Step: String, Sendable, CaseIterable {
        /// Hold to drop ink: a gesture with the Dropper (any tool where it does nothing).
        case drop
        /// Touch the water to stir: a gesture with the Finger.
        case stir
        /// Pick another ink: a different ink slot chosen.
        case ink
        /// Space for slow motion: slow motion turned on.
        case slowMotion
        /// You are all set.
        case done
    }

    /// The steps for the canvas's material (stirring only where the Finger works).
    public let steps: [Step]
    public private(set) var step: Step
    /// The guide is over (finished or skipped).
    public private(set) var isFinished = false
    /// Where the drop step's ink can be dropped (else it asks for a stroke with the first tool).
    public let dropperWorks: Bool

    public init(dropperWorks: Bool, fingerWorks: Bool) {
        self.dropperWorks = dropperWorks
        steps = [.drop] + (fingerWorks ? [.stir] : []) + [.ink, .slowMotion, .done]
        step = .drop
    }

    /// The step's place among the taught ones (1-based), and how many there are.
    public var number: Int { (steps.firstIndex(of: step) ?? 0) + 1 }
    public var count: Int { steps.count - 1 }

    /// The tool the step puts in the hand as it starts (Guide2 lights the Finger, Guide3 the
    /// Dropper again), nil to leave the tool as it is.
    public var tool: Tool? {
        switch step {
        case .drop, .ink: dropperWorks ? .dropper : nil
        case .stir: .finger
        case .slowMotion, .done: nil
        }
    }

    /// A gesture on the canvas ended with `tool`.
    public mutating func gestureEnded(tool: Tool) {
        switch step {
        case .drop where tool == .dropper || !dropperWorks: advance()
        case .stir where tool == .finger: advance()
        default: break
        }
    }

    /// The ink slot changed.
    public mutating func inkChanged() {
        if step == .ink { advance() }
    }

    /// Slow motion turned on or off.
    public mutating func slowMotionChanged(isOn: Bool) {
        if step == .slowMotion, isOn { advance() }
    }

    /// Skip, or the done step's Start creating.
    public mutating func finish() {
        isFinished = true
    }

    private mutating func advance() {
        guard let index = steps.firstIndex(of: step), index + 1 < steps.count else { return }
        step = steps[index + 1]
    }
}
