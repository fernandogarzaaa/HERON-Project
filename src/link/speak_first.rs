//! Speaking first: the gate every spoken alert passes before Heron says anything nobody asked for.
//! It is a pure function of the alert, what the gate remembers, who is at the desk and the clock.
//! An alert it holds back is not lost: each trigger already posted its usual notification, and that
//! stands. Muting and pausing only ever make Heron quieter.

use super::presence::Presence;
use crate::store::Store;
use serde_json::Value;

/// The same alert is not spoken twice inside this window.
pub const DEDUPE_MS: i64 = 30 * 60 * 1_000;
/// At most [`PER_HOUR`] spoken alerts in any window this long.
pub const HOUR_MS: i64 = 60 * 60 * 1_000;
pub const PER_HOUR: usize = 3;
/// "Not now" mutes spoken alerts for this long.
pub const NOT_NOW_MINUTES: i64 = 60;
/// The longest mute `POST /api/link/mute` takes: one day.
pub const MAX_MUTE_MINUTES: i64 = 24 * 60;
/// Where the mute lives: wall-clock milliseconds, so it survives a restart and the app can show it.
pub const MUTE_KEY: &str = "link:mute_until";

/// What a spoken alert is about.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Brief,
    Meeting,
    Urgent,
}

impl Kind {
    pub fn as_str(self) -> &'static str {
        match self {
            Kind::Brief => "brief",
            Kind::Meeting => "meeting",
            Kind::Urgent => "urgent",
        }
    }
}

/// One thing Heron could say first.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Alert {
    pub kind: Kind,
    /// Brief `brief:<day>`, meeting `meeting:<event>:<start>`, urgent `urgent:<mail fingerprint>`.
    pub key: String,
    /// The content-free line, safe to say to a room ("You have an urgent email.").
    pub line: String,
    /// What names the meeting or sender: said only to the owner alone.
    pub details: String,
}

impl Alert {
    /// What is said: the line, plus the details when they are allowed.
    pub fn text(&self, details: bool) -> String {
        if details && !self.details.is_empty() {
            format!("{} {}", self.line, self.details)
        } else {
            self.line.clone()
        }
    }

    /// The SSE event that makes the Mac app say it: `{type: "speak", kind, key, text, line}`.
    /// `line` never holds the details, so it can be shown where others may look.
    pub fn event(&self, details: bool) -> Value {
        serde_json::json!({"type": "speak", "kind": self.kind.as_str(), "key": self.key, "text": self.text(details), "line": self.line})
    }
}

/// What the gate decided.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Delivery {
    Speak { details: bool },
    Silent,
}

/// What the gate remembers.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct GateState {
    /// Alerts spoken, `(wall-clock ms, key)`, oldest first.
    pub spoken: Vec<(i64, String)>,
    /// "Not now": no spoken alert before this, wall-clock ms.
    pub muted_until_ms: Option<i64>,
    /// Agent Link is paused, or Heron is.
    pub paused: bool,
}

impl GateState {
    /// Remember that `key` was spoken at `now_ms`, forgetting what no rule looks at any more.
    pub fn note_spoken(&mut self, key: &str, now_ms: i64) {
        self.spoken.retain(|(at, _)| now_ms.saturating_sub(*at) < DEDUPE_MS.max(HOUR_MS));
        self.spoken.push((now_ms, key.to_string()));
    }
}

/// Whether to say `alert` now. Silent when Agent Link or Heron is paused, nobody is at the desk, it
/// is quiet hours (`quiet`, read at `minutes` past local midnight), "not now" is in force, the same
/// alert was spoken in the last 30 minutes, or 3 alerts were spoken in the last hour. Otherwise
/// spoken, with its details only when the owner is alone at the desk.
pub fn decide(alert: &Alert, state: &GateState, presence: &Presence, quiet: Option<(u16, u16)>, minutes: u16, now_ms: i64) -> Delivery {
    let within = |at: i64, window: i64| at <= now_ms && now_ms - at < window;
    let silent = state.paused
        || !presence.present()
        || quiet.is_some_and(|window| crate::alerts::in_quiet(minutes, window))
        || state.muted_until_ms.is_some_and(|until| now_ms < until)
        || state.spoken.iter().any(|(at, key)| *key == alert.key && within(*at, DEDUPE_MS))
        || state.spoken.iter().filter(|(at, _)| within(*at, HOUR_MS)).count() >= PER_HOUR;
    if silent {
        Delivery::Silent
    } else {
        Delivery::Speak { details: presence.owner_alone() }
    }
}

/// The current wall clock in milliseconds.
pub fn wall_ms() -> i64 {
    chrono::Utc::now().timestamp_millis()
}

fn spoken_marker(key: &str) -> String {
    format!("link:spoken:{}", crate::alerts::fingerprint("speak", key))
}

