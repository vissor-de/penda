import Foundation
import PendaEngine
import PendaUI

/// Settings' rows from the settings (step 4.9; Hands, step 4.10). Every control is wired; the
/// board's Sound is left out (Penda makes no sound).
public enum SettingsSpecs {
    /// What the rows do beyond changing a setting.
    public struct Actions {
        public var change: @MainActor ((inout AppSettings) -> Void) -> Void
        public var replayGuide: @MainActor () -> Void
        public var chooseExportFolder: @MainActor () -> Void

        public init(change: @escaping @MainActor ((inout AppSettings) -> Void) -> Void = { _ in },
                    replayGuide: @escaping @MainActor () -> Void = {},
                    chooseExportFolder: @escaping @MainActor () -> Void = {}) {
            self.change = change
            self.replayGuide = replayGuide
            self.chooseExportFolder = chooseExportFolder
        }
    }

    /// The rows of `tab`. `tier`: the tier in use (Auto's line says it); `exportFolder`: where
    /// exports go ("Pictures › Penda"); `systemReducesMotion`: macOS's own setting.
    @MainActor
    public static func rows(_ tab: SettingsTab, settings: AppSettings, tier: QualityTier, exportFolder: String,
                            systemReducesMotion: Bool, cameras: [(id: String, name: String)] = [],
                            actions: Actions) -> [SettingsRow] {
        let change = actions.change
        switch tab {
        case .general:
            let quality = settings.quality == .auto
                ? "Higher is sharper and needs a faster Mac. Auto chose \(QualityChoice(locked: tier).title)."
                : "Higher is sharper and needs a faster Mac. Held whatever the frame times."
            return [
                SettingsRow(id: "quality", title: "Quality", detail: quality, control: .segmented(choice(
                    "Quality", QualityChoice.allCases.map { ($0.rawValue, $0.title) }, settings.quality.rawValue) { id in
                    if let value = QualityChoice(rawValue: id) { change { $0.quality = value } }
                })),
                SettingsRow(id: "performance", title: "Show performance", detail: "Frame rate and GPU time in the corner",
                            control: .toggle(isOn: settings.showPerformance) { on in change { $0.showPerformance = on } }),
                SettingsRow(id: "guide", title: "First steps", detail: "The guide from your first canvas",
                            control: .button(title: "Replay guide", icon: .reset, run: actions.replayGuide)),
            ]
        case .input:
            return [
                SettingsRow(id: "scroll", title: "Two-finger scroll",
                            detail: "On the trackpad or a mouse wheel. Command-scroll does the other.",
                            control: .segmented(choice("Two-finger scroll", ScrollGesture.allCases.map { ($0.rawValue, $0.title) },
                                                       settings.scroll.rawValue) { id in
                                if let value = ScrollGesture(rawValue: id) { change { $0.scroll = value } }
                            })),
                SettingsRow(id: "pressure", title: "Trackpad pressure", detail: "A firmer click on a Force Touch trackpad presses harder",
                            control: .toggle(isOn: settings.trackpadPressure) { on in change { $0.trackpadPressure = on } }),
            ]
        case .hands:
            let options = cameras.isEmpty ? [("", "No camera")] : cameras.map { ($0.id, $0.name) }
            let camera = options.contains { $0.0 == settings.cameraID } ? settings.cameraID : options[0].0
            return [
                SettingsRow(id: "hands", title: "Hands", detail: "On when Penda opens. The hands chip turns them on and off.",
                            control: .toggle(isOn: settings.handsAtLaunch) { on in change { $0.handsAtLaunch = on } }),
                SettingsRow(id: "leftHanded", title: "Left-handed", detail: "Your left hand leads in the hands chip and the guide",
                            control: .toggle(isOn: settings.leftHanded) { on in change { $0.leftHanded = on } }),
                SettingsRow(id: "controls", title: "Hands can use controls",
                            detail: "Point at the bars, dock and panels to tap and drag them. Off, hands only paint.",
                            control: .toggle(isOn: settings.handsUseControls) { on in change { $0.handsUseControls = on } }),
                SettingsRow(id: "twoColours", title: "Two hands, two colours",
                            detail: "Your right hand paints with the colour, your left with a second one. Off, both use the colour.",
                            control: .toggle(isOn: settings.twoHandColours) { on in change { $0.twoHandColours = on } }),
                SettingsRow(id: "handsDebug", title: "Show hand debug",
                            detail: "Each hand's mode, focus, pinch and last tap in a small panel at the top",
                            control: .toggle(isOn: settings.handsDebug) { on in change { $0.handsDebug = on } }),
                SettingsRow(id: "camera", title: "Camera",
                            control: .menu(choice("Camera", options, camera) { id in change { $0.cameraID = id } })),
                SettingsRow(id: "area", title: "Active area",
                            detail: "How much of the camera's view covers the canvas. Smaller needs less reach.",
                            control: .segmented(choice("Active area", AppSettings.activeAreas.map { (Self.percent($0), Self.percent($0)) },
                                                       Self.percent(settings.activeArea)) { id in
                                if let area = AppSettings.activeAreas.first(where: { Self.percent($0) == id }) {
                                    change { $0.activeArea = area }
                                }
                            })),
                SettingsRow(id: "pinch", title: "Pinch sensitivity", detail: "Higher: a lighter pinch touches the canvas",
                            control: .segmented(choice("Pinch sensitivity", PinchSensitivity.allCases.map { ($0.rawValue, $0.title) },
                                                       settings.pinchSensitivity.rawValue) { id in
                                if let value = PinchSensitivity(rawValue: id) { change { $0.pinchSensitivity = value } }
                            })),
            ]
        case .canvas:
            return [
                SettingsRow(id: "material", title: "New canvas material", detail: "New canvas starts on it",
                            control: .menu(choice("New canvas material", MaterialCatalog.available.map { ($0.id, $0.name) },
                                                  settings.newCanvasMaterial) { id in change { $0.newCanvasMaterial = id } })),
                SettingsRow(id: "size", title: "New canvas size", detail: "Your artworks save as you work, always",
                            control: .menu(choice("New canvas size", NewCanvasForm.presets.map { ($0.id, $0.title) },
                                                  settings.newCanvasSize) { id in change { $0.newCanvasSize = id } })),
            ]
        case .export:
            return [
                SettingsRow(id: "folder", title: "Export folder", detail: "In \(exportFolder)",
                            control: .button(title: "Change…", icon: .folder, run: actions.chooseExportFolder)),
                SettingsRow(id: "colour", title: "Colour", detail: "New exports start in it",
                            control: .segmented(choice("Colour", ExportColour.allCases.map { ($0.rawValue, $0.name) },
                                                       settings.exportColour.rawValue) { id in
                                if let value = ExportColour(rawValue: id) { change { $0.exportColour = value } }
                            })),
            ]
        case .interface:
            return [
                SettingsRow(id: "hide", title: "Hide interface", detail: "The key that hides and shows the bars",
                            control: .segmented(choice("Hide interface", HideInterfaceKey.allCases.map { ($0.rawValue, $0.title) },
                                                       settings.hideInterfaceKey.rawValue) { id in
                                if let value = HideInterfaceKey(rawValue: id) { change { $0.hideInterfaceKey = value } }
                            })),
                SettingsRow(id: "dock", title: "Dock position", detail: "Top is where the camera sees your hand best",
                            control: .segmented(choice("Dock position", DockPosition.allCases.map { ($0.rawValue, $0.title) },
                                                       settings.dockPosition.rawValue) { id in
                                if let value = DockPosition(rawValue: id) { change { $0.dockPosition = value } }
                            })),
                SettingsRow(id: "motion", title: "Reduce motion",
                            detail: systemReducesMotion ? "On while macOS reduces motion, as it does now"
                                : "Panels and bars appear without moving. Also on while macOS reduces motion.",
                            control: .toggle(isOn: settings.reduceMotion) { on in change { $0.reduceMotion = on } }),
                SettingsRow(id: "fullScreen", title: "Hide bars in full screen", detail: "They come back when the pointer nears an edge",
                            control: .toggle(isOn: settings.hideBarsInFullScreen) { on in change { $0.hideBarsInFullScreen = on } }),
            ]
        }
    }

