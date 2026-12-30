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

    /// Whether the device contains exactly this output and accepted zero input channels for it.
    public static func disablesInputs(_ composition: [String: Any], outputUID: String) -> Bool {
        guard let outputs = composition[kAudioAggregateDeviceSubDeviceListKey]
                as? [[String: Any]],
              outputs.count == 1,
              outputs[0][kAudioSubDeviceUIDKey] as? String == outputUID,
              let channels = outputs[0][kAudioSubDeviceInputChannelsKey] as? Int else {
            return false
        }
        return channels == 0
    }
}
