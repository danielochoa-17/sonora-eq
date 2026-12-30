import CoreAudio
import Foundation
import RealtimeCore
import RoutingSupport

/// One bounded, supervised run.
@MainActor
final class ExperimentRun {
    private static let startupLimit = 60.0
    private static let releaseLimit = 10.0
    private static let tick = 0.2
    /// Destruction of an aggregate device is asynchronous.
    private static let settleLimit = 3.0
    /// Longest wait for the second tap to capture sound.
    private static let muteLimit = 2.0
    private static let mutePollInterval = 0.001

    /// The launch script counts time while the Mac sleeps, and the internal deadline does not.
    private static let sleepAllowance = 100.0

    private let options: RunOptions
    /// Lines about the end of an observation. Writing can block, so they wait for the release.
    private var deferredLog: [String] = []

    init(options: RunOptions) {
        self.options = options
    }

    /// Seconds after which the launch script may assume that the internal deadline failed.
    var externalLimit: Double {
        let fixed = Self.startupLimit + longestRun + 3 * Self.releaseLimit
        guard case .rebuild = options.program else { return fixed }
        return fixed + Self.sleepAllowance
    }

    private var longestRun: Double {
        SessionDirector.longestDuration(program: options.program, seconds: options.seconds)
    }

    private struct Target {
        let id: AudioObjectID
        let device: AudioDevice
        /// Differs from the target only in a coexistence run.
        let defaultUID: String
    }

    /// Returns whether the run completed with captured signal and unchanged audio settings.
    /// A rebuild run prints changed settings but accepts them.
    func perform() throws -> Bool {
        let deadline = Deadline(seconds: Self.startupLimit, graceSeconds: Self.releaseLimit)
        let before = try AudioSystem.state()
        let target = try approvedTarget(options.output)
        log("target: \(target.device.name) [\(target.device.uid)]")
        logFormat(of: target, "before")

        let isComplete: Bool
        switch options.program {
        case .silent, .selfCapture, .playback, .unmuted, .liveMute, .secondTap:
            isComplete = try performSession(on: target, deadline: deadline)
        case .confirmThenMute:
            isComplete = performSequence(mutingSessions: 1, deadline: deadline)
        case .rebuild(let count):
            isComplete = performSequence(mutingSessions: count, deadline: deadline)
        }
        deadline.reset(to: Self.releaseLimit)
        logFormat(of: target, "after")
        let isUnchanged = try reportChanges(since: before)
        if case .rebuild = options.program {
            // The operator switches outputs during this run, so changes are expected.
            return isComplete
        }
        return isComplete && isUnchanged
    }

    private func approvedTarget(_ policy: OutputPolicy) throws -> Target {
        let outputs = try AudioSystem.outputs()
        let defaultUID = try AudioSystem.defaultOutputUID()
        let approved = try policy.approvedTarget(
            among: outputs.map(\.device), defaultUID: defaultUID
        )
        guard let output = outputs.first(where: { $0.device == approved }) else {
            throw OutputPolicyError.targetNotFound(uid: approved.uid)
        }
        return Target(id: output.id, device: output.device, defaultUID: defaultUID)
    }

    private func openSession(
        on target: Target,
        tapMode: TapMode,
        playback: SessionDirector.Playback = .silent,
        deadline: Deadline
    ) throws -> AudioSession {
        try AudioSession(
            target: (target.id, target.device),
            configuration: SessionConfiguration(
                tapMode: tapMode, disablesDeviceInputs: options.disablesDeviceInputs,
                playback: playback
            )
        ) {
            // The signal is read last, because reading the output can block.
            try changedDefaultOutput(from: target) ?? deadline.stopRequest
        }
    }

    // MARK: - One session

