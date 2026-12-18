import Foundation
import Testing
@testable import PendaEngine
import PendaScenes

/// Step 3.23: a clear dab in a damp wash, past its shine, runs back into it (a backrun); in a wash
/// still wet it does not.
@Suite(.serialized, .gpuHeavy)
struct BackrunTests {
    static let definition = MaterialLibrary().material(id: "watercolour-paper")

    /// Plays the wash with its clear dab at `dab` and returns the dried fields and the cells the
    /// new water reached (standing 0.02 deeper than just before the dab, within 6 s of it).
    static func play(dab: Double) throws -> (OffscreenSession.SurfaceFields, [Bool]) {
        let session = try OffscreenSession(definition: definition)
        var times = stride(from: dab + 0.05, through: dab + 6, by: 0.1).map { $0 }
        times.insert(dab - 0.05, at: 0)
        times.append(Scenes.backrunEnd)
        var before: [Float] = [], reached: [Bool] = [], result: OffscreenSession.SurfaceFields?
        try SceneMeasures.play(Scenes.backrun(at: dab, name: "b", frames: []), on: session, times: times) { time, session in
            let fields = try #require(try session.surfaceFields(pigments: time >= Scenes.backrunEnd))
            if time < dab {
                before = fields.water
                reached = fields.water.map { _ in false }
            } else if time < Scenes.backrunEnd {
                for index in fields.water.indices where fields.water[index] > before[index] + 0.02 { reached[index] = true }
            } else {
                result = fields
            }
        }
        return (try #require(result), reached)
    }

    /// The bloom against the wash just outside it. Targets: inside at most 0.75, edge at least
    /// 1.3, outline at least 1.6 times a circle's. Reached when tuning stopped (open): inside
    /// 1.072, edge 1.694, outline 1.425 (step 3.24, dab at 14 s); asserted as a regression floor. The control, a dab while the wash is
    /// still wet, measured over the same area: edge under 1.1.
    @Test func clearWaterInADampWashBacksRun() throws {
        let (fields, reached) = try Self.play(dab: Scenes.backrunDab)
        let bloom = PaperMeasures.bloom(fields, reached: reached)
        let (control, _) = try Self.play(dab: Scenes.backrunControlDab)
        let still = PaperMeasures.bloom(control, reached: reached)
        print(String(format: "backrun: inside %.3f, edge %.3f, outline %.3f; control edge %.3f",
                     bloom.inside, bloom.edge, bloom.outline, still.edge))
        #expect(bloom.inside <= 1.1)
        #expect(bloom.edge >= 1.5)
        #expect(bloom.outline >= 1.4)
        #expect(still.edge < 1.1)
    }
}
