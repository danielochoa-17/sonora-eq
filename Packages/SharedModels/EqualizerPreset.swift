import Foundation

/// A named set of equalizer bands. An empty band list represents a flat response.
public struct EqualizerPreset: Equatable, Sendable {
    public static let preampRange: ClosedRange<Double> = -24...24

    public let name: String
    /// Gain in decibels applied before the bands.
    public let preamp: Double
    public let bands: [EqualizerBand]

    /// Surrounding whitespace is removed from `name`.
    /// - Throws: `ModelValidationError` if the name is blank or `preamp` is invalid.
    public init(name: String, preamp: Double = 0, bands: [EqualizerBand]) throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw ModelValidationError.emptyName
        }
        try validate(preamp, field: "preamp", in: Self.preampRange)
        self.name = trimmedName
        self.preamp = preamp
        self.bands = bands
    }
}

extension EqualizerPreset: Codable {
    private enum CodingKeys: String, CodingKey {
        case name, preamp, bands
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            name: container.decode(String.self, forKey: .name),
            preamp: container.decode(Double.self, forKey: .preamp),
            bands: container.decode([EqualizerBand].self, forKey: .bands)
        )
    }
}
