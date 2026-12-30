/// How one session ended, after its audio was observed.
public struct SessionObservation: Equatable, Sendable {
    public enum Ending: Equatable, Sendable {
        case completed
        case inconclusive(String)
        /// The devices changed or the Mac slept. A new session may work.
        case interrupted(String)
        /// Nothing else may start.
        case stopped(String)

        public var reason: String {
            switch self {
            case .completed: "completed"
            case .inconclusive(let reason): "inconclusive: \(reason)"
            case .interrupted(let reason), .stopped(let reason): reason
            }
        }
    }

    public let ending: Ending
    public let hasSignal: Bool

    public init(ending: Ending, hasSignal: Bool) {
        self.ending = ending
        self.hasSignal = hasSignal
    }
}

/// A session that could not start.
public struct SessionOpeningError: Error {
    public let underlying: any Error
    /// Steps that could not be undone. If there are any, the original sound may stay muted.
    public let cleanupFailures: [String]

    public init(underlying: any Error, cleanupFailures: [String]) {
        self.underlying = underlying
        self.cleanupFailures = cleanupFailures
    }
}

public enum SequenceEnding: Equatable, Sendable {
    case completed
    case inconclusive(String)
    case openingFailed(String)
    /// The original sound may stay muted until the process ends.
    case releaseFailed([String])
    case stopped(String)
}

/// Confirms capture with an unmuted session, then opens muting sessions one at a time.
///
/// It never opens a session before the previous one is released, or after a release fails.
public struct SessionSequence<Session> {
    private let open: (TapMode) throws -> Session
    private let observe: (Session, TapMode) -> SessionObservation
    private let release: (Session) -> [String]
    private let pause: () -> String?

    /// - Parameters:
    ///   - open: Starts a session, or releases everything it created and throws.
    ///   - release: Returns the steps that failed.
    ///   - pause: Leaves the original audible between muting sessions. Returns why the run must
    ///     stop, if it must.
    public init(
        open: @escaping (TapMode) throws -> Session,
        observe: @escaping (Session, TapMode) -> SessionObservation,
        release: @escaping (Session) -> [String],
        pause: @escaping () -> String?
    ) {
        self.open = open
        self.observe = observe
        self.release = release
        self.pause = pause
    }

    /// - Parameter mutingSessions: How many muting sessions must capture sound. It must be
    ///   positive. With one, neither a failure nor an interruption is accepted.
    public func run(mutingSessions: Int) -> SequenceEnding {
        precondition(mutingSessions > 0, "A sequence needs at least one muting session")
        switch attempt(.unmuted) {
        case .failure(let ending): return ending
        case .success(let observation):
            switch observation.ending {
            case .completed: break
            case .inconclusive(let reason), .interrupted(let reason), .stopped(let reason):
                return .inconclusive(reason)
            }
        }

        let attemptLimit = mutingSessions == 1 ? 1 : SessionSequenceLimits.attempts
        var sessions = 0
        var failedAttempts = 0
        while true {
            let failure: SequenceEnding
            switch attempt(.mutedWhenTapped) {
            case .success(let observation):
                switch observation.ending {
                case .completed where !observation.hasSignal:
                    return .inconclusive("A muting session captured no sound.")
                case .interrupted(let reason) where !observation.hasSignal || attemptLimit == 1:
                    failure = .inconclusive(reason)
                    failedAttempts += 1
                case .completed, .interrupted:
                    failure = .completed
                    sessions += 1
                    failedAttempts = 0
                case .inconclusive(let reason), .stopped(let reason):
                    return .inconclusive(reason)
                }
            case .failure(let ending):
                guard case .openingFailed = ending else { return ending }
                failure = ending
                failedAttempts += 1
            }
            if sessions == mutingSessions { return .completed }
            if failedAttempts == attemptLimit { return failure }
            if let reason = pause() { return .stopped(reason) }
        }
    }

    private enum Attempt {
        case success(SessionObservation)
        case failure(SequenceEnding)
    }

    private func attempt(_ mode: TapMode) -> Attempt {
        let session: Session
        do {
            session = try open(mode)
        } catch let error as SessionOpeningError where !error.cleanupFailures.isEmpty {
            return .failure(.releaseFailed(error.cleanupFailures))
        } catch {
            return .failure(.openingFailed("\(error)"))
        }
        let observation = observe(session, mode)
        let failures = release(session)
        guard failures.isEmpty else { return .failure(.releaseFailed(failures)) }
        if case .stopped(let reason) = observation.ending { return .failure(.stopped(reason)) }
        return .success(observation)
    }
}

/// Limits of a sequence, outside the generic type so that others can read them.
public enum SessionSequenceLimits {
    /// Failed attempts in a row before a repeated run ends.
    public static let attempts = 3
    /// Seconds of original sound between muting sessions.
    public static let pause = 2.0
    /// Seconds allowed for opening one session.
    public static let opening = 5.0
}