    private func performSession(on target: Target, deadline: Deadline) throws -> Bool {
        let session: AudioSession
        do {
            session = try openSession(
                on: target, tapMode: options.program.firstTapMode, deadline: deadline
            )
        } catch let error as SessionOpeningError {
            log("startup failed: \(error.underlying)")
            error.cleanupFailures.forEach { log("cleanup failed: \($0)") }
            return false
        }
        deadline.reset(to: longestRun + Self.releaseLimit)
        if options.simulatesHang {
            log("Simulating a hang. The deadline should end this process.")
            while true { Thread.sleep(forTimeInterval: 1) }
        }
        if case .unmuted(checksPermission: true) = options.program { checkPermission(session) }

        var director = SessionDirector(
            program: options.program, seconds: options.seconds,
            isCoexisting: options.output.allowsCoexistence
        )
        var observation = observe(session, on: target, director: &director, deadline: deadline)
        var transition: Transition?
        if observation.ending == .completed {
            switch options.program {
            case .liveMute:
                (observation, transition) = muteAndPlay(session, on: target, deadline: deadline)
            case .secondTap(let evidence):
                (observation, transition) = muteWithSecondTap(
                    session, playingAfter: evidence, on: target, deadline: deadline
                )
            default: break
            }
        }
        deadline.reset(to: Self.releaseLimit)
        let failures = session.release()
        failures.forEach { log("cleanup failed: \($0)") }

        let ending = report(session, observation)
        if let transition { log(transition.description(of: session)) }
        log("exit reason: \(ending.reason)")
        return ending == .completed && failures.isEmpty
    }

    /// Records whether writing to the tap reveals a missing permission. Apple documents no such use.
    private func checkPermission(_ session: AudioSession) {
        do {
            log("tap description write status: \(try session.rewriteTapDescription())")
        } catch {
            log("tap description could not be read: \(error)")
        }
    }

    private func muteAndPlay(
        _ session: AudioSession,
        on target: Target,
        deadline: Deadline
    ) -> (Observation, Transition?) {
        if let core = session.core,
           let ending = interruption(session, core: core, target: target)
            ?? stopped(by: deadline) {
            return (Observation(ending: ending), nil)
        }
        // A blocked call must not keep the original muted for the rest of a longer limit.
        deadline.reset(to: options.seconds + Self.releaseLimit)
        let requested = HostClock.now
        do {
            try session.muteOriginal()
            let confirmed = HostClock.now
            // Peaks from before muting must not count as signal during it.
            if let core = session.core { _ = SRCoreTakePeaks(core) }
            try session.play(.captured(gain: SessionDirector.boundedGain))
            var director = SessionDirector.boundedPlayback(seconds: options.seconds)
            var observation = observe(
                session, on: target, director: &director, deadline: deadline
            )
            if let core = session.core, SRCoreReadStats(core).firstOutputTicks == 0,
               observation.ending == .completed {
                observation.ending = .inconclusive("nothing was played")
            }
            return (observation, .live(requested: requested, confirmed: confirmed))
        } catch {
            return (Observation(ending: .inconclusive("\(error)")), nil)
        }
    }

