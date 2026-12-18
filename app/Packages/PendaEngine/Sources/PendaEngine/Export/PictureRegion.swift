import Foundation

/// Which inks a picture shows (step 4.8): all of them, none (the bare material), or one alone.
/// A separation compares one ink alone with none to measure that ink.
public enum InkView: Sendable, Equatable {
    case all
    case none
    case only(Int)

    /// The ink slots drawn: an ink left out takes no light away (white) and scatters nothing.
    func slots(_ slots: [InkSlot]) -> [InkSlot] {
        guard self != .all else { return slots }
        return slots.enumerated().map { index, slot in
            if case let .only(kept) = self, kept == index { return slot }
            var hidden = slot
            hidden.colorHex = 0xFFFFFF
            hidden.masstoneHex = nil
            if case .scatter = slot.mode { hidden.mode = .scatter(strength: 0) }
            return hidden
        }
    }

    /// Marbling's colour table drawn (step C3; `.only(n)` keeps entry n, index n + 1): an entry left
    /// out is white.
    func apply(to table: inout [SIMD4<Float>]) {
        guard self != .all else { return }
        for index in table.indices.dropFirst() {
            if case let .only(kept) = self, kept == index - 1 { continue }
            table[index] = SIMD4(1, 1, 1, 1)
        }
    }
}

/// A part of an output picture (step 4.8): where it lies in the output, where the canvas lies, what shows around
/// it (linear Display P3 with alpha) and which inks are drawn.
struct PictureRegion {
    /// The whole output's size in pixels, and where this region's first pixel lies in it.
    var outputWidth: Int
    var outputHeight: Int
    var originX = 0
    var originY = 0
    /// The canvas in the output's pixels.
    var canvasRect: CanvasMapping.Rect
    var background: SIMD4<Float>
    var inks: InkView = .all
}
