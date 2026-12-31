import Foundation
import SharedModels

/// A second-order filter, normalized so that its a0 coefficient is 1:
/// y[n] = b0·x[n] + b1·x[n-1] + b2·x[n-2] - a1·y[n-1] - a2·y[n-2].
public struct BiquadCoefficients: Equatable, Sendable {
    public let b0: Double
    public let b1: Double
    public let b2: Double
    public let a1: Double
    public let a2: Double

    /// Largest accepted difference in dB between a band's gain and the gain of its rounded filter.
    private static let gainTolerance = 0.01

    /// The peaking filter of the W3C Audio EQ Cookbook.
    ///
    /// - Parameter sampleRate: In hertz.
    /// - Returns: `nil` if rounding makes the filter unstable or changes its gain. This happens
    ///   just below half the sample rate.
    /// - Throws: `DSPParameterError` unless the band is below half the sample rate.
    static func peaking(_ band: EqualizerBand, sampleRate: Double) throws -> BiquadCoefficients? {
        let angle = try AngularFrequency.radiansPerSample(
            frequency: band.frequency, sampleRate: sampleRate
        )
        // The cookbook's A is the square root of the linear gain.
        let rootGain = try Decibels.toAmplitude(band.gain / 2)
        let alpha = sin(angle) / (2 * band.q)
        let a0 = 1 + alpha / rootGain
        let middle = -2 * cos(angle) / a0
        let filter = BiquadCoefficients(
            b0: (1 + alpha * rootGain) / a0, b1: middle, b2: (1 - alpha * rootGain) / a0,
            a1: middle, a2: (1 - alpha / rootGain) / a0
        )
        guard filter.isStable,
              abs(filter.gain(at: band.frequency, sampleRate: sampleRate) - band.gain) <= gainTolerance else { return nil }
        return filter
    }

    /// Whether both poles are strictly inside the unit circle.
    var isStable: Bool { abs(a2) < 1 && abs(a1) < 1 + a2 }

    /// Gain in dB at a frequency in hertz.
    ///
    /// Near 0 and near half the sample rate, the usual sum of cosines loses the digits that decide
    /// the result. Measuring the angle from the closer end keeps them.
    private func gain(at frequency: Double, sampleRate: Double) -> Double {
        let nyquist = sampleRate / 2
        let isUpperHalf = frequency > nyquist / 2
        let angle = .pi * ((isUpperHalf ? nyquist - frequency : frequency) / nyquist)
        let sine = sin(angle)
        let rise = 2 * pow(sin(angle / 2), 2)

        /// Squared magnitude of c0 + c1·z⁻¹ + c2·z⁻².
        func power(_ c0: Double, _ c1: Double, _ c2: Double) -> Double {
            let real = isUpperHalf
                ? (c1 - c0) - c2 + (c0 + c2) * rise
                : (c1 + c0) + c2 - (c0 + c2) * rise
            let imaginary = (c0 - c2) * sine
            return real * real + imaginary * imaginary
        }
        return 10 * log10(power(b0, b1, b2) / power(1, a1, a2))
    }
}