    /// Mutes the original with a second session, so that `session` never stops capturing.
    ///
    /// Sonora's callback goes silent if the second one stops, so an error leaves a gap.
    private func muteWithSecondTap(
        _ session: AudioSession,
        playingAfter playEvidence: MuteEvidence?,
        on target: Target,
        deadline: Deadline
    ) -> (Observation, Transition?) {
        deadline.reset(to: SessionSequenceLimits.opening + Self.releaseLimit)
        let muter: AudioSession
        do {
            muter = try openSession(on: target, tapMode: .mutedWhenTapped, deadline: deadline)
        } catch let error as SessionOpeningError {
            endProcess(ifFailed: error.cleanupFailures)
            return (Observation(ending: .inconclusive("\(error.underlying)")), nil)
        } catch {
            return (Observation(ending: .inconclusive("\(error)")), nil)
        }

        let evidence = playEvidence ?? .firstSignal
        let limit = HostClock.now + Self.muteLimit
        while !muter.isMuting(accordingTo: evidence), HostClock.now < limit, deadline.stopRequest == nil {
            Thread.sleep(forTimeInterval: Self.mutePollInterval)
        }
        var observation: Observation
        let before = session.core.map(SRCoreReadStats)
        if let ending = stopped(by: deadline) {
            observation = Observation(ending: ending)
        } else if muter.isMuting(accordingTo: evidence), HostClock.now < limit {
            observation = playWhileMuted(
                session, by: muter, after: evidence, plays: playEvidence != nil, on: target,
                deadline: deadline
            )
        } else {
            observation = Observation(ending: .inconclusive("the second tap did not start in time"))
        }

        deadline.reset(to: Self.releaseLimit)
        let after = session.core.map(SRCoreReadStats)
        // Silence comes before the original returns. Logging can block, so it waits.
        let isSilent = session.confirmSilence()
        if !isSilent { endProcess(ifFailed: session.release().map { "\($0)" }) }
        let muterPeak = muter.core.map { SRCoreTakePeaks($0).input } ?? 0
        endProcess(ifFailed: muter.release().map { "second tap: \($0)" })
        if !isSilent {
            log("The first session did not confirm silence, so it was released first.")
        }
        if let before, let after {
            log("""
                first session while muted:
                  callbacks: \(after.callbacks - before.callbacks)
                  discontinuities: \
                input \(after.inputDiscontinuities - before.inputDiscontinuities), \
                output \(after.outputDiscontinuities - before.outputDiscontinuities)
                """)
            if playEvidence != nil, after.firstOutputTicks == 0, observation.ending == .completed {
                observation.ending = .inconclusive("nothing was played")
            }
        }
        // The callback can notice this after the last reading.
        if let core = session.core, SRCoreMuterLost(core), observation.ending == .completed {
            observation.ending = .interrupted("the second tap stopped, so playback stopped")
        }
        log("second tap:")
        let muterEnding = report(
            muter, Observation(ending: .completed, highestInput: muterPeak)
        )
        if observation.ending == .completed { observation.ending = muterEnding }
        return (observation, .secondTap(muter: muter))
    }

    /// The original may stay muted, and ending the process is the only way left to return it.
    private func endProcess(ifFailed steps: [String]) {
        guard !steps.isEmpty else { return }
        log("cleanup failed: \(steps). The process ends now.\nresult: failed")
        exit(1)
    }

    private func playWhileMuted(
        _ session: AudioSession,
        by muter: AudioSession,
        after evidence: MuteEvidence,
        plays: Bool,
        on target: Target,
        deadline: Deadline
    ) -> Observation {
        // A blocked call must not keep the original muted for the rest of a longer limit.
        deadline.reset(to: options.seconds + Self.releaseLimit)
        // Peaks from before muting must not count as signal during it.
        if let core = session.core { _ = SRCoreTakePeaks(core) }
        session.rely(on: muter, after: evidence)
        var director = SessionDirector(
            program: .silent, seconds: options.seconds, isCoexisting: false
        )
        if plays {
            do {
                try session.play(.captured(gain: SessionDirector.boundedGain))
            } catch {
                return Observation(ending: .stopped("\(error)"))
            }
            director = .boundedPlayback(seconds: options.seconds)
        }
        return observe(
            session, on: target, director: &director, deadline: deadline, muter: muter
        )
    }

    // MARK: - Several sessions

    /// One session of a sequence. Reports wait, so that writing them does not lengthen the gap.
    private final class Step {
        let session: AudioSession
        let target: Target
        /// When the previous session was released, for a muting session.
        let previousRelease: Double?
        var observation = Observation(ending: .inconclusive("not observed"))

        init(session: AudioSession, target: Target, previousRelease: Double?) {
            self.session = session
            self.target = target
            self.previousRelease = previousRelease
        }
    }

