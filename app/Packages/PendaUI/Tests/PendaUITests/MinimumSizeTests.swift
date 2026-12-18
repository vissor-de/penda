import AppKit
import PendaEngine
@testable import PendaStudio
@testable import PendaUI
import SwiftUI
import Testing

/// Step UP1 (rule l): every sheet and dialog fits the smallest window with the window margin on
/// every side, so nothing overlaps, squashes or clips at the minimum size.
@MainActor @Suite struct MinimumSizeTests {
    static func fitted<V: View>(_ view: V) -> CGSize {
        PendaFont.register()
        return NSHostingView(rootView: view.fixedSize().environment(\.colorScheme, .dark)).fittingSize
    }

    /// The sheets at their largest content, named.
    static func sheets() -> [(String, CGSize)] {
        var result: [(String, CGSize)] = []
        let canvas = CanvasSize.landscape
        for tab in ExportTab.allCases {
            var choices = ExportChoices()
            choices.tab = tab
            let request = choices.request
            let spec = ExportSheetSpec(tab: tab, preview: tab == .print ? .paper(nil, aspect: 1.414, picture: CGRect(x: 0, y: 0, width: 1, height: 1))
                                                                        : .picture(nil),
                                       fileName: "Morning harbour.\(request.fileExtension)",
                                       detail: ExportSpecs.detail(request, canvas: canvas), folder: "Pictures › Penda",
                                       groups: ExportSpecs.groups(choices, isLiquid: true) { _ in },
                                       note: tab == .machine ? "Relief from the paint's height." : nil,
                                       exportTitle: ExportSpecs.exportTitle(choices))
            result.append(("Export \(tab.rawValue)", fitted(ExportSheet(spec: spec))))
        }
        let long = "Not enough space on this Mac for Morning harbour A2.tiff, and 1.2 GB is free. Free some space or choose another folder."
        let statuses: [ExportStatusSpec] = [
            ExportStatusSpec(kind: .progress(0.42, remaining: "About 1 minute left"), title: "Exporting image",
                             message: "Morning harbour.png, 3840 × 2160 px.", secondary: .init("Cancel export") {}),
            ExportStatusSpec(kind: .failed, title: "Export stopped", message: long, secondary: .init("Close") {},
                             primary: .init("Try again") {}),
            ExportStatusSpec(kind: .quit, title: "An export is still running",
                             message: "Morning harbour.png is 42% done. Quitting stops it. Your artwork is already saved.",
                             secondary: .init("Keep Penda open") {}, primary: .init("Quit anyway") {}),
        ]
        for status in statuses { result.append(("Export status \(status.title)", fitted(ExportStatusDialog(spec: status)))) }
        for tab in SettingsTab.allCases {
            let rows = SettingsSpecs.rows(tab, settings: AppSettings(), tier: .balanced, exportFolder: "Pictures › Penda",
                                          systemReducesMotion: false, actions: SettingsSpecs.Actions())
            result.append(("Settings \(tab.rawValue)", fitted(SettingsDialog(spec: SettingsSpec(tab: tab, rows: rows)))))
        }
        let about = AboutSpec(version: AboutSpec.version(short: "1.0", build: "1"), lines: SettingsSpecs.aboutLines,
                              links: [("penda.pro", {}), ("Font licence", {})])
        result.append(("About", fitted(AboutDialog(spec: about))))
        let confirm = ConfirmSpec(title: "Delete Quiet valley?", message: "The artwork moves to the Trash. You can put it back from there.",
                                  action: "Delete", isDestructive: true, cancel: {}, confirm: {})
        result.append(("Confirm", fitted(ConfirmDialog(spec: confirm))))
        result.append(("Physics save", fitted(PhysicsSaveDialog(spec: PhysicsSaveSpec(name: "Evening harbour")))))
        for state in [CameraState.asking, .denied, .noCamera] {
            if let dialog = HandsSpecs.dialog(state, actions: HandsSpecs.Actions()) {
                result.append(("Camera \(dialog.title)", fitted(CameraDialog(spec: dialog))))
            }
        }
        return result
    }

    @Test func sheetsFitTheSmallestWindow() {
        let minimum = StudioMetrics.minimumWindowSize()
        let margin = PendaTokens.Layout.windowMargin
        for (name, size) in Self.sheets() {
            print("UP1 sheet \(name): \(size.width) × \(size.height)")
            #expect(size.width + 2 * margin <= minimum.width, "\(name) \(size) is wider than \(minimum)")
            #expect(size.height + 2 * margin <= minimum.height, "\(name) \(size) is taller than \(minimum)")
        }
        print("UP1 minimum window: \(minimum.width) × \(minimum.height)")
    }
}
