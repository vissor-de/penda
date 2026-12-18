import Foundation
import Testing
@testable import PendaEngine
import PendaScenes

/// Honey's calibration (step 3.12), measured on the scripted scenes as penda-preview plays them,
/// and Water pinned to its picture after step 3.14 (multigrid pressure, ink balance).
@Suite("Honey", .serialized, .gpuHeavy)
struct HoneyTests {
    static var honey: MaterialDefinition { MaterialLibrary().material(id: "honey") }

    @Test func fingerStretchesTheDropIntoACrispRibbon() throws {
        let stir = try SceneMeasures.stir(OffscreenSession(definition: Self.honey), times: [4])
        let ribbon = try #require(stir.after[4])
        let kept = ribbon.ink / stir.before.ink
        print(String(format: "Honey ribbon at 4 s: length %.0f px = %.2f× the drop's %.0f px diameter (at least 3); width %.0f px (at least 20); edge %.1f px = %.2f× the fresh drop's %.1f px (at most 1.5); ink kept %.2f%% (within 2%%)",
                     ribbon.length, ribbon.length / stir.before.equivalentDiameter, stir.before.equivalentDiameter, ribbon.width,
                     ribbon.edge, ribbon.edge / stir.beforeEdge, stir.beforeEdge, kept * 100))
        #expect(ribbon.length >= 3 * stir.before.equivalentDiameter)
        #expect(ribbon.width >= 20)
        #expect(ribbon.edge <= 1.5 * stir.beforeEdge)
        #expect(abs(kept - 1) <= 0.02)
    }

    @Test func foldKeepsTheInksAsLayers() throws {
        let layers = try SceneMeasures.layers(OffscreenSession(definition: Self.honey))
        print(String(format: "Honey fold at 14 s: overlap %.1f%% / %.1f%% / %.1f%% (each under 25%%); %d crossings down x = %.0f px (at least 5)",
                     layers.overlap[0] * 100, layers.overlap[1] * 100, layers.overlap[2] * 100, layers.crossings, layers.middle))
        for overlap in layers.overlap {
            #expect(overlap < 0.25)
        }
        #expect(layers.crossings >= 5)
    }

    @Test func dropSagsIntoOneTeardrop() throws {
        let shapes = try SceneMeasures.dropShapes(OffscreenSession(definition: Self.honey), times: [2])
        let shape = try #require(shapes[2])
        print(String(format: "Honey drop at 2 s: %.0f × %.0f canvas px (aspect %.2f, at least 1.3), %d piece(s), %.2f%% of the ink area outside the main shape",
                     shape.width, shape.height, shape.aspect, shape.pieces, shape.strayArea * 100))
        #expect(shape.aspect >= 1.3)
        #expect(shape.pieces == 1)
        #expect(shape.strayArea < 0.001)
    }

    @Test func dropSinksSlowly() throws {
        let travel = try SceneMeasures.sinkTravel(OffscreenSession(definition: Self.honey), after: [16])
        let sixteen = try #require(travel[16])
        print(String(format: "Honey sink: the blue drop moves %.0f canvas px down in 16 s (60 to 250)", sixteen))
        #expect(sixteen >= 60 && sixteen <= 250)
    }

    /// FNV-1a over the half-float pixels of Water's `drops` at 1.5, 6 and 15 s, 1920 × 1080, taken
    /// with the multigrid pressure solve and the ink balance, when the penda-preview PNGs of these
    /// frames were the ones in previews/3.14-ink/water. Earlier: 0x2d08_3043_5bf0_7fb1 (steps 3.9 to
    /// 3.13, Jacobi), 0x6588_c568_9e5a_d824 (3.14, multigrid).
    static let waterDropsHash: UInt64 = 0x5ae3_ffde_2bdf_f482

    @Test func waterDropsRenderIsUnchanged() throws {
        let session = try OffscreenSession(definition: MaterialLibrary().material(id: "water"))
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        try SceneMeasures.play(Scenes.drops, on: session, times: Scenes.drops.frameTimes) { _, session in
            for value in try session.render(width: 1920, height: 1080) {
                hash = (hash ^ UInt64(value)) &* 0x0000_0100_0000_01b3
            }
        }
        print(String(format: "Water drops render hash %016llx (pinned %016llx)", hash, Self.waterDropsHash))
        #expect(hash == Self.waterDropsHash)
    }
}

// MARK: - Colours

