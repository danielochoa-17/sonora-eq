import CoreAudio
import Foundation
import RealtimeCore
import RoutingSupport

/// One bounded, supervised run.
@MainActor
final class ExperimentRun {
    private static let startupLimit = 60.0
    private static let releaseLimit = 10.0
    private static let tick = 0.1
    /// Destruction of an aggregate device is asynchronous.
    private static let settleLimit = 3.0

    private let options: RunOptions
    private var director: SessionDirector
    private var signals: [any DispatchSourceSignal] = []
    private var stopReason: String?

    init(options: RunOptions) {
        self.options = options
        director = SessionDirector(program: options.program, seconds: options.seconds)
    }

    /// Seconds after which the launch script may assume that the internal deadline failed.
    var externalLimit: Double {
        let run = SessionDirector.longestDuration(
            program: options.program, seconds: options.seconds
        )
        return Self.startupLimit + run + 2 * Self.releaseLimit
    }

    /// Returns whether the run completed and left the audio settings unchanged.
    func perform() throws -> Bool {
        let deadline = Deadline(seconds: Self.startupLimit)
        stopOnSignals()

        let outputs = try AudioSystem.outputs()
        let approved = try options.output.approvedTarget(
            among: outputs.map(\.device), defaultUID: try AudioSystem.defaultOutputUID()
        )
        guard let target = outputs.first(where: { $0.device == approved }) else {
            throw OutputPolicyError.targetNotFound(uid: approved.uid)
        }
        let before = try AudioSystem.state()
        log("target: \(approved.name) [\(approved.uid)]")

        let session = try AudioSession(target: target)
        let limit = SessionDirector.longestDuration(
            program: options.program, seconds: options.seconds
        )
        deadline.extend(to: limit + Self.releaseLimit)
        if options.simulatesHang {
            log("Simulating a hang. The deadline should end this process.")
            while true { Thread.sleep(forTimeInterval: 1) }
        }

        let ending = observe(session, target: target.id, before: before)
        deadline.extend(to: Self.releaseLimit)
        let failures = session.release()
        failures.forEach { log("cleanup failed: \($0)") }
        let changes = try settledChanges(since: before)
        log(changes.isEmpty ? "state: unchanged" : "state changed:\n" + changes.joined(separator: "\n"))
        log("exit reason: \(ending.reason)")
        return ending.isComplete && failures.isEmpty && changes.isEmpty
    }

    private func stopOnSignals() {
        for number in [SIGINT, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.stopReason = "signal \(number)" }
            }
            source.activate()
            signals.append(source)
        }
    }

    private func observe(
        _ session: AudioSession,
        target: AudioObjectID,
        before: AudioState
    ) -> (reason: String, isComplete: Bool) {
        guard let core = session.core else { return ("the session has no callback", false) }
        let start = ProcessInfo.processInfo.systemUptime
        let cpuStart = processorSeconds()
        var highestInput: Float = 0
        var instruction = ""
        var ending: (reason: String, isComplete: Bool)?

        while ending == nil {
            if director.instruction != instruction {
                instruction = director.instruction
                log(instruction)
            }
            // Runs the main queue, which delivers signals.
            RunLoop.main.run(until: Date().addingTimeInterval(Self.tick))
            Thread.sleep(forTimeInterval: Self.tick)

            let peaks = SRCoreTakePeaks(core)
            highestInput = max(highestInput, peaks.input)
            log("peaks: input \(peaks.input), output \(peaks.output), marker \(peaks.markerInInput)")
            ending = interruption(core: core, target: target, sampleRate: session.sampleRate, before: before)
                ?? apply(
                    director.update(
                        time: ProcessInfo.processInfo.systemUptime - start,
                        levels: .init(
                            input: peaks.input, output: peaks.output,
                            markerInInput: peaks.markerInInput
                        )
                    ),
                    to: core
                )
        }
        SRCoreSetMode(core, .silent, 0)
        report(
            SRCoreReadStats(core), elapsed: ProcessInfo.processInfo.systemUptime - start,
            processor: processorSeconds() - cpuStart, highestInput: highestInput
        )
        return ending ?? ("unknown", false)
    }

    /// Conditions that end a run early. They are read, not observed, so nothing needs removal.
    private func interruption(
        core: OpaquePointer,
        target: AudioObjectID,
        sampleRate: Double,
        before: AudioState
    ) -> (reason: String, isComplete: Bool)? {
        if let stopReason { return (stopReason, false) }
        if SRCoreStopRequested(core) { return ("layout fault in the callback", false) }
        do {
            let isAlive = try AudioProperty(target, kAudioDevicePropertyDeviceIsAlive).value(UInt32(0))
            guard isAlive != 0 else { return ("the output was disconnected", false) }
            let rate = try AudioProperty(
                target, kAudioDevicePropertyNominalSampleRate
            ).value(Float64(0))
            guard rate == sampleRate else { return ("the sample rate changed to \(rate) Hz", false) }
            let defaultOutput = try AudioSystem.defaultOutputUID()
            guard defaultOutput == before.settings["default output"] else {
                return ("the default output changed to \(defaultOutput)", false)
            }
            return nil
        } catch {
            return ("the output could not be read: \(error)", false)
        }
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

    private func settledChanges(since before: AudioState) throws -> [String] {
        let limit = Date().addingTimeInterval(Self.settleLimit)
        var changes = try AudioSystem.state().changes(since: before)
        while !changes.isEmpty, Date() < limit {
            Thread.sleep(forTimeInterval: Self.tick)
            changes = try AudioSystem.state().changes(since: before)
        }
        return changes
    }

    private func report(_ stats: SRStats, elapsed: Double, processor: Double, highestInput: Float) {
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
              frames: \(run.frames), per callback: \
            \(stats.minFramesPerCallback) to \(stats.maxFramesPerCallback)
              seconds in callback: average \(text(run.averageProcessing)), \
            maximum \(run.processingMaximum)
              highest input: \(highestInput)
              process CPU: \(100 * processor / elapsed)% of one core
              discontinuities: input \(stats.inputDiscontinuities), \
            output \(stats.outputDiscontinuities)
              overloads: \(stats.overloads), layout faults: \(stats.layoutFaults), \
            non-finite samples: \(stats.nonFiniteSamples)
            """)
    }

    private func text(_ value: Double?) -> String {
        value.map { String($0) } ?? "not available"
    }

    private func processorSeconds() -> Double {
        Double(clock()) / Double(CLOCKS_PER_SEC)
    }
}
