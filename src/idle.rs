//! How long a background loop sleeps when there is nothing to do.
//!
//! An idle Heron should not wake the CPU every few seconds. Active work keeps the
//! short tick so reminders still fire on time. Paused, unowned, or empty work
//! backs off, up to a cap.

use std::time::Duration;

/// Scheduler tick while this process owns jobs and is not paused.
pub const SCHEDULER_ACTIVE: Duration = Duration::from_secs(20);
/// Scheduler tick while paused or while another Heron owns the work.
pub const SCHEDULER_IDLE: Duration = Duration::from_secs(60);

/// Observer tick while awareness can run.
pub const OBSERVER_ACTIVE: Duration = Duration::from_secs(60);
/// Observer tick while paused or unowned.
pub const OBSERVER_IDLE: Duration = Duration::from_secs(180);

/// Page-watch tick while at least one watch is on.
pub const PAGE_ACTIVE: Duration = Duration::from_secs(30);
/// Page-watch tick while there is nothing to watch, or work is paused.
pub const PAGE_IDLE: Duration = Duration::from_secs(300);

/// Longest a loop may sleep while idle.
pub const IDLE_CAP: Duration = Duration::from_secs(300);

/// Sleep after `idle_ticks` empty rounds: base, then double, never past `cap`.
pub fn backoff(idle_ticks: u32, base: Duration, cap: Duration) -> Duration {
    let cap = cap.min(IDLE_CAP).max(base);
    let shift = idle_ticks.min(8);
    let millis = base.as_millis().saturating_mul(1u128 << shift);
    Duration::from_millis(millis.min(cap.as_millis()) as u64)
}

pub fn scheduler_wait(owns: bool, paused: bool) -> Duration {
    if owns && !paused {
        SCHEDULER_ACTIVE
    } else {
        SCHEDULER_IDLE
    }
}

pub fn observer_wait(owns: bool, paused: bool) -> Duration {
    if owns && !paused {
        OBSERVER_ACTIVE
    } else {
        OBSERVER_IDLE
    }
}

pub fn page_wait(owns: bool, paused: bool, watches: usize) -> Duration {
    if owns && !paused && watches > 0 {
        PAGE_ACTIVE
    } else {
        PAGE_IDLE
    }
}

/// How many times a loop would wake in `window` if it always used `wait`.
pub fn wakeups(window: Duration, wait: Duration) -> u32 {
    if wait.is_zero() {
        return u32::MAX;
    }
    (window.as_secs() / wait.as_secs().max(1)) as u32
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn active_work_keeps_the_short_tick() {
        assert_eq!(scheduler_wait(true, false), SCHEDULER_ACTIVE);
        assert_eq!(observer_wait(true, false), OBSERVER_ACTIVE);
        assert_eq!(page_wait(true, false, 2), PAGE_ACTIVE);
    }

    #[test]
    fn idle_or_paused_work_backs_off() {
        assert_eq!(scheduler_wait(false, false), SCHEDULER_IDLE);
        assert_eq!(scheduler_wait(true, true), SCHEDULER_IDLE);
        assert_eq!(observer_wait(true, true), OBSERVER_IDLE);
        assert_eq!(page_wait(true, false, 0), PAGE_IDLE);
        assert_eq!(page_wait(false, false, 3), PAGE_IDLE);
    }

    #[test]
    fn backoff_doubles_and_stops_at_the_cap() {
        let base = Duration::from_secs(20);
        assert_eq!(backoff(0, base, IDLE_CAP), base);
        assert_eq!(backoff(1, base, IDLE_CAP), Duration::from_secs(40));
        assert_eq!(backoff(2, base, IDLE_CAP), Duration::from_secs(80));
        assert_eq!(backoff(8, base, IDLE_CAP), IDLE_CAP);
        assert!(backoff(20, base, IDLE_CAP) <= IDLE_CAP);
    }

    #[test]
    fn an_idle_hour_wakes_far_less_than_the_active_tick() {
        let hour = Duration::from_secs(3600);
        let active = wakeups(hour, SCHEDULER_ACTIVE);
        let idle = wakeups(hour, SCHEDULER_IDLE);
        assert_eq!(active, 180);
        assert_eq!(idle, 60);
        assert!(idle * 2 < active);
        let pages_idle = wakeups(hour, PAGE_IDLE);
        let pages_active = wakeups(hour, PAGE_ACTIVE);
        assert_eq!(pages_active, 120);
        assert_eq!(pages_idle, 12);
        assert!(pages_idle * 5 < pages_active);
    }
}
