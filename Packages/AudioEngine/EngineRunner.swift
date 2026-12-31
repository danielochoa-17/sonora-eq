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

    private let environment: EngineEnvironment
    private let report: (EngineReport) -> Void
    private var model: EngineModel
    private var conditions: AudioSnapshot
    private var keepsDuringCalls: Bool
    private(set) var settings: EqualizerSettings
    private var session: (any EngineSession)?
    private var isPlaying = false
    private var lastLayoutCheck = 0.0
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
        self.environment = environment
        self.report = report
        model = EngineModel(conditions: conditions, keepsDuringCalls: keepsDuringCalls)
    }

    // MARK: - Events

    /// Call it several times per second.
    func tick() {
        guard ending == nil else { return }
        guard let session, let reading = session.read() else { return handle(.time) }
        if reading.muting != nil, !isPlaying { isPlaying = session.playWhenMuted() }
        handle(.reading(EngineModel.Reading(
            hasSignal: reading.inputPeak >= RASignalThreshold,
            hasFault: reading.hasFault || !hasApprovedLayout(session),
            captureCallbacks: reading.capture.callbacks,
            mutingCallbacks: reading.muting?.callbacks
        )))
    }

    func update(_ snapshot: AudioSnapshot) {
        conditions = snapshot
        handle(.conditions(snapshot))
    }

    func wake() { handle(.wake) }

    func retry() { handle(.retry) }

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

    // MARK: - Actions

    private func handle(_ event: EngineModel.Event) {
        var next: EngineModel.Event? = event
        while let event = next, ending == nil {
            guard let action = model.handle(event, at: environment.now()) else { break }
            publish()
            let result = perform(action)
            next = result.map { .result($0) }
            if result == .cancelled {
                // Do not wait for the notification of the change that was just seen.
                _ = model.handle(.result(.cancelled), at: environment.now())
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
            return result { [self] in
                session = try environment.open(output.device, { [self] rate in
                    let design = try settings.design(sampleRate: rate)
                    skippedBands = design.skippedBands
                    return design.program
                }, isCurrent)
            }
        case .mute:
            guard let session else { return .failed }
            return result { [self] in try session.mute(isCurrent: isCurrent) }
        case .release:
            let failures = session?.release() ?? []
            session = nil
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
        let now = try environment.snapshot()
        let isSameOutput = now.output == conditions.output
        conditions = now
        return isSameOutput && !environment.isStopRequested()
            && (keepsDuringCalls || !now.isMicrophoneInUse)
    }

    private func hasApprovedLayout(_ session: any EngineSession) -> Bool {
        let now = environment.now()
        guard now - lastLayoutCheck >= Self.layoutCheckSeconds else { return true }
        lastLayoutCheck = now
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
