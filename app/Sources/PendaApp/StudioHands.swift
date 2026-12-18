import AppKit
import PendaEngine
import PendaStudio
import PendaUI
import SwiftUI

/// Hands (step 4.10): the camera's states and dialogs, the hands chip, the markers on the
/// canvas, HandNotSeen and the hands guide. The camera runs only while the Studio shows.
extension StudioModel {
    // MARK: On and off

    /// The hands chip, View > Hands and the H key.
    func toggleHands() {
        if camera.isOn {
            useMouse()
        } else {
            handsWanted = true
            handsOn()
        }
    }

    /// Every board's mouse button, and hands turned off: the camera stops.
    func useMouse() {
        handsWanted = false
        perform(camera.turnOff())
        resetHands()
    }

    /// The Studio showed: hands come on if they were on (or Settings turns them on at launch).
    func studioAppeared() {
        if handsWanted, !camera.isOn { handsOn() }
    }

    /// The Studio went away: the camera stops; hands come back with the next canvas.
    func studioDisappeared() {
        guard camera.isOn else { return }
        perform(camera.turnOff())
        resetHands()
    }

    private func handsOn() {
        perform(camera.turnOn(authorization: HandCamera.authorization, hasCamera: HandCamera.hasCamera))
    }

    /// Camera: Use my hands. macOS asks next.
    func useHands() {
        perform(camera.useHands())
    }

    /// NoCamera's Check again and CameraLost's Try again.
    func retryCamera() {
        perform(camera.retry(authorization: HandCamera.authorization, hasCamera: HandCamera.hasCamera))
    }

    /// Penda came back to the front: permission may have been turned on in System Settings.
    func appBecameActive() {
        perform(camera.becameActive(authorization: HandCamera.authorization, hasCamera: HandCamera.hasCamera))
    }

