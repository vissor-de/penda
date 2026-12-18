import CoreGraphics
import Foundation
import PendaEngine
import PendaStudio
import PendaUI
import QuartzCore
import simd
import Testing

private typealias T = PendaTokens

/// Step 4.10: the hand-tracking pipeline fed recorded-style fixtures (no camera), the camera's
/// state machine with mocked permission and devices, the hands guide and Settings > Hands.
@MainActor
@Suite("Hands")
struct HandsTests {
    /// Runs a fixture through a fresh pipeline: every frame's outputs.
    private func run(_ frames: [HandFrame], settings: HandTrackingSettings = HandTrackingSettings()) -> [[HandOutput]] {
        var pipeline = HandPipeline(settings: settings)
        return frames.map { pipeline.process($0) }
    }

    /// Canvas points on the board's 1280 pt canvas.
    private func points(_ share: SIMD2<Double>) -> SIMD2<Double> { share * HandTrackingSettings.pointerScale }

    // MARK: Mapping

    /// Mirrored like a mirror, and the central 85 % of the frame (HS1; MS2 80 %, 70 % before)
    /// covers the whole canvas.
    @Test func mirrorAndActiveBox() {
        let pipeline = HandPipeline()
        // The camera's left is the canvas's right; Vision's top (y 1) is the canvas's top.
        #expect(pipeline.canvasPoint(SIMD2(0.5, 0.5)) == SIMD2(0.5, 0.5))
        let topRight = pipeline.canvasPoint(SIMD2(0.075, 0.925))
        #expect(abs(topRight.x - 1) < 1e-9 && abs(topRight.y) < 1e-9)
        let bottomLeft = pipeline.canvasPoint(SIMD2(0.925, 0.075))
        #expect(abs(bottomLeft.x) < 1e-9 && abs(bottomLeft.y - 1) < 1e-9)
        // A 50 % box: the same hand reaches further.
        let small = HandPipeline(settings: HandTrackingSettings(activeArea: 0.5))
        #expect(abs(small.canvasPoint(SIMD2(0.25, 0.5)).x - 1) < 1e-9)
        // Outside the box: hover only, even pinched; the pointer stays on the canvas's edge.
        var outside = HandPipeline()
        let frames = HandFixtures.sequence(seconds: 0.2) { _ in (SIMD2(0.05, 0.5), 0.05) }
        let outputs = frames.flatMap { outside.process($0) }
        #expect(outputs.allSatisfy { $0.event == .hover && !$0.isInside })
        #expect(outputs.last.map { $0.position.x == 1 } == true)
    }

    // MARK: Filter

    /// Held still with Vision's jitter (±2.7 pt raw on the canvas): under 1 pt RMS after it settles.
    @Test func stillHandJitterUnderOnePoint() {
        let settled = run(HandFixtures.still).dropFirst(30).compactMap(\.first).map { points($0.position) }
        let mean = settled.reduce(SIMD2<Double>.zero, +) / Double(settled.count)
        let rms = (settled.map { (($0 - mean) * ($0 - mean)).sum() }.reduce(0, +) / Double(settled.count)).squareRoot()
        let peak = settled.map { (($0 - mean) * ($0 - mean)).sum().squareRoot() }.max() ?? 0
        print("hands: still jitter \(String(format: "%.2f", rms)) pt RMS, \(String(format: "%.2f", peak)) pt peak")
        #expect(rms < 1)
    }

    /// At a moderate speed (about 550 pt a second) the pointer trails by under 2 frames; fast, too.
    @Test func lagUnderTwoFrames() {
        for (name, frames, speed) in [("moderate", HandFixtures.moderateMove, 0.3), ("fast", HandFixtures.fastMove, 1.0),
                                      ("slow", HandFixtures.slowMove, 0.1)] {
            var pipeline = HandPipeline()
            var lags: [Double] = []
            for (index, frame) in frames.enumerated() {
                guard let output = pipeline.process(frame).first else { continue }
                let raw = pipeline.canvasPoint(frame.poses[0].indexTip)
                // Steady motion inside the canvas, after the filter's speed has settled.
                guard Double(index) / HandFixtures.rate >= 0.3, (0...1).contains(raw.x) else { continue }
                // The canvas share the hand moves in a frame.
                let perFrame = speed / 0.7 / HandFixtures.rate
                lags.append(abs(raw.x - output.position.x) / perFrame)
            }
            let lag = lags.max() ?? .infinity
            print("hands: \(name) lag \(String(format: "%.2f", lag)) frames")
            #expect(!lags.isEmpty)
            #expect(lag < 2, "\(name) lag \(lag) frames")
        }
    }

