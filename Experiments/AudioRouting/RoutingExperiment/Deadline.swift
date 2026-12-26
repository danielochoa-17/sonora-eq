import Darwin
import Dispatch

/// Ends the process if it is still alive when time runs out.
///
/// The timer has its own queue, so it works while the main thread is blocked.
final class Deadline {
    static let exitCode: Int32 = 70
    private let timer: any DispatchSourceTimer

    init(seconds: Double) {
        timer = DispatchSource.makeTimerSource(
            flags: .strict, queue: DispatchQueue(label: "sonora.deadline", qos: .userInteractive)
        )
        timer.setEventHandler { _exit(Deadline.exitCode) }
        extend(to: seconds)
        timer.activate()
    }

    /// Replaces the remaining time.
    func extend(to seconds: Double) {
        timer.schedule(deadline: .now() + seconds)
    }
}
