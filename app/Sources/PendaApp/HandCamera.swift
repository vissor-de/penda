@preconcurrency import AVFoundation
import os
import PendaEngine
import PendaStudio
import PendaUI
import QuartzCore
import Vision

/// The camera and Vision for hands (step 4.10). Frames are read in memory as they arrive and let
/// go: never recorded, saved or sent anywhere. Everything here runs on its own queue, off the
/// main thread and off the render path: the capture session, Vision's hand pose request (up to
/// two hands), the pipeline (HandPipeline) and the contacts, pushed straight into the engine's
/// thread-safe ContactQueue. The main thread gets each frame's hands for the chip, the markers
/// and the guide.
final class HandCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// What the main thread sets for the camera's queue.
    struct Inputs: Sendable {
        var tool: Tool = .dropper
        var canvas = GridSize(width: 3840, height: 2160)
        var settings = HandTrackingSettings()
        var contacts: ContactQueue?
        /// Step HC1: the interface the hands can point at; nil, hands only paint.
        var chrome: HandChrome?
        /// Step HR1: the window's size and the zoom, for a recorded session's layout lines.
        var window = CGSize.zero
        var zoomPercent = 100.0
        /// Step QL1: the renderer's tier and render scale, for recorded frames.
        var quality: HandSession.Quality?
        /// Step KB1: a sheet or popover floats over the canvas.
        var floatingOpen = false
        /// Step HD1: the homes saved from earlier sessions, for a new pipeline.
        var savedHomes: [Hand: HandHome] = [:]
    }

    /// One frame's hands for the main thread.
    struct Snapshot: Sendable {
        var outputs: [HandOutput]
        var states: [Hand: HandState]
        var pointers: [HandPointers.Pointer]
        var time: TimeInterval
        var handCount: Int
        /// Steps HC1 and HC2: each hand's focused target, the pressed targets, and what the hands
        /// did to the interface this frame.
        var focused: [String: String] = [:]
        var pressed: Set<String> = []
        /// Step HS3: each hand's highlight lean toward a target dwelling for its focus.
        var leans: [String: CGVector] = [:]
        var events: [HandPointerEvent] = []
        /// Step HM1: what the middle pinches did, and each hand's open quick menu.
        var gestures: [HandGestureEvent] = []
        /// Step KB1: a pinch on the canvas asked to close the floating sheet.
        var closeFloating = false
        var quickMenus: [Hand: HandQuickMenuState] = [:]
        /// Step HM2: each hand's colour role.
        var roles: [Hand: PaintRole] = [:]
        /// Step HP1: each tracked hand's debug line (Show hand debug).
        var debug: [String] = []
        /// Step HD1: each tracked hand's range and pill, and the homes learned this session.
        var distances: [Hand: HandRange] = [:]
        var distancePills: [Hand: HandDistancePill] = [:]
        var learnedHomes: [Hand: HandHome] = [:]
    }

    /// Latency and cost, averaged over the last frames (Show performance).
    struct Timing: Sendable, Equatable {
        /// Camera capture to Vision's result.
        var visionMs = 0.0
        /// Vision's result to the contact pushed (the pipeline's cost).
        var pipelineMs = 0.0
        var framesPerSecond = 0.0
    }

    private let queue = DispatchQueue(label: "pro.penda.hands", qos: .userInteractive)
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let inputs = OSAllocatedUnfairLock(initialState: Inputs())
    private let timingLock = OSAllocatedUnfairLock(initialState: Timing())
    // Only touched on `queue`.
    private var pipeline = HandPipeline()
    private var tracker = ContactTracker()
    private var request: VNDetectHumanHandPoseRequest = {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        return request
    }()
    private var lastFrameTime: TimeInterval?
    private var observers: [NSObjectProtocol] = []
    /// Step HR1: records the session when on; off, it costs one lock check a frame.
    let recorder = HandSessionRecorder()

    /// Called on the main thread with every processed frame.
    var onFrame: (@MainActor (Snapshot) -> Void)?
    /// Called on the main thread when the session started, or failed or lost its camera.
    var onStarted: (@MainActor () -> Void)?
    var onLost: (@MainActor () -> Void)?

    private static let logger = Logger(subsystem: "pro.penda.app", category: "hands")

    // MARK: Devices and permission

    static var authorization: CameraAuthorization {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined: .notDetermined
        case .authorized: .authorized
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .denied
        }
    }

    static func requestAccess(_ answer: @escaping @MainActor @Sendable (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            Task { @MainActor in answer(granted) }
        }
    }

    private static var discovery: AVCaptureDevice.DiscoverySession {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                         mediaType: .video, position: .unspecified)
    }

    /// The cameras there are: id and name, the default first.
    static var cameras: [(id: String, name: String)] {
        var devices = discovery.devices
        if let standard = AVCaptureDevice.default(for: .video), let index = devices.firstIndex(of: standard) {
            devices.insert(devices.remove(at: index), at: 0)
        }
        return devices.map { ($0.uniqueID, $0.localizedName) }
    }

    static var hasCamera: Bool { !discovery.devices.isEmpty }

    private static func device(id: String) -> AVCaptureDevice? {
        if !id.isEmpty, let chosen = AVCaptureDevice(uniqueID: id), chosen.isConnected { return chosen }
        return AVCaptureDevice.default(for: .video) ?? discovery.devices.first
    }

    // MARK: Inputs

    func update(_ change: @Sendable (inout Inputs) -> Void) {
        inputs.withLock { change(&$0) }
    }

    var timing: Timing { timingLock.withLock { $0 } }

    // MARK: Session

    /// Starts the session on the camera `id` (empty: the default).
    func start(cameraID: String) {
        queue.async { [self] in
            session.beginConfiguration()
            for input in session.inputs { session.removeInput(input) }
            guard let device = Self.device(id: cameraID),
                  let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
                session.commitConfiguration()
                Self.logger.error("No camera to start")
                lost()
                return
            }
            session.addInput(input)
            if session.outputs.isEmpty {
                output.alwaysDiscardsLateVideoFrames = true
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
                output.setSampleBufferDelegate(self, queue: queue)
                if session.canAddOutput(output) { session.addOutput(output) }
            }
            let mode = Self.chooseFrameRate(device)
            session.commitConfiguration()
            cameraMode.withLock { $0 = mode }
            watch(device)
            pipeline = HandPipeline(settings: inputs.withLock { $0.settings })
            // Step HD1: home is learned again with every hands-on; until then, the saved one.
            pipeline.savedHomes = inputs.withLock { $0.savedHomes }
            lastFrameTime = nil
            session.startRunning()
            if session.isRunning {
                Task { @MainActor [weak self] in self?.onStarted?() }
            } else {
                lost()
            }
        }
    }

    /// Stops the session; every hand's contact ends.
    func stop() {
        queue.async { [self] in
            endAll()
            if session.isRunning { session.stopRunning() }
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
        }
    }

    /// Step HS3: the camera's format and rate as set, for the session header.
    var mode: HandSession.Header.Camera? { cameraMode.withLock { $0 } }
    private let cameraMode = OSAllocatedUnfairLock<HandSession.Header.Camera?>(initialState: nil)

    /// Step HS3: 60 frames a second at 720p or more where the camera has it (the smallest such
    /// format), else 30 (`HandCameraFormats.choose`). Before HS3 it looked only at 720p or less,
    /// and set exactly 1/60 s, which a 59.94 fps range does not hold. Returns what was set.
    private static func chooseFrameRate(_ device: AVCaptureDevice) -> HandSession.Header.Camera? {
        let formats = device.formats.map { format in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return HandCameraFormat(width: Int(size.width), height: Int(size.height),
                                    rates: format.videoSupportedFrameRateRanges.map { $0.minFrameRate...$0.maxFrameRate })
        }
        logger.info("Camera formats: \(formats.map(\.description).joined(separator: "; "), privacy: .public)")
        guard let choice = HandCameraFormats.choose(formats) else { return nil }
        let format = device.formats[choice.index]
        guard let range = format.videoSupportedFrameRateRanges.first(where: {
            $0.minFrameRate == choice.range.lowerBound && $0.maxFrameRate == choice.range.upperBound
        }) else { return nil }
        // The range's own shortest duration when it tops out at the rate (59.94 holds no 1/60 s).
        let duration = range.maxFrameRate <= choice.fps + 0.5 ? range.minFrameDuration
            : CMTime(value: 1, timescale: CMTimeScale(choice.fps))
        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            logger.error("Frame rate not set: \(String(describing: error), privacy: .public)")
            return nil
        }
        let size = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let fps = device.activeVideoMinFrameDuration.seconds > 0 ? 1 / device.activeVideoMinFrameDuration.seconds : choice.fps
        logger.info("Camera set to \(size.width)×\(size.height) at \(fps, privacy: .public) fps")
        return HandSession.Header.Camera(width: Int(size.width), height: Int(size.height), fps: (fps * 100).rounded() / 100)
    }

    /// The camera unplugged, or the session interrupted or failed: CameraLost.
    private func watch(_ device: AVCaptureDevice) {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil) { [weak self] _ in
                guard let camera = self else { return }
                camera.queue.async { camera.lost() }
            },
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] _ in
                guard let camera = self else { return }
                camera.queue.async { camera.lost() }
            },
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] _ in
                guard let camera = self else { return }
                camera.queue.async { camera.lost() }
            },
        ]
    }

    private func lost() {
        endAll()
        if session.isRunning { session.stopRunning() }
        Task { @MainActor [weak self] in self?.onLost?() }
    }

    private func endAll() {
        let ended = pipeline.endAll()
        send(ended, at: CACurrentMediaTime())
        if !ended.isEmpty { publish(ended, time: CACurrentMediaTime(), handCount: 0) }
    }

    // MARK: Frames

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let captured = CMSyncConvertTime(CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
                                         from: session.synchronizationClock ?? CMClockGetHostTimeClock(),
                                         to: CMClockGetHostTimeClock()).seconds
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return
        }
        let visionDone = CACurrentMediaTime()
        let poses = (request.results ?? []).compactMap(Self.pose)
        let time = captured.isFinite && captured > 0 ? captured : visionDone
        let (settings, chrome, window, zoomPercent, floating, quality) = inputs.withLock {
            ($0.settings, $0.chrome, $0.window, $0.zoomPercent, $0.floatingOpen, $0.quality)
        }
        (pipeline.settings, pipeline.chrome, pipeline.floatingOpen) = (settings, chrome, floating)
        let recording = recorder.isRecording
        pipeline.recordsFrames = recording
        if !recording { _ = pipeline.takeMisses() }
        let outputs = pipeline.process(HandFrame(time: time, poses: poses))
        send(outputs, at: time)
        let pushed = CACurrentMediaTime()
        record(vision: visionDone - time, pipeline: pushed - visionDone, at: time)
        let events = pipeline.takePointerEvents()
        let gestures = pipeline.takeGestureEvents()
        if recording {
            recorder.frame(time: time, window: window, zoomPercent: zoomPercent, chrome: chrome,
                           hands: pipeline.frameRecord, events: events, misses: pipeline.takeMisses(), gesture: gestures,
                           quality: quality)
        }
        publish(outputs, time: time, handCount: poses.count, events: events, gestures: gestures)
    }

    /// The joints the pipeline reads, from a confident observation.
    private static func pose(_ observation: VNHumanHandPoseObservation) -> HandPose? {
        func point(_ joint: VNHumanHandPoseObservation.JointName) -> SIMD2<Double>? {
            guard let found = try? observation.recognizedPoint(joint), found.confidence > 0.3 else { return nil }
            return SIMD2(Double(found.location.x), Double(found.location.y))
        }
        guard let thumb = point(.thumbTip), let index = point(.indexTip), let indexKnuckle = point(.indexMCP),
              let littleKnuckle = point(.littleMCP), let wrist = point(.wrist) else { return nil }
        let hand: Hand? = switch observation.chirality {
        case .left: .left
        case .right: .right
        default: nil
        }
        // Step HM1: the middle finger's tip and knuckle, when Vision is sure of them.
        return HandPose(hand: hand, thumbTip: thumb, indexTip: index, indexKnuckle: indexKnuckle,
                        littleKnuckle: littleKnuckle, wrist: wrist, middleTip: point(.middleTip),
                        middleKnuckle: point(.middleMCP))
    }

    private func send(_ outputs: [HandOutput], at time: TimeInterval) {
        let (tool, canvas, queue) = inputs.withLock { ($0.tool, $0.canvas, $0.contacts) }
        guard let queue else { return }
        for event in HandContacts.events(outputs, canvas: canvas, tool: tool, at: time, tracker: &tracker) {
            switch event {
            case let .update(contact): queue.push(contact)
            case let .ended(id, timestamp): queue.end(id: id, timestamp: timestamp)
            }
        }
    }

    private func record(vision: TimeInterval, pipeline: TimeInterval, at time: TimeInterval) {
        let rate = lastFrameTime.map { time > $0 ? 1 / (time - $0) : 0 } ?? 0
        lastFrameTime = time
        timingLock.withLock { timing in
            let k = 0.1
            timing.visionMs += k * (vision * 1000 - timing.visionMs)
            timing.pipelineMs += k * (pipeline * 1000 - timing.pipelineMs)
            if rate > 0 { timing.framesPerSecond += k * (rate - timing.framesPerSecond) }
        }
    }

    private func publish(_ outputs: [HandOutput], time: TimeInterval, handCount: Int, events: [HandPointerEvent] = [],
                         gestures: [HandGestureEvent] = []) {
        var states: [Hand: HandState] = [:]
        var pointers: [HandPointers.Pointer] = []
        var focused: [String: String] = [:], pressed: Set<String> = []
        var leans: [String: CGVector] = [:]
        for (hand, track) in pipeline.states {
            states[hand] = track.isPinching ? .pinching : .seen
            // Steps HC1 and HC2: a pointing hand's marker is at its fingertip, and its focus
            // highlight stands in for it while it has a target.
            let pointer = outputs.first { $0.hand == hand }?.pointer
            let pointing = pointer?.mode == .pointer
            if pointing, let id = pointer?.focused { focused[hand.rawValue] = id }
            if pointing, let lean = pointer?.lean, lean != .zero { leans[hand.rawValue] = lean }
            if pointing, let id = pointer?.pressed { pressed.insert(id) }
            pointers.append(HandPointers.Pointer(id: hand.rawValue, position: CGPoint(x: track.position.x, y: track.position.y),
                                                 isPinching: track.isTouching, fingertip: pointing ? pointer?.fingertip : nil,
                                                 isFocused: focused[hand.rawValue] != nil))
        }
        var snapshot = Snapshot(outputs: outputs, states: states, pointers: pointers.sorted { $0.id < $1.id }, time: time,
                                handCount: handCount, focused: focused, pressed: pressed, events: events,
                                gestures: gestures,
                                quickMenus: Dictionary(uniqueKeysWithValues: Hand.allCases.compactMap { hand in
                                    pipeline.quickMenu(of: hand).map { (hand, $0) }
                                }), roles: pipeline.roles, debug: pipeline.debug.map(\.line))
        snapshot.leans = leans
        snapshot.closeFloating = pipeline.takeCloseFloating()
        for hand in pipeline.trackedHands {
            if let state = pipeline.distanceState(of: hand) { snapshot.distances[hand] = state.range }
            if let pill = pipeline.distancePill(of: hand) { snapshot.distancePills[hand] = pill }
        }
        snapshot.learnedHomes = pipeline.learnedHomes
        Task { @MainActor [weak self] in self?.onFrame?(snapshot) }
    }
}
