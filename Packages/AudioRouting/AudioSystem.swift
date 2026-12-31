import CoreAudio
import Darwin

/// Read-only access to the devices and processes of this Mac.
enum AudioSystem {
    static let object = AudioObjectID(kAudioObjectSystemObject)

    /// - Returns: The conditions, and whether every process could be read. If not, the snapshot
    ///   assumes the worst about it, and another reading must follow.
    static func read() throws -> (snapshot: AudioSnapshot, isComplete: Bool) {
        let processes = try processes()
        return (
            AudioSnapshot(output: try output(), processes: processes, ownPID: getpid()),
            !processes.contains { $0.input == .unreadable }
        )
    }

    /// The default output, or nil if there is none.
    static func defaultOutput() throws -> AudioObjectID? {
        let device = try AudioProperty(object, kAudioHardwarePropertyDefaultOutputDevice)
            .value(AudioObjectID(kAudioObjectUnknown))
        return device == kAudioObjectUnknown ? nil : device
    }

    static func processObjects() throws -> [AudioObjectID] {
        try AudioProperty(object, kAudioHardwarePropertyProcessObjectList).objects()
    }

    /// The Core Audio object for this process, which the tap must exclude.
    static func ownProcessObject() throws -> AudioObjectID {
        var address = AudioProperty(
            object, kAudioHardwarePropertyTranslatePIDToProcessObject
        ).address
        var pid = getpid()
        var process = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let operation = "Finding Sonora's own process object"
        try CoreAudioError.check(
            AudioObjectGetPropertyData(
                object, &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process
            ),
            operation
        )
        // An unknown process is reported without an error status.
        guard process != kAudioObjectUnknown else {
            throw CoreAudioError(operation: operation, status: kAudioHardwareBadObjectError)
        }
        return process
    }

    static func channels(
        of device: AudioObjectID, scope: AudioObjectPropertyScope
    ) throws -> [Int] {
        try AudioProperty(
            device, kAudioDevicePropertyStreamConfiguration, scope: scope
        ).channelsPerBuffer()
    }

    static func streamObjects(
        of device: AudioObjectID, scope: AudioObjectPropertyScope
    ) throws -> [AudioObjectID] {
        try AudioProperty(device, kAudioDevicePropertyStreams, scope: scope).objects()
    }

    static func streams(
        of device: AudioObjectID, scope: AudioObjectPropertyScope
    ) throws -> [AudioStream] {
        try streamObjects(of: device, scope: scope).map { stream in
            let format = try AudioProperty(stream, kAudioStreamPropertyVirtualFormat)
                .value(AudioStreamBasicDescription())
            return AudioStream(
                id: stream, sampleRate: format.mSampleRate, channels: format.mChannelsPerFrame,
                bytesPerFrame: format.mBytesPerFrame, flags: format.mFormatFlags,
                isFloat32: format.mFormatID == kAudioFormatLinearPCM
                    && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
                    && format.mBitsPerChannel == 32
            )
        }
    }

    static func uid(of device: AudioObjectID) throws -> String {
        try AudioProperty(device, kAudioDevicePropertyDeviceUID).string()
    }

    /// Hertz.
    static func sampleRate(of device: AudioObjectID) throws -> Double {
        try AudioProperty(device, kAudioDevicePropertyNominalSampleRate).value(Float64(0))
    }

    private static func output() throws -> AudioSnapshot.Output? {
        // A device that was just disconnected can stay the default for a moment.
        guard let device = try defaultOutput(),
              try AudioProperty(device, kAudioDevicePropertyDeviceIsAlive).value(UInt32(0)) != 0
        else { return nil }
        return AudioSnapshot.Output(
            device: try describe(device, owner: deviceOwners()[device]),
            sampleRate: try sampleRate(of: device),
            channels: try channels(of: device, scope: kAudioObjectPropertyScopeOutput),
            streams: try streams(of: device, scope: kAudioObjectPropertyScopeOutput)
        )
    }

    private static func processes() throws -> [AudioProcess] {
        let owners = try deviceOwners()
        return try processObjects().compactMap { process in
            do {
                return try describe(process: process, owners: owners)
            } catch {
                // A process can end while it is read. One that is still there may be recording, and
                // playing too: otherwise a failed reading would look like the end of playback.
                guard try processObjects().contains(process) else { return nil }
                return AudioProcess(pid: try pid(of: process), input: .unreadable,
                                    isRunningOutput: true)
            }
        }
    }

    private static func describe(
        process: AudioObjectID, owners: [AudioObjectID: String]
    ) throws -> AudioProcess {
        func isSet(_ selector: AudioObjectPropertySelector) throws -> Bool {
            try AudioProperty(process, selector).value(UInt32(0)) != 0
        }
        let input: AudioProcess.Input
        if try isSet(kAudioProcessPropertyIsRunningInput) {
            input = .running(
                try AudioProperty(
                    process, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput
                ).objects().map { device in
                    do {
                        return try describe(device, owner: owners[device])
                    } catch is CoreAudioError {
                        // An unknown device counts as a microphone.
                        return nil
                    }
                }
            )
        } else {
            input = .idle
        }
        return AudioProcess(
            pid: try pid(of: process), input: input,
            isRunningOutput: try isSet(kAudioProcessPropertyIsRunningOutput)
        )
    }

    static func pid(of process: AudioObjectID) throws -> pid_t {
        try AudioProperty(process, kAudioProcessPropertyPID).value(pid_t(0))
    }

    /// Bundle ID of the plug-in that provides each device.
    ///
    /// The creator property of a device is not enough. It names Core Audio even for eqMac's.
    private static func deviceOwners() throws -> [AudioObjectID: String] {
        var owners: [AudioObjectID: String] = [:]
        for plugIn in try AudioProperty(object, kAudioHardwarePropertyPlugInList).objects() {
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
            owner: owner,
            inputStreams: try AudioProperty(
                id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput
            ).objects().count
        )
    }
}
