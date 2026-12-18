//! Property test for audit B7: rewording a waiting memory.

use super::*;
use crate::prop_gen::Rng;

/// However the owner rewords waiting memories, with the row as it was loaded or as it is now, the
/// number of current rows never changes, a stale reword is refused, and a fresh one replaces its row.
#[tokio::test]
async fn prop_rewording_a_waiting_memory_never_duplicates_or_loses_one() {
    let facts = ["The user lives in Lisbon", "Their dentist is Dr Lee on Main Street", "She prefers tea to coffee", "The project codename is Heron", "Their sister is called Marta", "He cycles to work on weekdays", "The car is a green estate"];
    for seed in 0..25u64 {
        let mut r = Rng::new(seed);
        let m = Memory::new(crate::store::Store::in_memory().unwrap(), None);
        let k = 1 + r.below(facts.len());
        let mut original = vec![];
        let mut current = vec![];
        for fact in &facts[..k] {
            let id = m.save(fact, "fact", "", 0.5, "auto").await.unwrap().id();
            original.push(m.store.get_memory(id).unwrap().unwrap());
            current.push(id);
        }
        for step in 0..(1 + r.below(10)) {
            let lineage = r.below(k);
            let use_stale = r.chance(2);
            let row = if use_stale { original[lineage].clone() } else { m.store.get_memory(current[lineage]).unwrap().unwrap() };
            let should_work = row.id == current[lineage];
            let result = m.reword_waiting(&row, &format!("Reworded {seed}-{step} about the garden")).await;
            assert_eq!(result.is_ok(), should_work, "seed {seed} step {step}: stale={use_stale}");
            if let Ok(id) = result {
                current[lineage] = id;
            }
            let mut ids: Vec<i64> = m.store.list_memories_filtered(None, None, None).unwrap().iter().map(|x| x.id).collect();
            ids.sort();
            let mut want = current.clone();
            want.sort();
            assert_eq!(ids, want, "seed {seed} step {step}: the current rows are not the latest of each lineage");
        }
    }
}

/// Whether a memory came from outside follows its source's base, whatever account follows it.
#[test]
fn prop_an_account_suffix_never_changes_whether_a_source_is_outside() {
    let bases = ["email", "calendar", "documents", "observed", "computer", "outside", "google_email", "microsoft_calendar", "mail_local", "auto", "user", "agent", "telegram", "", "unknown"];
    let accounts = ["", "abc", "a:b", "x y", "work@example.com"];
    for base in bases {
        for account in accounts {
            let full = if account.is_empty() { base.to_string() } else { format!("{base}:{account}") };
            assert_eq!(is_outside(&full), is_outside(base), "{full} is judged differently from {base}");
        }
    }
}
