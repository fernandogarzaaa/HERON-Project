//! After a turn: catch work that was not checked, or that got worse, before it is called done.
//!
//! The owner's [`crate::done_check`] still runs inside the turn. This module reads the receipt
//! afterwards, applies a few cheap invariants, and writes a structured failure for
//! [`crate::evolution`] when something is unverified or has regressed. It never calls a model.

use crate::done_check::{self, Outcome};
use crate::evolution::{self, SignalKind};
use crate::store::Store;
use serde::{Deserialize, Serialize};

/// What the post-turn check found.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Verdict {
    pub ok: bool,
    pub kind: String,
    pub summary: String,
}

impl Verdict {
    fn pass() -> Self {
        Verdict { ok: true, kind: "ok".into(), summary: String::new() }
    }

    fn fail(kind: &str, summary: impl Into<String>) -> Self {
        Verdict { ok: false, kind: kind.into(), summary: summary.into() }
    }
}

fn last_pass_key(session_id: &str) -> String {
    format!("verify_pass:{session_id}")
}

/// Verify against this turn's last attempt. The saved receipt may belong to another turn
/// that ran in the same second. A changed command also needs a new check.
pub fn after_turn(store: &Store, session_id: &str, reply: &str, work: bool, tainted: bool, last_check: Option<&done_check::Receipt>) -> Verdict {
    if reply.trim().is_empty() {
        return Verdict::fail("empty_reply", "The turn ended with no reply.");
    }

    let chosen = done_check::chosen(store, session_id);
    let receipt = last_check.filter(|r| chosen.as_ref().is_some_and(|check| check.command == r.command));

    if work {
        if let Some(check) = &chosen {
            match receipt {
                None => return Verdict::fail("unverified", format!("Work changed, but `{}` was not run.", check.command)),
                Some(r) if r.outcome == Outcome::Failed => {
                    let previous = store.kv_get(&last_pass_key(session_id));
                    if previous.as_deref() == Some(r.command.as_str()) {
                        return Verdict::fail("regressed", format!("`{}` passed earlier and fails now.", r.command));
                    }
                    return Verdict::fail("check_failed", format!("`{}` failed, so the work is not done.", r.command));
                }
                Some(r) if r.outcome == Outcome::NotRun => {
                    return Verdict::fail("unverified", format!("`{}` was not run, so nobody knows yet whether this works.", r.command));
                }
                Some(r) if r.outcome == Outcome::Passed => {
                    let _ = store.kv_set(&last_pass_key(session_id), &r.command);
                }
                Some(_) => {}
            }
        }
    }

    if let Some(r) = receipt {
        if r.outcome == Outcome::Passed && !reply.contains("Checked:") && work {
            return Verdict::fail("unverified", "The check passed, but the reply does not say so.");
        }
        if r.outcome == Outcome::Failed && !reply.contains("Not done yet") {
            return Verdict::fail("check_failed", format!("`{}` failed, and the reply still reads as finished.", r.command));
        }
    }

    let _ = tainted; // kept so a caller can pass the conversation's taint; drafting is decided in `report`.
    Verdict::pass()
}

/// Record a failed verdict for the evolution loop. Tainted turns are remembered and never drafted.
pub fn report(store: &Store, cfg: &crate::config::Config, session_id: &str, verdict: &Verdict, tainted: bool) {
    if verdict.ok {
        return;
    }
    let kind = match verdict.kind.as_str() {
        "regressed" => SignalKind::Error,
        "check_failed" | "unverified" | "empty_reply" => SignalKind::Limitation,
        _ => SignalKind::Error,
    };
    evolution::signals::sense(store, cfg, kind, "verify", &format!("{session_id}: {}", verdict.summary), tainted);
    let _ = store.kv_set(&format!("verify:{session_id}"), &serde_json::to_string(verdict).unwrap_or_default());
}

