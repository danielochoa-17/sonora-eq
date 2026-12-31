import AudioRouting
import Darwin
import Dispatch
import os
import SharedModels

/// Plays the audio of the Mac through an equalizer preset, and gives the original audio back
/// whenever it cannot.
///
/// Every method returns at once, except `start`. The work happens on a private queue.
public final class AudioEngine: @unchecked Sendable {
    // Unchecked because every mutable property is used only on `queue`.

    private static let tickMilliseconds = 100

    private let queue = DispatchQueue(label: "sonora.engine", qos: .userInitiated)
    private let watchdog = Watchdog()
    private let stopRequest = OSAllocatedUnfairLock(initialState: false)
    private let report: @Sendable (EngineReport) -> Void
    private var runner: EngineRunner?
    private var observer: AudioObserver?
    private var timer: (any DispatchSourceTimer)?

    /// - Parameter report: Receives each change of the engine, on a private queue. After
    ///   `stopped(.releaseFailed)`, the engine ends the process.
    public init(report: @escaping @Sendable (EngineReport) -> Void) {
        self.report = report
    }

    /// Starts to observe the Mac, and equalizes when the conditions allow it.
    ///
    /// - Throws: `DSPParameterError` if the preset cannot be used, or an error from Core Audio.
    public func start(preset: EqualizerPreset, keepsDuringCalls: Bool) throws {
        try queue.sync {
            precondition(runner == nil, "An engine starts only once")
            let observer = AudioObserver { [weak self] result in
                guard let self else { return }
                queue.async { self.receive(result) }
            }
            let conditions = try observer.start()
            let runner = EngineRunner(
                settings: EqualizerSettings(preset: preset, mode: .on),
                keepsDuringCalls: keepsDuringCalls, conditions: conditions,
                environment: EngineEnvironment(
                    now: { HostClock.now }, snapshot: AudioObserver.snapshot,
                    isStopRequested: { [stopRequest] in stopRequest.withLock { $0 } },
                    open: { try RoutingSession(output: $0, program: $1, isCurrent: $2) }
                ),
                report: report
            )
            try runner.apply(runner.settings)
            self.observer = observer
            self.runner = runner
            watchdog.start {
                // Nothing else is safe while a Core Audio call hangs.
                _exit(EXIT_FAILURE)
            }
            startTimer()
        }
    }

    /// - Parameter completion: Receives the error if the preset cannot be used, or nil. The
    ///   previous preset then stays.
    public func setPreset(
        _ preset: EqualizerPreset, completion: @escaping @Sendable ((any Error)?) -> Void
    ) {
        perform { runner in
            var settings = runner.settings
            settings.preset = preset
            do {
                try runner.apply(settings)
                completion(nil)
            } catch {
                completion(error)
            }
        }
    }

    /// Restores the filters of the preset.
    public func turnOn() { setMode(.on) }

    /// Plays without filters at the level of the preset, to compare.
    public func turnOff() { setMode(.off) }

    /// Whether to keep the equalizer while another application uses a microphone.
    public func setKeepsDuringCalls(_ keeps: Bool) {
        perform { $0.setKeepsDuringCalls(keeps) }
    }

    /// Tries again after repeated failures.
    public func retry() {
        perform { $0.retry() }
    }

    /// Gives the original audio back and ends. The last report is `stopped`.
    public func stop() {
        // Set first, so that a session that is opening now is cancelled.
        stopRequest.withLock { $0 = true }
        perform { $0.stop() }
    }

    private func setMode(_ mode: EqualizerSettings.Mode) {
        perform { runner in
            var settings = runner.settings
            settings.mode = mode
            do {
                try runner.apply(settings)
            } catch {
                preconditionFailure("The same preset was accepted before: \(error)")
            }
        }
    }

    private func perform(_ work: @escaping @Sendable (EngineRunner) -> Void) {
        queue.async { [self] in
            guard let runner, runner.ending == nil else { return }
            work(runner)
            finishIfEnded()
        }
    }

    private func receive(_ result: Result<AudioObserver.Update, any Error>) {
        // The observer repeats a failed reading, and a session is never opened without a new one.
        guard let runner, case .success(let update) = result else { return }
        // After either of them, the earlier session may no longer work.
        if update.events.contains(.wake) || update.events.contains(.serviceRestarted) {
            runner.wake()
        } else {
            runner.update(update.snapshot)
        }
        finishIfEnded()
    }

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now(), repeating: .milliseconds(Self.tickMilliseconds),
            leeway: .milliseconds(Self.tickMilliseconds / 5)
        )
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            watchdog.recordProgress()
            runner?.tick()
            finishIfEnded()
        }
        timer.resume()
        self.timer = timer
    }

    private func finishIfEnded() {
        guard let ending = runner?.ending else { return }
        switch ending {
        case .requested:
            watchdog.stop()
            timer?.cancel()
            timer = nil
            observer?.stop()
            observer = nil
        case .releaseFailed:
            // The report was already delivered. Only the end of the process returns the audio.
            _exit(EXIT_FAILURE)
        }
    }
}
