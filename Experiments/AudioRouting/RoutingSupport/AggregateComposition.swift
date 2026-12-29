import CoreAudio

/// Reads settings from the composition that Core Audio reports for an aggregate device.
public enum AggregateComposition {
    /// Whether the device contains exactly this tap and accepted drift compensation for it.
    public static func compensatesDrift(_ composition: [String: Any], tapUID: String) -> Bool {
        guard let taps = composition[kAudioAggregateDeviceTapListKey] as? [[String: Any]],
              taps.count == 1,
              taps[0][kAudioSubTapUIDKey] as? String == tapUID,
              let drift = taps[0][kAudioSubTapDriftCompensationKey] as? Int else {
            return false
        }
        return drift != 0
    }
}