/// The line added to a reply that must not be called done.
pub fn notice(verdict: &Verdict) -> Option<String> {
    if verdict.ok {
        return None;
    }
    // The saved reply may go to another model on the next turn. Keep local commands out of it.
    let reason = match verdict.kind.as_str() {
        "empty_reply" => "The turn ended with no reply.",
        "check_failed" | "regressed" => "The required check failed. Review the result before continuing.",
        _ => "The required check did not establish that the work is complete.",
    };
    Some(format!("Not verified. {reason}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::done_check::{Check, Receipt};

    fn store() -> Store {
        Store::in_memory().unwrap()
    }

    #[test]
    fn an_ordinary_answer_passes() {
        let store = store();
        let v = after_turn(&store, "s", "Four.", false, false, None);
        assert!(v.ok);
    }

    #[test]
    fn an_empty_reply_fails() {
        let store = store();
        let v = after_turn(&store, "s", "  ", false, false, None);
        assert_eq!(v.kind, "empty_reply");
        assert!(!v.ok);
    }

    #[test]
    fn work_with_a_check_that_never_ran_is_unverified() {
        let store = store();
        done_check::set_session(&store, "s", Some(&Check::new("npm test", None).unwrap())).unwrap();
        let v = after_turn(&store, "s", "Done.", true, false, None);
        assert_eq!(v.kind, "unverified");
    }

    #[test]
    fn a_failed_check_is_not_done() {
        let store = store();
        done_check::set_session(&store, "s", Some(&Check::new("npm test", None).unwrap())).unwrap();
        let receipt = Receipt { outcome: Outcome::Failed, command: "npm test".into(), tries: 1, at: 1 };
        let v = after_turn(&store, "s", "Done.\n\nNot done yet: `npm test` failed.", true, false, Some(&receipt));
        assert_eq!(v.kind, "check_failed");
    }

    #[test]
    fn a_check_that_used_to_pass_and_now_fails_is_a_regression() {
        let store = store();
        done_check::set_session(&store, "s", Some(&Check::new("npm test", None).unwrap())).unwrap();
        store.kv_set("verify_pass:s", "npm test").unwrap();
        let receipt = Receipt { outcome: Outcome::Failed, command: "npm test".into(), tries: 1, at: 2 };
        let v = after_turn(&store, "s", "Not done yet: `npm test` failed.", true, false, Some(&receipt));
        assert_eq!(v.kind, "regressed");
    }

    #[test]
    fn a_passed_check_is_remembered() {
        let store = store();
        done_check::set_session(&store, "s", Some(&Check::new("npm test", None).unwrap())).unwrap();
        let receipt = Receipt { outcome: Outcome::Passed, command: "npm test".into(), tries: 1, at: 1 };
        let v = after_turn(&store, "s", "Now it is.\n\nChecked: `npm test` passed.", true, false, Some(&receipt));
        assert!(v.ok, "{v:?}");
        assert_eq!(store.kv_get("verify_pass:s").as_deref(), Some("npm test"));
    }

    #[test]
    fn a_stale_passed_receipt_does_not_pass_this_turn() {
        let store = store();
        done_check::set_session(&store, "s", Some(&Check::new("npm test", None).unwrap())).unwrap();
        let prior = Receipt { outcome: Outcome::Passed, command: "npm test".into(), tries: 1, at: 10 };
        done_check::note(&store, "s", &prior);
        let v = after_turn(&store, "s", "Checked: `npm test` passed.", true, false, None);
        assert_eq!(v.kind, "unverified");
        assert!(store.kv_get("verify_pass:s").is_none());
        assert_eq!(done_check::last(&store, "s"), Some(prior));
    }

    #[test]
    fn a_stale_failed_receipt_does_not_fail_an_unrelated_turn() {
        let store = store();
        done_check::set_session(&store, "s", Some(&Check::new("npm test", None).unwrap())).unwrap();
        let prior = Receipt { outcome: Outcome::Failed, command: "npm test".into(), tries: 1, at: 10 };
        done_check::note(&store, "s", &prior);
        let v = after_turn(&store, "s", "Four.", false, false, None);
        assert!(v.ok, "{v:?}");
        let other = after_turn(&store, "s", "Done.", true, false, None);
        assert_eq!(other.kind, "unverified");
        assert_eq!(done_check::last(&store, "s"), Some(prior));
    }

    #[test]
    fn a_receipt_for_another_command_is_ignored() {
        let store = store();
        done_check::set_session(&store, "s", Some(&Check::new("npm test", None).unwrap())).unwrap();
        let receipt = Receipt { outcome: Outcome::Passed, command: "make check".into(), tries: 1, at: 20 };
        let v = after_turn(&store, "s", "Checked: `make check` passed.", true, false, Some(&receipt));
        assert_eq!(v.kind, "unverified");
    }

    #[test]
    fn a_failed_verdict_is_sensed_and_taint_is_kept() {
        let store = store();
        let cfg = crate::config::Config::default();
        let v = Verdict::fail("unverified", "the check was not run");
        report(&store, &cfg, "s", &v, true);
        let signals = crate::evolution::signals::list(&store).unwrap();
        assert_eq!(signals.len(), 1);
        assert!(signals[0].origin_tainted);
        assert!(store.kv_get("verify:s").unwrap().contains("unverified"));
    }
}
