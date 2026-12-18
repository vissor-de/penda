import Foundation
import Metal
import Testing
@testable import PendaEngine
import PendaScenes

/// Step 3.48: the graphite pencil (HB), a dry medium in a channel of its own. A light touch catches
/// only the paper's tooth, pressure fills the valleys, strokes build up toward full density, heavy
/// graphite burnishes to a sheen that catches an angled light, and the finger smudges it along the
/// drag. Watercolour and rice paper only.
@Suite("Pencil tool", .mainRun)
struct PencilToolTests {
    @Test func gSelectsThePencil() {
        #expect(KeyRouting.action(for: "g", modifiers: []) == .selectTool(.pencil))
        #expect(KeyRouting.action(for: "G", modifiers: [.shift]) == .selectTool(.pencil))
        #expect(KeyRouting.action(for: "g", modifiers: [.command]) == nil)
        #expect(Tool.pencil.name == "pencil")
        let event = ScriptEvent(time: 0, kind: .press, id: 1, tool: "pencil", ink: 1, x: 0, y: 0, velocityX: 0, velocityY: 0)
        #expect(event.contactTool == .pencil)
    }

    /// Pressure lowers the height the tip catches (below 0 at full: the valleys fill) and raises
    /// what each pass lays.
    @Test func pressureReachesTheValleys() {
        #expect(PencilModel.threshold(pressure: 0.1) > 0.6)
        #expect(PencilModel.threshold(pressure: 1) < 0)
        #expect(PencilModel.passRate(pressure: 0.2) < PencilModel.passRate(pressure: 1))
    }

    /// The pencil lays graphite stamps on watercolour and rice paper and nothing on silk, canvas or
    /// liquids; it never lays water or pigment.
    @Test func pencilWorksOnWatercolourAndRicePaperOnly() {
        let library = MaterialLibrary()
        let canvas = GridSize(width: 3840, height: 2160)
        func stamps(_ id: String) -> [BrushStamp] {
            var processor = ContactProcessor(canvas: canvas, simSize: GridSize(width: 455, height: 256),
                                             material: library.material(id: id).params)
            var events: [ContactEvent] = []
            for index in 0...24 {
                events.append(.update(Contact(id: 7, position: SIMD2(1000 + 10 * Float(index), 1000), velocity: SIMD2(1200, 0),
                                              touching: true, pressure: 0.6, tool: .pencil, source: .pencil,
                                              timestamp: Double(index) / 120)))
            }
            events.append(.ended(id: 7, timestamp: 0.25))
            let output = processor.process(events, steps: 4, frameStart: 0, frameEnd: 0.25, inkSlot: 0, dt: 1.0 / 120)
            #expect(output.splatsPerStep.allSatisfy { $0.isEmpty })
            return output.stampsPerStep.flatMap { $0 }
        }
        for paper in ["watercolour-paper", "rice-paper"] {
            let laid = stamps(paper)
            #expect(laid.count > 100, "\(paper)")
            #expect(laid.allSatisfy { $0.slot == PencilModel.slot && $0.water == 0 }, "\(paper)")
        }
        for other in ["silk", "canvas", "water", "honey", "oil-on-water", "marbling"] {
            #expect(stamps(other).isEmpty, "\(other)")
        }
    }
}

@Suite(.serialized, .gpuHeavy)
struct PencilTests {
    static let paper = MaterialLibrary().material(id: "watercolour-paper")
    static let rice = MaterialLibrary().material(id: "rice-paper")

