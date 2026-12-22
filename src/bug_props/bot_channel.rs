//! Property tests for the bot fixes (audit C4, C5, C10, B10).

use super::tests::{app_with, heard};
use super::*;
use crate::prop_gen::Rng;
use crate::store::Store;

/// C4 and C5: whichever form an entry takes, it admits exactly what it names. A plain id admits that
/// sender or room in every account, `account/id` only in that account, a Teams channel admits its
/// threads, a Discord thread follows its recorded parent, and nothing else is ever admitted.
#[test]
fn prop_an_allow_list_entry_admits_exactly_what_it_names() {
    let people = ["U1", "U10", "U1x", "UF", "u1"];
    let rooms = ["C1", "C10", "C1x", "19:a@thread.tacv2", "19:b@thread.tacv2"];
    let accounts = ["T1", "T2"];
    for seed in 0..800u64 {
        let mut r = Rng::new(seed);
        let store = Store::in_memory().unwrap();
        let surface = *r.pick(&[Surface::Slack, Surface::Teams, Surface::Discord]);
        let person = *r.pick(&people);
        let room = *r.pick(&rooms);
        let person_scope = r.pick(&["", "T1/"]).to_string();
        let room_scope = r.pick(&["", "T1/"]).to_string();
        allow(&store, surface, Who::Person, &format!("{person_scope}{person}")).unwrap();
        allow(&store, surface, Who::Room, &format!("{room_scope}{room}")).unwrap();
        for _ in 0..12 {
            let account = *r.pick(&accounts);
            let sender = *r.pick(&people);
            let chat = *r.pick(&rooms);
            let in_scope = |scope: &str| scope.is_empty() || account == "T1";
            let by_person = sender == person && in_scope(&person_scope);
            let by_room = chat == room && in_scope(&room_scope);
            assert_eq!(allowed(&store, surface, account, chat, sender), by_person || by_room, "seed {seed} {surface:?}: entries {person_scope}{person} / {room_scope}{room}, asked {account} {chat} {sender}");
            if surface == Surface::Teams {
                let thread = format!("{chat};messageid={}", r.below(10_000));
                assert_eq!(allowed(&store, surface, account, &thread, sender), by_person || by_room, "seed {seed}: a Teams thread follows its channel: {thread}");
            }
        }
        if surface == Surface::Discord {
            let parent = *r.pick(&rooms);
            store.kv_set(&surface.parent_key("THREAD"), parent).unwrap();
            let account = *r.pick(&accounts);
            let sender = *r.pick(&people);
            let via_parent = parent == room && (room_scope.is_empty() || account == "T1");
            let by_person = sender == person && (person_scope.is_empty() || account == "T1");
            assert_eq!(allowed(&store, surface, account, "THREAD", sender), via_parent || by_person, "seed {seed}: a thread is covered by its parent");
        }
    }
}

/// B10 and C10: what is typed in a direct message to a bot that has not paired never uses up the
/// owner's guesses unless it is shaped like a code, and the code still pairs afterwards.
#[tokio::test]
async fn prop_chatter_in_a_dm_never_locks_pairing() {
    let words = ["hey", "there", "thank", "you", "ok", "are", "up", "see", "hello", "?", "deadbee", "deadbeef0", "xyzxyzxy", "12345", "1234567", "123456789", "ABCDEFG", "\u{e9}t\u{e9}"];
    for seed in 0..40u64 {
        let mut r = Rng::new(seed);
        let (_dir, app, _llm) = app_with(vec![]).await;
        turn_on(&app.store, Some(Surface::Slack)).unwrap();
        let code = pairing_code(&app.store, Surface::Slack).unwrap();
        let rec = Arc::new(super::tests::Recorder::default());
        let gateway = Gateway::new(app.clone(), Surface::Slack, "T1", rec.clone()).unwrap();
        let mut sent = 0;
        for _ in 0..(1 + r.below(30)) {
            let text = (0..1 + r.below(4)).map(|_| *r.pick(&words)).collect::<Vec<_>>().join(" ");
            let t = text.trim();
            if t.len() == 8 && t.chars().all(|c| c.is_ascii_hexdigit()) {
                continue;
            }
            let mut dm = heard(Surface::Slack, "UOWNER", "D1", &text);
            dm.direct = true;
            gateway.hear(dm).await;
            sent += 1;
        }
        let mut dm = heard(Surface::Slack, "UOWNER", "D1", &code.to_ascii_lowercase());
        dm.direct = true;
        gateway.hear(dm).await;
        let posts = rec.posts.lock().unwrap().clone();
        assert!(posts.last().is_some_and(|p| p.2.starts_with("Paired.")), "seed {seed}: {sent} chatter messages then the code: {posts:?}");
    }
}

/// Email addresses compare without case: however an address was typed when it was allowed and
/// however it arrives, the two are the same sender; a different address is never admitted.
#[test]
fn prop_an_email_address_is_admitted_whatever_its_letter_case() {
    let locals = ["sam", "Sam", "SAM", "sam.lee", "s.am"];
    let domains = ["example.org", "Example.Org", "EXAMPLE.ORG", "example.com"];
    for seed in 0..800u64 {
        let mut r = Rng::new(seed);
        let store = Store::in_memory().unwrap();
        let (l1, d1) = (*r.pick(&locals), *r.pick(&domains));
        allow(&store, Surface::Email, Who::Person, &format!("{l1}@{d1}")).unwrap();
        let (l2, d2) = (*r.pick(&locals), *r.pick(&domains));
        let same = l1.eq_ignore_ascii_case(l2) && d1.eq_ignore_ascii_case(d2);
        let me = *r.pick(&["heron@example.org", "Heron@Example.org"]);
        assert_eq!(allowed(&store, Surface::Email, me, "thread", &format!("{l2}@{d2}")), same, "seed {seed}: allowed {l1}@{d1}, mail from {l2}@{d2}");
    }
}
