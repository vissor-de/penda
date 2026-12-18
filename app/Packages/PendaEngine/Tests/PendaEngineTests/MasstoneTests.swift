import Foundation
import Testing
@testable import PendaEngine

/// Step 3.21: on paper each absorbing ink saturates at its masstone, never black, and thin washes
/// stay as they were.
@Suite(.mainRun)
struct MasstoneTests {
    static let paper = MaterialLibrary().material(id: "watercolour-paper")

    /// The shader's bend of one channel's absorbance toward its limit.
    static func saturated(_ x: Float, _ limit: Float) -> Float {
        limit <= 0 ? x : x / pow(1 + pow(x / limit, 3), 1.0 / 3)
    }

    @Test func paperInksHaveMasstones() {
        let slots = Self.paper.inks
        #expect(slots[0].masstoneHex == 0x1C2366)
        #expect(slots[1].masstoneHex == 0x5E1020)
        #expect(slots[2].masstoneHex == 0x6B3A12)
        #expect(slots[3].masstoneHex == nil)
    }

    /// Infinite density shows the masstone; a wash of density 0.5 or less loses at most 8% of
    /// its absorbance in any channel; dense layers stay far from black.
    @Test func layersApproachTheMasstone() {
        for slot in Self.paper.inks.prefix(3) {
            let ink = LinearColor.linearDisplayP3(hex: slot.colorHex)
            let mass = LinearColor.linearDisplayP3(hex: slot.masstoneHex!)
            for channel in 0..<3 {
                let k = -log(max(ink[channel], 0.02)), limit = -log(max(mass[channel], 1e-4))
                #expect(abs(exp(-Self.saturated(1e6, limit)) - mass[channel]) < 1e-3)
                let thin = Self.saturated(0.5 * k, limit) / (0.5 * k)
                #expect(thin >= 0.92)
                #expect(Self.saturated(50 * k, limit) <= limit)
            }
        }
    }
}
