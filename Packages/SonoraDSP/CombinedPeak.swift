import Foundation
import SharedModels

/// Finds the highest gain of several peaking filters in series.
///
/// The position ln(tan(ω/2)) gives every filter an exact shape that is symmetric around its
/// center and moves steadily toward 0 dB on both sides. The highest gain of each filter inside an
/// interval is therefore known, and their sum limits the combined gain there. Intervals are split
/// until that limit is close to a gain that was found.
struct CombinedPeak {
    /// Largest amount in dB by which the search can exceed the real peak, before the rounding
    /// allowance is added.
    private static let tolerance = 0.05
    /// Room in dB for what rounding adds to the response of real filters. It is about twice
    /// the most that 32 bands were found to add.
    private static let roundingAllowance = 0.001
    /// Distance beyond the outer centers after which every filter is at 0 dB.
    private static let margin = 40.0

    private struct Shape {
        let center: Double
        let isBoost: Bool
        let numerator: Double
        let denominator: Double

        /// Gain in dB at a distance from the center.
        func gain(atDistance distance: Double) -> Double {
            let spread = 2 * sinh(distance)
            return 10 * log10((spread * spread + numerator) / (spread * spread + denominator))
        }

        func highestGain(from lower: Double, to upper: Double) -> Double {
            let nearest = max(0, lower - center, center - upper)
            let farthest = max(abs(lower - center), abs(upper - center))
            return gain(atDistance: isBoost ? nearest : farthest)
        }
    }

    private let shapes: [Shape]

    /// - Parameter sampleRate: In hertz.
    /// - Throws: `DSPParameterError` unless every band is below half the sample rate.
    init(of bands: [EqualizerBand], sampleRate: Double) throws {
        shapes = try bands.map { band in
            let angle = try AngularFrequency.radiansPerSample(
                frequency: band.frequency, sampleRate: sampleRate
            )
            let rootGain = try Decibels.toAmplitude(band.gain / 2)
            return Shape(
                center: log(tan(angle / 2)), isBoost: band.gain >= 0,
                numerator: pow(rootGain / band.q, 2),
                denominator: pow(1 / (rootGain * band.q), 2)
            )
        }
    }

    /// The highest gain in dB, never below the real one, even with rounded coefficients. It is at
    /// least 0, because the filters do
    /// not change the lowest and highest frequencies.
    var decibels: Double {
        let centers = shapes.map(\.center)
        guard let first = centers.min(), let last = centers.max() else { return 0 }
        var found = centers.map(gain).reduce(0, max)
        var limit = found
        var pending = [(lower: first - Self.margin, upper: last + Self.margin)]
        while let interval = pending.popLast() {
            let highest = shapes.reduce(0) {
                $0 + $1.highestGain(from: interval.lower, to: interval.upper)
            }
            let middle = interval.lower + (interval.upper - interval.lower) / 2
            guard highest > found + Self.tolerance,
                  middle > interval.lower, middle < interval.upper else {
                limit = max(limit, highest)
                continue
            }
            found = max(found, gain(at: middle))
            pending.append((interval.lower, middle))
            pending.append((middle, interval.upper))
        }
        return max(limit, found) + Self.roundingAllowance
    }

    private func gain(at position: Double) -> Double {
        shapes.reduce(0) { $0 + $1.gain(atDistance: position - $1.center) }
    }
}
