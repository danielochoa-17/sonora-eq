import SharedModels

/// The filters and level that apply a preset at one sample rate.
public struct EqualizerProgram: Equatable, Sendable {
    public static let maximumBands = 32

    /// One filter for each band that applies, in preset order.
    public let filters: [BiquadCoefficients]
    /// Gain in dB before the filters. It is the preset's value, or less if the combined peak of
    /// the filters needs more room below full scale.
    public let preamp: Double
    /// Bands that this sample rate cannot apply: at half of it or above, or so close to that limit
    /// or to 0 that rounding would distort the filter.
    public let skippedBands: [EqualizerBand]

    /// - Parameter sampleRate: In hertz.
    /// - Throws: `DSPParameterError` if the sample rate is not finite and positive, or the preset
    ///   has more than `maximumBands` bands.
    public init(preset: EqualizerPreset, sampleRate: Double) throws {
        guard sampleRate.isFinite else { throw DSPParameterError.notFinite }
        guard sampleRate > 0 else { throw DSPParameterError.notPositive(sampleRate) }
        guard preset.bands.count <= Self.maximumBands else {
            throw DSPParameterError.tooManyBands(
                count: preset.bands.count, maximum: Self.maximumBands
            )
        }
        var filters: [BiquadCoefficients] = []
        var applied: [EqualizerBand] = []
        var skipped: [EqualizerBand] = []
        for band in preset.bands {
            if band.frequency < sampleRate / 2,
               let filter = try BiquadCoefficients.peaking(band, sampleRate: sampleRate) {
                filters.append(filter)
                applied.append(band)
            } else {
                skipped.append(band)
            }
        }
        self.filters = filters
        skippedBands = skipped
        preamp = min(
            preset.preamp, -(try CombinedPeak(of: applied, sampleRate: sampleRate).decibels)
        )
    }
}
