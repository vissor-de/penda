import Foundation

/// Step FX1: two hands, two colours at once. While a second hand is tracked, the colours both
/// hands paint with hold live slots on paper, silk and the liquids before either starts a stroke;
/// 2 s after the second hand is lost, a slot no stroke used is given back.
struct ColourReservation {
    /// How long after the second hand is lost an unused reservation is kept.
    static let releaseDelay: Double = 2

    private(set) var colours: [PaintColour] = []
    private(set) var releaseAt: Double?

    /// The second hand appeared (`colours`), or was lost (nil, at `now`).
    mutating func set(_ colours: [PaintColour]?, now: Double) {
        if let colours, !colours.isEmpty {
            self.colours = colours
            releaseAt = nil
        } else if !self.colours.isEmpty, releaseAt == nil {
            releaseAt = now + Self.releaseDelay
        }
    }

    /// What to do this frame: reserve the colours (each frame while held, cheap when they have
    /// their slots), release them, or nothing.
    mutating func tick(now: Double) -> (reserve: [PaintColour], release: Bool) {
        if let releaseAt, now >= releaseAt {
            colours = []
            self.releaseAt = nil
            return ([], true)
        }
        return (releaseAt == nil ? colours : [], false)
    }

    /// The source order slots are found in: the hands first (owner slots go to them), then the
    /// pointer, whose three sources share one colour and one slot.
    static let sources: [ContactSource] = [.handLeft, .handRight, .mouse, .trackpad, .pencil]
}
