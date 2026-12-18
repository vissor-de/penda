import Foundation
@testable import PendaEngine
@testable import PendaScenes
import simd
import Testing

/// Step SA1: showcase scene files (docs/showcase/scenes, the author's format) play on the engine.
/// Every file reads and plans; seed 0 is the file exactly and other seeds stay near it; a small
/// file plays the same twice, marks the canvas, and another seed plays differently.
@Suite("ShowcaseScriptTests", .serialized, .gpuHeavy)
@MainActor
struct ShowcaseScriptTests {
    static let library = MaterialLibrary()
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../../../docs/showcase/scenes").standardizedFileURL

    static func files() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Two drops and a finger stir on oil on water, as a file would say it.
    static let small = """
    {"name":"sa1-small","material":"oil-on-water","base":"#0B0D12","seconds":2,"moments":[1,2],"seeds":2,
     "drops":[{"t":0.1,"x":0.4,"y":0.5,"r":0.08,"colour":"#E8C77A"},{"t":0.2,"x":0.6,"y":0.5,"r":0.06,"colour":"#A9C7E8"}],
     "strokes":[{"tool":"finger","width":0.1,"points":[[0.8,0.3,0.3],[1.0,0.5,0.5],[1.2,0.7,0.6]]}],
     "intent":"test"}
    """

    @Test func everyFileReadsAndPlans() throws {
        let files = try Self.files()
        #expect(files.count >= 11)
        for url in files {
            let script = try ShowcaseScript.load(url)
            _ = try script.material(in: Self.library)
            #expect(script.moments.allSatisfy { $0 <= script.seconds + 1e-9 }, "\(script.name)")
            #expect(script.strokes.allSatisfy { ShowcaseScript.tools.contains($0.tool) }, "\(script.name)")
            let plan = try script.plan(seed: 0, canvas: OffscreenSession.canvas)
            #expect(!plan.events.isEmpty || !plan.actions.isEmpty, "\(script.name) plans nothing")
        }
    }

    @Test func seedZeroIsTheFileAndOthersStayNear() throws {
        let script = try ShowcaseScript.load(Self.folder.appendingPathComponent("canvas-red-event.json"))
        let canvas = OffscreenSession.canvas
        let height = Float(canvas.height), width = Float(canvas.width)
        let exact = try script.plan(seed: 0, canvas: canvas).events.filter { $0.kind == .press }
        let moved = try script.plan(seed: 1, canvas: canvas).events.filter { $0.kind == .press }
        #expect(exact.count == script.strokes.count && moved.count == exact.count)
        var largest: Float = 0
        for (index, stroke) in script.strokes.enumerated() {
            let first = stroke.points[0]
            let file = SIMD2(Float(first[1]) * width, Float(first[2]) * height)
            #expect(simd_distance(SIMD2(exact[index].x, exact[index].y), file) < 1e-3)
            #expect(abs(exact[index].time - max(first[0], 0.001)) < 1e-9)
            largest = max(largest, simd_distance(SIMD2(moved[index].x, moved[index].y), file))
        }
        let limit = ShowcaseScript.jitter * height * Float(2).squareRoot()
        #expect(largest > 0.5 && largest <= limit + 1e-3, "seed 1 moved strokes up to \(largest) px (limit \(limit))")
    }

    @Test func aSmallFilePlaysTheSameTwiceAndSeedsDiffer() throws {
        let script = try JSONDecoder().decode(ShowcaseScript.self, from: Data(Self.small.utf8))
        let (material, notes) = try script.material(in: Self.library)
        #expect(notes.isEmpty)
        let inks = Self.library.material(id: script.material).inks
        func played(seed: Int) throws -> (hash: String, changed: Int) {
            let session = try OffscreenSession(material: material, inks: inks)
            session.setBaseColour(BaseColour.parse(script.base!)!)
            let empty = try session.render(width: 320, height: 180)
            var hash = "", changed = 0
            try script.play(seed: seed, on: session, times: [2]) { _, session in
                hash = try session.stateHash()
                let pixels = try session.render(width: 320, height: 180)
                for index in 0..<(320 * 180) {
                    let a = Float(Float16(bitPattern: pixels[index * 4 + 2])), b = Float(Float16(bitPattern: empty[index * 4 + 2]))
                    if abs(a - b) > 0.02 { changed += 1 }
                }
            }
            return (hash, changed)
        }
        let first = try played(seed: 0), again = try played(seed: 0), other = try played(seed: 1)
        print("SA1 small: seed 0 changed \(first.changed) of \(320 * 180) px")
        #expect(first.hash == again.hash)
        #expect(first.hash != other.hash)
        // The two drops cover about 1.7% of the canvas.
        #expect(first.changed > 320 * 180 / 100, "the drops should mark the canvas")
    }

    /// Step FX1: marbling drops from a scene file land (before, the file's burst of drops grew
    /// together, cut each other into thousands of operations and the earliest fell out of the 512 a
    /// frame draws). Tulips at its final moment changes well over a fifth of the frame.
    @Test func marblingSceneDropsLand() throws {
        let script = try ShowcaseScript.load(Self.folder.appendingPathComponent("marbling-tulips.json"))
        let (material, _) = try script.material(in: Self.library)
        let session = try OffscreenSession(material: material, inks: Self.library.material(id: script.material).inks)
        if let base = script.base, let hex = BaseColour.parse(base) { session.setBaseColour(hex) }
        let width = 640, height = 360
        let empty = try session.render(width: width, height: height)
        var changed = 0
        var operations = 0
        try script.play(seed: 0, on: session, times: [script.moments.last ?? script.seconds]) { _, session in
            operations = session.marbling?.operations.count ?? 0
            let pixels = try session.render(width: width, height: height)
            for index in 0..<(width * height) {
                let moved = (0..<3).contains { c in
                    abs(Float(Float16(bitPattern: pixels[index * 4 + c])) - Float(Float16(bitPattern: empty[index * 4 + c]))) > 0.01
                }
                if moved { changed += 1 }
            }
        }
        let share = Double(changed) / Double(width * height)
        print(String(format: "FX1 tulips: %.1f%% of pixels changed, %d operations unbaked", share * 100, operations))
        #expect(share > 0.2)
        #expect(operations <= 512)
    }
}
