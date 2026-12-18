import CoreGraphics
import Foundation
import PendaEngine
import PendaStudio
import PendaUI
import Testing

/// Step 4.9: Settings persist and reach what they set; no dead controls; the slow-Mac notice
/// once a launch and never mid-gesture; the guide advancing on what it teaches; full screen.
@MainActor
@Suite("Settings, notice, guide, full screen")
struct SettingsTests {
    private func defaults() -> UserDefaults {
        let name = "penda.tests.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    /// Every setting survives a new store (a new launch); a stored older set reads its new ones
    /// as their defaults.
    @Test func settingsPersist() {
        let defaults = defaults()
        let store = SettingsStore(defaults: defaults)
        #expect(store.settings == AppSettings())
        var settings = AppSettings()
        settings.quality = .balanced
        settings.showPerformance = true
        settings.scroll = .zoom
        settings.trackpadPressure = false
        settings.newCanvasMaterial = "silk"
        settings.newCanvasSize = "square"
        settings.exportColour = .sRGB
        settings.hideInterfaceKey = .shiftCommandH
        settings.reduceMotion = true
        settings.hideBarsInFullScreen = false
        settings.guideDone = true
        store.settings = settings
        #expect(SettingsStore(defaults: defaults).settings == settings)

        defaults.set(Data(#"{"quality":"efficient"}"#.utf8), forKey: "settings")
        let older = SettingsStore(defaults: defaults).settings
        #expect(older.quality == .efficient)
        #expect(older.hideBarsInFullScreen && !older.guideDone)
    }

    /// Auto is the default and locks nothing; a chosen tier is held by the engine's tier logic
    /// whatever the frame times.
    @Test func qualityLockReachesTheEngine() {
        #expect(AppSettings().quality == .auto)
        #expect(QualityChoice.auto.lockedTier == nil)
        for choice in QualityChoice.allCases {
            #expect(QualityChoice(locked: choice.lockedTier) == choice)
        }
        var quality = AutoQuality()
        quality.lock(QualityChoice.balanced.lockedTier)
        var time = 0.0
        var tiers: [QualityTier] = []
        // Quick frames, then slow ones: the lock holds Balanced through both.
        for ms in Array(repeating: 2.0, count: 400) + Array(repeating: 30.0, count: 400) {
            time += 1.0 / 60
            if let change = quality.record(frameMs: ms, at: time, gestureActive: false) { tiers.append(change.tier) }
        }
        #expect(tiers == [.balanced])
        #expect(quality.tier == .balanced && !quality.isAuto)
        // Back to Auto: slow frames step it down again.
        quality.lock(QualityChoice.auto.lockedTier)
        #expect(quality.isAuto)
    }

    /// New canvas starts on Settings' material and size.
    @Test func newCanvasDefaultsReachNewCanvas() throws {
        var settings = AppSettings()
        #expect(settings.newCanvasForm().materialID == "water")
        #expect(settings.newCanvasForm().size == CanvasSize.landscape)
        settings.newCanvasMaterial = "rice-paper"
        settings.newCanvasSize = "square"
        let form = settings.newCanvasForm()
        #expect(form.materialID == "rice-paper")
        #expect(form.size == CanvasSize.square)
        #expect(form.preset == "square")
        #expect(form.group == MaterialCatalog.group(of: "rice-paper"))
        // Silk is hidden for v1 (step M0): a kept choice of it starts on Water; with the switch on,
        // on silk.
        settings.newCanvasMaterial = "silk"
        #expect(settings.newCanvasForm().materialID == "water")
        MaterialAvailability.$silk.withValue(true) {
            #expect(settings.newCanvasForm().materialID == "silk")
            #expect(settings.newCanvasForm().group == MaterialCatalog.group(of: "silk"))
        }
        // A material or size that is gone falls back to Water, landscape.
        settings.newCanvasMaterial = "gone"
        settings.newCanvasSize = "gone"
        #expect(settings.newCanvasForm().materialID == "water")
        #expect(settings.newCanvasForm().size == CanvasSize.landscape)
    }

    /// The export colour reaches the Export sheet's choices; the export folder is every format's
    /// until another is chosen in Export.
    @Test func exportDefaultsReachExport() throws {
        let store = ExportStore(defaults: defaults(), prefix: "export.")
        var settings = AppSettings()
        settings.exportColour = .sRGB
        settings.applyExportDefaults(to: store)
        #expect(store.choices.image.colour == .sRGB)
        #expect(store.choices.print.colour == .sRGB)
        if case let .picture(picture) = store.choices.request { #expect(picture.colour == .sRGB) } else { Issue.record("Not a picture") }

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("penda-settings-\(UUID().uuidString)")
        let chosen = base.appendingPathComponent("Chosen"), other = base.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        #expect(store.folder(for: "png") == ExportStore.defaultFolder)
        store.setFolder(other, for: "tiff")
        store.setExportFolder(chosen)
        for format in ["png", "tiff", "pdf", "svg", "stl"] {
            #expect(store.folder(for: format).standardizedFileURL.path == chosen.standardizedFileURL.path)
        }
        // Export's own choice for a format still wins afterwards.
        store.setFolder(other, for: "svg")
        #expect(store.folder(for: "svg").standardizedFileURL.path == other.standardizedFileURL.path)
        #expect(store.folder(for: "png").standardizedFileURL.path == chosen.standardizedFileURL.path)
    }

    /// Every control in every section is wired and changes its setting; the board's Sound and the
    /// 4.10 hand settings are not shown.
    /// Step RP1: hand control ships as experimental, and its tab says so.
    @Test func tabTitles() {
        #expect(SettingsTab.allCases.map(\.title) == ["General", "Input", "Hands (experimental)", "Canvas", "Export", "Interface"])
    }

    @Test func noDeadControls() {
        final class Box { var settings = AppSettings(); var replayed = 0; var folders = 0 }
        let box = Box()
        let actions = SettingsSpecs.Actions(change: { change in change(&box.settings) }, replayGuide: { box.replayed += 1 },
                                            chooseExportFolder: { box.folders += 1 })
        var titles: [String] = []
        for tab in SettingsTab.allCases {
            let rows = SettingsSpecs.rows(tab, settings: box.settings, tier: .high, exportFolder: "Pictures › Penda",
                                          systemReducesMotion: false,
                                          cameras: [("built-in", "Built-in camera"), ("desk", "Desk camera")], actions: actions)
            #expect(!rows.isEmpty)
            for row in rows {
                titles.append(row.title)
                #expect(row.control.isWired, "\(row.title) does nothing")
                let before = box.settings, replayed = box.replayed, folders = box.folders
                switch row.control {
                case let .segmented(choice), let .menu(choice):
                    let other = choice.options.first { $0.id != choice.selected }
                    #expect(other != nil)
                    choice.select?(other?.id ?? "")
                case let .toggle(isOn, set):
                    set?(!isOn)
                case let .button(_, _, run):
                    run?()
                }
                #expect(box.settings != before || box.replayed > replayed || box.folders > folders, "\(row.title) changed nothing")
            }
        }
        #expect(titles == ["Quality", "Show performance", "First steps", "Two-finger scroll", "Trackpad pressure",
                           "Hands", "Left-handed", "Hands can use controls", "Two hands, two colours", "Show hand debug", "Camera", "Active area", "Pinch sensitivity", "New canvas material", "New canvas size", "Export folder", "Colour", "Hide interface",
                           "Dock position", "Reduce motion", "Hide bars in full screen"])
        #expect(!titles.contains("Sound"))
        #expect(box.replayed == 1 && box.folders == 1)
    }

    /// Hide interface's key and Settings' place in the Penda menu.
    @Test func keysAndMenus() {
        #expect(HideInterfaceKey.tab.title == "Tab")
        #expect(HideInterfaceKey.shiftCommandH.title == "⇧⌘H")
        #expect(MenuBarSpec.penda.shownItems.first { $0.command == .settings }?.shortcut?.display == "⌘,")
        #expect(MenuBarSpec.help.shownItems.map(\.command) == [.showGuide])
        #expect(AppSettings().reducesMotion(system: true) && !AppSettings().reducesMotion(system: false))
        #expect(AboutSpec.version(short: "1.0", build: "1") == "Version 1.0 (1)")
    }

    // MARK: Slow-Mac notice

    /// Injected frame times: auto steps down only between gestures; the notice shows then, once a
    /// launch, never mid-gesture.
    @Test func slowMacOnceAndNeverMidGesture() {
        var quality = AutoQuality()
        var notice = SlowMacNotice()
        var time = 0.0
        var shownMidGesture = false
        var steps: [QualityTier] = []
        func run(_ ms: Double, frames: Int, gesture: Bool) {
            for _ in 0..<frames {
                time += 1.0 / 120
                let previous = quality.tier
                if let change = quality.record(frameMs: ms, at: time, gestureActive: gesture) {
                    steps.append(change.tier)
                    notice.tierChanged(from: previous, to: change.tier, isAuto: quality.isAuto, gestureActive: gesture)
                }
                if gesture, notice.isShown { shownMidGesture = true }
            }
        }
        // A stroke of slow frames: no change and no notice while it lasts.
        run(12, frames: 600, gesture: true)
        #expect(steps.isEmpty && !notice.isShown)
        // The stroke ends: auto steps down to Balanced, and the notice shows.
        run(12, frames: 1, gesture: false)
        #expect(steps == [.balanced] && notice.isShown)
        notice.dismiss()
        // QL1: slower still stays at Balanced (auto's floor); the notice was this launch's.
        run(25, frames: 600, gesture: false)
        #expect(steps == [.balanced] && quality.tier == .balanced)
        #expect(!notice.isShown && notice.wasShown && !shownMidGesture)
    }

    /// A step-down decided during a gesture waits for its end; a locked tier or a step up brings
    /// no notice.
    @Test func slowMacWaitsAndIgnoresLocksAndStepsUp() {
        var notice = SlowMacNotice()
        notice.tierChanged(from: .high, to: .balanced, isAuto: false, gestureActive: false)
        #expect(!notice.isShown)
        notice.tierChanged(from: .balanced, to: .high, isAuto: true, gestureActive: false)
        #expect(!notice.isShown)
        notice.tierChanged(from: .high, to: .balanced, isAuto: true, gestureActive: true)
        #expect(!notice.isShown && notice.isWaiting)
        notice.gestureEnded()
        #expect(notice.isShown && !notice.isWaiting)
        notice.dismiss()
        notice.tierChanged(from: .balanced, to: .efficient, isAuto: true, gestureActive: false)
        #expect(!notice.isShown)
    }

    // MARK: Guide

    /// Each step moves on with what it teaches, not with anything else; done after the last.
    @Test func guideAdvancesOnTheTaughtAction() {
        var guide = GuideFlow(dropperWorks: true, fingerWorks: true)
        #expect(guide.steps == [.drop, .stir, .ink, .slowMotion, .done])
        #expect(guide.count == 4 && guide.number == 1 && guide.tool == .dropper)
        guide.gestureEnded(tool: .finger)
        guide.inkChanged()
        guide.slowMotionChanged(isOn: true)
        #expect(guide.step == .drop)
        guide.gestureEnded(tool: .dropper)
        #expect(guide.step == .stir && guide.number == 2 && guide.tool == .finger)
        guide.gestureEnded(tool: .dropper)
        #expect(guide.step == .stir)
        guide.gestureEnded(tool: .finger)
        #expect(guide.step == .ink && guide.tool == .dropper)
        guide.gestureEnded(tool: .dropper)
        #expect(guide.step == .ink)
        guide.inkChanged()
        #expect(guide.step == .slowMotion && guide.number == 4)
        guide.slowMotionChanged(isOn: false)
        #expect(guide.step == .slowMotion)
        guide.slowMotionChanged(isOn: true)
        #expect(guide.step == .done && !guide.isFinished)
        guide.finish()
        #expect(guide.isFinished)
    }

    /// Where the Finger does nothing (paint) there is no stir step; where the Dropper does
    /// nothing, any stroke drops.
    @Test func guideFitsTheMaterial() {
        var guide = GuideFlow(dropperWorks: false, fingerWorks: false)
        #expect(guide.steps == [.drop, .ink, .slowMotion, .done] && guide.count == 3 && guide.tool == nil)
        guide.gestureEnded(tool: .brush(.round))
        #expect(guide.step == .ink)
        let spec = SettingsSpecs.guide(guide, skip: {}, start: {})
        guard case let .step(text, _, icon, number, count, _) = spec.kind else { Issue.record("Not a step"); return }
        #expect(text == "Pick another ink" && icon == .arrowDown && number == 2 && count == 3 && spec.place == .overDock)
    }

    /// Skipping or finishing is remembered: the guide does not come back on later canvases.
    @Test func guideCompletionIsRemembered() {
        let defaults = defaults()
        let store = SettingsStore(defaults: defaults)
        #expect(!store.settings.guideDone)
        var settings = store.settings
        settings.guideDone = true
        store.settings = settings
        #expect(SettingsStore(defaults: defaults).settings.guideDone)
    }

    /// The boards' words for each step.
    @Test func guideWords() {
        var guide = GuideFlow(dropperWorks: true, fingerWorks: true)
        var words: [String] = []
        let actions: [(inout GuideFlow) -> Void] = [
            { $0.gestureEnded(tool: .dropper) }, { $0.gestureEnded(tool: .finger) }, { $0.inkChanged() },
            { $0.slowMotionChanged(isOn: true) }, { _ in },
        ]
        for action in actions {
            switch SettingsSpecs.guide(guide, skip: {}, start: {}).kind {
            case let .step(text, key, _, _, _, _): words.append([key, text].compactMap { $0 }.joined(separator: " "))
            case .done: words.append("done")
            }
            action(&guide)
        }
        #expect(words == ["Hold to drop ink", "Touch the water to stir", "Pick another ink", "Space Press for slow motion", "done"])
    }

    // MARK: Full screen

    /// The bars come back near an edge; the canvas fills the screen.
    @Test func fullScreenReveal() {
        let window = CGSize(width: 1728, height: 1117)
        #expect(FullScreenReveal.reveal(pointer: CGPoint(x: 800, y: 500), window: window) == .rest)
        #expect(FullScreenReveal.reveal(pointer: CGPoint(x: 800, y: 20), window: window) == .top)
        #expect(FullScreenReveal.reveal(pointer: CGPoint(x: 800, y: 1100), window: window) == .bottom)
        #expect(FullScreenReveal.reveal(pointer: nil, window: window) == .rest)
        let rect = StudioGeometry.immersiveRect(window: window, canvasPixels: CGSize(width: 3840, height: 2160))
        #expect(abs(rect.width - window.width) < 0.001)
        #expect(abs(rect.midY - window.height / 2) < 0.001)
    }
}
