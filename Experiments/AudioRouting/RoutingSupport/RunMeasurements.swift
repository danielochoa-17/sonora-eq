import SonoraDSP

/// Totals observed during one run.
public struct RunMeasurements: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case noCallbacks
        case onlySilenceCaptured
        case signalCaptured
    }

    public let callbacks: UInt64
    public let frames: UInt64
    /// Seconds between the first and last reading.
    public let elapsed: Double
    /// Seconds spent inside the callback.
    public let processingTotal: Double
    public let processingMaximum: Double
    /// Linear amplitude.
    public let highestInputPeak: Float

    public init(
        callbacks: UInt64,
        frames: UInt64,
        elapsed: Double,
        processingTotal: Double,
        processingMaximum: Double,
        highestInputPeak: Float
    ) {
        self.callbacks = callbacks
        self.frames = frames
        self.elapsed = elapsed
        self.processingTotal = processingTotal
        self.processingMaximum = processingMaximum
        self.highestInputPeak = highestInputPeak
    }

    public var outcome: Outcome {
        guard callbacks > 0 else { return .noCallbacks }
        return highestInputPeak >= SelfCaptureCheck.signalThreshold
            ? .signalCaptured : .onlySilenceCaptured
    }

    public var callbacksPerSecond: Double? {
        elapsed > 0 ? Double(callbacks) / elapsed : nil
    }

    /// Average seconds per callback.
    public var averageProcessing: Double? {
        callbacks > 0 ? processingTotal / Double(callbacks) : nil
    }

    /// Highest captured level in dBFS, or nil if nothing was captured.
    public func highestInputLevel() throws -> Double? {
        guard highestInputPeak > 0 else { return nil }
        return try Decibels.fromAmplitude(Double(highestInputPeak))
    }
}
