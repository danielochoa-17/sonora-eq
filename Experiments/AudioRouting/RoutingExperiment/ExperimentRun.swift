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

    private let options: RunOptions
    private var director: SessionDirector

    init(options: RunOptions) {
        self.options = options
        director = SessionDirector(
            program: options.program, seconds: options.seconds,
            isCoexisting: options.output.allowsCoexistence
        )
    }

    /// Seconds after which the launch script may assume that the internal deadline failed.
    var externalLimit: Double {
        let run = SessionDirector.longestDuration(
            program: options.program, seconds: options.seconds
        )
        return Self.startupLimit + run + 3 * Self.releaseLimit
    }

    /// Returns whether the run completed with captured signal and unchanged audio settings.
    func perform() throws -> Bool {
        let deadline = Deadline(seconds: Self.startupLimit, graceSeconds: Self.releaseLimit)

        let before = try AudioSystem.state()
        let outputs = try AudioSystem.outputs()
        let approved = try options.output.approvedTarget(
            among: outputs.map(\.device), defaultUID: before.settings["default output"] ?? ""
        )
        guard let target = outputs.first(where: { $0.device == approved }) else {
            throw OutputPolicyError.targetNotFound(uid: approved.uid)
        }
        log("target: \(approved.name) [\(approved.uid)]")

        let session: AudioSession
        do {
            session = try AudioSession(target: target) {
                // The signal is read last, because reading the output can block.
                try changedDefaultOutput(since: before) ?? deadline.stopRequest
            }
        } catch {
            log("startup failed: \(error)")
            _ = try reportChanges(since: before)
            return false
        }
        let limit = SessionDirector.longestDuration(
            program: options.program, seconds: options.seconds
        )
        deadline.reset(to: limit + Self.releaseLimit)
        if options.simulatesHang {
            log("Simulating a hang. The deadline should end this process.")
            while true { Thread.sleep(forTimeInterval: 1) }
        }

        var observation = observe(session, target: target.id, before: before, deadline: deadline)
        deadline.reset(to: Self.releaseLimit)
        let failures = session.release()
        failures.forEach { log("cleanup failed: \($0)") }

        let outcome = report(
            session, processorShare: observation.processorShare,
            highestInput: observation.highestInput
        )
        if observation.isComplete, outcome != .signalCaptured {
            observation.isComplete = false
            observation.reason = "inconclusive: no sound was captured"
        }
        if observation.isComplete, session.core.map(SRCoreStopRequested) ?? true {
            observation.isComplete = false
            observation.reason = "layout fault in the callback"
        }
        log("exit reason: \(observation.reason)")
        let isUnchanged = try reportChanges(since: before)
        return observation.isComplete && failures.isEmpty && isUnchanged
    }

    private struct Observation {
        var reason: String
        var isComplete: Bool
        var highestInput: Float = 0
        /// Processor time divided by observed time.
        var processorShare = 0.0
    }

    private func observe(
        _ session: AudioSession,
        target: AudioObjectID,
        before: AudioState,
        deadline: Deadline
    ) -> Observation {
        guard let core = session.core else {
            return Observation(reason: "the session has no callback", isComplete: false)
        }
        let start = ProcessInfo.processInfo.systemUptime
        let processorStart = processorSeconds()
        var previousTime = start
        var highestInput: Float = 0
        var instruction = ""
        var previous = SRCoreReadStats(core)

        while true {
            if director.instruction != instruction {
                instruction = director.instruction
                log(instruction)
            }
            Thread.sleep(forTimeInterval: Self.tick)

            // These reads can block, so they come before the levels that drive the next decision.
            // A stop request is checked on both sides of them.
            let early = stopped(by: deadline)
                ?? interruption(session, core: core, target: target, before: before)
                ?? stopped(by: deadline)
            let stats = SRCoreReadStats(core)
            let peaks = SRCoreTakePeaks(core)
            highestInput = max(highestInput, peaks.input)
            let now = ProcessInfo.processInfo.systemUptime
            let expectedFrames = (now - previousTime) * session.sampleRate
            previousTime = now
            let levels = SessionDirector.Levels(
                input: peaks.input, output: peaks.output, markerInInput: peaks.markerInInput,
                isContinuous: isContinuous(
                    from: previous, to: stats, expectedFrames: expectedFrames
                )
            )
            previous = stats
            let ending = early
                ?? apply(director.update(time: now - start, levels: levels), to: core)
            // Writing can block, so silence and decisions come before the log.
            if ending != nil { SRCoreSetMode(core, .silent, 0) }
            log("peaks: input \(peaks.input), output \(peaks.output), "
                + "marker \(peaks.markerInInput)")
            if let ending {
                return Observation(
                    reason: ending.reason, isComplete: ending.isComplete,
                    highestInput: highestInput,
                    processorShare: (processorSeconds() - processorStart)
                        / (ProcessInfo.processInfo.systemUptime - start)
                )
            }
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

    /// Conditions that end a run early. They are read, not observed, so nothing needs removal.
    private func interruption(
        _ session: AudioSession,
        core: OpaquePointer,
        target: AudioObjectID,
        before: AudioState
    ) -> (reason: String, isComplete: Bool)? {
        if SRCoreStopRequested(core) { return ("layout fault in the callback", false) }
        do {
            let isAlive = try AudioProperty(target, kAudioDevicePropertyDeviceIsAlive).value(UInt32(0))
            guard isAlive != 0 else { return ("the output was disconnected", false) }
            let rate = try AudioProperty(
                target, kAudioDevicePropertyNominalSampleRate
            ).value(Float64(0))
            guard rate == session.sampleRate else { return ("the sample rate changed to \(rate) Hz", false) }
            guard try session.hasApprovedLayout() else {
                return ("the stream layout changed", false)
            }
            return try changedDefaultOutput(since: before).map { (reason: $0, isComplete: false) }
        } catch {
            return ("the output could not be read: \(error)", false)
        }
    }

    private func stopped(by deadline: Deadline) -> (reason: String, isComplete: Bool)? {
        deadline.stopRequest.map { (reason: $0, isComplete: false) }
    }

    private func changedDefaultOutput(since before: AudioState) throws -> String? {
        let current = try AudioSystem.defaultOutputUID()
        return current == before.settings["default output"]
            ? nil : "the default output changed to \(current)"
    }

    private func apply(
        _ decision: SessionDirector.Decision,
        to core: OpaquePointer
    ) -> (reason: String, isComplete: Bool)? {
        switch decision {
        case .play(.silent): SRCoreSetMode(core, .silent, 0)
        case .play(.marker): SRCoreSetMode(core, .marker, 0)
        case .play(.captured(let gain)): SRCoreSetMode(core, .play, gain)
        case .end(.completed): return ("completed", true)
        case .end(.selfCaptured): return ("Sonora captured its own marker", false)
        case .end(.inconclusive(let reason)): return ("inconclusive: \(reason)", false)
        }
        return nil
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
    private func report(
        _ session: AudioSession,
        processorShare: Double,
        highestInput: Float
    ) -> RunMeasurements.Outcome {
        guard let core = session.core, let stopTime = session.stopTime else {
            log("measured: nothing, because the device did not stop")
            return .noCallbacks
        }
        let stats = SRCoreReadStats(core)
        let elapsed = stopTime - session.startTime
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let secondsPerTick = Double(timebase.numer) / Double(timebase.denom) / 1e9
        let run = RunMeasurements(
            callbacks: stats.callbacks, frames: stats.frames, elapsed: elapsed,
            processingTotal: Double(stats.totalProcessingTicks) * secondsPerTick,
            processingMaximum: Double(stats.maxProcessingTicks) * secondsPerTick,
            highestInputPeak: highestInput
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
              highest input: \(highestInput)
              process CPU: \(100 * processorShare)% of one core
              discontinuities: input \(stats.inputDiscontinuities), \
            output \(stats.outputDiscontinuities)
              overloads: \(stats.overloads), layout faults: \(stats.layoutFaults), \
            non-finite samples: \(stats.nonFiniteSamples), clipped: \(stats.clippedSamples)
            """)
        return run.outcome
    }

    private func text(_ value: Double?) -> String {
        value.map { String($0) } ?? "not available"
    }

    private func processorSeconds() -> Double {
        Double(clock()) / Double(CLOCKS_PER_SEC)
    }
}
