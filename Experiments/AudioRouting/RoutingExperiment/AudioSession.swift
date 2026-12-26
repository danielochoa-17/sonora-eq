import CoreAudio
import Foundation
import RealtimeCore
import RoutingSupport

enum AudioSessionError: Error {
    case callbackCoreUnavailable(sampleRate: Double)
    case unsupportedFormat(String)
    case clockNotApplied(expected: String, actual: String)
    case driftCompensationNotApplied
    case streamsNotReady
    case cancelled(String)
}

/// Identity and format of one stream, to detect a replacement with the same layout.
private struct StreamDescription: Equatable {
    let id: AudioObjectID
    let sampleRate: Double
    let flags: AudioFormatFlags
    let channels: UInt32
    let bytesPerFrame: UInt32
}

/// A running tap, private aggregate device and callback.
@MainActor
final class AudioSession {
    private static let streamWaitSeconds = 2.0

    /// Never freed. If removing the callback fails, Core Audio could still use it, and the
    /// process ends soon after the session.
    private(set) var core: OpaquePointer?
    private(set) var startTime = 0.0
    /// Set when the device stops.
    private(set) var stopTime: Double?
    private(set) var sampleRate = 0.0
    private var cleanup = CleanupStack()
    private struct Approved {
        let device: AudioObjectID
        let target: AudioObjectID
        let layout: StreamLayout
        let streams: [StreamDescription]
    }

    private var approved: Approved?

    /// Creates and starts everything. If a step fails, the earlier steps are released.
    ///
    /// - Parameter cancellation: Checked just before audio starts. Returns why it must not.
    init(
        target: (id: AudioObjectID, device: OutputDevice),
        cancellation: () throws -> String?
    ) throws {
        do {
            try start(target, cancellation: cancellation)
        } catch {
            for failure in release() { log("cleanup failed: \(failure)") }
            throw error
        }
    }

    func release() -> [CleanupStack.Failure] {
        cleanup.releaseAll()
    }

    /// Whether the streams still have the layout and formats that were approved.
    func hasApprovedLayout() throws -> Bool {
        guard let approved else { return false }
        return try readStreams(of: approved.device) == approved.streams
            && readLayout(of: approved.device, target: approved.target) == approved.layout
    }

    private func start(
        _ target: (id: AudioObjectID, device: OutputDevice),
        cancellation: () throws -> String?
    ) throws {
        let tap = try createTap()
        let tapUID = try AudioProperty(tap, kAudioTapPropertyUID).string()
        let device = try createAggregate(outputUID: target.device.uid, tapUID: tapUID)
        let layout = try waitForStreams(of: device, target: target.id)
        log("layout: \(layout)")
        let route = try layout.route()
        approved = Approved(
            device: device, target: target.id, layout: layout,
            streams: try readStreams(of: device)
        )
        try verifyClock(of: device, expected: target.device.uid, tapUID: tapUID)

        sampleRate = try AudioProperty(
            device, kAudioDevicePropertyNominalSampleRate
        ).value(Float64(0))
        guard let core = SRCoreCreate(sampleRate, route) else {
            throw AudioSessionError.callbackCoreUnavailable(sampleRate: sampleRate)
        }
        self.core = core
        try startCallback(on: device, core: core, cancellation: cancellation)
    }

    private func createTap() throws -> AudioObjectID {
        let description = CATapDescription(
            stereoGlobalTapButExcludeProcesses: [try AudioSystem.ownProcessObject()]
        )
        description.name = "Sonora routing experiment"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        var tap = AudioObjectID(kAudioObjectUnknown)
        try CoreAudioError.check(
            AudioHardwareCreateProcessTap(description, &tap), "Creating the process tap"
        )
        cleanup.add("tap") {
            try CoreAudioError.check(AudioHardwareDestroyProcessTap(tap), "Destroying the tap")
        }
        return tap
    }

    private func createAggregate(outputUID: String, tapUID: String) throws -> AudioObjectID {
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Sonora routing experiment",
            kAudioAggregateDeviceUIDKey: "sonora.experiment.\(UUID().uuidString)",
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
        cleanup.add("aggregate device") {
            try CoreAudioError.check(
                AudioHardwareDestroyAggregateDevice(device), "Destroying the aggregate device"
            )
        }
        return device
    }