    // MARK: Pinch

    /// The pinch touches under 0.25 of the palm and lets go over 0.38; each pinch is its own contact.
    @Test func pinchAndRelease() {
        let all = run(HandFixtures.pinchAndRelease).flatMap { $0 }
        let downs = zip(all, all.dropFirst()).filter { $0.event != .touch && $1.event == .touch }
        let ups = all.filter { $0.event == .up }
        #expect(downs.count == 1 && ups.count == 1)
        // Twice through: a new contact for the second pinch.
        let twice = HandFixtures.pinchAndRelease + HandFixtures.pinchAndRelease.map { HandFrame(time: $0.time + 2, poses: $0.poses) }
        let touches = run(twice).flatMap { $0 }.filter { $0.event == .touch }
        #expect(Set(touches.map(\.contactID)).count == 2)
    }

    /// A pinch wandering across the threshold: one touch down, no up until it opens: no flicker.
    @Test func noFlickerAtTheThreshold() {
        let all = run(HandFixtures.jitteryPinch).flatMap { $0 }
        var changes = 0
        for (a, b) in zip(all, all.dropFirst()) where (a.event == .touch) != (b.event == .touch) { changes += 1 }
        #expect(changes == 2) // down once, up once (when it opens)
        #expect(all.filter { $0.event == .up }.count == 1)
        #expect(Set(all.filter { $0.event == .touch }.map(\.contactID)).count == 1)
        // Without the gap between 0.25 and 0.38 the same ratios would flicker.
        let flat = HandTrackingSettings(activeArea: 0.7, pinchSensitivity: 1)
        var naive = 0
        var touching = false
        for frame in HandFixtures.jitteryPinch {
            let now = (frame.poses.first?.pinchRatio ?? 1) < flat.enter
            if now != touching { naive += 1 }
            touching = now
        }
        #expect(naive > 10)
    }

    /// Pressure rises as the fingers close: 0.2 at the pinch, 1 with the fingers together.
    @Test func pressureRisesWithPinchDepth() {
        let ratios = [0.24, 0.2, 0.15, 0.1, 0.05, 0.0]
        let frames = ratios.enumerated().map { index, ratio in
            HandFrame(time: 100 + Double(index) / 60, poses: [HandPose.make(.right, index: SIMD2(0.5, 0.5), pinch: ratio)])
        }
        let pressures = run(frames).compactMap { $0.first?.pressure }
        #expect(pressures.count == ratios.count)
        #expect(zip(pressures, pressures.dropFirst()).allSatisfy { $0 < $1 })
        #expect(abs(pressures[0] - 0.2) < 0.05 && abs((pressures.last ?? 0) - 1) < 1e-6)
        // A higher sensitivity touches on a looser pinch.
        let loose = [HandFrame(time: 100, poses: [HandPose.make(.right, index: SIMD2(0.5, 0.5), pinch: 0.28)])]
        #expect(run(loose).first?.first?.event == .hover)
        #expect(run(loose, settings: HandTrackingSettings(pinchSensitivity: PinchSensitivity.high.scale)).first?.first?.event == .touch)
    }

    // MARK: Losing the hand

