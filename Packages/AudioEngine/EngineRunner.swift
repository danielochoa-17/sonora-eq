import AudioRouting
import RealtimeAudio
import SharedModels

/// The part of a routing session that the engine uses. Tests replace it.
protocol EngineSession: AnyObject {
    var sampleRate: Double { get }
    func mute(isCurrent: () throws -> Bool) throws
    func playWhenMuted() -> Bool
    func setProgram(_ program: RAProgram) -> Bool
    func read() -> SessionReading?
    func hasApprovedLayout() throws -> Bool
    func release() -> [ReleaseFailure]
}

extension RoutingSession: EngineSession {}

/// What the engine needs from the Mac.
struct EngineEnvironment {
    /// Seconds, from a clock that stops while the Mac sleeps.
    var now: () -> Double
    var snapshot: () throws -> AudioSnapshot
    /// Whether another thread asked the engine to stop.
    var isStopRequested: () -> Bool
    /// Runs the closure and returns its result, or false if a stop was requested. No request can
    /// arrive in between, so nothing starts to play after one.
    var unlessStopRequested: (() -> Bool) -> Bool
    /// Tells the watchdog that a call that can be slow ended. Several can follow each other.
    var recordProgress: () -> Void
    var open: (
        _ output: AudioDevice,
        _ program: (Double) throws -> RAProgram,
        _ isCurrent: () throws -> Bool
    ) throws -> any EngineSession
}

/// Performs what `EngineModel` decides. Use it from one thread.
final class EngineRunner {
    /// Reading the streams asks Core Audio, so it is less frequent than reading the callbacks.
    private static let layoutCheckSeconds = 1.0
    /// Shorter than the time that the model waits for events to settle, so that it then decides
    /// with fresh conditions.
    private static let refreshSeconds = 0.4
    /// In case the observer stopped working.
    private static let routineRefreshSeconds = 1.0

    private let environment: EngineEnvironment
    private let report: (EngineReport) -> Void
    private var model: EngineModel
    private var conditions: AudioSnapshot
    /// What the observer read last. It reports only what changed since then, so it can miss a
    /// change that only this runner saw and that ended soon.
    private var observed: AudioSnapshot
    private var keepsDuringCalls: Bool
    private(set) var settings: EqualizerSettings
    private var session: (any EngineSession)?
    private var isMuting = false
    private var isPlaying = false
    /// Nil if the session was not checked since it opened its last device.
    private var lastLayoutCheck: Double?
    /// When to read the conditions without a notification.
    private var refreshTime: Double?
    private var skippedBands: [EqualizerBand] = []
    private var lastProblem: String?
    private var lastReport: EngineReport?
    /// Set when the engine ended. No session is open, or the process must end.
    private(set) var ending: EngineStatus.Ending?

    init(
        settings: EqualizerSettings,
        keepsDuringCalls: Bool,
        conditions: AudioSnapshot,
        environment: EngineEnvironment,
        report: @escaping (EngineReport) -> Void
    ) {
        self.settings = settings
        self.keepsDuringCalls = keepsDuringCalls
        self.conditions = conditions
        observed = conditions
        self.environment = environment
        self.report = report
        model = EngineModel(conditions: conditions, keepsDuringCalls: keepsDuringCalls)
    }

    // MARK: - Events

    /// Call it several times per second.
    func tick() {
        guard ending == nil else { return }
        refreshConditions()
        guard ending == nil else { return }
        guard let session else { return handle(.time) }
        // An earlier check does not cover the first sound.
        if isMuting, !isPlaying { lastLayoutCheck = nil }
        // Before the reading, because it can be slow and would make the reading old.
        let hasNewLayout = !hasApprovedLayout(session)
        guard let reading = session.read() else { return handle(.time) }
        let hasFault = reading.hasFault || hasNewLayout
        // Before the reading is handled, because that can open a tap that was not checked yet.
        let canPlay = isMuting && !isPlaying
        handle(.reading(EngineModel.Reading(
            hasSignal: reading.inputPeak >= RASignalThreshold,
            hasFault: hasFault,
            captureCallbacks: reading.capture.callbacks,
            mutingCallbacks: reading.muting?.callbacks
        )))
        if canPlay { play() }
    }

    /// Plays only if the conditions still hold now, because no notification may have arrived yet.
    private func play() {
        do {
            guard try isCurrent() else { return handle(.conditions(conditions)) }
            guard let session else { return }
            isPlaying = environment.unlessStopRequested { session.playWhenMuted() }
        } catch {
            reportFailedReading(error)
        }
    }

    /// The observer read other conditions.
    func update(_ snapshot: AudioSnapshot) {
        observed = snapshot
        apply(snapshot)
    }

    private func apply(_ snapshot: AudioSnapshot) {
        conditions = snapshot
        handle(.conditions(snapshot))
    }

    /// The conditions could not be read. This runner reads them until it works, because the
    /// observer does not report a reading without changes.
    func reportFailedReading(_ error: any Error) {
        lastProblem = "\(error)"
        if refreshTime == nil { scheduleRefresh() }
        handle(.failedConditions)
    }

    func wake() {
        scheduleRefresh()
        handle(.wake)
    }

    func retry() {
        scheduleRefresh()
        handle(.retry)
    }

    func stop() { handle(.stop) }

    func setKeepsDuringCalls(_ keeps: Bool) {
        keepsDuringCalls = keeps
        handle(.keepDuringCalls(keeps))
    }