/// Whether the alert `key` was ever spoken. Kept in kv, so a restart does not say it again.
pub fn was_spoken(store: &Store, key: &str) -> bool {
    store.kv_get(&spoken_marker(key)).is_some()
}

/// Remember for good that the alert `key` was spoken.
pub fn mark_spoken(store: &Store, key: &str) {
    let _ = store.kv_set(&spoken_marker(key), "1");
}

/// The stored mute, if one is still in force at `now_ms`.
pub fn muted_until(store: &Store, now_ms: i64) -> Option<i64> {
    store.kv_get(MUTE_KEY).and_then(|v| v.parse::<i64>().ok()).filter(|until| *until > now_ms)
}

/// Mute spoken alerts for `minutes` from `now_ms`; 0 clears the mute. The end, or `None` when cleared.
pub fn set_mute(store: &Store, minutes: i64, now_ms: i64) -> anyhow::Result<Option<i64>> {
    if minutes <= 0 {
        store.kv_set(MUTE_KEY, "0")?;
        return Ok(None);
    }
    let until = now_ms.saturating_add(minutes.saturating_mul(60_000));
    store.kv_set(MUTE_KEY, &until.to_string())?;
    Ok(Some(until))
}

/// "Not now" heard by the microphone: mute for `minutes` from `now_ms`, unless a longer mute is
/// already in force, which stays. Spoken input only makes Heron quieter, so an unverified voice
/// cannot shorten a mute the owner set. The end now in force.
pub fn extend_mute(store: &Store, minutes: i64, now_ms: i64) -> anyhow::Result<i64> {
    let until = now_ms.saturating_add(minutes.max(0).saturating_mul(60_000)).max(muted_until(store, now_ms).unwrap_or(i64::MIN));
    store.kv_set(MUTE_KEY, &until.to_string())?;
    Ok(until)
}