    /// A hand Vision stops seeing mid-stroke: its contact ends cleanly within 150 ms, at 60 and
    /// 30 frames a second, and nothing touches after.
    @Test func lostHandEndsWithin150ms() {
        for rate in [60.0, 30.0] {
            let frames = HandFixtures.lostMidStroke(rate: rate)
            var pipeline = HandPipeline()
            var lastSeen: Double?
            var upAt: Double?
            for frame in frames {
                let outputs = pipeline.process(frame)
                if !frame.poses.isEmpty { lastSeen = frame.time }
                if let up = outputs.first(where: { $0.event == .up }) {
                    #expect(upAt == nil)
                    upAt = frame.time
                    #expect(up.pressure == 0)
                }
                if upAt != nil, frame.poses.isEmpty { #expect(outputs.allSatisfy { $0.event != .touch }) }
            }
            guard let lastSeen, let upAt else {
                Issue.record("No touch up at \(rate) fps")
                continue
            }
            print("hands: lost hand ends \(Int(((upAt - lastSeen) * 1000).rounded())) ms after last seen at \(Int(rate)) fps")
            #expect(upAt - lastSeen <= HandTrackingSettings.lostAfter + 1e-9)
            #expect(upAt > lastSeen)
            #expect(pipeline.trackedHands.isEmpty)
        }
    }

    /// Leaving the active box mid-stroke ends the touch at the edge (with its small margin);
    /// beyond it the hand only hovers, and leaving the frame ends it.
    @Test func leavingTheFrameMidStroke() {
        // The fixture's timing is for a 70 % box (the default is 85 % since HS1).
        var pipeline = HandPipeline(settings: HandTrackingSettings(activeArea: 0.7))
        var touchedOutside = false
        var upTime: Double?
        var events: [HandContactEvent] = []
        for frame in HandFixtures.leavesMidStroke {
            for output in pipeline.process(frame) {
                events.append(output.event)
                if output.event == .up, upTime == nil { upTime = frame.time - 100 }
                if output.event == .touch, !output.isInside { touchedOutside = true }
            }
        }
        #expect(!touchedOutside)
        #expect(events.filter { $0 == .up }.count == 1)
        #expect(upTime.map { $0 > 0.5 && $0 < 0.56 } == true)
        #expect(events.last == .hover)
        #expect(events.drop { $0 != .up }.dropFirst().allSatisfy { $0 == .hover })
    }

    // MARK: Two hands

    /// Two hands are two independent contacts: their own ids, sources and positions.
    @Test func twoHandsTwoContacts() {
        var pipeline = HandPipeline()
        var tracker = ContactTracker()
        var contacts: [UInt64: [Contact]] = [:]
        for frame in HandFixtures.twoHands {
            let outputs = pipeline.process(frame)
            #expect(outputs.count == 2)
            let left = outputs.first { $0.hand == .left }, right = outputs.first { $0.hand == .right }
            #expect(left?.event == .touch && right?.event == .hover)
            #expect((left?.position.x ?? 1) < 0.5 && (right?.position.x ?? 0) > 0.5)
            for event in HandContacts.events(outputs, canvas: GridSize(width: 3840, height: 2160), tool: .pen,
                                             at: frame.time, tracker: &tracker) {
                if case let .update(contact) = event { contacts[contact.id, default: []].append(contact) }
            }
        }
        // The hovering hand sends nothing; the pinching one is a touching left-hand contact.
        #expect(contacts.count == 1)
        let left = contacts.values.first ?? []
        #expect(left.allSatisfy { $0.touching && $0.source == .handLeft && $0.tool == .pen })
        // Both pinching: two contacts at once.
        let both = HandFixtures.twoHands.map { frame in
            HandFrame(time: frame.time, poses: frame.poses.map { pose in
                var pinched = pose
                pinched.thumbTip = pose.indexTip + SIMD2(0.004, 0)
                return pinched
            })
        }
        var twoPipeline = HandPipeline()
        var ids = Set<UInt64>()
        var sources = Set<ContactSource>()
        for frame in both {
            for event in HandContacts.events(twoPipeline.process(frame), canvas: GridSize(width: 3840, height: 2160), tool: .dropper,
                                             at: frame.time, tracker: &tracker) {
                if case let .update(contact) = event, contact.touching {
                    ids.insert(contact.id)
                    sources.insert(contact.source)
                }
            }
        }
        #expect(ids.count == 2 && sources == [.handLeft, .handRight])
        // Without Vision's chirality the hands are told apart by side.
        var unnamed = HandPipeline()
        let anonymous = HandFrame(time: 100, poses: both[0].poses.map { pose in
            var copy = pose
            copy.hand = nil
            return copy
        })
        #expect(Set(unnamed.process(anonymous).map(\.hand)) == [.left, .right])
    }

    /// A touch up is a last sample that does not touch, then the end: never a stray line.
    @Test func touchUpEndsCleanly() {
        var tracker = ContactTracker()
        let up = HandOutput(hand: .right, contactID: 9, position: SIMD2(0.5, 0.5), isInside: true, isPinching: false,
                            pressure: 0, event: .up)
        let events = HandContacts.events([up], canvas: GridSize(width: 100, height: 100), tool: .dropper, at: 1, tracker: &tracker)
        guard events.count == 2, case let .update(contact) = events[0], case let .ended(id, _) = events[1] else {
            Issue.record("Expected an update then an end")
            return
        }
        #expect(!contact.touching && contact.pressure == 0 && id == 9)
    }

    /// The pipeline's cost per frame over every fixture (Vision's own cost is the camera's).
    @Test func processingCostPerFrame() {
        let fixtures = [HandFixtures.still, HandFixtures.slowMove, HandFixtures.moderateMove, HandFixtures.fastMove,
                        HandFixtures.pinchAndRelease, HandFixtures.jitteryPinch, HandFixtures.twoHands, HandFixtures.leavesMidStroke]
        var frames = 0
        var tracker = ContactTracker()
        let start = CACurrentMediaTime()
        for _ in 0..<20 {
            for fixture in fixtures {
                var pipeline = HandPipeline()
                for frame in fixture {
                    _ = HandContacts.events(pipeline.process(frame), canvas: GridSize(width: 3840, height: 2160), tool: .dropper,
                                            at: frame.time, tracker: &tracker)
                    frames += 1
                }
            }
        }
        let perFrame = (CACurrentMediaTime() - start) / Double(frames)
        print("hands: pipeline \(String(format: "%.2f", perFrame * 1_000_000)) µs a frame over \(frames) frames")
        #expect(perFrame < 0.001)
    }

    // MARK: Presence

    /// QL1: HandNotSeen shows after 1.5 s with no hand (3 s before) and goes the moment one is seen.
    @Test func handNotSeenAfterOneAndAHalfSeconds() {
        var presence = HandPresence()
        presence.frame(at: 10, hands: 0)
        #expect(!presence.isMissing(at: 11.4))
        presence.frame(at: 11.5, hands: 0)
        #expect(presence.isMissing(at: 11.5))
        presence.frame(at: 11.6, hands: 1)
        #expect(!presence.isMissing(at: 11.6))
        #expect(!presence.isMissing(at: 13.0))
        #expect(presence.isMissing(at: 13.1))
        #expect(HandPresence.notSeenAfter == 1.5)
        #expect(SettingsSpecs.handNotSeen(leftHanded: true) == ("Raise your left hand into view", true))
        #expect(SettingsSpecs.handNotSeen(leftHanded: false).text == "Raise your right hand into view")
    }

    /// QL1: the hand pill sits top centre under the bars (and the dock's row when on top), inside
    /// the window margin, never at the window's middle; a notice moves it one row lower.
    @Test(arguments: [CGSize(width: 1148, height: 906), CGSize(width: 2056, height: 1214)])
    func handPillIsInTheTopSlot(_ window: CGSize) {
        let pill = CGSize(width: 520, height: T.Guide.height)
        let centre = CGPoint(x: window.width / 2, y: window.height / 2)
        for dock in [DockRow.bottom, .topRow, .secondRow] {
            let frame = StudioGeometry.handPillFrame(size: pill, window: window, dock: dock)
            #expect(frame.minY == StudioGeometry.band + StudioGeometry.hudShift(dock), "\(window) \(dock)")
            #expect(abs(frame.midX - centre.x) < 0.5)
            #expect(!frame.contains(centre) && frame.maxY < window.height / 3, "\(window) \(dock): \(frame)")
            #expect(frame.minX >= T.Layout.windowMargin && frame.maxX <= window.width - T.Layout.windowMargin)
            // Under the top bars, and under the dock's row when it is on top.
            #expect(frame.minY >= T.Layout.windowMargin + T.Layout.barHeight + StudioGeometry.hudShift(dock))
            let noticed = StudioGeometry.handPillFrame(size: pill, window: window, dock: dock, notice: true)
            #expect(noticed.minY == frame.minY + T.Layout.barHeight + T.Layout.panelGap)
        }
        // The old place (HandNotSeen's 920 / 2160 of the height) was near the middle.
        #expect((T.Hands.tops["notSeen"] ?? 0) * window.height > window.height / 3)
        // A pill wider than the window stays inside its margin.
        let wide = StudioGeometry.handPillFrame(size: CGSize(width: 5000, height: 52), window: window, dock: .bottom)
        #expect(wide.minX == T.Layout.windowMargin && wide.maxX == window.width - T.Layout.windowMargin)
    }

    /// QL1: one hand pill at a time: the distance pill, then the missing-hand hint.
    @Test func oneHandPillDistanceFirst() {
        let distance = HandDistancePillSpec(text: "Move your hand a little back", mirrored: false, progress: nil)
        let hint = SettingsSpecs.handNotSeen(leftHanded: false)
        #expect(HandsOverlaySpec(hint: hint, distance: distance).pill == .distance(distance))
        #expect(HandsOverlaySpec(hint: hint).pill == .hint(text: "Raise your right hand into view", mirrored: false))
        #expect(HandsOverlaySpec(distance: distance).pill == .distance(distance))
        #expect(HandsOverlaySpec().pill == nil)
    }

    // MARK: Camera states

    /// Every board state, from each permission and device situation (AVFoundation mocked).
    @Test func cameraStateMachine() {
        // Not asked yet, a camera: Penda's own question first (Camera), then macOS.
        var flow = CameraFlow()
        #expect(flow.turnOn(authorization: .notDetermined, hasCamera: true) == .none && flow.state == .asking)
        #expect(flow.useHands() == .requestAccess && flow.state == .requesting)
        #expect(flow.accessAnswered(granted: true, hasCamera: true) == .startCamera && flow.state == .starting)
        flow.started()
        #expect(flow.state == .running)
        // CameraLost mid-session, then Try again.
        #expect(flow.cameraLost() == .stopCamera && flow.state == .lost)
        #expect(flow.retry(authorization: .authorized, hasCamera: false) == .none && flow.state == .noCamera)
        #expect(flow.retry(authorization: .authorized, hasCamera: true) == .startCamera && flow.state == .starting)
        #expect(flow.turnOff() == .stopCamera && flow.state == .off && !flow.isOn)

        // macOS says no: CameraDenied; Open System Settings; on again once allowed.
        var denied = CameraFlow()
        _ = denied.turnOn(authorization: .notDetermined, hasCamera: true)
        _ = denied.useHands()
        #expect(denied.accessAnswered(granted: false, hasCamera: true) == .none && denied.state == .denied)
        #expect(denied.openSettings() == .openPrivacySettings && denied.state == .denied)
        #expect(denied.becameActive(authorization: .denied, hasCamera: true) == .none && denied.state == .denied)
        #expect(denied.becameActive(authorization: .authorized, hasCamera: true) == .startCamera && denied.state == .starting)

        // Denied or restricted before: straight to CameraDenied.
        for authorization in [CameraAuthorization.denied, .restricted] {
            var flow = CameraFlow()
            #expect(flow.turnOn(authorization: authorization, hasCamera: true) == .none && flow.state == .denied)
            #expect(flow.turnOff() == .none && flow.state == .off)
        }
        // No camera: NoCamera, whatever the permission; Check again finds one plugged in.
        for authorization in [CameraAuthorization.notDetermined, .authorized] {
            var flow = CameraFlow()
            #expect(flow.turnOn(authorization: authorization, hasCamera: false) == .none && flow.state == .noCamera)
        }
        var plugged = CameraFlow()
        _ = plugged.turnOn(authorization: .authorized, hasCamera: false)
        #expect(plugged.retry(authorization: .authorized, hasCamera: true) == .startCamera)
        var pluggedAsk = CameraFlow()
        _ = pluggedAsk.turnOn(authorization: .notDetermined, hasCamera: false)
        #expect(pluggedAsk.retry(authorization: .notDetermined, hasCamera: true) == .none && pluggedAsk.state == .asking)
        // Allowed and a camera: straight on, no dialog.
        var ready = CameraFlow()
        #expect(ready.turnOn(authorization: .authorized, hasCamera: true) == .startCamera && ready.state == .starting)
        // The camera failing to start is CameraLost too.
        #expect(ready.cameraLost() == .stopCamera && ready.state == .lost)
        // The asking board's mouse button: hands off, the camera never opened.
        var mouse = CameraFlow()
        _ = mouse.turnOn(authorization: .notDetermined, hasCamera: true)
        #expect(mouse.turnOff() == .none && mouse.state == .off)
        // Actions out of place do nothing.
        var idle = CameraFlow()
        #expect(idle.useHands() == .none && idle.openSettings() == .none && idle.cameraLost() == .none
            && idle.accessAnswered(granted: true, hasCamera: true) == .none && idle.state == .off)
    }

