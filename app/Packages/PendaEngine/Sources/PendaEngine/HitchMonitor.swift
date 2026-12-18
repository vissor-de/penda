import Foundation
import os

/// Finds main-thread hitches and names the work that caused them.
///
/// Main-thread work is wrapped in named intervals (`interval(_:_:)`), which are also os_signpost
/// intervals (subsystem pro.penda.app, category frame) for Instruments. A watchdog on a background
/// queue pings the main thread every 8 ms. When an answer takes longer than 25 ms, a "hitch" line
/// is logged with the intervals that were running during the wait and how long each took.
public final class HitchMonitor: Sendable {
    public static let pingInterval: TimeInterval = 0.008
    public static let threshold: TimeInterval = 0.025

    private static let signposter = OSSignposter(subsystem: "pro.penda.app", category: "frame")

    private struct Active: Sendable {
        let token: UInt64
        let name: StaticString
        let start: UInt64
    }

    private struct Seen: Sendable {
        let name: StaticString
        let start: UInt64
        var end: UInt64?
    }

    private struct State: Sendable {
        var stack: [Active] = []
        var nextToken: UInt64 = 1
        /// When the outstanding ping was sent, in uptime nanoseconds.
        var pingSentAt: UInt64?
        /// Intervals seen running while the ping was waiting, by token.
        var seen: [UInt64: Seen] = [:]
        /// A tick found the main thread busy outside every interval (system or framework work).
        var sawUnnamedWork = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "pro.penda.hitch-watchdog", qos: .userInteractive)
    private let timer: any DispatchSourceTimer
    private let log: EngineLog

    init(log: EngineLog) {
        self.log = log
        timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now() + Self.pingInterval, repeating: Self.pingInterval, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.activate()
    }

    deinit {
        timer.cancel()
    }

    /// Runs `body` as a named interval. Call on the main thread.
    public func interval<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let signpost = Self.signposter.beginInterval(name)
        let start = DispatchTime.now().uptimeNanoseconds
        let token = state.withLock { state in
            let token = state.nextToken
            state.nextToken += 1
            state.stack.append(Active(token: token, name: name, start: start))
            return token
        }
        defer {
            let end = DispatchTime.now().uptimeNanoseconds
            state.withLock { state in
                state.stack.removeAll { $0.token == token }
                state.seen[token]?.end = end
            }
            Self.signposter.endInterval(name, signpost)
        }
        return try body()
    }

    // MARK: - Watchdog

    private func tick() {
        let now = DispatchTime.now().uptimeNanoseconds
        let sendPing = state.withLock { state -> Bool in
            guard state.pingSentAt != nil else {
                state.pingSentAt = now
                return true
            }
            // Still waiting: note what the main thread is running.
            if state.stack.isEmpty {
                state.sawUnnamedWork = true
            }
            for active in state.stack where state.seen[active.token] == nil {
                state.seen[active.token] = Seen(name: active.name, start: active.start)
            }
            return false
        }
        if sendPing {
            DispatchQueue.main.async { [weak self] in self?.answer() }
        }
    }

    /// The main thread's answer to a ping.
    private func answer() {
        let now = DispatchTime.now().uptimeNanoseconds
        let result = state.withLock { state -> (blocked: UInt64, seen: [Seen], unnamed: Bool)? in
            guard let sent = state.pingSentAt else { return nil }
            let seen = state.seen.values.sorted { $0.start < $1.start }
            let unnamed = state.sawUnnamedWork
            state.pingSentAt = nil
            state.seen.removeAll(keepingCapacity: true)
            state.sawUnnamedWork = false
            return (now - sent, seen, unnamed)
        }
        guard let result, Double(result.blocked) / 1e9 > Self.threshold else { return }
        let date = Date.now
        log.append {
            var intervals = result.seen.map { seen in
                let end = seen.end ?? now
                return String(format: "%@(%.1fms)", "\(seen.name)", Double(end - seen.start) / 1e6)
            }
            if result.unnamed || intervals.isEmpty {
                intervals.append("none")
            }
            return String(format: "%@ hitch blocked_ms=%.1f intervals=%@",
                          EngineLog.timestamp(date), Double(result.blocked) / 1e6, intervals.joined(separator: ","))
        }
    }
}
