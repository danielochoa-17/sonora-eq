/// What must happen in a second, muting session before Sonora plays over the original.
///
/// Neither shows that the original is silent, because macOS does not report it.
public enum MuteEvidence: Equatable, Sendable {
    case firstCallback
    /// Later than the first callback, so the original is less likely to be audible.
    case firstSignal
}

/// What happens to the original sound while Sonora reads the tap.
public enum TapMode: Equatable, Sendable {
    /// The original stays audible, so Sonora must output silence.
    case unmuted
    /// The original is silent until Sonora stops reading or its process ends.
    case mutedWhenTapped

    /// Playing over the original would double the sound.
    ///
    /// - Parameter isMutedElsewhere: Whether another running session mutes the original.
    public func allows(
        _ playback: SessionDirector.Playback,
        isMutedElsewhere: Bool = false
    ) -> Bool {
        self == .mutedWhenTapped || isMutedElsewhere || playback == .silent
    }
}
