import CoreGraphics
import Foundation
import os

/// Step HR1, HR2: records a hand session. The camera's queue only appends lines to a
/// lock-protected buffer (`frame`); a serial queue of its own encodes and writes them every
/// second. Off, `frame` returns at once and nothing is kept. No images are ever recorded.
public final class HandSessionRecorder: Sendable {
    /// How often the buffer goes to the file.
    public static let flushInterval: TimeInterval = 1

    private struct State {
        var isOn = false
        /// The camera time of the first frame: t = 0.
        var origin: TimeInterval?
        var lastT = 0.0
        var lines: [HandSession.Line] = []
        var layout: (window: CGSize, zoomPercent: Double, chrome: HandChrome)?
        var frames = 0
        var generation = 0
        /// Step QL1: the quality last written.
        var quality: HandSession.Quality?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "pro.penda.hands.session", qos: .utility)
    /// Only touched on `queue`.
    private nonisolated(unsafe) var writer: HandSessionWriter?
    private nonisolated(unsafe) var timer: DispatchSourceTimer?

    public init() {}

    public var isRecording: Bool { state.withLock { $0.isOn } }

    /// Starts a session in a new file at `url`. `failed` runs on the main thread if the file
    /// cannot be made.
    public func start(url: URL, header: HandSession.Header, failed: @escaping @MainActor @Sendable () -> Void) {
        let generation = state.withLock { state -> Int in
            state = State(isOn: true, lines: [.header(header)], generation: state.generation + 1)
            return state.generation
        }
        queue.async { [self] in
            do {
                writer = try HandSessionWriter(url: url)
            } catch {
                state.withLock { if $0.generation == generation { $0.isOn = false; $0.lines = [] } }
                Task { @MainActor in failed() }
                return
            }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.flushInterval, repeating: Self.flushInterval)
            timer.setEventHandler { [weak self] in self?.flush() }
            timer.resume()
            self.timer = timer
        }
    }

    /// The camera's queue: one processed frame. `window` and `zoomPercent` go with the layout;
    /// `misses` ("no target", "lost id") join the frame's events after the pointer's.
    public func frame(time: TimeInterval, window: CGSize, zoomPercent: Double, chrome: HandChrome?,
                      hands: [HandSession.HandRecord], events: [HandPointerEvent], misses: [String] = [],
                      gesture: [HandGestureEvent], quality: HandSession.Quality? = nil) {
        state.withLock { state in
            guard state.isOn else { return }
            let origin = state.origin ?? time
            state.origin = origin
            let t = max(0, time - origin)
            state.lastT = t
            if let chrome, state.layout.map({ $0.window != window || $0.zoomPercent != zoomPercent || $0.chrome != chrome }) ?? true {
                state.layout = (window, zoomPercent, chrome)
                state.lines.append(.layout(HandSession.Layout(t: t, window: window, zoomPercent: zoomPercent, chrome: chrome)))
            }
            // QL1: the quality only when it changed (the first frame included).
            var changed: HandSession.Quality?
            if let quality, quality != state.quality {
                state.quality = quality
                changed = quality
            }
            state.lines.append(.frame(HandSession.Frame(t: t, hands: hands, events: events.map(HandSession.describe) + misses,
                                                        gesture: gesture.map(HandSession.describe), quality: changed)))
            state.frames += 1
        }
    }

    /// Ends the session: the footer, the last lines, the file closed. A session shorter than
    /// `minimumLength` (first frame to last) is deleted; with `keepNewest`, older session files
    /// in its folder go. `wait`: done before returning (Penda quitting). `done` runs on the main
    /// thread with the kept file, or nil.
    public func stop(minimumLength: TimeInterval = 0, keepNewest: Int? = nil, wait: Bool = false,
                     done: (@MainActor @Sendable (URL?) -> Void)? = nil) {
        let ended = state.withLock { state -> TimeInterval? in
            guard state.isOn else { return nil }
            state.isOn = false
            state.lines.append(.footer(t: state.lastT, frames: state.frames))
            return state.frames > 0 ? state.lastT : -1
        }
        let finish: @Sendable () -> URL? = { [self] in
            guard let length = ended else { return nil }
            timer?.cancel()
            timer = nil
            flush()
            let url = writer?.url
            let closed = (try? writer?.close()) != nil
            writer = nil
            guard let url, closed else { return nil }
            if length < minimumLength {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            if let keepNewest { Self.prune(folder: url.deletingLastPathComponent(), keepNewest: keepNewest) }
            return url
        }
        if wait {
            let url = queue.sync(execute: finish)
            if let done { Task { @MainActor in done(url) } }
        } else {
            queue.async {
                let url = finish()
                if let done { Task { @MainActor in done(url) } }
            }
        }
    }

    /// Keeps the newest `keepNewest` hands-*.jsonl files in `folder` (their names sort by time)
    /// and deletes the rest. No other file is touched.
    public static func prune(folder: URL, keepNewest: Int) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        let sessions = names.filter { $0.hasPrefix("hands-") && $0.hasSuffix(".jsonl") }.sorted(by: >)
        for name in sessions.dropFirst(max(0, keepNewest)) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    /// On `queue`: the buffer to the file.
    private func flush() {
        let lines = state.withLock { state -> [HandSession.Line] in
            defer { state.lines = [] }
            return state.lines
        }
        try? writer?.write(lines)
    }
}