    private func performSequence(mutingSessions: Int, deadline: Deadline) -> Bool {
        // Each stage has its own short deadline, because a blocked call can leave the original
        // muted. This is the limit for starting another session.
        let end = HostClock.now + longestRun
        let openingLimit = SessionSequenceLimits.opening + Self.releaseLimit

        var unreported: [Step] = []
        var lastRelease: Double?
        var hasContradiction = false
        func reportSteps() {
            for step in unreported {
                let ending = report(step.session, step.observation)
                log("session ended: \(ending.reason)")
                // A fault can appear after the observation, while the session is released.
                if step.observation.ending == .completed, ending != .completed {
                    hasContradiction = true
                }
                if let release = step.previousRelease {
                    log(Transition.rebuild(released: release).description(of: step.session))
                }
            }
            unreported = []
        }

        let sequence = SessionSequence<Step>(
            open: { [self] mode in
                // The first opening can wait for the permission dialog.
                deadline.reset(to: mode == .unmuted ? Self.startupLimit : openingLimit)
                do {
                    let target = try nextTarget()
                    let session = try openSession(
                        on: target, tapMode: mode,
                        playback: mode == .unmuted
                            ? .silent : .captured(gain: SessionDirector.boundedGain),
                        deadline: deadline
                    )
                    return Step(session: session, target: target, previousRelease: lastRelease)
                } catch {
                    log("a session could not start: \(error)")
                    throw error
                }
            },
            observe: { [self] step, mode in
                let longest = mode == .unmuted ? SessionDirector.waitLimit : options.seconds
                deadline.reset(to: longest + Self.releaseLimit)
                var director = mode == .unmuted
                    ? SessionDirector(
                        program: options.program, seconds: options.seconds, isCoexisting: false
                    )
                    : .boundedPlayback(seconds: options.seconds)
                step.observation = observe(
                    step.session, on: step.target, director: &director, deadline: deadline
                )
                return SessionObservation(
                    ending: step.observation.ending, hasSignal: step.observation.hasSignal
                )
            },
            release: { step in
                deadline.reset(to: Self.releaseLimit)
                let failures = step.session.release().map { "\($0)" }
                lastRelease = HostClock.now
                unreported.append(step)
                return failures
            },
            pause: { [self] in
                deadline.reset(to: openingLimit)
                reportSteps()
                log("Pause. The original sound should be audible.")
                let resume = HostClock.now + SessionSequenceLimits.pause
                while HostClock.now < resume {
                    if let reason = deadline.stopRequest { return reason }
                    Thread.sleep(forTimeInterval: Self.tick)
                }
                guard waitForRemoval(deadline: deadline) else {
                    return deadline.stopRequest ?? "the previous private device still exists"
                }
                let nextEnd = HostClock.now + SessionSequenceLimits.opening + options.seconds
                return nextEnd > end ? "there is no time left for another session" : nil
            }
        )
        let ending = sequence.run(mutingSessions: mutingSessions)
        if case .releaseFailed(let steps) = ending { endProcess(ifFailed: steps) }
        reportSteps()
        log("exit reason: \(ending)")
        if hasContradiction { log("A completed session had a fault or no signal.") }
        return ending == .completed && !hasContradiction
    }

    /// Waits until Core Audio removes the private device of the previous session.
    private func waitForRemoval(deadline: Deadline) -> Bool {
        let limit = HostClock.now + Self.settleLimit
        while HostClock.now < limit, deadline.stopRequest == nil {
            do {
                if try !AudioSystem.devices().contains(where: \.device.isFromExperiment) {
                    return true
                }
            } catch {
                log("retrying after: \(error)")
            }
            Thread.sleep(forTimeInterval: Self.tick)
        }
        return false
    }

    /// Reads the target again if a device disappears during the read, as the previous private
    /// device can.
    private func nextTarget() throws -> Target {
        let limit = HostClock.now + Self.settleLimit
        while true {
            do {
                return try readNextTarget()
            } catch let error as CoreAudioError where HostClock.now < limit {
                log("retrying after: \(error)")
                Thread.sleep(forTimeInterval: Self.tick)
            }
        }
    }

    /// A repeated run follows the default output. Other runs stop if it changes.
    private func readNextTarget() throws -> Target {
        guard case .rebuild = options.program else { return try approvedTarget(options.output) }
        let target = try approvedTarget(
            options.output.following(AudioSystem.defaultOutputUID())
        )
        log("target: \(target.device.name) [\(target.device.uid)]")
        return target
    }

    // MARK: - Observation

    private struct Observation {
        var ending: SessionObservation.Ending
        var highestInput: Float = 0
        /// Processor time divided by observed time.
        var processorShare: Double?

