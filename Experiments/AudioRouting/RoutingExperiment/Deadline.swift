import Darwin
import Dispatch

/// Ends the process if it is still alive when time runs out, and receives stop signals.
///
/// Everything runs on a private queue, so it works while the main thread is blocked.
final class Deadline: @unchecked Sendable {
    static let exitCode: Int32 = 70

    private let queue = DispatchQueue(label: "sonora.deadline", qos: .userInteractive)
    private let timer: any DispatchSourceTimer
    // Used only on the queue.
    private var limit: DispatchTime
    private var stopReason: String?
    private var signals: [any DispatchSourceSignal] = []

    /// - Parameter graceSeconds: Time left for cleanup after a stop signal.
    init(seconds: Double, graceSeconds: Double) {
        limit = .now() + seconds
        timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.setEventHandler { _exit(Deadline.exitCode) }
        timer.schedule(deadline: limit)
        timer.activate()
        signals = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { [weak self] in
                self?.stop(reason: "signal \(number)", graceSeconds: graceSeconds)
            }
            source.activate()
            return source
        }
    }

    /// The signal that asked the process to stop, if any.
    var stopRequest: String? {
        queue.sync { stopReason }
    }

    /// Replaces the remaining time, unless time ran out or a stop was requested.
    func reset(to seconds: Double) {
        queue.sync {
            // Rescheduling would discard an expiration that has not been handled yet.
            guard DispatchTime.now() < limit else { _exit(Deadline.exitCode) }
            guard stopReason == nil else { return }
            limit = .now() + seconds
            timer.schedule(deadline: limit)
        }
    }

    private func stop(reason: String, graceSeconds: Double) {
        guard stopReason == nil else { return }
        stopReason = reason
        limit = min(limit, .now() + graceSeconds)
        timer.schedule(deadline: limit)
    }
}