    static func percent(_ share: Double) -> String { "\(Int((share * 100).rounded()))%" }

    private static func choice(_ label: String, _ options: [(String, String)], _ selected: String,
                               select: @escaping @MainActor (String) -> Void) -> ChoiceSpec {
        ChoiceSpec(label: label, style: .segmented, options: options.map { ChoiceSpec.Option(id: $0.0, title: $0.1) },
                   selected: selected, select: select)
    }

    // MARK: Guide

    /// The guide's pill for its step (Guide to GuideDone boards).
    public static func guide(_ flow: GuideFlow, skip: @escaping @MainActor () -> Void,
                             start: @escaping @MainActor () -> Void) -> GuideSpec {
        let tops = PendaTokens.Guide.tops
        func step(_ text: String, key: String? = nil, icon: PendaIcon? = nil, place: GuideSpec.Place) -> GuideSpec {
            GuideSpec(kind: .step(text: text, key: key, icon: icon, number: flow.number, count: flow.count, skip: skip), place: place)
        }
        switch flow.step {
        case .drop:
            return step(flow.dropperWorks ? "Hold to drop ink" : "Press and drag to paint", place: .top(tops["drop"] ?? 0.5))
        case .stir:
            return step("Touch the water to stir", place: .top(tops["stir"] ?? 0.6))
        case .ink:
            return step("Pick another ink", icon: .arrowDown, place: .overDock)
        case .slowMotion:
            return step("Press for slow motion", key: "Space", place: .top(tops["slowMotion"] ?? 0.7))
        case .done:
            return GuideSpec(kind: .done(start: start), place: .top(tops["done"] ?? 0.7))
        }
    }