        var hasSignal: Bool { highestInput >= SelfCaptureCheck.signalThreshold }
    }

    private func observe(
        _ session: AudioSession,
        on target: Target,
        director: inout SessionDirector,
        deadline: Deadline,
        muter: AudioSession? = nil
    ) -> Observation {
        guard let core = session.core else {
            return Observation(ending: .stopped("the session has no callback"))
        }
        let start = HostClock.now
        let sleptBefore = HostClock.slept
        let processorStart = processorSeconds()
        var previousTime = start
        var highestInput: Float = 0
        var instruction = ""
        var format = ""
        var previous = SRCoreReadStats(core)
        var muterCallbacks = muter?.core.map { SRCoreReadStats($0).callbacks } ?? 0
        var capture = SustainedCapture()
        var stall = BadStreak()

        while true {
            if director.instruction != instruction {
                instruction = director.instruction
                log(instruction)
            }
            Thread.sleep(forTimeInterval: Self.tick)

            // These reads can block, so they come before the levels that drive the next decision.
            // A stop request is checked on both sides of them.
            let early = stopped(by: deadline)
                ?? muter.flatMap {
                    muterInterruption($0, target: target, callbacks: &muterCallbacks)
                }
                ?? interruption(session, core: core, target: target)
                ?? sleepInterruption(since: sleptBefore)
                ?? stopped(by: deadline)
            // Playback must stop before anything else that could block.
            if early != nil { SRCoreSetMode(core, .silent, 0) }
            let currentFormat = early == nil ? formatDescription(of: target) : format
            let stats = SRCoreReadStats(core)
            let peaks = SRCoreTakePeaks(core)
            highestInput = max(highestInput, peaks.input)
            let now = HostClock.now
            let expectedFrames = (now - previousTime) * session.sampleRate
            previousTime = now
            let levels = SessionDirector.Levels(
                input: peaks.input, output: peaks.output, markerInInput: peaks.markerInInput,
                isContinuous: isContinuous(
                    from: previous, to: stats, expectedFrames: expectedFrames
                )
            )
            previous = stats
            var ending = early
                ?? apply(director.update(time: now - start, levels: levels), to: session)
            // While callbacks are stopped, Sonora can mute the original and play nothing.
            if stall.add(isGood: levels.isContinuous), ending == nil || ending == .completed {
                ending = .inconclusive("the callbacks stalled")
            }
            if muter != nil {
                let isTooLong = capture.add(input: levels.input, isContinuous: levels.isContinuous)
                if SRCoreMuterLost(core) {
                    ending = .interrupted("the second tap stopped, so playback stopped")
                } else if isTooLong || (ending == .completed && !capture.isCapturing) {
                    ending = ending.flatMap { $0 == .completed ? nil : $0 }
                        ?? .inconclusive("the first session stopped capturing sound")
                }
            }
            // Writing can block, so silence and decisions come before the log.
            if ending != nil { SRCoreSetMode(core, .silent, 0) }
            if currentFormat != format {
                format = currentFormat
                let line = "target during: \(format)"
                if ending == nil { log(line) } else { deferredLog.append(line) }
            }
            let reading = "peaks: input \(peaks.input), output \(peaks.output), "
                + "marker \(peaks.markerInInput)"
            guard let ending else {
                log(reading)
                continue
            }
            deferredLog.append(reading)
            if muter != nil {
                deferredLog.append("readings with sound while muted: "
                    + "\(capture.readingsWithSignal) of \(capture.readings)")
            }
            return Observation(
                ending: ending, highestInput: highestInput,
                processorShare: (processorSeconds() - processorStart) / (HostClock.now - start)
            )
        }
    }

    private func logFormat(of target: Target, _ moment: String) {
        log("target \(moment): \(formatDescription(of: target))")
    }

    /// A device that is being removed cannot be read. That is evidence too, not a failure.
    private func formatDescription(of target: Target) -> String {
        do {
            return try AudioSystem.format(of: target.id)
        } catch {
            return "could not be read: \(error)"
        }
    }

