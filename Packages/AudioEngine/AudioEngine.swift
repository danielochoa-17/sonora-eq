import AudioRouting
import Darwin
import Dispatch
import os
import SharedModels

/// Plays the audio of the Mac through an equalizer preset, and gives the original audio back
/// whenever it cannot.
///
/// Every method returns at once, except `start`. The work happens on a private queue. A started
/// engine keeps itself in memory until `stop`, so that it always gives the original audio back.
public final class AudioEngine: @unchecked Sendable {
    /// The engine has not started, or has ended.
    public struct NotRunning: Error {}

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
            // First, because every call to Core Audio could hang.
            watchdog.start {
                // Nothing else is safe while a Core Audio call hangs.
                _exit(EXIT_FAILURE)
            }
            var hasStarted = false
            defer { if !hasStarted { watchdog.stop() } }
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
                    unlessStopRequested: { [stopRequest] body in
                        stopRequest.withLockUnchecked { !$0 && body() }
                    },
                    recordProgress: { [watchdog] in watchdog.recordProgress() },
                    open: { try RoutingSession(output: $0, program: $1, isCurrent: $2) }
                ),
                report: report
            )
            try runner.apply(runner.settings)
            self.observer = observer
            self.runner = runner
            hasStarted = true
            startTimer()
        }
    }

    /// - Parameter completion: Receives nil, or the error if the preset cannot be used or the
    ///   engine is not running. After an error, the previous preset stays.
    public func setPreset(
        _ preset: EqualizerPreset, completion: @escaping @Sendable ((any Error)?) -> Void
    ) {
        perform(otherwise: { completion(NotRunning()) }) { runner in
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

    /// Delivers a snapshot on the engine queue, after earlier requests have been handled.
    public func requestStatus(_ receive: @escaping @Sendable (EngineReport) -> Void) {
        perform { receive($0.currentReport()) }
    }

    /// Gives the original audio back and ends. The last report is `stopped`.
    public func stop() {
        // Set first, so that a session that is opening now is cancelled.
        stopRequest.withLock { $0 = true }
        // Without a running engine there is nothing to stop, and a later start must work.
        perform(otherwise: { [stopRequest] in stopRequest.withLock { $0 = false } }) { $0.stop() }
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

    private func perform(
        otherwise: @escaping @Sendable () -> Void = {},
        _ work: @escaping @Sendable (EngineRunner) -> Void
    ) {
        queue.async { [self] in
            guard let runner, runner.ending == nil else { return otherwise() }
            work(runner)
            finishIfEnded()
        }
    }

    private func receive(_ result: Result<AudioObserver.Update, any Error>) {
        guard let runner, runner.ending == nil else { return }
        switch result {
        case .success(let update)
            where update.events.contains(.wake) || update.events.contains(.serviceRestarted):
            // In both cases the earlier session may no longer work.
            runner.wake()
        case .success(let update):
            runner.update(update.snapshot)
        case .failure(let error):
            runner.reportFailedReading(error)
        }
        finishIfEnded()
    }

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now(), repeating: .milliseconds(Self.tickMilliseconds),
            leeway: .milliseconds(Self.tickMilliseconds / 5)
        )
        // Strong on purpose, until the timer is cancelled.
        timer.setEventHandler { [self] in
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
            timer?.cancel()
            timer = nil
            observer?.stop()
            observer = nil
            // Last, because the observer could hang in Core Audio.
            watchdog.stop()
        case .releaseFailed:
            // The report was already delivered. Only the end of the process returns the audio.
            _exit(EXIT_FAILURE)
        }
    }
}
