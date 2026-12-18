import CoreGraphics
import Foundation
import PendaEngine
import PendaUI

// MARK: - Step HR1: hand sessions

/// A recorded hands session as JSON Lines (docs/19-hand-sessions.md): a header, the layout at the
/// start and on every change, one line per camera frame, and a footer. UTF-8, one object
/// a line, every number rounded to 4 decimals, times in seconds from the start. Poses are Vision's
/// raw image points, so a session replays through the real pipeline.
public enum HandSession {
    public static let version = 1

    public struct Header: Sendable, Equatable {
        public var app: String
        public var date: Date
        public var settings: HandTrackingSettings
        public var displayScale: Double
        /// Step HD1: each hand's home (size and knuckle position) as the session began.
        public var homes: [Hand: HandHome]
        /// Step HS3: the camera's format and frame rate as set (nil: not known, or before HS3).
        public var camera: Camera?

        public struct Camera: Sendable, Equatable {
            public var width: Int
            public var height: Int
            public var fps: Double
            public init(width: Int, height: Int, fps: Double) {
                self.width = width
                self.height = height
                self.fps = fps
            }
        }

        public init(app: String, date: Date, settings: HandTrackingSettings, displayScale: Double, homes: [Hand: HandHome] = [:],
                    camera: Camera? = nil) {
            self.app = app
            self.date = date
            self.settings = settings
            self.displayScale = displayScale
            self.homes = homes
            self.camera = camera
        }
    }

    public struct Layout: Sendable, Equatable {
        public var t: Double
        public var window: CGSize
        public var zoomPercent: Double
        public var chrome: HandChrome

        public init(t: Double, window: CGSize, zoomPercent: Double, chrome: HandChrome) {
            self.t = t
            self.window = window
            self.zoomPercent = zoomPercent
            self.chrome = chrome
        }
    }

    /// One hand in one frame, as the pipeline saw and judged it.
    public struct HandRecord: Sendable, Equatable {
        public var hand: Hand
        public var seen: Bool
        public var pose: HandPose?
        public var pinchRatio: Double?
        public var pinch: HandDebugState.Pinch
        /// The pinch as the pointer sees it (HP3's release grace included).
        public var held: Bool
        public var mode: HandMode
        /// The hand's point in the window; its share of the canvas as shown.
        public var window: CGPoint
        public var canvas: SIMD2<Double>
        public var focused: String?
        public var pressed: String?
        public var dragging: Bool
        /// Step HD1: the hand's smoothed size (raw image units), r (size over home size), its
        /// range, and whether it touches the canvas (a stroke); nil before HD1.
        public var size: Double?
        public var ratio: Double?
        public var range: HandRange?
        public var touching: Bool?
        /// Step MS1: the rail the hand is captured by ("top", "dock2", "side", "sheet"), nil when
        /// free, and its pull toward the canvas (hand units).
        public var rail: String?
        public var pull: Double?

        public init(hand: Hand, seen: Bool, pose: HandPose?, pinchRatio: Double?, pinch: HandDebugState.Pinch, held: Bool,
                    mode: HandMode, window: CGPoint, canvas: SIMD2<Double>, focused: String?, pressed: String?, dragging: Bool,
                    size: Double? = nil, ratio: Double? = nil, range: HandRange? = nil, touching: Bool? = nil,
                    rail: String? = nil, pull: Double? = nil) {
            self.rail = rail
            self.pull = pull
            self.size = size
            self.ratio = ratio
            self.range = range
            self.touching = touching
            self.hand = hand
            self.seen = seen
            self.pose = pose
            self.pinchRatio = pinchRatio
            self.pinch = pinch
            self.held = held
            self.mode = mode
            self.window = window
            self.canvas = canvas
            self.focused = focused
            self.pressed = pressed
            self.dragging = dragging
        }
    }

    /// Step QL1: the renderer's quality tier and the live view's render scale.
    public struct Quality: Sendable, Equatable {
        public var tier: QualityTier
        public var scale: Double

        public init(tier: QualityTier, scale: Double) {
            self.tier = tier
            self.scale = scale
        }
    }

    public struct Frame: Sendable, Equatable {
        public var t: Double
        public var hands: [HandRecord]
        public var events: [String]
        public var gesture: [String]
        /// Step QL1: on the first frame and on frames where the tier or the scale changed.
        public var quality: Quality?

        public init(t: Double, hands: [HandRecord], events: [String], gesture: [String], quality: Quality? = nil) {
            self.t = t
            self.hands = hands
            self.events = events
            self.gesture = gesture
            self.quality = quality
        }
    }

    public enum Line: Sendable, Equatable {
        case header(Header)
        case layout(Layout)
        case frame(Frame)
        case footer(t: Double, frames: Int)
    }