    private func isContinuous(
        from earlier: SRStats,
        to later: SRStats,
        expectedFrames: Double
    ) -> Bool {
        // Half allows for callbacks that fall just outside the interval.
        Double(later.frames - earlier.frames) > expectedFrames / 2
            && later.inputDiscontinuities == earlier.inputDiscontinuities
            && later.outputDiscontinuities == earlier.outputDiscontinuities
            && later.nonFiniteSamples == earlier.nonFiniteSamples
    }

    /// Conditions that end a session early. They are read, not observed, so nothing needs removal.
    private func interruption(
        _ session: AudioSession,
        core: OpaquePointer,
        target: Target
    ) -> SessionObservation.Ending? {
        // Disconnecting an output can appear as a layout fault, so a new session may work.
        if SRCoreStopRequested(core) { return .interrupted("layout fault in the callback") }
        do {
            let isAlive = try AudioProperty(
                target.id, kAudioDevicePropertyDeviceIsAlive
            ).value(UInt32(0))
            guard isAlive != 0 else { return .interrupted("the output was disconnected") }
            let rate = try AudioProperty(
                target.id, kAudioDevicePropertyNominalSampleRate
            ).value(Float64(0))
            guard rate == session.sampleRate else {
                return .interrupted("the sample rate changed to \(rate) Hz")
            }
            guard try session.hasApprovedLayout() else {
                return .interrupted("the stream layout changed")
            }
            return try changedDefaultOutput(from: target).map { .interrupted($0) }
        } catch {
            return .interrupted("the output could not be read: \(error)")
        }
    }

    /// If the second tap is no longer read, the original can return while Sonora plays.
    private func muterInterruption(
        _ muter: AudioSession,
        target: Target,
        callbacks: inout UInt64
    ) -> SessionObservation.Ending? {
        guard let core = muter.core else { return .stopped("the second tap has no callback") }
        let current = SRCoreReadStats(core).callbacks
        guard current > callbacks else { return .interrupted("the second tap stalled") }
        callbacks = current
        // Playback can start before the second tap captures sound, so that must follow soon.
        if !muter.isMuting(accordingTo: .firstSignal),
           HostClock.now - muter.startTime > Self.muteLimit {
            return .inconclusive("the second tap captured no sound")
        }
        return interruption(muter, core: core, target: target)
    }

    private func sleepInterruption(since earlier: Double) -> SessionObservation.Ending? {
        let slept = HostClock.slept - earlier
        // The two clocks are read separately, so a tiny difference is not sleep.
        return slept > 1 ? .interrupted("the Mac slept for \(slept) seconds") : nil
    }

    private func stopped(by deadline: Deadline) -> SessionObservation.Ending? {
        deadline.stopRequest.map { .stopped($0) }
    }

    private func changedDefaultOutput(from target: Target) throws -> String? {
        let current = try AudioSystem.defaultOutputUID()
        return current == target.defaultUID ? nil : "the default output changed to \(current)"
    }

    private func apply(
        _ decision: SessionDirector.Decision,
        to session: AudioSession
    ) -> SessionObservation.Ending? {
        switch decision {
        case .play(let playback):
            do {
                try session.play(playback)
                return nil
            } catch {
                return .stopped("\(error)")
            }
        case .end(.completed): return .completed
        case .end(.selfCaptured): return .stopped("Sonora captured its own marker")
        case .end(.inconclusive(let reason)): return .inconclusive(reason)
        }
    }

    /// Compares the settings with those before the run. Returns whether they match.
    private func reportChanges(since before: AudioState) throws -> Bool {
        let limit = Date().addingTimeInterval(Self.settleLimit)
        let changes = try AudioState.settledChanges(
            since: before,
            read: AudioSystem.state,
            reportError: { log("retrying after: \($0)") },
            retry: {
                Thread.sleep(forTimeInterval: Self.tick)
                return Date() < limit
            }
        )
        log(changes.isEmpty
            ? "state: unchanged" : "state changed:\n" + changes.joined(separator: "\n"))
        return changes.isEmpty
    }

