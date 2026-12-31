import AudioRouting

/// What the engine is doing, and why. In every state except `equalizing`, the original audio
/// plays.
public enum EngineStatus: Equatable, Sendable {
    public enum Checking: Equatable, Sendable {
        /// Another device, rate or application caused changes that may not be over.
        case settling
        /// No other process plays anything.
        case waitingForPlayback
        case confirmingCapture
        /// Another process runs an output, but only silence arrives. The capture permission may be
        /// missing, or the playback may be paused.
        case silent
    }

    public enum Unchanged: Equatable, Sendable {
        case noOutput
        case unsupported(UnsupportedOutput)
        /// Several attempts failed in a row. If `retries`, one more follows after a pause.
        case keepsFailing(retries: Bool)
    }

    public enum Ending: Equatable, Sendable {
        case requested
        /// The original audio may stay muted until the process ends.
        case releaseFailed
    }

    case checking(Checking)
    case equalizing
    /// Another process uses a microphone.
    case steppedAside
    case unchanged(Unchanged)
    case stopped(Ending)
}
