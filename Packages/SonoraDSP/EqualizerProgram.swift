import SharedModels

/// The filters and level that apply a preset at one sample rate.
public struct EqualizerProgram: Equatable, Sendable {
    public static let maximumBands = 32

    /// The bands that change the sound, in the order of `filters`: by frequency, except in extreme
    /// presets.
    public let appliedBands: [EqualizerBand]
    /// One filter for each applied band. The order matters, see `ordered`.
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
        // A flat band would only stand between two filters that belong together in a change.
        for band in preset.bands where band.gain != 0 {
            if band.frequency < sampleRate / 2,
               let filter = try BiquadCoefficients.peaking(band, sampleRate: sampleRate) {
                applied.append((band, filter))
            } else {
                skipped.append(band)
            }
        }
        applied = Self.ordered(applied)
        appliedBands = applied.map(\.band)
        filters = applied.map(\.filter)
        skippedBands = skipped
        preamp = min(
            preset.preamp,
            -(try CombinedPeak(of: appliedBands, sampleRate: sampleRate).decibels)
        )
    }

    private typealias AppliedBand = (band: EqualizerBand, filter: BiquadCoefficients)

    /// Orders bands by frequency, unless their gains add up to more than `highestTotal` in either
    /// direction. A band of the opposite sign then comes first, because many cuts followed by as
    /// many boosts, or the reverse, would turn rounding errors into loud noise.
    private static func ordered(_ bands: [AppliedBand]) -> [AppliedBand] {
        var remaining = bands.sorted {
            // Bands that cancel each other exactly differ only in gain, so this keeps them close.
            ($0.band.frequency, $0.band.q, $0.band.gain)
                < ($1.band.frequency, $1.band.q, $1.band.gain)
        }
        var result: [AppliedBand] = []
        var total = 0.0
        while let first = remaining.first {
            let isWithinLimit = abs(total + first.band.gain) <= highestTotal
            let opposite = isWithinLimit ? nil : remaining.firstIndex { $0.band.gain * total < 0 }
            let next = remaining.remove(at: opposite ?? remaining.startIndex)
            total += next.band.gain
            result.append(next)
        }
        return result
    }

    /// In decibels. Only extreme presets pass it. All others keep the order by frequency, so a band
    /// that does not change keeps its place when another one does. Rounding errors stay
    /// below -150 dB at this limit.
    private static let highestTotal = 120.0
}
