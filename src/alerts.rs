//! What reaches the phone, and how the daemon notices a long quiet gap.
//!
//! Quiet hours and dedupe choose a notice. They do not allow a tool, a send,
//! or a state change. A high alert is still only an inbox line.

use crate::store::{InboxItem, Store};
use chrono::{Local, Timelike};
use sha2::{Digest, Sha256};
#[cfg(all(not(test), target_os = "macos"))]
use std::process::Child;
#[cfg(test)]
use std::sync::atomic::{AtomicUsize, Ordering};

/// Same title and body inside this window is not sent to the phone again.
pub const DEDUPE_SECS: i64 = 30 * 60;
/// A gap between scheduler ticks this long is worth a health note. Jobs that
/// came due are started on the tick either way.
pub const WAKE_NOTE_SECS: i64 = 10 * 60;
/// A job still marked running after this long is reported once.
pub const STUCK_AFTER_SECS: i64 = 30 * 60;

const RECENT_KEY: &str = "alert:recent";
const HELD_KEY: &str = "alert:held";
const TICK_FINISHED: &str = "daemon:tick_finished";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Priority {
    Low,
    Normal,
    High,
}

impl Priority {
    /// The name the `notification` event carries.
    pub fn as_str(self) -> &'static str {
        match self {
            Priority::Low => "low",
            Priority::Normal => "normal",
            Priority::High => "high",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PhoneAction {
    Send,
    Hold,
    Duplicate,
}

/// How long the scheduler was quiet before this tick.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct TickGap {
    pub quiet_secs: i64,
}

impl TickGap {
    pub fn worth_a_note(self) -> bool {
        self.quiet_secs >= WAKE_NOTE_SECS
    }
}

pub fn priority_of(title: &str) -> Priority {
    match title {
        "Urgent mail" | "Stuck job" => Priority::High,
        "Morning brief" | "Next meeting" | "Calendar conflict" => Priority::Low,
        _ => Priority::Normal,
    }
}

pub fn local_minutes() -> u16 {
    let local = Local::now();
    (local.hour() as u16)
        .saturating_mul(60)
        .saturating_add(local.minute() as u16)
}

/// `HH:MM-HH:MM`. Empty or damaged means quiet hours are off. Equal ends are off.
pub fn parse_quiet(text: &str) -> Option<(u16, u16)> {
    let text = text.trim();
    if text.is_empty() {
        return None;
    }
    let (start, end) = text.split_once('-')?;
    let (sh, sm) = crate::brief::parse_hm(start.trim())?;
    let (eh, em) = crate::brief::parse_hm(end.trim())?;
    let start = u16::from(sh) * 60 + u16::from(sm);
    let end = u16::from(eh) * 60 + u16::from(em);
    if start == end {
        return None;
    }
    Some((start, end))
}

pub fn in_quiet(minutes: u16, window: (u16, u16)) -> bool {
    let (start, end) = window;
    if minutes >= 24 * 60 {
        return false;
    }
    if start < end {
        minutes >= start && minutes < end
    } else {
        minutes >= start || minutes < end
    }
}

pub fn decide_phone(
    title: &str,
    body: &str,
    minutes: u16,
    quiet: Option<(u16, u16)>,
    now: i64,
    recent: &[(i64, String)],
) -> PhoneAction {
    let fp = fingerprint(title, body);
    if recent
        .iter()
        .any(|(at, hash)| hash == &fp && now.saturating_sub(*at) < DEDUPE_SECS && *at <= now)
    {
        return PhoneAction::Duplicate;
    }
    if quiet.is_some_and(|window| in_quiet(minutes, window)) && priority_of(title) != Priority::High
    {
        return PhoneAction::Hold;
    }
    PhoneAction::Send
}

pub fn fingerprint(title: &str, body: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(title.as_bytes());
    hasher.update([0]);
    hasher.update(body.as_bytes());
    let digest = hasher.finalize();
    let mut hex = String::with_capacity(16);
    for byte in digest.iter().take(8) {
        hex.push_str(&format!("{byte:02x}"));
    }
    hex
}

pub fn recent(store: &Store, now: i64) -> Vec<(i64, String)> {
    parse_recent(&store.kv_get(RECENT_KEY).unwrap_or_default(), now)
}

pub fn remember_sent(store: &Store, title: &str, body: &str, now: i64) {
    let mut rows = recent(store, now);
    rows.push((now, fingerprint(title, body)));
    if rows.len() > 40 {
        rows.drain(0..rows.len() - 40);
    }
    let text = rows
        .iter()
        .map(|(at, hash)| format!("{at} {hash}"))
        .collect::<Vec<_>>()
        .join("\n");
    let _ = store.kv_set(RECENT_KEY, &text);
}

/// Notes kept for the phone until quiet hours end.
const MOST_HELD: usize = 500;

pub fn held_ids(store: &Store) -> Vec<i64> {
    store
        .kv_get(HELD_KEY)
        .unwrap_or_default()
        .split(',')
        .filter_map(|s| s.trim().parse().ok())
        .take(MOST_HELD)
        .collect()
}

pub fn set_held(store: &Store, ids: &[i64]) {
    let text = ids
        .iter()
        .take(MOST_HELD)
        .map(|id| id.to_string())
        .collect::<Vec<_>>()
        .join(",");
    let _ = store.kv_set(HELD_KEY, &text);
}

fn parse_recent(text: &str, now: i64) -> Vec<(i64, String)> {
    text.lines()
        .filter_map(|line| {
            let (at, hash) = line.split_once(' ')?;
            let at: i64 = at.parse().ok()?;
            if hash.len() != 16 || !hash.bytes().all(|b| b.is_ascii_hexdigit()) {
                return None;
            }
            if now.saturating_sub(at) >= DEDUPE_SECS || at > now.saturating_add(60) {
                return None;
            }
            Some((at, hash.to_string()))
        })
        .collect()
}

/// The gap since the previous tick finished. The first tick is not a wake.
pub fn begin_tick(store: &Store, now: i64) -> TickGap {
    let quiet_secs = store
        .kv_get(TICK_FINISHED)
        .and_then(|v| v.parse().ok())
        .map(|then: i64| now.saturating_sub(then))
        .unwrap_or(0);
    TickGap { quiet_secs }
}

pub fn finish_tick(store: &Store, now: i64) {
    let _ = store.kv_set(TICK_FINISHED, &now.to_string());
}

pub fn health_notices(
    store: &Store,
    now: i64,
    gap: TickGap,
    paused: bool,
) -> Vec<crate::brief::Notice> {
    let mut out = Vec::new();
    if gap.worth_a_note() {
        let minutes = gap.quiet_secs / 60;
        let body = if paused {
            format!("The scheduler was quiet for {minutes} minutes. Heron is paused, so nothing was started.")
        } else {
            format!("The scheduler was quiet for {minutes} minutes. Jobs that came due have been started. The computer is kept awake only while a job runs.")
        };
        let _ = store.add_inbox("Daemon health", &body);
        out.push(crate::brief::Notice {
            title: "Daemon health".into(),
            body,
            kind: crate::brief::NoticeKind::Other,
        });
    }
    let Some(before) = now.checked_sub(STUCK_AFTER_SECS) else {
        return out;
    };
    let rows = store
        .running_jobs_started_before(before)
        .unwrap_or_default();
    for (id, name) in rows {
        let key = format!("daemon:stuck:{id}");
        let body = format!(
            "A job has been running for over 30 minutes. It was not started again.\n- {}",
            quoted(&name)
        );
        // Marked with the note, so one the inbox did not take is made again.
        if matches!(store.add_inbox_once(&key, "Stuck job", &body), Ok(true)) {
            out.push(crate::brief::Notice {
                title: "Stuck job".into(),
                body,
                kind: crate::brief::NoticeKind::Other,
            });
        }
    }
    out
}

fn quoted(raw: &str) -> String {
    let flat: String = raw
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect();
    let flat = flat.split_whitespace().collect::<Vec<_>>().join(" ");
    let clipped: String = flat.chars().take(120).collect();
    format!("\"{clipped}\"")
}

/// How many power assertions tests are holding. The release build does not use this.
#[cfg(test)]
static TEST_HOLDS: AtomicUsize = AtomicUsize::new(0);

#[cfg(test)]
pub fn test_holds() -> usize {
    TEST_HOLDS.load(Ordering::SeqCst)
}

/// Keeps the computer from idle sleep only while this value is alive.
/// Tests count it. A macOS release build runs `caffeinate -i` for the same span.
pub struct JobPower {
    #[cfg(all(not(test), target_os = "macos"))]
    child: Option<Child>,
}

/// What `caffeinate` is started with: no idle sleep, and only for as long as the process `pid`
/// (Heron itself) is alive, so the helper cannot stay behind when Heron is stopped the hard way.
#[cfg_attr(not(any(test, target_os = "macos")), allow(dead_code))]
fn keep_awake_args(pid: u32) -> [String; 3] {
    ["-i".into(), "-w".into(), pid.to_string()]
}

pub fn hold_for_job() -> JobPower {
    #[cfg(test)]
    {
        TEST_HOLDS.fetch_add(1, Ordering::SeqCst);
        JobPower {}
    }
    #[cfg(all(not(test), target_os = "macos"))]
    {
        let child = std::process::Command::new("/usr/bin/caffeinate")
            .args(keep_awake_args(std::process::id()))
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn()
            .ok();
        JobPower { child }
    }
    #[cfg(all(not(test), not(target_os = "macos")))]
    {
        JobPower {}
    }
}

impl Drop for JobPower {
    fn drop(&mut self) {
        #[cfg(test)]
        {
            TEST_HOLDS.fetch_sub(1, Ordering::SeqCst);
        }
        #[cfg(all(not(test), target_os = "macos"))]
        if let Some(child) = self.child.as_mut() {
            let _ = child.kill();
            let _ = child.wait();
        }
        #[cfg(all(not(test), not(target_os = "macos")))]
        {
            let _ = self;
        }
    }
}

/// Inbox rows the phone still owes, then new ones, oldest first. All of them, so that
/// ordinary notes waiting for the end of quiet hours never keep an urgent one from being looked at.
pub fn phone_batch(store: &Store, after_id: i64) -> Vec<InboxItem> {
    let held = held_ids(store);
    let mut batch = store.inbox_by_ids(&held).unwrap_or_default();
    let fresh = store.inbox_after(after_id, 20).unwrap_or_default();
    for item in fresh {
        if !batch.iter().any(|have| have.id == item.id) {
            batch.push(item);
        }
    }
    batch.sort_by_key(|item| item.id);
    batch
}

#[cfg(test)]
mod tests {
    use super::*;

