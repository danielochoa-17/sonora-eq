import Darwin
import Dispatch
import os

/// Decides when the control loop has made no progress for too long.
struct WatchdogTimer {
    /// Seconds. Some Core Audio calls are slow with Bluetooth.
    static let limit = 10.0

    private var lastProgress: Double

    init(now: Double) {
        lastProgress = now
    }

    mutating func recordProgress(at now: Double) {
        lastProgress = now
    }

    func hasExpired(at now: Double) -> Bool {
        now - lastProgress >= Self.limit
    }
}

/// Ends the process if the control loop hangs, because the original audio returns when the process
/// ends. It runs on its own queue.
final class Watchdog: Sendable {
    private static let checkSeconds = 1.0

    /// Nil while it is off.
    private let timer = OSAllocatedUnfairLock<WatchdogTimer?>(initialState: nil)
    private let queue = DispatchQueue(label: "sonora.watchdog", qos: .userInitiated)

    func start(onExpiry: @escaping @Sendable () -> Never) {
        timer.withLock { $0 = WatchdogTimer(now: HostClock.now) }
        check(onExpiry: onExpiry)
    }

    func recordProgress() {
        timer.withLock { $0?.recordProgress(at: HostClock.now) }
    }

    func stop() {
        timer.withLock { $0 = nil }
    }

    private func check(onExpiry: @escaping @Sendable () -> Never) {
        queue.asyncAfter(deadline: .now() + Self.checkSeconds) { [weak self] in
            guard let self,
                  let hasExpired = timer.withLock({ $0?.hasExpired(at: HostClock.now) }) else {
                return
            }
            if hasExpired { onExpiry() }
            check(onExpiry: onExpiry)
        }
    }
}

/// The clock that Core Audio uses for host times. It stops while the Mac sleeps.
enum HostClock {
    private static let secondsPerTick: Double = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return Double(timebase.numer) / Double(timebase.denom) / 1e9
    }()

    /// Seconds since an arbitrary start.
    static var now: Double { Double(mach_absolute_time()) * secondsPerTick }
}
