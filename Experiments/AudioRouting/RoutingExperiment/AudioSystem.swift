import CoreAudio
import Darwin
import RoutingSupport

/// Read-only access to the devices and settings of this Mac.
enum AudioSystem {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    static func outputs() throws -> [(id: AudioObjectID, device: AudioDevice)] {
        try devices().filter {
            try streamCount(of: $0.id, scope: kAudioObjectPropertyScopeOutput) > 0
        }
    }

    static func devices() throws -> [(id: AudioObjectID, device: AudioDevice)] {
        let owners = try deviceOwners()
        return try AudioProperty(system, kAudioHardwarePropertyDevices).objects().map {
            ($0, try describe($0, owner: owners[$0]))
        }
    }

    /// Sample rate and streams of a device, on one line.
    static func format(of device: AudioObjectID) throws -> String {
        let rate = try AudioProperty(
            device, kAudioDevicePropertyNominalSampleRate
        ).value(Float64(0))
        let input = try streamFormats(of: device, scope: kAudioObjectPropertyScopeInput)
        let output = try streamFormats(of: device, scope: kAudioObjectPropertyScopeOutput)
        return "\(rate) Hz, input streams \(input), output streams \(output)"
    }

    private static func streamFormats(
        of device: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) throws -> [String] {
        try AudioProperty(device, kAudioDevicePropertyStreams, scope: scope).objects().map {
            // The physical format is closer to what the hardware receives.
            let format = try AudioProperty($0, kAudioStreamPropertyPhysicalFormat)
                .value(AudioStreamBasicDescription())
            return "\(format.mChannelsPerFrame) ch, \(format.mBitsPerChannel) bit, "
                + "\(format.mSampleRate) Hz"
        }
    }

    /// Processes that Core Audio knows. One that ends while it is read is reported and skipped.
    static func processes() throws -> [AudioProcess] {
        let known = Dictionary(uniqueKeysWithValues: try devices().map { ($0.id, $0.device) })
        return try AudioProperty(system, kAudioHardwarePropertyProcessObjectList).objects()
            .compactMap { process in
                do {
                    return try describe(process: process, known: known)
                } catch {
                    log("process \(process) could not be read: \(error)")
                    return nil
                }
            }
    }

    private static func describe(
        process: AudioObjectID,
        known: [AudioObjectID: AudioDevice]
    ) throws -> AudioProcess {
        func isSet(_ selector: AudioObjectPropertySelector) throws -> Bool {
            try AudioProperty(process, selector).value(UInt32(0)) != 0
        }
        func devices(_ scope: AudioObjectPropertyScope) throws -> [AudioDevice?] {
            try AudioProperty(process, kAudioProcessPropertyDevices, scope: scope).objects()
                .map { known[$0] }
        }
        return AudioProcess(
            pid: try AudioProperty(process, kAudioProcessPropertyPID).value(pid_t(0)),
            bundleID: try AudioProperty(process, kAudioProcessPropertyBundleID).string(),
            isRunningInput: try isSet(kAudioProcessPropertyIsRunningInput),
            isRunningOutput: try isSet(kAudioProcessPropertyIsRunningOutput),
            inputDevices: try devices(kAudioObjectPropertyScopeInput),
            outputDevices: try devices(kAudioObjectPropertyScopeOutput)
        )
    }

    /// Bundle ID of the plug-in that provides each device.
    ///
    /// The creator property of a device is not enough. It names Core Audio even for eqMac's.
    private static func deviceOwners() throws -> [AudioObjectID: String] {
        var owners: [AudioObjectID: String] = [:]
        for plugIn in try AudioProperty(system, kAudioHardwarePropertyPlugInList).objects() {
            // Core Audio's own plug-in has no device list.
            let devices = AudioProperty(plugIn, kAudioPlugInPropertyDeviceList)
            guard devices.exists else { continue }
            let bundleID = try AudioProperty(plugIn, kAudioPlugInPropertyBundleID).string()
            for device in try devices.objects() {
                owners[device] = bundleID
            }
        }
        return owners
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

    private static func describe(_ id: AudioObjectID, owner: String?) throws -> AudioDevice {
        let transport = try AudioProperty(id, kAudioDevicePropertyTransportType).value(UInt32(0))
        let kind: AudioDevice.Kind = switch transport {
        case kAudioDeviceTransportTypeVirtual: .virtual
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate: .aggregate
        default: .hardware
        }
        return AudioDevice(
            uid: try uid(of: id),
            name: try AudioProperty(id, kAudioObjectPropertyName).string(),
            kind: kind,
            owner: owner
        )
    }
}