    // MARK: Strings

    /// A pointer event as the session and the summary write it ("tap toolbar.undo").
    public static func describe(_ event: HandPointerEvent) -> String {
        switch event {
        case let .tap(id): "tap \(id)"
        case let .dragBegan(id): "grab \(id)"
        case let .slider(id, offset): "slider \(id) \(number(offset))"
        case let .area(id, point): "area \(id) \(number(point.x)) \(number(point.y))"
        case let .scroll(id, delta): "scroll \(id) \(number(delta.width)) \(number(delta.height))"
        case let .dragEnded(id, _): "release \(id)"
        case let .closeMenu(id): "closeMenu \(id)"
        }
    }

    public static func describe(_ event: HandGestureEvent) -> String {
        switch event {
        case let .swapTools(hand): "swapTools \(hand.rawValue)"
        case let .menuOpened(hand, centre): "menuOpened \(hand.rawValue) \(number(centre.x)) \(number(centre.y))"
        case let .menuPicked(hand, item): "menuPicked \(hand.rawValue) \(item)"
        case let .menuCancelled(hand): "menuCancelled \(hand.rawValue)"
        }
    }

    public static func kind(_ kind: HandTargetKind) -> String {
        switch kind {
        case .tap: "tap"
        case .slider(.horizontal): "sliderH"
        case .slider(.vertical): "sliderV"
        case .area2D: "area2D"
        case .scroll: "scroll"
        }
    }

    public static func kind(named name: String) -> HandTargetKind {
        switch name {
        case "sliderH": .slider(.horizontal)
        case "sliderV": .slider(.vertical)
        case "area2D": .area2D
        case "scroll": .scroll
        default: .tap
        }
    }

    // MARK: Encoding

