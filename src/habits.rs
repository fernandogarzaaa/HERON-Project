//! Notice a recurring owner request, remember it, and propose an automation.
//!
//! A proposal is only a proposal. Nothing is scheduled or turned on until the owner
//! confirms it. A tainted conversation, a job, or words the owner did not type never
//! become a pattern, so outside content cannot promote itself into an automation.

use crate::store::Store;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};

/// How many times the owner must ask before Heron offers to automate it.
pub const THRESHOLD: u32 = 3;
const MAX_OPEN: usize = 8;
const KEY: &str = "habits";

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Pattern {
    pub key: String,
    pub sample: String,
    pub count: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Proposal {
    pub id: String,
    pub key: String,
    pub title: String,
    pub prompt: String,
    pub count: u32,
    /// proposed | confirmed | dismissed
    pub status: String,
    pub schedule_id: Option<i64>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct Book {
    patterns: Vec<Pattern>,
    proposals: Vec<Proposal>,
}

fn load(store: &Store) -> Book {
    store.kv_get(KEY).and_then(|raw| serde_json::from_str(&raw).ok()).unwrap_or_default()
}

fn save(store: &Store, book: &Book) -> Result<()> {
    store.kv_set(KEY, &serde_json::to_string(book)?)
}

/// Fold case, spaces and a trailing question mark so "Plan my week?" matches "plan my week".
pub fn normalize(text: &str) -> String {
    let mut out = String::new();
    let mut space = false;
    for c in text.trim().chars() {
        if c.is_alphanumeric() {
            out.extend(c.to_lowercase());
            space = false;
        } else if !out.is_empty() && !space {
            out.push(' ');
            space = true;
        }
    }
    out.trim().to_string()
}

fn worth_noticing(key: &str) -> bool {
    let words = key.split_whitespace().count();
    words >= 3 && key.chars().count() >= 12 && key.chars().count() <= 200
}

/// Record one owner request. Returns a new proposal when the pattern just crossed the threshold.
pub fn notice(store: &Store, text: &str, owner_typed: bool, tainted: bool) -> Result<Option<Proposal>> {
    if !owner_typed || tainted {
        return Ok(None);
    }
    let key = normalize(text);
    if !worth_noticing(&key) {
        return Ok(None);
    }
    let mut book = load(store);
    // A pattern the owner already answered, including a dismiss, is not offered again.
    if book.proposals.iter().any(|p| p.key == key) {
        if let Some(p) = book.patterns.iter_mut().find(|p| p.key == key) {
            p.count = p.count.saturating_add(1);
        }
        save(store, &book)?;
        return Ok(None);
    }
    let count = if let Some(p) = book.patterns.iter_mut().find(|p| p.key == key) {
        p.count = p.count.saturating_add(1);
        p.sample = text.trim().to_string();
        p.count
    } else {
        book.patterns.push(Pattern { key: key.clone(), sample: text.trim().to_string(), count: 1 });
        1
    };
    if count < THRESHOLD {
        save(store, &book)?;
        return Ok(None);
    }
    let open = book.proposals.iter().filter(|p| p.status == "proposed").count();
    if open >= MAX_OPEN {
        save(store, &book)?;
        return Ok(None);
    }
    let mut id = format!("h{:x}", hash(&key));
    if book.proposals.iter().any(|p| p.id == id) {
        id = format!("{id}-{}", book.proposals.len());
    }
    let proposal = Proposal {
        id,
        key: key.clone(),
        title: format!("You asked this {count} times"),
        prompt: text.trim().to_string(),
        count,
        status: "proposed".into(),
        schedule_id: None,
    };
    book.proposals.push(proposal.clone());
    save(store, &book)?;
    let _ = store.add_inbox(&proposal.title, &format!("Heron can do this on a schedule. Nothing runs until you confirm it.\n\n{}", proposal.prompt));
    Ok(Some(proposal))
}

fn hash(key: &str) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    key.hash(&mut h);
    h.finish()
}

pub fn list(store: &Store) -> Vec<Proposal> {
    load(store).proposals
}

pub fn open(store: &Store) -> Vec<Proposal> {
    list(store).into_iter().filter(|p| p.status == "proposed").collect()
}

/// The owner said yes. The job is saved **off**, so confirming a proposal still does not start
/// unattended work. The owner turns it on from Schedules.
pub fn confirm(store: &Store, id: &str) -> Result<Proposal> {
    let mut book = load(store);
    let Some(at) = book.proposals.iter().position(|p| p.id == id && p.status == "proposed").or_else(|| book.proposals.iter().position(|p| p.id == id && p.status == "confirmed")) else {
        bail!("That proposal is gone.");
    };
    let proposal = &mut book.proposals[at];
    if proposal.status == "confirmed" {
        return Ok(proposal.clone());
    }
    let name = crate::util::preview(&proposal.prompt, 40);
    let cron = "0 9 * * *";
    let next = crate::schedule::next_run(cron, chrono::Local::now()).unwrap_or_else(|| crate::util::now_ts() + 86_400);
    // One insert, already off, and the id is remembered in the same transaction so a retry
    // finds the job instead of making another.
    let schedule_id = store.add_schedule_off_marked(&name, cron, &proposal.prompt, next, "", &format!("habit_job:{id}"))?;
    if store.get_schedule(schedule_id).is_none_or(|job| job.enabled) {
        bail!("a confirmed habit must stay off until the owner turns it on");
    }
    proposal.status = "confirmed".into();
    proposal.schedule_id = Some(schedule_id);
    let done = proposal.clone();
    save(store, &book)?;
    Ok(done)
}

pub fn dismiss(store: &Store, id: &str) -> Result<Proposal> {
    let mut book = load(store);
    let Some(proposal) = book.proposals.iter_mut().find(|p| p.id == id && p.status == "proposed") else {
        bail!("That proposal is gone.");
    };
    proposal.status = "dismissed".into();
    let done = proposal.clone();
    save(store, &book)?;
    Ok(done)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn store() -> Store {
        Store::in_memory().unwrap()
    }

    #[test]
    fn three_owner_asks_make_a_proposal_and_nothing_is_scheduled() {
        let store = store();
        let text = "plan my week from the calendar";
        assert!(notice(&store, text, true, false).unwrap().is_none());
        assert!(notice(&store, "Plan my week from the calendar?", true, false).unwrap().is_none());
        let proposal = notice(&store, text, true, false).unwrap().expect("third ask");
        assert_eq!(proposal.status, "proposed");
        assert!(proposal.schedule_id.is_none());
        assert!(store.list_schedules().unwrap().is_empty(), "a proposal never creates a job");
        assert_eq!(open(&store).len(), 1);
    }

    #[test]
    fn tainted_or_untyped_turns_are_never_remembered() {
        let store = store();
        for _ in 0..5 {
            assert!(notice(&store, "plan my week from the calendar", true, true).unwrap().is_none());
            assert!(notice(&store, "plan my week from the calendar", false, false).unwrap().is_none());
        }
        assert!(list(&store).is_empty());
        assert!(store.list_schedules().unwrap().is_empty());
    }

    #[test]
    fn confirm_saves_the_job_off_and_dismiss_creates_nothing() {
        let store = store();
        let text = "summarise unread mail each morning";
        for _ in 0..2 {
            notice(&store, text, true, false).unwrap();
        }
        let proposal = notice(&store, text, true, false).unwrap().unwrap();
        let confirmed = confirm(&store, &proposal.id).unwrap();
        assert_eq!(confirmed.status, "confirmed");
        let id = confirmed.schedule_id.unwrap();
        let job = store.get_schedule(id).unwrap();
        assert!(!job.enabled, "confirming still leaves the job off");
        assert_eq!(job.prompt, text);
        let again = confirm(&store, &proposal.id).unwrap();
        assert_eq!(again.schedule_id, Some(id));
        assert_eq!(store.list_schedules().unwrap().len(), 1, "a retry does not make a second job");

        let text2 = "draft the Friday status note please";
        for _ in 0..2 {
            notice(&store, text2, true, false).unwrap();
        }
        let other = notice(&store, text2, true, false).unwrap().unwrap();
        dismiss(&store, &other.id).unwrap();
        assert!(open(&store).is_empty());
        assert_eq!(store.list_schedules().unwrap().len(), 1);
    }

    #[test]
    fn a_dismissed_habit_is_not_proposed_again() {
        let store = store();
        let text = "plan my week from the calendar";
        for _ in 0..2 {
            notice(&store, text, true, false).unwrap();
        }
        let proposal = notice(&store, text, true, false).unwrap().unwrap();
        dismiss(&store, &proposal.id).unwrap();
        for _ in 0..4 {
            assert!(notice(&store, text, true, false).unwrap().is_none());
        }
        assert!(open(&store).is_empty(), "dismiss means do not ask again");
        assert_eq!(list(&store).len(), 1);
        assert_eq!(list(&store)[0].status, "dismissed");
        assert!(confirm(&store, &proposal.id).is_err());
    }

    #[test]
    fn confirm_inserts_the_job_already_off() {
        let store = store();
        let text = "summarise unread mail each morning";
        for _ in 0..2 {
            notice(&store, text, true, false).unwrap();
        }
        let proposal = notice(&store, text, true, false).unwrap().unwrap();
        let id = store.add_schedule_off("habit", "0 9 * * *", text, 1, "").unwrap();
        assert!(!store.get_schedule(id).unwrap().enabled, "the insert itself is off");
        let confirmed = confirm(&store, &proposal.id).unwrap();
        let job = store.get_schedule(confirmed.schedule_id.unwrap()).unwrap();
        assert!(!job.enabled);
        assert!(store.list_schedules().unwrap().iter().all(|s| !s.enabled));
    }

    #[test]
    fn short_replies_are_not_patterns() {
        let store = store();
        for _ in 0..5 {
            notice(&store, "ok thanks", true, false).unwrap();
        }
        assert!(list(&store).is_empty());
    }

    #[test]
    fn confirming_a_sensitive_habit_still_leaves_the_job_off() {
        let store = store();
        let text = "pay the invoice from the bank transfer";
        for _ in 0..2 {
            notice(&store, text, true, false).unwrap();
        }
        let proposal = notice(&store, text, true, false).unwrap().unwrap();
        let confirmed = confirm(&store, &proposal.id).unwrap();
        let job = store.get_schedule(confirmed.schedule_id.unwrap()).unwrap();
        assert!(!job.enabled);
        assert_eq!(job.prompt, text);
    }
}