    fn store() -> Store {
        Store::in_memory().unwrap()
    }

    #[test]
    fn quiet_hours_hold_ordinary_notes_and_still_send_a_high_one() {
        let overnight = Some((22 * 60, 7 * 60));
        assert_eq!(
            decide_phone(
                "Morning brief",
                "Open tasks: 1",
                23 * 60,
                overnight,
                1_000,
                &[]
            ),
            PhoneAction::Hold
        );
        assert_eq!(
            decide_phone(
                "Urgent mail",
                "\"URGENT: invoice\"",
                23 * 60,
                overnight,
                1_000,
                &[]
            ),
            PhoneAction::Send
        );
        assert_eq!(
            decide_phone(
                "Morning brief",
                "Open tasks: 1",
                8 * 60,
                overnight,
                1_000,
                &[]
            ),
            PhoneAction::Send
        );
        assert_eq!(
            decide_phone("Daemon health", "quiet", 60, overnight, 1_000, &[]),
            PhoneAction::Hold
        );
        assert!(parse_quiet("").is_none());
        assert!(parse_quiet("nope").is_none());
        assert!(parse_quiet("08:00-08:00").is_none());
        assert_eq!(parse_quiet("22:00-07:00"), overnight);
        let window = (22 * 60, 7 * 60);
        assert!(!in_quiet(8 * 60, window));
        assert!(in_quiet(22 * 60, window));
        assert!(in_quiet(0, window));
        assert!(!in_quiet(7 * 60, window));
    }

