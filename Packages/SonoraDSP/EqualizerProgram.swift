import SharedModels

/// The filters and level that apply a preset at one sample rate.
public struct EqualizerProgram: Equatable, Sendable {
    public static let maximumBands = 32

    /// One filter for each band that applies. Boosts and cuts alternate, see `balanced`.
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
        var applied: [AppliedBand] = []
        var skipped: [EqualizerBand] = []
        for band in preset.bands {
            if band.frequency < sampleRate / 2,
               let filter = try BiquadCoefficients.peaking(band, sampleRate: sampleRate) {
                applied.append((band, filter))
            } else {
                skipped.append(band)
            }
        }
        filters = Self.balanced(applied).map(\.filter)
        skippedBands = skipped
        preamp = min(
            preset.preamp,
            -(try CombinedPeak(of: applied.map(\.band), sampleRate: sampleRate).decibels)
        )
    }

    private typealias AppliedBand = (band: EqualizerBand, filter: BiquadCoefficients)

    /// Orders bands by frequency, with boosts and cuts in turns so that their gains add up to
    /// little at any point. Many cuts followed by as many boosts would amplify the rounding errors
    /// of the cuts, and turn near silence into loud noise.
    private static func balanced(_ bands: [AppliedBand]) -> [AppliedBand] {
        let sorted = bands.sorted { $0.band.frequency < $1.band.frequency }
        var boosts = sorted.filter { $0.band.gain >= 0 }[...]
        var cuts = sorted.filter { $0.band.gain < 0 }[...]
        var result: [AppliedBand] = []
        var total = 0.0
        while let next = total > 0
            ? cuts.popFirst() ?? boosts.popFirst() : boosts.popFirst() ?? cuts.popFirst() {
            total += next.band.gain
            result.append(next)
        }
        return result
    }
}
