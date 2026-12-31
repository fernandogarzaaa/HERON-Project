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
/// How many requests are remembered while they wait to be asked again.
const MAX_PATTERNS: usize = 200;
pub(crate) const KEY: &str = "habits";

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
pub(crate) struct Book {
    patterns: Vec<Pattern>,
    proposals: Vec<Proposal>,
}

impl Book {
    pub(crate) fn has_jobs(&self) -> bool {
        self.proposals.iter().any(|p| p.schedule_id.is_some())
    }

    pub(crate) fn retain_jobs(&mut self, links: &std::collections::HashMap<String, i64>) {
        for proposal in &mut self.proposals {
            if let Some(job) = proposal.schedule_id {
                if links.get(&format!("habit_job:{}", proposal.id)) != Some(&job) {
                    proposal.schedule_id = None;
                }
            }
        }
    }

    pub(crate) fn read(raw: Option<String>) -> Result<Self> {
        raw.map_or_else(|| Ok(Self::default()), |text| {
            serde_json::from_str(&text).map_err(|_| anyhow::anyhow!("Could not read saved habits. Nothing changed."))
        })
    }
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
    let name = crate::agents::main_agent_name(store);
    store.update_habits(|book, writes| {
        let proposal = record(book, key, text.trim());
        if let Some(p) = &proposal {
            let body = format!("{name} can do this on a schedule. Review the suggestion in Inbox on your Mac or in the browser. Confirming creates a job you can turn on in Schedules.\n\n{}", p.prompt);
            writes.notify(&p.title, &body)?;
        }
        Ok(proposal)
    })
}

fn record(book: &mut Book, key: String, text: &str) -> Option<Proposal> {
    if book.proposals.iter().any(|p| p.key == key) {
        return None;
    }
    let count = book.patterns.iter().position(|p| p.key == key).map_or(0, |at| book.patterns.remove(at).count).saturating_add(1);
    // The latest is last. Of too many, the oldest that was asked only once goes first.
    book.patterns.push(Pattern { key: key.clone(), sample: text.into(), count });
    while book.patterns.len() > MAX_PATTERNS {
        let at = book.patterns[..MAX_PATTERNS].iter().position(|p| p.count == 1).unwrap_or(0);
        book.patterns.remove(at);
    }
    if count < THRESHOLD || book.proposals.iter().filter(|p| p.status == "proposed").count() >= MAX_OPEN {
        return None;
    }
    let mut id = format!("h{:x}", hash(&key));
    if book.proposals.iter().any(|p| p.id == id) {
        id = format!("{id}-{}", book.proposals.len());
    }
    let proposal = Proposal {
        id,
        key,
        title: format!("You asked this {count} times"),
        prompt: text.into(),
        count,
        status: "proposed".into(),
        schedule_id: None,
    };
    book.proposals.push(proposal.clone());
    Some(proposal)
}

fn hash(key: &str) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    key.hash(&mut h);
    h.finish()
}

pub fn list(store: &Store) -> Result<Vec<Proposal>> {
    Ok(store.habit_book()?.proposals)
}

pub fn open(store: &Store) -> Result<Vec<Proposal>> {
    Ok(list(store)?.into_iter().filter(|p| p.status == "proposed").collect())
}

/// Confirming saves a disabled job. Only the owner can turn it on in Schedules.
pub fn confirm(store: &Store, id: &str) -> Result<Proposal> {
    let cron = "0 9 * * *";
    let next = crate::schedule::next_run(cron, chrono::Local::now()).unwrap_or_else(|| crate::util::now_ts() + 86_400);
    store.update_habits(|book, writes| {
        let Some(p) = book.proposals.iter_mut().find(|p| p.id == id) else { bail!("That proposal is gone.") };
        match p.status.as_str() {
            "confirmed" if p.schedule_id.is_some() => return Ok(p.clone()),
            "confirmed" => bail!("That saved job is gone."),
            "proposed" => {}
            _ => bail!("That proposal is gone."),
        }
        let name = crate::util::preview(&p.prompt, 40);
        p.schedule_id = Some(writes.schedule(&p.id, &name, cron, &p.prompt, next)?);
        p.status = "confirmed".into();
        Ok(p.clone())
    })
}

