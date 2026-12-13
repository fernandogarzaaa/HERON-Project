//! The clock a spoken turn's times are on. Swift and the core both read `mach_continuous_time`,
//! converted to milliseconds: it is the same counter in both processes and it keeps counting
//! while the Mac sleeps. `Instant` does not expose it, so it is called directly.

/// Milliseconds on the host clock Swift stamps utterances with.
#[cfg(target_os = "macos")]
pub fn now_ms() -> i64 {
    #[repr(C)]
    #[derive(Default)]
    struct Timebase {
        numer: u32,
        denom: u32,
    }
    extern "C" {
        fn mach_continuous_time() -> u64;
        fn mach_timebase_info(info: *mut Timebase) -> libc::c_int;
    }
    let mut tb = Timebase::default();
    // SAFETY: both are plain libSystem calls; `tb` is a valid, writable struct of the C layout.
    let (ticks, ok) = unsafe { (mach_continuous_time(), mach_timebase_info(&mut tb)) };
    if ok != 0 || tb.denom == 0 {
        return 0;
    }
    let nanos = u128::from(ticks) * u128::from(tb.numer) / u128::from(tb.denom);
    i64::try_from(nanos / 1_000_000).unwrap_or(i64::MAX)
}

/// Off the Mac there is no Swift app stamping utterances; a monotonic count from first use stands in.
#[cfg(not(target_os = "macos"))]
pub fn now_ms() -> i64 {
    static START: std::sync::OnceLock<std::time::Instant> = std::sync::OnceLock::new();
    i64::try_from(START.get_or_init(std::time::Instant::now).elapsed().as_millis()).unwrap_or(i64::MAX)
}

#[cfg(test)]
mod tests {
    #[test]
    fn the_host_clock_moves_forward() {
        let a = super::now_ms();
        std::thread::sleep(std::time::Duration::from_millis(5));
        let b = super::now_ms();
        assert!(b > a, "{a} then {b}");
    }

    #[test]
    fn the_host_clock_counts_milliseconds() {
        // Over the same interval the host clock agrees with `Instant` in milliseconds: not nanoseconds,
        // not seconds, not a saturated value. Compared to `Instant` rather than to a fixed bound, so a
        // loaded machine that oversleeps does not fail it.
        let start = std::time::Instant::now();
        let a = super::now_ms();
        std::thread::sleep(std::time::Duration::from_millis(50));
        let b = super::now_ms();
        let wall = i64::try_from(start.elapsed().as_millis()).unwrap();
        assert!((0..i64::MAX).contains(&a), "{a}");
        assert!(b - a >= 50, "{a} then {b}");
        assert!(b - a <= wall * 2 + 5, "{a} then {b}, while {wall} ms passed");
    }
}
