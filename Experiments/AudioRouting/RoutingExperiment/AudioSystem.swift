import CoreAudio
import Darwin
import RoutingSupport

/// Read-only access to the devices and settings of this Mac.
enum AudioSystem {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    static func outputs() throws -> [(id: AudioObjectID, device: OutputDevice)] {
        try AudioProperty(system, kAudioHardwarePropertyDevices).objects().compactMap { id in
            guard try streamCount(of: id, scope: kAudioObjectPropertyScopeOutput) > 0 else {
                return nil
            }
            return (id, try describe(id))
        }
    }

    static func defaultOutputUID() throws -> String {
        try uid(of: AudioProperty(system, kAudioHardwarePropertyDefaultOutputDevice).value(
            AudioObjectID(kAudioObjectUnknown)
        ))
    }

    static func streamCount(of device: AudioObjectID, scope: AudioObjectPropertyScope) throws -> Int {
        try AudioProperty(device, kAudioDevicePropertyStreams, scope: scope).objects().count
    }

    /// The Core Audio object for this process, which the tap must exclude.
    static func ownProcessObject() throws -> AudioObjectID {
        var address = AudioProperty(
            system, kAudioHardwarePropertyTranslatePIDToProcessObject
        ).address
        var pid = getpid()
        var process = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let operation = "Finding Sonora's own process object"
        try CoreAudioError.check(
            AudioObjectGetPropertyData(
                system, &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process
            ),
            operation
        )
        // An unknown process is reported without an error status.
        guard process != kAudioObjectUnknown else {
            throw CoreAudioError(operation: operation, status: kAudioHardwareBadObjectError)
        }
        return process
    }

    /// Settings of the whole system and of each output device.
    static func state() throws -> AudioState {
        let systemOutput = try AudioProperty(
            system, kAudioHardwarePropertyDefaultSystemOutputDevice
        ).value(AudioObjectID(kAudioObjectUnknown))
        var settings = [
            "default output": try defaultOutputUID(),
            "default system output": try uid(of: systemOutput),
        ]
        for (id, device) in try outputs() {
            settings["\(device.uid) name"] = device.name
            settings["\(device.uid) sample rate"] = String(
                try AudioProperty(id, kAudioDevicePropertyNominalSampleRate).value(Float64(0))
            )
            settings["\(device.uid) buffer frames"] = String(
                try AudioProperty(id, kAudioDevicePropertyBufferFrameSize).value(UInt32(0))
            )
            try addControls(of: id, uid: device.uid, to: &settings)
        }
        return AudioState(settings: settings)
    }

    private static func addControls(
        of id: AudioObjectID,
        uid: String,
        to settings: inout [String: String]
    ) throws {
        // Element 0 is the main control. The others are the first two channels.
        for element in AudioObjectPropertyElement(0)...2 {
            var volume = AudioProperty(
                id, kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput
            )
            volume.address.mElement = element
            if volume.exists {
                settings["\(uid) volume \(element)"] = String(try volume.value(Float32(0)))
            }
            var mute = AudioProperty(
                id, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput
            )
            mute.address.mElement = element
            if mute.exists {
                settings["\(uid) mute \(element)"] = String(try mute.value(UInt32(0)))
            }
        }
    }

    private static func uid(of device: AudioObjectID) throws -> String {
        try AudioProperty(device, kAudioDevicePropertyDeviceUID).string()
    }

    private static func describe(_ id: AudioObjectID) throws -> OutputDevice {
        let transport = try AudioProperty(id, kAudioDevicePropertyTransportType).value(UInt32(0))
        let kind: OutputDevice.Kind = switch transport {
        case kAudioDeviceTransportTypeVirtual: .virtual
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate: .aggregate
        default: .hardware
        }
        let owner = AudioProperty(id, kAudioObjectPropertyCreator)
        return OutputDevice(
            uid: try uid(of: id),
            name: try AudioProperty(id, kAudioObjectPropertyName).string(),
            kind: kind,
            owner: owner.exists ? try owner.string() : nil
        )
    }
}
