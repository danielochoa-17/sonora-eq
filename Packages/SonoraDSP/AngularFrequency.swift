/// Conversion from hertz to normalized angular frequency.
public enum AngularFrequency {
    /// Returns 2πf/fs in radians per sample, strictly between 0 and π.
    public static func radiansPerSample(frequency: Double, sampleRate: Double) throws -> Double {
        guard frequency.isFinite, sampleRate.isFinite else {
            throw DSPParameterError.notFinite
        }
        guard frequency > 0 else { throw DSPParameterError.notPositive(frequency) }
        guard sampleRate > 0 else { throw DSPParameterError.notPositive(sampleRate) }
        let nyquist = sampleRate / 2
        guard frequency < nyquist else {
            throw DSPParameterError.frequencyNotBelowNyquist(frequency: frequency, nyquist: nyquist)
        }
        return .pi * (frequency / nyquist)
    }
}
