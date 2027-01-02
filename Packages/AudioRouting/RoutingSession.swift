import RealtimeAudio

/// Why a session, or its second device, did not open.
public enum SessionOpeningError: Error {
    case unsupported(UnsupportedOutput)
    /// The conditions changed while it opened.
    case cancelled
    case failed(any Error)
    /// Something could not be released, so the original audio may stay muted while this process
    /// runs. No other session may open.
    case releaseFailed([ReleaseFailure], cause: any Error)
}

/// Captures the audio of the Mac and plays it on one output.
///
/// It starts by confirming: the original stays audible and Sonora plays silence. `mute` opens a
/// second tap that silences the original, and only then can the equalized audio be heard.
///
/// Opening and releasing can take seconds. Use a session from one thread, not the main one.
public final class RoutingSession {
    /// Longest time that Sonora plays after the last callback that mutes the original. It covers
    /// several callbacks at the usual buffer sizes.
    static let muterMaximumAge = 0.1
    /// Longest time that Sonora plays before the muting tap captures sound.
    private static let muterSignalLimit = 2.0
    private static let silencePolls = 50
    private static let silencePollSeconds = 0.005

    private let output: AudioDevice
    private let hardware: any SessionHardware
    private let keeper: TapReader
    private let muterMaximumAge: Double
    private var muter: TapReader?
    private var isOpen = true
    private var releaseFailures: [ReleaseFailure] = []
    private var finalStats: RAStats?

    /// The playing callback only. Reading its counters must not consume the signal peaks.
    package var playbackStats: RAStats {
        finalStats ?? RAProcessorReadStats(keeper.processor)
    }

    /// Hertz.
    public var sampleRate: Double { keeper.sampleRate }

    /// - Parameters:
    ///   - program: Makes the first program for a sample rate in hertz.
    ///   - isCurrent: Reads the conditions again and returns whether they still allow a session.
    /// - Throws: `SessionOpeningError`.
    public convenience init(
        output: AudioDevice,
        program: (Double) throws -> RAProgram,
        isCurrent: () throws -> Bool
    ) throws {
        try self.init(
            output: output, hardware: CoreAudioHardware(), program: program, isCurrent: isCurrent
        )
    }

    /// - Parameter muterMaximumAge: Seconds. Tests raise it, because they do not run in real time.
    init(
        output: AudioDevice,
        hardware: any SessionHardware,
        muterMaximumAge: Double = RoutingSession.muterMaximumAge,
        program: (Double) throws -> RAProgram,
        isCurrent: () throws -> Bool
    ) throws {
        self.output = output
        self.hardware = hardware
        self.muterMaximumAge = muterMaximumAge
        keeper = try TapReader(
            .unmuted, output: output, hardware: hardware, program: program, isCurrent: isCurrent
        )
    }

    /// Mutes the original and starts to play. Call it only after sound was captured.
    ///
    /// The callback stays silent until the second tap runs, and stops for good if it fails.
    /// - Throws: `SessionOpeningError`. The original is then audible, except after
    ///   `releaseFailed`.
    public func mute(isCurrent: () throws -> Bool) throws {
        guard isOpen else { throw SessionOpeningError.failed(SessionError.notOpen) }
        guard muter == nil else { throw SessionOpeningError.failed(SessionError.alreadyMuting) }
        let muter: TapReader
        do {
            // This reader never becomes audible, so its program does not matter.
            muter = try TapReader(
                .mutedWhenTapped, output: output, hardware: hardware,
                program: { _ in
                    var silent = RAProgram()
                    silent.preamp = 1
                    return silent
                },
                // The closure of the caller could release this session or mute from it. After a
                // fault nothing could play, so the original must not be muted.
                isCurrent: { try isCurrent() && isOpen && self.muter == nil && !hasFault }
            )
        } catch SessionOpeningError.releaseFailed(let failures, let cause) {
            // The original may stay muted, so a later release must not look like a success.
            releaseFailures += failures
            throw SessionOpeningError.releaseFailed(failures, cause: cause)
        }
        self.muter = muter
        RAProcessorRequireMuter(
            keeper.processor, muter.processor, muterMaximumAge, Self.muterSignalLimit
        )
    }

