//! Trying a piece of work again from the start, until the owner's check passes.
//!
//! A model that went down a wrong road often stays on it. So when a piece ends and the owner's check
//! ([`crate::done_check`]) failed, the same words go to a new conversation with a fresh copy of the
//! project, which knows nothing of the failed one. Tries come one after another, because most work needs
//! one and each is paid for.
//!
//! Only a check that ran and failed leads to another try. Work that was stopped, broke off, changed
//! nothing or waits for a yes says nothing about the work, and the same would happen again. The owner's
//! yes to `work_split` covers the number of tries, and no more are ever made.

use super::{change, of, take_back, Piece, Stage, KEY};
use crate::done_check::{self, Check, Outcome};
use crate::egress::gate::share_secret_mark;
use crate::project_copy as pc;
use crate::store::Store;
use anyhow::{anyhow, bail, Result};
use serde::{Deserialize, Serialize};

pub(super) const MOST: u32 = 4;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Tries {
    /// How many the owner allowed.
    pub most: u32,
    /// The words each of them starts with.
    pub brief: String,
    /// The ones that failed the check.
    #[serde(default)]
    pub failed: Vec<Failed>,
    /// This one failed too, and the next is to be made.
    #[serde(default)]
    pub again: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Failed {
    pub session_id: String,
    /// What its copy held when it ended. Empty: not known, so the copy is never thrown away.
    #[serde(default)]
    pub tree: String,
}

/// How many tries a piece is to have. None: one, as ever.
pub(super) fn asked(piece: &serde_json::Value) -> Result<Option<u32>> {
    match piece.get("tries").filter(|v| !v.is_null()).map(|v| v.as_u64()) {
        None | Some(Some(1)) => Ok(None),
        Some(Some(n)) if (2..=u64::from(MOST)).contains(&n) => Ok(Some(n as u32)),
        _ => bail!("tries must be a whole number from 1 to {MOST}"),
    }
}

/// The check that decides. Only the owner can have set it, so the model can't pick an easy one.
pub(super) fn check_for(store: &Store, parent: &str) -> Result<Check> {
    done_check::chosen(store, parent).ok_or_else(|| anyhow!("several tries need a check that says when the work is done, and this conversation has none. Only the user can set it, with \"Done when this command passes\" in this conversation. Ask them to, or leave out tries"))
}

/// For the card, below the pieces.
pub(super) fn card_note(store: &Store, parent: &str, most: u32) -> String {
    match check_for(store, parent) {
        Ok(check) => format!("\n\nA piece with tries starts again in a fresh copy when `{}` fails, up to {most} times in all. Each try uses your model account. Once one passes, the copies of the ones that failed are thrown away.", check.command),
        Err(_) => "\n\nNo check is set for this conversation, so a piece with tries will not start.".into(),
    }
}

/// The reply of `p` ended well. True when its check failed and another try is allowed.
pub(crate) fn wants_another(store: &Store, p: &Piece) -> bool {
    let left = p.tries.as_ref().is_some_and(|t| (t.failed.len() as u32) + 1 < t.most);
    // After a correction the owner approved, the piece goes on in its own copy.
    left && p.rounds == 1 && done_check::last(store, &p.session_id).is_some_and(|r| r.outcome == Outcome::Failed)
}

/// Put a fresh try in the place of one that failed. The failed one stays as an ordinary conversation.
pub(crate) fn start_over(store: &Store, cfg: &crate::config::Config, old: &str) -> Result<()> {
    let Some(piece) = of(store, old)? else { return Ok(()) };
    let Some(mut tries) = piece.tries.clone().filter(|t| t.again && piece.stage == Stage::Waiting) else { return Ok(()) };
    let copy = pc::of(store, old)?.ok_or_else(|| anyhow!("its copy of the project is gone"))?;
    let check = done_check::of_session(store, old).ok_or_else(|| anyhow!("its check was taken away"))?;
    let tree = if copy.state == pc::State::Open { pc::changes(store, old).map(|c| c.tree).unwrap_or_default() } else { String::new() };
    tries.failed.push(Failed { session_id: old.into(), tree });
    tries.again = false;
    let title = format!("{} (try {})", piece.title, tries.failed.len() + 1);
    let id = store.create_session(&title, "proactive")?;
    let made = (|| {
        pc::create_from(store, cfg, &id, &copy.project, &title, Some(copy.from_branch.as_str()).filter(|b| !b.is_empty()))?;
        // The same limits and marks as the one before it had, and never fewer.
        if super::is_outside(store, old) {
            store.kv_set(&format!("tainted:{id}"), "1")?;
        }
        share_secret_mark(store, &[old.to_string(), id.clone()])?;
        crate::show::carry(store, old, &id)?;
        for of_old in ["session_agent", "session_account"] {
            if let Some(v) = store.kv_read(&format!("{of_old}:{old}"))? {
                store.kv_set(&format!("{of_old}:{id}"), &v)?;
            }
        }
        if let Some(project) = store.session_project(old)? {
            let _ = store.bind_session_project(&id, Some(project));
        }
        done_check::set_session(store, &id, Some(&check))?;
        let next = Piece { session_id: id.clone(), next: tries.brief.clone(), note: String::new(), rounds: 0, tries: Some(tries), ..piece };
        // In one step, so that a crash leaves one of the two and never both.
        store.with_conn(|db| {
            let tx = db.transaction()?;
            // It may have been stopped while the copy was made.
            let now: Option<String> = tx.query_row("SELECT v FROM kv WHERE k=?", [format!("{KEY}{old}")], |r| r.get(0)).ok();
            if !now.and_then(|v| serde_json::from_str::<Piece>(&v).ok()).is_some_and(|p| p.stage == Stage::Waiting) {
                bail!("it was stopped");
            }
            tx.execute("DELETE FROM kv WHERE k=?", [format!("{KEY}{old}")])?;
            Store::kv_set_in(&tx, &format!("{KEY}{id}"), &serde_json::to_string(&next)?)?;
            Ok(tx.commit()?)
        })
    })();
    if made.is_err() {
        take_back(store, &id);
    }
    made
}

/// The next try could not be made. What is there is reported.
pub(crate) fn give_up(store: &Store, session_id: &str, why: &str) -> Result<()> {
    change(store, session_id, |p| {
        if let (Stage::Waiting, Some(tries)) = (p.stage, p.tries.as_mut()) {
            tries.again = false;
            p.stage = Stage::Done;
            p.note = format!("Another try could not start: {why}");
        }
    })
    .map(|_| ())
}

/// Throw away the copies of the tries that failed, once one passed. One that changed since it ended, is
/// published or can't be looked at is kept: someone may be working in it.
pub(crate) fn clear_failed(store: &Store, p: &Piece, busy: impl Fn(&str) -> bool) {
    if !passed(store, p) {
        return;
    }
    for failed in p.tries.iter().flat_map(|t| &t.failed) {
        let id = &failed.session_id;
        let untouched = !failed.tree.is_empty()
            && !busy(id)
            && matches!(crate::pull_request::of(store, id), Ok(None))
            && matches!(pc::of(store, id), Ok(Some(c)) if c.state == pc::State::Open)
            && pc::changes(store, id).is_ok_and(|now| now.tree == failed.tree);
        if untouched {
            if let Err(e) = pc::discard(store, id, true) {
                eprintln!("the copy of a try that failed could not be thrown away: {e:#}");
            }
        }
    }
}

pub(crate) fn passed(store: &Store, p: &Piece) -> bool {
    p.stage == Stage::Done && done_check::last(store, &p.session_id).is_some_and(|r| r.outcome == Outcome::Passed)
}

/// What the conversation that split the work hears about the check.
pub(super) fn said(store: &Store, p: &Piece) -> Option<String> {
    let tries = p.tries.as_ref()?;
    let result = match done_check::last(store, &p.session_id) {
        Some(receipt) => receipt.text(),
        None => "Not checked: it changed nothing, or broke off before the check.".into(),
    };
    Some(match tries.failed.len() {
        0 => format!("{result} This was the first try of at most {}.", tries.most),
        n => format!("{result} This was try {} of at most {}. The ones before it failed the same check.", n + 1, tries.most),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_number_of_tries_out_of_range_is_refused_and_old_records_still_read() {
        assert_eq!(asked(&json!({})).unwrap(), None);
        assert_eq!(asked(&json!({"tries": 1})).unwrap(), None);
        assert_eq!(asked(&json!({"tries": 4})).unwrap(), Some(4));
        for bad in [json!(0), json!(5), json!(-1), json!("3"), json!(2.5)] {
            assert!(asked(&json!({"tries": bad})).is_err(), "{bad}");
        }
        let old: Piece = serde_json::from_str(r#"{"session_id":"a","parent":"b","n":1,"title":"T","stage":"done"}"#).unwrap();
        assert!(old.tries.is_none());
    }

    #[test]
    fn the_card_names_the_check_and_the_most_it_can_cost() {
        let store = Store::in_memory().unwrap();
        assert!(card_note(&store, "s", 3).contains("No check is set"));
        done_check::set_session(&store, "s", Some(&Check::new("npm test", None).unwrap())).unwrap();
        let note = card_note(&store, "s", 3);
        assert!(note.contains("`npm test`") && note.contains("up to 3 times in all"), "{note}");
    }
}
