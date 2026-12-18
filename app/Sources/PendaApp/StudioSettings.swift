import AppKit
import PendaEngine
import PendaStudio
import PendaUI

/// Settings, About, the slow-Mac notice, the first-run guide and full screen (step 4.9).
extension StudioModel {
    // MARK: Settings

    /// Settings changed in the dialog: kept, and put to work.
    func changeSettings(_ change: (inout AppSettings) -> Void) {
        var next = appSettings
        change(&next)
        guard next != appSettings else { return }
        let previous = appSettings
        appSettings = next
        settingsStore.settings = next
        if next.quality != previous.quality { renderer?.lockQuality(next.quality.lockedTier) }
        // Step HM2: off, both hands paint with the primary and the sheet edits it.
        if next.twoHandColours != previous.twoHandColours {
            applySecondaryColour()
            colourVersion += 1
        }
        if next.exportColour != previous.exportColour { next.applyExportDefaults(to: exportStore) }
        if next.cameraID != previous.cameraID || next.activeArea != previous.activeArea
            || next.pinchSensitivity != previous.pinchSensitivity {
            handsSettingsChanged(from: previous)
        }
    }

    func openSettings(tab: SettingsTab = .general) {
        isAboutOpen = false
        settingsTab = tab
    }

    func closeSettings() {
        settingsTab = nil
    }

    /// Settings' Export folder: every format exports there until another folder is chosen in Export.
    func chooseSettingsExportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where exports go."
        panel.directoryURL = exportStore.exportFolder
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.exportStore.setExportFolder(url)
                self.exportFolderVersion += 1
            }
        }
    }

    func settingsSpec(systemReducesMotion: Bool) -> SettingsSpec? {
        guard let tab = settingsTab else { return nil }
        _ = exportFolderVersion
        let actions = SettingsSpecs.Actions(change: { [weak self] change in self?.changeSettings(change) },
                                            replayGuide: { [weak self] in self?.replayGuide() },
                                            chooseExportFolder: { [weak self] in self?.chooseSettingsExportFolder() })
        let rows = SettingsSpecs.rows(tab, settings: appSettings, tier: qualityTier,
                                      exportFolder: ExportStore.displayName(exportStore.exportFolder),
                                      systemReducesMotion: systemReducesMotion,
                                      cameras: tab == .hands ? HandCamera.cameras : [], actions: actions)
        return SettingsSpec(tab: tab, rows: rows, selectTab: { [weak self] in self?.settingsTab = $0 },
                            close: { [weak self] in self?.closeSettings() })
    }

    // MARK: About

    var aboutSpec: AboutSpec? {
        guard isAboutOpen else { return nil }
        let info = Bundle.main.infoDictionary
        let version = AboutSpec.version(short: info?["CFBundleShortVersionString"] as? String,
                                        build: info?["CFBundleVersion"] as? String)
        var links: [(title: String, open: @MainActor () -> Void)] = []
        if let site = URL(string: "https://penda.pro") {
            links.append(("penda.pro", { NSWorkspace.shared.open(site) }))
        }
        if let licence = PendaFont.licenceURL {
            links.append(("Font licence", { NSWorkspace.shared.open(licence) }))
        }
        return AboutSpec(version: version, lines: SettingsSpecs.aboutLines, links: links,
                         close: { [weak self] in self?.isAboutOpen = false })
    }

    // MARK: Quality and the slow-Mac notice

    /// The engine changed tier (auto, or a lock taking effect between gestures).
    /// Step QL1: once a second, the renderer's render scale; the overlay and recorded hand
    /// sessions show it with the tier.
    func qualityStatsChanged() {
        guard let renderer else { return }
        let scale = (renderer.liveRenderScale * 1000).rounded() / 1000
        if scale != renderScale { renderScale = scale }
        feedRecordingQuality()
    }

    /// Step QL1: recorded hand frames carry the tier and the scale when they change.
    func feedRecordingQuality() {
        // Only while hands are on: the camera is never made for this.
        guard camera.isOn else { return }
        let quality = HandSession.Quality(tier: qualityTier, scale: renderScale)
        handCamera.update { $0.quality = quality }
    }

    func qualityChanged(to tier: QualityTier) {
        let previous = qualityTier
        qualityTier = tier
        feedRecordingQuality()
        slowMac.tierChanged(from: previous, to: tier, isAuto: renderer?.isAutoQuality ?? true, gestureActive: isGestureActive)
        noticeMayHaveShown()
    }

    func gestureBegan() {
        isGestureActive = true
    }

    /// A gesture on the canvas ended: autosave waits from here; a waiting notice shows; the guide
    /// moves on if this was what it taught.
    func gestureEnded() {
        isGestureActive = false
        // The colour went into a mark: it is a recent one now (step C6).
        colourUsedInMark()
        scheduleAutosave()
        slowMac.gestureEnded()
        noticeMayHaveShown()
        if var flow = guide {
            flow.gestureEnded(tool: tool)
            setGuide(flow)
        }
    }

    /// Hides the notice after a while.
    private func noticeMayHaveShown() {
        guard slowMac.isShown, slowMacTimer == nil else { return }
        slowMacTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(SlowMacNotice.duration))
            guard !Task.isCancelled else { return }
            self?.slowMac.dismiss()
            self?.slowMacTimer = nil
        }
    }

    var noticeSpec: NoticeSpec? {
        guard slowMac.isShown else { return nil }
        return NoticeSpec(icon: .quality, text: "Quality lowered to keep it smooth",
                          action: .init("Settings") { [weak self] in
                              self?.slowMac.dismiss()
                              self?.openSettings(tab: .general)
                          })
    }

    // MARK: Guide

    /// Help > Show guide and Settings' Replay guide: now on the canvas, or on the next new one.
    func replayGuide() {
        closeSettings()
        changeSettings { $0.guideDone = false }
        if flow.screen == .studio { startGuide() }
    }

    func startGuide() {
        setGuide(GuideFlow(dropperWorks: Tool.dropper.works(on: material), fingerWorks: Tool.finger.works(on: material)))
    }

    /// Puts the guide's step in place, with the tool it starts with.
    func setGuide(_ next: GuideFlow?) {
        let previous = guide?.step
        guide = next
        guard let next, !next.isFinished else {
            guide = nil
            return
        }
        if next.step != previous, let tool = next.tool, tool.works(on: material) { select(tool) }
    }

    /// Skip, or Start creating: the guide is done and stays done.
    func finishGuide() {
        guide = nil
        changeSettings { $0.guideDone = true }
    }

    /// The studio's guide pill: the first-run guide, else the hands guide (step 4.10).
    var studioGuideSpec: GuideSpec? {
        guideSpec ?? handsGuideSpec
    }

    var guideSpec: GuideSpec? {
        guard let guide else { return nil }
        return SettingsSpecs.guide(guide, skip: { [weak self] in self?.finishGuide() },
                                   start: { [weak self] in self?.finishGuide() })
    }

    // MARK: Full screen

    /// The pointer moved in the window (points from the top left), or left it.
    func pointerMoved(_ point: CGPoint?) {
        guard isFullScreen, let window = canvasGeometry?.window else { return }
        let reveal = FullScreenReveal.reveal(pointer: point, window: window, dock: appSettings.dockPosition)
        if reveal != fullScreenReveal { fullScreenReveal = reveal }
    }

    /// The studio's full-screen state: nil in a window or when Settings keeps the bars.
    var fullScreenState: FullScreenReveal? {
        isFullScreen && appSettings.hideBarsInFullScreen ? fullScreenReveal : nil
    }
}