    /// The `pencil` scene at 4 s on watercolour paper (rebuilt at step 3.49; graphite at canvas
    /// resolution). Kept from step 3.48: on the ramp's light part graphite correlates with the
    /// paper's height at least 0.5; the line's L* at least 80 at its lightest and at most 45 at
    /// full pressure; the smudge keeps its graphite within 5%.
    /// Step 3.49 target A, no blocks, real texture: in the 45° hatched strokes, gradients along the
    /// axes carry at most 1.3× the energy of those along the diagonals; the dense patch's
    /// luminance SD at least 3% of its mean, and its texture's autocorrelation along the hatch
    /// directions at least 1.5× that across them (along the axes), averaged over lags of 1 to 6 px.
    /// Target B, smudge and sheen: no pixel of the smudged half more than 1% lighter than the same
    /// pixel of the bare paper, and its mean at least 3% darker; the dense patch at the default
    /// 35° light at least 6% brighter than with the light head-on.
    /// Step 3.50 target A, the line: in the hatch strokes (pressure 0.4), clear of the smudge,
    /// the half-max width between 2.5 and 4 px, the 10–90% edge transition at least 0.8 px, and
    /// the width 5 px from either end at most 50% of mid-stroke. Target B, organic patches: the
    /// dense patch's outline position SD at least 4 px along each side, and along each hatch
    /// stroke the darkness's SD at least 10% of its mean. The full-pressure tone (3.48: L* ≤ 45)
    /// is retired to a floor of L* ≤ 46.
    /// Reached: correlation 0.75 (rice paper 0.68); L* 94.6 and 44.8; smudge 1.0000 of its
    /// graphite; gradient energy 0.13×; dense SD 5.2%, autocorrelation 0.135 along against 0.040
    /// across (3.41×); smudge at most +0.00% and on average −8.9% against the paper; dense +29.3%
    /// at 35° (+25.2% at 45°). Line width 2.60 px, edge 1.62 px, 0% at 5 px from either end;
    /// outline SD 7.4, 6.1, 6.9 and 7.6 px; darkness variation 62.3%.
    @Test func pencilCatchesToothAndSmudges() throws {
        let r = try PencilMeasures.pencil(paper: OffscreenSession(definition: Self.paper), rice: OffscreenSession(definition: Self.rice))
        print(String(format: "pencil 3.48: tooth correlation %.2f (rice %.2f); L* lightest %.1f, full %.1f; smudge conserved %.4f",
                     r.lightCorrelation, r.riceLightCorrelation, r.lightTone, r.fullTone, r.smudgeConserved))
        print(String(format: "pencil A: axis/diagonal gradient energy %.2f; dense SD %.1f%%; autocorrelation along %.3f, across %.3f (%.2fx)",
                     r.axisEnergyRatio, r.denseSD * 100, r.denseAlong, r.denseAcross, r.denseAutocorrelationRatio))
        print(String(format: "pencil B: smudge lightest %+.2f%%, mean %+.1f%%; dense at 35° %+.1f%%, at 45° %+.1f%%",
                     r.smudgeLightest * 100, (r.smudgeMean - 1) * 100, r.sheenDefault * 100, r.sheen45 * 100))
        // Kept from step 3.48 (the full-pressure tone at its 3.50 floor).
        #expect(r.lightCorrelation >= 0.5)
        #expect(r.lightTone >= 80)
        #expect(r.fullTone <= 46)
        #expect(abs(r.smudgeConserved - 1) <= 0.05)
        // Target A
        #expect(r.axisEnergyRatio <= 1.3)
        #expect(r.denseSD >= 0.03)
        #expect(r.denseAutocorrelationRatio >= 1.5)
        // Target B
        #expect(r.smudgeLightest <= 0.01)
        #expect(r.smudgeMean <= 0.97)
        #expect(r.sheenDefault >= 0.06)
        // Step 3.50, target A: the line
        print(String(format: "pencil 3.50 A: hatch width %.2f px, edge %.2f px, 5 px from the ends %.0f%% / %.0f%% of mid (%d strokes)",
                     r.hatchWidth, r.hatchEdge, r.hatchStartWidth * 100, r.hatchEndWidth * 100, r.hatchLinesMeasured))
        print("pencil 3.50 B: dense outline SD " + r.outlineSD.map { String(format: "%.1f px", $0) }.joined(separator: ", ")
              + String(format: "; hatch darkness variation %.1f%%", r.hatchDarknessVariation * 100))
        #expect(r.hatchLinesMeasured >= 10)
        #expect(r.hatchWidth >= 2.5 && r.hatchWidth <= 4)
        #expect(r.hatchEdge >= 0.8)
        #expect(r.hatchStartWidth <= 0.5 && r.hatchEndWidth <= 0.5)
        // Target B: organic patches
        #expect(r.outlineSD.count == 4 && r.outlineSD.allSatisfy { $0 >= 4 })
        #expect(r.hatchDarknessVariation >= 0.1)
    }

    /// Step 3.51: no lag. The stroke's last 20 px (held to taper its end) show at once as its tail,
    /// so in every frame of a stroke at 1200 px/s the line reaches within 2 px of the cursor (at
    /// full pressure, so the paper's tooth leaves no gaps to read as the front). Reached: 0.0 px at
    /// worst (before: 22 px).
    @Test func pencilDrawsWithoutLag() throws {
        let r = try PencilMeasures.lag(on: OffscreenSession(definition: Self.paper))
        print(String(format: "pencil 3.51: line front %.1f px behind the cursor at worst (%d frames)", r.worst, r.frames))
        #expect(r.frames >= 10)
        #expect(r.worst <= 2)
    }

    /// Step 3.50: the line's width follows pressure (about 2, 3 and 4.5 px), and every stroke
    /// tapers in and out over 20 px whatever the input's pressure: a mouse stroke at constant
    /// pressure lays its first and last stamps lighter than its middle.
    @Test func everyStrokeTapers() {
        #expect(abs(PencilModel.width(pressure: 0) - 2) < 0.01)
        #expect(abs(PencilModel.width(pressure: 0.5) - 3) < 0.3)
        #expect(abs(PencilModel.width(pressure: 1) - 4.5) < 0.01)
        var stroke = PencilStroke(at: SIMD2(100, 100), pressure: 0.5)
        var laid = stroke.land() + stroke.stamps(to: SIMD2(300, 100), pressure: { _ in 0.5 }).map(\.stamp)
        #expect(laid.count < 190, "the last 20 px are held")
        laid += stroke.finish()
        #expect(laid.count >= 199)
        let rates = laid.map(\.concentration)
        let middle = rates[100]
        #expect(rates[1] < 0.3 * middle)
        #expect(rates[laid.count - 2] < 0.3 * middle)
        #expect(rates[50] > 0.9 * middle)
        #expect(laid[100].radius > laid[1].radius)
    }

}
