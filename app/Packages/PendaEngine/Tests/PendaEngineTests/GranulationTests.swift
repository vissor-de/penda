import Foundation
import Testing
@testable import PendaEngine
import PendaScenes

/// Step 3.22: wash edges without horizontal streaks, and granulating inks.
@Suite(.serialized, .gpuHeavy)
struct GranulationTests {
    static let definition = MaterialLibrary().material(id: "watercolour-paper")

    /// The dried glaze washes: the left and right quarters' outline as irregular as the top and
    /// bottom ones (0.8 to 1.25 times), the whole outline 1.15 to 1.6 times a circle's.
    @Test func washEdgesHaveNoStreaks() throws {
        let session = try OffscreenSession(definition: Self.definition)
        try SceneMeasures.play(Scenes.glaze, on: session, times: [32]) { _, session in
            let fields = try #require(try session.surfaceFields(pigments: true))
            for slot in [0, 2] {
                let grid = PaperMeasures.settled(fields, slot: slot)
                let edge = PaperMeasures.directionalIrregularity(grid)
                let outline = PaperMeasures.irregularity(grid)
                print(String(format: "glaze ink %d: sides %.3f, top and bottom %.3f, ratio %.3f; outline %.3f",
                             slot + 1, edge.sides, edge.ends, edge.sides / edge.ends, outline))
                #expect(edge.sides / edge.ends >= 0.8 && edge.sides / edge.ends <= 1.25)
                #expect(outline >= 1.15 && outline <= 1.6)
            }
        }
    }

    /// Ultramarine and raw sienna settle into the paper's valleys (correlation at least 0.35),
    /// alizarin does not (under 0.1).
    @Test func granulatingInksFollowTheTooth() throws {
        #expect(Self.definition.inks.map(\.granulates) == [true, false, true, false])
        let session = try OffscreenSession(definition: Self.definition)
        try SceneMeasures.play(Scenes.granulation, on: session, times: [20]) { _, session in
            let fields = try #require(try session.surfaceFields(pigments: true))
            let paper = try #require(try session.paperHeight())
            var correlations: [Double] = []
            for (slot, centre) in Scenes.granulationCentres.enumerated() {
                correlations.append(PaperMeasures.granulation(fields, heights: paper.heights, slot: slot, centre: centre, radius: 150))
            }
            print(String(format: "granulation: ultramarine %.3f, alizarin %.3f, raw sienna %.3f",
                         correlations[0], correlations[1], correlations[2]))
            #expect(correlations[0] >= 0.35)
            #expect(abs(correlations[1]) < 0.1)
            #expect(correlations[2] >= 0.35)
        }
    }
}
