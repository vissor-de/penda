import CoreGraphics
import Foundation
import PendaEngine
import PendaUI

/// Step HR1: feeds a recorded hand session back through the real `HandPipeline`: the header's
/// settings, the chrome from each layout line, each frame's poses at their own time. Each frame
/// comes back with what the pipeline made of it and whether that matches what was recorded.
public struct HandSessionReplay {
    /// One hand as the replay judged it.
    public struct Hand: Sendable, Equatable {
        public var hand: PendaStudio.Hand
        public var pinch: HandDebugState.Pinch
        public var mode: HandMode
        public var focused: String?
        public var pressed: String?
        public var held: Bool
    }

    public struct Frame: Sendable {
        /// The frame's index among the session's frames (0 first).
        public var index: Int
        public var t: Double
        public var hands: [Hand]
        public var events: [String]
        public var gesture: [String]
        public var recorded: HandSession.Frame
        /// Step HT1: the replay's hands in full, as the recorder writes them.
        public var records: [HandSession.HandRecord]
        /// Step HZ3: the hands that touch the canvas this frame in the replay (a stroke).
        public var touches: Set<PendaStudio.Hand> = []
        /// Step PC1: each seen hand's unfiltered point in the window (before the One Euro filter).
        public var raw: [PendaStudio.Hand: CGPoint] = [:]
        /// What differs from the recording ("events: [tap a] vs []"); empty, the same.
        public var differences: [String]
        public var matches: Bool { differences.isEmpty }
    }

    public enum Failure: Error, Equatable {
        case noHeader
        case badLine(Int)
    }

    public private(set) var header: HandSession.Header?
    public private(set) var lines: [HandSession.Line] = []

    /// Reads a session file.
    public init(url: URL) throws {
        try self.init(text: String(decoding: Data(contentsOf: url), as: UTF8.self))
    }

    public init(text: String) throws {
        for (number, raw) in text.split(separator: "\n", omittingEmptySubsequences: true).enumerated() {
            guard let line = HandSession.decode(String(raw)) else { throw Failure.badLine(number + 1) }
            if case let .header(header) = line { self.header = header }
            lines.append(line)
        }
        guard header != nil else { throw Failure.noHeader }
    }

    /// Runs the session through a fresh pipeline. `start` offsets the clock (the pipeline's times
    /// are camera times, never 0).
    /// Step MS2: `adjust` changes the recorded settings (the mapping) before the run.
    public func run(start: TimeInterval = 1000, configure: (inout HandPipeline) -> Void = { _ in },
                    adjust: (inout HandTrackingSettings) -> Void = { _ in }) -> [Frame] {
        var pipeline = HandPipeline()
        configure(&pipeline)
        var settings = header?.settings ?? HandTrackingSettings()
        adjust(&settings)
        pipeline.settings = settings
        pipeline.savedHomes = header?.homes ?? [:]
        pipeline.recordsFrames = true
        var result: [Frame] = []
        for line in lines {
            switch line {
            case let .layout(layout):
                pipeline.chrome = layout.chrome
            case let .frame(recorded):
                let poses = recorded.hands.compactMap { $0.seen ? $0.pose : nil }
                let outputs = pipeline.process(HandFrame(time: start + recorded.t, poses: poses))
                let events = pipeline.takePointerEvents().map(HandSession.describe) + pipeline.takeMisses()
                let gesture = pipeline.takeGestureEvents().map(HandSession.describe)
                let hands = pipeline.frameRecord.map {
                    Hand(hand: $0.hand, pinch: $0.pinch, mode: $0.mode, focused: $0.focused, pressed: $0.pressed, held: $0.held)
                }
                var frame = Frame(index: result.count, t: recorded.t, hands: hands, events: events, gesture: gesture,
                                  recorded: recorded, records: pipeline.frameRecord, differences: [])
                frame.touches = Set(outputs.filter { $0.event == .touch }.map(\.hand))
                for record in pipeline.frameRecord where record.seen {
                    frame.raw[record.hand] = pipeline.rawWindowPoint(of: record.hand)
                }
                frame.differences = Self.compare(frame)
                result.append(frame)
            default:
                break
            }
        }
        return result
    }

