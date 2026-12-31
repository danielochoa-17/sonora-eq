/// Describes why a DSP parameter was rejected.
public enum DSPParameterError: Error, Equatable, Sendable {
    case notFinite
    case notPositive(Double)
    /// The result cannot be represented as a finite, nonzero `Double`.
    case unrepresentableResult
    case frequencyNotBelowNyquist(frequency: Double, nyquist: Double)
    case tooManyBands(count: Int, maximum: Int)
}
