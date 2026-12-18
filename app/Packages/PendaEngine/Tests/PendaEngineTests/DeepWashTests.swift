import Foundation
import Metal
import Testing
@testable import PendaEngine
import PendaScenes

/// Step 3.52: deep washes dry with no axis preference. The broad paper height that standing water
/// drains over was value noise blended with the separable quintic, whose contours run along the
/// grid's axes; a 0.2-deep wash draining into its hollows dried with nested, rounded-rectangle tide
/// lines. The same lattice values are now blended with a round Gaussian kernel (width 0.6 lattice
/// cells, gain 1.27). The per-wash front targets were retired (too noisy on flat-drying washes).
@Suite("Deep washes", .mainRun)
struct DeepWashTests {
    /// The drainage surface's gradient directions over the whole paper: 4th harmonic at most 3% on
    /// watercolour paper and 3.1% on rice paper (before 3.52: 46.06% and 45.36%).
    @Test func deepWashesDryWithoutAxes() throws {
        let library = MaterialLibrary()
        for (id, limit) in [("watercolour-paper", 0.03), ("rice-paper", 0.031)] {
            let harmonic = try DeepWashMeasures.flowHarmonic(on: OffscreenSession(definition: library.material(id: id)))
            print(String(format: "Deep wash drainage surface on %@: 4th harmonic %.2f%%", id, harmonic * 100))
            #expect(harmonic <= limit, "\(id)")
        }
    }

}
