//! Who is at the desk. The Mac app posts what its camera sees to `POST /api/presence` on each
//! change and every 5 seconds; the core keeps the last report in memory only, stamped with its own
//! receive time. Nothing here reaches `heron.db`, kv, a log or the audit trail. A report older than
//! [`STALE_MS`] counts as nobody there, so a hung app cannot leave "owner alone" standing (T11).
//!
//! The core, not the app, decides who is present: the app sends a face count and, once identity
//! exists, a score, and the core applies the enrollment's threshold, as it does for utterances.

use super::verdict::Enrollment;
use serde::Deserialize;
use serde_json::Value;
use std::sync::Mutex;

/// A report older than this, by the core's receive time, counts as nobody at the desk.
pub const STALE_MS: i64 = 12_000;

/// Who the camera last saw at the desk, as the core decided it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Presence {
    pub faces: u8,
    /// One of the faces is the enrolled owner's.
    pub owner: bool,
    /// When the core received the report, on the host clock ([`super::clock`]).
    pub received_ms: i64,
}

impl Presence {
    /// Nobody at the desk.
    pub fn absent() -> Presence {
        Presence::default()
    }

    /// At least one face in frame.
    pub fn present(&self) -> bool {
        self.faces > 0
    }

    /// The owner, and no other face.
    pub fn owner_alone(&self) -> bool {
        self.owner && self.faces == 1
    }

    /// What a report means. The owner is present only when the report's face score reaches the
    /// enrollment's face threshold under the same enrollment version; with no enrollment, never.
    pub fn decide(report: &Report, enrollment: Option<&Enrollment>, received_ms: i64) -> Presence {
        let owner = report.faces > 0
            && match (enrollment, report.face_score, report.enrollment_version.as_deref()) {
                (Some(e), Some(score), Some(version)) => !e.stale && version == e.version && score >= e.face_threshold,
                _ => false,
            };
        Presence { faces: report.faces, owner, received_ms }
    }

    /// The SSE event for this state: `{type: "presence", faces, owner}`. No score, no time.
    pub fn event(&self) -> Value {
        serde_json::json!({"type": "presence", "faces": self.faces, "owner": self.owner})
    }
}

/// One `POST /api/presence` body.
#[derive(Debug, Clone, PartialEq)]
pub struct Report {
    pub faces: u8,
    pub face_score: Option<f32>,
    pub enrollment_version: Option<String>,
}

/// Read and check a `POST /api/presence` body. The error is the message for a 400.
pub fn parse(body: &Value) -> std::result::Result<Report, String> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Wire {
        faces: u8,
        #[serde(default)]
        face_score: Option<f32>,
        #[serde(default)]
        enrollment_version: Option<String>,
    }
    // An array would otherwise be read field by field.
    if !body.is_object() {
        return Err("malformed presence: expected an object".into());
    }
    let wire: Wire = serde_json::from_value(body.clone()).map_err(|e| format!("malformed presence: {e}"))?;
    if wire.face_score.is_some_and(|s| !s.is_finite()) {
        return Err("malformed presence: face_score is not a number".into());
    }
    Ok(Report { faces: wire.faces, face_score: wire.face_score, enrollment_version: wire.enrollment_version.filter(|v| !v.trim().is_empty()) })
}

/// The last report, in memory only, and what was last published about it.
#[derive(Debug, Default)]
pub struct PresenceState {
    inner: Mutex<Inner>,
}

#[derive(Debug, Default)]
struct Inner {
    last: Option<Presence>,
    /// `(faces, owner)` as last published; `None` before anything was.
    published: Option<(u8, bool)>,
}

/// What one report changed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Change {
    /// Who was there just before, staleness applied.
    pub before: Presence,
    pub after: Presence,
}

impl Change {
    /// Nobody was there, and now someone is.
    pub fn arrived(&self) -> bool {
        !self.before.present() && self.after.present()
    }
}

fn current_of(last: Option<Presence>, now_ms: i64) -> Presence {
    match last {
        Some(p) if now_ms.saturating_sub(p.received_ms) <= STALE_MS => p,
        _ => Presence::absent(),
    }
}

impl PresenceState {
    /// Keep `presence`, received at `now_ms`.
    pub fn record(&self, presence: Presence, now_ms: i64) -> Change {
        let mut inner = self.inner.lock().unwrap_or_else(|p| p.into_inner());
        let before = current_of(inner.last, now_ms);
        inner.last = Some(presence);
        Change { before, after: presence }
    }

    /// Who is at the desk at `now_ms`: the last report, or nobody once it is older than [`STALE_MS`].
    pub fn current(&self, now_ms: i64) -> Presence {
        current_of(self.inner.lock().unwrap_or_else(|p| p.into_inner()).last, now_ms)
    }