    /// Applies at once if a session is open, and otherwise at the next start.
    ///
    /// - Throws: `DSPParameterError` if the preset cannot be used. The previous settings stay.
    func apply(_ new: EqualizerSettings) throws {
        // Without a session, any normal rate shows whether the preset is usable.
        let rate = session?.sampleRate ?? conditions.output?.sampleRate ?? 48_000
        let design = try new.design(sampleRate: rate)
        settings = new
        if let session {
            guard session.setProgram(design.program) else {
                preconditionFailure("SonoraDSP designed a program that RealtimeAudio refuses")
            }
            skippedBands = design.skippedBands
        }
        publish()
    }

    private func refreshConditions() {
        guard let time = refreshTime else {
            let isObserved = conditions == observed
            scheduleRefresh(after: isObserved ? Self.routineRefreshSeconds : Self.refreshSeconds)
            return
        }
        guard environment.now() >= time else { return }
        refreshTime = nil
        do {
            apply(try readConditions())
        } catch {
            reportFailedReading(error)
        }
    }

    private func scheduleRefresh(after seconds: Double = EngineRunner.refreshSeconds) {
        refreshTime = environment.now() + seconds
    }

    private func readConditions() throws -> AudioSnapshot {
        // Another slow call can come just before.
        environment.recordProgress()
        defer { environment.recordProgress() }
        return try environment.snapshot()
    }

    // MARK: - Actions

    private func handle(_ event: EngineModel.Event) {
        var next: EngineModel.Event? = event
        while let event = next, ending == nil {
            guard let action = model.handle(event, at: environment.now()) else { break }
            publish()
            let earlier = conditions
            let result = perform(action)
            environment.recordProgress()
            next = result.map { .result($0) }
            if result == .cancelled {
                scheduleRefresh()
                // Do not wait for the notification of the change that was just seen.
                _ = model.handle(
                    .result(wasInterrupted(since: earlier) ? .cancelled : .deviceChanged),
                    at: environment.now()
                )
                next = .conditions(conditions)
            }
        }
        publish()
    }

    /// - Returns: The result, or nil if the engine ended.
    private func perform(_ action: EngineModel.Action) -> EngineModel.ActionResult? {
        switch action {
        case .open:
            guard let output = conditions.output else { return .cancelled }
            lastLayoutCheck = nil
            return result { [self] in
                session = try environment.open(output.device, { [self] rate in
                    let design = try settings.design(sampleRate: rate)
                    skippedBands = design.skippedBands
                    return design.program
                }, isCurrent)
            }
        case .mute:
            guard let session else { return .failed }
            // The second device must be checked before anything plays.
            lastLayoutCheck = nil
            return result { [self] in
                try session.mute(isCurrent: isCurrent)
                isMuting = true
            }
        case .release:
            let failures = session?.release() ?? []
            session = nil
            isMuting = false
            isPlaying = false
            skippedBands = []
            guard failures.isEmpty else { return releaseFailed(failures) }
            return .succeeded
        case .finish:
            ending = .requested
            return nil
        case .endProcess:
            ending = .releaseFailed
            return nil
        }
    }

    private func result(of action: () throws -> Void) -> EngineModel.ActionResult {
        do {
            try action()
            return .succeeded
        } catch SessionOpeningError.cancelled {
            return .cancelled
        } catch SessionOpeningError.unsupported(let reason) {
            return .unsupported(reason)
        } catch SessionOpeningError.releaseFailed(let failures, let cause) {
            lastProblem = "\(cause)"
            return releaseFailed(failures)
        } catch {
            lastProblem = "\(error)"
            return .failed
        }
    }

    private func releaseFailed(_ failures: [ReleaseFailure]) -> EngineModel.ActionResult {
        lastProblem = failures.map { "\($0.step): \($0.underlying)" }.joined(separator: "; ")
        return .releaseFailed
    }

    /// Reads the conditions again just before and after a device starts, because a notification
    /// can be late.
    private func isCurrent() throws -> Bool {
        let now = try readConditions()
        let isSameOutput = now.output == conditions.output
        conditions = now
        return isSameOutput && now.isOtherOutputRunning && !environment.isStopRequested()
            && (keepsDuringCalls || !now.isMicrophoneInUse)
    }

    /// Whether something outside cancelled an action. If not, opening the session changed the
    /// device itself, and repeating that forever would not help.
    private func wasInterrupted(since earlier: AudioSnapshot) -> Bool {
        environment.isStopRequested() || (!keepsDuringCalls && conditions.isMicrophoneInUse)
            || !conditions.isOtherOutputRunning
            || conditions.output?.device.uid != earlier.output?.device.uid
    }

    private func hasApprovedLayout(_ session: any EngineSession) -> Bool {
        let now = environment.now()
        if let last = lastLayoutCheck, now - last < Self.layoutCheckSeconds { return true }
        lastLayoutCheck = now
        defer { environment.recordProgress() }
        do {
            guard try !session.hasApprovedLayout() else { return true }
            lastProblem = "The streams of the output changed"
        } catch {
            // A device that cannot be read has probably been disconnected.
            lastProblem = "\(error)"
        }
        return false
    }

    private func publish() {
        let new = EngineReport(
            status: model.status, presetName: settings.preset.name,
            isEqualizerOn: settings.mode == .on, keepsDuringCalls: keepsDuringCalls,
            skippedBands: skippedBands, lastProblem: lastProblem
        )
        guard new != lastReport else { return }
        lastReport = new
        report(new)
    }
}

/// What the owner can see of the engine.
public struct EngineReport: Equatable, Sendable {
    public let status: EngineStatus
    public let presetName: String
    public let isEqualizerOn: Bool
    public let keepsDuringCalls: Bool
    /// Bands that the current sample rate cannot apply.
    public let skippedBands: [EqualizerBand]
    /// The last technical error, for diagnosis. It may be about an earlier session.
    public let lastProblem: String?
}
