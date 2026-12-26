import Foundation

/// Conversions between decibels and linear amplitude (20·log10 convention).
public enum Decibels {
    public static func toAmplitude(_ decibels: Double) throws -> Double {
        guard decibels.isFinite else { throw DSPParameterError.notFinite }
        let amplitude = pow(10, decibels / 20)
        guard amplitude.isFinite, amplitude > 0 else {
            throw DSPParameterError.unrepresentableResult
        }
        return amplitude
    }

    /// Zero amplitude is rejected because its level is negative infinity.
    public static func fromAmplitude(_ amplitude: Double) throws -> Double {
        guard amplitude.isFinite else { throw DSPParameterError.notFinite }
        guard amplitude > 0 else { throw DSPParameterError.notPositive(amplitude) }
        return 20 * log10(amplitude)
    }
}