    /// Step HT1: the replay written as a session of its own (the recording's header and layouts,
    /// the replay's frames), for the summary script.
    public func replayedLines(_ frames: [Frame]) -> [HandSession.Line] {
        var out: [HandSession.Line] = []
        var next = frames.makeIterator()
        for line in lines {
            switch line {
            case .frame:
                if let frame = next.next() {
                    out.append(.frame(HandSession.Frame(t: frame.t, hands: frame.records, events: frame.events, gesture: frame.gesture)))
                }
            case .footer:
                out.append(.footer(t: frames.last?.t ?? 0, frames: frames.count))
            default:
                out.append(line)
            }
        }
        return out
    }

    private static func compare(_ frame: Frame) -> [String] {
        var out: [String] = []
        if frame.events != frame.recorded.events { out.append("events: \(frame.events) vs \(frame.recorded.events)") }
        if frame.gesture != frame.recorded.gesture { out.append("gesture: \(frame.gesture) vs \(frame.recorded.gesture)") }
        for recorded in frame.recorded.hands {
            guard let replayed = frame.hands.first(where: { $0.hand == recorded.hand }) else {
                out.append("\(recorded.hand.rawValue): missing")
                continue
            }
            let name = recorded.hand.rawValue
            if replayed.pinch != recorded.pinch { out.append("\(name) pinch: \(replayed.pinch) vs \(recorded.pinch)") }
            if replayed.mode != recorded.mode { out.append("\(name) mode: \(replayed.mode) vs \(recorded.mode)") }
            if replayed.focused != recorded.focused { out.append("\(name) focused: \(replayed.focused ?? "-") vs \(recorded.focused ?? "-")") }
            if replayed.pressed != recorded.pressed { out.append("\(name) pressed: \(replayed.pressed ?? "-") vs \(recorded.pressed ?? "-")") }
            if replayed.held != recorded.held { out.append("\(name) held: \(replayed.held) vs \(recorded.held)") }
        }
        return out
    }
}

// MARK: - Reading lines

