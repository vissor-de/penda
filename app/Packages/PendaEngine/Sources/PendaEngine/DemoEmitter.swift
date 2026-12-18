/// A drop of ink landing on the liquid.
struct InkDrop: Equatable {
    /// Position in canvas coordinates 0...1, origin top left.
    var position: SIMD2<Float>
    /// Ink slot 0...3.
    var slot: Int
}

/// Temporary stand-in for input: drops ink at seeded random points on a fixed rhythm,
/// so every run looks the same. Replaced by mouse contacts in step 3.3.
struct DemoEmitter {
    static let interval: Double = 1.2
    /// Drops land inside the middle 70% of the canvas.
    static let area: ClosedRange<Float> = 0.15...0.85

    private var random: SeededRandom
    private var clock: Double = 0
    private var nextDropTime: Double = 0
    private var nextSlot = 0

    init(seed: UInt64 = 7) {
        random = SeededRandom(seed: seed)
    }

    /// Advances the emitter's own clock by `dt` and returns the drops due in that time.
    mutating func advance(by dt: Double) -> [InkDrop] {
        clock += dt
        var drops: [InkDrop] = []
        while clock >= nextDropTime {
            let x = random.nextFloat(in: Self.area)
            let y = random.nextFloat(in: Self.area)
            drops.append(InkDrop(position: SIMD2(x, y), slot: nextSlot))
            nextSlot = (nextSlot + 1) % 4
            nextDropTime += Self.interval
        }
        return drops
    }
}

/// SplitMix64: small, fast and identical on every run for a given seed.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in 0..<1 from the top 24 bits.
    mutating func nextUnitFloat() -> Float {
        Float(next() >> 40) * 0x1p-24
    }

    mutating func nextFloat(in range: ClosedRange<Float>) -> Float {
        range.lowerBound + (range.upperBound - range.lowerBound) * nextUnitFloat()
    }
}
