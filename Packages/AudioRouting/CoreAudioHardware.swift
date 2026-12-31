import CoreAudio
import Foundation
import RealtimeAudio

/// Opens and releases real taps and devices.
struct CoreAudioHardware: SessionHardware {
    private static let name = "Sonora EQ"

    func createTap(_ mode: TapMode) throws -> (id: AudioObjectID, uid: String) {
        let description = CATapDescription(
            stereoGlobalTapButExcludeProcesses: [try AudioSystem.ownProcessObject()]
        )
        description.name = Self.name
        description.isPrivate = true
        description.muteBehavior = switch mode {
        case .unmuted: .unmuted
        case .mutedWhenTapped: .mutedWhenTapped
        }
        // Chosen here, so no step can fail between creating the tap and returning it.
        description.uuid = UUID()
        var tap = AudioObjectID(kAudioObjectUnknown)
        try CoreAudioError.check(
            AudioHardwareCreateProcessTap(description, &tap), "Creating the process tap"
        )
        return (tap, description.uuid.uuidString)
    }

    func destroyTap(_ tap: AudioObjectID) throws {
        try CoreAudioError.check(AudioHardwareDestroyProcessTap(tap), "Destroying the tap")
    }

    func createAggregate(outputUID: String, tapUID: String) throws -> AudioObjectID {
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: Self.name,
            kAudioAggregateDeviceUIDKey: "sonora.eq." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: 1],
            ],
            kAudioAggregateDeviceTapAutoStartKey: 0,
        ]
        var device = AudioObjectID(kAudioObjectUnknown)
        try CoreAudioError.check(
            AudioHardwareCreateAggregateDevice(composition as CFDictionary, &device),
            "Creating the aggregate device"
        )
        return device
    }

    func destroyAggregate(_ device: AudioObjectID) throws {
        try CoreAudioError.check(
            AudioHardwareDestroyAggregateDevice(device), "Destroying the aggregate device"
        )
    }

    func layout(of device: AudioObjectID) throws -> StreamLayout {
        let scopes = [kAudioObjectPropertyScopeInput, kAudioObjectPropertyScopeOutput]
        let streams = try scopes.flatMap { scope in
            try AudioProperty(device, kAudioDevicePropertyStreams, scope: scope).objects()
        }
        return StreamLayout(
            inputChannels: try AudioSystem.channels(of: device, scope: scopes[0]),
            outputChannels: try AudioSystem.channels(of: device, scope: scopes[1]),
            streams: try streams.map { stream in
                let format = try AudioProperty(stream, kAudioStreamPropertyVirtualFormat)
                    .value(AudioStreamBasicDescription())
                return StreamLayout.Stream(
                    id: stream, sampleRate: format.mSampleRate,
                    channels: format.mChannelsPerFrame,
                    isFloat32: format.mFormatID == kAudioFormatLinearPCM
                        && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
                        && format.mBitsPerChannel == 32
                )
            }
        )
    }

    /// Confirms that the device accepted the settings, not that they work.
    func verifyClock(of device: AudioObjectID, outputUID: String, tapUID: String) throws {
        let clock = try AudioProperty(
            device, kAudioAggregateDevicePropertyMainSubDevice
        ).string()
        guard clock == outputUID else { throw SessionError.clockNotApplied }
        // The sub-tap objects of a private device cannot be read, so use its composition.
        let composition = try AudioProperty(
            device, kAudioAggregateDevicePropertyComposition
        ).dictionary()
        guard AggregateComposition.compensatesDrift(composition, tapUID: tapUID) else {
            throw SessionError.driftCompensationNotApplied
        }
    }

    func sampleRate(of device: AudioObjectID) throws -> Double {
        try AudioSystem.sampleRate(of: device)
    }

    func addCallback(to device: AudioObjectID, processor: OpaquePointer) throws -> CallbackHandle {
        var callback: AudioDeviceIOProcID?
        try CoreAudioError.check(
            AudioDeviceCreateIOProcID(
                device, RAProcessorIOProc, UnsafeMutableRawPointer(processor), &callback
            ),
            "Registering the callback"
        )
        return CallbackHandle(id: callback)
    }

    func removeCallback(_ callback: CallbackHandle, from device: AudioObjectID) throws {
        guard let id = callback.id else { return }
        try CoreAudioError.check(
            AudioDeviceDestroyIOProcID(device, id), "Removing the callback"
        )
    }

    func addOverloadListener(to device: AudioObjectID, processor: OpaquePointer) throws {
        var address = AudioProperty(device, kAudioDeviceProcessorOverload).address
        try CoreAudioError.check(
            AudioObjectAddPropertyListener(
                device, &address, RAProcessorOverloadListener, UnsafeMutableRawPointer(processor)
            ),
            "Observing overloads"
        )
    }

    func removeOverloadListener(from device: AudioObjectID, processor: OpaquePointer) throws {
        var address = AudioProperty(device, kAudioDeviceProcessorOverload).address
        try CoreAudioError.check(
            AudioObjectRemovePropertyListener(
                device, &address, RAProcessorOverloadListener, UnsafeMutableRawPointer(processor)
            ),
            "Removing the overload listener"
        )
    }

    func start(_ device: AudioObjectID, callback: CallbackHandle) throws {
        try CoreAudioError.check(
            AudioDeviceStart(device, callback.id), "Starting the aggregate device"
        )
    }

    func stop(_ device: AudioObjectID, callback: CallbackHandle) throws {
        try CoreAudioError.check(AudioDeviceStop(device, callback.id), "Stopping the device")
    }

    func wait(seconds: Double) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
