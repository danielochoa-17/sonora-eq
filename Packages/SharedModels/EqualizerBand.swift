/// The parameters of one equalizer band. Every instance is valid, including decoded ones.
public struct EqualizerBand: Equatable, Sendable {
    public static let frequencyRange: ClosedRange<Double> = 20...20_000
    public static let gainRange: ClosedRange<Double> = -24...24
    public static let qRange: ClosedRange<Double> = 0.1...20

    /// Center frequency in hertz.
    public let frequency: Double
    /// Gain in decibels.
    public let gain: Double
    /// Quality factor (dimensionless).
    public let q: Double

    /// - Throws: `ModelValidationError` if a value is not finite or is out of range.
    public init(frequency: Double, gain: Double, q: Double) throws {
        try validate(frequency, field: "frequency", in: Self.frequencyRange)
        try validate(gain, field: "gain", in: Self.gainRange)
        try validate(q, field: "q", in: Self.qRange)
        self.frequency = frequency
        self.gain = gain
        self.q = q
    }
}

extension EqualizerBand: Codable {
    private enum CodingKeys: String, CodingKey {
        case frequency, gain, q
    }

    // Decoding goes through the validating initializer so files cannot bypass it.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            frequency: container.decode(Double.self, forKey: .frequency),
            gain: container.decode(Double.self, forKey: .gain),
            q: container.decode(Double.self, forKey: .q)
        )
    }
}