/// Read a `POST /api/link/mute` body: `{"minutes": 0..=1440}`. The error is the message for a 400.
pub fn parse_mute(body: &Value) -> std::result::Result<i64, String> {
    let minutes = body.get("minutes").and_then(Value::as_i64).ok_or("minutes is required: a whole number from 0 to 1440")?;
    if !(0..=MAX_MUTE_MINUTES).contains(&minutes) {
        return Err(format!("minutes must be from 0 to {MAX_MUTE_MINUTES}"));
    }
    Ok(minutes)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const NOW: i64 = 1_800_000_000_000;
    const NOON: u16 = 12 * 60;

    fn alert(key: &str) -> Alert {
        Alert { kind: Kind::Meeting, key: key.into(), line: "Your meeting starts in 5 minutes.".into(), details: "It is \"Design review\".".into() }
    }

    fn someone() -> Presence {
        Presence { faces: 1, owner: false, received_ms: 0 }
    }

    fn open() -> GateState {
        GateState::default()
    }

    #[test]
    fn speak_first_cap_and_quiet_hours() {
        let speak = Delivery::Speak { details: false };
        assert_eq!(decide(&alert("a"), &open(), &someone(), None, NOON, NOW), speak);
        // Quiet hours, across midnight, read from the owner's own setting.
        let night = crate::alerts::parse_quiet("22:00-07:00");
        assert_eq!(decide(&alert("a"), &open(), &someone(), night, 23 * 60, NOW), Delivery::Silent);
        assert_eq!(decide(&alert("a"), &open(), &someone(), night, 6 * 60 + 59, NOW), Delivery::Silent);
        assert_eq!(decide(&alert("a"), &open(), &someone(), night, 7 * 60, NOW), speak, "the window ends at 07:00");
        assert_eq!(decide(&alert("a"), &open(), &someone(), night, NOON, NOW), speak);
        // Three in the last hour is the cap, whatever they were about.
        let mut state = open();
        for (i, key) in ["x", "y"].iter().enumerate() {
            state.note_spoken(key, NOW - 50 * 60_000 + i as i64);
        }
        assert_eq!(decide(&alert("a"), &state, &someone(), None, NOON, NOW), speak, "two is under the cap");
        state.note_spoken("z", NOW - 1);
        assert_eq!(decide(&alert("a"), &state, &someone(), None, NOON, NOW), Delivery::Silent, "three in the hour");
        // The oldest leaves the hour: room again.
        let later = NOW - 50 * 60_000 + HOUR_MS;
        assert_eq!(decide(&alert("a"), &state, &someone(), None, NOON, later), speak);
        assert_eq!(decide(&alert("a"), &state, &someone(), None, NOON, later - 1), Delivery::Silent);
        assert_eq!((PER_HOUR, HOUR_MS), (3, 3_600_000));
        // A spoken time in the future (a clock set back) still counts as recent, not as room to speak.
        let mut ahead = open();
        for key in ["p", "q", "r"] {
            ahead.spoken.push((NOW + 5_000, key.into()));
        }
        assert_eq!(decide(&alert("a"), &ahead, &someone(), None, NOON, NOW), speak, "times ahead of now are not counted");
        // Nobody at the desk, and pause, are silent too.
        assert_eq!(decide(&alert("a"), &open(), &Presence::absent(), None, NOON, NOW), Delivery::Silent);
        assert_eq!(decide(&alert("a"), &GateState { paused: true, ..open() }, &someone(), None, NOON, NOW), Delivery::Silent);
    }

    #[test]
    fn dedupe_drops_repeat_alert() {
        let mut state = open();
        state.note_spoken("meeting:standup@1", NOW - 10 * 60_000);
        assert_eq!(decide(&alert("meeting:standup@1"), &state, &someone(), None, NOON, NOW), Delivery::Silent);
        assert_eq!(decide(&alert("meeting:review@2"), &state, &someone(), None, NOON, NOW), Delivery::Speak { details: false }, "another alert is not a repeat");
        let after = NOW - 10 * 60_000 + DEDUPE_MS;
        assert_eq!(decide(&alert("meeting:standup@1"), &state, &someone(), None, NOON, after), Delivery::Speak { details: false }, "thirty minutes later it may be said again");
        assert_eq!(decide(&alert("meeting:standup@1"), &state, &someone(), None, NOON, after - 1), Delivery::Silent);
        // Remembering prunes only what no rule looks at.
        state.note_spoken("b", NOW + HOUR_MS);
        assert_eq!(state.spoken.len(), 1, "an hour on, the first is forgotten: {:?}", state.spoken);
    }

    #[test]
    fn details_withheld_unless_owner_alone() {
        let a = alert("a");
        let alone = Presence { faces: 1, owner: true, received_ms: 0 };
        let with_visitor = Presence { faces: 2, owner: true, received_ms: 0 };
        let stranger = Presence { faces: 1, owner: false, received_ms: 0 };
        assert_eq!(decide(&a, &open(), &alone, None, NOON, NOW), Delivery::Speak { details: true });
        assert_eq!(decide(&a, &open(), &with_visitor, None, NOON, NOW), Delivery::Speak { details: false });
        assert_eq!(decide(&a, &open(), &stranger, None, NOON, NOW), Delivery::Speak { details: false });
        assert_eq!(a.text(true), "Your meeting starts in 5 minutes. It is \"Design review\".");
        assert_eq!(a.text(false), "Your meeting starts in 5 minutes.");
        assert!(!a.text(false).contains("Design"));
        let bare = Alert { details: String::new(), ..a.clone() };
        assert_eq!(bare.text(true), bare.line);
        assert_eq!(a.event(false), json!({"type": "speak", "kind": "meeting", "key": "a", "text": "Your meeting starts in 5 minutes.", "line": "Your meeting starts in 5 minutes."}));
        assert_eq!(a.event(true)["line"], a.line, "what may be shown names nothing");
        assert_eq!((Kind::Brief.as_str(), Kind::Urgent.as_str()), ("brief", "urgent"));
    }

    #[test]
    fn mute_is_stored_on_the_wall_clock_and_checked() {
        let store = Store::in_memory().unwrap();
        assert_eq!(muted_until(&store, NOW), None);
        assert_eq!(set_mute(&store, 60, NOW).unwrap(), Some(NOW + 3_600_000));
        assert_eq!(muted_until(&store, NOW + 3_599_999), Some(NOW + 3_600_000));
        assert_eq!(muted_until(&store, NOW + 3_600_000), None, "over at the minute it ends");
        assert_eq!(set_mute(&store, 0, NOW).unwrap(), None);
        assert_eq!(muted_until(&store, NOW), None);
        assert_eq!(parse_mute(&json!({"minutes": 60})), Ok(60));
        assert_eq!(parse_mute(&json!({"minutes": 0})), Ok(0));
        assert_eq!(parse_mute(&json!({"minutes": 1440})), Ok(1440));
        for bad in [json!({"minutes": 1441}), json!({"minutes": -1}), json!({"minutes": "60"}), json!({"minutes": 1.5}), json!({})] {
            assert!(parse_mute(&bad).is_err(), "{bad}");
        }
        // A spoken "not now" never shortens a mute; it does lengthen a shorter one.
        set_mute(&store, 120, NOW).unwrap();
        assert_eq!(extend_mute(&store, 60, NOW).unwrap(), NOW + 7_200_000);
        assert_eq!(muted_until(&store, NOW), Some(NOW + 7_200_000));
        set_mute(&store, 10, NOW).unwrap();
        assert_eq!(extend_mute(&store, 60, NOW).unwrap(), NOW + 3_600_000);
        let muted = GateState { muted_until_ms: Some(NOW + 1), ..open() };
        assert_eq!(decide(&alert("a"), &muted, &someone(), None, NOON, NOW), Delivery::Silent);
        assert_eq!(decide(&alert("a"), &muted, &someone(), None, NOON, NOW + 1), Delivery::Speak { details: false });
    }
}