    /// The state to publish at `now_ms`, when it differs from what was last published (a stale
    /// report publishes "nobody" once). Marks it published.
    pub fn to_publish(&self, now_ms: i64) -> Option<Presence> {
        let mut inner = self.inner.lock().unwrap_or_else(|p| p.into_inner());
        let now = current_of(inner.last, now_ms);
        let shown = (now.faces, now.owner);
        let first_absent = inner.published.is_none() && !now.present();
        if inner.published == Some(shown) || first_absent {
            return None;
        }
        inner.published = Some(shown);
        Some(now)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn seen(faces: u8, at: i64) -> Presence {
        Presence { faces, owner: false, received_ms: at }
    }

    #[test]
    fn stale_presence_is_absent() {
        let state = PresenceState::default();
        assert_eq!(state.current(1_000), Presence::absent(), "nothing reported is nobody");
        state.record(seen(1, 1_000), 1_000);
        assert!(state.current(1_000).present());
        assert!(state.current(1_000 + STALE_MS).present(), "twelve seconds old still counts");
        assert_eq!(state.current(1_000 + STALE_MS + 1), Presence::absent(), "older is nobody");
        assert_eq!(STALE_MS, 12_000);
        // An owner left standing by a hung app is not "alone" once stale.
        let owner = Presence { faces: 1, owner: true, received_ms: 5_000 };
        state.record(owner, 5_000);
        assert!(state.current(5_000).owner_alone());
        assert!(!state.current(5_000 + STALE_MS + 1).owner_alone());
        // A new report after a stale one is an arrival.
        let change = state.record(seen(1, 30_000), 30_000);
        assert!(change.arrived(), "{change:?}");
        // The publisher notices staleness without a new report, once.
        let publish = PresenceState::default();
        assert_eq!(publish.to_publish(0), None, "nothing to say before anyone was seen");
        publish.record(seen(2, 0), 0);
        assert_eq!(publish.to_publish(0).map(|p| p.faces), Some(2));
        assert_eq!(publish.to_publish(STALE_MS), None, "unchanged");
        assert_eq!(publish.to_publish(STALE_MS + 1).map(|p| p.faces), Some(0), "gone stale: nobody");
        assert_eq!(publish.to_publish(STALE_MS + 2), None, "said once");
    }

    #[test]
    fn presence_arrival_and_owner_are_decided_by_the_core() {
        let state = PresenceState::default();
        let first = state.record(seen(1, 10), 10);
        assert!(first.arrived());
        assert!(!state.record(seen(2, 20), 20).arrived(), "a second face is not an arrival");
        assert!(!state.record(seen(0, 30), 30).arrived());
        assert!(state.record(seen(1, 40), 40).arrived());
        let report = Report { faces: 1, face_score: Some(0.9), enrollment_version: Some("v1".into()) };
        let enrollment = Enrollment { version: "v1".into(), face_threshold: 0.8, voice_threshold: 0.7, stale: false };
        assert!(!Presence::decide(&report, None, 0).owner, "no enrollment, no owner");
        assert!(Presence::decide(&report, Some(&enrollment), 0).owner_alone());
        let low = Report { face_score: Some(0.79), ..report.clone() };
        assert!(!Presence::decide(&low, Some(&enrollment), 0).owner);
        let at = Report { face_score: Some(0.8), ..report.clone() };
        assert!(Presence::decide(&at, Some(&enrollment), 0).owner);
        let stale = Report { enrollment_version: Some("v0".into()), ..report.clone() };
        assert!(!Presence::decide(&stale, Some(&enrollment), 0).owner);
        let two = Report { faces: 2, ..report.clone() };
        let shared = Presence::decide(&two, Some(&enrollment), 0);
        assert!(shared.owner && !shared.owner_alone(), "the owner with a visitor is not alone");
        let nobody = Report { faces: 0, ..report };
        assert!(!Presence::decide(&nobody, Some(&enrollment), 0).owner);
        assert_eq!(seen(2, 9).event(), json!({"type": "presence", "faces": 2, "owner": false}));
    }

    #[test]
    fn a_presence_report_is_checked() {
        assert_eq!(parse(&json!({"faces": 1, "face_score": null, "enrollment_version": null})).unwrap(), Report { faces: 1, face_score: None, enrollment_version: None });
        assert_eq!(parse(&json!({"faces": 0})).unwrap().faces, 0);
        assert_eq!(parse(&json!({"faces": 1, "face_score": 0.5, "enrollment_version": " "})).unwrap().enrollment_version, None);
        for (bad, why) in [
            (json!({}), "no faces"),
            (json!({"faces": -1}), "negative"),
            (json!({"faces": 256}), "too many"),
            (json!({"faces": "1"}), "a string"),
            (json!({"faces": 1, "face_score": 1e300}), "not a finite score"),
            (json!({"faces": 1, "frame": "…"}), "unknown field"),
            (json!([1]), "not an object"),
        ] {
            assert!(parse(&bad).is_err(), "{why}");
        }
    }
}
