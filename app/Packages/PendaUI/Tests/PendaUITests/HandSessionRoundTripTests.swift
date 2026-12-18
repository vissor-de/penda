import CoreGraphics
import Foundation
import PendaStudio
import Testing

/// Step HR1: a synthetic session written by the recorder (a hand hovers Undo, pinches, lets go),
/// read back and replayed through the real pipeline: the tap lands on the same frame.
@MainActor
struct HandSessionRoundTripTests {
    static let undo = HandChrome.Target(id: "toolbar.undo", frame: CGRect(x: 420, y: 24, width: 44, height: 44))
    static let toolbar = CGRect(x: 400, y: 20, width: 480, height: 52)
    static let chrome = HandChrome(canvas: CGRect(x: 104, y: 92, width: 1072, height: 604),
                                   handArea: CGRect(x: 24, y: 24, width: 1232, height: 672), regions: [toolbar],
                                   targets: [undo], view: CGRect(x: 0, y: 0, width: 1280, height: 720))

    /// The session's file: kept in the temp folder so the summary script can read it.
    static var url: URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "penda-hand-sessions", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "round-trip.jsonl")
    }

    /// The camera point (Vision's image space, mirrored) over window point `p` in the hand area.

    /// Every point on the 4-decimal grid the file keeps, so the replay sees what was recorded.
    static func rounded(_ pose: HandPose) -> HandPose {
        func r(_ v: SIMD2<Double>) -> SIMD2<Double> { ((v * 10_000).rounded(.toNearestOrAwayFromZero)) / 10_000 }
        return HandPose(hand: pose.hand, thumbTip: r(pose.thumbTip), indexTip: r(pose.indexTip), indexKnuckle: r(pose.indexKnuckle),
                        littleKnuckle: r(pose.littleKnuckle), wrist: r(pose.wrist), middleTip: pose.middleTip.map(r),
                        middleKnuckle: pose.middleKnuckle.map(r))
    }

    /// Records the synthetic session with the app's recorder and returns the file.
    static func record() async throws -> URL {
        let settings = HandTrackingSettings()
        let recorder = HandSessionRecorder()
        let url = url
        try? FileManager.default.removeItem(at: url)
        recorder.start(url: url, header: HandSession.Header(app: "1.0.0 (100)", date: Date(timeIntervalSince1970: 1_800_000_000),
                                                            settings: settings, displayScale: 2)) {}
        var pipeline = HandPipeline()
        pipeline.settings = settings
        pipeline.chrome = chrome
        pipeline.recordsFrames = true
        let start = 5000.0
        // The hand rising from the canvas onto Undo (0.5 s); hover (0.3 s), pinch (0.2 s), open (0.4 s).
        let low = CGPoint(x: undo.centre.x, y: 400)
        var frames: [(SIMD2<Double>, Double)] = []
        for i in 0..<30 {
            let y = low.y + (undo.centre.y - low.y) * Double(i) / 29
            frames.append((TipHand.tip(CGPoint(x: low.x, y: y), chrome: chrome), 1))
        }
        let onUndo = TipHand.tip(undo.centre, chrome: chrome)
        for _ in 0..<18 { frames.append((onUndo, 1)) }
        for _ in 0..<12 { frames.append((onUndo, 0.1)) }
        for _ in 0..<24 { frames.append((onUndo, 1)) }
        for (i, (tip, ratio)) in frames.enumerated() {
            let time = start + Double(i) / 60
            let pose = rounded(TipHand.pose(tip, pinch: ratio))
            _ = pipeline.process(HandFrame(time: time, poses: [pose]))
            recorder.frame(time: time, window: CGSize(width: 1280, height: 720), zoomPercent: 100, chrome: chrome,
                           hands: pipeline.frameRecord, events: pipeline.takePointerEvents(), misses: pipeline.takeMisses(),
                           gesture: pipeline.takeGestureEvents())
        }
        let saved = await withCheckedContinuation { continuation in
            recorder.stop { continuation.resume(returning: $0) }
        }
        return try #require(saved)
    }

    @Test func replayTapsUndoOnTheRecordedFrame() async throws {
        let url = try await Self.record()
        let replay = try HandSessionReplay(url: url)
        #expect(replay.header?.app == "1.0.0 (100)")
        let frames = replay.run()
        #expect(frames.count == 84)
        let recordedTap = frames.firstIndex { $0.recorded.events.contains("tap toolbar.undo") }
        let replayedTap = frames.firstIndex { $0.events.contains("tap toolbar.undo") }
        #expect(recordedTap != nil)
        #expect(replayedTap == recordedTap)
        let mismatched = frames.filter { !$0.matches }
        #expect(mismatched.isEmpty, "\(mismatched.prefix(3).map(\.differences))")
        // It hovered Undo in pointer mode before pinching.
        #expect(frames[recordedTap! - 20].recorded.hands.first?.focused == "toolbar.undo")
        #expect(frames[recordedTap! - 20].recorded.hands.first?.mode == .pointer)
    }

    @Test func fileIsOneObjectALineWithFourDecimals() async throws {
        let url = try await Self.record()
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.first?.hasPrefix("{\"type\":\"header\",\"version\":1,") == true)
        #expect(lines[1].hasPrefix("{\"type\":\"layout\",\"t\":0,"))
        #expect(lines.last?.hasPrefix("{\"type\":\"footer\"") == true)
        #expect(lines.last?.hasSuffix("\"frames\":84}") == true)
        #expect(!lines.contains { $0.contains("\"marker\"") })
        for line in lines {
            #expect((try? JSONSerialization.jsonObject(with: Data(line.utf8))) != nil)
            // No number has more than 4 decimals.
            #expect(line.range(of: #"\.\d{5,}"#, options: .regularExpression) == nil)
        }
        #expect(HandSession.number(0.123456) == "0.1235")
        #expect(HandSession.number(12.0) == "12")
        #expect(HandSession.number(-0.00001) == "0")
        #expect(HandSessionWriter.fileName(for: Date(timeIntervalSince1970: 0)).range(of: #"^hands-\d{4}-\d{2}-\d{2}-\d{6}\.jsonl$"#,
                                                                                     options: .regularExpression) != nil)
    }

    @Test func lostHoldAndEmptyPinchAreLogged() {
        var pipeline = HandPipeline()
        // HC2: a pointing hand focuses the nearest target of its region, so "no target" is a pinch
        // over a region with no target. MS1: a region with no target makes no rail and captures
        // nothing, so this part runs with the rails off (PC2's pointer).
        var empty = Self.chrome
        empty.targets = []
        pipeline.chrome = empty
        pipeline.railsEnabled = false
        var misses: [String] = []
        var t = 0.0
        func step(_ point: CGPoint?, _ ratio: Double) {
            let chrome = pipeline.chrome ?? Self.chrome
            let poses = point.map { [TipHand.pose(at: $0, chrome: chrome, pinch: ratio)] } ?? []
            _ = pipeline.process(HandFrame(time: 100 + t, poses: poses))
            // HD1's calibration events ride along; this test is about the pinches.
            misses += pipeline.takeMisses().filter { !$0.hasPrefix("calibration") }
            t += 1.0 / 60
        }
        // Pinch with nothing to press.
        for _ in 0..<30 { step(CGPoint(x: 700, y: 46), 1) }
        for _ in 0..<6 { step(CGPoint(x: 700, y: 46), 0.1) }
        for _ in 0..<12 { step(CGPoint(x: 700, y: 46), 1) }
        #expect(misses == ["no target"])
        // Hold Undo (the top rail captures the hand on it), then the hand goes for 400 ms.
        pipeline.chrome = Self.chrome
        pipeline.railsEnabled = true
        for _ in 0..<30 { step(CGPoint(x: 442, y: 46), 1) }
        for _ in 0..<6 { step(CGPoint(x: 442, y: 46), 0.1) }
        for _ in 0..<24 { step(nil, 1) }
        #expect(misses == ["no target", "lost toolbar.undo"])
    }

    @Test func offRecordsNothing() {
        let recorder = HandSessionRecorder()
        recorder.frame(time: 1, window: .zero, zoomPercent: 100, chrome: Self.chrome, hands: [], events: [.tap("a")], gesture: [])
        #expect(!recorder.isRecording)
        var pipeline = HandPipeline()
        _ = pipeline.process(HandFrame(time: 1, poses: [HandPose.make(.right, index: SIMD2(0.5, 0.5), palm: 0.08, pinch: 1)]))
        #expect(pipeline.frameRecord.isEmpty)
    }

    // MARK: Automatic sessions (HR2)

    static func tempFolder(_ name: String) -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "penda-hr2-\(name)", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func shortSessionIsDiscarded() async throws {
        let folder = Self.tempFolder("short")
        let recorder = HandSessionRecorder()
        let url = folder.appending(path: "hands-2026-12-17-120000.jsonl")
        recorder.start(url: url, header: HandSession.Header(app: "t", date: Date(), settings: HandTrackingSettings(), displayScale: 2)) {}
        for i in 0..<90 {  // 1.5 s
            recorder.frame(time: 10 + Double(i) / 60, window: .zero, zoomPercent: 100, chrome: Self.chrome, hands: [], events: [], gesture: [])
        }
        let kept = await withCheckedContinuation { continuation in
            recorder.stop(minimumLength: 2, keepNewest: 20) { continuation.resume(returning: $0) }
        }
        #expect(kept == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func longSessionKeptAndWaitFinishesFirst() throws {
        let folder = Self.tempFolder("long")
        let recorder = HandSessionRecorder()
        let url = folder.appending(path: "hands-2026-12-17-120000.jsonl")
        recorder.start(url: url, header: HandSession.Header(app: "t", date: Date(), settings: HandTrackingSettings(), displayScale: 2)) {}
        for i in 0..<150 {  // 2.5 s
            recorder.frame(time: 10 + Double(i) / 60, window: .zero, zoomPercent: 100, chrome: Self.chrome, hands: [], events: [], gesture: [])
        }
        // As at quit: the file is complete when stop returns.
        recorder.stop(minimumLength: 2, keepNewest: 20, wait: true)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.split(separator: "\n").last?.hasPrefix("{\"type\":\"footer\",\"t\":2.4833,\"frames\":150") == true)
    }

    @Test func pruneKeepsNewestTwentySessionsOnly() throws {
        let folder = Self.tempFolder("prune")
        let names = (1...25).map { String(format: "hands-2026-12-%02d-120000.jsonl", $0) }
        for name in names + ["notes.txt", "hands-old.txt", "other.jsonl"] {
            FileManager.default.createFile(atPath: folder.appending(path: name).path, contents: Data("x".utf8))
        }
        HandSessionRecorder.prune(folder: folder, keepNewest: 20)
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        #expect(left == Set(names.suffix(20) + ["notes.txt", "hands-old.txt", "other.jsonl"]))
    }

    /// The summary script reports a pinch in pointer mode that came to nothing as problem a.
    @Test func summaryFindsAPinchThatDidNothing() throws {
        let folder = Self.tempFolder("summary")
        let url = folder.appending(path: "hands-2026-12-17-120000.jsonl")
        let writer = try HandSessionWriter(url: url)
        var lines: [HandSession.Line] = [
            .header(HandSession.Header(app: "t", date: Date(timeIntervalSince1970: 0), settings: HandTrackingSettings(), displayScale: 2)),
            .layout(HandSession.Layout(t: 0, window: CGSize(width: 1280, height: 720), zoomPercent: 100, chrome: Self.chrome)),
        ]
        func hand(pinch: HandDebugState.Pinch, held: Bool, ratio: Double) -> HandSession.HandRecord {
            HandSession.HandRecord(hand: .right, seen: true, pose: nil, pinchRatio: ratio, pinch: pinch, held: held, mode: .pointer,
                                   window: CGPoint(x: 442, y: 46), canvas: SIMD2(0.3, 0), focused: "toolbar.undo",
                                   pressed: nil, dragging: false)
        }
        // Hover 1 s, pinched 0.3 s with nothing pressed and no event, open 1 s.
        for i in 0..<138 {
            let t = Double(i) / 60
            let pinched = i >= 60 && i < 78
            lines.append(.frame(HandSession.Frame(t: t, hands: [hand(pinch: pinched ? .pinched : .open, held: pinched,
                                                                     ratio: pinched ? 0.1 : 1)],
                                                  events: [], gesture: [])))
        }
        lines.append(.footer(t: 137.0 / 60, frames: 138))
        try writer.write(lines)
        try writer.close()

        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../../scripts/hand-session-summary.py")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.standardizedFileURL.path, folder.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(output.contains("a) pinch did nothing"), "\(output)")
        #expect(output.contains("   1.000  a) pinch did nothing"), "\(output)")
        #expect(output.contains("pinch did nothing: 1"), "\(output)")
        #expect(output.contains("length 2.283 s"), "\(output)")
    }

    /// QL1: frames carry the renderer's quality tier and render scale on the first frame and
    /// whenever either changes; the summary prints the timeline.
    @Test func qualityIsRecordedWhenItChanges() async throws {
        let frame = HandSession.Frame(t: 1, hands: [], events: [], gesture: [], quality: HandSession.Quality(tier: .balanced, scale: 0.51))
        let line = HandSession.encode(.frame(frame))
        #expect(line.hasSuffix(",\"quality\":{\"tier\":\"balanced\",\"scale\":0.51}}"), "\(line)")
        #expect(HandSession.decode(line) == .frame(frame))
        #expect(!HandSession.encode(.frame(HandSession.Frame(t: 1, hands: [], events: [], gesture: []))).contains("quality"))

        let folder = Self.tempFolder("quality")
        let url = folder.appending(path: "hands-2026-12-18-120000.jsonl")
        let recorder = HandSessionRecorder()
        recorder.start(url: url, header: HandSession.Header(app: "t", date: Date(timeIntervalSince1970: 0),
                                                            settings: HandTrackingSettings(), displayScale: 2)) {}
        let qualities: [HandSession.Quality] = [.init(tier: .high, scale: 0.51), .init(tier: .high, scale: 0.51),
                                                .init(tier: .balanced, scale: 0.51), .init(tier: .balanced, scale: 0.51),
                                                .init(tier: .balanced, scale: 0.85)]
        for (i, quality) in qualities.enumerated() {
            recorder.frame(time: 100 + Double(i), window: CGSize(width: 1280, height: 720), zoomPercent: 100, chrome: Self.chrome,
                           hands: [], events: [], gesture: [], quality: quality)
        }
        let saved = await withCheckedContinuation { continuation in recorder.stop { continuation.resume(returning: $0) } }
        let file = try #require(saved)
        let written = try HandSessionReplay(url: file).lines.compactMap { line -> HandSession.Quality?? in
            if case let .frame(frame) = line { return .some(frame.quality) } else { return nil }
        }
        #expect(written == [qualities[0], nil, qualities[2], nil, qualities[4]])
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../../scripts/hand-session-summary.py")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.standardizedFileURL.path, file.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(output.contains("Quality (tier, render scale)\n     0.000  high 0.510\n     2.000  balanced 0.510\n     4.000  balanced 0.850"),
                "\(output)")
    }

    /// HB1: each hand record carries its mode (no zone), the header the mode constants and each
    /// hand's vertical range; the summary prints the time in each mode, every switch, and a mode
    /// held under 300 ms as problem j.
    @Test func modesAreRecordedAndSummarised() throws {
        let record = HandSession.HandRecord(hand: .right, seen: true, pose: nil, pinchRatio: 1, pinch: .open, held: false, mode: .pointer,
                                            window: CGPoint(x: 10, y: 20), canvas: SIMD2(0, 0), focused: nil, pressed: nil,
                                            dragging: false)
        let line = HandSession.encode(.frame(HandSession.Frame(t: 1, hands: [record], events: [], gesture: [])))
        #expect(line.contains("\"mode\":\"pointer\"") && !line.contains("zone") && !line.contains("knuckleY"))
        if case let .frame(frame)? = HandSession.decode(line) {
            #expect(frame.hands.first?.mode == .pointer)
        } else {
            Issue.record("no frame")
        }
        let header = HandSession.encode(.header(HandSession.Header(app: "t", date: Date(timeIntervalSince1970: 0),
                                                                   settings: HandTrackingSettings(), displayScale: 2)))
        #expect(header.contains("\"regionGrowth\":24,\"regionLeave\":96,\"leaveDelay\":0.3,\"dropoutHold\":0.25"), "\(header)")
        #expect(header.contains("\"vertical\":{\"left\":[0.12,0.66],\"right\":[0.12,0.66]}"), "\(header)")
        #expect(!header.contains("navEnter") && !header.contains("heights"))

        let folder = Self.tempFolder("modes")
        let url = folder.appending(path: "hands-2026-12-17-120000.jsonl")
        let writer = try HandSessionWriter(url: url)
        var lines: [HandSession.Line] = [
            .header(HandSession.Header(app: "t", date: Date(timeIntervalSince1970: 0), settings: HandTrackingSettings(), displayScale: 2)),
            .layout(HandSession.Layout(t: 0, window: CGSize(width: 1280, height: 720), zoomPercent: 100, chrome: Self.chrome)),
        ]
        // Paint 1 s, navigate 0.2 s, paint 1 s: two switches, the navigate run a flip.
        for i in 0..<132 {
            let navigating = i >= 60 && i < 72
            var hand = record
            hand.mode = navigating ? .pointer : .brush
            hand.focused = nil
            // HZ2: a pinch in empty space while navigating.
            if i >= 64 && i < 68 { hand.pinch = .pinched }
            lines.append(.frame(HandSession.Frame(t: Double(i) / 60, hands: [hand], events: [], gesture: [])))
        }
        lines.append(.footer(t: 131.0 / 60, frames: 132))
        try writer.write(lines)
        try writer.close()
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../../scripts/hand-session-summary.py")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.standardizedFileURL.path, url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(output.contains("right: pointer 0.200 s, brush 1.983 s, 2 switch(es)"), "\(output)")
        #expect(output.contains("   1.000  brush -> pointer") && output.contains("   1.200  pointer -> brush"), "\(output)")
        #expect(output.contains("j) mode flip under 300 ms: 1"), "\(output)")
        #expect(output.contains("pinch in empty space: 1"), "\(output)")
        // Pointer-mode frames show the pointer's distance to the nearest target (Undo's frame).
        #expect(output.contains("  reach  events"), "\(output)")
        // The pointer's range, and the targets it never came over.
        #expect(output.contains("pointer x 10 to 10, y 20 to 20, 12 frames"), "\(output)")
        #expect(output.contains("never under the pointer: toolbar.undo (410 pt)"), "\(output)")
        #expect(output.contains("Vertical range (bottom, top)\n  left: 0.120, 0.660"), "\(output)")
    }

    /// HD1: the header's homes, each frame's size, r, range and touching, the calibration
    /// events, and the summary's distance section and problem l.
    @Test func distanceIsRecordedAndSummarised() throws {
        let homes: [Hand: HandHome] = [.right: HandHome(size: 0.25, position: SIMD2(0.5, 0.4))]
        let header = HandSession.encode(.header(HandSession.Header(app: "t", date: Date(timeIntervalSince1970: 0),
                                                                   settings: HandTrackingSettings(), displayScale: 2, homes: homes)))
        #expect(header.contains("\"home\":{\"right\":{\"size\":0.25,\"position\":[0.5,0.4]}}"), "\(header)")
        // HB1: each hand's vertical range at the start: the left with no home, the right from its home.
        #expect(header.contains("\"vertical\":{\"left\":[0.12,0.66],\"right\":[0.25,0.55]}"), "\(header)")
        if case let .header(decoded)? = HandSession.decode(header) {
            #expect(decoded.homes == homes)
        } else {
            Issue.record("no header")
        }
        var record = HandSession.HandRecord(hand: .right, seen: true, pose: nil, pinchRatio: 1, pinch: .open, held: false, mode: .brush,
                                            window: CGPoint(x: 10, y: 20), canvas: SIMD2(0.5, 0.5), focused: nil, pressed: nil,
                                            dragging: false, size: 0.25, ratio: 1, range: .good, touching: true)
        let line = HandSession.encode(.frame(HandSession.Frame(t: 1, hands: [record], events: ["calibration start right"], gesture: [])))
        #expect(line.contains("\"size\":0.25,\"r\":1,\"range\":\"good\",\"touching\":true,\"rail\":null,\"pull\":null}"), "\(line)")
        if case let .frame(frame)? = HandSession.decode(line) {
            let hand = frame.hands.first
            #expect(hand?.size == 0.25 && hand?.ratio == 1 && hand?.range == .good && hand?.touching == true)
            #expect(frame.events == ["calibration start right"])
        } else {
            Issue.record("no frame")
        }

        let folder = Self.tempFolder("distance")
        let url = folder.appending(path: "hands-2026-12-18-120000.jsonl")
        let writer = try HandSessionWriter(url: url)
        var lines: [HandSession.Line] = [.header(HandSession.Header(app: "t", date: Date(timeIntervalSince1970: 0),
                                                                    settings: HandTrackingSettings(), displayScale: 2, homes: homes))]
        // In range 1 s, too far 0.5 s, in range 1 s.
        for i in 0..<150 {
            let far = i >= 60 && i < 90
            record.ratio = far ? 0.6 : 1.0
            record.range = far ? .far : .good
            lines.append(.frame(HandSession.Frame(t: Double(i) / 60, hands: [record], events: [], gesture: [])))
        }
        lines.append(.footer(t: 149.0 / 60, frames: 150))
        try writer.write(lines)
        try writer.close()
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../../scripts/hand-session-summary.py")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.standardizedFileURL.path, url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(output.contains("right home: size 0.2500 at (0.500, 0.400)"), "\(output)")
        #expect(output.contains("right: r min 0.60, median 1.00, max 1.00; out of range 0.500 s"), "\(output)")
        #expect(output.contains("l) out of range: 1"), "\(output)")
        #expect(output.contains("right: far for 500 ms"), "\(output)")
        #expect(output.contains("  right: 0.250, 0.550"), "\(output)")
    }

    /// HZ3: a control held over 3 s with the pointer still is problem k.
    @Test func summaryFindsALongStillHold() throws {
        let folder = Self.tempFolder("long-hold")
        let url = folder.appending(path: "hands-2026-12-17-120000.jsonl")
        let writer = try HandSessionWriter(url: url)
        var lines: [HandSession.Line] = [
            .header(HandSession.Header(app: "t", date: Date(timeIntervalSince1970: 0), settings: HandTrackingSettings(), displayScale: 2)),
            .layout(HandSession.Layout(t: 0, window: CGSize(width: 1280, height: 720), zoomPercent: 100, chrome: Self.chrome)),
        ]
        // Undo held 3.5 s (from 0.5 s) with the pointer within 4 pt.
        for i in 0..<300 {
            let t = Double(i) / 60
            let held = t >= 0.5 && t < 4.0
            lines.append(.frame(HandSession.Frame(t: t, hands: [HandSession.HandRecord(
                hand: .right, seen: true, pose: nil, pinchRatio: held ? 0.1 : 1, pinch: held ? .pinched : .open, held: held,
                mode: .pointer, window: CGPoint(x: 870 + Double(i % 5), y: 50), canvas: SIMD2(0, 0), focused: "toolbar.undo",
                pressed: held ? "toolbar.undo" : nil, dragging: false)], events: [], gesture: [])))
        }
        lines.append(.footer(t: 299.0 / 60, frames: 300))
        try writer.write(lines)
        try writer.close()
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../../scripts/hand-session-summary.py")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.standardizedFileURL.path, url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(output.contains("k) hold longer than 3 s without movement: 1"), "\(output)")
        #expect(output.contains("right: toolbar.undo held 3.5 s, moving 4 pt"), "\(output)")
    }
}

