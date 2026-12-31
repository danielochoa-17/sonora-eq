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

    /// Shortest accepted distance, in radians per sample, from a center to 0 and to half the sample
    /// rate. Closer centers leave too few digits in the coefficients, and the filter can boost
    /// where it should cut. At this distance, the largest change found in the response is
    /// 0.000013 dB. A 20 Hz band is accepted up to a sample rate of about 1.2 MHz.
    private static let edgeMargin = 1e-4

    /// The peaking filter of the W3C Audio EQ Cookbook.
    ///
    /// - Parameter sampleRate: In hertz.
    /// - Returns: `nil` if the band is too close to 0 or to half the sample rate. This does not
    ///   depend on its gain, so a boost and the cut that cancels it are treated alike.
    /// - Throws: `DSPParameterError` unless the band is below half the sample rate.
    static func peaking(_ band: EqualizerBand, sampleRate: Double) throws -> BiquadCoefficients? {
        let angle = try AngularFrequency.radiansPerSample(
            frequency: band.frequency, sampleRate: sampleRate
        )
        guard angle >= edgeMargin, .pi - angle >= edgeMargin else { return nil }
        // The cookbook's A is the square root of the linear gain.
        let rootGain = try Decibels.toAmplitude(band.gain / 2)
        let alpha = sin(angle) / (2 * band.q)
        let a0 = 1 + alpha / rootGain
        let middle = -2 * cos(angle) / a0
        return BiquadCoefficients(
            b0: (1 + alpha * rootGain) / a0, b1: middle, b2: (1 - alpha * rootGain) / a0,
            a1: middle, a2: (1 - alpha / rootGain) / a0
        )
    }
}