    /// Starts to play as soon as the second tap runs. Call it repeatedly after `mute`.
    ///
    /// - Returns: Whether the equalized audio was allowed to play.
    public func playWhenMuted() -> Bool {
        guard isOpen, !hasFault, let muter,
              RAProcessorReadStats(muter.processor).firstCallbackTicks != 0 else { return false }
        RAProcessorSetAudible(keeper.processor, true)
        return true
    }

    /// Changes the equalizer without a click. The last request wins.
    ///
    /// - Returns: Whether the program was valid.
    public func setProgram(_ program: RAProgram) -> Bool {
        guard isOpen else { return false }
        var program = program
        return RAProcessorSetProgram(keeper.processor, &program) != 0
    }

    /// - Returns: What the callbacks did since the last call, or nil after the release.
    public func read() -> SessionReading? {
        guard isOpen else { return nil }
        let peaks = RAProcessorTakePeaks(keeper.processor)
        return SessionReading(
            capture: RAProcessorReadStats(keeper.processor),
            muting: muter.map { RAProcessorReadStats($0.processor) },
            inputPeak: peaks.input,
            outputPeak: peaks.output,
            hasFault: hasFault
        )
    }

    /// Whether a callback stopped for good. Use it only while the session is open.
    private var hasFault: Bool {
        RAProcessorStopRequested(keeper.processor)
            || RAProcessorMuterLost(keeper.processor)
            || muter.map { RAProcessorStopRequested($0.processor) } ?? false
    }

    /// Whether both devices still have the streams that were approved.
    public func hasApprovedLayout() throws -> Bool {
        guard isOpen else { return false }
        return try keeper.hasApprovedLayout() && muter?.hasApprovedLayout() ?? true
    }

    /// Fades out, gives the original audio back and releases everything. Later calls return the
    /// same result.
    ///
    /// - Returns: The steps that failed. If there are any, no other session may open, because the
    ///   original audio may stay muted until this process ends.
    public func release() -> [ReleaseFailure] {
        guard isOpen else { return releaseFailures }
        isOpen = false
        RAProcessorSetAudible(keeper.processor, false)
        // A stopped device never confirms silence, so the wait has a limit.
        if muter != nil {
            for _ in 0..<Self.silencePolls where !RAProcessorIsSilent(keeper.processor) {
                hardware.wait(seconds: Self.silencePollSeconds)
            }
        }
        if muter == nil || RAProcessorIsSilent(keeper.processor) {
            releaseFailures += (muter?.release() ?? []) + keeper.release()
        } else {
            // This session could still be heard, so it stops before the original returns. If it
            // does not stop, the original stays muted, because both would play at once.
            let failures = keeper.release()
            releaseFailures += failures
            if !failures.contains(where: { $0.step == TapReader.deviceStep }) {
                releaseFailures += muter?.release() ?? []
            }
        }
        // Include the fade and any callbacks since the last engine tick.
        finalStats = RAProcessorReadStats(keeper.processor)
        // The first callback reads the memory of the second one. If any of them could still run,
        // neither is freed.
        if releaseFailures.isEmpty {
            RAProcessorDestroy(keeper.processor)
            if let muter { RAProcessorDestroy(muter.processor) }
        }
        return releaseFailures
    }

    deinit {
        // Without this, the original would stay muted. Nobody is left to receive a failure, and
        // only the end of the process then returns the original.
        if isOpen, !release().isEmpty {
            fatalError("A session was dropped and could not be released")
        }
    }
}

/// What the callbacks of a session have done.
public struct SessionReading {
    public let capture: RAStats
    /// Nil before the original is muted.
    public let muting: RAStats?
    /// Highest linear amplitudes since the previous reading.
    public let inputPeak: Float
    public let outputPeak: Float
    /// Whether playback stopped for good. Only a new session can continue.
    public let hasFault: Bool
}