    /// The streams of a new aggregate device can take a moment to appear.
    private func waitForStreams(
        of device: AudioObjectID,
        target: AudioObjectID
    ) throws -> StreamLayout {
        let limit = Date().addingTimeInterval(Self.streamWaitSeconds)
        while Date() < limit {
            let layout = try readLayout(of: device, target: target)
            if !layout.inputChannels.isEmpty, !layout.outputChannels.isEmpty {
                return layout
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw AudioSessionError.streamsNotReady
    }

    private func readLayout(
        of device: AudioObjectID,
        target: AudioObjectID
    ) throws -> StreamLayout {
        StreamLayout(
            deviceInputStreams: try AudioSystem.streamCount(
                of: target, scope: kAudioObjectPropertyScopeInput
            ),
            inputChannels: try channels(of: device, scope: kAudioObjectPropertyScopeInput),
            outputChannels: try channels(of: device, scope: kAudioObjectPropertyScopeOutput)
        )
    }

    private func channels(
        of device: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) throws -> [Int] {
        try AudioProperty(
            device, kAudioDevicePropertyStreamConfiguration, scope: scope
        ).channelsPerBuffer()
    }

    /// - Throws: `AudioSessionError.unsupportedFormat` unless every stream is 32-bit float PCM.
    private func readStreams(of device: AudioObjectID) throws -> [StreamDescription] {
        var descriptions: [StreamDescription] = []
        for scope in [kAudioObjectPropertyScopeInput, kAudioObjectPropertyScopeOutput] {
            let streams = try AudioProperty(
                device, kAudioDevicePropertyStreams, scope: scope
            ).objects()
            for stream in streams {
                let format = try AudioProperty(stream, kAudioStreamPropertyVirtualFormat)
                    .value(AudioStreamBasicDescription())
                guard format.mFormatID == kAudioFormatLinearPCM,
                      format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                      format.mBitsPerChannel == 32 else {
                    throw AudioSessionError.unsupportedFormat("\(format)")
                }
                descriptions.append(StreamDescription(
                    id: stream, sampleRate: format.mSampleRate, flags: format.mFormatFlags,
                    channels: format.mChannelsPerFrame, bytesPerFrame: format.mBytesPerFrame
                ))
            }
        }
        return descriptions
    }

    /// Confirms that the device accepted the clock settings, not that they work.
    private func verifyClock(
        of device: AudioObjectID,
        expected: String,
        tapUID: String
    ) throws {
        let actual = try AudioProperty(
            device, kAudioAggregateDevicePropertyMainSubDevice
        ).string()
        guard actual == expected else {
            throw AudioSessionError.clockNotApplied(expected: expected, actual: actual)
        }
        // The sub-tap objects of a private device cannot be read, so use its composition.
        let composition = try AudioProperty(
            device, kAudioAggregateDevicePropertyComposition
        ).dictionary()
        let taps = composition[kAudioAggregateDeviceTapListKey] as? [[String: Any]] ?? []
        guard taps.count == 1,
              taps[0][kAudioSubTapUIDKey] as? String == tapUID,
              let drift = taps[0][kAudioSubTapDriftCompensationKey] as? Int, drift != 0 else {
            throw AudioSessionError.driftCompensationNotApplied
        }
    }

    private func startCallback(
        on device: AudioObjectID,
        core: OpaquePointer,
        cancellation: () throws -> String?
    ) throws {
        var callback: AudioDeviceIOProcID?
        try CoreAudioError.check(
            AudioDeviceCreateIOProcID(
                device, SRCoreIOProc, UnsafeMutableRawPointer(core), &callback
            ),
            "Registering the callback"
        )
        cleanup.add("callback") {
            guard let callback else { return }
            try CoreAudioError.check(
                AudioDeviceDestroyIOProcID(device, callback), "Removing the callback"
            )
        }
        try observeOverloads(of: device, core: core)
        if let reason = try cancellation() { throw AudioSessionError.cancelled(reason) }
        startTime = ProcessInfo.processInfo.systemUptime
        try CoreAudioError.check(
            AudioDeviceStart(device, callback), "Starting the aggregate device"
        )
        cleanup.add("device") { [self] in
            try CoreAudioError.check(AudioDeviceStop(device, callback), "Stopping the device")
            stopTime = ProcessInfo.processInfo.systemUptime
        }
    }

    private func observeOverloads(of device: AudioObjectID, core: OpaquePointer) throws {
        var address = AudioProperty(device, kAudioDeviceProcessorOverload).address
        let client = UnsafeMutableRawPointer(core)
        try CoreAudioError.check(
            AudioObjectAddPropertyListener(device, &address, SRCoreOverloadListener, client),
            "Observing overloads"
        )
        cleanup.add("overload listener") {
            try CoreAudioError.check(
                AudioObjectRemovePropertyListener(
                    device, &address, SRCoreOverloadListener, client
                ),
                "Removing the overload listener"
            )
        }
    }
}
