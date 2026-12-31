/// Finds readings that are wrong several times in a row. One bad reading can be a coincidence.
public struct BadStreak: Sendable {
    /// Bad readings in a row that are too many.
    static let limit = 5

    fileprivate var length = 0

    public init() {}

    /// - Returns: Whether the streak is too long.
    public mutating func add(isGood: Bool) -> Bool {
        length = isGood ? 0 : length + 1
        return length >= Self.limit
    }
}

/// Checks that a session captures sound during a whole period, not only at one moment.
///
/// The reference sound must be continuous. Short pauses in it are accepted.
public struct SustainedCapture: Sendable {
    public private(set) var readings = 0
    public private(set) var readingsWithSignal = 0
    private var gap = BadStreak()

    public init() {}

    /// Whether the check can pass now.
    public var isCapturing: Bool { readings > 0 && gap.length == 0 }

    /// - Parameters:
    ///   - input: Linear peak since the previous reading.
    ///   - isContinuous: Whether capture ran without interruption since the previous reading.
    /// - Returns: Whether the gap is too long.
    public mutating func add(input: Float, isContinuous: Bool) -> Bool {
        readings += 1
        let hasSignal = input >= SelfCaptureCheck.signalThreshold && isContinuous
        if hasSignal { readingsWithSignal += 1 }
        return gap.add(isGood: hasSignal)
    }
}
