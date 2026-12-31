import AudioRouting

/// Decides when to equalize, wait, step aside or give up.
///
/// It receives events with their time and returns the next action. The result of each action
/// comes back as another event, so it needs neither audio nor a clock. Times are in seconds, from
/// a clock that stops while the Mac sleeps.
struct EngineModel {
    enum Limit {
        /// Signal needed before muting. Filters out most short sounds.
        static let signal = 1.0
        /// Silence before the original returns. Longer than most gaps inside a song.
        static let silence = 3.0
        /// Silence that suggests a missing permission.
        static let hint = 5.0
        /// Reopening without signal, in case permission was granted meanwhile.
        static let reopening = 30.0
        /// Longest time between two readings that count as the same sound.
        static let readingGap = 0.5
        /// Failed readings of the conditions for this long end a session, because a microphone
        /// could have started. Shorter failures are normal while a device changes.
        static let unreliable = 1.0
        /// Groups the events of one change.
        static let settling = 0.5
        /// No callback in this time means that the device stalled.
        static let stall = 2.0
        /// Sound after which silence is a pause of the owner, not a failure.
        static let normalPlayback = 5.0
        /// Equalizing without problems that clears earlier failures.
        static let stable = 30.0
        static let failures = 3
        /// Before the only retry that time causes.
        static let retryPause = 60.0
    }

    enum Event: Equatable {
        case conditions(AudioSnapshot)
        case wake
        /// The conditions could not be read. Another reading follows soon.
        case failedConditions
        case reading(Reading)
        case time
        /// The owner asks for another attempt.
        case retry
        case keepDuringCalls(Bool)
        case stop
        case result(ActionResult)
    }

    enum ActionResult: Equatable {
        case succeeded
        case failed
        /// The conditions changed during the action. The new ones follow as an event.
        case cancelled
        case unsupported(UnsupportedOutput)
        case releaseFailed
    }

    /// What the callbacks did since the previous reading.
    struct Reading: Equatable {
        let hasSignal: Bool
        /// Playback stopped for good, or the streams are no longer the approved ones.
        let hasFault: Bool
        let captureCallbacks: UInt64
        /// Nil before the original is muted.
        let mutingCallbacks: UInt64?
    }

    enum Action: Equatable {
        /// Opens a session that leaves the original audible.
        case open
        case mute
        case release
        /// Nothing is open, and the engine can end.
        case finish
        /// Something may still mute the original. Only the end of the process returns it.
        case endProcess
    }

    /// The last callback count of one device, and when it changed.
    private struct Progress {
        var callbacks: UInt64 = 0
        var time: Double

        mutating func update(_ callbacks: UInt64, at now: Double) {
            guard callbacks != self.callbacks else { return }
            self.callbacks = callbacks
            time = now
        }
    }

    private struct Confirming {
        let start: Double
        var signalStart: Double?
        var lastReading: Double
        var progress: Progress
    }

    private struct Equalizing {
        let start: Double
        var lastSignal: Double
        var capture: Progress
        var muting: Progress
    }

    private enum Session {
        case closed
        case confirming(Confirming)
        case equalizing(Equalizing)
    }

    private enum Attempts {
        case allowed(failures: Int)
        case paused(until: Double)
        /// The only attempt after a pause.
        case last
        case exhausted
    }

    private(set) var status = EngineStatus.checking(.settling)
    private var conditions: AudioSnapshot
    private var keepsDuringCalls: Bool
    private var session = Session.closed
    private var attempts = Attempts.allowed(failures: 0)
    /// The output that a session could not use. The conditions alone did not show it.
    private var refused: (output: AudioSnapshot.Output, reason: UnsupportedOutput)?
    private var settledAt: Double?
    /// The first and the latest of several failed readings of the conditions in a row.
    private var failedConditions: (first: Double, latest: Double)?
    private var isStopping = false
    private var hasEnded = false
    private var pending: Action?

    init(conditions: AudioSnapshot, keepsDuringCalls: Bool) {
        self.conditions = conditions
        self.keepsDuringCalls = keepsDuringCalls
    }

    /// - Returns: What to do now. Its result must be the next event.
    mutating func handle(_ event: Event, at now: Double) -> Action? {
        guard !hasEnded else { return nil }
        switch event {
        case .result(let result): finish(result, at: now)
        case .conditions(let new): update(new, at: now)
        case .failedConditions: conditionsFailed(at: now)
        case .reading(let reading): update(reading, at: now)
        case .time: break
        case .wake:
            allowAttempts()
            interrupt(at: now)
        case .retry:
            allowAttempts()
            settledAt = nil
        case .keepDuringCalls(let keeps): keepsDuringCalls = keeps
        case .stop: isStopping = true
        }
        // A session that must close first asks for that. Otherwise the conditions decide.
        if pending == nil { pending = nextAction(at: now) }
        let action = pending
        if action == .finish || action == .endProcess { hasEnded = true }
        return action
    }

    // MARK: - Events

    private mutating func update(_ new: AudioSnapshot, at now: Double) {
        let events = new.events(since: conditions)
        conditions = new
        if events.contains(.outputChanged) {
            // Normal use, and a new device deserves its own attempts.
            allowAttempts()
            interrupt(at: now)
        } else if events.contains(.formatChanged) {
            refused = nil
            // A call changes the rate of wireless headphones, which is not a failure.
            if keepsDuringCalls || !events.contains(.microphoneStarted) {
                countFailureOfNewSession(at: now)
            }
            interrupt(at: now)
        } else if events.contains(.microphoneStarted) || events.contains(.microphoneStopped) {
            // These usually come with changes of rate or output.
            if !keepsDuringCalls { interrupt(at: now) }
        }
    }