    /// Call after releasing the session, when the counters no longer change.
    ///
    /// - Returns: The ending, corrected if the measurements contradict a completed run.
    private func report(
        _ session: AudioSession,
        _ observation: Observation
    ) -> SessionObservation.Ending {
        deferredLog.forEach { log($0) }
        deferredLog = []
        guard let core = session.core, let stopTime = session.stopTime else {
            log("measured: nothing, because the device did not stop")
            return .stopped("the device did not stop")
        }
        let stats = SRCoreReadStats(core)
        let elapsed = stopTime - session.startTime
        let run = RunMeasurements(
            callbacks: stats.callbacks, frames: stats.frames, elapsed: elapsed,
            processingTotal: HostClock.seconds(stats.totalProcessingTicks),
            processingMaximum: HostClock.seconds(stats.maxProcessingTicks),
            highestInputPeak: observation.highestInput
        )
        log("""
            measured:
              outcome: \(run.outcome)
              seconds: \(elapsed)
              callbacks: \(run.callbacks), per second: \(text(run.callbacksPerSecond))
              sample rate: \(session.sampleRate) Hz
              frames: \(run.frames), per callback: \
            \(stats.minFramesPerCallback) to \(stats.maxFramesPerCallback)
              seconds in callback: average \(text(run.averageProcessing)), \
            maximum \(run.processingMaximum)
              highest input: \(observation.highestInput)
              process CPU, % of one core: \(text(observation.processorShare.map { 100 * $0 }))
              discontinuities: input \(stats.inputDiscontinuities), \
            output \(stats.outputDiscontinuities)
              overloads: \(stats.overloads), layout faults: \(stats.layoutFaults), \
            non-finite samples: \(stats.nonFiniteSamples), clipped: \(stats.clippedSamples)
            """)
        guard observation.ending == .completed else { return observation.ending }
        guard run.outcome == .signalCaptured else {
            return .inconclusive("no sound was captured")
        }
        return SRCoreStopRequested(core)
            ? .interrupted("layout fault in the callback") : .completed
    }

    private func text(_ value: Double?) -> String {
        value.map { String($0) } ?? "not available"
    }

    private func processorSeconds() -> Double {
        Double(clock()) / Double(CLOCKS_PER_SEC)
    }
}

/// How the original sound was replaced by Sonora's. Times come from `HostClock`.
private enum Transition {
    case rebuild(released: Double)
    case live(requested: Double, confirmed: Double)
    case secondTap(muter: AudioSession)

    /// Call after releasing the session. Software times do not include the output's own delay.
    @MainActor
    func description(of session: AudioSession) -> String {
        guard let stats = session.core.map(SRCoreReadStats) else { return "transition: not measured" }
        func milliseconds(_ time: Double, since start: Double) -> String {
            String(format: "%.1f ms", 1000 * (time - start))
        }
        func mark(_ ticks: UInt64, since start: Double) -> String {
            ticks == 0 ? "never" : milliseconds(HostClock.seconds(ticks), since: start)
        }
        switch self {
        case .rebuild(let released):
            return """
                transition, from the release of the previous session:
                  muting device started: \(milliseconds(session.startTime, since: released))
                  first callback: \(mark(stats.firstCallbackTicks, since: released))
                  first captured signal: \(mark(stats.firstSignalTicks, since: released))
                  first nonzero output: \(mark(stats.firstOutputTicks, since: released))
                  silent interval, from device start to output: \
                \(mark(stats.firstOutputTicks, since: session.startTime))
                """
        case .live(let requested, let confirmed):
            return """
                transition, from the request to mute the running tap:
                  mute confirmed: \(milliseconds(confirmed, since: requested))
                  first nonzero output: \(mark(stats.firstOutputTicks, since: requested))
                """
        case .secondTap(let muter):
            guard let muting = muter.core.map(SRCoreReadStats) else {
                return "transition: not measured"
            }
            return """
                transition, from the start of the second device:
                  its first callback: \(mark(muting.firstCallbackTicks, since: muter.startTime))
                  its first captured signal: \(mark(muting.firstSignalTicks, since: muter.startTime))
                  first nonzero output: \(mark(stats.firstOutputTicks, since: muter.startTime))
                """
        }
    }
}
