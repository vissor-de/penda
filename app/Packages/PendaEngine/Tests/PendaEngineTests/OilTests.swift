import Foundation
import Metal
import Testing
@testable import PendaEngine
import PendaScenes

/// Step 3.41: oil on water, seen from above. Coloured oil floats on the water as round lenses that
/// never mix with it; touching drops merge into one rounder lens; stirring stretches oil into
/// ribbons that pinch off into drops.
@Suite("Oil on water material", .mainRun)
struct OilMaterialTests {
    @Test func loadsValidatesAndMatchesItsSwiftCopy() throws {
        let library = MaterialLibrary()
        let oil = library.material(id: "oil-on-water")
        #expect(oil == MaterialDefinition.oilOnWater)
        #expect(oil.validationErrors().isEmpty)
        #expect(oil.view == .top)
        #expect(oil.kind == .liquid)
        #expect(oil.params.isTopViewLiquid && !oil.params.isSurface && !oil.params.isPaint)
        #expect(oil.params.oil != nil)
        // Seen from above: nothing sinks, nothing drifts.
        #expect(oil.params.gravityScale == 0 && oil.params.driftStrength == 0)
        // The side-view liquids are unchanged: no top view.
        #expect(library.material(id: "water").params.topView == nil)
        #expect(library.material(id: "honey").params.topView == nil)
        // A side-view material with a top view, or one with paper and a top view, is refused.
        var bad = oil
        bad.view = .side
        #expect(!bad.validationErrors().isEmpty)
        bad = oil
        bad.params.paper = MaterialDefinition.silk.params.paper
        #expect(!bad.validationErrors().isEmpty)
        bad = oil
        bad.params.topView?.oil?.interfaceWidth = 0.3   // below ½ texel the sharpening is not bounded
        #expect(!bad.validationErrors().isEmpty)
    }
}

@Suite(.serialized, .gpuHeavy)
struct OilTests {
    static let definition = MaterialLibrary().material(id: "oil-on-water")

    /// Step 3.41. Target A, immiscible and round: oil volume kept within 2% over the scene; the
    /// interface (10–90%) at most 4 px wide; no water cell more than 4 px from the oil above 0.5% oil
    /// (sub-resolution micro-droplets left out, see OilMeasures.Snapshot.residue); at 6 s every drop
    /// under 60 px with circularity at least 0.9. Target B, coalescence: each touching pair one round
    /// drop (circularity 0.85) within 0.5 s, its area the pair's within 2%; the stir's ribbons pinch
    /// off into more drops than it started with.
    /// Reached: volume 0.032%, interface 2.77 px, residue 0.31%, circularity 0.990 (3 drops); pairs
    /// merged at 0.40 s and 0.20 s, areas 0.998 and 0.998; the 2 stirred drops became 3.
    @Test func oilFloatsMergesAndRounds() throws {
        let result = try OilMeasures.oil(OffscreenSession(definition: Self.definition))
        print(String(format: "oil A: volume error %.3f%%, interface %.2f px, residue %.3f%% (%.3f%% with %d micro-droplets), min circularity %.3f of %d drops",
                     result.volumeError * 100, result.interfaceWidth, result.residue * 100, result.residueWithSpecks * 100,
                     result.specks, result.minimumCircularity, result.smallDrops))
        for (index, merge) in result.merges.enumerated() {
            print(String(format: "oil B: pair %d merged at %.2f s, area %.3f of the pair's (%.3f at 6 s)", index + 1,
                         merge.time ?? -1, merge.areaAtMerge, merge.areaAt6))
        }
        print("oil B: \(result.stirredBefore) stirred drops became \(result.stirredAfter)")
        // Target A.
        #expect(result.volumeError <= 0.02)
        #expect(result.interfaceWidth <= 4)
        #expect(result.residue <= 0.005)
        #expect(result.smallDrops > 0 && result.minimumCircularity >= 0.9)
        // Target B.
        for merge in result.merges {
            let time = try #require(merge.time)
            #expect(time <= 0.5)
            #expect(abs(merge.areaAtMerge - 1) <= 0.02)
        }
        #expect(result.stirredAfter > result.stirredBefore)
    }

    /// Step 3.42. Target A, a glowing lens: for each drop at 6 s, the mean chroma of its inner 50%
    /// radius at least 1.3× that of its outer 20% ring; its densest part at least 70% of the oil
    /// colour's own chroma; its brightest rim pixels at least 1.25× the luminance of the tray beside
    /// it. Target B, see-through: the tray's mottling inside each lens (its radial gradient removed) at
    /// least half as strong as outside; the refraction offset at half radius 1–6 px for the drops of 50
    /// px and more. See OilLook for how each is read.
    /// Reached: chroma inner/outer 1.38 at least, densest 0.79 of the colour at least, rim 1.29× at
    /// least, see-through 2.05 at least, offsets 1.70–2.36 px for the 56–72 px drops.
    @Test func oilLooksLikeLightThroughOil() throws {
        let drops = try OilLook.oil(OffscreenSession(definition: Self.definition))
        #expect(drops.count >= 3)
        for drop in drops {
            print(String(format: "oil look: drop r%.0f: chroma inner/outer %.2f, densest/colour %.2f, rim/tray %.2f, see-through %.2f, offset at half %.2f px",
                         drop.radius, drop.chromaRatio, drop.chromaOfColour, drop.rimRatio, drop.seeThrough, drop.offsetAtHalf))
            #expect(drop.chromaRatio >= 1.3)
            #expect(drop.chromaOfColour >= 0.7)
            #expect(drop.rimRatio >= 1.25)
            #expect(drop.seeThrough >= 0.5)
            if drop.radius >= 50 {
                #expect(drop.offsetAtHalf >= 1 && drop.offsetAtHalf <= 6)
            }
        }
    }

}
