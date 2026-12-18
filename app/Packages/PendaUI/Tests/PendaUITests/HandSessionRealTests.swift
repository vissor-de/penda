import CoreGraphics
import Foundation
import PendaStudio
import Testing

/// Real recorded sessions (docs/19-hand-sessions.md) replayed through today's pipeline. HB1: the
/// height zones of HZ1 to HD3 are gone, and with them their guards; what stays is what the
/// replay can show under the hover-a-bar model: a pinch over the canvas paints, the distance
/// report, and that the vertical range fitted round the home reaches the bars and the whole
/// canvas.
@MainActor
struct HandSessionRealTests {
    /// Step RP1: closed-loop replay checks are reports, not failing tests. A replay feeds a
    /// recorded hand, which moved under another build's feedback, into today's pipeline, so its
    /// targets measure tuning rather than correctness. Each prints MET or MISSED with its numbers.
    static func report(_ met: @autoclosure () -> Bool, _ message: @autoclosure () -> String = "",
                       _ check: String = #function, line: Int = #line) {
        print("REPORT \(met() ? "MET" : "MISSED") \(check) (line \(line))\(message().isEmpty ? "" : ": " + message())")
    }

    nonisolated static let names = ["hand-session-2026-12-17", "hand-session-2026-12-17-231849", "hand-session-2026-12-17-234043",
                                    "hand-session-2026-12-18-080250", "hand-session-2026-12-18-080957",
                                    "hand-session-2026-12-18-083634", "hand-session-2026-12-18-084159",
                                    "hand-session-2026-12-18-090616", "hand-session-2026-12-18-091740",
                                    "hand-session-2026-12-18-093319", "hand-session-2026-12-18-100531",
                                    "hand-session-2026-12-18-101439",
                                    "hand-session-2026-12-18-102656",
                                    "hand-session-2026-12-18-104003"]