extension HandSession {
    /// One line of a session file, or nil when it is not one.
    public static func decode(_ text: String) -> Line? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        switch type {
        case "header":
            let settings = object["settings"] as? [String: Any] ?? [:]
            var tracking = HandTrackingSettings()
            tracking.activeArea = double(settings["activeArea"]) ?? tracking.activeArea
            tracking.pinchSensitivity = double(settings["pinchSensitivity"]) ?? tracking.pinchSensitivity
            let date = (object["date"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date(timeIntervalSince1970: 0)
            let scale = double((object["display"] as? [String: Any])?["scale"]) ?? 2
            // HD1: the homes the session began with.
            var homes: [PendaStudio.Hand: HandHome] = [:]
            for (key, value) in object["home"] as? [String: Any] ?? [:] {
                guard let hand = PendaStudio.Hand(rawValue: key), let home = value as? [String: Any],
                      let size = double(home["size"]), let position = vector(home["position"]) else { continue }
                homes[hand] = HandHome(size: size, position: position)
            }
            // HS3: the camera's format and rate.
            let camera = (object["camera"] as? [String: Any]).flatMap { camera -> Header.Camera? in
                guard let width = camera["width"] as? Int, let height = camera["height"] as? Int, let fps = double(camera["fps"]) else { return nil }
                return Header.Camera(width: width, height: height, fps: fps)
            }
            return .header(Header(app: object["app"] as? String ?? "", date: date, settings: tracking, displayScale: scale,
                                  homes: homes, camera: camera))
        case "layout":
            let canvas = rect(object["canvas"]) ?? .zero
            let targets = (object["targets"] as? [[String: Any]] ?? []).compactMap { target -> HandChrome.Target? in
                guard let id = target["id"] as? String, let frame = rect(target["frame"]) else { return nil }
                return HandChrome.Target(id: id, kind: kind(named: target["kind"] as? String ?? "tap"), frame: frame)
            }
            let menus = (object["menus"] as? [[String: Any]] ?? []).compactMap { menu -> HandChrome.Menu? in
                guard let id = menu["id"] as? String, let frame = rect(menu["frame"]) else { return nil }
                return HandChrome.Menu(id: id, frame: frame, items: menu["items"] as? [String] ?? [])
            }
            let chrome = HandChrome(canvas: canvas, handArea: rect(object["handArea"]),
                                    regions: (object["regions"] as? [Any] ?? []).compactMap(rect),
                                    targets: targets, menus: menus, view: rect(object["view"]))
            let window = (object["window"] as? [Any]).flatMap { $0.count == 2 ? CGSize(width: double($0[0]) ?? 0, height: double($0[1]) ?? 0) : nil }
            return .layout(Layout(t: double(object["t"]) ?? 0, window: window ?? .zero,
                                  zoomPercent: double(object["zoomPercent"]) ?? 100, chrome: chrome))
        case "frame":
            let hands = (object["hands"] as? [[String: Any]] ?? []).compactMap(handRecord)
            let quality = (object["quality"] as? [String: Any]).flatMap { q -> Quality? in
                guard let tier = (q["tier"] as? String).flatMap(QualityTier.init(rawValue:)), let scale = double(q["scale"]) else { return nil }
                return Quality(tier: tier, scale: scale)
            }
            return .frame(Frame(t: double(object["t"]) ?? 0, hands: hands, events: object["events"] as? [String] ?? [],
                                gesture: object["gesture"] as? [String] ?? [], quality: quality))
        case "footer":
            return .footer(t: double(object["t"]) ?? 0, frames: object["frames"] as? Int ?? 0)
        default:
            return nil
        }
    }

    private static func double(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

    private static func vector(_ value: Any?) -> SIMD2<Double>? {
        guard let array = value as? [Any], array.count == 2, let x = double(array[0]), let y = double(array[1]) else { return nil }
        return SIMD2(x, y)
    }

    private static func rect(_ value: Any?) -> CGRect? {
        guard let array = value as? [Any], array.count == 4 else { return nil }
        let v = array.compactMap(double)
        return v.count == 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : nil
    }

    private static func handRecord(_ object: [String: Any]) -> HandRecord? {
        guard let name = object["hand"] as? String, let hand = Hand(rawValue: name) else { return nil }
        var pose: HandPose?
        if let p = object["pose"] as? [String: Any], let thumb = vector(p["thumbTip"]), let index = vector(p["indexTip"]),
           let indexKnuckle = vector(p["indexKnuckle"]), let littleKnuckle = vector(p["littleKnuckle"]), let wrist = vector(p["wrist"]) {
            pose = HandPose(hand: (p["chirality"] as? String).flatMap(Hand.init(rawValue:)), thumbTip: thumb, indexTip: index,
                            indexKnuckle: indexKnuckle, littleKnuckle: littleKnuckle, wrist: wrist,
                            middleTip: vector(p["middleTip"]), middleKnuckle: vector(p["middleKnuckle"]))
        }
        let window = vector(object["window"]) ?? .zero
        return HandRecord(hand: hand, seen: object["seen"] as? Bool ?? false, pose: pose, pinchRatio: double(object["pinchRatio"]),
                          pinch: HandDebugState.Pinch(rawValue: object["pinch"] as? String ?? "open") ?? .open,
                          held: object["held"] as? Bool ?? false, mode: object["mode"] as? String == "pointer" ? .pointer : .brush,
                          window: CGPoint(x: window.x, y: window.y), canvas: vector(object["canvas"]) ?? .zero,
                          focused: object["focused"] as? String, pressed: object["pressed"] as? String,
                          dragging: object["dragging"] as? Bool ?? false,
                          size: double(object["size"]), ratio: double(object["r"]),
                          range: (object["range"] as? String).flatMap(HandRange.init(rawValue:)),
                          touching: object["touching"] as? Bool,
                          rail: object["rail"] as? String, pull: double(object["pull"]))
    }
}
