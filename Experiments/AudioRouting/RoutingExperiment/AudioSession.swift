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
    case playbackOverOriginal
    case tapStillUnmuted
}

/// Identity and format of one stream, to detect a replacement with the same layout.
private struct StreamDescription: Equatable {
    let id: AudioObjectID
    let sampleRate: Double
    let flags: AudioFormatFlags
    let channels: UInt32
    let bytesPerFrame: UInt32
}

/// What a new session does with the original sound, the device inputs and captured audio.
struct SessionConfiguration {
    let tapMode: TapMode
    let disablesDeviceInputs: Bool
    /// Applies from the first callback.
    var playback = SessionDirector.Playback.silent
}

/// A running tap, private aggregate device and callback.
@MainActor
final class AudioSession {
    private static let streamWaitSeconds = 2.0
    /// Several callbacks at the usual buffer sizes. The longest time that both sounds can overlap.
    private static let muterMaximumAge = 0.1
    /// Longest wait for a muting session to capture sound.
    static let muterSignalLimit = 2.0
    private static let silenceWaitSeconds = 0.25

    /// Never freed. If removing the callback fails, Core Audio could still use it, and the
    /// process ends soon after the session.
    private(set) var core: OpaquePointer?
    /// `HostClock` time just before the device starts.
    private(set) var startTime = 0.0
    /// Set when the device stops.
    private(set) var stopTime: Double?
    private(set) var sampleRate = 0.0
    private let disablesDeviceInputs: Bool
    private var tapMode: TapMode
    /// Another session that mutes the original for this one.
    private var muter: (session: AudioSession, evidence: MuteEvidence)?
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var cleanup = CleanupStack()
    private struct Approved {
        let device: AudioObjectID
        let target: AudioObjectID
        let targetUID: String
        let layout: StreamLayout
        let streams: [StreamDescription]
    }

    private var approved: Approved?

    /// Creates and starts everything. If a step fails, the earlier steps are released.
    ///
    /// - Parameter cancellation: Checked just before audio starts. Returns why it must not.
    /// - Throws: `SessionOpeningError`.
    init(
        target: (id: AudioObjectID, device: AudioDevice),
        configuration: SessionConfiguration,
        cancellation: () throws -> String?
    ) throws {
        tapMode = configuration.tapMode
        disablesDeviceInputs = configuration.disablesDeviceInputs
        do {
            try start(target, playback: configuration.playback, cancellation: cancellation)
        } catch {
            throw SessionOpeningError(
                underlying: error, cleanupFailures: release().map { "\($0)" }
            )
        }
    }

    /// - Throws: `AudioSessionError.playbackOverOriginal` if the original sound is audible.
    func play(_ playback: SessionDirector.Playback) throws {
        guard let core else { return }
        let isMutedElsewhere = muter.map { $0.session.isMuting(accordingTo: $0.evidence) } ?? false
        guard tapMode.allows(playback, isMutedElsewhere: isMutedElsewhere) else {
            SRCoreSetMode(core, .silent, 0)
            throw AudioSessionError.playbackOverOriginal
        }
        switch playback {
        case .silent: SRCoreSetMode(core, .silent, 0)
        case .marker: SRCoreSetMode(core, .marker, 0)
        case .captured(let gain): SRCoreSetMode(core, .play, gain)
        }
    }

    /// Whether the original is muted because this session reads its tap.
    ///
    /// Nothing reports the muting itself, and this does not notice a session that stalls later.
    /// The callback does.
    func isMuting(accordingTo evidence: MuteEvidence) -> Bool {
        guard tapMode == .mutedWhenTapped, stopTime == nil, let core else { return false }
        let stats = SRCoreReadStats(core)
        let ticks = switch evidence {
        case .firstCallback: stats.firstCallbackTicks
        case .firstSignal: stats.firstSignalTicks
        }
        return ticks != 0 && !SRCoreStopRequested(core)
    }

    /// Lets this session play while `muter` mutes the original.
    func rely(on muter: AudioSession, after evidence: MuteEvidence) {
        self.muter = (muter, evidence)
        guard let core, let muterCore = muter.core else { return }
        SRCoreRequireMuter(core, muterCore, Self.muterMaximumAge, Self.muterSignalLimit)
    }

    /// Goes silent, and waits until the callback has written silence.
    ///
    /// - Returns: Whether that was observed.
    func confirmSilence() -> Bool {
        guard let core else { return true }
        SRCoreSetMode(core, .silent, 0)
        // The first callback to finish may have started before the change.
        let needed = SRCoreReadStats(core).callbacks + 2
        let limit = HostClock.now + Self.silenceWaitSeconds
        while SRCoreReadStats(core).callbacks < needed {
            guard HostClock.now < limit else { return false }
            Thread.sleep(forTimeInterval: 0.001)
        }
        return true
    }