    // MARK: Hands guide

    /// Step RP1: the hands guide's first pill, second line.
    public static let handsExperimental = "Hand control is experimental"

    /// The hands guide's pill (GuideHands1–3).
    public static func handsGuide(_ flow: HandsGuideFlow, skip: @escaping @MainActor () -> Void) -> GuideSpec {
        let tops = PendaTokens.Hands.tops
        let text: String
        let icon: PendaIcon
        let top: CGFloat
        switch flow.step {
        case .show:
            (text, icon, top) = ("Show your hand to the camera", .hand, tops["show"] ?? 0.7)
        case .pinch:
            (text, icon, top) = (flow.dropperWorks ? "Pinch to drop ink" : "Pinch to paint", .hand, tops["pinch"] ?? 0.7)
        case .stroke:
            (text, icon, top) = (flow.fingerWorks ? "Pinch and move to stir the water" : "Pinch and move to paint",
                                 .handPoint, tops["stroke"] ?? 0.75)
        }
        // Step RP1: the first step says hand control is experimental.
        return GuideSpec(kind: .step(text: text, key: nil, icon: icon, number: flow.number, count: flow.count, skip: skip),
                         place: .top(top), note: flow.number == 1 ? Self.handsExperimental : nil)
    }

    /// HandNotSeen's words: the leading hand (Left-handed: the left).
    public static func handNotSeen(leftHanded: Bool) -> (text: String, mirrored: Bool) {
        leftHanded ? ("Raise your left hand into view", true) : ("Raise your right hand into view", false)
    }

    // MARK: About

    /// About's credits and the font's licence notice.
    public static let aboutLines = [
        "Copyright © 2026 Vissor UG (haftungsbeschränkt)",
        "Set in Geist by Vercel, licensed under the SIL Open Font License 1.1.",
    ]
}