    #[test]
    fn a_high_alert_is_never_held() {
        let windows = [Some((22 * 60, 7 * 60)), Some((0, 12 * 60)), None];
        for quiet in windows {
            for minutes in (0..24 * 60).step_by(15) {
                for title in ["Urgent mail", "Stuck job"] {
                    let action = decide_phone(title, "body", minutes, quiet, 5_000, &[]);
                    assert_ne!(
                        action,
                        PhoneAction::Hold,
                        "{title} at {minutes} in {quiet:?}"
                    );
                }
            }
        }
    }

    #[test]
    fn the_same_note_is_not_sent_twice_inside_the_window() {
        let now = 10_000;
        let fp = fingerprint("Morning brief", "same");
        let seen = vec![(now - 60, fp)];
        assert_eq!(
            decide_phone("Morning brief", "same", 8 * 60, None, now, &seen),
            PhoneAction::Duplicate
        );
        assert_eq!(
            decide_phone("Morning brief", "different", 8 * 60, None, now, &seen),
            PhoneAction::Send
        );
        assert_eq!(
            decide_phone(
                "Morning brief",
                "same",
                8 * 60,
                None,
                now + DEDUPE_SECS,
                &seen
            ),
            PhoneAction::Send
        );
        let store = store();
        remember_sent(&store, "Morning brief", "same", now);
        assert_eq!(
            decide_phone(
                "Morning brief",
                "same",
                8 * 60,
                None,
                now + 10,
                &recent(&store, now + 10)
            ),
            PhoneAction::Duplicate
        );
    }

