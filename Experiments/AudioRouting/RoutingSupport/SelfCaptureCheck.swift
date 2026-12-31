import RealtimeCore

/// Evidence that decides whether Sonora captures its own output.
public struct SelfCaptureCheck: Equatable, Sendable {
    public enum Result: Equatable, Sendable {
        case passed
        /// Sonora heard its own marker. Captured audio must not be played.
        case failed
        case inconclusive(String)
    }

    /// Lowest linear amplitude that counts as captured signal.
    public static let signalThreshold = SRSignalThreshold

    /// Captured peak while another application played a reference sound.
    public let referencePeak: Float
    /// Peak that Sonora sent to the output while playing the marker.
    public let emittedPeak: Float
    /// Captured peak while the marker played and the reference was stopped.
    public let capturedPeak: Float
    /// Amplitude at the marker frequency during the same period.
    public let markerInCapture: Float

    public init(
        referencePeak: Float,
        emittedPeak: Float,
        capturedPeak: Float,
        markerInCapture: Float
    ) {
        self.referencePeak = referencePeak
        self.emittedPeak = emittedPeak
        self.capturedPeak = capturedPeak
        self.markerInCapture = markerInCapture
    }

    public var result: Result {
        guard referencePeak >= Self.signalThreshold else {
            return .inconclusive("The reference sound was not captured.")
        }
        guard emittedPeak >= Self.signalThreshold else {
            return .inconclusive("The marker was not sent to the output.")
        }
        if markerInCapture >= Self.signalThreshold {
            return .failed
        }
        guard capturedPeak < Self.signalThreshold else {
            return .inconclusive("Another sound was playing during the marker.")
        }
        return .passed
    }
}