    /// Makes the running tap mute the original, and reads the setting back.
    func muteOriginal() throws {
        let property = AudioProperty(tap, kAudioTapPropertyDescription)
        let description = try property.tapDescription()
        description.muteBehavior = .mutedWhenTapped
        try CoreAudioError.check(property.write(description), "Muting the running tap")
        guard try property.tapDescription().muteBehavior == .mutedWhenTapped else {
            throw AudioSessionError.tapStillUnmuted
        }
        tapMode = .mutedWhenTapped
    }

    /// Writes the tap's own description back without changes.
    ///
    /// Whether the status depends on the capture permission is what the experiment asks.
    func rewriteTapDescription() throws -> OSStatus {
        let property = AudioProperty(tap, kAudioTapPropertyDescription)
        return property.write(try property.tapDescription())
    }

    func release() -> [CleanupStack.Failure] {
        cleanup.releaseAll()
    }

    /// Whether the streams still have the layout and formats that were approved.
    func hasApprovedLayout() throws -> Bool {
        guard let approved else { return false }
        return try readStreams(of: approved.device) == approved.streams
            && readLayout(
                of: approved.device, target: approved.target, targetUID: approved.targetUID
            ) == approved.layout
    }

    private func start(
        _ target: (id: AudioObjectID, device: AudioDevice),
        playback: SessionDirector.Playback,
        cancellation: () throws -> String?
    ) throws {
        tap = try createTap()
        let tapUID = try AudioProperty(tap, kAudioTapPropertyUID).string()
        let device = try createAggregate(outputUID: target.device.uid, tapUID: tapUID)
        let layout = try waitForStreams(
            of: device, target: target.id, targetUID: target.device.uid
        )
        log("layout: \(layout)")
        let route = try layout.route()
        approved = Approved(
            device: device, target: target.id, targetUID: target.device.uid, layout: layout,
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
        try play(playback)
        try startCallback(on: device, core: core, cancellation: cancellation)
    }

    private func createTap() throws -> AudioObjectID {
        let description = CATapDescription(
            stereoGlobalTapButExcludeProcesses: [try AudioSystem.ownProcessObject()]
        )
        description.name = "Sonora routing experiment"
        description.isPrivate = true
        description.muteBehavior = switch tapMode {
        case .unmuted: .unmuted
        case .mutedWhenTapped: .mutedWhenTapped
        }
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
        var output: [String: Any] = [kAudioSubDeviceUIDKey: outputUID]
        if disablesDeviceInputs { output[kAudioSubDeviceInputChannelsKey] = 0 }
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Sonora routing experiment",
            kAudioAggregateDeviceUIDKey: AudioDevice.experimentUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceSubDeviceListKey: [output],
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
        target: AudioObjectID,
        targetUID: String
    ) throws -> StreamLayout {
        let limit = Date().addingTimeInterval(Self.streamWaitSeconds)
        while Date() < limit {
            let layout = try readLayout(of: device, target: target, targetUID: targetUID)
            if !layout.inputChannels.isEmpty, !layout.outputChannels.isEmpty {
                return layout
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw AudioSessionError.streamsNotReady
    }

    private func readLayout(
        of device: AudioObjectID,
        target: AudioObjectID,
        targetUID: String
    ) throws -> StreamLayout {
        StreamLayout(
            deviceInputStreams: try AudioSystem.streamCount(
                of: target, scope: kAudioObjectPropertyScopeInput
            ),
            // Without the option, an output with inputs must be refused.
            deviceInputsDisabled: try disablesDeviceInputs && AggregateComposition.disablesInputs(
                try composition(of: device), outputUID: targetUID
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
        guard AggregateComposition.compensatesDrift(
            try composition(of: device), tapUID: tapUID
        ) else {
            throw AudioSessionError.driftCompensationNotApplied
        }
    }

    private func composition(of device: AudioObjectID) throws -> [String: Any] {
        try AudioProperty(device, kAudioAggregateDevicePropertyComposition).dictionary()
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
        startTime = HostClock.now
        try CoreAudioError.check(
            AudioDeviceStart(device, callback), "Starting the aggregate device"
        )
        cleanup.add("device") { [self] in
            try CoreAudioError.check(AudioDeviceStop(device, callback), "Stopping the device")
            stopTime = HostClock.now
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
