import Darwin

/// The clock the core and the app share for spoken turns: `mach_continuous_time` in milliseconds. It is
/// the same counter in both processes and keeps counting while the Mac sleeps (agent-link.md §2, "Clock").
public enum HostClock {
    public static func nowMs() -> Int64 {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let nanos = Double(mach_continuous_time()) * Double(timebase.numer) / Double(timebase.denom)
        return Int64(nanos / 1_000_000)
    }
}