    private func perform(_ effect: CameraFlow.Effect) {
        switch effect {
        case .none:
            break
        case .requestAccess:
            HandCamera.requestAccess { [weak self] granted in
                guard let self else { return }
                self.perform(self.camera.accessAnswered(granted: granted, hasCamera: HandCamera.hasCamera))
            }
        case .startCamera:
            let camera = handCamera
            feedCamera()
            camera.onStarted = { [weak self] in self?.cameraStarted() }
            camera.onLost = { [weak self] in
                guard let self else { return }
                self.perform(self.camera.cameraLost())
                self.resetHands()
                self.endHandSession()
            }
            camera.onFrame = { [weak self] snapshot in self?.handFrame(snapshot) }
            // Step HC1: the chrome's frames go to the camera's queue as they move.
            handTargets.onChromeChange = { [weak self, weak camera] layout in
                let chrome = Self.chrome(layout)
                camera?.update { $0.chrome = chrome }
                self?.feedRecordingLayout()
            }
            let chrome = Self.chrome(handTargets.layout)
            camera.update { $0.chrome = chrome }
            camera.start(cameraID: appSettings.cameraID)
            // Step HR2: a hand session, when the sessions folder exists.
            startHandSession()
        case .stopCamera:
            handCamera.stop()
            endHandSession()
        case .openPrivacySettings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func cameraStarted() {
        camera.started()
        handPresence.reset()
    }

    private func resetHands() {
        handStates = [:]
        bothHandsTracked = false
        updateColourReservation()
        handPointers.pointers = []
        handPointers.quickMenus = []
        handPointers.badge = nil
        quickMenuItems = [:]
        handTargets.show(focused: [:], pressed: [])
        handPresence.reset()
        isHandMissing = false
        handsGuide = nil
    }

    /// What the camera's queue needs from here: the tool, the canvas, the tracking settings and
    /// the engine's contact queue.
    func feedCamera() {
        let tool = tool
        let canvas = renderer?.canvas ?? GridSize(width: canvasSize.width, height: canvasSize.height)
        let settings = appSettings.handTracking
        let contacts = renderer?.contacts
        let homes = appSettings.homes
        handCamera.update { inputs in
            inputs.tool = tool
            inputs.canvas = canvas
            inputs.settings = settings
            inputs.contacts = contacts
            inputs.savedHomes = homes
        }
    }

    /// Settings > Hands changed: the camera, active area or pinch take effect now.
    func handsSettingsChanged(from previous: AppSettings) {
        guard camera.isOn else { return }
        feedCamera()
        if previous.cameraID != appSettings.cameraID, camera.state == .running || camera.state == .starting {
            handCamera.start(cameraID: appSettings.cameraID)
        }
    }

    // MARK: Frames

    private func handFrame(_ snapshot: HandCamera.Snapshot) {
        guard camera.state == .running else { return }
        // Step KB1: a pinch on the canvas closed the floating sheet; the camera hears what floats.
        if snapshot.closeFloating { closeFloating() }
        let floating = floatingUI.isOpen
        handCamera.update { if $0.floatingOpen != floating { $0.floatingOpen = floating } }
        // Step HM2: each hand's marker glows, and its focus is stroked, in its paint colour.
        var snapshot = snapshot
        snapshot.pointers = snapshot.pointers.map { pointer in
            var pointer = pointer
            pointer.colour = Hand(rawValue: pointer.id).map { handColour(snapshot.roles[$0] ?? .primary) }
            return pointer
        }
        let colours = Dictionary(uniqueKeysWithValues: snapshot.pointers.compactMap { pointer in pointer.colour.map { (pointer.id, $0) } })
        if handTargets.handColours != colours { handTargets.handColours = colours }
        handRoles = snapshot.roles
        if appSettings.handsDebug, handDebugLines != snapshot.debug { handDebugLines = snapshot.debug }
        // Step FX1: while two hands are tracked, both colours hold live slots.
        if bothHandsTracked != (snapshot.roles.count == 2) {
            bothHandsTracked = snapshot.roles.count == 2
            updateColourReservation()
        }
        if handStates != snapshot.states { handStates = snapshot.states }
        // Step HD1: the distance gauge and pill; a home learned this session is saved.
        if handDistances != snapshot.distances { handDistances = snapshot.distances }
        if handDistancePills != snapshot.distancePills { handDistancePills = snapshot.distancePills }
        let saved = appSettings.homes
        if snapshot.learnedHomes.contains(where: { saved[$0.key] != $0.value }) {
            changeSettings { settings in
                for (hand, home) in snapshot.learnedHomes { settings.homes[hand] = home }
            }
        }
        // Steps HC1 and HC2: focus and press show on the targets. A change of focus moves the
        // highlight (and morphs the marker into it or back) with the focus spring.
        // HS3: a lean toward a dwelling target moves with the same spring.
        if snapshot.focused != handTargets.focused || snapshot.leans != handTargets.leans {
            withAnimation(HandTargetRegistry.focusMotion) {
                handPointers.pointers = snapshot.pointers
                handTargets.show(focused: snapshot.focused, pressed: snapshot.pressed, leans: snapshot.leans)
            }
        } else {
            if handPointers.pointers != snapshot.pointers { handPointers.pointers = snapshot.pointers }
            handTargets.show(focused: snapshot.focused, pressed: snapshot.pressed, leans: snapshot.leans)
        }
        // What the hands did, with the controls' own closures.
        for event in snapshot.events {
            switch event {
            case let .tap(id): handTargets.tap(id)
            case let .dragBegan(id): handTargets.dragBegan(id)
            case let .slider(id, offset): handTargets.slider(id, offset: offset)
            case let .area(id, point): handTargets.area(id, point: point)
            case let .scroll(id, delta): handTargets.scroll(id, by: delta)
            case let .dragEnded(id, velocity): handTargets.dragEnded(id, velocity: velocity)
            case let .closeMenu(id): handTargets.closeMenu(id)
            }
        }
        middleFinger(snapshot)
        handPresence.frame(at: snapshot.time, hands: snapshot.handCount)
        let missing = handPresence.isMissing(at: snapshot.time)
        if missing != isHandMissing { isHandMissing = missing }
        hands(gestures: snapshot.outputs, pointers: snapshot.pointers)
        if handsGuide == nil, !appSettings.handsGuideDone, guide == nil {
            handsGuide = HandsGuideFlow(dropperWorks: Tool.dropper.works(on: material), fingerWorks: Tool.finger.works(on: material))
        }
        if var flow = handsGuide {
            let step = flow.step
            flow.frame(snapshot.outputs)
            if flow.isFinished {
                finishHandsGuide()
            } else {
                handsGuide = flow
                if flow.step != step, let tool = flow.tool, tool.works(on: material) { select(tool) }
            }
        }
        feedCamera()
    }

    /// A pinch on the canvas is a gesture like a stroke: autosave, the slow-Mac notice and the
    /// first-run guide follow it.
    private func hands(gestures outputs: [HandOutput], pointers: [HandPointers.Pointer]) {
        let touching = pointers.contains { $0.isPinching }
        if touching, !isGestureActive {
            gestureBegan()
        } else if !touching, isGestureActive, outputs.contains(where: { $0.event == .up }) {
            gestureEnded()
        }
    }

    /// The registry's chrome as the camera's queue needs it.
    nonisolated static func chrome(_ layout: HandTargetRegistry.HandChromeLayout) -> HandChrome {
        HandChrome(canvas: layout.canvas, handArea: layout.handArea, regions: layout.regions,
                   targets: layout.targets.map { HandChrome.Target(id: $0.id, kind: $0.kind, frame: $0.frame) },
                   menus: layout.menus.map { HandChrome.Menu(id: $0.id, frame: $0.frame, items: $0.items) },
                   view: layout.view)
    }

    // MARK: Middle finger (step HM1)

    /// The tool in hand as a dock tool, into the history when the dock has it.
    func recordToolUse() {
        let entry = ToolHistory.dockEntry(tool)
        guard ToolCatalog.dock(for: material).contains(where: { $0.id == entry.rawValue }) else { return }
        toolHistory.use(entry.rawValue)
    }

    /// The middle pinches: a tap swaps tools, a hold opens the quick menu, a release on an item
    /// runs it; the open menus follow the fingertips.
    private func middleFinger(_ snapshot: HandCamera.Snapshot) {
        for event in snapshot.gestures {
            switch event {
            case let .swapTools(hand):
                swapTools(hand)
            case let .menuOpened(hand, _):
                quickMenuItems[hand] = QuickMenuItem.items(recents: colourStore.shelf(for: materialID).recents,
                                                           palette: paletteColours, material: material)
            case let .menuPicked(hand, index):
                if let items = quickMenuItems[hand], items.indices.contains(index), items[index].isEnabled { run(items[index], hand: hand) }
                quickMenuItems[hand] = nil
            case let .menuCancelled(hand):
                quickMenuItems[hand] = nil
            }
        }
        let menus = Hand.allCases.compactMap { hand -> HandQuickMenu? in
            guard let state = snapshot.quickMenus[hand], let items = quickMenuItems[hand] else { return nil }
            return HandQuickMenu(id: hand.rawValue, centre: state.centre, items: items.map(face), selected: state.selected,
                                 colour: handColour(snapshot.roles[hand] ?? .primary))
        }
        if menus != handPointers.quickMenus { handPointers.quickMenus = menus }
    }

    /// The palette's colours: the material's inks, in slot order.
    private var paletteColours: [UInt32] {
        pigments.compactMap { PigmentLibrary.pigment($0, for: materialID)?.ink.colorHex }
    }

    /// A middle tap: the other of the last two dock tools, chosen as the dock chooses it, with
    /// its badge by the hand; nothing with no history.
    private func swapTools(_ hand: Hand) {
        guard let id = toolHistory.swapTarget, let entry = ToolCatalog.Entry(rawValue: id), entry.works(on: material) else { return }
        update { ToolCatalog.choose(entry, in: &$0) }
        let item = entry.item(on: material)
        handPointers.badge = HandBadge(hand: hand.rawValue, icon: item.icon, name: item.name,
                                       serial: (handPointers.badge?.serial ?? 0) + 1)
    }

    /// A quick menu item: what its own control does.
    private func run(_ item: QuickMenuItem, hand: Hand) {
        switch item.kind {
        case .undo: undo()
        case .redo: redo()
        // Step HM2: a colour item sets the colour of the hand that opened the menu.
        case .colour: pickQuickMenuColour(item, role: handRoles[hand] ?? .primary)
        case let .tool(id): choose(id)
        }
    }

    private func face(_ item: QuickMenuItem) -> HandQuickMenu.Item {
        let face: HandQuickMenu.Item.Face = switch item.kind {
        case .undo: .icon(.undo)
        case .redo: .icon(.redo)
        case let .colour(hex): .swatch(hex)
        case let .tool(id): .icon(ToolCatalog.Entry(rawValue: id)?.item(on: material).icon ?? .brush)
        }
        return HandQuickMenu.Item(face: face, label: item.label, isEnabled: item.isEnabled)
    }

    func finishHandsGuide() {
        handsGuide = nil
        changeSettings { $0.handsGuideDone = true }
    }

    // MARK: Studio state

    var handsChip: HandsChipSpec {
        HandsSpecs.chip(camera.state, left: handStates[.left], right: handStates[.right], leftHanded: appSettings.leftHanded,
                        distances: handDistances,
                        colours: Dictionary(uniqueKeysWithValues: handRoles.map { ($0.key, handColour($0.value)) }))
    }

    var handsOverlay: HandsOverlaySpec {
        let actions = HandsSpecs.Actions(useHands: { [weak self] in self?.useHands() },
                                         useMouse: { [weak self] in self?.useMouse() },
                                         openSettings: { [weak self] in
                                             guard let self else { return }
                                             self.perform(self.camera.openSettings())
                                         },
                                         retry: { [weak self] in self?.retryCamera() })
        let running = camera.state == .running
        return HandsOverlaySpec(dialog: HandsSpecs.dialog(camera.state, actions: actions),
                                lost: HandsSpecs.lost(camera.state, actions: actions),
                                hint: running && isHandMissing && handsGuide == nil
                                    ? SettingsSpecs.handNotSeen(leftHanded: appSettings.leftHanded) : nil,
                                showTarget: running && handsGuide?.step == .show,
                                pointers: running ? handPointers : nil, targets: handTargets,
                                debug: running && appSettings.handsDebug ? handDebugLines : nil,
                                distance: running ? HandsSpecs.distancePill(handDistancePills, leftHanded: appSettings.leftHanded) : nil)
    }

    /// The first-run guide's pill, else the hands guide's.
    var handsGuideSpec: GuideSpec? {
        guard let handsGuide else { return nil }
        return SettingsSpecs.handsGuide(handsGuide, skip: { [weak self] in self?.finishHandsGuide() })
    }

    /// Show performance's hands line.
    var handsTiming: HandCamera.Timing? {
        camera.state == .running ? handCamera.timing : nil
    }
}
