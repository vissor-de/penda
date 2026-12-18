import Foundation

/// Step HS3: a camera format as the hands need it (its size and frame-rate ranges), so the
/// choice is pure and testable; the app maps AVCaptureDevice formats onto these.
public struct HandCameraFormat: Sendable, Equatable {
    public var width: Int
    public var height: Int
    /// The format's frame-rate ranges (frames a second), as the device lists them.
    public var rates: [ClosedRange<Double>]

    public init(width: Int, height: Int, rates: [ClosedRange<Double>]) {
        self.width = width
        self.height = height
        self.rates = rates
    }

    public var description: String {
        "\(width)×\(height) " + rates.map { String(format: "%g–%g", $0.lowerBound, $0.upperBound) }.joined(separator: ", ") + " fps"
    }
}

/// Step HS3: the format chosen, and its frame rate.
public struct HandCameraChoice: Sendable, Equatable {
    /// Index into the list chosen from.
    public var index: Int
    /// The rate to run at (60, else 30, or the format's best under that), frames a second.
    public var fps: Double
    /// The range of the format that holds `fps` (its top may be 59.94: the app then uses the
    /// range's own shortest frame duration rather than exactly 1/60 s).
    public var range: ClosedRange<Double>

    public init(index: Int, fps: Double, range: ClosedRange<Double>) {
        self.index = index
        self.fps = fps
        self.range = range
    }
}

public enum HandCameraFormats {
    /// The rate the hands ask for, and the fallback.
    public static let preferredFPS = 60.0
    public static let fallbackFPS = 30.0
    /// The smallest height Vision's hand pose handles well.
    public static let minimumHeight = 720
    /// A range topping out this close under a rate counts as that rate (59.94, 29.97).
    static let rateSlack = 0.5

    /// 60 fps at 720p or more (the smallest such: the least work for Vision); else 30 fps the same
    /// way; else the largest format at 30 fps; else the largest at its best rate. Nil: no formats.
    public static func choose(_ formats: [HandCameraFormat]) -> HandCameraChoice? {
        func best(at rate: Double, tall: Bool) -> HandCameraChoice? {
            let fits = formats.enumerated().compactMap { index, format -> (Int, HandCameraFormat, ClosedRange<Double>)? in
                guard !tall || format.height >= minimumHeight,
                      let range = format.rates.filter({ $0.upperBound >= rate - rateSlack && $0.lowerBound <= rate + rateSlack })
                          .max(by: { $0.upperBound < $1.upperBound }) else { return nil }
                return (index, format, range)
            }
            let area = { (f: HandCameraFormat) in f.width * f.height }
            let pick = tall ? fits.min { area($0.1) < area($1.1) } : fits.max { area($0.1) < area($1.1) }
            return pick.map { HandCameraChoice(index: $0.0, fps: min(rate, $0.2.upperBound), range: $0.2) }
        }
        if let choice = best(at: preferredFPS, tall: true) ?? best(at: fallbackFPS, tall: true) ?? best(at: fallbackFPS, tall: false) {
            return choice
        }
        // Nothing reaches 30: the largest format at its own best rate.
        return formats.enumerated().compactMap { index, format in
            format.rates.max { $0.upperBound < $1.upperBound }.map { (index, format, $0) }
        }.max { $0.1.width * $0.1.height < $1.1.width * $1.1.height }
            .map { HandCameraChoice(index: $0.0, fps: $0.2.upperBound, range: $0.2) }
    }
}