    private mutating func conditionsFailed(at now: Double) {
        let isSameProblem = failedConditions.map { now - $0.latest < Limit.unreliable } ?? false
        let first = isSameProblem ? failedConditions?.first ?? now : now
        failedConditions = (first, now)
        if case .closed = session {
            // Nothing opens without knowing the conditions.
            settledAt = now + Limit.settling
        } else if now - first >= Limit.unreliable {
            interrupt(at: now)
        }
    }

    private mutating func update(_ reading: Reading, at now: Double) {
        switch session {
        case .closed:
            return
        case .confirming(var state):
            state.progress.update(reading.captureCallbacks, at: now)
            // After a gap, the peak could come from any moment in it.
            if now - state.lastReading > Limit.readingGap { state.signalStart = nil }
            state.lastReading = now
            state.signalStart = reading.hasSignal ? state.signalStart ?? now : nil
            session = .confirming(state)
            if reading.hasFault || now - state.progress.time >= Limit.stall {
                countFailure(at: now)
                interrupt(at: now)
            }
        case .equalizing(var state):
            state.capture.update(reading.captureCallbacks, at: now)
            state.muting.update(reading.mutingCallbacks ?? 0, at: now)
            if reading.hasSignal { state.lastSignal = now }
            session = .equalizing(state)
            let lastProgress = min(state.capture.time, state.muting.time)
            if reading.hasFault || now - lastProgress >= Limit.stall {
                countFailureOfNewSession(at: now)
                interrupt(at: now)
            } else if now - state.lastSignal >= Limit.silence {
                // A player that stops its output shows that the owner paused.
                if conditions.isOtherOutputRunning,
                   state.lastSignal - state.start < Limit.normalPlayback {
                    countFailure(at: now)
                }
                pending = .release
            } else if now - state.start >= Limit.stable {
                attempts = .allowed(failures: 0)
            }
        }
    }

    private mutating func finish(_ result: ActionResult, at now: Double) {
        let action = pending
        pending = nil
        switch result {
        case .releaseFailed:
            pending = .endProcess
            status = .stopped(.releaseFailed)
            return
        case .succeeded:
            switch action {
            case .open:
                session = .confirming(Confirming(
                    start: now, lastReading: now, progress: Progress(time: now)
                ))
            case .mute:
                session = .equalizing(Equalizing(
                    start: now, lastSignal: now, capture: Progress(time: now),
                    muting: Progress(time: now)
                ))
            default:
                session = .closed
            }
            return
        case .failed:
            countFailure(at: now)
        case .cancelled:
            break
        case .unsupported(let reason):
            refused = conditions.output.map { ($0, reason) }
        }
        interrupt(at: now)
    }

    // MARK: - Attempts

    private mutating func allowAttempts() {
        attempts = .allowed(failures: 0)
        refused = nil
    }

    private mutating func countFailureOfNewSession(at now: Double) {
        switch session {
        case .closed: return
        case .confirming: countFailure(at: now)
        case .equalizing(let state) where now - state.start < Limit.stable: countFailure(at: now)
        case .equalizing: return
        }
    }

    private mutating func countFailure(at now: Double) {
        switch attempts {
        case .allowed(let failures) where failures + 1 < Limit.failures:
            attempts = .allowed(failures: failures + 1)
        case .allowed, .paused:
            attempts = .paused(until: now + Limit.retryPause)
        case .last, .exhausted:
            attempts = .exhausted
        }
    }

    /// Closes the session, if any, and waits for other events of the same change.
    private mutating func interrupt(at now: Double) {
        settledAt = now + Limit.settling
        if case .closed = session { return }
        pending = .release
    }

    // MARK: - Decisions

    private mutating func nextAction(at now: Double) -> Action? {
        if isStopping {
            guard case .closed = session else { return .release }
            status = .stopped(.requested)
            return .finish
        }
        if let settledAt, now < settledAt {
            status = .checking(.settling)
            return nil
        }
        settledAt = nil
        if let reason = blocked(at: now) {
            guard case .closed = session else { return .release }
            status = reason
            return nil
        }
        switch session {
        case .closed:
            guard conditions.isOtherOutputRunning else {
                status = .checking(.waitingForPlayback)
                return nil
            }
            status = .checking(.confirmingCapture)
            return .open
        case .confirming(let state):
            return nextAction(confirming: state, at: now)
        case .equalizing:
            status = .equalizing
            return nil
        }
    }

    private mutating func nextAction(confirming state: Confirming, at now: Double) -> Action? {
        guard conditions.isOtherOutputRunning else { return .release }
        if let start = state.signalStart {
            status = .checking(.confirmingCapture)
            return now - start >= Limit.signal ? .mute : nil
        }
        guard now - state.start < Limit.reopening else { return .release }
        if now - state.start >= Limit.hint { status = .checking(.silent) }
        return nil
    }

    /// Why no session may be open now.
    private mutating func blocked(at now: Double) -> EngineStatus? {
        guard let output = conditions.output else { return .unchanged(.noOutput) }
        if conditions.isMicrophoneInUse, !keepsDuringCalls { return .steppedAside }
        do {
            try output.device.validateAsOutput()
        } catch {
            return .unchanged(.unsupported(error))
        }
        if let refused, refused.output == output {
            return .unchanged(.unsupported(refused.reason))
        }
        switch attempts {
        case .allowed, .last:
            return nil
        case .paused(let end):
            guard now >= end else { return .unchanged(.keepsFailing(retries: true)) }
            attempts = .last
            return nil
        case .exhausted:
            return .unchanged(.keepsFailing(retries: false))
        }
    }
}
