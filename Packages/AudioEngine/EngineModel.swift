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
        /// Unknown conditions for this long end a session, because a microphone could have
        /// started. Shorter times are normal while a device changes.
        static let unreliable = 1.0
        /// Wireless headphones change up to this long before or after a call starts or ends.
        static let callChange = 5.0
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
        /// The conditions could not be read. They are unknown until the next `conditions`.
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
        /// Something outside changed during the action. The new conditions follow as an event.
        case cancelled
        /// The device changed during the action, perhaps because of the action. The new conditions
        /// follow as an event.
        case deviceChanged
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
        /// Whether the signal lasted long enough, as of the latest reading.
        var isConfirmed = false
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
    private var lastOutputUID: String?
    private var keepsDuringCalls: Bool
    private var session = Session.closed
    private var attempts = Attempts.allowed(failures: 0)
    /// The output that a session could not use. The conditions alone did not show it.
    private var refused: (output: AudioSnapshot.Output, reason: UnsupportedOutput)?
    private var settledAt: Double?
    /// Since when the conditions are unknown, or nil if they are known.
    private var unknownSince: Double?
    /// Recent failures, each with the attempts before it. A call that starts or ends soon after
    /// them explains them.
    private var recentFailures: [(attemptsBefore: Attempts, time: Double)] = []
    /// When another application last started or stopped using a microphone.
    private var lastCallChange: Double?
    private(set) var isStopping = false
    private var hasEnded = false
    private var pending: Action?

    init(conditions: AudioSnapshot, keepsDuringCalls: Bool) {
        self.conditions = conditions
        lastOutputUID = conditions.output?.device.uid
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
        unknownSince = nil
        if events.contains(.microphoneStarted) || events.contains(.microphoneStopped) {
            // The device often changes just before the recording starts.
            if let first = recentFailures.first(where: { now - $0.time < Limit.callChange }) {
                attempts = first.attemptsBefore
            }
            recentFailures = []
            lastCallChange = now
        }
        if events.contains(.outputChanged) {
            // Normal use, and a new device deserves its own attempts. The same device after a
            // moment without any output does not.
            if let uid = new.output?.device.uid, uid != lastOutputUID {
                lastOutputUID = uid
                allowAttempts()
            }
            interrupt(at: now)
        } else if events.contains(.formatChanged) {
            refused = nil
            if isNewSession(at: now) { countFailure(at: now) }
            interrupt(at: now)
        } else if events.contains(.microphoneStarted) || events.contains(.microphoneStopped) {
            // These usually come with changes of rate or output.
            if !keepsDuringCalls { interrupt(at: now) }
        }
    }

    private mutating func conditionsFailed(at now: Double) {
        unknownSince = unknownSince ?? now
    }

    private mutating func update(_ reading: Reading, at now: Double) {
        switch session {
        case .closed:
            return
        case .confirming(var state):
            state.progress.update(reading.captureCallbacks, at: now)
            // After a gap, the peak could come from any moment in it.
            if now - state.lastReading > Limit.readingGap { state.signalStart = nil }
            // A mute must not start without knowing the conditions either.
            let hasSignal = reading.hasSignal && unknownSince == nil
            state.signalStart = hasSignal ? state.signalStart ?? now : nil
            // The peak can come from any moment since the previous reading.
            state.isConfirmed
                = state.signalStart.map { state.lastReading - $0 >= Limit.signal } ?? false
            state.lastReading = now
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
                if isNewSession(at: now) { countFailure(at: now) }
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
        case .deviceChanged:
            countFailure(at: now)
        case .unsupported(let reason):
            refused = conditions.output.map { ($0, reason) }
        }
        interrupt(at: now)
    }

    // MARK: - Attempts

    private mutating func allowAttempts() {
        attempts = .allowed(failures: 0)
        refused = nil
        recentFailures = []
    }

    /// Whether a session is open and has not played long enough to show that it works.
    private func isNewSession(at now: Double) -> Bool {
        switch session {
        case .closed: false
        case .confirming: true
        case .equalizing(let state): now - state.start < Limit.stable
        }
    }

    private mutating func countFailure(at now: Double) {
        // The change that ended a session can also arrive as an event before the release.
        if pending == .release { return }
        // Limited in time, because a session that changes its own device would otherwise reopen
        // forever during a call.
        if let lastCallChange, now - lastCallChange < Limit.callChange { return }
        recentFailures.removeAll { now - $0.time >= Limit.callChange }
        recentFailures.append((attempts, now))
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
        status = .checking(.settling)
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
        if let unknownSince {
            guard case .closed = session else {
                guard now - unknownSince >= Limit.unreliable else { return keepGoing(at: now) }
                // The session itself could make the readings fail.
                if isNewSession(at: now) { countFailure(at: now) }
                return .release
            }
            status = .checking(.settling)
            return nil
        }
        return keepGoing(at: now)
    }

    /// Decides from the last known conditions.
    private mutating func keepGoing(at now: Double) -> Action? {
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
        if state.signalStart != nil {
            status = .checking(.confirmingCapture)
            return state.isConfirmed ? .mute : nil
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
