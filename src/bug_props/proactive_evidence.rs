//! Property test for audit B1/C23: the mail cursor never moves past mail nobody read.

use super::*;
use crate::prop_gen::Rng;
use std::collections::BTreeMap;

/// However many rows each mail family holds, and whichever of them lack a sender, passes taken
/// one after another offer every mail with a sender exactly once and in no case skip one.
#[test]
fn prop_successive_passes_offer_every_mail_exactly_once() {
    let families = ["google_email", "mail_local", "microsoft_email", "email:acct"];
    for seed in 0..120u64 {
        let mut r = Rng::new(seed);
        let store = Store::in_memory().unwrap();
        let now = crate::util::now_ts();
        let mut n = 0;
        // A block is (family, rows, share of rows with no sender in percent).
        let mut blocks: Vec<(&str, usize, usize)> = vec![];
        if r.chance(2) {
            let (a, b) = (*r.pick(&families), *r.pick(&families));
            blocks.extend([(a, 200 + r.below(60), 100), (a, 1 + r.below(15), 0), (b, 1 + r.below(15), 0)]);
        }
        for _ in 0..(1 + r.below(6)) {
            let count = if r.chance(2) { 195 + r.below(80) } else { 1 + r.below(15) };
            blocks.push((*r.pick(&families), count, if r.chance(2) { 92 } else { 5 }));
        }
        for (family, count, junk) in blocks {
            for _ in 0..count {
                n += 1;
                let body = if r.below(100) < junk { "no header".to_string() } else { format!("From: s{n}@example.com\nDate: x\n\nhi") };
                store.upsert_knowledge(family, &format!("m{n}"), "subject", &body, now).unwrap();
            }
        }
        let mut expected: BTreeMap<String, usize> = BTreeMap::new();
        for base in crate::sources::EMAIL_BASES {
            for k in store.knowledge_after_family(base, 0, 100_000).unwrap() {
                if mail_item(&k).is_some() {
                    expected.insert(format!("knowledge:{}", k.id), 0);
                }
            }
        }
        let mail = vec!["mail".to_string()];
        let mut after = 0;
        for pass in 0..2000 {
            let (items, cursor) = gather(&store, &mail, after, now, &[]);
            for e in &items {
                *expected.get_mut(&e.reference).unwrap_or_else(|| panic!("seed {seed}: an item that is not a mail with a sender: {}", e.reference)) += 1;
            }
            match cursor {
                Some(c) if c > after => after = c,
                _ => break,
            }
            assert!(pass < 1999, "seed {seed}: the cursor never settled");
        }
        let missed: Vec<_> = expected.iter().filter(|(_, c)| **c == 0).map(|(id, _)| id.clone()).collect();
        let twice: Vec<_> = expected.iter().filter(|(_, c)| **c > 1).map(|(id, _)| id.clone()).collect();
        assert!(missed.is_empty(), "seed {seed}: {} mails were never offered, first {:?}", missed.len(), missed.first());
        assert!(twice.is_empty(), "seed {seed}: mails offered twice: {twice:?}");
    }
}
