import Darwin

/// The clock that Core Audio uses for host times. It stops while the Mac sleeps.
public enum HostClock {
    private static let secondsPerTick: Double = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return Double(timebase.numer) / Double(timebase.denom) / 1e9
    }()

    public static func seconds(_ ticks: UInt64) -> Double {
        Double(ticks) * secondsPerTick
    }

    /// Seconds since an arbitrary start.
    public static var now: Double { seconds(mach_absolute_time()) }

    /// Seconds that the Mac has slept since it started. Only differences are meaningful.
    public static var slept: Double {
        // Read in this order, the difference cannot be negative.
        let awake = mach_absolute_time()
        return seconds(mach_continuous_time() - awake)
    }
}
