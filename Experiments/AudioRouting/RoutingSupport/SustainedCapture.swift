/// Checks that a session captures sound during a whole period, not only at one moment.
///
/// The reference sound must be continuous. Short pauses in it are accepted.
public struct SustainedCapture: Sendable {
    /// Readings without sound in a row that end the check.
    static let longestGap = 5

    public private(set) var readings = 0
    public private(set) var readingsWithSignal = 0
    private var gap = 0

    public init() {}

    /// Whether the check can pass now.
    public var isCapturing: Bool { readings > 0 && gap == 0 }

    /// - Parameters:
    ///   - input: Linear peak since the previous reading.
    ///   - isContinuous: Whether capture ran without interruption since the previous reading.
    /// - Returns: Whether the gap is too long.
    public mutating func add(input: Float, isContinuous: Bool) -> Bool {
        readings += 1
        if input >= SelfCaptureCheck.signalThreshold, isContinuous {
            readingsWithSignal += 1
            gap = 0
        } else {
            gap += 1
        }
        return gap >= Self.longestGap
    }
}
