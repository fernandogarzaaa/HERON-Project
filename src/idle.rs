//! How long a background loop sleeps when there is nothing to do.
//!
//! An idle Heron should not wake the CPU every few seconds. Active work keeps the
//! short tick so reminders still fire on time. A standby copy stays awake enough
//! to take over within a few seconds. Paused or empty work can sleep longer, and
//! a [`tokio::sync::Notify`] wakes the loop at once when a watch is added, a job
//! is saved, or Heron is unpaused.

use std::time::Duration;
use tokio::sync::Notify;

/// Scheduler tick while this process owns jobs and is not paused.
pub const SCHEDULER_ACTIVE: Duration = Duration::from_secs(20);
/// How soon a standby copy looks again, so it can take over within a few seconds.
pub const SCHEDULER_STANDBY: Duration = Duration::from_secs(5);
/// Scheduler tick while paused.
pub const SCHEDULER_PAUSED: Duration = Duration::from_secs(60);

/// Observer tick while awareness can run.
pub const OBSERVER_ACTIVE: Duration = Duration::from_secs(60);
/// Observer tick while paused or unowned.
pub const OBSERVER_IDLE: Duration = Duration::from_secs(180);

/// Page-watch tick while at least one watch is on.
pub const PAGE_ACTIVE: Duration = Duration::from_secs(30);
/// Page-watch tick while there is nothing to watch, or work is paused.
/// A new watch or an unpause notifies the loop, so this wait is not a delay
/// before the first check.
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

pub fn scheduler_wait(owns: bool, paused: bool, idle_ticks: u32) -> Duration {
    if !owns {
        SCHEDULER_STANDBY
    } else if paused {
        backoff(idle_ticks, SCHEDULER_PAUSED, IDLE_CAP)
    } else {
        SCHEDULER_ACTIVE
    }
}

pub fn observer_wait(owns: bool, paused: bool, idle_ticks: u32) -> Duration {
    if owns && !paused {
        OBSERVER_ACTIVE
    } else {
        backoff(idle_ticks, OBSERVER_IDLE, IDLE_CAP)
    }
}

pub fn page_wait(owns: bool, paused: bool, _watches: usize, idle_ticks: u32) -> Duration {
    // Owning and unpaused: keep the 30s tick even with no watches, so a watch added by a
    // tool is seen on the next round. Pause or another owner may sleep longer; a notify wakes them.
    if owns && !paused {
        PAGE_ACTIVE
    } else {
        backoff(idle_ticks, PAGE_IDLE, IDLE_CAP)
    }
}

pub(crate) async fn wait_while_idle(wake: &Notify, base: Duration, mut idle: impl FnMut() -> bool) {
    let mut ticks = 0u32;
    loop {
        // Subscribe before reading the switch so a change during the read cannot be lost.
        let changed = wake.notified();
        tokio::pin!(changed);
        changed.as_mut().enable();
        if !idle() {
            return;
        }
        let wait = backoff(ticks, base, SCHEDULER_STANDBY);
        let _ = tokio::time::timeout(wait, changed).await;
        ticks = ticks.saturating_add(1);
    }
}

/// Sleep for `wait`, or return at once when `wake` is notified.
pub async fn sleep_or_wake(wake: &Notify, wait: Duration) {
    tokio::select! {
        _ = tokio::time::sleep(wait) => {}
        _ = wake.notified() => {}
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
    use std::sync::Arc;
    use std::time::Instant;

    #[test]
    fn active_work_keeps_the_short_tick() {
        assert_eq!(scheduler_wait(true, false, 0), SCHEDULER_ACTIVE);
        assert_eq!(observer_wait(true, false, 0), OBSERVER_ACTIVE);
        assert_eq!(page_wait(true, false, 2, 0), PAGE_ACTIVE);
        assert_eq!(page_wait(true, false, 0, 0), PAGE_ACTIVE);
    }

    #[test]
    fn a_standby_scheduler_looks_again_within_a_few_seconds() {
        assert_eq!(scheduler_wait(false, false, 0), SCHEDULER_STANDBY);
        assert!(SCHEDULER_STANDBY <= Duration::from_secs(5));
    }

    #[test]
    fn idle_or_paused_work_backs_off() {
        assert_eq!(scheduler_wait(true, true, 0), SCHEDULER_PAUSED);
        assert_eq!(observer_wait(true, true, 0), OBSERVER_IDLE);
        assert_eq!(page_wait(true, true, 0, 0), PAGE_IDLE);
        assert_eq!(page_wait(false, false, 3, 0), PAGE_IDLE);
        assert_eq!(page_wait(true, true, 0, 1), IDLE_CAP);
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
        let paused = wakeups(hour, SCHEDULER_PAUSED);
        assert_eq!(active, 180);
        assert_eq!(paused, 60);
        assert!(paused * 2 < active);
        let pages_idle = wakeups(hour, PAGE_IDLE);
        let pages_active = wakeups(hour, PAGE_ACTIVE);
        assert_eq!(pages_active, 120);
        assert_eq!(pages_idle, 12);
        assert!(pages_idle * 5 < pages_active);
        assert_eq!(wakeups(hour, SCHEDULER_STANDBY), 720);
    }

    #[tokio::test]
    async fn an_external_change_is_found_with_fewer_idle_checks() {
        let wake = Notify::new();
        let base = Duration::from_millis(20);
        let mut checks = 0;
        let start = Instant::now();
        let wait = wait_while_idle(&wake, base, || {
            checks += 1;
            checks < 4
        });
        tokio::time::timeout(Duration::from_secs(2), wait).await.expect("a writer in another process cannot notify us");
        assert!(start.elapsed() >= base * 6, "three fixed waits would poll too often");
    }

    #[tokio::test]
    async fn a_wake_during_the_idle_check_is_not_lost() {
        let wake = Notify::new();
        let mut paused = true;
        let wait = wait_while_idle(&wake, Duration::from_secs(2), || {
            let was_paused = paused;
            if paused {
                paused = false;
                wake.notify_waiters();
            }
            was_paused
        });
        tokio::time::timeout(Duration::from_secs(1), wait).await.expect("resume should interrupt the first wait");
    }

    #[tokio::test]
    async fn a_wake_ends_the_idle_sleep_at_once() {
        let wake = Arc::new(Notify::new());
        let other = wake.clone();
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(30)).await;
            other.notify_one();
        });
        let start = Instant::now();
        sleep_or_wake(&wake, Duration::from_secs(30)).await;
        assert!(start.elapsed() < Duration::from_secs(2), "the notify should cut the sleep short");
    }
}