    /// Each state's board: its words and buttons, and what the buttons do.
    @Test func cameraBoards() {
        final class Box { var log: [String] = [] }
        let box = Box()
        let actions = HandsSpecs.Actions(useHands: { box.log.append("hands") }, useMouse: { box.log.append("mouse") },
                                         openSettings: { box.log.append("settings") }, retry: { box.log.append("retry") })
        let asking = HandsSpecs.dialog(.asking, actions: actions)
        #expect(asking?.title == "Create with your hands" && asking?.art == .hands)
        #expect(asking?.message == "Penda uses the camera only to see your hands. Nothing leaves this Mac.")
        #expect(asking?.secondary.title == "Mouse and trackpad only" && asking?.primary.title == "Use my hands")
        let denied = HandsSpecs.dialog(.denied, actions: actions)
        #expect(denied?.title == "Camera access is off" && denied?.primary.title == "Open System Settings")
        #expect(denied?.secondary.title == "Use mouse and trackpad" && denied?.art == .cameraOff)
        let none = HandsSpecs.dialog(.noCamera, actions: actions)
        #expect(none?.title == "No camera found" && none?.secondary.title == "Check again" && none?.primary.title == "Continue with mouse")
        let lost = HandsSpecs.lost(.lost, actions: actions)
        #expect(lost?.text == "Camera not available" && lost?.action.title == "Try again" && lost?.primary?.title == "Use mouse")
        for state in [CameraState.off, .requesting, .starting, .running, .lost] { #expect(HandsSpecs.dialog(state, actions: actions) == nil) }
        #expect(HandsSpecs.lost(.running, actions: actions) == nil)
        asking?.primary.run()
        asking?.secondary.run()
        denied?.primary.run()
        none?.secondary.run()
        lost?.action.run()
        lost?.primary?.run()
        #expect(box.log == ["hands", "mouse", "settings", "retry", "retry", "mouse"])
    }

    /// The hands chip: off, not seen, seen, pinching; Left-handed puts the left hand by the corner.
    @Test func handsChip() {
        #expect(HandsSpecs.chip(.off, left: .seen, right: .seen, leftHanded: false) == HandsChipSpec(left: .off, right: .off))
        #expect(HandsSpecs.chip(.lost, left: nil, right: nil, leftHanded: false) == HandsChipSpec(left: .notSeen, right: .notSeen))
        let running = HandsSpecs.chip(.running, left: .pinching, right: nil, leftHanded: false)
        #expect(running.left == .pinching && running.right == .notSeen)
        #expect(running.order.map(\.hand) == ["Left hand", "Right hand"])
        #expect(HandsSpecs.chip(.running, left: nil, right: nil, leftHanded: true).order.map(\.hand) == ["Right hand", "Left hand"])
    }

    // MARK: Hands guide

    /// Each step advances on what it teaches: a hand seen, a pinch, a stroke with a new pinch.
    @Test func handsGuideAdvancesOnTheRealAction() {
        var flow = HandsGuideFlow(dropperWorks: true, fingerWorks: true)
        #expect(flow.step == .show && flow.tool == nil)
        let hover = HandOutput(hand: .right, contactID: 1, position: SIMD2(0.5, 0.5), isInside: true, isPinching: false,
                               pressure: 0, event: .hover)
        flow.frame([])
        #expect(flow.step == .show)
        flow.frame([hover])
        #expect(flow.step == .pinch && flow.tool == .dropper)
        flow.frame([hover])
        #expect(flow.step == .pinch)
        var touch = hover
        touch.event = .touch
        flow.frame([touch])
        #expect(flow.step == .stroke && flow.tool == .finger)
        // The pinch that finished step 2, moved and let go, does not count.
        for x in stride(from: 0.5, through: 0.8, by: 0.05) {
            var moved = touch
            moved.position.x = x
            flow.frame([moved])
        }
        var up = touch
        up.event = .up
        flow.frame([up])
        #expect(!flow.isFinished)
        // A short new pinch is not a stroke; a long one is.
        func stroke(id: UInt64, length: Double) {
            for x in stride(from: 0.2, through: 0.2 + length, by: 0.01) {
                flow.frame([HandOutput(hand: .right, contactID: id, position: SIMD2(x, 0.5), isInside: true, isPinching: true,
                                       pressure: 0.5, event: .touch)])
            }
            flow.frame([HandOutput(hand: .right, contactID: id, position: SIMD2(0.2 + length, 0.5), isInside: true,
                                   isPinching: false, pressure: 0, event: .up)])
        }
        stroke(id: 2, length: 0.04)
        #expect(!flow.isFinished)
        stroke(id: 3, length: 0.2)
        #expect(flow.isFinished)
        // Skip at any step.
        var skipped = HandsGuideFlow(dropperWorks: true, fingerWorks: true)
        skipped.skip()
        #expect(skipped.isFinished)
    }

    /// The boards' words; where a tool does nothing on the material, the words follow.
    @Test func handsGuideWords() {
        func text(_ flow: HandsGuideFlow) -> String? {
            guard case let .step(text, _, _, _, _, _) = SettingsSpecs.handsGuide(flow, skip: {}).kind else { return nil }
            return text
        }
        var flow = HandsGuideFlow(dropperWorks: true, fingerWorks: true)
        #expect(text(flow) == "Show your hand to the camera")
        let spec = SettingsSpecs.handsGuide(flow, skip: {})
        if case let .step(_, _, icon, number, count, _) = spec.kind { #expect(icon == .hand && number == 1 && count == 3) }
        // RP1: the first pill's second line; later pills have none.
        #expect(spec.note == "Hand control is experimental")
        flow.frame([HandOutput(hand: .left, contactID: 1, position: .zero, isInside: true, isPinching: false, pressure: 0, event: .hover)])
        #expect(text(flow) == "Pinch to drop ink")
        #expect(SettingsSpecs.handsGuide(flow, skip: {}).note == nil)
        flow.frame([HandOutput(hand: .left, contactID: 1, position: .zero, isInside: true, isPinching: true, pressure: 1, event: .touch)])
        #expect(text(flow) == "Pinch and move to stir the water")
        var paper = HandsGuideFlow(dropperWorks: false, fingerWorks: false)
        paper.frame([HandOutput(hand: .left, contactID: 1, position: .zero, isInside: true, isPinching: false, pressure: 0, event: .hover)])
        #expect(text(paper) == "Pinch to paint" && paper.tool == nil)
    }

    // MARK: Settings

    /// Settings > Hands persists, and its values reach the pipeline.
    @Test func handsSettings() {
        let name = "penda.tests.hands.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults)
        var settings = store.settings
        #expect(!settings.handsAtLaunch && !settings.leftHanded && settings.cameraID.isEmpty && settings.activeArea == 0.85
            && settings.pinchSensitivity == .medium && !settings.handsGuideDone)
        settings.handsAtLaunch = true
        settings.leftHanded = true
        settings.cameraID = "desk"
        settings.activeArea = 0.5
        settings.pinchSensitivity = .high
        settings.handsGuideDone = true
        store.settings = settings
        #expect(SettingsStore(defaults: defaults).settings == settings)
        #expect(settings.handTracking == HandTrackingSettings(activeArea: 0.5, pinchSensitivity: 1.25))
        #expect(abs(settings.handTracking.enter - 0.3125) < 1e-9 && abs(settings.handTracking.leave - 0.475) < 1e-9)
        // No camera: the menu says so, and is still wired.
        let rows = SettingsSpecs.rows(.hands, settings: AppSettings(), tier: .high, exportFolder: "", systemReducesMotion: false,
                                      actions: SettingsSpecs.Actions())
        guard case let .menu(camera)? = rows.first(where: { $0.id == "camera" })?.control else {
            Issue.record("No camera menu")
            return
        }
        #expect(camera.options.map(\.title) == ["No camera"] && camera.select != nil)
        guard case let .segmented(area)? = rows.first(where: { $0.id == "area" })?.control else { return }
        #expect(area.options.map(\.title) == ["50%", "60%", "70%", "80%", "85%", "90%"] && area.selected == "85%")
    }

    /// Steps MS2 and HS1: settings saved with an old default (0.7 before MS2, 0.8 before HS1)
    /// read as 0.85; a value chosen since (saved with the current mapping) and any other choice
    /// stay.
    @Test func activeAreaMovesToTheNewDefault() throws {
        func decode(_ json: String) throws -> AppSettings { try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)) }
        #expect(try decode(#"{"activeArea":0.7}"#).activeArea == 0.85)
        #expect(try decode(#"{"activeArea":0.8}"#).activeArea == 0.85)
        #expect(try decode(#"{"activeArea":0.8,"handMapping":2}"#).activeArea == 0.85)
        #expect(try decode(#"{"activeArea":0.6}"#).activeArea == 0.6)
        #expect(try decode(#"{"activeArea":0.7,"handMapping":2}"#).activeArea == 0.7)
        #expect(try decode(#"{"activeArea":0.8,"handMapping":3}"#).activeArea == 0.8)
        var chosen = AppSettings()
        chosen.activeArea = 0.8
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(chosen)).activeArea == 0.8)
    }

    // MARK: Stroke stabiliser (HS1)

    /// A stroke with no chrome: the hand pinched (touching) at tips `tip(t)` every 1/30 s, with
    /// `noise` hand-space wobble; returns the stroke's point (pt on the 1280 pt canvas) and the
    /// unfiltered point per frame.
    private func stroke(_ tuning: HandPipeline.PointerTuning?, pinch: Double = 0.1, noise: Double = 0,
                        seconds: Double = 2, _ tip: (Double) -> SIMD2<Double>) -> [(shown: SIMD2<Double>, raw: SIMD2<Double>, touching: Bool)] {
        var pipeline = HandPipeline()
        pipeline.strokeTuning = tuning
        var seed: UInt64 = 12345
        func wobble() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return (Double(seed >> 33) / Double(1 << 31) - 0.5) * 2 * noise
        }
        var out: [(SIMD2<Double>, SIMD2<Double>, Bool)] = []
        for index in 0..<Int(seconds * 30) {
            let t = Double(index) / 30
            let image = tip(t) + SIMD2(wobble(), wobble())
            let outputs = pipeline.process(HandFrame(time: 100 + t, poses: [TipHand.pose(image, pinch: t < 0.2 ? 1 : pinch)]))
            guard let output = outputs.first(where: { $0.hand == .right }) else { continue }
            let raw = pipeline.handPoint(image, vertical: pipeline.vertical(of: .right))
            out.append((output.position * HandTrackingSettings.pointerScale, raw * HandTrackingSettings.pointerScale,
                        output.event == .touch))
        }
        return out
    }

    private var stabiliser: HandPipeline.PointerTuning {
        HandPipeline.PointerTuning(minCutoff: HandTrackingSettings.strokeMinCutoff, beta: HandTrackingSettings.strokeBeta)
    }

    /// A hand held still mid-stroke: the stroke's point wobbles at most 1.5 pt a frame (RMS),
    /// well under the brush filter alone.
    @Test func stabiliserRestJitter() {
        func jitter(_ tuning: HandPipeline.PointerTuning?) -> Double {
            let frames = stroke(tuning, noise: 0.006) { _ in SIMD2(0.5, 0.4) }.dropFirst(20)
            #expect(frames.allSatisfy { $0.touching })
            let steps = zip(frames, frames.dropFirst()).map { simd_length($1.shown - $0.shown) }
            return (steps.map { $0 * $0 }.reduce(0, +) / Double(steps.count)).squareRoot()
        }
        let after = jitter(stabiliser), before = jitter(nil)
        print(String(format: "hands: stroke rest jitter %.2f pt (brush filter alone %.2f)", after, before))
        #expect(after <= 1.5)
        #expect(after < before / 2)
    }

    /// A fast stroke (about 2250 pt/s): the stroke's point trails the hand by at most 2 frames.
    @Test func stabiliserLagOnAFastStroke() {
        let frames = stroke(stabiliser, seconds: 1) { t in SIMD2(0.8 - 0.6 * min(max(t - 0.3, 0) / 0.4, 1), 0.4) }
        let moving = Array(frames.enumerated().filter { $0.offset >= 12 && $0.offset < 21 })
        #expect(moving.allSatisfy { $0.element.touching })
        var lags: [Double] = []
        for (index, frame) in moving {
            let travel = simd_length(frame.raw - frames[index - 1].raw)
            #expect(travel * 30 > 1500)
            lags.append(simd_length(frame.raw - frame.shown) / travel)
        }
        print("hands: fast stroke lag \(lags.map { String(format: "%.2f", $0) }.joined(separator: " ")) frames")
        #expect(lags.allSatisfy { $0 <= 2 })
    }

    /// Hovering (not touching) keeps the brush filter: the stabiliser changes nothing.
    @Test func stabiliserLeavesHoverAlone() {
        let path: (Double) -> SIMD2<Double> = { t in SIMD2(0.7 - 0.3 * t, 0.35 + 0.05 * sin(t * 9)) }
        let with = stroke(stabiliser, pinch: 1, noise: 0.002, path), without = stroke(nil, pinch: 1, noise: 0.002, path)
        #expect(!with.contains { $0.touching })
        #expect(with.count == without.count)
        #expect(zip(with, without).allSatisfy { simd_length($0.shown - $1.shown) < 1e-9 })
    }
}