    /// A number rounded to 4 decimals, without trailing zeros ("0.5", "12", "-0.0123").
    public static func number(_ value: Double) -> String {
        guard value.isFinite else { return "null" }
        let rounded = (value * 10_000).rounded() / 10_000
        var text = String(format: "%.4f", rounded == 0 ? 0 : rounded)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    public static func number(_ value: CGFloat) -> String { number(Double(value)) }

    static func string(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 { out += String(format: "\\u%04x", scalar.value) } else { out.unicodeScalars.append(scalar) }
            }
        }
        return out + "\""
    }

    static func optional(_ text: String?) -> String { text.map(string) ?? "null" }
    static func point(_ p: CGPoint) -> String { "[\(number(p.x)),\(number(p.y))]" }
    static func point(_ p: SIMD2<Double>?) -> String { p.map { "[\(number($0.x)),\(number($0.y))]" } ?? "null" }
    static func rect(_ r: CGRect) -> String { "[\(number(r.minX)),\(number(r.minY)),\(number(r.width)),\(number(r.height))]" }

    /// Step HD1: the header's homes, `"left":{"size":…,"position":[x,y]}`, left first.
    static func homes(_ homes: [Hand: HandHome]) -> String {
        Hand.allCases.compactMap { hand -> String? in
            guard let home = homes[hand] else { return nil }
            return string(hand.rawValue) + ":{\"size\":" + number(home.size) + ",\"position\":" + point(home.position) + "}"
        }.joined(separator: ",")
    }

    /// Step HB1: a hand's vertical range as [bottom, top] (raw image y).
    static func vertical(_ range: ClosedRange<Double>) -> String {
        "[" + number(range.lowerBound) + "," + number(range.upperBound) + "]"
    }

    /// One line of the file, without its newline.
    public static func encode(_ line: Line) -> String {
        switch line {
        case let .header(header):
            let s = header.settings
            let date = ISO8601DateFormatter().string(from: header.date)
            return "{\"type\":\"header\",\"version\":\(version),\"app\":\(string(header.app)),\"date\":\(string(date)),"
                + "\"settings\":{\"activeArea\":\(number(s.activeArea)),\"pinchSensitivity\":\(number(s.pinchSensitivity)),"
                + "\"enter\":\(number(s.enter)),\"leave\":\(number(s.leave)),\"holdRelease\":\(number(s.holdRelease)),"
                + "\"releaseAfter\":\(number(HandTrackingSettings.releaseAfter)),"
                + "\"holdLostAfter\":\(number(HandTrackingSettings.holdLostAfter)),"
                + "\"regionGrowth\":\(number(Double(HandPointerController.regionGrowth))),"
                + "\"regionLeave\":\(number(Double(HandPointerController.regionLeave))),"
                + "\"leaveDelay\":\(number(HandPointerController.leaveDelay)),"
                + "\"dropoutHold\":\(number(HandTrackingSettings.dropoutHold)),"
                + "\"dragDeadZone\":\(number(HandPointerController.dragDeadZone))},"
                + "\"display\":{\"scale\":\(number(header.displayScale))},"
                + (header.camera.map { "\"camera\":{\"width\":\($0.width),\"height\":\($0.height),\"fps\":\(number($0.fps))}," } ?? "")
                + "\"home\":{\(homes(header.homes))},"
                + "\"vertical\":{\(Hand.allCases.map { string($0.rawValue) + ":" + vertical(s.vertical(home: header.homes[$0])) }.joined(separator: ","))}}"
        case let .layout(layout):
            let c = layout.chrome
            let targets = c.targets.map { "{\"id\":\(string($0.id)),\"kind\":\(string(kind($0.kind))),\"frame\":\(rect($0.frame))}" }
            let menus = c.menus.map { menu in
                "{\"id\":\(string(menu.id)),\"frame\":\(rect(menu.frame)),\"items\":[\(menu.items.map(string).joined(separator: ","))]}"
            }
            return "{\"type\":\"layout\",\"t\":\(number(layout.t)),"
                + "\"window\":[\(number(layout.window.width)),\(number(layout.window.height))],"
                + "\"canvas\":\(rect(c.canvas)),\"handArea\":\(rect(c.handArea)),\"view\":\(rect(c.view)),"
                + "\"zoomPercent\":\(number(layout.zoomPercent)),"
                + "\"targets\":[\(targets.joined(separator: ","))],"
                + "\"regions\":[\(c.regions.map(rect).joined(separator: ","))],"
                + "\"menus\":[\(menus.joined(separator: ","))]}"
        case let .frame(frame):
            let hands = frame.hands.map(encode)
            return "{\"type\":\"frame\",\"t\":\(number(frame.t)),\"hands\":[\(hands.joined(separator: ","))],"
                + "\"events\":[\(frame.events.map(string).joined(separator: ","))],"
                + "\"gesture\":[\(frame.gesture.map(string).joined(separator: ","))]"
                + (frame.quality.map { ",\"quality\":{\"tier\":\(string($0.tier.rawValue)),\"scale\":\(number($0.scale))}" } ?? "") + "}"
        case let .footer(t, frames):
            return "{\"type\":\"footer\",\"t\":\(number(t)),\"frames\":\(frames)}"
        }
    }

    static func encode(_ hand: HandRecord) -> String {
        let pose = hand.pose.map { p in
            "{\"chirality\":\(optional(p.hand?.rawValue)),\"thumbTip\":\(point(p.thumbTip)),\"indexTip\":\(point(p.indexTip)),"
                + "\"indexKnuckle\":\(point(p.indexKnuckle)),\"littleKnuckle\":\(point(p.littleKnuckle)),"
                + "\"wrist\":\(point(p.wrist)),\"middleTip\":\(point(p.middleTip)),\"middleKnuckle\":\(point(p.middleKnuckle))}"
        } ?? "null"
        return "{\"hand\":\(string(hand.hand.rawValue)),\"seen\":\(hand.seen),\"pose\":\(pose),"
            + "\"pinchRatio\":\(hand.pinchRatio.map(number) ?? "null"),\"pinch\":\(string(hand.pinch.rawValue)),"
            + "\"held\":\(hand.held),\"mode\":\(string(hand.mode == .pointer ? "pointer" : "brush")),"
            + "\"window\":\(point(hand.window)),\"canvas\":\(point(hand.canvas)),"
            + "\"focused\":\(optional(hand.focused)),\"pressed\":\(optional(hand.pressed)),\"dragging\":\(hand.dragging),"
            + "\"size\":\(hand.size.map(number) ?? "null"),\"r\":\(hand.ratio.map(number) ?? "null"),"
            + "\"range\":\(optional(hand.range?.rawValue)),\"touching\":\(hand.touching.map { "\($0)" } ?? "null"),"
            + "\"rail\":\(optional(hand.rail)),\"pull\":\(hand.pull.map(number) ?? "null")}"
    }
}

/// Step HR1: appends session lines to a file. The app's recorder calls it from its own serial
/// queue; tests use it to write synthetic sessions.
public final class HandSessionWriter {
    private let handle: FileHandle
    public let url: URL

    public init(url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        self.url = url
    }

    public func write(_ lines: [HandSession.Line]) throws {
        guard !lines.isEmpty else { return }
        let text = lines.map { HandSession.encode($0) + "\n" }.joined()
        try handle.write(contentsOf: Data(text.utf8))
    }

    public func close() throws {
        try handle.synchronize()
        try handle.close()
    }

    /// hands-YYYY-MM-DD-HHmmss.jsonl
    public static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "hands-\(formatter.string(from: date)).jsonl"
    }
}