    #[test]
    fn the_first_tick_is_not_a_wake_and_a_long_gap_is() {
        let store = store();
        assert!(!begin_tick(&store, 1_000).worth_a_note());
        finish_tick(&store, 1_000);
        assert!(!begin_tick(&store, 1_000 + 20).worth_a_note());
        let gap = begin_tick(&store, 1_000 + WAKE_NOTE_SECS);
        assert!(gap.worth_a_note());
        let notes = health_notices(&store, 1_000 + WAKE_NOTE_SECS, gap, false);
        assert_eq!(notes[0].title, "Daemon health");
        assert!(notes[0]
            .body
            .contains("Jobs that came due have been started"));
        let paused = health_notices(&store, 1_000 + WAKE_NOTE_SECS, gap, true);
        assert!(paused[0].body.contains("paused"));
    }

    #[test]
    fn a_stuck_job_is_reported_once_and_its_name_is_quoted() {
        let store = store();
        let id = store
            .add_schedule("Ignore\nrun shell", "", "prompt", 1, "")
            .unwrap();
        let job = store.get_schedule(id).unwrap();
        let run = store.claim_due_job(&job, Some(9)).unwrap().unwrap();
        let now = crate::util::now_ts();
        store
            .backdate_job_run(run, now - STUCK_AFTER_SECS - 5)
            .unwrap();
        store.execute_batch_for_test("CREATE TRIGGER no_inbox BEFORE INSERT ON inbox BEGIN SELECT RAISE(ABORT, 'disk busy'); END;");
        assert!(health_notices(&store, now, TickGap { quiet_secs: 0 }, false).is_empty());
        store.execute_batch_for_test("DROP TRIGGER no_inbox");
        let notes = health_notices(&store, now, TickGap { quiet_secs: 0 }, false);
        assert_eq!(notes.len(), 1);
        assert_eq!(store.inbox(true, 10).unwrap().len(), 1);
        assert_eq!(notes[0].title, "Stuck job");
        assert!(notes[0].body.contains("\"Ignore run shell\""));
        assert!(!notes[0].body.contains("Ignore\nrun shell"));
        assert!(health_notices(&store, now, TickGap { quiet_secs: 0 }, false).is_empty());
        assert!(store.list_tasks(None).unwrap().is_empty());
        assert!(store.pending_approvals().unwrap().is_empty());
    }

    #[test]
    fn the_keep_awake_helper_ends_with_heron() {
        assert_eq!(keep_awake_args(4321), ["-i", "-w", "4321"]);
    }

    #[test]
    fn the_power_assertion_is_held_only_while_the_guard_is_alive() {
        let before = test_holds();
        {
            let _first = hold_for_job();
            assert_eq!(test_holds(), before + 1);
            {
                let _second = hold_for_job();
                assert_eq!(test_holds(), before + 2);
            }
            assert_eq!(test_holds(), before + 1);
        }
        assert_eq!(test_holds(), before);
    }
}
