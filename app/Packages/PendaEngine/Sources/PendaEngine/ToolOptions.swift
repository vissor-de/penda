import Foundation

/// The tool panels' settings beyond the Brush panel's (step 4.3). Every default is the constant the
/// engine used before, so a default `ToolOptions` paints exactly as before.
public struct ToolOptions: Sendable, Equatable, Codable {
    // MARK: Dropper

    /// How fast a held drop grows (its pour rate): its hold time counts this many times over.
    public var pourRate: Float = 1

    // MARK: Brush on liquids

    /// How wide the brush's ink trail falls off on a liquid, times the brush's own half width; the
    /// ink laid stays the same.
    public var brushSoftness: Float = 1

    // MARK: Palette knife

    /// Presses the blade harder (over 1) or lighter: a multiplier on its pressure's thinning of the
    /// plane it lays (a mouse presses at full pressure; this lets it press beyond).
    public var knifePressure: Float = 1
    /// The blade lifts the wet paint it passes over and carries it along; off, it glides over it.
    public var knifePickup = true

    // MARK: Pen

    /// The nib's width, times its hairline and full widths.
    public var penWidth: Float = 1
    /// Ink laid per length, times the default: the line's strength and how fast it uses the
    /// reservoir.
    public var penInkFlow: Float = 1
    /// The pressure response: width rises with pressure to this power (PenModel's flex power).
    public var penPressureGamma: Float = PenModel.flexPower
    /// The water the pen's ink carries into the paper, times the default (the same pigment): more
    /// bleeds further on wet or thirsty paper.
    public var penBleed: Float = 1

    // MARK: Resist line (silk)

    /// The gutta line's width, canvas px.
    public var resistWidth: Float = 2 * ContactProcessor.resistHalfWidth
    /// Smooths the line's input path, 0 (none) to just under 1: each point moves this share less
    /// far toward the hand than the last.
    public var resistSmoothing: Float = 0
    /// The line's colour: clear gutta keeps the silk's colour.
    public var resistColour: ResistColour = .clear
    /// A line that ends within `ToolOptions.closeDistance` of its start is closed exactly.
    public var closesResistShapes = false

    // MARK: Comb (marbling)

    /// Neighbouring tines of the rake shift the paint in opposite directions (a gel-git pull).
    public var combAlternate = false

    public init() {}

    /// The defaults: the engine's constants.
    public static let defaults = ToolOptions()

    /// How near its start a closed shape's line must end: 12 pt at the studio's board zoom (a
    /// 3840 px canvas shown 1280 pt wide), canvas px.
    public static let closeDistance: Float = 36
    /// A shape closes only if its line is longer than this many times the close distance.
    public static let closeMinimumLength: Float = 3

    /// The furthest the smoothing goes, so a line always follows the hand.
    public static let maxSmoothing: Float = 0.95
}

/// The resist line's colour (StudioSilk board).
public enum ResistColour: String, Sendable, CaseIterable, Codable {
    case clear, gold, black

    /// sRGB 0xRRGGBB; nil for clear gutta, which has no colour of its own.
    public var hex: UInt32? {
        switch self {
        case .clear: nil
        case .gold: 0xD9B25A
        case .black: 0x16171A
        }
    }

    /// The colour the paper presenter mixes in (linear rgb, and 1), or zero for clear.
    var presentColour: SIMD4<Float> {
        guard let hex else { return .zero }
        func linear(_ shift: UInt32) -> Float {
            let c = Float((hex >> shift) & 0xFF) / 255
            return c <= 0.040_45 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return SIMD4(linear(16), linear(8), linear(0), 1)
    }
}

/// The marbling pattern presets (StudioMarbling board): a short script of rake and stylus pulls,
/// each an ordinary operation, together one undo step.
public enum MarblingPattern: String, Sendable, CaseIterable, Codable {
    /// No script: the rake follows the hand.
    case free
    /// A gel-git (an alternating rake pull) across, then a wide rake down.
    case chevron
    /// A gel-git across, then a fine rake down.
    case nonpareil
    /// A nonpareil, then a wide rake drawn in waves across.
    case bouquet

    /// One pull of a pattern: its points (canvas px), the rake or the stylus, its tine spacing
    /// (canvas px) and whether neighbouring tines alternate.
    public struct Pull: Sendable, Equatable {
        public var points: [SIMD2<Float>]
        public var comb: Bool
        public var spacing: Float
        public var alternate: Bool
    }

    /// The pulls, for a canvas of `size` and the rake's tine spacing `spacing` (canvas px).
    public func pulls(canvas size: SIMD2<Float>, spacing: Float) -> [Pull] {
        let margin: Float = 0.02
        let left = size.x * margin, right = size.x * (1 - margin)
        let top = size.y * margin, bottom = size.y * (1 - margin)
        let middleX = size.x / 2, middleY = size.y / 2
        let gelGit = Pull(points: [SIMD2(left, middleY), SIMD2(right, middleY)], comb: true, spacing: 2 * spacing,
                          alternate: true)
        switch self {
        case .free:
            return []
        case .chevron:
            return [gelGit, Pull(points: [SIMD2(middleX, top), SIMD2(middleX, bottom)], comb: true, spacing: 8 * spacing,
                                 alternate: false)]
        case .nonpareil:
            return [gelGit, Pull(points: [SIMD2(middleX, top), SIMD2(middleX, bottom)], comb: true, spacing: spacing,
                                 alternate: false)]
        case .bouquet:
            let waves = 6, samples = 96
            let amplitude = 4 * spacing
            let wave = (0...samples).map { i -> SIMD2<Float> in
                let t = Float(i) / Float(samples)
                return SIMD2(left + (right - left) * t, middleY + amplitude * sin(2 * .pi * Float(waves) * t))
            }
            return MarblingPattern.nonpareil.pulls(canvas: size, spacing: spacing)
                + [Pull(points: wave, comb: true, spacing: 4 * spacing, alternate: false)]
        }
    }

    /// The undo step's name.
    public var gestureName: String { "\(rawValue.prefix(1).uppercased())\(rawValue.dropFirst()) Pattern" }
}