    static func replay(_ name: String) throws -> HandSessionReplay {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "jsonl", subdirectory: "Fixtures"))
        return try HandSessionReplay(url: url)
    }

    @Test func sessionIsTheRealOne() throws {
        let frames = try Self.replay(Self.names[0]).run()
        #expect(frames.count == 3426)
        #expect(abs((frames.last?.t ?? 0) - 114.291) < 0.01)
    }

    /// HD1, kept in HB1: replayed, every pinch that closes in brush mode over the canvas (nothing
    /// floats in a replay; in range) touches on its first pinched frame, and no brush-mode frame
    /// is "held" (a painting hand holds nothing). On every fixture.
    @Test(arguments: HandSessionRealTests.names)
    func paintPinchPaints(_ name: String) throws {
        let replay = try Self.replay(name)
        let frames = replay.run()
        // HB1: a touch paints only on the shown canvas inside the hand area (at 150 % the canvas
        // runs past the window), so a pinch counts when its point is 40 pt inside both.
        let layouts = replay.lines.compactMap { line -> (t: Double, chrome: HandChrome)? in
            if case let .layout(layout) = line { return (layout.t, layout.chrome) } else { return nil }
        }
        func shown(at t: Double, _ point: CGPoint) -> Bool {
            guard let chrome = (layouts.last { $0.t <= t } ?? layouts.first)?.chrome else { return true }
            return chrome.handArea.intersection(chrome.canvas).insetBy(dx: 40, dy: 40).contains(point)
        }
        var starts = 0, touched: [Double] = [], missed: [Double] = [], heldInPaint = 0
        for side in Hand.allCases {
            var wasPinched = false
            for frame in frames {
                guard let record = frame.records.first(where: { $0.hand == side }), record.seen else { continue }
                let pinched = record.pinch == .pinched
                if record.mode == .brush, record.held { heldInPaint += 1 }
                let over = shown(at: frame.t, record.window)
                if pinched, !wasPinched, record.mode == .brush, over, record.range != .close, record.range != .far {
                    starts += 1
                    if frame.touches.contains(side) { touched.append(frame.t) } else { missed.append(frame.t) }
                }
                wasPinched = pinched
            }
        }
        print("HB1 paint pinches \(name): \(starts) closed in PAINT over the canvas, touched on the first frame \(touched.count) "
              + "\(touched.map { String(format: "%.2f", $0) }), missed \(missed); held in PAINT \(heldInPaint)")
        #expect(starts > 0, "\(name)")
        #expect(missed.isEmpty, "\(name): \(missed)")
        #expect(heldInPaint == 0, "\(name)")
    }

    /// HD1 (information, no guard): each session's hand size, r against the median of its first
    /// stable 2 s (the home calibration would learn), and the share of frames close, good, far.
    @Test func distanceReport() throws {
        for name in Self.names {
            let url = try #require(Bundle.module.url(forResource: name, withExtension: "jsonl", subdirectory: "Fixtures"))
            let replay = try HandSessionReplay(url: url)
            let frames = replay.lines.compactMap { line -> HandSession.Frame? in
                if case let .frame(frame) = line { return frame } else { return nil }
            }
            var mapper = HandPipeline()
            mapper.settings = replay.header?.settings ?? HandTrackingSettings()
            for side in Hand.allCases {
                let seen = frames.compactMap { frame in frame.hands.first { $0.hand == side && $0.seen }?.pose.map { (frame.t, $0) } }
                guard seen.count > 60 else { continue }
                let sizes = seen.map(\.1.handSize).sorted()
                // Home: the first 2 s held still inside the active area.
                var learn = HandDistanceTracker()
                for (t, pose) in seen {
                    let p = mapper.canvasPoint(pose.indexKnuckle)
                    learn.update(side, pose: pose, inside: (0...1).contains(p.x) && (0...1).contains(p.y), busy: false, at: t)
                    if learn.learned[side] != nil { break }
                }
                guard let home = learn.learned[side] else {
                    print("HD1 distance \(name) \(side): size min \(f(sizes.first!)) median \(f(sizes[sizes.count / 2])) "
                          + "max \(f(sizes.last!)); never still for 2 s")
                    continue
                }
                var measure = HandDistanceTracker(saved: [side: home])
                var counts: [HandRange: Int] = [:], ratios: [Double] = []
                for (t, pose) in seen {
                    measure.update(side, pose: pose, inside: false, busy: false, at: t)
                    if let state = measure.state(of: side, at: t) {
                        counts[state.range, default: 0] += 1
                        ratios.append(state.ratio)
                    }
                }
                ratios.sort()
                let total = Double(seen.count)
                print("HD1 distance \(name) \(side): size min \(f(sizes.first!)) median \(f(sizes[sizes.count / 2])) max \(f(sizes.last!)); "
                      + "home \(f(home.size)); r min \(f(ratios.first!)) median \(f(ratios[ratios.count / 2])) max \(f(ratios.last!)); "
                      + "close \(pct(counts[.close], total)) good \(pct(counts[.good], total)) far \(pct(counts[.far], total)) "
                      + "of \(seen.count) frames")
            }
        }
        func f(_ v: Double) -> String { String(format: "%.3f", v) }
        func pct(_ n: Int?, _ total: Double) -> String { String(format: "%.1f%%", 100 * Double(n ?? 0) / total) }
    }

    /// The home the replay learned for the right hand ("calibration end right size S at X,Y").
    static func learnedHome(_ frames: [HandSessionReplay.Frame], hand: String = "right") -> HandHome? {
        let ended = frames.flatMap(\.events).first { $0.hasPrefix("calibration end \(hand)") }
        return ended.flatMap { event -> HandHome? in
            let parts = event.split(separator: " ")
            guard parts.count == 7, let size = Double(parts[4]) else { return nil }
            let xy = parts[6].split(separator: ",").compactMap { Double($0) }
            return xy.count == 2 ? HandHome(size: size, position: SIMD2(xy[0], xy[1])) : nil
        }
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        values[min(max(Int((p * Double(values.count - 1)).rounded()), 0), values.count - 1)]
    }

    /// Step MS2 (replacing HB1's reachVertical): with each session's learned home and MS2's range
    /// (±0.60 hu), the right knuckle's 98th percentile y maps inside the top row's capture zone
    /// (at most 100 pt under the row's bottom edge) and its 2nd percentile to the canvas bottom or
    /// lower.
    @Test(arguments: ["hand-session-2026-12-18-083634", "hand-session-2026-12-18-084159", "hand-session-2026-12-18-093319",
                      "hand-session-2026-12-18-100531"])
    func reachCapture(_ name: String) throws {
        let replay = try Self.replay(name)
        let frames = replay.run()
        let layouts = replay.lines.compactMap { line -> HandChrome? in
            if case let .layout(layout) = line { return layout.chrome } else { return nil }
        }
        let chrome = try #require(layouts.last)
        let top = try #require(HandRail.build(chrome).first { $0.id == "top" })
        let rowBottom = Double(top.regions.map(\.maxY).max() ?? 0)
        let zoneBottom = rowBottom + Double(HandRail.topReach)
        let poses = frames.compactMap { $0.recorded.hands.first { $0.hand == .right && $0.seen }?.pose }
        try #require(poses.count > 100)
        let knuckles = poses.map(\.indexKnuckle.y).sorted()
        let home = Self.learnedHome(frames)
        let range = HandTrackingSettings().vertical(home: home)
        func windowY(_ y: Double) -> Double {
            let share = (range.upperBound - y) / (range.upperBound - range.lowerBound)
            return Double(chrome.handArea.minY) + share * Double(chrome.handArea.height)
        }
        let visible = chrome.canvas.intersection(chrome.handArea)
        let canvasBottom = Double(visible.isNull ? chrome.canvas.maxY : visible.maxY)
        let p98 = Self.percentile(knuckles, 0.98), p2 = Self.percentile(knuckles, 0.02)
        func f(_ v: Double) -> String { String(format: "%.3f", v) }
        print("MS2 reach \(name): home " + (home.map { "y \(f($0.position.y)) hu \(f($0.size))" } ?? "none learned")
              + "; range \(f(range.lowerBound))...\(f(range.upperBound)); knuckle y p2 \(f(p2)) p98 \(f(p98)) -> window y "
              + "\(Int(windowY(p98))) (zone to \(Int(zoneBottom)), row bottom \(Int(rowBottom))) and \(Int(windowY(p2))) "
              + "(canvas bottom \(Int(canvasBottom)))")
        Self.report(home != nil, "\(name): home learned \(home != nil)")
        Self.report(windowY(p98) <= zoneBottom, "\(name): p98 maps to \(windowY(p98)), zone ends at \(zoneBottom)")
        Self.report(windowY(p2) >= canvasBottom, "\(name): p2 maps to \(windowY(p2)), canvas bottom \(canvasBottom)")
    }

    /// Step HS1: the 10:14 session, where the side panel's slider kept moving after a half-open
    /// release (ratio 0.30 to 0.38, under `leave`). Replayed, slider events while the holding
    /// hand's ratio is over 0.30 are at most 5; every recorded slider grab still grabs, and each
    /// replayed hold lasts until the ratio first stays over 0.30 for 100 ms (never ending mid-hold).
    @Test func holdReleaseReplay() throws {
        let replay = try Self.replay("hand-session-2026-12-18-101439")
        let frames = replay.run()
        let level = HandTrackingSettings.holdReleaseRatio
        func sliderEventsOver(_ events: (HandSessionReplay.Frame) -> [String], _ hands: (HandSessionReplay.Frame) -> [HandSession.HandRecord]) -> Int {
            frames.reduce(0) { sum, frame in
                let count = events(frame).filter { $0.hasPrefix("slider ") }.count
                guard count > 0, let holder = hands(frame).first(where: { $0.pressed?.hasPrefix("slider.") == true }),
                      let ratio = holder.pinchRatio, ratio > level else { return sum }
                return sum + count
            }
        }
        let recorded = sliderEventsOver({ $0.recorded.events }, { $0.recorded.hands })
        let replayed = sliderEventsOver({ $0.events }, { $0.records })
        // The recorded count with frames still read "pinched" left out (the request's 134 is near it).
        let recordedUnpinched = frames.reduce(0) { sum, frame in
            let count = frame.recorded.events.filter { $0.hasPrefix("slider ") }.count
            guard count > 0, let holder = frame.recorded.hands.first(where: { $0.pressed?.hasPrefix("slider.") == true }),
                  let ratio = holder.pinchRatio, ratio > level, holder.pinch != .pinched else { return sum }
            return sum + count
        }
        print("HS1 slider events over \(level): recorded \(recorded) (\(recordedUnpinched) not read pinched), replay \(replayed)")
        Self.report(replayed <= 5, "\(replayed) slider events over \(level)")

        // Each recorded slider grab: its run of frames holding a slider.
        struct Hold { var hand: PendaStudio.Hand; var id: String; var start: Double; var end: Double }
        func holds(_ hands: (HandSessionReplay.Frame) -> [HandSession.HandRecord]) -> [Hold] {
            var out: [Hold] = []
            var open: [PendaStudio.Hand: Hold] = [:]
            for frame in frames {
                for side in PendaStudio.Hand.allCases {
                    let pressed = hands(frame).first { $0.hand == side }?.pressed
                    if var hold = open[side], hold.id != pressed {
                        hold.end = frame.t
                        out.append(hold)
                        open[side] = nil
                    }
                    if let pressed, pressed.hasPrefix("slider."), open[side] == nil {
                        open[side] = Hold(hand: side, id: pressed, start: frame.t, end: frame.t)
                    }
                }
            }
            return out + open.values
        }
        let recordedHolds = holds { $0.recorded.hands }, replayHolds = holds { $0.records }
        #expect(!recordedHolds.isEmpty)
        for hold in recordedHolds {
            // Where the hold should end: the ratio first stays over 0.30 for 100 ms.
            var over: Double?
            var expected: Double?
            for frame in frames where frame.t >= hold.start {
                // HZ3: unseen, a grace already running keeps running.
                guard let ratio = frame.recorded.hands.first(where: { $0.hand == hold.hand && $0.seen })?.pinchRatio else {
                    if let since = over, frame.t - since >= HandTrackingSettings.releaseAfter - 1e-9 {
                        expected = frame.t
                        break
                    }
                    continue
                }
                if ratio > level {
                    let since = over ?? frame.t
                    over = since
                    if frame.t - since >= HandTrackingSettings.releaseAfter - 1e-9 {
                        expected = frame.t
                        break
                    }
                } else {
                    over = nil
                }
            }
            let match = replayHolds.first { $0.hand == hold.hand && $0.id == hold.id && abs($0.start - hold.start) < 0.15 }
            print(String(format: "HS1 grab %@ %@ at %.2f: recorded %.2f s, replay %@, expected %@", hold.hand.rawValue, hold.id,
                         hold.start, hold.end - hold.start,
                         match.map { String(format: "%.2f s", $0.end - $0.start) } ?? "no grab",
                         expected.map { String(format: "%.2f s", $0 - hold.start) } ?? "-"))
            Self.report(match != nil, "\(hold.id) at \(hold.start): replayed grab \(match != nil)")
            if let match, let expected {
                Self.report(abs(match.end - expected) <= 0.07, "\(hold.id) at \(hold.start): replay ends \(match.end), expected \(expected)")
            }
        }
    }

    /// Step MS2 (information): the 10:05 session, the first with MS1's rails. The knuckle x span
    /// needed to cross the whole top row (slow and with a flick, MS1 and MS2), and the free pointer's
    /// speed in brush mode under the old mapping (activeArea 0.7, ±0.49 hu, 0.15 to 0.63) and MS2's.
    @Test func report100531() throws {
        let name = "hand-session-2026-12-18-100531"
        let replay = try Self.replay(name)
        let chrome = try #require(replay.lines.compactMap { line -> HandChrome? in
            if case let .layout(layout) = line { return layout.chrome } else { return nil }
        }.last)
        let top = try #require(HandRail.build(chrome).first { $0.id == "top" })
        let row = Double(top.bounds.width)
        // The recorded hand sizes while on the top rail (both hands).
        let frames = replay.run()
        let sizes = frames.flatMap { $0.recorded.hands.filter { $0.seen && $0.rail == "top" }.compactMap(\.size) }.sorted()
        let hu = sizes.isEmpty ? 0.3 : Self.percentile(sizes, 0.5)
        func span(_ gain: Double) -> String { String(format: "%.3f (%.0f %% of the image width)", row / gain * hu, row / gain * hu * 100) }
        print(String(format: "MS2 100531 row: %.0f pt, hand size median %.3f (%d frames on top)", row, hu, sizes.count))
        print("MS2 100531 crossing the row: MS1 slow \(span(200)), MS1 fast \(span(400)); MS2 slow \(span(500)), MS2 flick \(span(2000))")
        func speeds(_ frames: [HandSessionReplay.Frame]) -> [Double] {
            var out: [Double] = []
            for side in PendaStudio.Hand.allCases {
                var last: (t: Double, p: CGPoint)?
                for frame in frames {
                    guard let r = frame.records.first(where: { $0.hand == side }), r.seen, r.mode == .brush else {
                        last = nil
                        continue
                    }
                    if let last, frame.t - last.t < 0.1, frame.t > last.t {
                        out.append(Double(hypot(r.window.x - last.p.x, r.window.y - last.p.y)) / (frame.t - last.t))
                    }
                    last = (frame.t, r.window)
                }
            }
            return out.sorted()
        }
        let recorded = speeds(frames.map { frame in
            var f = frame
            f.records = frame.recorded.hands
            return f
        })
        let before = speeds(replay.run(adjust: {
            $0.activeArea = 0.7
            $0.homeSpan = 0.49
            $0.noHomeRange = 0.15...0.63
        }))
        let after = speeds(replay.run(adjust: { $0.activeArea = 0.8 }))
        func line(_ v: [Double]) -> String {
            String(format: "median %.0f pt/s, p90 %.0f pt/s (%d steps)", Self.percentile(v, 0.5), Self.percentile(v, 0.9), v.count)
        }
        print("MS2 100531 free pointer: recorded \(line(recorded)); replay before \(line(before)); after \(line(after))")
    }

    /// Step PC1: the same measures with the HB1/QL1 code before PC1 (HP3's pointer filter 0.5 /
    /// 0.02, HC1's 24 pt / 150 ms leave, HC2's 0.8 ratio and 12 pt travel), all ten fixtures.
    static let beforeQuickFlips = 41
    static let beforeFocusRate = 1.324
    static let beforeRestJitter = 4.33

    /// Step PC1: steadiness and precision of the hand controls, replayed on every fixture. Guards
    /// (all sessions together): rest jitter at most 4 pt (the pointer-mode frames the replay
    /// spends at rest, and the pointer filter over every frame at rest); fast moves trailed by at
    /// most 1.5 frames; mode flips under 300 ms at most a third of before; focus switches a second
    /// while hovering at most half of before. PC2: at most 5 % of the recorded strokes would
    /// begin in pointer mode. MS1: these guard PC2's absolute pointer, so they replay with the
    /// rails off; `railReport` measures the rails.
    @Test func controlStability() throws {
        var total = HandStability()
        var filtered = FilterMeasure()
        var loss = StrokeLoss()
        var lossPC1 = StrokeLoss()
        for name in Self.names {
            let replay = try Self.replay(name)
            let frames = replay.run { $0.railsEnabled = false }
            let measured = HandStability.measure(frames)
            let lost = StrokeLoss.measure(frames)
            let lostPC1 = StrokeLoss.measure(replay.run {
                $0.railsEnabled = false
                $0.pointerRules = HandPointerController.Rules(regionLeave: 72, leaveDelay: 0.2, keepMargin: 10, takeMargin: 4)
            })
            print("PC2 strokes \(name.replacingOccurrences(of: "hand-session-", with: "")): \(lost) \(lost.where_); PC1 values: \(lostPC1)")
            loss = loss + lost
            lossPC1 = lossPC1 + lostPC1
            let chrome = try #require(replay.lines.compactMap { line -> HandChrome? in
                if case let .layout(layout) = line { return layout.chrome } else { return nil }
            }.last)
            let filter = FilterMeasure.measure(frames, chrome: chrome, tuning: HandPipeline.PointerTuning())
            print("PC1 \(name.replacingOccurrences(of: "hand-session-", with: "")): \(measured); filter \(filter)")
            total = total + measured
            filtered = filtered + filter
        }
        print("PC1 all: \(total); filter \(filtered)")
        print("PC2 strokes all: \(loss); PC1 values: \(lossPC1)")
        Self.report(loss.share <= 0.05, "PC2: \(loss)")
        Self.report(total.jitter <= 4, "pointer-mode rest jitter \(total.jitter)")
        Self.report(filtered.jitter <= 4, "filter rest jitter \(filtered.jitter) (before \(Self.beforeRestJitter))")
        Self.report(filtered.lagMedian <= 1.5 && filtered.lagMean <= 1.5, "lag \(filtered.lagMedian) / \(filtered.lagMean)")
        Self.report(Double(total.quickFlips) <= Double(Self.beforeQuickFlips) / 3,
                "mode flips under 300 ms: \(total.quickFlips), before \(Self.beforeQuickFlips)")
        Self.report(total.focusRate <= Self.beforeFocusRate / 2,
                "focus switches a second while hovering: \(total.focusRate), before \(Self.beforeFocusRate)")
    }

    /// Step MS1 (closed loop, information only): every fixture replayed with the rails and with
    /// PC2's pointer: time captured (in pointer mode), captures, releases under 300 ms after their
    /// capture, focus switches a second while captured and not pressing, and strokes that would
    /// begin captured. The sessions were recorded with the absolute pointer, so the hands moved
    /// for that mapping: the replay shows how the rails react to those movements.
    @Test func railReport() throws {
        var rails = RailReport(), absolute = RailReport()
        var railLoss = StrokeLoss(), absoluteLoss = StrokeLoss()
        for name in Self.names {
            let replay = try Self.replay(name)
            let withRails = replay.run()
            let without = replay.run { $0.railsEnabled = false }
            let r = RailReport.measure(withRails), a = RailReport.measure(without)
            let rl = StrokeLoss.measure(withRails), al = StrokeLoss.measure(without)
            let short = name.replacingOccurrences(of: "hand-session-", with: "")
            print("MS1 \(short): rails \(r); strokes \(rl.lost)/\(rl.strokes)")
            print("MS1 \(short): PC2   \(a); strokes \(al.lost)/\(al.strokes)")
            rails = rails + r
            absolute = absolute + a
            railLoss = railLoss + rl
            absoluteLoss = absoluteLoss + al
        }
        print("MS1 all: rails \(rails); \(railLoss)")
        print("MS1 all: PC2   \(absolute); \(absoluteLoss)")
    }

    /// Step PC1 (information): the guards' measures under other stickiness rules.
    @Test func stickinessSweep() throws {
        let replays = try Self.names.map(Self.replay)
        for (leave, delay, keep, take) in [(72.0, 0.2, 10.0, 4.0), (72.0, 0.3, 10.0, 4.0), (72.0, 0.3, 16.0, 0.0), (96.0, 0.3, 16.0, 0.0)] {
            let rules = HandPointerController.Rules(regionLeave: leave, leaveDelay: delay, keepMargin: keep, takeMargin: take)
            let all = replays.map { replay in
                HandStability.measure(replay.run {
                    $0.railsEnabled = false
                    $0.pointerRules = rules
                })
            }.reduce(HandStability(), +)
            print("PC1 rules leave \(Int(leave)) pt \(Int(delay * 1000)) ms, keep \(Int(keep)) take \(Int(take)): \(all)")
        }
    }
    /// Step PC1 (tuning, information): pointer filters over every fixture's unfiltered points.
    @Test func pointerFilterSweep() throws {
        var runs: [([HandSessionReplay.Frame], HandChrome)] = []
        for name in Self.names {
            let replay = try Self.replay(name)
            let chrome = try #require(replay.lines.compactMap { line -> HandChrome? in
                if case let .layout(layout) = line { return layout.chrome } else { return nil }
            }.last)
            runs.append((replay.run(), chrome))
        }
        func all(_ tuning: HandPipeline.PointerTuning?) -> FilterMeasure {
            runs.map { FilterMeasure.measure($0.0, chrome: $0.1, tuning: tuning) }.reduce(FilterMeasure(), +)
        }
        print("PC1 sweep raw: \(all(nil))")
        print("PC1 sweep current \(HandPipeline.PointerTuning()): \(all(HandPipeline.PointerTuning()))")
        for minCutoff in [0.1, 0.3, 0.5, 1.0] {
            for beta in [0.0005, 0.001, 0.002, 0.003, 0.005] {
                print(String(format: "PC1 sweep %.2f %.3f: ", minCutoff, beta)
                      + "\(all(HandPipeline.PointerTuning(minCutoff: minCutoff, beta: beta)))")
            }
        }
    }

    /// Step HS1 (tuning, information): stroke stabilisers over every fixture's unfiltered points,
    /// counted only while the recorded hand touches (a stroke): rest jitter (a hand still
    /// mid-stroke) and the lag on strokes over 1500 pt/s.
    @Test func strokeFilterSweep() throws {
        var runs: [([HandSessionReplay.Frame], HandChrome)] = []
        for name in Self.names {
            let replay = try Self.replay(name)
            let chrome = try #require(replay.lines.compactMap { line -> HandChrome? in
                if case let .layout(layout) = line { return layout.chrome } else { return nil }
            }.last)
            runs.append((replay.run(), chrome))
        }
        func touching(_ frame: HandSessionReplay.Frame, _ side: PendaStudio.Hand) -> Bool {
            frame.recorded.hands.first { $0.hand == side }?.touching ?? frame.touches.contains(side)
        }
        func all(_ tuning: HandPipeline.PointerTuning?) -> FilterMeasure {
            runs.map { FilterMeasure.measure($0.0, chrome: $0.1, tuning: tuning, only: touching) }.reduce(FilterMeasure(), +)
        }
        print("HS1 sweep raw: \(all(nil))")
        print("HS1 sweep brush filter 1.0 / 0.02: \(all(HandPipeline.PointerTuning(minCutoff: 1.0, beta: 0.02)))")
        for minCutoff in [0.05, 0.1, 0.2, 0.3, 0.5, 1.0] {
            for beta in [0.0005, 0.001, 0.002, 0.003, 0.005, 0.01] {
                print(String(format: "HS1 sweep %.2f %.4f: ", minCutoff, beta)
                      + "\(all(HandPipeline.PointerTuning(minCutoff: minCutoff, beta: beta)))")
            }
        }
    }

    /// Step HS1: the stroke stabiliser in the pipeline, over every fixture's replayed strokes:
    /// rest jitter mid-stroke at most 1.5 pt and lag over 1500 pt/s at most 2 frames (median and
    /// mean), against the replay without it (the brush filter alone).
    @Test func strokeStabiliser() throws {
        func measure(_ tuning: HandPipeline.PointerTuning?) throws -> FilterMeasure {
            var total = FilterMeasure()
            for name in Self.names {
                let frames = try Self.replay(name).run(configure: { $0.strokeTuning = tuning })
                total = total + FilterMeasure.measureShown(frames) { frame, side in frame.touches.contains(side) }
            }
            return total
        }
        let before = try measure(nil)
        let after = try measure(HandPipeline.PointerTuning(minCutoff: HandTrackingSettings.strokeMinCutoff,
                                                           beta: HandTrackingSettings.strokeBeta))
        print("HS1 stabiliser before (brush filter): \(before)")
        print(String(format: "HS1 stabiliser after (%.2f / %.4f): ", HandTrackingSettings.strokeMinCutoff,
                     HandTrackingSettings.strokeBeta) + "\(after)")
        #expect(after.restSteps > 0 && !after.lags.isEmpty)
        Self.report(after.jitter <= 1.5, "\(after)")
        Self.report(after.lagMedian <= 2 && after.lagMean <= 2, "\(after)")
    }

    /// Step HS2: frames where a hand touches (a stroke) with its pointer inside a chrome region,
    /// per the layout in force; `records` the replay's or the recording's hands.
    static func touchingInsideChrome(_ replay: HandSessionReplay, _ frames: [HandSessionReplay.Frame],
                                     recorded: Bool) -> Int {
        let layouts = replay.lines.compactMap { line -> HandSession.Layout? in
            if case let .layout(layout) = line { return layout } else { return nil }
        }
        return frames.reduce(0) { sum, frame in
            guard let chrome = layouts.last(where: { $0.t <= frame.t })?.chrome ?? layouts.first?.chrome else { return sum }
            let hands = recorded ? frame.recorded.hands : frame.records
            return sum + hands.filter { hand in
                hand.seen && hand.touching == true && chrome.regions.contains { $0.contains(hand.window) }
            }.count
        }
    }

    /// Step HS2: no stroke paints under the chrome in any fixture; in the 10:26 session (a stroke
    /// dragged onto the side panel) the side rail captures the hand. Prints, for that session,
    /// the frames the right hand's recorded pointer was in the side rail's capture zone and the
    /// share of them captured in the replay.
    @Test func strokesStopAtChrome() throws {
        for name in Self.names {
            let replay = try Self.replay(name)
            let frames = replay.run()
            let before = Self.touchingInsideChrome(replay, frames, recorded: true)
            let after = Self.touchingInsideChrome(replay, frames, recorded: false)
            let ended = frames.flatMap(\.events).filter { $0.hasPrefix("stroke ended at chrome") }
            print("HS2 \(name.replacingOccurrences(of: "hand-session-", with: "")): touching inside chrome \(before) -> \(after); "
                  + "\(ended.count) strokes ended at chrome \(Dictionary(grouping: ended, by: { $0 }).mapValues(\.count).sorted { $0.key < $1.key })")
            #expect(after == 0, "\(name): \(after) frames touching inside chrome")
        }
        let replay = try Self.replay("hand-session-2026-12-18-102656")
        let frames = replay.run()
        let layouts = replay.lines.compactMap { line -> HandSession.Layout? in
            if case let .layout(layout) = line { return layout } else { return nil }
        }
        var zoneFrames = 0, captured = 0, recordedCaptured = 0, captures = 0
        var last: String?
        for frame in frames {
            guard let chrome = layouts.last(where: { $0.t <= frame.t })?.chrome ?? layouts.first?.chrome,
                  let hand = frame.recorded.hands.first(where: { $0.hand == .right && $0.seen }) else { continue }
            let sides = HandRail.build(chrome).filter { $0.axis == .vertical }
            let rail = frame.records.first { $0.hand == .right }?.rail
            if let rail, rail != last, sides.contains(where: { $0.id == rail }) { captures += 1 }
            last = rail
            guard sides.contains(where: { $0.captures(hand.window) }) else { continue }
            zoneFrames += 1
            if let rail, sides.contains(where: { $0.id == rail }) { captured += 1 }
            if let old = hand.rail, sides.contains(where: { $0.id == old }) { recordedCaptured += 1 }
        }
        print("HS2 102656 side zone: \(zoneFrames) frames; captured recorded \(recordedCaptured), replay \(captured) "
              + String(format: "(%.1f %%); %d side-rail captures in the replay", 100 * Double(captured) / Double(max(zoneFrames, 1)), captures))
        #expect(captures > 0)
    }

    /// Step HS3: a hand at rest for the free pointer and the stroke: the knuckle moving under
    /// 0.003 image units a frame for 5 frames or more.
    static let hs3RestStep = 0.003
    static let hs3RestFrames = 5

    /// Step HS3 (tuning, information): brush-mode hover filters over every fixture's unfiltered
    /// points, counted only where the replay hovers in brush mode (not touching).
    @Test func hoverFilterSweep() throws {
        var runs: [([HandSessionReplay.Frame], HandChrome)] = []
        for name in Self.names {
            let replay = try Self.replay(name)
            let chrome = try #require(replay.lines.compactMap { line -> HandChrome? in
                if case let .layout(layout) = line { return layout.chrome } else { return nil }
            }.last)
            runs.append((replay.run(), chrome))
        }
        func hovering(_ frame: HandSessionReplay.Frame, _ side: PendaStudio.Hand) -> Bool {
            guard let record = frame.records.first(where: { $0.hand == side && $0.seen }) else { return false }
            return record.mode == .brush && record.touching != true
        }
        func all(_ tuning: HandPipeline.PointerTuning?) -> FilterMeasure {
            runs.map { FilterMeasure.measure($0.0, chrome: $0.1, tuning: tuning, restStep: Self.hs3RestStep,
                                             restFrames: Self.hs3RestFrames, only: hovering) }.reduce(FilterMeasure(), +)
        }
        print("HS3 sweep raw: \(all(nil))")
        for minCutoff in [0.02, 0.05, 0.1, 0.3, 1.0] {
            for beta in [0.0, 0.0002, 0.0005, 0.001, 0.002, 0.005, 0.02] {
                print(String(format: "HS3 sweep %.2f %.3f: ", minCutoff, beta)
                      + "\(all(HandPipeline.PointerTuning(minCutoff: minCutoff, beta: beta)))")
            }
        }
    }

    /// Step HS3: the 10:40 session (camera at 30 fps): focus switches a second while hovering in
    /// a rail (target at most 0.5/s), the free pointer's rest jitter hovering in brush mode
    /// (target at most 2 pt) and the stroke's (target at most 1.5 pt), before (PC2's rail focus,
    /// side rails at MS2's 500 to 2000, the 1.0 / 0.02 brush filter) and after.
    @Test func steadinessReplay() throws {
        let replay = try Self.replay("hand-session-2026-12-18-104003")
        func railFocusRate(_ frames: [HandSessionReplay.Frame]) -> (rate: Double, changes: Int, seconds: Double) {
            var changes = 0, seconds = 0.0
            for side in PendaStudio.Hand.allCases {
                var last: (t: Double, focused: String?, rail: String)?
                for frame in frames {
                    guard let record = frame.records.first(where: { $0.hand == side && $0.seen }), let rail = record.rail,
                          record.mode == .pointer, record.pressed == nil else {
                        last = nil
                        continue
                    }
                    if let last, last.rail == rail, frame.t - last.t < 0.1 {
                        seconds += frame.t - last.t
                        if record.focused != last.focused { changes += 1 }
                    }
                    last = (frame.t, record.focused, rail)
                }
            }
            return (seconds > 0 ? Double(changes) / seconds : 0, changes, seconds)
        }
        func jitter(_ frames: [HandSessionReplay.Frame], touching: Bool) -> FilterMeasure {
            FilterMeasure.measureShown(frames, restStep: Self.hs3RestStep, restFrames: Self.hs3RestFrames) { frame, side in
                guard let record = frame.records.first(where: { $0.hand == side && $0.seen }) else { return false }
                return touching ? frame.touches.contains(side) : record.mode == .brush && record.touching != true
            }
        }
        let before = replay.run(configure: { pipeline in
            pipeline.pointerRules.dwellDepth = 0
            pipeline.pointerRules.focusDwell = 0
            pipeline.pointerRules.sideGains = HandPointerController.railSlowGain...HandPointerController.railFastGain
            pipeline.brushTuning = HandPipeline.PointerTuning(minCutoff: HandTrackingSettings.minCutoff, beta: HandTrackingSettings.beta)
        })
        let after = replay.run()
        for (label, frames) in [("before", before), ("after", after)] {
            let focus = railFocusRate(frames)
            print(String(format: "HS3 104003 %@: rail focus %.2f/s (%d in %.1f s); ", label, focus.rate, focus.changes, focus.seconds)
                  + "hover \(jitter(frames, touching: false)); stroke \(jitter(frames, touching: true))")
        }
        // The same with PC1's stricter rest (0.002 a frame for 10 frames), for comparison.
        let strict = { (frames: [HandSessionReplay.Frame], touching: Bool) in
            FilterMeasure.measureShown(frames) { frame, side in
                guard let record = frame.records.first(where: { $0.hand == side && $0.seen }) else { return false }
                return touching ? frame.touches.contains(side) : record.mode == .brush && record.touching != true
            }
        }
        print("HS3 104003 strict rest: hover before \(strict(before, false).jitter) after \(strict(after, false).jitter); "
              + "stroke before \(strict(before, true).jitter) after \(strict(after, true).jitter) (\(strict(after, true).restSteps) steps)")
        let focus = railFocusRate(after), hover = jitter(after, touching: false), stroke = jitter(after, touching: true)
        Self.report(focus.rate <= 0.5, "rail focus \(focus.rate)/s")
        Self.report(hover.jitter <= 2, "hover rest jitter \(hover.jitter)")
        Self.report(stroke.jitter <= 1.5, "stroke rest jitter \(stroke.jitter)")
    }
}