extension HoneyTests {
    /// CIELAB (D65) of a linear Display P3 colour.
    static func lab(_ c: SIMD3<Float>) -> SIMD3<Double> {
        let r = Double(c.x), g = Double(c.y), b = Double(c.z)
        let x = 0.486_570_9 * r + 0.265_667_7 * g + 0.198_217_3 * b
        let y = 0.228_974_6 * r + 0.691_738_5 * g + 0.079_286_9 * b
        let z = 0.045_113_4 * g + 1.043_944_4 * b
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? Foundation.pow(t, 1.0 / 3) : (24389.0 / 27 * t + 16) / 116 }
        let fx = f(x / 0.950_47), fy = f(y), fz = f(z / 1.088_83)
        return SIMD3(116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    /// CIEDE2000 colour difference.
    static func deltaE2000(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        func radians(_ d: Double) -> Double { d * .pi / 180 }
        func degrees(_ r: Double) -> Double { r * 180 / .pi }
        let c1 = (a.y * a.y + a.z * a.z).squareRoot(), c2 = (b.y * b.y + b.z * b.z).squareRoot()
        let cMean = (c1 + c2) / 2
        let p7 = Foundation.pow(cMean, 7)
        let g = 0.5 * (1 - (p7 / (p7 + Foundation.pow(25, 7))).squareRoot())
        let a1 = (1 + g) * a.y, a2 = (1 + g) * b.y
        let c1p = (a1 * a1 + a.z * a.z).squareRoot(), c2p = (a2 * a2 + b.z * b.z).squareRoot()
        func hue(_ y: Double, _ x: Double) -> Double {
            let h = degrees(atan2(y, x))
            return h < 0 ? h + 360 : h
        }
        let h1 = hue(a.z, a1), h2 = hue(b.z, a2)
        let dL = b.x - a.x, dC = c2p - c1p
        var dh = 0.0
        if c1p * c2p != 0 {
            dh = h2 - h1
            if dh > 180 { dh -= 360 } else if dh < -180 { dh += 360 }
        }
        let dH = 2 * (c1p * c2p).squareRoot() * sin(radians(dh / 2))
        let lMean = (a.x + b.x) / 2, cpMean = (c1p + c2p) / 2
        var hMean = h1 + h2
        if c1p * c2p != 0 {
            hMean = abs(h1 - h2) <= 180 ? (h1 + h2) / 2 : (h1 + h2 < 360 ? (h1 + h2 + 360) / 2 : (h1 + h2 - 360) / 2)
        }
        let t = 1 - 0.17 * cos(radians(hMean - 30)) + 0.24 * cos(radians(2 * hMean))
            + 0.32 * cos(radians(3 * hMean + 6)) - 0.20 * cos(radians(4 * hMean - 63))
        let dTheta = 30 * exp(-Foundation.pow((hMean - 275) / 25, 2))
        let cp7 = Foundation.pow(cpMean, 7)
        let rc = 2 * (cp7 / (cp7 + Foundation.pow(25, 7))).squareRoot()
        let sl = 1 + 0.015 * Foundation.pow(lMean - 50, 2) / (20 + Foundation.pow(lMean - 50, 2)).squareRoot()
        let sc = 1 + 0.045 * cpMean, sh = 1 + 0.015 * cpMean * t
        let rt = -sin(radians(2 * dTheta)) * rc
        return ((dL / sl) * (dL / sl) + (dC / sc) * (dC / sc) + (dH / sh) * (dH / sh) + rt * (dC / sc) * (dH / sh)).squareRoot()
    }

    /// Each ink at density 1 over the medium, as the final pass mixes it before lighting: an
    /// absorbing ink multiplies the medium by exp(-absorption), the scatter ink covers it by
    /// 1 - exp(-strength).
    @Test func inksReadClearlyOverHoney() throws {
        let definition = Self.honey
        let uniforms = InkPresenter.uniforms(material: definition.params, inkSlots: definition.inks,
                                             canvas: OffscreenSession.canvas, dyeSize: OffscreenSession.canvas,
                                             surfaceSize: OffscreenSession.canvas,
                                             rect: (SIMD2(0, 0), SIMD2(1, 1)), hover: InkPresenter.Hover())
        let medium = SIMD3(uniforms.medium.x, uniforms.medium.y, uniforms.medium.z)
        func over(_ absorption: SIMD4<Float>) -> SIMD3<Float> {
            medium * SIMD3(exp(-absorption.x), exp(-absorption.y), exp(-absorption.z))
        }
        let cover = 1 - exp(-uniforms.scatter.w)
        let cream = medium + (SIMD3(uniforms.scatter.x, uniforms.scatter.y, uniforms.scatter.z) - medium) * cover
        let names = ["chocolate", "red", "gold", "cream", "medium"]
        let labs = [over(uniforms.absorption0), over(uniforms.absorption1), over(uniforms.absorption2), cream, medium].map(Self.lab)
        var lines: [String] = []
        var smallest = Double.infinity
        for i in 0..<labs.count {
            for j in (i + 1)..<labs.count {
                let difference = Self.deltaE2000(labs[i], labs[j])
                smallest = min(smallest, difference)
                lines.append(String(format: "%@–%@ %.1f", names[i], names[j], difference))
            }
        }
        print("Honey inks at density 1 over the medium, ΔE2000: " + lines.joined(separator: ", ")
              + String(format: "; smallest %.1f (at least 20)", smallest))
        #expect(smallest >= 20)
    }
}