pub fn dismiss(store: &Store, id: &str) -> Result<Proposal> {
    store.update_habits(|book, _| {
        let Some(p) = book.proposals.iter_mut().find(|p| p.id == id && p.status == "proposed") else {
            bail!("That proposal is gone.");
        };
        p.status = "dismissed".into();
        Ok(p.clone())
    })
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
        assert_eq!(open(&store).unwrap().len(), 1);
    }

    #[test]
    fn old_requests_that_never_came_back_are_forgotten() {
        let store = store();
        let (twice, once) = ("plan my week from the calendar", "find the blue folder please");
        for text in [twice, twice, once] {
            notice(&store, text, true, false).unwrap();
        }
        for n in 0..MAX_PATTERNS {
            notice(&store, &format!("tell me about number {n}"), true, false).unwrap();
        }
        let saved = store.kv_get(KEY).unwrap();
        assert_eq!(store.habit_book().unwrap().patterns.len(), MAX_PATTERNS);
        assert!(!saved.contains(once) && saved.contains(&format!("number {}", MAX_PATTERNS - 1)));
        assert!(notice(&store, twice, true, false).unwrap().is_some(), "one that did come back is kept");
    }

    #[test]
    fn tainted_or_untyped_turns_are_never_remembered() {
        let store = store();
        for _ in 0..5 {
            assert!(notice(&store, "plan my week from the calendar", true, true).unwrap().is_none());
            assert!(notice(&store, "plan my week from the calendar", false, false).unwrap().is_none());
        }
        assert!(list(&store).unwrap().is_empty());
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
        assert!(open(&store).unwrap().is_empty());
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
        assert!(open(&store).unwrap().is_empty(), "dismiss means do not ask again");
        assert_eq!(list(&store).unwrap().len(), 1);
        assert_eq!(list(&store).unwrap()[0].status, "dismissed");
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
    fn parallel_chats_publish_one_offer_and_one_inbox_row() {
        let store = store();
        let start = std::sync::Barrier::new(8);
        std::thread::scope(|scope| {
            let runs: Vec<_> = (0..8).map(|_| scope.spawn(|| {
                start.wait();
                notice(&store, "Plan my week from the calendar", true, false).unwrap()
            })).collect();
            assert_eq!(runs.into_iter().filter_map(|run| run.join().unwrap()).count(), 1);
        });
        assert_eq!(store.inbox(true, 10).unwrap().len(), 1);
        assert_eq!(open(&store).unwrap().len(), 1);
    }

    #[test]
    fn an_inbox_error_does_not_lose_the_offer_and_a_rejected_decision_leaves_no_job() {
        let store = store();
        let ask = || notice(&store, "Plan my week from the calendar", true, false);
        ask().unwrap();
        ask().unwrap();
        store.execute_batch_for_test("CREATE TRIGGER stop_offer BEFORE INSERT ON inbox BEGIN SELECT RAISE(FAIL, 'no inbox'); END");
        assert!(ask().is_err());
        assert!(list(&store).unwrap().is_empty());
        store.execute_batch_for_test("DROP TRIGGER stop_offer");
        let proposal = ask().unwrap().unwrap();
        assert_eq!(proposal.count, THRESHOLD);
        store.execute_batch_for_test("CREATE TRIGGER stop_decision BEFORE INSERT ON kv WHEN NEW.k='habits' BEGIN SELECT RAISE(FAIL, 'no decision'); END");
        assert!(confirm(&store, &proposal.id).is_err());
        assert!(store.list_schedules().unwrap().is_empty());
        assert!(store.kv_read(&format!("habit_job:{}", proposal.id)).unwrap().is_none());
        store.execute_batch_for_test("DROP TRIGGER stop_decision");
        let confirmed = confirm(&store, &proposal.id).unwrap();
        assert_eq!(confirm(&store, &proposal.id).unwrap(), confirmed);
        assert!(dismiss(&store, &proposal.id).is_err());
        assert_eq!(store.list_schedules().unwrap().len(), 1);
        assert!(!store.get_schedule(confirmed.schedule_id.unwrap()).unwrap().enabled);
    }

    #[test]
    fn a_deleted_habit_never_refers_to_the_next_job_with_the_same_number() {
        let store = store();
        let propose = |s| {
            for _ in 1..THRESHOLD {
                notice(&store, s, true, false).unwrap();
            }
            let proposal = notice(&store, s, true, false).unwrap().unwrap();
            confirm(&store, &proposal.id).unwrap()
        };
        let other = propose("Prepare my Monday expense summary");
        let old = propose("Summarise the calendar each morning");
        let job = old.schedule_id.unwrap();
        let key = format!("habit_job:{}", old.id);
        assert!(store.remove_schedule(job).unwrap());
        assert_eq!(store.kv_read(&key).unwrap(), None);
        assert!(confirm(&store, &old.id).is_err());
        store.kv_set(&key, &job.to_string()).unwrap();
        let next = store.add_schedule_off("Separate", "0 10 * * *", "Read recent news", 100, "").unwrap();
        assert_eq!(next, job);
        assert_eq!(store.kv_read(&key).unwrap(), None);
        assert_eq!(list(&store).unwrap().iter().find(|p| p.id == old.id).unwrap().schedule_id, None);
        assert!(confirm(&store, &old.id).is_err());
        assert_eq!(confirm(&store, &other.id).unwrap(), other);
        assert_eq!(store.list_schedules().unwrap().len(), 2);
        assert_eq!(store.get_schedule(next).unwrap().prompt, "Read recent news");
    }

    #[test]
    fn a_broken_habit_list_cannot_be_replaced_by_an_empty_list() {
        let store = store();
        store.kv_set(KEY, "broken").unwrap();
        assert!(list(&store).is_err());
        assert!(notice(&store, "Plan my day from the calendar", true, false).is_err());
        assert_eq!(store.kv_read(KEY).unwrap().as_deref(), Some("broken"));
    }

    #[test]
    fn short_replies_are_not_patterns() {
        let store = store();
        for _ in 0..5 {
            notice(&store, "ok thanks", true, false).unwrap();
        }
        assert!(list(&store).unwrap().is_empty());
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
